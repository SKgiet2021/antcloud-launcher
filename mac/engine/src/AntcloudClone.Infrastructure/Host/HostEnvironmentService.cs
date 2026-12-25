using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Client;

namespace AntcloudClone.Infrastructure.Host;

public sealed class HostEnvironmentService
{
    private readonly IAntcloudApi _api;
    private readonly string? _clientPath;
    private readonly object _gate = new();
    private ClientProbeResult? _clientProbe;

    public HostEnvironmentService(IAntcloudApi api, string? clientPath)
    {
        _api = api ?? throw new ArgumentNullException(nameof(api));
        _clientPath = string.IsNullOrWhiteSpace(clientPath) ? null : clientPath;
    }

    public async Task<string?> GetLatestVersionAsync(CancellationToken ct = default)
        => (await GetServiceVersionAsync(ct))?.Version?.Trim();

    public async Task<ServiceVersion?> GetServiceVersionAsync(CancellationToken ct = default)
    {
        return await _api.GetVersionAsync(ct);
    }

    public async Task<UiEnvironment> GetAsync(string? vmIp = null, CancellationToken ct = default)
    {
        var environment = new UiEnvironment
        {
            Machine = new UiMachine
            {
                Name = "Unknown",
                Region = "India",
                RttMs = 0,
                Ip = string.IsNullOrWhiteSpace(vmIp) ? "—" : vmIp,
                Spec = "Unknown"
            },
            Caps = null,
            LauncherVersion = KnownVersions.App,
            LatestVersion = null,
            UpdateProgress = null,
            Updating = false
        };

        // Asked together, so a slow server costs one wait instead of three.
        var maintenanceAnswer = AnswerOrNull(() => _api.GetMaintenanceAsync(ct));
        var versionAnswer = AnswerOrNull(() => _api.GetVersionAsync(ct));
        var serverTimeAnswer = AnswerOrNull(async () => (await _api.GetRealtimeAsync(ct)).ToString("O"));

        if (await maintenanceAnswer is { } maintenance)
        {
            // `active` and `partialActive` are not mutually exclusive: the vendor
            // sets both while part of a region is down. Treating `active` first
            // turned a partial outage into a full lockout — on 2026-12-05 the
            // REST API stayed up all day while only the realtime socket was
            // gone, yet we blocked every start. Partial wins, and a "full"
            // claim is only trusted when the socket actually refuses.
            environment.Maintenance = maintenance.PartialActive
                ? "partial"
                : maintenance.Active
                    ? "full"
                    : "none";
            environment.MaintenanceMessage = maintenance.Message;
            environment.MaintenanceStartTime = maintenance.StartTime;
            environment.MaintenanceShowOnApp = maintenance.ShowOnApp;
        }

        environment.WindowsTest = (await versionAnswer)?.WindowsTest;
        environment.ServerTime = await serverTimeAnswer;

        var probe = await GetClientProbeAsync(ct);
        if (probe is not null)
        {
            environment.Client = new UiClient
            {
                Version = string.IsNullOrWhiteSpace(probe.FileVersion) ? "Unknown" : probe.FileVersion,
                Path = probe.Path,
                Hash = probe.Sha256
            };
        }

        return environment;
    }

    private static async Task<T?> AnswerOrNull<T>(Func<Task<T>> ask) where T : class
    {
        try
        {
            return await ask();
        }
        catch
        {
            return null;
        }
    }

    private async Task<ClientProbeResult?> GetClientProbeAsync(CancellationToken ct)
    {
        lock (_gate)
        {
            if (_clientProbe is not null)
            {
                return _clientProbe;
            }
        }

        if (_clientPath is null)
        {
            return null;
        }

        try
        {
            var probe = await ClientProbe.InspectAsync(_clientPath, ct);
            lock (_gate)
            {
                _clientProbe = probe;
            }

            return probe;
        }
        catch
        {
            return null;
        }
    }
}
