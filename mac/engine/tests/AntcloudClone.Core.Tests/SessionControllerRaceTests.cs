using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>
/// Two things at the same time: a Stop while something else is still waiting for
/// an answer, a server event during a Stop, two actions of the user. The PC costs
/// money, so what the user did last has to win.
/// </summary>
public class SessionControllerRaceTests
{
    private static readonly TimeSpan Soon = TimeSpan.FromSeconds(5);
    private static StreamSettings Settings => SessionSetup.Settings;

    private static TaskCompletionSource Gate() => new(TaskCreationOptions.RunContinuationsAsynchronously);

    [Fact]
    public async Task Cancel_during_refresh_needs_no_answer_or_cooldown()
    {
        var t = await SignedInAsync();
        t.Api.RefreshStarted = Gate();
        t.Api.RefreshGate = Gate();
        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await t.Api.RefreshStarted.Task.WaitAsync(Soon);
        await t.Controller.StopAsync().WaitAsync(Soon);
        t.Api.RefreshGate.SetResult();
        await start.WaitAsync(Soon);
        Assert.Equal(0, t.Socket.ConnectCalls);
        Assert.Equal(SessionState.Idle, t.State);
    }

    [Fact]
    public async Task Cancel_while_the_start_renews_the_sign_in_is_a_cancelled_start()
    {
        var t = await SignedInAsync();
        t.Api.RefreshStarted = Gate();
        t.Api.RefreshGate = Gate();
        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await t.Api.RefreshStarted.Task.WaitAsync(Soon);

        var result = await t.Controller.StopWithResultAsync().WaitAsync(Soon);
        t.Api.RefreshGate.SetResult();
        await start.WaitAsync(Soon);

        Assert.False(result.Sent);
        Assert.True(result.Cancelled);
        Assert.Equal(SessionState.Idle, t.State);
        Assert.Null(t.Controller.Snapshot.Error);
        Assert.Equal(0, t.Socket.ConnectCalls);
    }

    [Fact]
    public async Task Stop_before_the_connection_is_asked_for_is_a_cancelled_start()
    {
        var t = await SignedInAsync();
        t.Socket.ConnectGate = Gate();
        Task<StopResult>? stop = null;
        t.Controller.SnapshotChanged += (_, s) =>
        {
            if (s.State == SessionState.Starting)
            {
                stop ??= t.Controller.StopWithResultAsync();
            }
        };

        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await start.WaitAsync(Soon);

        Assert.NotNull(stop);
        var result = await stop!.WaitAsync(Soon);
        Assert.False(result.Sent);
        Assert.True(result.Cancelled);
        Assert.Equal(SessionState.Idle, t.State);
        Assert.Null(t.Controller.Snapshot.Error);
        Assert.Equal(0, t.Socket.ConnectCalls);
    }

    [Fact]
    public async Task Cancel_after_the_connection_was_asked_for_still_gives_a_cooldown()
    {
        var t = await SignedInAsync();
        t.Socket.ConnectGate = Gate();
        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await Wait.UntilAsync(() => t.Socket.HeldConnects == 1);
        var closing = Gate();
        t.Socket.DisconnectGate = closing;

        var stop = t.Controller.StopWithResultAsync();
        await Wait.UntilAsync(() => t.Socket.DisconnectCalls == 1);
        t.Socket.ConnectGate.SetException(new OperationCanceledException("closed while it was being made"));
        await start.WaitAsync(Soon);
        closing.SetResult();
        var result = await stop.WaitAsync(Soon);

        Assert.False(result.Sent);
        Assert.False(result.Cancelled);
        Assert.Equal(SessionState.Cooldown, t.State);
        Assert.Equal("stopNotSent", t.Controller.Snapshot.Error);
    }

