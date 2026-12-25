using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Tests;

public class StreamPresetsTests
{
    [Fact]
    public void Low_latency_preset()
    {
        var s = StreamPresets.Create(StreamPreset.LowLatency);
        Assert.Equal(ResolutionTier.P1080, s.Resolution);
        Assert.Equal(120, s.Fps);
        Assert.Equal(30000, s.BitrateKbps);
        Assert.Equal(VideoCodec.Hevc, s.Codec);
        Assert.Equal(VideoDecoder.Hardware, s.Decoder);
        Assert.False(s.VSync);
        Assert.True(s.FramePacing);
    }

    [Fact]
    public void Balanced_preset()
    {
        var s = StreamPresets.Create(StreamPreset.Balanced);
        Assert.Equal(ResolutionTier.P1080, s.Resolution);
        Assert.Equal(20000, s.BitrateKbps);
        Assert.False(s.VSync);
        Assert.True(s.FramePacing);
    }

    [Fact]
    public void Quality_preset()
    {
        var s = StreamPresets.Create(StreamPreset.Quality);
        Assert.Equal(ResolutionTier.P1440, s.Resolution);
        Assert.Equal(40000, s.BitrateKbps);
        Assert.Equal(VideoCodec.Hevc, s.Codec);
    }

    [Fact]
    public void Four_k_hdr_preset()
    {
        var s = StreamPresets.Create(StreamPreset.FourKHdr);
        Assert.Equal(ResolutionTier.P2160, s.Resolution);
        Assert.Equal(80000, s.BitrateKbps);
        Assert.Equal(VideoCodec.Hevc, s.Codec);
        Assert.True(s.Hdr);
    }

    [Fact]
    public void Competitive_preset()
    {
        var s = StreamPresets.Create(StreamPreset.Competitive);
        Assert.Equal(ResolutionTier.P720, s.Resolution);
        Assert.Equal(240, s.Fps);
        Assert.Equal(50000, s.BitrateKbps);
        Assert.Equal(VideoCodec.H264, s.Codec);
        Assert.False(s.VSync);
        Assert.False(s.FramePacing);
    }

    [Fact]
    public void Custom_preset_is_default()
    {
        Assert.Equal(StreamSettings.Default, StreamPresets.Create(StreamPreset.Custom));
    }
}
