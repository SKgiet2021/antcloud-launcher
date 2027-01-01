using System.Text.Json;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Host;

public sealed class HostSessionHistoryStore
{
    private readonly string _path;
    private readonly object _gate = new();
    private List<UiSessionRecord> _records;
    private bool _savePending;

    public HostSessionHistoryStore(string? path = null)
    {
        _path = path ?? AppPaths.Data("history.json");
        _records = Load();
        RestoreRunning();
    }

    private string RunningPath => _path + ".running";

    /// <summary>The session that is on now. It becomes an entry if it never ends properly.</summary>
    public void SaveRunning(UiSessionRecord record)
    {
        ArgumentNullException.ThrowIfNull(record);
        lock (_gate)
        {
            // Written late, after the session was already completed.
            if (_records.Any(done => done.Id == record.Id))
            {
                return;
            }

            // Keep the previous checkpoint until its history entry is safe.
            if (_savePending && !Save())
            {
                return;
            }

            WriteFile(RunningPath, record);
        }
    }

    private void RestoreRunning()
    {
        try
        {
            if (!File.Exists(RunningPath))
            {
                return;
            }

            var record = JsonSerializer.Deserialize<UiSessionRecord>(File.ReadAllText(RunningPath), HostJson.Options);
            if (record is null)
            {
                return;
            }

            if (_records.Any(done => done.Id == record.Id))
            {
                File.Delete(RunningPath);
                return;
            }

            Add(record);
        }
        catch
        {
            // Best effort: half a file says nothing.
        }
    }

    public IReadOnlyList<UiSessionRecord> Snapshot()
    {
        lock (_gate)
        {
            return _records.Select(Clone).ToList();
        }
    }

    public void Add(UiSessionRecord record)
    {
        ArgumentNullException.ThrowIfNull(record);
        lock (_gate)
        {
            _records.Insert(0, Clone(record));
            if (_records.Count > 50)
            {
                _records = _records.Take(50).ToList();
            }

            if (Save())
            {
                try { File.Delete(RunningPath); } catch { }
            }
        }
    }

    private List<UiSessionRecord> Load()
    {
        try
        {
            if (File.Exists(_path))
            {
                var json = File.ReadAllText(_path);
                var records = JsonSerializer.Deserialize<List<UiSessionRecord?>>(json, HostJson.Options);
                return records?.OfType<UiSessionRecord>().ToList() ?? new List<UiSessionRecord>();
            }
        }
        catch (JsonException)
        {
            SaveBadCopy();
        }
        catch
        {
            // History is convenience data; never break the bridge.
        }

        return new List<UiSessionRecord>();
    }

    /// <summary>The next session replaces the file, so what is left of it is kept aside.</summary>
    private void SaveBadCopy()
    {
        try
        {
            File.Copy(_path, _path + ".bad", overwrite: true);
        }
        catch
        {
            // Best effort.
        }
    }

    /// <summary>Tries again for a save the disk refused, such as on the way out.</summary>
    public void Flush()
    {
        lock (_gate)
        {
            if (!_savePending || !Save())
            {
                return;
            }

            try
            {
                if (File.Exists(RunningPath) &&
                    JsonSerializer.Deserialize<UiSessionRecord>(File.ReadAllText(RunningPath), HostJson.Options) is { } record &&
                    _records.Any(done => done.Id == record.Id))
                {
                    File.Delete(RunningPath);
                }
            }
            catch
            {
                // Best effort; the next start deals with the checkpoint.
            }
        }
    }

    private bool Save()
    {
        _savePending = !WriteFile(_path, _records);
        return !_savePending;
    }

    private static bool WriteFile(string path, object value)
    {
        var tempPath = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            var directory = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            // Written beside the old file first: a full disk or a power cut must
            // not leave half a history behind.
            File.WriteAllText(tempPath, JsonSerializer.Serialize(value, HostJson.Options));
            File.Move(tempPath, path, overwrite: true);
            return true;
        }
        catch
        {
            // Ignore persistence failures.
            try { File.Delete(tempPath); } catch { }
            return false;
        }
    }

    private static UiSessionRecord Clone(UiSessionRecord value) => new()
    {
        Id = value.Id,
        Start = value.Start,
        Minutes = value.Minutes,
        Held = value.Held,
        HeldSpans = value.HeldSpans?.ToArray(),
        Ended = value.Ended,
        Kind = value.Kind,
        BytesDown = value.BytesDown,
        BytesUp = value.BytesUp,
        AvgPingMs = value.AvgPingMs,
        Settings = value.Settings is null ? null : Clone(value.Settings),
        Error = value.Error
    };

    private static UiSessionSettings Clone(UiSessionSettings value) => new()
    {
        Resolution = value.Resolution,
        Fps = value.Fps,
        BitrateKbps = value.BitrateKbps,
        Codec = value.Codec,
        PacketSize = value.PacketSize,
        Yuv444 = value.Yuv444,
        Hdr = value.Hdr
    };
}
