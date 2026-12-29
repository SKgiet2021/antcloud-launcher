using System.Net;
using System.Text.Json;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Infrastructure.Files;

public enum FileUploadOutcome
{
    Sent,
    HelperOld,
    NoRoom,
    BadName,
    Failed
}

public sealed record FileUploadResult(FileUploadOutcome Outcome, string? SavedName = null, string? Error = null);

/// <summary>The helper on the cloud PC. Every call throws while it cannot be reached.</summary>
public interface IFileLink
{
    /// <summary>The link itself is up, so a missing route means the helper is too old.</summary>
    bool IsConnected { get; }

    Task<FileUploadResult> UploadAsync(
        string name, Stream content, long length, IProgress<long>? progress, CancellationToken ct);
}

/// <summary>Sends one file to the helper on the cloud PC through its port on this Mac.</summary>
public sealed class HttpFileLink : IFileLink
{
    private const string Address = "http://127.0.0.1:47812";
    internal const int BufferSize = 32 * 1024;

    private readonly HttpClient _http;
    private readonly Func<AntcloudLinkStatus> _status;

    public HttpFileLink(Func<AntcloudLinkStatus> status, HttpMessageHandler? handler = null)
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

    public async Task<FileUploadResult> UploadAsync(
        string name, Stream content, long length, IProgress<long>? progress, CancellationToken ct)
    {
        using var request = new HttpRequestMessage(
            HttpMethod.Put, "/files?name=" + Uri.EscapeDataString(name));
        request.Content = new StreamingContent(content, length, progress);
        request.Content.Headers.ContentLength = length;
        using var response = await _http
            .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct)
            .ConfigureAwait(false);

        if (response.StatusCode == HttpStatusCode.Created)
        {
            var text = await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
            string? saved = null;
            try
            {
                using var document = JsonDocument.Parse(text);
                if (document.RootElement.ValueKind == JsonValueKind.Object &&
                    document.RootElement.TryGetProperty("name", out var savedElement) &&
                    savedElement.ValueKind == JsonValueKind.String)
                {
                    saved = savedElement.GetString();
                }
            }
            catch (JsonException)
            {
                // The upload itself succeeded; the original name stands.
            }

            return new FileUploadResult(
                FileUploadOutcome.Sent, string.IsNullOrWhiteSpace(saved) ? name : saved);
        }

        if (response.StatusCode == HttpStatusCode.BadRequest)
        {
            var text = await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
            return new FileUploadResult(
                text.Contains("badName", StringComparison.Ordinal)
                    ? FileUploadOutcome.BadName
                    : FileUploadOutcome.Failed);
        }

        return response.StatusCode switch
        {
            HttpStatusCode.InsufficientStorage => new FileUploadResult(FileUploadOutcome.NoRoom),
            HttpStatusCode.NotFound or HttpStatusCode.MethodNotAllowed =>
                new FileUploadResult(FileUploadOutcome.HelperOld),
            _ => new FileUploadResult(FileUploadOutcome.Failed)
        };
    }

    /// <summary>Streams the file with one small fixed buffer; never the whole file in memory.</summary>
    private sealed class StreamingContent : HttpContent
    {
        private readonly Stream _source;
        private readonly long _length;
        private readonly IProgress<long>? _progress;

        public StreamingContent(Stream source, long length, IProgress<long>? progress)
        {
            _source = source;
            _length = length;
            _progress = progress;
        }

        protected override bool TryComputeLength(out long length)
        {
            length = _length;
            return true;
        }

        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context)
            => SerializeToStreamAsync(stream, context, CancellationToken.None);

        protected override async Task SerializeToStreamAsync(
            Stream stream, TransportContext? context, CancellationToken cancellationToken)
        {
            var buffer = new byte[BufferSize];
            long sent = 0;
            while (sent < _length)
            {
                var want = (int)Math.Min(buffer.Length, _length - sent);
                var read = await _source
                    .ReadAsync(buffer.AsMemory(0, want), cancellationToken)
                    .ConfigureAwait(false);
                if (read <= 0)
                {
                    throw new IOException("The file became shorter while it was being sent.");
                }

                await stream.WriteAsync(buffer.AsMemory(0, read), cancellationToken).ConfigureAwait(false);
                sent += read;
                _progress?.Report(sent);
            }
        }
    }
}
