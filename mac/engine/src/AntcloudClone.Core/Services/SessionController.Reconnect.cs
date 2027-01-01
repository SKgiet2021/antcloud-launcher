using System.Net;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public sealed partial class SessionController
{
    private static readonly TimeSpan ReconnectProbeTimeout = TimeSpan.FromSeconds(5);
    private CancellationTokenSource? _offerWatch;
    private int _leftStartWatched;

    private static bool IsOpenOffer(SessionSnapshot s)
        => s is { State: SessionState.Ready, ReconnectOffered: true };

    /// <summary>
    /// The vendor turns a VM off about a minute after its stream ended, so an offer made
    /// within that minute goes stale. Keep asking while the offer is open, and take it
    /// back once the vendor says twice in a row that there is no VM.
    /// </summary>
    private void WatchReconnectOffer()
    {
        var watch = new CancellationTokenSource();
        Interlocked.Exchange(ref _offerWatch, watch)?.Cancel();
        ObserveTaskFault(WatchReconnectOfferAsync(watch.Token));
    }

    private async Task WatchReconnectOfferAsync(CancellationToken ct)
    {
        using var timer = new PeriodicTimer(_options.ReconnectOfferCheckInterval);
        var gone = 0;
        while (true)
        {
            await timer.WaitForNextTickAsync(ct);
            if (!IsOpenOffer(Snapshot))
            {
                return;
            }

            try
            {
                await EnsureFreshAccessTokenAsync(ct);
                await _api.GetVmIpAsync(_accessToken!, ct);
                gone = 0;
            }
            catch (AntcloudApiException ex) when (ex.VmAbsent)
            {
                gone++;
            }
            catch (Exception) when (!ct.IsCancellationRequested)
            {
                // No connection or an expired login says nothing about the VM.
                gone = 0;
            }

            // Not under a connect that has just begun. Should it fail, the next look takes the offer back.
            if (gone >= 2 && TrySetSnapshot(
                    s => IsOpenOffer(s) && Volatile.Read(ref _connectInFlight) == 0,
                    s => s with { State = SessionState.Idle, VmIp = null }))
            {
                _heldSessions.Clear();
                Diagnostic?.Invoke(this, "reconnect offer withdrawn; the VM is off");
                return;
            }
        }
    }

    /// <summary>
    /// The app was closed while a VM was starting. The vendor names no address until that
    /// VM is ready, so one question after login is too early: it would run, and use up
    /// hours, while the app says that the PC is off. Keep asking until it answers, the
    /// user starts something, or the start is too old to still come up.
    /// </summary>
    private void WatchLeftStart()
    {
        if (_heldSessions.Load() is { Starting: true } left &&
            Interlocked.CompareExchange(ref _leftStartWatched, 1, 0) == 0)
        {
            ObserveTaskFault(WatchLeftStartAsync(left));
        }
    }

    private async Task WatchLeftStartAsync(HeldSessionRecord left)
    {
        try
        {
            using var timer = new PeriodicTimer(_options.ReconnectOfferCheckInterval);
            while (Snapshot.State == SessionState.Idle && _heldSessions.Load() == left)
            {
                if (_clock.UtcNow - left.StartedAt > _options.LeftStartLimit)
                {
                    _heldSessions.Clear();
                    return;
                }

                try
                {
                    // Asked without holding up a start: the Start button stays free.
                    await EnsureFreshAccessTokenAsync(CancellationToken.None);
                    var vmIp = await _addressResolver.ResolveAsync(
                        await _api.GetVmIpAsync(_accessToken!, CancellationToken.None),
                        CancellationToken.None);
                    if (IsValidVmAddress(vmIp) &&
                        await OfferReconnectAsync(CancellationToken.None))
                    {
                        Diagnostic?.Invoke(this, "a start from before the restart is ready");
                        return;
                    }
                }
                catch (Exception)
                {
                    // Not ready yet, or no connection. Ask again.
                }

                await timer.WaitForNextTickAsync();
            }
        }
        finally
        {
            Interlocked.Exchange(ref _leftStartWatched, 0);
        }
    }

    /// <summary>
    /// After login, probe the authenticated API for an existing VM that can be
    /// offered as Ready. Never launches, kills, or opens a socket.
    /// </summary>
    public async Task<bool> TryOfferReconnectAsync(CancellationToken ct = default)
    {
        bool renew;
        lock (_gate)
        {
            renew = _snapshot.State == SessionState.Idle && !string.IsNullOrWhiteSpace(_accessToken);
        }

        if (renew)
        {
            await EnsureFreshAccessTokenAsync(ct);
        }

        var offered = await OfferReconnectAsync(ct);
        if (!offered)
        {
            WatchLeftStart();
        }

        return offered;
    }

    private async Task<bool> OfferReconnectAsync(CancellationToken ct)
    {
        string? token;
        PlanSnapshot? plan;
        lock (_gate)
        {
            if (_snapshot.State != SessionState.Idle ||
                string.IsNullOrWhiteSpace(_accessToken) ||
                _plan is null ||
                _client is { HasExited: false } ||
                _socket.IsConnected)
            {
                return false;
            }

            token = _accessToken;
            plan = _plan;
        }

        if (Interlocked.CompareExchange(ref _startInFlight, 1, 0) != 0)
        {
            return false;
        }

        try
        {
            if (!IsReconnectCandidate(token, plan))
            {
                return false;
            }

            using var probe = CancellationTokenSource.CreateLinkedTokenSource(ct);
            probe.CancelAfter(ReconnectProbeTimeout);
            var probeToken = probe.Token;

            var apiConnected = false;
            try
            {
                apiConnected = await _api.CheckConnectionAsync(token!, probeToken);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception)
            {
                Diagnostic?.Invoke(this, "reconnect connection check failed");
            }

            ct.ThrowIfCancellationRequested();

            var recorded = _heldSessions.Load();
            if (!apiConnected && recorded is null)
            {
                return false;
            }

            string apiVmIp;
            try
            {
                apiVmIp = await _api.GetVmIpAsync(token!, probeToken);
            }
            catch (AntcloudApiException ex) when (ex.VmAbsent)
            {
                // A PC still booting has no address yet.
                if (!probeToken.IsCancellationRequested && recorded is { Starting: false } &&
                    IsReconnectCandidate(token, plan) &&
                    _heldSessions.Load() == recorded)
                {
                    _heldSessions.Clear();
                }

                return false;
            }

            ct.ThrowIfCancellationRequested();
            var resolved = await _addressResolver.ResolveAsync(apiVmIp, probeToken);
            ct.ThrowIfCancellationRequested();
            resolved = resolved?.Trim();
            if (!IsValidVmAddress(resolved))
            {
                return false;
            }

            var committed = PublishReconnectOffer(
                resolved!,
                predicate:
                s => s.State == SessionState.Idle &&
                     ReferenceEquals(_accessToken, token) &&
                     ReferenceEquals(_plan, plan) &&
                     _client is not { HasExited: false } &&
                     !_socket.IsConnected);

            return committed;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception)
        {
            Diagnostic?.Invoke(this, "reconnect attempt failed");
            return false;
        }
        finally
        {
            Interlocked.Exchange(ref _startInFlight, 0);
        }
    }

    private bool IsReconnectCandidate(string? token, PlanSnapshot? plan)
    {
        lock (_gate)
        {
            return _snapshot.State == SessionState.Idle &&
                   !string.IsNullOrWhiteSpace(token) &&
                   ReferenceEquals(_accessToken, token) &&
                   ReferenceEquals(_plan, plan) &&
                   _client is not { HasExited: false } &&
                   !_socket.IsConnected;
        }
    }

    private static bool IsValidVmAddress(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return false;
        }

        var candidate = value.Trim();
        return IPAddress.TryParse(candidate, out _) ||
               Uri.CheckHostName(candidate) == UriHostNameType.Dns;
    }

    private static bool VmAddressEquals(string? left, string? right)
    {
        if (string.IsNullOrWhiteSpace(left) || string.IsNullOrWhiteSpace(right))
        {
            return false;
        }

        left = left.Trim();
        right = right.Trim();
        if (string.Equals(left, right, StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        return IPAddress.TryParse(left, out var leftAddress) &&
               IPAddress.TryParse(right, out var rightAddress) &&
               leftAddress.Equals(rightAddress);
    }

}
