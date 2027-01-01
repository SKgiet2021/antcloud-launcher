using System.Text.Json;
using System.Text.RegularExpressions;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Mic;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class HostSettingsStoreTests
{
    [Fact]
    public void Applies_patch_and_persists()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-settings-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            var store = new HostSettingsStore(path);
            using var document = JsonDocument.Parse("{\"resolution\":\"P720\",\"fps\":120,\"hdr\":true,\"recordFps\":240,\"recordBitrateKbps\":40000,\"recordMic\":false,\"screenshotFormat\":\"JPEG\"}");
            store.ApplyPatch(document.RootElement);

            Assert.Equal("P720", store.Current.Resolution);
            Assert.Equal(120, store.Current.Fps);
            Assert.True(store.Current.Hdr);
            Assert.Equal(240, store.Current.RecordFps);
            Assert.Equal(40000, store.Current.RecordBitrateKbps);
            Assert.False(store.Current.RecordMic);
            Assert.Equal("JPEG", store.Current.ScreenshotFormat);

            var reloaded = new HostSettingsStore(path);
            Assert.Equal("P720", reloaded.Current.Resolution);
            Assert.Equal(120, reloaded.Current.Fps);
            Assert.Equal(240, reloaded.Current.RecordFps);
            Assert.Equal("JPEG", reloaded.Current.ScreenshotFormat);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }

    [Fact]
    public void Preserves_auto_fallback_and_recommend_profile_across_a_save_reload()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-settings-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            var store = new HostSettingsStore(path);
            var settings = store.Current;
            settings.AutoFallback = false;
            settings.RecommendProfile = false;
            store.Set(settings);

            Assert.False(store.Current.AutoFallback);
            Assert.False(store.Current.RecommendProfile);

            var reloaded = new HostSettingsStore(path);
            Assert.False(reloaded.Current.AutoFallback);
            Assert.False(reloaded.Current.RecommendProfile);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }

    [Fact]
    public void Applies_preset()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-settings-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            var store = new HostSettingsStore(path);
            store.ApplyPreset("FourKHdr");

            Assert.Equal("P2160", store.Current.Resolution);
            Assert.Equal(80000, store.Current.BitrateKbps);
            Assert.True(store.Current.Hdr);
            Assert.Equal("FourKHdr", store.Current.Preset);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }

    [Fact]
    public void Instant_replay_is_off_by_default_and_keeps_only_30_60_or_120_seconds()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-settings-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            var store = new HostSettingsStore(path);
            Assert.False(store.Current.InstantReplay);
            Assert.Equal(60, store.Current.InstantReplaySeconds);

            using var document = JsonDocument.Parse("{\"instantReplay\":true,\"instantReplaySeconds\":120}");
            store.ApplyPatch(document.RootElement);
            Assert.True(store.Current.InstantReplay);
            Assert.Equal(120, store.Current.InstantReplaySeconds);
            Assert.True(new HostSettingsStore(path).Current.InstantReplay);

            using var invalid = JsonDocument.Parse("{\"instantReplaySeconds\":45}");
            store.ApplyPatch(invalid.RootElement);
            Assert.Equal(60, store.Current.InstantReplaySeconds);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }

    [Fact]
    public void Maps_ui_settings_to_core()
    {
        var store = new HostSettingsStore(Path.Combine(Path.GetTempPath(), "nova-unused-" + Guid.NewGuid().ToString("N") + ".json"));
        using var document = JsonDocument.Parse("{\"resolution\":\"P1440\",\"aspectRatio\":\"R21x9\",\"codec\":\"Hevc\",\"audio\":\"Surround71\",\"captureSystemKeys\":\"Always\"}");
        store.ApplyPatch(document.RootElement);

        var core = store.ToCore();

        Assert.Equal(ResolutionTier.P1440, core.Resolution);
        Assert.Equal(AspectRatio.R21x9, core.Aspect);
        Assert.Equal(VideoCodec.Hevc, core.Codec);
        Assert.Equal(AudioConfiguration.Surround71, core.Audio);
        Assert.Equal(CaptureSysKeysMode.Always, core.CaptureSystemKeys);
    }
}

public class HostHistoryStoreTests
{
    [Fact]
    public void Adds_and_reloads_records()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-history-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            var store = new HostSessionHistoryStore(path);
            store.Add(new UiSessionRecord
            {
                Id = "s-1",
                Start = "2026-10-29T10:00:00Z",
                Minutes = 42,
                Held = 3,
                Ended = "you",
                Kind = "stream"
            });

            var reloaded = new HostSessionHistoryStore(path);
            var record = Assert.Single(reloaded.Snapshot());
            Assert.Equal("s-1", record.Id);
            Assert.Equal(42, record.Minutes);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }
}

public class HostLogBufferTests
{
    [Fact]
    public void Redacts_secrets()
    {
        var buffer = new HostLogBuffer();
        buffer.Add("info", "Authorization: JWT eyJabc.def.ghi");
        buffer.Add("info", "{\"pin\":\"1234\"}");

        var text = string.Join("\n", buffer.Snapshot().Select(l => l.Msg));
        Assert.DoesNotContain("eyJabc", text);
        Assert.DoesNotContain("1234", text);
        Assert.Contains("[redacted]", text);
    }

    [Fact]
    public void Rotates_bridge_log_when_it_exceeds_the_cap()
    {
        var directory = Path.Combine(Path.GetTempPath(), "antcloud-log-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var path = Path.Combine(directory, "bridge.log");
        try
        {
            File.WriteAllText(path, new string('x', (8 * 1024 * 1024) + 1024));
            var buffer = new HostLogBuffer(capacity: 20, path: path);

            buffer.Add("info", "after rotation");

            Assert.True(File.Exists(path + ".1"));
            Assert.True(new FileInfo(path).Length < 8 * 1024 * 1024);
            Assert.Contains("after rotation", File.ReadAllText(path));
        }
        finally
        {
            if (Directory.Exists(directory))
            {
                Directory.Delete(directory, recursive: true);
            }
        }
    }
}

public class HostErrorMapperTests
{
    [Fact]
    public void Maps_reauthentication_to_wrong_token()
    {
        Assert.Equal("offline", HostErrorMapper.FromException(new TimeoutException("Timed out connecting to the Antcloud socket.")));
        Assert.Equal("wrongToken", HostErrorMapper.FromException(new Exception("refresh failed. (HTTP 403): Re-authentication needed!")));
    }

    [Theory]
    [InlineData("inactive: serversfull", "serversfull")]
    [InlineData("dual", "dual")]
    [InlineData("inactive: inactive", "accountDisabled")]
    [InlineData("Night Plan is available only between 00:30 and 09:35 (server time 14:00).", "daytime")]
    [InlineData("The server rejected the pairing PIN.", "videonotstarting")]
    [InlineData("Timed out waiting for the streaming client to pair.", "videonotstarting")]
    [InlineData("wrongToken", "wrongToken")]
    [InlineData("maintenance", "maintenanceFull")]
    [InlineData("daytime", "daytime")]
    [InlineData("nonsense", "unknown")]
    [InlineData("inactive: unknown", "vmissue")]
    [InlineData("socket disconnected: transport close", "offline")]
    [InlineData("socket disconnected: unknown", "offline")]
    [InlineData("refresh failed. (HTTP 502)", "serverProblem")]
    [InlineData("login failed. (HTTP 429): slow down", "serverProblem")]
    [InlineData("refresh failed. (HTTP 401): expired", "wrongToken")]
    [InlineData("start failed. (HTTP 500): Configuration file does not exist", "vmissue")]
    [InlineData("refresh failed. (HTTP 404)", "unknown")]
    public void Maps_host_codes(string input, string expected)
    {
        Assert.Equal(expected, HostErrorMapper.Map(input));
    }

