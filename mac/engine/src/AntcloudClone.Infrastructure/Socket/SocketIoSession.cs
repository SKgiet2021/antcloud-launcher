using System.Diagnostics;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using SocketIOClient;
using SocketIOClient.Transport;

namespace AntcloudClone.Infrastructure.Socket;

public sealed class SocketIoSession : ISocketSession
{
    private static readonly TimeSpan ConnectLimit = TimeSpan.FromSeconds(20);
    private static readonly TimeSpan RetryDelay = TimeSpan.FromSeconds(1);

    private readonly string _url;
    private readonly object _gate = new();
    private SocketIO? _socket;
    private long _opened;
    private long _lastHeartbeat;
    private long _heartbeatGap;
    // What the connection before this one learned. The server's pace stays the same.
    private long _usualGap;
    private long _attempts;

    /// <summary>How often to look, and what a late ping may take on top of two missed ones.</summary>
    internal TimeSpan WatchInterval { get; init; } = TimeSpan.FromSeconds(5);
    internal TimeSpan SilenceMargin { get; init; } = TimeSpan.FromSeconds(20);

    public SocketIoSession(string url = "wss://socket.antcloud.co:8000")
    {
        _url = url;
    }

    public bool IsConnected
    {
        get
        {
            lock (_gate)
            {
                return _socket?.Connected ?? false;
            }
        }
    }

    /// <summary>Time since the server last pinged this connection, or null when it has not yet.</summary>
    public TimeSpan? SinceHeartbeat
        => Interlocked.Read(ref _lastHeartbeat) is var at and not 0 ? Stopwatch.GetElapsedTime(at) : null;

    public event EventHandler<SocketEvent>? EventReceived;
    public event EventHandler<string>? Disconnected;

    public async Task ConnectAsync(SocketConnectionOptions options, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(options);

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(ConnectLimit);
        var attempts = Interlocked.Increment(ref _attempts);
        while (true)
        {
            var socket = Create(options);
            lock (_gate)
            {
                if (_attempts != attempts)
                {
                    // Closed, or replaced by a newer attempt, while this one waited.
                    socket.Dispose();
                    throw new OperationCanceledException("The connection was closed while it was being made.");
                }

                _socket?.Dispose();
                _socket = socket;
                Interlocked.Exchange(ref _opened, 0);
                Interlocked.Exchange(ref _lastHeartbeat, 0);
                if (Interlocked.Exchange(ref _heartbeatGap, 0) is var learned and not 0)
                {
                    Interlocked.Exchange(ref _usualGap, learned);
                }
            }

            try
            {
                await socket.ConnectAsync().WaitAsync(timeout.Token);
                Interlocked.Exchange(ref _opened, Stopwatch.GetTimestamp());
                _ = WatchAsync(socket);
                return;
            }
            catch (Exception ex)
            {
                lock (_gate)
                {
                    if (ReferenceEquals(_socket, socket))
                    {
                        _socket = null;
                    }
                }

                socket.Dispose();
                ct.ThrowIfCancellationRequested();
                try
                {
                    await Task.Delay(RetryDelay, timeout.Token);
                }
                catch (OperationCanceledException)
                {
                    ct.ThrowIfCancellationRequested();
                    throw new TimeoutException("Timed out connecting to the Antcloud socket.", ex);
                }
            }
        }
    }

    /// <summary>
    /// Without internet nothing closes the connection, and it looks open for minutes.
    /// The server pings at a steady pace: once that is known, two missed pings end it.
    /// </summary>
    private async Task WatchAsync(SocketIO socket)
    {
        while (true)
        {
            await Task.Delay(WatchInterval);
            if (!IsCurrent(socket))
            {
                return;
            }

            var gap = Interlocked.Read(ref _heartbeatGap) is var known and not 0 ? known : Interlocked.Read(ref _usualGap);
            var silence = SinceHeartbeat ?? Stopwatch.GetElapsedTime(Interlocked.Read(ref _opened));
            if (gap == 0 || silence < Stopwatch.GetElapsedTime(0, gap) * 2 + SilenceMargin)
            {
                continue;
            }

            lock (_gate)
            {
                if (!ReferenceEquals(_socket, socket))
                {
                    return;
                }

                _socket = null;
            }

            socket.Dispose();
            Disconnected?.Invoke(this, $"no sign of the server for {silence.TotalSeconds:0} s");
            return;
        }
    }

