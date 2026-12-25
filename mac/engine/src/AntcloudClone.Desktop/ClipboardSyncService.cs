using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Desktop;

/// <summary>
/// Mirrors text between the PC clipboard and the VM clipboard agent over
/// Tailscale (TCP 47811, 4-byte big-endian length + UTF-8 frames). Echoes are
/// suppressed by comparing the last synchronized text.
/// </summary>
internal sealed class ClipboardSyncService : IDisposable
{
    private const int Port = 47811;
    private const int WmClipboardUpdate = 0x031D;
    private static readonly string[] Hints = { "antcloud" };

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool AddClipboardFormatListener(IntPtr hwnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RemoveClipboardFormatListener(IntPtr hwnd);

    private readonly ITailscaleLocator _locator;
    private readonly Dispatcher _dispatcher;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private readonly object _writeLock = new();
    private readonly object _logGate = new();

    private HwndSource? _source;
    private TcpClient? _client;
    private NetworkStream? _stream;
    private CancellationTokenSource? _cts;
    private Task? _loop;
    private string _lastText = string.Empty;
    private DateTimeOffset _lastLinkLog = DateTimeOffset.MinValue;
    private int _generation;
    private int _linkGeneration;
    private bool _enabled;
    private bool _disposed;

    public ClipboardSyncService(ITailscaleLocator locator, Dispatcher dispatcher, Action<string>? log = null)
    {
        _locator = locator ?? throw new ArgumentNullException(nameof(locator));
        _dispatcher = dispatcher ?? throw new ArgumentNullException(nameof(dispatcher));
        _log = log;
    }

    public void Start() => RunOnDispatcher(() => SetEnabled(true));

    public void Stop() => RunOnDispatcher(() => SetEnabled(false));

    private void RunOnDispatcher(Action action)
    {
        if (_dispatcher.CheckAccess())
        {
            action();
        }
        else
        {
            _dispatcher.Invoke(action);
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

        var parameters = new HwndSourceParameters("AntcloudClipboardSync")
        {
            Width = 0,
            Height = 0,
            WindowStyle = 0
        };
        var source = new HwndSource(parameters);
        source.AddHook(WndProc);
        AddClipboardFormatListener(source.Handle);

        CancellationTokenSource cts;
        int generation;
        lock (_gate)
        {
            _enabled = true;
            _generation++;
            generation = _generation;
            _lastText = string.Empty;
            _lastLinkLog = DateTimeOffset.MinValue;
            cts = new CancellationTokenSource();
            _cts = cts;
            _source = source;
        }

        _loop = Task.Run(() => ConnectLoopAsync(cts.Token, generation));
    }

    private void Disable()
    {
        CancellationTokenSource? cts;
        Task? loop;
        lock (_gate)
        {
            _enabled = false;
            _generation++;
            _lastText = string.Empty;
            cts = _cts;
            _cts = null;
            loop = _loop;
            _loop = null;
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
        DetachSource();
        DisposeWhenComplete(cts, loop);
    }

    private void DetachSource()
    {
        var source = _source;
        _source = null;
        if (source is null)
        {
            return;
        }

        try
        {
            RemoveClipboardFormatListener(source.Handle);
            source.RemoveHook(WndProc);
            source.Dispose();
        }
        catch
        {
            // Best effort.
        }
    }

    private static void DisposeWhenComplete(CancellationTokenSource? cts, Task? loop)
    {
        if (cts is null)
        {
            return;
        }

        if (loop is null || loop.IsCompleted)
        {
            cts.Dispose();
            return;
        }

        _ = loop.ContinueWith(
            _ => cts.Dispose(),
            CancellationToken.None,
            TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WmClipboardUpdate)
        {
            OnLocalClipboard();
        }

        return IntPtr.Zero;
    }

    private void OnLocalClipboard()
    {
        try
        {
            int generation;
            lock (_gate)
            {
                if (!_enabled)
                {
                    return;
                }

                generation = _generation;
            }

            if (!Clipboard.ContainsText())
            {
                return;
            }

            var text = Clipboard.GetText();
            if (string.IsNullOrEmpty(text))
            {
                return;
            }

            lock (_gate)
            {
                if (!ClipboardSyncRules.ShouldSyncText(_enabled, generation, _generation, text, _lastText))
                {
                    return;
                }

                _lastText = text;
            }

            // Off the UI thread: a stalled link must not freeze the window.
            // Chained so two quick copies still arrive in order.
            _outgoing = _outgoing.ContinueWith(_ =>
            {
                if (Send(text, generation))
                {
                    Log("sent PC clipboard (" + text.Length + " chars)");
                }
            }, TaskScheduler.Default);
        }
        catch (Exception ex)
        {
            Log("clipboard read failed: " + ex.Message);
        }
    }

    private Task _outgoing = Task.CompletedTask;

    private void ApplyRemote(string text, int generation)
    {
        if (string.IsNullOrEmpty(text))
        {
            return;
        }

        string? previous;
        lock (_gate)
        {
            if (!ClipboardSyncRules.ShouldSyncText(_enabled, generation, _generation, text, _lastText))
            {
                return;
            }

            previous = _lastText;
            _lastText = text;
        }

        try
        {
            Clipboard.SetText(text);
            Log("applied VM clipboard (" + text.Length + " chars)");
        }
        catch (Exception ex)
        {
            // It never arrived, so the same text must be allowed through again.
            lock (_gate)
            {
                if (_lastText == text)
                {
                    _lastText = previous;
                }
            }

            Log("clipboard write failed: " + ex.Message);
        }
    }

    private async Task ConnectLoopAsync(CancellationToken ct, int generation)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                if (!IsActive(generation))
                {
                    return;
                }

                var address = await _locator.FindPeerIpAsync(Hints, ct);
                if (string.IsNullOrWhiteSpace(address))
                {
                    await Task.Delay(TimeSpan.FromSeconds(5), ct);
                    continue;
                }

                var client = new TcpClient { SendTimeout = 3000 };
                using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct))
                {
                    timeout.CancelAfter(TimeSpan.FromSeconds(3));
                    try
                    {
                        await client.ConnectAsync(address, Port, timeout.Token);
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

                Log("agent connected at " + address);
                _lastLinkLog = DateTimeOffset.MinValue;

                var current = await _dispatcher.InvokeAsync(() =>
                    Clipboard.ContainsText() ? Clipboard.GetText() : null);
                if (!string.IsNullOrEmpty(current) && IsActive(generation))
                {
                    lock (_gate)
                    {
                        if (ClipboardSyncRules.IsActive(_enabled, generation, _generation))
                        {
                            _lastText = current;
                        }
                    }

                    Send(current, generation);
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
            }

            try
            {
                await Task.Delay(TimeSpan.FromSeconds(5), ct);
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
            if (length <= 0 || length > 1024 * 1024)
            {
                return;
            }

            var data = new byte[length];
            if (!await ReadExactAsync(stream, data, length, ct))
            {
                return;
            }

            var text = Encoding.UTF8.GetString(data);
            await _dispatcher.InvokeAsync(() => ApplyRemote(text, generation));
        }
    }

    private bool Send(string text, int generation)
    {
        var payload = Encoding.UTF8.GetBytes(text);
        if (payload.Length == 0 || payload.Length > 1024 * 1024)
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

    private bool IsActive(int generation)
    {
        lock (_gate)
        {
            return ClipboardSyncRules.IsActive(_enabled, generation, _generation);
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
        RunOnDispatcher(() =>
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            Disable();
        });
    }
}
