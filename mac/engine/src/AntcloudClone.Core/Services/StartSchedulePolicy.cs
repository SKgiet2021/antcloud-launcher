using System.Globalization;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public sealed record ScheduleOccurrence(string ReadyKey, DateTimeOffset StartAt, DateTimeOffset ReadyAt)
{
    public DateTimeOffset GraceEndsAt => ReadyAt.AddMinutes(StartSchedulePolicy.GraceMinutes);
}

public enum StartScheduleBlocker
{
    None,
    SessionRunning,
    SignInNeeded,
    NotEnoughTime,
    NightPlanWindow
}

/// <summary>Clock rules of the scheduled start. No I/O, no credentials.</summary>
public static class StartSchedulePolicy
{
    public const int GraceMinutes = 15;
    public const int WarnMinutes = 5;
    public const int MinLeftMinutes = 30;
    public const int MinLeadMinutes = 1;
    public const int MaxLeadMinutes = 120;
    public const int MinUnusedMinutes = 5;
    public const int MaxUnusedMinutes = 240;
    private const string KeyFormat = "yyyy-MM-ddTHH:mm";
    private static readonly TimeSpan NightOpen = new(0, 30, 0);
    private static readonly TimeSpan NightClose = new(9, 35, 0);

    public static bool TryNormalize(StartSchedule? raw, out StartSchedule normalized, out string error)
    {
        normalized = new StartSchedule();
        error = string.Empty;
        if (raw is null)
        {
            error = "Schedule details are missing.";
            return false;
        }

        var mode = raw.Mode?.Trim().ToLowerInvariant();
        if (mode is not ("once" or "weekly"))
        {
            error = "Mode must be once or weekly.";
            return false;
        }

        if (!TimeOnly.TryParseExact(raw.Time?.Trim(), "HH:mm", CultureInfo.InvariantCulture,
                DateTimeStyles.None, out _))
        {
            error = "Time must be HH:mm.";
            return false;
        }

        if (raw.LeadMinutes is < MinLeadMinutes or > MaxLeadMinutes)
        {
            error = $"LeadMinutes must be between {MinLeadMinutes} and {MaxLeadMinutes}.";
            return false;
        }

        if (raw.UnusedMinutes is < MinUnusedMinutes or > MaxUnusedMinutes)
        {
            error = $"UnusedMinutes must be between {MinUnusedMinutes} and {MaxUnusedMinutes}.";
            return false;
        }

        string? date = null;
        if (mode == "once" && !string.IsNullOrWhiteSpace(raw.Date))
        {
            if (!DateOnly.TryParseExact(raw.Date.Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var parsedDate))
            {
                error = "Date must be YYYY-MM-DD.";
                return false;
            }

            date = parsedDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        }

        var days = new List<int>();
        if (mode == "weekly")
        {
            foreach (var day in raw.Days ?? new List<int>())
            {
                if (day is < 0 or > 6)
                {
                    error = "Days must be between 0 and 6.";
                    return false;
                }

                if (!days.Contains(day))
                {
                    days.Add(day);
                }
            }

            days.Sort();
        }

        normalized = new StartSchedule
        {
            Enabled = raw.Enabled,
            Mode = mode,
            Time = raw.Time!.Trim(),
            Date = date,
            Days = days,
            LeadMinutes = raw.LeadMinutes,
            UnusedMinutes = raw.UnusedMinutes
        };
        return true;
    }

    /// <summary>Occurrences around now: the one day in the past needed for a start just before midnight, and the next eight days.</summary>
    public static IReadOnlyList<ScheduleOccurrence> OccurrencesAround(
        StartSchedule schedule, DateTimeOffset now, TimeZoneInfo zone)
    {
        if (!TryNormalize(schedule, out var normalized, out _) || !normalized.Enabled)
        {
            return Array.Empty<ScheduleOccurrence>();
        }

        var time = TimeOnly.ParseExact(normalized.Time, "HH:mm", CultureInfo.InvariantCulture);
        if (normalized.Mode == "once")
        {
            if (normalized.Date is null ||
                !DateOnly.TryParseExact(normalized.Date, "yyyy-MM-dd", CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var date))
            {
                return Array.Empty<ScheduleOccurrence>();
            }

            return new[] { BuildOccurrence(date.ToDateTime(time), normalized.LeadMinutes, zone) };
        }

        if (normalized.Days.Count == 0)
        {
            return Array.Empty<ScheduleOccurrence>();
        }

        var localToday = TimeZoneInfo.ConvertTime(now, zone).Date;
        var list = new List<ScheduleOccurrence>();
        for (var offset = -1; offset <= 8; offset++)
        {
            var localDate = localToday.AddDays(offset);
            if (!normalized.Days.Contains((int)localDate.DayOfWeek))
            {
                continue;
            }

            list.Add(BuildOccurrence(localDate + time.ToTimeSpan(), normalized.LeadMinutes, zone));
        }

        return list.OrderBy(item => item.StartAt).ToList();
    }