    private SocketIO Create(SocketConnectionOptions options)
    {
        var socket = new SocketIO(_url, new SocketIOOptions
        {
            Path = "/socket.io/",
            Transport = TransportProtocol.WebSocket,
            // A connection asks Antcloud for the PC, so only the session controller may
            // open one. Left to itself the library opens new ones after a drop, for
            // ever, even when this one was closed and thrown away in the meantime.
            Reconnection = false,
            Query = new Dictionary<string, string>
            {
                ["type"] = "client",
                ["game"] = "desktop",
                ["token"] = options.Token,
                ["stream"] = $"{options.Resolution} {options.Bitrate} {options.Fps} 10 {options.Aspect}",
                ["connection"] = "Windows"
            },
            ExtraHeaders = new Dictionary<string, string>
            {
                ["Origin"] = "https://antcloud.co"
            }
        });

        socket.OnPing += (_, _) =>
        {
            if (IsCurrent(socket))
            {
                var now = Stopwatch.GetTimestamp();
                var last = Interlocked.Exchange(ref _lastHeartbeat, now);
                // The first one comes a whole pace after the connection was made.
                var since = last != 0 ? last : Interlocked.Read(ref _opened);
                if (since != 0)
                {
                    Interlocked.Exchange(ref _heartbeatGap, Math.Max(now - since, Interlocked.Read(ref _heartbeatGap)));
                }
            }
        };
        socket.OnDisconnected += (_, reason) => RaiseDisconnected(socket, reason ?? "unknown");
        socket.OnError += (_, error) => RaiseDisconnected(socket, "socket error: " + error);

        socket.On("new_connection", response => Raise(socket, new NewConnectionEvent(ReadClients(response), ReadServerConnected(response))));
        socket.On("status", response => Raise(socket, new StatusEvent(ReadString(response) ?? string.Empty)));
        socket.On("inactive", response => Raise(socket, new InactiveEvent(ReadString(response) ?? "unknown")));
        socket.On("reset", _ => Raise(socket, new ResetEvent()));
        socket.On("stream", response => Raise(socket, new StreamSettingsEvent(ReadString(response) ?? string.Empty)));
        socket.On("control", response => Raise(socket, ReadControl(response)));
        return socket;
    }

    // Without internet neither a message nor a goodbye ever gets an answer.
    private static readonly TimeSpan EmitLimit = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan CloseLimit = TimeSpan.FromSeconds(3);

    public async Task EmitAsync(string eventName, object? payload, CancellationToken ct = default)
    {
        SocketIO socket;
        lock (_gate)
        {
            socket = _socket ?? throw new InvalidOperationException("Socket is not connected.");
        }

        if (payload is null)
        {
            await socket.EmitAsync(eventName).WaitAsync(EmitLimit, ct);
        }
        else
        {
            await socket.EmitAsync(eventName, payload).WaitAsync(EmitLimit, ct);
        }
    }

    public async Task DisconnectAsync(CancellationToken ct = default)
    {
        SocketIO? socket;
        lock (_gate)
        {
            _attempts++;
            socket = _socket;
            _socket = null;
        }

        if (socket is null)
        {
            return;
        }

        try
        {
            await socket.DisconnectAsync().WaitAsync(CloseLimit, ct);
        }
        catch (TimeoutException)
        {
            // Nobody answers; disposing closes our side.
        }
        finally
        {
            socket.Dispose();
        }
    }

    public async ValueTask DisposeAsync()
    {
        await DisconnectAsync();
    }

    // A socket that was closed or replaced on purpose can still deliver late
    // events. They belong to an old connection and must not end the new one.
    private bool IsCurrent(SocketIO socket)
    {
        lock (_gate)
        {
            return ReferenceEquals(_socket, socket);
        }
    }

    private void Raise(SocketIO socket, SocketEvent socketEvent)
    {
        if (IsCurrent(socket))
        {
            EventReceived?.Invoke(this, socketEvent);
        }
    }

    private void RaiseDisconnected(SocketIO socket, string reason)
    {
        if (IsCurrent(socket))
        {
            Disconnected?.Invoke(this, reason);
        }
    }

    private static int ReadClients(SocketIOResponse response)
    {
        try
        {
            var element = response.GetValue<JsonElement>();
            if (element.ValueKind == JsonValueKind.Object &&
                element.TryGetProperty("clients", out var clients) &&
                clients.TryGetInt32(out var value))
            {
                return value;
            }
        }
        catch
        {
            // Fall through to the scalar/string forms.
        }

        try
        {
            if (int.TryParse(response.ToString(), out var value))
            {
                return value;
            }
        }
        catch
        {
            // Ignore malformed payloads.
        }

        return 0;
    }

    private static bool ReadServerConnected(SocketIOResponse response)
    {
        try
        {
            var element = response.GetValue<JsonElement>();
            return element.ValueKind == JsonValueKind.Object &&
                   element.TryGetProperty("serverConnected", out var connected) &&
                   connected.ValueKind == JsonValueKind.True;
        }
        catch
        {
            return false;
        }
    }

    private static string? ReadString(SocketIOResponse response)
    {
        try
        {
            var element = response.GetValue<JsonElement>();
            if (element.ValueKind == JsonValueKind.String)
            {
                return element.GetString();
            }

            return element.ValueKind == JsonValueKind.Object ? element.GetRawText() : element.ToString();
        }
        catch
        {
            try
            {
                return response.ToString();
            }
            catch
            {
                return null;
            }
        }
    }

    private static ControlEvent ReadControl(SocketIOResponse response)
    {
        try
        {
            var element = response.GetValue<JsonElement>();
            if (element.ValueKind == JsonValueKind.String)
            {
                return new ControlEvent(element.GetString(), null);
            }

            if (element.ValueKind == JsonValueKind.Object)
            {
                int? timeLeft = null;
                if (element.TryGetProperty("timeLeft", out var time) && time.TryGetInt32(out var parsed))
                {
                    timeLeft = parsed;
                }

                string? video = null;
                if (element.TryGetProperty("video", out var videoElement) && videoElement.ValueKind == JsonValueKind.String)
                {
                    video = videoElement.GetString();
                }

                return new ControlEvent(video, timeLeft);
            }
        }
        catch
        {
            // Ignore malformed payloads.
        }

        return new ControlEvent(null, null);
    }
}
