namespace AntcloudClone.Core.Models;

public sealed partial record SessionSnapshot
{
    /// <summary>Ready was offered by a post-login reconnect probe, not an active stream.</summary>
    public bool ReconnectOffered { get; init; }

    /// <summary>Ctrl+F9 hid the stream and the user still has to choose keep or stop.</summary>
    public bool LeavePrompt { get; init; }

    /// <summary>The VM is held without an attached stream and may be released soon.</summary>
    public bool HoldAtRisk { get; init; }

    /// <summary>A start is waiting for the previous session to release its lease.</summary>
    public bool StartWaits { get; init; }

    /// <summary>Only the small hidden stream is holding the PC while it is kept on.</summary>
    public bool HoldIsSmall { get; init; }

    /// <summary>No stream is open at all, not even a hidden one: only the app keeps the PC on.</summary>
    public bool HoldHasNoStream { get; init; }

    /// <summary>The stream window is the small floating watching window.</summary>
    public bool MiniStream { get; init; }

    /// <summary>One word for why the user's last stream ended or never opened, while the VM is still held.</summary>
    public string? StreamFailure { get; init; }
}