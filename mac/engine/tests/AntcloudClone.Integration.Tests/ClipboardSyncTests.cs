using System.Net;
using System.Net.Sockets;
using System.Text;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public sealed class ClipboardSyncTests
{

    private sealed class StaticLocator(string? address) : ITailscaleLocator
    {
        public Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
            => Task.FromResult(address);
    }

    private sealed class GatedLocator : ITailscaleLocator
    {
        private readonly TaskCompletionSource<string?> _address = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public void Release(string? address) => _address.TrySetResult(address);

        public Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
            => _address.Task.WaitAsync(ct);
    }

    private sealed class FakeClipboard : IClipboardAccess
    {
        private readonly object _gate = new();
        private long _changeCount = 1;
        private string? _text;
        private bool _concealed;
        private int _reads;
        private int _changeCountReads;
        private TaskCompletionSource<string> _nextWrite = NewSignal();

        public int Reads
        {
            get { lock (_gate) { return _reads; } }
        }

        public int ChangeCountReads
        {
            get { lock (_gate) { return _changeCountReads; } }
        }

        public void SetLocal(string text, bool concealed = false)
        {
            lock (_gate)
            {
                _text = text;
                _concealed = concealed;
                _changeCount++;
            }
        }

        public Task<long> GetChangeCountAsync(CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            lock (_gate)
            {
                _changeCountReads++;
                return Task.FromResult(_changeCount);
            }
        }

        public Task<string?> ReadTextAsync(CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            lock (_gate)
            {
                _reads++;
                return Task.FromResult(_concealed ? null : _text);
            }
        }

        public Task WriteTextAsync(string text, CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            TaskCompletionSource<string> signal;
            lock (_gate)
            {
                _text = text;
                _concealed = false;
                _changeCount++;
                signal = _nextWrite;
                _nextWrite = NewSignal();
            }

            signal.TrySetResult(text);
            return Task.CompletedTask;
        }

        public async Task<string> WaitForWriteAsync(TimeSpan timeout)
        {
            Task<string> pending;
            lock (_gate)
            {
                pending = _nextWrite.Task;
            }

            if (await Task.WhenAny(pending, Task.Delay(timeout)) != pending)
            {
                throw new TimeoutException("clipboard write was not observed");
            }

            return await pending;
        }

        private static TaskCompletionSource<string> NewSignal()
            => new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    private sealed class FakeAgentServer : IAsyncDisposable
    {
        private readonly TcpListener _listener;

        public FakeAgentServer()
        {
            _listener = new TcpListener(IPAddress.Loopback, 0);
            _listener.Start();
        }

        public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

        public async Task<TcpClient> AcceptAsync(TimeSpan timeout)
        {
            using var cts = new CancellationTokenSource(timeout);
            return await _listener.AcceptTcpClientAsync(cts.Token);
        }

        public static async Task WriteFrameAsync(NetworkStream stream, string text, CancellationToken ct = default)
        {
            var payload = Encoding.UTF8.GetBytes(text);
            var frame = new byte[payload.Length + 4];
            frame[0] = (byte)(payload.Length >> 24);
            frame[1] = (byte)(payload.Length >> 16);
            frame[2] = (byte)(payload.Length >> 8);
            frame[3] = (byte)payload.Length;
            Buffer.BlockCopy(payload, 0, frame, 4, payload.Length);
            await stream.WriteAsync(frame, ct);
            await stream.FlushAsync(ct);
        }

        public static async Task<string?> ReadFrameAsync(NetworkStream stream, TimeSpan timeout)
        {
            using var cts = new CancellationTokenSource(timeout);
            try
            {
                var header = new byte[4];
                if (!await ReadExactAsync(stream, header, cts.Token))
                {
                    return null;
                }

                var length = (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
                var data = new byte[length];
                if (!await ReadExactAsync(stream, data, cts.Token))
                {
                    return null;
                }

                return Encoding.UTF8.GetString(data);
            }
            catch (OperationCanceledException)
            {
                return null;
            }
            catch (IOException)
            {
                return null;
            }
        }

        private static async Task<bool> ReadExactAsync(NetworkStream stream, byte[] buffer, CancellationToken ct)
        {
            var offset = 0;
            while (offset < buffer.Length)
            {
                var read = await stream.ReadAsync(buffer.AsMemory(offset, buffer.Length - offset), ct);
                if (read <= 0)
                {
                    return false;
                }

                offset += read;
            }

            return true;
        }

        public ValueTask DisposeAsync()
        {
            _listener.Stop();
            return ValueTask.CompletedTask;
        }
    }

    [Fact]
    public async Task The_same_text_copied_again_after_a_picture_is_sent_again()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();
        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();
        clipboard.SetLocal("A");
        Assert.Equal("A", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));

        clipboard.SetLocal("");
        await Task.Delay(1200);
        clipboard.SetLocal("A");

        Assert.Equal("A", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(3)));
    }

    [Fact]
    public async Task Text_that_is_too_long_says_so_in_the_stream()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        var notes = new System.Collections.Concurrent.ConcurrentQueue<string>();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port, note: notes.Enqueue);
        sync.Start();
        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();
        clipboard.SetLocal("before");
        Assert.Equal("before", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));

        clipboard.SetLocal(new string('x', 1_100_000));
        await Task.Delay(1200);
        clipboard.SetLocal("after");

        Assert.Equal("after", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));
        Assert.Equal("Too much text to copy to your PC", Assert.Single(notes));
    }

    [Fact]
    public async Task Text_too_long_for_the_first_copy_after_a_link_says_so_once()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        clipboard.SetLocal(new string('x', 1_100_000));
        var notes = new System.Collections.Concurrent.ConcurrentQueue<string>();
        var log = new System.Collections.Concurrent.ConcurrentQueue<string>();
        using var sync = new ClipboardSync(
            new StaticLocator("127.0.0.1"), clipboard, log: log.Enqueue, port: server.Port, note: notes.Enqueue);
        sync.Start();

        using (var first = await server.AcceptAsync(TimeSpan.FromSeconds(5)))
        {
            await Wait.UntilAsync(() => !notes.IsEmpty, 5000);
        }

        using var second = await server.AcceptAsync(TimeSpan.FromSeconds(15));
        await Task.Delay(500);

        Assert.Equal("Too much text to copy to your PC", Assert.Single(notes));
        Assert.Contains(log, line => line.Contains("over 1 MB", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Local_text_is_sent_to_the_agent()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();

        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();

        clipboard.SetLocal("hello from the mac");

        Assert.Equal("hello from the mac", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));
    }

    [Fact]
    public async Task Remote_text_is_written_to_the_clipboard()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();

        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();

        await FakeAgentServer.WriteFrameAsync(stream, "hello from the vm");

        Assert.Equal("hello from the vm", await clipboard.WaitForWriteAsync(TimeSpan.FromSeconds(5)));
    }

    [Fact]
    public async Task Applied_remote_text_is_not_sent_back()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();

        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();

        await FakeAgentServer.WriteFrameAsync(stream, "remote text");
        Assert.Equal("remote text", await clipboard.WaitForWriteAsync(TimeSpan.FromSeconds(5)));

        // The write bumps the local change count, so the poller sees it; it must
        // recognise its own write and not echo it back.
        await Task.Delay(1200);
        Assert.False(stream.DataAvailable);

        // A genuinely new local copy still flows.
        clipboard.SetLocal("local text");
        Assert.Equal("local text", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));
        await Task.Delay(600);
        Assert.False(stream.DataAvailable);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Only_a_short_drop_keeps_old_text_from_being_sent_again(bool shortDrop)
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port)
        {
            SettleTime = TimeSpan.Zero,
            ShortDrop = shortDrop ? TimeSpan.FromSeconds(30) : TimeSpan.Zero
        };
        sync.Start();
        using (var first = await server.AcceptAsync(TimeSpan.FromSeconds(5)))
        {
            clipboard.SetLocal("old mac text");
            Assert.Equal("old mac text", await FakeAgentServer.ReadFrameAsync(first.GetStream(), TimeSpan.FromSeconds(5)));
            await Task.Delay(50);
        }

        using var second = await server.AcceptAsync(TimeSpan.FromSeconds(15));
        await Task.Delay(1000);
        clipboard.SetLocal("new mac text");

        Assert.Equal(
            shortDrop ? "new mac text" : "old mac text",
            await FakeAgentServer.ReadFrameAsync(second.GetStream(), TimeSpan.FromSeconds(5)));
    }

    [Fact]
    public async Task Text_sent_just_before_a_drop_is_sent_again()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();
        using (var first = await server.AcceptAsync(TimeSpan.FromSeconds(5)))
        {
            clipboard.SetLocal("just copied");
            Assert.Equal("just copied", await FakeAgentServer.ReadFrameAsync(first.GetStream(), TimeSpan.FromSeconds(5)));
        }

        using var second = await server.AcceptAsync(TimeSpan.FromSeconds(15));
        Assert.Equal("just copied", await FakeAgentServer.ReadFrameAsync(second.GetStream(), TimeSpan.FromSeconds(5)));
    }

    [Fact]
    public async Task Concealed_pasteboard_is_never_sent()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();

        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();

        clipboard.SetLocal("hunter2-secret", concealed: true);
        await Task.Delay(1000);

        Assert.True(clipboard.Reads > 0);
        Assert.False(stream.DataAvailable);

        clipboard.SetLocal("visible text");
        Assert.Equal("visible text", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));
    }

    [Fact]
    public async Task Reconnects_after_the_agent_drops()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();

        var first = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        first.Dispose();

        using var second = await server.AcceptAsync(TimeSpan.FromSeconds(10));
        var stream = second.GetStream();

        clipboard.SetLocal("after reconnect");
        Assert.Equal("after reconnect", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));
    }

    [Fact]
    public async Task Polling_waits_for_the_link_and_sends_text_copied_before_it()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        var locator = new GatedLocator();
        using var sync = new ClipboardSync(locator, clipboard, port: server.Port);
        sync.Start();

        clipboard.SetLocal("copied while offline");
        await Task.Delay(600);
        Assert.Equal(0, clipboard.ChangeCountReads);

        locator.Release("127.0.0.1");
        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();
        Assert.Equal("copied while offline", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));

        clipboard.SetLocal("copied once linked");
        Assert.Equal("copied once linked", await FakeAgentServer.ReadFrameAsync(stream, TimeSpan.FromSeconds(5)));
        Assert.True(clipboard.ChangeCountReads > 0);
    }

    [Fact]
    public async Task Clipboard_text_is_not_read_until_the_agent_link_is_open()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        var locator = new GatedLocator();
        using var sync = new ClipboardSync(locator, clipboard, port: server.Port);
        sync.Start();

        clipboard.SetLocal("copied before the link");
        await Task.Delay(600);
        Assert.Equal(0, clipboard.Reads);

        locator.Release("127.0.0.1");
        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(
            "copied before the link",
            await FakeAgentServer.ReadFrameAsync(client.GetStream(), TimeSpan.FromSeconds(5)));
        Assert.True(clipboard.Reads > 0);
    }

    [Fact]
    public async Task Stop_disconnects_and_stops_syncing()
    {
        await using var server = new FakeAgentServer();
        var clipboard = new FakeClipboard();
        using var sync = new ClipboardSync(new StaticLocator("127.0.0.1"), clipboard, port: server.Port);
        sync.Start();

        using var client = await server.AcceptAsync(TimeSpan.FromSeconds(5));
        var stream = client.GetStream();

        sync.Stop();
        clipboard.SetLocal("ignored after stop");
        await Task.Delay(800);

        Assert.False(stream.DataAvailable);

        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var buffer = new byte[1];
        Assert.Equal(0, await stream.ReadAsync(buffer, cts.Token));
    }
}
