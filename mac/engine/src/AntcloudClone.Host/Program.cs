using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Api;
using AntcloudClone.Infrastructure.Client;
using AntcloudClone.Infrastructure.Downloads;
using AntcloudClone.Infrastructure.Files;
using AntcloudClone.Infrastructure.Games;
using AntcloudClone.Infrastructure.Gpu;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Mic;
using AntcloudClone.Infrastructure.SecondDisplay;
using AntcloudClone.Infrastructure.Socket;
using AntcloudClone.Infrastructure.Storage;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Host;

[SupportedOSPlatform("macos")]
internal static class Program
{
    private static readonly TimeSpan ShutdownLimit = TimeSpan.FromSeconds(7);

    public static async Task<int> Main(string[] args)
    {
        // stdout is reserved for protocol lines; everything else goes to stderr.
        Console.SetOut(Console.Error);

        if (args is ["--check-sign-in"])
        {
            // Lets macOS ask for its permission before an update replaces an app that keeps a PC on.
            // Says only whether a sign-in is there and may be read, never what it is.
            try
            {
                var there = await new KeychainTokenStore().LoadRefreshTokenAsync().ConfigureAwait(false) is not null;
                Console.WriteLine(there ? "ready" : "not signed in");
                return there ? 0 : 1;
            }
            catch (InvalidOperationException)
            {
                Console.WriteLine("not allowed");
                return 2;
            }
        }

        var sanitizedLogs = Task.Run(() =>
        {
            foreach (var name in new[] { "bridge.log", "bridge.log.1", "client.log", "client.log.1" })
            {
                try
                {
                    Redactor.SanitizeFile(AppPaths.Log(name));
                }
                catch
                {
                    // Old logs must never keep the host from starting.
                }
            }
        });

        var protocolInput = Console.OpenStandardInput();
        var protocolOutput = Console.OpenStandardOutput();
        using var cancellation = new CancellationTokenSource();
        var shutdown = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        void RequestShutdown(PosixSignalContext context)
        {
            context.Cancel = true;
            shutdown.TrySetResult();
        }

        PosixSignalRegistration? sigterm = null;
        PosixSignalRegistration? sigint = null;
        if (!OperatingSystem.IsWindows())
        {
            sigterm = PosixSignalRegistration.Create(PosixSignal.SIGTERM, RequestShutdown);
            sigint = PosixSignalRegistration.Create(PosixSignal.SIGINT, RequestShutdown);
        }

        var http = CreateHttpClient();
        var api = new AntcloudApiClient(http);
        var clientPath = QtClientLocator.Find(QtClientLocator.DefaultCandidates());
        IClientLauncher launcher = clientPath is null
            ? new MissingClientLauncher()
            : new QtClientLauncher(clientPath);
        var tailscale = new TailscaleLocator();
        var controller = new SessionController(
            api,
            new SocketIoSession(),
            launcher,
            new KeychainTokenStore(),
            new SystemClock(),
            addressResolver: new TailscaleVmAddressResolver(tailscale),
            heldSessions: new HeldSessionFileStore());

        var settings = new HostSettingsStore();
        var history = new HostSessionHistoryStore();
        await sanitizedLogs.ConfigureAwait(false);
        var logs = new HostLogBuffer(path: AppPaths.Log("bridge.log"));
        logs.Add("info", "Antcloud host started · client=" + (clientPath ?? "not found"));

        var link = new AntcloudLinkHost(log: message => logs.Add("info", "link: " + message));
        link.Start();
        var pasteboard = new MacPasteboard();
        var clipboard = new ClipboardSync(
            new AntcloudLinkLocator(tailscale),
            pasteboard,
            message => logs.Add("info", "clipboard: " + message),
            note: text => _ = controller.ShowStreamNoteAsync(text));
        void ApplyClipboardSetting(bool enabled)
        {
            if (enabled)
            {
                clipboard.Start();
            }
            else
            {
                clipboard.Stop();
            }
        }

        ApplyClipboardSetting(settings.Current.ClipboardSync);
        settings.Changed += (_, updated) => ApplyClipboardSetting(updated.ClipboardSync);
        var mic = new MicService(
            new AudioQueueMicSource(),
            log: message => logs.Add("info", "mic: " + message));
        var games = new GameService(
            new HttpGameLink(() => link.Status),
            new GameStore(),
            new SystemClock(),
            log: message => logs.Add("info", "games: " + message));

        NovaBridgeService? bridge = null;
        var engine = new EngineHost(
            protocolInput,
            protocolOutput,
            (method, payload, ct) => bridge is null
                ? Task.FromException<object?>(new NovaBridgeException("offline", "offline"))
                : bridge.InvokeAsync(method, payload, ct));
        var shell = new HostNativeShell(
            engine.CallHostAsync,
            logError: message => logs.Add("warn", "host: " + message),
            typeText: controller.TypeTextAsync);
        var files = new FileSendService(
            new HttpFileLink(() => link.Status),
            message => logs.Add("info", "files: " + message));
        var fetches = new FileFetchService(
            new HttpOutboxLink(() => link.Status),
            message => logs.Add("info", "fromPc: " + message));
        var gpu = new GpuShareService(
            new HttpGpuLink(() => link.Status, startedAt: () => link.HelperStartedAt),
            message => logs.Add("info", "gpu: " + message));
        gpu.SetEnabled(settings.Current.GpuShare);
        controller.Busy = () => files.Busy || fetches.Busy || gpu.Busy;
        var downloads = new DownloadGuardService(
            new HttpDownloadLink(() => link.Status),
            controller,
            shell,
            new SystemClock(),
            message => logs.Add("info", "downloads: " + message),
            controller.Snapshot.State);
        var inbox = new StreamInbox(
            () => controller.ClientProcessId,
            paths => files.Send(paths),
            at => downloads.NoteInput(at),
            message => logs.Add("info", "stream: " + message));

        var recording = new StreamRecordingService(
            () => controller.ClientProcessId,
            log: message => logs.Add("info", "recording: " + message),
            note: text => _ = controller.ShowStreamNoteAsync(text))
        {
            // Shorter than the whole shutdown may take.
            DisposeTimeout = TimeSpan.FromSeconds(5)
        };

        controller.BeforeClientStop = recording.FinishAsync;
        controller.KeepAliveRequested += (_, _) => shell.ShowLauncher();
        controller.LauncherRequested += (_, _) => shell.ShowLauncher();

        var scheduler = new HostStartScheduler(
            controller,
            new HostScheduleStore(),
            shell,
            new SystemClock(),
            engine,
            (level, message) => logs.Add(level, "schedule: " + message),
            async (account, ct) =>
            {
                games.Cancel();
                await controller.StartAsync(new StartSessionOptions
                {
                    Settings = settings.ToCore(),
                    ScheduledAccountHash = account,
                    KeepAlive = false
                }, ct).ConfigureAwait(false);
            },
            ct => controller.StopWithResultAsync(ct),
            keepOn: ct => controller.Snapshot.State == SessionState.Ready
                ? controller.EnableKeepAliveAsync(settings.ToCore(), ct)
                : Task.CompletedTask,
            serverTime: api.GetRealtimeAsync);
        scheduler.Busy = () => files.Busy || fetches.Busy || gpu.Busy;

        MacSecondDisplay? secondDisplay = clientPath is null
            ? null
            : new MacSecondDisplay(
                clientPath,
                sessionState: () => controller.Snapshot.State,
                linkConnected: () => link.Status.State == AntcloudLinkStatus.Connected,
                log: (level, message) => logs.Add(level, "second display: " + message));
        secondDisplay?.CleanupLeftovers();
        bridge = new NovaBridgeService(
            controller,
            settings,
            history,
            logs,
            new HostEnvironmentService(api, clientPath),
            shell,
            new SystemClock(),
            engine,
            recording: recording,
            secondDisplay: secondDisplay,
            link: link,
            mic: mic,
            games: games,
            clipboardAccess: () => pasteboard.ClipboardAccess,
            scheduler: scheduler,
            files: files,
            downloads: downloads,
            fetches: fetches,
            gpu: gpu);
        scheduler.Start();
        inbox.Start();

        var run = engine.RunAsync(cancellation.Token);
        try
        {
            await Task.WhenAny(run, engine.InputClosed, shutdown.Task).ConfigureAwait(false);
            cancellation.Cancel();

            var stopping = Task.Run(() => ShutdownInOrder(controller, bridge, recording, mic, games, clipboard, link, inbox, fetches, gpu, secondDisplay));
            var limit = Task.Delay(ShutdownLimit);
            if (await Task.WhenAny(stopping, limit).ConfigureAwait(false) != stopping)
            {
                // Last resort: never leave a streaming client behind.
                try
                {
                    controller.Shutdown();
                }
                catch
                {
                    // Best effort after the deadline.
                }

                logs.Add("warn", "shutdown timed out after 7 seconds");
                Console.Error.WriteLine("antcloud-engine: shutdown timed out");
            }
            else
            {
                await stopping.ConfigureAwait(false);
            }
        }
        finally
        {
            sigterm?.Dispose();
            sigint?.Dispose();
        }

        return 0;
    }

