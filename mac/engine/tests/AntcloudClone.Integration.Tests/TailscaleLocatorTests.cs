using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Integration.Tests;

public class TailscaleLocatorTests
{
    private const string StatusJson = """
    {
      "Self": {
        "HostName": "desktop-sample2",
        "DNSName": "desktop-sample2.tailnet.ts.net.",
        "TailscaleIPs": ["100.64.0.80", "fd7a:115c:a1e0::1"]
      },
      "Peer": {
        "node-1": {
          "HostName": "antcloud-sample1",
          "DNSName": "antcloud-sample1.tailnet.ts.net.",
          "TailscaleIPs": ["100.64.0.66", "fd7a:115c:a1e0::2"],
          "Online": true
        },
        "node-2": {
          "HostName": "laptop",
          "DNSName": "laptop.tailnet.ts.net.",
          "TailscaleIPs": ["100.88.1.2"],
          "Online": false
        }
      }
    }
    """;

    [Fact]
    public void Finds_tailscale_in_its_places_on_a_mac()
    {
        const string app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale";

        Assert.Equal(app, TailscaleLocator.FindOnMac(path => path == app));
        Assert.Equal("/opt/homebrew/bin/tailscale", TailscaleLocator.FindOnMac(path => path != "/usr/local/bin/tailscale"));
        Assert.Null(TailscaleLocator.FindOnMac(_ => false));
    }

    [Fact]
    public void Never_selects_the_devices_of_antcloud_link()
    {
        const string json = """
        {
          "Peer": {
            "a": { "HostName": "antcloud-link-host", "DNSName": "antcloud-link-host.t.ts.net.", "TailscaleIPs": ["100.1.1.1"], "Online": true },
            "b": { "HostName": "antcloud-link-pc", "DNSName": "antcloud-link-pc.t.ts.net.", "TailscaleIPs": ["100.1.1.2"], "Online": true }
          }
        }
        """;

        Assert.Null(TailscaleLocator.SelectPeerIp(json, new[] { "AntCloud-SAMPLE1", "antcloud" }));
    }

    [Fact]
    public void Selects_the_hostname_hint()
    {
        var ip = TailscaleLocator.SelectPeerIp(StatusJson, new[] { "AntCloud-SAMPLE1" });

        Assert.Equal("100.64.0.66", ip);
    }

    [Fact]
    public void Falls_back_to_a_peer_named_after_Antcloud()
    {
        var json = """
        {
          "Peer": {
            "node-1": {
              "HostName": "antcloud-sample1",
              "TailscaleIPs": ["100.64.0.66"],
              "Online": true
            }
          }
        }
        """;

        var ip = TailscaleLocator.SelectPeerIp(json, Array.Empty<string>());

        Assert.Equal("100.64.0.66", ip);
    }

    [Fact]
    public void Never_picks_another_device_because_it_is_the_only_one_online()
    {
        var json = """
        {
          "Peer": {
            "a": { "HostName": "somebodys-phone", "TailscaleIPs": ["100.1.1.1"], "Online": true }
          }
        }
        """;

        Assert.Null(TailscaleLocator.SelectPeerIp(json, new[] { "AntCloud-SAMPLE1" }));
    }

    [Fact]
    public void Returns_null_without_a_matching_peer()
    {
        var json = """
        {
          "Peer": {
            "a": { "HostName": "a", "TailscaleIPs": ["100.1.1.1"], "Online": true },
            "b": { "HostName": "b", "TailscaleIPs": ["100.2.2.2"], "Online": true }
          }
        }
        """;

        Assert.Null(TailscaleLocator.SelectPeerIp(json, Array.Empty<string>()));
    }

    [Fact]
    public void Ignores_invalid_payloads()
    {
        Assert.Null(TailscaleLocator.SelectPeerIp("not json", new[] { "antcloud" }));
        Assert.Null(TailscaleLocator.SelectPeerIp("{}", new[] { "antcloud" }));
    }
}
