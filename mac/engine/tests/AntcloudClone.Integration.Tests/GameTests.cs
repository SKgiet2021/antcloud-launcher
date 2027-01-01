using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Games;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Tailscale;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public sealed class GameTests : IDisposable
{
    private static readonly Game Cs = new("steam:730", "Counter-Strike 2", "steam", "aa11", "tall", 100);
    private static readonly Game Dota = new("steam:570", "Dota 2", "steam", null, null, 200);
    private static readonly Game Chrome = new("link:1", "Google Chrome", "shortcut", "bb22", "icon");

    private readonly string _directory = Path.Combine(Path.GetTempPath(), "nova-games-" + Guid.NewGuid().ToString("N"));
    private readonly FakeLink _link = new();
    private readonly FakeClock _clock = new();
    private readonly ConcurrentQueue<string> _notes = new();
    private readonly ConcurrentQueue<string> _log = new();
    private readonly List<GameService> _services = new();
    private int _connects;

    public void Dispose()
    {
        _services.ForEach(service => service.Dispose());
        for (var attempt = 0; attempt < 20 && Directory.Exists(_directory); attempt++)
        {
            try
            {
                Directory.Delete(_directory, recursive: true);
            }
            catch (IOException)
            {
                Thread.Sleep(20); // the last save is still finishing
            }
        }
    }

    private GameService Create(TimeSpan? patience = null)
    {
        var service = new GameService(_link, new GameStore(_directory), _clock,
            retry: TimeSpan.FromMilliseconds(10), refresh: TimeSpan.FromMilliseconds(40), patience: patience,
            secondTry: TimeSpan.FromMilliseconds(150),
            log: _log.Enqueue)
        {
            Note = _notes.Enqueue,
            Connect = () =>
            {
                Interlocked.Increment(ref _connects);
                return Task.CompletedTask;
            }
        };
        _services.Add(service);
        return service;
    }

    private async Task<GameService> CreateWithGames()
    {
        var games = Create();
        games.OnState(SessionState.Streaming);
        await Until(() => games.Current.Games.Count == 3 && games.Current.Games.Any(game => game.Art is not null));
        games.OnState(SessionState.Idle);
        return games;
    }

    [Fact]
    public async Task Games_are_remembered_with_pictures_while_the_pc_is_off()
    {
        await CreateWithGames();
        await Until(() => new GameStore(_directory).ReadArt(Cs) is not null);

        var later = Create();
        Assert.Equal(["Dota 2", "Counter-Strike 2", "Google Chrome"], later.Current.Games.Select(game => game.Name));
        Assert.Equal([true, true, false], later.Current.Games.Select(game => game.Shown));
        Assert.Equal(_link.Picture, later.Art(Cs.Id));
        Assert.Null(later.Art(Dota.Id));
        Assert.Null(later.Art("steam:999"));
    }

    [Fact]
    public async Task The_choice_of_games_is_kept_when_the_list_is_read_again()
    {
        var games = await CreateWithGames();
        games.SetShown(Chrome.Id, true);
        games.SetShown(Cs.Id, false);
        _link.Games = [Cs, Dota with { LastPlayed = 300 }, Chrome];
        games.OnState(SessionState.Streaming);
        await Until(() => games.Current.Games[0].LastPlayed == 300);

        var shown = Create().Current.Games.Where(game => game.Shown).Select(game => game.Name);
        Assert.Equal(["Dota 2", "Google Chrome"], shown);
    }

    [Fact]
    public async Task One_click_waits_for_the_pc_connects_once_and_opens_the_game()
    {
        var games = await CreateWithGames();
        _link.Reachable = false;
        games.Play(Cs.Id);
        Assert.Equal(new UiPendingGame(Cs.Id, Cs.Name), games.Current.Pending);
        foreach (var state in new[] { SessionState.Starting, SessionState.Booting })
        {
            games.OnState(state);
        }

        Assert.Equal(0, _connects);
        games.OnState(SessionState.Ready);
        await Until(() => _connects == 1);
        games.OnState(SessionState.Connecting);
        games.OnState(SessionState.Streaming);
        await Until(() => _notes.Contains("Counter-Strike 2 opens in about half a minute"));
        Assert.Empty(_link.Opened);

        _link.Reachable = true;
        await Until(() => games.Current.Pending is null);
        Assert.Equal([Cs.Id], _link.Opened);
        Assert.Equal("Opening Counter-Strike 2", _notes.Last());
        Assert.Equal(1, _connects);
        Assert.Equal("Counter-Strike 2", games.Current.Games[0].Name);
    }

    [Fact]
    public async Task A_running_stream_opens_the_game_right_away_and_a_hidden_one_is_shown_first()
    {
        var games = await CreateWithGames();
        games.OnState(SessionState.Streaming);
        games.Play(Dota.Id);
        await Until(() => _link.Opened.SequenceEqual([Dota.Id]));
        Assert.Equal(0, _connects);

        await Until(() => games.Current.Pending is null);
        games.OnState(SessionState.KeepAlive);
        games.Play(Cs.Id);
        await Until(() => _connects == 1);
        Assert.Single(_link.Opened);
        games.OnState(SessionState.Streaming);
        await Until(() => _link.Opened.SequenceEqual([Dota.Id, Cs.Id]));
    }

    [Theory]
    [InlineData(SessionState.Idle)]
    [InlineData(SessionState.Cooldown)]
    [InlineData(SessionState.Error)]
    [InlineData(SessionState.LoggedOut)]
    public async Task A_start_that_ends_early_never_opens_the_game_later(SessionState end)
    {
        var games = await CreateWithGames();
        games.Play(Cs.Id);
        games.OnState(SessionState.Starting);
        games.OnState(end);
        await Until(() => games.Current.Pending is null);

        games.OnState(SessionState.Starting);
        games.OnState(SessionState.Ready);
        games.OnState(SessionState.Streaming);
        await Task.Delay(100);
        Assert.Empty(_link.Opened);
        Assert.Equal(0, _connects);
    }

    [Fact]
    public async Task A_start_that_antcloud_throws_back_keeps_the_game_for_the_second_try()
    {
        var games = await CreateWithGames();
        games.Play(Cs.Id);
        games.OnState(SessionState.Starting);
        games.OnState(SessionState.Booting);
        games.OnState(SessionState.Idle); // "reset" by the server; the start page starts again
        Assert.Equal(new UiPendingGame(Cs.Id, Cs.Name), games.Current.Pending);
        games.OnState(SessionState.Starting);
        await Task.Delay(250); // longer than the wait for a second try
        games.OnState(SessionState.Booting);
        games.OnState(SessionState.Ready);
        await Until(() => _connects == 1);
        games.OnState(SessionState.Connecting);
        games.OnState(SessionState.Streaming);
        await Until(() => _link.Opened.SequenceEqual([Cs.Id]));
    }

    [Fact]
    public async Task A_stream_that_ends_before_the_game_opened_drops_it()
    {
        var games = await CreateWithGames();
        _link.Reachable = false;
        games.Play(Cs.Id);
        games.OnState(SessionState.Starting);
        games.OnState(SessionState.Streaming);
        games.OnState(SessionState.Idle);
        Assert.Null(games.Current.Pending);
    }

    [Fact]
    public async Task A_forgotten_or_cancelled_click_does_nothing_on_the_next_start()
    {
        var games = await CreateWithGames();
        games.Play(Cs.Id);
        _clock.UtcNow += TimeSpan.FromMinutes(3);
        games.OnState(SessionState.Starting);
        Assert.Null(games.Current.Pending);

        games.OnState(SessionState.Idle);
        games.Play(Cs.Id);
        games.Cancel();
        games.OnState(SessionState.Streaming);
        await Task.Delay(100);
        Assert.Empty(_link.Opened);
    }

    [Fact]
    public async Task Problems_are_told_inside_the_stream()
    {
        await CreateWithGames();
        var games = Create(patience: TimeSpan.FromMilliseconds(60));
        games.OnState(SessionState.Streaming);
        _link.Result = GameOpenResult.Missing;
        games.Play(Cs.Id);
        await Until(() => _notes.Contains("Counter-Strike 2 is not on this PC any more"));

        await Until(() => games.Current.Pending is null);
        _link.Reachable = false;
        games.Play(Dota.Id);
        await Until(() => _notes.Contains("Dota 2 did not open. Start it here yourself."));
        Assert.Equal("gameMissing", Assert.Throws<NovaBridgeException>(() => games.Play("steam:1")).Code);
    }

    [Fact]
    public async Task An_old_helper_is_noticed_only_while_the_link_is_up()
    {
        var games = Create();
        _link.Reachable = false;
        games.OnState(SessionState.Streaming);
        await Task.Delay(250);
        Assert.Equal("unknown", games.Current.Helper);
        _link.IsConnected = true;
        await Until(() => games.Current.Helper == "old");
        _link.Reachable = true;
        await Until(() => games.Current.Helper == "ready");
    }

    // The connection can break in the middle of the list, not only before it.
    [Fact]
    public async Task A_list_that_breaks_off_is_read_again()
    {
        _link.Broken = new HttpIOException(HttpRequestError.ResponseEnded);
        var games = Create();
        games.OnState(SessionState.Streaming);
        await Until(() => _link.Lists > 0);
        _link.Broken = null;
        await Until(() => games.Current.Games.Count == 3);
    }

    [Fact]
    public async Task A_picture_name_from_the_other_pc_cannot_leave_the_folder()
    {
        var evil = Cs with { Art = @"..\..\evil" };
        _link.Games = [evil];
        var games = Create();
        games.OnState(SessionState.Streaming);
        await Until(() => games.Current.Games.Count == 1);
        await Task.Delay(50);
        Assert.Null(games.Current.Games[0].Art);
        Assert.False(File.Exists(Path.GetFullPath(Path.Combine(_directory, evil.Art + ".art"))));
    }

    [Fact]
    public async Task A_long_game_name_is_shortened_without_cutting_a_character_in_half()
    {
        var longName = new string('a', 38) + "\U0001F600" + "tail";
        _link.Games = [Cs with { Name = longName }, Dota, Chrome];
        var games = await CreateWithGames();
        games.OnState(SessionState.Streaming);

        games.Play(Cs.Id);

        await Until(() => _notes.Contains("Opening " + new string('a', 38) + "…"));
    }

    [Fact]
    public async Task The_requests_match_what_the_helper_expects()
    {
        var asked = new List<string>();
        var link = new HttpGameLink(() => new AntcloudLinkStatus("connected", null), new Handler(request =>
        {
            Assert.Equal("1", request.Headers.GetValues("X-Antcloud-Link").Single());
            Assert.Equal("127.0.0.1:47812", request.RequestUri!.Authority);
            asked.Add(request.Method + " " + request.RequestUri.PathAndQuery);
            return request.RequestUri.AbsolutePath switch
            {
                "/games" => Answer(HttpStatusCode.OK,
                    """{"version":1,"games":[{"id":"steam:730","name":"CS","source":"steam","art":"ab","shape":"tall","lastPlayed":5},{"id":"","name":"x"}]}"""),
                "/games/art" => Answer(HttpStatusCode.NotFound, ""),
                _ => Answer(HttpStatusCode.NoContent, "")
            };
        }));

        Assert.True(link.IsConnected);
        Assert.Equal([new Game("steam:730", "CS", "steam", "ab", "tall", 5)], await link.ListAsync(default));
        Assert.Null(await link.ArtAsync("steam:730", default));
        Assert.Equal(GameOpenResult.Opened, await link.OpenAsync("epic:a b", default));
        Assert.Equal(["GET /games", "GET /games/art?id=steam%3A730", "POST /games/open?id=epic%3Aa%20b"], asked);
    }

    [Fact]
    public async Task A_click_on_home_starts_connects_and_opens_through_the_real_session()
    {
        await CreateWithGames();
        var games = Create();
        var api = new FakeAntcloudApi();
        var launcher = new FakeClientLauncher();
        var socket = new FakeSocketSession();
        var controller = new SessionController(api, socket, launcher,
            new FakeTokenStore { Token = "old-refresh" }, _clock, new SessionControllerOptions { PinFactory = () => 1234 });
        var path = Path.Combine(_directory, "settings.json");
        using var bridge = new NovaBridgeService(controller, new HostSettingsStore(path),
            new HostSessionHistoryStore(path + ".history"), new HostLogBuffer(),
            new HostEnvironmentService(api, clientPath: null), new Shell(), _clock, new Sink(), games: games);
        await controller.LoginWithRefreshAsync();

        var answer = (UiGames)(await bridge.InvokeAsync("games.play", JsonSerializer.SerializeToElement(new { id = Cs.Id })))!;
        Assert.Equal(Cs.Name, answer.Pending?.Name);
        await controller.StartAsync(new StartSessionOptions { Settings = new StreamSettings() });
        socket.Raise(new NewConnectionEvent(2, true));
        await Until(() => launcher.LaunchCalls == 1);
        launcher.Process.EmitLine("Received first video packet");
        await Until(() => _link.Opened.SequenceEqual([Cs.Id]));
        await Until(() => launcher.Process.Notes.Contains("Opening Counter-Strike 2"));
        await Until(() => launcher.Process.MouseFreeCalls.Count == 1);
        Assert.Equal(new[] { true }, launcher.Process.MouseFreeCalls);

        var art = await bridge.InvokeAsync("games.art", JsonSerializer.SerializeToElement(new { id = Cs.Id }));
        Assert.StartsWith("data:image/jpeg;base64,", (string)art!.GetType().GetProperty("data")!.GetValue(art)!);
    }

    [Fact]
    public async Task Game_settings_are_saved_by_id_and_survive_a_restart()
    {
        _link.Games = [Cs, Dota with { Name = Cs.Name }, Chrome];
        var games = await CreateWithGames();
        var first = new GameOverrides
        {
            Resolution = ResolutionTier.P720,
            Fps = 90,
            BitrateKbps = 25000,
            Mouse = GameMouseMode.Locked
        };
        var second = new GameOverrides { Mouse = GameMouseMode.Free };

        games.SetSettings(Cs.Id, first);
        games.SetSettings(Dota.Id, second);

        Assert.Equal(first, games.OverridesFor(Cs.Id));
        Assert.Equal(second, games.OverridesFor(Dota.Id));
        var shownFirst = games.Current.Games.Single(game => game.Id == Cs.Id).Settings;
        Assert.Equal(new UiGameSettings("P720", 90, 25000, "locked"), shownFirst);
        Assert.Equal(new UiGameSettings(null, null, null, "free"),
            games.Current.Games.Single(game => game.Id == Dota.Id).Settings);

        var reopened = Create();
        Assert.Equal(first, reopened.OverridesFor(Cs.Id));
        Assert.Equal(second, reopened.OverridesFor(Dota.Id));
        Assert.Null(reopened.OverridesFor(Chrome.Id));
    }

    [Fact]
    public async Task Same_as_always_removes_only_that_games_settings()
    {
        var games = await CreateWithGames();
        games.SetSettings(Cs.Id, new GameOverrides { Fps = 120 });
        games.SetSettings(Dota.Id, new GameOverrides { Resolution = ResolutionTier.P1440 });

        games.SetSettings(Cs.Id, new GameOverrides());

        Assert.Null(games.OverridesFor(Cs.Id));
        Assert.Equal(new GameOverrides { Resolution = ResolutionTier.P1440 }, games.OverridesFor(Dota.Id));
        Assert.Null(Create().OverridesFor(Cs.Id));
    }

    [Fact]
    public async Task Settings_for_an_unknown_or_invalid_game_are_refused()
    {
        var games = await CreateWithGames();

        var missing = Assert.Throws<NovaBridgeException>(() =>
            games.SetSettings("steam:999", new GameOverrides { Fps = 60 }));
        Assert.Equal("gameMissing", missing.Code);
        Assert.Equal("This game is not on your cloud PC any more.", missing.Message);

        var invalid = Assert.Throws<NovaBridgeException>(() =>
            games.SetSettings(Cs.Id, new GameOverrides { Fps = 75 }));
        Assert.Equal("gameSettingsInvalid", invalid.Code);
        Assert.Equal("Those settings for this game are not valid.", invalid.Message);
        Assert.Null(games.OverridesFor(Cs.Id));
    }

    [Fact]
    public async Task A_settings_save_that_fails_keeps_the_old_choice_and_says_why()
    {
        var games = await CreateWithGames();
        var old = new GameOverrides { Fps = 60 };
        games.SetSettings(Cs.Id, old);
        var file = Path.Combine(_directory, "games.json");
        File.Delete(file);
        Directory.CreateDirectory(file);

        var error = Assert.Throws<NovaBridgeException>(() =>
            games.SetSettings(Cs.Id, new GameOverrides { Mouse = GameMouseMode.Free }));

        Assert.Equal("gameSettingsNotSaved", error.Code);
        Assert.Equal("Your changes could not be saved. Check that your disk has space, then try again.", error.Message);
        Assert.Equal(old, games.OverridesFor(Cs.Id));
    }

    [Fact]
    public void Pictures_and_frame_rates_from_a_damaged_file_are_ignored_on_load()
    {
        Directory.CreateDirectory(_directory);
        File.WriteAllText(Path.Combine(_directory, "games.json"), """
            {
              "games": [{ "id": "steam:730", "name": "Counter-Strike 2", "source": "steam" }],
              "settings": {
                "steam:730": { "resolution": 1, "fps": 75, "bitrateKbps": 20000, "mouse": 1 }
              }
            }
            """);

        var games = Create();

        Assert.Equal(new GameOverrides { Resolution = ResolutionTier.P720, BitrateKbps = 20000, Mouse = GameMouseMode.Free },
            games.OverridesFor("steam:730"));
    }

    [Fact]
    public async Task A_game_that_opens_just_after_the_stream_was_hidden_is_the_active_one()
    {
        var games = await CreateWithGames();
        games.OnState(SessionState.Streaming);
        games.Play(Cs.Id);
        await Until(() => games.Current.Active?.Id == Cs.Id && games.Current.Pending is null);
        var told = 0;
        games.GameOpened = _ =>
        {
            told++;
            return Task.CompletedTask;
        };

        _link.Reachable = false;
        games.Play(Dota.Id);
        games.OnState(SessionState.KeepAlive);
        _link.Reachable = true;
        await Until(() => games.Current.Pending is null);

        Assert.Equal(Dota.Id, games.Current.Active?.Id);
        Assert.Equal(0, told); // No picture is open, so there is no mouse to set.
    }

    [Fact]
    public async Task The_active_game_is_set_when_opened_and_cleared_when_the_stream_ends()
    {
        var games = await CreateWithGames();
        string? announced = null;
        games.GameOpened = id =>
        {
            announced = id;
            return Task.CompletedTask;
        };
        games.OnState(SessionState.Streaming);

        games.Play(Cs.Id);
        await Until(() => games.Current.Active?.Id == Cs.Id && games.Current.Pending is null);

        Assert.Equal(Cs.Id, announced);
        Assert.Equal(Cs.Name, games.Current.Active?.Name);

        _link.Result = GameOpenResult.Missing;
        games.Play(Dota.Id);
        await Until(() => games.Current.Pending is null);
        Assert.Equal(Cs.Id, games.Current.Active?.Id);

        games.OnState(SessionState.KeepAlive);
        Assert.Equal(Cs.Id, games.Current.Active?.Id);
        games.OnState(SessionState.Streaming);
        Assert.Equal(Cs.Id, games.Current.Active?.Id);
        games.OnState(SessionState.Idle);
        Assert.Null(games.Current.Active);
    }

    [Theory]
    [InlineData(SessionState.KeepAlive)]
    [InlineData(SessionState.Connecting)]
    [InlineData(SessionState.Ready)]
    public async Task The_active_game_stays_while_the_stream_is_hidden_or_reconnecting(SessionState next)
    {
        var games = await CreateWithGames();
        games.OnState(SessionState.Streaming);
        games.Play(Cs.Id);
        await Until(() => games.Current.Active?.Id == Cs.Id && games.Current.Pending is null);

        games.OnState(next);

        Assert.Equal(Cs.Id, games.Current.Active?.Id);
        Assert.Equal(Cs.Id, games.ActiveId);
    }

    [Theory]
    [InlineData(SessionState.Idle)]
    [InlineData(SessionState.Cooldown)]
    [InlineData(SessionState.Error)]
    [InlineData(SessionState.LoggedOut)]
    [InlineData(SessionState.Starting)]
    [InlineData(SessionState.Booting)]
    public async Task The_active_game_is_cleared_when_the_pc_ends_or_restarts(SessionState end)
    {
        var games = await CreateWithGames();
        games.OnState(SessionState.Streaming);
        games.Play(Cs.Id);
        await Until(() => games.Current.Active?.Id == Cs.Id && games.Current.Pending is null);

        games.OnState(end);

        Assert.Null(games.Current.Active);
        Assert.Null(games.ActiveId);
    }

    [Fact]
    public async Task A_shown_choice_that_cannot_be_saved_keeps_the_old_choice_and_says_why()
    {
        var games = await CreateWithGames();
        games.SetShown(Cs.Id, false);
        var file = Path.Combine(_directory, "games.json");
        File.Delete(file);
        Directory.CreateDirectory(file);

        var error = Assert.Throws<NovaBridgeException>(() => games.SetShown(Cs.Id, true));
        Assert.Equal("gameSettingsNotSaved", error.Code);
        Assert.Equal("Your changes could not be saved. Check that your disk has space, then try again.", error.Message);
        Assert.False(games.Current.Games.Single(game => game.Id == Cs.Id).Shown);

        Assert.Throws<NovaBridgeException>(() => games.SetShown(Dota.Id, false));
        Assert.True(games.Current.Games.Single(game => game.Id == Dota.Id).Shown);
    }

    [Fact]
    public async Task A_game_that_did_not_open_never_becomes_active()
    {
        var games = await CreateWithGames();
        var announced = 0;
        games.GameOpened = _ =>
        {
            announced++;
            return Task.CompletedTask;
        };
        games.OnState(SessionState.Streaming);
        _link.Result = GameOpenResult.Failed;

        games.Play(Cs.Id);
        await Until(() => games.Current.Pending is null);

        Assert.Null(games.Current.Active);
        Assert.Equal(0, announced);
    }

    private static HttpResponseMessage Answer(HttpStatusCode code, string body)
        => new(code) { Content = new StringContent(body, Encoding.UTF8, "application/json") };

    private async Task Until(Func<bool> condition)
    {
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(5);
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "Timed out waiting. " + string.Join(" / ", _log));
            await Task.Delay(5);
        }
    }

    private sealed class FakeLink : IGameLink
    {
        public IReadOnlyList<Game> Games { get; set; } = [Cs, Dota, Chrome];
        public byte[] Picture { get; } = [0xFF, 0xD8, 1, 2, 3];
        public bool Reachable { get; set; } = true;
        public bool IsConnected { get; set; }
        public GameOpenResult Result { get; set; } = GameOpenResult.Opened;
        public ConcurrentQueue<string> Opened { get; } = new();

        public Exception? Broken { get; set; }
        public int Lists { get; private set; }

        public Task<IReadOnlyList<Game>> ListAsync(CancellationToken ct)
        {
            Lists++;
            return Broken is { } broken ? Task.FromException<IReadOnlyList<Game>>(broken) : Answer(() => Games);
        }

        public Task<byte[]?> ArtAsync(string id, CancellationToken ct) => Answer<byte[]?>(() => Picture);

        public Task<GameOpenResult> OpenAsync(string id, CancellationToken ct) => Answer(() =>
        {
            if (Result == GameOpenResult.Opened)
            {
                Opened.Enqueue(id);
            }

            return Result;
        });

        private Task<T> Answer<T>(Func<T> answer)
            => Reachable ? Task.FromResult(answer()) : Task.FromException<T>(new HttpRequestException("closed"));
    }

    private sealed class Handler(Func<HttpRequestMessage, HttpResponseMessage> answer) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
            => Task.FromResult(answer(request));
    }

    private sealed class Sink : INovaEventSink
    {
        public void Emit(string eventName, object? payload) { }
    }

    private sealed class Shell : INativeShell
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
