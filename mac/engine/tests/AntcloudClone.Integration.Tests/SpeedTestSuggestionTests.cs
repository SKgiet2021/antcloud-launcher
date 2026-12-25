using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Integration.Tests;

/// <summary>
/// The video bitrate is a DOWNLOAD number. An earlier version multiplied the
/// upload speed by 0.8 and used that as the ceiling, which turned a real
/// 355 Mbps / 11 Mbps line into "720p60 · 5 Mbps" — the upload number was
/// treated as if it limited video. These tests pin the real line's numbers so
/// that mistake cannot come back.
/// </summary>
public class SpeedTestSuggestionTests
{
    private static UiSpeedTestResult Line(
        double down,
        double up,
        double latency = 56,
        double jitter = 10,
        double loss = 0) => new()
    {
        DownloadMbps = down,
        UploadMbps = up,
        LatencyMs = latency,
        JitterMs = jitter,
        LossPercent = loss
    };

    [Fact]
    public void The_reported_line_suggests_1080p_not_720p()
    {
        // 355 down / 11 up / 56 ms / 9.7 ms jitter / 0% loss — the measured line.
        var s = SpeedTestService.Suggest(Line(355, 11, 56, 9.7));

        // 60% of 355 Mbps = 213 Mbps, which snaps to the vendor's 50 Mbps cap.
        Assert.Equal(50_000, s.BitrateKbps);
        Assert.Equal("1080", s.Resolution);
        Assert.Equal(120, s.Fps);
        Assert.False(s.ThinUpload);
    }

    [Fact]
    public void Upload_never_clamps_the_video_bitrate()
    {
        // A thin uplink with a fat downlink: video must still be full quality.
        var s = SpeedTestService.Suggest(Line(300, 3, 50, 8));

        Assert.Equal(50_000, s.BitrateKbps);
        Assert.Equal("1080", s.Resolution);
        // 3 Mbps is above the 2 Mbps input floor, so no warning.
        Assert.False(s.ThinUpload);
    }

    [Fact]
    public void Upload_under_two_mbps_flags_input_but_keeps_video()
    {
        var s = SpeedTestService.Suggest(Line(300, 1.2, 50, 8));

        Assert.Equal(50_000, s.BitrateKbps);
        Assert.Equal("1080", s.Resolution);
        Assert.True(s.ThinUpload);
    }

    [Fact]
    public void A_thin_download_drops_resolution()
    {
        // 12 Mbps down → 60% = 7.2 Mbps → snaps to 5 Mbps, below the 10 Mbps
        // needed for 1080p.
        var s = SpeedTestService.Suggest(Line(12, 10));

        Assert.Equal(5_000, s.BitrateKbps);
        Assert.Equal("720", s.Resolution);
        Assert.Equal(60, s.Fps);
    }

    [Fact]
    public void High_jitter_drops_frame_rate_before_resolution()
    {
        // Fast line, but 30 ms jitter: keep 1080p, drop to 60 fps.
        var s = SpeedTestService.Suggest(Line(200, 10, 56, 30));

        Assert.Equal(50_000, s.BitrateKbps);
        Assert.Equal("1080", s.Resolution);
        Assert.Equal(60, s.Fps);
    }

    [Fact]
    public void Packet_loss_drops_frame_rate_before_resolution()
    {
        var s = SpeedTestService.Suggest(Line(200, 10, 56, 5, loss: 2));

        Assert.Equal("1080", s.Resolution);
        Assert.Equal(60, s.Fps);
    }

    [Fact]
    public void The_bitrate_never_exceeds_the_vendors_top_step()
    {
        var s = SpeedTestService.Suggest(Line(1000, 100));

        Assert.Equal(50_000, s.BitrateKbps);
    }

    [Fact]
    public void Headroom_is_the_unused_download()
    {
        var s = SpeedTestService.Suggest(Line(355, 11));

        // 355 Mbps measured, 50 Mbps suggested → ~305 Mbps spare.
        Assert.Equal(305_000, s.DownloadHeadroomKbps);
    }

    [Fact]
    public void An_unmeasured_line_still_returns_a_usable_step()
    {
        var s = SpeedTestService.Suggest(new UiSpeedTestResult());

        Assert.Equal(5_000, s.BitrateKbps);
        Assert.Equal("720", s.Resolution);
    }

