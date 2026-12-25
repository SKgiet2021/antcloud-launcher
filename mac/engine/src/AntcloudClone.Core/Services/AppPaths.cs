namespace AntcloudClone.Core.Services;

/// <summary>
/// One place for every folder the app saves into. On macOS LocalApplicationData is
/// ~/Library/Application Support, so data lands in ~/Library/Application Support/Antcloud
/// while logs go to ~/Library/Logs/Antcloud.
/// </summary>
public static class AppPaths
{
    /// <summary>Root for all saved app data (~/Library/Application Support/Antcloud on macOS).</summary>
    public static string DataDirectory { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Antcloud");

    /// <summary>Root for all app logs (~/Library/Logs/Antcloud on macOS).</summary>
    public static string LogDirectory { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
        "Library",
        "Logs",
        "Antcloud");

    /// <summary>Builds a path under <see cref="DataDirectory"/>.</summary>
    public static string Data(params string[] parts)
    {
        ArgumentNullException.ThrowIfNull(parts);
        var path = DataDirectory;
        foreach (var part in parts)
        {
            if (!string.IsNullOrEmpty(part))
            {
                path = Path.Combine(path, part);
            }
        }

        return path;
    }

    /// <summary>Builds the path of a log file under <see cref="LogDirectory"/>.</summary>
    public static string Log(string name)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(name);
        return Path.Combine(LogDirectory, name);
    }
}
