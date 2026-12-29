using AntcloudClone.Core.Models;

namespace AntcloudClone.Infrastructure.Host;

public static class HostStreamSettingsMapper
{
    public static StreamSettings ToCore(UiStreamSettings ui)
    {
        ArgumentNullException.ThrowIfNull(ui);

        return new StreamSettings
        {
            Resolution = Parse(ui.Resolution, ResolutionTier.P1080),
            Aspect = Parse(ui.AspectRatio, AspectRatio.R16x9),
            CustomWidth = ui.CustomWidth,
            CustomHeight = ui.CustomHeight,
            Fps = ui.Fps,
            BitrateKbps = ui.BitrateKbps,
            Codec = Parse(ui.Codec, VideoCodec.Auto),
            Decoder = Parse(ui.Decoder, VideoDecoder.Auto),
            Hdr = ui.Hdr,
            Yuv444 = ui.Yuv444,
            Audio = Parse(ui.Audio, AudioConfiguration.Stereo),
            AudioOnHost = ui.AudioOnHost,
            DisplayMode = Parse(ui.DisplayMode, Core.Models.DisplayMode.Fullscreen),
            VSync = ui.Vsync,
            FramePacing = ui.FramePacing,
            PacketSize = NormalizePacketSize(ui.PacketSize),
            MinimumLatencyMs = ui.MinimumLatencyMs,
            CaptureSystemKeys = Parse(ui.CaptureSystemKeys, Core.Models.CaptureSysKeysMode.Never),
            KeepAwake = ui.KeepAwake,
            QuitAfter = ui.QuitAfter,
            MuteOnFocusLoss = ui.MuteOnFocusLoss,
            BackgroundGamepad = ui.BackgroundGamepad,
            MultiController = ui.MultiController,
            AbsoluteMouse = ui.AbsoluteMouse,
            MouseButtonsSwap = ui.MouseButtonsSwap,
            TouchscreenTrackpad = ui.TouchscreenTrackpad,
            GameOptimizations = ui.GameOptimizations,
            ReverseScrollDirection = ui.ReverseScrollDirection,
            SwapGamepadButtons = ui.SwapGamepadButtons,
            CommandShortcuts = ui.CommandShortcuts,
            NightMode = ui.NightMode,
            ShowPerformanceOverlay = ui.ShowPerformanceOverlay,
            AutoPair = ui.AutoPair,
            AutoFallback = ui.AutoFallback,
            RecommendProfile = ui.RecommendProfile,
            AutoQuality = ui.AutoQuality
        };
    }

    public static UiStreamSettings ToUi(StreamSettings core)
    {
        ArgumentNullException.ThrowIfNull(core);

        return new UiStreamSettings
        {
            Preset = "Custom",
            Resolution = core.Resolution.ToString(),
            AspectRatio = core.Aspect.ToString(),
            CustomWidth = core.CustomWidth,
            CustomHeight = core.CustomHeight,
            Fps = core.Fps,
            BitrateKbps = core.BitrateKbps,
            Codec = core.Codec.ToString(),
            Decoder = core.Decoder.ToString(),
            Hdr = core.Hdr,
            Yuv444 = core.Yuv444,
            Audio = core.Audio.ToString(),
            AudioOnHost = core.AudioOnHost,
            DisplayMode = core.DisplayMode.ToString(),
            Vsync = core.VSync,
            FramePacing = core.FramePacing,
            PacketSize = core.PacketSize,
            MinimumLatencyMs = core.MinimumLatencyMs,
            CaptureSystemKeys = core.CaptureSystemKeys.ToString(),
            KeepAwake = core.KeepAwake,
            QuitAfter = core.QuitAfter,
            MuteOnFocusLoss = core.MuteOnFocusLoss,
            BackgroundGamepad = core.BackgroundGamepad,
            MultiController = core.MultiController,
            AbsoluteMouse = core.AbsoluteMouse,
            MouseButtonsSwap = core.MouseButtonsSwap,
            TouchscreenTrackpad = core.TouchscreenTrackpad,
            GameOptimizations = core.GameOptimizations,
            ReverseScrollDirection = core.ReverseScrollDirection,
            SwapGamepadButtons = core.SwapGamepadButtons,
            CommandShortcuts = core.CommandShortcuts,
            NightMode = core.NightMode,
            ShowPerformanceOverlay = core.ShowPerformanceOverlay,
            AutoPair = core.AutoPair,
            AutoFallback = core.AutoFallback,
            RecommendProfile = core.RecommendProfile,
            AutoQuality = core.AutoQuality
        };
    }

    /// <summary>
    /// PacketSize 0 means automatic; otherwise Moonlight accepts 1024-1500 bytes.
    /// Settings saved or sent by older UI builds may carry smaller values that
    /// make LaunchArgumentBuilder reject the launch, so normalize them here too.
    /// </summary>
    internal static int NormalizePacketSize(int value)
    {
        if (value <= 0)
        {
            return 0;
        }

        if (value < 1024)
        {
            return 1024;
        }

        return value > 1500 ? 1500 : value;
    }

    private static T Parse<T>(string? value, T fallback) where T : struct, Enum
        => Enum.TryParse<T>(value, ignoreCase: true, out var parsed) && Enum.IsDefined(parsed)
            ? parsed
            : fallback;
}
