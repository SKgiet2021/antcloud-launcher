using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

/// <summary>
/// Owns the optional second-display stream. It is deliberately independent of
/// the main <see cref="SessionController"/>: the second client is a separate
/// process/window, and ending it must stop the Apollo app (not just pause it)
/// so the virtual monitor detaches.
/// </summary>
public sealed class SecondDisplayController : IDisposable, ISecondDisplay
{
    private readonly ITailscaleLocator _locator;
    private readonly IMoonlightHostStore _hostStore;
    private readonly IClientLauncher _launcher;
    private readonly IApolloControl _apollo;
    private readonly IClock _clock;
    private readonly SecondDisplayOptions _options;
    private readonly object _gate = new();
    private readonly CancellationTokenSource _lifetime = new();

    private IClientProcess? _client;
    private MoonlightHostTarget? _target;
    private string? _address;
    private SecondDisplayStatus _status = SecondDisplayStatus.Idle;
    private bool _starting;
    private bool _stopping;

    public SecondDisplayController(
        ITailscaleLocator locator,
        IMoonlightHostStore hostStore,
        IClientLauncher launcher,
        IApolloControl apollo,
        IClock clock,
        SecondDisplayOptions? options = null)
    {
        _locator = locator ?? throw new ArgumentNullException(nameof(locator));
        _hostStore = hostStore ?? throw new ArgumentNullException(nameof(hostStore));
        _launcher = launcher ?? throw new ArgumentNullException(nameof(launcher));
        _apollo = apollo ?? throw new ArgumentNullException(nameof(apollo));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _options = options ?? new SecondDisplayOptions();
    }

    public event EventHandler<SecondDisplayStatus>? Changed;

    public SecondDisplayStatus Status
    {
        get
        {
            lock (_gate)
            {
                return _status;
            }
        }
    }

    public async Task<SecondDisplayStatus> StartAsync(StreamSettings settings, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(settings);

        lock (_gate)
        {
            if (_client is { HasExited: false })
            {
                return _status;
            }

            if (_starting || _stopping)
            {
                return _status;
            }

            _starting = true;
        }

        try
        {
            var address = await _locator.FindPeerIpAsync(_options.TailscaleHostHints, ct);
            if (string.IsNullOrWhiteSpace(address))
            {
                return SetError("The link to the Virtual PC is not ready. It connects about 30 seconds after the stream starts.");
            }

            var target = _hostStore.EnsureHost(_options.HostName, address, _options.HttpPort, out var hostError);
            if (target is null)
            {
                return SetError(hostError ?? "The Apollo host entry is not ready.");
            }

            // The second display is a window on the PC. Tailscale's 1280-byte
            // MTU needs a smaller video packet size than the default.
            // One physical mouse: absolute mode keeps the PC cursor usable at the
            // window edges instead of capturing it as relative game input. The
            // client also refuses to pointer-lock absolute streams, so the cursor
            // can reach the other stream window even when that one is fullscreen.
            var secondSettings = settings with
            {
                PacketSize = _options.PacketSize,
                DisplayMode = _options.DisplayMode,
                AbsoluteMouse = true,
                QuitAfter = false,
                AutoPair = false
            };

            var client = await _launcher.LaunchAsync(
                _options.HostName, _options.AppName, secondSettings, _options.Pin, hidden: false, ct);

            lock (_gate)
            {
                if (_stopping)
                {
                    try
                    {
                        client.Kill();
                    }
                    catch
                    {
                        // The process may already be gone.
                    }

                    return _status;
                }

                _client = client;
                _target = target;
                _address = address;
                _status = new SecondDisplayStatus
                {
                    Running = true,
                    Pid = client.Id,
                    Address = address
                };
            }

            _ = MonitorAsync(client, target, address);
            Raise();
            return Status;
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            return SetError(ex.Message);
        }
        finally
        {
            lock (_gate)
            {
                _starting = false;
            }
        }
    }

