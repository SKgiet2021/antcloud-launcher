using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Host;

public sealed class HostLogBuffer
{
    private readonly object _gate = new();
    private readonly object _fileGate = new();
    private const long MaxLogBytes = 8 * 1024 * 1024;
    private readonly List<UiLogLine> _lines = new();
    private readonly int _capacity;
    private readonly string? _path;

    public HostLogBuffer(int capacity = 500, string? path = null)
    {
        _capacity = Math.Max(50, capacity);
        _path = path;
    }

    public void Add(string level, string message)
    {
        var line = new UiLogLine
        {
            T = DateTimeOffset.UtcNow.ToString("O"),
            Level = string.IsNullOrWhiteSpace(level) ? "info" : level,
            Msg = Redactor.Redact(message)
        };

        lock (_gate)
        {
            _lines.Add(line);
            if (_lines.Count > _capacity)
            {
                _lines.RemoveRange(0, _lines.Count - _capacity);
            }
        }

        AppendToFile(line);
    }

    private void AppendToFile(UiLogLine line)
    {
        if (string.IsNullOrWhiteSpace(_path))
        {
            return;
        }

        try
        {
            lock (_fileGate)
            {
                var directory = Path.GetDirectoryName(_path);
                if (!string.IsNullOrEmpty(directory))
                {
                    Directory.CreateDirectory(directory);
                }

                var info = new FileInfo(_path);
                if (info.Exists && info.Length > MaxLogBytes)
                {
                    File.Copy(_path, _path + ".1", overwrite: true);
                    File.WriteAllText(_path, string.Empty);
                }

                File.AppendAllText(_path, $"{line.T} [{line.Level}] {line.Msg}{Environment.NewLine}");
            }
        }
        catch
        {
            // Diagnostics logging must never break the bridge.
        }
    }

    public IReadOnlyList<UiLogLine> Snapshot()
    {
        lock (_gate)
        {
            return _lines.Select(l => new UiLogLine { T = l.T, Level = l.Level, Msg = l.Msg }).ToList();
        }
    }
}
