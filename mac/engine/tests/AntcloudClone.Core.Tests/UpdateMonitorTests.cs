using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class UpdateMonitorTests
{
    [Fact]
    public void Matches_known_service_and_client()
    {
        var result = UpdateMonitor.Evaluate("0.015", "0.015", "6.1.0", "6.1.0", true);

        Assert.Equal(UpdateCompatibility.Current, result.Compatibility);
    }

    [Fact]
    public void Detects_service_update()
    {
        var result = UpdateMonitor.Evaluate("0.016", "0.015", "6.1.0", "6.1.0", true);

        Assert.Equal(UpdateCompatibility.ServiceChanged, result.Compatibility);
        Assert.Contains("service", result.Message, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Detects_client_update_by_version_or_hash()
    {
        Assert.Equal(UpdateCompatibility.ClientChanged, UpdateMonitor.Evaluate("0.015", "0.015", "6.2.0", "6.1.0", true).Compatibility);
        Assert.Equal(UpdateCompatibility.ClientChanged, UpdateMonitor.Evaluate("0.015", "0.015", "6.1.0", "6.1.0", false).Compatibility);
    }

    [Fact]
    public void Detects_both_updates_as_breaking()
    {
        var result = UpdateMonitor.Evaluate("0.016", "0.015", "6.2.0", "6.1.0", true);

        Assert.Equal(UpdateCompatibility.Breaking, result.Compatibility);
    }

    [Fact]
    public void Returns_unknown_when_inputs_missing()
    {
        Assert.Equal(UpdateCompatibility.Unknown, UpdateMonitor.Evaluate(null, "0.015", "6.1.0", "6.1.0", true).Compatibility);
        Assert.Equal(UpdateCompatibility.Unknown, UpdateMonitor.Evaluate("0.015", "0.015", null, "6.1.0", true).Compatibility);
    }

    [Theory]
    [InlineData("0.015", "0.016", -1)]
    [InlineData("1.1.6", "1.1.10", -1)]
    [InlineData("6.1.0", "6.1.0", 0)]
    [InlineData("6.2.0", "6.1.0", 1)]
    public void Compares_versions_numerically(string left, string right, int expectedSign)
    {
        Assert.Equal(expectedSign, Math.Sign(ServiceVersionComparer.Compare(left, right)));
    }
}
