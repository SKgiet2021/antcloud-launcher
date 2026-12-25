using System.ComponentModel;
using System.Diagnostics;
using System.Text.Json;

namespace AntcloudClone.Infrastructure.Tailscale;

/// <summary>What the link helper last reported in its status file.</summary>
public sealed record AntcloudLinkStatus(string State, string? SignInUrl)
{
    public const string Connected = "connected";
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
                root.TryGetProperty("signInUrl", out var url) ? url.GetString() : null);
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

    /// <summary>The file outlives the helper, so it only counts while we keep the helper running.</summary>
    public AntcloudLinkStatus Status
    {
        get
        {
            lock (_gate)
            {
                return _run is null
                    ? new AntcloudLinkStatus(AntcloudLinkStatus.Off, null)
                    : AntcloudLinkStatus.Read(_statusPath);
            }
        }
    }

    public void Start()
    {
        lock (_gate)
        {
            if (_run is not null || !IsAvailable)
            {
                return;
            }

            _run = new CancellationTokenSource();
            var ct = _run.Token;
            _ = Task.Run(() => RunAsync(ct), CancellationToken.None);
        }
    }

    public void Stop()
    {
        lock (_gate)
        {
            _run?.Cancel();
            _run = null;
        }
    }

    public void Dispose() => Stop();

    private async Task RunAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                using var process = Process.Start(new ProcessStartInfo(_executable, _arguments)
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardInput = true
                });
                if (process is not null)
                {
                    Pid = process.Id;
                    try
                    {
                        await process.WaitForExitAsync(ct);
                        _log?.Invoke("helper closed (" + process.ExitCode + "); trying again");
                    }
                    catch (OperationCanceledException)
                    {
                        process.StandardInput.Close();
                        if (!process.WaitForExit(8000))
                        {
                            process.Kill();
                        }

                        return;
                    }
                    finally
                    {
                        Pid = null;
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
}