    [Fact]
    public void The_five_mbps_fallback_is_flagged_when_it_exceeds_the_line()
    {
        // 3 Mbps down leaves a 1.8 Mbps ceiling; the 5 Mbps fallback is over it.
        var r = Line(3, 10);
        var s = SpeedTestService.Suggest(r);

        Assert.Equal(5_000, s.BitrateKbps);
        Assert.True(s.ExceedsLine);
        Assert.Equal("below-minimum", SpeedTestService.Verdict(r, s));
    }

    [Fact]
    public void A_line_that_holds_the_fallback_is_not_flagged()
    {
        // 12 Mbps down leaves 7.2 Mbps of headroom, enough for the 5 Mbps step.
        var r = Line(12, 10);
        var s = SpeedTestService.Suggest(r);

        Assert.Equal(5_000, s.BitrateKbps);
        Assert.False(s.ExceedsLine);
        Assert.Equal("slow", SpeedTestService.Verdict(r, s));
    }

    [Fact]
    public void A_missing_upload_caps_the_verdict_at_good()
    {
        var r = Line(355, 0);
        r.UploadMbps = null;
        var s = SpeedTestService.Suggest(r);

        Assert.Equal(50_000, s.BitrateKbps);
        Assert.Equal("good", SpeedTestService.Verdict(r, s));
    }

    [Fact]
    public void A_failed_download_verdict_is_incomplete()
    {
        var r = new UiSpeedTestResult { DownloadError = "connection reset", LatencyMs = 56 };
        var s = SpeedTestService.Suggest(r);

        Assert.Equal("incomplete", SpeedTestService.Verdict(r, s));
    }
}

/// <summary>
/// The upload leg used to be a fixed 8 MB POST with an 8 s deadline. On a
/// ~10 Mbps uplink that is 6.7 s of transfer plus TLS setup, so it cancelled
/// itself and the whole run reported UNREACHABLE — even though latency and
/// download had both just succeeded. Two things must hold: a missing upload
/// cannot discard the rest, and it cannot be called an outage.
/// </summary>
public class SpeedTestUploadLegTests
{
    /// <summary>Drives the real service against a server that refuses uploads.</summary>
    private sealed class RefusingHandler : HttpMessageHandler
    {
        public bool SawUpload { get; private set; }

        protected override async Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
        {
            if (request.RequestUri!.AbsolutePath.Contains("__up"))
            {
                SawUpload = true;
                // Drain what the client streams, then refuse — a truncated body
                // is what a strict endpoint does when the window closes.
                if (request.Content is not null)
                {
                    await request.Content.CopyToAsync(Stream.Null, cancellationToken);
                }

                throw new HttpRequestException("connection reset by peer");
            }

            // A download big enough to survive the 500 ms warm-up window.
            return new HttpResponseMessage(System.Net.HttpStatusCode.OK)
            {
                Content = new ByteArrayContent(new byte[4_000_000])
            };
        }
    }

    private static SpeedTestService Build(HttpMessageHandler handler, int latencyPort)
        => new(new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan }, "127.0.0.1", latencyPort);

    [Fact]
    public async Task A_failed_upload_does_not_mark_the_line_unreachable()
    {
        using var latency = new LocalLatencyServer();
        var handler = new RefusingHandler();
        var service = Build(handler, latency.Port);

        var result = await service.RunAsync();

        Assert.Equal(0, result.LossPercent);       // latency succeeded
        Assert.NotNull(result.DownloadMbps);       // download succeeded
        Assert.NotEqual("unreachable", result.Verdict);
        Assert.NotNull(result.Suggested);
    }

    [Fact]
    public async Task A_failed_upload_keeps_the_video_suggestion()
    {
        using var latency = new LocalLatencyServer();
        var result = await Build(new RefusingHandler(), latency.Port).RunAsync();

        // With upload unknown, video is still decided by download alone.
        Assert.NotNull(result.Suggested);
        Assert.Equal(50_000 >= result.Suggested!.BitrateKbps ? 50_000 : result.Suggested.BitrateKbps,
            result.Suggested.BitrateKbps);
        Assert.True(result.Suggested.BitrateKbps >= 5_000);
    }
}
