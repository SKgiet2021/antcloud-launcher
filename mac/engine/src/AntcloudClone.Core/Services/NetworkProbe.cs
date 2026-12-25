using System.Net.NetworkInformation;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public static class NetworkProbe
{
    private static readonly string[] VpnMarkers =
    {
        "vpn", "tap", "wireguard", "openvpn", "nordlynx", "zerotier", "radmin", "tailscale"
    };

    public static NetworkProbeResult Inspect(IEnumerable<NetworkAdapterInfo> adapters)
    {
        var up = adapters.Where(a => a.IsUp).ToList();
        var vpn = up
            .Where(a => IsVpnName(a.Name) || IsVpnName(a.Description) || a.IPv4Addresses.Any(IsVmSubnet))
            .Select(a => a.Name)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        var vmAddresses = up
            .SelectMany(a => a.IPv4Addresses)
            .Where(IsVmSubnet)
            .Distinct(StringComparer.Ordinal)
            .ToList();

        var antcloudVpn = vmAddresses.Count > 0 ||
                          up.Any(a => IsAntcloudVpnName(a.Name) || IsAntcloudVpnName(a.Description));
        return new NetworkProbeResult(vpn.Count > 0, antcloudVpn, vpn, vmAddresses);
    }

    public static IReadOnlyList<NetworkAdapterInfo> Collect()
    {
        var result = new List<NetworkAdapterInfo>();
        foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (adapter.OperationalStatus != OperationalStatus.Up)
            {
                continue;
            }

            var addresses = adapter.GetIPProperties()
                .UnicastAddresses
                .Where(a => a.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork)
                .Select(a => a.Address.ToString())
                .ToList();

            result.Add(new NetworkAdapterInfo(adapter.Name, adapter.Description, true, addresses));
        }

        return result;
    }

    private static bool IsAntcloudVpnName(string? value)
        => !string.IsNullOrWhiteSpace(value) &&
           (value.Contains("VPN - VPN Client", StringComparison.OrdinalIgnoreCase) ||
            value.Contains("TAP-Windows", StringComparison.OrdinalIgnoreCase));

    private static bool IsVpnName(string? value)
        => !string.IsNullOrWhiteSpace(value) &&
           VpnMarkers.Any(marker => value.Contains(marker, StringComparison.OrdinalIgnoreCase));

    private static bool IsVmSubnet(string address)
        => address.StartsWith("10.250.", StringComparison.Ordinal);
}

public static class DiagnosticsBuilder
{
    public static DiagnosticsReport Build(
        SessionSnapshot snapshot,
        PlanSnapshot? plan,
        string clientPath,
        string? clientVersion,
        string clientSha256,
        string? serviceVersion = null,
        bool? maintenanceActive = null,
        NetworkProbeResult? network = null,
        DateTimeOffset? now = null)
    {
        return new DiagnosticsReport
        {
            GeneratedAt = now ?? DateTimeOffset.UtcNow,
            State = snapshot.State,
            PlanName = plan?.PlanName,
            TimeLeftMinutes = plan?.LeftMinutes ?? snapshot.TimeLeftMinutes,
            VmIp = snapshot.VmIp,
            Error = snapshot.Error,
            ClientPath = clientPath,
            ClientVersion = clientVersion,
            ClientSha256 = clientSha256,
            ServiceVersion = serviceVersion,
            MaintenanceActive = maintenanceActive,
            Network = network
        };
    }
}
