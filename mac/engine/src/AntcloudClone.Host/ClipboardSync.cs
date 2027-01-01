using System.Net.Sockets;
using System.Text;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Host;

/// <summary>
/// Clipboard backend used by <see cref="ClipboardSync"/>. Implementations run
/// headless (no UI dispatcher) and never log clipboard text.
/// </summary>
public interface IClipboardAccess
{
    Task<long> GetChangeCountAsync(CancellationToken ct);

    Task<string?> ReadTextAsync(CancellationToken ct);

    Task WriteTextAsync(string text, CancellationToken ct);
}

/// <summary>
/// Mirrors text between this Mac's clipboard and the VM clipboard agent over
/// Tailscale (TCP 47811, 4-byte big-endian length + UTF-8 frames). Echoes are
/// suppressed by comparing the last synchronized text. Port of the Windows
/// <c>ClipboardSyncService</c> without WPF or a dispatcher: the local clipboard is
/// polled by change count, and text is read only after the count changed.
/// </summary>
public sealed class ClipboardSync : IDisposable
{
    private const int AgentPort = 47811;
    private const int MaxFrameBytes = 1024 * 1024;
    private static readonly string[] Hints = { "antcloud" };
    private static readonly TimeSpan ReconnectDelay = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan PollInterval = TimeSpan.FromMilliseconds(250);

    private readonly int _port;
    private readonly ITailscaleLocator _locator;
    private readonly IClipboardAccess _clipboard;
    private readonly Action<string>? _log;
    private readonly Action<string>? _note;
    private readonly object _gate = new();
    private readonly object _controlGate = new();
    private readonly object _writeLock = new();
    private readonly object _outgoingGate = new();
    private readonly object _logGate = new();

    private TcpClient? _client;
    private NetworkStream? _stream;
    private CancellationTokenSource? _cts;
    private Task? _connectLoop;
    private Task? _pollLoop;
    private string _lastText = string.Empty;
    private string _notedTooLarge = string.Empty;
    private DateTimeOffset _lastLinkLog = DateTimeOffset.MinValue;

    // The last text that went over the link, in either direction, and when it was
    // sent from here. Text that came from the PC needs no time to get there.
    private string _onPc = string.Empty;
    private DateTimeOffset _onPcSince = DateTimeOffset.MinValue;
    private DateTimeOffset _linkEndedAt = DateTimeOffset.MinValue;
    private int _generation;
    private int _linkGeneration;
    private bool _enabled;
    private bool _disposed;
    private Task _outgoing = Task.CompletedTask;
    private TaskCompletionSource _linkReady = NewLinkSignal();

    public ClipboardSync(ITailscaleLocator locator, IClipboardAccess clipboard, Action<string>? log = null, int port = AgentPort, Action<string>? note = null)
    {
        _port = port;
        _locator = locator ?? throw new ArgumentNullException(nameof(locator));
        _clipboard = clipboard ?? throw new ArgumentNullException(nameof(clipboard));
        _log = log;
        _note = note;
    }

    /// <summary>A PC that was away for longer may have been restarted and lost its clipboard.</summary>
    internal TimeSpan ShortDrop { get; set; } = TimeSpan.FromSeconds(30);

    /// <summary>Text sent just before the link broke may never have arrived.</summary>
    internal TimeSpan SettleTime { get; set; } = TimeSpan.FromMinutes(1);

    public void Start()
    {
        lock (_controlGate)
        {
            SetEnabled(true);
        }
    }

    public void Stop()
    {
        lock (_controlGate)
        {
            SetEnabled(false);
        }
    }

    private void SetEnabled(bool enabled)
    {
        if (_disposed || _enabled == enabled)
        {
            return;
        }

        if (!enabled)
        {
            Disable();
            return;
        }

        CancellationTokenSource cts;
        int generation;
        lock (_gate)
        {
            _enabled = true;
            _generation++;
            generation = _generation;
            _lastText = string.Empty;
            _notedTooLarge = string.Empty;
            _linkEndedAt = DateTimeOffset.MinValue;
            _lastLinkLog = DateTimeOffset.MinValue;
            _linkReady = NewLinkSignal();
            cts = new CancellationTokenSource();
            _cts = cts;
        }

        var token = cts.Token;
        _connectLoop = Task.Run(() => ConnectLoopAsync(token, generation));
        _pollLoop = Task.Run(() => PollLoopAsync(token, generation));
    }

