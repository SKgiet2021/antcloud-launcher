using System.Globalization;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public static class LaunchArgumentBuilder
{
    private static readonly IReadOnlyDictionary<ResolutionTier, string> SixteenTen = new Dictionary<ResolutionTier, string>
    {
        [ResolutionTier.P360] = "576x360",
        [ResolutionTier.P720] = "1280x800",
        [ResolutionTier.P1080] = "1920x1200",
        [ResolutionTier.P1440] = "2560x1600",
        [ResolutionTier.P2160] = "3840x2400"
    };

    private static readonly IReadOnlyDictionary<ResolutionTier, string> TwentyOneNine = new Dictionary<ResolutionTier, string>
    {
        [ResolutionTier.P360] = "840x360",
        [ResolutionTier.P720] = "1680x720",
        [ResolutionTier.P1080] = "2560x1080",
        [ResolutionTier.P1440] = "3440x1440",
        [ResolutionTier.P2160] = "5120x2160"
    };

    public static IReadOnlyList<string> Build(string vmIp, string appName, StreamSettings settings, int pin)
    {
        if (string.IsNullOrWhiteSpace(vmIp))
        {
            throw new ArgumentException("VM IP is required.", nameof(vmIp));
        }

        if (string.IsNullOrWhiteSpace(appName))
        {
            throw new ArgumentException("App name is required.", nameof(appName));
        }

        if (pin is < 1000 or > 9999)
        {
            throw new ArgumentOutOfRangeException(nameof(pin), pin, "PIN must be 4 digits (1000-9999).");
        }

        Validate(settings);

        var args = new List<string> { "stream", vmIp, appName };
        AddResolution(args, settings);
        AddValue(args, "--fps", settings.Fps);
        AddValue(args, "--bitrate", settings.BitrateKbps);
        AddValue(args, "--video-codec", CodecValue(settings.Codec));
        AddValue(args, "--video-decoder", DecoderValue(settings.Decoder));
        AddValue(args, "--audio-config", AudioValue(settings.Audio));
        AddValue(args, "--display-mode", DisplayValue(settings.DisplayMode));
        AddValue(args, "--capture-system-keys", CaptureKeysValue(settings.CaptureSystemKeys));

        if (settings.PacketSize > 0)
        {
            AddValue(args, "--packet-size", settings.PacketSize);
        }

        if (settings.MinimumLatencyMs > 0)
        {
            AddValue(args, "--minimum-latency", settings.MinimumLatencyMs);
        }

        AddToggle(args, "vsync", settings.VSync);
        AddToggle(args, "frame-pacing", settings.FramePacing);
        AddToggle(args, "quit-after", settings.QuitAfter);
        AddToggle(args, "mute-on-focus-loss", settings.MuteOnFocusLoss);
        AddToggle(args, "background-gamepad", settings.BackgroundGamepad);
        AddToggle(args, "multi-controller", settings.MultiController);
        AddToggle(args, "absolute-mouse", settings.AbsoluteMouse);
        AddToggle(args, "mouse-buttons-swap", settings.MouseButtonsSwap);
        AddToggle(args, "touchscreen-trackpad", settings.TouchscreenTrackpad);
        AddToggle(args, "game-optimization", settings.GameOptimizations);
        AddToggle(args, "audio-on-host", settings.AudioOnHost);
        AddToggle(args, "reverse-scroll-direction", settings.ReverseScrollDirection);
        AddToggle(args, "swap-gamepad-buttons", settings.SwapGamepadButtons);
        AddToggle(args, "command-shortcuts", settings.CommandShortcuts);
        AddToggle(args, "keep-awake", settings.KeepAwake);
        AddToggle(args, "performance-overlay", settings.ShowPerformanceOverlay);
        AddToggle(args, "hdr", settings.Hdr);
        AddToggle(args, "yuv444", settings.Yuv444);
        AddToggle(args, "night", settings.NightMode);
        AddToggle(args, "auto-pair", settings.AutoPair);

        args.Add("--pin");
        args.Add(pin.ToString(CultureInfo.InvariantCulture));

        return args;
    }

    private static void Validate(StreamSettings settings)
    {
        if (settings.Fps is < 10 or > 480)
        {
            throw new ArgumentOutOfRangeException(nameof(settings), settings.Fps, "FPS must be between 10 and 480.");
        }

        if (settings.BitrateKbps is < 500 or > 500000)
        {
            throw new ArgumentOutOfRangeException(nameof(settings), settings.BitrateKbps, "Bitrate must be between 500 and 500000 Kbps.");
        }

        if (settings.PacketSize is not 0 and < 1024)
        {
            throw new ArgumentOutOfRangeException(nameof(settings), settings.PacketSize, "Packet size must be at least 1024 bytes.");
        }

        if (settings.MinimumLatencyMs is < 0 or > 50)
        {
            throw new ArgumentOutOfRangeException(nameof(settings), settings.MinimumLatencyMs, "Minimum latency must be between 0 and 50 ms.");
        }

        if (settings.Resolution == ResolutionTier.Custom &&
            (settings.CustomWidth <= 0 || settings.CustomHeight <= 0))
        {
            throw new ArgumentOutOfRangeException(nameof(settings), "Custom resolution must be positive.");
        }
    }

    private static void AddResolution(List<string> args, StreamSettings settings)
    {
        if (settings.Resolution == ResolutionTier.Custom)
        {
            AddResolutionValue(args, $"{settings.CustomWidth}x{settings.CustomHeight}");
            return;
        }

        if (settings.Aspect == AspectRatio.R16x9)
        {
            switch (settings.Resolution)
            {
                case ResolutionTier.P360:
                    AddResolutionValue(args, "640x360");
                    break;
                case ResolutionTier.P720:
                    args.Add("--720");
                    break;
                case ResolutionTier.P1080:
                    args.Add("--1080");
                    break;
                case ResolutionTier.P1440:
                    args.Add("--1440");
                    break;
                case ResolutionTier.P2160:
                    args.Add("--4K");
                    break;
            }

            return;
        }

        var map = settings.Aspect == AspectRatio.R16x10 ? SixteenTen : TwentyOneNine;
        AddResolutionValue(args, map[settings.Resolution]);
    }

    private static void AddResolutionValue(List<string> args, string value)
    {
        args.Add("--resolution");
        args.Add(value);
    }

    private static void AddValue(List<string> args, string name, int value)
    {
        args.Add(name);
        args.Add(value.ToString(CultureInfo.InvariantCulture));
    }

    private static void AddValue(List<string> args, string name, string value)
    {
        args.Add(name);
        args.Add(value);
    }

    private static void AddToggle(List<string> args, string name, bool enabled)
    {
        args.Add(enabled ? $"--{name}" : $"--no-{name}");
    }

    private static string CodecValue(VideoCodec codec) => codec switch
    {
        VideoCodec.H264 => "H.264",
        VideoCodec.Hevc => "HEVC",
        VideoCodec.Av1 => "AV1",
        _ => "auto"
    };

    private static string DecoderValue(VideoDecoder decoder) => decoder switch
    {
        VideoDecoder.Software => "software",
        VideoDecoder.Hardware => "hardware",
        _ => "auto"
    };

    private static string AudioValue(AudioConfiguration audio) => audio switch
    {
        AudioConfiguration.Surround51 => "5.1-surround",
        AudioConfiguration.Surround71 => "7.1-surround",
        _ => "stereo"
    };

    private static string DisplayValue(DisplayMode mode) => mode switch
    {
        DisplayMode.Borderless => "borderless",
        DisplayMode.Windowed => "windowed",
        _ => "fullscreen"
    };

    private static string CaptureKeysValue(CaptureSysKeysMode mode) => mode switch
    {
        CaptureSysKeysMode.Fullscreen => "fullscreen",
        CaptureSysKeysMode.Always => "always",
        _ => "never"
    };
}
