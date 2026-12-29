namespace AntcloudClone.Core.Models;

/// <summary>
/// Auto quality as the user sees it: whether an offer is open, whether this
/// stream runs at a lowered bitrate, and the setting it was lowered from.
/// </summary>
public sealed record StreamQualityState
{
    /// <summary>A 20 second trouble window was seen and no answer was given yet.</summary>
    public bool Offer { get; init; }

    /// <summary>This stream runs below the bitrate in the settings.</summary>
    public bool Lowered { get; init; }

    /// <summary>The bitrate this stream runs at when lowered; null otherwise.</summary>
    public int? BitrateKbps { get; init; }

    /// <summary>The bitrate from the user's settings, used from the next connect on.</summary>
    public int CeilingKbps { get; init; }

    /// <summary>Recording is on (or paused, or being written), so lowering waits.</summary>
    public bool Recording { get; init; }
}
