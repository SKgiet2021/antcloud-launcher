using System.Net;
using System.Net.Sockets;
using System.Text.RegularExpressions;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Infrastructure.Tailscale;

/// <summary>
/// Validates the VM address returned by the Antcloud API and falls back to the
/// VM's Tailscale address when the service returns something unusable (seen
/// after a VM reboot: "203.0.113.fe80::…"). Both the vendor host and Apollo
/// are reachable on the Tailscale address.
/// </summary>
public sealed class TailscaleVmAddressResolver : IVmAddressResolver
{
    private static readonly Regex HostNamePattern = new(
        @"^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$",
        RegexOptions.Compiled);

    private readonly ITailscaleLocator _locator;
    private readonly IReadOnlyList<string> _hints;

    public TailscaleVmAddressResolver(ITailscaleLocator locator, IReadOnlyList<string>? hints = null)
    {
        _locator = locator ?? throw new ArgumentNullException(nameof(locator));
        _hints = hints ?? new[] { "antcloud" };
    }

    public async Task<string?> ResolveAsync(string? apiAddress, CancellationToken ct = default)
    {
        if (IsUsable(apiAddress))
        {
            return apiAddress!.Trim();
        }

        var tailscaleAddress = await _locator.FindPeerIpAsync(_hints, ct);
        return string.IsNullOrWhiteSpace(tailscaleAddress) ? null : tailscaleAddress;
    }

    /// <summary>A routable IPv4/IPv6 address or a DNS name; link-local and
    /// malformed dual-stack strings are rejected.</summary>
    public static bool IsUsable(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return false;
        }

        var address = value.Trim();
        if (address.Contains(':'))
        {
            if (!IPAddress.TryParse(address, out var ipv6) ||
                ipv6.AddressFamily != AddressFamily.InterNetworkV6)
            {
                return false;
            }

            return !ipv6.IsIPv6LinkLocal && !ipv6.IsIPv6SiteLocal && !IPAddress.IsLoopback(ipv6);
        }

        if (IPAddress.TryParse(address, out var ipv4))
        {
            // Nothing beyond this computer or its own network answers at these:
            // 0.x, 127.x, 169.254.x (no network yet) and everything from 224 up.
            var bytes = ipv4.GetAddressBytes();
            return ipv4.AddressFamily == AddressFamily.InterNetwork &&
                   bytes[0] is not (0 or 127 or >= 224) &&
                   !(bytes[0] == 169 && bytes[1] == 254);
        }

        // An all-numeric string that failed TryParse is a broken IPv4, not a
        // hostname ("999.1.1.1").
        if (address.All(c => char.IsDigit(c) || c == '.'))
        {
            return false;
        }

        return address.Length <= 253 &&
               address.Contains('.') &&
               HostNamePattern.IsMatch(address);
    }
}
