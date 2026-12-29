using System.Text.Json;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Infrastructure.Games;

/// <summary>
/// The last known games with their pictures, so Home can show them while the cloud PC is
/// off, plus what the person chose to show. Losing it only means an empty shelf until the
/// next stream.
/// </summary>
public sealed class GameStore
{
    private readonly string _directory;
    private readonly string _path;

    public GameStore(string? directory = null)
    {
        _directory = directory ?? AppPaths.Data("games");
        _path = Path.Combine(_directory, "games.json");
    }

    public sealed class Contents
    {
        public List<Game> Games { get; set; } = new();
        /// <summary>Shown or hidden by hand. Everything else follows the default.</summary>
        public Dictionary<string, bool> Shown { get; set; } = new();
        /// <summary>When this app last opened a game, in seconds since 1970.</summary>
        public Dictionary<string, long> Opened { get; set; } = new();
        /// <summary>Picture and mouse choices by helper id. Missing means "same as always".</summary>
        public Dictionary<string, GameOverrides> Settings { get; set; } = new();
    }

    public Contents Load()
    {
        try
        {
            var contents = JsonSerializer.Deserialize<Contents>(File.ReadAllText(_path), HostJson.Options) ?? new Contents();
            contents.Games = contents.Games?.Where(game => game?.Id is not null && game.Name is not null).ToList() ?? new();
            contents.Shown ??= new();
            contents.Opened ??= new();
            var settings = new Dictionary<string, GameOverrides>(StringComparer.Ordinal);
            foreach (var pair in contents.Settings ?? new())
            {
                if (string.IsNullOrWhiteSpace(pair.Key) || pair.Value is null)
                {
                    continue;
                }

                var clean = pair.Value.Sanitized();
                if (!clean.IsEmpty)
                {
                    settings[pair.Key] = clean;
                }
            }

            contents.Settings = settings;
            return contents;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            return new Contents();
        }
    }

    public void Save(Contents contents) => Write(_path, JsonSerializer.SerializeToUtf8Bytes(contents, HostJson.Options));

    /// <summary>Saves choices the person just made; they must know when they were not kept.</summary>
    public void SaveRequired(Contents contents)
        => Write(_path, JsonSerializer.SerializeToUtf8Bytes(contents, HostJson.Options), required: true);

    public byte[]? ReadArt(Game game)
    {
        try
        {
            return ArtPath(game) is { } path && File.Exists(path) ? File.ReadAllBytes(path) : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    public bool HasArt(Game game) => ArtPath(game) is { } path && File.Exists(path);

    public void SaveArt(Game game, byte[] picture)
    {
        if (ArtPath(game) is { } path)
        {
            Write(path, picture);
        }
    }

    /// <summary>Deletes pictures no game uses any more.</summary>
    public void CleanArt(IEnumerable<Game> games)
    {
        try
        {
            var used = games.Select(ArtPath).ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var file in Directory.EnumerateFiles(_directory, "*.art").Where(file => !used.Contains(file)))
            {
                File.Delete(file);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Old pictures only take a little space.
        }
    }

    /// <summary>The tag comes from another PC, so only a plain one becomes a file name.</summary>
    private string? ArtPath(Game game)
        => game.Art is { Length: > 0 and <= 64 } art && art.All(char.IsAsciiLetterOrDigit)
            ? Path.Combine(_directory, art + ".art")
            : null;

    private void Write(string path, byte[] data, bool required = false)
    {
        string? temporary = null;
        try
        {
            Directory.CreateDirectory(_directory);
            temporary = path + ".tmp";
            File.WriteAllBytes(temporary, data);
            File.Move(temporary, path, overwrite: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            if (required)
            {
                try
                {
                    if (temporary is not null)
                    {
                        File.Delete(temporary);
                    }
                }
                catch (Exception cleanup) when (cleanup is IOException or UnauthorizedAccessException)
                {
                    // Nothing more can be done with the leftover temporary file.
                }

                throw new NovaBridgeException(
                    "gameSettingsNotSaved",
                    "Your changes could not be saved. Check that your disk has space, then try again.");
            }

            // The list still works until the app closes.
        }
    }
}
