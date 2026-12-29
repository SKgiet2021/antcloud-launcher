namespace AntcloudClone.Core.Models;

public enum ResolutionTier
{
    P360,
    P720,
    P1080,
    P1440,
    P2160,
    Custom
}

public enum AspectRatio
{
    R16x9,
    R16x10,
    R21x9
}

public enum VideoCodec
{
    Auto,
    H264,
    Hevc,
    Av1
}

public enum VideoDecoder
{
    Auto,
    Software,
    Hardware
}

public enum AudioConfiguration
{
    Stereo,
    Surround51,
    Surround71
}

public enum DisplayMode
{
    Fullscreen,
    Borderless,
    Windowed
}

public enum CaptureSysKeysMode
{
    Never,
    Fullscreen,
    Always
}

public sealed record StreamSettings
{
    public ResolutionTier Resolution { get; init; } = ResolutionTier.P1080;
    public AspectRatio Aspect { get; init; } = AspectRatio.R16x9;
    public int CustomWidth { get; init; } = 1920;
    public int CustomHeight { get; init; } = 1080;
    public int Fps { get; init; } = 60;
    public int BitrateKbps { get; init; } = 10000;
    public bool UnlockBitrate { get; init; }
    public VideoCodec Codec { get; init; } = VideoCodec.Auto;
    public VideoDecoder Decoder { get; init; } = VideoDecoder.Auto;
    public bool Hdr { get; init; }
    public bool Yuv444 { get; init; }
    public AudioConfiguration Audio { get; init; } = AudioConfiguration.Stereo;
    public DisplayMode DisplayMode { get; init; } = DisplayMode.Fullscreen;
    public bool VSync { get; init; } = true;
    public bool FramePacing { get; init; }
    public int PacketSize { get; init; }
    public int MinimumLatencyMs { get; init; }
    public CaptureSysKeysMode CaptureSystemKeys { get; init; } = CaptureSysKeysMode.Never;
    public bool KeepAwake { get; init; } = true;
    public bool QuitAfter { get; init; }
    public bool MuteOnFocusLoss { get; init; }
    public bool BackgroundGamepad { get; init; }
    public bool MultiController { get; init; } = true;
    public bool AbsoluteMouse { get; init; }
    public bool MouseButtonsSwap { get; init; }
    public bool TouchscreenTrackpad { get; init; }
    public bool GameOptimizations { get; init; } = true;
    public bool AudioOnHost { get; init; }
    public bool ReverseScrollDirection { get; init; }
    public bool SwapGamepadButtons { get; init; }
    /// <summary>On a Mac, the left Command key works as Ctrl for shortcuts.</summary>
    public bool CommandShortcuts { get; init; } = true;
    public bool NightMode { get; init; }
    public bool ShowPerformanceOverlay { get; init; }
    public bool AutoPair { get; init; } = true;
    public bool AutoFallback { get; init; } = true;
    public bool RecommendProfile { get; init; } = true;
    /// <summary>Lowers the bitrate by itself for a while when the connection stays weak. Off: only offers.</summary>
    public bool AutoQuality { get; init; }

    public static StreamSettings Default => new();
}
