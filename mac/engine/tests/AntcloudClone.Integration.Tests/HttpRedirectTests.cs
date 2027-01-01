using System.Net;
using System.Net.Sockets;
using System.Text;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Infrastructure.Api;
using AntcloudClone.Host;

namespace AntcloudClone.Integration.Tests;

public sealed class HttpRedirectTests
{
    private const string OkJson = "{\"user\":{\"id\":\"u1\"},\"token\":\"access\",\"refreshToken\":\"refresh\"}";

    [Theory]
    [InlineData(302, true)]
    [InlineData(307, false)]
    public async Task A_redirect_never_forwards_the_credentials_to_another_host(int statusCode, bool refresh)
    {
        await using var target = new LoopbackHttpServer(_ => Response(200, OkJson));
        await using var redirect = new LoopbackHttpServer(
            _ => $"HTTP/1.1 {statusCode} {(statusCode == 302 ? "Found" : "Temporary Redirect")}\r\n" +
                 $"Location: {target.Uri}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        using var http = Program.CreateHttpClient();
        var api = new AntcloudApiClient(http, redirect.Uri);

        Task call;
        if (refresh)
        {
            call = api.RefreshAsync("long-lived-sign-in-token");
        }
        else
        {
            call = api.LoginAsync("a@b.com", "secret-password");
        }

        var error = await Assert.ThrowsAsync<AntcloudApiException>(() => call);
        await Task.Delay(200);

        // A redirect is not an answer of the service, whichever status it had.
        Assert.Equal(502, error.StatusCode);
        Assert.Equal(1, redirect.Connections);
        Assert.Equal(0, target.Connections);
    }

    private static string Response(int statusCode, string body)
        => $"HTTP/1.1 {statusCode} {(statusCode == 200 ? "OK" : "Error")}\r\n" +
           "Content-Type: application/json\r\n" +
           $"Content-Length: {Encoding.UTF8.GetByteCount(body)}\r\n" +
           "Connection: close\r\n\r\n" +
           body;

    private sealed class LoopbackHttpServer : IAsyncDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly Func<string, string> _respond;
        private readonly CancellationTokenSource _cts = new();
        private readonly Task _acceptLoop;
        private int _connections;

        public LoopbackHttpServer(Func<string, string> respond)
        {
            _respond = respond;
            _listener.Start();
            Uri = new Uri($"http://127.0.0.1:{((IPEndPoint)_listener.LocalEndpoint).Port}/");
            _acceptLoop = Task.Run(AcceptLoopAsync);
        }

        public Uri Uri { get; }

        public int Connections => Volatile.Read(ref _connections);

        private async Task AcceptLoopAsync()
        {
            try
            {
                while (!_cts.IsCancellationRequested)
                {
                    var client = await _listener.AcceptTcpClientAsync(_cts.Token);
                    Interlocked.Increment(ref _connections);
                    _ = Task.Run(() => ServeAsync(client));
                }
            }
            catch (Exception ex) when (ex is OperationCanceledException or SocketException or ObjectDisposedException)
            {
                // Server stopped.
            }
        }

        private async Task ServeAsync(TcpClient client)
        {
            using (client)
            {
                try
                {
                    var stream = client.GetStream();
                    var bytes = new List<byte>();
                    var buffer = new byte[1024];
                    var headerEnd = -1;
                    while (headerEnd < 0)
                    {
                        var read = await stream.ReadAsync(buffer, _cts.Token);
                        if (read == 0)
                        {
                            return;
                        }

                        for (var i = 0; i < read; i++)
                        {
                            bytes.Add(buffer[i]);
                            var count = bytes.Count;
                            if (headerEnd < 0 && count >= 4 &&
                                bytes[count - 4] == (byte)'\r' && bytes[count - 3] == (byte)'\n' &&
                                bytes[count - 2] == (byte)'\r' && bytes[count - 1] == (byte)'\n')
                            {
                                headerEnd = count;
                            }
                        }
                    }

                    var header = Encoding.ASCII.GetString(bytes.ToArray(), 0, headerEnd);
                    var contentLength = 0;
                    foreach (var line in header.Split("\r\n"))
                    {
                        if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase) &&
                            int.TryParse(line["Content-Length:".Length..].Trim(), out var length))
                        {
                            contentLength = length;
                        }
                    }

                    var remaining = contentLength - (bytes.Count - headerEnd);
                    while (remaining > 0)
                    {
                        var read = await stream.ReadAsync(
                            buffer.AsMemory(0, Math.Min(buffer.Length, remaining)), _cts.Token);
                        if (read == 0)
                        {
                            break;
                        }

                        remaining -= read;
                    }

                    await stream.WriteAsync(Encoding.ASCII.GetBytes(_respond(header)), _cts.Token);
                    await stream.FlushAsync(_cts.Token);
                }
                catch (Exception ex) when (ex is OperationCanceledException or IOException or SocketException or ObjectDisposedException)
                {
                    // The peer closed first or the test ended.
                }
            }
        }

        public async ValueTask DisposeAsync()
        {
            _cts.Cancel();
            _listener.Stop();
            try
            {
                await _acceptLoop;
            }
            catch
            {
                // Stopped.
            }

            _cts.Dispose();
        }
    }
}
