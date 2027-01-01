namespace AntcloudClone.Core.Services;

public static class TimeLeftWarnings
{
    public static readonly int[] Thresholds = { 15, 10, 5, 1 };

    public static int? Next(int? previousMinutes, int currentMinutes)
    {
        if (currentMinutes <= 0)
        {
            return null;
        }

        // The lowest one that was passed: with 4 minutes left, "15" would be wrong.
        foreach (var threshold in Thresholds.Reverse())
        {
            if (currentMinutes <= threshold && (!previousMinutes.HasValue || previousMinutes.Value > threshold))
            {
                return threshold;
            }
        }

        return null;
    }
}
