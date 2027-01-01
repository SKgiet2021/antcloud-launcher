using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Games;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public sealed class PerGameSettingsTests : IDisposable
{
    private static readonly Game Cs = new("steam:730", "Counter-Strike 2", "steam");
    private static readonly Game Dota = new("steam:570", "Dota 2", "steam");

    private readonly string _directory = Path.Combine(Path.GetTempPath(), "nova-game-settings-" + Guid.NewGuid().ToString("N"));
    private readonly FakeClock _clock = new();
    private readonly FakeLink _link = new() { Games = [Cs, Dota] };
    private readonly List<GameService> _services = new();

    public void Dispose()
    {
        foreach (var service in _services)
        {
            service.Dispose();
        }

        for (var attempt = 0; attempt < 20 && Directory.Exists(_directory); attempt++)
        {
            try
            {
                Directory.Delete(_directory, recursive: true);
            }
            catch (IOException)
            {
                Thread.Sleep(20);
            }
        }
    }

    private async Task<(NovaBridgeService Bridge, GameService Games, RecordingController Controller,
        HostSettingsStore Settings, FakeSink Sink)> Create()
    {
        var games = new GameService(_link, new GameStore(Path.Combine(_directory, "games")), _clock,
            retry: TimeSpan.FromMilliseconds(5), refresh: TimeSpan.FromMinutes(10));
        _services.Add(games);
        games.OnState(SessionState.Streaming);
        await Until(() => games.Current.Games.Count == 2);
        games.OnState(SessionState.Idle);

        var controller = new RecordingController();
        var sink = new FakeSink();
        var api = new FakeAntcloudApi();
        var settings = new HostSettingsStore(Path.Combine(_directory, "settings.json"));
        var bridge = new NovaBridgeService(
            controller,
            settings,
            new HostSessionHistoryStore(Path.Combine(_directory, "history.json")),
            new HostLogBuffer(),
            new HostEnvironmentService(api, clientPath: null),
            new TestShell(),
            _clock,
            sink,
            games: games);
        return (bridge, games, controller, settings, sink);
    }

    [Fact]
    public async Task Chosen_game_settings_apply_to_start_and_connect_and_leave_normal_settings_alone()
    {
        var (bridge, games, controller, settings, sink) = await Create();
        var normal = settings.Current;
        normal.Resolution = "P1440";
        normal.Fps = 120;
        normal.BitrateKbps = 30000;
        normal.AbsoluteMouse = true;
        normal.Vsync = true;
        settings.Set(normal);
        var savedBefore = File.ReadAllText(Path.Combine(_directory, "settings.json"));

        games.Play(Cs.Id);
        await bridge.InvokeAsync("games.setSettings", Payload(new
        {
            id = Cs.Id,
            settings = new { resolution = "P720", fps = 90, bitrateKbps = 25000, mouse = "locked" }
        }));

        Assert.Equal(savedBefore, File.ReadAllText(Path.Combine(_directory, "settings.json")));
        Assert.DoesNotContain(sink.Events, e => e.Event == "settings.changed");

        await bridge.InvokeAsync("session.start", Payload(new { settings = normal, keepAlive = false }));
        Assert.NotNull(controller.LastStartOptions);
        var started = controller.LastStartOptions!.Settings;
        Assert.Equal(ResolutionTier.P720, started.Resolution);
        Assert.Equal(90, started.Fps);
        Assert.Equal(25000, started.BitrateKbps);
        Assert.False(started.AbsoluteMouse);
        Assert.True(started.VSync);

        await bridge.InvokeAsync("session.connect", Payload(new { settings = normal }));
        Assert.NotNull(controller.LastConnectSettings);
        var connected = controller.LastConnectSettings!;
        Assert.Equal(ResolutionTier.P720, connected.Resolution);
        Assert.Equal(90, connected.Fps);
        Assert.Equal(25000, connected.BitrateKbps);
        Assert.False(connected.AbsoluteMouse);
        Assert.True(connected.VSync);

        games.Cancel();
        await bridge.InvokeAsync("session.start", Payload(new { settings = normal, keepAlive = false }));
        var plain = controller.LastStartOptions!.Settings;
        Assert.Equal(ResolutionTier.P1440, plain.Resolution);
        Assert.Equal(120, plain.Fps);
        Assert.Equal(30000, plain.BitrateKbps);
        Assert.True(plain.AbsoluteMouse);

        await bridge.InvokeAsync("session.connect", Payload(new { settings = normal }));
        var plainConnect = controller.LastConnectSettings!;
        Assert.Equal(ResolutionTier.P1440, plainConnect.Resolution);
        Assert.Equal(120, plainConnect.Fps);
        Assert.Equal(30000, plainConnect.BitrateKbps);
        Assert.True(plainConnect.AbsoluteMouse);
    }

    [Fact]
    public async Task Game_settings_stay_when_the_stream_is_hidden_and_connected_again()
    {
        var (bridge, games, controller, settings, _) = await Create();
        var normal = settings.Current;
        normal.Resolution = "P1440";
        normal.Fps = 120;
        normal.BitrateKbps = 30000;
        settings.Set(normal);

        controller.Snapshot = new SessionSnapshot { State = SessionState.Streaming };
        games.OnState(SessionState.Streaming);
        games.SetSettings(Cs.Id, new GameOverrides
        {
            Resolution = ResolutionTier.P720,
            Fps = 90,
            BitrateKbps = 25000,
            Mouse = GameMouseMode.Locked
        });
        games.Play(Cs.Id);
        await Until(() => games.Current.Active?.Id == Cs.Id && games.Current.Pending is null);

        await bridge.InvokeAsync("session.hideStream", null);
        Assert.NotNull(controller.LastSwitchSettings);
        Assert.Equal(ResolutionTier.P720, controller.LastSwitchSettings!.Resolution);
        Assert.Equal(90, controller.LastSwitchSettings.Fps);
        Assert.Equal(25000, controller.LastSwitchSettings.BitrateKbps);

        controller.LastSwitchSettings = null;
        await bridge.InvokeAsync("keepAlive.toggle", null);
        Assert.NotNull(controller.LastSwitchSettings);
        Assert.Equal(ResolutionTier.P720, controller.LastSwitchSettings!.Resolution);
        Assert.Equal(90, controller.LastSwitchSettings.Fps);

        await bridge.InvokeAsync("session.connect", Payload(new { settings = normal }));
        Assert.NotNull(controller.LastConnectSettings);
        Assert.Equal(ResolutionTier.P720, controller.LastConnectSettings!.Resolution);
        Assert.Equal(90, controller.LastConnectSettings.Fps);
        Assert.Equal(25000, controller.LastConnectSettings.BitrateKbps);
    }

    [Fact]
    public async Task A_game_opened_later_replaces_the_settings_of_the_active_one()
    {
        var (bridge, games, controller, settings, _) = await Create();
        var normal = settings.Current;
        normal.Fps = 60;
        settings.Set(normal);

        controller.Snapshot = new SessionSnapshot { State = SessionState.Streaming };
        games.OnState(SessionState.Streaming);
        games.SetSettings(Cs.Id, new GameOverrides { Fps = 90 });
        games.SetSettings(Dota.Id, new GameOverrides { Fps = 120 });

        games.Play(Cs.Id);
        await Until(() => games.Current.Active?.Id == Cs.Id && games.Current.Pending is null);
        await bridge.InvokeAsync("session.connect", Payload(new { settings = normal }));
        Assert.Equal(90, controller.LastConnectSettings!.Fps);

        games.OnState(SessionState.KeepAlive);
        controller.LastConnectSettings = null;
        games.Play(Dota.Id);
        await Until(() => controller.LastConnectSettings is not null);
        Assert.Equal(120, controller.LastConnectSettings!.Fps);

        games.OnState(SessionState.Streaming);
        await Until(() => games.Current.Active?.Id == Dota.Id && games.Current.Pending is null);
        controller.LastConnectSettings = null;
        await bridge.InvokeAsync("session.connect", Payload(new { settings = normal }));
        Assert.Equal(120, controller.LastConnectSettings!.Fps);
    }

    [Fact]
    public async Task Changing_the_active_games_mouse_applies_now_while_picture_never_sends_ipc()
    {
        var (bridge, games, controller, _, _) = await Create();
        await bridge.InvokeAsync("games.setSettings", Payload(new
        {
            id = Cs.Id,
            settings = new { resolution = (string?)null, fps = (int?)null, bitrateKbps = (int?)null, mouse = "locked" }
        }));
        controller.Snapshot = new SessionSnapshot { State = SessionState.Streaming };
        games.OnState(SessionState.Streaming);

        games.Play(Cs.Id);
        await Until(() => games.Current.Active?.Id == Cs.Id && games.Current.Pending is null);
        Assert.Equal(new[] { false }, controller.MouseCalls);
        controller.MouseCalls.Clear();

        var picture = await InvokeSet(bridge, Cs.Id, new { resolution = "P2160", fps = 60, bitrateKbps = 40000, mouse = "locked" });
        Assert.Null(picture.MouseNow);
        Assert.Empty(controller.MouseCalls);
        Assert.Equal(60, picture.Games.Games.Single(g => g.Id == Cs.Id).Settings.Fps);

        var free = await InvokeSet(bridge, Cs.Id, new { resolution = "P2160", fps = 60, bitrateKbps = 40000, mouse = "free" });
        Assert.True(free.MouseNow);
        Assert.Equal(new[] { true }, controller.MouseCalls);

        controller.MouseCalls.Clear();
        controller.MouseResult = false;
        var refused = await InvokeSet(bridge, Cs.Id, new { resolution = "P2160", fps = 60, bitrateKbps = 40000, mouse = "locked" });
        Assert.False(refused.MouseNow);
        Assert.Equal(new[] { false }, controller.MouseCalls);

        controller.MouseCalls.Clear();
        controller.MouseResult = true;
        var other = await InvokeSet(bridge, Dota.Id, new { resolution = (string?)null, fps = (int?)null, bitrateKbps = (int?)null, mouse = "free" });
        Assert.Null(other.MouseNow);
        Assert.Empty(controller.MouseCalls);
    }

    [Fact]
    public async Task Invalid_or_missing_game_settings_are_refused_with_exact_words()
    {
        var (bridge, games, _, _, _) = await Create();
        object[] invalid =
        [
            new { id = Cs.Id, settings = new { resolution = "Custom", fps = 60, bitrateKbps = 20000, mouse = "free" } },
            new { id = Cs.Id, settings = new { resolution = "P720", fps = 75, bitrateKbps = 20000, mouse = "free" } },
            new { id = Cs.Id, settings = new { resolution = "P720", fps = 60, bitrateKbps = 1234, mouse = "free" } },
            new { id = Cs.Id, settings = new { resolution = "P720", fps = 60, bitrateKbps = 20000, mouse = "sideways" } },
            new { id = Cs.Id, settings = new { resolution = "P720", fps = "fast" } },
            new { id = Cs.Id }
        ];
        foreach (var payload in invalid)
        {
            var error = await Assert.ThrowsAsync<NovaBridgeException>(() =>
                bridge.InvokeAsync("games.setSettings", Payload(payload)));
            Assert.Equal("gameSettingsInvalid", error.Code);
            Assert.Equal("Those settings for this game are not valid.", error.Message);
            Assert.Null(games.OverridesFor(Cs.Id));
        }

        var missing = await Assert.ThrowsAsync<NovaBridgeException>(() =>
            bridge.InvokeAsync("games.setSettings", Payload(new
            {
                id = "steam:999",
                settings = new { resolution = "P720", fps = 60, bitrateKbps = 20000, mouse = "free" }
            })));
        Assert.Equal("gameMissing", missing.Code);
        Assert.Equal("This game is not on your cloud PC any more.", missing.Message);
    }

    private static async Task<(UiGames Games, bool? MouseNow)> InvokeSet(NovaBridgeService bridge, string id, object settings)
    {
        var answer = await bridge.InvokeAsync("games.setSettings", Payload(new { id, settings }));
        Assert.NotNull(answer);
        var type = answer!.GetType();
        var games = (UiGames)type.GetProperty("games")!.GetValue(answer)!;
        var mouseNow = (bool?)type.GetProperty("mouseNow")!.GetValue(answer);
        return (games, mouseNow);
    }

    private static JsonElement Payload(object payload)
    {
        using var document = JsonDocument.Parse(JsonSerializer.Serialize(payload, HostJson.Options));
        return document.RootElement.Clone();
    }

    private async Task Until(Func<bool> condition)
    {
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(5);
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "Timed out waiting.");
            await Task.Delay(5);
        }
    }

    private sealed class FakeLink : IGameLink
    {
        public IReadOnlyList<Game> Games { get; set; } = [];
        public bool IsConnected => true;

        public Task<IReadOnlyList<Game>> ListAsync(CancellationToken ct) => Task.FromResult(Games);
        public Task<byte[]?> ArtAsync(string id, CancellationToken ct) => Task.FromResult<byte[]?>(null);
        public Task<GameOpenResult> OpenAsync(string id, CancellationToken ct) => Task.FromResult(GameOpenResult.Opened);
    }

    private sealed class RecordingController : ISessionController
    {
        public SessionSnapshot Snapshot { get; set; } = new() { State = SessionState.Idle };
        public PlanSnapshot? Plan => null;
        public string? LastStopReason => null;
        public event EventHandler<SessionSnapshot>? SnapshotChanged { add { } remove { } }
        public event EventHandler<StreamStatus>? StreamStatusChanged { add { } remove { } }
        public event EventHandler<int>? TimeLeftWarning { add { } remove { } }
        public event EventHandler? KeepAliveRequested { add { } remove { } }
        public event EventHandler<string>? Diagnostic { add { } remove { } }

        public StartSessionOptions? LastStartOptions { get; private set; }
        public StreamSettings? LastConnectSettings { get; set; }
        public StreamSettings? LastSwitchSettings { get; set; }
        public List<bool> MouseCalls { get; } = new();
        public bool MouseResult { get; set; } = true;

        public Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default) => throw new NotSupportedException();
        public Task SendOtpAsync(string phone, CancellationToken ct = default) => Task.CompletedTask;
        public Task ForgotPasswordAsync(string email, CancellationToken ct = default) => Task.CompletedTask;
        public Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default) => throw new NotSupportedException();
        public Task LogoutAsync(CancellationToken ct = default) => Task.CompletedTask;
        public Task<bool> AdoptRunningClientAsync(CancellationToken ct = default) => Task.FromResult(false);

        public Task StartAsync(StartSessionOptions options, CancellationToken ct = default)
        {
            LastStartOptions = options;
            return Task.CompletedTask;
        }

        public Task ConnectAsync(StreamSettings settings, CancellationToken ct = default)
        {
            LastConnectSettings = settings;
            return Task.CompletedTask;
        }

        public Task EnableKeepAliveAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public Task SwitchToKeepAliveAsync(StreamSettings settings, CancellationToken ct = default)
        {
            LastSwitchSettings = settings;
            return Task.CompletedTask;
        }
        public void SetKeepAliveIntent(bool enabled) { }
        public void DismissError() { }
        public void EndCooldown() { }
        public Task DisconnectAsync(CancellationToken ct = default) => Task.CompletedTask;
        public Task StopAsync(CancellationToken ct = default) => Task.CompletedTask;
        public ClipboardCommand CreateClipboardPasteCommand(string? text = null) => new() { Text = text };

        public Task<bool> SetMouseFreeAsync(bool free, CancellationToken ct = default)
        {
            MouseCalls.Add(free);
            return Task.FromResult(MouseResult);
        }
    }

    private sealed class FakeSink : INovaEventSink
    {
        public List<(string Event, object? Payload)> Events { get; } = new();
        public void Emit(string eventName, object? payload) => Events.Add((eventName, payload));
    }

    private sealed class TestShell : INativeShell
    {
        public void OpenPlans() { }
        public void OpenSignup() { }
        public void OpenSupport() { }
        public void OpenUpdate() { }
        public void OpenLinkSignIn(string url) { }
        public void OpenMicSettings(bool access) { }
        public void ShowStream() { }
        public void ShowInFolder(string path) { }
        public void Minimize() { }
        public void Maximize() { }
        public void Close() { }
        public Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
            => Task.FromResult(new UiClipboardResult());
    }
}
