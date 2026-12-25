using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Host;

/// <summary>Stands in when the stream window is missing from the app bundle.</summary>
public sealed class MissingClientLauncher : IClientLauncher
{
    public string ClientPath => string.Empty;

    public IClientProcess? TryAttachRunning() => null;

    public void KillRunningClients()
    {
        // No known client path; nothing to reap.
    }

    public Task<IClientProcess> LaunchAsync(
        string vmIp,
        string appName,
        StreamSettings settings,
        int pin,
        bool hidden,
        CancellationToken ct = default)
        => throw new NovaBridgeException("clientMissing", "The Antcloud streaming client was not found.");
}
