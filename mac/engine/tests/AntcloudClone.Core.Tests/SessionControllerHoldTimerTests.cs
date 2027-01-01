using System.Reflection;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

public class SessionControllerHoldTimerTests
{
    private static readonly StreamSettings Settings = StreamSettings.Default;
    private static readonly DateTimeOffset InitialNow = new(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);

    private sealed class ManualClock : IClock
    {
        private readonly object _gate = new();
        private readonly List<PendingDelay> _pending = new();
        private DateTimeOffset _now = InitialNow;
        private long _nextSequence;

        private sealed record PendingDelay(
            long Sequence,
            DateTimeOffset DueAt,
            TaskCompletionSource Completion,
            bool IsTracked);

        public DateTimeOffset UtcNow
        {
            get
            {
                lock (_gate)
                {
                    return _now;
                }
            }
        }

        public DateTimeOffset? PendingDueAt
        {
            get
            {
                lock (_gate)
                {
                    PendingDelay? earliest = null;
                    foreach (var pending in _pending)
                    {
                        if (!pending.IsTracked)
                        {
                            continue;
                        }

                        if (earliest is null ||
                            pending.DueAt < earliest.DueAt ||
                            (pending.DueAt == earliest.DueAt && pending.Sequence < earliest.Sequence))
                        {
                            earliest = pending;
                        }
                    }

                    return earliest?.DueAt;
                }
            }
        }

        public Task DelayAsync(TimeSpan delay, CancellationToken ct = default)
        {
            var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            PendingDelay pending;
            lock (_gate)
            {
                if (ct.IsCancellationRequested)
                {
                    completion.TrySetCanceled(ct);
                    return completion.Task;
                }

                pending = new PendingDelay(
                    ++_nextSequence,
                    _now + delay,
                    completion,
                    ct.CanBeCanceled);
                _pending.Add(pending);
            }

            return WaitForDelayAsync(pending, ct);
        }

        private async Task WaitForDelayAsync(PendingDelay pending, CancellationToken ct)
        {
            using var registration = ct.Register(() => pending.Completion.TrySetCanceled(ct));
            try
            {
                await pending.Completion.Task.ConfigureAwait(false);
            }
            finally
            {
                lock (_gate)
                {
                    _pending.RemoveAll(candidate => ReferenceEquals(candidate, pending));
                }
            }
        }

        public void AdvanceMinutes(int minutes) => Advance(TimeSpan.FromMinutes(minutes));

        public void Advance(TimeSpan by)
        {
            TaskCompletionSource[] completions;
            lock (_gate)
            {
                _now += by;
                var due = new List<PendingDelay>();
                foreach (var pending in _pending)
                {
                    if (_now >= pending.DueAt)
                    {
                        due.Add(pending);
                    }
                }

                due.Sort((left, right) =>
                {
                    var byDueAt = left.DueAt.CompareTo(right.DueAt);
                    return byDueAt != 0 ? byDueAt : left.Sequence.CompareTo(right.Sequence);
                });

                completions = new TaskCompletionSource[due.Count];
                for (var index = 0; index < due.Count; index++)
                {
                    completions[index] = due[index].Completion;
                    _pending.Remove(due[index]);
                }
            }

            foreach (var completion in completions)
            {
                completion.TrySetResult();
            }
        }
    }

    private sealed record Harness(
        SessionController Controller,
        FakeAntcloudApi Api,
        FakeSocketSession Socket,
        FakeClientLauncher Launcher,
        ManualClock Clock,
        FakeClientProcess Adopted);

    private static async Task<Harness> CreateLoggedInAsync()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var adopted = new FakeClientProcess();
        adopted.SetVisible(false);
        launcher.AttachResult = adopted;
        var clock = new ManualClock();
        var controller = new SessionController(
            api,
            socket,
            launcher,
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions
            {
                PinFactory = () => 1234,
                KeepAliveHeartbeatInterval = TimeSpan.FromHours(1)
            });

