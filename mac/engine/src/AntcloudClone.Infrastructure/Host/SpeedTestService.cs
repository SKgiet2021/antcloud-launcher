using System.Diagnostics;
using System.Net.Sockets;
using System.Text.Json;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Infrastructure.Host;

/// <summary>
/// Pre-session link check: what the connection can actually carry before a
/// stream is started. Measures the three things that decide whether a stream
/// will feel good — round-trip and its variance, download, and upload — then
/// turns them into a bitrate the line can hold with headroom.
///
/// Latency targets Antcloud's own socket host, not Cloudflare: it sits in the
/// same /23 as the cloud PCs, so its round trip is the closest stand-in for
/// the VM's that exists before a VM is allocated. Throughput uses Cloudflare's
/// public speed endpoints because the vendor exposes none; that measures the
/// user's line, which is the part we can change.
/// </summary>
public sealed class SpeedTestService
{
    private const string LatencyHost = "socket.antcloud.co";
    private const int LatencyPort = 8000;
    private const int LatencySamples = 20;
    private const int LatencySampleGapMs = 120;

    private const string DownloadUrl = "https://speed.cloudflare.com/__down?bytes=25000000";
    private const string UploadUrl = "https://speed.cloudflare.com/__up";

    /// <summary>
    /// Upper bound on the upload body. The measurement is time-boxed, not
    /// size-boxed: whichever comes first, the window or this cap, ends the
    /// test. A fixed-size body made a slow uplink cancel itself — 8 MB at
    /// 10 Mbps is 6.7 s of transfer before TLS setup, which overran the old
    /// 8 s deadline and surfaced as "The operation was canceled."
    /// </summary>
    private const int UploadMaxBytes = 20_000_000;

    private static readonly TimeSpan DownloadWindow = TimeSpan.FromSeconds(8);
    private static readonly TimeSpan UploadWindow = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan SampleTimeout = TimeSpan.FromSeconds(2);

    // Hard ceiling for one run. The stages bound themselves, but this keeps a
    // stalled socket or HTTP stack from holding the run open forever. The
    // worst-case sum of the stage windows is
    //   21 handshakes * 2 s + 20 gaps * 120 ms + 8 s + 10 s = 62.4 s.
    private static readonly TimeSpan RunDeadline = TimeSpan.FromSeconds(64);

    private readonly HttpClient _http;
    private readonly string _latencyHost;
    private readonly int _latencyPort;
    private readonly TimeSpan _runDeadline;
    private readonly object _gate = new();
    private CancellationTokenSource? _running;
    private bool _cancelledByOwner;
    private UiSpeedTestResult? _last;

    public SpeedTestService(
        HttpClient? http = null,
        string? latencyHost = null,
        int? latencyPort = null,
        TimeSpan? runDeadline = null)
    {
        _http = http ?? new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        _latencyHost = latencyHost ?? LatencyHost;
        _latencyPort = latencyPort ?? LatencyPort;
        _runDeadline = runDeadline ?? RunDeadline;
    }

    public UiSpeedTestResult? Last
    {
        get
        {
            lock (_gate)
            {
                return _last;
            }
        }
    }

    public bool IsRunning
    {
        get
        {
            lock (_gate)
            {
                return _running is not null;
            }
        }
    }

    /// <summary>
    /// Runs latency → download → upload and returns the combined result.
    /// Cancelling the token aborts the run and leaves <see cref="Last"/> alone.
    /// </summary>
    private bool IsUnwinding()
    {
        lock (_gate)
        {
            return _running is { IsCancellationRequested: true };
        }
    }

