using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

public class SessionControllerQualityTests
{
    private sealed record Harness(
        SessionController Controller,
        FakeAntcloudApi Api,
        FakeSocketSession Socket,
        FakeClientLauncher Launcher,
        FakeClock Clock);

    private static StreamSettings BaseSettings => StreamSettings.Default with
    {
        Resolution = ResolutionTier.P1080,
        Aspect = AspectRatio.R16x9,
        Fps = 60,
        BitrateKbps = 10000
    };

    private static Harness Create()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var controller = new SessionController(
            api, socket, launcher, new FakeTokenStore { Token = "old-refresh" }, clock,
            new SessionControllerOptions { PinFactory = () => 1234 });
        return new Harness(controller, api, socket, launcher, clock);
    }

    private static async Task<Harness> StreamingAsync(StreamSettings? settings = null)
    {
        settings ??= BaseSettings;
        var harness = Create();
        await harness.Controller.LoginWithRefreshAsync();
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = settings });
        harness.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.Ready);
        await harness.Controller.ConnectAsync(settings);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        harness.Launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");
        return harness;
    }

    private static void LossLine(FakeClientProcess process, double percent = 10)
    {
        process.EmitLine($"00:00:20 - SDL Info (0): Frames dropped by your network connection: {percent:0.00}%");
        process.EmitLine($"00:00:20 - SDL Info (0): Frames dropped due to network jitter: {percent:0.00}%");
    }

    private static void Advance(Harness harness, double seconds) =>
        harness.Clock.UtcNow = harness.Clock.UtcNow.AddSeconds(seconds);

    private static void FeedLoss(Harness harness, int seconds, double percent = 10)
    {
        for (var i = 0; i < seconds; i++)
        {
            Advance(harness, 1);
            LossLine(harness.Launcher.Process, percent);
        }
    }

    [Fact]
    public async Task A_full_trouble_window_offers_and_accepting_reopens_the_stream_lower_while_staying_Streaming()
    {
        var harness = await StreamingAsync();
        var states = new List<SessionState>();
        harness.Controller.SnapshotChanged += (_, s) => states.Add(s.State);
        var noticed = new List<StreamQualityState>();
        harness.Controller.QualityChanged += (_, q) => noticed.Add(q);

        // The first 30 seconds do not count.
        Advance(harness, 25);
        LossLine(harness.Launcher.Process);
        Assert.False(harness.Controller.QualityState.Offer);

        FeedLoss(harness, 25);
        await Wait.UntilAsync(() => harness.Controller.QualityState.Offer);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Controller.QualityState.Lowered);
        Assert.Equal(10000, harness.Controller.QualityState.CeilingKbps);
        Assert.Contains(SessionController.QualityText.Offer("Control-Option-Shift-T"), harness.Launcher.Process.Notes);
        states.Clear();

        var old = harness.Launcher.Process;
        var after = await harness.Controller.LowerQualityAsync();
        Assert.True(after.Lowered);
        Assert.Equal(6000, after.BitrateKbps);
        Assert.Equal(10000, after.CeilingKbps);
        Assert.False(after.Offer);
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2 && harness.Launcher.Process != old);

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.DoesNotContain(SessionState.Connecting, states);
        Assert.True(old.HasExited);
        Assert.Equal(6000, harness.Launcher.LastSettings!.BitrateKbps);
        Assert.Equal(ResolutionTier.P1080, harness.Launcher.LastSettings.Resolution);
        Assert.Equal(60, harness.Launcher.LastSettings.Fps);
        Assert.Contains(SessionController.QualityText.Lowering, old.Notes);
        await Wait.UntilAsync(() => harness.Launcher.Process.Notes.Contains(SessionController.QualityText.Lowered(6000)));
        Assert.Contains(noticed, q => q.Lowered && q.BitrateKbps == 6000 && q.CeilingKbps == 10000);
        Assert.Contains(harness.Socket.Emits, e =>
            e.Name == "setstream" && e.Payload is string s && s.Contains("6000"));
    }

    [Fact]
    public async Task Recording_cooling_and_the_floor_refuse_lowering_with_a_plain_note()
    {
        var harness = await StreamingAsync();
        harness.Controller.SetRecordingActive(true);
        Assert.True(harness.Controller.QualityState.Recording);

        var blocked = await harness.Controller.LowerQualityAsync();
        Assert.False(blocked.Lowered);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.Contains(SessionController.QualityText.Recording, harness.Launcher.Process.Notes);

        harness.Controller.SetRecordingActive(false);
        var lowered = await harness.Controller.LowerQualityAsync();
        Assert.True(lowered.Lowered);
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2 && harness.Launcher.Process.Notes.Contains(SessionController.QualityText.Lowered(6000)));

        var current = harness.Launcher.Process;
        var again = await harness.Controller.LowerQualityAsync();
        Assert.Equal(6000, again.BitrateKbps);
        Assert.Equal(2, harness.Launcher.LaunchCalls);
        Assert.Contains(SessionController.QualityText.Cooling, current.Notes);
    }

    [Fact]
    public async Task After_one_minute_the_note_still_allows_for_the_full_wait()
    {
        var harness = await StreamingAsync();
        await harness.Controller.LowerQualityAsync();
        await Wait.UntilAsync(() => harness.Launcher.Process.Notes.Contains(SessionController.QualityText.Lowered(6000)));
        Advance(harness, 60);

        await harness.Controller.LowerQualityAsync();

        Assert.Contains("Please wait a few minutes before lowering again.", harness.Launcher.Process.Notes);
    }

    [Fact]
    public async Task At_the_floor_lowering_is_refused_and_nothing_launches()
    {
        var harness = await StreamingAsync(BaseSettings with { BitrateKbps = 2000 });
        var after = await harness.Controller.LowerQualityAsync();
        Assert.False(after.Lowered);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.Contains(SessionController.QualityText.Lowest, harness.Launcher.Process.Notes);
    }

    [Fact]
    public async Task Automatic_quality_lowers_after_twenty_bad_seconds_and_wait_three_minutes_between_steps()
    {
        var harness = await StreamingAsync(BaseSettings with { BitrateKbps = 20000, AutoQuality = true });

        // Samples inside the first 30 seconds do not count.
        Advance(harness, 25);
        LossLine(harness.Launcher.Process);
        Assert.Equal(1, harness.Launcher.LaunchCalls);

        FeedLoss(harness, 30);
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2);
        Assert.Equal(12000, harness.Launcher.LastSettings!.BitrateKbps);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(12000, harness.Controller.QualityState.BitrateKbps);
        Assert.Equal(20000, harness.Controller.QualityState.CeilingKbps);
        Assert.False(harness.Controller.QualityState.Offer);

        // The reopened stream has its own 30 second warm-up, and three minutes must pass.
        FeedLoss(harness, 70);
        Assert.Equal(2, harness.Launcher.LaunchCalls);
        Assert.Equal(12000, harness.Controller.QualityState.BitrateKbps);

        // Past three minutes, after the warm-up, another window lowers one more step.
        Advance(harness, TimeSpan.FromMinutes(3).TotalSeconds);
        FeedLoss(harness, 35);
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 3);
        Assert.Equal(7000, harness.Launcher.LastSettings!.BitrateKbps);
        Assert.Equal(7000, harness.Controller.QualityState.BitrateKbps);
    }

    [Fact]
    public async Task Automatic_quality_does_not_lower_while_recording_and_says_so()
    {
        var harness = await StreamingAsync(BaseSettings with { AutoQuality = true });
        harness.Controller.SetRecordingActive(true);

        Advance(harness, 30);
        FeedLoss(harness, 25);
        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Controller.QualityState.Lowered);
        Assert.Contains(SessionController.QualityText.RecordingSkipped, harness.Launcher.Process.Notes);
    }

    [Fact]
    public async Task A_socket_retry_keeps_the_lower_bitrate_for_this_stream()
    {
        var harness = await StreamingAsync(BaseSettings with { BitrateKbps = 20000 });
        await harness.Controller.LowerQualityAsync();
        await Wait.UntilAsync(() => harness.Launcher.Process.Notes.Contains(SessionController.QualityText.Lowered(12000)));
        harness.Launcher.Process.EmitLine(SessionSetup.VideoLine);
        harness.Socket.Emits.Clear();
        harness.Socket.ConnectedCallback = () => harness.Socket.Raise(new NewConnectionEvent(2, true));

        harness.Socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => harness.Socket.Emits.Any(e => Equals(e.Payload, "video")));

        Assert.Equal("12000", harness.Socket.LastOptions?.Bitrate);
        var sent = harness.Socket.Emits.First(e => e.Name == "setstream").Payload;
        Assert.Equal(StreamSettingsFormatter.ToStreamString(BaseSettings with { BitrateKbps = 12000 }), sent);
        Assert.Equal(20000, harness.Controller.QualityState.CeilingKbps);
    }

    [Fact]
    public async Task Lowering_the_picture_announces_the_replacement_window_once()
    {
        var harness = await StreamingAsync();
        var reopened = 0;
        var stateAtReopen = SessionState.Idle;
        var launchesAtReopen = 0;
        harness.Controller.StreamReopened += (_, _) =>
        {
            stateAtReopen = harness.Controller.Snapshot.State;
            launchesAtReopen = harness.Launcher.LaunchCalls;
            Interlocked.Increment(ref reopened);
        };

        await harness.Controller.LowerQualityAsync();
        await Wait.UntilAsync(() => harness.Launcher.Process.Notes.Contains(SessionController.QualityText.Lowered(6000)));

        Assert.Equal(1, Volatile.Read(ref reopened));
        Assert.Equal(SessionState.Streaming, stateAtReopen);
        Assert.Equal(2, launchesAtReopen);
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
    }

    [Fact]
    public async Task A_lowered_stream_that_never_opens_announces_no_replacement()
    {
        var harness = await StreamingAsync();
        harness.Launcher.FailLaunchesRemaining = 2;
        var reopened = 0;
        harness.Controller.StreamReopened += (_, _) => Interlocked.Increment(ref reopened);

        await harness.Controller.LowerQualityAsync();
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);

        Assert.Equal(0, Volatile.Read(ref reopened));
    }

    [Fact]
    public async Task A_lowered_stream_that_fails_to_open_is_tried_once_more_with_the_same_bitrate()
    {
        var harness = await StreamingAsync();
        harness.Launcher.FailLaunchesRemaining = 1;

        var after = await harness.Controller.LowerQualityAsync();
        Assert.True(after.Lowered);
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 3 &&
                                    harness.Launcher.Process.Notes.Contains(SessionController.QualityText.Lowered(6000)));

        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(6000, harness.Launcher.LastSettings!.BitrateKbps);
        Assert.False(harness.Controller.Snapshot.HoldAtRisk);
        Assert.Null(harness.Controller.Snapshot.StreamFailure);
    }

    [Fact]
    public async Task When_the_lowered_stream_fails_twice_the_PC_is_parked_in_the_lost_connection_state()
    {
        var harness = await StreamingAsync();
        harness.Launcher.FailLaunchesRemaining = 2;

        await harness.Controller.LowerQualityAsync();
        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);

        var snapshot = harness.Controller.Snapshot;
        Assert.True(snapshot.HoldAtRisk);
        Assert.True(snapshot.HoldIsSmall);
        Assert.True(snapshot.KeepAliveEnabled);
        Assert.Null(snapshot.Error);
        Assert.Equal("weak-network", snapshot.StreamFailure);
        Assert.True(harness.Launcher.LaunchCalls >= 3);
    }

    [Fact]
    public async Task Stopping_during_a_quality_change_leaves_no_replacement_behind()
    {
        var harness = await StreamingAsync();
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        harness.Launcher.LaunchGate = gate;

        var lowering = harness.Controller.LowerQualityAsync();
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2);

        var stopping = harness.Controller.StopAsync();
        await stopping.WaitAsync(TimeSpan.FromSeconds(5));
        gate.TrySetResult();

        Assert.NotEqual(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.Equal(2, harness.Launcher.LaunchCalls);
        await lowering;
    }

    [Fact]
    public async Task A_quality_change_without_an_address_ends_in_the_lost_connection_state()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var resolver = new BreakableResolver();
        var controller = new SessionController(
            api, socket, launcher, new FakeTokenStore { Token = "old-refresh" }, new FakeClock(),
            new SessionControllerOptions { PinFactory = () => 1234 }, addressResolver: resolver);
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = BaseSettings });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        await controller.ConnectAsync(BaseSettings);
        launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60");

        resolver.Broken = true;
        await controller.LowerQualityAsync();

        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.KeepAlive);
        Assert.Equal("weak-network", controller.Snapshot.StreamFailure);
    }

    private sealed class BreakableResolver : IVmAddressResolver
    {
        public bool Broken { get; set; }

        public Task<string?> ResolveAsync(string? apiAddress, CancellationToken ct = default) =>
            Broken ? throw new InvalidOperationException("no address (test)") : Task.FromResult(apiAddress);
    }

    [Fact]
    public async Task A_new_window_that_dies_while_the_service_says_connected_is_not_a_success()
    {
        var harness = await StreamingAsync();
        var launch = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var answer = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        harness.Launcher.LaunchGate = launch;

        await harness.Controller.LowerQualityAsync();
        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 2);
        var asked = harness.Api.CheckConnectionCalls;
        harness.Api.CheckConnectionGate = answer;
        harness.Launcher.LaunchGate = null;
        launch.TrySetResult();
        await Wait.UntilAsync(() => harness.Api.CheckConnectionCalls > asked);
        var first = harness.Launcher.Process;
        first.Exit();
        harness.Api.CheckConnectionGate = null;
        answer.TrySetResult();

        await Wait.UntilAsync(() => harness.Launcher.LaunchCalls == 3 &&
                                    harness.Launcher.Process.Notes.Contains(SessionController.QualityText.Lowered(6000)));
        Assert.Equal(SessionState.Streaming, harness.Controller.Snapshot.State);
        Assert.False(harness.Launcher.Process.HasExited);
    }

    [Fact]
    public async Task Hiding_the_stream_during_the_notice_hides_it_and_opens_no_new_window()
    {
        var harness = await StreamingAsync();
        var notice = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        harness.Clock.DelayHandler = (_, ct) => notice.Task.WaitAsync(ct);
        harness.Controller.LeaveAction = StreamLeaveAction.Keep;
        await harness.Controller.LowerQualityAsync();
        harness.Launcher.Process.EmitLine("00:00:20 - SDL Info (0): Antcloud keepalive hide requested");
        harness.Clock.DelayHandler = null;
        notice.TrySetResult();

        await Wait.UntilAsync(() => harness.Controller.Snapshot.State == SessionState.KeepAlive);
        Assert.Equal(SessionState.KeepAlive, harness.Controller.Snapshot.State);
        Assert.DoesNotContain(harness.Launcher.Processes.Skip(1), p => !p.StartedHidden);
    }

    [Fact]
    public async Task Recording_that_starts_during_the_notice_keeps_the_window_and_the_picture()
    {
        var harness = await StreamingAsync(BaseSettings with { AutoQuality = true });
        harness.Controller.QualityChanged += (_, state) =>
        {
            if (state.Lowered && !state.Recording)
            {
                harness.Controller.SetRecordingActive(true);
            }
        };

        Advance(harness, 30);
        FeedLoss(harness, 20);
        await Wait.UntilAsync(() => harness.Launcher.Process.Notes.Contains(SessionController.QualityText.RecordingSkipped));

        Assert.Equal(1, harness.Launcher.LaunchCalls);
        Assert.False(harness.Launcher.Process.HasExited);
        Assert.False(harness.Controller.QualityState.Lowered);
    }

    [Fact]
    public async Task Outside_Streaming_lowering_is_refused()
    {
        var harness = Create();
        await harness.Controller.LoginWithRefreshAsync();
        await Assert.ThrowsAsync<InvalidOperationException>(() => harness.Controller.LowerQualityAsync());
        Assert.Equal(0, harness.Launcher.LaunchCalls);
    }

    [Fact]
    public async Task The_stream_window_key_raises_the_request_once_and_only_from_the_current_window()
    {
        var harness = await StreamingAsync();
        var requests = 0;
        harness.Controller.LowerQualityRequested += (_, _) => requests++;

        harness.Launcher.Process.EmitLine("00:00:20 - SDL Info (0): Antcloud lower quality requested");
        Assert.Equal(1, requests);

        // A window that is no longer the current one cannot ask.
        var stale = new FakeClientProcess();
        stale.EmitLine("00:00:21 - SDL Info (0): Antcloud lower quality requested");
        Assert.Equal(1, requests);
    }
}
