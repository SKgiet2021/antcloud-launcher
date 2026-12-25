using System.Net;
using System.Net.Http.Json;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Infrastructure.Games;

/// <summary>A game as the helper on the cloud PC reports it.</summary>
/// <param name="Source">"steam", "epic" or "shortcut".</param>
/// <param name="Art">Changes when the picture changes; null means there is no picture.</param>
/// <param name="Shape">"tall", "wide" or "icon".</param>
/// <param name="LastPlayed">Seconds since 1970, 0 when unknown.</param>
public sealed record Game(
    string Id, string Name, string Source, string? Art = null, string? Shape = null, long LastPlayed = 0);

public enum GameOpenResult
{
    Opened,
    /// <summary>The cloud PC no longer has it.</summary>
    Missing,
    Failed
}

/// <summary>The helper on the cloud PC. Every call throws while it cannot be reached.</summary>
public interface IGameLink
{
    /// <summary>The link itself is up, so a call that fails means the helper is too old.</summary>
    bool IsConnected { get; }
    Task<IReadOnlyList<Game>> ListAsync(CancellationToken ct);
    Task<byte[]?> ArtAsync(string id, CancellationToken ct);
    Task<GameOpenResult> OpenAsync(string id, CancellationToken ct);
}

/// <summary>Talks to tools/antcloud-link (games.go) through its port on this PC.</summary>
public sealed class HttpGameLink : IGameLink
{
    private const string Address = "http://127.0.0.1:47812";

    private readonly HttpClient _http;
    private readonly Func<AntcloudLinkStatus> _status;

    public HttpGameLink(Func<AntcloudLinkStatus> status, HttpMessageHandler? handler = null)
    {
        _status = status;
        _http = new HttpClient(handler ?? new SocketsHttpHandler { UseProxy = false })
        {
            BaseAddress = new Uri(Address),
            Timeout = TimeSpan.FromSeconds(12),
            MaxResponseContentBufferSize = 4 * 1024 * 1024
        };
        _http.DefaultRequestHeaders.Add("X-Antcloud-Link", "1");
    }

    public bool IsConnected => _status().State == AntcloudLinkStatus.Connected;

    public async Task<IReadOnlyList<Game>> ListAsync(CancellationToken ct)
    {
        var answer = await _http.GetFromJsonAsync<ListAnswer>("/games", HostJson.Options, ct);
        return answer?.Games?.Where(game => !string.IsNullOrEmpty(game.Id) && !string.IsNullOrEmpty(game.Name)).ToList()
               ?? throw new HttpRequestException("The answer has no list.");
    }

    public async Task<byte[]?> ArtAsync(string id, CancellationToken ct)
    {
        using var response = await _http.GetAsync("/games/art?id=" + Uri.EscapeDataString(id), ct);
        return response.IsSuccessStatusCode ? await response.Content.ReadAsByteArrayAsync(ct) : null;
    }

    public async Task<GameOpenResult> OpenAsync(string id, CancellationToken ct)
    {
        using var response = await _http.PostAsync("/games/open?id=" + Uri.EscapeDataString(id), null, ct);
        return response.StatusCode switch
        {
            HttpStatusCode.NoContent => GameOpenResult.Opened,
            HttpStatusCode.NotFound => GameOpenResult.Missing,
            _ => GameOpenResult.Failed
        };
    }

    private sealed record ListAnswer(int Version, List<Game>? Games);
}
