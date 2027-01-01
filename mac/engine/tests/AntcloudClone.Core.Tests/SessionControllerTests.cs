using System.Reflection;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

public class SessionControllerTests
{
    private sealed class GateClock : IClock
    {
        public DateTimeOffset UtcNow { get; set; } = new(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);

        public Task DelayAsync(TimeSpan delay, CancellationToken ct = default)
            => Task.Delay(Timeout.InfiniteTimeSpan, ct);
    }

    private sealed class YieldingClock : IClock
    {
        public DateTimeOffset UtcNow { get; set; } = new(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);

        public Task DelayAsync(TimeSpan delay, CancellationToken ct = default)
            => Task.Delay(1, ct);
    }

    private static (SessionController Controller, FakeAntcloudApi Api, FakeSocketSession Socket, FakeClientLauncher Launcher, FakeClock Clock, FakeTokenStore Tokens) Create(
        Func<int>? pinFactory = null,
        SessionControllerOptions? options = null,
        IVmAddressResolver? resolver = null,
        IHeldSessionStore? heldSessions = null)
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var tokens = new FakeTokenStore { Token = "old-refresh" };
        options ??= new SessionControllerOptions
        {
            PinFactory = pinFactory ?? (() => 1234),
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500)
        };
        var controller = new SessionController(
            api,
            socket,
            launcher,
            tokens,
            clock,
            options,
            resolver,
            heldSessions);
        return (controller, api, socket, launcher, clock, tokens);
    }

    private static StreamSettings Settings => StreamSettings.Default with
    {
        Resolution = ResolutionTier.P1080,
        Aspect = AspectRatio.R16x9,
        Fps = 60,
        BitrateKbps = 10000
    };

    private static TaskCompletionSource GateHoldVideoWait(FakeClock clock)
    {
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        clock.DelayHandler = (delay, ct) =>
            delay == TimeSpan.FromMilliseconds(250) ? gate.Task.WaitAsync(ct) : Task.CompletedTask;
        return gate;
    }

    private static async Task<(SessionController Controller, FakeAntcloudApi Api, FakeSocketSession Socket, FakeClientLauncher Launcher, FakeClock Clock, FakeTokenStore Tokens)> StartedAsync()
    {
        var ctx = Create();
        await ctx.Controller.LoginWithRefreshAsync();
        await ctx.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        return ctx;
    }

    private static async Task StreamAsync(SessionController controller, FakeSocketSession socket)
    {
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
    }

    [Fact]
    public async Task Fake_socket_emit_throws_when_not_connected()
    {
        var socket = new FakeSocketSession();

        var exception = await Assert.ThrowsAsync<InvalidOperationException>(
            () => socket.EmitAsync("control", "video"));

        Assert.Equal("Socket is not connected.", exception.Message);
        Assert.Empty(socket.Emits);
    }

    [Fact]
    public async Task Servers_full_enters_capacity_wait_and_retries()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var tokens = new FakeTokenStore { Token = "old-refresh" };
        var controller = new SessionController(api, socket, launcher, tokens, clock, new SessionControllerOptions
        {
            CapacityRetryDelays = new[] { TimeSpan.FromMilliseconds(10) }
        });

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new InactiveEvent("serversfull"));

        await Wait.UntilAsync(() => controller.Snapshot.QueuePosition == -1);
        await Wait.UntilAsync(() => socket.ConnectCalls >= 2);
        Assert.Equal(SessionState.Starting, controller.Snapshot.State);

        await controller.StopAsync();
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
    }

    [Fact]
    public async Task A_stop_lets_the_window_finish_its_video_before_closing_it()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        await StreamAsync(controller, socket);
        var finished = new TaskCompletionSource();
        var asked = false;
        controller.BeforeClientStop = () =>
        {
            asked = true;
            return finished.Task;
        };

        var stop = controller.StopAsync();
        await Wait.UntilAsync(() => asked);
        await Task.Delay(50);
        Assert.False(launcher.Process.Killed);
        Assert.False(stop.IsCompleted);

        finished.SetResult();
        await stop;
        Assert.True(launcher.Process.Killed);
        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);
    }

    [Fact]
    public async Task A_pc_that_was_just_stopped_cannot_be_connected_to()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        await StreamAsync(controller, socket);
        await controller.StopAsync();

        await Assert.ThrowsAsync<InvalidOperationException>(() => controller.ConnectAsync(Settings));

        Assert.Equal(1, launcher.LaunchCalls);
        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_stop_goes_on_when_the_video_cannot_be_finished(bool hangs)
    {
        var (controller, _, socket, launcher, _, _) = Create(options: new SessionControllerOptions
        {
            PinFactory = () => 1234,
            BeforeClientStopLimit = TimeSpan.FromMilliseconds(50)
        });
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await StreamAsync(controller, socket);
        controller.BeforeClientStop = () => hangs
            ? new TaskCompletionSource().Task
            : throw new InvalidOperationException("no window");

        await controller.StopAsync().WaitAsync(TimeSpan.FromSeconds(5));

        Assert.True(launcher.Process.Killed);
        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);
    }

    // Instant delays would use up a probe's whole 60 s answer time at once.
    private static FakeClock QueueClock() => new() { DelayHandler = (_, ct) => Task.Delay(5, ct) };

    [Fact]
    public async Task A_failed_connection_while_in_line_keeps_the_place_and_asks_again()
    {
        var socket = new FakeSocketSession();
        var controller = new SessionController(
            new FakeAntcloudApi(),
            socket,
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            QueueClock(),
            new SessionControllerOptions { CapacityRetryDelays = new[] { TimeSpan.FromMilliseconds(10) } });
        var sawError = false;
        controller.SnapshotChanged += (_, snapshot) => sawError |= snapshot.State == SessionState.Error;

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.ConnectException = new TimeoutException("Timed out connecting to the Antcloud socket.");
        socket.Raise(new InactiveEvent("serversfull"));

        await Wait.UntilAsync(() => socket.ConnectCalls >= 4);
        Assert.False(sawError);
        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
        Assert.Equal(-1, controller.Snapshot.QueuePosition);

        socket.ConnectException = null;
        await Wait.UntilAsync(() => socket.IsConnected);
        socket.Raise(new StatusEvent("starting"));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Booting);
        await controller.StopAsync();
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(false, true)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public async Task Stop_or_logout_during_a_failing_connection_ends_the_wait(bool logout, bool connectInFlight)
    {
        var socket = new FakeSocketSession();
        var controller = new SessionController(
            new FakeAntcloudApi(),
            socket,
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            QueueClock(),
            new SessionControllerOptions { CapacityRetryDelays = new[] { TimeSpan.FromMilliseconds(10) } });
        var errors = new List<string?>();
        controller.SnapshotChanged += (_, snapshot) =>
        {
            if (snapshot.State == SessionState.Error)
            {
                errors.Add(snapshot.Error);
            }
        };

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.ConnectException = new TimeoutException("Timed out connecting to the Antcloud socket.");
        socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => socket.ConnectCalls >= 3);

        if (connectInFlight)
        {
            socket.ConnectGate = new TaskCompletionSource();
            socket.ConnectException = null;
            await Wait.UntilAsync(() => socket.HeldConnects == 1);
        }

        await (logout ? controller.LogoutAsync() : controller.StopAsync());

        var expected = logout ? SessionState.LoggedOut : SessionState.Idle;
        Assert.Equal(expected, controller.Snapshot.State);
        var calls = socket.ConnectCalls;
        await Task.Delay(200);
        Assert.Equal(calls, socket.ConnectCalls);
        Assert.Equal(expected, controller.Snapshot.State);
        Assert.Empty(errors);
    }

    [Fact]
    public async Task A_failed_connection_outside_the_line_is_still_reported()
    {
        var (controller, _, socket, _, _, _) = Create();
        await controller.LoginWithRefreshAsync();
        socket.ConnectException = new TimeoutException("Timed out connecting to the Antcloud socket.");

        await Assert.ThrowsAsync<TimeoutException>(
            () => controller.StartAsync(new StartSessionOptions { Settings = Settings }));

        Assert.Equal(SessionState.Error, controller.Snapshot.State);
    }

    [Fact]
    public void Capacity_is_asked_for_every_30_seconds_by_default()
        => Assert.Equal(new[] { TimeSpan.FromSeconds(30) }, new SessionControllerOptions().CapacityRetryDelays);

    [Theory]
    [InlineData(10, 30, 30)]    // "full" after 10 s: still 30 s from request to request
    [InlineData(null, 60, 70)]  // no answer: a free host can take 38 s to be announced, so never hang up early
    public async Task Capacity_interval_counts_from_the_last_request(int? fullAfter, int atLeast, int atMost)
    {
        var socket = new FakeSocketSession();
        var clock = new FakeClock();
        var requests = new System.Collections.Concurrent.ConcurrentQueue<DateTimeOffset>();
        var answered = false;
        clock.DelayHandler = async (delay, ct) =>
        {
            await Task.Yield();
            clock.UtcNow += delay;
            if (delay < TimeSpan.FromSeconds(1))
            {
                if (fullAfter is { } seconds && !answered && requests.TryPeek(out var asked) &&
                    clock.UtcNow >= asked.AddSeconds(seconds))
                {
                    answered = true;
                    socket.Raise(new InactiveEvent("serversfull"));
                }

                return;
            }

            requests.Enqueue(clock.UtcNow);
            if (requests.Count >= 2)
            {
                await Task.Delay(Timeout.InfiniteTimeSpan, ct);
            }
        };
        var controller = new SessionController(
            new FakeAntcloudApi(),
            socket,
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions());

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => requests.Count >= 2);

        var times = requests.ToArray();
        Assert.InRange((times[1] - times[0]).TotalSeconds, atLeast, atMost);
        await controller.StopAsync();
    }

    [Fact]
    public async Task Canceling_capacity_wait_releases_the_probe_before_a_new_start()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var controller = new SessionController(
            api,
            socket,
            launcher,
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions
            {
                CapacityRetryDelays = new[] { TimeSpan.FromMilliseconds(10) }
            });

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => controller.Snapshot.QueuePosition == -1);
        await Wait.UntilAsync(() => socket.ConnectCalls >= 2);

        await controller.StopAsync();
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        var connectsAfterStop = socket.ConnectCalls;

        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
        Assert.Equal(connectsAfterStop + 1, socket.ConnectCalls);
    }

    [Fact]
    public async Task Adopts_a_running_client_without_launching_another()
    {
        var (controller, _, socket, launcher, _, _) = Create();
        var attached = new FakeClientProcess();
        attached.SetVisible(false);
        launcher.AttachResult = attached;

        await controller.LoginWithRefreshAsync();
        var adopted = await controller.AdoptRunningClientAsync();

        Assert.True(adopted);
        Assert.Equal(0, launcher.LaunchCalls);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.True(controller.Snapshot.KeepAliveEnabled);
        Assert.True(socket.IsConnected);
    }

    [Fact]
    public async Task Refresh_login_saves_rotated_token_and_plan()
    {
        var (controller, api, _, _, _, tokens) = Create();

        var plan = await controller.LoginWithRefreshAsync();

        Assert.Equal("old-refresh", api.LastRefreshToken);
        Assert.Equal("access-token", api.LastAccessToken);
        Assert.Equal("rotated-refresh", tokens.Token);
        Assert.Equal(1, tokens.Saves);
        Assert.Equal(8776, plan.LeftMinutes);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.Equal(plan, controller.Plan);
    }

    [Fact]
    public async Task Email_login_returns_plan()
    {
        var (controller, _, _, _, _, tokens) = Create();

        var plan = await controller.LoginAsync("user@example.com", "password");

        Assert.Equal("rotated-refresh", tokens.Token);
        Assert.Equal(8776, plan.LeftMinutes);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
    }

    [Fact]
    public async Task Otp_login_saves_token_and_returns_plan()
    {
        var (controller, _, _, _, _, tokens) = Create();

        await controller.SendOtpAsync("+919999999999");
        var plan = await controller.LoginWithOtpAsync("+919999999999", "123456");

        Assert.Equal("rotated-refresh", tokens.Token);
        Assert.Equal(8776, plan.LeftMinutes);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
    }

    [Fact]
    public async Task Start_connects_socket_with_expected_query()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();

        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
        Assert.NotNull(socket.LastOptions);
        Assert.Equal("access-token", socket.LastOptions!.Token);
        Assert.Equal("1080", socket.LastOptions.Resolution);
        Assert.Equal("10000", socket.LastOptions.Bitrate);
        Assert.Equal("60", socket.LastOptions.Fps);
        Assert.Equal("N", socket.LastOptions.Aspect);
    }

    [Fact]
    public async Task NewConnection_sets_vm_ip_and_ready()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();

        socket.Raise(new NewConnectionEvent(2, true));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        Assert.Equal("203.0.113.143", controller.Snapshot.VmIp);
        Assert.Equal(1, controller.Snapshot.VmIp is null ? 0 : 1);
    }

    [Fact]
    public async Task Status_done_marks_ready_and_fetches_vm_ip_without_a_client()
    {
        var (controller, api, socket, launcher, _, _) = await StartedAsync();

        socket.Raise(new StatusEvent("done"));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready && controller.Snapshot.VmIp != null);
        Assert.Equal("203.0.113.143", controller.Snapshot.VmIp);
        Assert.Equal(1, api.GetVmIpCalls);
        Assert.Equal(0, launcher.LaunchCalls);
    }

    [Fact]
    public async Task Done_reaches_ready_even_when_the_vm_ip_is_not_available_yet()
    {
        var (controller, api, socket, _, _, _) = await StartedAsync();
        api.VmIp = string.Empty;

        socket.Raise(new StatusEvent("done"));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        Assert.Null(controller.Snapshot.VmIp);
        Assert.Equal(SessionState.Ready, controller.Snapshot.State);
    }

    [Fact]
    public async Task Done_then_new_connection_does_not_refetch_or_reset_ready()
    {
        var (controller, api, socket, _, _, _) = await StartedAsync();
        socket.Raise(new StatusEvent("done"));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        socket.Raise(new NewConnectionEvent(2, true));
        await Task.Delay(50);

        Assert.Equal(SessionState.Ready, controller.Snapshot.State);
        Assert.Equal(1, api.GetVmIpCalls);
    }

    [Fact]
    public async Task Socket_events_are_described_for_host_diagnostics()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        var lines = new List<string>();
        controller.Diagnostic += (_, line) => lines.Add(line);

        socket.Raise(new StatusEvent("done"));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        Assert.Contains("socket status done", lines);
    }

    [Fact]
    public async Task Done_with_keepalive_starts_keepalive_without_a_client()
    {
        var (controller, _, socket, launcher, _, _) = Create();
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings, KeepAlive = true });

        socket.Raise(new StatusEvent("done"));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.Equal(0, launcher.LaunchCalls);
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
    }

    [Fact]
    public async Task Keepalive_start_emits_setstream_and_control_without_client()
    {
        var (controller, _, socket, launcher, _, _) = Create();
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings, KeepAlive = true });

        socket.Raise(new NewConnectionEvent(2, true));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.Equal(0, launcher.LaunchCalls);
        Assert.True(controller.Snapshot.KeepAliveEnabled);
        Assert.Contains(socket.Emits, e => e.Name == "setstream" && Equals(e.Payload, "1080 500 10 10 N"));
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
    }

    [Fact]
    public async Task Connect_launches_client_pairs_and_streams()
    {
        var (controller, api, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        await controller.ConnectAsync(Settings);

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(1, launcher.LaunchCalls);
        Assert.Equal("203.0.113.143", launcher.LastVmIp);
        Assert.Equal("Desktop", launcher.LastAppName);
        Assert.Equal(1234, launcher.LastPin);
        Assert.True(api.CheckConnectionCalls >= 1);
        Assert.Contains(socket.Emits, e => e.Name == "setstream");
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
        Assert.Empty(clock.Delays);
    }

    /// <summary>
    /// The official Windows client emits `aspect-ratio-update` alongside
    /// `setstream` (both strings sit side by side in its binary), and so does
    /// the Mac client. We sent only `setstream`, and the VM's virtual display
    /// stayed on its previous mode until the user picked 1080p120 by hand.
    /// </summary>
    [Fact]
    public async Task Connect_emits_both_setstream_and_aspect_ratio_update()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        await controller.ConnectAsync(Settings);

        var setstream = socket.Emits.FindIndex(e => e.Name == "setstream");
        var aspect = socket.Emits.FindIndex(e => e.Name == "aspect-ratio-update");

        Assert.True(setstream >= 0, "setstream must be emitted");
        Assert.True(aspect >= 0, "aspect-ratio-update must be emitted");
        Assert.True(setstream < aspect, "setstream goes first, then the aspect update");

        // The payload shape the vendor uses: { aspectRatio, token }.
        var payload = socket.Emits[aspect].Payload;
        Assert.NotNull(payload);
        var type = payload!.GetType();
        Assert.Equal("N", type.GetProperty("aspectRatio")!.GetValue(payload));
        Assert.False(string.IsNullOrWhiteSpace((string?)type.GetProperty("token")!.GetValue(payload)));
    }

    [Fact]
    public async Task Connect_does_not_block_on_pin_authentication()
    {
        var (controller, api, socket, _, _, _) = await StartedAsync();
        api.VmAuthDefault = false;
        api.ConnectionResults.Enqueue(false);
        api.ConnectionResults.Enqueue(false);
        api.ConnectionDefault = true;
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        await controller.ConnectAsync(Settings);

        Assert.True(api.CheckConnectionCalls >= 3);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
    }

    [Fact]
    public async Task Connect_treats_client_video_as_connected_when_api_status_is_stale()
    {
        var api = new FakeAntcloudApi { VmAuthDefault = false, ConnectionDefault = false };
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var controller = new SessionController(
            api,
            socket,
            launcher,
            new FakeTokenStore { Token = "old-refresh" },
            new YieldingClock(),
            new SessionControllerOptions
            {
                PinFactory = () => 1234,
                ConnectionPollInterval = TimeSpan.FromMilliseconds(1)
            });

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        var connect = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Connecting);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");
        await connect.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
    }

    [Fact]
    public async Task Connect_launcher_failure_sets_error_and_rethrows()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        launcher.LaunchException = new InvalidOperationException("Qt client not found.");

        var exception = await Assert.ThrowsAsync<InvalidOperationException>(() => controller.ConnectAsync(Settings));

        Assert.Equal("Qt client not found.", exception.Message);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        Assert.Contains("Qt client not found.", controller.Snapshot.Error);
    }

    [Theory]
    [InlineData("planendwarning")]
    [InlineData("emailverification")]
    public async Task A_vendor_notice_does_not_end_a_running_stream(string reason)
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        var notices = 0;
        controller.Diagnostic += (_, m) => { if (m.StartsWith("vendor notice")) notices++; };

        socket.Raise(new InactiveEvent(reason));
        await Wait.UntilAsync(() => notices == 1);

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
    }

    [Fact]
    public async Task Connect_renews_an_old_access_token_but_not_a_fresh_one()
    {
        var (controller, api, socket, _, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        var before = api.RefreshCalls;

        await controller.ConnectAsync(Settings);
        Assert.Equal(before, api.RefreshCalls);

        await controller.SwitchToKeepAliveAsync(Settings);
        clock.UtcNow += TimeSpan.FromMinutes(30);
        await controller.ConnectAsync(Settings);
        Assert.Equal(before + 1, api.RefreshCalls);
    }

    [Fact]
    public async Task Stop_abandons_a_connect_that_is_still_running()
    {
        var (controller, api, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        api.CheckConnectionGate = new TaskCompletionSource();
        var connecting = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Connecting);

        await controller.StopAsync();
        await connecting.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
    }

    [Fact]
    public async Task Stop_emits_closestream_kills_client_and_starts_cooldown()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        await controller.StopAsync();

        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);
        Assert.True(launcher.Process.Killed);
        Assert.False(socket.IsConnected);
        Assert.Contains(socket.Emits, e => e.Name == "closestream");

        clock.UtcNow = clock.UtcNow.AddSeconds(10);
        await Assert.ThrowsAsync<InvalidOperationException>(() => controller.StartAsync(new StartSessionOptions { Settings = Settings }));
    }

    [Fact]
    public async Task Inactive_sets_error_and_kills_client()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        socket.Raise(new InactiveEvent("videonotstarting"));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        Assert.True(launcher.Process.Killed);
        Assert.False(socket.IsConnected);
        Assert.Contains("videonotstarting", controller.Snapshot.Error);
    }

    [Fact]
    public async Task Status_waiting_sets_queue_position()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();

        socket.Raise(new StatusEvent("waiting 3"));

        await Wait.UntilAsync(() => controller.Snapshot.QueuePosition == 3);
        Assert.Equal(SessionState.Booting, controller.Snapshot.State);
    }

    [Fact]
    public async Task Control_time_left_updates_snapshot()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();

        socket.Raise(new ControlEvent("video", 8776));

        await Wait.UntilAsync(() => controller.Snapshot.TimeLeftMinutes == 8776);
    }

    [Fact]
    public async Task Feed_client_log_updates_stream_status()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        StreamStatus? observed = null;
        controller.StreamStatusChanged += (_, status) => observed = status;

        // Lines reach the feed through the current client's output event.
        launcher.Process.EmitLine("00:00:12 - SDL Info (0): Received first video packet after 900 ms");
        launcher.Process.EmitLine("Average network latency: 12 ms (variance: 3 ms)");

        Assert.NotNull(observed);
        Assert.True(observed!.FirstVideoPacket);
        Assert.Equal(12, observed.LatencyMs);
    }

    [Fact]
    public async Task Log_lines_from_a_non_current_client_are_ignored()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        var retired = launcher.Process;

        await controller.SwitchToKeepAliveAsync(Settings);
        var restarted = Settings with { Fps = 120 };
        await controller.ConnectAsync(restarted);
        var current = launcher.Process;
        Assert.NotSame(retired, current);

        StreamStatus? observed = null;
        controller.StreamStatusChanged += (_, status) => observed = status;

        // Q-4: a line attributed to a process that is not the current client
        // must never reach the shared stream state.
        controller.FeedClientLogLine(retired, "Average network latency: 99 ms (variance: 3 ms)");
        Assert.Null(observed);

        controller.FeedClientLogLine(retired, "Video stream is 1920x1080x60 (format 0x100)");
        Assert.Null(observed);

        // The same lines from the current client are processed.
        controller.FeedClientLogLine(current, "Average network latency: 12 ms (variance: 3 ms)");
        Assert.NotNull(observed);
        Assert.Equal(12, observed!.LatencyMs);
    }

    [Fact]
    public async Task Clipboard_command_uses_supported_hotkey()
    {
        var (controller, _, _, _, _, _) = await StartedAsync();

        var command = controller.CreateClipboardPasteCommand("hello");

        Assert.Equal("Ctrl+Alt+Shift+V", command.Hotkey);
        Assert.Equal("hello", command.Text);
    }

    [Fact]
    public async Task Disconnect_when_socket_drops_sets_error()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        socket.RaiseDisconnected("transport close");

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        Assert.Contains("transport close", controller.Snapshot.Error);
    }

    [Fact]
    public async Task Time_left_threshold_raises_one_warning()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        var warnings = new List<int>();
        controller.TimeLeftWarning += (_, value) => warnings.Add(value);

        socket.Raise(new ControlEvent(null, 16));
        socket.Raise(new ControlEvent(null, 15));
        socket.Raise(new ControlEvent(null, 14));

        await Wait.UntilAsync(() => controller.Snapshot.TimeLeftMinutes == 14);
        Assert.Equal(new[] { 15 }, warnings);
    }

    [Fact]
    public async Task Client_exit_while_streaming_parks_in_keepalive()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        socket.Emits.Clear();

        launcher.Process.Exit();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.True(controller.Snapshot.KeepAliveEnabled);
        Assert.True(socket.IsConnected);
        await Wait.UntilAsync(() => socket.Emits.Any(e => e.Name == "control" && Equals(e.Payload, "video")));
        Assert.Contains(socket.Emits, e => e.Name == "setstream");
        Assert.DoesNotContain(socket.Emits, e => e.Name == "closestream");
    }

    [Fact]
    public async Task Client_exit_while_connecting_parks_instead_of_cooldown()
    {
        var api = new FakeAntcloudApi { VmAuthDefault = false, ConnectionDefault = false }; // stays in Connecting
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new GateClock();
        var controller = new SessionController(
            api,
            socket,
            launcher,
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions { PinFactory = () => 1234 });

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        var connect = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Connecting);
        // Connecting is shown just before the launch, so wait for the real process.
        await Wait.UntilAsync(() => launcher.Processes.Count == 1);
        launcher.Process.Exit();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await connect;
        Assert.True(socket.IsConnected);
        Assert.NotEqual(SessionState.Cooldown, controller.Snapshot.State);
    }

    [Fact]
    public async Task Connect_with_changed_settings_force_retires_an_unresponsive_hold()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        var gate = GateHoldVideoWait(clock);
        launcher.Process.Exit();
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);

        var hold = launcher.Process;
        hold.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        clock.DelayHandler = null;
        hold.IgnoreQuit = true;

        // A launch-affecting change must still replace the hold-profile client. The hold
        // ignores quit while pairing, so retirement must kill it rather than
        // wait out the vendor reset window.
        var changed = Settings with { Fps = 120 };
        await controller.ConnectAsync(changed);

        Assert.True(hold.Killed);
        Assert.Equal(3, launcher.LaunchCalls);
        Assert.Equal(120, launcher.LastSettings!.Fps);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
    }

    [Fact]
    public async Task Reset_during_a_deliberate_connect_is_ignored()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        launcher.LaunchGate = gate;
        var connect = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Connecting);

        socket.Raise(new ResetEvent());
        await Task.Delay(100);

        Assert.Equal(SessionState.Connecting, controller.Snapshot.State);

        gate.SetResult();
        await connect;
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
    }

    [Fact]
    public async Task Connect_after_stream_loss_replaces_the_dead_client_instead_of_resuming_it()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var controller = new SessionController(
            api,
            socket,
            launcher,
            new FakeTokenStore { Token = "old-refresh" },
            new FakeClock(),
            new SessionControllerOptions
            {
                PinFactory = () => 1234,
                KeepAliveHoldClient = false
            });

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        var dead = launcher.Process;
        controller.FeedClientLogLine(dead, "Control stream received unexpected disconnect event");
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);

        // The process is still alive, but its control/video session is gone.
        // Connect must not show that blank window as Streaming again.
        await controller.ConnectAsync(Settings);

        Assert.True(dead.Killed || dead.HasExited);
        Assert.Equal(2, launcher.LaunchCalls);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
    }

    [Fact]
    public async Task Reconnect_after_client_exit_streams_without_rebooting()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        var gate = GateHoldVideoWait(clock);
        launcher.Process.Exit();
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        clock.DelayHandler = null;

        await controller.ConnectAsync(Settings);

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        // The hold client runs the low keep-warm profile and must never be
        // promoted to the user's session — it is retired and a fresh client is
        // launched with the real settings, which costs one extra launch.
        Assert.Equal(3, launcher.LaunchCalls);
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
    }

    [Fact]
    public async Task Keepalive_same_client_uses_warm_profile_and_restores_full_on_connect()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        await controller.SwitchToKeepAliveAsync(Settings);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.Contains(socket.Emits,
            e => e.Name == "setstream" && Equals(e.Payload, "1080 500 10 10 N"));
        Assert.Equal(1, launcher.LaunchCalls);
        Assert.False(launcher.Process.HasExited);
        Assert.False(launcher.Process.Visible);

        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Contains(socket.Emits,
            e => e.Name == "setstream" && Equals(e.Payload, "1080 10000 60 10 N"));
        Assert.Equal(1, launcher.LaunchCalls);
        Assert.True(launcher.Process.Visible);
    }

    [Fact]
    public async Task KeepAlive_request_from_client_hides_the_same_client()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        controller.SetKeepAliveIntent(true);
        Assert.True(launcher.Process.KeepAliveEnabled);

        var raised = false;
        controller.KeepAliveRequested += (_, _) => raised = true;
        launcher.Process.EmitLine("Antcloud keepalive hide requested");

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.True(raised);
        Assert.Equal(1, launcher.LaunchCalls);
        Assert.False(launcher.Process.HasExited);
        Assert.False(launcher.Process.Visible);
        Assert.True(controller.Snapshot.KeepAliveEnabled);
    }

    [Fact]
    public async Task The_launcher_key_in_the_stream_asks_for_the_launcher_and_leaves_the_stream_alone()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        var asked = 0;
        controller.LauncherRequested += (_, _) => asked++;
        launcher.Process.EmitLine("00:00:10 - SDL Info (0): Antcloud launcher requested");

        Assert.Equal(1, asked);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.True(launcher.Process.Visible);
    }

    [Fact]
    public async Task Leave_action_controls_the_client_keepalive_flag_after_launch_and_changes()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        Assert.Equal(StreamLeaveAction.Ask, controller.LeaveAction);

        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.True(launcher.Process.KeepAliveEnabled);

        controller.SetKeepAliveIntent(false);
        Assert.False(controller.Snapshot.KeepAliveEnabled);
        Assert.True(launcher.Process.KeepAliveEnabled);

        controller.SetKeepAliveIntent(true);
        Assert.True(controller.Snapshot.KeepAliveEnabled);
        Assert.True(launcher.Process.KeepAliveEnabled);

        controller.LeaveAction = StreamLeaveAction.Stop;
        await Wait.UntilAsync(() => !launcher.Process.KeepAliveEnabled);
        Assert.False(launcher.Process.KeepAliveEnabled);

        controller.LeaveAction = StreamLeaveAction.Keep;
        await Wait.UntilAsync(() => launcher.Process.KeepAliveEnabled);
        Assert.True(launcher.Process.KeepAliveEnabled);
    }

    [Fact]
    public async Task Leave_action_stop_before_launch_sends_the_quitting_flag()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        controller.LeaveAction = StreamLeaveAction.Stop;
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        await controller.ConnectAsync(Settings);

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.False(launcher.Process.KeepAliveEnabled);
    }

    [Fact]
    public async Task Adopting_a_running_client_sends_the_leave_action_flag_and_follows_changes()
    {
        var (controller, _, _, launcher, _, _) = Create();
        var attached = new FakeClientProcess();
        launcher.AttachResult = attached;
        await controller.LoginWithRefreshAsync();

        Assert.True(await controller.AdoptRunningClientAsync());
        Assert.True(attached.KeepAliveEnabled);

        controller.LeaveAction = StreamLeaveAction.Stop;
        await Wait.UntilAsync(() => !attached.KeepAliveEnabled);
        Assert.False(attached.KeepAliveEnabled);
    }

    [Fact]
    public async Task Keepalive_hide_request_with_ask_sets_leave_prompt_and_resolve_keep_clears_it()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        launcher.Process.EmitLine("Antcloud keepalive hide requested");

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive &&
                                    controller.Snapshot.LeavePrompt);
        Assert.Equal(StreamLeaveAction.Ask, controller.LeaveAction);
        Assert.False(launcher.Process.Visible);

        await controller.ResolveLeaveAsync(keep: true);

        Assert.False(controller.Snapshot.LeavePrompt);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.True(socket.IsConnected);
        Assert.False(launcher.Process.Killed);
    }

    [Fact]
    public async Task Keepalive_hide_request_with_keep_does_not_set_leave_prompt()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        controller.LeaveAction = StreamLeaveAction.Keep;

        launcher.Process.EmitLine("Antcloud keepalive hide requested");

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => !launcher.Process.Visible);
        await Task.Delay(25);
        Assert.False(controller.Snapshot.LeavePrompt);
    }

    [Fact]
    public async Task Resolve_leave_stop_ends_the_session_and_clears_the_prompt()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        launcher.Process.EmitLine("Antcloud keepalive hide requested");
        await Wait.UntilAsync(() => controller.Snapshot.LeavePrompt);

        await controller.ResolveLeaveAsync(keep: false);

        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);
        Assert.False(controller.Snapshot.LeavePrompt);
        Assert.Equal("stopped", controller.LastStopReason);
        Assert.True(launcher.Process.Killed);
        Assert.False(socket.IsConnected);
    }

    [Fact]
    public async Task Leave_prompt_is_cleared_by_connect_and_stop()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        launcher.Process.EmitLine("Antcloud keepalive hide requested");
        await Wait.UntilAsync(() => controller.Snapshot.LeavePrompt);
        await controller.ConnectAsync(Settings);
        Assert.False(controller.Snapshot.LeavePrompt);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        await controller.SwitchToKeepAliveAsync(Settings);
        launcher.Process.EmitLine("Antcloud keepalive hide requested");
        await Wait.UntilAsync(() => controller.Snapshot.LeavePrompt);
        await controller.StopAsync();
        Assert.False(controller.Snapshot.LeavePrompt);
    }

    [Fact]
    public async Task Leave_prompt_is_cleared_by_error()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        launcher.Process.EmitLine("Antcloud keepalive hide requested");
        await Wait.UntilAsync(() => controller.Snapshot.LeavePrompt);

        socket.Raise(new InactiveEvent("vmissue"));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        Assert.False(controller.Snapshot.LeavePrompt);
    }

    [Fact]
    public async Task Leave_prompt_is_cleared_by_logout()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        launcher.Process.EmitLine("Antcloud keepalive hide requested");
        await Wait.UntilAsync(() => controller.Snapshot.LeavePrompt);

        await controller.LogoutAsync();

        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.False(controller.Snapshot.LeavePrompt);
    }

    [Fact]
    public async Task Quit_combo_while_streaming_with_leave_action_stop_ends_the_session()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        controller.LeaveAction = StreamLeaveAction.Stop;
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        launcher.Process.EmitLine("00:01:00 - Detected quit key combo: Ctrl+F9");
        launcher.Process.Exit();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Cooldown);
        Assert.Equal("stopped", controller.LastStopReason);
        Assert.True(launcher.Process.Killed);
        Assert.Contains(socket.Emits, e => e.Name == "closestream");
        Assert.Equal(1, launcher.LaunchCalls);
    }

    [Fact]
    public async Task Quit_combo_while_streaming_with_ask_still_parks()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(StreamLeaveAction.Ask, controller.LeaveAction);

        launcher.Process.EmitLine("00:01:00 - Detected quit key combo: Ctrl+F9");
        launcher.Process.Exit();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.NotEqual("stopped", controller.LastStopReason);
    }

    [Fact]
    public async Task Hold_profile_options_apply_to_switch_heartbeat_and_replacement()
    {
        var options = new SessionControllerOptions
        {
            PinFactory = () => 1234,
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500),
            HoldFps = 12,
            HoldBitrateKbps = 750
        };
        var (controller, _, socket, launcher, clock, _) = Create(options: options);
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        var foreground = launcher.Process;

        await controller.SwitchToKeepAliveAsync(Settings);
        Assert.Contains(socket.Emits,
            e => e.Name == "setstream" && Equals(e.Payload, "1080 750 12 10 N"));
        Assert.False(foreground.Visible);

        // The heartbeat re-asserts the same configured warm profile.
        socket.Emits.Clear();
        var heartbeat = typeof(SessionController).GetMethod(
            "KeepAliveHeartbeatAsync", BindingFlags.Instance | BindingFlags.NonPublic)!;
        await (Task)heartbeat.Invoke(controller, new object?[] { null })!;
        Assert.Contains(socket.Emits,
            e => e.Name == "setstream" && Equals(e.Payload, "1080 750 12 10 N"));

        // Resuming sends the user's full settings while the window is still
        // hidden, then shows it.
        var fullEmitsWhileHidden = new List<bool>();
        socket.EmitCallback = (name, payload) =>
        {
            if (name == "setstream" && Equals(payload, "1080 10000 60 10 N"))
            {
                fullEmitsWhileHidden.Add(foreground.Visible);
            }
        };
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(new[] { false }, fullEmitsWhileHidden);
        Assert.True(foreground.Visible);
        socket.EmitCallback = null;

        // A lost hidden client starts a replacement with the same configured
        // hold profile.
        await controller.SwitchToKeepAliveAsync(Settings);
        var gate = GateHoldVideoWait(clock);
        foreground.Exit();
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        var hold = launcher.LastSettings!;
        Assert.Equal(12, hold.Fps);
        Assert.Equal(750, hold.BitrateKbps);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task Client_loss_while_streaming_parks_at_risk_and_replaces_with_user_profile()
    {
        var user = Settings with
        {
            Resolution = ResolutionTier.P1440,
            Aspect = AspectRatio.R16x10,
            Codec = VideoCodec.Hevc,
            Decoder = VideoDecoder.Hardware,
            QuitAfter = true,
            AutoPair = true,
            Fps = 120,
            BitrateKbps = 20000,
            DisplayMode = DisplayMode.Fullscreen,
            MuteOnFocusLoss = false,
            Hdr = true
        };
        var (controller, _, socket, launcher, clock, _) = Create();
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = user });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(user);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        var gate = GateHoldVideoWait(clock);
        launcher.Process.Exit();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        var replacement = launcher.Process;
        var hold = launcher.LastSettings!;
        Assert.Equal(ResolutionTier.P1440, hold.Resolution);
        Assert.Equal(AspectRatio.R16x10, hold.Aspect);
        Assert.Equal(VideoCodec.Hevc, hold.Codec);
        Assert.Equal(VideoDecoder.Hardware, hold.Decoder);
        Assert.False(hold.QuitAfter);
        Assert.True(hold.AutoPair);
        Assert.Equal(DisplayMode.Windowed, hold.DisplayMode);
        Assert.True(hold.MuteOnFocusLoss);
        Assert.True(hold.Hdr);
        Assert.Equal(10, hold.Fps);
        Assert.Equal(500, hold.BitrateKbps);
        Assert.True(replacement.Visible == false);
        Assert.True(controller.Snapshot.HoldAtRisk);
        Assert.Equal(1, launcher.MaxLiveClientsAtLaunch);
        Assert.Contains(socket.Emits,
            e => e.Name == "setstream" && Equals(e.Payload, "1440 500 10 10 W"));

        // Only the replacement's own video report clears the risk flag.
        replacement.EmitLine("00:00:14 - SDL Info (0): Video stream is 2560x1600x10 (format 0x100)");
        await Wait.UntilAsync(() => !controller.Snapshot.HoldAtRisk);
        Assert.Equal(2, launcher.LaunchCalls);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task The_reason_a_stream_ended_stays_until_the_next_stream()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        await StreamAsync(controller, socket);
        var gate = GateHoldVideoWait(clock);
        var old = launcher.Process;

        old.EmitLine("00:17:45 - SDL Error (0): Stream failure: weak-network");
        old.EmitLine("00:17:45 - SDL Error (0): Connection terminated: -102");
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        Assert.Equal("weak-network", controller.Snapshot.StreamFailure);

        // The hidden client that holds the PC is not a stream the user watched:
        // neither its success nor its own trouble changes the reason.
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x10");
        await Wait.UntilAsync(() => !controller.Snapshot.HoldAtRisk);
        launcher.Process.EmitLine("00:00:15 - SDL Error (0): Stream failure: host");
        Assert.Equal("weak-network", controller.Snapshot.StreamFailure);
        gate.TrySetResult();
        clock.DelayHandler = null;

        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.StreamFailure);
    }

    [Fact]
    public async Task A_broken_control_stream_counts_as_a_lost_connection()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        await StreamAsync(controller, socket);
        var gate = GateHoldVideoWait(clock);

        launcher.Process.EmitLine("00:00:53 - SDL Info (0): Control stream received unexpected disconnect event");

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.Equal("lost", controller.Snapshot.StreamFailure);
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task A_lost_stream_may_finish_its_video_before_it_is_replaced()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        await StreamAsync(controller, socket);
        var gate = GateHoldVideoWait(clock);
        var old = launcher.Process;
        var asked = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var video = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        controller.BeforeClientStop = () =>
        {
            asked.TrySetResult();
            return video.Task;
        };

        old.EmitLine("00:17:45 - SDL Error (0): Connection terminated: -1");
        await asked.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await Task.Delay(40);
        Assert.False(old.Killed);
        Assert.Equal(1, launcher.LaunchCalls);

        video.TrySetResult();
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2);
        Assert.True(old.HasExited);
        Assert.Equal(1, launcher.MaxLiveClientsAtLaunch);
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task Hiding_a_healthy_stream_gives_no_reason()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        await StreamAsync(controller, socket);
        await controller.SwitchToKeepAliveAsync(Settings);

        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.StreamFailure);
    }

    [Fact]
    public async Task A_stream_that_never_opened_is_held_with_its_reason()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        await StreamAsync(controller, socket);
        var gate = GateHoldVideoWait(clock);

        // The service can call the PC connected before any picture came. The
        // window then gives up by itself, and its exit is what the app sees.
        launcher.Process.EmitLine("00:01:06 - SDL Error (0): Stream failure: unreachable");
        launcher.Process.Exit();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.Equal("unreachable", controller.Snapshot.StreamFailure);

        await controller.StopAsync();
        Assert.Null(controller.Snapshot.StreamFailure);
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task Network_loss_replaces_a_live_client_without_running_two_clients()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        var old = launcher.Process;

        var gate = GateHoldVideoWait(clock);
        old.EmitLine("00:17:45 - SDL Error (0): Connection terminated: -1");

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        var replacement = launcher.Process;
        Assert.NotSame(old, replacement);
        Assert.True(old.Killed || old.HasExited);
        Assert.Equal(1, launcher.MaxLiveClientsAtLaunch);
        Assert.True(controller.Snapshot.HoldAtRisk);
        Assert.False(replacement.Visible);

        // A buffered video line from the retired process must not clear the
        // risk attached to the replacement.
        old.EmitLine("00:17:46 - SDL Info (0): Video stream is 1920x1080x60");
        await Task.Delay(25);
        Assert.True(controller.Snapshot.HoldAtRisk);

        replacement.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        await Wait.UntilAsync(() => !controller.Snapshot.HoldAtRisk);
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task Client_loss_while_keepalive_sets_risk_and_replaces_the_hidden_client()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        await controller.SwitchToKeepAliveAsync(Settings);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.False(controller.Snapshot.HoldAtRisk);
        var old = launcher.Process;

        var gate = GateHoldVideoWait(clock);
        old.EmitLine("00:17:45 - SDL Error (0): Control stream received unexpected disconnect event");

        await Wait.UntilAsync(() => launcher.LaunchCalls == 2);
        Assert.True(old.Killed || old.HasExited);
        Assert.Equal(1, launcher.MaxLiveClientsAtLaunch);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.True(controller.Snapshot.HoldAtRisk);
        Assert.False(launcher.Process.Visible);

        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        await Wait.UntilAsync(() => !controller.Snapshot.HoldAtRisk);
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task Hold_replacement_without_video_is_killed_retried_and_keeps_risk_when_budget_exhausts()
    {
        var options = new SessionControllerOptions
        {
            PinFactory = () => 1234,
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500),
            HoldClientLaunchMaxPerWindow = 2
        };
        var (controller, _, socket, launcher, _, _) = Create(options: options);
        var diagnostics = new List<string>();
        controller.Diagnostic += (_, message) =>
        {
            lock (diagnostics)
            {
                diagnostics.Add(message);
            }
        };
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        // FakeClock makes the 15 s video wait elapse instantly, so both
        // allowed attempts time out and are killed before the budget stops.
        launcher.Process.Exit();

        await Wait.UntilAsync(() => launcher.LaunchCalls == 3);
        await Wait.UntilAsync(() =>
        {
            lock (diagnostics)
            {
                return diagnostics.Any(message =>
                    message.Contains("recovery exhausted", StringComparison.Ordinal));
            }
        });

        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.True(controller.Snapshot.HoldAtRisk);
        Assert.Equal(3, launcher.LaunchCalls);
        Assert.True(launcher.Processes[1].Killed);
        Assert.True(launcher.Processes[2].Killed);
        Assert.Equal(1, launcher.MaxLiveClientsAtLaunch);
        lock (diagnostics)
        {
            Assert.Contains(diagnostics, message =>
                message.Contains("produced no video", StringComparison.Ordinal));
            Assert.Contains(diagnostics, message =>
                message.Contains("recovery exhausted", StringComparison.Ordinal));
        }
    }

    [Fact]
    public async Task Hold_replacement_logging_a_startup_step_at_12s_and_video_at_20s_is_kept()
    {
        var options = new SessionControllerOptions
        {
            PinFactory = () => 1234,
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500)
        };
        var (controller, _, socket, launcher, clock, _) = Create(options: options);
        var diagnostics = new List<string>();
        controller.Diagnostic += (_, message) =>
        {
            lock (diagnostics)
            {
                diagnostics.Add(message);
            }
        };
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        var polls = 0;
        clock.DelayHandler = (delay, _) =>
        {
            if (delay != TimeSpan.FromMilliseconds(250))
            {
                return Task.CompletedTask;
            }

            var poll = Interlocked.Increment(ref polls);
            if (poll == 48)
            {
                launcher.Process.EmitLine("00:00:09 - Qt Info: Starting RTSP handshake...");
            }
            else if (poll == 80)
            {
                launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
            }

            return Task.CompletedTask;
        };
        launcher.Process.Exit();

        await Wait.UntilAsync(() =>
        {
            lock (diagnostics)
            {
                return diagnostics.Any(message =>
                    message.Contains("client video started", StringComparison.Ordinal));
            }
        });
        clock.DelayHandler = null;

        Assert.Equal(2, launcher.LaunchCalls);
        Assert.False(launcher.Processes[1].Killed);
        lock (diagnostics)
        {
            Assert.DoesNotContain(diagnostics, message =>
                message.Contains("produced no video", StringComparison.Ordinal));
        }
    }

    [Fact]
    public async Task Hold_replacement_without_progress_is_replaced_after_15s_as_before()
    {
        var options = new SessionControllerOptions
        {
            PinFactory = () => 1234,
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500),
            HoldClientLaunchMaxPerWindow = 1
        };
        var (controller, _, socket, launcher, clock, _) = Create(options: options);
        var diagnostics = new List<string>();
        var polls = 0;
        var pollsAtReplacement = -1;
        controller.Diagnostic += (_, message) =>
        {
            lock (diagnostics)
            {
                diagnostics.Add(message);
                if (message.Contains("produced no video", StringComparison.Ordinal))
                {
                    pollsAtReplacement = Volatile.Read(ref polls);
                }
            }
        };
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        clock.DelayHandler = (delay, _) =>
        {
            if (delay == TimeSpan.FromMilliseconds(250))
            {
                Interlocked.Increment(ref polls);
            }

            return Task.CompletedTask;
        };
        launcher.Process.Exit();

        await Wait.UntilAsync(() =>
        {
            lock (diagnostics)
            {
                return diagnostics.Any(message =>
                    message.Contains("recovery exhausted", StringComparison.Ordinal));
            }
        });
        clock.DelayHandler = null;

        Assert.Equal(2, launcher.LaunchCalls);
        Assert.True(launcher.Processes[1].Killed);
        lock (diagnostics)
        {
            Assert.Equal(60, pollsAtReplacement);
            Assert.Contains(diagnostics, message =>
                message.Contains("produced no video within 15s", StringComparison.Ordinal));
        }
    }

    [Fact]
    public async Task Hold_replacement_making_progress_again_and_again_is_replaced_at_45s_at_the_latest()
    {
        var options = new SessionControllerOptions
        {
            PinFactory = () => 1234,
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500),
            HoldClientLaunchMaxPerWindow = 1
        };
        var (controller, _, socket, launcher, clock, _) = Create(options: options);
        var diagnostics = new List<string>();
        var polls = 0;
        var pollsAtReplacement = -1;
        controller.Diagnostic += (_, message) =>
        {
            lock (diagnostics)
            {
                diagnostics.Add(message);
                if (message.Contains("produced no video", StringComparison.Ordinal))
                {
                    pollsAtReplacement = Volatile.Read(ref polls);
                }
            }
        };
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        clock.DelayHandler = (delay, _) =>
        {
            if (delay != TimeSpan.FromMilliseconds(250))
            {
                return Task.CompletedTask;
            }

            var poll = Interlocked.Increment(ref polls);
            if (poll == 48)
            {
                launcher.Process.EmitLine("00:00:09 - Qt Info: Launch response: ok");
            }
            else if (poll == 96)
            {
                launcher.Process.EmitLine("00:00:10 - Qt Info: Initializing platform...");
            }
            else if (poll == 144)
            {
                launcher.Process.EmitLine("00:00:11 - Qt Info: Initializing audio stream...");
            }
            else if (poll == 160)
            {
                launcher.Process.EmitLine("00:00:12 - Qt Info: Starting RTSP handshake...");
            }

            return Task.CompletedTask;
        };
        launcher.Process.Exit();

        await Wait.UntilAsync(() =>
        {
            lock (diagnostics)
            {
                return diagnostics.Any(message =>
                    message.Contains("recovery exhausted", StringComparison.Ordinal));
            }
        });
        clock.DelayHandler = null;

        Assert.Equal(2, launcher.LaunchCalls);
        Assert.True(launcher.Processes[1].Killed);
        lock (diagnostics)
        {
            Assert.Equal(180, pollsAtReplacement);
            Assert.Contains(diagnostics, message =>
                message.Contains("produced no video within 45s", StringComparison.Ordinal));
        }
    }

    [Fact]
    public async Task Hold_replacement_logging_the_same_startup_step_again_does_not_extend_the_15s()
    {
        var options = new SessionControllerOptions
        {
            PinFactory = () => 1234,
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500),
            HoldClientLaunchMaxPerWindow = 1
        };
        var (controller, _, socket, launcher, clock, _) = Create(options: options);
        var diagnostics = new List<string>();
        var polls = 0;
        var pollsAtReplacement = -1;
        controller.Diagnostic += (_, message) =>
        {
            lock (diagnostics)
            {
                diagnostics.Add(message);
                if (message.Contains("produced no video", StringComparison.Ordinal))
                {
                    pollsAtReplacement = Volatile.Read(ref polls);
                }
            }
        };
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        clock.DelayHandler = (delay, _) =>
        {
            if (delay != TimeSpan.FromMilliseconds(250))
            {
                return Task.CompletedTask;
            }

            var poll = Interlocked.Increment(ref polls);
            if (poll == 48 || poll == 96 || poll == 144)
            {
                launcher.Process.EmitLine("00:00:09 - Qt Info: Starting RTSP handshake...");
            }

            return Task.CompletedTask;
        };
        launcher.Process.Exit();

        await Wait.UntilAsync(() =>
        {
            lock (diagnostics)
            {
                return diagnostics.Any(message =>
                    message.Contains("recovery exhausted", StringComparison.Ordinal));
            }
        });
        clock.DelayHandler = null;

        Assert.Equal(2, launcher.LaunchCalls);
        Assert.True(launcher.Processes[1].Killed);
        lock (diagnostics)
        {
            Assert.Equal(108, pollsAtReplacement);
            Assert.Contains(diagnostics, message =>
                message.Contains("produced no video within 27s", StringComparison.Ordinal));
        }
    }

    [Theory]
    [InlineData("00:00:01 - Qt Info: Launch response: {\"ok\":true}", 1)]
    [InlineData("00:00:02 - Qt Info: Initializing platform...", 2)]
    [InlineData("00:00:03 - Qt Info: Initializing audio stream...", 3)]
    [InlineData("00:00:04 - Qt Info: Starting RTSP handshake...", 4)]
    [InlineData("00:00:05 - Qt Info: Initializing control stream...", 5)]
    [InlineData("00:00:06 - Qt Info: Initializing video stream...", 6)]
    [InlineData("00:00:07 - Qt Info: Initializing input stream...", 7)]
    [InlineData("00:00:08 - SDL Info (0): Video stream is 1920x1080x60", 0)]
    [InlineData("00:00:09 - Qt Info: nothing to report", 0)]
    [InlineData("", 0)]
    [InlineData(null, 0)]
    public void Hold_client_startup_steps_are_recognized(string? line, int step)
    {
        Assert.Equal(step, SessionController.HoldClientStartStep(line));
    }

    [Fact]
    public async Task Connect_during_hold_recovery_retires_the_replacement_without_a_second_client()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        var gate = GateHoldVideoWait(clock);
        launcher.Process.Exit();
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        var replacement = launcher.Process;

        var reconnect = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => replacement.Killed || replacement.HasExited);
        gate.TrySetResult();
        clock.DelayHandler = null;
        await reconnect;

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(3, launcher.LaunchCalls);
        Assert.Equal(1, launcher.MaxLiveClientsAtLaunch);
    }

    [Fact]
    public async Task Hold_client_uses_the_low_resource_profile()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        var gate = GateHoldVideoWait(clock);
        launcher.Process.Exit();
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2);

        var hold = launcher.LastSettings!;
        Assert.Equal(ResolutionTier.P1080, hold.Resolution);
        Assert.Equal(10, hold.Fps);
        Assert.Equal(500, hold.BitrateKbps);
        Assert.Equal(VideoCodec.Auto, hold.Codec);
        Assert.Equal(DisplayMode.Windowed, hold.DisplayMode);
        Assert.True(hold.AutoPair);
        Assert.True(hold.MuteOnFocusLoss);
        Assert.Contains(socket.Emits,
            e => e.Name == "setstream" && Equals(e.Payload, "1080 500 10 10 N"));
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task Hold_client_authenticates_the_pin_it_was_launched_with()
    {
        var pins = new Queue<int>(new[] { 1234, 5678 });
        var (controller, api, socket, launcher, clock, _) = Create(() => pins.Dequeue());
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        var gate = GateHoldVideoWait(clock);
        launcher.Process.Exit();
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        await Wait.UntilAsync(() => api.LastPin == "5678");

        Assert.Equal(5678, launcher.LastPin);
        Assert.True(api.VmAuthCalls >= 2);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        clock.DelayHandler = null;
    }

    [Fact]
    public async Task Reconnect_while_hold_client_is_pairing_does_not_claim_streaming()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        var gate = GateHoldVideoWait(clock);
        launcher.Process.Exit();
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2 && launcher.Process.IsHeard);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        gate.TrySetResult();
        clock.DelayHandler = null;
        launcher.Process.EmitLine("00:00:03 - Qt Info: Pairing with \"203.0.113.143\" before streaming");

        await controller.ConnectAsync(Settings);

        // The hold client is retired rather than resumed (it only ever carried
        // the low keep-warm profile), so the pairing state of that throwaway
        // client can no longer leak into the user's session.
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(3, launcher.LaunchCalls);
    }

    /// <summary>
    /// A gated clock keeps RecoverFromHoldPairingFailureAsync parked before it
    /// can replace the failed hold client, which is the state left behind once
    /// the pairing-retry cap is hit: the failed process is still attached.
    /// </summary>
    private static (SessionController Controller, FakeSocketSession Socket, FakeClientLauncher Launcher) CreateWithGatedRecovery()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var controller = new SessionController(
            api,
            socket,
            launcher,
            new FakeTokenStore { Token = "old-refresh" },
            new GateClock(),
            new SessionControllerOptions { PinFactory = () => 1234 });
        return (controller, socket, launcher);
    }

    [Fact]
    public async Task Connect_renews_a_sign_in_when_the_clock_was_set_back()
    {
        var (controller, api, socket, _, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        var before = api.RefreshCalls;

        clock.UtcNow -= TimeSpan.FromMinutes(30);
        await controller.ConnectAsync(Settings);

        Assert.Equal(before + 1, api.RefreshCalls);
    }

    private static async Task<(SessionController Controller, FakeSocketSession Socket, FakeClientLauncher Launcher)> HoldClientWithPairingFailureAsync(
        string failureLine)
    {
        var (controller, socket, launcher) = CreateWithGatedRecovery();
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        await controller.SwitchToKeepAliveAsync(Settings);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);

        launcher.Process.EmitLine(failureLine);
        return (controller, socket, launcher);
    }

    [Fact]
    public async Task Reconnect_after_a_hold_pairing_failure_does_not_claim_streaming()
    {
        var (controller, _, _) = await HoldClientWithPairingFailureAsync(
            "00:00:12 - Qt Warning: Pairing failed with \"203.0.113.143\": unable to pair");

        await controller.ConnectAsync(Settings);

        Assert.NotEqual(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        Assert.Contains("pair", controller.Snapshot.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task Reconnect_after_a_hold_pairing_timeout_does_not_claim_streaming()
    {
        var (controller, _, _) = await HoldClientWithPairingFailureAsync(
            "00:00:30 - Qt Warning: Pairing with \"203.0.113.143\" timed out");

        await controller.ConnectAsync(Settings);

        Assert.NotEqual(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        Assert.Contains("timed out", controller.Snapshot.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task Pairing_failure_does_not_block_a_fresh_launch_after_dismiss()
    {
        var (controller, _, launcher) = await HoldClientWithPairingFailureAsync(
            "00:00:12 - Qt Warning: Pairing failed with \"203.0.113.143\": unable to pair");

        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        var launchesAfterFailure = launcher.LaunchCalls;

        // The PC is still on, so it must stay possible to stop it.
        controller.DismissError();
        Assert.Equal(SessionState.Ready, controller.Snapshot.State);

        await controller.ConnectAsync(Settings);

        Assert.Equal(launchesAfterFailure + 1, launcher.LaunchCalls);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
    }

    [Fact]
    public async Task Changing_launch_settings_while_held_restarts_with_new_settings()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        await controller.SwitchToKeepAliveAsync(Settings);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        var oldClient = launcher.Process;

        var changed = Settings with { AbsoluteMouse = true, DisplayMode = DisplayMode.Windowed };
        await controller.ConnectAsync(changed);

        // A mouse/display mode change cannot be applied to the running client;
        // Connect must relaunch it with the new launch arguments.
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(2, launcher.LaunchCalls);
        Assert.True(launcher.LastSettings!.AbsoluteMouse);
        Assert.Equal(DisplayMode.Windowed, launcher.LastSettings.DisplayMode);
        Assert.True(oldClient.HasExited || oldClient.Killed);
    }

    [Fact]
    public async Task Overlapping_connect_while_launching_ignores_the_second_click()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        launcher.LaunchGate = gate;

        var first = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 1);
        var second = controller.ConnectAsync(Settings);
        await Task.Delay(50);

        // The second click must be ignored while the first launch is in flight.
        Assert.Equal(1, launcher.LaunchCalls);

        gate.SetResult();
        await first;
        await second;

        Assert.Equal(1, launcher.LaunchCalls);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
    }

    [Fact]
    public async Task Start_after_socket_loss_offers_reconnect_to_the_existing_vm()
    {
        var (controller, api, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(1, socket.ConnectCalls);

        socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        controller.DismissError();

        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(1, launcher.LaunchCalls);
        Assert.Equal(1, socket.ConnectCalls);
        Assert.Equal(SessionState.Ready, controller.Snapshot.State);
        Assert.True(controller.Snapshot.ReconnectOffered);
        Assert.Equal("203.0.113.143", controller.Snapshot.VmIp);
        Assert.True(api.GetVmIpCalls >= 1);
        Assert.DoesNotContain(clock.Delays, d => d >= TimeSpan.FromSeconds(45));
    }

    [Fact]
    public async Task Start_after_a_stream_error_waits_for_the_session_lease()
    {
        var (controller, api, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        socket.Raise(new InactiveEvent("vmissue"));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        Assert.False(socket.IsConnected);
        api.VmIp = string.Empty; // no live VM to reattach to

        controller.DismissError();
        var connects = socket.ConnectCalls;
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        // The new socket must wait out the 90 s lease, not race it.
        Assert.Contains(clock.Delays, d => d >= TimeSpan.FromSeconds(90));
        Assert.True(socket.ConnectCalls > connects);
        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
    }

    [Fact]
    public async Task Duplicate_connect_does_not_launch_a_second_client()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        await controller.ConnectAsync(Settings);
        await controller.ConnectAsync(Settings);

        Assert.Equal(1, launcher.LaunchCalls);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
    }

    [Fact]
    public async Task Logout_clears_token_and_returns_to_logged_out()
    {
        var (controller, _, _, _, _, tokens) = await StartedAsync();

        await controller.LogoutAsync();

        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(tokens.Token);
        Assert.Equal(1, tokens.Clears);
        Assert.Null(controller.Plan);
    }

    [Fact]
    public async Task Logout_mid_stream_kills_client_disconnects_socket_and_ends_logged_out()
    {
        var (controller, _, socket, launcher, _, tokens) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.False(launcher.Process.HasExited);
        socket.Emits.Clear();

        await controller.LogoutAsync();

        // Q-1: signing out mid-stream must tear the session down: no client
        // process left running, no control socket, state LoggedOut, and the
        // credentials still cleared.
        Assert.True(launcher.Process.Killed);
        Assert.True(launcher.Process.HasExited);
        Assert.False(socket.IsConnected);
        Assert.Contains(socket.Emits, e => e.Name == "closestream");
        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(tokens.Token);
        Assert.Equal(1, tokens.Clears);
        Assert.Null(controller.Plan);
    }

    [Fact]
    public async Task Retired_client_pairing_failure_line_cannot_fail_the_replacement_session()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        var retired = launcher.Process;

        // Changing a launch-affecting setting replaces the held client.
        await controller.SwitchToKeepAliveAsync(Settings);
        var restarted = Settings with { Fps = 120 };
        await controller.ConnectAsync(restarted);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        var current = launcher.Process;
        Assert.NotSame(retired, current);

        // The retired process flushes a late pairing-failure line while the
        // replacement client is already the current one.
        retired.EmitLine("Pairing failed: PIN mismatch");

        await controller.SwitchToKeepAliveAsync(restarted);
        await controller.ConnectAsync(restarted);

        // The replacement session must be judged on its own client's lines,
        // not poisoned by the retired one's teardown output.
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
        Assert.False(current.Killed);
    }

    [Fact]
    public async Task Retired_client_video_line_cannot_claim_streaming_for_the_new_launch()
    {
        var (controller, api, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        var retired = launcher.Process;

        await controller.SwitchToKeepAliveAsync(Settings);

        // Make the API status unusable so the only way the new launch could
        // reach Streaming is the stale video marker of the retired client.
        api.ConnectionDefault = false;
        launcher.LaunchGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var restarted = Settings with { Fps = 120 };
        var connect = controller.ConnectAsync(restarted);

        // The launch is gated after the new session's pairing/video flags
        // were reset; the dying old client flushes its last video line into
        // exactly this window.
        await Wait.UntilAsync(() => launcher.LaunchCalls == 2);
        retired.EmitLine("Video stream is 1920x1080x120 (format 0x100)");
        launcher.LaunchGate.TrySetResult();

        await Assert.ThrowsAsync<InvalidOperationException>(() => connect);

        // The stale marker must not have flipped the new launch to Streaming.
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
    }

    /// <summary>
    /// A vendor-side death is not the user's doing: no cooldown may be charged,
    /// or the Retry button bounces straight back to the Cooldown screen.
    /// </summary>
    [Fact]
    public async Task Vendor_reset_does_not_charge_a_cooldown()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        socket.Raise(new ResetEvent());

        await Wait.UntilAsync(() => controller.Snapshot.State is SessionState.Idle or SessionState.Cooldown);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
    }

    /// <summary>
    /// A user pressing End session did choose to stop, so the cooldown stands.
    /// </summary>
    [Fact]
    public async Task User_stop_still_charges_a_cooldown()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        await controller.StopAsync();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Cooldown);
    }

    /// <summary>
    /// Zero plan minutes is a vendor-side end, not a user stop.
    /// </summary>
    [Fact]
    public async Task Plan_exhaustion_does_not_charge_a_cooldown()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        socket.Raise(new ControlEvent(null, 0));

        await Wait.UntilAsync(() => controller.Snapshot.State is SessionState.Idle or SessionState.Cooldown);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
    }

    [Fact]
    public async Task Zero_time_left_stops_the_session()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();

        socket.Raise(new ControlEvent(null, 0));

        // Running out of plan minutes is not a user stop: it must not charge a
        // cooldown, so the user can top up and start again immediately.
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Idle);
        Assert.Contains(socket.Emits, e => e.Name == "closestream");
    }

    [Fact]
    public async Task Dismiss_error_returns_to_idle()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new InactiveEvent("vmissue"));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);

        controller.DismissError();

        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
    }

    [Fact]
    public async Task Switch_to_keepalive_kills_client_but_keeps_socket()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);

        await controller.SwitchToKeepAliveAsync(Settings);

        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.False(launcher.Process.HasExited);
        Assert.False(launcher.Process.Visible);
        Assert.False(launcher.Process.Killed);
        Assert.True(socket.IsConnected);
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
        Assert.DoesNotContain(socket.Emits, e => e.Name == "closestream");
    }

    [Fact]
    public async Task Keepalive_checkbox_only_sets_intent_and_end_session_parks()
    {
        var (controller, _, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        socket.Emits.Clear();

        controller.SetKeepAliveIntent(true);

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.True(controller.Snapshot.KeepAliveEnabled);
        Assert.Empty(socket.Emits);

        await controller.DisconnectAsync();

        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        Assert.DoesNotContain(socket.Emits, e => e.Name == "closestream");
    }

    [Fact]
    public async Task Six_keepalive_reconnect_cycles_stay_streaming()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        for (var cycle = 0; cycle < 6; cycle++)
        {
            await controller.SwitchToKeepAliveAsync(Settings);
            Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);

            await controller.ConnectAsync(Settings);
            Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        }

        Assert.Equal(1, launcher.LaunchCalls);
        Assert.NotEqual(SessionState.Cooldown, controller.Snapshot.State);
    }

    [Fact]
    public async Task Start_reuses_the_live_socket_after_keepalive()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        await controller.SwitchToKeepAliveAsync(Settings);
        Assert.Equal(SessionState.KeepAlive, controller.Snapshot.State);
        var connects = socket.ConnectCalls;
        var launches = launcher.LaunchCalls;

        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Ready, controller.Snapshot.State);
        Assert.Equal(connects, socket.ConnectCalls);
        Assert.Equal(launches, launcher.LaunchCalls);
        Assert.False(controller.Snapshot.KeepAliveEnabled);
    }

    [Fact]
    public async Task Error_does_not_start_a_cooldown()
    {
        var (controller, api, socket, _, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        socket.Raise(new InactiveEvent("vmissue"));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        api.VmIp = string.Empty; // force the new-session path

        controller.DismissError();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
        Assert.NotEqual(SessionState.Cooldown, controller.Snapshot.State);
    }

    [Fact]
    public async Task End_cooldown_returns_to_idle_and_allows_start()
    {
        var (controller, _, _, _, clock, _) = await StartedAsync();
        await controller.StopAsync();
        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);

        clock.UtcNow = clock.UtcNow.AddSeconds(91);
        controller.EndCooldown();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
    }

    [Fact]
    public async Task End_cooldown_without_waiting_allows_start_without_cooldown_error()
    {
        var (controller, _, _, _, _, _) = await StartedAsync();
        await controller.StopAsync();
        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);

        controller.EndCooldown();
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
    }

    [Fact]
    public async Task Night_plan_outside_window_blocks_start()
    {
        var (controller, api, _, _, _, _) = Create();
        api.User = api.User with { CurrentPlan = "SupultimateNyt" };
        api.Realtime = new DateTimeOffset(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);
        await controller.LoginWithRefreshAsync();

        var exception = await Assert.ThrowsAsync<InvalidOperationException>(
            () => controller.StartAsync(new StartSessionOptions { Settings = Settings }));

        Assert.Contains("00:30", exception.Message);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
    }

    [Fact]
    public async Task Night_plan_inside_window_allows_start()
    {
        var (controller, api, _, _, _, _) = Create();
        api.User = api.User with { CurrentPlan = "SupultimateNyt" };
        api.Realtime = new DateTimeOffset(2026, 10, 27, 1, 0, 0, TimeSpan.Zero);
        await controller.LoginWithRefreshAsync();

        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
    }

    [Fact]
    public async Task Connect_skips_control_video_emit_when_rejoin_has_no_socket()
    {
        var (controller, api, socket, launcher, _, _) = Create();
        await controller.LoginWithRefreshAsync();
        Assert.True(await controller.TryOfferReconnectAsync());
        socket.ConnectException = new InvalidOperationException("Socket is not connected.");
        api.ConnectionDefault = false;
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        api.CheckConnectionGate = gate;

        var connect = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 1 && api.CheckConnectionCalls >= 2);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");
        gate.SetResult();
        await connect.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
        Assert.False(launcher.Process.Killed);
        Assert.False(socket.IsConnected);
        Assert.DoesNotContain(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
    }

    [Fact]
    public async Task Connect_logs_control_video_emit_failure_after_video_started()
    {
        var (controller, api, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        var logged = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        controller.Diagnostic += (_, line) =>
        {
            if (line.Contains("control video emit failed", StringComparison.OrdinalIgnoreCase))
            {
                logged.TrySetResult();
            }
        };
        socket.ControlVideoEmitException = new InvalidOperationException("control emit failed");
        api.ConnectionDefault = false;
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        api.CheckConnectionGate = gate;

        var connect = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 1 && api.CheckConnectionCalls >= 1);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");
        gate.SetResult();
        await connect.WaitAsync(TimeSpan.FromSeconds(5));
        await logged.Task.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
        Assert.False(launcher.Process.Killed);
    }

    [Fact]
    public async Task Inactive_dual_during_start_resolves_vm_and_offers_reconnect()
    {
        var resolver = new FakeVmAddressResolver { Result = "100.64.10.5" };
        var (controller, api, socket, launcher, clock, _) = Create(resolver: resolver);
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        socket.Raise(new InactiveEvent("dual"));

        await Wait.UntilAsync(() =>
            controller.Snapshot.State == SessionState.Ready && controller.Snapshot.ReconnectOffered);
        Assert.Equal("100.64.10.5", controller.Snapshot.VmIp);
        Assert.True(api.GetVmIpCalls >= 1);
        Assert.True(resolver.Calls >= 1);
        Assert.Contains("203.0.113.143", resolver.Inputs);
        Assert.Null(controller.Snapshot.Error);
        Assert.False(socket.IsConnected);
        Assert.True(socket.DisconnectCalls >= 1);
        Assert.Equal(0, launcher.LaunchCalls);
        Assert.DoesNotContain(clock.Delays, d => d >= TimeSpan.FromSeconds(45));
    }

    [Fact]
    public async Task Inactive_dual_without_a_vm_surfaces_the_existing_dual_error()
    {
        var (controller, api, socket, _, clock, _) = Create();
        api.VmIp = string.Empty;
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        socket.Raise(new InactiveEvent("dual"));

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        Assert.Contains("dual", controller.Snapshot.Error, StringComparison.OrdinalIgnoreCase);
        Assert.True(api.GetVmIpCalls >= 1);
        Assert.False(socket.IsConnected);
        Assert.DoesNotContain(clock.Delays, d => d >= TimeSpan.FromSeconds(45));
    }

    [Fact]
    public async Task Duplicate_inactive_dual_while_resolving_does_not_error()
    {
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var (controller, api, socket, _, _, _) = Create();
        api.GetVmIpStarted = started;
        api.GetVmIpGate = gate;
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        socket.Raise(new InactiveEvent("dual"));
        await started.Task.WaitAsync(TimeSpan.FromSeconds(5));
        socket.Raise(new InactiveEvent("dual"));
        await Task.Delay(50);

        Assert.NotEqual(SessionState.Error, controller.Snapshot.State);

        gate.SetResult();
        await Wait.UntilAsync(() =>
            controller.Snapshot.State == SessionState.Ready && controller.Snapshot.ReconnectOffered);

        Assert.Equal("203.0.113.143", controller.Snapshot.VmIp);
        Assert.Null(controller.Snapshot.Error);
        Assert.Equal(1, api.GetVmIpCalls);
    }

    [Fact]
    public async Task Socket_disconnect_while_streaming_with_video_retries_in_background()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");
        socket.ConnectException = new InvalidOperationException("socket still down");
        var exhausted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        controller.Diagnostic += (_, line) =>
        {
            if (line.Contains("retries exhausted", StringComparison.OrdinalIgnoreCase))
            {
                exhausted.TrySetResult();
            }
        };
        var connectsBefore = socket.ConnectCalls;

        socket.RaiseDisconnected("transport close");
        await exhausted.Task.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
        Assert.False(launcher.Process.Killed);
        Assert.False(launcher.Process.HasExited);
        Assert.True(socket.ConnectCalls >= connectsBefore + 3);
        Assert.Contains(TimeSpan.FromSeconds(15), clock.Delays);
        Assert.Contains(TimeSpan.FromSeconds(30), clock.Delays);
    }

    [Fact]
    public async Task Late_dual_after_background_socket_reconnect_keeps_the_stream()
    {
        var (controller, _, socket, launcher, clock, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");
        var firstWait = 1;
        // The first delay is the retry backoff; the answer window must really last.
        clock.DelayHandler = (_, ct) => Interlocked.Exchange(ref firstWait, 0) == 1
            ? Task.CompletedTask
            : Task.Delay(TimeSpan.FromSeconds(2), ct);
        var refused = 0;
        // The real server answers shortly after the connect, not during it.
        socket.ConnectedCallback = () => _ = Task.Run(async () =>
        {
            await Task.Delay(5);
            Interlocked.Increment(ref refused);
            socket.Raise(new InactiveEvent("dual"));
        });

        socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => Volatile.Read(ref refused) >= 1);
        await Task.Delay(100);

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.False(launcher.Process.Killed);
    }

    [Fact]
    public async Task Reset_while_streaming_with_video_still_stops_the_stream()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");

        socket.Raise(new ResetEvent());

        await Wait.UntilAsync(() => controller.Snapshot.State is SessionState.Idle or SessionState.Cooldown);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
        Assert.True(launcher.Process.Killed);
        Assert.False(socket.IsConnected);
    }

    [Fact]
    public async Task Real_session_end_during_background_socket_retry_still_stops_stream()
    {
        var (controller, _, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");
        socket.ConnectedCallback = () => socket.Raise(new InactiveEvent("vmissue"));

        socket.RaiseDisconnected("transport close");

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Error);
        Assert.Contains("vmissue", controller.Snapshot.Error, StringComparison.OrdinalIgnoreCase);
        Assert.True(launcher.Process.Killed);
        Assert.False(socket.IsConnected);
    }

    [Fact]
    public async Task Connect_poll_failure_kills_the_client_it_launched()
    {
        var options = new SessionControllerOptions
        {
            PinFactory = () => 1234,
            ConnectionPollMaxAttempts = 2,
            ConnectionPollInterval = TimeSpan.FromMilliseconds(1)
        };
        var (controller, api, socket, launcher, _, _) = Create(options: options);
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        api.ConnectionDefault = false;

        var exception = await Assert.ThrowsAsync<InvalidOperationException>(() => controller.ConnectAsync(Settings));

        Assert.Contains("did not become connected", exception.Message, StringComparison.OrdinalIgnoreCase);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        Assert.True(launcher.Process.Killed);
        Assert.True(launcher.Process.HasExited);
    }

    [Fact]
    public async Task Connect_pairing_failure_kills_the_client_it_launched()
    {
        var (controller, api, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        api.ConnectionDefault = false;
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        api.CheckConnectionGate = gate;

        var connect = controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => launcher.LaunchCalls == 1 && api.CheckConnectionCalls >= 1);
        launcher.Process.EmitLine("00:00:12 - Qt Warning: Pairing failed with \"203.0.113.143\": unable to pair");
        gate.SetResult();

        var exception = await Assert.ThrowsAsync<InvalidOperationException>(() => connect);
        Assert.Contains("pair", exception.Message, StringComparison.OrdinalIgnoreCase);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        Assert.True(launcher.Process.Killed);
        Assert.True(launcher.Process.HasExited);
    }

    [Fact]
    public async Task Connect_that_never_gets_an_answer_sets_error_and_kills_the_client_it_launched()
    {
        var (controller, api, socket, launcher, _, _) = await StartedAsync();
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        api.CheckConnectionException = new TaskCanceledException(
            "The request was canceled due to the configured HttpClient.Timeout.");

        await Assert.ThrowsAsync<InvalidOperationException>(() => controller.ConnectAsync(Settings));

        // Two minutes of questions that wait five seconds each, not 240 of them.
        Assert.InRange(api.CheckConnectionCalls, 2, 30);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        Assert.Equal("VM did not become connected.", controller.Snapshot.Error);
        Assert.True(launcher.Process.Killed);
        Assert.True(launcher.Process.HasExited);
    }

    [Fact]
    public async Task Start_socket_timeout_sets_error_instead_of_staying_starting()
    {
        var (controller, _, socket, _, _, _) = Create();
        socket.ConnectException = new TaskCanceledException("Start socket timed out.");
        await controller.LoginWithRefreshAsync();

        var exception = await Assert.ThrowsAsync<TaskCanceledException>(
            () => controller.StartAsync(new StartSessionOptions { Settings = Settings }));

        Assert.Contains("Start socket timed out", exception.Message, StringComparison.OrdinalIgnoreCase);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
        Assert.Contains("Start socket timed out", controller.Snapshot.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task Start_user_cancel_after_starting_ends_in_error()
    {
        var (controller, _, socket, _, _, _) = Create();
        socket.ConnectGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        await controller.LoginWithRefreshAsync();
        using var cts = new CancellationTokenSource();

        var start = controller.StartAsync(new StartSessionOptions { Settings = Settings }, cts.Token);
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Starting && socket.ConnectCalls == 1);
        cts.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => start);
        Assert.Equal(SessionState.Error, controller.Snapshot.State);
    }

    [Fact]
    public async Task Logout_during_an_in_flight_refresh_stores_nothing()
    {
        var (controller, api, _, _, _, tokens) = Create();
        api.RefreshStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        api.RefreshGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var login = controller.LoginWithRefreshAsync();
        await api.RefreshStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await controller.LogoutAsync();
        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(tokens.Token);
        Assert.Equal(0, tokens.Saves);

        api.RefreshGate.SetResult();
        await Assert.ThrowsAsync<InvalidOperationException>(() => login.WaitAsync(TimeSpan.FromSeconds(5)));

        Assert.Null(tokens.Token);
        Assert.Equal(0, tokens.Saves);
        Assert.Equal(1, tokens.Clears);
        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(controller.Plan);
    }

    [Fact]
    public async Task Logout_during_an_in_flight_password_login_stores_nothing()
    {
        var (controller, api, _, _, _, tokens) = Create();
        api.LoginStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        api.LoginGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var login = controller.LoginAsync("user@example.com", "password");
        await api.LoginStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await controller.LogoutAsync();
        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(tokens.Token);

        api.LoginGate.SetResult();
        await Assert.ThrowsAsync<InvalidOperationException>(() => login.WaitAsync(TimeSpan.FromSeconds(5)));

        Assert.Null(tokens.Token);
        Assert.Equal(0, tokens.Saves);
        Assert.Equal(1, tokens.Clears);
        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(controller.Plan);
    }

    [Fact]
    public async Task Logout_during_start_refresh_aborts_start_without_saving_or_connecting()
    {
        var (controller, api, socket, _, _, tokens) = Create();
        await controller.LoginWithRefreshAsync();
        var savesAfterLogin = tokens.Saves;
        api.RefreshStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        api.RefreshGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var start = controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await api.RefreshStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await controller.LogoutAsync();
        api.RefreshGate.SetResult();
        await start.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(controller.Plan);
        Assert.Null(tokens.Token);
        Assert.Equal(savesAfterLogin, tokens.Saves);
        Assert.Equal(1, tokens.Clears);
        Assert.Equal(0, socket.ConnectCalls);
        Assert.False(socket.IsConnected);
    }

    [Fact]
    public async Task A_connection_lost_right_after_the_first_sign_of_a_pc_keeps_the_place_in_line()
    {
        var retry = TimeSpan.FromMilliseconds(10);
        var t = new SessionSetup(new SessionControllerOptions { PinFactory = () => 1234, CapacityRetryDelays = new[] { retry } });
        t.Clock.DelayHandler = (delay, ct) => delay == TimeSpan.FromMilliseconds(250) ? Task.Delay(20, ct) : Task.Delay(1, ct);
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = SessionSetup.Settings });
        var dropped = false;
        t.Socket.ConnectedCallback = () =>
        {
            if (!dropped)
            {
                dropped = true;
                t.Socket.Raise(new StatusEvent("waiting 2"));
                t.Socket.RaiseDisconnected("transport close");
            }
        };
        t.Socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => dropped);
        await Wait.UntilAsync(() => t.Socket.ConnectCalls >= 3 && t.Socket.IsConnected || t.State == SessionState.Error, 2000,
            "nobody asks any more; state " + t.State);
    }
}
