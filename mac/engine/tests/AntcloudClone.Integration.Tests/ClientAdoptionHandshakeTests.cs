using System.Diagnostics;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using AntcloudClone.Infrastructure.Client;

namespace AntcloudClone.Integration.Tests;

/// <summary>
/// V-6: adopting a running client must be gated on a real liveness handshake.
/// The client exposes "antcloud-ipc" and answers {"cmd":"ping"} with a pong
/// (app/backend/ipcmanager.cpp); a zombie process, a foreign pipe owner or a
/// stalled event loop must never be adopted.
/// </summary>
public class ClientAdoptionHandshakeTests
{
    private static string NewPipeName() => "ac-probe-" + Guid.NewGuid().ToString("N")[..12];

    private sealed class ClientPipe : IDisposable
    {
        private readonly NamedPipeServerStream _server;
        private readonly Task _serve;

        private ClientPipe(NamedPipeServerStream server, Task serve)
        {
            _server = server;
            _serve = serve;
        }

        public static ClientPipe Start(string name, int reportedPid, bool answerPing)
        {
            var server = new NamedPipeServerStream(
                name,
                PipeDirection.InOut,
                1,
                PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous,
                4096,
                4096);

            var serve = Task.Run(async () =>
            {
                try
                {
                    await server.WaitForConnectionAsync();
                    var hello = JsonSerializer.Serialize(new
                    {
                        type = "hello",
                        pid = reportedPid,
                        role = "stream"
                    });
                    await server.WriteAsync(Encoding.UTF8.GetBytes(hello + "\n"));
                    await server.FlushAsync();

                    if (!answerPing)
                    {
                        // Accept the connection, then stall like a hung client.
                        await Task.Delay(TimeSpan.FromSeconds(5));
                        return;
                    }

                    var command = await ReadLineAsync(server);
                    if (command.Contains("\"cmd\":\"ping\"", StringComparison.Ordinal))
                    {
                        await server.WriteAsync(Encoding.UTF8.GetBytes("{\"type\":\"pong\"}\n"));
                        await server.FlushAsync();
                    }
                }
                catch
                {
                    // The probe may disconnect first; that is the case under test.
                }
            });

            return new ClientPipe(server, serve);
        }

        private static async Task<string> ReadLineAsync(Stream stream)
        {
            var buffer = new List<byte>(64);
            var single = new byte[1];
            while (buffer.Count < 4096)
            {
                var read = await stream.ReadAsync(single.AsMemory(0, 1));
                if (read == 0 || single[0] == (byte)'\n')
                {
                    break;
                }

                buffer.Add(single[0]);
            }

            return Encoding.UTF8.GetString(buffer.ToArray());
        }

        public void Dispose()
        {
            try
            {
                _serve.Wait(TimeSpan.FromSeconds(6));
            }
            catch
            {
                // Best effort.
            }

            _server.Dispose();
        }
    }

    [Fact]
    public void Probe_accepts_a_pong_from_the_matching_process()
    {
        var name = NewPipeName();
        using var server = ClientPipe.Start(name, Environment.ProcessId, answerPing: true);

        Assert.True(QtClientHandshake.TryProbe(Environment.ProcessId, TimeSpan.FromSeconds(2), name));
    }

    [Fact]
    public void Probe_rejects_a_pipe_owned_by_a_different_process()
    {
        var name = NewPipeName();
        using var server = ClientPipe.Start(name, Environment.ProcessId + 1, answerPing: true);

        Assert.False(QtClientHandshake.TryProbe(Environment.ProcessId, TimeSpan.FromSeconds(2), name));
    }

    [Fact]
    public void Probe_rejects_a_stalled_client_within_the_timeout()
    {
        var name = NewPipeName();
        using var server = ClientPipe.Start(name, Environment.ProcessId, answerPing: false);
        var stopwatch = Stopwatch.StartNew();

        var alive = QtClientHandshake.TryProbe(Environment.ProcessId, TimeSpan.FromMilliseconds(400), name);

        stopwatch.Stop();
        Assert.False(alive);
        Assert.True(stopwatch.Elapsed < TimeSpan.FromSeconds(3),
            $"probe waited {stopwatch.Elapsed.TotalSeconds:0.0}s for a stalled client");
    }

    [Fact]
    public void Probe_returns_false_when_no_client_is_listening()
    {
        var stopwatch = Stopwatch.StartNew();

        var alive = QtClientHandshake.TryProbe(Environment.ProcessId, TimeSpan.FromMilliseconds(400), NewPipeName());

        Assert.False(alive);
        Assert.True(stopwatch.Elapsed < TimeSpan.FromSeconds(3));
    }
}
