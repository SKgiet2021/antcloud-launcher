namespace AntcloudClone.Core.Models;

public enum SessionState
{
    LoggedOut,
    Idle,
    Starting,
    Booting,
    Ready,
    KeepAlive,
    Connecting,
    Streaming,
    Cooldown,
    Error
}

public sealed partial record SessionSnapshot
{
    public SessionState State { get; init; } = SessionState.LoggedOut;
    public string? VmIp { get; init; }
    public int? QueuePosition { get; init; }
    /// <summary>How many automatic capacity probes have run while waiting.</summary>
    public int? QueueAttempt { get; init; }
    /// <summary>When the next automatic capacity probe is due.</summary>
    public DateTimeOffset? QueueNextAttemptAt { get; init; }
    /// <summary>The last probe result, e.g. "all hosts busy".</summary>
    public string? QueueLastResult { get; init; }
    public int? TimeLeftMinutes { get; init; }
    /// <summary>When the PC began booting for this session; null while it is off.</summary>
    public DateTimeOffset? OnSince { get; init; }
    public string? Error { get; init; }
    public bool KeepAliveEnabled { get; init; }
    public DateTimeOffset UpdatedAt { get; init; }
}

public sealed record StartSessionOptions
{
    public string? ScheduledAccountHash { get; init; }
    public StreamSettings Settings { get; init; } = StreamSettings.Default;
    public bool KeepAlive { get; init; }
}