    private void Disable()
    {
        CancellationTokenSource? cts;
        Task? connectLoop;
        Task? pollLoop;
        lock (_gate)
        {
            _enabled = false;
            _generation++;
            _lastText = string.Empty;
            _notedTooLarge = string.Empty;
            cts = _cts;
            _cts = null;
            connectLoop = _connectLoop;
            _connectLoop = null;
            pollLoop = _pollLoop;
            _pollLoop = null;
        }

        try
        {
            cts?.Cancel();
        }
        catch
        {
            // Cancellation is best effort during teardown.
        }

        CloseClient();
        DisposeWhenComplete(cts, connectLoop, pollLoop);
    }

    private static void DisposeWhenComplete(CancellationTokenSource? cts, Task? connectLoop, Task? pollLoop)
    {
        if (cts is null)
        {
            return;
        }

        var pending = new List<Task>(2);
        if (connectLoop is { IsCompleted: false })
        {
            pending.Add(connectLoop);
        }

        if (pollLoop is { IsCompleted: false })
        {
            pending.Add(pollLoop);
        }

        if (pending.Count == 0)
        {
            cts.Dispose();
            return;
        }

        Task.WhenAll(pending).ContinueWith(
            _ => cts.Dispose(),
            CancellationToken.None,
            TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);
    }

    private async Task PollLoopAsync(CancellationToken ct, int generation)
    {
        while (!ct.IsCancellationRequested)
        {
            TaskCompletionSource link;
            lock (_gate)
            {
                if (!_enabled || generation != _generation)
                {
                    return;
                }

                link = _linkReady;
            }

            try
            {
                await link.Task.WaitAsync(ct);
            }
            catch (OperationCanceledException)
            {
                return;
            }

            // Read once even without a count change: the link's connect-time
            // read may already be behind a copy made while waking up.
            var lastChangeCount = long.MinValue;
            while (!ct.IsCancellationRequested)
            {
                bool linkedNow;
                lock (_gate)
                {
                    linkedNow = _enabled && generation == _generation && ReferenceEquals(_linkReady, link);
                }

                if (!linkedNow)
                {
                    break;
                }

                try
                {
                    var changeCount = await _clipboard.GetChangeCountAsync(ct);
                    if (changeCount != lastChangeCount)
                    {
                        lastChangeCount = changeCount;
                        var text = await _clipboard.ReadTextAsync(ct);
                        if (!string.IsNullOrEmpty(text))
                        {
                            OnLocalText(text, generation);
                        }
                        else
                        {
                            // A picture or a file: the same text copied after it is new again.
                            lock (_gate)
                            {
                                if (generation == _generation)
                                {
                                    _lastText = string.Empty;
                                }
                            }
                        }
                    }
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    return;
                }
                catch (Exception ex)
                {
                    if (ct.IsCancellationRequested)
                    {
                        return;
                    }

                    lastChangeCount = long.MinValue;
                    Log("clipboard poll failed: " + ex.Message);
                }

                try
                {
                    await Task.Delay(PollInterval, ct);
                }
                catch (OperationCanceledException)
                {
                    return;
                }
            }
        }
    }

    private void OnLocalText(string text, int generation)
    {
        lock (_gate)
        {
            if (!_enabled ||
                generation != _generation ||
                string.IsNullOrEmpty(text) ||
                string.Equals(text, _lastText, StringComparison.Ordinal))
            {
                return;
            }

            _lastText = text;
            // A fresh copy: the note may be given again.
            _notedTooLarge = string.Empty;
        }

        if (Encoding.UTF8.GetByteCount(text) > MaxFrameBytes)
        {
            NoteTooLarge(text);
            return;
        }

        // Off the polling loop: a stalled link must not hold up clipboard polling.
        // Chained so two quick copies still arrive in order.
        lock (_outgoingGate)
        {
            _outgoing = _outgoing.ContinueWith(
                _ =>
                {
                    if (Send(text, generation))
                    {
                        Log("sent PC clipboard (" + text.Length + " chars)");
                    }
                },
                CancellationToken.None,
                TaskContinuationOptions.DenyChildAttach,
                TaskScheduler.Default);
        }
    }

