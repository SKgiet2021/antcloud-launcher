using System.Diagnostics;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Infrastructure.Games;

public sealed record UiGameSettings(string? Resolution, int? Fps, int? BitrateKbps, string? Mouse);

public sealed record UiGame(string Id, string Name, string Source, string? Art, string? Shape, long LastPlayed, bool Shown,
    UiGameSettings Settings);

/// <param name="Name">The game that opens by itself once the stream is there.</param>
public sealed record UiPendingGame(string Id, string Name);

/// <param name="Helper">"unknown", "ready", or "old" when the cloud PC's helper has no game list yet.</param>
/// <param name="Active">The game the running stream is playing through this list.</param>
public sealed record UiGames(string Helper, IReadOnlyList<UiGame> Games, UiPendingGame? Pending, UiPendingGame? Active);

/// <summary>
/// The games on the cloud PC and the one-click start: start the PC, connect, and open the
/// game as soon as the helper there answers, which is about half a minute into the stream.
/// </summary>
public sealed class GameService : IDisposable
{
    private readonly IGameLink _link;
    private readonly GameStore _store;
    private readonly IClock _clock;
    private readonly TimeSpan _retry;
    private readonly TimeSpan _refresh;
    private readonly TimeSpan _patience;
    private readonly TimeSpan _secondTry;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private readonly GameStore.Contents _contents;
    private string _helper = "unknown";
    private SessionState _state;
    private Pending? _pending;
    private UiPendingGame? _active;
    private CancellationTokenSource? _syncing;

    public GameService(IGameLink link, GameStore store, IClock clock, TimeSpan? retry = null,
        TimeSpan? refresh = null, TimeSpan? patience = null, TimeSpan? secondTry = null, Action<string>? log = null)
    {
        _link = link;
        _store = store;
        _clock = clock;
        _retry = retry ?? TimeSpan.FromSeconds(1);
        _refresh = refresh ?? TimeSpan.FromMinutes(5);
        _patience = patience ?? TimeSpan.FromSeconds(100);
        _secondTry = secondTry ?? TimeSpan.FromSeconds(15);
        _log = log;
        _contents = _store.Load();
    }

    private sealed class Pending(Game game, DateTimeOffset at)
    {
        public Game Game { get; } = game;
        public DateTimeOffset At { get; } = at;
        public CancellationTokenSource Cancelled { get; } = new();
        public bool Started { get; set; }
        public bool Connecting { get; set; }
        public bool Opening { get; set; }
    }

    public event EventHandler<UiGames>? Changed;

    /// <summary>Connects to the PC that is ready or kept on. Set by the bridge.</summary>
    public Func<Task> Connect { get; set; } = () => Task.CompletedTask;

    /// <summary>Shows a short text on top of the stream. Set by the bridge.</summary>
    public Action<string> Note { get; set; } = _ => { };

    /// <summary>Called after a game opened in a running stream. Set by the bridge.</summary>
    public Func<string, Task> GameOpened { get; set; } = _ => Task.CompletedTask;

    public string? PendingId
    {
        get
        {
            lock (_gate)
            {
                return _pending?.Game.Id;
            }
        }
    }

    public string? ActiveId
    {
        get
        {
            lock (_gate)
            {
                return _active?.Id;
            }
        }
    }

    public GameOverrides? OverridesFor(string id)
    {
        lock (_gate)
        {
            return _contents.Settings.GetValueOrDefault(id);
        }
    }

    public UiGames Current
    {
        get
        {
            lock (_gate)
            {
                return Describe();
            }
        }
    }

    public byte[]? Art(string id)
    {
        Game? game;
        lock (_gate)
        {
            game = Find(id);
        }

        return game is null ? null : _store.ReadArt(game);
    }

