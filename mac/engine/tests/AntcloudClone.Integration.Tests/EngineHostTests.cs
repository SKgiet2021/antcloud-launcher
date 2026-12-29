using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using AntcloudClone.Host;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Integration.Tests;

public sealed class EngineHostTests
{
    [Theory]
    [InlineData("session.login")]
    [InlineData("session.start")]
    public async Task Review_an_error_does_not_expose_the_account_to_the_page(string method)
    {
        var input = new TestInput();
        var output = new LineOutput();
        const string message = "Failed for owner@example.invalid at 192.0.2.9";
        var host = new EngineHost(input, output, (_, _, _) => Task.FromException<object?>(
            method == "session.login" ? new NovaBridgeException("invalid", message) : new IOException(message)));
        input.Enqueue(CallLine(1, method));
        input.Complete();
        await host.RunAsync();
        var error = (await ReadJsonAsync(output)).GetProperty("error").GetString();
        Assert.Contains("Failed", error);
        Assert.DoesNotContain("owner@", error);
        Assert.DoesNotContain("192.0.2.9", error);
    }

    [Theory]
    [InlineData("client=/Users/Example Owner/Applications/Test.app", "Example Owner")]
    [InlineData("request?refreshToken=placeholder&retry=1", "placeholder")]
    [InlineData("{\"access_token\":\"placeholder\"}", "placeholder")]
    [InlineData("connect [2001:db8::ff]:443", "2001:db8")]
    public void Review_diagnostics_hide_private_details(string line, string privatePart)
    {
        var logs = new HostLogBuffer();
        logs.Add("info", line);
        Assert.DoesNotContain(privatePart, Assert.Single(logs.Snapshot()).Msg);
    }

    [Fact]
    public async Task Call_returns_a_response_matching_id_and_result()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var errors = new StringWriter();
        var host = new EngineHost(
            input,
            output,
            (method, payload, ct) => Task.FromResult<object?>(new
            {
                method,
                name = payload?.GetProperty("name").GetString()
            }),
            errors: errors);
        var run = host.RunAsync();

        input.Enqueue(CallLine(7, "session.current", new { name = "demo" }));

