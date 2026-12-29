using System.Text.Json;

namespace AntcloudClone.Core.Services;

/// <summary>
/// What the launcher remembers about the VM it was last attached to. A VM that is
/// still <paramref name="Starting"/> has no address yet.
/// </summary>
public sealed record HeldSessionRecord(
    string VmIp,
    DateTimeOffset StartedAt,
    bool Starting = false,
    DateTimeOffset? OnSince = null);

/// <summary>
/// Survives an app restart so a relaunched launcher can adopt the VM the vendor
/// is still holding instead of asking for a second session (which the server
/// answers with "another session in progress").
/// </summary>
public interface IHeldSessionStore
{
    HeldSessionRecord? Load();
    void Save(HeldSessionRecord record);
    void Clear();
}

/// <summary>File-backed store under ~/Library/Application Support/Antcloud/held-session.json.</summary>
public sealed class HeldSessionFileStore : IHeldSessionStore
{
    private const UnixFileMode OwnerOnly = UnixFileMode.UserRead | UnixFileMode.UserWrite;
    private readonly string _path;
    private readonly object _gate = new();

    public HeldSessionFileStore(string? path = null)
    {
        _path = path ?? AppPaths.Data("held-session.json");
    }

    public HeldSessionRecord? Load()
    {
        lock (_gate)
        {
            try
            {
                if (!File.Exists(_path))
                {
                    return null;
                }

                if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(_path, OwnerOnly);
                var json = File.ReadAllText(_path);
                var record = JsonSerializer.Deserialize<HeldSessionRecord>(json);
                return record is null || (string.IsNullOrWhiteSpace(record.VmIp) && !record.Starting) ? null : record;
            }
            catch
            {
                return null;
            }
        }
    }

    public void Save(HeldSessionRecord record)
    {
        ArgumentNullException.ThrowIfNull(record);
        lock (_gate)
        {
            try
            {
                var dir = Path.GetDirectoryName(_path);
                if (!string.IsNullOrEmpty(dir))
                {
                    Directory.CreateDirectory(dir);
                }

                var temporary = _path + "." + Guid.NewGuid().ToString("N") + ".tmp";
                var options = new FileStreamOptions { Access = FileAccess.Write, Mode = FileMode.CreateNew };
                if (!OperatingSystem.IsWindows()) options.UnixCreateMode = OwnerOnly;
                try
                {
                    using (var file = new FileStream(temporary, options))
                    {
                        JsonSerializer.Serialize(file, record);
                    }
                    File.Move(temporary, _path, overwrite: true);
                }
                finally
                {
                    File.Delete(temporary);
                }
            }
            catch
            {
                // Remembering a VM is convenience data; never break the session.
            }
        }
    }

    public void Clear()
    {
        lock (_gate)
        {
            try
            {
                if (File.Exists(_path))
                {
                    File.Delete(_path);
                }
            }
            catch
            {
                // Best effort.
            }
        }
    }
}

/// <summary>In-memory store for tests and for hosts that do not want a file.</summary>
public sealed class InMemoryHeldSessionStore : IHeldSessionStore
{
    private HeldSessionRecord? _record;

    public HeldSessionRecord? Load() => _record;

    public void Save(HeldSessionRecord record) => _record = record;

    public void Clear() => _record = null;
}
