using System.Globalization;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

/// <summary>
/// Auto quality: lowers the bitrate for this stream by reopening the stream
/// window with a lower --bitrate. The user's own setting is never changed, so
/// the next start or connect uses it again.
/// </summary>
public sealed partial class SessionController
{
    private readonly object _qualityGate = new();
    private AutoQualityPolicy _quality = new();
    private int _qualitySwapInFlight;
    private int _qualityClientExited;
    private int _qualityHideAsked;
    private StreamQualityState? _qualityPublished;

    public event EventHandler<StreamQualityState>? QualityChanged;
    public event EventHandler? LowerQualityRequested;
    /// <summary>The stream window was replaced while the state stayed Streaming.</summary>
    public event EventHandler? StreamReopened;

    /// <summary>How many times one lowered stream is tried before the lost-connection state.</summary>
    private const int QualityOpenAttempts = 2;

    public static class QualityText
    {
        public const string Lowering = "Lowering the picture quality. The stream opens again in a few seconds.";
        public const string Recording = "Lowering the picture quality stops the recording. Stop recording first.";
        public const string RecordingSkipped = "Recording is on, so the picture was not lowered.";
        public const string Lowest = "The picture quality is already as low as it goes.";
        public const string Cooling = "Please wait a few minutes before lowering again.";

        public static string Offer(string key) =>
            $"The connection is weak. Lower the picture quality: {key}.";

        public static string Lowered(int kbps) =>
            $"Picture quality lowered to {Bitrate(kbps)}.";

        public static string Bitrate(int kbps) => kbps >= 10000
            ? (kbps / 1000.0).ToString("0.0", CultureInfo.InvariantCulture) + " Mbps"
            : kbps.ToString(CultureInfo.InvariantCulture) + " kbps";
    }

    public StreamQualityState QualityState
    {
        get
        {
            lock (_qualityGate)
            {
                return SnapshotQuality();
            }
        }
    }

    /// <summary>Recording is on; the offer stays a question, never a button.</summary>
    public void SetRecordingActive(bool active)
    {
        bool changed;
        lock (_qualityGate)
        {
            var before = _quality.Recording;
            _quality.SetRecording(active);
            changed = before != _quality.Recording;
        }

        if (changed)
        {
            PublishQuality();
        }
    }

    /// <summary>Offer button, key, or automatic: lower the picture for this stream.</summary>
    public async Task<StreamQualityState> LowerQualityAsync(CancellationToken ct = default)
    {
        if (Snapshot.State != SessionState.Streaming)
        {
            throw new InvalidOperationException("Start a stream first.");
        }

        QualityDecision decision;
        lock (_qualityGate)
        {
            decision = _quality.RequestLower(_clock.UtcNow);
        }

        PublishQuality();

        switch (decision.Outcome)
        {
            case QualityOutcome.BlockedRecording:
                _ = ShowStreamNoteAsync(QualityText.Recording);
                break;
            case QualityOutcome.BlockedCooling:
                _ = ShowStreamNoteAsync(QualityText.Cooling);
                break;
            case QualityOutcome.Lowest:
                _ = ShowStreamNoteAsync(QualityText.Lowest);
                break;
            case QualityOutcome.Lower when decision.BitrateKbps is { } kbps:
                ObserveTaskFault(BeginQualityChangeAsync(kbps, CancellationToken.None));
                break;
        }

        return QualityState;
    }

    /// <summary>"Keep it as it is": no more offers during this stream.</summary>
    public StreamQualityState DeclineQualityOffer()
    {
        lock (_qualityGate)
        {
            _quality.Decline();
        }

        PublishQuality();
        return QualityState;
    }

    private StreamQualityState SnapshotQuality() => new()
    {
        Offer = _quality.Offer,
        Lowered = _quality.LoweredKbps is not null,
        BitrateKbps = _quality.LoweredKbps,
        CeilingKbps = _quality.CeilingKbps,
        Recording = _quality.Recording
    };

    private void PublishQuality()
    {
        StreamQualityState state;
        lock (_qualityGate)
        {
            state = SnapshotQuality();
        }

        if (_qualityPublished == state)
        {
            return;
        }

        _qualityPublished = state;
        QualityChanged?.Invoke(this, state);
    }

