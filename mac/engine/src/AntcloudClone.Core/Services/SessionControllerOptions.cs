using System.Security.Cryptography;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public sealed record SessionControllerOptions
{
    public TimeSpan Cooldown { get; init; } = TimeSpan.FromSeconds(90);
    /// <summary>The server releases a held VM if no video control arrives; ping it.</summary>
    public TimeSpan KeepAliveHeartbeatInterval { get; init; } = TimeSpan.FromSeconds(25);
    /// <summary>How long a stop waits for <see cref="SessionController.BeforeClientStop"/>.</summary>
    public TimeSpan BeforeClientStopLimit { get; init; } = TimeSpan.FromSeconds(8);
    /// <summary>How long a stop waits for each of its two messages to Antcloud's server.</summary>
    public TimeSpan StopMessageLimit { get; init; } = TimeSpan.FromSeconds(5);
    /// <summary>Hide and keep the streaming client attached while parked.</summary>
    public bool KeepAliveHoldClient { get; init; } = true;

    /// <summary>Frames per second negotiated while the client is hidden in keep-alive.</summary>
    public int HoldFps { get; init; } = 10;

    /// <summary>Bitrate in Kbps negotiated while the client is hidden in keep-alive.</summary>
    public int HoldBitrateKbps { get; init; } = 500;

    /// <summary>How long a replacement hold client may go without reporting video before it is replaced.</summary>
    public TimeSpan HoldVideoStartTimeout { get; init; } = TimeSpan.FromSeconds(15);

    /// <summary>The longest a replacement hold client may take from its start to report video, however many new startup steps it logs.</summary>
    public TimeSpan HoldVideoStartLimit { get; init; } = TimeSpan.FromSeconds(45);

    /// <summary>
    /// Crash-loop guard for the background hold client. At most
    /// <see cref="HoldClientLaunchMaxPerWindow"/> hold-client launches are
    /// allowed inside this window; further background relaunches are
    /// suppressed until the window rolls over or the user starts/parks a
    /// session explicitly.
    /// </summary>
    public TimeSpan HoldClientLaunchWindow { get; init; } = TimeSpan.FromMinutes(5);

    /// <summary>Hold-client launch budget per <see cref="HoldClientLaunchWindow"/>.</summary>
    public int HoldClientLaunchMaxPerWindow { get; init; } = 5;

    /// <summary>
    /// How long a resumed client may take to report its first video before the
    /// connect is failed. Claiming Streaming without video leaves the user
    /// staring at a black window labelled as a live session.
    /// </summary>
    public TimeSpan VideoStartTimeout { get; init; } = TimeSpan.FromSeconds(20);

    /// <summary>
    /// How long Start/Connect waits for an in-flight one before giving up. A
    /// user click must never be silently dropped.
    /// </summary>
    public TimeSpan InFlightWaitTimeout { get; init; } = TimeSpan.FromSeconds(30);
    public int VmAuthMaxAttempts { get; init; } = 45;
    public TimeSpan VmAuthRetryInterval { get; init; } = TimeSpan.FromSeconds(2);
    public int ConnectionPollMaxAttempts { get; init; } = 240;
    public TimeSpan ConnectionPollInterval { get; init; } = TimeSpan.FromMilliseconds(500);

    /// <summary>How long one question for the connection may wait for its answer.</summary>
    public TimeSpan ConnectionAnswerLimit { get; init; } = TimeSpan.FromSeconds(5);
    public int VmIpMaxAttempts { get; init; } = 60;
    public TimeSpan VmIpRetryInterval { get; init; } = TimeSpan.FromMilliseconds(500);
    public string AppName { get; init; } = "Desktop";
    public Func<int> PinFactory { get; init; } = () => RandomNumberGenerator.GetInt32(1000, 10000);

    /// <summary>
    /// Bound on the best-effort control-socket reopen when reconnecting from a
    /// Ready reconnect offer. A failure or dual answer must not block the stream.
    /// </summary>
    public TimeSpan ReconnectSocketAttemptTimeout { get; init; } = TimeSpan.FromSeconds(5);

    /// <summary>How often an open reconnect offer is checked against the vendor.</summary>
    public TimeSpan ReconnectOfferCheckInterval { get; init; } = TimeSpan.FromSeconds(15);

    /// <summary>How long a start that was left behind can still come up.</summary>
    public TimeSpan LeftStartLimit { get; init; } = TimeSpan.FromMinutes(15);

    /// <summary>
    /// Backoff between background control-socket retries while video stays live. A
    /// stream can need 10 s to notice that the PC is gone, for example after the Mac
    /// slept. Only one that outlives that shows that the PC is on; a connection
    /// opened sooner could start the PC again.
    /// </summary>
    public IReadOnlyList<TimeSpan> ReconnectSocketRetryDelays { get; init; } = new[]
    {
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(30)
    };

    /// <summary>
    /// Pace of the control-socket retries once <see cref="ReconnectSocketRetryDelays"/>
    /// are used up. They go on for as long as the stream does.
    /// </summary>
    public TimeSpan ReconnectSocketRetryInterval { get; init; } = TimeSpan.FromSeconds(30);

    /// <summary>When the server reports no free hosts, retry capacity in the background.</summary>
    public bool AutoQueueOnCapacity { get; init; } = true;

    /// <summary>
    /// Time from one capacity request to the next. The last value repeats. It stays
    /// at 30 s because a free host goes to whoever asks first.
    /// </summary>
    public IReadOnlyList<TimeSpan> CapacityRetryDelays { get; init; } = new[]
    {
        TimeSpan.FromSeconds(30)
    };

    /// <summary>When and by how much Auto quality lowers the picture.</summary>
    public AutoQualityOptions AutoQuality { get; init; } = new();

    /// <summary>How long the note in front of a quality change shows before the stream window closes.</summary>
    public TimeSpan QualityNoteLead { get; init; } = TimeSpan.FromSeconds(1.5);

    /// <summary>Wait before the one more try at opening the lowered stream.</summary>
    public TimeSpan QualityRetryDelay { get; init; } = TimeSpan.FromSeconds(2);

    /// <summary>How the in-stream key for lowering the picture is written in notes.</summary>
    public string QualityKeyLabel { get; init; } = "Control-Option-Shift-T";
}

public static class StreamSettingsFormatter
{
    public static string ToStreamString(StreamSettings settings)
        => $"{ResolutionString(settings)} {settings.BitrateKbps} {settings.Fps} 10 {AspectCode(settings.Aspect)}";

    public static string ResolutionString(StreamSettings settings) => settings.Resolution switch
    {
        ResolutionTier.P360 => "360",
        ResolutionTier.P720 => "720",
        ResolutionTier.P1080 => "1080",
        ResolutionTier.P1440 => "1440",
        ResolutionTier.P2160 => "2160",
        _ => $"{settings.CustomWidth}x{settings.CustomHeight}"
    };

    public static string AspectCode(AspectRatio aspect) => aspect switch
    {
        AspectRatio.R16x10 => "W",
        AspectRatio.R21x9 => "U",
        _ => "N"
    };
}
