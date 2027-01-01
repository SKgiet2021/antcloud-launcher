using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.SecondDisplay;

namespace AntcloudClone.Infrastructure.Client;

public static class QtClientLocator
{
    public static string? Find(IEnumerable<string> candidates, Func<string, bool>? exists = null)
    {
        exists ??= File.Exists;
        foreach (var candidate in candidates)
        {
            if (!string.IsNullOrWhiteSpace(candidate) && exists(candidate))
            {
                return candidate;
            }
        }

        return null;
    }

    public static IEnumerable<string> DefaultCandidates()
    {
#if DEBUG
        // Development-only escape hatch. Release builds must ignore every
        // environment override so a user-writable path cannot replace the
        // bundled, signed client.
        var env = Environment.GetEnvironmentVariable("ANTCLOUD_CLIENT_PATH");
        var allowOverride = string.Equals(
            Environment.GetEnvironmentVariable("ANTCLOUD_ALLOW_CLIENT_OVERRIDE"), "1", StringComparison.Ordinal);
        if (!string.IsNullOrWhiteSpace(env) && allowOverride)
        {
            yield return env;
        }
#endif

        if (OperatingSystem.IsWindows())
        {
            // The packaged launcher ships the fork beside its own binaries.
            yield return Path.Combine(AppContext.BaseDirectory, "client", "Antcloud.exe");
        }
        else
        {
            // macOS ships the fork as an app bundle, either beside the
            // launcher's binaries or next to the engine's folder, which is
            // Contents/Helpers/engine in the finished app.
            yield return Path.Combine(
                AppContext.BaseDirectory, "client", "Antcloud.app", "Contents", "MacOS", "Antcloud");
            yield return Path.GetFullPath(Path.Combine(
                AppContext.BaseDirectory, "..", "Antcloud.app", "Contents", "MacOS", "Antcloud"));
        }
    }
}

/// <summary>
/// Liveness handshake used before adopting an already running client. The
/// fork hosts a local server named "antcloud-ipc-&lt;pid&gt;" (app/backend/ipcmanager.cpp)
/// that greets each connection with {"type":"hello","pid":...} and answers
/// {"cmd":"ping"} with {"type":"pong"}. A connection that is accepted but never
/// answered means the client's event loop is stuck -- exactly the zombie case
/// adoption must reject. A pipe hello carrying a different PID is rejected too.
/// </summary>
public static class QtClientHandshake
{
    /// <summary>Each client listens on its own pipe, so a command cannot reach another one.</summary>
    public static string PipeName(int processId)
    {
        var name = "antcloud-ipc-" + processId;
        // Qt's QLocalServer places its Unix socket at <TMPDIR>/<name>, while
        // .NET prepends CoreFxPipe_ unless the name is an absolute path. Use
        // the same absolute socket path from both sides on macOS/Linux.
        return OperatingSystem.IsWindows()
            ? name
            : Path.Combine(Path.GetTempPath(), name);
    }

