using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class SecondDisplayBridgeTests
{
    private sealed class FakeSecondDisplay : ISecondDisplay
    {
        public SecondDisplayStatus Status { get; set; } = SecondDisplayStatus.Idle;
        public event EventHandler<SecondDisplayStatus>? Changed;
        public int StartCalls { get; private set; }
        public int StopCalls { get; private set; }
        public int PairCalls { get; private set; }
        public int AppQuitCalls { get; private set; }
        public List<SessionState> SessionStates { get; } = new();
        public Func<StreamSettings, CancellationToken, Task<SecondDisplayStatus>>? OnPair { get; set; }
        public Func<StreamSettings, CancellationToken, Task<SecondDisplayStatus>>? OnStart { get; set; }
        public Func<CancellationToken, Task<SecondDisplayStatus>>? OnStop { get; set; }

        public Task<SecondDisplayStatus> StartAsync(StreamSettings settings, CancellationToken ct = default)
        {
            StartCalls++;
            return OnStart?.Invoke(settings, ct) ?? Task.FromResult(Status);
        }

        public Task<SecondDisplayStatus> StopAsync(CancellationToken ct = default)
        {
            StopCalls++;
            return OnStop?.Invoke(ct) ?? Task.FromResult(Status);
        }

        public Task<SecondDisplayStatus> PairAsync(StreamSettings settings, CancellationToken ct = default)
        {
            PairCalls++;
            return OnPair?.Invoke(settings, ct) ?? Task.FromResult(Status);
        }

        public void OnSessionState(SessionState state) => SessionStates.Add(state);

        public void OnAppQuit() => AppQuitCalls++;

        public void Raise(SecondDisplayStatus status)
        {
            Status = status;
            Changed?.Invoke(this, status);
        }
    }

    private sealed class FakeSink : INovaEventSink
    {
        public List<(string Event, object? Payload)> Events { get; } = new();
        public void Emit(string eventName, object? payload) => Events.Add((eventName, payload));
    }

    private sealed class FakeShell : INativeShell
    {
        public void OpenPlans() { }
        public void OpenSignup() { }
        public void OpenSupport() { }
        public void OpenUpdate() { }
        public void OpenLinkSignIn(string url) { }
        public void OpenMicSettings(bool access) { }
        public void ShowStream() { }
        public void ShowInFolder(string path) { }
        public void Minimize() { }
        public void Maximize() { }
        public void Close() { }
        public Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
            => Task.FromResult(new UiClipboardResult { Ok = true });
    }

    private sealed class FakeSessionController : ISessionController
    {
        public SessionSnapshot Snapshot { get; set; } = new() { State = SessionState.Streaming };
        public PlanSnapshot? Plan => null;
        public string? LastStopReason => null;
        public event EventHandler<SessionSnapshot>? SnapshotChanged;
        public event EventHandler<StreamStatus>? StreamStatusChanged { add { } remove { } }
        public event EventHandler<int>? TimeLeftWarning { add { } remove { } }
        public event EventHandler? KeepAliveRequested { add { } remove { } }
        public event EventHandler<string>? Diagnostic { add { } remove { } }

        public void Raise(SessionSnapshot snapshot)
        {
            Snapshot = snapshot;
            SnapshotChanged?.Invoke(this, snapshot);
        }

        public Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default) => Task.FromResult(new PlanSnapshot());
        public Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default) => Task.FromResult(new PlanSnapshot());
        public Task SendOtpAsync(string phone, CancellationToken ct = default) => Task.CompletedTask;
        public Task ForgotPasswordAsync(string email, CancellationToken ct = default) => Task.CompletedTask;
        public Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default) => Task.FromResult(new PlanSnapshot());
        public Task LogoutAsync(CancellationToken ct = default) => Task.CompletedTask;
        public Task StartAsync(StartSessionOptions options, CancellationToken ct = default) => Task.CompletedTask;
        public Task<bool> AdoptRunningClientAsync(CancellationToken ct = default) => Task.FromResult(false);
        public Task ConnectAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public Task EnableKeepAliveAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public Task SwitchToKeepAliveAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public void SetKeepAliveIntent(bool enabled) { }
        public void DismissError() { }
        public void EndCooldown() { }
        public Task DisconnectAsync(CancellationToken ct = default) => Task.CompletedTask;
        public Task StopAsync(CancellationToken ct = default) => Task.CompletedTask;
        public ClipboardCommand CreateClipboardPasteCommand(string? text = null) => new() { Text = text };
    }

    private static (NovaBridgeService Bridge, FakeSessionController Controller, FakeSecondDisplay Display,
        FakeSink Sink, HostLogBuffer Logs) Create()
    {
        var controller = new FakeSessionController();
        var display = new FakeSecondDisplay();
        var sink = new FakeSink();
        var logs = new HostLogBuffer();
        var settings = new HostSettingsStore(Path.Combine(Path.GetTempPath(), "second-display-" + Guid.NewGuid().ToString("N") + ".json"));
        var history = new HostSessionHistoryStore(Path.Combine(Path.GetTempPath(), "second-display-history-" + Guid.NewGuid().ToString("N") + ".json"));
        var environment = new HostEnvironmentService(new FakeAntcloudApi(), clientPath: null);
        var bridge = new NovaBridgeService(
            controller,
            settings,
            history,
            logs,
            environment,
            new FakeShell(),
            new FakeClock(),
            sink,
            secondDisplay: display);
        return (bridge, controller, display, sink, logs);
    }

    [Fact]
    public async Task Pair_returns_the_status_and_never_logs_the_pin()
    {
        var (bridge, _, display, sink, logs) = Create();
        var pairing = new SecondDisplayStatus { State = "pairing", Pin = "2468" };
        display.OnPair = (_, _) =>
        {
            display.Raise(pairing);
            return Task.FromResult(pairing);
        };

        var result = await bridge.InvokeAsync("secondDisplay.pair", null);

        Assert.Equal(1, display.PairCalls);
        Assert.Same(pairing, result);
        Assert.Contains(sink.Events, e => e.Event == "secondDisplay.changed" && ReferenceEquals(e.Payload, pairing));
        Assert.DoesNotContain(logs.Snapshot(), line => line.Msg.Contains("2468", StringComparison.Ordinal));
        bridge.Dispose();
    }

    [Fact]
    public async Task Status_json_keeps_the_old_fields_and_adds_state_pin_and_reason()
    {
        var (bridge, _, display, _, _) = Create();
        var status = new SecondDisplayStatus
        {
            Running = true,
            Pid = 99,
            Address = "127.0.0.1:48989",
            State = "running"
        };
        display.Status = status;

        var result = await bridge.InvokeAsync("secondDisplay.status", null);
        using var document = JsonDocument.Parse(JsonSerializer.Serialize(result, HostJson.Options));
        var root = document.RootElement;

        Assert.True(root.GetProperty("running").GetBoolean());
        Assert.Equal(99, root.GetProperty("pid").GetInt32());
        Assert.Equal("127.0.0.1:48989", root.GetProperty("address").GetString());
        Assert.Equal(JsonValueKind.Null, root.GetProperty("error").ValueKind);
        Assert.Equal("running", root.GetProperty("state").GetString());
        Assert.Equal(JsonValueKind.Null, root.GetProperty("pin").ValueKind);
        Assert.Equal(JsonValueKind.Null, root.GetProperty("reason").ValueKind);

        var failed = new SecondDisplayStatus
        {
            State = "notReady",
            Reason = "noServer",
            Error = "The second display isn't set up on your PC yet."
        };
        display.Status = failed;
        result = await bridge.InvokeAsync("secondDisplay.status", null);
        using var failedDoc = JsonDocument.Parse(JsonSerializer.Serialize(result, HostJson.Options));
        Assert.Equal("noServer", failedDoc.RootElement.GetProperty("reason").GetString());
        bridge.Dispose();
    }

    [Fact]
    public void The_second_display_is_told_when_the_main_session_leaves_streaming()
    {
        var (bridge, controller, display, _, _) = Create();
        try
        {
            controller.Raise(new SessionSnapshot { State = SessionState.Idle });
            Assert.Contains(SessionState.Idle, display.SessionStates);

            controller.Raise(new SessionSnapshot { State = SessionState.Streaming });
            Assert.DoesNotContain(SessionState.Streaming, display.SessionStates);
        }
        finally
        {
            bridge.Dispose();
        }
    }

    [Fact]
    public void Shutdown_tells_the_second_display_the_app_is_quitting()
    {
        var (bridge, _, display, _, _) = Create();

        bridge.Shutdown();

        Assert.Equal(1, display.AppQuitCalls);
    }
}
