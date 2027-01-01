using System.Text.Json;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Host;

/// <summary>The PC a scheduled start turned on and that nobody has connected to yet.</summary>
public sealed class ActiveUnusedSchedule
{
    public string OccurrenceReadyAt { get; set; } = string.Empty;
    public int UnusedMinutes { get; set; } = 20;
    /// <summary>The time the owner picked. The unused time counts from here, not from an early ready.</summary>
    public string? WantedAt { get; set; }
    public string? ReadyAt { get; set; }
    public string? WarnAt { get; set; }
    public string? OffAt { get; set; }
    public bool Warned { get; set; }
    /// <summary>The time was moved back once because the warning had not been shown.</summary>
    public bool Extended { get; set; }
    /// <summary>The timer keeps the PC on itself: the service turns off a PC nobody connects to after about 90 seconds.</summary>
    public bool Held { get; set; }
    public bool StopPending { get; set; }
    public bool StopNoticeShown { get; set; }

    public ActiveUnusedSchedule Clone() => new()
    {
        OccurrenceReadyAt = OccurrenceReadyAt,
        UnusedMinutes = UnusedMinutes,
        WantedAt = WantedAt,
        Held = Held,
        StopPending = StopPending,
        StopNoticeShown = StopNoticeShown,
        ReadyAt = ReadyAt,
        WarnAt = WarnAt,
        OffAt = OffAt,
        Warned = Warned,
        Extended = Extended
    };
}

public sealed class ScheduleRuntime
{
    /// <summary>The starts that are over and done with, the last few with a space between them.</summary>
    public string? HandledReadyAt { get; set; }
    /// <summary>The starts the owner skipped, with a space between them.</summary>
    public string? SkippedReadyAt { get; set; }
    public ActiveUnusedSchedule? ActiveUnused { get; set; }

    public ScheduleRuntime Clone() => new()
    {
        HandledReadyAt = HandledReadyAt,
        SkippedReadyAt = SkippedReadyAt,
        ActiveUnused = ActiveUnused?.Clone()
    };
}

public sealed class HostScheduleDocument
{
    /// <summary>The account hash the schedule belongs to; null for a file saved before accounts.</summary>
    public string? Owner { get; set; }
    public StartSchedule Config { get; set; } = new();
    public ScheduleRuntime Runtime { get; set; } = new();
}

/// <summary>Keeps the scheduled start and its one-shot markers in schedule.json.</summary>
public sealed class HostScheduleStore
{
    private readonly string _path;
    private readonly object _gate = new();
    private StartSchedule _config;
    private ScheduleRuntime _runtime;
    private string? _owner;
    private bool _ownerUnsaved;

    public HostScheduleStore(string? path = null)
    {
        _path = path ?? AppPaths.Data("schedule.json");
        _config = new StartSchedule();
        _runtime = new ScheduleRuntime();
        Load();
    }

    internal string? Owner
    {
        get
        {
            lock (_gate)
            {
                return _owner;
            }
        }
    }

    public (StartSchedule Config, ScheduleRuntime Runtime) Snapshot()
    {
        lock (_gate)
        {
            return (_config.Clone(), _runtime.Clone());
        }
    }

    /// <summary>Saves a validated schedule. Throws scheduleNotSaved; the old one stays in memory.</summary>
    public void SetConfig(StartSchedule config)
    {
        ArgumentNullException.ThrowIfNull(config);
        if (!StartSchedulePolicy.TryNormalize(config, out var normalized, out var error))
        {
            throw new NovaBridgeException("scheduleInvalid", error);
        }

        lock (_gate)
        {
            var nextRuntime = _runtime.Clone();
            if (!TryWrite(normalized, nextRuntime, _owner, out var failure))
            {
                throw new NovaBridgeException("scheduleNotSaved", failure);
            }

            _config = normalized.Clone();
            _runtime = nextRuntime;
        }
    }

