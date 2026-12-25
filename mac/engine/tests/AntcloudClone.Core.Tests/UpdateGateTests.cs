using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class UpdateGateTests
{
    [Theory]
    [InlineData("0.017")] // schema-only service bump: must never gate the app
    [InlineData("0.016")]
    [InlineData("0.015")]
    [InlineData("0.17.1")]
    [InlineData("0.17.2")]
    [InlineData(KnownVersions.App)] // the installed launcher baseline itself
    [InlineData("v0.17.2")]
    [InlineData("0.17.2.0")]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData(null)]
    [InlineData("stable")]
    [InlineData("0.17.2-beta")]
    [InlineData("0..17")]
    public void Does_not_require_an_update(string? advertised)
    {
        Assert.False(UpdateGate.IsUpdateRequired(advertised));
    }

    [Theory]
    [InlineData("0.18.0")]
    [InlineData("v1.0.0")]
    [InlineData("1.0")]
    public void Requires_an_update_when_newer_than_the_app_baseline(string advertised)
    {
        Assert.True(UpdateGate.IsUpdateRequired(advertised));
    }

    [Fact]
    public void Baseline_is_the_launcher_version_not_the_api_schema()
    {
        Assert.False(UpdateGate.IsUpdateRequired(KnownVersions.Api));
        Assert.False(UpdateGate.IsUpdateRequired(KnownVersions.App));
        Assert.True(UpdateGate.IsUpdateRequired(KnownVersions.App + ".1"));
    }
}
