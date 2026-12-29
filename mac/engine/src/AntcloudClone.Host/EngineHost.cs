using System.Collections.Concurrent;
using System.Text;
using System.Text.Json;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Host;

/// <summary>Runs one Nova bridge call, the same shape as NovaBridgeService.InvokeAsync.</summary>
public delegate Task<object?> NovaCallHandler(string method, JsonElement? payload, CancellationToken ct);

/// <summary>
/// The line-delimited JSON protocol between the headless engine and the native
/// macOS app. Input carries bridge calls (<c>__nova_call</c>) and answers to the
/// engine's host calls (<c>__host_response</c>). Output carries bridge responses
/// (<c>__nova_response</c>), bridge events (<c>__nova_event</c>) and host calls
/// (<c>__host_call</c>), one single-line JSON object each, UTF-8 without a BOM.
/// </summary>
public sealed class EngineHost : INovaEventSink
{
    private const int MaxLineBytes = 10 * 1024 * 1024;
    private const int ReadBufferSize = 64 * 1024;

    private static readonly TimeSpan DefaultHostCallTimeout = TimeSpan.FromSeconds(10);

    // The first alert waits for the user's answer to macOS's permission question.
    private static readonly TimeSpan NotifyTimeout = TimeSpan.FromMinutes(2);

    private readonly Stream _input;
    private readonly StreamWriter _writer;
    private readonly NovaCallHandler _handler;
    private readonly TextWriter _errors;
    private readonly TimeSpan _hostCallTimeout;
    private readonly object _writeGate = new();
    private readonly object _errorGate = new();
    private readonly object _inflightGate = new();
    private readonly List<Task> _inflight = new();
    private readonly ConcurrentDictionary<long, PendingHostCall> _pendingHostCalls = new();
    private readonly TaskCompletionSource _inputClosed = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly byte[] _readBuffer = new byte[ReadBufferSize];
    private readonly MemoryStream _lineBuffer = new(4096);
    private int _readStart;
    private int _readEnd;
    private bool _inputEnded;
    private bool _discardingOversize;
    private long _nextHostCallId;

