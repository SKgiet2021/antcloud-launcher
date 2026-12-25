using System.Net;
using System.Net.NetworkInformation;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Infrastructure.Tailscale;

/// <summary>
/// Finds the VM's extra services (second display, clipboard) through Antcloud Link
/// (tools/antcloud-link) when it is connected: it offers their ports on this PC's own
/// loopback address. Otherwise the lookup goes to <paramref name="fallback"/> as before.
/// The main stream must not use this: Antcloud Link does not carry its ports.
/// </summary>
public sealed class AntcloudLinkLocator(
    ITailscaleLocator fallback,
    string? statusPath = null,
    Func<bool>? isListening = null) : ITailscaleLocator
{
    public const string LinkAddress = "127.0.0.1";
    private const int LinkPort = 47811;

    private readonly string _statusPath = statusPath ?? AntcloudLinkStatus.DefaultPath;
    private readonly Func<bool> _isListening = isListening ?? IsLinkListening;

    private string? _fallbackAnswer;
    private DateTimeOffset _fallbackAskedAt = DateTimeOffset.MinValue;

    /// <summary>
    /// Asking the fallback starts a program, and the clipboard asks every few
    /// seconds for as long as the app runs.
    /// </summary>
    internal TimeSpan FallbackInterval { get; set; } = TimeSpan.FromMinutes(1);

    // The status file outlives a helper that was closed hard, so check the port as well.
    public Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
        => AntcloudLinkStatus.Read(_statusPath).State == AntcloudLinkStatus.Connected && _isListening()
            ? Task.FromResult<string?>(LinkAddress)
            : AskFallbackAsync(hostHints, ct);

    private async Task<string?> AskFallbackAsync(IReadOnlyList<string> hostHints, CancellationToken ct)
    {
        if (DateTimeOffset.UtcNow - _fallbackAskedAt >= FallbackInterval)
        {
            _fallbackAnswer = await fallback.FindPeerIpAsync(hostHints, ct);
            _fallbackAskedAt = DateTimeOffset.UtcNow;
        }

        return _fallbackAnswer;
    }

    private static bool IsLinkListening()
    {
        try
        {
            return IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpListeners()
                .Any(e => e.Port == LinkPort && e.Address.Equals(IPAddress.Loopback));
        }
        catch (NetworkInformationException)
        {
            return false;
        }
    }
}