        var root = await ReadJsonAsync(output);
        Assert.True(root.GetProperty("__nova_response").GetBoolean());
        Assert.Equal(7, root.GetProperty("id").GetInt64());
        Assert.Equal("session.current", root.GetProperty("result").GetProperty("method").GetString());
        Assert.Equal("demo", root.GetProperty("result").GetProperty("name").GetString());
        Assert.Equal(JsonValueKind.Null, root.GetProperty("error").ValueKind);

        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.Equal(string.Empty, errors.ToString());
    }

    [Fact]
    public async Task Login_methods_report_the_message_and_other_bridge_errors_report_the_code()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var host = new EngineHost(
            input,
            output,
            (method, payload, ct) => method == "crash"
                ? Task.FromException<object?>(new InvalidOperationException("boom"))
                : Task.FromException<object?>(new NovaBridgeException("wrongToken", "Your password was wrong.")));
        var run = host.RunAsync();

        var calls = new (long Id, string Method)[]
        {
            (1, "session.login"),
            (2, "session.loginWithRefresh"),
            (3, "session.loginWithOtp"),
            (4, "session.importSaved"),
            (5, "session.sendOtp"),
            (6, "session.forgotPassword"),
            (7, "session.start"),
            (8, "crash")
        };
        input.Enqueue(string.Concat(calls.Select(call => CallLine(call.Id, call.Method))));

        var byId = new Dictionary<long, JsonElement>();
        while (byId.Count < calls.Length)
        {
            var root = await ReadJsonAsync(output);
            if (root.TryGetProperty("__nova_response", out var marker) && marker.ValueKind == JsonValueKind.True)
            {
                byId[root.GetProperty("id").GetInt64()] = root;
            }
        }

        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));

        foreach (var id in new long[] { 1, 2, 3, 4, 5, 6 })
        {
            Assert.Equal("Your password was wrong.", byId[id].GetProperty("error").GetString());
            Assert.Equal(JsonValueKind.Null, byId[id].GetProperty("result").ValueKind);
        }

        Assert.Equal("wrongToken", byId[7].GetProperty("error").GetString());
        Assert.Equal(JsonValueKind.Null, byId[7].GetProperty("result").ValueKind);
        Assert.Equal("boom", byId[8].GetProperty("error").GetString());
    }

    [Fact]
    public async Task Emitted_events_are_written_as_nova_event_lines()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var host = new EngineHost(input, output, (_, _, _) => Task.FromResult<object?>(null));

        host.Emit("session.snapshotChanged", new { state = "Ready", note = "héllo" });

        var root = await ReadJsonAsync(output);
        Assert.True(root.GetProperty("__nova_event").GetBoolean());
        Assert.Equal("session.snapshotChanged", root.GetProperty("event").GetString());
        Assert.Equal("Ready", root.GetProperty("payload").GetProperty("state").GetString());
        Assert.Equal("héllo", root.GetProperty("payload").GetProperty("note").GetString());

        input.Complete();
        await host.RunAsync().WaitAsync(TimeSpan.FromSeconds(2));
    }

    [Fact]
    public async Task Calls_run_concurrently()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var slowStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var releaseSlow = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var host = new EngineHost(input, output, async (method, payload, ct) =>
        {
            if (method == "slow")
            {
                slowStarted.TrySetResult();
                await releaseSlow.Task.WaitAsync(ct);
                return (object?)"slow-done";
            }

            return "fast-done";
        });
        var run = host.RunAsync();

        input.Enqueue(CallLine(1, "slow"));
        await slowStarted.Task.WaitAsync(TimeSpan.FromSeconds(2));
        input.Enqueue(CallLine(2, "fast"));

        // The fast call must be answered while the slow one is still parked.
        var fast = await ReadJsonAsync(output);
        Assert.Equal(2, fast.GetProperty("id").GetInt64());
        Assert.Equal("fast-done", fast.GetProperty("result").GetString());

        releaseSlow.TrySetResult();
        var slow = await ReadJsonAsync(output);
        Assert.Equal(1, slow.GetProperty("id").GetInt64());
        Assert.Equal("slow-done", slow.GetProperty("result").GetString());

        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));
    }

    [Fact]
    public async Task Malformed_lines_are_logged_to_stderr_and_skipped()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var errors = new StringWriter();
        var host = new EngineHost(
            input,
            output,
            (method, _, _) => Task.FromResult<object?>(method),
            errors: errors);
        var run = host.RunAsync();

        input.Enqueue("not json\n");
        input.Enqueue("[]\n");
        input.Enqueue("{\"__nova_call\":true,\"id\":\"x\",\"method\":\"a\"}\n");
        input.Enqueue("{\"unrelated\":true}\n");
        input.Enqueue("\n");
        input.Enqueue(CallLine(11, "ok"));

        var response = await ReadJsonAsync(output);
        Assert.Equal(11, response.GetProperty("id").GetInt64());
        Assert.Equal("ok", response.GetProperty("result").GetString());

        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));

        var log = errors.ToString();
        Assert.Contains("malformed", log);
        Assert.True(log.Split('\n', StringSplitOptions.RemoveEmptyEntries).Length >= 5);
        Assert.Equal(1, CountJsonLines(output.Bytes()));
    }

    [Fact]
    public async Task Host_call_round_trips_through_a_host_response()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var host = new EngineHost(
            input,
            output,
            (_, _, _) => Task.FromResult<object?>(null),
            hostCallTimeout: TimeSpan.FromSeconds(2));
        var run = host.RunAsync();

        var call = host.CallHostAsync("clipboard.read", new { reason = "test" });

        var line = await ReadJsonAsync(output);
        Assert.True(line.GetProperty("__host_call").GetBoolean());
        var id = line.GetProperty("id").GetInt64();
        Assert.Equal("clipboard.read", line.GetProperty("method").GetString());
        Assert.Equal("test", line.GetProperty("payload").GetProperty("reason").GetString());

        input.Enqueue(
            $"{{\"__host_response\":true,\"id\":{id},\"result\":{{\"text\":\"hello\"}},\"error\":null}}\n");
        var result = await call.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.NotNull(result);
        Assert.Equal("hello", result!.Value.GetProperty("text").GetString());

        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));
    }

    [Fact]
    public async Task Host_call_error_response_fails_the_call()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var host = new EngineHost(
            input,
            output,
            (_, _, _) => Task.FromResult<object?>(null),
            hostCallTimeout: TimeSpan.FromSeconds(2));
        var run = host.RunAsync();

        var call = host.CallHostAsync("shell.openUrl", new { url = "https://antcloud.co/pricing" });
        var line = await ReadJsonAsync(output);
        var id = line.GetProperty("id").GetInt64();
        input.Enqueue(
            $"{{\"__host_response\":true,\"id\":{id},\"result\":null,\"error\":\"no handler\"}}\n");

        var error = await Assert.ThrowsAsync<InvalidOperationException>(
            () => call.WaitAsync(TimeSpan.FromSeconds(2)));
        Assert.Contains("no handler", error.Message);

        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));
    }

    [Fact]
    public async Task Host_call_times_out_when_the_host_does_not_answer()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var errors = new StringWriter();
        var host = new EngineHost(
            input,
            output,
            (_, _, _) => Task.FromResult<object?>(null),
            errors: errors,
            hostCallTimeout: TimeSpan.FromMilliseconds(150));
        var run = host.RunAsync();

        var stopwatch = Stopwatch.StartNew();
        var call = host.CallHostAsync("shell.openUrl", new { url = "https://antcloud.co/pricing" });
        var line = await ReadJsonAsync(output);
        var id = line.GetProperty("id").GetInt64();

        var error = await Assert.ThrowsAsync<TimeoutException>(
            () => call.WaitAsync(TimeSpan.FromSeconds(2)));
        Assert.Contains("shell.openUrl", error.Message);
        Assert.True(stopwatch.Elapsed < TimeSpan.FromSeconds(2));

        // A late answer must not break the loop.
        input.Enqueue(
            $"{{\"__host_response\":true,\"id\":{id},\"result\":null,\"error\":null}}\n");
        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.Contains("unknown id", errors.ToString());
    }

    [Fact]
    public async Task Run_returns_when_input_ends()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var host = new EngineHost(input, output, (_, _, _) => Task.FromResult<object?>(null));

        input.Complete();
        await host.RunAsync().WaitAsync(TimeSpan.FromSeconds(2));
        Assert.True(host.InputClosed.IsCompletedSuccessfully);
    }

    [Fact]
    public async Task Prewritten_calls_are_answered_before_eof_returns()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var host = new EngineHost(
            input,
            output,
            (_, _, _) => Task.FromResult<object?>("done"));

        input.Enqueue(CallLine(5, "session.current"));
        input.Complete();
        await host.RunAsync().WaitAsync(TimeSpan.FromSeconds(2));

        var response = await ReadJsonAsync(output);
        Assert.Equal(5, response.GetProperty("id").GetInt64());
        Assert.Equal("done", response.GetProperty("result").GetString());
    }

    [Fact]
    public async Task Output_is_only_json_lines_without_a_bom()
    {
        var input = new TestInput();
        var output = new LineOutput();
        var host = new EngineHost(
            input,
            output,
            (method, payload, ct) => Task.FromResult<object?>(
                payload.HasValue ? payload.Value.Clone() : null));
        var run = host.RunAsync();

        host.Emit("héllo", new { text = "café" });
        // Hammering the single locked writer from many threads must not interleave lines.
        var emits = Enumerable.Range(0, 40)
            .Select(i => Task.Run(() => host.Emit("tick", new { i, text = "✓ " + i })))
            .ToArray();
        await Task.WhenAll(emits);

        input.Enqueue(CallLine(3, "echo", new { text = "café ✓" }));
        JsonElement response;
        while (true)
        {
            var next = await ReadJsonAsync(output);
            if (next.TryGetProperty("__nova_response", out var marker) && marker.ValueKind == JsonValueKind.True)
            {
                response = next;
                break;
            }
        }

        Assert.Equal(3, response.GetProperty("id").GetInt64());
        Assert.Equal("café ✓", response.GetProperty("result").GetProperty("text").GetString());

        input.Complete();
        await run.WaitAsync(TimeSpan.FromSeconds(2));

        var bytes = output.Bytes();
        Assert.False(bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF);
        var text = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true)
            .GetString(bytes);
        Assert.EndsWith("\n", text);
        var lines = text.Split('\n');
        Assert.Equal(42, lines.Length - 1); // 1 event + 40 ticks + 1 response
        foreach (var line in lines.Take(lines.Length - 1))
        {
            Assert.NotEqual(string.Empty, line);
            using var document = JsonDocument.Parse(line);
            Assert.Equal(JsonValueKind.Object, document.RootElement.ValueKind);
            Assert.True(
                document.RootElement.TryGetProperty("__nova_event", out _) ||
                document.RootElement.TryGetProperty("__nova_response", out _) ||
                document.RootElement.TryGetProperty("__host_call", out _));
        }
    }

    [Fact]
    public async Task Native_shell_maps_actions_to_host_calls()
    {
        var calls = new List<(string Method, JsonElement? Payload)>();
        var shell = new HostNativeShell((method, payload, ct) =>
        {
            JsonElement? element = payload is null
                ? null
                : JsonSerializer.SerializeToElement(payload, HostJson.Options);
            calls.Add((method, element));
            if (method == "clipboard.read")
            {
                using var document = JsonDocument.Parse("{\"text\":\"from-mac\"}");
                return Task.FromResult<JsonElement?>(document.RootElement.Clone());
            }

            return Task.FromResult<JsonElement?>(null);
        });

        shell.OpenPlans();
        shell.OpenSignup();
        shell.OpenSupport();
        shell.OpenUpdate();
        shell.OpenLinkSignIn("https://login.tailscale.com/a/1");
        shell.OpenMicSettings(access: true);
        shell.OpenMicSettings(access: false);
        shell.ShowInFolder("/tmp/video.mp4");
        shell.Minimize();
        shell.Maximize();
        shell.Close();
        shell.ShowStream();

        Assert.Equal("from-mac", await shell.ReadClipboardAsync());
        var paste = await shell.PasteClipboardAsync("text");
        Assert.False(paste.Ok);
        Assert.Contains("Start a stream first", paste.Message);

        Assert.Equal("shell.openUrl", calls[0].Method);
        Assert.Equal("https://antcloud.co/pricing", calls[0].Payload!.Value.GetProperty("url").GetString());
        Assert.Equal("https://antcloud.co/signup", calls[1].Payload!.Value.GetProperty("url").GetString());
        Assert.Equal("mailto:support@antcloud.co", calls[2].Payload!.Value.GetProperty("url").GetString());
        Assert.Equal("https://download.antcloud.co/Antcloudpc.msi", calls[3].Payload!.Value.GetProperty("url").GetString());
        Assert.Equal("https://login.tailscale.com/a/1", calls[4].Payload!.Value.GetProperty("url").GetString());

        Assert.Equal("shell.openSettings", calls[5].Method);
        Assert.Equal("microphone", calls[5].Payload!.Value.GetProperty("pane").GetString());
        Assert.Equal("shell.openSettings", calls[6].Method);
        Assert.Equal("sound", calls[6].Payload!.Value.GetProperty("pane").GetString());

        Assert.Equal("shell.revealFile", calls[7].Method);
        Assert.Equal("/tmp/video.mp4", calls[7].Payload!.Value.GetProperty("path").GetString());
        Assert.Equal("window.minimize", calls[8].Method);
        Assert.Equal("window.maximize", calls[9].Method);
        Assert.Equal("window.close", calls[10].Method);
        Assert.Equal("window.showStream", calls[11].Method);
        Assert.Equal("clipboard.read", calls[12].Method);
        Assert.Equal(13, calls.Count);
    }

    private static string CallLine(long id, string method, object? payload = null)
        => JsonSerializer.Serialize(
               new { __nova_call = true, id, method, payload }, HostJson.Options) + "\n";

    private static async Task<JsonElement> ReadJsonAsync(LineOutput output, int timeoutMs = 3000)
    {
        var line = await output.ReadLineAsync(timeoutMs);
        using var document = JsonDocument.Parse(line);
        return document.RootElement.Clone();
    }

    private static int CountJsonLines(byte[] bytes)
    {
        var text = Encoding.UTF8.GetString(bytes);
        return text.Split('\n', StringSplitOptions.RemoveEmptyEntries).Length;
    }

    /// <summary>An open-ended pipe-like input the test can feed a line at a time.</summary>
    private sealed class TestInput : Stream
    {
        private readonly Channel<byte[]> _chunks = Channel.CreateUnbounded<byte[]>();
        private byte[] _current = Array.Empty<byte>();
        private int _offset;

        public void Enqueue(string text) => _chunks.Writer.TryWrite(Encoding.UTF8.GetBytes(text));

        public void Complete() => _chunks.Writer.TryComplete();

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            while (_offset >= _current.Length)
            {
                if (!await _chunks.Reader.WaitToReadAsync(cancellationToken).ConfigureAwait(false))
                {
                    return 0;
                }

                if (_chunks.Reader.TryRead(out var next))
                {
                    _current = next;
                    _offset = 0;
                }
            }

            var count = Math.Min(buffer.Length, _current.Length - _offset);
            _current.AsMemory(_offset, count).CopyTo(buffer);
            _offset += count;
            return count;
        }

        public override int Read(byte[] buffer, int offset, int count)
            => ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    /// <summary>Collects output and hands out complete lines as they arrive.</summary>
    private sealed class LineOutput : Stream
    {
        private readonly object _gate = new();
        private readonly List<byte> _pending = new();
        private readonly List<byte> _all = new();
        private TaskCompletionSource _changed = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public override void Write(byte[] buffer, int offset, int count)
            => Write(buffer.AsSpan(offset, count));

        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
        {
            Write(buffer.Span);
            return ValueTask.CompletedTask;
        }

        private void Write(ReadOnlySpan<byte> span)
        {
            TaskCompletionSource changed;
            lock (_gate)
            {
                foreach (var value in span)
                {
                    _pending.Add(value);
                    _all.Add(value);
                }

                changed = _changed;
                _changed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            }

            changed.TrySetResult();
        }

        public async Task<string> ReadLineAsync(int timeoutMs = 3000)
        {
            var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
            while (true)
            {
                Task wait;
                lock (_gate)
                {
                    var newline = _pending.IndexOf((byte)'\n');
                    if (newline >= 0)
                    {
                        var line = Encoding.UTF8.GetString(_pending.GetRange(0, newline).ToArray());
                        _pending.RemoveRange(0, newline + 1);
                        return line;
                    }

                    wait = _changed.Task;
                }

                var remaining = deadline - DateTime.UtcNow;
                if (remaining <= TimeSpan.Zero)
                {
                    throw new TimeoutException("No protocol line arrived in time.");
                }

                try
                {
                    await wait.WaitAsync(remaining).ConfigureAwait(false);
                }
                catch (TimeoutException)
                {
                    // Loop once more to report a clearer error or catch a late line.
                }
            }
        }

        public byte[] Bytes()
        {
            lock (_gate)
            {
                return _all.ToArray();
            }
        }

        public override bool CanRead => false;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
    }
}