    /// <summary>Sets the schedule and makes this account its owner, keeping the runtime.</summary>
    internal void SetConfigForOwner(StartSchedule config, string owner)
    {
        ArgumentNullException.ThrowIfNull(config);
        ArgumentException.ThrowIfNullOrWhiteSpace(owner);
        if (!StartSchedulePolicy.TryNormalize(config, out var normalized, out var error))
        {
            throw new NovaBridgeException("scheduleInvalid", error);
        }

        lock (_gate)
        {
            var nextRuntime = _runtime.Clone();
            if (!TryWrite(normalized, nextRuntime, owner, out var failure))
            {
                throw new NovaBridgeException("scheduleNotSaved", failure);
            }

            _config = normalized.Clone();
            _runtime = nextRuntime;
            _owner = owner;
        }
    }

    /// <summary>A different account takes the file over: new schedule and owner, old runtime cleared, one save.</summary>
    internal void ReplaceSchedule(StartSchedule config, string owner)
    {
        ArgumentNullException.ThrowIfNull(config);
        ArgumentException.ThrowIfNullOrWhiteSpace(owner);
        if (!StartSchedulePolicy.TryNormalize(config, out var normalized, out var error))
        {
            throw new NovaBridgeException("scheduleInvalid", error);
        }

        lock (_gate)
        {
            var nextRuntime = new ScheduleRuntime();
            if (!TryWrite(normalized, nextRuntime, owner, out var failure))
            {
                throw new NovaBridgeException("scheduleNotSaved", failure);
            }

            _config = normalized.Clone();
            _runtime = nextRuntime;
            _owner = owner;
        }
    }

    /// <summary>True for a file without an owner, and again while a full disk kept it from being saved.</summary>
    internal bool NeedsOwner(string account)
    {
        lock (_gate)
        {
            return _owner is null || (_ownerUnsaved && _owner == account);
        }
    }

