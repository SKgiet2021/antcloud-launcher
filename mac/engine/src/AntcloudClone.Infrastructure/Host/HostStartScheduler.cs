using System.Globalization;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Host;

/// <summary>
/// Starts the cloud PC at the owner's saved time and turns off a timer-started PC
/// that nobody connected to. Every start goes through the controller's own gate.
/// </summary>
public sealed class HostStartScheduler : IDisposable
{
    private static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(15);
    private readonly ISessionController _controller;
    private readonly HostScheduleStore _store;
    private readonly INativeShell _shell;
    private readonly IClock _clock;
    private readonly INovaEventSink _sink;
    private readonly Action<string, string> _log;
    private readonly Func<string?, CancellationToken, Task> _start;
    private readonly Func<CancellationToken, Task<StopResult>> _stop;
    private readonly Func<CancellationToken, Task>? _keepOn;
    private readonly Func<CancellationToken, Task<DateTimeOffset>>? _serverTime;
    private readonly TimeZoneInfo? _zoneOverride;
    private readonly object _stateGate = new();
    private readonly CancellationTokenSource _cts = new();
    private readonly SemaphoreSlim _tickGate = new(1, 1);
    private Task? _loop;
    private bool _disposed;
    private long _ownerStartPending;
    private string? _waitingSignInKey;
    private string? _planRefreshedKey;
    private DateTimeOffset? _lastTickAt;
    private string? _lastPublished;
    private long _decisionVersion;

    /// <summary>True while files are still moving; a timer-started PC stays on until they finish.</summary>
    public Func<bool>? Busy { get; set; }

    public HostStartScheduler(
        ISessionController controller,
        HostScheduleStore store,
        INativeShell shell,
        IClock clock,
        INovaEventSink sink,
        Action<string, string> log,
        Func<CancellationToken, Task> start,
        Func<CancellationToken, Task<StopResult>> stop,
        TimeZoneInfo? timeZone = null,
        Func<CancellationToken, Task>? keepOn = null,
        Func<CancellationToken, Task<DateTimeOffset>>? serverTime = null)
        : this(controller, store, shell, clock, sink, log, WithoutAccount(start), stop, timeZone, keepOn, serverTime)
    {
    }

    private static Func<string?, CancellationToken, Task> WithoutAccount(Func<CancellationToken, Task> start)
    {
        ArgumentNullException.ThrowIfNull(start);
        return (_, ct) => start(ct);
    }

    public HostStartScheduler(
        ISessionController controller,
        HostScheduleStore store,
        INativeShell shell,
        IClock clock,
        INovaEventSink sink,
        Action<string, string> log,
        Func<string?, CancellationToken, Task> start,
        Func<CancellationToken, Task<StopResult>> stop,
        TimeZoneInfo? timeZone = null,
        Func<CancellationToken, Task>? keepOn = null,
        Func<CancellationToken, Task<DateTimeOffset>>? serverTime = null)
    {
        _controller = controller ?? throw new ArgumentNullException(nameof(controller));
        _store = store ?? throw new ArgumentNullException(nameof(store));
        _shell = shell ?? throw new ArgumentNullException(nameof(shell));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _sink = sink ?? throw new ArgumentNullException(nameof(sink));
        _log = log ?? throw new ArgumentNullException(nameof(log));
        _start = start ?? throw new ArgumentNullException(nameof(start));
        _stop = stop ?? throw new ArgumentNullException(nameof(stop));
        _zoneOverride = timeZone;
        _keepOn = keepOn;
        _serverTime = serverTime;
        _controller.SnapshotChanged += OnSnapshotChanged;
    }

    private TimeZoneInfo CurrentZone()
    {
        if (_zoneOverride is not null)
        {
            return _zoneOverride;
        }

        // The Mac's time zone can change while Antcloud runs. Ask for it afresh each tick.
        TimeZoneInfo.ClearCachedData();
        return TimeZoneInfo.Local;
    }

