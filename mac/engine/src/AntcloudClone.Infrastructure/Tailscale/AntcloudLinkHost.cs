using System.ComponentModel;
using System.Diagnostics;
using System.Text.Json;

namespace AntcloudClone.Infrastructure.Tailscale;

/// <summary>What the link helper last reported in its status file.</summary>
public sealed record AntcloudLinkStatus(string State, string? SignInUrl, string? Account = null, string? Detail = null)
{
    public const string Connected = "connected";
    public const string Starting = "starting";
    public const string Error = "error";
    public const string Off = "off";

    public static string DefaultPath { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "AntcloudLink", "client", "status.json");

    /// <summary>"off" when there is no readable status, which is also how a missing helper looks.</summary>
    public static AntcloudLinkStatus Read(string path)
    {
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllText(path));
            var root = document.RootElement;
            return new AntcloudLinkStatus(
                root.GetProperty("state").GetString() ?? Off,
                root.TryGetProperty("signInUrl", out var url) ? url.GetString() : null,
                root.TryGetProperty("account", out var account) ? account.GetString() : null,
                root.TryGetProperty("detail", out var detail) ? detail.GetString() : null);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException
                                       or InvalidOperationException or KeyNotFoundException)
        {
            return new AntcloudLinkStatus(Off, null);
        }
    }
}

/// <summary>
/// Runs the bundled link helper (tools/antcloud-link) hidden, for as long as the app is
/// open. The clipboard and the list of games use it. It closes itself when its input closes, which Windows
/// does for us even if this app crashes, so it never stays behind.
/// </summary>
public sealed class AntcloudLinkHost : IDisposable
{
    private readonly string _executable;
    private readonly string _arguments;
    private readonly string _statusPath;
    private readonly TimeSpan _restartDelay;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private CancellationTokenSource? _run;
    private Task _running = Task.CompletedTask;
    private Task _tail = Task.CompletedTask;
    private DateTime _helperStartedAt;
    private bool _stopped;
    private bool _disposed;

    public AntcloudLinkHost(
        string? executable = null,
        string arguments = "client app",
        string? statusPath = null,
        TimeSpan? restartDelay = null,
        Action<string>? log = null)
    {
        _executable = executable ?? Path.Combine(AppContext.BaseDirectory, "link", "antcloud-link");
        _arguments = arguments;
        _statusPath = statusPath ?? AntcloudLinkStatus.DefaultPath;
        _restartDelay = restartDelay ?? TimeSpan.FromSeconds(30);
        _log = log;
    }

    public bool IsAvailable => File.Exists(_executable);

    /// <summary>Process id while the helper runs.</summary>
    public int? Pid { get; private set; }

    /// <summary>The file outlives the helper, so it only counts while the helper runs.</summary>
    public AntcloudLinkStatus Status
    {
        get
        {
            lock (_gate)
            {
                if (_run is null || Pid is null)
                {
                    return new AntcloudLinkStatus(AntcloudLinkStatus.Off, null);
                }

                return IsStatusFromThisHelper()
                    ? AntcloudLinkStatus.Read(_statusPath)
                    : new AntcloudLinkStatus(AntcloudLinkStatus.Starting, null);
            }
        }
    }

    private bool IsStatusFromThisHelper()
    {
        try
        {
            var info = new FileInfo(_statusPath);
            return info.Exists && info.LastWriteTimeUtc > _helperStartedAt;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    public void Start()
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _stopped = false;
            StartLocked();
        }
    }

    private void StartLocked()
    {
        if (_run is not null || _stopped || _disposed || !IsAvailable)
        {
            return;
        }

        var previous = _tail;
        var cts = new CancellationTokenSource();
        var ct = cts.Token;
        _run = cts;
        var task = Task.Run(async () =>
        {
            try
            {
                await previous.ConfigureAwait(false);
            }
            catch
            {
                // An earlier run or its cleanup does not block this one.
            }

            if (!ct.IsCancellationRequested)
            {
                await RunAsync(ct).ConfigureAwait(false);
            }
        }, CancellationToken.None);
        _running = task;
        _tail = task;
    }

    public void Stop()
    {
        lock (_gate)
        {
            _stopped = true;
            _run?.Cancel();
            _run = null;
        }
    }

    /// <summary>Drops the account of this side. The helper then starts again and asks for one.</summary>
    public async Task SignOutAsync()
    {
        Task cleanup;
        lock (_gate)
        {
            if (_run is null)
            {
                return; // not running, or on its way out already
            }

            _run.Cancel();
            _run = null;
            var closing = _running;
            var account = Path.Combine(Path.GetDirectoryName(_statusPath)!, "node");
            cleanup = Task.Run(async () =>
            {
                await closing.ConfigureAwait(false); // until then the helper still writes to its folder
                await DeleteFolderAsync(account).ConfigureAwait(false);
            });
            _tail = cleanup;
        }

        try
        {
            await cleanup.ConfigureAwait(false);
        }
        finally
        {
            lock (_gate)
            {
                if (_run is null && !_stopped && !_disposed)
                {
                    StartLocked();
                }
            }
        }
    }

    private async Task DeleteFolderAsync(string account)
    {
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                if (Directory.Exists(account))
                {
                    Directory.Delete(account, recursive: true);
                }

                return;
            }
            catch (Exception ex) when ((ex is IOException or UnauthorizedAccessException) && attempt < 10)
            {
                _log?.Invoke("link folder: " + ex.Message);
                await Task.Delay(100).ConfigureAwait(false);
            }
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _disposed = true;
            _stopped = true;
            _run?.Cancel();
            _run = null;
        }
    }

    private async Task RunAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var startedAt = DateTime.UtcNow;
                using var process = Process.Start(new ProcessStartInfo(_executable, _arguments)
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardInput = true
                });
                if (process is not null)
                {
                    lock (_gate)
                    {
                        _helperStartedAt = startedAt;
                        Pid = process.Id;
                    }

                    try
                    {
                        await process.WaitForExitAsync(ct);
                        _log?.Invoke("helper closed (" + process.ExitCode + "); trying again");
                    }
                    catch (OperationCanceledException)
                    {
                        CloseAndWaitForExit(process);
                        return;
                    }
                    finally
                    {
                        lock (_gate)
                        {
                            Pid = null;
                        }
                    }
                }
            }
            catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or IOException)
            {
                _log?.Invoke("helper: " + ex.Message);
            }

            try
            {
                await Task.Delay(_restartDelay, ct);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    private static void CloseAndWaitForExit(Process process)
    {
        try
        {
            process.StandardInput.Close();
        }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or ObjectDisposedException)
        {
            // The helper may already be gone.
        }

        if (!process.WaitForExit(8000))
        {
            try
            {
                process.Kill(entireProcessTree: true);
            }
            catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or NotSupportedException)
            {
                // It exits on its own in the meantime.
            }

            process.WaitForExit(5000);
        }
    }
}
