namespace AntcloudClone.Core.Models;

public enum StreamPreset
{
    Custom,
    LowLatency,
    Balanced,
    Quality,
    FourKHdr,
    Competitive
}

public static class StreamPresets
{
    public static StreamSettings Create(StreamPreset preset) => preset switch
    {
        StreamPreset.LowLatency => StreamSettings.Default with
        {
            Resolution = ResolutionTier.P1080,
            Fps = 120,
            BitrateKbps = 30000,
            Codec = VideoCodec.Hevc,
            Decoder = VideoDecoder.Hardware,
            VSync = false,
            FramePacing = true
        },
        StreamPreset.Balanced => StreamSettings.Default with
        {
            Resolution = ResolutionTier.P1080,
            Fps = 60,
            BitrateKbps = 20000,
            Codec = VideoCodec.Auto,
            Decoder = VideoDecoder.Auto,
            VSync = false,
            FramePacing = true
        },
        StreamPreset.Quality => StreamSettings.Default with
        {
            Resolution = ResolutionTier.P1440,
            Fps = 60,
            BitrateKbps = 40000,
            Codec = VideoCodec.Hevc,
            Decoder = VideoDecoder.Auto,
            VSync = true,
            FramePacing = true
        },
        StreamPreset.FourKHdr => StreamSettings.Default with
        {
            Resolution = ResolutionTier.P2160,
            Fps = 60,
            BitrateKbps = 80000,
            Codec = VideoCodec.Hevc,
            Decoder = VideoDecoder.Hardware,
            Hdr = true,
            VSync = true,
            FramePacing = true
        },
        StreamPreset.Competitive => StreamSettings.Default with
        {
            Resolution = ResolutionTier.P720,
            Fps = 240,
            BitrateKbps = 50000,
            Codec = VideoCodec.H264,
            Decoder = VideoDecoder.Hardware,
            VSync = false,
            FramePacing = false
        },
        _ => StreamSettings.Default
    };
}