    public void SetShown(string id, bool shown)
    {
        lock (_gate)
        {
            if (Find(id) is null)
            {
                return;
            }

            var had = _contents.Shown.TryGetValue(id, out var previous);
            _contents.Shown[id] = shown;
            try
            {
                _store.SaveRequired(_contents);
            }
            catch
            {
                if (had)
                {
                    _contents.Shown[id] = previous;
                }
                else
                {
                    _contents.Shown.Remove(id);
                }

                throw;
            }
        }

        RaiseChanged();
    }

    public void SetSettings(string id, GameOverrides settings)
    {
        if (!settings.IsValid)
        {
            throw new NovaBridgeException("gameSettingsInvalid", "Those settings for this game are not valid.");
        }

        lock (_gate)
        {
            if (Find(id) is null)
            {
                throw new NovaBridgeException("gameMissing", "This game is not on your cloud PC any more.");
            }

            var had = _contents.Settings.TryGetValue(id, out var previous);
            if (settings.IsEmpty)
            {
                _contents.Settings.Remove(id);
            }
            else
            {
                _contents.Settings[id] = settings;
            }

            try
            {
                _store.SaveRequired(_contents);
            }
            catch
            {
                if (had)
                {
                    _contents.Settings[id] = previous!;
                }
                else
                {
                    _contents.Settings.Remove(id);
                }

                throw;
            }
        }

        RaiseChanged();
    }

    /// <summary>Opens the game now, or as soon as the PC that is off or starting shows a picture.</summary>
    public void Play(string id)
    {
        lock (_gate)
        {
            var game = Find(id) ?? throw new NovaBridgeException("gameMissing", "This game is not on your cloud PC any more.");
            if (_state is SessionState.LoggedOut or SessionState.Cooldown)
            {
                throw new NovaBridgeException("notNow", "Your cloud PC is not ready to start yet.");
            }

            _pending?.Cancelled.Cancel();
            _pending = new Pending(game, _clock.UtcNow);
        }

        _log?.Invoke("asked for " + id);
        RaiseChanged();
        Advance();
    }

    public void Cancel()
    {
        lock (_gate)
        {
            if (_pending is null)
            {
                return;
            }

            _pending.Cancelled.Cancel();
            _pending = null;
        }

        RaiseChanged();
    }

    /// <summary>Called with every change of the session.</summary>
    public void OnState(SessionState state)
    {
        var dropped = false;
        var activeCleared = false;
        Pending? thrownBack = null;
        lock (_gate)
        {
            if (state == _state)
            {
                return;
            }

            _state = state;
            // A hidden stream or a reconnect is still the same PC and game.
            if ((state is SessionState.Idle or SessionState.Cooldown or SessionState.Error or
                    SessionState.LoggedOut or SessionState.Starting or SessionState.Booting) &&
                _active is not null)
            {
                _active = null;
                activeCleared = true;
            }

            if (_pending is not null)
            {
                var over = state is SessionState.Idle or SessionState.Cooldown or SessionState.Error or SessionState.LoggedOut;
                var forgotten = !_pending.Started && _clock.UtcNow - _pending.At > TimeSpan.FromMinutes(2);
                if (state is SessionState.Idle && _pending is { Started: true, Opening: false })
                {
                    // Antcloud sometimes throws a start back, and the start page tries again at once.
                    thrownBack = _pending;
                    _pending.Started = false;
                    _pending.Connecting = false;
                }
                else if ((over && _pending.Started) || forgotten)
                {
                    _pending.Cancelled.Cancel();
                    _pending = null;
                    dropped = true;
                }
                else if (!over)
                {
                    _pending.Started = true;
                }
            }

            if (state is SessionState.Streaming or SessionState.KeepAlive)
            {
                if (_syncing is null)
                {
                    _syncing = new CancellationTokenSource();
                    _ = KeepInSyncAsync(_syncing.Token);
                }
            }
            else
            {
                _syncing?.Cancel();
                _syncing = null;
            }
        }

        if (dropped || activeCleared)
        {
            RaiseChanged();
        }

        if (thrownBack is not null)
        {
            _ = ForgetWithoutSecondTryAsync(thrownBack);
        }

        Advance();
    }

