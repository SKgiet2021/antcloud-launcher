namespace AntcloudClone.Core.Services;

public static class CooldownPolicy
{
    public static readonly TimeSpan DefaultCooldown = TimeSpan.FromSeconds(90);

    public static TimeSpan GetRemaining(DateTimeOffset? lastShutdown, DateTimeOffset now, TimeSpan? cooldown = null)
    {
        if (!lastShutdown.HasValue)
        {
            return TimeSpan.Zero;
        }

        var total = cooldown ?? DefaultCooldown;
        var elapsed = now - lastShutdown.Value;
        if (elapsed >= total)
        {
            return TimeSpan.Zero;
        }

        if (elapsed < TimeSpan.Zero)
        {
            return total;
        }

        return total - elapsed;
    }

    public static bool CanStart(DateTimeOffset? lastShutdown, DateTimeOffset now, TimeSpan? cooldown = null)
        => GetRemaining(lastShutdown, now, cooldown) == TimeSpan.Zero;
}
