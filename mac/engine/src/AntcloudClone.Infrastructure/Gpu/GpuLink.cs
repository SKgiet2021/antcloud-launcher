using System.Net;
using System.Text.Json;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Infrastructure.Gpu;

public sealed record GpuCard(string Name, long MemoryMB, double? UsedMB, double? BusyPercent);

public sealed record GpuProgram(
    string Id,
    string Name,
    int Port,
    bool Running,
    bool Web,
    IReadOnlyList<string> Models);

public sealed record GpuInfo(IReadOnlyList<GpuCard> Gpus, IReadOnlyList<GpuProgram> Programs);

public enum GpuFetchStatus
{
    Ok,
    HelperOld,
    Failed
}

public sealed record GpuFetchResult(GpuFetchStatus Status, GpuInfo? Info = null);

/// <summary>What the helper on the cloud PC says about its graphics cards and programs.</summary>
public interface IGpuLink
{
    /// <summary>The link itself is up, so a missing route means the helper is too old.</summary>
    bool IsConnected { get; }

    /// <summary>When the running link helper began; its files from before that mean nothing.</summary>
    DateTime StartedAt { get; }

    Task<GpuFetchResult> GetAsync(CancellationToken ct);
}

/// <summary>Asks the helper on the cloud PC through its port on this Mac.</summary>
public sealed class HttpGpuLink : IGpuLink
{
    private const string Address = "http://127.0.0.1:47812";
    private const int MaxBodyBytes = 512 * 1024;
    private const int MaxModels = 30;

    private readonly HttpClient _http;
    private readonly Func<AntcloudLinkStatus> _status;

    private readonly Func<DateTime>? _startedAt;

    public HttpGpuLink(
        Func<AntcloudLinkStatus> status,
        HttpMessageHandler? handler = null,
        Func<DateTime>? startedAt = null)
    {
        _status = status;
        _startedAt = startedAt;
        _http = new HttpClient(handler ?? new SocketsHttpHandler { UseProxy = false })
        {
            BaseAddress = new Uri(Address),
            Timeout = System.Threading.Timeout.InfiniteTimeSpan,
            MaxResponseContentBufferSize = MaxBodyBytes
        };
        _http.DefaultRequestHeaders.Add("X-Antcloud-Link", "1");
    }

    public bool IsConnected => _status().State == AntcloudLinkStatus.Connected;

    public DateTime StartedAt => _startedAt?.Invoke() ?? DateTime.MinValue;

    public async Task<GpuFetchResult> GetAsync(CancellationToken ct)
    {
        using var response = await _http
            .GetAsync("/gpu", HttpCompletionOption.ResponseHeadersRead, ct)
            .ConfigureAwait(false);
        if (response.StatusCode is HttpStatusCode.NotFound or HttpStatusCode.MethodNotAllowed)
        {
            return new GpuFetchResult(GpuFetchStatus.HelperOld);
        }

        if (response.StatusCode != HttpStatusCode.OK)
        {
            return new GpuFetchResult(GpuFetchStatus.Failed);
        }

        string text;
        try
        {
            text = await ReadLimitedAsync(response.Content, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex) when (ex is IOException or HttpRequestException or InvalidOperationException)
        {
            return new GpuFetchResult(GpuFetchStatus.Failed);
        }

        var info = Parse(text);
        return info is null
            ? new GpuFetchResult(GpuFetchStatus.Failed)
            : new GpuFetchResult(GpuFetchStatus.Ok, info);
    }

    private static async Task<string> ReadLimitedAsync(HttpContent content, CancellationToken ct)
    {
        await using var stream = await content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        using var memory = new MemoryStream();
        var buffer = new byte[16 * 1024];
        while (true)
        {
            var read = await stream.ReadAsync(buffer, ct).ConfigureAwait(false);
            if (read <= 0)
            {
                break;
            }

            if (memory.Length + read > MaxBodyBytes)
            {
                throw new IOException("The answer is too big.");
            }

            memory.Write(buffer, 0, read);
        }

        return System.Text.Encoding.UTF8.GetString(memory.GetBuffer(), 0, (int)memory.Length);
    }

    /// <summary>Reads the answer defensively: bad entries are left out, bad JSON is a failure.</summary>
    internal static GpuInfo? Parse(string text)
    {
        try
        {
            using var document = JsonDocument.Parse(text, new JsonDocumentOptions { MaxDepth = 16 });
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            var gpus = new List<GpuCard>();
            if (root.TryGetProperty("gpus", out var gpusElement) && gpusElement.ValueKind == JsonValueKind.Array)
            {
                foreach (var entry in gpusElement.EnumerateArray())
                {
                    if (entry.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    var name = ReadString(entry, "name");
                    var memory = ReadLong(entry, "memoryMB");
                    if (string.IsNullOrWhiteSpace(name) || memory is null)
                    {
                        continue;
                    }

                    gpus.Add(new GpuCard(
                        name,
                        Math.Max(0, memory.Value),
                        ReadNumber(entry, "usedMB"),
                        ReadNumber(entry, "busyPercent")));
                }
            }

            var programs = new List<GpuProgram>();
            if (root.TryGetProperty("programs", out var programsElement) &&
                programsElement.ValueKind == JsonValueKind.Array)
            {
                foreach (var entry in programsElement.EnumerateArray())
                {
                    if (entry.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    var id = ReadString(entry, "id");
                    if (string.IsNullOrWhiteSpace(id))
                    {
                        continue;
                    }

                    var name = ReadString(entry, "name");
                    var port = ReadLong(entry, "port");
                    var models = new List<string>();
                    if (entry.TryGetProperty("models", out var modelsElement) &&
                        modelsElement.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var model in modelsElement.EnumerateArray())
                        {
                            if (models.Count >= MaxModels)
                            {
                                break;
                            }

                            if (model.ValueKind == JsonValueKind.String && model.GetString() is { Length: > 0 } value)
                            {
                                models.Add(value);
                            }
                        }
                    }

                    programs.Add(new GpuProgram(
                        id,
                        string.IsNullOrWhiteSpace(name) ? id : name,
                        port is > 0 and <= 65535 ? (int)port.Value : 0,
                        ReadBool(entry, "running"),
                        ReadBool(entry, "web"),
                        models));
                }
            }

            return new GpuInfo(gpus, programs);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static string? ReadString(JsonElement entry, string name)
        => entry.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    private static bool ReadBool(JsonElement entry, string name)
        => entry.TryGetProperty(name, out var value) &&
           value.ValueKind is JsonValueKind.True or JsonValueKind.False &&
           value.GetBoolean();

    private static long? ReadLong(JsonElement entry, string name)
    {
        if (!entry.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.Number)
        {
            return null;
        }

        if (value.TryGetInt64(out var whole))
        {
            return whole;
        }

        return value.TryGetDouble(out var number) && double.IsFinite(number)
            ? (long)Math.Clamp(number, long.MinValue, long.MaxValue)
            : null;
    }

    private static double? ReadNumber(JsonElement entry, string name)
    {
        if (!entry.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.Number)
        {
            return null;
        }

        if (value.TryGetDouble(out var number) && double.IsFinite(number))
        {
            return Math.Max(0, number);
        }

        return null;
    }
}
