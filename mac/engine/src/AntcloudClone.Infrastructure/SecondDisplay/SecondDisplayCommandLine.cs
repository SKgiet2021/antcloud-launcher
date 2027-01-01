using System.Globalization;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Infrastructure.SecondDisplay;

/// <summary>Arguments for the bundled stream client's second-display commands.</summary>
public static class SecondDisplayCommandLine
{
    public const string Flag = "--second-display";
    public const string Host = "127.0.0.1:48989";
    public const string DefaultAppName = "Virtual Display";
    public const int MaxFps = 60;
    public const int MaxBitrateKbps = 20_000;
    public const int PacketSize = 1240;

    public static IReadOnlyList<string> List() => new[] { Flag, "list", Host };

    public static IReadOnlyList<string> Pair(string pin) => new[] { Flag, "pair", "--pin", pin, Host };

    public static IReadOnlyList<string> Quit() => new[] { Flag, "quit", Host };

    public static IReadOnlyList<string> Stream(StreamSettings settings, string appName = DefaultAppName)
    {
        ArgumentNullException.ThrowIfNull(settings);
        var app = string.IsNullOrWhiteSpace(appName) ? DefaultAppName : appName;
        return new[]
        {
            Flag,
            "stream",
            Host,
            app,
            "--1080",
            "--fps",
            EffectiveFps(settings.Fps).ToString(CultureInfo.InvariantCulture),
            "--bitrate",
            EffectiveBitrate(settings.BitrateKbps).ToString(CultureInfo.InvariantCulture),
            "--video-codec",
            CodecValue(settings.Codec),
            "--display-mode",
            "windowed",
            "--packet-size",
            PacketSize.ToString(CultureInfo.InvariantCulture),
            "--absolute-mouse",
            "--no-quit-after",
            "--no-auto-pair"
        };
    }

    public static int EffectiveFps(int mainFps)
        => Math.Clamp(mainFps <= 0 ? 60 : mainFps, 10, MaxFps);

    public static int EffectiveBitrate(int mainKbps)
        => mainKbps <= 0 ? 10_000 : Math.Min(mainKbps, MaxBitrateKbps);

    public static string CodecValue(VideoCodec codec) => codec switch
    {
        VideoCodec.H264 => "H.264",
        VideoCodec.Hevc => "HEVC",
        VideoCodec.Av1 => "AV1",
        _ => "auto"
    };
}