    internal static HttpClient CreateHttpClient()
        => new(new SocketsHttpHandler { AllowAutoRedirect = false })
        {
            Timeout = TimeSpan.FromSeconds(30)
        };

    /// <summary>The same order as the Windows host's OnClosed.</summary>
    private static void ShutdownInOrder(
        SessionController controller,
        NovaBridgeService? bridge,
        StreamRecordingService recording,
        MicService mic,
        GameService games,
        ClipboardSync clipboard,
        AntcloudLinkHost link,
        StreamInbox inbox,
        FileFetchService fetches,
        GpuShareService gpu,
        MacSecondDisplay? secondDisplay = null)
    {
        // First, so that a running video is completed while its stream still runs.
        try
        {
            recording.Dispose();
        }
        catch
        {
            // Best effort on shutdown.
        }

        try
        {
            mic.Dispose();
        }
        catch
        {
            // Best effort on shutdown.
        }

        try
        {
            games.Dispose();
        }
        catch
        {
            // Best effort on shutdown.
        }

        try
        {
            inbox.Dispose();
        }
        catch
        {
            // Best effort on shutdown.
        }

        try
        {
            fetches.Dispose();
        }
        catch
        {
            // Best effort on shutdown.
        }

        // Clean the second display up without holding the PC off for more than 3 s.
        try
        {
            secondDisplay?.Shutdown(TimeSpan.FromSeconds(3));
        }
        catch
        {
            // Best effort on shutdown.
        }

        try
        {
            gpu.Dispose();
        }
        catch
        {
            // Best effort on shutdown.
        }

        try
        {
            bridge?.Shutdown();
        }
        catch
        {
            // Best effort on shutdown.
        }

        try
        {
            controller.Shutdown();
        }
        catch
        {
            // Best effort on shutdown.
        }

        clipboard.Dispose();

        try
        {
            link.Dispose();
        }
        catch
        {
            // Best effort on shutdown.
        }
    }
}
