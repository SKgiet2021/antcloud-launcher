using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using AntcloudClone.Infrastructure.Client;

namespace AntcloudClone.Host;

/// <summary>
/// Reads the messages the stream window sends over its local socket: files
/// dropped on it and the time somebody last used a key, mouse or controller.
/// </summary>
public sealed class StreamInbox : IDisposable
{
    private readonly Func<int?> _clientPid;
    private readonly Action<string[]> _onDrop;
    private readonly Action<DateTimeOffset> _onInput;
    private readonly Action<string>? _log;
    private readonly Func<int, string> _pipeName;
    private readonly object _gate = new();
    private CancellationTokenSource? _cts;
    private string? _lastError;

    public StreamInbox(
        Func<int?> clientPid,
        Action<string[]> onDrop,
        Action<DateTimeOffset> onInput,
        Action<string>? log = null,
        Func<int, string>? pipeName = null)
    {
        _clientPid = clientPid ?? throw new ArgumentNullException(nameof(clientPid));
        _onDrop = onDrop ?? throw new ArgumentNullException(nameof(onDrop));
        _onInput = onInput ?? throw new ArgumentNullException(nameof(onInput));
        _log = log;
        _pipeName = pipeName ?? QtClientHandshake.PipeName;
    }

    internal TimeSpan ReconnectDelay { get; set; } = TimeSpan.FromSeconds(1);
    internal TimeSpan ConnectTimeout { get; set; } = TimeSpan.FromSeconds(1);

    public void Start()
    {
        CancellationTokenSource cts;
        lock (_gate)
        {
            if (_cts is not null)
            {
                return;
            }

            cts = new CancellationTokenSource();
            _cts = cts;
        }

        _ = Task.Run(() => RunAsync(cts));
    }

    private async Task RunAsync(CancellationTokenSource cts)
    {
        var ct = cts.Token;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var pid = _clientPid();
                if (pid is null or <= 0)
                {
                    await Task.Delay(ReconnectDelay, ct).ConfigureAwait(false);
                    continue;
                }

                try
                {
                    using var pipe = new NamedPipeClientStream(
                        ".", _pipeName(pid.Value), PipeDirection.InOut, PipeOptions.Asynchronous);
                    var connectMs = Math.Max(1, (int)ConnectTimeout.TotalMilliseconds);
                    await pipe.ConnectAsync(connectMs, ct).ConfigureAwait(false);
                    lock (_gate)
                    {
                        _lastError = null;
                    }

                    using var reader = new StreamReader(
                        pipe, new UTF8Encoding(false), detectEncodingFromByteOrderMarks: false, 4096, leaveOpen: true);
                    while (!ct.IsCancellationRequested && _clientPid() == pid)
                    {
                        var line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                        if (line is null)
                        {
                            break;
                        }

                        HandleLine(line);
                    }
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    break;
                }
                catch (Exception ex)
                {
                    string? message = null;
                    lock (_gate)
                    {
                        if (_lastError != ex.Message)
                        {
                            _lastError = ex.Message;
                            message = ex.Message;
                        }
                    }

                    if (message is not null)
                    {
                        _log?.Invoke("stream socket: " + message);
                    }
                }

                try
                {
                    await Task.Delay(ReconnectDelay, ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
            }
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_cts, cts))
                {
                    _cts = null;
                }
            }

            cts.Dispose();
        }
    }

    internal void HandleLine(string line)
    {
        if (string.IsNullOrWhiteSpace(line))
        {
            return;
        }

        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                !root.TryGetProperty("type", out var typeElement) ||
                typeElement.ValueKind != JsonValueKind.String)
            {
                return;
            }

            var type = typeElement.GetString();
            if (type == "drop")
            {
                if (!root.TryGetProperty("paths", out var pathsElement) ||
                    pathsElement.ValueKind != JsonValueKind.Array)
                {
                    return;
                }

                var paths = new List<string>();
                foreach (var item in pathsElement.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String)
                    {
                        var path = item.GetString();
                        if (!string.IsNullOrWhiteSpace(path))
                        {
                            paths.Add(path);
                        }
                    }
                }

                if (paths.Count > 0)
                {
                    try
                    {
                        _onDrop(paths.ToArray());
                    }
                    catch (Exception ex)
                    {
                        _log?.Invoke("drop: " + ex.Message);
                    }
                }
            }
            else if (type == "input")
            {
                if (root.TryGetProperty("at", out var atElement) &&
                    atElement.ValueKind == JsonValueKind.Number &&
                    atElement.TryGetInt64(out var milliseconds) && milliseconds > 0)
                {
                    try
                    {
                        _onInput(DateTimeOffset.FromUnixTimeMilliseconds(milliseconds));
                    }
                    catch (ArgumentOutOfRangeException)
                    {
                        _onInput(DateTimeOffset.UtcNow);
                    }
                }
            }
        }
        catch (JsonException)
        {
            // A line that is not JSON is not ours.
        }
    }

    public void Dispose()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            cts = _cts;
            _cts = null;
        }

        if (cts is not null)
        {
            try
            {
                cts.Cancel();
            }
            catch (ObjectDisposedException)
            {
            }
        }
    }
}
