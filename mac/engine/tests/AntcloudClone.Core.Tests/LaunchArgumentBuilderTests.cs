using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class LaunchArgumentBuilderTests
{
    private const string Ip = "203.0.113.143";
    private const string App = "Desktop";

    private static IReadOnlyList<string> Build(StreamSettings settings, int pin = 1234)
        => LaunchArgumentBuilder.Build(Ip, App, settings, pin);

    private static string? Value(IReadOnlyList<string> args, string name)
    {
        var index = args.ToList().IndexOf(name);
        return index >= 0 && index + 1 < args.Count ? args[index + 1] : null;
    }

    [Fact]
    public void Builds_stream_command_with_defaults()
    {
        var args = Build(StreamSettings.Default with { VSync = false, NightMode = false });

        Assert.Equal("stream", args[0]);
        Assert.Equal(Ip, args[1]);
        Assert.Equal(App, args[2]);
        Assert.Contains("--1080", args);
        Assert.Equal("60", Value(args, "--fps"));
        Assert.Equal("10000", Value(args, "--bitrate"));
        Assert.Equal("auto", Value(args, "--video-codec"));
        Assert.Equal("auto", Value(args, "--video-decoder"));
        Assert.Equal("stereo", Value(args, "--audio-config"));
        Assert.Equal("fullscreen", Value(args, "--display-mode"));
        Assert.Equal("never", Value(args, "--capture-system-keys"));
        Assert.Equal("1234", Value(args, "--pin"));
        Assert.Contains("--no-vsync", args);
        Assert.Contains("--no-night", args);
        Assert.Contains("--auto-pair", args);
        Assert.Contains("--keep-awake", args);
        Assert.Contains("--multi-controller", args);
        Assert.Contains("--no-hdr", args);
        Assert.Contains("--no-yuv444", args);
        Assert.Contains("--no-performance-overlay", args);
        Assert.DoesNotContain("--packet-size", args);
        Assert.DoesNotContain("--minimum-latency", args);
    }

    [Theory]
    [InlineData(ResolutionTier.P720, "--720")]
    [InlineData(ResolutionTier.P1080, "--1080")]
    [InlineData(ResolutionTier.P1440, "--1440")]
    [InlineData(ResolutionTier.P2160, "--4K")]
    public void Uses_native_resolution_flags_for_16_9(ResolutionTier tier, string flag)
    {
        Assert.Contains(flag, Build(StreamSettings.Default with { Resolution = tier, Aspect = AspectRatio.R16x9 }));
    }

    [Fact]
    public void Uses_custom_resolution_for_360p()
    {
        var args = Build(StreamSettings.Default with { Resolution = ResolutionTier.P360 });
        Assert.Equal("640x360", Value(args, "--resolution"));
    }

    [Theory]
    [InlineData(ResolutionTier.P720, "1280x800")]
    [InlineData(ResolutionTier.P1080, "1920x1200")]
    [InlineData(ResolutionTier.P1440, "2560x1600")]
    [InlineData(ResolutionTier.P2160, "3840x2400")]
    public void Maps_16_10_resolutions(ResolutionTier tier, string expected)
    {
        Assert.Equal(expected, Value(Build(StreamSettings.Default with { Resolution = tier, Aspect = AspectRatio.R16x10 }), "--resolution"));
    }

    [Theory]
    [InlineData(ResolutionTier.P720, "1680x720")]
    [InlineData(ResolutionTier.P1080, "2560x1080")]
    [InlineData(ResolutionTier.P1440, "3440x1440")]
    [InlineData(ResolutionTier.P2160, "5120x2160")]
    public void Maps_21_9_resolutions(ResolutionTier tier, string expected)
    {
        Assert.Equal(expected, Value(Build(StreamSettings.Default with { Resolution = tier, Aspect = AspectRatio.R21x9 }), "--resolution"));
    }

    [Fact]
    public void Uses_explicit_custom_resolution()
    {
        var args = Build(StreamSettings.Default with { Resolution = ResolutionTier.Custom, CustomWidth = 1280, CustomHeight = 720 });
        Assert.Equal("1280x720", Value(args, "--resolution"));
    }

    [Fact]
    public void Emits_all_quality_and_feature_flags()
    {
        var settings = StreamSettings.Default with
        {
            Resolution = ResolutionTier.P2160,
            Fps = 120,
            BitrateKbps = 50000,
            Codec = VideoCodec.Hevc,
            Decoder = VideoDecoder.Hardware,
            Hdr = true,
            Yuv444 = true,
            Audio = AudioConfiguration.Surround71,
            DisplayMode = DisplayMode.Borderless,
            VSync = false,
            FramePacing = true,
            PacketSize = 1200,
            MinimumLatencyMs = 50,
            CaptureSystemKeys = CaptureSysKeysMode.Always,
            KeepAwake = true,
            QuitAfter = true,
            MuteOnFocusLoss = true,
            BackgroundGamepad = true,
            MultiController = false,
            AbsoluteMouse = true,
            MouseButtonsSwap = true,
            TouchscreenTrackpad = true,
            GameOptimizations = false,
            AudioOnHost = true,
            ReverseScrollDirection = true,
            SwapGamepadButtons = true,
            CommandShortcuts = false,
            NightMode = true,
            ShowPerformanceOverlay = true,
            AutoPair = false
        };

        var args = Build(settings);

        Assert.Contains("--4K", args);
        Assert.Equal("120", Value(args, "--fps"));
        Assert.Equal("50000", Value(args, "--bitrate"));
        Assert.Equal("HEVC", Value(args, "--video-codec"));
        Assert.Equal("hardware", Value(args, "--video-decoder"));
        Assert.Equal("7.1-surround", Value(args, "--audio-config"));
        Assert.Equal("borderless", Value(args, "--display-mode"));
        Assert.Equal("always", Value(args, "--capture-system-keys"));
        Assert.Equal("1200", Value(args, "--packet-size"));
        Assert.Equal("50", Value(args, "--minimum-latency"));
        Assert.Contains("--no-vsync", args);
        Assert.Contains("--frame-pacing", args);
        Assert.Contains("--quit-after", args);
        Assert.Contains("--mute-on-focus-loss", args);
        Assert.Contains("--background-gamepad", args);
        Assert.Contains("--no-multi-controller", args);
        Assert.Contains("--absolute-mouse", args);
        Assert.Contains("--mouse-buttons-swap", args);
        Assert.Contains("--touchscreen-trackpad", args);
        Assert.Contains("--no-game-optimization", args);
        Assert.Contains("--no-command-shortcuts", args);
        Assert.Contains("--audio-on-host", args);
        Assert.Contains("--reverse-scroll-direction", args);
        Assert.Contains("--swap-gamepad-buttons", args);
        Assert.Contains("--night", args);
        Assert.Contains("--hdr", args);
        Assert.Contains("--yuv444", args);
        Assert.Contains("--performance-overlay", args);
        Assert.Contains("--no-auto-pair", args);
    }

    [Theory]
    [InlineData(10)]
    [InlineData(480)]
    public void Accepts_fps_bounds(int fps)
    {
        Assert.Equal(fps.ToString(), Value(Build(StreamSettings.Default with { Fps = fps }), "--fps"));
    }

    [Theory]
    [InlineData(9)]
    [InlineData(481)]
    public void Rejects_fps_out_of_range(int fps)
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => Build(StreamSettings.Default with { Fps = fps }));
    }

    [Theory]
    [InlineData(500)]
    [InlineData(500000)]
    public void Accepts_bitrate_bounds(int bitrate)
    {
        Assert.Equal(bitrate.ToString(), Value(Build(StreamSettings.Default with { BitrateKbps = bitrate }), "--bitrate"));
    }

    [Theory]
    [InlineData(499)]
    [InlineData(500001)]
    public void Rejects_bitrate_out_of_range(int bitrate)
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => Build(StreamSettings.Default with { BitrateKbps = bitrate }));
    }

    [Fact]
    public void Rejects_packet_size_below_1024()
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => Build(StreamSettings.Default with { PacketSize = 512 }));
    }

    [Theory]
    [InlineData(-1)]
    [InlineData(51)]
    public void Rejects_minimum_latency_out_of_range(int value)
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => Build(StreamSettings.Default with { MinimumLatencyMs = value }));
    }

    [Theory]
    [InlineData(999)]
    [InlineData(10000)]
    public void Rejects_invalid_pin(int pin)
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => Build(StreamSettings.Default, pin));
    }

    [Fact]
    public void Rejects_empty_host_or_app()
    {
        Assert.Throws<ArgumentException>(() => LaunchArgumentBuilder.Build("", App, StreamSettings.Default, 1234));
        Assert.Throws<ArgumentException>(() => LaunchArgumentBuilder.Build(Ip, "", StreamSettings.Default, 1234));
    }
}
