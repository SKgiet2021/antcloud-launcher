using System.Net;
using System.Net.Sockets;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Integration.Tests;

/// <summary>
/// Loopback stand-in for Antcloud's latency endpoint: accepts a connection and
/// closes it immediately, so the handshake succeeds without touching the real
/// socket host.
/// </summary>
internal sealed class LocalLatencyServer : IDisposable
{
    private readonly TcpListener _listener;
    private readonly CancellationTokenSource _cts = new();

    public LocalLatencyServer()
    {
        _listener = new TcpListener(IPAddress.Loopback, 0);
        _listener.Start();
        Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
        _ = AcceptLoopAsync();
    }

    public int Port { get; }

    private async Task AcceptLoopAsync()
    {
        while (!_cts.IsCancellationRequested)
        {
            try
            {
                using var client = await _listener.AcceptTcpClientAsync(_cts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (ObjectDisposedException)
            {
                break;
            }
            catch (SocketException)
            {
                break;
            }
        }
    }

    public void Dispose()
    {
        _cts.Cancel();
        _listener.Stop();
        _cts.Dispose();
    }
}

public class SpeedTestServiceTests
{
    private sealed class ScriptedHandler : HttpMessageHandler
    {
        private readonly Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> _respond;

        public ScriptedHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> respond)
            => _respond = respond;

        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
            => _respond(request, cancellationToken);
    }

    private static SpeedTestService Build(
        HttpMessageHandler handler,
        int latencyPort,
        TimeSpan? runDeadline = null)
        => new(new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan }, "127.0.0.1", latencyPort, runDeadline);

    private static HttpResponseMessage FastDownload()
        => new(HttpStatusCode.OK) { Content = new ByteArrayContent(new byte[4_000_000]) };

    [Fact]
    public async Task Download_failure_keeps_latency_and_reports_incomplete()
    {
        using var latency = new LocalLatencyServer();
        var handler = new ScriptedHandler((request, ct) =>
        {
            if (request.RequestUri!.AbsolutePath.Contains("__down"))
            {
                throw new HttpRequestException("download blocked");
            }

            return Task.FromResult(FastDownload());
        });

        var result = await Build(handler, latency.Port).RunAsync();

        Assert.NotNull(result.LatencyMs);
        Assert.Null(result.DownloadMbps);
        Assert.False(string.IsNullOrWhiteSpace(result.DownloadError));
        Assert.Equal("incomplete", result.Verdict);
        Assert.NotEqual("unreachable", result.Verdict);
        Assert.NotNull(result.Suggested);
    }

    // At 400 Mbps the download lasts about as long as the warm-up that does not count.
    [Fact]
    public async Task A_download_that_ends_right_after_the_warm_up_counts_as_a_whole()
    {
        using var latency = new LocalLatencyServer();
        var handler = new ScriptedHandler((request, _) => Task.FromResult(
            request.RequestUri!.AbsolutePath.Contains("__down")
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new StreamContent(new LateEnd()) }
                : FastDownload()));

        var result = await Build(handler, latency.Port).RunAsync();