    public static bool TryProbe(int expectedProcessId, TimeSpan timeout, string? pipeName = null)
    {
        pipeName ??= PipeName(expectedProcessId);
        if (expectedProcessId <= 0 || timeout <= TimeSpan.Zero || string.IsNullOrWhiteSpace(pipeName))
        {
            return false;
        }

        try
        {
            using var deadline = new CancellationTokenSource(timeout);
            using var pipe = new NamedPipeClientStream(
                ".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
            pipe.Connect((int)Math.Max(1, timeout.TotalMilliseconds));

            WriteLine(pipe, "{\"cmd\":\"ping\"}", deadline.Token);

            var sawPong = false;
            while (!deadline.IsCancellationRequested)
            {
                var line = ReadLine(pipe, deadline.Token);
                if (line is null)
                {
                    break;
                }

                if (line.Length == 0)
                {
                    continue;
                }

                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                var type = root.TryGetProperty("type", out var typeValue) ? typeValue.GetString() : null;

                if (string.Equals(type, "hello", StringComparison.Ordinal))
                {
                    if (root.TryGetProperty("pid", out var pidValue) &&
                        pidValue.TryGetInt32(out var pid) &&
                        pid != expectedProcessId)
                    {
                        // Another instance owns the pipe: adopting this process
                        // would leave us supervising a client we cannot talk to.
                        return false;
                    }

                    if (root.TryGetProperty("role", out var roleValue) &&
                        roleValue.GetString() is { } role &&
                        !string.Equals(role, "stream", StringComparison.Ordinal))
                    {
                        return false;
                    }
                }
                else if (string.Equals(type, "pong", StringComparison.Ordinal))
                {
                    sawPong = true;
                    break;
                }
            }

            return sawPong;
        }
        catch
        {
            // Missing pipe, timeout, malformed payload: never adopt on failure.
            return false;
        }
    }

    private static void WriteLine(Stream stream, string line, CancellationToken ct)
    {
        var bytes = Encoding.UTF8.GetBytes(line + "\n");
        stream.WriteAsync(bytes, 0, bytes.Length, ct).GetAwaiter().GetResult();
        stream.FlushAsync(ct).GetAwaiter().GetResult();
    }

    private static string? ReadLine(Stream stream, CancellationToken ct)
    {
        var buffer = new List<byte>(128);
        var single = new byte[1];
        while (buffer.Count < 8192)
        {
            var read = stream.ReadAsync(single, 0, 1, ct).GetAwaiter().GetResult();
            if (read == 0)
            {
                return buffer.Count == 0 ? null : Encoding.UTF8.GetString(buffer.ToArray()).TrimEnd('\r');
            }

            if (single[0] == (byte)'\n')
            {
                return Encoding.UTF8.GetString(buffer.ToArray()).TrimEnd('\r');
            }

            buffer.Add(single[0]);
        }

        return null;
    }
}

/// <summary>
/// Extended-style math for the invisible hold-client windows. Alpha 0 alone
/// makes a window invisible but still hit-testable, so a hidden fullscreen SDL
/// window keeps swallowing clicks and can take focus. WS_EX_TRANSPARENT makes it
/// click-through and WS_EX_NOACTIVATE keeps it from stealing focus while hidden.
/// Kept pure so the rules are testable without real windows.
/// </summary>
public static class WindowExStyle
{
    public const int Transparent = 0x00000020;
    public const int NoActivate = 0x08000000;

    /// <summary>Style to apply while the client is held invisibly.</summary>
    public static int Hidden(int style) => style | Transparent | NoActivate;

    /// <summary>Style to apply before the client is shown and activated.</summary>
    public static int Visible(int style) => style & ~(Transparent | NoActivate);
}

public sealed class QtClientLauncher : IClientLauncher
{
    private readonly string? _workingDirectory;

    public QtClientLauncher(string clientPath, string? workingDirectory = null)
    {
        if (string.IsNullOrWhiteSpace(clientPath))
        {
            throw new ArgumentException("Client path is required.", nameof(clientPath));
        }

        ClientPath = clientPath;
        _workingDirectory = workingDirectory ?? Path.GetDirectoryName(clientPath);
    }

    public string ClientPath { get; }