        await controller.LoginWithRefreshAsync();
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        return new Harness(controller, api, socket, launcher, clock, adopted);
    }

    private static async Task<Harness> CreateHeldAsync()
    {
        var harness = await CreateLoggedInAsync();
        Assert.True(await harness.Controller.AdoptRunningClientAsync());
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
        Assert.False(string.IsNullOrWhiteSpace(harness.Controller.Snapshot.VmIp));
        return harness;
    }

    [Fact]
    public async Task SetHoldTimer_schedules_from_now_only_in_keepalive_and_replaces_existing()
    {
        var harness = await CreateLoggedInAsync();

        Assert.Throws<ArgumentOutOfRangeException>(() => harness.Controller.SetHoldTimer(-1));
        Assert.Throws<ArgumentOutOfRangeException>(() => harness.Controller.SetHoldTimer(1441));

        harness.Controller.SetHoldTimer(10);
        Assert.Null(harness.Controller.HoldStopAt);
        Assert.Null(harness.Clock.PendingDueAt);

        Assert.True(await harness.Controller.AdoptRunningClientAsync());
        harness.Clock.AdvanceMinutes(2);
        harness.Controller.SetHoldTimer(5);
        var firstDue = harness.Clock.UtcNow.AddMinutes(5);
        Assert.Equal(firstDue, harness.Controller.HoldStopAt);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt == firstDue);

        harness.Clock.AdvanceMinutes(2);
        harness.Controller.SetHoldTimer(5);
        var secondDue = harness.Clock.UtcNow.AddMinutes(5);
        Assert.Equal(secondDue, harness.Controller.HoldStopAt);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt == secondDue);

        harness.Clock.AdvanceMinutes(3);
        await Task.Delay(25);
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
        Assert.Equal(secondDue, harness.Controller.HoldStopAt);

        harness.Clock.AdvanceMinutes(2);
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Cooldown);
        Assert.Null(harness.Controller.HoldStopAt);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task The_address_of_the_pc_coming_later_keeps_the_timer()
    {
        var harness = await CreateLoggedInAsync();
        var address = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        harness.Api.GetVmIpGate = address;
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings, KeepAlive = true });
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);
        Assert.Null(harness.Controller.Snapshot.VmIp);
        harness.Controller.SetHoldTimer(5);
        var due = harness.Clock.UtcNow.AddMinutes(5);
        Assert.Equal(due, harness.Controller.HoldStopAt);

        address.SetResult();
        await Wait.UntilAsync(() => harness.Controller.Snapshot.VmIp is not null);

        Assert.Equal(due, harness.Controller.HoldStopAt);
        harness.Clock.AdvanceMinutes(5);
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Cooldown);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task A_start_that_is_ignored_keeps_the_timer()
    {
        var harness = await CreateHeldAsync();
        harness.Socket.RaiseDisconnected("no internet");
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
        harness.Controller.SetHoldTimer(5);
        var due = harness.Controller.HoldStopAt;
        Assert.NotNull(due);

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
        Assert.Equal(due, harness.Controller.HoldStopAt);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task An_ignored_start_does_not_round_the_deadline_up()
    {
        var harness = await CreateHeldAsync();
        harness.Socket.RaiseDisconnected("no internet");
        harness.Controller.SetHoldTimer(5);
        var due = harness.Clock.UtcNow.AddMinutes(5);
        harness.Controller.Diagnostic += (_, message) =>
        {
            if (message == "start ignored; the PC is already kept on")
            {
                harness.Clock.Advance(TimeSpan.FromSeconds(45));
            }
        };

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(due, harness.Controller.HoldStopAt);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task A_new_timer_during_an_ignored_start_replaces_the_old_one()
    {
        var harness = await CreateHeldAsync();
        await harness.Socket.DisconnectAsync();
        harness.Controller.SetHoldTimer(5);
        var due = harness.Clock.UtcNow.AddMinutes(30);
        harness.Controller.Diagnostic += (_, message) =>
        {
            if (message == "start ignored; the PC is already kept on")
            {
                harness.Controller.SetHoldTimer(30);
            }
        };

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(due, harness.Controller.HoldStopAt);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt == due);
        harness.Clock.AdvanceMinutes(30);
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Cooldown);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task Zero_cancels_timer_without_stopping_the_held_vm()
    {
        var harness = await CreateHeldAsync();
        harness.Controller.SetHoldTimer(1);
        var due = harness.Clock.UtcNow.AddMinutes(1);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt == due);

        harness.Controller.SetHoldTimer(0);

        Assert.Null(harness.Controller.HoldStopAt);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt is null);
        harness.Clock.AdvanceMinutes(2);
        await Task.Delay(25);

        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
        Assert.True(harness.Socket.IsConnected);
        Assert.False(harness.Adopted.Killed);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task Manual_stop_logout_and_shutdown_cancel_the_timer()
    {
        var manual = await CreateHeldAsync();
        manual.Controller.SetHoldTimer(5);
        await Wait.UntilAsync(() => manual.Clock.PendingDueAt is not null);
        await manual.Controller.StopAsync();
        Assert.Null(manual.Controller.HoldStopAt);
        Assert.Equal(SessionState.Cooldown, manual.Controller.Snapshot.State);
        await Wait.UntilAsync(() => manual.Clock.PendingDueAt is null);
        manual.Clock.AdvanceMinutes(10);
        await Task.Delay(25);
        Assert.Equal("stopped", manual.Controller.LastStopReason);
        manual.Controller.Shutdown();

        var logout = await CreateHeldAsync();
        logout.Controller.SetHoldTimer(5);
        await Wait.UntilAsync(() => logout.Clock.PendingDueAt is not null);
        await logout.Controller.LogoutAsync();
        Assert.Null(logout.Controller.HoldStopAt);
        Assert.Equal(SessionState.LoggedOut, logout.Controller.Snapshot.State);
        await Wait.UntilAsync(() => logout.Clock.PendingDueAt is null);
        logout.Clock.AdvanceMinutes(10);
        await Task.Delay(25);
        Assert.Equal(SessionState.LoggedOut, logout.Controller.Snapshot.State);
        logout.Controller.Shutdown();

        var shutdown = await CreateHeldAsync();
        shutdown.Controller.SetHoldTimer(5);
        await Wait.UntilAsync(() => shutdown.Clock.PendingDueAt is not null);
        shutdown.Controller.Shutdown();
        Assert.Null(shutdown.Controller.HoldStopAt);
        await Wait.UntilAsync(() => shutdown.Clock.PendingDueAt is null);
        shutdown.Clock.AdvanceMinutes(10);
        await Task.Delay(25);
        Assert.Equal(SessionState.KeepAlive, shutdown.Controller.Snapshot.State);
        Assert.Null(shutdown.Controller.LastStopReason);
    }

    [Fact]
    public async Task Expiry_invokes_the_real_user_requested_stop_for_the_held_vm()
    {
        var harness = await CreateHeldAsync();
        harness.Controller.SetHoldTimer(1);
        var due = harness.Clock.UtcNow.AddMinutes(1);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt == due);

        harness.Clock.AdvanceMinutes(1);

        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Cooldown);
        Assert.Null(harness.Controller.HoldStopAt);
        Assert.Equal("stopped", harness.Controller.LastStopReason);
        Assert.False(harness.Socket.IsConnected);
        Assert.True(harness.Adopted.Killed);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task Connect_from_keepalive_cancels_timer_and_never_stops_the_resumed_stream()
    {
        var harness = await CreateHeldAsync();
        harness.Controller.SetHoldTimer(5);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt is not null);

        await harness.Controller.ConnectAsync(Settings);

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Null(harness.Controller.HoldStopAt);
        Assert.True(harness.Adopted.Visible);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt is null);

        harness.Clock.AdvanceMinutes(10);
        await Task.Delay(25);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.True(harness.Socket.IsConnected);
        Assert.False(harness.Adopted.Killed);
        Assert.Null(harness.Controller.LastStopReason);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task Start_from_keepalive_cancels_timer_and_never_stops_the_new_activity()
    {
        var harness = await CreateHeldAsync();
        harness.Controller.SetHoldTimer(5);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt is not null);

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Ready, harness.Controller.Snapshot.State);
        Assert.Null(harness.Controller.HoldStopAt);
        Assert.False(harness.Adopted.Killed);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt is null);

        harness.Clock.AdvanceMinutes(10);
        await Task.Delay(25);
        Assert.Equal(SessionState.Ready, harness.Controller.Snapshot.State);
        Assert.True(harness.Socket.IsConnected);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task Expired_stop_claim_wins_the_race_against_connect()
    {
        var harness = await CreateHeldAsync();
        harness.Controller.SetHoldTimer(1);
        var due = harness.Clock.UtcNow.AddMinutes(1);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt == due);
        Task? racedConnect = null;
        harness.Controller.Diagnostic += (_, message) =>
        {
            if (message == "keepalive auto-stop timer expired")
            {
                racedConnect = harness.Controller.ConnectAsync(Settings);
            }
        };

        harness.Clock.AdvanceMinutes(1);

        await Wait.UntilAsync(() => racedConnect is not null);
        await racedConnect!;
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Cooldown);
        Assert.Null(harness.Controller.HoldStopAt);
        Assert.False(harness.Adopted.Visible);
        Assert.True(harness.Adopted.Killed);
        Assert.False(harness.Socket.IsConnected);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task Expiry_handles_a_stop_failure_safely()
    {
        var harness = await CreateHeldAsync();
        harness.Controller.SetHoldTimer(1);
        var due = harness.Clock.UtcNow.AddMinutes(1);
        await Wait.UntilAsync(() => harness.Clock.PendingDueAt == due);
        var diagnosticGate = new object();
        var diagnostics = new List<string>();
        harness.Controller.Diagnostic += (_, message) =>
        {
            lock (diagnosticGate)
            {
                diagnostics.Add(message);
            }
        };
        var listenerThrew = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        harness.Controller.SnapshotChanged += (_, snapshot) =>
        {
            if (snapshot.State == SessionState.Cooldown)
            {
                listenerThrew.TrySetResult();
                throw new InvalidOperationException("listener failed");
            }
        };

        harness.Clock.AdvanceMinutes(1);

        await listenerThrew.Task.WaitAsync(TimeSpan.FromSeconds(3));
        await Wait.UntilAsync(() =>
        {
            lock (diagnosticGate)
            {
                return diagnostics.Any(message =>
                    message.Contains("keepalive auto-stop failed: listener failed", StringComparison.Ordinal));
            }
        });
        Assert.Null(harness.Controller.HoldStopAt);
        Assert.Equal(SessionState.Cooldown, harness.Controller.Snapshot.State);
        harness.Controller.Shutdown();
    }

    [Fact]
    public async Task Stale_heartbeat_stop_does_not_dispose_a_newer_timer()
    {
        var harness = await CreateHeldAsync();
        var flags = BindingFlags.Instance | BindingFlags.NonPublic;
        var start = typeof(SessionController).GetMethod("StartKeepAliveHeartbeat", flags)!;
        var field = typeof(SessionController).GetField("_keepAliveTimer", flags)!;
        var heartbeat = typeof(SessionController).GetMethod("KeepAliveHeartbeatAsync", flags)!;
        var stale = Assert.IsType<Timer>(field.GetValue(harness.Controller));

        // Install a newer timer, then let the stale callback run its stop path.
        start.Invoke(harness.Controller, null);
        var newer = Assert.IsType<Timer>(field.GetValue(harness.Controller));
        Assert.NotSame(stale, newer);

        await harness.Socket.DisconnectAsync();
        var task = (Task)heartbeat.Invoke(harness.Controller, new object?[] { stale })!;
        await task;

        Assert.Same(newer, field.GetValue(harness.Controller));
        harness.Controller.Shutdown();
    }
}