    [Theory]
    [InlineData("VM did not become connected.", "videonotstarting")]
    [InlineData("Pairing with the Virtual PC failed.", "videonotstarting")]
    [InlineData("Pairing with the Virtual PC timed out.", "videonotstarting")]
    [InlineData("The streaming client exited while pairing.", "videonotstarting")]
    [InlineData("The stream window closed before the picture started.", "videonotstarting")]
    [InlineData("The stream window closed right after it opened.", "videonotstarting")]
    [InlineData("Failed to start the streaming client.", "videonotstarting")]
    [InlineData("The Antcloud streaming client was not found.", "clientMissing")]
    public void Maps_stream_start_failures_of_our_own(string input, string expected)
        => Assert.Equal(expected, HostErrorMapper.Map(input));

    [Fact]
    public void A_server_that_fails_is_not_a_wrong_password()
        => Assert.Equal("serverProblem", HostErrorMapper.FromException(new AntcloudApiException("login failed.", 502, "<html>")));
}

public class HostBridgeServiceTests
{
    private sealed class FakeSink : INovaEventSink
    {
        public List<(string Event, object? Payload)> Events { get; } = new();
        public void Emit(string eventName, object? payload) => Events.Add((eventName, payload));
    }

    private sealed class ReplayRecordingFake : IRecordingService
    {
        public List<(bool Enabled, int Seconds)> ReplayConfigurations { get; } = new();
        public UiRecordingStatus Status { get; } = new();
        public event EventHandler<UiRecordingStatus>? Changed { add { } remove { } }

        public Task ConfigureReplayAsync(bool enabled, int seconds, CancellationToken ct = default)
        {
            ReplayConfigurations.Add((enabled, seconds));
            return Task.CompletedTask;
        }

        public Task<UiRecordingStatus> StartAsync(UiRecordingRequest? request, CancellationToken ct = default) => Task.FromResult(Status);
        public UiRecordingStatus Pause() => Status;
        public UiRecordingStatus Resume() => Status;
        public UiRecordingStatus Stop() => Status;
        public UiScreenshotResult Screenshot(string? format = null) => new() { Ok = true, Path = "shot" };
        public void Dispose() { }
    }

    private sealed class FakeShell : INativeShell
    {
        public bool PlansOpened { get; private set; }
        public bool SignupOpened { get; private set; }
        public bool SupportOpened { get; private set; }
        public bool UpdateOpened { get; private set; }
        public bool Minimized { get; private set; }
        public bool Maximized { get; private set; }
        public bool Closed { get; private set; }

        public void OpenPlans() => PlansOpened = true;
        public void OpenSignup() => SignupOpened = true;
        public void OpenSupport() => SupportOpened = true;
        public void OpenUpdate() => UpdateOpened = true;
        public void OpenLinkSignIn(string url) => throw new NotSupportedException();
        public void OpenMicSettings(bool access) => throw new NotSupportedException();
        public void ShowStream() { }
        public void ShowInFolder(string path) { }
        public void Minimize() => Minimized = true;
        public void Maximize() => Maximized = true;
        public void Close() => Closed = true;
        public Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
            => Task.FromResult(new UiClipboardResult { Ok = true, Message = "staged" });
    }

    private static (NovaBridgeService Bridge, FakeSink Sink, HostSettingsStore Settings, FakeShell Shell) Create(
        FakeAntcloudApi? api = null)
    {
        api ??= new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var tokens = new FakeTokenStore { Token = "old-refresh" };
        var controller = new SessionController(api, socket, launcher, tokens, clock,
            new SessionControllerOptions { PinFactory = () => 1234 });
        var settings = new HostSettingsStore(Path.Combine(Path.GetTempPath(), "nova-bridge-" + Guid.NewGuid().ToString("N") + ".json"));
        var history = new HostSessionHistoryStore(Path.Combine(Path.GetTempPath(), "nova-bridge-history-" + Guid.NewGuid().ToString("N") + ".json"));
        var logs = new HostLogBuffer();
        var environment = new HostEnvironmentService(api, clientPath: null);
        var shell = new FakeShell();
        var sink = new FakeSink();
        var bridge = new NovaBridgeService(controller, settings, history, logs, environment, shell, clock, sink);
        return (bridge, sink, settings, shell);
    }

