using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;

namespace AntcloudClone.Infrastructure.SecondDisplay;

/// <summary>A running second-display stream, owned by us: pid and start time.</summary>
public interface ISecondDisplayStreamProcess
{
    int Pid { get; }
    DateTimeOffset StartTime { get; }
    bool HasExited { get; }
    bool AnotherAppRunning { get; }
    Task WaitForExitAsync(CancellationToken ct = default);
    /// <summary>Ask the client to end normally (SIGTERM), never a kill.</summary>
    void Terminate();
    /// <summary>End only this process, after checking it is still the same one.</summary>
    void Kill();
}

public sealed record SecondDisplayRunResult(int ExitCode, string Output, bool Canceled = false);

public interface ISecondDisplayProcessRunner
{
    /// <summary>Runs list, pair or quit to completion and returns its output.</summary>
    Task<SecondDisplayRunResult> RunAsync(IReadOnlyList<string> arguments, CancellationToken ct = default);
    /// <summary>Starts the stream directly as our child process.</summary>
    Task<ISecondDisplayStreamProcess> StartStreamAsync(IReadOnlyList<string> arguments, CancellationToken ct = default);
    /// <summary>Processes of our bundled client started with <c>--second-display</c>.</summary>
    IReadOnlyList<SecondDisplayProcessInfo> FindLeftovers();
    void Kill(SecondDisplayProcessInfo process);
}

public sealed class SystemSecondDisplayRunner : ISecondDisplayProcessRunner
{
    private readonly string _clientPath;

    public SystemSecondDisplayRunner(string clientPath)
    {
        if (string.IsNullOrWhiteSpace(clientPath))
        {
            throw new ArgumentException("Client path is required.", nameof(clientPath));
        }

        _clientPath = Path.GetFullPath(clientPath);
    }

    public string ClientPath => _clientPath;

    public async Task<SecondDisplayRunResult> RunAsync(IReadOnlyList<string> arguments, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(arguments);
        if (ct.IsCancellationRequested)
        {
            return new SecondDisplayRunResult(-1, string.Empty, Canceled: true);
        }

        Process? process = null;
        try
        {
            process = Process.Start(CreateStartInfo(arguments))
                ?? throw new InvalidOperationException("Could not start the second display.");
            var outputTask = process.StandardOutput.ReadToEndAsync();
            var errorTask = process.StandardError.ReadToEndAsync();
            try
            {
                await process.WaitForExitAsync(ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                KillIfRunning(process);
                try { await process.WaitForExitAsync().ConfigureAwait(false); } catch { }
                try { await outputTask.ConfigureAwait(false); } catch { }
                try { await errorTask.ConfigureAwait(false); } catch { }
                return new SecondDisplayRunResult(-1, string.Empty, Canceled: true);
            }

            var output = await outputTask.ConfigureAwait(false);
            try { await errorTask.ConfigureAwait(false); } catch { }
            return new SecondDisplayRunResult(process.ExitCode, output);
        }
        finally
        {
            process?.Dispose();
        }
    }

    public Task<ISecondDisplayStreamProcess> StartStreamAsync(
        IReadOnlyList<string> arguments, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(arguments);
        ct.ThrowIfCancellationRequested();
        var process = Process.Start(CreateStartInfo(arguments))
            ?? throw new InvalidOperationException("Could not start the second display.");
        try
        {
            // Drain output so the client never blocks on a full pipe.
            process.OutputDataReceived += static (_, _) => { };
            var stream = new SystemSecondDisplayStreamProcess(process);
            process.ErrorDataReceived += (_, e) => stream.ReadError(e.Data);
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            return Task.FromResult<ISecondDisplayStreamProcess>(stream);
        }
        catch
        {
            KillIfRunning(process);
            process.Dispose();
            throw;
        }
    }

    public IReadOnlyList<SecondDisplayProcessInfo> FindLeftovers()
    {
        var result = new List<SecondDisplayProcessInfo>();
        if (!OperatingSystem.IsMacOS() && !OperatingSystem.IsLinux())
        {
            return result;
        }

        foreach (var line in ReadPsAll())
        {
            if (!SecondDisplayProcesses.TryParsePsLine(line, out var pid, out var commandLine) ||
                pid == Environment.ProcessId ||
                !SecondDisplayProcesses.MatchesOwnedClient(_clientPath, commandLine))
            {
                continue;
            }

            try
            {
                using var process = Process.GetProcessById(pid);
                result.Add(new SecondDisplayProcessInfo(pid, new DateTimeOffset(process.StartTime), commandLine));
            }
            catch
            {
                // It ended between the list and now.
            }
        }

        return result;
    }

    public void Kill(SecondDisplayProcessInfo process)
    {
        ArgumentNullException.ThrowIfNull(process);
        try
        {
            using var current = Process.GetProcessById(process.Pid);
            if (Math.Abs((new DateTimeOffset(current.StartTime) - process.StartTime).TotalSeconds) > 1)
            {
                return;
            }

            if (!current.HasExited)
            {
                current.Kill(entireProcessTree: false);
            }
        }
        catch
        {
            // Gone already, or not ours to touch.
        }
    }

    private ProcessStartInfo CreateStartInfo(IReadOnlyList<string> arguments)
    {
        var start = new ProcessStartInfo
        {
            FileName = _clientPath,
            WorkingDirectory = Path.GetDirectoryName(_clientPath) ?? string.Empty,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };
        foreach (var argument in arguments)
        {
            start.ArgumentList.Add(argument);
        }

        start.Environment.Remove("ANTCLOUD_START_HIDDEN");
        start.Environment.Remove("ANTCLOUD_STREAM_PIN");
        start.Environment["ANTCLOUD_PARENT_PID"] =
            Environment.ProcessId.ToString(CultureInfo.InvariantCulture);
        return start;
    }

    private static void KillIfRunning(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: false);
            }
        }
        catch
        {
            // Already gone.
        }
    }

    private static List<string> ReadPsAll()
    {
        try
        {
            var start = new ProcessStartInfo
            {
                FileName = OperatingSystem.IsMacOS() ? "/bin/ps" : "ps",
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            start.ArgumentList.Add("-axo");
            start.ArgumentList.Add("pid=,args=");
            using var process = Process.Start(start);
            if (process is null)
            {
                return new List<string>();
            }

            var output = process.StandardOutput.ReadToEnd();
            process.WaitForExit(2000);
            return output.Split('\n').ToList();
        }
        catch
        {
            return new List<string>();
        }
    }
}

