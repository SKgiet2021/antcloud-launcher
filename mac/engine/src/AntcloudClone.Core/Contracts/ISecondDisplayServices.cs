using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Contracts;

/// <summary>
/// Resolves the VM's Tailscale address from the local tailnet. The VM is the
/// peer that is not this machine; a hostname hint disambiguates larger
/// tailnets, and a single online peer is accepted as a fallback.
/// </summary>
public interface ITailscaleLocator
{
    Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default);
}

/// <summary>
/// Prepares the Moonlight client's stored host entry for the second display:
/// it must point at the VM's Tailscale address and Apollo's HTTP port while
/// keeping the pinned server certificate and the client identity.
/// </summary>
public interface IMoonlightHostStore
{
    MoonlightHostTarget? EnsureHost(string hostName, string address, int port, out string? error);
}

/// <summary>Stops an Apollo app over HTTPS so a closed client does not leave it
/// in the Paused state (which keeps the virtual monitor attached).</summary>
public interface IApolloControl
{
    Task<bool> StopAppAsync(MoonlightHostTarget target, int httpsPort, CancellationToken ct = default);
}