    public async Task<UiSpeedTestResult> RunAsync(
        Action<UiSpeedTestProgress>? progress = null,
        CancellationToken ct = default)
    {
        // A cancelled test needs a moment to unwind; Run again right after
        // Cancel waits for it instead of failing.
        for (var i = 0; i < 100 && IsUnwinding(); i++)
        {
            await Task.Delay(50, ct);
        }

        CancellationTokenSource cts;
        CancellationTokenSource deadline;
        lock (_gate)
        {
            if (_running is not null)
            {
                throw new InvalidOperationException("A speed test is already running.");
            }

            _cancelledByOwner = false;
            deadline = new CancellationTokenSource(_runDeadline);
            cts = CancellationTokenSource.CreateLinkedTokenSource(ct, deadline.Token);
            _running = cts;
        }

        try
        {
            var result = new UiSpeedTestResult { StartedAt = DateTimeOffset.UtcNow.ToString("O") };

            // Warm-up: DNS and route setup must not pollute the first sample.
            Report(progress, "latency", 0, "warming up");
            _ = await HandshakeAsync(_latencyHost, _latencyPort, cts.Token).ConfigureAwait(false);

            var samples = new List<double>(LatencySamples);
            for (var i = 0; i < LatencySamples; i++)
            {
                cts.Token.ThrowIfCancellationRequested();
                var ms = await HandshakeAsync(_latencyHost, _latencyPort, cts.Token).ConfigureAwait(false);
                if (ms is { } value)
                {
                    samples.Add(value);
                }

                Report(progress, "latency", (i + 1) / (double)LatencySamples,
                    $"{samples.Count}/{i + 1} replies");
                await Task.Delay(LatencySampleGapMs, cts.Token).ConfigureAwait(false);
            }

            cts.Token.ThrowIfCancellationRequested();

            if (samples.Count == 0)
            {
                result.Error = "Couldn't reach Antcloud's servers. Check the connection and try again.";
                result.Verdict = "unreachable";
                cts.Token.ThrowIfCancellationRequested();
                return Store(result, cts.Token);
            }

            result.LatencyMs = Math.Round(Median(samples), 1);
            result.JitterMs = Math.Round(Jitter(samples), 1);
            result.LossPercent = Math.Round((LatencySamples - samples.Count) * 100.0 / LatencySamples, 1);
            result.LatencyMinMs = Math.Round(samples.Min(), 1);
            result.LatencyMaxMs = Math.Round(samples.Max(), 1);
            result.Samples = samples.Select(s => Math.Round(s, 1)).ToArray();

            // Download.
            Report(progress, "download", 0, "starting");
            cts.Token.ThrowIfCancellationRequested();
            try
            {
                var download = await MeasureDownloadAsync(progress, cts.Token).ConfigureAwait(false);
                if (download is null)
                {
                    result.DownloadError = "download could not be measured";
                }
                else
                {
                    result.DownloadMbps = download;
                }
            }
            catch (Exception ex) when (cts.Token.IsCancellationRequested)
            {
                throw new OperationCanceledException("Speed test cancelled.", ex, cts.Token);
            }
            catch (Exception ex)
            {
                // A failed download leg must not discard latency or surface as
                // "Antcloud unreachable" when the latency path just worked.
                result.DownloadError = ex is OperationCanceledException or TaskCanceledException
                    ? "download timed out"
                    : ex.Message;
            }

            cts.Token.ThrowIfCancellationRequested();

            // Upload.
            Report(progress, "upload", 0, "starting");
            try
            {
                result.UploadMbps = await MeasureUploadAsync(progress, cts.Token).ConfigureAwait(false);
                if (result.UploadMbps is null)
                {
                    result.UploadError = "upload timed out";
                }
            }
            catch (Exception ex) when (cts.Token.IsCancellationRequested)
            {
                // The user cancelled the whole run, during this leg too.
                throw new OperationCanceledException("Speed test cancelled.", ex, cts.Token);
            }
            catch (Exception ex)
            {
                // The upload leg is the least important of the three: video is a
                // download number. Losing it must not discard latency and
                // download, and it must not be reported as "Antcloud is down".
                result.UploadError = ex is OperationCanceledException or TaskCanceledException
                    ? "upload timed out"
                    : ex.Message;
            }

            cts.Token.ThrowIfCancellationRequested();

            result.Suggested = Suggest(result);
            result.Verdict = Verdict(result, result.Suggested);
            result.CompletedAt = DateTimeOffset.UtcNow.ToString("O");
            Report(progress, "done", 1, result.Verdict ?? "done");
            cts.Token.ThrowIfCancellationRequested();
            return Store(result, cts.Token);
        }
        catch (OperationCanceledException ex) when (IsDeadlineTimeout(ct, deadline))
        {
            throw new TimeoutException("The speed test took too long. Check the connection and try again.", ex);
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_running, cts))
                {
                    _running = null;
                }
            }

            cts.Dispose();
            deadline.Dispose();
        }
    }

    private bool IsDeadlineTimeout(CancellationToken caller, CancellationTokenSource deadline)
    {
        if (!deadline.IsCancellationRequested || caller.IsCancellationRequested)
        {
            return false;
        }

        lock (_gate)
        {
            return !_cancelledByOwner;
        }
    }

    public void Cancel()
    {
        lock (_gate)
        {
            if (_running is not null)
            {
                _cancelledByOwner = true;
                _running.Cancel();
            }
        }
    }

    private UiSpeedTestResult Store(UiSpeedTestResult result, CancellationToken ct)
    {
        lock (_gate)
        {
            // Cancel() takes the same lock, so checking here closes the window
            // between the final token check and storing the result.
            if (ct.IsCancellationRequested)
            {
                throw new OperationCanceledException("Speed test cancelled.", ct);
            }

            _last = result;
        }

        return result;
    }

    private static void Report(Action<UiSpeedTestProgress>? progress, string stage, double fraction, string detail)
        => progress?.Invoke(new UiSpeedTestProgress
        {
            Stage = stage,
            Fraction = Math.Clamp(fraction, 0, 1),
            Detail = detail
        });

    /// <summary>
    /// Time from opening a TCP connection to it being usable: one round trip.
    /// Null when the host refused or the attempt timed out (counted as loss).
    /// </summary>
    private static async Task<double?> HandshakeAsync(string host, int port, CancellationToken ct)
    {
        var started = Stopwatch.GetTimestamp();
        using var client = new TcpClient();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(SampleTimeout);
        try
        {
            await client.ConnectAsync(host, port, timeout.Token).ConfigureAwait(false);
            return Stopwatch.GetElapsedTime(started).TotalMilliseconds;
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return null;
        }
        catch (SocketException)
        {
            return null;
        }
    }

    private async Task<double?> MeasureDownloadAsync(Action<UiSpeedTestProgress>? progress, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(DownloadWindow);
        using var response = await _http
            .GetAsync(DownloadUrl, HttpCompletionOption.ResponseHeadersRead, timeout.Token)
            .ConfigureAwait(false);
        response.EnsureSuccessStatusCode();

        await using var stream = await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
        var buffer = new byte[81920];
        var started = Stopwatch.GetTimestamp();
        long total = 0;
        var warmupEnd = TimeSpan.FromMilliseconds(500);
        long afterWarmup = 0;
        double? warmupAt = null;

        try
        {
            while (true)
            {
                var read = await stream.ReadAsync(buffer, timeout.Token).ConfigureAwait(false);
                if (read <= 0)
                {
                    break;
                }

                total += read;
                var elapsed = Stopwatch.GetElapsedTime(started);
                if (elapsed >= warmupEnd)
                {
                    warmupAt ??= elapsed.TotalSeconds;
                    afterWarmup += read;
                    var span = elapsed.TotalSeconds - warmupAt.Value;
                    if (span > 0.2)
                    {
                        var mbps = afterWarmup * 8 / span / 1_000_000;
                        Report(progress, "download", Math.Min(1, elapsed.TotalSeconds / DownloadWindow.TotalSeconds),
                            $"{total / 1_000_000.0:0.0} MB · {mbps:0.0} Mbps");
                    }
                }
            }
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            // The window closed — what arrived is the measurement.
        }

        if (total <= 0)
        {
            return null;
        }

        // The transfer can finish inside the warm-up window on a very fast
        // line. In that case the whole run is the measurement: discarding it
        // would report no download at all for the fastest connections. The same
        // goes for one that ends right after it: the last bytes divided by next
        // to no time gave thousands of Mbps.
        var whole = Stopwatch.GetElapsedTime(started).TotalSeconds;
        var seconds = whole - (warmupAt ?? whole);
        if (seconds <= 0.2)
        {
            return whole <= 0 ? null : Math.Round(total * 8 / whole / 1_000_000, 1);
        }

        return Math.Round(afterWarmup * 8 / seconds / 1_000_000, 1);
    }

    /// <summary>
    /// Streams bytes up for a fixed window and reports what got through.
    ///
    /// Two things matter here. First, the body is generated as it is sent, so a
    /// slow uplink is never asked to ship a fixed payload it cannot finish —
    /// the window closes and whatever went up is the measurement. Second, the
    /// window closing is a normal end, not an error: the cancellation is caught
    /// and the bytes already counted are used. Treating it as a failure is what
    /// made a perfectly healthy 10 Mbps uplink read as "UNREACHABLE".
    /// </summary>
    private async Task<double?> MeasureUploadAsync(Action<UiSpeedTestProgress>? progress, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(UploadWindow);

        var payload = new UploadStream(UploadMaxBytes);
        var started = Stopwatch.GetTimestamp();
        var lastReported = TimeSpan.FromSeconds(-1);

        payload.Progress = () =>
        {
            var elapsed = Stopwatch.GetElapsedTime(started);
            if (elapsed - lastReported < TimeSpan.FromMilliseconds(200))
            {
                return;
            }

            lastReported = elapsed;
            var sent = payload.BytesSent;
            var streamingSeconds = payload.ElapsedStreamingSeconds;
            var mbps = streamingSeconds > 0.05 ? sent * 8 / streamingSeconds / 1_000_000 : 0;
            Report(progress, "upload",
                Math.Min(1, elapsed.TotalSeconds / UploadWindow.TotalSeconds),
                $"{sent / 1_000_000.0:0.0} MB · {mbps:0.0} Mbps");
        };

        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, UploadUrl)
            {
                Content = new StreamContent(payload)
            };
            request.Content.Headers.ContentType =
                new System.Net.Http.Headers.MediaTypeHeaderValue("application/octet-stream");

            using var response = await _http
                .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token)
                .ConfigureAwait(false);
            response.EnsureSuccessStatusCode();
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            // Window closed — measure what made it out.
        }
        catch (HttpRequestException) when (!ct.IsCancellationRequested && payload.BytesSent > 0)
        {
            // Some servers drop the connection when the body is truncated;
            // the bytes already on the wire are still a valid measurement.
        }

        var total = payload.BytesSent;
        var streamingSeconds = payload.ElapsedStreamingSeconds;

        if (total <= 0 || streamingSeconds <= 0)
        {
            return null;
        }

        var mbps = total * 8 / streamingSeconds / 1_000_000;
        Report(progress, "upload", 1, $"{mbps:0.0} Mbps");
        return Math.Round(mbps, 1);
    }

    /// <summary>
    /// A generated upload body. Counts the bytes the HTTP stack actually pulled
    /// and the wall-clock span they were pulled over, so throughput excludes
    /// connection setup.
    /// </summary>
    private sealed class UploadStream : Stream
    {
        private readonly int _length;
        private long _position;
        private long _firstByteTicks;
        private long _lastByteTicks;

        /// <summary>Called as bytes are pulled for the wire, after each read.</summary>
        public Action? Progress { get; set; }

        public UploadStream(int length) => _length = length;

        public long BytesSent => Interlocked.Read(ref _position);

        /// <summary>Seconds since the first byte left, which excludes TLS setup.</summary>
        public double ElapsedStreamingSeconds =>
            _firstByteTicks == 0
                ? 0
                : (Stopwatch.GetTimestamp() - _firstByteTicks) / (double)Stopwatch.Frequency;

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => _length;

        public override long Position
        {
            get => Interlocked.Read(ref _position);
            set => throw new NotSupportedException();
        }

        public override int Read(byte[] buffer, int offset, int count)
            => Read(buffer.AsSpan(offset, count));

        public override int Read(Span<byte> buffer)
        {
            var remaining = _length - Interlocked.Read(ref _position);
            if (remaining <= 0)
            {
                return 0;
            }

            var n = (int)Math.Min(buffer.Length, remaining);
            buffer[..n].Clear();

            var now = Stopwatch.GetTimestamp();
            if (Interlocked.CompareExchange(ref _firstByteTicks, now, 0) == 0)
            {
                // first read: the clock starts here, after TLS setup
            }

            Interlocked.Add(ref _position, n);
            Interlocked.Exchange(ref _lastByteTicks, now);
            Progress?.Invoke();
            return n;
        }

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            return ValueTask.FromResult(Read(buffer.Span));
        }

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            return Task.FromResult(Read(buffer.AsSpan(offset, count)));
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private static double Median(List<double> values)
    {
        var sorted = values.OrderBy(v => v).ToList();
        var mid = sorted.Count / 2;
        return sorted.Count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid];
    }

    private static double Jitter(List<double> values)
    {
        if (values.Count < 2)
        {
            return 0;
        }

        var sum = 0.0;
        for (var i = 1; i < values.Count; i++)
        {
            sum += Math.Abs(values[i] - values[i - 1]);
        }

        return sum / (values.Count - 1);
    }

    /// <summary>
    /// What the line can actually stream at.
    ///
    /// The video bitrate is a <b>download</b> number. Upload carries input,
    /// audio and clipboard — a couple of Mbps at most — so it must never clamp
    /// the video ceiling. The earlier version did exactly that and turned a
    /// 355 Mbps / 11 Mbps line into "720p60 at 5 Mbps", because 11 × 0.8 =
    /// 8.8 Mbps was mistaken for the limit. Upload is a floor, not a ceiling:
    /// below ~2 Mbps input starts to lag, so the verdict says so, but the video
    /// suggestion stands.
    ///
    /// Latency and jitter reduce the frame rate before the resolution: a steady
    /// 56 ms link streams 1080p fine, it just cannot feed 120 fps frames
    /// through a 40 ms budget.
    /// </summary>
    public static UiSpeedTestSuggestion Suggest(UiSpeedTestResult r)
    {
        var down = r.DownloadMbps ?? 0;
        var up = r.UploadMbps ?? 0;
        var jitter = r.JitterMs ?? 0;
        var latency = r.LatencyMs ?? 0;
        var loss = r.LossPercent ?? 0;

        // Leave 40% of the measured download unused: a burst measurement is
        // not a sustained one, and the VM shares this line with the rest of the
        // PC. This is the only limit on the video bitrate.
        var ceilingKbps = (int)(down * 0.6 * 1000);

        // Antcloud's own selector tops out at 50 Mbps, so anything above it is
        // unusable regardless of how fast the line is.
        var steps = new[] { 5_000, 10_000, 20_000, 30_000, 40_000, 50_000 };
        var bitrate = steps.LastOrDefault(s => s <= ceilingKbps);
        if (bitrate == 0)
        {
            bitrate = 5_000;
        }

        // 5 Mbps is the lowest step the selector offers, not a promise the
        // line can hold it. When the fallback sits above the safe ceiling the
        // verdict must say so instead of presenting it as a comfortable pick.
        var exceedsLine = bitrate > ceilingKbps;

        // A 1080p120 stream needs roughly 25–40 Mbps to look clean. If the line
        // cannot hold that, drop the frame rate first (it costs far less
        // quality than dropping resolution), then the resolution.
        var canHoldHighFps = bitrate >= 25_000 && jitter <= 20 && latency <= 80 && loss <= 1;
        var canHold1080 = bitrate >= 10_000;

        // Upload below 2 Mbps makes input feel heavy even though video is fine.
        var thinUpload = up > 0 && up < 2;

        return new UiSpeedTestSuggestion
        {
            BitrateKbps = bitrate,
            Resolution = canHold1080 ? "1080" : "720",
            Fps = canHoldHighFps ? 120 : 60,
            ThinUpload = thinUpload,
            ExceedsLine = exceedsLine,
            DownloadHeadroomKbps = Math.Max(0, (int)(down * 1000) - bitrate),
        };
    }

    public static string Verdict(UiSpeedTestResult r, UiSpeedTestSuggestion s)
    {
        // Download is the video number. A failed download leaves latency
        // standing, but there is no safe bitrate to recommend.
        if (r.DownloadMbps is null || r.DownloadError is not null)
        {
            return "incomplete";
        }

        if ((r.LossPercent ?? 0) > 2)
        {
            return "unstable";
        }

        if ((r.JitterMs ?? 0) > 40)
        {
            return "jittery";
        }

        if (s.ExceedsLine)
        {
            return "below-minimum";
        }

        if ((r.DownloadMbps ?? 0) < 15)
        {
            return "slow";
        }

        // A failed upload leg is not a broken connection: latency and download
        // both worked. Say the uplink is unknown, and never call the line
        // excellent without measuring upload.
        if (r.UploadMbps is null || r.UploadError is not null)
        {
            return "good";
        }

        if ((r.UploadMbps ?? 0) < 2)
        {
            return "weak-upload";
        }

        return s.BitrateKbps >= 20_000 ? "excellent" : "good";
    }
}