    private async Task ForgetWithoutSecondTryAsync(Pending pending)
    {
        try
        {
            await Task.Delay(_secondTry, pending.Cancelled.Token);
        }
        catch (OperationCanceledException)
        {
            return;
        }

        lock (_gate)
        {
            if (pending.Started)
            {
                return;
            }
        }

        Finish(pending);
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _syncing?.Cancel();
            _syncing = null;
            _pending?.Cancelled.Cancel();
            _pending = null;
        }
    }

    /// <summary>Takes the next step for the waiting game, if there is one to take.</summary>
    private void Advance()
    {
        Pending? pending;
        bool connect, open;
        lock (_gate)
        {
            pending = _pending;
            if (pending is null)
            {
                return;
            }

            connect = !pending.Connecting && _state is (SessionState.Ready or SessionState.KeepAlive);
            open = !pending.Opening && _state == SessionState.Streaming;
            pending.Connecting |= connect;
            pending.Opening |= open;
        }

        if (connect)
        {
            _ = ConnectAsync(pending);
        }

        if (open)
        {
            _ = OpenAsync(pending);
        }
    }

    private async Task ConnectAsync(Pending pending)
    {
        try
        {
            await Task.Yield(); // never inside the session's own state change
            await Connect();
        }
        catch (Exception ex)
        {
            _log?.Invoke("could not connect: " + ex.Message);
            Finish(pending);
        }
    }

    private async Task OpenAsync(Pending pending)
    {
        var name = Short(pending.Game.Name);
        var ct = pending.Cancelled.Token;
        try
        {
            var waited = Stopwatch.StartNew();
            for (var first = true; waited.Elapsed < _patience; first = false)
            {
                GameOpenResult? result = null;
                try
                {
                    result = await _link.OpenAsync(pending.Game.Id, ct);
                }
                catch (Exception ex) when (!ct.IsCancellationRequested && ex is HttpRequestException or TaskCanceledException)
                {
                    // The helper opens its door about 25 seconds after the picture.
                }

                if (result is not null)
                {
                    _log?.Invoke($"{pending.Game.Id}: {result}");
                    var activeSet = false;
                    if (result == GameOpenResult.Opened)
                    {
                        lock (_gate)
                        {
                            _contents.Opened[pending.Game.Id] = _clock.UtcNow.ToUnixTimeSeconds();
                            _store.Save(_contents);
                            // It can open just after the stream was hidden; showing it again needs its settings.
                            if (_state is SessionState.Streaming or SessionState.KeepAlive or
                                SessionState.Connecting or SessionState.Ready)
                            {
                                _active = new UiPendingGame(pending.Game.Id, pending.Game.Name);
                                activeSet = _state == SessionState.Streaming;
                            }
                        }
                    }

                    Note(result switch
                    {
                        GameOpenResult.Opened => $"Opening {name}",
                        GameOpenResult.Missing => $"{name} is not on this PC any more",
                        _ => $"{name} did not open. Start it here yourself."
                    });
                    if (activeSet)
                    {
                        try
                        {
                            await GameOpened(pending.Game.Id);
                        }
                        catch (Exception ex)
                        {
                            _log?.Invoke("could not apply the mouse setting: " + ex.Message);
                        }
                    }

                    Finish(pending);
                    return;
                }

                if (first)
                {
                    Note($"{name} opens in about half a minute");
                }

                await Task.Delay(_retry, ct);
            }

            _log?.Invoke(pending.Game.Id + ": the helper did not answer in time");
            Note($"{name} did not open. Start it here yourself.");
            Finish(pending);
        }
        catch (OperationCanceledException)
        {
            // Stopped, or another game was chosen.
        }
    }

    private void Finish(Pending pending)
    {
        lock (_gate)
        {
            if (!ReferenceEquals(pending, _pending))
            {
                return;
            }

            _pending = null;
        }

        RaiseChanged();
    }

    private async Task KeepInSyncAsync(CancellationToken ct)
    {
        var refused = 0;
        await Task.Yield(); // the caller holds the lock
        try
        {
            while (true)
            {
                try
                {
                    await SyncAsync(ct);
                    refused = 0;
                    await Task.Delay(_refresh, ct);
                }
                catch (Exception ex) when (!ct.IsCancellationRequested &&
                                           ex is HttpRequestException or IOException or TaskCanceledException or System.Text.Json.JsonException)
                {
                    refused = _link.IsConnected ? refused + 1 : 0;
                    if (refused == 3)
                    {
                        _log?.Invoke("the helper on the cloud PC has no game list");
                        SetHelper("old");
                    }

                    await Task.Delay(refused >= 3 ? _refresh : _retry * 5, ct);
                }
            }
        }
        catch (OperationCanceledException)
        {
            // The stream is over.
        }
        catch (Exception ex)
        {
            _log?.Invoke("stopped reading the list: " + ex);
        }
    }

    private async Task SyncAsync(CancellationToken ct)
    {
        var games = await _link.ListAsync(ct);
        bool changed;
        lock (_gate)
        {
            changed = !games.SequenceEqual(_contents.Games) || _helper != "ready";
            _helper = "ready";
            if (changed)
            {
                _contents.Games = games.ToList();
                _store.Save(_contents);
            }
        }

        if (changed)
        {
            _log?.Invoke($"{games.Count} games and shortcuts");
            RaiseChanged();
        }

        // Pictures come one by one, the visible ones first, to stay out of the stream's way.
        List<Game> missing;
        lock (_gate)
        {
            missing = games.Where(game => !string.IsNullOrEmpty(game.Art) && !_store.HasArt(game))
                .OrderByDescending(IsShown).ToList();
        }

        var arrived = 0;
        foreach (var game in missing)
        {
            if (await _link.ArtAsync(game.Id, ct) is { Length: > 0 } picture)
            {
                _store.SaveArt(game, picture);
                arrived++;
            }
        }

        if (arrived > 0)
        {
            RaiseChanged();
        }

        _store.CleanArt(games);
    }

    private void SetHelper(string helper)
    {
        lock (_gate)
        {
            if (_helper == helper)
            {
                return;
            }

            _helper = helper;
        }

        RaiseChanged();
    }

    private Game? Find(string id) => _contents.Games.FirstOrDefault(game => game.Id == id);

    /// <summary>Steam and Epic only list games. A desktop also holds other programs, so those start hidden.</summary>
    private bool IsShown(Game game) => _contents.Shown.TryGetValue(game.Id, out var shown) ? shown : game.Source != "shortcut";

    private UiGames Describe() => new(
        _helper,
        _contents.Games
            .Select(game => new UiGame(game.Id, game.Name, game.Source,
                _store.HasArt(game) ? game.Art : null, game.Shape,
                Math.Max(game.LastPlayed, _contents.Opened.GetValueOrDefault(game.Id)), IsShown(game),
                DescribeSettings(_contents.Settings.GetValueOrDefault(game.Id))))
            .OrderByDescending(game => game.LastPlayed)
            .ThenBy(game => game.Name, StringComparer.CurrentCultureIgnoreCase)
            .ToList(),
        _pending is null ? null : new UiPendingGame(_pending.Game.Id, _pending.Game.Name),
        _active);

    private static UiGameSettings DescribeSettings(GameOverrides? overrides)
    {
        var value = overrides ?? new GameOverrides();
        return new UiGameSettings(
            value.Resolution?.ToString(),
            value.Fps,
            value.BitrateKbps,
            value.Mouse switch
            {
                GameMouseMode.Free => "free",
                GameMouseMode.Locked => "locked",
                _ => null
            });
    }

    private static string Short(string name, int max = 40)
    {
        if (name.Length <= max) return name;
        var end = max - 1;
        if (char.IsHighSurrogate(name[end - 1])) end--;
        return name[..end].TrimEnd() + "…";
    }

    private void RaiseChanged() => Changed?.Invoke(this, Current);
}
