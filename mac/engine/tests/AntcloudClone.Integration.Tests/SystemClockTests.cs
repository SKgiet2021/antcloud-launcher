using System.Diagnostics;
using AntcloudClone.Infrastructure.Client;
using Xunit;

namespace AntcloudClone.Integration.Tests;

public sealed class SystemClockTests
{
    private static readonly TimeSpan Step = TimeSpan.FromMilliseconds(20);

    [Fact]
    public async Task ALongWaitEndsRightAfterTheMacWakesUp()
    {
        var watch = Stopwatch.StartNew();
        var asleep = TimeSpan.Zero;
        var looks = 0;

        // The Mac sleeps for an hour after the second look at the clock.
        TimeSpan Clock()
        {
            if (++looks == 3)
            {
                asleep = TimeSpan.FromHours(1);
            }

            return watch.Elapsed + asleep;
        }

        await SystemClock.DelayThroughSleepAsync(TimeSpan.FromMinutes(30), Step, Clock, CancellationToken.None);

        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(5), $"took {watch.Elapsed}");
    }

    [Fact]
    public async Task ALongWaitIsNotShorterThanAskedFor()
    {
        var watch = Stopwatch.StartNew();

        await SystemClock.DelayThroughSleepAsync(
            TimeSpan.FromMilliseconds(130), Step, () => watch.Elapsed, CancellationToken.None);

        Assert.True(watch.Elapsed >= TimeSpan.FromMilliseconds(130), $"took {watch.Elapsed}");
    }

    [Fact]
    public async Task ALongWaitCanBeCancelled()
    {
        using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(50));

        await Assert.ThrowsAnyAsync<OperationCanceledException>(
            () => new SystemClock().DelayAsync(TimeSpan.FromHours(1), cancel.Token));
    }

    [Fact]
    public void TheClockCountsTheTimeAsleep()
    {
        if (!OperatingSystem.IsMacOS())
        {
            return;
        }

        var awake = Stopwatch.GetElapsedTime(0);

        Assert.True(SystemClock.SinceBootWithSleep() >= awake - TimeSpan.FromSeconds(1));
    }
}
