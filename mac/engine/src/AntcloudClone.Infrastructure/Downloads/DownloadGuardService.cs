using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Infrastructure.Downloads;

public sealed record UiDownloadsStatus(
    bool Armed,
    string Phase,
    string Helper,
    string Steam,
    string Epic,
    int? QuietLeftSec,
    string? TurnOffAt,
    string? Reason);

/// <summary>
/// Watches Steam and Epic downloads while the PC is on and turns it off through
/// the normal stop after 5 quiet minutes, with a 2-minute warning first. Any
/// unclear answer, use of the PC, or our own upload keeps the PC on.
/// </summary>
public sealed class DownloadGuardService : IDisposable
{
    private static readonly UiDownloadsStatus OffStatus =
        new(false, "off", "unknown", "unknown", "unknown", null, null, null);

    private readonly IDownloadLink _link;
    private readonly ISessionController _controller;
    private readonly INativeShell _shell;
    private readonly IClock _clock;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private CancellationTokenSource? _loopCts;
    private bool _disposed;
    private SessionState _state;
    private bool _armed;
    private string _phase = "off";
    private string _helper = "unknown";
    private string _steam = "unknown";
    private string _epic = "unknown";
    private string? _reason;
    private bool _sawDownload;
    private DateTimeOffset? _quietSince;
    private DateTimeOffset? _turnOffAt;
    private DateTimeOffset? _lastPollAt;
    private DateTimeOffset? _lastStreamInputAt;
    private int _generation;
    private bool _stopCommitted;
    private UiDownloadsStatus _published = OffStatus;

    public DownloadGuardService(
        IDownloadLink link,
        ISessionController controller,
        INativeShell shell,
        IClock clock,
        Action<string>? log = null,
        SessionState initialState = SessionState.LoggedOut)
    {
        _link = link ?? throw new ArgumentNullException(nameof(link));
        _controller = controller ?? throw new ArgumentNullException(nameof(controller));
        _shell = shell ?? throw new ArgumentNullException(nameof(shell));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _log = log;
        _state = initialState;
    }

    internal TimeSpan PollInterval { get; set; } = TimeSpan.FromSeconds(15);
    internal TimeSpan QuietFor { get; set; } = TimeSpan.FromMinutes(5);
    internal TimeSpan InputIdleFor { get; set; } = TimeSpan.FromMinutes(10);
    internal TimeSpan AskFor { get; set; } = TimeSpan.FromMinutes(2);
    internal TimeSpan GapTolerance { get; set; } = TimeSpan.FromSeconds(45);
    internal TimeSpan FetchTimeout { get; set; } = TimeSpan.FromSeconds(5);
    internal bool AutoPoll { get; set; } = true;
    internal Func<DateTimeOffset>? StreamInputLast { get; set; }

    /// <summary>True while one of our own uploads runs; the PC must stay on then.</summary>
    public Func<bool>? UploadBusy { get; set; }
    internal Func<bool>? GpuBusy { get; set; }

    public event EventHandler<UiDownloadsStatus>? Changed;

    public UiDownloadsStatus Current
    {
        get
        {
            lock (_gate)
            {
                return BuildLocked();
            }
        }
    }

    /// <summary>Somebody used a key, mouse or controller in the stream window.</summary>
    public void NoteInput(DateTimeOffset at)
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            var now = _clock.UtcNow;
            if (at > now.AddMinutes(1))
            {
                at = now;
            }

