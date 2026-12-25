using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class NightPlanPolicyTests
{
    private static DateTimeOffset At(int hour, int minute) => new(2026, 10, 27, hour, minute, 0, TimeSpan.Zero);

    [Theory]
    [InlineData(0, 29, false)]
    [InlineData(0, 30, true)]
    [InlineData(5, 0, true)]
    [InlineData(9, 34, true)]
    [InlineData(9, 35, false)]
    [InlineData(15, 0, false)]
    public void Checks_window(int hour, int minute, bool expected)
    {
        Assert.Equal(expected, NightPlanPolicy.IsWithinWindow(At(hour, minute)));
    }

    [Theory]
    [InlineData("SupultimateNyt", true)]
    [InlineData("supultimateNYT", true)]
    [InlineData("Nyt", true)]
    [InlineData("Supultimate", false)]
    [InlineData("", false)]
    [InlineData(null, false)]
    public void Detects_night_plan(string? plan, bool expected)
    {
        Assert.Equal(expected, NightPlanPolicy.IsNightPlan(plan));
    }

    [Fact]
    public void Computes_next_window_start()
    {
        Assert.Equal(new DateTimeOffset(2026, 10, 28, 0, 30, 0, TimeSpan.Zero), NightPlanPolicy.NextWindowStart(At(15, 0)));
        Assert.Equal(new DateTimeOffset(2026, 10, 27, 0, 30, 0, TimeSpan.Zero), NightPlanPolicy.NextWindowStart(At(0, 0)));
        Assert.Equal(new DateTimeOffset(2026, 10, 28, 0, 30, 0, TimeSpan.Zero), NightPlanPolicy.NextWindowStart(At(0, 30)));
    }
}
