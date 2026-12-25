using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;

namespace AntcloudClone.Integration.Tests;

/// <summary>Stands in for Antcloud's control server: engine.io 4 over a WebSocket on this computer.</summary>
internal sealed class LocalSocketServer : IDisposable
{
    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly object _gate = new();
    private readonly List<TcpClient> _clients = [];
    private readonly HashSet<int> _open = [];
    private int _connections;

    public LocalSocketServer()
    {
        _listener.Start();
        Url = $"ws://127.0.0.1:{((IPEndPoint)_listener.LocalEndpoint).Port}";
        _ = Task.Run(AcceptAsync);
    }

    public string Url { get; }

    /// <summary>What connection number n hears right after it joins.</summary>
    public Func<int, string[]> Greeting { get; init; } = _ => [];

    /// <summary>False: every connection is cut at once, as without internet.</summary>
    public volatile bool Reachable = true;

    /// <summary>The pace of the server's pings; null for none.</summary>
    public TimeSpan? PingEvery { get; init; }

    /// <summary>False: the connections stay open and nothing comes any more.</summary>
    public volatile bool Pinging = true;

    public int Connections => Volatile.Read(ref _connections);

    public int Open
    {
        get
        {
            lock (_gate)
            {
                return _open.Count;
            }
        }
    }

    public void CutAll()
    {
        lock (_gate)
        {
            _clients.ForEach(Cut);
            _clients.Clear();
        }
    }

    public void Dispose()
    {
        _listener.Stop();
        CutAll();
    }

    private static void Cut(TcpClient client)
    {
        try
        {
            client.Client.LingerState = new LingerOption(true, 0);
            client.Close();
        }
        catch (ObjectDisposedException)
        {
            // Already gone.
        }
    }

    private async Task AcceptAsync()
    {
        try
        {
            while (true)
            {
                var client = await _listener.AcceptTcpClientAsync();
                if (Reachable)
                {
                    _ = Task.Run(() => ServeAsync(client));
                }
                else
                {
                    Cut(client);
                }
            }
        }
        catch (Exception ex) when (ex is SocketException or ObjectDisposedException)
        {
            // Disposed.
        }
    }

    private async Task ServeAsync(TcpClient client)
    {
        var number = 0;
        try
        {
            var stream = client.GetStream();
            var head = new StringBuilder();
            var one = new byte[1];
            while (!head.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal))
            {
                if (await stream.ReadAsync(one) == 0)
                {
                    return;
                }

                head.Append((char)one[0]);
            }

            var key = head.ToString().Split("\r\n")
                .First(line => line.StartsWith("Sec-WebSocket-Key", StringComparison.OrdinalIgnoreCase))
                .Split(':', 2)[1].Trim();
            var accept = Convert.ToBase64String(SHA1.HashData(
                Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
            await stream.WriteAsync(Encoding.ASCII.GetBytes(
                "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
                $"Sec-WebSocket-Accept: {accept}\r\n\r\n"));
            using var socket = WebSocket.CreateFromStream(stream, true, null, Timeout.InfiniteTimeSpan);
            lock (_gate)
            {
                number = ++_connections;
                _open.Add(number);
                _clients.Add(client);
            }

            await SendAsync(socket, $"0{{\"sid\":\"s{number}\",\"upgrades\":[],\"pingInterval\":25000,\"pingTimeout\":20000}}");
            var buffer = new byte[8192];
            while (true)
            {
                var received = await socket.ReceiveAsync(buffer, CancellationToken.None);
                if (received.MessageType == WebSocketMessageType.Close)
                {
                    return;
                }

                if (Encoding.UTF8.GetString(buffer, 0, received.Count).StartsWith("40", StringComparison.Ordinal))
                {
                    await SendAsync(socket, $"40{{\"sid\":\"x{number}\"}}");
                    foreach (var line in Greeting(number))
                    {
                        await SendAsync(socket, line);
                    }

                    if (PingEvery is { } pace)
                    {
                        _ = PingAsync(socket, pace);
                    }
                }
            }
        }
        catch (Exception)
        {
            // Cut.
        }
        finally
        {
            lock (_gate)
            {
                _open.Remove(number);
            }
        }
    }

    private async Task PingAsync(WebSocket socket, TimeSpan pace)
    {
        try
        {
            while (true)
            {
                await Task.Delay(pace);
                if (Pinging)
                {
                    await SendAsync(socket, "2");
                }
            }
        }
        catch (Exception)
        {
            // Closed.
        }
    }

    private static Task SendAsync(WebSocket socket, string text)
        => socket.SendAsync(Encoding.UTF8.GetBytes(text), WebSocketMessageType.Text, true, CancellationToken.None);
}