public sealed class UiSpeedTestResult
{
    public string? StartedAt { get; set; }
    public string? CompletedAt { get; set; }
    public double? LatencyMs { get; set; }
    public double? LatencyMinMs { get; set; }
    public double? LatencyMaxMs { get; set; }
    public double? JitterMs { get; set; }
    public double? LossPercent { get; set; }
    public double? DownloadMbps { get; set; }
    public double? UploadMbps { get; set; }
    /// <summary>Round-trip samples in milliseconds, in measurement order.</summary>
    public double[]? Samples { get; set; }
    public UiSpeedTestSuggestion? Suggested { get; set; }
    /// <summary>excellent | good | unstable | jittery | slow | weak-upload | unreachable | incomplete | below-minimum</summary>
    public string? Verdict { get; set; }
    /// <summary>Why the upload leg failed, when it did. Latency and download still stand.</summary>
    public string? UploadError { get; set; }
    /// <summary>Why the download leg failed; latency still stands.</summary>
    public string? DownloadError { get; set; }
    public string? Error { get; set; }
}

public sealed class UiSpeedTestSuggestion
{
    public int BitrateKbps { get; set; }
    public string Resolution { get; set; } = "1080";
    public int Fps { get; set; } = 60;
    /// <summary>Upload is under ~2 Mbps: input will feel heavy. Video is unaffected.</summary>
    public bool ThinUpload { get; set; }
    /// <summary>The suggested bitrate is above the safe ceiling for this line.</summary>
    public bool ExceedsLine { get; set; }
    /// <summary>Measured download minus the suggested bitrate, in kbps.</summary>
    public int DownloadHeadroomKbps { get; set; }
}

public sealed class UiSpeedTestProgress
{
    public string Stage { get; set; } = "idle";
    public double Fraction { get; set; }
    public string? Detail { get; set; }
}