    public static ScheduleOccurrence? FindNextEligible(
        StartSchedule schedule, DateTimeOffset now, TimeZoneInfo zone, string? handledReadyAt, string? skippedReadyAt)
    {
        foreach (var occurrence in OccurrencesAround(schedule, now, zone))
        {
            if (Matches(occurrence, handledReadyAt) || Matches(occurrence, skippedReadyAt))
            {
                continue;
            }

            if (occurrence.GraceEndsAt >= now)
            {
                return occurrence;
            }
        }

        return null;
    }

    public static ScheduleOccurrence? FindDue(
        StartSchedule schedule, DateTimeOffset now, TimeZoneInfo zone, string? handledReadyAt, string? skippedReadyAt)
    {
        var occurrence = FindNextEligible(schedule, now, zone, handledReadyAt, skippedReadyAt);
        return occurrence is not null && occurrence.StartAt <= now ? occurrence : null;
    }

    /// <summary>The most recent occurrence whose grace time has gone by, when it was neither handled nor skipped.</summary>
    public static ScheduleOccurrence? FindMissed(
        StartSchedule schedule, DateTimeOffset now, TimeZoneInfo zone, string? handledReadyAt, string? skippedReadyAt)
    {
        ScheduleOccurrence? latest = null;
        foreach (var occurrence in OccurrencesAround(schedule, now, zone))
        {
            if (Matches(occurrence, handledReadyAt) || Matches(occurrence, skippedReadyAt) ||
                occurrence.StartAt > now || occurrence.GraceEndsAt >= now)
            {
                continue;
            }

            if (latest is null || occurrence.StartAt > latest.StartAt)
            {
                latest = occurrence;
            }
        }

        return latest;
    }