    [Fact]
    public async Task Review_quitting_while_start_renews_sign_in_cannot_start_the_PC_later()
    {
        var t = await SignedInAsync();
        t.Api.RefreshStarted = Gate();
        t.Api.RefreshGate = Gate();
        var options = new StartSessionOptions { Settings = Settings };
        var start = t.Controller.StartAsync(options);
        await t.Api.RefreshStarted.Task.WaitAsync(Soon);
        t.Controller.Shutdown();
        t.Api.RefreshGate.SetResult();
        await start.WaitAsync(Soon);
        await t.Controller.StartAsync(options).WaitAsync(Soon);
        Assert.Equal(0, t.Socket.ConnectCalls);
        Assert.Equal(SessionState.Idle, t.State);
    }

    [Fact]
    public async Task Review_saved_sign_in_cannot_hide_a_running_stream_or_start_it_twice()
    {
        var t = await new SessionSetup().StreamAsync();
        try
        {
            await t.Controller.LoginWithRefreshAsync();
            Assert.Equal(SessionState.Streaming, t.State);
            Assert.False(t.Launcher.Process.HasExited);
        }
        finally
        {
            await t.Controller.StopAsync();
        }
    }

    /// <summary>Gives everything that is still under way the time to do harm.</summary>
    private static Task LetItSettleAsync() => Task.Delay(150);

    private static async Task<SessionSetup> SignedInAsync()
    {
        var t = new SessionSetup();
        await t.Controller.LoginWithRefreshAsync();
        return t;
    }

    private static async Task<SessionSetup> StartingAsync()
    {
        var t = await SignedInAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Assert.Equal(SessionState.Starting, t.State);
        return t;
    }

