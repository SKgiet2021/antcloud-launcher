using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Infrastructure.Files;

public enum OutboxListStatus
{
    Ok,
    HelperOld,
    Failed
}

public sealed record OutboxFile(string Id, string Name, long Size, string? Modified);

public sealed record OutboxListing(string? Token, string Folder, int Skipped, IReadOnlyList<OutboxFile> Files);

public sealed record OutboxListResult(OutboxListStatus Status, OutboxListing? Listing = null);

public enum OutboxReadStatus
{
    Ok,
    Changed,
    Gone,
    Failed
}

/// <summary>An open answer from the outbox: the body counts from RangeStart when Resumed is true.</summary>
public sealed record OutboxReadResult(
    OutboxReadStatus Status,
    Stream? Content = null,
    long? ContentLength = null,
    bool Resumed = false);

/// <summary>The helper on the cloud PC. Every call throws while it cannot be reached.</summary>
public interface IOutboxLink
{
    /// <summary>The link itself is up, so a missing route means the helper is too old.</summary>
    bool IsConnected { get; }

    /// <summary>With a token the helper waits up to <paramref name="wait"/> for the list to change.</summary>
    Task<OutboxListResult> ListAsync(string? since, TimeSpan wait, CancellationToken ct);

    /// <summary>Opens one file from the outbox, starting at <paramref name="offset"/> bytes.</summary>
    Task<OutboxReadResult> OpenAsync(string id, long offset, CancellationToken ct);

    /// <summary>True once the PC has moved the file to its Sent folder, or no longer has it to move.</summary>
    Task<bool> MarkDoneAsync(string id, long size, CancellationToken ct);
}

/// <summary>Files from the PC's To Mac folder through the helper's port on this Mac.</summary>
public sealed class HttpOutboxLink : IOutboxLink
{
    private const string Address = "http://127.0.0.1:47812";

    private readonly HttpClient _http;
    private readonly Func<AntcloudLinkStatus> _status;

    public HttpOutboxLink(Func<AntcloudLinkStatus> status, HttpMessageHandler? handler = null)
    {
        _status = status;
        _http = new HttpClient(handler ?? new SocketsHttpHandler { UseProxy = false })
        {
            BaseAddress = new Uri(Address),
            Timeout = System.Threading.Timeout.InfiniteTimeSpan,
            MaxResponseContentBufferSize = 1024 * 1024
        };
        _http.DefaultRequestHeaders.Add("X-Antcloud-Link", "1");
    }

    public bool IsConnected => _status().State == AntcloudLinkStatus.Connected;

    public async Task<OutboxListResult> ListAsync(string? since, TimeSpan wait, CancellationToken ct)
    {
        var seconds = Math.Max(0, (int)Math.Ceiling(wait.TotalSeconds));
        var query = "?wait=" + seconds.ToString(System.Globalization.CultureInfo.InvariantCulture);
        if (!string.IsNullOrEmpty(since))
        {
            query += "&since=" + Uri.EscapeDataString(since);
        }

        // A link that died without a word must not keep the look waiting for ever.
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(TimeSpan.FromSeconds(seconds + 20));
        using var response = await _http
            .GetAsync("/outbox" + query, HttpCompletionOption.ResponseHeadersRead, limit.Token)
            .ConfigureAwait(false);
        if (response.StatusCode is HttpStatusCode.NotFound or HttpStatusCode.MethodNotAllowed)
        {
            return new OutboxListResult(OutboxListStatus.HelperOld);
        }

        if (response.StatusCode != HttpStatusCode.OK)
        {
            return new OutboxListResult(OutboxListStatus.Failed);
        }

        var text = await response.Content.ReadAsStringAsync(limit.Token).ConfigureAwait(false);
        try
        {
            using var document = JsonDocument.Parse(text);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return new OutboxListResult(OutboxListStatus.Failed);
            }

            var token = root.TryGetProperty("token", out var tokenElement) &&
                        tokenElement.ValueKind == JsonValueKind.String
                ? tokenElement.GetString()
                : null;
            var folder = root.TryGetProperty("folder", out var folderElement) &&
                         folderElement.ValueKind == JsonValueKind.String
                ? folderElement.GetString() ?? "To Mac"
                : "To Mac";
            var skipped = root.TryGetProperty("skipped", out var skippedElement) &&
                          skippedElement.ValueKind == JsonValueKind.Number &&
                          skippedElement.TryGetInt32(out var skippedValue)
                ? Math.Max(0, skippedValue)
                : 0;

            var files = new List<OutboxFile>();
            if (root.TryGetProperty("files", out var filesElement) &&
                filesElement.ValueKind == JsonValueKind.Array)
            {
                foreach (var entry in filesElement.EnumerateArray())
                {
                    if (entry.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    var id = ReadString(entry, "id");
                    var name = ReadString(entry, "name");
                    if (string.IsNullOrEmpty(id) || name is null)
                    {
                        continue;
                    }

                    var size = 0L;
                    if (entry.TryGetProperty("size", out var sizeElement) &&
                        sizeElement.ValueKind == JsonValueKind.Number &&
                        sizeElement.TryGetInt64(out var sizeValue) &&
                        sizeValue >= 0)
                    {
                        size = sizeValue;
                    }
                    else
                    {
                        continue;
                    }

                    var modified = ReadString(entry, "modified");
                    files.Add(new OutboxFile(id, name, size, modified));
                }
            }

            return new OutboxListResult(
                OutboxListStatus.Ok, new OutboxListing(token, folder, skipped, files));
        }
        catch (JsonException)
        {
            return new OutboxListResult(OutboxListStatus.Failed);
        }
    }

