using System.IO;

namespace AntcloudClone.Desktop;

internal static class RecordingRules
{
    internal static string ResolveScreenshotFormat(string? requested, string current)
    {
        if (string.IsNullOrWhiteSpace(requested))
        {
            return string.Equals(current, "JPEG", StringComparison.OrdinalIgnoreCase) ? "JPEG" : "PNG";
        }

        return string.Equals(requested.Trim(), "JPEG", StringComparison.OrdinalIgnoreCase) ? "JPEG" : "PNG";
    }

    internal static string CreateUniqueRecordingPath(
        string directory,
        DateTime timestamp,
        Func<string, bool>? exists = null)
    {
        exists ??= File.Exists;
        var stem = $"Antcloud-{timestamp:yyyyMMdd-HHmmss}";
        var path = Path.Combine(directory, stem + ".mp4");
        for (var suffix = 2; exists(path); suffix++)
        {
            path = Path.Combine(directory, $"{stem}-{suffix}.mp4");
        }

        return path;
    }

    internal static TimeSpan ComputeElapsed(
        DateTimeOffset startedAt,
        DateTimeOffset? pausedAt,
        TimeSpan pausedTotal,
        DateTimeOffset now,
        DateTimeOffset? stoppedAt = null)
    {
        var end = stoppedAt ?? now;
        var elapsed = end - startedAt - pausedTotal;
        if (pausedAt is not null && end > pausedAt.Value)
        {
            elapsed -= end - pausedAt.Value;
        }

        return elapsed < TimeSpan.Zero ? TimeSpan.Zero : elapsed;
    }

    internal static string ResolveAudioLabel(bool includeMic, bool includeSystemAudio)
        => includeMic && includeSystemAudio
            ? "system+mic"
            : includeSystemAudio
                ? "system"
                : includeMic
                    ? "mic"
                    : "none";

    internal static string DescribeFailure(string? error)
    {
        var detail = string.IsNullOrWhiteSpace(error) ? "Recording failed." : error.Trim();
        return detail.Contains("incomplete", StringComparison.OrdinalIgnoreCase)
            ? detail
            : detail + " The recording file may be incomplete.";
    }
}
