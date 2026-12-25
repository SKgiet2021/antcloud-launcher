using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class StreamStatusParserTests
{
    [Fact]
    public void Parses_first_video_packet()
    {
        var ok = StreamStatusParser.TryParse("00:00:12 - SDL Info (0): Received first video packet after 900 ms", out var status);

        Assert.True(ok);
        Assert.True(status.FirstVideoPacket);
        Assert.Contains("first video packet", status.RawLine);
    }

    [Fact]
    public void Parses_live_loss_jitter_and_decode_time()
    {
        Assert.True(StreamStatusParser.TryParse("Frames dropped by your network connection: 22.19%", out var loss));
        Assert.Equal(22.19, loss.NetworkDropPercent);

        Assert.True(StreamStatusParser.TryParse("Frames dropped due to network jitter: 0.01%", out var jitter));
        Assert.Equal(0.01, jitter.JitterDropPercent);

        Assert.True(StreamStatusParser.TryParse("Average decoding time: 0.28 ms", out var decode));
        Assert.Equal(0.28, decode.DecodeTimeMs);
    }

    [Fact]
    public void Parses_frame_rates()
    {
        Assert.True(StreamStatusParser.TryParse("Incoming frame rate from network: 34.60 FPS", out var incoming));
        Assert.Equal(34.60, incoming.IncomingFps);

        Assert.True(StreamStatusParser.TryParse("Decoding frame rate: 34.60 FPS", out var decoding));
        Assert.Equal(34.60, decoding.DecodingFps);
    }

    [Fact]
    public void Parses_latency_and_variance()
    {
        Assert.True(StreamStatusParser.TryParse("Average network latency: 357 ms (variance: 93 ms)", out var status));
        Assert.Equal(357, status.LatencyMs);
        Assert.Equal(93, status.LatencyVarianceMs);
    }

    [Fact]
    public void Parses_bitrate_audio_and_video_stream()
    {
        Assert.True(StreamStatusParser.TryParse("Video bitrate: 10000 kbps", out var bitrate));
        Assert.Equal(10000, bitrate.BitrateKbps);

        Assert.True(StreamStatusParser.TryParse("Audio channel count: 2", out var audio));
        Assert.Equal(2, audio.AudioChannels);

        Assert.True(StreamStatusParser.TryParse("Video stream is 1920x1080x60 (format 0x1)", out var video));
        Assert.Equal(1920, video.VideoWidth);
        Assert.Equal(1080, video.VideoHeight);
        Assert.Equal(60, video.VideoFps);
    }

    [Fact]
    public void Parses_connection_status()
    {
        Assert.True(StreamStatusParser.TryParse("Connection status update: 1", out var status));
        Assert.Equal(1, status.ConnectionStatus);
    }

    [Fact]
    public void Rejects_unrelated_lines()
    {
        Assert.False(StreamStatusParser.TryParse("Qt Info: Executing request", out _));
    }

    [Fact]
    public void Merge_keeps_previous_values_when_update_is_null()
    {
        var current = new StreamStatus { IncomingFps = 60, BitrateKbps = 10000, LatencyMs = 10 };
        var merged = StreamStatusParser.Merge(current, new StreamStatus { LatencyMs = 20 });

        Assert.Equal(60, merged.IncomingFps);
        Assert.Equal(10000, merged.BitrateKbps);
        Assert.Equal(20, merged.LatencyMs);
    }
}
