using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class PlanCalculatorTests
{
    private static readonly DateTimeOffset Now = new(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);

    [Fact]
    public void Creates_snapshot_from_live_plan()
    {
        var user = new AccountUser
        {
            FirstName = "Ethernet",
            CurrentPlan = "Supultimate",
            SubscriptionStatus = "paid",
            RenewDate = Now.AddDays(29),
            TotalTimeMonth = 9000,
            TimeUsedMonth = 224,
            Resolution = "2160",
            Win11 = false
        };

        var plan = PlanCalculator.Create(user, Now);

        Assert.Equal("Supultimate", plan.PlanName);
        Assert.Equal("Ethernet", plan.AccountName);
        Assert.False(plan.IsBasic);
        Assert.False(plan.IsNightPlan);
        Assert.True(plan.IsPaid);
        Assert.Equal(8776, plan.LeftMinutes);
        Assert.Equal(146, plan.LeftHours);
        Assert.Equal(16, plan.LeftRemainderMinutes);
        Assert.Equal("146h 16m", plan.TimeLeftText);
        Assert.Equal(29, plan.DaysLeft);
    }

    [Fact]
    public void Detects_night_plan_by_suffix()
    {
        var user = new AccountUser { CurrentPlan = "SupultimateNyt", SubscriptionStatus = "paid", TotalTimeMonth = 100, TimeUsedMonth = 10 };

        var plan = PlanCalculator.Create(user, Now);

        Assert.True(plan.IsNightPlan);
    }

    [Fact]
    public void Treats_basic_and_missing_plans_as_basic()
    {
        var basic = PlanCalculator.Create(new AccountUser { CurrentPlan = "basic", TotalTimeMonth = 100 }, Now);
        var missing = PlanCalculator.Create(new AccountUser(), Now);

        Assert.True(basic.IsBasic);
        Assert.False(basic.IsPaid);
        Assert.True(missing.IsBasic);
        Assert.Equal("None", missing.PlanName);
        Assert.Null(missing.AccountName);
    }

    [Fact]
    public void Clamps_negative_and_zero_time()
    {
        var user = new AccountUser { CurrentPlan = "Paid", SubscriptionStatus = "paid", TotalTimeMonth = 100, TimeUsedMonth = 200 };

        var plan = PlanCalculator.Create(user, Now);

        Assert.Equal(0, plan.LeftMinutes);
        Assert.Equal(0, plan.LeftHours);
        Assert.Equal(0, plan.LeftRemainderMinutes);
    }

    [Fact]
    public void Clamps_expired_renew_date_to_zero_days()
    {
        var user = new AccountUser { CurrentPlan = "Paid", SubscriptionStatus = "paid", RenewDate = Now.AddDays(-5), TotalTimeMonth = 100, TimeUsedMonth = 10 };

        var plan = PlanCalculator.Create(user, Now);

        Assert.Equal(0, plan.DaysLeft);
    }
}
