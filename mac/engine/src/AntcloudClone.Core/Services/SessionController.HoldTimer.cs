using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public sealed partial class SessionController
{
    private const int MaxHoldTimerMinutes = 1440;
    private CancellationTokenSource? _holdStopCts;
    private long _holdStopGeneration;
    private DateTimeOffset? _holdStopAt;
    private string? _holdStopVmIp;
    private bool _holdStopInProgress;
    private bool _holdShutdown;

    public DateTimeOffset? HoldStopAt
    {
        get
        {
            lock (_gate)
            {
                return _holdStopAt;
            }
        }
    }

    public void SetHoldTimer(int minutes)
    {
        if (minutes < 0 || minutes > MaxHoldTimerMinutes)
        {
            throw new ArgumentOutOfRangeException(
                nameof(minutes), minutes, "Hold timer must be between 0 and 1440 minutes.");
        }

        if (minutes == 0)
        {
            CancelHoldTimer();
            return;
        }

        CancellationTokenSource? previous;
        CancellationTokenSource? next = null;
        long generation = 0;
        var stopAt = default(DateTimeOffset);
        lock (_gate)
        {
            previous = ClearHoldTimerLocked();
            if (_snapshot.State == SessionState.KeepAlive &&
                !_holdStopInProgress &&
                !_holdShutdown &&
                !_stopping &&
                Volatile.Read(ref _connectInFlight) == 0 &&
                Volatile.Read(ref _startInFlight) == 0)
            {
                generation = ++_holdStopGeneration;
                stopAt = _clock.UtcNow + TimeSpan.FromMinutes(minutes);
                next = new CancellationTokenSource();
                _holdStopCts = next;
                _holdStopAt = stopAt;
                _holdStopVmIp = _snapshot.VmIp;
            }
        }

        CancelQuietly(previous);
        if (next is not null)
        {
            var timerCts = next;
            _ = Task.Run(() => RunHoldTimerAsync(timerCts, generation, stopAt));
        }
    }

    /// <summary>The PC stays kept on after all, so it still has to go off when the user said.</summary>
    private void RestoreHoldTimer(DateTimeOffset? stopAt)
    {
        // A new time set meanwhile is the newer wish.
        if (stopAt is { } at && HoldStopAt is null)
        {
            SetHoldTimer(Math.Clamp((int)Math.Ceiling((at - _clock.UtcNow).TotalMinutes), 1, MaxHoldTimerMinutes));
        }
    }

    private void CancelHoldTimer()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            cts = ClearHoldTimerLocked();
        }

        CancelQuietly(cts);
    }

    private void CancelHoldTimerForShutdown()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            _holdShutdown = true;
            cts = ClearHoldTimerLocked();
        }

        CancelQuietly(cts);
    }

    private bool TryCancelHoldTimerForActivity()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            if (_holdStopInProgress)
            {
                return false;
            }

            cts = ClearHoldTimerLocked();
        }

        CancelQuietly(cts);
        return true;
    }

    private CancellationTokenSource? OnSnapshotUpdatedLocked(
        SessionSnapshot previous,
        SessionSnapshot current)
    {
        if (_holdStopCts is null)
        {
            return null;
        }

        if (string.IsNullOrWhiteSpace(_holdStopVmIp))
        {
            // The PC can be kept on before its address is known. Learning it is no change.
            _holdStopVmIp = current.VmIp;
        }

        var stillHeld = previous.State == SessionState.KeepAlive &&
                        current.State == SessionState.KeepAlive &&
                        SameHoldVm(_holdStopVmIp, current.VmIp);
        return stillHeld ? null : ClearHoldTimerLocked();
    }

    private CancellationTokenSource? ClearHoldTimerLocked()
    {
        _holdStopGeneration++;
        _holdStopAt = null;
        _holdStopVmIp = null;
        var cts = _holdStopCts;
        _holdStopCts = null;
        return cts;
    }

    private static void CancelQuietly(CancellationTokenSource? cts)
    {
        if (cts is null)
        {
            return;
        }

        try
        {
            cts.Cancel();
        }
        catch
        {
            // Its owner may already have completed and disposed it.
        }
    }

    private async Task RunHoldTimerAsync(
        CancellationTokenSource cts,
        long generation,
        DateTimeOffset stopAt)
    {
        try
        {
            try
            {
                while (true)
                {
                    var remaining = stopAt - _clock.UtcNow;
                    if (remaining <= TimeSpan.Zero)
                    {
                        break;
                    }

                    await _clock.DelayAsync(remaining, cts.Token).ConfigureAwait(false);
                }

                cts.Token.ThrowIfCancellationRequested();
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception ex)
            {
                lock (_gate)
                {
                    if (ReferenceEquals(_holdStopCts, cts))
                    {
                        ClearHoldTimerLocked();
                    }
                }

                try
                {
                    Diagnostic?.Invoke(this, "keepalive auto-stop timer failed: " + ex.Message);
                }
                catch
                {
                }

                return;
            }

            var shouldStop = false;
            string? vmIp;
            lock (_gate)
            {
                if (generation != _holdStopGeneration || !ReferenceEquals(_holdStopCts, cts))
                {
                    return;
                }

                vmIp = _holdStopVmIp;
                ClearHoldTimerLocked();
                if (!_holdShutdown &&
                    !_holdStopInProgress &&
                    !_stopping &&
                    Volatile.Read(ref _connectInFlight) == 0 &&
                    Volatile.Read(ref _startInFlight) == 0 &&
                    _snapshot.State == SessionState.KeepAlive &&
                    SameHoldVm(vmIp, _snapshot.VmIp))
                {
                    _holdStopInProgress = true;
                    shouldStop = true;
                }
            }

            if (!shouldStop)
            {
                return;
            }

            try
            {
                try
                {
                    Diagnostic?.Invoke(this, "keepalive auto-stop timer expired");
                }
                catch
                {
                }

                var stillValid = false;
                lock (_gate)
                {
                    stillValid = !_holdShutdown &&
                                 !_stopping &&
                                 Volatile.Read(ref _connectInFlight) == 0 &&
                                 Volatile.Read(ref _startInFlight) == 0 &&
                                 _snapshot.State == SessionState.KeepAlive &&
                                 SameHoldVm(vmIp, _snapshot.VmIp);
                }

                if (!stillValid)
                {
                    return;
                }

                try
                {
                    await StopAsync(CancellationToken.None).ConfigureAwait(false);
                }
                catch (Exception ex)
                {
                    try
                    {
                        Diagnostic?.Invoke(this, "keepalive auto-stop failed: " + ex.Message);
                    }
                    catch
                    {
                    }
                }
            }
            finally
            {
                lock (_gate)
                {
                    _holdStopInProgress = false;
                }
            }
        }
        finally
        {
            cts.Dispose();
        }
    }

    private static bool SameHoldVm(string? expected, string? current)
    {
        var left = expected?.Trim();
        var right = current?.Trim();
        if (string.IsNullOrEmpty(left) || string.IsNullOrEmpty(right))
        {
            return string.IsNullOrEmpty(left) && string.IsNullOrEmpty(right);
        }

        return VmAddressEquals(left, right);
    }
}
