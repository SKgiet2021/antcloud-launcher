using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Downloads;
using AntcloudClone.Infrastructure.Gpu;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public sealed class DownloadGuardTests
{
    private sealed class Sink : INovaEventSink
    {
        public void Emit(string eventName, object? payload) { }
    }

    private sealed class GpuLink : IGpuLink
    {
        public bool IsConnected => true;
        public DateTime StartedAt => DateTime.MinValue;
        public Task<GpuFetchResult> GetAsync(CancellationToken ct)
            => Task.FromResult(new GpuFetchResult(GpuFetchStatus.Ok, new GpuInfo([], [])));
    }

    [Fact]
    public async Task Gpu_work_during_the_warning_defers_shutdown_until_a_new_warning()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            using var service = Create(out var link, out var shell, out var controller, out var clock);
            using var gpu = new GpuShareService(new GpuLink(), folder: root.FullName);
            var settings = new HostSettingsStore(Path.Combine(root.FullName, "settings.json"));
            settings.ApplyPatch(System.Text.Json.JsonSerializer.SerializeToElement(new { gpuShare = true }));
            using var bridge = new NovaBridgeService(controller, settings,
                new HostSessionHistoryStore(Path.Combine(root.FullName, "history.json")),
                new HostLogBuffer(), new HostEnvironmentService(new FakeAntcloudApi(), clientPath: null),
                shell, clock, new Sink(), downloads: service, gpu: gpu);

            service.SetArmed(true);
            await ReachAsk(service, link, clock);
            Assert.Equal("ask", service.Current.Phase);
            var path = Path.Combine(root.FullName, "gpu.json");
            File.WriteAllText(path, """{"on":true,"busy":true,"programs":[]}""");
            await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
            Assert.Equal(0, controller.Stops);
            Assert.Equal("waiting", service.Current.Phase);
            File.WriteAllText(path, """{"on":true,"busy":false,"programs":[]}""");
            await Step(service, link, clock, TimeSpan.Zero, Ok("none", "none"));
            Assert.Equal("ask", service.Current.Phase);
            await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
            Assert.Equal(1, controller.Stops);
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Review_reopening_the_stream_during_the_warning_keeps_the_PC_on(bool connected)
    {
        using var service = Create(out var link, out _, out var controller, out var clock, SessionState.KeepAlive);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        Assert.Equal("ask", service.Current.Phase);
        clock.UtcNow = clock.UtcNow.AddMinutes(2);
        service.OnState(SessionState.Connecting);
        if (connected) service.OnState(SessionState.Streaming);
        await service.PollAsync();
        Assert.Equal(0, controller.Stops);
        Assert.Null(service.Current.TurnOffAt);
        Assert.True(service.Current.Armed);
    }

    private sealed class FakeDownloadLink : IDownloadLink
    {
        public bool IsConnected { get; set; } = true;
        public Func<CancellationToken, Task<DownloadAnswer>>? Get { get; set; }
        public int Calls;

        public Task<DownloadAnswer> GetAsync(CancellationToken ct)
        {
            Interlocked.Increment(ref Calls);
            return Get is null
                ? Task.FromResult(Ok("none", "none"))
                : Get(ct);
        }
    }

    private sealed class FakeShell : INativeShell
    {
        public bool Accept { get; set; } = true;
        public List<string> Notified { get; } = new();

        public Task<bool> NotifyAsync(string kind, CancellationToken ct = default)
        {
            Notified.Add(kind);
            return Task.FromResult(Accept);
        }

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

    private sealed class FakeController : ISessionController
    {
        public SessionSnapshot Snapshot { get; } = new()
        {
            State = SessionState.Streaming,
            UpdatedAt = DateTimeOffset.UtcNow
        };

        public PlanSnapshot? Plan => null;
        public string? LastStopReason => null;
        public int Stops;
        public Exception? StopError;
        public Task? StopPending { get; set; }
        public StopResult StopOutcome { get; set; } = new(true);

        public event EventHandler<SessionSnapshot>? SnapshotChanged { add { } remove { } }
        public event EventHandler<StreamStatus>? StreamStatusChanged { add { } remove { } }
        public event EventHandler<int>? TimeLeftWarning { add { } remove { } }
        public event EventHandler? KeepAliveRequested { add { } remove { } }
        public event EventHandler? MicToggleRequested { add { } remove { } }
        public event EventHandler? LauncherRequested { add { } remove { } }
        public event EventHandler<string>? Diagnostic { add { } remove { } }

        public Task StopAsync(CancellationToken ct = default)
        {
            Stops++;
            if (StopPending is not null)
            {
                return StopPending;
            }

            return StopError is null ? Task.CompletedTask : Task.FromException(StopError);
        }

        public async Task<StopResult> StopWithResultAsync(CancellationToken ct = default)
        {
            await StopAsync(ct);
            return StopOutcome;
        }

        public Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default)
            => throw new NotSupportedException();
        public Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default)
            => throw new NotSupportedException();
        public Task SendOtpAsync(string phone, CancellationToken ct = default) => Task.CompletedTask;
        public Task ForgotPasswordAsync(string email, CancellationToken ct = default) => Task.CompletedTask;
        public Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default)
            => throw new NotSupportedException();
        public Task LogoutAsync(CancellationToken ct = default) => Task.CompletedTask;
        public Task StartAsync(StartSessionOptions options, CancellationToken ct = default) => Task.CompletedTask;
        public Task<bool> AdoptRunningClientAsync(CancellationToken ct = default) => Task.FromResult(false);
        public Task<bool> TryOfferReconnectAsync(CancellationToken ct = default) => Task.FromResult(false);
        public Task ConnectAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public Task EnableKeepAliveAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public Task SwitchToKeepAliveAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public void SetKeepAliveIntent(bool enabled) { }
        public StreamLeaveAction LeaveAction { get; set; } = StreamLeaveAction.Ask;
        public Task ResolveLeaveAsync(bool keep, CancellationToken ct = default) => Task.CompletedTask;
        public void DismissError() { }
        public void EndCooldown() { }
        public Task DisconnectAsync(CancellationToken ct = default) => Task.CompletedTask;
        public ClipboardCommand CreateClipboardPasteCommand(string? text = null) => new();
        public Task ShowStreamNoteAsync(string text) => Task.CompletedTask;
    }

    private static DownloadAnswer Ok(string steam, string epic, int? idle = 3600)
        => new(DownloadFetchStatus.Ok, new HelperDownloads(steam, epic, idle));

    private static DownloadGuardService Create(
        out FakeDownloadLink link,
        out FakeShell shell,
        out FakeController controller,
        out FakeClock clock,
        SessionState initialState = SessionState.Streaming,
        bool autoPoll = false)
    {
        link = new FakeDownloadLink();
        shell = new FakeShell();
        controller = new FakeController();
        clock = new FakeClock();
        var service = new DownloadGuardService(link, controller, shell, clock, initialState: initialState)
        {
            AutoPoll = autoPoll,
            GapTolerance = TimeSpan.FromDays(1)
        };
        service.OnState(initialState);
        return service;
    }

    private static async Task Step(
        DownloadGuardService service, FakeDownloadLink link, FakeClock clock, TimeSpan advance, DownloadAnswer answer)
    {
        link.Get = _ => Task.FromResult(answer);
        if (advance > TimeSpan.Zero)
        {
            clock.UtcNow = clock.UtcNow.Add(advance);
        }

        await service.PollAsync();
    }

    private static async Task ReachAsk(
        DownloadGuardService service, FakeDownloadLink link, FakeClock clock)
    {
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(5), Ok("none", "none"));
    }

    [Fact]
    public async Task Off_by_default_and_arm_needs_a_stream_and_survives_keep_alive()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock,
            initialState: SessionState.LoggedOut);
        Assert.False(service.Current.Armed);
        var error = Assert.Throws<NovaBridgeException>(() => service.SetArmed(true));
        Assert.Equal("notStreaming", error.Code);

        service.OnState(SessionState.Streaming);
        Assert.True(service.SetArmed(true).Armed);
        service.OnState(SessionState.KeepAlive);
        Assert.True(service.Current.Armed);
        service.OnState(SessionState.Ready);
        Assert.True(service.Current.Armed);
        service.OnState(SessionState.Idle);
        Assert.False(service.Current.Armed);
        Assert.Equal("off", service.Current.Phase);
        Assert.Equal("sessionEnded", service.Current.Reason);
        Assert.Equal(0, controller.Stops);
        Assert.Empty(shell.Notified);
    }

    [Fact]
    public async Task Wait_needs_Streaming_or_KeepAlive_to_arm()
    {
        var service = Create(out _, out _, out _, out _, initialState: SessionState.Streaming);
        service.OnState(SessionState.Ready);
        Assert.Equal("notStreaming", Assert.Throws<NovaBridgeException>(() => service.SetArmed(true)).Code);
        service.OnState(SessionState.KeepAlive);
        Assert.True(service.SetArmed(true).Armed);
    }

    [Fact]
    public async Task Never_turns_off_before_something_was_downloading()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        service.SetArmed(true);
        link.Get = _ => Task.FromResult(Ok("none", "none", 3600));
        for (var i = 0; i < 40; i++)
        {
            clock.UtcNow = clock.UtcNow.Add(TimeSpan.FromSeconds(15));
            await service.PollAsync();
        }

        Assert.Equal("watching", service.Current.Phase);
        Assert.Empty(shell.Notified);
        Assert.Equal(0, controller.Stops);
    }

    [Fact]
    public async Task Five_quiet_minutes_and_ten_idle_minutes_give_two_minutes_then_stop()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        Assert.Equal("downloading", service.Current.Steam);
        Assert.Equal("none", service.Current.Epic);
        Assert.Equal("watching", service.Current.Phase);

        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        Assert.Equal("waiting", service.Current.Phase);
        Assert.Equal(300, service.Current.QuietLeftSec);
        Assert.Empty(shell.Notified);

        await Step(service, link, clock, TimeSpan.FromMinutes(5), Ok("none", "none"));
        Assert.Equal("ask", service.Current.Phase);
        Assert.Equal(1, shell.Notified.Count);
        Assert.Equal("turnoff", shell.Notified[0]);
        var turnOffAt = DateTimeOffset.Parse(service.Current.TurnOffAt!);
        Assert.Equal(clock.UtcNow.AddMinutes(2), turnOffAt);
        Assert.Equal(0, controller.Stops);

        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        Assert.Equal("ask", service.Current.Phase);
        Assert.Equal(0, controller.Stops);

        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        Assert.Equal(1, controller.Stops);
        Assert.False(service.Current.Armed);
        Assert.Equal("off", service.Current.Phase);
        Assert.Equal("turnedOff", service.Current.Reason);
    }

    [Fact]
    public async Task A_new_download_restarts_the_five_quiet_minutes()
    {
        var service = Create(out var link, out var shell, out _, out var clock);
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(4), Ok("none", "downloading"));
        Assert.Equal("downloading", service.Current.Epic);
        Assert.Null(service.Current.QuietLeftSec);
        Assert.Equal("watching", service.Current.Phase);

        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        Assert.Equal(300, service.Current.QuietLeftSec);
        await Step(service, link, clock, TimeSpan.FromMinutes(4), Ok("none", "none"));
        Assert.Empty(shell.Notified);
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        Assert.Equal(1, shell.Notified.Count);
        Assert.Equal("ask", service.Current.Phase);
    }

    [Fact]
    public async Task Use_of_the_PC_delays_the_warning_and_cancels_a_countdown()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none", 500));
        await Step(service, link, clock, TimeSpan.FromMinutes(5), Ok("none", "none", 500));
        Assert.Equal("waiting", service.Current.Phase);
        Assert.Equal(0, service.Current.QuietLeftSec);
        Assert.Empty(shell.Notified);

        await Step(service, link, clock, TimeSpan.Zero, Ok("none", "none", 700));
        Assert.Equal("ask", service.Current.Phase);
        Assert.Equal(1, shell.Notified.Count);

        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none", 60));
        Assert.Equal("waiting", service.Current.Phase);
        Assert.Null(service.Current.TurnOffAt);
        Assert.Equal(0, controller.Stops);
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none", 60));
        Assert.Equal(0, controller.Stops);
        Assert.Equal(1, shell.Notified.Count);
    }

    [Fact]
    public async Task Input_in_the_stream_counts_as_use()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        service.NoteInput(clock.UtcNow);
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none", 3600));
        await Step(service, link, clock, TimeSpan.FromMinutes(5), Ok("none", "none", 3600));
        Assert.Equal("waiting", service.Current.Phase);
        Assert.Empty(shell.Notified);

        await Step(service, link, clock, TimeSpan.FromMinutes(5), Ok("none", "none", 3600));
        Assert.Equal("ask", service.Current.Phase);
        Assert.Equal(1, shell.Notified.Count);
    }

    [Fact]
    public async Task Unclear_answers_never_notify_or_stop()
    {
        foreach (var answer in new[]
                 {
                     new DownloadAnswer(DownloadFetchStatus.HelperOld),
                     new DownloadAnswer(DownloadFetchStatus.Failed),
                     Ok("unknown", "none"),
                     Ok("none", "unknown"),
                     Ok("none", "none", null),
                     Ok("weird", "none")
                 })
        {
            var service = Create(out var link, out var shell, out var controller, out var clock);
            service.SetArmed(true);
            await Step(service, link, clock, TimeSpan.Zero, answer);
            for (var i = 0; i < 10; i++)
            {
                await Step(service, link, clock, TimeSpan.FromMinutes(1), answer);
            }

            Assert.Equal("blocked", service.Current.Phase);
            Assert.Empty(shell.Notified);
            Assert.Equal(0, controller.Stops);
            Assert.True(service.Current.Helper is "ready" or "old" or "unknown");
        }

        var offline = Create(out var offlineLink, out var offlineShell, out var offlineController, out var offlineClock);
        offline.SetArmed(true);
        offlineLink.IsConnected = false;
        await Step(offline, offlineLink, offlineClock, TimeSpan.Zero, Ok("none", "none"));
        Assert.Equal("blocked", offline.Current.Phase);
        Assert.Equal("linkOff", offline.Current.Reason);
        Assert.Empty(offlineShell.Notified);
        Assert.Equal(0, offlineController.Stops);
    }

    [Fact]
    public async Task Helper_old_is_named_as_the_reason()
    {
        var service = Create(out var link, out _, out _, out var clock);
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, new DownloadAnswer(DownloadFetchStatus.HelperOld));
        Assert.Equal("blocked", service.Current.Phase);
        Assert.Equal("old", service.Current.Helper);
        Assert.Equal("helperOld", service.Current.Reason);
    }

    [Fact]
    public async Task Unknown_during_the_countdown_cancels_it()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        Assert.Equal("ask", service.Current.Phase);

        await Step(service, link, clock, TimeSpan.FromSeconds(15), Ok("unknown", "none", 3600));
        Assert.Equal("blocked", service.Current.Phase);
        Assert.Null(service.Current.TurnOffAt);
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("unknown", "none", 3600));
        Assert.Equal(0, controller.Stops);
        Assert.Equal(1, shell.Notified.Count);
    }

    [Fact]
    public async Task Refused_notification_aborts_without_stopping()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        shell.Accept = false;
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(5), Ok("none", "none"));
        Assert.Equal(1, shell.Notified.Count);
        Assert.Equal("blocked", service.Current.Phase);
        Assert.Equal("notifyFailed", service.Current.Reason);
        Assert.False(service.Current.Armed);

        await Step(service, link, clock, TimeSpan.FromMinutes(3), Ok("none", "none"));
        Assert.Equal(0, controller.Stops);
    }

    [Fact]
    public async Task Our_own_upload_keeps_the_PC_on()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        var busy = false;
        service.UploadBusy = () => busy;
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        busy = true;
        await Step(service, link, clock, TimeSpan.FromMinutes(5), Ok("none", "none"));
        Assert.Equal("waiting", service.Current.Phase);
        Assert.Equal("upload", service.Current.Reason);
        Assert.Empty(shell.Notified);

        busy = false;
        await Step(service, link, clock, TimeSpan.Zero, Ok("none", "none"));
        Assert.Equal("ask", service.Current.Phase);
        Assert.Equal(1, shell.Notified.Count);

        busy = true;
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
        Assert.Equal("waiting", service.Current.Phase);
        Assert.Equal("upload", service.Current.Reason);
        Assert.Equal(0, controller.Stops);

        busy = false;
        await Step(service, link, clock, TimeSpan.Zero, Ok("none", "none"));
        Assert.Equal("ask", service.Current.Phase);
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
        Assert.Equal(1, controller.Stops);
    }

    [Fact]
    public async Task A_cancel_from_the_owner_keeps_the_PC_on_and_turns_the_switch_off()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);

        var status = service.Cancel();

        Assert.False(status.Armed);
        Assert.Equal("off", status.Phase);
        Assert.Null(status.TurnOffAt);
        await Step(service, link, clock, TimeSpan.FromMinutes(3), Ok("none", "none"));
        Assert.Equal(0, controller.Stops);
        Assert.Equal(1, shell.Notified.Count);
    }

    [Fact]
    public async Task A_sleep_gap_resets_the_quiet_count_and_cancels_a_countdown()
    {
        var service = Create(out var link, out var shell, out var controller, out var clock);
        service.GapTolerance = TimeSpan.FromSeconds(45);
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        await Step(service, link, clock, TimeSpan.FromSeconds(15), Ok("none", "none"));
        Assert.Equal(300, service.Current.QuietLeftSec);
        await Step(service, link, clock, TimeSpan.FromMinutes(1), Ok("none", "none"));
        Assert.Null(service.Current.Reason);
        Assert.Equal(300, service.Current.QuietLeftSec);
        Assert.Equal("waiting", service.Current.Phase);

        var asking = Create(out var askLink, out var askShell, out var askController, out var askClock);
        asking.GapTolerance = TimeSpan.FromSeconds(45);
        asking.SetArmed(true);
        await Step(asking, askLink, askClock, TimeSpan.Zero, Ok("downloading", "none"));
        for (var i = 0; i < 25 && asking.Current.Phase != "ask"; i++)
        {
            await Step(asking, askLink, askClock, TimeSpan.FromSeconds(15), Ok("none", "none"));
        }

        Assert.Equal("ask", asking.Current.Phase);
        Assert.Equal(1, askShell.Notified.Count);
        askClock.UtcNow = askClock.UtcNow.Add(TimeSpan.FromMinutes(3));
        askLink.Get = _ => Task.FromResult(Ok("none", "none"));
        await asking.PollAsync();
        Assert.Equal("blocked", asking.Current.Phase);
        Assert.Equal("slept", asking.Current.Reason);
        Assert.False(asking.Current.Armed);
        Assert.Equal(0, askController.Stops);
    }

    [Fact]
    public async Task A_failed_stop_is_reported_and_not_retried()
    {
        var service = Create(out var link, out _, out var controller, out var clock);
        controller.StopError = new InvalidOperationException("no");
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
        Assert.Equal(1, controller.Stops);
        Assert.Equal("blocked", service.Current.Phase);
        Assert.Equal("stopFailed", service.Current.Reason);
        Assert.False(service.Current.Armed);

        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
        Assert.Equal(1, controller.Stops);
    }

    [Fact]
    public async Task A_stop_that_never_reached_antcloud_is_not_called_turned_off()
    {
        var service = Create(out var link, out _, out var controller, out var clock);
        controller.StopOutcome = new StopResult(Sent: false);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));

        Assert.Equal(1, controller.Stops);
        Assert.Equal("blocked", service.Current.Phase);
        Assert.Equal("stopFailed", service.Current.Reason);
        Assert.False(service.Current.Armed);

        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
        Assert.Equal(1, controller.Stops);
    }

    [Fact]
    public async Task A_sleep_while_it_asks_the_helper_never_stops_on_the_old_answer()
    {
        var service = Create(out var link, out _, out var controller, out var clock);
        service.GapTolerance = TimeSpan.FromSeconds(45);
        service.SetArmed(true);
        await Step(service, link, clock, TimeSpan.Zero, Ok("downloading", "none"));
        for (var i = 0; i < 25 && service.Current.Phase != "ask"; i++)
        {
            await Step(service, link, clock, TimeSpan.FromSeconds(15), Ok("none", "none"));
        }

        Assert.Equal("ask", service.Current.Phase);
        link.Get = _ =>
        {
            clock.UtcNow = clock.UtcNow.AddMinutes(3);
            return Task.FromResult(Ok("none", "none"));
        };
        clock.UtcNow = clock.UtcNow.AddSeconds(15);
        await service.PollAsync();

        Assert.Equal(0, controller.Stops);
        Assert.Equal("slept", service.Current.Reason);
        Assert.False(service.Current.Armed);
    }

    [Fact]
    public async Task Input_during_the_gpu_check_cancels_the_countdown()
    {
        using var service = Create(out var link, out _, out var controller, out var clock);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        service.GpuBusy = () =>
        {
            service.NoteInput(clock.UtcNow);
            return false;
        };
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));
        Assert.Equal(0, controller.Stops);
        Assert.Equal("waiting", service.Current.Phase);
        Assert.Null(service.Current.TurnOffAt);
    }

    [Fact]
    public async Task Losing_the_link_during_the_last_poll_cancels_the_countdown()
    {
        using var service = Create(out var link, out _, out var controller, out var clock);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        clock.UtcNow = clock.UtcNow.AddMinutes(2);
        link.Get = _ =>
        {
            link.IsConnected = false;
            return Task.FromResult(Ok("none", "none"));
        };
        await service.PollAsync();
        Assert.Equal(0, controller.Stops);
        Assert.Equal("linkOff", service.Current.Reason);
        Assert.Null(service.Current.TurnOffAt);
    }

    [Fact]
    public async Task A_key_press_at_the_last_moment_keeps_the_PC_on()
    {
        var service = Create(out var link, out _, out var controller, out var clock);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        // The upload question is the last thing asked before the decision is made.
        var pressed = false;
        service.UploadBusy = () => false;
        service.StreamInputLast = () =>
        {
            if (!pressed)
            {
                pressed = true;
                return DateTimeOffset.MinValue;
            }

            return clock.UtcNow;
        };
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));

        Assert.Equal(0, controller.Stops);
        Assert.Equal("waiting", service.Current.Phase);
        Assert.True(service.Current.Armed);
    }

    [Fact]
    public async Task Once_the_stop_is_committed_the_owner_cannot_take_it_back()
    {
        var service = Create(out var link, out _, out var controller, out var clock);
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        controller.StopPending = gate.Task;
        service.SetArmed(true);
        await ReachAsk(service, link, clock);

        clock.UtcNow = clock.UtcNow.AddMinutes(2);
        link.Get = _ => Task.FromResult(Ok("none", "none"));
        var polling = service.PollAsync();
        await Wait.UntilAsync(() => controller.Stops == 1);

        Assert.Equal("turningOff", service.Current.Phase);
        Assert.Null(service.Current.TurnOffAt);
        Assert.True(service.Current.Armed);

        Assert.True(service.Cancel().Armed);
        Assert.Equal("turningOff", service.Current.Phase);
        Assert.True(service.SetArmed(false).Armed);
        Assert.Equal("turningOff", service.Current.Phase);
        service.OnState(SessionState.Idle);
        Assert.Equal("turningOff", service.Current.Phase);

        gate.SetResult();
        await polling;

        Assert.False(service.Current.Armed);
        Assert.Equal("off", service.Current.Phase);
        Assert.Equal("turnedOff", service.Current.Reason);
        Assert.Equal(1, controller.Stops);
    }

    [Fact]
    public async Task Turned_off_is_said_only_after_the_PC_was_stopped()
    {
        var service = Create(out var link, out _, out var controller, out var clock);
        var early = false;
        service.Changed += (_, s) => early |= s.Reason == "turnedOff" && controller.Stops == 0;
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        await Step(service, link, clock, TimeSpan.FromMinutes(2), Ok("none", "none"));

        Assert.Equal(1, controller.Stops);
        Assert.False(early);
        Assert.Equal("turnedOff", service.Current.Reason);
    }

    [Fact]
    public async Task Turning_it_off_mid_countdown_cancels_the_turn_off()
    {
        var service = Create(out var link, out _, out var controller, out var clock);
        service.SetArmed(true);
        await ReachAsk(service, link, clock);
        service.SetArmed(false);
        Assert.False(service.Current.Armed);
        await Step(service, link, clock, TimeSpan.FromMinutes(3), Ok("none", "none"));
        Assert.Equal(0, controller.Stops);
    }
}
