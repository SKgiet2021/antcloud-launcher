namespace AntcloudClone.Core.Models;

/// <summary>
/// Configuration for the optional second display. The second stream is a
/// separate Moonlight client window pointed at the Apollo instance running on
/// the VM's Tailscale address; it never shares the main session's client.
/// </summary>
public sealed record SecondDisplayOptions
{
    public string HostName { get; init; } = "Apollo2";
    public string AppName { get; init; } = "Virtual Display";
    public int HttpPort { get; init; } = 48989;
    public int HttpsPort { get; init; } = 48984;
    // WireGuard (Tailscale) MTU is 1280; larger video packets fragment.
    public int PacketSize { get; init; } = 1240;
    public DisplayMode DisplayMode { get; init; } = DisplayMode.Windowed;
    // The launch-argument builder requires a 4-digit PIN. The host is already
    // paired, and AutoPair is disabled, so this value is never used to pair.
    public int Pin { get; init; } = 1234;
    public IReadOnlyList<string> TailscaleHostHints { get; init; } =
        new[] { "antcloud" };
}

/// <summary>
/// A Moonlight host entry resolved for the second display: the address/port
/// to write, the pinned Apollo certificate and the client identity used for
/// the HTTPS /cancel call.
/// </summary>
public sealed record MoonlightHostTarget(
    string HostName,
    string Address,
    int Port,
    string? ServerCertificatePem,
    string ClientCertificatePem,
    string ClientKeyPem);

public sealed record SecondDisplayStatus
{
    private readonly string? _state;

    public bool Running { get; init; }
    public int? Pid { get; init; }
    public string? Address { get; init; }
    public string? Error { get; init; }
    /// <summary>idle, notReady, needsPairing, pairing, starting, running or stopping.</summary>
    public string State { get => _state ?? (Running ? "running" : "idle"); init => _state = value; }
    /// <summary>Shown to the user while pairing; never written to a log.</summary>
    public string? Pin { get; init; }
    /// <summary>linkOff, pcOff, noServer or noPicture, when the state is notReady.</summary>
    public string? Reason { get; init; }

    public static SecondDisplayStatus Idle { get; } = new();
}