    /// <summary>Makes the signed-in account the owner of a file that has none yet. False when the write failed.</summary>
    internal bool SetOwner(string owner)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(owner);
        lock (_gate)
        {
            if (_owner is not null && _owner != owner)
            {
                return false;
            }

            var saved = TryWrite(_config, _runtime, owner, out _);
            _owner = owner;
            _ownerUnsaved = !saved;
            return saved;
        }
    }

    /// <summary>Writes a start claim before the PC is asked to start. False means it was not saved and must not start.</summary>
    public bool TryClaim(string readyKey, ActiveUnusedSchedule claim)
    {
        lock (_gate)
        {
            var next = _runtime.Clone();
            next.HandledReadyAt = Add(next.HandledReadyAt, readyKey);
            next.ActiveUnused = claim.Clone();
            if (!TryWrite(_config, next, _owner, out _))
            {
                return false;
            }

            _runtime = next;
            return true;
        }
    }

    // We lost the sign-in between saving the claim and asking for the PC.
    internal void DeferClaim(string readyKey)
    {
        lock (_gate)
        {
            if (_runtime.ActiveUnused?.OccurrenceReadyAt != readyKey) return;
            var next = _runtime.Clone();
            next.ActiveUnused = null;
            var rest = Keys(next.HandledReadyAt).Where(key => key != readyKey).ToArray();
            next.HandledReadyAt = rest.Length == 0 ? null : string.Join(' ', rest);
            TryWrite(_config, next, _owner, out _);
            _runtime = next;
        }
    }

    /// <summary>Used for guards and missed times: never starts anything, so memory keeps the marker even if disk is full.</summary>
    public bool TryMarkHandled(string readyKey)
    {
        lock (_gate)
        {
            var next = _runtime.Clone();
            next.HandledReadyAt = Add(next.HandledReadyAt, readyKey);
            var saved = TryWrite(_config, next, _owner, out _);
            _runtime = next;
            return saved;
        }
    }

    /// <summary>More than the starts of a week, so a coming one never falls out.</summary>
    private const int MaxKeys = 20;

    private static string[] Keys(string? keys) =>
        keys?.Split(' ', StringSplitOptions.RemoveEmptyEntries) ?? [];

    private static string Add(string? keys, string key) =>
        string.Join(' ', Keys(keys).Where(item => item != key).Append(key).TakeLast(MaxKeys));

    public void SetSkipped(string readyKey)
    {
        lock (_gate)
        {
            var next = _runtime.Clone();
            next.SkippedReadyAt = Add(next.SkippedReadyAt, readyKey);
            if (!TryWrite(_config, next, _owner, out var failure))
            {
                throw new NovaBridgeException("scheduleNotSaved", failure);
            }

            _runtime = next;
        }
    }

    public void ClearSkipped(string readyKey)
    {
        lock (_gate)
        {
            var next = _runtime.Clone();
            var skipped = Keys(next.SkippedReadyAt);
            if (skipped.Contains(readyKey, StringComparer.Ordinal))
            {
                var rest = skipped.Where(key => key != readyKey).ToArray();
                next.SkippedReadyAt = rest.Length == 0 ? null : string.Join(' ', rest);
            }
            else
            {
                return;
            }

            if (!TryWrite(_config, next, _owner, out var failure))
            {
                throw new NovaBridgeException("scheduleNotSaved", failure);
            }

            _runtime = next;
        }
    }

    /// <summary>Keeps the running timer in memory even if the disk write fails; the returned flag says whether it was saved.</summary>
    public bool SetActiveUnused(ActiveUnusedSchedule? active)
    {
        lock (_gate)
        {
            var next = _runtime.Clone();
            next.ActiveUnused = active?.Clone();
            var saved = TryWrite(_config, next, _owner, out _);
            _runtime = next;
            return saved;
        }
    }

    /// <summary>Updates only an already active timer, so a late write cannot bring back one the owner ended. Null when it is gone; otherwise says whether the write reached disk.</summary>
    public bool? UpdateActiveUnused(ActiveUnusedSchedule active)
    {
        lock (_gate)
        {
            if (_runtime.ActiveUnused is not { } current ||
                !string.Equals(current.OccurrenceReadyAt, active.OccurrenceReadyAt, StringComparison.Ordinal))
            {
                return null;
            }

            var next = _runtime.Clone();
            next.ActiveUnused = active.Clone();
            var saved = TryWrite(_config, next, _owner, out _);
            _runtime = next;
            return saved;
        }
    }

    private void Load()
    {
        try
        {
            if (!File.Exists(_path))
            {
                return;
            }

            var json = File.ReadAllText(_path);
            var document = JsonSerializer.Deserialize<HostScheduleDocument>(json, HostJson.Options);
            if (document is null)
            {
                return;
            }

            if (StartSchedulePolicy.TryNormalize(document.Config, out var normalized, out _))
            {
                _config = normalized;
                _runtime = (document.Runtime ?? new ScheduleRuntime()).Clone();
                _owner = string.IsNullOrWhiteSpace(document.Owner) ? null : document.Owner;
            }
        }
        catch (JsonException)
        {
            TryCopyBadFile();
        }
        catch
        {
            // An unreadable file keeps the schedule off; defaults are safe.
        }
    }

    private void TryCopyBadFile()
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

    private bool TryWrite(StartSchedule config, ScheduleRuntime runtime, string? owner, out string failure)
    {
        failure = string.Empty;
        var directory = Path.GetDirectoryName(_path);
        var tempPath = Path.Combine(
            directory ?? string.Empty,
            "." + Path.GetFileName(_path) + "." + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            var document = new HostScheduleDocument
            {
                Owner = owner,
                Config = config.Clone(),
                Runtime = runtime.Clone()
            };
            var json = JsonSerializer.Serialize(document, HostJson.Options);
            File.WriteAllText(tempPath, json);
            if (File.Exists(_path))
            {
                File.Replace(tempPath, _path, null, ignoreMetadataErrors: true);
            }
            else
            {
                File.Move(tempPath, _path);
            }

            return true;
        }
        catch (Exception ex)
        {
            failure = "Schedule could not be saved: " + ex.Message;
            try
            {
                if (File.Exists(tempPath))
                {
                    File.Delete(tempPath);
                }
            }
            catch
            {
                // Best effort.
            }

            return false;
        }
    }
}