    private static async Task<SessionSetup> ReadyAsync()
    {
        var t = await StartingAsync();
        t.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => t.State == SessionState.Ready && t.Controller.Snapshot.VmIp is not null);
        return t;
    }

    [Fact]
    public async Task Servers_full_during_a_stop_does_not_begin_a_wait_in_line()
    {
        var t = await StartingAsync();
        t.Clock.DelayHandler = (_, ct) => Task.Delay(5, ct);
        var gate = Gate();
        t.Socket.EmitGate = _ => gate.Task;

        var stop = t.Controller.StopAsync();
        await Wait.UntilAsync(() => t.Socket.Emits.Any(e => e.Name == "closestream"));
        t.Socket.Raise(new InactiveEvent("serversfull"));
        gate.SetResult();
        await stop.WaitAsync(Soon);
        Assert.Equal(SessionState.Cooldown, t.State);
        t.Clock.UtcNow = t.Clock.UtcNow.AddMinutes(2);
        await LetItSettleAsync();

        Assert.Equal(1, t.Socket.ConnectCalls);
        Assert.False(t.Socket.IsConnected);
        await t.Controller.LogoutAsync();
    }

    [Theory]
    [InlineData("vmissue")]
    [InlineData("reset")]
    public async Task A_late_answer_to_a_wait_in_line_does_not_undo_a_stop(string answer)
    {
        var t = await StartingAsync();
        var probe = Gate();
        // The next question in line is asked at once, its answer takes long.
        t.Clock.DelayHandler = (delay, ct) =>
            delay == TimeSpan.FromMilliseconds(250) ? probe.Task.WaitAsync(ct) : Task.Delay(1, ct);
        t.Socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => t.Socket.ConnectCalls == 2 && t.Socket.IsConnected);

        var closing = Gate();
        t.Socket.DisconnectGate = closing;
        t.Socket.Raise(answer == "reset" ? new ResetEvent() : new InactiveEvent(answer));
        t.Socket.DisconnectGate = null;
        await t.Controller.StopAsync().WaitAsync(Soon);
        Assert.Equal(SessionState.Idle, t.State);
        closing.SetResult();
        await LetItSettleAsync();

        Assert.Equal(SessionState.Idle, t.State);
        Assert.Equal(2, t.Socket.ConnectCalls);
    }

    [Fact]
    public async Task A_start_during_the_end_of_a_stop_is_not_hidden_by_it()
    {
        var t = await ReadyAsync();
        var closing = Gate();
        t.Socket.DisconnectGate = closing;
        var stop = t.Controller.StopAsync();
        await Wait.UntilAsync(() => t.Socket.DisconnectCalls == 1);
        t.Socket.DisconnectGate = null;

        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await LetItSettleAsync();
        closing.SetResult();
        await stop.WaitAsync(Soon);
        await Task.WhenAny(start, Task.Delay(Soon));
        await LetItSettleAsync();

        // Either the PC is being started and shown so, or it is not started at all.
        Assert.Equal(t.State is SessionState.Starting or SessionState.Booting, t.Socket.IsConnected);
    }

    [Fact]
    public async Task Stop_during_the_question_for_the_night_hours_ends_the_start()
    {
        var t = new SessionSetup();
        t.Api.User = t.Api.User with { CurrentPlan = "SupremeNyt" };
        t.Api.Realtime = new DateTimeOffset(2026, 10, 27, 2, 0, 0, TimeSpan.Zero);
        await t.Controller.LoginWithRefreshAsync();
        Assert.True(t.Controller.Plan!.IsNightPlan);
        var answer = Gate();
        t.Api.StatusGate = answer.Task;

        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await Wait.UntilAsync(() => t.Api.StatusCalls == 1);
        await t.Controller.StopAsync();
        answer.SetResult();
        await Task.WhenAny(start, Task.Delay(Soon));
        await LetItSettleAsync();

        Assert.Equal(0, t.Socket.ConnectCalls);
        Assert.False(t.State is SessionState.Starting or SessionState.Booting);
    }

    [Fact]
    public async Task A_stop_during_the_first_connection_shows_no_error()
    {
        var t = await SignedInAsync();
        t.Socket.ConnectGate = Gate();
        var states = new List<SessionState>();
        t.Controller.SnapshotChanged += (_, s) => { lock (states) states.Add(s.State); };
        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await Wait.UntilAsync(() => t.Socket.HeldConnects == 1);
        var closing = Gate();
        t.Socket.DisconnectGate = closing;

        var stop = t.Controller.StopAsync();
        await Wait.UntilAsync(() => t.Socket.DisconnectCalls == 1);
        // What the real connection does when it is closed while it is being made.
        t.Socket.ConnectGate.SetException(new OperationCanceledException("closed while it was being made"));
        await start.WaitAsync(Soon);
        closing.SetResult();
        await stop.WaitAsync(Soon);

        Assert.DoesNotContain(SessionState.Error, states);
        Assert.Equal(SessionState.Cooldown, t.State);
    }

    [Fact]
    public async Task A_failed_start_after_the_wait_for_the_old_session_does_not_stay_in_cooldown()
    {
        var t = await new SessionSetup().StreamAsync();
        t.Socket.Raise(new InactiveEvent("vmissue"));
        await Wait.UntilAsync(() => t.State == SessionState.Error);
        t.Api.VmIp = "";
        var lease = Gate();
        t.Clock.DelayHandler = (delay, ct) => delay > TimeSpan.FromSeconds(60) ? lease.Task.WaitAsync(ct) : Task.CompletedTask;

        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await Wait.UntilAsync(() => t.State == SessionState.Cooldown);
        t.Controller.EndCooldown();
        t.Api.RefreshGate = Gate();
        lease.SetResult();
        t.Api.RefreshGate.SetException(new HttpRequestException("no internet"));
        await Assert.ThrowsAnyAsync<HttpRequestException>(() => start);

        Assert.Equal(SessionState.Error, t.State);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Keeping_the_PC_on_does_not_undo_a_stop(bool signOut)
    {
        var t = await StartingAsync();
        t.Api.GetVmIpGate = Gate();
        t.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => t.State == SessionState.Ready);

        var keep = t.Controller.EnableKeepAliveAsync(Settings);
        await (signOut ? t.Controller.LogoutAsync() : t.Controller.StopAsync());
        t.Api.GetVmIpGate.SetResult();
        await Task.WhenAny(keep, Task.Delay(Soon));
        await LetItSettleAsync();

        Assert.Equal(signOut ? SessionState.LoggedOut : SessionState.Cooldown, t.State);
        Assert.Equal(0, t.Launcher.LaunchCalls);
        Assert.Equal(1, t.Socket.ConnectCalls);
        Assert.False(t.Socket.IsConnected);
    }

    [Fact]
    public async Task Hiding_the_stream_does_not_undo_a_stop()
    {
        var t = await new SessionSetup().StreamAsync();
        var gate = Gate();
        t.Socket.EmitGate = name => name == "control" ? gate.Task : Task.CompletedTask;

        t.Launcher.Process.EmitLine("Antcloud keepalive hide requested");
        await t.Controller.StopAsync();
        gate.SetResult();
        await LetItSettleAsync();

        Assert.Equal(SessionState.Cooldown, t.State);
        Assert.Equal(1, t.Launcher.LaunchCalls);
        Assert.All(t.Launcher.Processes, client => Assert.True(client.HasExited));
        Assert.Equal(1, t.Socket.ConnectCalls);
    }

    [Fact]
    public async Task Hiding_works_when_the_connection_was_just_lost()
    {
        var t = await new SessionSetup().StreamAsync();
        var window = t.Launcher.Process;
        // Nobody has noticed yet that the connection is gone.
        t.Socket.EmitGate = _ => Task.FromException(new InvalidOperationException("the connection is gone"));

        window.EmitLine("Antcloud keepalive hide requested");
        await LetItSettleAsync();

        Assert.False(window.Visible);
        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.False(window.HasExited);
    }

    [Fact]
    public async Task Hiding_does_not_wait_for_the_server()
    {
        var t = await new SessionSetup().StreamAsync();
        var window = t.Launcher.Process;
        var gate = Gate();
        t.Socket.EmitGate = _ => gate.Task;

        window.EmitLine("Antcloud keepalive hide requested");

        Assert.False(window.Visible);
        Assert.Equal(SessionState.KeepAlive, t.State);
        gate.SetResult();
    }

    [Fact]
    public async Task A_window_that_ends_with_a_connection_just_lost_does_not_cost_the_PC()
    {
        var t = await new SessionSetup().StreamAsync();
        t.Socket.EmitGate = _ => Task.FromException(new InvalidOperationException("the connection is gone"));

        await t.ReplaceByHoldAsync(() => t.Launcher.Process.Exit());

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.False(t.Launcher.Process.HasExited);
    }

    // It is a small stream at a few pictures a second, not the one the user wants to see.
    [Fact]
    public async Task The_stream_that_only_keeps_the_PC_on_is_never_shown()
    {
        var t = await new SessionSetup().HoldAsync();
        var hold = t.Launcher.Process;
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Assert.Equal(SessionState.Ready, t.State);
        await t.Controller.EnableKeepAliveAsync(Settings);
        Assert.Equal(SessionState.KeepAlive, t.State);

        await t.Controller.ConnectAsync(Settings).WaitAsync(Soon);

        Assert.Equal(SessionState.Streaming, t.State);
        Assert.True(hold.HasExited);
        Assert.False(hold.Visible);
        Assert.False(t.Launcher.Process.StartedHidden);
    }

    [Fact]
    public async Task Continue_while_the_hidden_stream_is_just_starting_leaves_one_stream()
    {
        var t = await new SessionSetup().StreamAsync();
        var holdLaunch = Gate();
        t.Launcher.LaunchGate = holdLaunch;
        t.Launcher.Process.Exit();
        await Wait.UntilAsync(() => t.Launcher.LaunchCalls == 2);
        t.Launcher.LaunchGate = null;
        var checks = t.Api.CheckConnectionCalls;
        t.Api.CheckConnectionGate = Gate();

        var connect = t.Controller.ConnectAsync(Settings with { Codec = VideoCodec.H264, BitrateKbps = 20000 });
        await Wait.UntilAsync(() => t.Api.CheckConnectionCalls > checks);
        holdLaunch.SetResult();
        await Wait.UntilAsync(() => t.Launcher.Processes.Count == 2);
        await LetItSettleAsync();
        t.Api.CheckConnectionGate.SetResult();
        t.Api.CheckConnectionGate = null;
        await connect.WaitAsync(Soon);

        Assert.Equal(SessionState.Streaming, t.State);
        var live = Assert.Single(t.Launcher.Processes, client => !client.HasExited);
        Assert.False(live.StartedHidden);

        await t.Controller.StopAsync();
        Assert.All(t.Launcher.Processes, client => Assert.True(client.HasExited));
    }

    [Fact]
    public async Task Dismissing_an_error_never_hides_a_PC_that_is_starting()
    {
        var t = await StartingAsync();
        t.Socket.Raise(new StatusEvent("starting"));
        t.Api.GetVmIpGate = Gate();
        // The second click waits for the first start and then reports that it could not.
        t.Clock.UtcNow = t.Clock.UtcNow.AddSeconds(1);
        await FailWhileBootingAsync(t);
        Assert.Equal(SessionState.Error, t.State);
        Assert.True(t.Socket.IsConnected);

        t.Controller.DismissError();

        Assert.Equal(SessionState.Booting, t.State);
        t.Socket.Raise(new StatusEvent("done"));
        await Wait.UntilAsync(() => t.State == SessionState.Ready);
    }

    private static async Task FailWhileBootingAsync(SessionSetup t)
    {
        t.Controller.TimeLeftWarning += Fail;
        t.Socket.Raise(new ControlEvent(null, 20));
        t.Socket.Raise(new ControlEvent(null, 4));
        await Wait.UntilAsync(() => t.State == SessionState.Error);
        t.Controller.TimeLeftWarning -= Fail;

        static void Fail(object? sender, int minutes) => throw new InvalidOperationException("something went wrong");
    }

    [Fact]
    public async Task Check_now_while_Antcloud_is_being_asked_does_not_call_the_PC_ready()
    {
        var t = await StartingAsync();
        var probe = Gate();
        t.Clock.DelayHandler = (delay, ct) =>
            delay == TimeSpan.FromMilliseconds(250) ? probe.Task.WaitAsync(ct) : Task.Delay(1, ct);
        t.Socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => t.Socket.ConnectCalls == 2 && t.Socket.IsConnected);

        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings }).WaitAsync(Soon);

        Assert.Equal(SessionState.Starting, t.State);
        t.Socket.Raise(new StatusEvent("starting"));
        Assert.Equal(SessionState.Booting, t.State);
        t.Socket.Raise(new StatusEvent("done"));
        await Wait.UntilAsync(() => t.State == SessionState.Ready);
        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task A_late_dismiss_does_not_end_the_wait_in_line()
    {
        var t = await StartingAsync();
        var wait = Gate();
        t.Clock.DelayHandler = (_, ct) => wait.Task.WaitAsync(ct);
        t.Socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => t.Controller.Snapshot.QueuePosition == -1 && t.Clock.Delays.Count > 0);

        t.Controller.DismissError();
        t.Clock.DelayHandler = (_, ct) => Task.Delay(20, ct);
        wait.SetResult();

        await Wait.UntilAsync(() => t.Socket.ConnectCalls == 2);
        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task A_connection_lost_again_right_after_it_came_back_is_opened_once_more()
    {
        var t = await new SessionSetup().StreamAsync();
        t.Clock.DelayHandler = (_, ct) => Task.Delay(1, ct);
        t.Socket.ConnectedCallback = () => t.Socket.Raise(new NewConnectionEvent(2, true));
        var connects = t.Socket.ConnectCalls;
        var dropped = false;
        t.Socket.EmitCallback = (name, payload) =>
        {
            if (!dropped && name == "control" && t.Socket.ConnectCalls == connects + 1)
            {
                dropped = true;
                t.Socket.RaiseDisconnected("transport close");
            }
        };

        t.Socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => dropped);
        await Wait.UntilAsync(() => t.Socket.IsConnected);

        Assert.Equal(SessionState.Streaming, t.State);
    }

    // The server can take a while to say no. The picture shows that the PC is on.
    [Theory]
    [InlineData("dual", false)]
    [InlineData("dual", true)]
    [InlineData("serversfull", false)]
    [InlineData("serversfull", true)]
    [InlineData("wrongtoken", true)]
    [InlineData("reset", false)]
    [InlineData("reset", true)]
    public async Task A_late_refusal_of_a_reopened_connection_ends_nothing(string answer, bool hidden)
    {
        var t = new SessionSetup();
        await (hidden ? t.HoldAsync() : t.StreamAsync());
        var state = t.State;
        var client = t.Launcher.Process;
        var connects = t.Socket.ConnectCalls;
        t.Socket.Emits.Clear();
        t.Socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => t.Socket.Emits.Any(e => Equals(e.Payload, "video")));
        await LetItSettleAsync();
        Assert.Equal(connects + 1, t.Socket.ConnectCalls);

        t.Socket.Raise(answer == "reset" ? new ResetEvent() : new InactiveEvent(answer));

        await Wait.UntilAsync(() => t.Socket.ConnectCalls == connects + 2 && t.Socket.IsConnected);
        Assert.Equal(state, t.State);
        Assert.Null(t.Controller.Snapshot.Error);
        Assert.False(client.HasExited);
    }

    [Fact]
    public async Task A_late_refusal_does_not_end_the_stream_that_is_being_opened()
    {
        var t = await new SessionSetup().HoldAsync();
        t.Socket.Emits.Clear();
        t.Socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => t.Socket.Emits.Any(e => Equals(e.Payload, "video")));
        await LetItSettleAsync();
        var launches = t.Launcher.LaunchCalls;
        t.Launcher.LaunchGate = Gate();
        var connect = t.Controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => t.Launcher.LaunchCalls == launches + 1);

        t.Socket.Raise(new InactiveEvent("dual"));
        t.Launcher.LaunchGate.SetResult();
        await connect.WaitAsync(Soon);

        Assert.Equal(SessionState.Streaming, t.State);
        Assert.False(t.Launcher.Process.HasExited);
    }

    [Fact]
    public async Task A_refusal_because_of_the_plan_still_ends_the_stream()
    {
        var t = await new SessionSetup().StreamAsync();
        t.Socket.Emits.Clear();
        t.Socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => t.Socket.Emits.Any(e => Equals(e.Payload, "video")));

        t.Socket.Raise(new InactiveEvent("planover"));

        await Wait.UntilAsync(() => t.State == SessionState.Error);
        Assert.Equal("inactive: planover", t.Controller.Snapshot.Error);
        Assert.True(t.Launcher.Process.HasExited);
    }

    // The connection asks for the PC. After the Mac slept the PC is off, and the
    // stream needs up to 10 s to notice.
    [Fact]
    public async Task A_connection_lost_in_sleep_is_opened_again_only_for_a_stream_that_outlives_it()
    {
        Assert.All(
            new SessionControllerOptions().ReconnectSocketRetryDelays,
            delay => Assert.True(delay > TimeSpan.FromSeconds(10)));

        var t = await new SessionSetup().StreamAsync();
        var connects = t.Socket.ConnectCalls;
        var wait = Gate();
        t.Clock.Delays.Clear();
        t.Clock.DelayHandler = async (_, ct) =>
        {
            if (t.Clock.Delays.Count == 1)
            {
                // The lid was closed in the middle of the wait.
                t.Clock.UtcNow = t.Clock.UtcNow.AddHours(1);
                return;
            }

            await wait.Task.WaitAsync(ct);
        };

        t.Socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => t.Clock.Delays.Count >= 2);
        t.Launcher.Process.EmitLine("Connection terminated: 1");
        wait.SetResult();
        await LetItSettleAsync();

        Assert.Equal(connects, t.Socket.ConnectCalls);
        Assert.NotEqual(SessionState.Streaming, t.State);
    }
}