            if (_lastStreamInputAt is null || at > _lastStreamInputAt)
            {
                _lastStreamInputAt = at;
            }
        }
    }

    public UiDownloadsStatus SetArmed(bool on)
    {
        if (on)
        {
            lock (_gate)
            {
                if (_disposed)
                {
                    throw new ObjectDisposedException(nameof(DownloadGuardService));
                }

                if (_state is not (SessionState.Streaming or SessionState.KeepAlive))
                {
                    throw new NovaBridgeException(
                        "notStreaming", "Start your stream before turning this on.");
                }
            }

            Mutate(() =>
            {
                if (_armed)
                {
                    return;
                }

                _armed = true;
                _phase = "watching";
                _helper = "unknown";
                _steam = "unknown";
                _epic = "unknown";
                _reason = null;
                _sawDownload = false;
                _quietSince = null;
                _turnOffAt = null;
                _lastPollAt = null;
                _generation++;
            });
            StartLoopIfNeeded();
            return Current;
        }

        Disarm(null);
        return Current;
    }

    /// <summary>The owner said "Keep it on": stop this turn-off and turn the switch off.</summary>
    public UiDownloadsStatus Cancel()
    {
        bool changed = false;
        Mutate(() =>
        {
            if (_disposed || _phase == "turningOff" || (!_armed && _phase == "off"))
            {
                return;
            }

            _armed = false;
            _phase = "off";
            _reason = null;
            _helper = "unknown";
            _steam = "unknown";
            _epic = "unknown";
            _quietSince = null;
            _turnOffAt = null;
            _sawDownload = false;
            _generation++;
            changed = true;
        });
        if (changed)
        {
            StopLoop();
        }

        return Current;
    }

    /// <summary>Called with every change of the session.</summary>
    public void OnState(SessionState state)
    {
        bool disarm = false;
        Mutate(() =>
        {
            if (_disposed)
            {
                return;
            }

            // Opening a stream is use, even before the PC receives its first key or mouse move.
            if (_armed && _state != state && state is SessionState.Connecting or SessionState.Streaming)
            {
                _lastStreamInputAt = _clock.UtcNow;
                if (_phase == "ask")
                {
                    _phase = "waiting";
                    _turnOffAt = null;
                }
            }
            _state = state;
            if (IsLive(state))
            {
                return;
            }

            // A committed stop owns the phase until it succeeds or fails.
            if (_phase == "turningOff")
            {
                return;
            }

            if (_armed || _phase != "off")
            {
                _armed = false;
                _phase = "off";
                _reason = _stopCommitted ? "turnedOff" : "sessionEnded";
                _helper = "unknown";
                _steam = "unknown";
                _epic = "unknown";
                _quietSince = null;
                _turnOffAt = null;
                _sawDownload = false;
                _lastPollAt = null;
                _generation++;
                disarm = true;
            }
        });
        if (disarm)
        {
            StopLoop();
        }
    }

    /// <summary>One look at the helper and the clock. The background loop calls this every 15 s.</summary>
    internal async Task PollAsync(CancellationToken ct = default)
    {
        int gen;
        SessionState state;
        DateTimeOffset now;
        bool gap;
        lock (_gate)
        {
            if (_disposed || !_armed || _phase == "turningOff")
            {
                return;
            }

            gen = _generation;
            state = _state;
            now = _clock.UtcNow;
            gap = _lastPollAt is { } last && now - last > GapTolerance;
            _lastPollAt = now;
        }

        if (!IsLive(state))
        {
            Disarm("sessionEnded", gen);
            return;
        }

        if (gap && !AfterGap(gen))
        {
            return;
        }

        if (!_link.IsConnected)
        {
            ApplyBlocked(gen, "linkOff", "unknown", "unknown", "unknown");
            return;
        }

        DownloadAnswer answer;
        using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            timeout.CancelAfter(FetchTimeout);
            try
            {
                answer = await _link.GetAsync(timeout.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                ApplyBlocked(gen, "unknown", "unknown", "unknown", "unknown");
                return;
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception ex)
            {
                _log?.Invoke("downloads check: " + ex.Message);
                ApplyBlocked(gen, "unknown", "unknown", "unknown", "unknown");
                return;
            }
        }

        // The Mac may have slept while it asked. The answer is from before that.
        var asked = now;
        now = _clock.UtcNow;
        if (now - asked > GapTolerance)
        {
            AfterGap(gen);
            return;
        }

        if (!Still(gen))
        {
            return;
        }

        switch (answer.Status)
        {
            case DownloadFetchStatus.HelperOld:
                ApplyBlocked(gen, "helperOld", "old", "unknown", "unknown");
                return;
            case DownloadFetchStatus.Failed:
                ApplyBlocked(gen, "unknown", "unknown", "unknown", "unknown");
                return;
        }

        var data = answer.Data;
        if (data is null)
        {
            ApplyBlocked(gen, "unknown", "unknown", "unknown", "unknown");
            return;
        }

        var steam = Normalize(data.Steam);
        var epic = Normalize(data.Epic);
        var anyDownload = steam == "downloading" || epic == "downloading";
        var anyUnknown = steam == "unknown" || epic == "unknown";

        if (anyDownload)
        {
            Mutate(() =>
            {
                if (gen != _generation || !_armed || _disposed)
                {
                    return;
                }

                _helper = "ready";
                _steam = steam;
                _epic = epic;
                _sawDownload = true;
                _quietSince = null;
                _turnOffAt = null;
                _phase = "watching";
                _reason = null;
            });
            return;
        }

        if (anyUnknown)
        {
            ApplyBlocked(gen, "unknown", "ready", steam, epic);
            return;
        }

        TimeSpan? inputIdle = null;
        if (data.LastInputSeconds is { } seconds && seconds >= 0)
        {
            inputIdle = TimeSpan.FromSeconds(seconds);
            if (LastStreamInput() is { } at)
            {
                var streamIdle = now - at;
                if (streamIdle < TimeSpan.Zero)
                {
                    streamIdle = TimeSpan.Zero;
                }

                if (streamIdle < inputIdle)
                {
                    inputIdle = streamIdle;
                }
            }
        }

        if (inputIdle is null)
        {
            ApplyBlocked(gen, "unknown", "ready", steam, epic);
            return;
        }

        var idleEnough = inputIdle.Value >= InputIdleFor;
        // Reading the link files can take time. Let input and Cancel through while we wait.
        idleEnough = idleEnough && GpuBusy?.Invoke() != true;
        if (!_link.IsConnected)
        {
            ApplyBlocked(gen, "linkOff", "unknown", "unknown", "unknown");
            return;
        }

        bool stopNow = false;
        bool notifyNow = false;
        Mutate(() =>
        {
            if (gen != _generation || !_armed || _disposed)
            {
                return;
            }

            _helper = "ready";
            _steam = steam;
            _epic = epic;

            if (!_sawDownload)
            {
                _phase = "watching";
                _reason = null;
                _quietSince = null;
                _turnOffAt = null;
                return;
            }

            _quietSince ??= now;
            var quiet = now - _quietSince.Value;
            // Somebody may have used the PC since the idle time was worked out.
            idleEnough = idleEnough && !(LastStreamInput() is { } used && now - used < InputIdleFor);
            var uploadBusy = UploadBusy?.Invoke() == true;
            var uploadReason = uploadBusy && quiet >= QuietFor && idleEnough;
            if (_phase == "ask")
            {
                if (!idleEnough || quiet < QuietFor || uploadBusy)
                {
                    _phase = "waiting";
                    _reason = uploadReason ? "upload" : null;
                    _turnOffAt = null;
                }
                else if (_turnOffAt is { } at && now >= at)
                {
                    // Sleeping right here would make this decision hours old.
                    if (_clock.UtcNow - asked > GapTolerance)
                    {
                        return;
                    }

                    // The one point of no return. Until here "Keep it on", a key press or an upload wins.
                    // "Turned off" is said only once the stop is through.
                    _stopCommitted = true;
                    _phase = "turningOff";
                    _turnOffAt = null;
                    stopNow = true;
                }

                return;
            }

            if (quiet >= QuietFor && idleEnough && !uploadBusy)
            {
                notifyNow = true;
            }
            else
            {
                _phase = "waiting";
                _reason = uploadReason ? "upload" : null;
                _turnOffAt = null;
            }
        });

        if (notifyNow)
        {
            if (!Still(gen))
            {
                return;
            }

            bool accepted;
            try
            {
                accepted = await _shell.NotifyAsync("turnoff", ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception ex)
            {
                _log?.Invoke("downloads alert: " + ex.Message);
                accepted = false;
            }

            if (!Still(gen))
            {
                return;
            }

            Mutate(() =>
            {
                if (gen != _generation || !_armed || _disposed)
                {
                    return;
                }

                if (accepted)
                {
                    _phase = "ask";
                    _turnOffAt = _clock.UtcNow + AskFor;
                    _reason = null;
                }
                else
                {
                    _armed = false;
                    _phase = "blocked";
                    _reason = "notifyFailed";
                    _turnOffAt = null;
                    _quietSince = null;
                    _generation++;
                }
            });
            return;
        }

        if (stopNow)
        {
            try
            {
                var result = await _controller.StopWithResultAsync(CancellationToken.None).ConfigureAwait(false);
                Mutate(() =>
                {
                    if (_disposed || !_armed || gen != _generation)
                    {
                        return;
                    }

                    _armed = false;
                    _turnOffAt = null;
                    _quietSince = null;
                    _stopCommitted = false;
                    _generation++;
                    if (result.Sent)
                    {
                        _phase = "off";
                        _reason = "turnedOff";
                        _sawDownload = false;
                    }
                    else
                    {
                        // The stop never reached the server, so the PC may still be on.
                        _phase = "blocked";
                        _reason = "stopFailed";
                        _helper = "unknown";
                        _steam = "unknown";
                        _epic = "unknown";
                    }
                });
            }
            catch (Exception ex)
            {
                _log?.Invoke("downloads stop: " + ex.Message);
                Mutate(() =>
                {
                    if (_disposed)
                    {
                        return;
                    }

                    _armed = false;
                    _phase = "blocked";
                    _reason = "stopFailed";
                    _helper = "unknown";
                    _steam = "unknown";
                    _epic = "unknown";
                    _turnOffAt = null;
                    _quietSince = null;
                    _stopCommitted = false;
                    _generation++;
                });
            }
            finally
            {
                lock (_gate)
                {
                    _stopCommitted = false;
                }
            }
        }
    }

    /// <summary>
    /// The Mac slept, so nobody watched. An open warning is dropped with the switch, quiet time
    /// starts again. False when the switch is off now.
    /// </summary>
    private bool AfterGap(int gen)
    {
        Mutate(() =>
        {
            if (gen != _generation || !_armed || _disposed)
            {
                return;
            }

            if (_phase == "ask")
            {
                _armed = false;
                _phase = "blocked";
                _reason = "slept";
                _turnOffAt = null;
                _quietSince = null;
                _generation++;
            }
            else if (_quietSince is not null)
            {
                // A period we did not watch is not a quiet period in a row.
                _quietSince = null;
            }
        });
        return Still(gen);
    }

    private DateTimeOffset? LastStreamInput()
    {
        if (StreamInputLast is not null)
        {
            return StreamInputLast();
        }

        lock (_gate)
        {
            return _lastStreamInputAt;
        }
    }

    private void ApplyBlocked(int gen, string reason, string helper, string steam, string epic)
    {
        Mutate(() =>
        {
            if (gen != _generation || !_armed || _disposed)
            {
                return;
            }

            _helper = helper;
            _steam = steam;
            _epic = epic;
            _phase = "blocked";
            _reason = reason;
            _quietSince = null;
            _turnOffAt = null;
        });
    }

    private void Disarm(string? reason, int? expectedGeneration = null)
    {
        bool changed = false;
        Mutate(() =>
        {
            if (expectedGeneration is { } expected && expected != _generation)
            {
                return;
            }

            if (_phase == "turningOff" || (!_armed && _phase == "off"))
            {
                return;
            }

            _armed = false;
            _phase = "off";
            _reason = reason;
            _helper = "unknown";
            _steam = "unknown";
            _epic = "unknown";
            _quietSince = null;
            _turnOffAt = null;
            _sawDownload = false;
            _lastPollAt = null;
            _generation++;
            changed = true;
        });
        if (changed)
        {
            StopLoop();
        }
    }

    private void StartLoopIfNeeded()
    {
        if (!AutoPoll)
        {
            return;
        }

        CancellationTokenSource? cts = null;
        lock (_gate)
        {
            if (_disposed || !_armed || _loopCts is not null)
            {
                return;
            }

            cts = new CancellationTokenSource();
            _loopCts = cts;
        }

        _ = Task.Run(() => PollLoopAsync(cts));
    }

    private async Task PollLoopAsync(CancellationTokenSource cts)
    {
        var ct = cts.Token;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                await PollAsync(ct).ConfigureAwait(false);
                bool armed;
                lock (_gate)
                {
                    armed = _armed && !_disposed;
                }

                if (!armed)
                {
                    break;
                }

                await _clock.DelayAsync(PollInterval, ct).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            _log?.Invoke("downloads loop: " + ex.Message);
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_loopCts, cts))
                {
                    _loopCts = null;
                }
            }

            cts.Dispose();
        }
    }

    private void StopLoop()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            cts = _loopCts;
            _loopCts = null;
        }

        if (cts is not null)
        {
            try
            {
                cts.Cancel();
            }
            catch (ObjectDisposedException)
            {
            }
        }
    }

    private bool Still(int gen)
    {
        lock (_gate)
        {
            return !_disposed && _armed && gen == _generation;
        }
    }

    private static bool IsLive(SessionState state)
        => state is SessionState.Ready or SessionState.Connecting or
            SessionState.Streaming or SessionState.KeepAlive;

    private static string Normalize(string? value)
        => value is "downloading" or "none" or "unknown" ? value : "unknown";

    private void Mutate(Action change)
    {
        UiDownloadsStatus? changed = null;
        lock (_gate)
        {
            change();
            var next = BuildLocked();
            if (next != _published)
            {
                _published = next;
                changed = next;
            }
        }

        if (changed is not null)
        {
            Changed?.Invoke(this, changed);
        }
    }

    private UiDownloadsStatus BuildLocked()
    {
        int? quietLeft = null;
        if (_quietSince is { } since)
        {
            var left = QuietFor - (_clock.UtcNow - since);
            quietLeft = Math.Max(0, (int)Math.Ceiling(left.TotalSeconds));
        }

        return new UiDownloadsStatus(
            _armed,
            _phase,
            _helper,
            _steam,
            _epic,
            quietLeft,
            _turnOffAt?.ToString("O"),
            _reason);
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        StopLoop();
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _armed = false;
            _phase = "off";
            _turnOffAt = null;
            _generation++;
        }
    }
}
