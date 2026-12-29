using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Downloads;
using AntcloudClone.Infrastructure.Files;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public sealed class FilesDownloadsBridgeTests
{
    private sealed class FakeFileLink : IFileLink
    {
        public bool IsConnected { get; set; }
        public Task<FileUploadResult> UploadAsync(
            string name, Stream content, long length, IProgress<long>? progress, CancellationToken ct)
            => Task.FromResult(new FileUploadResult(FileUploadOutcome.Sent, name));
    }

    private sealed class FakeDownloads : IDownloadLink
    {
        public bool IsConnected { get; set; } = true;
        public Task<DownloadAnswer> GetAsync(CancellationToken ct)
            => Task.FromResult(new DownloadAnswer(
                DownloadFetchStatus.Ok, new HelperDownloads("none", "none", 600)));
    }

    private sealed class Shell : INativeShell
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
            => Task.FromResult(new UiClipboardResult());
    }

    private sealed class Sink : INovaEventSink
    {
        public void Emit(string eventName, object? payload) { }
    }

    private static (NovaBridgeService Bridge, string File) Create()
    {
        var api = new FakeAntcloudApi();
        var clock = new FakeClock();
        var controller = new SessionController(
            api, new FakeSocketSession(), new FakeClientLauncher(), new FakeTokenStore(), clock);
        var shell = new Shell();
        var root = Path.Combine(Path.GetTempPath(), "nova-fd-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var file = Path.Combine(root, "a.txt");
        File.WriteAllText(file, "hello");
        var files = new FileSendService(new FakeFileLink(), _ => { }) { AutoClear = false };
        var downloads = new DownloadGuardService(new FakeDownloads(), controller, shell, clock)
        {
            AutoPoll = false
        };
        var bridge = new NovaBridgeService(
            controller,
            new HostSettingsStore(Path.Combine(root, "settings.json")),
            new HostSessionHistoryStore(Path.Combine(root, "history.json")),
            new HostLogBuffer(),
            new HostEnvironmentService(api, clientPath: null),
            shell,
            clock,
            new Sink(),
            files: files,
            downloads: downloads);
        return (bridge, file);
    }

    [Fact]
    public async Task Files_list_and_send_work_and_send_needs_paths()
    {
        var (bridge, file) = Create();
        using var disposable = bridge;

        var list = await bridge.InvokeAsync("files.list", null);
        var empty = Assert.IsType<UiFileSend>(list);
        Assert.Empty(empty.Items);

        var error = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("files.send", JsonSerializer.SerializeToElement(new { })));
        Assert.Equal("unknown", error.Code);

        var sent = Assert.IsType<UiFileSend>(
            await bridge.InvokeAsync(
                "files.send", JsonSerializer.SerializeToElement(new { paths = new[] { file } })));
        var item = Assert.Single(sent.Items);
        Assert.Equal("failed", item.State);
        Assert.Equal("pcOff", item.Error);

        var cancelError = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("files.cancel", JsonSerializer.SerializeToElement(new { })));
        Assert.Equal("unknown", cancelError.Code);
    }

    [Fact]
    public async Task Downloads_get_set_and_cancel_follow_the_contract()
    {
        var (bridge, _) = Create();
        using var disposable = bridge;

        var off = Assert.IsType<UiDownloadsStatus>(await bridge.InvokeAsync("downloads.get", null));
        Assert.False(off.Armed);
        Assert.Equal("off", off.Phase);

        var error = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("downloads.set", JsonSerializer.SerializeToElement(new { on = true })));
        Assert.Equal("notStreaming", error.Code);

        var stillOff = Assert.IsType<UiDownloadsStatus>(
            await bridge.InvokeAsync("downloads.set", JsonSerializer.SerializeToElement(new { on = false })));
        Assert.False(stillOff.Armed);

        var cancelled = Assert.IsType<UiDownloadsStatus>(
            await bridge.InvokeAsync("downloads.cancel", null));
        Assert.False(cancelled.Armed);
    }
}