    public void Start()
    {
        lock (_stateGate)
        {
            if (_disposed || _loop is not null)
            {
                return;
            }

            _loop = Task.Run(() => RunAsync(_cts.Token));
        }
    }

    public void Dispose()
    {
        lock (_stateGate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
        }

        _controller.SnapshotChanged -= OnSnapshotChanged;
        _cts.Cancel();
    }

    // Only a signed-in account with another owner makes the saved schedule foreign.
    private bool IsForeign()
    {
        var account = _controller.Plan?.AccountHash;
        return account is not null && _store.Owner is { } owner && owner != account;
    }

    public UiScheduleState GetState()
    {
        if (IsForeign()) return new UiScheduleState();
        var (config, runtime) = _store.Snapshot();
        return BuildState(config, runtime, _clock.UtcNow, CurrentZone());
    }

    public async Task<UiScheduleState> SetScheduleAsync(StartSchedule input, CancellationToken ct = default)
    {
        if (!StartSchedulePolicy.TryNormalize(input, out var normalized, out var error))
        {
            throw new NovaBridgeException("scheduleInvalid", error);
        }

        await ExecuteExclusiveAsync(async token =>
        {
            _waitingSignInKey = null;
            if (IsForeign() && _controller.Plan?.AccountHash is { } newOwner)
            {
                _store.ReplaceSchedule(normalized, newOwner);
            }
            else if (_store.Owner is null && _controller.Plan?.AccountHash is { } account)
            {
                _store.SetConfigForOwner(normalized, account);
            }
            else
            {
                _store.SetConfig(normalized);
            }

            await TickCoreAsync(token).ConfigureAwait(false);
            PublishIfChanged();
        }, ct).ConfigureAwait(false);
        return GetState();
    }

    public async Task<UiScheduleState> SkipAsync(string readyAt, bool undo, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(readyAt))
        {
            throw new NovaBridgeException("scheduleInvalid", "readyAt is required.");
        }

