using AntcloudClone.Core.Contracts;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Integration.Tests;

public class TailscaleVmAddressResolverTests
{
    private sealed class FakeLocator : ITailscaleLocator
    {
        public string? Ip { get; set; } = "100.64.0.66";
        public int Calls { get; private set; }

        public Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
        {
            Calls++;
            return Task.FromResult(Ip);
        }
    }

    [Theory]
    [InlineData("203.0.113.174", true)]
    [InlineData("100.64.0.66", true)]
    [InlineData("2606:4700:4700::1111", true)]
    [InlineData("antcloud-sample1.example", true)]
    [InlineData("203.0.113.fe80::1234:5678:9abc:def0%7", false)]
    [InlineData("fe80::1%7", false)]
    [InlineData("999.1.1.1", false)]
    [InlineData("169.254.10.20", false)]
    [InlineData("127.0.0.1", false)]
    [InlineData("0.0.0.0", false)]
    [InlineData("255.255.255.255", false)]
    [InlineData("apollo2", false)]
    [InlineData("", false)]
    [InlineData(null, false)]
    public void IsUsable_accepts_routable_addresses_and_rejects_malformed(string? value, bool expected)
    {
        Assert.Equal(expected, TailscaleVmAddressResolver.IsUsable(value));
    }

    [Fact]
    public async Task A_valid_api_address_is_returned_without_touching_tailscale()
    {
        var locator = new FakeLocator();
        var resolver = new TailscaleVmAddressResolver(locator);

        var resolved = await resolver.ResolveAsync("203.0.113.174");

        Assert.Equal("203.0.113.174", resolved);
        Assert.Equal(0, locator.Calls);
    }

    [Fact]
    public async Task A_malformed_api_address_falls_back_to_the_tailscale_peer()
    {
        var locator = new FakeLocator { Ip = "100.64.0.66" };
        var resolver = new TailscaleVmAddressResolver(locator);

        var resolved = await resolver.ResolveAsync("203.0.113.fe80::1234:5678:9abc:def0%7");

        Assert.Equal("100.64.0.66", resolved);
        Assert.Equal(1, locator.Calls);
    }

    [Fact]
    public async Task A_malformed_address_is_never_dialled()
    {
        var locator = new FakeLocator { Ip = null };
        var resolver = new TailscaleVmAddressResolver(locator);
        const string malformed = "203.0.113.fe80::1234:5678:9abc:def0%7";

        var resolved = await resolver.ResolveAsync(malformed);

        Assert.Null(resolved);
    }
}
