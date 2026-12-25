using AntcloudClone.Core.Contracts;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Integration.Tests;

public sealed class AntcloudLinkLocatorTests : IDisposable
{
    private readonly string _path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());

    public void Dispose() => File.Delete(_path);

    private sealed class Fallback : ITailscaleLocator
    {
        public Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
            => Task.FromResult<string?>("100.64.0.9");
    }

    private sealed class CountingLocator : ITailscaleLocator
    {
        public int Calls { get; private set; }

        public Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
            => Task.FromResult<string?>("100.64.0." + ++Calls);
    }

    [Fact]
    public async Task The_fallback_starts_a_program_so_it_is_not_asked_every_time()
    {
        var fallback = new CountingLocator();
        var locator = new AntcloudLinkLocator(fallback, Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N")), () => false);

        Assert.Equal("100.64.0.1", await locator.FindPeerIpAsync([]));
        Assert.Equal("100.64.0.1", await locator.FindPeerIpAsync([]));
        Assert.Equal(1, fallback.Calls);

        locator.FallbackInterval = TimeSpan.Zero;
        Assert.Equal("100.64.0.2", await locator.FindPeerIpAsync([]));
    }

    [Theory]
    [InlineData("""{ "state": "connected", "peer": "antcloud-link-host", "direct": true }""", true, "127.0.0.1")]
    [InlineData("""{ "state": "connected" }""", false, "100.64.0.9")] // closed hard: the file is stale
    [InlineData("""{ "state": "waiting" }""", true, "100.64.0.9")]
    [InlineData("""{ "state": 5 }""", true, "100.64.0.9")]
    [InlineData("not json", true, "100.64.0.9")]
    [InlineData("[]", true, "100.64.0.9")]
    [InlineData(null, true, "100.64.0.9")] // not installed
    public async Task Uses_the_link_only_while_it_is_connected(string? status, bool listening, string expected)
    {
        if (status is not null)
        {
            await File.WriteAllTextAsync(_path, status);
        }

        var locator = new AntcloudLinkLocator(new Fallback(), _path, () => listening);

        Assert.Equal(expected, await locator.FindPeerIpAsync(new[] { "antcloud" }));
    }
}