        Assert.InRange(result.DownloadMbps!.Value, 1, 400);
    }

    /// <summary>25 MB at once, except for the last bytes: they come 510 ms after the start.</summary>
    private sealed class LateEnd : MemoryStream
    {
        private readonly System.Diagnostics.Stopwatch _clock = new();

        public LateEnd() : base(new byte[25_000_000])
        {
        }

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
        {
            _clock.Start();
            if (Position < Length && Length - Position <= buffer.Length)
            {
                while (_clock.ElapsedMilliseconds < 510)
                {
                    await Task.Delay(5, ct);
                }
            }

            return Read(buffer.Span);
        }
    }

    [Fact]
    public async Task Upload_leg_reports_progress_while_it_runs()
    {
        using var latency = new LocalLatencyServer();
        var handler = new ScriptedHandler(async (request, ct) =>
        {
            if (request.RequestUri!.AbsolutePath.Contains("__up"))
            {
                await using var stream = await request.Content!.ReadAsStreamAsync(ct);
                var buffer = new byte[256 * 1024];
                for (var i = 0; i < 4; i++)
                {
                    var read = await stream.ReadAsync(buffer.AsMemory(), ct);
                    if (read <= 0)
                    {
                        break;
                    }

                    await Task.Delay(250, ct);
                }

                return new HttpResponseMessage(HttpStatusCode.OK);
            }

            return FastDownload();
        });

        var progress = new List<UiSpeedTestProgress>();
        await Build(handler, latency.Port).RunAsync(p =>
        {
            lock (progress)
            {
                progress.Add(p);
            }
        });

        UiSpeedTestProgress[] snapshot;
        lock (progress)
        {
            snapshot = progress.ToArray();
        }

        var intermediate = snapshot
            .Where(p => p.Stage == "upload" && p.Fraction > 0 && p.Fraction < 1)
            .ToArray();
        Assert.NotEmpty(intermediate);
        Assert.Contains(intermediate, p => p.Detail?.Contains("Mbps") == true);
    }

    [Fact]
    public async Task Run_again_right_after_cancel_waits_for_the_old_run()
    {
        using var latency = new LocalLatencyServer();
        var service = Build(new ScriptedHandler((_, _) => Task.FromResult(FastDownload())), latency.Port);
        var first = service.RunAsync();
        await Task.Delay(60);
        service.Cancel();

        var second = service.RunAsync();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => first);
        Assert.NotNull(await second);
    }

    [Fact]
    public async Task Cancel_during_latency_cancels_the_run_and_does_not_store_it()
    {
        using var latency = new LocalLatencyServer();
        var service = Build(new ScriptedHandler((_, _) => Task.FromResult(FastDownload())), latency.Port);

        var run = service.RunAsync();
        await Task.Delay(60);
        service.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => run);
        Assert.Null(service.Last);
        Assert.False(service.IsRunning);
    }

    [Fact]
    public async Task Cancel_during_download_cancels_the_run_and_does_not_store_it()
    {
        using var latency = new LocalLatencyServer();
        var started = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var handler = new ScriptedHandler(async (request, ct) =>
        {
            if (request.RequestUri!.AbsolutePath.Contains("__down"))
            {
                started.TrySetResult(true);
                await Task.Delay(Timeout.InfiniteTimeSpan, ct);
            }

            return FastDownload();
        });
        var service = Build(handler, latency.Port);

        var run = service.RunAsync();
        await started.Task.WaitAsync(TimeSpan.FromSeconds(15));
        service.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => run);
        Assert.Null(service.Last);
        Assert.False(service.IsRunning);
    }

    [Fact]
    public async Task Cancel_during_upload_cancels_the_run_and_does_not_store_it()
    {
        using var latency = new LocalLatencyServer();
        var started = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var handler = new ScriptedHandler(async (request, ct) =>
        {
            if (request.RequestUri!.AbsolutePath.Contains("__up"))
            {
                started.TrySetResult(true);
                await using var stream = await request.Content!.ReadAsStreamAsync(ct);
                var buffer = new byte[64 * 1024];
                while (true)
                {
                    var read = await stream.ReadAsync(buffer.AsMemory(), ct);
                    if (read <= 0)
                    {
                        break;
                    }

                    await Task.Delay(20, ct);
                }

                return new HttpResponseMessage(HttpStatusCode.OK);
            }

            return FastDownload();
        });
        var service = Build(handler, latency.Port);

        var run = service.RunAsync();
        await started.Task.WaitAsync(TimeSpan.FromSeconds(15));
        service.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => run);
        Assert.Null(service.Last);
        Assert.False(service.IsRunning);
    }

    [Fact]
    public async Task Cancel_at_the_done_boundary_does_not_store_the_result()
    {
        using var latency = new LocalLatencyServer();
        var service = Build(
            new ScriptedHandler((_, _) => Task.FromResult(FastDownload())),
            latency.Port);

        var run = service.RunAsync(p =>
        {
            // The last progress event fires after all legs and just before the
            // result is stored. Cancelling here must still discard the run.
            if (p.Stage == "done")
            {
                service.Cancel();
            }
        });

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => run);
        Assert.Null(service.Last);
        Assert.False(service.IsRunning);
    }

    [Fact]
    public async Task The_hard_run_deadline_stops_a_run_that_is_still_going()
    {
        using var latency = new LocalLatencyServer();
        var service = Build(
            new ScriptedHandler((_, _) => Task.FromResult(FastDownload())),
            latency.Port,
            TimeSpan.FromMilliseconds(250));

        var clock = System.Diagnostics.Stopwatch.StartNew();
        var error = await Assert.ThrowsAsync<TimeoutException>(() => service.RunAsync());
        clock.Stop();

        Assert.DoesNotContain("cancel", error.Message, StringComparison.OrdinalIgnoreCase);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(5), $"run took {clock.Elapsed}");
        Assert.Null(service.Last);
        Assert.False(service.IsRunning);
    }

    [Fact]
    public async Task A_cancelled_caller_is_still_a_cancellation()
    {
        using var latency = new LocalLatencyServer();
        var service = Build(
            new ScriptedHandler((_, _) => Task.FromResult(FastDownload())),
            latency.Port);
        using var cts = new CancellationTokenSource();
        cts.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => service.RunAsync(ct: cts.Token));
    }
}
