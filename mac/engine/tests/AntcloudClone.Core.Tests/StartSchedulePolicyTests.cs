using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class StartSchedulePolicyTests
{
    private static readonly TimeZoneInfo Utc = TimeZoneInfo.Utc;

    private static StartSchedule Weekly(params int[] days) => new()
    {
        Enabled = true,
        Mode = "weekly",
        Time = "20:00",
        Days = days.ToList(),
        LeadMinutes = 10,
        UnusedMinutes = 20
    };

    private static StartSchedule Once(string date, string time = "20:00") => new()
    {
        Enabled = true,
        Mode = "once",
        Time = time,
        Date = date,
        LeadMinutes = 10,
        UnusedMinutes = 20
    };

    private static DateTimeOffset At(int year, int month, int day, int hour, int minute, int second = 0)
        => new(year, month, day, hour, minute, second, TimeSpan.Zero);

    private static SessionSnapshot Idle(int? timeLeft = null) => new()
    {
        State = SessionState.Idle,
        TimeLeftMinutes = timeLeft
    };

    private static PlanSnapshot Plan(int left, bool night = false) => new()
    {
        PlanName = night ? "Nyt" : "Supultimate",
        LeftMinutes = left,
        IsNightPlan = night
    };

    [Fact]
    public void Weekly_next_start_uses_the_ready_day_and_starts_early()
    {
        var schedule = Weekly(3); // Wednesday
        var now = At(2026, 12, 30, 19, 0); // Wednesday

        var next = StartSchedulePolicy.FindNextEligible(schedule, now, Utc, null, null);

        Assert.NotNull(next);
        Assert.Equal("2026-12-30T20:00", next!.ReadyKey);
        Assert.Equal(At(2026, 12, 30, 19, 50), next.StartAt);
        Assert.Equal(At(2026, 12, 30, 20, 0), next.ReadyAt);
    }

    [Fact]
    public void A_start_just_before_midnight_is_still_due_after_midnight()
    {
        var schedule = new StartSchedule
        {
            Enabled = true,
            Mode = "weekly",
            Time = "23:55",
            Days = new List<int> { 1 }, // Monday
            LeadMinutes = 10,
            UnusedMinutes = 20
        };
        var now = At(2026, 12, 29, 0, 5); // Tuesday, inside Monday's grace

        var due = StartSchedulePolicy.FindDue(schedule, now, Utc, null, null);

        Assert.NotNull(due);
        Assert.Equal("2026-12-28T23:55", due!.ReadyKey);
        Assert.Equal(At(2026, 12, 28, 23, 45), due.StartAt);
        Assert.Equal(At(2026, 12, 28, 23, 55), due.ReadyAt);
        Assert.Equal(At(2026, 12, 29, 0, 10), due.GraceEndsAt);
    }

    [Fact]
    public void Grace_includes_fifteen_minutes_and_then_the_occurrence_is_missed()
    {
        var schedule = Once("2026-12-30");

        Assert.NotNull(StartSchedulePolicy.FindDue(schedule, At(2026, 12, 30, 20, 15), Utc, null, null));
        Assert.Null(StartSchedulePolicy.FindDue(schedule, At(2026, 12, 30, 20, 15, 1), Utc, null, null));
        var missed = StartSchedulePolicy.FindMissed(schedule, At(2026, 12, 30, 20, 15, 1), Utc, null, null);
        Assert.NotNull(missed);
        Assert.Equal("2026-12-30T20:00", missed!.ReadyKey);
    }

    [Fact]
    public void Before_the_start_time_there_is_no_due_start()
    {
        var schedule = Once("2026-12-30");
        Assert.Null(StartSchedulePolicy.FindDue(schedule, At(2026, 12, 30, 19, 49), Utc, null, null));
        Assert.NotNull(StartSchedulePolicy.FindDue(schedule, At(2026, 12, 30, 19, 50), Utc, null, null));
    }

    [Fact]
    public void Skipping_once_skips_only_that_occurrence()
    {
        var weekly = Weekly(3);
        var now = At(2026, 12, 30, 19, 0); // Wednesday
        const string key = "2026-12-30T20:00";

        var nextAfterSkip = StartSchedulePolicy.FindNextEligible(weekly, now, Utc, null, key);
        Assert.NotNull(nextAfterSkip);
        Assert.Equal("2027-01-06T20:00", nextAfterSkip!.ReadyKey);
        Assert.Null(StartSchedulePolicy.FindDue(weekly, At(2026, 12, 30, 20, 0), Utc, null, key));

        var once = Once("2026-12-30");
        Assert.Null(StartSchedulePolicy.FindNextEligible(once, now, Utc, null, key));
        Assert.Null(StartSchedulePolicy.FindDue(once, At(2026, 12, 30, 20, 0), Utc, null, key));
        Assert.Null(StartSchedulePolicy.FindMissed(once, At(2026, 12, 30, 20, 16), Utc, null, key));
    }

    [Fact]
    public void A_handled_occurrence_is_not_offered_or_reported_missed()
    {
        const string key = "2026-12-30T20:00";
        var weekly = Weekly(3);
        var now = At(2026, 12, 30, 19, 0);

        Assert.Equal("2027-01-06T20:00",
            StartSchedulePolicy.FindNextEligible(weekly, now, Utc, key, null)!.ReadyKey);
        Assert.Null(StartSchedulePolicy.FindMissed(weekly, At(2026, 12, 30, 20, 16), Utc, key, null));
    }

    [Fact]
    public void Weekly_with_no_day_or_once_with_no_date_has_no_next_start()
    {
        var now = At(2026, 12, 30, 19, 0);
        Assert.Null(StartSchedulePolicy.FindNextEligible(Weekly(), now, Utc, null, null));
        Assert.Null(StartSchedulePolicy.FindNextEligible(
            new StartSchedule { Enabled = true, Mode = "once", Time = "20:00", Date = null }, now, Utc, null, null));
    }

    [Fact]
    public void Disabled_schedule_never_offers_an_occurrence()
    {
        var schedule = Weekly(3);
        schedule.Enabled = false;

        Assert.Null(StartSchedulePolicy.FindNextEligible(schedule, At(2026, 12, 30, 19, 0), Utc, null, null));
        Assert.Null(StartSchedulePolicy.FindDue(schedule, At(2026, 12, 30, 20, 0), Utc, null, null));
    }

    [Fact]
    public void Local_wall_clock_uses_the_given_time_zone()
    {
        var zone = TimeZoneInfo.CreateCustomTimeZone("Test+0530", TimeSpan.FromMinutes(330), "Test", "Test");
        var schedule = Weekly(3);
        // Wednesday 12:00 UTC is Wednesday 17:30 local; the ready time is still Wednesday 20:00 local.
        var now = At(2026, 12, 30, 12, 0);

        var next = StartSchedulePolicy.FindNextEligible(schedule, now, zone, null, null);

        Assert.NotNull(next);
        Assert.Equal("2026-12-30T20:00", next!.ReadyKey);
        Assert.Equal(TimeSpan.FromMinutes(330), next.ReadyAt.Offset);
        Assert.Equal(At(2026, 12, 30, 14, 30), next.ReadyAt.ToUniversalTime());
    }

    [Fact]
    public void Spring_forward_gap_runs_at_the_first_valid_instant()
    {
        var zone = TimeZoneInfo.FindSystemTimeZoneById("America/New_York");
        var schedule = Once("2026-03-08", "02:30");
        var now = At(2026, 3, 8, 0, 0);

        var next = StartSchedulePolicy.FindNextEligible(schedule, now, zone, null, null);

        Assert.NotNull(next);
        Assert.Equal("2026-03-08T02:30", next!.ReadyKey);
        Assert.Equal(At(2026, 3, 8, 7, 0), next.ReadyAt.ToUniversalTime());
    }

    [Fact]
    public void Fall_back_overlap_runs_at_its_first_occurrence()
    {
        var zone = TimeZoneInfo.FindSystemTimeZoneById("America/New_York");
        var schedule = Once("2026-11-01", "01:30");
        var now = At(2026, 11, 1, 0, 0);

        var next = StartSchedulePolicy.FindNextEligible(schedule, now, zone, null, null);

        Assert.NotNull(next);
        Assert.Equal("2026-11-01T01:30", next!.ReadyKey);
        Assert.Equal(At(2026, 11, 1, 5, 30), next.ReadyAt.ToUniversalTime());
    }

    [Fact]
    public void Start_needs_an_idle_signed_in_pc_with_thirty_minutes_left()
    {
        var now = At(2026, 12, 30, 19, 50);

        Assert.Equal(StartScheduleBlocker.None,
            StartSchedulePolicy.EvaluateStart(now, Utc, Idle(), Plan(30)));
        Assert.Equal(StartScheduleBlocker.NotEnoughTime,
            StartSchedulePolicy.EvaluateStart(now, Utc, Idle(), Plan(29)));
        Assert.Equal(StartScheduleBlocker.NotEnoughTime,
            StartSchedulePolicy.EvaluateStart(now, Utc, Idle(timeLeft: 20), Plan(100)));
        Assert.Equal(StartScheduleBlocker.SessionRunning,
            StartSchedulePolicy.EvaluateStart(now, Utc, new SessionSnapshot { State = SessionState.Streaming }, Plan(100)));
        Assert.Equal(StartScheduleBlocker.SessionRunning,
            StartSchedulePolicy.EvaluateStart(now, Utc, new SessionSnapshot { State = SessionState.Cooldown }, Plan(100)));
        Assert.Equal(StartScheduleBlocker.SessionRunning,
            StartSchedulePolicy.EvaluateStart(now, Utc, new SessionSnapshot { State = SessionState.Error }, Plan(100)));
        Assert.Equal(StartScheduleBlocker.SignInNeeded,
            StartSchedulePolicy.EvaluateStart(now, Utc, new SessionSnapshot { State = SessionState.LoggedOut }, null));
        Assert.Equal(StartScheduleBlocker.SignInNeeded,
            StartSchedulePolicy.EvaluateStart(now, Utc, Idle(), null));
    }

    [Fact]
    public void Night_plan_needs_thirty_minutes_before_its_window_closes()
    {
        Assert.Equal(StartScheduleBlocker.None,
            StartSchedulePolicy.EvaluateStart(At(2026, 12, 30, 9, 5), Utc, Idle(), Plan(100, night: true)));
        Assert.Equal(StartScheduleBlocker.NightPlanWindow,
            StartSchedulePolicy.EvaluateStart(At(2026, 12, 30, 9, 5, 1), Utc, Idle(), Plan(100, night: true)));
        Assert.Equal(StartScheduleBlocker.NightPlanWindow,
            StartSchedulePolicy.EvaluateStart(At(2026, 12, 30, 0, 29), Utc, Idle(), Plan(100, night: true)));
        Assert.Equal(StartScheduleBlocker.None,
            StartSchedulePolicy.EvaluateStart(At(2026, 12, 30, 0, 30), Utc, Idle(), Plan(100, night: true)));
    }

    [Fact]
    public void Night_plan_goes_by_the_servers_clock_when_it_is_known()
    {
        var india = TimeSpan.FromMinutes(330);
        Assert.Equal(StartScheduleBlocker.None, StartSchedulePolicy.EvaluateStart(
            At(2026, 12, 30, 11, 0), Utc, Idle(), Plan(100, night: true),
            new DateTimeOffset(2026, 12, 30, 5, 0, 0, india)));
        Assert.Equal(StartScheduleBlocker.NightPlanWindow, StartSchedulePolicy.EvaluateStart(
            At(2026, 12, 30, 5, 0), Utc, Idle(), Plan(100, night: true),
            new DateTimeOffset(2026, 12, 30, 9, 25, 0, india)));
    }

    [Theory]
    [InlineData("24:00", "once", 10, 20, "2026-12-30")]
    [InlineData("20:00", "daily", 10, 20, "2026-12-30")]
    [InlineData("20:00", "once", 0, 20, "2026-12-30")]
    [InlineData("20:00", "once", 10, 4, "2026-12-30")]
    [InlineData("20:00", "once", 10, 20, "30-12-2026")]
    public void Invalid_configuration_is_refused(
        string time, string mode, int lead, int unused, string date)
    {
        var input = new StartSchedule
        {
            Enabled = true,
            Mode = mode,
            Time = time,
            Date = date,
            LeadMinutes = lead,
            UnusedMinutes = unused
        };

        Assert.False(StartSchedulePolicy.TryNormalize(input, out _, out var error));
        Assert.False(string.IsNullOrWhiteSpace(error));
    }

    [Fact]
    public void Normalization_sorts_unique_days_and_clears_the_unused_date()
    {
        var input = new StartSchedule
        {
            Enabled = true,
            Mode = "WEEKLY",
            Time = "08:15",
            Date = "not used",
            Days = new List<int> { 3, 1, 3 },
            LeadMinutes = 10,
            UnusedMinutes = 20
        };

        Assert.True(StartSchedulePolicy.TryNormalize(input, out var normalized, out _));
        Assert.Equal("weekly", normalized.Mode);
        Assert.Equal(new[] { 1, 3 }, normalized.Days);
        Assert.Null(normalized.Date);
        Assert.Equal("08:15", normalized.Time);
    }
}