    [Fact]
    public async Task The_end_of_a_cooldown_is_not_announced_once_it_is_over()
    {
        var delay = new TaskCompletionSource();
        var clock = new FakeClock { DelayHandler = (_, _) => delay.Task };
        var controller = new FakeSessionController();
        var (_, sink, _, _, _) = CreateWithDeps(controller, clock);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Cooldown });
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.LoggedOut });

        delay.SetResult();
        await Task.Delay(300);

        Assert.DoesNotContain(sink.Events, e =>
            e.Event == "session.event" && JsonSerializer.Serialize(e.Payload).Contains("cooldown-done"));
    }

    [Fact]
    public async Task A_cooldown_is_over_when_the_Mac_slept_through_it()
    {
        var clock = new FakeClock();
        clock.DelayHandler = (delay, ct) =>
        {
            // The lid is closed right away and opened eight hours later. What was
            // left of the wait is still to come.
            clock.UtcNow = clock.UtcNow.AddHours(8);
            return delay > TimeSpan.FromSeconds(10) ? Task.Delay(Timeout.Infinite, ct) : Task.CompletedTask;
        };
        var controller = new FakeSessionController();
        CreateWithDeps(controller, clock);

        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Cooldown });

        await Wait.UntilAsync(() => controller.MutatingCalls == 1);
    }

    [Fact]
    public void Quitting_is_not_blamed_on_the_reason_of_an_earlier_session()
    {
        var controller = new FakeSessionController { StopReason = "reset" };
        var (bridge, _, _, history, _) = CreateWithDeps(controller);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });

        bridge.Shutdown();

        Assert.Equal("you", history.Snapshot()[0].Ended);
    }

    [Fact]
    public async Task Login_returns_plan_and_emits_plan_event()
    {
        var (bridge, sink, _, _) = Create();

        var result = await bridge.InvokeAsync("session.loginWithRefresh", null);

        var plan = Assert.IsType<UiPlan>(result);
        Assert.Equal("Supultimate", plan.PlanName);
        Assert.Equal(8776, plan.LeftMinutes);
        Assert.Contains(sink.Events, e => e.Event == "session.planChanged");
    }

    [Fact]
    public async Task Instant_replay_settings_are_sent_when_streaming_and_when_they_change()
    {
        var controller = new FakeSessionController();
        var recording = new ReplayRecordingFake();
        var (bridge, _, _, _, _) = CreateWithDeps(controller, recording: recording);

        using (var before = JsonDocument.Parse("{\"instantReplay\":true,\"instantReplaySeconds\":30}"))
        {
            await bridge.InvokeAsync("settings.set", before.RootElement);
        }
        Assert.Empty(recording.ReplayConfigurations);

        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        Assert.Equal(new[] { (true, 30) }, recording.ReplayConfigurations);

        using (var changed = JsonDocument.Parse("{\"instantReplaySeconds\":120}"))
        {
            await bridge.InvokeAsync("settings.set", changed.RootElement);
        }
        Assert.Equal(new[] { (true, 30), (true, 120) }, recording.ReplayConfigurations);

        using (var off = JsonDocument.Parse("{\"instantReplay\":false}"))
        {
            await bridge.InvokeAsync("settings.set", off.RootElement);
        }
        Assert.Equal(new[] { (true, 30), (true, 120), (false, 120) }, recording.ReplayConfigurations);
    }

    [Fact]
    public async Task Settings_set_updates_store_and_emits()
    {
        var (bridge, sink, settings, _) = Create();
        using var document = JsonDocument.Parse("{\"resolution\":\"P720\",\"fps\":120}");

        var result = await bridge.InvokeAsync("settings.set", document.RootElement);

        var returned = Assert.IsType<UiStreamSettings>(result);
        Assert.Equal("P720", returned.Resolution);
        Assert.Equal("P720", settings.Current.Resolution);
        Assert.Equal(120, settings.Current.Fps);
        Assert.Contains(sink.Events, e => e.Event == "settings.changed");
    }

    [Fact]
    public async Task Settings_get_returns_the_persisted_store()
    {
        var (bridge, _, _, _) = Create();
        using var document = JsonDocument.Parse("{\"resolution\":\"P1440\",\"fps\":120,\"recordFps\":240,\"recordMic\":false}");

        await bridge.InvokeAsync("settings.set", document.RootElement);
        var result = await bridge.InvokeAsync("settings.get", null);

        var returned = Assert.IsType<UiStreamSettings>(result);
        Assert.Equal("P1440", returned.Resolution);
        Assert.Equal(120, returned.Fps);
        Assert.Equal(240, returned.RecordFps);
        Assert.False(returned.RecordMic);
    }

    [Fact]
    public async Task Environment_and_diagnostics_are_available()
    {
        var (bridge, _, _, _) = Create();

        var environment = await bridge.InvokeAsync("environment.get", null);
        var diagnostics = await bridge.InvokeAsync("diagnostics.get", null);

        var env = Assert.IsType<UiEnvironment>(environment);
        Assert.Equal("India", env.Machine!.Region);
        Assert.Null(env.Caps);
        var report = Assert.IsType<UiDiagnostics>(diagnostics);
        Assert.NotEmpty(report.Lines);
    }

    [Fact]
    public async Task Shell_and_window_methods_reach_native_shell()
    {
        var (bridge, _, _, shell) = Create();

        await bridge.InvokeAsync("shell.openPlans", null);
        await bridge.InvokeAsync("shell.openSupport", null);
        await bridge.InvokeAsync("window.minimize", null);
        await bridge.InvokeAsync("window.maximize", null);
        await bridge.InvokeAsync("window.close", null);

        Assert.True(shell.PlansOpened);
        Assert.True(shell.SupportOpened);
        Assert.True(shell.Minimized);
        Assert.True(shell.Maximized);
        Assert.True(shell.Closed);
    }

    [Fact]
    public async Task Update_download_is_dispatched_to_the_host_method()
    {
        var api = new FakeAntcloudApi { Version = new ServiceVersion("0.015", true) };
        var (bridge, _, _, _) = Create(api);

        // The fake advertises an older version, so the host method exits before
        // any network access. Reaching that branch proves the UI method is
        // dispatched; the old 38-case switch threw "Unknown bridge method".
        var result = await bridge.InvokeAsync("update.download", null);

        var download = Assert.IsType<UiUpdateDownload>(result);
        Assert.False(download.Ok);
        Assert.Equal("No newer update is available.", download.Error);
    }

    [Theory]
    [InlineData("0.017")] // schema-only bump: must not block every client
    [InlineData("0.016")]
    [InlineData("0.015")]
    [InlineData("0.17.1")]
    [InlineData("0.17.2")] // older app/launcher baseline
    [InlineData(KnownVersions.App)] // the installed baseline itself
    [InlineData("stable")]
    public async Task Update_check_does_not_gate_on_an_api_schema_version(string advertised)
    {
        var api = new FakeAntcloudApi { Version = new ServiceVersion(advertised, true) };
        var (bridge, _, _, _) = Create(api);

        var result = await bridge.InvokeAsync("update.check", null);

        var check = Assert.IsType<UiUpdateCheck>(result);
        Assert.False(check.Available);
        // The UI gate only renders when latestVersion is present.
        Assert.Null(check.LatestVersion);
    }

    [Theory]
    [InlineData("0.18.0")]
    [InlineData("v1.0.0")]
    public async Task Update_check_still_offers_a_newer_app_version(string advertised)
    {
        var api = new FakeAntcloudApi { Version = new ServiceVersion(advertised, true) };
        var (bridge, _, _, _) = Create(api);

        var result = await bridge.InvokeAsync("update.check", null);

        var check = Assert.IsType<UiUpdateCheck>(result);
        Assert.True(check.Available);
        Assert.Equal(advertised, check.LatestVersion);
        Assert.Equal("https://download.antcloud.co/Antcloudpc.msi", check.DownloadUrl);
    }

    [Fact]
    public void Every_ui_bridge_method_is_dispatched_by_the_host()
    {
        var root = FindRepositoryRoot();
        var uiTypes = Path.GetFullPath(Path.Combine(root, "..", "pages", "src", "bridge", "types.ts"));
        var hostSource = Path.Combine(root, "src", "AntcloudClone.Infrastructure", "Host", "NovaBridgeService.cs");
        Assert.True(File.Exists(uiTypes), $"UI bridge contract not found at {uiTypes}");
        Assert.True(File.Exists(hostSource), $"Host bridge source not found at {hostSource}");

        var uiText = File.ReadAllText(uiTypes);
        var methodsBlock = Regex.Match(
            uiText,
            @"export const BridgeMethods\s*=\s*\{(?<body>.*?)\}\s*as const;",
            RegexOptions.Singleline);
        Assert.True(methodsBlock.Success, "BridgeMethods block not found in the UI contract.");

        var uiMethods = Regex.Matches(methodsBlock.Groups["body"].Value, @"""(?<name>[A-Za-z][A-Za-z0-9.]*)""")
            .Select(match => match.Groups["name"].Value)
            // The Mac app answers Vega's calls itself; the engine never sees them.
            .Where(name => !name.StartsWith("vega.", StringComparison.Ordinal))
            .ToHashSet(StringComparer.Ordinal);
        var hostMethods = Regex.Matches(File.ReadAllText(hostSource), @"case\s+""(?<name>[A-Za-z][A-Za-z0-9.]*)""")
            .Select(match => match.Groups["name"].Value)
            .ToHashSet(StringComparer.Ordinal);

        var missing = uiMethods.Except(hostMethods).OrderBy(name => name, StringComparer.Ordinal).ToArray();
        Assert.True(
            missing.Length == 0,
            "UI bridge methods missing from NovaBridgeService dispatch: " + string.Join(", ", missing));
    }

    private static string FindRepositoryRoot()
    {
        var directory = new DirectoryInfo(AppContext.BaseDirectory);
        while (directory is not null &&
               !File.Exists(Path.Combine(directory.FullName, "AntcloudClone.sln")))
        {
            directory = directory.Parent;
        }

        return directory?.FullName
               ?? throw new InvalidOperationException("AntcloudClone.sln not found above the test output directory.");
    }

    private sealed class FakeSessionController : ISessionController
    {
        public SessionSnapshot Snapshot { get; set; } = new() { State = SessionState.Idle };
        public PlanSnapshot? Plan { get; set; } = new() { PlanName = "Supultimate", LeftMinutes = 8776 };
        public string? StopReason { get; set; }
        public string? LastStopReason => StopReason;
        public StreamLeaveAction LeaveAction { get; set; } = StreamLeaveAction.Ask;
        public event EventHandler<SessionSnapshot>? SnapshotChanged;
        public event EventHandler<StreamStatus>? StreamStatusChanged;

        public void RaiseLatency(double ms)
            => RaiseStatus(new StreamStatus { LatencyMs = ms });

        public void RaiseStatus(StreamStatus status) => StreamStatusChanged?.Invoke(this, status);

        public event EventHandler<int>? TimeLeftWarning { add { } remove { } }
        public event EventHandler? KeepAliveRequested { add { } remove { } }
        public event EventHandler<string>? Diagnostic { add { } remove { } }

        public int LoginWithRefreshCalls { get; private set; }
        public int AdoptCalls { get; private set; }
        public int OfferCalls { get; private set; }
        public int StartCalls { get; private set; }
        public int ConnectCalls { get; private set; }
        public int EnableKeepAliveCalls { get; private set; }
        public int SwitchToKeepAliveCalls { get; private set; }
        public int StopCalls { get; private set; }
        public int SetKeepAliveIntentCalls { get; private set; }
        public bool? LastKeepAliveIntent { get; private set; }
        public int SetStreamMiniCalls { get; private set; }
        public bool? LastStreamMini { get; private set; }
        public bool StreamMiniResult { get; set; } = true;
        public int SaveReplayCalls { get; private set; }
        public bool ReplaySaveResult { get; set; } = true;
        public StartSessionOptions? LastStartOptions { get; private set; }
        public int MutatingCalls { get; private set; }
        public bool AdoptResult { get; set; }
        public bool OfferResult { get; set; } = true;

        public void RaiseSnapshot(SessionSnapshot snapshot)
        {
            Snapshot = snapshot;
            SnapshotChanged?.Invoke(this, snapshot);
        }

        public Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default)
        {
            LoginWithRefreshCalls++;
            MutatingCalls++;
            return Task.FromResult(Plan ?? throw new InvalidOperationException("Plan missing"));
        }

        public Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default)
        {
            MutatingCalls++;
            return Task.FromResult(Plan ?? throw new InvalidOperationException("Plan missing"));
        }

        public Task SendOtpAsync(string phone, CancellationToken ct = default)
        {
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public Task ForgotPasswordAsync(string email, CancellationToken ct = default)
        {
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default)
        {
            MutatingCalls++;
            return Task.FromResult(Plan ?? throw new InvalidOperationException("Plan missing"));
        }

        public Task LogoutAsync(CancellationToken ct = default)
        {
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public Task StartAsync(StartSessionOptions options, CancellationToken ct = default)
        {
            LastStartOptions = options;
            StartCalls++;
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public Task<bool> AdoptRunningClientAsync(CancellationToken ct = default)
        {
            AdoptCalls++;
            MutatingCalls++;
            return Task.FromResult(AdoptResult);
        }

        public Task<bool> TryOfferReconnectAsync(CancellationToken ct = default)
        {
            OfferCalls++;
            MutatingCalls++;
            return Task.FromResult(OfferResult);
        }

        public Task ConnectAsync(StreamSettings settings, CancellationToken ct = default)
        {
            ConnectCalls++;
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public Task EnableKeepAliveAsync(StreamSettings settings, CancellationToken ct = default)
        {
            EnableKeepAliveCalls++;
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public Task SwitchToKeepAliveAsync(StreamSettings settings, CancellationToken ct = default)
        {
            SwitchToKeepAliveCalls++;
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public void SetKeepAliveIntent(bool enabled)
        {
            SetKeepAliveIntentCalls++;
            LastKeepAliveIntent = enabled;
            MutatingCalls++;
        }

        public void DismissError() => MutatingCalls++;

        public void EndCooldown() => MutatingCalls++;

        public Task DisconnectAsync(CancellationToken ct = default)
        {
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public Task StopAsync(CancellationToken ct = default)
        {
            StopCalls++;
            MutatingCalls++;
            return Task.CompletedTask;
        }

        public ClipboardCommand CreateClipboardPasteCommand(string? text = null) => new() { Text = text };

        public Task<bool> SetStreamMiniAsync(bool on, CancellationToken ct = default)
        {
            SetStreamMiniCalls++;
            LastStreamMini = on;
            MutatingCalls++;
            return Task.FromResult(StreamMiniResult);
        }

        public Task<bool> SaveReplayAsync(CancellationToken ct = default)
        {
            SaveReplayCalls++;
            MutatingCalls++;
            return Task.FromResult(ReplaySaveResult);
        }
    }

    private static (NovaBridgeService Bridge, FakeSink Sink) Create(FakeSessionController controller)
    {
        var created = CreateWithDeps(controller);
        return (created.Bridge, created.Sink);
    }

    private static (NovaBridgeService Bridge, FakeSink Sink, HostSettingsStore Settings,
        HostSessionHistoryStore History, HostLogBuffer Logs) CreateWithDeps(
        FakeSessionController controller,
        FakeClock? clock = null,
        SessionDataMeter? dataMeter = null,
        string? settingsPath = null,
        string? historyPath = null,
        IRecordingService? recording = null,
        IAntcloudApi? api = null,
        FakeShell? shell = null)
    {
        var settings = new HostSettingsStore(settingsPath ?? Path.Combine(Path.GetTempPath(), "nova-bridge-" + Guid.NewGuid().ToString("N") + ".json"));
        var history = new HostSessionHistoryStore(historyPath ?? Path.Combine(Path.GetTempPath(), "nova-bridge-history-" + Guid.NewGuid().ToString("N") + ".json"));
        var logs = new HostLogBuffer();
        var environment = new HostEnvironmentService(api ?? new FakeAntcloudApi(), clientPath: null);
        var nativeShell = shell ?? new FakeShell();
        var sink = new FakeSink();
        var bridge = new NovaBridgeService(
            controller,
            settings,
            history,
            logs,
            environment,
            nativeShell,
            clock ?? new FakeClock(),
            sink,
            recording,
            secondDisplay: null,
            speedTest: null,
            dataMeter: dataMeter);
        return (bridge, sink, settings, history, logs);
    }

    private static JsonElement Payload(object payload)
    {
        using var document = JsonDocument.Parse(JsonSerializer.Serialize(payload, HostJson.Options));
        return document.RootElement.Clone();
    }

    [Fact]
    public async Task Session_current_returns_existing_snapshot_and_plan()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot
            {
                State = SessionState.Ready,
                VmIp = "10.0.0.7",
                TimeLeftMinutes = 42,
                OnSince = new DateTimeOffset(2026, 10, 27, 18, 2, 0, TimeSpan.Zero),
                ReconnectOffered = true
            },
            Plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 8776 }
        };
        var (bridge, _) = Create(controller);

        var result = await bridge.InvokeAsync("session.current", null);
        using var document = JsonDocument.Parse(JsonSerializer.Serialize(result, HostJson.Options));
        var snapshot = document.RootElement.GetProperty("snapshot");
        var plan = document.RootElement.GetProperty("plan");

        Assert.Equal("Ready", snapshot.GetProperty("state").GetString());
        Assert.Equal("10.0.0.7", snapshot.GetProperty("vmIp").GetString());
        Assert.Equal(42, snapshot.GetProperty("timeLeftMinutes").GetInt32());
        Assert.Equal("2026-10-27T18:02:00.0000000+00:00", snapshot.GetProperty("onSince").GetString());
        Assert.True(snapshot.GetProperty("reconnectOffered").GetBoolean());
        Assert.Equal("Supultimate", plan.GetProperty("planName").GetString());
        Assert.Equal(8776, plan.GetProperty("leftMinutes").GetInt32());
    }

    [Fact]
    public async Task Session_current_is_a_pure_read()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Idle },
            Plan = new PlanSnapshot { PlanName = "Supultimate", LeftMinutes = 8776 }
        };
        var (bridge, sink) = Create(controller);

        await bridge.InvokeAsync("session.current", null);

        Assert.Equal(0, controller.MutatingCalls);
        Assert.Equal(0, controller.LoginWithRefreshCalls);
        Assert.Equal(0, controller.AdoptCalls);
        Assert.Equal(0, controller.OfferCalls);
        Assert.Equal(0, controller.StartCalls);
        Assert.False(sink.Events.Any(e => e.Event != "logs.appended"));
    }

    [Fact]
    public void Webview_json_renders_reconnectOffered_from_snapshot_event()
    {
        var controller = new FakeSessionController();
        var (_, sink) = Create(controller);

        controller.RaiseSnapshot(new SessionSnapshot
        {
            State = SessionState.Ready,
            VmIp = "10.0.0.7",
            ReconnectOffered = true,
            OnSince = new DateTimeOffset(2026, 10, 27, 17, 55, 0, TimeSpan.Zero),
            UpdatedAt = new DateTimeOffset(2026, 10, 27, 18, 0, 0, TimeSpan.Zero)
        });

        var evt = sink.Events.Single(e => e.Event == "session.snapshotChanged");
        var json = JsonSerializer.Serialize(new { __nova_event = true, @event = evt.Event, payload = evt.Payload }, HostJson.Options);
        using var document = JsonDocument.Parse(json);
        var payload = document.RootElement.GetProperty("payload");

        Assert.True(document.RootElement.GetProperty("__nova_event").GetBoolean());
        Assert.Equal("session.snapshotChanged", document.RootElement.GetProperty("event").GetString());
        Assert.True(payload.GetProperty("reconnectOffered").GetBoolean());
        Assert.Equal("2026-10-27T17:55:00.0000000+00:00", payload.GetProperty("onSince").GetString());
        Assert.Equal("Ready", payload.GetProperty("state").GetString());
    }

    [Fact]
    public async Task Post_login_adopts_local_client_without_offering_reconnect()
    {
        var controller = new FakeSessionController { AdoptResult = true, OfferResult = true };
        var (bridge, _) = Create(controller);

        var result = await bridge.InvokeAsync("session.loginWithRefresh", null);

        Assert.IsType<UiPlan>(result);
        Assert.Equal(1, controller.AdoptCalls);
        Assert.Equal(0, controller.OfferCalls);
    }

    [Fact]
    public async Task Post_login_offers_remote_reconnect_when_local_client_not_adopted()
    {
        var controller = new FakeSessionController { AdoptResult = false, OfferResult = true };
        var (bridge, _) = Create(controller);

        var result = await bridge.InvokeAsync("session.loginWithRefresh", null);

        Assert.IsType<UiPlan>(result);
        Assert.Equal(1, controller.AdoptCalls);
        Assert.Equal(1, controller.OfferCalls);
    }

    [Fact]
    public async Task Cancel_can_reach_the_bridge_before_its_start()
    {
        var controller = new FakeSessionController();
        var (bridge, _) = Create(controller);
        await bridge.InvokeAsync("session.stop", Payload(new { startId = "first" }));
        await bridge.InvokeAsync("session.start", Payload(new { startId = "first", settings = new { fps = 60 } }));
        Assert.Equal(0, controller.StartCalls);
        await bridge.InvokeAsync("session.start", Payload(new { startId = "next", settings = new { fps = 60 } }));
        Assert.Equal(1, controller.StartCalls);
    }

    [Fact]
    public async Task Duplicate_session_start_is_ignored_while_streaming()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Streaming, VmIp = "10.0.0.7" }
        };
        var (bridge, _) = Create(controller);

        var result = await bridge.InvokeAsync("session.start", null);

        Assert.Null(result);
        Assert.Equal(0, controller.StartCalls);
        Assert.Equal(0, controller.MutatingCalls);
    }

    [Fact]
    public async Task Settings_leave_action_is_applied_to_controller_on_load_and_change()
    {
        var directory = Path.Combine(Path.GetTempPath(), "nova-bridge-leave-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var settingsPath = Path.Combine(directory, "settings.json");
        var historyPath = Path.Combine(directory, "history.json");
        try
        {
            File.WriteAllText(settingsPath, JsonSerializer.Serialize(new { leaveAction = "Stop" }));
            var controller = new FakeSessionController();
            var (bridge, _, settings, _, _) = CreateWithDeps(
                controller,
                settingsPath: settingsPath,
                historyPath: historyPath);

            Assert.Equal(StreamLeaveAction.Stop, controller.LeaveAction);

            await bridge.InvokeAsync("settings.set", Payload(new { leaveAction = "Keep" }));
            Assert.Equal(StreamLeaveAction.Keep, controller.LeaveAction);

            using var patch = JsonDocument.Parse(JsonSerializer.Serialize(new { leaveAction = "bogus" }));
            settings.ApplyPatch(patch.RootElement);
            Assert.Equal(StreamLeaveAction.Ask, controller.LeaveAction);
        }
        finally
        {
            CleanupDirectory(directory);
        }
    }

    [Fact]
    public async Task Settings_set_and_applyPreset_fail_with_settingsNotSaved()
    {
        var directory = Path.Combine(Path.GetTempPath(), "nova-bridge-blocked-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var blocker = Path.Combine(directory, "blocker");
        File.WriteAllText(blocker, "not a directory");
        try
        {
            var controller = new FakeSessionController();
            var (bridge, sink, settings, _, _) = CreateWithDeps(
                controller,
                settingsPath: Path.Combine(blocker, "settings.json"),
                historyPath: Path.Combine(directory, "history.json"));

            var error = await Assert.ThrowsAsync<NovaBridgeException>(
                () => bridge.InvokeAsync("settings.set", Payload(new { resolution = "P720" })));
            Assert.Equal("settingsNotSaved", error.Code);
            Assert.NotEmpty(error.Message);
            Assert.Equal(new UiStreamSettings().Resolution, settings.Current.Resolution);
            Assert.DoesNotContain(sink.Events, e => e.Event == "settings.changed");

            var presetError = await Assert.ThrowsAsync<NovaBridgeException>(
                () => bridge.InvokeAsync("settings.applyPreset", Payload(new { preset = "FourKHdr" })));
            Assert.Equal("settingsNotSaved", presetError.Code);
            Assert.Equal(new UiStreamSettings().Resolution, settings.Current.Resolution);
            Assert.DoesNotContain(sink.Events, e => e.Event == "settings.changed");
        }
        finally
        {
            CleanupDirectory(directory);
        }
    }

    [Fact]
    public async Task Session_start_and_connect_survive_settings_save_failure_with_a_warning()
    {
        var directory = Path.Combine(Path.GetTempPath(), "nova-bridge-start-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var blocker = Path.Combine(directory, "blocker");
        File.WriteAllText(blocker, "not a directory");
        try
        {
            var controller = new FakeSessionController();
            var (bridge, _, _, _, logs) = CreateWithDeps(
                controller,
                settingsPath: Path.Combine(blocker, "settings.json"),
                historyPath: Path.Combine(directory, "history.json"));

            var startPayload = Payload(new
            {
                keepAlive = false,
                settings = new { resolution = "P720", fps = 120, packetSize = 512 }
            });
            var startResult = await bridge.InvokeAsync("session.start", startPayload);

            Assert.Null(startResult);
            Assert.Equal(1, controller.StartCalls);
            Assert.NotNull(controller.LastStartOptions);
            Assert.Equal(ResolutionTier.P720, controller.LastStartOptions!.Settings.Resolution);
            Assert.Equal(120, controller.LastStartOptions.Settings.Fps);
            Assert.Equal(1024, controller.LastStartOptions.Settings.PacketSize);
            Assert.Single(logs.Snapshot().Where(line =>
                line.Level == "warn" &&
                line.Msg.Contains("settings could not be saved", StringComparison.OrdinalIgnoreCase)));

            var connectPayload = Payload(new
            {
                settings = new { resolution = "P1440", fps = 90, packetSize = 2000 }
            });
            await bridge.InvokeAsync("session.connect", connectPayload);

            Assert.Equal(1, controller.ConnectCalls);
            Assert.Equal(2, logs.Snapshot().Count(line =>
                line.Level == "warn" &&
                line.Msg.Contains("settings could not be saved", StringComparison.OrdinalIgnoreCase)));
        }
        finally
        {
            CleanupDirectory(directory);
        }
    }

    [Fact]
    public async Task KeepAlive_toggle_while_streaming_hides_the_stream()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Streaming }
        };
        var (bridge, _) = Create(controller);

        await bridge.InvokeAsync("keepAlive.toggle", null);

        Assert.Equal(1, controller.SwitchToKeepAliveCalls);
        Assert.Equal(0, controller.StopCalls);
        Assert.Equal(0, controller.EnableKeepAliveCalls);
        Assert.Equal(0, controller.SetKeepAliveIntentCalls);
    }

    [Fact]
    public async Task Small_stream_needs_a_live_stream_and_sends_the_wish()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Streaming }
        };
        var (bridge, _) = Create(controller);

        await bridge.InvokeAsync("session.miniStream", Payload(new { on = true }));

        Assert.Equal(1, controller.SetStreamMiniCalls);
        Assert.True(controller.LastStreamMini);

        controller.StreamMiniResult = false;
        var notReady = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("session.miniStream", Payload(new { on = false })));
        Assert.Equal("streamNotReady", notReady.Code);
        Assert.Equal("The stream window is not ready.", notReady.Message);

        controller.Snapshot = new SessionSnapshot { State = SessionState.Idle };
        var idle = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("session.miniStream", Payload(new { on = true })));
        Assert.Equal("notStreaming", idle.Code);
        Assert.Equal("There is no stream to make small.", idle.Message);
    }

    [Fact]
    public async Task Save_replay_needs_a_live_stream_and_instant_replay_on()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Streaming }
        };
        var (bridge, _, _, _, _) = CreateWithDeps(controller);

        var off = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("session.saveReplay", null));
        Assert.Equal("replayOff", off.Code);
        Assert.Equal("Instant replay is off. Turn it on in Settings, Recording.", off.Message);

        using (var on = JsonDocument.Parse("{\"instantReplay\":true}"))
        {
            await bridge.InvokeAsync("settings.set", on.RootElement);
        }

        await bridge.InvokeAsync("session.saveReplay", null);
        Assert.Equal(1, controller.SaveReplayCalls);

        controller.ReplaySaveResult = false;
        var notReady = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("session.saveReplay", null));
        Assert.Equal("streamNotReady", notReady.Code);
        Assert.Equal("The stream window is not ready.", notReady.Message);

        controller.Snapshot = new SessionSnapshot { State = SessionState.Idle };
        var idle = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("session.saveReplay", null));
        Assert.Equal("notStreaming", idle.Code);
        Assert.Equal("There is no stream to save a replay from.", idle.Message);
    }

    [Fact]
    public async Task KeepAlive_toggle_while_keeping_alive_stops_the_session()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.KeepAlive }
        };
        var (bridge, _) = Create(controller);

        await bridge.InvokeAsync("session.hideStream", null);
        Assert.Equal(0, controller.StopCalls);

        await bridge.InvokeAsync("keepAlive.toggle", null);

        Assert.Equal(1, controller.StopCalls);
        Assert.Equal(0, controller.SwitchToKeepAliveCalls);
        Assert.Equal(0, controller.EnableKeepAliveCalls);
        Assert.Equal(0, controller.SetKeepAliveIntentCalls);
    }

    [Theory]
    [InlineData(SessionState.Ready, false, true)]
    [InlineData(SessionState.Starting, false, true)]
    [InlineData(SessionState.Booting, false, true)]
    [InlineData(SessionState.Connecting, false, true)]
    [InlineData(SessionState.Ready, true, false)]
    public async Task KeepAlive_toggle_before_streaming_only_flips_intent(
        SessionState state,
        bool currentIntent,
        bool expectedIntent)
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = state, KeepAliveEnabled = currentIntent }
        };
        var (bridge, _) = Create(controller);

        await bridge.InvokeAsync("keepAlive.toggle", null);

        Assert.Equal(1, controller.SetKeepAliveIntentCalls);
        Assert.Equal(expectedIntent, controller.LastKeepAliveIntent);
        Assert.Equal(0, controller.EnableKeepAliveCalls);
        Assert.Equal(0, controller.SwitchToKeepAliveCalls);
        Assert.Equal(0, controller.StopCalls);
    }

    [Theory]
    [InlineData(SessionState.Idle)]
    [InlineData(SessionState.Error)]
    [InlineData(SessionState.Cooldown)]
    [InlineData(SessionState.LoggedOut)]
    public async Task KeepAlive_toggle_without_running_session_throws_notRunning(SessionState state)
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = state }
        };
        var (bridge, _) = Create(controller);

        var error = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("keepAlive.toggle", null));

        Assert.Equal("notRunning", error.Code);
        Assert.NotEmpty(error.Message);
        Assert.Equal(0, controller.MutatingCalls);
        Assert.Equal(0, controller.EnableKeepAliveCalls);
        Assert.Equal(0, controller.SetKeepAliveIntentCalls);
    }

    [Fact]
    public void History_keeps_each_hold_where_it_happened()
    {
        var controller = new FakeSessionController { Snapshot = new SessionSnapshot { State = SessionState.Idle } };
        var start = new DateTimeOffset(2026, 12, 22, 23, 30, 0, TimeSpan.Zero);
        var clock = new FakeClock { UtcNow = start };
        var (bridge, _, _, history, _) = CreateWithDeps(controller, clock);
        using (bridge)
        {
            controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
            clock.UtcNow = start.AddMinutes(30);
            controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
            clock.UtcNow = start.AddMinutes(90);
            controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
            clock.UtcNow = start.AddMinutes(95);
            controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Idle });

            var record = Assert.Single(history.Snapshot());
            Assert.Equal(35, record.Held);
            Assert.Collection(record.HeldSpans!,
                first => Assert.Equal(new UiHeldSpan(start, start.AddMinutes(30)), first),
                last => Assert.Equal(new UiHeldSpan(start.AddMinutes(90), clock.UtcNow), last));
        }
    }

    [Fact]
    public void Reconnect_accumulates_data_on_one_history_record()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Idle }
        };
        var iface = new FakeCounterInterface("fake0");
        var meter = new SessionDataMeter(_ => iface);
        var (bridge, _, _, history, _) = CreateWithDeps(controller, dataMeter: meter);

        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        iface.Advance(rx: 1_000, tx: 100);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Connecting });
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        iface.Advance(rx: 2_000, tx: 200);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Idle });

        var record = Assert.Single(history.Snapshot());
        Assert.Equal(3_000, record.BytesDown);
        Assert.Equal(300, record.BytesUp);
    }

    private sealed class PlugCounters(string name) : IInterfaceCounters
    {
        public long Rx;
        public int Reads;
        public string Name => name;

        public (long Rx, long Tx) Read()
        {
            Interlocked.Increment(ref Reads);
            return (Interlocked.Read(ref Rx), 0);
        }
    }

    [Fact]
    public async Task Data_moved_while_the_PC_is_kept_on_survives_an_unplugged_adapter()
    {
        var cable = new PlugCounters("en5");
        var wifi = new PlugCounters("en0");
        IInterfaceCounters current = cable;
        var controller = new FakeSessionController();
        var (bridge, _, _, history, _) = CreateWithDeps(
            controller, dataMeter: new SessionDataMeter(_ => Volatile.Read(ref current)));
        bridge.HoldMeterInterval = TimeSpan.FromMilliseconds(20);

        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.KeepAlive, VmIp = "10.0.0.1" });
        Interlocked.Exchange(ref cable.Rx, 1000);
        var seen = Volatile.Read(ref cable.Reads);
        await Wait.UntilAsync(() => Volatile.Read(ref cable.Reads) >= seen + 2);
        Interlocked.Exchange(ref cable.Rx, -1);
        Volatile.Write(ref current, wifi);
        await Wait.UntilAsync(() => Volatile.Read(ref wifi.Reads) >= 2);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Cooldown });

        Assert.Equal(1000, Assert.Single(history.Snapshot()).BytesDown);
    }

    [Fact]
    public void Mic_notes_name_the_computer_the_microphone_is_on()
    {
        var blocked = new UiMicStatus(true, "error", "blocked");
        var none = new UiMicStatus(true, "error", "noMic");

        Assert.Equal("Mic: blocked by macOS, see System Settings", NovaBridgeService.MicNote(blocked, mac: true));
        Assert.Equal("Mic: no microphone found on this Mac", NovaBridgeService.MicNote(none, mac: true));
        Assert.Contains("Windows", NovaBridgeService.MicNote(blocked, mac: false));
    }

    [Fact]
    public async Task What_a_stream_reports_in_one_second_reaches_the_pages_as_one()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Streaming }
        };
        var (_, sink, _, _, _) = CreateWithDeps(controller);
        UiStreamStatus[] Sent() => sink.Events.ToArray()
            .Where(e => e.Event == "session.streamStatusChanged")
            .Select(e => (UiStreamStatus)e.Payload!)
            .ToArray();

        // The first numbers are there at once.
        controller.RaiseStatus(new StreamStatus { LatencyMs = 1, ConnectionStatus = 0 });
        Assert.Equal(1, Assert.Single(Sent()).LatencyMs);

        // Seven lines a second, each with all the numbers so far.
        for (var i = 2; i <= 8; i++)
        {
            controller.RaiseStatus(new StreamStatus { LatencyMs = i, ConnectionStatus = 0 });
        }

        await Wait.UntilAsync(() => Sent().Length > 1);
        await Task.Delay(300);
        Assert.Equal([1, 8], Sent().Select(s => s.LatencyMs));

        // A connection that turns bad and the first picture do not wait.
        controller.RaiseStatus(new StreamStatus { LatencyMs = 9, ConnectionStatus = 1 });
        Assert.Equal(1, Sent()[^1].ConnectionStatus);
        controller.RaiseStatus(new StreamStatus { LatencyMs = 9, ConnectionStatus = 1, FirstVideoPacket = true });
        Assert.True(Sent()[^1].FirstVideoPacket);
        Assert.Equal(4, Sent().Length);

        // The last numbers of a stream come before its end, and none after it.
        controller.RaiseStatus(new StreamStatus { LatencyMs = 10, ConnectionStatus = 1, FirstVideoPacket = true });
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Idle });
        await Task.Delay(300);
        var names = sink.Events.ToArray().Select(e => e.Event).ToList();
        Assert.Equal(10, Sent()[^1].LatencyMs);
        Assert.True(names.LastIndexOf("session.streamStatusChanged") < names.IndexOf("session.snapshotChanged"));
    }

    [Fact]
    public async Task Shutdown_flushes_the_waiting_status_once_and_sends_nothing_after_it()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Streaming }
        };
        var (bridge, sink, _, _, _) = CreateWithDeps(controller);
        UiStreamStatus[] Sent() => sink.Events.ToArray()
            .Where(e => e.Event == "session.streamStatusChanged")
            .Select(e => (UiStreamStatus)e.Payload!)
            .ToArray();

        controller.RaiseStatus(new StreamStatus { LatencyMs = 1, ConnectionStatus = 0 });
        Assert.Equal(1, Assert.Single(Sent()).LatencyMs);

        // The next one waits for the gather timer.
        controller.RaiseStatus(new StreamStatus { LatencyMs = 2, ConnectionStatus = 0 });
        Assert.Single(Sent());

        bridge.Shutdown();
        Assert.Equal([1, 2], Sent().Select(s => s.LatencyMs));

        // The timer is gone with the bridge: nothing more while quitting or after it.
        bridge.Shutdown();
        controller.RaiseStatus(new StreamStatus { LatencyMs = 3, ConnectionStatus = 1 });
        await Task.Delay(300);
        Assert.Equal([1, 2], Sent().Select(s => s.LatencyMs));
    }

    [Fact]
    public void History_records_the_average_ping_of_each_session()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Idle }
        };
        var (_, _, _, history, _) = CreateWithDeps(controller);

        controller.RaiseLatency(900);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        controller.RaiseLatency(50);
        controller.RaiseLatency(0);
        controller.RaiseLatency(70);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
        controller.RaiseLatency(400);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Idle });
        Assert.Equal(60, Assert.Single(history.Snapshot()).AvgPingMs);

        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Idle });
        Assert.Null(history.Snapshot()[0].AvgPingMs);
    }

    [Fact]
    public void Session_starting_in_keepalive_meters_from_the_start()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Idle }
        };
        var iface = new FakeCounterInterface("fake0");
        var meter = new SessionDataMeter(_ => iface);
        var (bridge, _, _, history, _) = CreateWithDeps(controller, dataMeter: meter);

        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
        iface.Advance(rx: 500, tx: 50);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Idle });

        var record = Assert.Single(history.Snapshot());
        Assert.Equal(500, record.BytesDown);
        Assert.Equal(50, record.BytesUp);
    }

    [Fact]
    public void Adapter_change_mid_session_adds_the_segments()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Idle }
        };
        var first = new FakeCounterInterface("fake0");
        var second = new FakeCounterInterface("fake1");
        second.Advance(rx: 5_000, tx: 500);
        IInterfaceCounters current = first;
        var meter = new SessionDataMeter(_ => current);
        var (bridge, _, _, history, _) = CreateWithDeps(controller, dataMeter: meter);

        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        first.Advance(rx: 1_000, tx: 100);
        current = second;
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.KeepAlive });
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        second.Advance(rx: 2_000, tx: 200);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Idle });

        var record = Assert.Single(history.Snapshot());
        Assert.Equal(3_000, record.BytesDown);
        Assert.Equal(300, record.BytesUp);
    }

    [Fact]
    public void Disposing_the_bridge_finishes_and_saves_the_active_record()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Idle }
        };
        var iface = new FakeCounterInterface("fake0");
        var meter = new SessionDataMeter(_ => iface);
        var (bridge, _, _, history, _) = CreateWithDeps(controller, dataMeter: meter);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        iface.Advance(rx: 1_234, tx: 56);

        bridge.Dispose();

        var record = Assert.Single(history.Snapshot());
        Assert.Equal(1_234, record.BytesDown);
        Assert.Equal(56, record.BytesUp);
        Assert.Equal("you", record.Ended);
    }

    [Fact]
    public async Task Window_close_finishes_and_saves_the_active_record()
    {
        var controller = new FakeSessionController
        {
            Snapshot = new SessionSnapshot { State = SessionState.Idle }
        };
        var iface = new FakeCounterInterface("fake0");
        var meter = new SessionDataMeter(_ => iface);
        var shell = new FakeShell();
        var (bridge, _, _, history, _) = CreateWithDeps(
            controller,
            dataMeter: meter,
            shell: shell);
        controller.RaiseSnapshot(new SessionSnapshot { State = SessionState.Streaming });
        iface.Advance(rx: 2_000, tx: 200);

        await bridge.InvokeAsync("window.close", null);

        Assert.True(shell.Closed);
        var record = Assert.Single(history.Snapshot());
        Assert.Equal(2_000, record.BytesDown);
        Assert.Equal(200, record.BytesUp);
    }

    [Fact]
    public async Task Update_check_reports_error_instead_of_no_update()
    {
        var controller = new FakeSessionController();
        var (bridge, _, _, _, _) = CreateWithDeps(controller, api: new FailingVersionApi());

        var result = await bridge.InvokeAsync("update.check", null);

        var check = Assert.IsType<UiUpdateCheck>(result);
        Assert.False(check.Available);
        Assert.Null(check.LatestVersion);
        Assert.NotNull(check.Error);
        Assert.Contains("version service offline", check.Error);

        var environment = await bridge.InvokeAsync("environment.get", null);
        Assert.IsType<UiEnvironment>(environment);
    }

    [Fact]
    public void Tells_the_user_when_an_offered_pc_turned_off()
    {
        var controller = new FakeSessionController();
        var (_, sink, _, _, _) = CreateWithDeps(controller);
        controller.RaiseSnapshot(new() { State = SessionState.Ready, ReconnectOffered = true });
        Assert.DoesNotContain(sink.Events, IsOfferExpired);

        controller.RaiseSnapshot(new() { State = SessionState.Idle });

        Assert.Single(sink.Events, IsOfferExpired);

        static bool IsOfferExpired((string Event, object? Payload) e)
            => e.Event == "session.event" &&
               JsonSerializer.Serialize(e.Payload).Contains("offer-expired", StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(SessionState.Streaming, "reset", "pc-stopped")]
    [InlineData(SessionState.KeepAlive, "client exited and socket was gone", "pc-stopped")]
    [InlineData(SessionState.Streaming, "plan ended", "planover")]
    [InlineData(SessionState.Ready, "plan ended", "planover")]
    [InlineData(SessionState.Booting, "stopped", null)]
    [InlineData(SessionState.Cooldown, "reset", null)]
    public void Says_why_a_pc_went_off_only_when_the_user_did_not_do_it(
        SessionState before, string reason, string? expected)
    {
        var controller = new FakeSessionController();
        var (_, sink, _, _, _) = CreateWithDeps(controller);
        controller.RaiseSnapshot(new() { State = before });
        sink.Events.Clear();
        controller.StopReason = reason;

        controller.RaiseSnapshot(new() { State = SessionState.Idle });

        var told = sink.Events
            .Where(e => e.Event == "session.event")
            .Select(e => JsonSerializer.Serialize(e.Payload))
            .Where(p => p.Contains("pc-stopped", StringComparison.Ordinal) ||
                        p.Contains("planover", StringComparison.Ordinal) ||
                        p.Contains("offer-expired", StringComparison.Ordinal))
            .ToList();
        if (expected is null)
        {
            Assert.Empty(told);
        }
        else
        {
            Assert.Contains(expected, Assert.Single(told), StringComparison.Ordinal);
        }
    }

    [Fact]
    public async Task Sign_in_does_not_wait_for_the_server_status()
    {
        var gate = new TaskCompletionSource();
        var api = new FakeAntcloudApi { StatusGate = gate.Task };
        var (bridge, sink, _, _, _) = CreateWithDeps(new FakeSessionController(), api: api);

        await bridge.InvokeAsync("session.importSaved", null).WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(3, api.StatusCalls);
        Assert.DoesNotContain(sink.Events, e => e.Event == "environment.changed");
        gate.SetResult();
        for (var i = 0; i < 250 && sink.Events.All(e => e.Event != "environment.changed"); i++)
        {
            await Task.Delay(20);
        }

        Assert.Contains(sink.Events, e => e.Event == "environment.changed");
    }

    [Fact]
    public async Task A_slow_old_status_does_not_replace_a_newer_one()
    {
        var gate = new TaskCompletionSource();
        var api = new FakeAntcloudApi { StatusGate = gate.Task };
        var (bridge, sink, _, _, _) = CreateWithDeps(new FakeSessionController(), api: api);
        var old = bridge.InvokeAsync("environment.get", null);

        api.StatusGate = Task.CompletedTask;
        await bridge.InvokeAsync("environment.get", null);
        gate.SetResult();
        await old;

        Assert.Single(sink.Events, e => e.Event == "environment.changed");
    }

    [Fact]
    public async Task HostEnvironmentService_propagates_version_failure()
    {
        var service = new HostEnvironmentService(new FailingVersionApi(), clientPath: null);

        await Assert.ThrowsAsync<InvalidOperationException>(() => service.GetServiceVersionAsync());
    }

    private static void CleanupDirectory(string directory)
    {
        try
        {
            foreach (var file in Directory.GetFiles(directory))
            {
                File.Delete(file);
            }

            Directory.Delete(directory);
        }
        catch
        {
            // Best effort cleanup.
        }
    }

    private sealed class FakeCounterInterface : IInterfaceCounters
    {
        private long _rx;
        private long _tx;

        public FakeCounterInterface(string name)
        {
            Name = name;
        }

        public string Name { get; }

        public (long Rx, long Tx) Read() => (_rx, _tx);

        public void Advance(long rx, long tx)
        {
            _rx += rx;
            _tx += tx;
        }
    }

    private sealed class FailingVersionApi : IAntcloudApi
    {
        private readonly FakeAntcloudApi _inner = new();

        public Task<ServiceVersion> GetVersionAsync(CancellationToken ct = default)
            => Task.FromException<ServiceVersion>(new InvalidOperationException("version service offline"));

        public Task<RefreshResult> RefreshAsync(string refreshToken, CancellationToken ct = default)
            => _inner.RefreshAsync(refreshToken, ct);

        public Task<AccountUser> GetMeAsync(string accessToken, CancellationToken ct = default)
            => _inner.GetMeAsync(accessToken, ct);

        public Task<LoginResult> LoginAsync(string email, string password, CancellationToken ct = default)
            => _inner.LoginAsync(email, password, ct);

        public Task<OtpSendResult> SendOtpAsync(string phone, CancellationToken ct = default)
            => _inner.SendOtpAsync(phone, ct);

        public Task ForgotPasswordAsync(string email, CancellationToken ct = default)
            => _inner.ForgotPasswordAsync(email, ct);

        public Task<LoginResult> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default)
            => _inner.LoginWithOtpAsync(phone, otp, ct);

        public Task<string> GetVmIpAsync(string accessToken, CancellationToken ct = default)
            => _inner.GetVmIpAsync(accessToken, ct);

        public Task<bool> CheckConnectionAsync(string accessToken, CancellationToken ct = default)
            => _inner.CheckConnectionAsync(accessToken, ct);

        public Task<bool> VmAuthAsync(string accessToken, string pin, CancellationToken ct = default)
            => _inner.VmAuthAsync(accessToken, pin, ct);

        public Task<DateTimeOffset> GetRealtimeAsync(CancellationToken ct = default)
            => _inner.GetRealtimeAsync(ct);

        public Task<MaintenanceStatus> GetMaintenanceAsync(CancellationToken ct = default)
            => _inner.GetMaintenanceAsync(ct);

        public Task LogoutAsync(string accessToken, CancellationToken ct = default)
            => _inner.LogoutAsync(accessToken, ct);
    }
}
