using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class CooldownPolicyTests
{
    private static readonly DateTimeOffset Now = new(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);

    [Fact]
    public void No_shutdown_means_no_cooldown()
    {
        Assert.Equal(TimeSpan.Zero, CooldownPolicy.GetRemaining(null, Now));
        Assert.True(CooldownPolicy.CanStart(null, Now));
    }

    [Fact]
    public void Reports_remaining_cooldown()
    {
        var last = Now.AddSeconds(-45);

        Assert.Equal(TimeSpan.FromSeconds(45), CooldownPolicy.GetRemaining(last, Now));
        Assert.False(CooldownPolicy.CanStart(last, Now));
    }

    [Fact]
    public void Expired_cooldown_allows_start()
    {
        var last = Now.AddSeconds(-90);

        Assert.Equal(TimeSpan.Zero, CooldownPolicy.GetRemaining(last, Now));
        Assert.True(CooldownPolicy.CanStart(last, Now));
    }

    [Fact]
    public void Supports_custom_cooldown()
    {
        var last = Now.AddSeconds(-30);

        Assert.Equal(TimeSpan.FromSeconds(30), CooldownPolicy.GetRemaining(last, Now, TimeSpan.FromSeconds(60)));
        Assert.True(CooldownPolicy.GetRemaining(last, Now, TimeSpan.FromSeconds(20)) == TimeSpan.Zero);
    }
}
