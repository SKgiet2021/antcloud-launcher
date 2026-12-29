using System.Net;
using System.Text.Json;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Infrastructure.Downloads;

public sealed record HelperDownloads(string Steam, string Epic, int? LastInputSeconds);

public enum DownloadFetchStatus
{
    Ok,
    HelperOld,
    Failed
}

public sealed record DownloadAnswer(DownloadFetchStatus Status, HelperDownloads? Data = null, string? Error = null);

/// <summary>The helper on the cloud PC says whether Steam or Epic is downloading.</summary>
public interface IDownloadLink
{
    bool IsConnected { get; }
    Task<DownloadAnswer> GetAsync(CancellationToken ct);
}

/// <summary>Asks the helper on the cloud PC through its port on this Mac.</summary>
public sealed class HttpDownloadLink : IDownloadLink
{
    private const string Address = "http://127.0.0.1:47812";

    private readonly HttpClient _http;
    private readonly Func<AntcloudLinkStatus> _status;

    public HttpDownloadLink(Func<AntcloudLinkStatus> status, HttpMessageHandler? handler = null)
    {
        _status = status;
        _http = new HttpClient(handler ?? new SocketsHttpHandler { UseProxy = false })
        {
            BaseAddress = new Uri(Address),
            Timeout = TimeSpan.FromSeconds(5),
            MaxResponseContentBufferSize = 1024 * 1024
        };
        _http.DefaultRequestHeaders.Add("X-Antcloud-Link", "1");
    }

    public bool IsConnected => _status().State == AntcloudLinkStatus.Connected;

    public async Task<DownloadAnswer> GetAsync(CancellationToken ct)
    {
        using var response = await _http.GetAsync("/downloads", ct).ConfigureAwait(false);
        if (response.StatusCode is HttpStatusCode.NotFound or HttpStatusCode.MethodNotAllowed)
        {
            return new DownloadAnswer(DownloadFetchStatus.HelperOld);
        }

        if (!response.IsSuccessStatusCode)
        {
            return new DownloadAnswer(DownloadFetchStatus.Failed);
        }

        var text = await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
        try
        {
            using var document = JsonDocument.Parse(text);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return new DownloadAnswer(DownloadFetchStatus.Failed);
            }

            var version = root.TryGetProperty("version", out var versionElement) &&
                          versionElement.ValueKind == JsonValueKind.Number &&
                          versionElement.TryGetInt32(out var versionNumber)
                ? versionNumber
                : 0;
            if (version != 1)
            {
                return new DownloadAnswer(
                    DownloadFetchStatus.Ok, new HelperDownloads("unknown", "unknown", null));
            }

            var steam = ReadString(root, "steam");
            var epic = ReadString(root, "epic");
            int? idle = null;
            if (root.TryGetProperty("lastInputSeconds", out var idleElement) &&
                idleElement.ValueKind == JsonValueKind.Number &&
                idleElement.TryGetInt32(out var idleNumber))
            {
                idle = idleNumber;
            }

            return new DownloadAnswer(
                DownloadFetchStatus.Ok, new HelperDownloads(steam, epic, idle));
        }
        catch (JsonException)
        {
            return new DownloadAnswer(DownloadFetchStatus.Failed);
        }
    }

    private static string ReadString(JsonElement root, string name)
        => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString() ?? "unknown"
            : "unknown";
}