    public EngineHost(
        Stream input,
        Stream output,
        NovaCallHandler handler,
        TextWriter? errors = null,
        TimeSpan? hostCallTimeout = null)
    {
        _input = input ?? throw new ArgumentNullException(nameof(input));
        ArgumentNullException.ThrowIfNull(output);
        _handler = handler ?? throw new ArgumentNullException(nameof(handler));
        _errors = errors ?? Console.Error;
        _hostCallTimeout = hostCallTimeout ?? DefaultHostCallTimeout;
        _writer = new StreamWriter(output, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false), 16 * 1024, leaveOpen: true)
        {
            NewLine = "\n",
            AutoFlush = false
        };
    }

    /// <summary>Completes when the input stream reaches EOF (before in-flight calls finish).</summary>
    public Task InputClosed => _inputClosed.Task;

    /// <summary>
    /// Reads calls and host answers until the input ends or <paramref name="ct"/> is
    /// cancelled. Calls run concurrently so a slow bridge method cannot block the loop.
    /// </summary>
    public async Task RunAsync(CancellationToken ct = default)
    {
        try
        {
            while (true)
            {
                var line = await ReadLineAsync(ct).ConfigureAwait(false);
                if (line.Kind == LineKind.End)
                {
                    _inputClosed.TrySetResult();
                    break;
                }

                if (line.Kind == LineKind.TooLong)
                {
                    LogError($"malformed line skipped: longer than {MaxLineBytes} bytes");
                    continue;
                }

                ProcessLine(line.Bytes!, ct);
            }

            Task[] pending;
            lock (_inflightGate)
            {
                pending = _inflight.ToArray();
            }

            if (pending.Length > 0)
            {
                await Task.WhenAll(pending).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            // The caller stopped the host; there is nothing left to answer.
        }
    }

    /// <summary>Serializes one bridge event line. Safe to call from any thread.</summary>
    public void Emit(string eventName, object? payload)
    {
        try
        {
            WriteLine(JsonSerializer.Serialize(
                new { __nova_event = true, @event = eventName, payload }, HostJson.Options));
        }
        catch (Exception ex)
        {
            LogError("could not write event " + eventName + ": " + ex.Message);
        }
    }

    /// <summary>
    /// Asks the native app to do something and waits for its <c>__host_response</c>.
    /// Fails with <see cref="TimeoutException"/> when the app does not answer in time.
    /// </summary>
    public async Task<JsonElement?> CallHostAsync(string method, object? payload = null, CancellationToken ct = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(method);

        var id = Interlocked.Increment(ref _nextHostCallId);
        var pending = new PendingHostCall();
        _pendingHostCalls[id] = pending;
        try
        {
            JsonElement? element = payload switch
            {
                null => null,
                JsonElement json => json.Clone(),
                _ => JsonSerializer.SerializeToElement(payload, HostJson.Options)
            };

            WriteLine(JsonSerializer.Serialize(
                new { __host_call = true, id, method, payload = element }, HostJson.Options));

            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            var limit = method == "notify" && _hostCallTimeout < NotifyTimeout ? NotifyTimeout : _hostCallTimeout;
            timeout.CancelAfter(limit);
            HostResponse response;
            try
            {
                response = await pending.Completion.Task.WaitAsync(timeout.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                throw new TimeoutException(
                    $"The host did not answer {method} within {limit.TotalSeconds:0.###} seconds.");
            }

            if (response.Error is not null)
            {
                throw new InvalidOperationException($"Host call {method} failed: {response.Error}");
            }

            return response.Result;
        }
        finally
        {
            _pendingHostCalls.TryRemove(id, out _);
        }
    }

    private void ProcessLine(byte[] bytes, CancellationToken ct)
    {
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(bytes);
        }
        catch (JsonException ex)
        {
            LogError("malformed line skipped: " + ex.Message);
            return;
        }

        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                LogError("malformed line skipped: not a JSON object");
                return;
            }

            if (IsTrue(root, "__host_response"))
            {
                HandleHostResponse(root);
                return;
            }

            if (IsTrue(root, "__nova_call"))
            {
                HandleNovaCall(root, ct);
                return;
            }

            LogError("malformed line skipped: unknown message shape");
        }
    }

    private void HandleHostResponse(JsonElement root)
    {
        if (!root.TryGetProperty("id", out var idElement) ||
            idElement.ValueKind != JsonValueKind.Number ||
            !idElement.TryGetInt64(out var id))
        {
            LogError("malformed host response skipped: missing numeric id");
            return;
        }

        if (!_pendingHostCalls.TryGetValue(id, out var pending))
        {
            LogError("host response for unknown id " + id + " skipped");
            return;
        }

        JsonElement? result = null;
        if (root.TryGetProperty("result", out var resultElement) &&
            resultElement.ValueKind is not JsonValueKind.Null and not JsonValueKind.Undefined)
        {
            result = resultElement.Clone();
        }

        string? error = null;
        if (root.TryGetProperty("error", out var errorElement) &&
            errorElement.ValueKind is not JsonValueKind.Null and not JsonValueKind.Undefined)
        {
            error = errorElement.ValueKind == JsonValueKind.String
                ? errorElement.GetString()
                : errorElement.GetRawText();
        }

        pending.Completion.TrySetResult(new HostResponse(result, error));
    }

    private void HandleNovaCall(JsonElement root, CancellationToken ct)
    {
        if (!root.TryGetProperty("id", out var idElement) ||
            idElement.ValueKind != JsonValueKind.Number ||
            !idElement.TryGetInt64(out var id) ||
            !root.TryGetProperty("method", out var methodElement) ||
            methodElement.ValueKind != JsonValueKind.String)
        {
            LogError("malformed call skipped: missing numeric id or string method");
            return;
        }

        var method = methodElement.GetString() ?? string.Empty;
        JsonElement? payload = null;
        if (root.TryGetProperty("payload", out var value) &&
            value.ValueKind is not JsonValueKind.Null and not JsonValueKind.Undefined)
        {
            payload = value.Clone();
        }

        // Dispatch off the read loop so a synchronous host call inside a bridge
        // handler cannot stop __host_response lines from being read.
        var task = Task.Run(() => ProcessCallAsync(id, method, payload, ct), CancellationToken.None);
        lock (_inflightGate)
        {
            _inflight.Add(task);
        }

        _ = task.ContinueWith(
            completed =>
            {
                lock (_inflightGate)
                {
                    _inflight.Remove(completed);
                }
            },
            CancellationToken.None,
            TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);
    }

    private async Task ProcessCallAsync(long id, string method, JsonElement? payload, CancellationToken ct)
    {
        object? result = null;
        string? error = null;
        try
        {
            result = await _handler(method, payload, ct).ConfigureAwait(false);
        }
        catch (NovaBridgeException ex)
        {
            // Without an answer from the service, the exception holds only the
            // system's own words ("nodename nor servname provided").
            error = !IsLoginMethod(method) ? ex.Code
                : ex.Code == "offline" ? "network: the service could not be reached"
                : Redactor.Redact(ex.Message);
        }
        catch (Exception ex)
        {
            error = Redactor.Redact(ex.Message);
        }

        try
        {
            WriteLine(JsonSerializer.Serialize(
                new { __nova_response = true, id, result, error }, HostJson.Options));
        }
        catch (Exception ex)
        {
            LogError("could not write response for " + method + ": " + ex.Message);
        }
    }

    private static bool IsLoginMethod(string method)
        => method.StartsWith("session.login", StringComparison.Ordinal) ||
           method is "session.importSaved" or "session.sendOtp" or "session.forgotPassword";

    private static bool IsTrue(JsonElement root, string name)
        => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;

    private void WriteLine(string json)
    {
        lock (_writeGate)
        {
            _writer.Write(json);
            _writer.Write('\n');
            _writer.Flush();
        }
    }

    private void LogError(string message)
    {
        lock (_errorGate)
        {
            try
            {
                _errors.WriteLine("antcloud-engine: " + message);
                _errors.Flush();
            }
            catch
            {
                // A closed stderr must never stop the protocol.
            }
        }
    }

    private enum LineKind
    {
        End,
        Line,
        TooLong
    }

    private readonly record struct ReadLineResult(LineKind Kind, byte[]? Bytes);

    private readonly record struct HostResponse(JsonElement? Result, string? Error);

    private sealed class PendingHostCall
    {
        public TaskCompletionSource<HostResponse> Completion { get; } =
            new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    private async ValueTask<ReadLineResult> ReadLineAsync(CancellationToken ct)
    {
        while (true)
        {
            if (_discardingOversize)
            {
                if (_readStart < _readEnd)
                {
                    var newline = Array.IndexOf(_readBuffer, (byte)'\n', _readStart, _readEnd - _readStart);
                    if (newline >= 0)
                    {
                        _readStart = newline + 1;
                        _discardingOversize = false;
                        return new ReadLineResult(LineKind.TooLong, null);
                    }

                    _readStart = _readEnd;
                }
            }
            else if (_readStart < _readEnd)
            {
                var newline = Array.IndexOf(_readBuffer, (byte)'\n', _readStart, _readEnd - _readStart);
                if (newline >= 0)
                {
                    var count = newline - _readStart;
                    if (_lineBuffer.Length + count > MaxLineBytes)
                    {
                        _lineBuffer.SetLength(0);
                        _readStart = newline + 1;
                        return new ReadLineResult(LineKind.TooLong, null);
                    }

                    _lineBuffer.Write(_readBuffer, _readStart, count);
                    _readStart = newline + 1;
                    return TakeLine();
                }

                var remaining = _readEnd - _readStart;
                _lineBuffer.Write(_readBuffer, _readStart, remaining);
                _readStart = _readEnd;
                if (_lineBuffer.Length > MaxLineBytes)
                {
                    _lineBuffer.SetLength(0);
                    _discardingOversize = true;
                }
            }

            if (_inputEnded)
            {
                if (_discardingOversize)
                {
                    _discardingOversize = false;
                    return new ReadLineResult(LineKind.TooLong, null);
                }

                if (_lineBuffer.Length == 0)
                {
                    return new ReadLineResult(LineKind.End, null);
                }

                return TakeLine();
            }

            _readStart = 0;
            _readEnd = await _input.ReadAsync(_readBuffer.AsMemory(0, _readBuffer.Length), ct).ConfigureAwait(false);
            if (_readEnd == 0)
            {
                _inputEnded = true;
            }
        }
    }

    private ReadLineResult TakeLine()
    {
        var length = (int)_lineBuffer.Length;
        var buffer = _lineBuffer.GetBuffer();
        if (length > 0 && buffer[length - 1] == (byte)'\r')
        {
            length--;
            _lineBuffer.SetLength(length);
        }

        var bytes = length == 0 ? Array.Empty<byte>() : new byte[length];
        if (length > 0)
        {
            Buffer.BlockCopy(buffer, 0, bytes, 0, length);
        }

        _lineBuffer.SetLength(0);
        return new ReadLineResult(LineKind.Line, bytes);
    }
}
