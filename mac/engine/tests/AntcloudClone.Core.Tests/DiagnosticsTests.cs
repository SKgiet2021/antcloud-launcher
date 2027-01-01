using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class TimeLeftWarningsTests
{
    [Fact]
    public void Warns_on_first_crossing()
    {
        Assert.Equal(15, TimeLeftWarnings.Next(20, 15));
        Assert.Equal(10, TimeLeftWarnings.Next(11, 10));
        Assert.Equal(5, TimeLeftWarnings.Next(6, 5));
        Assert.Equal(1, TimeLeftWarnings.Next(2, 1));
    }

    [Fact]
    public void Does_not_repeat_same_threshold()
    {
        Assert.Null(TimeLeftWarnings.Next(15, 14));
        Assert.Null(TimeLeftWarnings.Next(10, 9));
        Assert.Null(TimeLeftWarnings.Next(1, 0));
    }

    [Theory]
    [InlineData(2, 0)]
    [InlineData(20, -1)]
    [InlineData(null, 0)]
    public void Does_not_warn_when_the_plan_has_ended(int? previous, int current)
    {
        Assert.Null(TimeLeftWarnings.Next(previous, current));
    }

    [Fact]
    public void Warns_when_no_previous_value()
    {
        Assert.Equal(15, TimeLeftWarnings.Next(null, 14));
    }

    [Theory]
    [InlineData(null, 4, 5)]
    [InlineData(20, 9, 10)]
    [InlineData(12, 1, 1)]
    public void Names_the_lowest_threshold_that_was_passed(int? previous, int current, int expected)
    {
        Assert.Equal(expected, TimeLeftWarnings.Next(previous, current));
    }
}

public class NetworkProbeTests
{
    [Fact]
    public void Detects_vpn_and_vm_subnet()
    {
        var adapters = new[]
        {
            new NetworkAdapterInfo("Wi-Fi", "Intel Wi-Fi", true, new[] { "192.168.1.10" }),
            new NetworkAdapterInfo("VPN - VPN Client", "TAP-Windows Adapter V9", true, new[] { "10.250.0.10" })
        };

        var result = NetworkProbe.Inspect(adapters);

        Assert.True(result.HasVpn);
        Assert.True(result.HasAntcloudVpn);
        Assert.Contains("VPN - VPN Client", result.VpnAdapters);
        Assert.Contains("10.250.0.10", result.VmSubnetAddresses);
    }

    [Fact]
    public void Ignores_down_adapters()
    {
        var adapters = new[]
        {
            new NetworkAdapterInfo("VPN", "WireGuard", false, new[] { "10.250.0.10" }),
            new NetworkAdapterInfo("Wi-Fi", "Intel Wi-Fi", true, new[] { "192.168.1.10" })
        };

        Assert.False(NetworkProbe.Inspect(adapters).HasVpn);
    }
}

public class DiagnosticsBuilderTests
{
    [Fact]
    public void Builds_report_from_current_state()
    {
        var snapshot = new SessionSnapshot
        {
            State = SessionState.Streaming,
            VmIp = "203.0.113.143",
            TimeLeftMinutes = 8776
        };
        var plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 8776 };
        var network = new NetworkProbeResult(true, true, new[] { "VPN" }, new[] { "10.250.0.10" });

        var report = DiagnosticsBuilder.Build(
            snapshot,
            plan,
            @"C:\client.exe",
            "6.1.0",
            "abc123",
            "0.015",
            false,
            network,
            new DateTimeOffset(2026, 10, 27, 18, 0, 0, TimeSpan.Zero));

        Assert.Equal(SessionState.Streaming, report.State);
        Assert.Equal("Supultimate", report.PlanName);
        Assert.Equal(8776, report.TimeLeftMinutes);
        Assert.Equal("203.0.113.143", report.VmIp);
        Assert.Equal("6.1.0", report.ClientVersion);
        Assert.Equal("abc123", report.ClientSha256);
        Assert.True(report.Network!.HasVpn);
    }
}