    public async Task<SecondDisplayStatus> StopAsync(CancellationToken ct = default)
    {
        IClientProcess? client;
        MoonlightHostTarget? target;
        string? address;

        lock (_gate)
        {
            if (_stopping)
            {
                return _status;
            }

            _stopping = true;
            client = _client;
            target = _target;
            address = _address;
        }

        try
        {
            if (client is { HasExited: false })
            {
                try
                {
                    await client.RequestQuitAsync(ct);
                }
                catch
                {
                    // Fall through to the exit wait / kill.
                }

                try
                {
                    var exitTask = client.WaitForExitAsync(ct);
                    if (!exitTask.IsCompleted)
                    {
                        var timeoutTask = _clock.DelayAsync(TimeSpan.FromSeconds(3), ct);
                        if (await Task.WhenAny(exitTask, timeoutTask) == timeoutTask)
                        {
                            try
                            {
                                client.Kill();
                            }
                            catch
                            {
                                // The process may already be gone.
                            }
                        }
                        else
                        {
                            await exitTask;
                        }
                    }
                    else
                    {
                        await exitTask;
                    }
                }
                catch
                {
                    try
                    {
                        client.Kill();
                    }
                    catch
                    {
                        // The process may already be gone.
                    }
                }
            }

            // A closed client leaves the app Paused; /cancel terminates it and
            // detaches the virtual monitor.
            var detached = true;
            if (target is not null)
            {
                try
                {
                    detached = await _apollo.StopAppAsync(target, _options.HttpsPort, ct);
                }
                catch
                {
                    // Stopping must still finish; the status reports it.
                    detached = false;
                }
            }

            lock (_gate)
            {
                _client = null;
                _target = null;
                _address = null;
                _status = new SecondDisplayStatus
                {
                    Running = false,
                    Error = detached ? null : "The second display closed, but the PC did not confirm removing its screen."
                };
            }

            Raise();
            return Status;
        }
        finally
        {
            lock (_gate)
            {
                _stopping = false;
            }
        }
    }

    private async Task MonitorAsync(IClientProcess client, MoonlightHostTarget target, string address)
    {
        try
        {
            await client.WaitForExitAsync(_lifetime.Token);
        }
        catch
        {
            // Cancellation from Dispose, or the process handle went away.
        }

        bool intentional;
        lock (_gate)
        {
            intentional = _stopping || !ReferenceEquals(_client, client);
        }

        if (intentional)
        {
            return;
        }

        // The user closed the window or the client crashed: stop the app so it
        // does not stay Paused and hold the virtual display open.
        var detached = true;
        try
        {
            detached = await _apollo.StopAppAsync(target, _options.HttpsPort, CancellationToken.None);
        }
        catch
        {
            // Best effort; the status below still reports the exit.
            detached = false;
        }

        lock (_gate)
        {
            if (ReferenceEquals(_client, client))
            {
                _client = null;
                _target = null;
                _address = null;
                _status = new SecondDisplayStatus
                {
                    Running = false,
                    Address = address,
                    Error = detached
                        ? "The second display window closed."
                        : "The second display closed, but the PC did not confirm removing its screen."
                };
            }
        }

        Raise();
    }

    private SecondDisplayStatus SetError(string message)
    {
        lock (_gate)
        {
            _status = new SecondDisplayStatus
            {
                Running = _client is { HasExited: false },
                Pid = _client is { HasExited: false } ? _client.Id : null,
                Address = _address,
                Error = message
            };
        }

        Raise();
        return Status;
    }

    private void Raise()
    {
        Changed?.Invoke(this, Status);
    }

    public void Dispose()
    {
        try
        {
            _lifetime.Cancel();
        }
        catch
        {
            // Ignore cancellation failures during teardown.
        }

        IClientProcess? client;
        lock (_gate)
        {
            client = _client;
            _client = null;
            _target = null;
        }

        if (client is { HasExited: false })
        {
            try
            {
                client.Kill();
            }
            catch
            {
                // Best effort.
            }
        }

        _lifetime.Dispose();
    }
}
