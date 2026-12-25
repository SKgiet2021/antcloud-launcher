using System.Diagnostics;
using System.Text.Json;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Infrastructure.Tailscale;

/// <summary>
/// Reads `tailscale status --json` and picks the VM peer. Tailscale must be
/// signed in on both machines; no cloud console access is required because
/// the VM initiates the WireGuard tunnel outbound.
/// </summary>
public sealed class TailscaleLocator : ITailscaleLocator
{
    private readonly string? _executable;

    public TailscaleLocator(string? executable = null)
    {
        _executable = executable;
    }

    public async Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
    {
        var executable = ResolveExecutable();
        if (executable is null)
        {
            return null;
        }

        try
        {
            var startInfo = new ProcessStartInfo(executable, "status --json")
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            // The Mac app and its command line are one program; this asks for the latter.
            startInfo.Environment["TAILSCALE_BE_CLI"] = "1";

            using var process = Process.Start(startInfo);
            if (process is null)
            {
                return null;
            }

            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(TimeSpan.FromSeconds(6));
            try
            {
                var json = await process.StandardOutput.ReadToEndAsync(timeout.Token);
                await process.WaitForExitAsync(timeout.Token);
                return SelectPeerIp(json, hostHints);
            }
            catch
            {
                try
                {
                    process.Kill(entireProcessTree: true);
                }
                catch
                {
                    // Best effort.
                }

                return null;
            }
        }
        catch
        {
            return null;
        }
    }

    private string? ResolveExecutable()
    {
        if (!string.IsNullOrWhiteSpace(_executable) && File.Exists(_executable))
        {
            return _executable;
        }

#if DEBUG
        var overridePath = Environment.GetEnvironmentVariable("ANTCLOUD_TAILSCALE_EXE");
        if (!string.IsNullOrWhiteSpace(overridePath) && File.Exists(overridePath))
        {
            return overridePath;
        }
#endif

        if (OperatingSystem.IsMacOS())
        {
            return FindOnMac(File.Exists);
        }

        foreach (var programFiles in new[]
                 {
                     Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                     Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86)
                 })
        {
            if (string.IsNullOrWhiteSpace(programFiles))
            {
                continue;
            }

            var candidate = Path.Combine(programFiles, "Tailscale", "tailscale.exe");
            if (File.Exists(candidate))
            {
                return candidate;
            }
        }

        return null;
    }

    /// <summary>An app started from the Dock has no PATH to look in.</summary>
    internal static string? FindOnMac(Func<string, bool> exists)
        => new[]
        {
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        }.FirstOrDefault(exists);

    /// <summary>
    /// Selects the VM's IPv4 address from a `tailscale status --json` payload.
    /// Hints win (hostname or DNS name), then any online peer whose name contains
    /// "antcloud". A device that is merely the only one online is somebody's phone
    /// or other computer, never a guess worth connecting to.
    /// </summary>
    public static string? SelectPeerIp(string json, IReadOnlyList<string> hostHints)
    {
        if (string.IsNullOrWhiteSpace(json))
        {
            return null;
        }

        try
        {
            using var document = JsonDocument.Parse(json);
            if (!document.RootElement.TryGetProperty("Peer", out var peers) ||
                peers.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            string? hinted = null;
            string? antcloud = null;

            foreach (var property in peers.EnumerateObject())
            {
                var peer = property.Value;
                if (peer.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                var hostName = GetString(peer, "HostName") ?? string.Empty;
                var dnsName = GetString(peer, "DNSName") ?? string.Empty;

                // Antcloud Link's own devices contain "antcloud" too, but they carry only
                // the second display and clipboard, never the main stream.
                if (hostName.StartsWith("antcloud-link-", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                var online = peer.TryGetProperty("Online", out var onlineValue) &&
                             onlineValue.ValueKind == JsonValueKind.True;
                var ip = FirstIpv4(peer);
                if (ip is null)
                {
                    continue;
                }

                if (MatchesHint(hostName, dnsName, hostHints))
                {
                    if (online)
                    {
                        return ip;
                    }

                    hinted ??= ip;
                }

                if (online && hostName.Contains("antcloud", StringComparison.OrdinalIgnoreCase))
                {
                    antcloud ??= ip;
                }
            }

            return hinted ?? antcloud;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static bool MatchesHint(string hostName, string dnsName, IReadOnlyList<string> hints)
    {
        foreach (var hint in hints)
        {
            if (string.IsNullOrWhiteSpace(hint))
            {
                continue;
            }

            var trimmed = hint.Trim();
            if (hostName.Equals(trimmed, StringComparison.OrdinalIgnoreCase) ||
                dnsName.StartsWith(trimmed + ".", StringComparison.OrdinalIgnoreCase) ||
                dnsName.Equals(trimmed, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }

        return false;
    }

    private static string? FirstIpv4(JsonElement peer)
    {
        if (!peer.TryGetProperty("TailscaleIPs", out var addresses) ||
            addresses.ValueKind != JsonValueKind.Array)
        {
            return null;
        }

        foreach (var address in addresses.EnumerateArray())
        {
            if (address.ValueKind != JsonValueKind.String)
            {
                continue;
            }

            var value = address.GetString();
            if (!string.IsNullOrWhiteSpace(value) && !value.Contains(':'))
            {
                return value;
            }
        }

        return null;
    }

    private static string? GetString(JsonElement element, string name)
        => element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;
}