public sealed class SystemSecondDisplayStreamProcess : ISecondDisplayStreamProcess
{
    private const int SigTerm = 15;
    private readonly Process _process;
    private volatile bool _anotherAppRunning;

    public bool AnotherAppRunning => _anotherAppRunning;

    internal void ReadError(string? line)
    {
        // SecondDisplayCli refuses to replace another app. Quit would close that app.
        if (line?.Contains("Qt Warning: Another app is running on the PC:", StringComparison.Ordinal) == true)
        {
            _anotherAppRunning = true;
        }
    }

    public SystemSecondDisplayStreamProcess(Process process)
    {
        _process = process ?? throw new ArgumentNullException(nameof(process));
        Pid = process.Id;
        try
        {
            StartTime = new DateTimeOffset(process.StartTime);
        }
        catch
        {
            StartTime = DateTimeOffset.MinValue;
        }
    }

    public int Pid { get; }
    public DateTimeOffset StartTime { get; }

    public bool HasExited
    {
        get
        {
            try { return _process.HasExited; } catch { return true; }
        }
    }

    public Task WaitForExitAsync(CancellationToken ct = default) => _process.WaitForExitAsync(ct);

    public void Terminate()
    {
        if (HasExited || !IsSameProcess())
        {
            return;
        }

        if (OperatingSystem.IsWindows())
        {
            try { _process.CloseMainWindow(); } catch { }
            return;
        }

        try { _ = kill(Pid, SigTerm); } catch { }
    }

    public void Kill()
    {
        if (HasExited || !IsSameProcess())
        {
            return;
        }

        try { _process.Kill(entireProcessTree: false); } catch { }
    }

    private bool IsSameProcess()
    {
        if (StartTime == DateTimeOffset.MinValue)
        {
            return false;
        }

        try
        {
            using var current = Process.GetProcessById(Pid);
            return Math.Abs((new DateTimeOffset(current.StartTime) - StartTime).TotalSeconds) < 1;
        }
        catch
        {
            return false;
        }
    }

    [DllImport("libc", SetLastError = true)]
    private static extern int kill(int pid, int sig);
}