    /// <summary>A new stream starts fresh; a stream that ends forgets its lowered bitrate.</summary>
    private void OnQualitySnapshotChanged(SessionSnapshot previous, SessionSnapshot next)
    {
        var began = previous.State != SessionState.Streaming && next.State == SessionState.Streaming;
        var ended = previous.State == SessionState.Streaming && next.State != SessionState.Streaming;
        if (!began && !ended)
        {
            return;
        }

        lock (_qualityGate)
        {
            if (ended)
            {
                _quality.EndStream();
            }
            else
            {
                _quality.BeginStream(_clock.UtcNow, _settings.BitrateKbps, _settings.AutoQuality);
            }
        }

        PublishQuality();
    }

    /// <summary>One second's loss numbers, merged with the connection status.</summary>
    private void ObserveAutoQuality(StreamStatus status)
    {
        if (Snapshot.State != SessionState.Streaming)
        {
            return;
        }

        QualityDecision decision;
        bool auto;
        lock (_qualityGate)
        {
            decision = _quality.Observe(status, _clock.UtcNow);
            auto = _quality.AutoQuality;
        }

        PublishQuality();

        switch (decision.Outcome)
        {
            case QualityOutcome.Offer:
                _ = ShowStreamNoteAsync(QualityText.Offer(_options.QualityKeyLabel));
                break;
            case QualityOutcome.BlockedRecording:
                _ = ShowStreamNoteAsync(QualityText.RecordingSkipped);
                break;
            case QualityOutcome.Lowest:
                if (auto)
                {
                    _ = ShowStreamNoteAsync(QualityText.Lowest);
                }

                break;
            case QualityOutcome.Lower when decision.BitrateKbps is { } kbps:
                ObserveTaskFault(BeginQualityChangeAsync(kbps, CancellationToken.None));
                break;
        }
    }

    private async Task BeginQualityChangeAsync(int bitrateKbps, CancellationToken ct)
    {
        if (Interlocked.CompareExchange(ref _qualitySwapInFlight, 1, 0) != 0)
        {
            _ = ShowStreamNoteAsync(QualityText.Cooling);
            return;
        }

        await ChangeQualityAsync(bitrateKbps, ct);

        // A new window that closed while the change was still running told only the
        // change. Its end is handled here, like that of any other stream.
        if (Interlocked.Exchange(ref _qualityClientExited, 0) != 0)
        {
            await HandleExitAfterQualityChangeAsync();
        }

        if (Interlocked.Exchange(ref _qualityHideAsked, 0) != 0 && Snapshot.State == SessionState.Streaming)
        {
            await RequestKeepAliveHideAsync();
        }
    }

