using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Host;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class HostStartSchedulerTests
{
    private static readonly TimeZoneInfo Utc = TimeZoneInfo.Utc;
    private static readonly DateTimeOffset DueNow = new(2026, 12, 30, 19, 50, 0, TimeSpan.Zero);

    private sealed class TestController : ISessionController
    {
        public SessionSnapshot Snapshot { get; private set; } = new() { State = SessionState.Idle };
        public PlanSnapshot? Plan { get; set; } = new() { PlanName = "Supultimate", LeftMinutes = 500 };
        public string? LastStopReason => null;
        public int StartCalls { get; private set; }
        public int RefreshCalls { get; private set; }
        public int StopCalls { get; private set; }
        public Func<CancellationToken, Task<bool>>? OnRefreshPlan { get; set; }
        public StopResult StopReply { get; set; } = new(true);
        public bool HasRecordedVm { get; set; }
        public StartSessionOptions? LastStartOptions { get; private set; }
        public Func<CancellationToken, Task>? OnStart { get; set; }
        public Func<CancellationToken, Task>? OnStop { get; set; }

        public event EventHandler<SessionSnapshot>? SnapshotChanged { add { } remove { } }
        public event EventHandler<StreamStatus>? StreamStatusChanged { add { } remove { } }
        public event EventHandler<int>? TimeLeftWarning { add { } remove { } }
        public event EventHandler? KeepAliveRequested { add { } remove { } }
        public event EventHandler<string>? Diagnostic { add { } remove { } }

        public void SetSnapshot(SessionSnapshot snapshot) => Snapshot = snapshot;

        public Task<bool> RefreshPlanAsync(CancellationToken ct = default)
        {
            RefreshCalls++;
            return OnRefreshPlan is null ? Task.FromResult(false) : OnRefreshPlan(ct);
        }

        public Task StartAsync(StartSessionOptions options, CancellationToken ct = default)
        {
            StartCalls++;
            LastStartOptions = options;
            return OnStart is null ? Task.CompletedTask : OnStart(ct);
        }

        public Task StopAsync(CancellationToken ct = default)
        {
            StopCalls++;
            return OnStop is null ? Task.CompletedTask : OnStop(ct);
        }

        public Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default) => throw new NotSupportedException();
        public Task SendOtpAsync(string phone, CancellationToken ct = default) => throw new NotSupportedException();
        public Task ForgotPasswordAsync(string email, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default) => throw new NotSupportedException();
        public Task LogoutAsync(CancellationToken ct = default) => Task.CompletedTask;
        public Task<bool> AdoptRunningClientAsync(CancellationToken ct = default) => Task.FromResult(false);
        public Task ConnectAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public Task EnableKeepAliveAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public Task SwitchToKeepAliveAsync(StreamSettings settings, CancellationToken ct = default) => Task.CompletedTask;
        public void SetKeepAliveIntent(bool enabled) { }
        public void DismissError() { }
        public void EndCooldown() { }
        public Task DisconnectAsync(CancellationToken ct = default) => Task.CompletedTask;
        public ClipboardCommand CreateClipboardPasteCommand(string? text = null) => new() { Text = text };
    }

    private sealed class RecordingShell : INativeShell
    {
        public List<(string Kind, string Title, string Body)> Notices { get; } = new();
        public bool Shows { get; set; } = true;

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
            => Task.FromResult(new UiClipboardResult { Ok = false });

        public Task<bool> NotifyAsync(string kind, CancellationToken ct = default) => Task.FromResult(true);

        public Task<bool> NotifyAsync(string kind, string title, string body, CancellationToken ct = default)
        {
            Notices.Add((kind, title, body));
            return Task.FromResult(Shows);
        }
    }

    private sealed class Sink : INovaEventSink
    {
        public List<(string Event, object? Payload)> Events { get; } = new();
        public Action? OnClaim { get; set; }
        public void Emit(string eventName, object? payload)
        {
            Events.Add((eventName, payload));
            if (payload is UiScheduleState { StartedByTimer: true }) OnClaim?.Invoke();
        }
    }

    private sealed class Harness : IDisposable
    {
        public TestController Controller { get; } = new();
        public FakeClock Clock { get; } = new() { UtcNow = DueNow };
        public RecordingShell Shell { get; } = new();
        public Sink Sink { get; } = new();
        public string Path { get; } = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-schedule-" + Guid.NewGuid().ToString("N") + ".json");
        public HostScheduleStore Store { get; }
        public HostStartScheduler Scheduler { get; }

        public Harness(DateTimeOffset? now = null, HostScheduleStore? store = null,
            Func<TestController, CancellationToken, Task>? keepOn = null)
        {
            if (now is { } at)
            {
                Clock.UtcNow = at;
            }

            Store = store ?? new HostScheduleStore(Path);
            Scheduler = new HostStartScheduler(
                Controller,
                Store,
                Shell,
                Clock,
                Sink,
                (_, _) => { },
                (account, ct) => Controller.StartAsync(new StartSessionOptions
                {
                    Settings = StreamSettings.Default,
                    KeepAlive = false,
                    ScheduledAccountHash = account
                }, ct),
                async ct =>
                {
                    await Controller.StopAsync(ct);
                    return Controller.StopReply;
                },
                Utc,
                keepOn is null ? null : ct => keepOn(Controller, ct));
        }

        public void Advance(TimeSpan by) => Clock.UtcNow += by;
        public Task Tick() => Scheduler.TickAsync();
        public void Dispose() => Scheduler.Dispose();
    }

    private static StartSchedule DueOnce(int unusedMinutes = 20) => new()
    {
        Enabled = true,
        Mode = "once",
        Time = "20:00",
        Date = "2026-12-30",
        LeadMinutes = 10,
        UnusedMinutes = unusedMinutes
    };

    private static PlanSnapshot PlanFor(string? account) =>
        new() { PlanName = "Supultimate", LeftMinutes = 500, AccountHash = account };

    private static JsonElement Payload(object payload)
    {
        using var document = JsonDocument.Parse(JsonSerializer.Serialize(payload, HostJson.Options));
        return document.RootElement.Clone();
    }

    private static string Iso(int year, int month, int day, int hour, int minute)
        => new DateTimeOffset(year, month, day, hour, minute, 0, TimeSpan.Zero).ToString("O");

    [Fact]
    public void Store_starts_disabled_and_keeps_config_and_markers()
    {
        var path = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-schedule-" + Guid.NewGuid().ToString("N") + ".json");
        var store = new HostScheduleStore(path);
        var (config, runtime) = store.Snapshot();
        Assert.False(config.Enabled);
        Assert.Null(runtime.ActiveUnused);

        store.SetConfig(DueOnce());
        Assert.True(store.TryClaim("2026-12-30T20:00",
            new ActiveUnusedSchedule { OccurrenceReadyAt = "2026-12-30T20:00", UnusedMinutes = 20 }));

        var reloaded = new HostScheduleStore(path);
        var (saved, state) = reloaded.Snapshot();
        Assert.True(saved.Enabled);
        Assert.Equal("2026-12-30T20:00", state.HandledReadyAt);
        Assert.Equal("2026-12-30T20:00", state.ActiveUnused!.OccurrenceReadyAt);
    }

    [Fact]
    public async Task Bridge_schedule_get_set_skip_undo_and_changed_event()
    {
        var now = new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero);
        using var harness = new Harness(now);
        var settings = new HostSettingsStore(System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-bridge-" + Guid.NewGuid().ToString("N") + ".json"));
        var bridge = new NovaBridgeService(
            harness.Controller,
            settings,
            new HostSessionHistoryStore(System.IO.Path.Combine(
                System.IO.Path.GetTempPath(), "antcloud-history-" + Guid.NewGuid().ToString("N") + ".json")),
            new HostLogBuffer(),
            new HostEnvironmentService(new FakeAntcloudApi(), clientPath: null),
            harness.Shell,
            harness.Clock,
            harness.Sink,
            scheduler: harness.Scheduler);

        var initial = Assert.IsType<UiScheduleState>(await bridge.InvokeAsync("schedule.get", null));
        Assert.False(initial.Enabled);
        Assert.Null(initial.NextStartAt);

        var saved = Assert.IsType<UiScheduleState>(await bridge.InvokeAsync("schedule.set", Payload(new
        {
            enabled = true,
            mode = "weekly",
            time = "20:00",
            date = (string?)null,
            days = new[] { 3 },
            leadMinutes = 10,
            unusedMinutes = 20
        })));
        Assert.True(saved.Enabled);
        var firstReady = saved.NextReadyAt!;
        Assert.Equal(Iso(2026, 12, 30, 20, 0), firstReady);

        var skipped = Assert.IsType<UiScheduleState>(await bridge.InvokeAsync("schedule.skip", Payload(new { readyAt = firstReady })));
        Assert.Equal(Iso(2027, 1, 6, 20, 0), skipped.NextReadyAt);

        var undone = Assert.IsType<UiScheduleState>(await bridge.InvokeAsync("schedule.skip", Payload(new { readyAt = firstReady, undo = true })));
        Assert.Equal(firstReady, undone.NextReadyAt);
        Assert.Contains(harness.Sink.Events, e => e.Event == "schedule.changed");
        Assert.Equal(0, harness.Controller.StartCalls);
    }

    [Fact]
    public async Task Skipping_two_starts_keeps_both_skipped_and_each_can_be_taken_back()
    {
        // 2026-12-27 is a Sunday.
        using var harness = new Harness(new DateTimeOffset(2026, 12, 27, 12, 0, 0, TimeSpan.Zero));
        await harness.Scheduler.SetScheduleAsync(new StartSchedule
        {
            Enabled = true, Mode = "weekly", Time = "20:00", Days = [1, 2], LeadMinutes = 10, UnusedMinutes = 20
        });
        var monday = harness.Scheduler.GetState().NextReadyAt!;
        var tuesday = (await harness.Scheduler.SkipAsync(monday, undo: false)).NextReadyAt!;
        Assert.Equal(Iso(2026, 12, 28, 20, 0), monday);
        Assert.Equal(Iso(2026, 12, 29, 20, 0), tuesday);

        var after = await harness.Scheduler.SkipAsync(tuesday, undo: false);
        Assert.Equal(Iso(2027, 1, 4, 20, 0), after.NextReadyAt);

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 28, 19, 50, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StartCalls);

        var back = await harness.Scheduler.SkipAsync(tuesday, undo: true);
        Assert.Equal(tuesday, back.NextReadyAt);
    }

    [Fact]
    public async Task Reopening_after_a_stop_does_not_start_the_same_day_again()
    {
        var weekly = new StartSchedule
        {
            Enabled = true, Mode = "weekly", Time = "09:00", Days = [1, 2], LeadMinutes = 10, UnusedMinutes = 20
        };
        using var first = new Harness(new DateTimeOffset(2026, 12, 29, 8, 50, 0, TimeSpan.Zero));
        first.Store.SetConfig(weekly);
        await first.Tick();
        Assert.Equal(1, first.Controller.StartCalls);
        first.Scheduler.OwnerDecided();

        using var again = new Harness(new DateTimeOffset(2026, 12, 29, 9, 5, 0, TimeSpan.Zero),
            new HostScheduleStore(first.Path));
        await again.Tick();
        again.Advance(TimeSpan.FromSeconds(15));
        await again.Tick();
        Assert.Equal(0, again.Controller.StartCalls);
    }

    [Fact]
    public async Task A_late_answer_that_a_PC_is_on_already_gives_the_timer_no_say_over_it()
    {
        var keeps = 0;
        using var harness = new Harness(keepOn: (_, _) => { keeps++; return Task.CompletedTask; });
        harness.Store.SetConfig(DueOnce());
        harness.Controller.OnStart = _ =>
        {
            harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Starting });
            return Task.CompletedTask;
        };
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready, ReconnectOffered = true });
        await harness.Tick();
        harness.Advance(TimeSpan.FromHours(2));
        await harness.Tick();

        Assert.Equal(0, keeps);
        Assert.Equal(0, harness.Controller.StopCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
    }

    [Fact]
    public async Task Owner_connecting_during_the_busy_check_keeps_the_PC_on()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();
        harness.Advance(TimeSpan.FromMinutes(25));
        await harness.Tick();
        harness.Advance(TimeSpan.FromMinutes(5));
        harness.Scheduler.Busy = () =>
        {
            harness.Scheduler.OwnerDecided();
            harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Connecting });
            return false;
        };
        await harness.Tick();
        Assert.Null(harness.Scheduler.UnusedOffAt);
        Assert.Equal(0, harness.Controller.StopCalls);
    }

    [Fact]
    public async Task Connecting_while_the_turn_off_is_being_decided_wins()
    {
        using var harness = new Harness(keepOn: (controller, _) =>
        {
            if (controller.StartCalls == 2)
            {
                controller.SetSnapshot(new SessionSnapshot { State = SessionState.Streaming });
            }

            return Task.CompletedTask;
        });
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();
        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 16, 0, TimeSpan.Zero);
        await harness.Tick(); // warned
        await harness.Controller.StartAsync(new StartSessionOptions { Settings = StreamSettings.Default });
        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 21, 0, TimeSpan.Zero);
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StopCalls);
    }

    [Theory]
    [InlineData(3, 1)]
    [InlineData(0, 0)]
    [InlineData(null, 0)]
    public async Task A_numbered_wait_expires_but_a_PC_already_booting_is_left_alone(int? position, int stops)
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Booting, QueuePosition = 3 });
        harness.Clock.UtcNow = DueNow.AddMinutes(29);
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StopCalls);

        harness.Controller.SetSnapshot(harness.Controller.Snapshot with { QueuePosition = position });
        harness.Clock.UtcNow = DueNow.AddMinutes(30);
        await harness.Tick();
        Assert.Equal(stops, harness.Controller.StopCalls);
        Assert.Equal(stops == 1, harness.Store.Snapshot().Runtime.ActiveUnused is null);
    }

    [Fact]
    public async Task Waiting_for_a_free_PC_ends_when_the_time_is_long_over()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.OnStart = _ =>
        {
            harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Starting });
            return Task.CompletedTask;
        };
        await harness.Tick();
        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 19, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StopCalls);

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 20, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StopCalls);
        Assert.Equal("No PC was free", Assert.Single(harness.Shell.Notices).Title);
        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
    }

    [Fact]
    public async Task A_warning_that_cannot_be_shown_moves_the_turn_off_once_and_not_for_ever()
    {
        using var harness = new Harness();
        harness.Shell.Shows = false;
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick(); // warn 20:15, off 20:20
        for (var at = new DateTimeOffset(2026, 12, 30, 20, 15, 0, TimeSpan.Zero);
             at < new DateTimeOffset(2026, 12, 30, 20, 25, 0, TimeSpan.Zero);
             at = at.AddSeconds(15))
        {
            harness.Clock.UtcNow = at;
            await harness.Tick();
        }

        Assert.Equal(0, harness.Controller.StopCalls);
        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 25, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StopCalls);
    }

    [Fact]
    public async Task Due_schedule_starts_once_and_writes_the_claim_before_starting()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());

        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Starting });
        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.False(harness.Controller.LastStartOptions!.KeepAlive);
        var (config, runtime) = harness.Store.Snapshot();
        Assert.Equal("2026-12-30T20:00", runtime.HandledReadyAt);
        Assert.Equal("2026-12-30T20:00", runtime.ActiveUnused!.OccurrenceReadyAt);
        Assert.Null(harness.Scheduler.GetState().NextStartAt);

        var changed = harness.Sink.Events.Where(e => e.Event == "schedule.changed").ToList();
        Assert.NotEmpty(changed);
        Assert.Null(Assert.IsType<UiScheduleState>(changed[^1].Payload).NextStartAt);
    }

    [Fact]
    public async Task Failed_start_leaves_no_unused_timer_and_a_manual_start_has_none_either()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.OnStart = _ => throw new InvalidOperationException("no host");

        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);

        harness.Controller.OnStart = null;
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Error });
        harness.Scheduler.OwnerStarted();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Idle });
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Starting });
        await harness.Tick();
        harness.Advance(TimeSpan.FromMinutes(30));
        await harness.Tick();

        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
        Assert.Equal(0, harness.Controller.StopCalls);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task An_unsent_scheduled_stop_warns_once_and_keeps_the_claim(bool waiting)
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        var state = waiting ? SessionState.Starting : SessionState.Ready;
        harness.Controller.SetSnapshot(new SessionSnapshot { State = state });
        await harness.Tick();
        harness.Advance(TimeSpan.FromMinutes(25));
        await harness.Tick();
        harness.Controller.StopReply = default;
        harness.Advance(TimeSpan.FromMinutes(5));
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Cooldown, Error = "stopNotSent" });
        await harness.Tick();

        harness.Controller.HasRecordedVm = true;
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Idle });
        await harness.Tick();
        Assert.True(harness.Store.Snapshot().Runtime.ActiveUnused!.StopPending);
        Assert.Equal(1, harness.Controller.StopCalls);
        var notice = Assert.Single(harness.Shell.Notices, n => n.Kind == "scheduleStopFailed");
        Assert.Equal("Your PC may still be on", notice.Title);
        Assert.Equal("Antcloud could not reach it to turn it off. Open Antcloud to check.", notice.Body);
        Assert.DoesNotContain(harness.Shell.Notices, n => n.Kind == "scheduleSkipped");

        harness.Controller.SetSnapshot(new SessionSnapshot { State = state });
        harness.Controller.StopReply = new StopResult(!waiting, waiting);
        await harness.Tick();
        Assert.Equal(2, harness.Controller.StopCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
    }

    [Fact]
    public async Task Unused_pc_warns_five_minutes_before_then_turns_off()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();

        harness.Advance(TimeSpan.FromMinutes(24)); // ready 19:50 for 20:00, so 20 unused minutes end at 20:20
        await harness.Tick();
        Assert.Empty(harness.Shell.Notices);
        harness.Advance(TimeSpan.FromMinutes(1));
        await harness.Tick();
        Assert.Equal("scheduleOffSoon", harness.Shell.Notices[0].Kind);
        Assert.Equal("Your PC turns off soon", harness.Shell.Notices[0].Title);
        Assert.Equal("It turns off in 5 minutes unless you connect.", harness.Shell.Notices[0].Body);
        Assert.Equal(0, harness.Controller.StopCalls);

        harness.Advance(TimeSpan.FromMinutes(5));
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StopCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
        harness.Advance(TimeSpan.FromMinutes(5));
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StopCalls);
    }

    [Theory]
    [InlineData(SessionState.Connecting)]
    [InlineData(SessionState.Streaming)]
    [InlineData(SessionState.KeepAlive)]
    [InlineData(SessionState.Cooldown)]
    [InlineData(SessionState.Idle)]
    public async Task Using_or_ending_the_pc_ends_the_unused_timer(SessionState next)
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();
        Assert.NotNull(harness.Store.Snapshot().Runtime.ActiveUnused);

        harness.Controller.SetSnapshot(new SessionSnapshot { State = next });
        await harness.Tick();
        harness.Advance(TimeSpan.FromMinutes(30));
        await harness.Tick();

        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
        Assert.Equal(0, harness.Controller.StopCalls);
        Assert.Empty(harness.Shell.Notices);
    }

    [Fact]
    public async Task Timer_keeps_the_pc_on_until_the_unused_time_ends()
    {
        var kept = 0;
        using var harness = new Harness(keepOn: (controller, _) =>
        {
            kept++;
            controller.SetSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
            return Task.CompletedTask;
        });
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        Assert.True(harness.Scheduler.GetState().StartedByTimer);
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();
        await harness.Tick();
        Assert.Equal(1, kept);
        Assert.Equal(new DateTimeOffset(2026, 12, 30, 20, 20, 0, TimeSpan.Zero), harness.Scheduler.UnusedOffAt);

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 15, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal("It turns off in 5 minutes unless you connect.", harness.Shell.Notices.Single().Body);
        Assert.Equal(0, harness.Controller.StopCalls);
        harness.Advance(TimeSpan.FromMinutes(5));
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StopCalls);
        Assert.False(harness.Scheduler.GetState().StartedByTimer);
    }

    [Fact]
    public async Task Connecting_to_a_pc_the_timer_keeps_on_ends_the_unused_timer()
    {
        using var harness = new Harness(keepOn: (controller, _) =>
        {
            controller.SetSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
            return Task.CompletedTask;
        });
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();
        Assert.NotNull(harness.Scheduler.UnusedOffAt);

        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
        harness.Advance(TimeSpan.FromHours(2));
        await harness.Tick();

        Assert.Null(harness.Scheduler.UnusedOffAt);
        Assert.Equal(0, harness.Controller.StopCalls);
    }

    [Fact]
    public async Task A_failed_keep_is_tried_again()
    {
        var kept = 0;
        using var harness = new Harness(keepOn: (_, _) =>
        {
            kept++;
            throw new InvalidOperationException("no line");
        });
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();
        await harness.Tick();
        Assert.Equal(2, kept);
        Assert.NotNull(harness.Scheduler.UnusedOffAt);
    }

    [Fact]
    public async Task Owner_keeps_the_pc_and_the_unused_timer_ends_at_once()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();

        harness.Scheduler.OwnerDecided();
        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
        harness.Advance(TimeSpan.FromMinutes(30));
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StopCalls);
        Assert.Empty(harness.Shell.Notices);
    }

    [Fact]
    public async Task Bridge_stop_and_keep_clear_the_unused_timer_at_once()
    {
        foreach (var method in new[] { "session.stop", "session.enableKeepAlive" })
        {
            using var harness = new Harness();
            harness.Store.SetConfig(DueOnce());
            harness.Store.SetActiveUnused(new ActiveUnusedSchedule
            {
                OccurrenceReadyAt = "2026-12-30T20:00",
                UnusedMinutes = 20,
                ReadyAt = "2026-12-30T19:50:00+00:00",
                WarnAt = "2026-12-30T20:05:00+00:00",
                OffAt = "2026-12-30T20:10:00+00:00"
            });
            harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
            var bridge = new NovaBridgeService(
                harness.Controller,
                new HostSettingsStore(System.IO.Path.Combine(
                    System.IO.Path.GetTempPath(), "antcloud-bridge-" + Guid.NewGuid().ToString("N") + ".json")),
                new HostSessionHistoryStore(System.IO.Path.Combine(
                    System.IO.Path.GetTempPath(), "antcloud-history-" + Guid.NewGuid().ToString("N") + ".json")),
                new HostLogBuffer(),
                new HostEnvironmentService(new FakeAntcloudApi(), clientPath: null),
                harness.Shell,
                harness.Clock,
                harness.Sink,
                scheduler: harness.Scheduler);

            await bridge.InvokeAsync(method, method == "session.stop" ? null : Payload(new
            {
                settings = new UiStreamSettings(),
                fps = 60,
                bitrateKbps = 20000,
                resolution = "P1080",
                preset = "Balanced"
            }));

            Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
        }
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_cancelled_manual_start_does_not_take_a_later_schedule(bool cancelFirst)
    {
        using var harness = new Harness(DueNow.AddHours(-1));
        harness.Store.SetConfig(DueOnce());
        var bridge = new NovaBridgeService(
            harness.Controller,
            new HostSettingsStore(harness.Path + ".settings"),
            new HostSessionHistoryStore(harness.Path + ".history"),
            new HostLogBuffer(),
            new HostEnvironmentService(new FakeAntcloudApi(), clientPath: null),
            harness.Shell, harness.Clock, harness.Sink, scheduler: harness.Scheduler);
        var payload = Payload(new { startId = "first", settings = new UiStreamSettings() });
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        harness.Controller.OnStart = _ => gate.Task;
        if (cancelFirst) await bridge.InvokeAsync("session.stop", payload);
        var start = bridge.InvokeAsync("session.start", payload);
        if (!cancelFirst) await bridge.InvokeAsync("session.stop", payload);
        gate.SetResult();
        await start;
        Assert.Equal(cancelFirst ? 0 : 1, harness.Controller.StartCalls);
        harness.Controller.OnStart = _ =>
        {
            harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Starting });
            return Task.CompletedTask;
        };

        harness.Advance(TimeSpan.FromHours(1));
        await harness.Tick();
        Assert.Equal(cancelFirst ? 1 : 2, harness.Controller.StartCalls);
        Assert.NotNull(harness.Store.Snapshot().Runtime.ActiveUnused);
    }

    [Fact]
    public async Task Bridge_session_start_clears_unused_ownership()
    {
        using var harness = new Harness();
        harness.Store.SetActiveUnused(new ActiveUnusedSchedule
        {
            OccurrenceReadyAt = "2026-12-30T20:00",
            UnusedMinutes = 20,
            ReadyAt = "2026-12-30T19:50:00+00:00",
            WarnAt = "2026-12-30T20:05:00+00:00",
            OffAt = "2026-12-30T20:10:00+00:00"
        });
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        var bridge = new NovaBridgeService(
            harness.Controller,
            new HostSettingsStore(System.IO.Path.Combine(
                System.IO.Path.GetTempPath(), "antcloud-bridge-" + Guid.NewGuid().ToString("N") + ".json")),
            new HostSessionHistoryStore(System.IO.Path.Combine(
                System.IO.Path.GetTempPath(), "antcloud-history-" + Guid.NewGuid().ToString("N") + ".json")),
            new HostLogBuffer(),
            new HostEnvironmentService(new FakeAntcloudApi(), clientPath: null),
            harness.Shell,
            harness.Clock,
            harness.Sink,
            scheduler: harness.Scheduler);

        await bridge.InvokeAsync("session.start", Payload(new
        {
            settings = new UiStreamSettings(),
            fps = 60,
            bitrateKbps = 20000,
            resolution = "P1080",
            preset = "Balanced",
            keepAlive = false
        }));

        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
        Assert.Equal(1, harness.Controller.StartCalls);
    }

    [Fact]
    public async Task Sleeping_through_the_warning_sends_the_time_left_and_still_turns_off()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick(); // ready 19:50 for 20:00, warn 20:15, off 20:20

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 17, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal("It turns off in 3 minutes unless you connect.", harness.Shell.Notices[0].Body);

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 21, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StopCalls);
        Assert.Single(harness.Shell.Notices);
    }

    [Fact]
    public async Task Sleeping_past_the_turn_off_time_still_warns_before_turning_off()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await harness.Tick();

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 25, 0, TimeSpan.Zero);
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StopCalls);
        Assert.Equal("It turns off in 5 minutes unless you connect.", harness.Shell.Notices[0].Body);

        harness.Advance(TimeSpan.FromMinutes(4));
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StopCalls);

        harness.Advance(TimeSpan.FromMinutes(1));
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StopCalls);
        Assert.Single(harness.Shell.Notices);
    }

    [Fact]
    public async Task A_running_session_is_not_started_over_and_nothing_is_said()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Streaming });

        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Empty(harness.Shell.Notices);
    }

    [Fact]
    public async Task Fewer_than_thirty_minutes_skips_and_tells_why()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.Plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 29 };

        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Equal("Scheduled start skipped", harness.Shell.Notices.Single().Title);
        Assert.Equal("There are fewer than 30 minutes left, so your PC was not started.", harness.Shell.Notices.Single().Body);
    }

    [Fact]
    public async Task Renewed_plan_lets_the_scheduled_start_go()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.Plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 20 };
        harness.Controller.OnRefreshPlan = _ =>
        {
            harness.Controller.Plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 500 };
            return Task.FromResult(true);
        };

        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Equal(1, harness.Controller.RefreshCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Empty(harness.Shell.Notices);
    }

    [Fact]
    public async Task Still_too_little_time_after_one_refresh_skips_with_the_same_message()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.Plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 20 };
        harness.Controller.OnRefreshPlan = _ => Task.FromResult(true);

        await harness.Tick();
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal(1, harness.Controller.RefreshCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        var notice = Assert.Single(harness.Shell.Notices);
        Assert.Equal("Scheduled start skipped", notice.Title);
        Assert.Equal("There are fewer than 30 minutes left, so your PC was not started.", notice.Body);
    }

    [Fact]
    public async Task Cooldown_at_the_start_time_tries_again_when_idle_inside_the_grace()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Cooldown });

        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Empty(harness.Shell.Notices);

        harness.Advance(TimeSpan.FromMinutes(2));
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Idle });
        await harness.Tick();
        harness.Advance(TimeSpan.FromMinutes(1));
        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Empty(harness.Shell.Notices);
    }

    [Fact]
    public async Task Error_until_the_grace_ends_says_missed_once_and_starts_nothing()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Error });

        await harness.Tick();
        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Empty(harness.Shell.Notices);

        harness.Advance(TimeSpan.FromMinutes(10)); // 20:00, still inside the grace
        await harness.Tick();
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Empty(harness.Shell.Notices);

        harness.Advance(TimeSpan.FromMinutes(16)); // 20:16, past 20:15
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        var notice = Assert.Single(harness.Shell.Notices);
        Assert.Equal("Scheduled start missed", notice.Title);
        Assert.Equal("The time passed before Antcloud could start your PC, so it was not started.", notice.Body);

        harness.Advance(TimeSpan.FromMinutes(1));
        await harness.Tick();
        Assert.Single(harness.Shell.Notices);
        Assert.Equal(0, harness.Controller.StartCalls);
    }

    [Fact]
    public async Task Sign_in_waits_for_the_grace_then_skips_and_tells_why()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.LoggedOut });

        await harness.Tick();
        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);

        harness.Advance(TimeSpan.FromMinutes(26));
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Equal("Antcloud needs you to sign in again, so your PC was not started.", harness.Shell.Notices.Single().Body);
    }

    [Fact]
    public async Task Sign_in_arriving_inside_the_grace_still_starts()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.LoggedOut });
        await harness.Tick();

        harness.Advance(TimeSpan.FromMinutes(8));
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Idle });
        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Empty(harness.Shell.Notices);
    }

    [Fact]
    public async Task A_missed_time_is_not_made_up_later_and_waking_late_says_so()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 45, 0, TimeSpan.Zero));
        harness.Store.SetConfig(DueOnce());
        await harness.Tick(); // running before the time

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 20, 0, TimeSpan.Zero);
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Equal("Scheduled start missed", harness.Shell.Notices.Single().Title);
        Assert.Equal("The time passed before Antcloud could start your PC, so it was not started.", harness.Shell.Notices.Single().Body);
    }

    [Fact]
    public async Task Waking_days_later_still_says_the_time_was_missed()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 45, 0, TimeSpan.Zero));
        harness.Store.SetConfig(new StartSchedule
        {
            Enabled = true,
            Mode = "weekly",
            Time = "20:00",
            Days = new List<int> { 3 },
            LeadMinutes = 10,
            UnusedMinutes = 20
        });
        await harness.Tick();

        harness.Clock.UtcNow = new DateTimeOffset(2027, 1, 2, 10, 0, 0, TimeSpan.Zero);
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal("Scheduled start missed", harness.Shell.Notices.Single().Title);
        Assert.Equal("The time passed before Antcloud could start your PC, so it was not started.", harness.Shell.Notices.Single().Body);
    }

    [Fact]
    public async Task An_adopted_running_pc_gets_no_unused_timer()
    {
        using var harness = new Harness();
        harness.Store.SetConfig(DueOnce());
        harness.Controller.OnStart = _ =>
        {
            harness.Controller.SetSnapshot(new SessionSnapshot
            {
                State = SessionState.Ready,
                ReconnectOffered = true
            });
            return Task.CompletedTask;
        };

        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.ActiveUnused);
        harness.Advance(TimeSpan.FromMinutes(30));
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StopCalls);
    }

    [Fact]
    public async Task Reopening_after_the_grace_is_silent_and_never_starts_late()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 45, 0, TimeSpan.Zero));
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();
        harness.Dispose();

        using var reopened = new Harness(new DateTimeOffset(2026, 12, 30, 20, 20, 0, TimeSpan.Zero),
            new HostScheduleStore(harness.Path));
        await reopened.Tick();

        Assert.Equal(0, reopened.Controller.StartCalls);
        Assert.Null(reopened.Store.Snapshot().Runtime.ActiveUnused);
        Assert.Empty(reopened.Shell.Notices);
    }

    [Fact]
    public async Task A_wake_inside_the_grace_starts_immediately()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 45, 0, TimeSpan.Zero));
        harness.Store.SetConfig(DueOnce());
        await harness.Tick();

        harness.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 14, 0, TimeSpan.Zero);
        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Empty(harness.Shell.Notices);
    }

    [Fact]
    public async Task Spare_active_unused_timer_resumes_after_restart()
    {
        var path = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-schedule-" + Guid.NewGuid().ToString("N") + ".json");
        using (var first = new Harness(store: new HostScheduleStore(path)))
        {
            first.Store.SetConfig(DueOnce());
            await first.Tick();
            first.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
            await first.Tick(); // ready 19:50 for 20:00, warn 20:15, off 20:20
            first.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        }

        using var second = new Harness(new DateTimeOffset(2026, 12, 30, 19, 52, 0, TimeSpan.Zero),
            new HostScheduleStore(path));
        second.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.Ready });
        await second.Tick();
        second.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 16, 0, TimeSpan.Zero);
        await second.Tick();

        Assert.Equal("It turns off in 4 minutes unless you connect.", second.Shell.Notices.Single().Body);
        second.Clock.UtcNow = new DateTimeOffset(2026, 12, 30, 20, 20, 0, TimeSpan.Zero);
        await second.Tick();
        Assert.Equal(1, second.Controller.StopCalls);
    }

    [Fact]
    public async Task Host_shell_sends_the_exact_notice_words()
    {
        (string Method, object? Payload)? sent = null;
        var shell = new HostNativeShell((method, payload, _) =>
        {
            sent = (method, payload);
            return Task.FromResult<JsonElement?>(Payload(new { ok = true }));
        });

        var shown = await shell.NotifyAsync(
            "scheduleOffSoon",
            "Your PC turns off soon",
            "It turns off in 5 minutes unless you connect.");

        Assert.True(shown);
        Assert.Equal("notify", sent!.Value.Method);
        var json = JsonSerializer.SerializeToElement(sent.Value.Payload, HostJson.Options);
        Assert.Equal("scheduleOffSoon", json.GetProperty("kind").GetString());
        Assert.Equal("Your PC turns off soon", json.GetProperty("title").GetString());
        Assert.Equal("It turns off in 5 minutes unless you connect.", json.GetProperty("body").GetString());
    }

    [Fact]
    public async Task Timer_and_owner_start_in_the_same_second_give_one_session()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession { ConnectGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously) };
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock { UtcNow = new DateTimeOffset(2026, 10, 27, 18, 0, 0, TimeSpan.Zero) };
        var controller = new SessionController(
            api, socket, launcher, new FakeTokenStore { Token = "old-refresh" }, clock,
            new SessionControllerOptions { PinFactory = () => 1234 });
        await controller.LoginWithRefreshAsync();
        var path = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-schedule-" + Guid.NewGuid().ToString("N") + ".json");
        var store = new HostScheduleStore(path);
        store.SetConfig(new StartSchedule
        {
            Enabled = true,
            Mode = "once",
            Time = "18:10",
            Date = "2026-10-27",
            LeadMinutes = 10,
            UnusedMinutes = 20
        });
        var shell = new RecordingShell();
        var scheduler = new HostStartScheduler(
            controller, store, shell, clock, new Sink(), (_, _) => { },
            ct => controller.StartAsync(new StartSessionOptions { Settings = StreamSettings.Default, KeepAlive = false }, ct),
            ct => controller.StopWithResultAsync(ct),
            Utc);
        var bridge = new NovaBridgeService(
            controller,
            new HostSettingsStore(System.IO.Path.Combine(
                System.IO.Path.GetTempPath(), "antcloud-bridge-" + Guid.NewGuid().ToString("N") + ".json")),
            new HostSessionHistoryStore(System.IO.Path.Combine(
                System.IO.Path.GetTempPath(), "antcloud-history-" + Guid.NewGuid().ToString("N") + ".json")),
            new HostLogBuffer(),
            new HostEnvironmentService(api, clientPath: null),
            shell,
            clock,
            new Sink(),
            scheduler: scheduler);

        var timerStart = scheduler.TickAsync();
        await Wait.UntilAsync(() => socket.HeldConnects == 1);
        clock.DelayHandler = (_, ct) => Task.Delay(10, ct);
        var ownerStart = bridge.InvokeAsync("session.start", Payload(new
        {
            settings = new UiStreamSettings(),
            keepAlive = false
        }));
        await Task.Delay(30);
        socket.ConnectGate.SetResult();
        await Task.WhenAll(timerStart, ownerStart).WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(1, socket.ConnectCalls);
        Assert.Null(store.Snapshot().Runtime.ActiveUnused);
        scheduler.Dispose();
    }

    [Fact]
    public async Task Owner_start_first_wins_the_same_second_and_the_timer_does_not_start_again()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession { ConnectGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously) };
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock { UtcNow = new DateTimeOffset(2026, 10, 27, 18, 0, 0, TimeSpan.Zero) };
        var controller = new SessionController(
            api, socket, launcher, new FakeTokenStore { Token = "old-refresh" }, clock,
            new SessionControllerOptions { PinFactory = () => 1234 });
        await controller.LoginWithRefreshAsync();
        var path = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-schedule-" + Guid.NewGuid().ToString("N") + ".json");
        var store = new HostScheduleStore(path);
        store.SetConfig(new StartSchedule
        {
            Enabled = true,
            Mode = "once",
            Time = "18:10",
            Date = "2026-10-27",
            LeadMinutes = 10,
            UnusedMinutes = 20
        });
        var scheduler = new HostStartScheduler(
            controller, store, new RecordingShell(), clock, new Sink(), (_, _) => { },
            ct => controller.StartAsync(new StartSessionOptions { Settings = StreamSettings.Default, KeepAlive = false }, ct),
            ct => controller.StopWithResultAsync(ct),
            Utc);

        scheduler.OwnerStarted();
        var ownerStart = controller.StartAsync(new StartSessionOptions { Settings = StreamSettings.Default });
        await Wait.UntilAsync(() => socket.HeldConnects == 1);
        await scheduler.TickAsync();
        socket.ConnectGate.SetResult();
        await ownerStart.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(1, socket.ConnectCalls);
        Assert.Null(store.Snapshot().Runtime.ActiveUnused);
        Assert.Equal("2026-10-27T18:10", store.Snapshot().Runtime.HandledReadyAt);
        scheduler.Dispose();
    }

    [Fact]
    public async Task Signed_out_with_a_due_owned_schedule_skips_and_says_to_sign_in_again()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Scheduler.SetScheduleAsync(DueOnce());
        Assert.Equal("acct-a", harness.Store.Owner);

        harness.Controller.Plan = null;
        harness.Controller.SetSnapshot(new SessionSnapshot { State = SessionState.LoggedOut });
        harness.Clock.UtcNow = DueNow;
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.True(harness.Scheduler.GetState().Enabled);

        harness.Advance(TimeSpan.FromMinutes(26));
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Equal("scheduleSkipped", harness.Shell.Notices.Single().Kind);
        Assert.Equal("Scheduled start skipped", harness.Shell.Notices.Single().Title);
        Assert.Equal("Antcloud needs you to sign in again, so your PC was not started.", harness.Shell.Notices.Single().Body);
        Assert.Equal("acct-a", harness.Store.Owner);
    }

    [Fact]
    public async Task Old_file_without_an_owner_is_adopted_by_the_first_account_and_starts()
    {
        var path = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-schedule-" + Guid.NewGuid().ToString("N") + ".json");
        File.WriteAllText(path, """
            {"config":{"enabled":true,"mode":"once","time":"20:00","date":"2026-12-30","days":[],"leadMinutes":10,"unusedMinutes":20},"runtime":{}}
            """);
        var store = new HostScheduleStore(path);
        Assert.Null(store.Owner);

        using var harness = new Harness(store: store);
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Equal("acct-a", harness.Controller.LastStartOptions!.ScheduledAccountHash);
        Assert.Equal("acct-a", store.Owner);
        Assert.Equal("acct-a", new HostScheduleStore(path).Owner);
    }

    [Fact]
    public async Task An_owner_the_disk_refused_is_saved_on_a_later_tick()
    {
        var path = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antcloud-schedule-" + Guid.NewGuid().ToString("N") + ".json");
        var store = new HostScheduleStore(path);
        using var harness = new Harness(store: store);
        harness.Controller.Plan = PlanFor("acct-a");
        Directory.CreateDirectory(path); // Only the final rename fails.
        await harness.Tick();
        Assert.Equal("acct-a", store.Owner);
        Assert.True(store.NeedsOwner("acct-a"));
        Directory.Delete(path);

        await harness.Tick();

        Assert.Equal("acct-a", new HostScheduleStore(path).Owner);
        Assert.False(store.NeedsOwner("acct-a"));
        File.Delete(path);
    }

    [Fact]
    public async Task Another_account_sees_no_schedule_and_changes_nothing_until_the_owner_returns()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Scheduler.SetScheduleAsync(DueOnce());

        harness.Controller.Plan = PlanFor("acct-b");
        harness.Clock.UtcNow = DueNow;
        var before = File.ReadAllText(harness.Path);
        Assert.False(harness.Scheduler.GetState().Enabled);
        Assert.Null(harness.Scheduler.GetState().NextStartAt);
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Empty(harness.Shell.Notices);
        Assert.Equal(before, File.ReadAllText(harness.Path));
        Assert.Equal("acct-a", harness.Store.Owner);
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);
        var published = harness.Sink.Events.Where(e => e.Event == "schedule.changed").ToList();
        Assert.False(Assert.IsType<UiScheduleState>(published[^1].Payload).Enabled);

        harness.Controller.Plan = PlanFor("acct-a");
        Assert.True(harness.Scheduler.GetState().Enabled);
        await harness.Tick();

        Assert.Equal(1, harness.Controller.StartCalls);
        Assert.Equal("acct-a", harness.Controller.LastStartOptions!.ScheduledAccountHash);
        Assert.Equal("2026-12-30T20:00", harness.Store.Snapshot().Runtime.HandledReadyAt);
    }

    [Fact]
    public async Task Another_account_sees_no_unused_timer_and_cannot_clear_it()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Scheduler.SetScheduleAsync(DueOnce());
        harness.Store.SetActiveUnused(new ActiveUnusedSchedule
        {
            OccurrenceReadyAt = "2026-12-30T20:00",
            UnusedMinutes = 20,
            ReadyAt = "2026-12-30T19:50:00+00:00",
            WarnAt = "2026-12-30T20:15:00+00:00",
            OffAt = "2026-12-30T20:20:00+00:00"
        });
        Assert.NotNull(harness.Scheduler.UnusedOffAt);

        harness.Controller.Plan = PlanFor("acct-b");
        Assert.Null(harness.Scheduler.UnusedOffAt);
        harness.Scheduler.OwnerDecided();
        Assert.NotNull(harness.Store.Snapshot().Runtime.ActiveUnused);

        harness.Controller.Plan = PlanFor("acct-a");
        Assert.NotNull(harness.Scheduler.UnusedOffAt);
    }

    [Fact]
    public async Task Skipping_from_another_account_is_stale_and_changes_nothing()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        var state = await harness.Scheduler.SetScheduleAsync(DueOnce());
        var before = File.ReadAllText(harness.Path);

        harness.Controller.Plan = PlanFor("acct-b");
        foreach (var undo in new[] { false, true })
        {
            var error = await Assert.ThrowsAsync<NovaBridgeException>(
                () => harness.Scheduler.SkipAsync(state.NextReadyAt!, undo));
            Assert.Equal("scheduleStale", error.Code);
        }

        Assert.Equal(before, File.ReadAllText(harness.Path));
    }

    [Fact]
    public async Task Another_account_setting_a_schedule_replaces_it_with_a_clean_runtime()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Scheduler.SetScheduleAsync(DueOnce());
        await harness.Scheduler.SkipAsync(Iso(2026, 12, 30, 20, 0), undo: false);
        Assert.True(harness.Store.TryClaim("2026-12-30T20:00", new ActiveUnusedSchedule
        {
            OccurrenceReadyAt = "2026-12-30T20:00",
            UnusedMinutes = 20
        }));
        var old = harness.Store.Snapshot().Runtime;
        Assert.NotNull(old.SkippedReadyAt);
        Assert.NotNull(old.HandledReadyAt);
        Assert.NotNull(old.ActiveUnused);

        harness.Controller.Plan = PlanFor("acct-b");
        var replaced = await harness.Scheduler.SetScheduleAsync(new StartSchedule
        {
            Enabled = true,
            Mode = "once",
            Time = "21:00",
            Date = "2026-12-30",
            LeadMinutes = 10,
            UnusedMinutes = 15
        });

        var (config, runtime) = harness.Store.Snapshot();
        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.True(replaced.Enabled);
        Assert.Equal("acct-b", harness.Store.Owner);
        Assert.True(config.Enabled);
        Assert.Equal("21:00", config.Time);
        Assert.Equal(15, config.UnusedMinutes);
        Assert.Null(runtime.HandledReadyAt);
        Assert.Null(runtime.SkippedReadyAt);
        Assert.Null(runtime.ActiveUnused);
        Assert.Equal(Iso(2026, 12, 30, 20, 50), replaced.NextStartAt);

        var reloaded = new HostScheduleStore(harness.Path);
        Assert.Equal("acct-b", reloaded.Owner);
        Assert.Equal("21:00", reloaded.Snapshot().Config.Time);
        Assert.Null(reloaded.Snapshot().Runtime.HandledReadyAt);
        Assert.Null(reloaded.Snapshot().Runtime.SkippedReadyAt);
        Assert.Null(reloaded.Snapshot().Runtime.ActiveUnused);
    }

    [Fact]
    public async Task The_same_account_keeps_its_owner_and_runtime_when_changing_the_schedule()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Scheduler.SetScheduleAsync(DueOnce());
        await harness.Scheduler.SkipAsync(Iso(2026, 12, 30, 20, 0), undo: false);
        var skipped = harness.Store.Snapshot().Runtime.SkippedReadyAt;
        Assert.NotNull(skipped);

        var state = await harness.Scheduler.SetScheduleAsync(new StartSchedule
        {
            Enabled = true,
            Mode = "weekly",
            Time = "21:00",
            Days = [3],
            LeadMinutes = 10,
            UnusedMinutes = 20
        });

        Assert.Equal("21:00", state.Time);
        Assert.Equal("acct-a", harness.Store.Owner);
        Assert.Equal(skipped, harness.Store.Snapshot().Runtime.SkippedReadyAt);
    }

    [Fact]
    public async Task Signed_out_saves_the_schedule_to_the_same_owner()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Scheduler.SetScheduleAsync(DueOnce());

        harness.Controller.Plan = null;
        var state = await harness.Scheduler.SetScheduleAsync(new StartSchedule
        {
            Enabled = true,
            Mode = "weekly",
            Time = "21:00",
            Days = [3],
            LeadMinutes = 10,
            UnusedMinutes = 20
        });

        Assert.True(state.Enabled);
        Assert.Equal("acct-a", harness.Store.Owner);
        Assert.Equal("21:00", harness.Store.Snapshot().Config.Time);
    }

    [Fact]
    public async Task Setting_a_schedule_with_a_hash_adopts_a_file_without_an_owner()
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        Assert.Null(harness.Store.Owner);
        harness.Controller.Plan = PlanFor("acct-a");

        await harness.Scheduler.SetScheduleAsync(DueOnce());

        Assert.Equal("acct-a", harness.Store.Owner);
        Assert.Equal("acct-a", new HostScheduleStore(harness.Path).Owner);
    }

    [Fact]
    public async Task A_missing_account_at_the_last_check_leaves_time_to_sign_in()
    {
        using var harness = new Harness();
        harness.Controller.Plan = PlanFor("acct-a");
        harness.Store.SetConfig(DueOnce());
        harness.Sink.OnClaim = () => harness.Controller.Plan = PlanFor(null);
        await harness.Tick();
        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);
        harness.Sink.OnClaim = null;
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Tick();
        Assert.Equal(1, harness.Controller.StartCalls);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task An_owned_schedule_waits_for_a_matching_hash_inside_the_grace_time(bool returns)
    {
        using var harness = new Harness(new DateTimeOffset(2026, 12, 30, 19, 0, 0, TimeSpan.Zero));
        harness.Controller.Plan = PlanFor("acct-a");
        await harness.Scheduler.SetScheduleAsync(DueOnce());

        harness.Controller.Plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 500 };
        harness.Clock.UtcNow = DueNow;
        Assert.True(harness.Scheduler.GetState().Enabled);
        await harness.Tick();

        Assert.Equal(0, harness.Controller.StartCalls);
        Assert.Null(harness.Store.Snapshot().Runtime.HandledReadyAt);
        Assert.Empty(harness.Shell.Notices);
        if (returns) harness.Controller.Plan = PlanFor("acct-a");
        harness.Advance(TimeSpan.FromMinutes(returns ? 1 : 26));
        await harness.Tick();
        Assert.Equal("acct-a", harness.Store.Owner);
        Assert.Equal(returns ? 1 : 0, harness.Controller.StartCalls);
        if (returns)
            Assert.Equal("acct-a", harness.Controller.LastStartOptions!.ScheduledAccountHash);
        else
            Assert.Equal("scheduleSkipped", Assert.Single(harness.Shell.Notices).Kind);
    }
}
