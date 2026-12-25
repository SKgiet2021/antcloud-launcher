namespace AntcloudClone.Core.Models;

public sealed record NetworkAdapterInfo(
    string Name,
    string Description,
    bool IsUp,
    IReadOnlyList<string> IPv4Addresses);

public sealed record NetworkProbeResult(
    bool HasVpn,
    bool HasAntcloudVpn,
    IReadOnlyList<string> VpnAdapters,
    IReadOnlyList<string> VmSubnetAddresses);

public sealed record DiagnosticsReport
{
    public DateTimeOffset GeneratedAt { get; init; }
    public SessionState State { get; init; }
    public string? PlanName { get; init; }
    public int? TimeLeftMinutes { get; init; }
    public string? VmIp { get; init; }
    public string? Error { get; init; }
    public string ClientPath { get; init; } = string.Empty;
    public string? ClientVersion { get; init; }
    public string ClientSha256 { get; init; } = string.Empty;
    public string? ServiceVersion { get; init; }
    public bool? MaintenanceActive { get; init; }
    public NetworkProbeResult? Network { get; init; }
}
