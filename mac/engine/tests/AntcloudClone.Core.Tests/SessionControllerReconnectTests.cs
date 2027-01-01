using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

public class SessionControllerReconnectTests
{
    private sealed record Harness(
        SessionController Controller,
        FakeAntcloudApi Api,
        FakeSocketSession Socket,
        FakeClientLauncher Launcher);

    private sealed class FaultingAntcloudApi : IAntcloudApi
    {
        private readonly FakeAntcloudApi _inner = new();

        public bool ThrowOnCheckConnection { get; set; }
        public bool ThrowOnGetVmIp { get; set; }

        /// <summary>Answers for the next address questions, in order; null means "it is on".</summary>
        public Queue<Exception?> VmIpAnswers { get; } = new();
        public Exception? VmIpError { get; set; }
        public int VmIpCalls { get; private set; }

        public Task<RefreshResult> RefreshAsync(string refreshToken, CancellationToken ct = default)
            => _inner.RefreshAsync(refreshToken, ct);

        public Task<AccountUser> GetMeAsync(string accessToken, CancellationToken ct = default)
            => _inner.GetMeAsync(accessToken, ct);

        public Task<LoginResult> LoginAsync(string email, string password, CancellationToken ct = default)
            => _inner.LoginAsync(email, password, ct);

        public Task<OtpSendResult> SendOtpAsync(string phone, CancellationToken ct = default)
            => _inner.SendOtpAsync(phone, ct);

        public Task ForgotPasswordAsync(string email, CancellationToken ct = default)
            => _inner.ForgotPasswordAsync(email, ct);

        public Task<LoginResult> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default)
            => _inner.LoginWithOtpAsync(phone, otp, ct);

        public Task<string> GetVmIpAsync(string accessToken, CancellationToken ct = default)
        {
            VmIpCalls++;
            var error = ThrowOnGetVmIp
                ? new InvalidOperationException("offline test failure")
                : VmIpAnswers.TryDequeue(out var answer) ? answer : VmIpError;
            return error is null
                ? _inner.GetVmIpAsync(accessToken, ct)
                : Task.FromException<string>(error);
        }

        public Task<bool> CheckConnectionAsync(string accessToken, CancellationToken ct = default)
            => ThrowOnCheckConnection
                ? Task.FromException<bool>(new InvalidOperationException("offline test failure"))
                : _inner.CheckConnectionAsync(accessToken, ct);

        public Task<bool> VmAuthAsync(string accessToken, string pin, CancellationToken ct = default)
            => _inner.VmAuthAsync(accessToken, pin, ct);

        public Task<DateTimeOffset> GetRealtimeAsync(CancellationToken ct = default)
            => _inner.GetRealtimeAsync(ct);

        public Task<ServiceVersion> GetVersionAsync(CancellationToken ct = default)
            => _inner.GetVersionAsync(ct);

        public Task<MaintenanceStatus> GetMaintenanceAsync(CancellationToken ct = default)
            => _inner.GetMaintenanceAsync(ct);