    public async Task<OutboxReadResult> OpenAsync(string id, long offset, CancellationToken ct)
    {
        using var request = new HttpRequestMessage(
            HttpMethod.Get, "/outbox/file?id=" + Uri.EscapeDataString(id));
        if (offset > 0)
        {
            request.Headers.Range = new RangeHeaderValue(offset, null);
        }

        var response = await _http
            .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct)
            .ConfigureAwait(false);
        try
        {
            if (response.StatusCode == HttpStatusCode.Conflict)
            {
                response.Dispose();
                return new OutboxReadResult(OutboxReadStatus.Changed);
            }

            if (response.StatusCode == HttpStatusCode.NotFound)
            {
                response.Dispose();
                return new OutboxReadResult(OutboxReadStatus.Gone);
            }

            if (response.StatusCode != HttpStatusCode.OK &&
                response.StatusCode != HttpStatusCode.PartialContent)
            {
                response.Dispose();
                return new OutboxReadResult(OutboxReadStatus.Failed);
            }

            var resumed = response.StatusCode == HttpStatusCode.PartialContent;
            var length = response.Content.Headers.ContentLength;
            var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            return new OutboxReadResult(
                OutboxReadStatus.Ok, new ResponseStream(stream, response), length, resumed);
        }
        catch
        {
            response.Dispose();
            throw;
        }
    }

    public async Task<bool> MarkDoneAsync(string id, long size, CancellationToken ct)
    {
        var path = "/outbox/done?id=" + Uri.EscapeDataString(id) +
                   "&size=" + size.ToString(System.Globalization.CultureInfo.InvariantCulture);
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(TimeSpan.FromSeconds(20));
        using var response = await _http.PostAsync(path, content: null, limit.Token).ConfigureAwait(false);

        // Gone or changed on the PC: there is nothing left to move, and asking again would never end.
        return response.StatusCode is HttpStatusCode.OK or HttpStatusCode.NotFound or HttpStatusCode.Conflict;
    }

    private static string? ReadString(JsonElement root, string name)
        => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    /// <summary>Keeps the answer alive until the body stream is closed.</summary>
    private sealed class ResponseStream : Stream
    {
        private readonly Stream _inner;
        private readonly HttpResponseMessage _response;
        private bool _disposed;

        public ResponseStream(Stream inner, HttpResponseMessage response)
        {
            _inner = inner;
            _response = response;
        }

        public override bool CanRead => _inner.CanRead;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override void Flush() => _inner.Flush();
        public override int Read(byte[] buffer, int offset, int count) => _inner.Read(buffer, offset, count);
        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken ct)
            => _inner.ReadAsync(buffer, offset, count, ct);
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
            => _inner.ReadAsync(buffer, ct);
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        protected override void Dispose(bool disposing)
        {
            if (disposing && !_disposed)
            {
                _disposed = true;
                _inner.Dispose();
                _response.Dispose();
            }

            base.Dispose(disposing);
        }
    }
}
