using System.Diagnostics;
using System.Globalization;

namespace AntcloudClone.Infrastructure.SecondDisplay;

public sealed record SecondDisplayProcessInfo(int Pid, DateTimeOffset StartTime, string CommandLine);

/// <summary>
/// Finds and checks second-display processes. The stream client is also the
/// main stream's client, so only the argument <c>--second-display</c> tells
/// the two apart.
/// </summary>
public static class SecondDisplayProcesses
{
    public const string Flag = SecondDisplayCommandLine.Flag;

    public static bool ContainsFlag(string? commandLine)
        => !string.IsNullOrWhiteSpace(commandLine) && Split(commandLine).Contains(Flag, StringComparer.Ordinal);

    public static bool ContainsFlag(IEnumerable<string>? arguments)
        => arguments is not null && arguments.Any(a => string.Equals(a, Flag, StringComparison.Ordinal));

    /// <summary>True for a command line of our own client (same path) started with the flag.</summary>
    public static bool MatchesOwnedClient(string? clientPath, string? commandLine)
    {
        if (string.IsNullOrWhiteSpace(clientPath) || string.IsNullOrWhiteSpace(commandLine))
        {
            return false;
        }

        string full;
        try
        {
            full = Path.GetFullPath(clientPath);
        }
        catch
        {
            return false;
        }

        var line = commandLine.TrimStart();
        if (!line.StartsWith(full, StringComparison.Ordinal))
        {
            return false;
        }

        if (line.Length > full.Length && !char.IsWhiteSpace(line[full.Length]))
        {
            return false;
        }

        return ContainsFlag(line[full.Length..]);
    }

    /// <summary>The arguments of a process, or none when they cannot be read.</summary>
    public static IReadOnlyList<string> ReadArguments(int pid)
    {
        if (pid <= 0 || (!OperatingSystem.IsMacOS() && !OperatingSystem.IsLinux()))
        {
            return Array.Empty<string>();
        }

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
            start.ArgumentList.Add("-p");
            start.ArgumentList.Add(pid.ToString(CultureInfo.InvariantCulture));
            start.ArgumentList.Add("-o");
            start.ArgumentList.Add("args=");
            using var process = Process.Start(start);
            if (process is null)
            {
                return Array.Empty<string>();
            }

            var output = process.StandardOutput.ReadToEnd();
            if (!process.WaitForExit(1000))
            {
                try { process.Kill(entireProcessTree: false); } catch { }
                return Array.Empty<string>();
            }

            return Split(output);
        }
        catch
        {
            return Array.Empty<string>();
        }
    }

    public static bool HasFlag(int pid) => ContainsFlag(ReadArguments(pid));

    public static IReadOnlyList<string> Split(string? commandLine)
    {
        if (string.IsNullOrWhiteSpace(commandLine))
        {
            return Array.Empty<string>();
        }

        return commandLine
            .Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
            .Select(token => token.Trim('"'))
            .Where(token => token.Length > 0)
            .ToArray();
    }

    internal static bool TryParsePsLine(string? line, out int pid, out string commandLine)
    {
        pid = 0;
        commandLine = string.Empty;
        if (string.IsNullOrWhiteSpace(line))
        {
            return false;
        }

        var trimmed = line.TrimStart();
        var digits = 0;
        while (digits < trimmed.Length && char.IsAsciiDigit(trimmed[digits]))
        {
            digits++;
        }

        if (digits == 0 ||
            !int.TryParse(trimmed.AsSpan(0, digits), NumberStyles.None, CultureInfo.InvariantCulture, out pid))
        {
            return false;
        }

        commandLine = trimmed[digits..].TrimStart();
        return commandLine.Length > 0;
    }
}
