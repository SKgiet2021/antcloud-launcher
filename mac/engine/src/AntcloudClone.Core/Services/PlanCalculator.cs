using System.Security.Cryptography;
using System.Text;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public static class PlanCalculator
{
    public static PlanSnapshot Create(AccountUser user, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(user);

        var planName = string.IsNullOrWhiteSpace(user.CurrentPlan) ? "None" : user.CurrentPlan!;
        var isBasic = string.IsNullOrWhiteSpace(user.CurrentPlan) ||
                      string.Equals(user.CurrentPlan, "basic", StringComparison.OrdinalIgnoreCase);
        var isPaid = !isBasic &&
                     (string.IsNullOrWhiteSpace(user.SubscriptionStatus) ||
                      string.Equals(user.SubscriptionStatus, "paid", StringComparison.OrdinalIgnoreCase));

        var total = Math.Max(0, user.TotalTimeMonth);
        var used = Math.Max(0, user.TimeUsedMonth);
        var left = Math.Max(0, total - used);
        var daysLeft = user.RenewDate.HasValue
            ? Math.Max(0, (int)Math.Ceiling((user.RenewDate.Value - now).TotalDays))
            : 0;

        return new PlanSnapshot
        {
            AccountHash = string.IsNullOrWhiteSpace(user.Id) ? null
                : Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(user.Id))),
            AccountName = string.IsNullOrWhiteSpace(user.FirstName) ? null : user.FirstName.Trim(),
            AccountLastName = string.IsNullOrWhiteSpace(user.LastName) ? null : user.LastName.Trim(),
            AccountEmail = string.IsNullOrWhiteSpace(user.Email) ? null : user.Email.Trim(),
            AccountLocation = string.IsNullOrWhiteSpace(user.Location) ? null : user.Location.Trim(),
            EmailVerified = user.EmailVerified,
            AccountInactive = user.Inactive,
            VmId = user.VmId,
            PlanName = planName,
            SubscriptionStatus = user.SubscriptionStatus,
            RenewDate = user.RenewDate,
            TotalMinutes = total,
            UsedMinutes = used,
            LeftMinutes = left,
            DaysLeft = daysLeft,
            IsNightPlan = NightPlanPolicy.IsNightPlan(user.CurrentPlan),
            IsBasic = isBasic,
            IsPaid = isPaid
        };
    }
}
