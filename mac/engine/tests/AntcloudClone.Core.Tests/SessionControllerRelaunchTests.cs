using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>
/// V-5: a hold client that keeps exiting must not spawn a new streaming client
/// forever. Normal KeepAlive reconnects must still work.
/// </summary>
public class SessionControllerRelaunchTests
{
    private static StreamSettings Settings => StreamSettings.Default with
    {
        Resolution = ResolutionTier.P1080,
        Aspect = AspectRatio.R16x9,
        Fps = 60,
        BitrateKbps = 10000
    };

    private sealed record Harness(
        SessionController Controller,
        FakeAntcloudApi Api,
        FakeSocketSession Socket,
        FakeClientLauncher Launcher,
        FakeClock Clock,
        SessionControllerOptions Options);

    private static TaskCompletionSource GateHoldVideoWait(FakeClock clock)
    {
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        clock.DelayHandler = (delay, ct) =>
            delay == TimeSpan.FromMilliseconds(250) ? gate.Task.WaitAsync(ct) : Task.CompletedTask;
        return gate;
    }

    private static Harness Create()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var options = new SessionControllerOptions { PinFactory = () => 1234 };
        var controller = new SessionController(
            api, socket, launcher, new FakeTokenStore { Token = "old-refresh" }, clock, options);
        return new Harness(controller, api, socket, launcher, clock, options);
    }

    /// <summary>Login, start, connect, then let the streaming client exit so the
    /// controller parks in KeepAlive and launches its background hold client.</summary>
    private static async Task<Harness> ParkedInKeepAliveAsync(Action<Harness>? beforeVideo = null)
    {
        var harness = Create();
        await harness.Controller.LoginWithRefreshAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Ready);
        await harness.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);

        var gate = GateHoldVideoWait(harness.Clock);
        harness.Launcher.Process.Exit();
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2);
        beforeVideo?.Invoke(harness);
        harness.Launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        harness.Clock.DelayHandler = null;
        return harness;
    }

    /// <summary>
    /// Kill every hold client the controller launches until it stops replacing
    /// them, and return how many launches happened in total. A hard iteration
    /// cap keeps the test finite if the controller never stops.
    /// </summary>
    private static async Task<int> DriveCrashLoopAsync(Harness harness)
    {
        for (var cycle = 0; cycle < 25; cycle++)
        {
            var before = harness.Launcher.LaunchCalls;
            harness.Launcher.Process.Exit();
            try
            {
                await Wait.UntilAsync(() => harness.Launcher.LaunchCalls > before, timeoutMs: 1500);
            }
            catch (TimeoutException)
            {
                // No replacement arrived: the relaunch guard stopped the loop.
                break;
            }

            await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);
        }

        return harness.Launcher.LaunchCalls;
    }

    [Fact]
    public async Task Hold_client_crash_loop_is_bounded_by_the_launch_window()
    {
        var harness = await ParkedInKeepAliveAsync();
        var launchesAtPark = harness.Launcher.LaunchCalls; // 1 foreground + 1 hold client

        var totalLaunches = await DriveCrashLoopAsync(harness);

        // One foreground launch plus at most the option budget of hold launches.
        var limit = 1 + harness.Options.HoldClientLaunchMaxPerWindow;
        Assert.True(
            totalLaunches <= limit,
            $"expected at most {limit} client launches, saw {totalLaunches} (parked at {launchesAtPark})");
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
    }

    [Fact]
    public async Task Explicit_keepalive_transition_restores_the_relaunch_budget()
    {
        var harness = await ParkedInKeepAliveAsync();
        var launchesAtCap = await DriveCrashLoopAsync(harness);
        Assert.True(launchesAtCap <= 1 + harness.Options.HoldClientLaunchMaxPerWindow,
            $"the guard did not bound the crash loop (saw {launchesAtCap} launches)");

        // A user action (going home with Keep the VM alive) must be allowed to
        // relaunch even after the background budget was exhausted.
        var gate = GateHoldVideoWait(harness.Clock);
        await harness.Controller.SwitchToKeepAliveAsync(Settings);

        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == launchesAtCap + 1);
        harness.Launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        harness.Clock.DelayHandler = null;
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
    }

    [Fact]
    public async Task Normal_hold_client_relaunch_still_happens_once_after_a_single_exit()
    {
        var harness = await ParkedInKeepAliveAsync();

        // One exit is normal usage: the hold client is replaced immediately.
        Assert.Equal(2, harness.Launcher.LaunchCalls);

        var gate = GateHoldVideoWait(harness.Clock);
        harness.Launcher.Process.Exit();
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 3 && harness.Launcher.Process.IsHeard);
        harness.Launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        harness.Clock.DelayHandler = null;
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
    }

    // The last thing a finished start looks at is the control connection. A stream
    // that ends just then must still be replaced.
    [Fact]
    public async Task A_hidden_stream_that_ends_right_after_its_start_is_replaced()
    {
        var harness = await ParkedInKeepAliveAsync(beforeVideo: h =>
        {
            var ended = 0;
            h.Socket.IsConnectedRead = () =>
            {
                if (Environment.StackTrace.Contains("EnsureHoldClientAsync") &&
                    Interlocked.Exchange(ref ended, 1) == 0)
                {
                    h.Launcher.Process.Exit();
                    Thread.Sleep(300);
                }
            };
        });

        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls >= 3);
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
    }

    /// <summary>
    /// The client quits as soon as its ENet control stream dies, but the process
    /// itself can linger for a while. The server releases an unattached VM after
    /// about a minute, so waiting for the process exit loses the session. A
    /// termination line from the client must park the VM immediately.
    /// </summary>
    [Fact]
    public async Task Stream_connection_loss_parks_the_vm_before_the_client_process_exits()
    {
        var harness = Create();
        await harness.Controller.LoginWithRefreshAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Ready);
        await harness.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);

        // Exactly what the client logged when the stream dropped. The process is
        // still running; only the session is gone.
        harness.Launcher.Process.EmitLine("00:17:45 - SDL Error (0): Connection terminated: -1");

        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);
        Assert.True(harness.Controller.Snapshot.KeepAliveEnabled);
    }
}