    public IClientProcess? TryAttachRunning()
    {
        // Adoption is a startup-time operation, but a hung client must not
        // stall it: keep a small total budget for the whole scan.
        var deadline = Stopwatch.StartNew();
        var currentSession = Process.GetCurrentProcess().SessionId;

        foreach (var process in Process.GetProcessesByName("Antcloud"))
        {
            try
            {
                if (process.Id == Environment.ProcessId || process.HasExited)
                {
                    continue;
                }

                // The second display runs the same client binary, but it is never the main stream.
                if (SecondDisplayProcesses.HasFlag(process.Id))
                {
                    continue;
                }

                var path = process.MainModule?.FileName;
                if (string.IsNullOrWhiteSpace(path) ||
                    !string.Equals(Path.GetFullPath(path), Path.GetFullPath(ClientPath), StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                // A client in another Windows session cannot show a window on
                // this desktop, so adopting it would only produce a dead UI.
                if (process.SessionId != currentSession)
                {
                    continue;
                }

                var remaining = AttachScanBudget - deadline.Elapsed;
                if (remaining <= TimeSpan.Zero)
                {
                    break;
                }

                var timeout = remaining < AttachProbeTimeout ? remaining : AttachProbeTimeout;
                if (!QtClientHandshake.TryProbe(process.Id, timeout))
                {
                    // Hung event loop, stalled pairing or a pipe owned by a
                    // different instance: leave it alone and keep looking.
                    continue;
                }

                ClientProcessJob.Assign(process);
                return new SystemClientProcess(process);
            }
            catch
            {
                // Protected process: skip.
            }
        }

        return null;
    }

    public void KillRunningClients()
    {
        var currentSession = Process.GetCurrentProcess().SessionId;
        foreach (var process in Process.GetProcessesByName("Antcloud"))
        {
            try
            {
                if (process.Id == Environment.ProcessId || process.HasExited)
                {
                    continue;
                }

                // Leftover clean-up must never end the second display (it has its own clean-up).
                if (SecondDisplayProcesses.HasFlag(process.Id))
                {
                    continue;
                }

                var path = process.MainModule?.FileName;
                if (string.IsNullOrWhiteSpace(path) ||
                    !string.Equals(Path.GetFullPath(path), Path.GetFullPath(ClientPath), StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                if (process.SessionId != currentSession)
                {
                    continue;
                }

                process.Kill(entireProcessTree: true);
                process.WaitForExit(2000);
            }
            catch
            {
                // Protected/exiting process: nothing else to do.
            }
        }
    }

    private static readonly TimeSpan AttachScanBudget = TimeSpan.FromSeconds(2);
    private static readonly TimeSpan AttachProbeTimeout = TimeSpan.FromMilliseconds(500);
    private const string StartHiddenVariable = "ANTCLOUD_START_HIDDEN";

    public Task<IClientProcess> LaunchAsync(string vmIp, string appName, StreamSettings settings, int pin, bool hidden, CancellationToken ct = default)
    {
        var arguments = LaunchArgumentBuilder.Build(vmIp, appName, settings, pin).ToList();
        // Keep the PIN out of the process command line (WMI-visible). The
        // client reads the environment fallback in its CLI parser.
        var pinIndex = arguments.IndexOf("--pin");
        if (pinIndex >= 0 && pinIndex + 1 < arguments.Count)
        {
            arguments.RemoveRange(pinIndex, 2);
        }

        var startInfo = new ProcessStartInfo
        {
            FileName = ClientPath,
            WorkingDirectory = _workingDirectory ?? string.Empty,
            UseShellExecute = false,
            CreateNoWindow = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };

        startInfo.Environment["ANTCLOUD_STREAM_PIN"] = pin.ToString(System.Globalization.CultureInfo.InvariantCulture);
        // The client watches this PID and exits when the launcher dies, which
        // replaces the Windows job object on macOS/Linux.
        startInfo.Environment["ANTCLOUD_PARENT_PID"] = Environment.ProcessId.ToString(System.Globalization.CultureInfo.InvariantCulture);
        if (hidden)
        {
            startInfo.Environment[StartHiddenVariable] = "1";
        }
        else
        {
            startInfo.Environment.Remove(StartHiddenVariable);
        }

        foreach (var argument in arguments)
        {
            startInfo.ArgumentList.Add(argument);
        }

        var process = Process.Start(startInfo) ?? throw new InvalidOperationException("Failed to start the streaming client.");
        ClientProcessJob.Assign(process);
        var wrapper = new SystemClientProcess(process, visible: !hidden);
        wrapper.StartReaders();
        return Task.FromResult<IClientProcess>(wrapper);
    }
}

public sealed class SystemClientProcess : IClientProcess
{
    private static readonly object ClientLogGate = new();
    private static readonly string ClientLogPath = AppPaths.Log("client.log");
    private static readonly TimeSpan VisibleRetryBudget = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan VisibleRetryInterval = TimeSpan.FromMilliseconds(100);
    private static readonly TimeSpan KeepAliveRetryBudget = TimeSpan.FromSeconds(30);

    private readonly Process _process;
    private readonly SemaphoreSlim _visibleSendGate = new(1, 1);
    private readonly SemaphoreSlim _keepAliveSendGate = new(1, 1);
    private volatile bool _visible;
    private int _visibleGeneration;
    private int _keepAliveGeneration;

    public SystemClientProcess(Process process, bool visible = true)
    {
        _process = process;
        _visible = visible;
    }

    public int Id => _process.Id;
    public bool HasExited => _process.HasExited;

    public bool IsVisible => OperatingSystem.IsWindows()
        ? IsStreamWindowVisible(_process.Id)
        : !HasExited && _visible;
    public event EventHandler<string>? OutputLine;

    public void StartReaders()
    {
        _process.OutputDataReceived += (_, e) =>
        {
            if (e.Data is not null)
            {
                AppendClientLog("out", e.Data);
                OutputLine?.Invoke(this, e.Data);
            }
        };
        _process.ErrorDataReceived += (_, e) =>
        {
            if (e.Data is not null)
            {
                AppendClientLog("err", e.Data);
                OutputLine?.Invoke(this, e.Data);
            }
        };
        _process.BeginOutputReadLine();
        _process.BeginErrorReadLine();
    }

    private static void AppendClientLog(string stream, string line)
    {
        try
        {
            lock (ClientLogGate)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(ClientLogPath)!);
                var info = new FileInfo(ClientLogPath);
                if (info.Exists && info.Length > 8 * 1024 * 1024)
                {
                    var oldPath = ClientLogPath + ".1";
                    File.Copy(ClientLogPath, oldPath, overwrite: true);
                    File.WriteAllText(ClientLogPath, string.Empty);
                }

                File.AppendAllText(ClientLogPath,
                    $"{DateTimeOffset.UtcNow:O} [{stream}] {Redactor.Redact(line)}{Environment.NewLine}");
            }
        }
        catch
        {
            // Client diagnostics must never break the stream.
        }
    }

    public async Task WaitForExitAsync(CancellationToken ct = default)
    {
        await _process.WaitForExitAsync(ct);
    }

    public void SetVisible(bool visible)
    {
        if (!OperatingSystem.IsWindows())
        {
            SetVisibleViaIpc(visible);
            return;
        }

        // MainWindowHandle can point at the hidden QML shell ("Antcloud")
        // instead of the SDL stream window. Target the SDL/stream window
        // explicitly so resuming never leaves a blank white window on top.
        var process = _process;
        _ = Task.Run(() =>
        {
            for (var attempt = 0; attempt < 50; attempt++)
            {
                try
                {
                    if (process.HasExited)
                    {
                        return;
                    }

                    var windows = EnumerateProcessWindows(process.Id);
                    var stream = windows.FirstOrDefault(IsStreamWindow);
                    if (!visible)
                    {
                        // Hide every top-level window, not just the SDL stream
                        // window. A hold client's QML shell exists before its
                        // SDL window; hiding only the stream leaves that shell
                        // visible for a few seconds after Ctrl+F9.
                        foreach (var window in windows)
                        {
                            // Never SW_HIDE the QML shell: Qt treats the last
                            // window close as a quit and the hold client exits.
                            // Alpha 0 plus click-through keeps it alive but
                            // invisible until it is resumed.
                            ApplyInteractionStyle(window.Handle, false);
                            SetWindowOpacity(window.Handle, 0);
                        }

                        if (stream.Handle != IntPtr.Zero)
                        {
                            return;
                        }
                    }
                    else if (stream.Handle != IntPtr.Zero)
                    {
                        // Alpha 0 alone leaves the window hit-testable, so the
                        // invisible fullscreen SDL window still eats clicks and
                        // can take focus. Add WS_EX_TRANSPARENT/NOACTIVATE while
                        // hidden and clear them before showing it again
                        // (WS_EX_NOACTIVATE would block SetForegroundWindow).
                        ApplyInteractionStyle(stream.Handle, true);

                        // Minimize is undone by SDL's fullscreen window; use a
                        // layered transparent window instead. The client keeps
                        // streaming, but nothing is drawn on screen.
                        SetWindowOpacity(stream.Handle, 255);
                        // Keep the QML shell mapped but transparent: Qt quits
                        // the whole client when its last window is hidden,
                        // which kills a hidden hold session.
                        foreach (var shell in windows.Where(IsShellWindow))
                        {
                            ApplyInteractionStyle(shell.Handle, true);
                            SetWindowOpacity(shell.Handle, 0);
                        }

                        ShowWindow(stream.Handle, 9);
                        SetForegroundWindow(stream.Handle);
                        return;
                    }
                }
                catch
                {
                    return;
                }

                Thread.Sleep(100);
            }
        });
    }

    private void SetVisibleViaIpc(bool visible)
    {
        _visible = visible;
        var generation = Interlocked.Increment(ref _visibleGeneration);
        _ = Task.Run(() => SendVisibleUntilDeliveredAsync(visible, generation));
    }

    private async Task SendVisibleUntilDeliveredAsync(bool visible, int generation)
    {
        // The client's event loop may still be starting when the launcher first
        // asks to hide or show it, so retry every 100 ms for up to 5 s. A newer
        // SetVisible bumps the generation, so the last call always wins.
        var stopwatch = Stopwatch.StartNew();
        while (stopwatch.Elapsed < VisibleRetryBudget)
        {
            if (Volatile.Read(ref _visibleGeneration) != generation || _process.HasExited)
            {
                return;
            }

            if (await TrySendVisibleAsync(visible, generation))
            {
                return;
            }

            try
            {
                await Task.Delay(VisibleRetryInterval);
            }
            catch
            {
                return;
            }
        }
    }

    private async Task<bool> TrySendVisibleAsync(bool visible, int generation)
    {
        await _visibleSendGate.WaitAsync();
        try
        {
            // A newer SetVisible may have arrived while waiting for the gate;
            // skip this write so the latest state is the last one sent.
            if (Volatile.Read(ref _visibleGeneration) != generation || _process.HasExited)
            {
                return false;
            }

            try
            {
                return await DeliverAsync(JsonSerializer.Serialize(new { cmd = "visible", visible }), CancellationToken.None);
            }
            catch
            {
                // Client still starting or already gone: retry.
                return false;
            }
        }
        finally
        {
            _visibleSendGate.Release();
        }
    }

    private static bool IsStreamWindowVisible(int processId)
    {
        var windows = EnumerateProcessWindows(processId);
        var stream = windows.FirstOrDefault(IsStreamWindow);
        if (stream.Handle == IntPtr.Zero)
        {
            return false;
        }

        if (!IsWindowVisible(stream.Handle))
        {
            return false;
        }

        var style = GetWindowLong(stream.Handle, -20);
        if ((style & 0x00080000) != 0 &&
            GetLayeredWindowAttributes(stream.Handle, out _, out var alpha, out _))
        {
            return alpha > 0;
        }

        return true;
    }

    private static void SetWindowOpacity(IntPtr handle, byte alpha)
    {
        var style = GetWindowLong(handle, -20);
        SetWindowLong(handle, -20, style | 0x00080000);
        SetLayeredWindowAttributes(handle, 0, alpha, 2);
    }

    /// <summary>
    /// Apply or clear the click-through / no-activate bits. GWL_EXSTYLE is a
    /// 32-bit value, so SetWindowLong is correct here even on x64.
    /// </summary>
    private static void ApplyInteractionStyle(IntPtr handle, bool interactive)
    {
        if (handle == IntPtr.Zero)
        {
            return;
        }

        var style = GetWindowLong(handle, -20);
        var updated = interactive ? WindowExStyle.Visible(style) : WindowExStyle.Hidden(style);
        if (updated != style)
        {
            SetWindowLong(handle, -20, updated);
        }
    }

    /// <summary>The QML shell window; the SDL stream window has its own title.</summary>
    private static bool IsShellWindow(WindowInfo window)
        => string.Equals(window.Title, "Antcloud", StringComparison.OrdinalIgnoreCase);

    private static bool IsStreamWindow(WindowInfo window)
    {
        if (string.Equals(window.ClassName, "SDL_app", StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        return window.Title.EndsWith(" - Antcloud", StringComparison.OrdinalIgnoreCase) &&
               !string.Equals(window.Title, "Antcloud", StringComparison.OrdinalIgnoreCase);
    }

    private static List<WindowInfo> EnumerateProcessWindows(int processId)
    {
        var windows = new List<WindowInfo>();
        EnumWindows((handle, _) =>
        {
            GetWindowThreadProcessId(handle, out var pid);
            if (pid != processId)
            {
                return true;
            }

            var title = new StringBuilder(512);
            GetWindowText(handle, title, title.Capacity);
            var className = new StringBuilder(256);
            GetClassName(handle, className, className.Capacity);
            windows.Add(new WindowInfo(handle, title.ToString(), className.ToString()));
            return true;
        }, IntPtr.Zero);
        return windows;
    }

    private readonly record struct WindowInfo(IntPtr Handle, string Title, string ClassName);

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out int processId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int count);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, StringBuilder className, int count);

    [DllImport("user32.dll")]
    private static extern int GetWindowLong(IntPtr hWnd, int index);

    [DllImport("user32.dll")]
    private static extern int SetWindowLong(IntPtr hWnd, int index, int newStyle);

    [DllImport("user32.dll")]
    private static extern bool SetLayeredWindowAttributes(IntPtr hWnd, uint colorKey, byte alpha, uint flags);

    [DllImport("user32.dll")]
    private static extern bool GetLayeredWindowAttributes(IntPtr hWnd, out uint colorKey, out byte alpha, out uint flags);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    public async Task RequestQuitAsync(CancellationToken ct = default)
    {
        if (_process.HasExited)
        {
            return;
        }

        // The fork listens on this pipe and turns {"cmd":"quit"} into the same
        // clean SDL_QUIT path as Ctrl+F9. This lets the host release the RTSP
        // session before we launch another client.
        var delivered = false;
        try
        {
            delivered = await DeliverAsync("{\"cmd\":\"quit\"}", ct);
        }
        catch
        {
            // Fall through to the platform-specific termination below.
        }

        if (OperatingSystem.IsWindows())
        {
            // Windows path unchanged: close the main window if the pipe did
            // not already stop the client.
            if (!_process.HasExited)
            {
                try
                {
                    _process.CloseMainWindow();
                }
                catch
                {
                    // The process may already be gone.
                }
            }

            return;
        }

        if (delivered || _process.HasExited)
        {
            return;
        }

        // No QLocalServer socket to talk to: ask the process to terminate
        // cleanly with SIGTERM so it can release its sockets. Never SIGKILL.
        try
        {
            _ = kill(_process.Id, SigTerm);
        }
        catch
        {
            // The process may already be gone.
        }
    }

    private const int SigTerm = 15;

    [DllImport("libc", SetLastError = true)]
    private static extern int kill(int pid, int sig);

    // The fork's Ctrl+F9 handler hides this same client instead of ending
    // the stream when keep-alive is on; the launcher then parks it hidden.
    // Keep-alive still works through End session if the pipe is gone.
    public Task SetKeepAliveAsync(bool enabled)
    {
        var generation = Interlocked.Increment(ref _keepAliveGeneration);
        return Task.Run(() => SendKeepAliveUntilDeliveredAsync(enabled, generation));
    }

    /// <summary>
    /// A window that is still starting does not listen yet, and it takes keep-alive
    /// for off until it is told: Ctrl+F9 would then close the stream without a
    /// question. So this is sent until it arrives; the last call wins.
    /// </summary>
    private async Task SendKeepAliveUntilDeliveredAsync(bool enabled, int generation)
    {
        var command = JsonSerializer.Serialize(new { cmd = "keepalive", enabled });
        var stopwatch = Stopwatch.StartNew();
        while (stopwatch.Elapsed < KeepAliveRetryBudget)
        {
            await _keepAliveSendGate.WaitAsync();
            try
            {
                if (Volatile.Read(ref _keepAliveGeneration) != generation || _process.HasExited)
                {
                    return;
                }

                if (await DeliverAsync(command, CancellationToken.None))
                {
                    return;
                }
            }
            catch
            {
                // Client still starting or already gone: retry.
            }
            finally
            {
                _keepAliveSendGate.Release();
            }

            await Task.Delay(VisibleRetryInterval);
        }
    }

    public Task ShowNoteAsync(string text) => SendCommandAsync(new { cmd = "note", text });

    public Task<bool> TypeTextAsync(string text) => SendCommandAsync(new { cmd = "type", text }, refusedFails: true);

    public Task<bool> SetMouseFreeAsync(bool free) => SendCommandAsync(new { cmd = "mouse", free });
    public Task<bool> SetMiniStreamAsync(bool on) => SendCommandAsync(new { cmd = "mini", on });
    public Task<bool> SaveReplayAsync() => SendCommandAsync(new { cmd = "replay.save" });

    /// <summary>Best effort: a client that is starting or closing has no pipe.</summary>
    private async Task<bool> SendCommandAsync(object command, bool refusedFails = false)
    {
        try
        {
            if (_process.HasExited)
            {
                return false;
            }

            return await DeliverAsync(System.Text.Json.JsonSerializer.Serialize(command), CancellationToken.None, refusedFails);
        }
        catch
        {
            return false;
        }
    }

    /// <summary>
    /// Sends one command and stays on the line until the window has read it. The
    /// window reads in order, so its answer to the ping covers the command too.
    /// Hanging up right after sending can lose the command.
    /// </summary>
    private async Task<bool> DeliverAsync(string command, CancellationToken ct, bool refusedFails = false)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(DeliveryLimit);
        using var pipe = new NamedPipeClientStream(
            ".", QtClientHandshake.PipeName(_process.Id), PipeDirection.InOut, PipeOptions.Asynchronous);
        await pipe.ConnectAsync(500, limit.Token);
        await pipe.WriteAsync(Encoding.UTF8.GetBytes(command + "\n{\"cmd\":\"ping\"}\n"), limit.Token);
        await pipe.FlushAsync(limit.Token);

        using var reader = new StreamReader(pipe, Encoding.UTF8, false, 1024, leaveOpen: true);
        var refused = false;
        while (await reader.ReadLineAsync(limit.Token) is { } line)
        {
            if (refusedFails && IsTypeRefusal(line))
            {
                refused = true;
            }

            if (line.Contains("\"pong\"", StringComparison.Ordinal))
            {
                return !refused;
            }
        }

        if (refused)
        {
            return false;
        }

        // The window closed the line. That is the answer to a quit.
        return _process.HasExited;
    }

    private static bool IsTypeRefusal(string line)
    {
        if (!line.Contains("\"refused\"", StringComparison.Ordinal))
        {
            return false;
        }

        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            return root.ValueKind == JsonValueKind.Object &&
                   root.TryGetProperty("type", out var type) &&
                   type.ValueKind == JsonValueKind.String &&
                   string.Equals(type.GetString(), "refused", StringComparison.Ordinal) &&
                   root.TryGetProperty("cmd", out var cmd) &&
                   cmd.ValueKind == JsonValueKind.String &&
                   string.Equals(cmd.GetString(), "type", StringComparison.Ordinal);
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static readonly TimeSpan DeliveryLimit = TimeSpan.FromSeconds(3);

    public void Kill()
    {
        if (!_process.HasExited)
        {
            _process.Kill(entireProcessTree: true);
        }
    }
}

/// <summary>
/// Owns streaming clients for the lifetime of the launcher. Windows closes the
/// job handle when Antcloud exits (even on a forced kill), and KILL_ON_JOB_CLOSE
/// terminates every client in the job. This prevents a hidden hold client from
/// surviving a launcher restart and attaching as a second stream.
/// </summary>
internal static class ClientProcessJob
{
    private const int JobObjectExtendedLimitInformation = 9;
    private const uint KillOnJobClose = 0x00002000;

    private static readonly Lazy<IntPtr> Job = new(Create, LazyThreadSafetyMode.ExecutionAndPublication);

    public static void Assign(Process process)
    {
        if (!OperatingSystem.IsWindows())
        {
            // Job objects are Windows-only; ANTCLOUD_PARENT_PID covers this.
            return;
        }

        try
        {
            var job = Job.Value;
            if (job != IntPtr.Zero)
            {
                AssignProcessToJobObject(job, process.Handle);
            }
        }
        catch
        {
            // A client outside the job is still usable; the startup reaper is
            // the fallback if the job cannot be created in this environment.
        }
    }

    private static IntPtr Create()
    {
        var job = CreateJobObject(IntPtr.Zero, null);
        if (job == IntPtr.Zero)
        {
            return IntPtr.Zero;
        }

        var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        {
            BasicLimitInformation = new JOBOBJECT_BASIC_LIMIT_INFORMATION
            {
                LimitFlags = KillOnJobClose
            }
        };

        var length = Marshal.SizeOf<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>();
        var buffer = Marshal.AllocHGlobal(length);
        try
        {
            Marshal.StructureToPtr(info, buffer, false);
            SetInformationJobObject(job, JobObjectExtendedLimitInformation, buffer, (uint)length);
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }

        return job;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IO_COUNTERS
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string? lpName);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(IntPtr hJob, int jobObjectInfoClass, IntPtr lpJobObjectInfo, uint cbJobObjectInfoLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);
}