    private async Task ChangeQualityAsync(int bitrateKbps, CancellationToken ct)
    {
        using var attempt = CancellationTokenSource.CreateLinkedTokenSource(ct);
        lock (_gate)
        {
            _connectAttempt = attempt;
        }

        var token = attempt.Token;
        try
        {
            _ = ShowStreamNoteAsync(QualityText.Lowering);
            try
            {
                await _clock.DelayAsync(_options.QualityNoteLead, token);
            }
            catch (OperationCanceledException)
            {
                return;
            }

            lock (_gate)
            {
                if (_client is null or { HasExited: true })
                {
                    // The owner closed the stream while the notice was up: do not open it again.
                    return;
                }
            }

            if (Volatile.Read(ref _qualityHideAsked) != 0)
            {
                // Hidden during the notice: that is what happens, without a new window first.
                lock (_qualityGate)
                {
                    _quality.TakeBackLower();
                }

                PublishQuality();
                return;
            }

            if (RecordingStartedMeanwhile())
            {
                _ = ShowStreamNoteAsync(QualityText.RecordingSkipped);
                return;
            }

            await ReconnectStreamWithBitrateAsync(bitrateKbps, token);
        }
        catch (OperationCanceledException)
        {
            // Stopped or shut down: nothing more to reopen.
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "quality change failed: " + ex.Message);
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_connectAttempt, attempt))
                {
                    _connectAttempt = null;
                }
            }

            Interlocked.Exchange(ref _qualitySwapInFlight, 0);
        }
    }

    /// <summary>Recording began while the notice was up: it wins, and the picture stays as it is.</summary>
    private bool RecordingStartedMeanwhile()
    {
        lock (_qualityGate)
        {
            if (!_quality.Recording)
            {
                return false;
            }

            _quality.TakeBackLower();
        }

        PublishQuality();
        return true;
    }

    private async Task HandleExitAfterQualityChangeAsync()
    {
        lock (_gate)
        {
            if (_stopping || _holdShutdown || _client is { HasExited: false })
            {
                return;
            }
        }

        if (Snapshot.State != SessionState.Streaming)
        {
            return;
        }

        Diagnostic?.Invoke(this, "client exited during a quality change");
        await ParkInKeepAliveAfterClientExitAsync();
    }

    private StreamSettings SocketRetrySettings(bool forStream)
    {
        var state = Snapshot.State;
        if (state != SessionState.Streaming)
        {
            return forStream && state == SessionState.KeepAlive ? HeldProfile() : _settings;
        }

        lock (_qualityGate)
        {
            return _quality.LoweredKbps is { } rate ? _settings with { BitrateKbps = rate } : _settings;
        }
    }

    private async Task ReconnectStreamWithBitrateAsync(int bitrateKbps, CancellationToken ct)
    {
        var lowered = _settings with { BitrateKbps = bitrateKbps };
        for (var attemptNo = 1; attemptNo <= QualityOpenAttempts; attemptNo++)
        {
            ct.ThrowIfCancellationRequested();
            if (Snapshot.State != SessionState.Streaming)
            {
                return;
            }

            IClientProcess? previous;
            lock (_gate)
            {
                previous = _client;
            }

            if (previous is not null)
            {
                await RetireHeldClientAsync(previous, ct);
            }

            try
            {
                // The old window is gone from here on, so any failure below counts as
                // a try: the end is a new picture or the lost-connection state.
                await WaitForPreviousClientDetachAsync(ct);
                ct.ThrowIfCancellationRequested();
                if (Snapshot.State != SessionState.Streaming)
                {
                    return;
                }

                var vmIp = Snapshot.VmIp;
                if (!string.IsNullOrWhiteSpace(vmIp))
                {
                    vmIp = await _addressResolver.ResolveAsync(vmIp, ct);
                }

                if (string.IsNullOrWhiteSpace(vmIp))
                {
                    vmIp = await GetVmIpWithRetryAsync(ct);
                }

                if (_socket.IsConnected)
                {
                    try
                    {
                        await EmitStreamSettingsAsync(lowered, ct);
                    }
                    catch (OperationCanceledException) when (ct.IsCancellationRequested)
                    {
                        throw;
                    }
                    catch (Exception ex)
                    {
                        Diagnostic?.Invoke(this, "lowered stream settings not sent: " + ex.Message);
                    }
                }

                var pin = _options.PinFactory();
                if (pin is < 1000 or > 9999)
                {
                    throw new InvalidOperationException("PIN factory returned an invalid 4-digit PIN.");
                }

                Diagnostic?.Invoke(this,
                    $"opening stream at {bitrateKbps} kbps (try {attemptNo} of {QualityOpenAttempts})");
                await LaunchClientAndWaitForStreamAsync(
                    vmIp!, lowered, pin, announceConnecting: false, socketReconnectAttempt: false, token: ct);

                lock (_qualityGate)
                {
                    _quality.RestartAfterChange(_clock.UtcNow);
                }

                PublishQuality();
                StreamReopened?.Invoke(this, EventArgs.Empty);
                _ = ShowStreamNoteAsync(QualityText.Lowered(bitrateKbps));
                Diagnostic?.Invoke(this, "quality lowered for this stream");
                return;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex)
            {
                Diagnostic?.Invoke(this, $"lowered stream did not open (try {attemptNo}): " + ex.Message);
                if (attemptNo < QualityOpenAttempts)
                {
                    await _clock.DelayAsync(_options.QualityRetryDelay, ct);
                }
            }
        }

        if (ct.IsCancellationRequested || Snapshot.State != SessionState.Streaming)
        {
            return;
        }

        // The picture did not come back either way. The PC is still on and paid
        // for, so park it in the same state a lost connection uses: the hidden
        // hold client reconnects by itself and the KeepAlive page says so.
        NoteStreamFailure("weak-network");
        await ParkInKeepAliveAfterClientExitAsync();
    }
}
