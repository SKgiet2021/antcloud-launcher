using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public static class StreamSettingsChange
{
    /// <summary>
    /// True when a setting that affects the launched client changed. The two
    /// recommendation toggles are UI guidance only and must not force a stream
    /// restart while a VM is being held.
    /// </summary>
    public static bool RequiresRestart(StreamSettings current, StreamSettings next)
    {
        var normalized = current with
        {
            AutoFallback = next.AutoFallback,
            RecommendProfile = next.RecommendProfile,
            AutoQuality = next.AutoQuality
        };
        return normalized != next;
    }
}