    private void NoteTooLarge(string text)
    {
        lock (_gate)
        {
            if (string.Equals(text, _notedTooLarge, StringComparison.Ordinal))
            {
                return;
            }

            _notedTooLarge = text;
        }

        Log("PC clipboard not sent, over 1 MB (" + text.Length + " chars)");
        if (_stream is not null)
        {
            _note?.Invoke("Too much text to copy to your PC");
        }
    }

    private async Task ApplyRemoteAsync(string text, int generation, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(text))
        {
            return;
        }

        string? previous;
        lock (_gate)
        {
            if (generation == _generation)
            {
                _onPc = text;
                _onPcSince = DateTimeOffset.MinValue;
            }

            if (!ShouldSyncText(text, generation))
            {
                return;
            }

            previous = _lastText;
            _lastText = text;
        }

        try
        {
            await _clipboard.WriteTextAsync(text, ct);
            Log("applied VM clipboard (" + text.Length + " chars)");
        }
        catch (Exception ex)
        {
            // It never arrived, so the same text must be allowed through again.
            lock (_gate)
            {
                if (_lastText == text)
                {
                    _lastText = previous ?? string.Empty;
                }
            }

            if (ct.IsCancellationRequested)
            {
                return;
            }

            Log("clipboard write failed: " + ex.Message);
        }
    }

    private async Task ConnectLoopAsync(CancellationToken ct, int generation)
    {
        while (!ct.IsCancellationRequested)
        {
            var linked = false;
            try
            {
                if (!IsActive(generation))
                {
                    return;
                }

                var address = await _locator.FindPeerIpAsync(Hints, ct);
                if (string.IsNullOrWhiteSpace(address))
                {
                    await Task.Delay(ReconnectDelay, ct);
                    continue;
                }

                var client = new TcpClient { SendTimeout = 3000 };
                using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct))
                {
                    timeout.CancelAfter(ConnectTimeout);
                    try
                    {
                        await client.ConnectAsync(address, _port, timeout.Token);
                    }
                    catch
                    {
                        client.Dispose();
                        throw;
                    }
                }

                if (ct.IsCancellationRequested || !IsActive(generation))
                {
                    client.Dispose();
                    return;
                }

                client.NoDelay = true;
                var stream = client.GetStream();
                lock (_writeLock)
                {
                    if (ct.IsCancellationRequested || !IsActive(generation))
                    {
                        client.Dispose();
                        return;
                    }

                    _client = client;
                    _stream = stream;
                    _linkGeneration = generation;
                }

                linked = true;
                Log("agent connected at " + address);
                _lastLinkLog = DateTimeOffset.MinValue;

                string? current = null;
                try
                {
                    current = await _clipboard.ReadTextAsync(ct);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    return;
                }
                catch (Exception ex)
                {
                    Log("clipboard read failed: " + ex.Message);
                }

                if (!string.IsNullOrEmpty(current) && IsActive(generation))
                {
                    bool pcHasIt;
                    lock (_gate)
                    {
                        if (_enabled && generation == _generation)
                        {
                            _lastText = current;
                        }

                        // The PC may have a newer copy of its own by now, a file for
                        // example, and old text must not replace it.
                        pcHasIt = string.Equals(current, _onPc, StringComparison.Ordinal) &&
                                  DateTimeOffset.UtcNow - _linkEndedAt < ShortDrop &&
                                  _linkEndedAt - _onPcSince > SettleTime;
                    }

                    if (!pcHasIt)
                    {
                        if (Encoding.UTF8.GetByteCount(current) > MaxFrameBytes)
                        {
                            NoteTooLarge(current);
                        }
                        else
                        {
                            Send(current, generation);
                        }
                    }
                }

                lock (_gate)
                {
                    if (_enabled && generation == _generation)
                    {
                        _linkReady.TrySetResult();
                    }
                }

                await ReadLoopAsync(stream, ct, generation);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                return;
            }
            catch (Exception ex)
            {
                if (ct.IsCancellationRequested)
                {
                    return;
                }

                // The VM is off or the agent is not installed yet: retry
                // quietly, logging at most once a minute.
                var now = DateTimeOffset.UtcNow;
                if (now - _lastLinkLog > TimeSpan.FromMinutes(1))
                {
                    _lastLinkLog = now;
                    Log("agent link: " + ex.Message);
                }
            }
            finally
            {
                CloseClient(generation);
                if (linked)
                {
                    lock (_gate)
                    {
                        _linkEndedAt = DateTimeOffset.UtcNow;
                        if (generation == _generation)
                        {
                            _linkReady.TrySetResult();
                            _linkReady = NewLinkSignal();
                        }
                    }
                }
            }

            try
            {
                await Task.Delay(ReconnectDelay, ct);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    private async Task ReadLoopAsync(NetworkStream stream, CancellationToken ct, int generation)
    {
        var header = new byte[4];
        while (!ct.IsCancellationRequested)
        {
            if (!await ReadExactAsync(stream, header, 4, ct))
            {
                return;
            }

            var length = (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
            if (length <= 0 || length > MaxFrameBytes)
            {
                return;
            }

            var data = new byte[length];
            if (!await ReadExactAsync(stream, data, length, ct))
            {
                return;
            }

            var text = Encoding.UTF8.GetString(data);
            await ApplyRemoteAsync(text, generation, ct);
        }
    }

    private bool Send(string text, int generation)
    {
        var payload = Encoding.UTF8.GetBytes(text);
        if (payload.Length == 0 || payload.Length > MaxFrameBytes)
        {
            return false;
        }

        var frame = new byte[payload.Length + 4];
        frame[0] = (byte)(payload.Length >> 24);
        frame[1] = (byte)(payload.Length >> 16);
        frame[2] = (byte)(payload.Length >> 8);
        frame[3] = (byte)payload.Length;
        Buffer.BlockCopy(payload, 0, frame, 4, payload.Length);

        lock (_writeLock)
        {
            if (!IsActive(generation))
            {
                return false;
            }

            var stream = _stream;
            if (stream == null)
            {
                return false;
            }

            try
            {
                stream.Write(frame, 0, frame.Length);
                stream.Flush();
                lock (_gate)
                {
                    _onPc = text;
                    _onPcSince = DateTimeOffset.UtcNow;
                }

                return true;
            }
            catch (Exception ex)
            {
                Log("send failed: " + ex.Message);
                CloseClientLocked();
                return false;
            }
        }
    }

    private bool ShouldSyncText(string text, int generation)
        => _enabled &&
           generation == _generation &&
           !string.IsNullOrEmpty(text) &&
           !string.Equals(text, _lastText, StringComparison.Ordinal);

    private bool IsActive(int generation)
    {
        lock (_gate)
        {
            return _enabled && generation == _generation;
        }
    }

    private void CloseClient()
    {
        lock (_writeLock)
        {
            CloseClientLocked();
        }
    }

    private void CloseClient(int generation)
    {
        lock (_writeLock)
        {
            if (_linkGeneration == generation)
            {
                CloseClientLocked();
            }
        }
    }

    private void CloseClientLocked()
    {
        try { _stream?.Close(); } catch { }
        try { _client?.Close(); } catch { }
        _stream = null;
        _client = null;
        _linkGeneration = 0;
    }

    private static async Task<bool> ReadExactAsync(Stream stream, byte[] buffer, int count, CancellationToken ct)
    {
        var offset = 0;
        while (offset < count)
        {
            var read = await stream.ReadAsync(buffer.AsMemory(offset, count - offset), ct);
            if (read <= 0)
            {
                return false;
            }

            offset += read;
        }

        return true;
    }

    private void Log(string message)
    {
        try
        {
            lock (_logGate)
            {
                _log?.Invoke(message);
            }
        }
        catch
        {
            // Diagnostics must never break the clipboard link.
        }
    }

    public void Dispose()
    {
        lock (_controlGate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            Disable();
        }
    }

    private static TaskCompletionSource NewLinkSignal()
        => new(TaskCreationOptions.RunContinuationsAsynchronously);
}