        await ExecuteExclusiveAsync(async token =>
        {
            if (IsForeign())
            {
                throw new NovaBridgeException("scheduleStale", "This start has already begun or passed.");
            }

            var (config, runtime) = _store.Snapshot();
            var now = _clock.UtcNow;
            var zone = CurrentZone();
            if (undo)
            {
                if (!StartSchedulePolicy.TryGetOccurrence(config, readyAt, zone, out var skipped) ||
                    !(runtime.SkippedReadyAt?.Split(' ').Contains(skipped.ReadyKey, StringComparer.Ordinal) ?? false) ||
                    now >= skipped.StartAt)
                {
                    throw new NovaBridgeException("scheduleStale", "This start has already begun or passed.");
                }

                _store.ClearSkipped(skipped.ReadyKey);
            }
            else
            {
                var next = StartSchedulePolicy.FindNextEligible(
                    config, now, zone, runtime.HandledReadyAt, runtime.SkippedReadyAt);
                if (next is null ||
                    now >= next.StartAt ||
                    !string.Equals(next.ReadyAt.ToString("O"), readyAt, StringComparison.Ordinal))
                {
                    throw new NovaBridgeException("scheduleStale", "This start has already begun or passed.");
                }

                _store.SetSkipped(next.ReadyKey);
            }

            await TickCoreAsync(token).ConfigureAwait(false);
            PublishIfChanged();
        }, ct).ConfigureAwait(false);
        return GetState();
    }

    /// <summary>An owner start was asked for at the same moment: one session, owned by the owner, no unused timer.</summary>
    public long OwnerStarted()
    {
        if (_disposed)
        {
            return 0;
        }

        long start;
        lock (_stateGate)
        {
            start = Interlocked.Increment(ref _decisionVersion);
            _ownerStartPending = start;
        }

        ClearActiveUnused();
        _ = Task.Run(async () =>
        {
            try
            {
                await TickAsync(_cts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                _log("warn", "schedule tick: " + ex.Message);
            }
        });
        return start;
    }

    // A cancelled start may never leave Idle.
    public void OwnerStartFinished(long start)
    {
        lock (_stateGate)
        {
            if (_ownerStartPending == start) _ownerStartPending = 0;
        }
    }

    /// <summary>The owner chose to stop or keep the PC by hand: the unused timer ends at once.</summary>
    public void OwnerDecided()
    {
        if (_disposed)
        {
            return;
        }

        Interlocked.Increment(ref _decisionVersion);
        ClearActiveUnused();
    }

    /// <summary>When the PC the timer started turns off if nobody uses it. Null when that is not the case.</summary>
    public DateTimeOffset? UnusedOffAt =>
        !IsForeign() && _store.Snapshot().Runtime.ActiveUnused?.OffAt is { } at &&
        DateTimeOffset.TryParse(at, CultureInfo.InvariantCulture, DateTimeStyles.None, out var offAt)
            ? offAt
            : null;

    public Task TickAsync(CancellationToken ct = default) => ExecuteExclusiveAsync(TickCoreAsync, ct);

    private async Task ExecuteExclusiveAsync(Func<CancellationToken, Task> action, CancellationToken ct)
    {
        await _tickGate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (_disposed)
            {
                return;
            }

            await action(ct).ConfigureAwait(false);
        }
        finally
        {
            _tickGate.Release();
        }
    }

    private async Task RunAsync(CancellationToken ct)
    {
        try
        {
            await TickAsync(ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            return;
        }
        catch (Exception ex)
        {
            _log("warn", "schedule tick: " + ex.Message);
        }

        while (!ct.IsCancellationRequested)
        {
            try
            {
                await _clock.DelayAsync(PollInterval, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }

            if (ct.IsCancellationRequested)
            {
                break;
            }

            try
            {
                await TickAsync(ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                break;
            }
            catch (Exception ex)
            {
                _log("warn", "schedule tick: " + ex.Message);
            }
        }
    }

    private void OnSnapshotChanged(object? sender, SessionSnapshot snapshot)
    {
        if (snapshot.State != SessionState.Idle)
        {
            lock (_stateGate)
            {
                _ownerStartPending = 0;
            }
        }

        if (_disposed)
        {
            return;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                await TickAsync(_cts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                _log("warn", "schedule tick: " + ex.Message);
            }
        });
    }

    private void ClearActiveUnused()
    {
        if (IsForeign())
        {
            return;
        }

        if (_store.Snapshot().Runtime.ActiveUnused is not null)
        {
            _store.SetActiveUnused(null);
        }
    }

    private async Task TickCoreAsync(CancellationToken ct)
    {
        // An old file without an owner belongs to the account that is signed in first.
        if (_controller.Plan?.AccountHash is { } account && _store.NeedsOwner(account) &&
            !_store.SetOwner(account))
        {
            _log("warn", "schedule owner could not be saved");
        }

        if (IsForeign())
        {
            PublishIfChanged();
            return;
        }

        var now = _clock.UtcNow;
        var lastTick = _lastTickAt;
        var decision = Interlocked.Read(ref _decisionVersion);
        var zone = CurrentZone();
        try
        {
            var (config, runtime) = _store.Snapshot();
            var snapshot = _controller.Snapshot;
            var plan = _controller.Plan;
            if (IsForeign()) return;

            if (runtime.ActiveUnused is { } active)
            {
                await HandleActiveUnusedAsync(active, snapshot, now, decision, ct).ConfigureAwait(false);
                (config, runtime) = _store.Snapshot();
                if (runtime.ActiveUnused is { StopPending: true }) return;
            }

            var due = StartSchedulePolicy.FindDue(
                config, now, zone, runtime.HandledReadyAt, runtime.SkippedReadyAt);
            var serverNow = due is not null && plan?.IsNightPlan == true && snapshot.State == SessionState.Idle
                ? await ServerNowAsync(ct).ConfigureAwait(false)
                : null;
            if (IsForeign()) return;
            var blocker = StartSchedulePolicy.EvaluateStart(now, zone, snapshot, plan, serverNow);

            if (_waitingSignInKey is { } waitKey &&
                (due is null || !string.Equals(due.ReadyKey, waitKey, StringComparison.Ordinal)))
            {
                _waitingSignInKey = null;
                _store.TryMarkHandled(waitKey);
                (config, runtime) = _store.Snapshot();
                PublishIfChanged(config, runtime, now);
                await NotifyAsync(
                    "scheduleSkipped",
                    "Scheduled start skipped",
                    "Antcloud needs you to sign in again, so your PC was not started.",
                    ct).ConfigureAwait(false);
                due = StartSchedulePolicy.FindDue(
                    config, now, zone, runtime.HandledReadyAt, runtime.SkippedReadyAt);
                snapshot = _controller.Snapshot;
                plan = _controller.Plan;
                blocker = StartSchedulePolicy.EvaluateStart(now, zone, snapshot, plan, serverNow);
            }

            if (due is not null)
            {
                var claimedAccount = _controller.Plan?.AccountHash;
                if (blocker == StartScheduleBlocker.SignInNeeded ||
                    (_store.Owner is not null && claimedAccount is null))
                {
                    // The page may still be loading the saved sign-in. Wait inside the grace time.
                    _waitingSignInKey = due.ReadyKey;
                    return;
                }

                _waitingSignInKey = null;

                bool ownerPending;
                lock (_stateGate)
                {
                    ownerPending = _ownerStartPending != 0;
                }

                if (blocker == StartScheduleBlocker.None && ownerPending)
                {
                    // The owner's own Start is taking this occurrence. Do not claim it or add a timer.
                    _store.TryMarkHandled(due.ReadyKey);
                    (config, runtime) = _store.Snapshot();
                    PublishIfChanged(config, runtime, now);
                    return;
                }

                if (_store.Owner is { } owner && claimedAccount != owner) return;

                if (blocker == StartScheduleBlocker.NotEnoughTime &&
                    !string.Equals(_planRefreshedKey, due.ReadyKey, StringComparison.Ordinal))
                {
                    _planRefreshedKey = due.ReadyKey;
                    await _controller.RefreshPlanAsync(ct).ConfigureAwait(false);
                    if (IsForeign()) return;
                    snapshot = _controller.Snapshot;
                    plan = _controller.Plan;
                    claimedAccount = plan?.AccountHash;
                    if (_store.Owner is { } refreshedOwner && claimedAccount != refreshedOwner) return;
                    if (plan?.IsNightPlan == true && snapshot.State == SessionState.Idle && serverNow is null)
                    {
                        serverNow = await ServerNowAsync(ct).ConfigureAwait(false);
                        if (IsForeign()) return;
                        snapshot = _controller.Snapshot;
                        plan = _controller.Plan;
                        claimedAccount = plan?.AccountHash;
                    }

                    blocker = StartSchedulePolicy.EvaluateStart(now, zone, snapshot, plan, serverNow);
                    if (blocker == StartScheduleBlocker.SignInNeeded ||
                        (_store.Owner is not null && claimedAccount is null))
                    {
                        _waitingSignInKey = due.ReadyKey;
                        return;
                    }

                    lock (_stateGate)
                    {
                        ownerPending = _ownerStartPending != 0;
                    }

                    if (blocker == StartScheduleBlocker.None && ownerPending)
                    {
                        _store.TryMarkHandled(due.ReadyKey);
                        (config, runtime) = _store.Snapshot();
                        PublishIfChanged(config, runtime, now);
                        return;
                    }
                }

                if (blocker == StartScheduleBlocker.None)
                {
                    var claim = new ActiveUnusedSchedule
                    {
                        OccurrenceReadyAt = due.ReadyKey,
                        UnusedMinutes = config.UnusedMinutes,
                        WantedAt = due.ReadyAt.ToString("O", CultureInfo.InvariantCulture)
                    };
                    if (!_store.TryClaim(due.ReadyKey, claim))
                    {
                        _log("warn", "schedule start skipped: schedule state could not be saved");
                        return;
                    }

                    (config, runtime) = _store.Snapshot();
                    PublishIfChanged(config, runtime, now);
                    // The Mac may have slept since the look at the clock, or the owner acted.
                    if (_clock.UtcNow > due.GraceEndsAt)
                    {
                        ReleaseClaim(due.ReadyKey);
                        await NotifyAsync(
                            "scheduleMissed",
                            "Scheduled start missed",
                            "The time passed before Antcloud could start your PC, so it was not started.",
                            ct).ConfigureAwait(false);
                        return;
                    }

                    var currentPlan = _controller.Plan;
                    if (_store.Owner is not null && currentPlan?.AccountHash is null &&
                        decision == Interlocked.Read(ref _decisionVersion))
                    {
                        _store.DeferClaim(due.ReadyKey);
                        _waitingSignInKey = due.ReadyKey;
                        return;
                    }

                    if (_controller.Snapshot.State != SessionState.Idle ||
                        currentPlan is null || currentPlan.AccountHash != claimedAccount || IsForeign() ||
                        decision != Interlocked.Read(ref _decisionVersion))
                    {
                        ReleaseClaim(due.ReadyKey);
                        return;
                    }

                    try
                    {
                        _log("info", "schedule start at " + due.StartAt.ToString("O", CultureInfo.InvariantCulture));
                        await _start(claimedAccount, ct).ConfigureAwait(false);
                        var afterStart = _controller.Snapshot;
                        if (afterStart.State == SessionState.Ready && afterStart.ReconnectOffered)
                        {
                            // An existing PC was adopted, not started by the timer: it gets no unused timer.
                            _log("info", "schedule start adopted an existing PC; no unused timer");
                            ReleaseClaim(due.ReadyKey);
                        }
                    }
                    catch (OperationCanceledException) when (ct.IsCancellationRequested)
                    {
                        ReleaseClaim(due.ReadyKey);
                        throw;
                    }
                    catch (Exception ex)
                    {
                        _log("warn", "schedule start failed: " + ex.Message);
                        ReleaseClaim(due.ReadyKey);
                    }

                    return;
                }

                if (blocker == StartScheduleBlocker.SessionRunning &&
                    snapshot.State is SessionState.Cooldown or SessionState.Error)
                {
                    // The PC is still closing. The next tick tries again inside the grace time.
                    return;
                }

                _store.TryMarkHandled(due.ReadyKey);
                (config, runtime) = _store.Snapshot();
                PublishIfChanged(config, runtime, now);
                if (blocker == StartScheduleBlocker.NotEnoughTime)
                {
                    await NotifyAsync(
                        "scheduleSkipped",
                        "Scheduled start skipped",
                        "There are fewer than 30 minutes left, so your PC was not started.",
                        ct).ConfigureAwait(false);
                }
                else if (blocker == StartScheduleBlocker.NightPlanWindow)
                {
                    await NotifyAsync(
                        "scheduleSkipped",
                        "Scheduled start skipped",
                        "Your night plan closes in less than 30 minutes, so your PC was not started.",
                        ct).ConfigureAwait(false);
                }

                return;
            }

            var missed = lastTick is { } since
                ? StartSchedulePolicy.FindMissedBetween(
                    config, since, now, zone, runtime.HandledReadyAt, runtime.SkippedReadyAt)
                : StartSchedulePolicy.FindMissed(
                    config, now, zone, runtime.HandledReadyAt, runtime.SkippedReadyAt);
            if (missed is not null)
            {
                _store.TryMarkHandled(missed.ReadyKey);
                (config, runtime) = _store.Snapshot();
                PublishIfChanged(config, runtime, now);
                if (lastTick is not null)
                {
                    await NotifyAsync(
                        "scheduleMissed",
                        "Scheduled start missed",
                        "The time passed before Antcloud could start your PC, so it was not started.",
                        ct).ConfigureAwait(false);
                }
            }
        }
        finally
        {
            _lastTickAt = now;
            PublishIfChanged();
        }
    }

    private async Task<DateTimeOffset?> ServerNowAsync(CancellationToken ct)
    {
        if (_serverTime is null)
        {
            return null;
        }

        try
        {
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
            limit.CancelAfter(TimeSpan.FromSeconds(10));
            return await _serverTime(limit.Token).ConfigureAwait(false);
        }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            _log("warn", "server time not known, using this Mac's: " + ex.Message);
            return null;
        }
    }

    private void ReleaseClaim(string readyKey)
    {
        var (_, runtime) = _store.Snapshot();
        if (runtime.ActiveUnused is { } active &&
            string.Equals(active.OccurrenceReadyAt, readyKey, StringComparison.Ordinal) &&
            active.ReadyAt is null)
        {
            _store.SetActiveUnused(null);
        }
    }

    private async Task HandleActiveUnusedAsync(
        ActiveUnusedSchedule active,
        SessionSnapshot snapshot,
        DateTimeOffset now,
        long decision,
        CancellationToken ct)
    {
        if (decision != Interlocked.Read(ref _decisionVersion))
        {
            return;
        }

        if (active.StopPending)
        {
            // The cooldown ends on a timer, even if the PC is still on.
            if (snapshot.State == SessionState.Idle && _controller.HasRecordedVm)
            {
                if (_store.Owner is { } owner && _controller.Plan?.AccountHash != owner) return;
                await WarnStopFailedAsync(active, ct).ConfigureAwait(false);
                if (decision != Interlocked.Read(ref _decisionVersion)) return;
                await _controller.TryOfferReconnectAsync(ct).ConfigureAwait(false);
                if (decision != Interlocked.Read(ref _decisionVersion)) return;
                if (!_controller.HasRecordedVm) _store.SetActiveUnused(null);
                return;
            }

            if (snapshot.State is SessionState.Cooldown or SessionState.LoggedOut || snapshot.ReconnectOffered)
            {
                await WarnStopFailedAsync(active, ct).ConfigureAwait(false);
                return;
            }

            if (active.ReadyAt is not null && IsUnused(snapshot, active))
            {
                await StopUnusedAsync(active, decision, ct).ConfigureAwait(false);
                return;
            }
        }

        if (active.ReadyAt is null)
        {
            if (snapshot.State is SessionState.Starting or SessionState.Booting)
            {
                if (WaitingForPc(snapshot) && WaitedTooLong(active, now))
                {
                    await GiveUpWaitingAsync(active, decision, ct).ConfigureAwait(false);
                }

                return;
            }

            if (snapshot.State != SessionState.Ready)
            {
                _store.SetActiveUnused(null);
                return;
            }

            if (snapshot.ReconnectOffered)
            {
                // The service answered late that a PC is on already. The timer did not start
                // that one, so it neither keeps it on nor turns it off.
                _log("info", "schedule start found an existing PC; no unused timer");
                _store.SetActiveUnused(null);
                return;
            }

            active.ReadyAt = now.ToString("O", CultureInfo.InvariantCulture);
            // "Unused" counts from the time the owner picked, however early the PC was ready.
            var from = DateTimeOffset.TryParse(
                active.WantedAt, CultureInfo.InvariantCulture, DateTimeStyles.None, out var wanted) && wanted > now
                ? wanted
                : now;
            var offAt = from.AddMinutes(active.UnusedMinutes);
            active.OffAt = offAt.ToString("O", CultureInfo.InvariantCulture);
            active.WarnAt = offAt.AddMinutes(-StartSchedulePolicy.WarnMinutes)
                .ToString("O", CultureInfo.InvariantCulture);
            active.Warned = false;
            var initialized = _store.UpdateActiveUnused(active);
            if (initialized is null)
            {
                return;
            }

            if (!initialized.Value)
            {
                _log("warn", "schedule unused timer could not be saved");
            }
        }
        else if (!IsUnused(snapshot, active))
        {
            // Connecting/Streaming means the owner used it; KeepAlive is a chosen keep unless the timer did it;
            // Cooldown/Idle/LoggedOut means it is off; a new Starting is the owner's own start.
            _store.SetActiveUnused(null);
            return;
        }

        if (decision != Interlocked.Read(ref _decisionVersion))
        {
            return;
        }

        if (snapshot.State == SessionState.Ready && _keepOn is not null)
        {
            active.Held = true;
            if (_store.UpdateActiveUnused(active) is null)
            {
                return;
            }

            try
            {
                await _keepOn(ct).ConfigureAwait(false);
                _log("info", "schedule keeps the PC on until " + active.OffAt);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex)
            {
                // Still Ready: the next tick tries again.
                _log("warn", "schedule could not keep the PC on: " + ex.Message);
            }

            if (decision != Interlocked.Read(ref _decisionVersion))
            {
                return;
            }
        }

        if (!DateTimeOffset.TryParse(active.WarnAt, CultureInfo.InvariantCulture, DateTimeStyles.None, out var warnAt) ||
            !DateTimeOffset.TryParse(active.OffAt, CultureInfo.InvariantCulture, DateTimeStyles.None, out var offAtValue))
        {
            return;
        }

        if (now >= offAtValue && !active.Warned && !active.Extended)
        {
            // The Mac slept through the warning. The owner may be opening it to play: warn first, then wait.
            // Only once: without permission for notices it could otherwise stay on for ever.
            offAtValue = now.AddMinutes(StartSchedulePolicy.WarnMinutes);
            active.OffAt = offAtValue.ToString("O", CultureInfo.InvariantCulture);
            active.Extended = true;
            if (_store.UpdateActiveUnused(active) is null)
            {
                return;
            }
        }

        if (now >= offAtValue)
        {
            if (decision != Interlocked.Read(ref _decisionVersion))
            {
                return;
            }

            if (!IsUnused(_controller.Snapshot, active))
            {
                // Somebody connected while this look was under way.
                _store.SetActiveUnused(null);
                return;
            }

            await StopUnusedAsync(active, decision, ct).ConfigureAwait(false);
            return;
        }

        if (!active.Warned && now >= warnAt)
        {
            if (decision != Interlocked.Read(ref _decisionVersion))
            {
                return;
            }

            var minutes = Math.Max(1, (int)Math.Ceiling((offAtValue - now).TotalMinutes));
            var shown = await NotifyAsync(
                "scheduleOffSoon",
                "Your PC turns off soon",
                $"It turns off in {minutes} {(minutes == 1 ? "minute" : "minutes")} unless you connect.",
                ct).ConfigureAwait(false);
            if (decision != Interlocked.Read(ref _decisionVersion))
            {
                return;
            }

            if (!shown)
            {
                // Tried again at the next look, until the time is over.
                return;
            }

            active.Warned = true;
            var warned = _store.UpdateActiveUnused(active);
            if (warned is false)
            {
                _log("warn", "schedule unused timer could not be saved");
            }
        }
    }

    private static bool IsUnused(SessionSnapshot snapshot, ActiveUnusedSchedule active) =>
        snapshot.State is SessionState.Ready or SessionState.Error ||
        (snapshot.State == SessionState.KeepAlive && active.Held);

    /// <summary>Everything was full, and by now the PC would be off again for not being used.</summary>
    private static bool WaitedTooLong(ActiveUnusedSchedule active, DateTimeOffset now) =>
        DateTimeOffset.TryParse(
            active.WantedAt, CultureInfo.InvariantCulture, DateTimeStyles.None, out var wanted) &&
        now >= wanted.AddMinutes(Math.Max(active.UnusedMinutes, StartSchedulePolicy.GraceMinutes));

    // A numbered place is still a wait. The number goes away when boot begins.
    private static bool WaitingForPc(SessionSnapshot snapshot) =>
        snapshot.State == SessionState.Starting ||
        snapshot is { State: SessionState.Booting, QueuePosition: > 0 };

    private async Task GiveUpWaitingAsync(ActiveUnusedSchedule active, long decision, CancellationToken ct)
    {
        if (decision != Interlocked.Read(ref _decisionVersion) ||
            !WaitingForPc(_controller.Snapshot))
        {
            return;
        }

        if (!await StopUnusedAsync(active, decision, ct).ConfigureAwait(false)) return;

        _log("info", "schedule stopped waiting for a free PC");
        await NotifyAsync(
            "scheduleSkipped",
            "No PC was free",
            "Every PC was taken at the time you picked, so Antcloud stopped waiting.",
            ct).ConfigureAwait(false);
    }

    private async Task<bool> StopUnusedAsync(ActiveUnusedSchedule active, long decision, CancellationToken ct)
    {
        // Checking link files can take time. Check the owner's decision last.
        if (Busy?.Invoke() == true)
        {
            return false;
        }

        var current = _controller.Snapshot;
        if (decision != Interlocked.Read(ref _decisionVersion) || current.ReconnectOffered ||
            !(active.ReadyAt is null ? WaitingForPc(current) : IsUnused(current, active)))
        {
            return false;
        }

        StopResult result = default;
        try
        {
            result = await _stop(ct).ConfigureAwait(false);
        }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            _log("warn", "schedule unused stop failed: " + ex.Message);
        }

        if (decision != Interlocked.Read(ref _decisionVersion)) return false;
        if (result.Sent || result.Cancelled)
        {
            _store.SetActiveUnused(null);
            return true;
        }

        if (!active.StopPending)
        {
            active.StopPending = true;
            if (_store.UpdateActiveUnused(active) is null) return false;
        }

        await WarnStopFailedAsync(active, ct).ConfigureAwait(false);
        return false;
    }

    private async Task WarnStopFailedAsync(ActiveUnusedSchedule active, CancellationToken ct)
    {
        if (!active.StopNoticeShown && await NotifyAsync(
            "scheduleStopFailed",
            "Your PC may still be on",
            "Antcloud could not reach it to turn it off. Open Antcloud to check.",
            ct).ConfigureAwait(false))
        {
            active.StopNoticeShown = true;
            _store.UpdateActiveUnused(active);
        }
    }

    private async Task<bool> NotifyAsync(string kind, string title, string body, CancellationToken ct)
    {
        try
        {
            var shown = await _shell.NotifyAsync(kind, title, body, ct).ConfigureAwait(false);
            if (!shown)
            {
                _log("warn", "schedule notice was not shown: " + kind);
            }

            return shown;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            return false;
        }
        catch (Exception ex)
        {
            _log("warn", "schedule notice failed: " + ex.Message);
            return false;
        }
    }

    private void PublishIfChanged()
    {
        var (config, runtime) = _store.Snapshot();
        PublishIfChanged(config, runtime, _clock.UtcNow);
    }

    private void PublishIfChanged(StartSchedule config, ScheduleRuntime runtime, DateTimeOffset now)
    {
        var state = IsForeign() ? new UiScheduleState() : BuildState(config, runtime, now, CurrentZone());
        var json = JsonSerializer.Serialize(state, HostJson.Options);
        if (string.Equals(json, _lastPublished, StringComparison.Ordinal))
        {
            return;
        }

        _lastPublished = json;
        _sink.Emit("schedule.changed", state);
    }

    private UiScheduleState BuildState(
        StartSchedule config, ScheduleRuntime runtime, DateTimeOffset now, TimeZoneInfo zone)
    {
        var next = StartSchedulePolicy.FindNextEligible(
            config, now, zone, runtime.HandledReadyAt, runtime.SkippedReadyAt);
        return new UiScheduleState
        {
            Enabled = config.Enabled,
            Mode = config.Mode,
            Time = config.Time,
            Date = config.Date,
            Days = config.Days.ToArray(),
            LeadMinutes = config.LeadMinutes,
            UnusedMinutes = config.UnusedMinutes,
            NextStartAt = next?.StartAt.ToString("O", CultureInfo.InvariantCulture),
            NextReadyAt = next?.ReadyAt.ToString("O", CultureInfo.InvariantCulture),
            StartedByTimer = runtime.ActiveUnused is not null
        };
    }
}
