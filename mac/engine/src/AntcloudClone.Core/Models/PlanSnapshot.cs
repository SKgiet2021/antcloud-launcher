namespace AntcloudClone.Core.Models;

public sealed record PlanSnapshot
{
    [System.Text.Json.Serialization.JsonIgnore]
    public string? AccountHash { get; init; }
    public string? AccountName { get; init; }
    public string? AccountLastName { get; init; }
    public string? AccountEmail { get; init; }
    public string? AccountLocation { get; init; }
    public bool EmailVerified { get; init; }
    public bool AccountInactive { get; init; }
    public long? VmId { get; init; }
    public string PlanName { get; init; } = "None";
    public string? SubscriptionStatus { get; init; }
    public DateTimeOffset? RenewDate { get; init; }
    public int TotalMinutes { get; init; }
    public int UsedMinutes { get; init; }
    public int LeftMinutes { get; init; }
    public int DaysLeft { get; init; }
    public bool IsNightPlan { get; init; }
    public bool IsBasic { get; init; }
    public bool IsPaid { get; init; }

    public int LeftHours => LeftMinutes / 60;
    public int LeftRemainderMinutes => LeftMinutes % 60;
    public string TimeLeftText => $"{LeftHours}h {LeftRemainderMinutes}m";
}
