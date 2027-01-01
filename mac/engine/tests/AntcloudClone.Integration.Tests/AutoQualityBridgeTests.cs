using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class AutoQualityBridgeTests
{
    private sealed class RecordingSink : INovaEventSink
    {
        private readonly List<(string Event, object? Payload)> _events = new();

        public void Emit(string eventName, object? payload)
        {
            lock (_events)
            {
                _events.Add((eventName, payload));
            }
        }

        public UiStreamQuality? LastQuality
        {
            get
            {
                lock (_events)
                {
                    return _events.Where(e => e.Event == "session.qualityChanged")
                        .Select(e => e.Payload as UiStreamQuality).LastOrDefault();
                }
            }
        }

        public List<(string Event, object? Payload)> Events
        {
            get
            {
                lock (_events)
                {
                    return _events.ToList();
                }
            }
        }
    }

    private sealed class SwitchRecordingService : IRecordingService
    {
        private UiRecordingStatus _status = new() { State = "Idle" };
        private readonly List<(bool Enabled, int Seconds)> _replayConfigures = new();
        public UiRecordingStatus Status => _status;
        public event EventHandler<UiRecordingStatus>? Changed;
        public Task<UiRecordingStatus> StartAsync(UiRecordingRequest? request, CancellationToken ct = default) => Task.FromResult(_status);
        public UiRecordingStatus Pause() => _status;
        public UiRecordingStatus Resume() => _status;
        public UiRecordingStatus Stop() => _status;
        public UiScreenshotResult Screenshot(string? format = null) => new() { Ok = true };

        public (bool Enabled, int Seconds)[] ReplayConfigures
        {
            get
            {
                lock (_replayConfigures)
                {
                    return _replayConfigures.ToArray();
                }
            }
        }

        public Task ConfigureReplayAsync(bool enabled, int seconds, CancellationToken ct = default)
        {
            lock (_replayConfigures)
            {
                _replayConfigures.Add((enabled, seconds));
            }

            return Task.CompletedTask;
        }

        public void SetState(string state)
        {
            _status = new UiRecordingStatus { State = state };
            Changed?.Invoke(this, _status);
        }

        public void Dispose()
        {
        }
    }

    private sealed class QuietShell : INativeShell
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

    private sealed class Harness : IDisposable
    {
        private readonly string _settingsPath = Path.Combine(Path.GetTempPath(), "aq-settings-" + Guid.NewGuid().ToString("N") + ".json");
        private readonly string _historyPath = Path.Combine(Path.GetTempPath(), "aq-history-" + Guid.NewGuid().ToString("N") + ".json");

        public FakeAntcloudApi Api { get; } = new();
        public FakeSocketSession Socket { get; } = new();
        public FakeClientLauncher Launcher { get; } = new();
        public FakeClock Clock { get; } = new();
        public SwitchRecordingService Recording { get; } = new();
        public RecordingSink Sink { get; } = new();
        public SessionController Controller { get; }
        public NovaBridgeService Bridge { get; }

        public Harness()
        {
            Controller = new SessionController(
                Api, Socket, Launcher, new FakeTokenStore { Token = "old-refresh" }, Clock,
                new SessionControllerOptions { PinFactory = () => 1234 });
            Bridge = new NovaBridgeService(
                Controller,
                new HostSettingsStore(_settingsPath),
                new HostSessionHistoryStore(_historyPath),
                new HostLogBuffer(),
                new HostEnvironmentService(Api, clientPath: null),
                new QuietShell(),
                Clock,
                Sink,
                recording: Recording);
        }

        public void Dispose()
        {
            Bridge.Shutdown();
            if (File.Exists(_settingsPath))
            {
                File.Delete(_settingsPath);
            }

            if (File.Exists(_historyPath))
            {
                File.Delete(_historyPath);
            }
        }
    }

    private static JsonElement Payload(object payload)
    {
        using var document = JsonDocument.Parse(JsonSerializer.Serialize(payload, HostJson.Options));
        return document.RootElement.Clone();
    }

    private static async Task<Harness> StreamingAsync()
    {
        var harness = new Harness();
        var settings = StreamSettings.Default with
        {
            Resolution = ResolutionTier.P1080,
            Aspect = AspectRatio.R16x9,
            Fps = 60,
            BitrateKbps = 10000
        };
        await harness.Controller.LoginWithRefreshAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = settings });
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Ready);
        await harness.Controller.ConnectAsync(settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        harness.Launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        return harness;
    }

    private static void Loss(Harness harness, double percent, int seconds)
    {
        for (var i = 0; i < seconds; i++)
        {
            harness.Clock.UtcNow = harness.Clock.UtcNow.AddSeconds(1);
            harness.Launcher.Process.EmitLine(
                $"00:00:20 - SDL Info (0): Frames dropped by your network connection: {percent:0.00}%");
            harness.Launcher.Process.EmitLine(
                $"00:00:20 - SDL Info (0): Frames dropped due to network jitter: {percent:0.00}%");
        }
    }

    [Fact]
    public async Task Lower_quality_outside_a_stream_is_refused_with_notStreaming()
    {
        using var harness = new Harness();
        await harness.Controller.LoginWithRefreshAsync();

        var error = await Assert.ThrowsAsync<NovaBridgeException>(() =>
            harness.Bridge.InvokeAsync("session.lowerQuality", Payload(new { accept = true })));

        Assert.Equal("notStreaming", error.Code);
        Assert.Equal("Start a stream first.", error.Message);
    }

    [Fact]
    public async Task Offer_accept_comes_over_the_bridge_and_lowers_the_stream_with_exact_fields()
    {
        using var harness = await StreamingAsync();

        harness.Clock.UtcNow = harness.Clock.UtcNow.AddSeconds(30);
        Loss(harness, 10, 20);
        await Wait.UntilAsync(() => harness.Controller.QualityState.Offer);

        var offered = harness.Sink.LastQuality;
        Assert.NotNull(offered);
        Assert.True(offered!.Offer);
        Assert.False(offered.Lowered);
        Assert.Null(offered.BitrateKbps);
        Assert.Equal(10000, offered.CeilingKbps);
        Assert.False(offered.Recording);

        var result = await harness.Bridge.InvokeAsync("session.lowerQuality", Payload(new { accept = true }));
        var lowered = Assert.IsType<UiStreamQuality>(result);
        Assert.False(lowered.Offer);
        Assert.True(lowered.Lowered);
        Assert.Equal(6000, lowered.BitrateKbps);
        Assert.Equal(10000, lowered.CeilingKbps);
        Assert.False(lowered.Recording);

        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2 && harness.Controller.QualityState.Lowered);
        Assert.Equal(6000, harness.Launcher.LastSettings!.BitrateKbps);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.True(harness.Sink.LastQuality is { Lowered: true, BitrateKbps: 6000 });
    }

    [Fact]
    public async Task Replay_settings_are_sent_again_to_the_new_window_after_lowering_the_picture()
    {
        using var harness = await StreamingAsync();
        await harness.Bridge.InvokeAsync("settings.set", Payload(new { instantReplay = true, instantReplaySeconds = 30 }));
        await Wait.UntilAsync(() => harness.Recording.ReplayConfigures.Contains((true, 30)));
        var before = harness.Recording.ReplayConfigures.Length;
        var startedBefore = harness.Sink.Events.Count(e =>
            e.Event == "session.event" && JsonSerializer.Serialize(e.Payload).Contains("stream-started"));

        await harness.Bridge.InvokeAsync("session.lowerQuality", Payload(new { accept = true }));
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2 &&
                                    harness.Controller.QualityState.Lowered &&
                                    harness.Recording.ReplayConfigures.Length > before);

        Assert.Equal((true, 30), harness.Recording.ReplayConfigures[^1]);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(startedBefore, harness.Sink.Events.Count(e =>
            e.Event == "session.event" && JsonSerializer.Serialize(e.Payload).Contains("stream-started")));
    }

    [Fact]
    public async Task Keep_it_as_it_is_ends_offers_for_this_stream_without_reopening_anything()
    {
        using var harness = await StreamingAsync();

        harness.Clock.UtcNow = harness.Clock.UtcNow.AddSeconds(30);
        Loss(harness, 10, 20);
        await Wait.UntilAsync(() => harness.Controller.QualityState.Offer);

        var result = await harness.Bridge.InvokeAsync("session.lowerQuality", Payload(new { accept = false }));
        var kept = Assert.IsType<UiStreamQuality>(result);
        Assert.False(kept.Offer);
        Assert.False(kept.Lowered);
        Assert.Null(kept.BitrateKbps);
        Assert.Equal(1, harness.Launcher.LaunchCalls);

        // The connection turns good and bad again well past five minutes: no new offer.
        Loss(harness, 0, 20);
        harness.Clock.UtcNow = harness.Clock.UtcNow.AddMinutes(10);
        Loss(harness, 10, 30);
        await Task.Delay(50);
        Assert.False(harness.Controller.QualityState.Offer);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
    }

    [Fact]
    public async Task Recording_reaches_the_controller_and_the_offer_has_no_lowering_result()
    {
        using var harness = await StreamingAsync();

        harness.Recording.SetState("Recording");
        Assert.True(harness.Controller.QualityState.Recording);
        Assert.True(harness.Sink.LastQuality?.Recording);

        harness.Clock.UtcNow = harness.Clock.UtcNow.AddSeconds(30);
        Loss(harness, 10, 20);
        await Wait.UntilAsync(() => harness.Controller.QualityState.Offer);
        var offered = harness.Sink.LastQuality;
        Assert.NotNull(offered);
        Assert.True(offered!.Offer);
        Assert.True(offered.Recording);

        var refused = await harness.Bridge.InvokeAsync("session.lowerQuality", Payload(new { accept = true }));
        var state = Assert.IsType<UiStreamQuality>(refused);
        Assert.False(state.Lowered);
        Assert.Equal(1, harness.Launcher.LaunchCalls);

        harness.Recording.SetState("Idle");
        Assert.False(harness.Controller.QualityState.Recording);
        Assert.False(harness.Sink.LastQuality?.Recording);
    }

    [Fact]
    public async Task The_stream_window_key_lowers_the_picture_through_the_bridge()
    {
        using var harness = await StreamingAsync();

        harness.Launcher.Process.EmitLine("00:00:20 - SDL Info (0): Antcloud lower quality requested");
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2 && harness.Controller.QualityState.Lowered);

        Assert.Equal(6000, harness.Launcher.LastSettings!.BitrateKbps);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.True(harness.Sink.LastQuality is { Lowered: true, BitrateKbps: 6000 });
    }
}
