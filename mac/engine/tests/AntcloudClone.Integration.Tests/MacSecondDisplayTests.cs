using System.Diagnostics;
using System.Net;
using System.Net.Http;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.SecondDisplay;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class MacSecondDisplayTests
{
    private static readonly TimeSpan FiveSeconds = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan ThreeSeconds = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan FourSeconds = TimeSpan.FromSeconds(4);
    private static readonly TimeSpan TenSeconds = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan ThreeMinutes = TimeSpan.FromMinutes(3);

    private sealed class ManualClock : IClock
    {
        private readonly object _gate = new();
        private readonly List<Pending> _pending = new();

        private sealed class Pending
        {
            public TimeSpan Delay;
            public TaskCompletionSource Tcs = new(TaskCreationOptions.RunContinuationsAsynchronously);
        }

        public DateTimeOffset UtcNow { get; set; } = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);

        public Task DelayAsync(TimeSpan delay, CancellationToken ct = default)
        {
            if (ct.IsCancellationRequested)
            {
                return Task.FromCanceled(ct);
            }

            var pending = new Pending { Delay = delay };
            lock (_gate)
            {
                _pending.Add(pending);
            }

            if (ct.CanBeCanceled)
            {
                ct.Register(() =>
                {
                    lock (_gate)
                    {
                        _pending.Remove(pending);
                    }

                    pending.Tcs.TrySetCanceled(ct);
                });
            }

            return pending.Tcs.Task;
        }

        public bool HasPending(TimeSpan delay)
        {
            lock (_gate)
            {
                return _pending.Any(p => p.Delay == delay);
            }
        }

        public int PendingCount
        {
            get
            {
                lock (_gate)
                {
                    return _pending.Count;
                }
            }
        }

        public void Fire(TimeSpan delay)
        {
            Pending? pending = null;
            lock (_gate)
            {
                var index = _pending.FindIndex(p => p.Delay == delay);
                if (index >= 0)
                {
                    pending = _pending[index];
                    _pending.RemoveAt(index);
                }
            }

            if (pending is null)
            {
                throw new InvalidOperationException($"No pending delay of {delay}.");
            }

            pending.Tcs.TrySetResult();
        }
    }

    private sealed class FakeStreamProcess : ISecondDisplayStreamProcess
    {
        private readonly TaskCompletionSource _exit = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public int Pid { get; set; } = 4242;
        public DateTimeOffset StartTime { get; set; } = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
        public bool HasExited { get; private set; }
        public bool AnotherAppRunning { get; set; }
        public bool Terminated { get; private set; }
        public bool Killed { get; private set; }
        public int TerminateCalls { get; private set; }
        public int KillCalls { get; private set; }
        public bool ExitOnTerminate { get; set; } = true;

        public Task WaitForExitAsync(CancellationToken ct = default) => _exit.Task;

        public void Terminate()
        {
            TerminateCalls++;
            Terminated = true;
            if (ExitOnTerminate)
            {
                Exit();
            }
        }

        public void Kill()
        {
            KillCalls++;
            Killed = true;
            Exit();
        }

        public void Exit()
        {
            if (HasExited)
            {
                return;
            }

            HasExited = true;
            _exit.TrySetResult();
        }
    }

    private sealed class FakeRunner : ISecondDisplayProcessRunner
    {
        private readonly object _gate = new();
        public List<IReadOnlyList<string>> RunArguments { get; } = new();
        public List<IReadOnlyList<string>> StreamArguments { get; } = new();
        public Queue<SecondDisplayRunResult> ListResults { get; } = new();
        public Queue<SecondDisplayRunResult> PairResults { get; } = new();
        public Queue<SecondDisplayRunResult> QuitResults { get; } = new();
        public FakeStreamProcess? NextStream { get; set; }
        public FakeStreamProcess? Stream { get; private set; }
        public Func<IReadOnlyList<string>, CancellationToken, Task<SecondDisplayRunResult>>? RunHandler { get; set; }
        public Func<IReadOnlyList<string>, CancellationToken, Task<ISecondDisplayStreamProcess>>? StartHandler { get; set; }
        public List<SecondDisplayProcessInfo> Leftovers { get; } = new();
        public List<int> KilledLeftovers { get; } = new();
        public int CancelledCalls { get; private set; }

        public void AddRun(string action, params string[] extra)
        {
            lock (_gate)
            {
                RunArguments.Add(extra.Prepend(action).ToArray());
            }
        }

        public List<string[]> Commands(string action)
        {
            lock (_gate)
            {
                return RunArguments
                    .Where(a => a.Count > 1 && a[1] == action)
                    .Select(a => a.ToArray())
                    .ToList();
            }
        }

        public async Task<SecondDisplayRunResult> RunAsync(
            IReadOnlyList<string> arguments, CancellationToken ct = default)
        {
            lock (_gate)
            {
                RunArguments.Add(arguments.ToArray());
            }

            try
            {
                if (RunHandler is not null)
                {
                    return await RunHandler(arguments, ct);
                }

                ct.ThrowIfCancellationRequested();
                var action = arguments.Count > 1 ? arguments[1] : string.Empty;
                var queue = action switch
                {
                    "list" => ListResults,
                    "pair" => PairResults,
                    "quit" => QuitResults,
                    _ => null
                };
                if (queue is not null && queue.Count > 0)
                {
                    return queue.Dequeue();
                }

                return action == "list"
                    ? new SecondDisplayRunResult(0, "{\"ok\":true,\"apps\":[]}")
                    : new SecondDisplayRunResult(0, "{\"ok\":true}");
            }
            catch (OperationCanceledException)
            {
                lock (_gate)
                {
                    CancelledCalls++;
                }

                return new SecondDisplayRunResult(-1, string.Empty, Canceled: true);
            }
        }

        public Task<ISecondDisplayStreamProcess> StartStreamAsync(
            IReadOnlyList<string> arguments, CancellationToken ct = default)
        {
            lock (_gate)
            {
                StreamArguments.Add(arguments.ToArray());
            }

            ct.ThrowIfCancellationRequested();
            if (StartHandler is not null)
            {
                return StartHandler(arguments, ct);
            }

            Stream = NextStream ?? new FakeStreamProcess();
            NextStream = null;
            return Task.FromResult<ISecondDisplayStreamProcess>(Stream);
        }

        public IReadOnlyList<SecondDisplayProcessInfo> FindLeftovers() => Leftovers;

        public void Kill(SecondDisplayProcessInfo process) => KilledLeftovers.Add(process.Pid);
    }

    private sealed class TestHttpHandler : HttpMessageHandler
    {
        public Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>>? Responder { get; set; }
        public List<string> Requests { get; } = new();

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Requests.Add(request.RequestUri!.ToString());
            if (Responder is not null)
            {
                return Responder(request, ct);
            }

            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("<ServerInfo/>")
            });
        }
    }

    private sealed class Harness : IDisposable
    {
        public ManualClock Clock { get; } = new();
        public FakeRunner Runner { get; } = new();
        public TestHttpHandler Handler { get; } = new();
        public HttpClient Http { get; }
        public SessionState Session { get; set; } = SessionState.Streaming;
        public bool Link { get; set; } = true;
        public List<string> Logs { get; } = new();
        public MacSecondDisplay Display { get; }

        public Harness()
        {
            Http = new HttpClient(Handler);
            Display = new MacSecondDisplay(
                "/fake/Antcloud",
                Runner,
                Clock,
                Http,
                () => Session,
                () => Link,
                (level, message) => Logs.Add(level + ": " + message));
        }

        public void Dispose()
        {
            Display.Dispose();
            Http.Dispose();
        }
    }

    private static SecondDisplayRunResult Json(int exitCode, string json)
        => new(exitCode, json);

    private static async Task<FakeStreamProcess> StartRunningAsync(Harness h, StreamSettings? settings = null)
    {
        var task = h.Display.StartAsync(settings ?? StreamSettings.Default);
        await Wait.UntilAsync(() => h.Clock.HasPending(FiveSeconds));
        h.Clock.Fire(FiveSeconds);
        var status = await task.WaitAsync(TimeSpan.FromSeconds(3));
        Assert.Equal("running", status.State);
        Assert.True(status.Running);
        Assert.NotNull(h.Runner.Stream);
        return h.Runner.Stream!;
    }

    [Fact]
    public async Task Start_when_pc_is_off_reports_pcOff()
    {
        using var h = new Harness { Session = SessionState.Idle };

        var status = await h.Display.StartAsync(StreamSettings.Default).WaitAsync(TimeSpan.FromSeconds(3));

        Assert.False(status.Running);
        Assert.Equal("notReady", status.State);
        Assert.Equal("pcOff", status.Reason);
        Assert.False(string.IsNullOrWhiteSpace(status.Error));
        Assert.Empty(h.Handler.Requests);
        Assert.Empty(h.Runner.StreamArguments);
    }

    [Fact]
    public async Task Start_when_link_is_off_reports_linkOff()
    {
        using var h = new Harness { Link = false };

        var status = await h.Display.StartAsync(StreamSettings.Default).WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("notReady", status.State);
        Assert.Equal("linkOff", status.Reason);
        Assert.False(string.IsNullOrWhiteSpace(status.Error));
        Assert.Empty(h.Handler.Requests);
        Assert.Empty(h.Runner.StreamArguments);
    }

    [Fact]
    public async Task Start_checks_serverinfo_and_reports_noServer_when_it_fails()
    {
        using var h = new Harness();
        h.Handler.Responder = (_, _) => Task.FromException<HttpResponseMessage>(new HttpRequestException("refused"));

        var status = await h.Display.StartAsync(StreamSettings.Default).WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("notReady", status.State);
        Assert.Equal("noServer", status.Reason);
        Assert.Equal("The second display isn't set up on your PC yet.", status.Error);
        Assert.Equal(new[] { "http://127.0.0.1:48989/serverinfo" }, h.Handler.Requests);
        Assert.Empty(h.Runner.Commands("list"));
        Assert.Empty(h.Runner.StreamArguments);
    }

    [Fact]
    public async Task Start_gives_serverinfo_four_seconds()
    {
        using var h = new Harness();
        h.Handler.Responder = async (_, ct) =>
        {
            await Task.Delay(Timeout.Infinite, ct);
            return new HttpResponseMessage(HttpStatusCode.OK);
        };

        var startTask = h.Display.StartAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Clock.HasPending(FourSeconds));
        h.Clock.Fire(FourSeconds);

        var status = await startTask.WaitAsync(TimeSpan.FromSeconds(3));
        Assert.Equal("noServer", status.Reason);
        Assert.Equal("notReady", status.State);
    }

    [Fact]
    public async Task Start_reports_needsPairing_when_list_says_notPaired()
    {
        using var h = new Harness();
        h.Runner.ListResults.Enqueue(Json(1, "{\"ok\":false,\"reason\":\"notPaired\"}"));

        var status = await h.Display.StartAsync(StreamSettings.Default).WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("needsPairing", status.State);
        Assert.False(status.Running);
        Assert.Null(status.Reason);
        Assert.False(string.IsNullOrWhiteSpace(status.Error));
        Assert.Equal(
            new[] { "--second-display", "list", "127.0.0.1:48989" },
            Assert.Single(h.Runner.Commands("list")));
        Assert.Empty(h.Runner.StreamArguments);
    }

    [Fact]
    public async Task Start_runs_the_client_with_second_display_options_and_running_after_five_seconds()
    {
        using var h = new Harness();
        var states = new List<string>();
        h.Display.Changed += (_, status) =>
        {
            lock (states)
            {
                states.Add(status.State);
            }
        };

        var startTask = h.Display.StartAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Clock.HasPending(FiveSeconds));
        var starting = h.Display.Status;
        Assert.Equal("starting", starting.State);
        Assert.False(starting.Running);
        Assert.Equal(4242, starting.Pid);
        Assert.Equal("127.0.0.1:48989", starting.Address);

        h.Clock.Fire(FiveSeconds);
        var status = await startTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.True(status.Running);
        Assert.Equal("running", status.State);
        Assert.Equal(4242, status.Pid);
        Assert.Equal("127.0.0.1:48989", status.Address);
        Assert.Null(status.Error);
        Assert.Null(status.Reason);
        Assert.Null(status.Pin);

        var arguments = Assert.Single(h.Runner.StreamArguments);
        Assert.Equal("--second-display", arguments[0]);
        Assert.Equal("stream", arguments[1]);
        Assert.Equal("127.0.0.1:48989", arguments[2]);
        Assert.Equal("Virtual Display", arguments[3]);
        Assert.Contains("--1080", arguments);
        Assert.Equal("60", ValueAfter(arguments, "--fps"));
        Assert.Equal("10000", ValueAfter(arguments, "--bitrate"));
        Assert.Equal("auto", ValueAfter(arguments, "--video-codec"));
        Assert.Equal("windowed", ValueAfter(arguments, "--display-mode"));
        Assert.Equal("1240", ValueAfter(arguments, "--packet-size"));
        Assert.Contains("--absolute-mouse", arguments);
        Assert.Contains("--no-quit-after", arguments);
        Assert.DoesNotContain("--quit-after", arguments);

        lock (states)
        {
            Assert.Equal(new[] { "starting", "starting", "running" }, states);
        }
    }

    [Fact]
    public void Stream_options_cap_fps_and_bitrate_and_keep_codec()
    {
        var settings = StreamSettings.Default with
        {
            Fps = 144,
            BitrateKbps = 50_000,
            Codec = VideoCodec.Hevc
        };
        var arguments = SecondDisplayCommandLine.Stream(settings);
        Assert.Equal("60", ValueAfter(arguments, "--fps"));
        Assert.Equal("20000", ValueAfter(arguments, "--bitrate"));
        Assert.Equal("HEVC", ValueAfter(arguments, "--video-codec"));

        var small = SecondDisplayCommandLine.Stream(settings with { Fps = 30, BitrateKbps = 8_000, Codec = VideoCodec.Av1 });
        Assert.Equal("30", ValueAfter(small, "--fps"));
        Assert.Equal("8000", ValueAfter(small, "--bitrate"));
        Assert.Equal("AV1", ValueAfter(small, "--video-codec"));

        var h264 = SecondDisplayCommandLine.Stream(settings with { Codec = VideoCodec.H264 });
        Assert.Equal("H.264", ValueAfter(h264, "--video-codec"));
    }

    [Fact]
    public void Runner_recognizes_the_clients_refusal_to_replace_another_app()
    {
        using var process = Process.GetCurrentProcess();
        var stream = new SystemSecondDisplayStreamProcess(process);
        stream.ReadError("00:00:01 - Qt Warning: Failed to connect");
        Assert.False(stream.AnotherAppRunning);
        stream.ReadError("00:00:01 - Qt Warning: Another app is running on the PC: Desktop");
        Assert.True(stream.AnotherAppRunning);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_refused_launch_never_quits_the_other_app(bool slow)
    {
        using var h = new Harness();
        var stream = new FakeStreamProcess();
        h.Runner.NextStream = stream;
        var start = h.Display.StartAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Clock.HasPending(FiveSeconds));
        if (slow)
        {
            h.Clock.Fire(FiveSeconds);
            await start.WaitAsync(ThreeSeconds);
        }

        stream.AnotherAppRunning = true;
        stream.Exit();
        await start.WaitAsync(ThreeSeconds);
        await Wait.UntilAsync(() => h.Display.Status.State is "idle" or "notReady");
        Assert.Empty(h.Runner.Commands("quit"));
        Assert.Contains("Another app", h.Display.Status.Error!);
    }

    [Fact]
    public async Task Start_ending_before_five_seconds_reports_noPicture_and_quits_the_app()
    {
        using var h = new Harness();
        var stream = new FakeStreamProcess { Pid = 77 };
        h.Runner.NextStream = stream;

        var startTask = h.Display.StartAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Display.Status.Pid == 77);
        stream.Exit();

        var status = await startTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("notReady", status.State);
        Assert.Equal("noPicture", status.Reason);
        Assert.False(status.Running);
        Assert.Null(status.Pid);
        Assert.Contains("display driver", status.Error!);
        Assert.Single(h.Runner.Commands("quit"));
    }

    [Fact]
    public async Task Pair_makes_a_pin_pairs_then_starts_and_never_logs_the_pin()
    {
        using var h = new Harness();
        var pairStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var pairGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        h.Runner.RunHandler = async (arguments, ct) =>
        {
            var action = arguments[1];
            if (action == "pair")
            {
                pairStarted.TrySetResult();
                await pairGate.Task.WaitAsync(ct);
                return new SecondDisplayRunResult(0, "{\"ok\":true}");
            }

            return action == "list"
                ? new SecondDisplayRunResult(0, "{\"ok\":true,\"apps\":[]}")
                : new SecondDisplayRunResult(0, "{\"ok\":true}");
        };

        var pairTask = h.Display.PairAsync(StreamSettings.Default);
        await pairStarted.Task.WaitAsync(TimeSpan.FromSeconds(3));
        await Wait.UntilAsync(() => h.Display.Status.State == "pairing");
        var pin = h.Display.Status.Pin;
        Assert.NotNull(pin);
        Assert.Matches("^[0-9]{4}$", pin!);
        Assert.False(h.Display.Status.Running);

        var pairArgs = Assert.Single(h.Runner.Commands("pair"));
        Assert.Equal("--second-display", pairArgs[0]);
        Assert.Equal("pair", pairArgs[1]);
        Assert.Equal("--pin", pairArgs[2]);
        Assert.Equal(pin, pairArgs[3]);
        Assert.Equal("127.0.0.1:48989", pairArgs[4]);

        pairGate.SetResult();
        await Wait.UntilAsync(() => h.Clock.HasPending(FiveSeconds));
        h.Clock.Fire(FiveSeconds);
        var status = await pairTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("running", status.State);
        Assert.True(status.Running);
        Assert.Null(status.Pin);
        Assert.Single(h.Runner.StreamArguments);
        Assert.DoesNotContain(h.Logs, line => line.Contains(pin!, StringComparison.Ordinal));
    }

    [Fact]
    public async Task Pair_with_a_wrong_pin_returns_to_needsPairing()
    {
        using var h = new Harness();
        h.Runner.RunHandler = (arguments, _) => Task.FromResult(arguments[1] == "pair"
            ? new SecondDisplayRunResult(1, "{\"ok\":false,\"reason\":\"wrongPin\"}")
            : new SecondDisplayRunResult(0, "{\"ok\":true}"));

        var status = await h.Display.PairAsync(StreamSettings.Default).WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("needsPairing", status.State);
        Assert.Null(status.Pin);
        Assert.Contains("PIN", status.Error!);
        Assert.Empty(h.Runner.StreamArguments);
        var pairArgs = Assert.Single(h.Runner.Commands("pair"));
        var pin = pairArgs[3];
        Assert.DoesNotContain(h.Logs, line => line.Contains(pin, StringComparison.Ordinal));
    }

    [Fact]
    public async Task Pair_stops_after_three_minutes()
    {
        using var h = new Harness();
        h.Runner.RunHandler = async (arguments, ct) =>
        {
            if (arguments[1] == "pair")
            {
                await Task.Delay(Timeout.Infinite, ct);
            }

            return new SecondDisplayRunResult(0, "{\"ok\":true}");
        };

        var pairTask = h.Display.PairAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Display.Status.State == "pairing");
        await Wait.UntilAsync(() => h.Clock.HasPending(ThreeMinutes));
        h.Clock.Fire(ThreeMinutes);

        var status = await pairTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("needsPairing", status.State);
        Assert.Null(status.Pin);
        Assert.False(string.IsNullOrWhiteSpace(status.Error));
        Assert.Empty(h.Runner.StreamArguments);
        Assert.True(h.Runner.CancelledCalls >= 1);
    }

    [Fact]
    public async Task Stop_during_pairing_cancels_the_pair()
    {
        using var h = new Harness();
        h.Runner.RunHandler = async (arguments, ct) =>
        {
            if (arguments[1] == "pair")
            {
                await Task.Delay(Timeout.Infinite, ct);
            }

            return new SecondDisplayRunResult(0, "{\"ok\":true}");
        };

        var pairTask = h.Display.PairAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Display.Status.State == "pairing");
        var pin = h.Display.Status.Pin;
        var stopTask = h.Display.StopAsync();
        var status = await stopTask.WaitAsync(TimeSpan.FromSeconds(3));
        await pairTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", status.State);
        Assert.False(status.Running);
        Assert.Null(status.Pin);
        Assert.Null(status.Error);
        Assert.Empty(h.Runner.StreamArguments);
        Assert.Empty(h.Runner.Commands("quit"));
        Assert.DoesNotContain(h.Logs, line => line.Contains(pin!, StringComparison.Ordinal));
    }

    [Fact]
    public async Task Stop_during_start_before_launch_is_safe()
    {
        using var h = new Harness();
        h.Runner.RunHandler = async (arguments, ct) =>
        {
            if (arguments[1] == "list")
            {
                await Task.Delay(Timeout.Infinite, ct);
            }

            return new SecondDisplayRunResult(0, "{\"ok\":true}");
        };

        var startTask = h.Display.StartAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Runner.Commands("list").Count == 1);
        var stopTask = h.Display.StopAsync();
        var status = await stopTask.WaitAsync(TimeSpan.FromSeconds(3));
        await startTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", status.State);
        Assert.False(status.Running);
        Assert.Empty(h.Runner.StreamArguments);
        Assert.Empty(h.Runner.Commands("quit"));
        Assert.True(h.Runner.CancelledCalls >= 1);
    }

    [Fact]
    public async Task Shutdown_waits_for_quit_when_start_was_cancelled()
    {
        using var h = new Harness();
        using var cancel = new CancellationTokenSource();
        var quit = new TaskCompletionSource<SecondDisplayRunResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        var start = h.Display.StartAsync(StreamSettings.Default, cancel.Token);
        await Wait.UntilAsync(() => h.Clock.HasPending(FiveSeconds));
        h.Runner.RunHandler = (_, _) => quit.Task;
        cancel.Cancel();
        await Wait.UntilAsync(() => h.Clock.HasPending(TenSeconds));
        var stop = h.Display.StopAsync();
        Assert.False(start.IsCompleted);
        Assert.False(stop.IsCompleted);
        quit.SetResult(Json(0, """{"ok":true}"""));
        await start.WaitAsync(ThreeSeconds);
        Assert.Equal("idle", (await stop.WaitAsync(ThreeSeconds)).State);
        Assert.Single(h.Runner.Commands("quit"));
    }

    [Fact]
    public async Task Stop_during_starting_kills_and_quits_our_client()
    {
        using var h = new Harness();
        var stream = new FakeStreamProcess { ExitOnTerminate = false };
        h.Runner.NextStream = stream;

        var startTask = h.Display.StartAsync(StreamSettings.Default);
        await Wait.UntilAsync(() => h.Display.Status.Pid == stream.Pid);

        var stopTask = h.Display.StopAsync();
        await Wait.UntilAsync(() => h.Clock.HasPending(ThreeSeconds));
        Assert.Equal(0, stream.KillCalls);
        h.Clock.Fire(ThreeSeconds);

        var status = await stopTask.WaitAsync(TimeSpan.FromSeconds(3));
        await startTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", status.State);
        Assert.Null(status.Error);
        Assert.True(stream.Terminated);
        Assert.True(stream.Killed);
        Assert.Single(h.Runner.Commands("quit"));
    }

    [Fact]
    public async Task Stop_ends_the_client_normally_then_kills_after_three_seconds()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);
        stream.ExitOnTerminate = false;

        var stopTask = h.Display.StopAsync();
        await Wait.UntilAsync(() => h.Clock.HasPending(ThreeSeconds));
        Assert.True(stream.Terminated);
        Assert.Equal(0, stream.KillCalls);
        Assert.Equal("stopping", h.Display.Status.State);

        h.Clock.Fire(ThreeSeconds);
        var status = await stopTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", status.State);
        Assert.False(status.Running);
        Assert.Null(status.Pid);
        Assert.Null(status.Error);
        Assert.True(stream.Killed);
        Assert.Single(h.Runner.Commands("quit"));
    }

    [Fact]
    public async Task Stop_sends_quit_with_ten_seconds_and_retries_once()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);
        stream.ExitOnTerminate = false;
        h.Runner.RunHandler = (arguments, ct) =>
        {
            if (arguments[1] == "quit")
            {
                return Task.FromResult(new SecondDisplayRunResult(1, "{\"ok\":false,\"reason\":\"other\"}"));
            }

            return Task.FromResult(new SecondDisplayRunResult(0, "{\"ok\":true}"));
        };

        var stopTask = h.Display.StopAsync();
        await Wait.UntilAsync(() => h.Clock.HasPending(ThreeSeconds));
        h.Clock.Fire(ThreeSeconds);
        var status = await stopTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", status.State);
        Assert.NotNull(status.Error);
        Assert.Contains("didn't confirm", status.Error!);
        Assert.Equal(2, h.Runner.Commands("quit").Count);
        Assert.True(stream.Killed);
    }

    [Fact]
    public async Task Stop_succeeds_when_the_second_quit_try_works()
    {
        using var h = new Harness();
        await StartRunningAsync(h);
        h.Runner.QuitResults.Enqueue(Json(1, "{\"ok\":false,\"reason\":\"other\"}"));
        h.Runner.QuitResults.Enqueue(Json(0, "{\"ok\":true}"));

        var status = await h.Display.StopAsync().WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", status.State);
        Assert.Null(status.Error);
        Assert.Equal(2, h.Runner.Commands("quit").Count);
    }

    [Fact]
    public async Task Quit_timeout_is_retried_once_and_told_honestly()
    {
        using var h = new Harness();
        await StartRunningAsync(h);
        h.Runner.RunHandler = async (arguments, ct) =>
        {
            if (arguments[1] == "quit")
            {
                await Task.Delay(Timeout.Infinite, ct);
            }

            return new SecondDisplayRunResult(0, "{\"ok\":true}");
        };

        var stopTask = h.Display.StopAsync();
        await Wait.UntilAsync(() => h.Runner.Commands("quit").Count == 1);
        await Wait.UntilAsync(() => h.Clock.HasPending(TenSeconds));
        h.Clock.Fire(TenSeconds);
        await Wait.UntilAsync(() => h.Runner.Commands("quit").Count == 2);
        await Wait.UntilAsync(() => h.Clock.HasPending(TenSeconds));
        h.Clock.Fire(TenSeconds);
        var status = await stopTask.WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", status.State);
        Assert.NotNull(status.Error);
        Assert.Contains("didn't confirm", status.Error!);
        Assert.Equal(2, h.Runner.Commands("quit").Count);
    }

    [Fact]
    public async Task Closing_the_window_cleans_up_by_itself()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);

        stream.Exit();

        await Wait.UntilAsync(() => h.Display.Status.State == "idle");
        var status = h.Display.Status;
        Assert.False(status.Running);
        Assert.Null(status.Pid);
        Assert.Equal("The second display window closed.", status.Error);
        Assert.Single(h.Runner.Commands("quit"));
        Assert.Equal(0, stream.KillCalls);

        var before = QuitCount(h);
        await h.Display.StopAsync().WaitAsync(TimeSpan.FromSeconds(3));
        Assert.Equal(before, QuitCount(h));
    }

    [Fact]
    public async Task Closing_the_window_reports_a_failed_quit()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);
        h.Runner.RunHandler = (arguments, _) => Task.FromResult(arguments[1] == "quit"
            ? new SecondDisplayRunResult(1, "{\"ok\":false,\"reason\":\"other\"}")
            : new SecondDisplayRunResult(0, "{\"ok\":true}"));

        stream.Exit();

        await Wait.UntilAsync(() => h.Display.Status.State == "idle");
        Assert.Equal(
            "The second display window closed, but your PC didn't confirm it removed the extra screen.",
            h.Display.Status.Error);
        Assert.Equal(2, h.Runner.Commands("quit").Count);
    }

    [Fact]
    public async Task Main_stream_ending_stops_the_second_display_without_waiting()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);

        h.Display.OnSessionState(SessionState.Streaming);
        Assert.Equal("running", h.Display.Status.State);

        h.Display.OnSessionState(SessionState.Idle);

        await Wait.UntilAsync(() => h.Display.Status.State == "idle");
        Assert.True(stream.HasExited);
        Assert.Single(h.Runner.Commands("quit"));
    }

    [Fact]
    public async Task App_quit_starts_the_cleanup()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);

        h.Display.OnAppQuit();

        await Wait.UntilAsync(() => h.Display.Status.State == "idle");
        Assert.True(stream.HasExited);
        Assert.Single(h.Runner.Commands("quit"));
    }

    [Fact]
    public async Task Shutdown_never_waits_longer_than_its_limit_for_the_client()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);
        stream.ExitOnTerminate = false;

        var stopwatch = Stopwatch.StartNew();
        h.Display.Shutdown(TimeSpan.FromMilliseconds(100));
        stopwatch.Stop();

        Assert.True(stopwatch.Elapsed < TimeSpan.FromSeconds(2),
            $"shutdown waited {stopwatch.Elapsed.TotalSeconds:0.0}s");
        Assert.True(stream.Killed);

        if (h.Clock.HasPending(ThreeSeconds))
        {
            h.Clock.Fire(ThreeSeconds);
        }

        await Wait.UntilAsync(() => h.Display.Status.State == "idle");
    }

    [Fact]
    public async Task Double_start_and_double_stop_are_safe()
    {
        using var h = new Harness();
        var stream = await StartRunningAsync(h);
        var events = 0;
        h.Display.Changed += (_, _) => Interlocked.Increment(ref events);

        var again = await h.Display.StartAsync(StreamSettings.Default).WaitAsync(TimeSpan.FromSeconds(3));
        Assert.Equal("running", again.State);
        Assert.Single(h.Runner.StreamArguments);
        Assert.Equal(0, events);

        stream.ExitOnTerminate = false;
        var first = h.Display.StopAsync();
        var second = h.Display.StopAsync();
        Assert.Same(first, second);
        await Wait.UntilAsync(() => h.Clock.HasPending(ThreeSeconds));
        h.Clock.Fire(ThreeSeconds);
        await Task.WhenAll(first, second).WaitAsync(TimeSpan.FromSeconds(3));

        Assert.Equal("idle", h.Display.Status.State);
        Assert.Single(h.Runner.Commands("quit"));
    }

    [Fact]
    public async Task Changed_is_raised_only_for_real_changes()
    {
        using var h = new Harness { Session = SessionState.Idle };
        var states = new List<string>();
        h.Display.Changed += (_, status) =>
        {
            lock (states)
            {
                states.Add(status.State);
            }
        };

        await h.Display.StartAsync(StreamSettings.Default).WaitAsync(TimeSpan.FromSeconds(3));
        await h.Display.StopAsync().WaitAsync(TimeSpan.FromSeconds(3));
        var before = states.Count;
        await h.Display.StopAsync().WaitAsync(TimeSpan.FromSeconds(3));

        lock (states)
        {
            Assert.Equal(new[] { "starting", "notReady", "idle" }, states);
            Assert.Equal(before, states.Count);
        }
    }

    [Fact]
    public void Leftovers_of_ours_with_the_flag_are_ended_but_never_the_main_stream()
    {
        using var h = new Harness();
        h.Runner.Leftovers.Add(new SecondDisplayProcessInfo(11, DateTimeOffset.UnixEpoch, "/fake/Antcloud --second-display stream 127.0.0.1:48989 x --pin 1234"));
        h.Runner.Leftovers.Add(new SecondDisplayProcessInfo(12, DateTimeOffset.UnixEpoch, "/fake/Antcloud --second-display list 127.0.0.1:48989"));

        var ended = h.Display.CleanupLeftovers();

        Assert.Equal(2, ended);
        Assert.Equal(new[] { 11, 12 }, h.Runner.KilledLeftovers);
        Assert.DoesNotContain(h.Logs, line => line.Contains("1234", StringComparison.Ordinal));

        Assert.True(SecondDisplayProcesses.MatchesOwnedClient(
            "/Applications/Antcloud.app/Contents/MacOS/Antcloud",
            "/Applications/Antcloud.app/Contents/MacOS/Antcloud --second-display stream 127.0.0.1:48989 \"Virtual Display\""));
        Assert.False(SecondDisplayProcesses.MatchesOwnedClient(
            "/Applications/Antcloud.app/Contents/MacOS/Antcloud",
            "/Applications/Antcloud.app/Contents/MacOS/Antcloud stream 127.0.0.1 \"Virtual Display\""));
        Assert.False(SecondDisplayProcesses.MatchesOwnedClient(
            "/Applications/Antcloud.app/Contents/MacOS/Antcloud",
            "/Applications/Other.app/Contents/MacOS/Antcloud --second-display stream 127.0.0.1:48989"));
        Assert.False(SecondDisplayProcesses.MatchesOwnedClient(
            "/Applications/Antcloud.app/Contents/MacOS/Antcloud",
            "/Applications/Antcloud.app/Contents/MacOS/Antcloud2 --second-display stream 127.0.0.1:48989"));
        Assert.True(SecondDisplayProcesses.ContainsFlag("/fake/Antcloud --second-display list"));
        Assert.False(SecondDisplayProcesses.ContainsFlag("/fake/Antcloud --second-displayx list"));
    }

    private static string? ValueAfter(IReadOnlyList<string> arguments, string option)
    {
        var index = -1;
        for (var i = 0; i < arguments.Count; i++)
        {
            if (arguments[i] == option)
            {
                index = i;
                break;
            }
        }

        return index >= 0 && index + 1 < arguments.Count ? arguments[index + 1] : null;
    }

    private static int QuitCount(Harness h) => h.Runner.Commands("quit").Count;
}
