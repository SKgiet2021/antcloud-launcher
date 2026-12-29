using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Tailscale;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class NovaBridgeNativeToolsTests
{
    [Fact]
    public async Task HoldTimer_get_returns_nullable_stop_at_contract()
    {
        var (bridge, controller, _) = CreateBridge();

        var result = await bridge.InvokeAsync("holdTimer.get", null);

        using var json = JsonDocument.Parse(JsonSerializer.Serialize(result, HostJson.Options));
        Assert.True(json.RootElement.TryGetProperty("stopAt", out var stopAt));
        Assert.Equal(JsonValueKind.Null, stopAt.ValueKind);
        Assert.Null(controller.HoldStopAt);
    }

    [Fact]
    public async Task HoldTimer_set_zero_cancels_and_returns_null_stop_at()
    {
        var (bridge, controller, _) = CreateBridge();

        var result = await bridge.InvokeAsync("holdTimer.set", ParsePayload("{\"minutes\":0}"));

        using var json = JsonDocument.Parse(JsonSerializer.Serialize(result, HostJson.Options));
        Assert.True(json.RootElement.TryGetProperty("stopAt", out var stopAt));
        Assert.Equal(JsonValueKind.Null, stopAt.ValueKind);
        Assert.Null(controller.HoldStopAt);
    }

    [Theory]
    [MemberData(nameof(InvalidHoldMinutesPayloads))]
    public async Task HoldTimer_set_rejects_missing_malformed_and_out_of_range_minutes(string? payloadJson)
    {
        var (bridge, controller, _) = CreateBridge();

        var error = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("holdTimer.set", ParsePayload(payloadJson)));

        Assert.Equal("invalidHoldTimer", error.Code);
        Assert.Null(controller.HoldStopAt);
    }

    [Theory]
    [MemberData(nameof(InvalidNotificationPayloads))]
    public async Task Desktop_notify_rejects_missing_malformed_and_unknown_kinds_without_showing_an_alert(string? payloadJson)
    {
        var (bridge, _, _) = CreateBridge();

        var error = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("desktop.notify", ParsePayload(payloadJson)));

        Assert.Equal("invalidNotificationKind", error.Code);
    }

    public static IEnumerable<object?[]> InvalidHoldMinutesPayloads()
    {
        yield return new object?[] { null };
        yield return new object?[] { "[]" };
        yield return new object?[] { "{}" };
        yield return new object?[] { "{\"minutes\":null}" };
        yield return new object?[] { "{\"minutes\":\"5\"}" };
        yield return new object?[] { "{\"minutes\":true}" };
        yield return new object?[] { "{\"minutes\":1.5}" };
        yield return new object?[] { "{\"minutes\":-1}" };
        yield return new object?[] { "{\"minutes\":1441}" };
        yield return new object?[] { "{\"minutes\":2147483648}" };
    }

    public static IEnumerable<object?[]> InvalidNotificationPayloads()
    {
        yield return new object?[] { null };
        yield return new object?[] { "[]" };
        yield return new object?[] { "{}" };
        yield return new object?[] { "{\"kind\":null}" };
        yield return new object?[] { "{\"kind\":1}" };
        yield return new object?[] { "{\"kind\":\"\"}" };
        yield return new object?[] { "{\"kind\":\"other\"}" };
        yield return new object?[] { "{\"kind\":\"READY\"}" };
        yield return new object?[] { "{\"kind\":\" ready\"}" };
    }

    private static JsonElement? ParsePayload(string? json)
    {
        if (json is null)
        {
            return null;
        }

        using var document = JsonDocument.Parse(json);
        return document.RootElement.Clone();
    }

    private static (NovaBridgeService Bridge, SessionController Controller, FakeClock Clock) CreateBridge(
        IRecordingService? recording = null,
        string? settingsPath = null,
        AntcloudLinkHost? link = null,
        INativeShell? shell = null,
        Func<string>? clipboardAccess = null)
    {
        var api = new FakeAntcloudApi();
        var clock = new FakeClock();
        var controller = new SessionController(
            api,
            new FakeSocketSession(),
            new FakeClientLauncher(),
            new FakeTokenStore(),
            clock);
        var settings = new HostSettingsStore(
            settingsPath ?? Path.Combine(Path.GetTempPath(), "nova-native-" + Guid.NewGuid().ToString("N") + ".json"));
        var history = new HostSessionHistoryStore(
            Path.Combine(Path.GetTempPath(), "nova-native-history-" + Guid.NewGuid().ToString("N") + ".json"));
        var environment = new HostEnvironmentService(api, clientPath: null);
        var bridge = new NovaBridgeService(
            controller,
            settings,
            history,
            new HostLogBuffer(),
            environment,
            shell ?? new NullNativeShell(),
            clock,
            new NullEventSink(),
            recording,
            link: link,
            clipboardAccess: clipboardAccess);
        return (bridge, controller, clock);
    }

    [Theory]
    [InlineData("https://login.tailscale.com/a/123", true)]
    [InlineData("https://login.tailscale.com.evil.example/a/123", false)]
    [InlineData("file:///System/Applications/Calculator.app", false)]
    public async Task Link_sign_in_opens_only_the_real_sign_in_page(string url, bool opens)
    {
        var path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());
        using var link = new AntcloudLinkHost(
            "/bin/cat", string.Empty, path);
        try
        {
            link.Start();
            // The helper only counts once it runs.
            Assert.True(SpinWait.SpinUntil(() => link.Pid is not null, TimeSpan.FromSeconds(10)));
            await File.WriteAllTextAsync(path, JsonSerializer.Serialize(new { state = "sign-in", signInUrl = url }));
            var shell = new NullNativeShell();
            var (bridge, _, _) = CreateBridge(link: link, shell: shell);

            var status = JsonSerializer.SerializeToElement(
                await bridge.InvokeAsync("link.status", null), HostJson.Options);
            Assert.Equal("sign-in", status.GetProperty("state").GetString());
            Assert.Equal(opens, status.GetProperty("canSignIn").GetBoolean());
            // An older helper leaves the account out; the app then shows none.
            Assert.Null(status.GetProperty("account").GetString());

            if (opens)
            {
                await bridge.InvokeAsync("link.signIn", null);
            }
            else
            {
                await Assert.ThrowsAsync<NovaBridgeException>(() => bridge.InvokeAsync("link.signIn", null));
            }

            Assert.Equal(opens ? url : null, shell.LinkSignIn);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public async Task Link_status_names_the_account_of_this_side()
    {
        var path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());
        using var link = new AntcloudLinkHost("/bin/cat", string.Empty, path);
        try
        {
            link.Start();
            Assert.True(SpinWait.SpinUntil(() => link.Pid is not null, TimeSpan.FromSeconds(10)));
            await File.WriteAllTextAsync(path, """{ "state": "waiting", "account": "friend@example.com" }""");
            var (bridge, _, _) = CreateBridge(link: link);

            var status = JsonSerializer.SerializeToElement(
                await bridge.InvokeAsync("link.status", null), HostJson.Options);

            Assert.Equal("friend@example.com", status.GetProperty("account").GetString());
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public async Task Link_status_does_not_report_a_status_from_before_the_helper_started()
    {
        var path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());
        await File.WriteAllTextAsync(path,
            """{ "state": "connected", "account": "old@example.com", "signInUrl": "https://login.tailscale.com/a/old" }""");
        File.SetLastWriteTimeUtc(path, DateTime.UtcNow - TimeSpan.FromMinutes(1));
        using var link = new AntcloudLinkHost("/bin/cat", string.Empty, path);
        try
        {
            link.Start();
            Assert.True(SpinWait.SpinUntil(() => link.Pid is not null, TimeSpan.FromSeconds(10)));
            var (bridge, _, _) = CreateBridge(link: link);

            var status = JsonSerializer.SerializeToElement(
                await bridge.InvokeAsync("link.status", null), HostJson.Options);

            Assert.Equal("starting", status.GetProperty("state").GetString());
            Assert.Null(status.GetProperty("account").GetString());
            Assert.False(status.GetProperty("canSignIn").GetBoolean());
            Assert.Equal(JsonValueKind.Null, status.GetProperty("detail").ValueKind);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public async Task Link_status_gives_out_the_error_detail_only_in_the_error_state()
    {
        var path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());
        using var link = new AntcloudLinkHost("/bin/cat", string.Empty, path);
        try
        {
            link.Start();
            Assert.True(SpinWait.SpinUntil(() => link.Pid is not null, TimeSpan.FromSeconds(10)));
            var (bridge, _, _) = CreateBridge(link: link);

            await File.WriteAllTextAsync(path, """{ "state": "connected", "detail": "not an error" }""");
            var connected = JsonSerializer.SerializeToElement(
                await bridge.InvokeAsync("link.status", null), HostJson.Options);
            Assert.Equal(JsonValueKind.Null, connected.GetProperty("detail").ValueKind);

            await File.WriteAllTextAsync(path, """{ "state": "error", "detail": "the other PC does not answer" }""");
            var error = JsonSerializer.SerializeToElement(
                await bridge.InvokeAsync("link.status", null), HostJson.Options);
            Assert.Equal("the other PC does not answer", error.GetProperty("detail").GetString());
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public async Task Link_status_detail_never_contains_the_sign_in_address_or_a_key_and_is_short()
    {
        var path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());
        var url = "https://login.tailscale.com/a/secret";
        var statusJson = JsonSerializer.Serialize(new
        {
            state = "error",
            signInUrl = url,
            detail = $"failed to sign in at {url}: tskey-auth-supersecret key=another {new string('x', 500)}"
        });
        using var link = new AntcloudLinkHost("/bin/cat", string.Empty, path);
        try
        {
            link.Start();
            Assert.True(SpinWait.SpinUntil(() => link.Pid is not null, TimeSpan.FromSeconds(10)));
            await File.WriteAllTextAsync(path, statusJson);
            var (bridge, _, _) = CreateBridge(link: link);

            var status = JsonSerializer.SerializeToElement(
                await bridge.InvokeAsync("link.status", null), HostJson.Options);
            var detail = status.GetProperty("detail").GetString();

            Assert.NotNull(detail);
            Assert.DoesNotContain(url, detail);
            Assert.DoesNotContain("login.tailscale.com", detail);
            Assert.DoesNotContain("tskey-auth-supersecret", detail);
            Assert.DoesNotContain("another", detail);
            Assert.True(detail!.Length <= 300);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public async Task Link_sign_out_drops_the_account_of_this_side()
    {
        var folder = Directory.CreateTempSubdirectory();
        try
        {
            var node = Directory.CreateDirectory(Path.Combine(folder.FullName, "node"));
            using var link = new AntcloudLinkHost(
                "/bin/cat", string.Empty, Path.Combine(folder.FullName, "status.json"));
            link.Start();
            Assert.True(SpinWait.SpinUntil(() => link.Pid is not null, TimeSpan.FromSeconds(10)));
            var (bridge, _, _) = CreateBridge(link: link);

            await bridge.InvokeAsync("link.signOut", null);

            Assert.False(Directory.Exists(node.FullName));
        }
        finally
        {
            folder.Delete(recursive: true);
        }
    }

    [Theory]
    [InlineData("ok")]
    [InlineData("ask")]
    [InlineData("denied")]
    public async Task Link_status_reports_the_clipboard_access(string access)
    {
        var (bridge, _, _) = CreateBridge(clipboardAccess: () => access);

        var status = JsonSerializer.SerializeToElement(
            await bridge.InvokeAsync("link.status", null), HostJson.Options);

        Assert.Equal(access, status.GetProperty("clipboardAccess").GetString());
        Assert.True(status.TryGetProperty("available", out _));
        Assert.True(status.TryGetProperty("state", out _));
        Assert.True(status.TryGetProperty("canSignIn", out _));
    }

    [Fact]
    public async Task Link_status_survives_a_failing_clipboard_access_check()
    {
        var (bridge, _, _) = CreateBridge(
            clipboardAccess: () => throw new InvalidOperationException("no"));

        var status = JsonSerializer.SerializeToElement(
            await bridge.InvokeAsync("link.status", null), HostJson.Options);

        Assert.Equal("ok", status.GetProperty("clipboardAccess").GetString());
    }

    [Theory]
    [InlineData("Idle", "Recording", null, "Recording started")]
    [InlineData("Error", "Recording", null, "Recording started")]
    [InlineData("Recording", "Recording", null, null)]
    [InlineData("Recording", "Paused", null, "Recording paused")]
    [InlineData("Paused", "Recording", null, "Recording resumed")]
    [InlineData("Recording", "Finalizing", null, null)]
    [InlineData("Finalizing", "Idle", null, "Recording saved")]
    [InlineData("Finalizing", "Idle", "No microphone", "Recording saved")]
    [InlineData("Finalizing", "Idle", UiRecordingStatus.StoppedForRoom, null)]
    [InlineData("Finalizing", "Error", null, "Recording not saved")]
    [InlineData("Idle", "Error", null, null)]
    public void Every_step_of_a_recording_is_told_once_over_the_stream(string before, string now, string? warning, string? note)
        => Assert.Equal(note, NovaBridgeService.RecordingNote(before, new UiRecordingStatus { State = now, Warning = warning }));

    [Fact]
    public async Task Screenshot_uses_saved_format_when_payload_is_absent()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-native-settings-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            File.WriteAllText(path, JsonSerializer.Serialize(new { screenshotFormat = "JPEG" }));
            var recording = new FakeRecordingService();
            var (bridge, _, _) = CreateBridge(recording, path);

            var result = await bridge.InvokeAsync("recording.screenshot", null);

            Assert.IsType<UiScreenshotResult>(result);
            Assert.Equal("JPEG", recording.LastScreenshotFormat);
            Assert.Equal(1, recording.ScreenshotCalls);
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
    public async Task Screenshot_payload_format_overrides_the_saved_setting()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-native-settings-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            File.WriteAllText(path, JsonSerializer.Serialize(new { screenshotFormat = "JPEG" }));
            var recording = new FakeRecordingService();
            var (bridge, _, _) = CreateBridge(recording, path);

            await bridge.InvokeAsync(
                "recording.screenshot",
                ParsePayload(JsonSerializer.Serialize(new { format = "PNG" })));
            Assert.Equal("PNG", recording.LastScreenshotFormat);

            await bridge.InvokeAsync(
                "recording.screenshot",
                ParsePayload(JsonSerializer.Serialize(new { format = "jpeg" })));
            Assert.Equal("JPEG", recording.LastScreenshotFormat);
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
    public async Task Screenshot_defaults_to_png_and_rejects_unknown_payload_formats()
    {
        var recording = new FakeRecordingService();
        var (bridge, _, _) = CreateBridge(recording);

        await bridge.InvokeAsync("recording.screenshot", null);
        Assert.Equal("PNG", recording.LastScreenshotFormat);

        var error = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync(
                "recording.screenshot",
                ParsePayload(JsonSerializer.Serialize(new { format = "BMP" }))));
        Assert.Equal("invalidScreenshotFormat", error.Code);
        Assert.Equal(1, recording.ScreenshotCalls);
    }

    [Fact]
    public async Task Show_in_folder_opens_only_the_recorders_own_file()
    {
        var recording = new FakeRecordingService();
        var shell = new NullNativeShell();
        var (bridge, _, _) = CreateBridge(recording: recording, shell: shell);

        var missing = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("recording.showInFolder", ParsePayload("""{"path":"C:\\\\Windows\\\\notepad.exe"}""")));
        Assert.Equal("recordingMissing", missing.Code);

        var file = Path.GetTempFileName();
        try
        {
            recording.Status.FilePath = file;
            await bridge.InvokeAsync("recording.showInFolder", ParsePayload("{}"));
            Assert.Equal(file, shell.ShownInFolder);
        }
        finally
        {
            File.Delete(file);
        }
    }

    private sealed class FakeRecordingService : IRecordingService
    {
        public UiRecordingStatus Status { get; } = new();
        public event EventHandler<UiRecordingStatus>? Changed { add { } remove { } }
        public string? LastScreenshotFormat { get; private set; }
        public int ScreenshotCalls { get; private set; }

        public Task<UiRecordingStatus> StartAsync(UiRecordingRequest? request, CancellationToken ct = default)
            => Task.FromResult(Status);

        public UiRecordingStatus Pause() => Status;
        public UiRecordingStatus Resume() => Status;
        public UiRecordingStatus Stop() => Status;

        public UiScreenshotResult Screenshot(string? format = null)
        {
            ScreenshotCalls++;
            LastScreenshotFormat = format;
            return new UiScreenshotResult { Ok = true, Path = "shot" };
        }

        public void Dispose()
        {
        }
    }

    private sealed class NullEventSink : INovaEventSink
    {
        public void Emit(string eventName, object? payload)
        {
        }
    }

    private sealed class NullNativeShell : INativeShell
    {
        public void OpenPlans() => throw new NotSupportedException();
        public void OpenSignup() => throw new NotSupportedException();
        public void OpenSupport() => throw new NotSupportedException();
        public void OpenUpdate() => throw new NotSupportedException();
        public string? LinkSignIn { get; private set; }
        public void OpenLinkSignIn(string url) => LinkSignIn = url;
        public void OpenMicSettings(bool access) => throw new NotSupportedException();
        public void ShowStream() { }
        public string? ShownInFolder { get; private set; }
        public void ShowInFolder(string path) => ShownInFolder = path;
        public void Minimize() => throw new NotSupportedException();
        public void Maximize() => throw new NotSupportedException();
        public void Close() => throw new NotSupportedException();
        public Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
            => throw new NotSupportedException();
    }
}