    /// <summary>
    /// The latest occurrence that was not yet missed at <paramref name="from"/> and whose
    /// grace is over now. Covers a Mac that slept or a clock that jumped across the time.
    /// </summary>
    public static ScheduleOccurrence? FindMissedBetween(
        StartSchedule schedule, DateTimeOffset from, DateTimeOffset now, TimeZoneInfo zone,
        string? handledReadyAt, string? skippedReadyAt)
    {
        if (now <= from || !TryNormalize(schedule, out var normalized, out _) || !normalized.Enabled)
        {
            return null;
        }

        var time = TimeOnly.ParseExact(normalized.Time, "HH:mm", CultureInfo.InvariantCulture);
        if (normalized.Mode == "once")
        {
            if (normalized.Date is null ||
                !DateOnly.TryParseExact(normalized.Date, "yyyy-MM-dd", CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var date))
            {
                return null;
            }

            var once = BuildOccurrence(date.ToDateTime(time), normalized.LeadMinutes, zone);
            return once.GraceEndsAt >= from && once.GraceEndsAt < now &&
                   !Matches(once, handledReadyAt) && !Matches(once, skippedReadyAt)
                ? once
                : null;
        }

        if (normalized.Days.Count == 0)
        {
            return null;
        }

        var localNow = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now, zone).DateTime);
        var localFrom = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(from, zone).DateTime).AddDays(-1);
        var earliest = localNow.AddDays(-31);
        if (localFrom < earliest)
        {
            localFrom = earliest;
        }

        ScheduleOccurrence? latest = null;
        for (var day = localFrom; day <= localNow.AddDays(1); day = day.AddDays(1))
        {
            if (!normalized.Days.Contains((int)day.DayOfWeek))
            {
                continue;
            }

            var occurrence = BuildOccurrence(day.ToDateTime(time), normalized.LeadMinutes, zone);
            if (occurrence.GraceEndsAt < from || occurrence.GraceEndsAt >= now ||
                Matches(occurrence, handledReadyAt) || Matches(occurrence, skippedReadyAt))
            {
                continue;
            }

            if (latest is null || occurrence.StartAt > latest.StartAt)
            {
                latest = occurrence;
            }
        }

        return latest;
    }

    public static bool TryGetOccurrence(
        StartSchedule schedule, string readyAt, TimeZoneInfo zone, out ScheduleOccurrence occurrence)
    {
        occurrence = null!;
        if (!DateTimeOffset.TryParse(readyAt, CultureInfo.InvariantCulture, DateTimeStyles.None, out var parsed) ||
            !TryNormalize(schedule, out var normalized, out _))
        {
            return false;
        }

        var time = TimeOnly.ParseExact(normalized.Time, "HH:mm", CultureInfo.InvariantCulture);
        var localDate = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(parsed, zone).DateTime);
        var belongs = normalized.Mode == "once"
            ? normalized.Date is not null &&
              DateOnly.TryParseExact(normalized.Date, "yyyy-MM-dd", CultureInfo.InvariantCulture,
                  DateTimeStyles.None, out var date) && date == localDate
            : normalized.Days.Contains((int)localDate.DayOfWeek);
        if (!belongs)
        {
            return false;
        }

        var candidate = BuildOccurrence(localDate.ToDateTime(time), normalized.LeadMinutes, zone);
        if (string.Equals(candidate.ReadyAt.ToString("O"), readyAt, StringComparison.Ordinal))
        {
            occurrence = candidate;
            return true;
        }

        return false;
    }

    public static StartScheduleBlocker EvaluateStart(
        DateTimeOffset now, TimeZoneInfo zone, SessionSnapshot snapshot, PlanSnapshot? plan,
        DateTimeOffset? serverNow = null)
    {
        if (snapshot.State == SessionState.LoggedOut)
        {
            return StartScheduleBlocker.SignInNeeded;
        }

        if (snapshot.State != SessionState.Idle)
        {
            return StartScheduleBlocker.SessionRunning;
        }

        if (plan is null)
        {
            return StartScheduleBlocker.SignInNeeded;
        }

        var left = plan.LeftMinutes;
        if (snapshot.TimeLeftMinutes is { } fromSession && fromSession < left)
        {
            left = fromSession;
        }

        if (left < MinLeftMinutes)
        {
            return StartScheduleBlocker.NotEnoughTime;
        }

        if (plan.IsNightPlan)
        {
            // The hours follow the server's clock. The Mac's own is only the next best, it may be travelling.
            var time = (serverNow ?? TimeZoneInfo.ConvertTime(now, zone)).TimeOfDay;
            if (time < NightOpen || NightClose - time < TimeSpan.FromMinutes(MinLeftMinutes))
            {
                return StartScheduleBlocker.NightPlanWindow;
            }
        }

        return StartScheduleBlocker.None;
    }

    private static ScheduleOccurrence BuildOccurrence(DateTime localReady, int leadMinutes, TimeZoneInfo zone)
    {
        // The key is the date and time the owner picked, whatever the zone makes of it.
        var key = localReady.ToString(KeyFormat, CultureInfo.InvariantCulture);

        // A spring-forward gap runs at the first real instant after it. An ambiguous
        // fall-back time runs at its first occurrence (the larger offset).
        while (zone.IsInvalidTime(localReady))
        {
            localReady = localReady.AddMinutes(1);
        }

        var offsets = zone.IsAmbiguousTime(localReady)
            ? zone.GetAmbiguousTimeOffsets(localReady)
            : new[] { zone.GetUtcOffset(localReady) };
        var offset = offsets.Max();
        var unspecified = DateTime.SpecifyKind(localReady, DateTimeKind.Unspecified);
        var readyAt = new DateTimeOffset(unspecified, offset);
        return new ScheduleOccurrence(key, readyAt.AddMinutes(-leadMinutes), readyAt);
    }

    /// <summary>One key, or several with a space between them: more than one start can be skipped.</summary>
    private static bool Matches(ScheduleOccurrence occurrence, string? readyKey)
        => readyKey is not null &&
           readyKey.Split(' ').Contains(occurrence.ReadyKey, StringComparer.Ordinal);
}
