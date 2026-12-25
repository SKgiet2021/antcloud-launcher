namespace AntcloudClone.Core.Models;

public sealed record AccountUser
{
    public string Id { get; init; } = string.Empty;
    public string? FirstName { get; init; }
    public string? LastName { get; init; }
    public string? Location { get; init; }
    public string? Email { get; init; }
    public string? CurrentPlan { get; init; }
    public DateTimeOffset? RenewDate { get; init; }
    public int TotalTimeMonth { get; init; }
    public int TimeUsedMonth { get; init; }
    public string? Resolution { get; init; }
    public bool Win11 { get; init; }
    public string? SubscriptionStatus { get; init; }
    public bool Inactive { get; init; }
    public bool EmailVerified { get; init; }
    public long? VmId { get; init; }
}