        public Task LogoutAsync(string accessToken, CancellationToken ct = default)
            => _inner.LogoutAsync(accessToken, ct);
    }

    private static StreamSettings Settings => StreamSettings.Default with
    {
        Resolution = ResolutionTier.P1080,
        Aspect = AspectRatio.R16x9,
        Fps = 60,
        BitrateKbps = 10000
    };

    private static Harness Create(
        SessionControllerOptions? options = null,
        IVmAddressResolver? resolver = null,
        IHeldSessionStore? heldSessions = null)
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
            options ?? new SessionControllerOptions { PinFactory = () => 1234 },
            resolver,
            heldSessions);
        return new Harness(controller, api, socket, launcher);
    }

    private static async Task<Harness> LoggedInAsync()
    {
        var harness = Create();
        await harness.Controller.LoginWithRefreshAsync();
        Assert.Equal(SessionState.Idle, harness.Controller.Snapshot.State);
        Assert.False(harness.Controller.Snapshot.ReconnectOffered);
        return harness;
    }

    private static async Task<Harness> SocketStreamingAsync()
    {
        var harness = await LoggedInAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Ready);
        await harness.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        return harness;
    }

    [Fact]
    public async Task Offer_reconnect_uses_api_evidence_without_starting_then_connect_launches_once()
    {
        var harness = await LoggedInAsync();

        var offered = await harness.Controller.TryOfferReconnectAsync();

        Assert.True(offered);
        Assert.Equal(SessionState.Ready, harness.Controller.Snapshot.State);
        Assert.True(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal("203.0.113.143", harness.Controller.Snapshot.VmIp);
        Assert.True(harness.Api.CheckConnectionCalls >= 1);
        Assert.True(harness.Api.GetVmIpCalls >= 1);
        Assert.Equal(0, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.Equal(0, harness.Launcher.LaunchCalls);

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Ready, harness.Controller.Snapshot.State);
        Assert.True(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal(0, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.Equal(0, harness.Launcher.LaunchCalls);

        await harness.Controller.ConnectAsync(Settings);

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.False(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.Equal("203.0.113.143", harness.Launcher.LastVmIp);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_recorded_start_still_booting_is_not_forgotten_when_it_has_no_address_yet(bool absentByAnswer)
    {
        var store = new InMemoryHeldSessionStore();
        var record = new HeldSessionRecord(string.Empty, new DateTimeOffset(2026, 10, 27, 17, 0, 0, TimeSpan.Zero), Starting: true);
        store.Save(record);
        var harness = Create(heldSessions: store);
        if (absentByAnswer)
        {
            harness.Api.GetVmIpGate = new TaskCompletionSource();
            harness.Api.GetVmIpGate.SetException(new AntcloudApiException("no VM", 404, "no vm"));
        }
        else
        {
            harness.Api.VmIp = string.Empty;
        }

        await harness.Controller.LoginWithRefreshAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Same(record, store.Load());
        Assert.Equal(1, harness.Socket.ConnectCalls);
    }

    [Fact]
    public async Task Offer_reconnect_renews_an_ageing_token_before_using_it()
    {
        var api = new FakeAntcloudApi();
        var clock = new FakeClock();
        var controller = new SessionController(
            api,
            new FakeSocketSession(),
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions { PinFactory = () => 1234 });
        await controller.LoginWithRefreshAsync();
        var renewals = api.RefreshCalls;
        api.RefreshResult = new RefreshResult("fresh-token", "rotated-refresh");
        clock.UtcNow += TimeSpan.FromMinutes(11);

        Assert.True(await controller.TryOfferReconnectAsync());

        Assert.Equal(renewals + 1, api.RefreshCalls);
        Assert.Equal("fresh-token", api.LastAccessToken);
    }

    [Fact]
    public async Task Adopting_a_recorded_vm_renews_an_ageing_token_before_using_it()
    {
        var store = new InMemoryHeldSessionStore();
        store.Save(new HeldSessionRecord("10.0.0.20", new DateTimeOffset(2026, 10, 27, 17, 0, 0, TimeSpan.Zero)));
        var api = new FakeAntcloudApi();
        var clock = new FakeClock();
        var controller = new SessionController(
            api,
            new FakeSocketSession(),
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions { PinFactory = () => 1234 },
            heldSessions: store);
        await controller.LoginWithRefreshAsync();
        var renewals = api.RefreshCalls;
        api.RefreshResult = new RefreshResult("fresh-token", "rotated-refresh");
        clock.UtcNow += TimeSpan.FromMinutes(11);

        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(renewals + 1, api.RefreshCalls);
        Assert.Equal("fresh-token", api.LastAccessToken);
        Assert.Equal(SessionState.Ready, controller.Snapshot.State);
        Assert.True(controller.Snapshot.ReconnectOffered);
    }

    [Fact]
    public async Task Offer_reconnect_without_evidence_stays_idle_and_does_not_start()
    {
        var harness = await LoggedInAsync();
        harness.Api.ConnectionDefault = false;

        var offered = await harness.Controller.TryOfferReconnectAsync();

        Assert.False(offered);
        Assert.Equal(SessionState.Idle, harness.Controller.Snapshot.State);
        Assert.False(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Null(harness.Controller.Snapshot.VmIp);
        Assert.True(harness.Api.CheckConnectionCalls >= 1);
        Assert.Equal(0, harness.Api.GetVmIpCalls);
        Assert.Equal(0, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.Equal(0, harness.Launcher.LaunchCalls);
    }

    [Fact]
    public async Task Offer_reconnect_swallows_api_errors_and_stays_idle()
    {
        var api = new FaultingAntcloudApi { ThrowOnCheckConnection = true };
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var controller = new SessionController(
            api,
            socket,
            launcher,
            new FakeTokenStore { Token = "old-refresh" },
            new FakeClock(),
            new SessionControllerOptions { PinFactory = () => 1234 });
        await controller.LoginWithRefreshAsync();

        Assert.False(await controller.TryOfferReconnectAsync());
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.False(controller.Snapshot.ReconnectOffered);
        Assert.Null(controller.Snapshot.VmIp);

        api.ThrowOnCheckConnection = false;
        api.ThrowOnGetVmIp = true;

        Assert.False(await controller.TryOfferReconnectAsync());
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.False(controller.Snapshot.ReconnectOffered);
        Assert.Null(controller.Snapshot.VmIp);
        Assert.Equal(0, socket.ConnectCalls);
        Assert.False(socket.IsConnected);
        Assert.Equal(0, launcher.LaunchCalls);
    }

    private static readonly AntcloudApiException VmIsOff = new("no VM", 500);

    private static async Task<(SessionController Controller, FaultingAntcloudApi Api)> OfferedAsync()
    {
        var api = new FaultingAntcloudApi();
        var controller = new SessionController(
            api,
            new FakeSocketSession(),
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            new FakeClock(),
            new SessionControllerOptions
            {
                PinFactory = () => 1234,
                ReconnectOfferCheckInterval = TimeSpan.FromMilliseconds(20)
            });
        await controller.LoginWithRefreshAsync();
        Assert.True(await controller.TryOfferReconnectAsync());
        return (controller, api);
    }

    [Fact]
    public async Task A_start_that_got_a_vm_is_remembered_until_the_user_ends_it()
    {
        var store = new InMemoryHeldSessionStore();
        var harness = Create(heldSessions: store);
        await harness.Controller.LoginWithRefreshAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Assert.Null(store.Load());

        harness.Socket.Raise(new StatusEvent("starting"));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Booting);
        await Wait.UntilAsync(() => store.Load() is { Starting: true });

        await harness.Controller.StopAsync();
        Assert.Null(store.Load());
    }

    private static async Task<(SessionController Controller, FaultingAntcloudApi Api, FakeClock Clock, InMemoryHeldSessionStore Store)> LeftDuringStartAsync()
    {
        var api = new FaultingAntcloudApi { VmIpError = VmIsOff };
        var clock = new FakeClock();
        var store = new InMemoryHeldSessionStore();
        store.Save(new HeldSessionRecord(string.Empty, clock.UtcNow, Starting: true));
        var controller = new SessionController(
            api,
            new FakeSocketSession(),
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions
            {
                PinFactory = () => 1234,
                ReconnectOfferCheckInterval = TimeSpan.FromMilliseconds(20)
            },
            heldSessions: store);
        await controller.LoginWithRefreshAsync();
        Assert.False(await controller.TryOfferReconnectAsync());
        return (controller, api, clock, store);
    }

    [Fact]
    public async Task A_start_left_behind_is_offered_once_its_vm_is_ready()
    {
        var (controller, api, _, store) = await LeftDuringStartAsync();
        var calls = api.VmIpCalls;
        await Wait.UntilAsync(() => api.VmIpCalls > calls + 2);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);

        api.VmIpError = null;

        await Wait.UntilAsync(() => controller.Snapshot is { State: SessionState.Ready, ReconnectOffered: true });
        Assert.False(store.Load()!.Starting);
        controller.Shutdown();
    }

    [Fact]
    public async Task A_start_left_behind_is_forgotten_after_its_time()
    {
        var (controller, api, clock, store) = await LeftDuringStartAsync();

        clock.UtcNow += TimeSpan.FromMinutes(16);

        await Wait.UntilAsync(() => store.Load() is null);
        api.VmIpError = null;
        var calls = api.VmIpCalls;
        await Task.Delay(100);
        Assert.InRange(api.VmIpCalls, calls, calls + 1);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        controller.Shutdown();
    }

    [Fact]
    public async Task Start_is_free_while_a_start_left_behind_is_watched()
    {
        var (controller, _, _, _) = await LeftDuringStartAsync();

        await controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
        controller.Shutdown();
    }

    private static async Task<(SessionController Controller, FakeSocketSession Socket, FakeClock Clock, InMemoryHeldSessionStore Store)> NewStartWithOldRecordAsync()
    {
        var api = new FakeAntcloudApi { VmIp = string.Empty };
        var socket = new FakeSocketSession();
        var clock = new FakeClock();
        var store = new InMemoryHeldSessionStore();
        store.Save(new HeldSessionRecord(string.Empty, clock.UtcNow, Starting: true));
        var controller = new SessionController(
            api,
            socket,
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions { PinFactory = () => 1234 },
            heldSessions: store);
        await controller.LoginWithRefreshAsync();
        return (controller, socket, clock, store);
    }

    [Fact]
    public async Task A_new_allocation_gets_its_own_start_time_and_repeated_notices_keep_it()
    {
        var (controller, socket, clock, store) = await NewStartWithOldRecordAsync();
        var old = store.Load();
        clock.UtcNow += TimeSpan.FromMinutes(16);
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Assert.Same(old, store.Load());
        var startedAt = clock.UtcNow;

        socket.Raise(new StatusEvent("starting"));
        await Wait.UntilAsync(() => store.Load() is { Starting: true, StartedAt: var at } && at == startedAt);

        clock.UtcNow += TimeSpan.FromMinutes(1);
        socket.Raise(new StatusEvent("starting"));
        await Wait.UntilAsync(() => controller.Snapshot.UpdatedAt == clock.UtcNow);
        await Task.Delay(50);
        Assert.Equal(startedAt, store.Load()!.StartedAt);
        controller.Shutdown();
    }

    [Fact]
    public async Task A_starting_notice_after_waiting_in_line_gets_a_fresh_start_time()
    {
        var (controller, socket, clock, store) = await NewStartWithOldRecordAsync();
        clock.UtcNow += TimeSpan.FromMinutes(16);
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        socket.Raise(new StatusEvent("waiting 3"));
        await Wait.UntilAsync(() => controller.Snapshot is { State: SessionState.Booting, QueuePosition: 3 });

        clock.UtcNow += TimeSpan.FromMinutes(1);
        var startedAt = clock.UtcNow;
        socket.Raise(new StatusEvent("starting"));
        await Wait.UntilAsync(() => store.Load() is { Starting: true, StartedAt: var at } && at == startedAt);
        controller.Shutdown();
    }

    [Fact]
    public void The_file_keeps_a_start_that_has_no_address_yet()
    {
        var path = Path.Combine(Path.GetTempPath(), $"held-{Guid.NewGuid():N}.json");
        try
        {
            var start = new HeldSessionRecord(string.Empty, new DateTimeOffset(2026, 10, 27, 17, 0, 0, TimeSpan.Zero), Starting: true);
            new HeldSessionFileStore(path).Save(start);
            Assert.Equal(start, new HeldSessionFileStore(path).Load());

            File.WriteAllText(path, """{"VmIp":"10.0.0.20","StartedAt":"2026-10-27T17:00:00+00:00"}""");
            Assert.False(new HeldSessionFileStore(path).Load()!.Starting);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Theory]
    [InlineData("""{"message":"VM is not running"}""", false)]
    [InlineData("""{"message":"failed","errors":"Error: GET https://host/agent/network-get-interfaces return Error 500 VM 123 is not running: {\"data\":null,\"message\":\"VM 123 is not running\\n\"}"}""", false)]
    [InlineData("""{"message":"failed","errors":"Error: GET https://host/agent/network-get-interfaces return Error 500 QEMU guest agent is not running: {\"data\":null,\"message\":\"QEMU guest agent is not running\\n\"}"}""", true)]
    [InlineData("""{"message":"failed","errors":"TypeError: Cannot read properties of null (reading 'cluster')"}""", false)]
    [InlineData("<html>Unavailable</html>", true)]
    [InlineData("""{"error":"server error"}""", true)]
    public async Task Checking_after_cooldown_only_forgets_a_PC_that_is_gone(string body, bool retained)
    {
        var store = new InMemoryHeldSessionStore();
        store.Save(new HeldSessionRecord("10.0.0.20", DateTimeOffset.UtcNow));
        var harness = Create(heldSessions: store);
        harness.Api.GetVmIpGate = new TaskCompletionSource();
        harness.Api.GetVmIpGate.SetException(new AntcloudApiException("failed", 500, body));
        await harness.Controller.LoginWithRefreshAsync();
        Assert.False(await harness.Controller.TryOfferReconnectAsync());
        Assert.Equal(retained, store.Load() is not null);
        Assert.Equal(0, harness.Socket.ConnectCalls);
    }

    [Fact]
    public async Task Proxy_errors_do_not_withdraw_an_offer_forget_a_recorded_PC_or_block_a_start()
    {
        var (controller, api) = await OfferedAsync();
        api.VmIpError = new AntcloudApiException("failed", 500, "<html>Try again</html>");
        var before = api.VmIpCalls;
        await Wait.UntilAsync(() => api.VmIpCalls >= before + 4);
        Assert.True(controller.Snapshot.ReconnectOffered);
        controller.Shutdown();

        var store = new InMemoryHeldSessionStore();
        var record = new HeldSessionRecord("10.0.0.20", DateTimeOffset.UtcNow);
        store.Save(record);
        var harness = Create(heldSessions: store);
        harness.Api.GetVmIpGate = new TaskCompletionSource();
        harness.Api.GetVmIpGate.SetException(new AntcloudApiException("not an answer", 502));
        await harness.Controller.LoginWithRefreshAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Assert.Equal(record, store.Load());
        Assert.Equal(1, harness.Socket.ConnectCalls);
    }

    [Fact]
    public async Task Open_offer_is_withdrawn_once_the_vm_is_off()
    {
        var (controller, api) = await OfferedAsync();

        api.VmIpError = VmIsOff;

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Idle);
        Assert.False(controller.Snapshot.ReconnectOffered);
        Assert.Null(controller.Snapshot.VmIp);
        controller.Shutdown();
    }

    [Theory]
    [InlineData(401)] // expired login
    [InlineData(503)] // the server itself is in trouble
    [InlineData(null)] // no connection
    public async Task Open_offer_stays_when_the_answer_says_nothing_about_the_vm(int? status)
    {
        var (controller, api) = await OfferedAsync();
        var before = api.VmIpCalls;

        api.VmIpError = status is null
            ? new HttpRequestException("offline")
            : new AntcloudApiException("no", status);

        await Wait.UntilAsync(() => api.VmIpCalls >= before + 5);
        Assert.True(controller.Snapshot.ReconnectOffered);
        controller.Shutdown();
    }

    [Fact]
    public async Task Open_offer_survives_a_single_wrong_answer()
    {
        var (controller, api) = await OfferedAsync();
        var before = api.VmIpCalls;

        api.VmIpAnswers.Enqueue(VmIsOff);
        api.VmIpAnswers.Enqueue(null);
        api.VmIpAnswers.Enqueue(VmIsOff);
        api.VmIpAnswers.Enqueue(null);

        await Wait.UntilAsync(() => api.VmIpCalls >= before + 6);
        Assert.True(controller.Snapshot.ReconnectOffered);
        controller.Shutdown();
    }

    [Fact]
    public async Task Offer_is_not_watched_any_more_after_connecting()
    {
        var (controller, api) = await OfferedAsync();
        await controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);

        api.VmIpError = VmIsOff;
        await Task.Delay(120);
        var calls = api.VmIpCalls;
        await Task.Delay(120);

        Assert.Equal(calls, api.VmIpCalls);
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        controller.Shutdown();
    }

    [Fact]
    public async Task Duplicate_start_while_socket_streaming_keeps_streaming_and_same_client()
    {
        var harness = await SocketStreamingAsync();
        var client = Assert.IsType<FakeClientProcess>(harness.Launcher.Process);
        var connects = harness.Socket.ConnectCalls;
        var launches = harness.Launcher.LaunchCalls;

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.False(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Same(client, harness.Launcher.Process);
        Assert.Equal(connects, harness.Socket.ConnectCalls);
        Assert.Equal(launches, harness.Launcher.LaunchCalls);
        Assert.True(harness.Socket.IsConnected);
    }

    [Fact]
    public async Task Duplicate_start_while_direct_streaming_keeps_streaming_and_same_client()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        await harness.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);

        var client = Assert.IsType<FakeClientProcess>(harness.Launcher.Process);
        var connects = harness.Socket.ConnectCalls;
        var launches = harness.Launcher.LaunchCalls;

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.False(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Same(client, harness.Launcher.Process);
        Assert.Equal(connects, harness.Socket.ConnectCalls);
        Assert.Equal(launches, harness.Launcher.LaunchCalls);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
    }

    [Fact]
    public async Task Adopting_running_local_client_does_not_start_a_second_client()
    {
        var harness = Create();
        var attached = new FakeClientProcess();
        harness.Launcher.AttachResult = attached;
        await harness.Controller.LoginWithRefreshAsync();

        Assert.True(await harness.Controller.AdoptRunningClientAsync());
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.False(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal(0, harness.Launcher.LaunchCalls);
        Assert.Equal(1, harness.Socket.ConnectCalls);

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(0, harness.Launcher.LaunchCalls);
        Assert.Equal(1, harness.Socket.ConnectCalls);
        Assert.True(harness.Socket.IsConnected);
    }

    [Fact]
    public async Task Late_ready_events_after_adopting_visible_running_client_keep_streaming()
    {
        var harness = Create();
        var attached = new FakeClientProcess();
        harness.Launcher.AttachResult = attached;
        await harness.Controller.LoginWithRefreshAsync();
        Assert.True(await harness.Controller.AdoptRunningClientAsync());
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        var before = harness.Controller.Snapshot;

        harness.Socket.Raise(new StatusEvent("done"));
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        harness.Socket.Raise(new StatusEvent("starting"));
        harness.Socket.Raise(new StatusEvent("waiting 4"));
        await Task.Delay(50);

        var after = harness.Controller.Snapshot;
        Assert.Equal(SessionState.Streaming, after.State);
        Assert.False(after.KeepAliveEnabled);
        Assert.Equal(before.QueuePosition, after.QueuePosition);
        Assert.Equal(before.QueueAttempt, after.QueueAttempt);
        Assert.Equal(before.QueueNextAttemptAt, after.QueueNextAttemptAt);
        Assert.Equal(before.QueueLastResult, after.QueueLastResult);
        Assert.Equal(before.Error, after.Error);
    }

    [Fact]
    public async Task Late_ready_events_after_streaming_do_not_demote_session()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        await harness.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        var before = harness.Controller.Snapshot;

        harness.Socket.Raise(new StatusEvent("done"));
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        harness.Socket.Raise(new StatusEvent("done"));
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        harness.Socket.Raise(new StatusEvent("starting"));
        harness.Socket.Raise(new StatusEvent("waiting 4"));
        await Task.Delay(50);

        var after = harness.Controller.Snapshot;
        Assert.Equal(SessionState.Streaming, after.State);
        Assert.False(after.KeepAliveEnabled);
        Assert.False(after.ReconnectOffered);
        Assert.Equal(before.QueuePosition, after.QueuePosition);
        Assert.Equal(before.QueueAttempt, after.QueueAttempt);
        Assert.Equal(before.QueueNextAttemptAt, after.QueueNextAttemptAt);
        Assert.Equal(before.QueueLastResult, after.QueueLastResult);
        Assert.Equal(before.Error, after.Error);
    }

    [Fact]
    public async Task Reconnect_awaits_and_retires_a_hold_client_launched_in_background()
    {
        var harness = await LoggedInAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Ready);
        await harness.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(1, harness.Launcher.LaunchCalls);

        var holdLaunchGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        harness.Launcher.LaunchGate = holdLaunchGate;
        var exited = Assert.IsType<FakeClientProcess>(harness.Launcher.Process);
        exited.Exit();
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2);

        var reconnect = harness.Controller.ConnectAsync(Settings);
        holdLaunchGate.SetResult();
        await reconnect;

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(3, harness.Launcher.LaunchCalls);
    }

    [Fact]
    public async Task Start_offers_reconnect_for_a_recorded_running_vm_without_launching()
    {
        var store = new InMemoryHeldSessionStore();
        var recordedAt = new DateTimeOffset(2026, 10, 27, 17, 0, 0, TimeSpan.Zero);
        store.Save(new HeldSessionRecord("10.0.0.20", recordedAt));
        var harness = Create(heldSessions: store);
        await harness.Controller.LoginWithRefreshAsync();

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(SessionState.Ready, harness.Controller.Snapshot.State);
        Assert.True(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal("203.0.113.143", harness.Controller.Snapshot.VmIp);
        Assert.Equal(0, harness.Socket.ConnectCalls);
        Assert.Equal(0, harness.Launcher.LaunchCalls);
        var held = Assert.IsType<HeldSessionRecord>(store.Load());
        Assert.Equal("203.0.113.143", held.VmIp);
        Assert.Equal(recordedAt, held.StartedAt);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Start_forgets_a_recorded_vm_only_when_the_vendor_answered(bool networkFailure)
    {
        var store = new InMemoryHeldSessionStore();
        store.Save(new HeldSessionRecord("10.0.0.20", new DateTimeOffset(2026, 10, 27, 17, 0, 0, TimeSpan.Zero)));
        var gate = new TaskCompletionSource();
        gate.SetException(networkFailure
            ? new HttpRequestException("no route")
            : new InvalidOperationException("VM is not running"));
        var harness = Create(heldSessions: store);
        harness.Api.GetVmIpGate = gate;
        await harness.Controller.LoginWithRefreshAsync();

        await harness.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        Assert.Equal(networkFailure, store.Load() is not null);
    }

    [Fact]
    public async Task Offer_reconnect_prefers_the_api_vm_over_a_stale_recorded_address()
    {
        var store = new InMemoryHeldSessionStore();
        store.Save(new HeldSessionRecord("10.0.0.20", new DateTimeOffset(2026, 10, 27, 17, 0, 0, TimeSpan.Zero)));
        var harness = Create(heldSessions: store);
        await harness.Controller.LoginWithRefreshAsync();

        var offered = await harness.Controller.TryOfferReconnectAsync();

        Assert.True(offered);
        Assert.Equal(SessionState.Ready, harness.Controller.Snapshot.State);
        Assert.True(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal("203.0.113.143", harness.Controller.Snapshot.VmIp);
        Assert.Equal("203.0.113.143", store.Load()!.VmIp);
    }

    [Fact]
    public async Task Stop_without_a_control_socket_leaves_the_offer_open()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        var result = await harness.Controller.StopWithResultAsync();
        Assert.False(result.Sent);
        Assert.False(result.Cancelled);
        Assert.Equal(SessionState.Ready, harness.Controller.Snapshot.State);
        Assert.True(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal(0, harness.Socket.ConnectCalls);
    }

    [Fact]
    public async Task Offer_reconnect_opens_control_socket_with_chosen_settings_and_uses_it()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        harness.Socket.ConnectedCallback = () => harness.Socket.Raise(new NewConnectionEvent(2, true));
        var chosen = Settings with { Resolution = ResolutionTier.P720, Fps = 120, BitrateKbps = 5000 };

        await harness.Controller.ConnectAsync(chosen);

        Assert.Equal(1, harness.Socket.ConnectCalls);
        Assert.True(harness.Socket.IsConnected);
        Assert.NotNull(harness.Socket.LastOptions);
        Assert.Equal("720", harness.Socket.LastOptions!.Resolution);
        Assert.Equal("120", harness.Socket.LastOptions.Fps);
        Assert.Equal("5000", harness.Socket.LastOptions.Bitrate);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.False(harness.Controller.Snapshot.ReconnectOffered);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.Contains(harness.Socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));
    }

    [Fact]
    public async Task Offer_reconnect_requires_two_clients_to_keep_the_control_socket()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        harness.Socket.ConnectedCallback = () => harness.Socket.Raise(new NewConnectionEvent(1, false));

        await harness.Controller.ConnectAsync(Settings);

        Assert.Equal(1, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Launcher.Process.Killed);
    }

    [Fact]
    public async Task Offer_reconnect_survives_control_socket_connect_failure()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        harness.Socket.ConnectException = new InvalidOperationException("socket unavailable");

        await harness.Controller.ConnectAsync(Settings);

        Assert.Equal(1, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Launcher.Process.Killed);
        Assert.Null(harness.Controller.Snapshot.Error);
    }

    [Fact]
    public async Task Offer_reconnect_survives_dual_response_and_still_streams()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        harness.Socket.ConnectedCallback = () => harness.Socket.Raise(new InactiveEvent("dual"));

        await harness.Controller.ConnectAsync(Settings);

        Assert.Equal(1, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.True(harness.Socket.DisconnectCalls >= 1);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Launcher.Process.Killed);
        Assert.Null(harness.Controller.Snapshot.Error);
    }

    [Fact]
    public async Task Offer_reconnect_survives_disconnect_during_control_socket_attempt()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        harness.Socket.ConnectedCallback = () => harness.Socket.RaiseDisconnected("transport close");

        await harness.Controller.ConnectAsync(Settings);

        Assert.Equal(1, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Launcher.Process.Killed);
        Assert.Null(harness.Controller.Snapshot.Error);
    }

    [Fact]
    public async Task Offer_reconnect_survives_dual_after_new_connection_ack()
    {
        var harness = await LoggedInAsync();
        Assert.True(await harness.Controller.TryOfferReconnectAsync());
        harness.Socket.ConnectedCallback = () =>
        {
            harness.Socket.Raise(new NewConnectionEvent(2, true));
            harness.Socket.Raise(new InactiveEvent("dual"));
        };

        await harness.Controller.ConnectAsync(Settings);

        Assert.Equal(1, harness.Socket.ConnectCalls);
        Assert.False(harness.Socket.IsConnected);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Launcher.Process.Killed);
        Assert.Null(harness.Controller.Snapshot.Error);
    }
}
