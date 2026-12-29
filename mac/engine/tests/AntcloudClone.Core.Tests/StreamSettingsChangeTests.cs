using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class StreamSettingsChangeTests
{
    [Fact]
    public void Fps_change_requires_a_client_restart()
    {
        var current = StreamSettings.Default;
        var next = current with { Fps = 30 };

        Assert.True(StreamSettingsChange.RequiresRestart(current, next));
    }

    [Fact]
    public void Recommendation_toggles_do_not_require_a_restart()
    {
        var current = StreamSettings.Default;
        var next = current with { AutoFallback = false, RecommendProfile = false, AutoQuality = true };

        Assert.False(StreamSettingsChange.RequiresRestart(current, next));
    }

    [Fact]
    public void Identical_settings_resume_in_place()
    {
        Assert.False(StreamSettingsChange.RequiresRestart(StreamSettings.Default, StreamSettings.Default));
    }
}
