namespace AntcloudClone.Core.Services;

public static class NightPlanPolicy
{
    public static readonly TimeSpan WindowStart = new(0, 30, 0);
    public static readonly TimeSpan WindowEnd = new(9, 35, 0);

    public static bool IsWithinWindow(DateTimeOffset serverTime)
    {
        var timeOfDay = serverTime.TimeOfDay;
        return timeOfDay >= WindowStart && timeOfDay < WindowEnd;
    }

    public static bool IsNightPlan(string? planName)
    {
        return !string.IsNullOrWhiteSpace(planName) &&
               planName.EndsWith("Nyt", StringComparison.OrdinalIgnoreCase);
    }

    public static DateTimeOffset NextWindowStart(DateTimeOffset now)
    {
        var today = new DateTimeOffset(now.Year, now.Month, now.Day, 0, 30, 0, now.Offset);
        return now.TimeOfDay < WindowStart ? today : today.AddDays(1);
    }
}
