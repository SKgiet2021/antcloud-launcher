namespace AntcloudClone.Core.Contracts;

/// <summary>
/// Resolves the address the streaming client should dial. The Antcloud API
/// normally returns the VM's public IPv4, but after some VM reboots it has
/// returned a malformed dual-stack value (e.g. "203.0.113.fe80::…"), which
/// makes every client launch fail. The resolver validates the API address and
/// can fall back to the VM's Tailscale address.
/// </summary>
public interface IVmAddressResolver
{
    /// <summary>Null when there is no address that can work.</summary>
    Task<string?> ResolveAsync(string? apiAddress, CancellationToken ct = default);
}

/// <summary>Default resolver used by tests and non-Windows hosts: pass through.</summary>
public sealed class PassThroughVmAddressResolver : IVmAddressResolver
{
    public Task<string?> ResolveAsync(string? apiAddress, CancellationToken ct = default)
        => Task.FromResult(apiAddress);
}
