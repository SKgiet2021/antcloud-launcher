using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Infrastructure.Files;

public sealed record UiFileFetchItem(
    string Id,
    string Name,
    long TotalBytes,
    long ReceivedBytes,
    string State,
    string? SavedName = null,
    string? Error = null);

public sealed record UiFileFetch(
    string Helper,
    string Folder,
    int Skipped,
    IReadOnlyList<UiFileFetchItem> Items);

/// <summary>
/// Brings files from Downloads\To Mac on the cloud PC to a folder on this Mac while
/// the PC is in use. One file goes at a time; a broken transfer resumes where it
/// stopped, and a stalled one (no byte for a while) counts as broken.
/// </summary>
public sealed class FileFetchService : IDisposable
{
    private const int MaxNameBytes = 200;
    private const long ReserveBytes = 1024L * 1024 * 1024;

    private readonly IOutboxLink _link;
    private readonly string _folder;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private readonly List<Item> _items = new();
    private readonly Queue<Item> _queue = new();
    private readonly SemaphoreSlim _queueSignal = new(0);
    private readonly CancellationTokenSource _dispose = new();
    private readonly HashSet<string> _received = new();
    private readonly Dictionary<string, long> _donePending = new();
    private readonly HashSet<string> _ignored = new();
    private readonly HashSet<string> _noRoom = new();
    private readonly Dictionary<string, OutboxFile> _lastFiles = new();
    private readonly Dictionary<string, string> _savedPaths = new();
    private CancellationTokenSource? _loopCts;
    private bool _disposed;
    private bool _enabled = true;
    private SessionState _state = SessionState.LoggedOut;
    private string _helper = "unknown";
    private string _folderName = "To Mac";
    private int _skipped;
    private string? _since;
    private string _listingSignature = string.Empty;
    private long _lastProgressRaiseAt;
    private bool _quarantineWarned;
    private bool _disposeWarned;

    public FileFetchService(IOutboxLink link, Action<string>? log = null, string? targetFolder = null)
    {
        _link = link ?? throw new ArgumentNullException(nameof(link));
        _log = log;
        _folder = targetFolder ?? DefaultFolder();
    }

    /// <summary>Shows short text on top of the stream. Set by the bridge.</summary>
    public Action<string>? Note { get; set; }

    public event EventHandler<UiFileFetch>? Changed;

    internal TimeSpan StallTimeout { get; set; } = TimeSpan.FromSeconds(30);
    internal TimeSpan TerminalLinger { get; set; } = TimeSpan.FromSeconds(30);
    internal bool AutoClear { get; set; } = true;
    internal TimeSpan[] RetryDelays { get; set; } =
        [TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(20), TimeSpan.FromSeconds(30)];
    internal TimeSpan OldRetry { get; set; } = TimeSpan.FromMinutes(5);
    internal TimeSpan ScanInterval { get; set; } = TimeSpan.FromSeconds(1);
    internal TimeSpan LongPollWait { get; set; } = TimeSpan.FromSeconds(25);
    internal TimeSpan DoneRetryDelay { get; set; } = TimeSpan.FromSeconds(5);
    internal TimeSpan ProgressMinInterval { get; set; } = TimeSpan.FromMilliseconds(250);
    internal int MaxRangeRetries { get; set; } = 5;
    internal TimeSpan BreakPause { get; set; } = TimeSpan.FromSeconds(1);
    internal Func<string, long>? FreeBytes { get; set; }
    internal Action<string, string[]>? Opener { get; set; }
    internal Func<string, string, bool>? QuarantineWriter { get; set; }

    public UiFileFetch Current
    {
        get
        {
            lock (_gate)
            {
                return BuildLocked();
            }
        }
    }

    /// <summary>True while a file waits to come or is coming. The turn-off guards look at this.</summary>
    public bool Busy
    {
        get
        {
            lock (_gate)
            {
                return _items.Any(item => item.State is "queued" or "receiving");
            }
        }
    }

    /// <summary>Off = nothing is asked for.</summary>
    public void SetEnabled(bool enabled)
    {
        List<CancellationTokenSource> cancels = new();
        bool changed = false;
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            var was = _enabled;
            _enabled = enabled;
            if (enabled)
            {
                if (was)
                {
                    return;
                }

                _helper = "unknown";
                _since = null;
                _listingSignature = string.Empty;
                changed = true;
            }
            else
            {
                cancels = AbortActiveLocked(out changed);
            }
        }

        if (!enabled)
        {
            foreach (var cancel in cancels)
            {
                CancelQuietly(cancel);
            }
        }

        if (changed)
        {
            Raise();
            if (!enabled)
            {
                ScheduleClear();
            }
        }

        if (enabled)
        {
            StartLoopIfNeeded();
        }
    }

    /// <summary>Called with every change of the session.</summary>
    public void OnState(SessionState state)
    {
        List<CancellationTokenSource> cancels = new();
        bool changed = false;
        bool stop = false;
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _state = state;
            if (IsLive(state))
            {
                // Start outside the lock.
            }
            else
            {
                stop = true;
                if (_helper != "unknown")
                {
                    _helper = "unknown";
                    changed = true;
                }

                _since = null;
                _listingSignature = string.Empty;
                cancels = AbortActiveLocked(out var aborted);
                changed = changed || aborted;
            }
        }

        if (stop)
        {
            foreach (var cancel in cancels)
            {
                CancelQuietly(cancel);
            }
        }

        if (changed)
        {
            Raise();
            ScheduleClear();
        }

        if (IsLive(state))
        {
            StartLoopIfNeeded();
        }
    }

    public UiFileFetch Cancel(string id)
    {
        Item? cancelled = null;
        lock (_gate)
        {
            var item = _items.FirstOrDefault(i => i.Id == id);
            if (item is null || item.State is not ("queued" or "receiving"))
            {
                return BuildLocked();
            }

            item.CancelRequested = true;
            item.State = "cancelled";
            item.Error = null;
            item.Ignored = true;
            _ignored.Add(id);
            cancelled = item;
        }

        if (cancelled is not null)
        {
            CancelQuietly(cancelled.Cancel);
            ScheduleClear();
            Raise();
        }

        return Current;
    }

    public UiFileFetch Retry(string id)
    {
        lock (_gate)
        {
            // A queue without a worker would hold the PC on forever.
            if (_disposed || !_enabled || !IsLive(_state))
            {
                return BuildLocked();
            }

            var item = _items.FirstOrDefault(i => i.Id == id);
            if (item?.State is "queued" or "receiving" or "done")
            {
                return BuildLocked();
            }

            if (!_lastFiles.TryGetValue(id, out var file))
            {
                if (item is null) return BuildLocked();
                file = new OutboxFile(item.Id, item.Name, item.TotalBytes, item.Modified);
            }

            _ignored.Remove(id);
            RequeueLocked(item, file);
        }

        _queueSignal.Release();
        StartLoopIfNeeded();
        Raise();
        return Current;
    }

    /// <summary>Reveals a file this service saved, or the folder when no id is given.</summary>
    public void Show(string? id)
    {
        string target;
        bool reveal;
        lock (_gate)
        {
            if (string.IsNullOrWhiteSpace(id))
            {
                target = _folder;
                reveal = false;
            }
            else if (_savedPaths.TryGetValue(id, out var saved))
            {
                target = saved;
                reveal = true;
            }
            else
            {
                return;
            }
        }

        if (reveal)
        {
            if (!File.Exists(target))
            {
                return;
            }
        }
        else if (!EnsureFolder())
        {
            return;
        }

        RunOpener(target, reveal);
    }

    public void Dispose()
    {
        List<CancellationTokenSource> cancels = new();
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            cancels = AbortActiveLocked(out _);
        }

        CancelQuietly(_dispose);
        foreach (var cancel in cancels)
        {
            CancelQuietly(cancel);
        }
    }

    private List<CancellationTokenSource> AbortActiveLocked(out bool changed)
    {
        var cancels = new List<CancellationTokenSource>();
        changed = false;
        if (_loopCts is not null)
        {
            cancels.Add(_loopCts);
            _loopCts = null;
        }

        _queue.Clear();
        foreach (var item in _items)
        {
            if (item.State is not ("queued" or "receiving"))
            {
                continue;
            }

            item.AbortedByState = true;
            item.State = "failed";
            item.Error = "connection";
            cancels.Add(item.Cancel);
            changed = true;
        }

        return cancels;
    }

    private void StartLoopIfNeeded()
    {
        CancellationTokenSource? cts = null;
        lock (_gate)
        {
            if (_disposed || !_enabled || !IsLive(_state) || _loopCts is not null)
            {
                return;
            }

            cts = new CancellationTokenSource();
            _loopCts = cts;
        }

        _ = Task.Run(() => LoopAsync(cts));
        _ = Task.Run(() => ProcessorAsync(cts));
    }

    private bool StillActive(CancellationToken ct)
    {
        if (ct.IsCancellationRequested)
        {
            return false;
        }

        lock (_gate)
        {
            return !_disposed && _enabled && IsLive(_state);
        }
    }

    private async Task LoopAsync(CancellationTokenSource cts)
    {
        var ct = cts.Token;
        var errorIndex = 0;
        var sawDisconnected = !_link.IsConnected;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                if (!StillActive(ct))
                {
                    break;
                }

                if (!_link.IsConnected)
                {
                    sawDisconnected = true;
                    lock (_gate)
                    {
                        // The next look after the link is back must see the whole list.
                        _since = null;
                        // A transfer may have run out of retries before the link noticed the break.
                        _listingSignature = string.Empty;
                    }

                    SetHelper("unknown");
                    await Task.Delay(ScanInterval, ct).ConfigureAwait(false);
                    continue;
                }

                if (sawDisconnected)
                {
                    sawDisconnected = false;
                    SetHelper("unknown");
                }

                string helper;
                lock (_gate)
                {
                    helper = _helper;
                }

                if (helper == "old")
                {
                    await WaitOldAsync(ct).ConfigureAwait(false);
                    continue;
                }

                string? since;
                lock (_gate)
                {
                    since = _since;
                }

                OutboxListResult result;
                try
                {
                    result = await _link.ListAsync(since, LongPollWait, ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    break;
                }
                catch (Exception ex)
                {
                    _log?.Invoke("files from PC: list " + Reason(ex));
                    errorIndex = await WaitBackoffAsync(errorIndex, ct).ConfigureAwait(false);
                    continue;
                }

                if (ct.IsCancellationRequested || !StillActive(ct))
                {
                    break;
                }

                if (result.Status == OutboxListStatus.HelperOld)
                {
                    SetHelper("old");
                    continue;
                }

                if (result.Status != OutboxListStatus.Ok || result.Listing is null)
                {
                    errorIndex = await WaitBackoffAsync(errorIndex, ct).ConfigureAwait(false);
                    continue;
                }

                errorIndex = 0;
                ApplyListing(result.Listing, cts);
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            _log?.Invoke("files from PC: loop " + Reason(ex));
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_loopCts, cts))
                {
                    _loopCts = null;
                }
            }
        }
    }

    private async Task ProcessorAsync(CancellationTokenSource cts)
    {
        var ct = cts.Token;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                await _queueSignal.WaitAsync(ct).ConfigureAwait(false);
                while (!ct.IsCancellationRequested)
                {
                    Item? item = Dequeue(cts);
                    if (item is not null)
                    {
                        await ProcessOneAsync(item, ct).ConfigureAwait(false);
                        continue;
                    }

                    bool pendingDone;
                    lock (_gate)
                    {
                        pendingDone = _donePending.Count > 0 && !_disposed;
                    }

                    if (!pendingDone)
                    {
                        break;
                    }

                    await RetryPendingDoneAsync(ct).ConfigureAwait(false);
                    lock (_gate)
                    {
                        pendingDone = _donePending.Count > 0;
                    }

                    if (!pendingDone)
                    {
                        break;
                    }

                    await Task.Delay(DoneRetryDelay, ct).ConfigureAwait(false);
                }
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            _log?.Invoke("files from PC: worker " + Reason(ex));
        }
    }

    private Item? Dequeue(CancellationTokenSource owner)
    {
        lock (_gate)
        {
            if (_disposed || _loopCts != owner)
            {
                return null;
            }

            while (_queue.Count > 0)
            {
                var next = _queue.Dequeue();
                if (next.State == "queued" && !next.Cancel.IsCancellationRequested)
                {
                    return next;
                }
            }

            return null;
        }
    }

    private async Task WaitOldAsync(CancellationToken ct)
    {
        var started = Environment.TickCount64;
        var limit = (long)OldRetry.TotalMilliseconds;
        while (StillActive(ct))
        {
            if (!_link.IsConnected)
            {
                // The outer loop asks again once the link is back.
                return;
            }

            var elapsed = Environment.TickCount64 - started;
            if (elapsed >= limit)
            {
                SetHelper("unknown");
                return;
            }

            var step = Math.Max(1, Math.Min((long)ScanInterval.TotalMilliseconds, limit - elapsed));
            await Task.Delay(TimeSpan.FromMilliseconds(step), ct).ConfigureAwait(false);
        }
    }

    private async Task<int> WaitBackoffAsync(int index, CancellationToken ct)
    {
        var delays = RetryDelays;
        var delay = delays.Length == 0
            ? TimeSpan.Zero
            : delays[Math.Min(index, delays.Length - 1)];
        if (delay > TimeSpan.Zero)
        {
            await Task.Delay(delay, ct).ConfigureAwait(false);
        }

        return delays.Length == 0 ? 0 : Math.Min(index + 1, delays.Length - 1);
    }

    private void SetHelper(string helper)
    {
        bool changed;
        lock (_gate)
        {
            if (_disposed || _helper == helper)
            {
                return;
            }

            _helper = helper;
            changed = true;
        }

        if (changed)
        {
            Raise();
        }
    }

    private void ApplyListing(OutboxListing listing, CancellationTokenSource owner)
    {
        bool changed = false;
        bool clearNeeded = false;
        lock (_gate)
        {
            if (_disposed || !_enabled || !IsLive(_state) || _loopCts != owner)
            {
                return;
            }

            if (_helper != "ok")
            {
                _helper = "ok";
                changed = true;
            }

            var folder = string.IsNullOrWhiteSpace(listing.Folder) ? "To Mac" : listing.Folder;
            var skipped = Math.Max(0, listing.Skipped);
            if (_folderName != folder || _skipped != skipped)
            {
                _folderName = folder;
                _skipped = skipped;
                changed = true;
            }

            _since = listing.Token;
            var signature = string.Join(
                "\u001F",
                listing.Files
                    .OrderBy(file => file.Id, StringComparer.Ordinal)
                    .Select(file => file.Id + "\u001E" + file.Name + "\u001E" +
                                    file.Size.ToString(CultureInfo.InvariantCulture) + "\u001E" + file.Modified));
            var listChanged = !string.Equals(signature, _listingSignature, StringComparison.Ordinal);
            _listingSignature = signature;

            _lastFiles.Clear();
            foreach (var file in listing.Files)
            {
                _lastFiles[file.Id] = file;
            }

            var realFolder = FolderLooksReal();
            foreach (var file in listing.Files)
            {
                if (_received.Contains(file.Id))
                {
                    continue;
                }

                var existing = _items.FirstOrDefault(i => i.Id == file.Id);
                if (existing is not null)
                {
                    if (existing.State is "queued" or "receiving" or "done")
                    {
                        if (existing.State == "queued" &&
                            (existing.TotalBytes != file.Size ||
                             !string.Equals(existing.Modified, file.Modified, StringComparison.Ordinal)))
                        {
                            existing.TotalBytes = file.Size;
                            existing.Modified = file.Modified;
                            changed = true;
                        }

                        continue;
                    }

                    if (existing.State == "cancelled")
                    {
                        continue;
                    }

                    if (existing.State == "failed")
                    {
                        if (existing.AbortedByState && IsLive(_state))
                        {
                            RequeueLocked(existing, file);
                            changed = true;
                            continue;
                        }

                        if (existing.Error is "noRoom" or "connection" && listChanged)
                        {
                            RequeueLocked(existing, file);
                            changed = true;
                            continue;
                        }

                        continue;
                    }
                }

                if (_ignored.Contains(file.Id))
                {
                    continue;
                }

                if (_noRoom.Contains(file.Id) && !listChanged)
                {
                    continue;
                }

                _noRoom.Remove(file.Id);

                var safe = SafeName(file.Name);
                if (realFolder && MatchesExisting(Path.Combine(_folder, safe), file))
                {
                    var dedup = new Item
                    {
                        Id = file.Id,
                        Name = file.Name,
                        TotalBytes = file.Size,
                        Modified = file.Modified,
                        SafeName = safe
                    };
                    dedup.State = "done";
                    dedup.ReceivedBytes = file.Size;
                    dedup.SavedName = safe;
                    _items.Add(dedup);
                    _received.Add(file.Id);
                    _donePending[file.Id] = file.Size;
                    _savedPaths[file.Id] = Path.Combine(_folder, safe);
                    changed = true;
                    clearNeeded = true;
                    continue;
                }

                var item = new Item
                {
                    Id = file.Id,
                    Name = file.Name,
                    TotalBytes = file.Size,
                    Modified = file.Modified,
                    SafeName = safe
                };
                _items.Add(item);
                _queue.Enqueue(item);
                changed = true;
            }

            _queueSignal.Release();
        }

        if (clearNeeded)
        {
            ScheduleClear();
        }

        if (changed)
        {
            Raise();
        }
    }

    private void RequeueLocked(Item? previous, OutboxFile file)
    {
        // The old worker can still be finishing after cancellation.
        var item = new Item
        {
            Id = file.Id,
            Name = file.Name,
            SafeName = SafeName(file.Name),
            TotalBytes = file.Size,
            Modified = file.Modified
        };
        _noRoom.Remove(file.Id);
        if (previous is null) _items.Add(item);
        else _items[_items.IndexOf(previous)] = item;
        _queue.Enqueue(item);
    }

    private async Task ProcessOneAsync(Item item, CancellationToken loopCt)
    {
        // Don't hold the PC on for a connection timeout per queued file.
        if (!_link.IsConnected)
        {
            AbortConnection(item);
            return;
        }

        if (!EnsureFolder())
        {
            Fail(item, "unwritable");
            return;
        }

        var free = -1L;
        try
        {
            free = FreeBytes is not null
                ? FreeBytes(_folder)
                : new DriveInfo(_folder).AvailableFreeSpace;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            free = -1;
        }

        if (free >= 0 && (free < ReserveBytes || item.TotalBytes > free - ReserveBytes))
        {
            Fail(item, "noRoom");
            return;
        }

        lock (_gate)
        {
            if (_disposed || loopCt.IsCancellationRequested || item.State != "queued")
            {
                return;
            }

            item.State = "receiving";
            item.ReceivedBytes = 0;
            item.Error = null;
        }

        Raise();

        var partPath = Path.Combine(
            _folder, ".antcloud-" + Guid.NewGuid().ToString("N")[..12] + ".part");
        var moved = false;
        FileStream? file = null;
        try
        {
            try
            {
                file = new FileStream(
                    partPath, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                    32 * 1024, FileOptions.Asynchronous);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
            {
                _log?.Invoke("files from PC: part " + Reason(ex));
                Fail(item, "unwritable");
                return;
            }

            long offset = 0;
            var brokenAttempts = 0;
            long lastBreakAt = 0;
            var complete = false;
            while (!complete)
            {
                if (IsCancelled(item, loopCt))
                {
                    return;
                }

                using var attemptCts = CancellationTokenSource.CreateLinkedTokenSource(
                    item.Cancel.Token, loopCt, _dispose.Token);
                using var watchdog = new Timer(
                    _ => CancelQuietly(attemptCts),
                    null, StallTimeout, Timeout.InfiniteTimeSpan);

                var broken = false;
                OutboxReadResult read;
                try
                {
                    try
                    {
                        read = await _link.OpenAsync(item.Id, offset, attemptCts.Token).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException) when (IsCancelled(item, loopCt))
                    {
                        return;
                    }
                    catch (OperationCanceledException ex)
                    {
                        _log?.Invoke("files from PC: open " + Reason(ex));
                        read = new OutboxReadResult(OutboxReadStatus.Failed);
                    }
                    catch (Exception ex)
                    {
                        _log?.Invoke("files from PC: open " + Reason(ex));
                        read = new OutboxReadResult(OutboxReadStatus.Failed);
                    }

                    if (read.Status == OutboxReadStatus.Changed)
                    {
                        Fail(item, "changed");
                        return;
                    }

                    if (read.Status == OutboxReadStatus.Gone)
                    {
                        Fail(item, "gone");
                        return;
                    }

                    if (read.Status != OutboxReadStatus.Ok || read.Content is null)
                    {
                        broken = true;
                    }
                    else
                    {
                        using (read.Content)
                        {
                            Kick(watchdog, StallTimeout);
                            if (offset > 0 && !read.Resumed)
                            {
                                offset = 0;
                                file.SetLength(0);
                                file.Position = 0;
                            }

                            if (read.ContentLength is { } declared && declared != item.TotalBytes - offset)
                            {
                                broken = true;
                            }
                            else
                            {
                                var written = offset;
                                var readOk = true;
                                var buffer = new byte[32 * 1024];
                                while (written < item.TotalBytes)
                                {
                                    var want = (int)Math.Min(buffer.Length, item.TotalBytes - written);
                                    int n;
                                    try
                                    {
                                        n = await read.Content
                                            .ReadAsync(buffer.AsMemory(0, want), attemptCts.Token)
                                            .ConfigureAwait(false);
                                    }
                                    catch (OperationCanceledException) when (IsCancelled(item, loopCt))
                                    {
                                        return;
                                    }
                                    catch (Exception ex)
                                    {
                                        if (IsCancelled(item, loopCt))
                                        {
                                            return;
                                        }

                                        _log?.Invoke("files from PC: read " + Reason(ex));
                                        readOk = false;
                                        break;
                                    }

                                    if (n <= 0)
                                    {
                                        readOk = false;
                                        break;
                                    }

                                    Kick(watchdog, StallTimeout);
                                    try
                                    {
                                        await file.WriteAsync(buffer.AsMemory(0, n), attemptCts.Token)
                                            .ConfigureAwait(false);
                                    }
                                    catch (OperationCanceledException) when (IsCancelled(item, loopCt))
                                    {
                                        return;
                                    }
                                    catch (OperationCanceledException)
                                    {
                                        readOk = false;
                                        break;
                                    }
                                    catch (Exception ex)
                                    {
                                        _log?.Invoke("files from PC: write " + Reason(ex));
                                        Fail(item, "unwritable");
                                        return;
                                    }

                                    written += n;
                                    UpdateProgress(item, written);
                                }

                                if (readOk)
                                {
                                    try
                                    {
                                        var extra = new byte[1];
                                        var more = await read.Content
                                            .ReadAsync(extra.AsMemory(0, 1), attemptCts.Token)
                                            .ConfigureAwait(false);
                                        if (more > 0)
                                        {
                                            readOk = false;
                                        }
                                    }
                                    catch (OperationCanceledException) when (IsCancelled(item, loopCt))
                                    {
                                        return;
                                    }
                                    catch
                                    {
                                        readOk = false;
                                    }
                                }

                                offset = written;
                                if (readOk && offset == item.TotalBytes && file.Length == item.TotalBytes)
                                {
                                    complete = true;
                                }
                                else
                                {
                                    broken = true;
                                }
                            }
                        }
                    }
                }
                finally
                {
                    watchdog.Dispose();
                }

                if (complete)
                {
                    break;
                }

                if (IsCancelled(item, loopCt))
                {
                    return;
                }

                if (broken)
                {
                    if (!_link.IsConnected)
                    {
                        AbortConnection(item);
                        return;
                    }

                    // A big file may break many times on its way; only breaks without real progress count.
                    if (offset - lastBreakAt >= 1024 * 1024)
                    {
                        brokenAttempts = 0;
                    }

                    lastBreakAt = offset;
                    brokenAttempts++;
                    if (brokenAttempts > MaxRangeRetries)
                    {
                        Fail(item, "connection");
                        return;
                    }

                    try
                    {
                        await Task.Delay(BreakPause * brokenAttempts, item.Cancel.Token).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException)
                    {
                        return;
                    }

                    try
                    {
                        file.SetLength(offset);
                        file.Position = offset;
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                    {
                        _log?.Invoke("files from PC: part " + Reason(ex));
                        Fail(item, "unwritable");
                        return;
                    }
                }
            }

            try
            {
                await file.FlushAsync(loopCt).ConfigureAwait(false);
                await file.DisposeAsync().ConfigureAwait(false);
                file = null;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException)
            {
                _log?.Invoke("files from PC: flush " + Reason(ex));
                Fail(item, "unwritable");
                return;
            }

            if (IsCancelled(item, loopCt))
            {
                return;
            }

            var quarantineValue = "0081;" + DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString("x", CultureInfo.InvariantCulture) + ";Antcloud;";
            if (!TrySetQuarantine(partPath, quarantineValue) && !_quarantineWarned)
            {
                _quarantineWarned = true;
                _log?.Invoke("files from PC: quarantine could not be set");
            }

            if (TryParseModified(item.Modified, out var modified))
            {
                try
                {
                    File.SetLastWriteTimeUtc(partPath, modified);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                {
                    // The file still arrives; only the restart check loses its date.
                }
            }

            string? dest;
            string? savedName;
            try
            {
                lock (_gate)
                {
                    // Cancel can arrive while macOS is setting quarantine.
                    if (item.State != "receiving" || IsCancelled(item, loopCt))
                    {
                        return;
                    }

                    (dest, savedName) = MoveIntoPlace(partPath, item.SafeName);
                    if (dest is not null && savedName is not null)
                    {
                        moved = true;
                        item.State = "done";
                        item.ReceivedBytes = item.TotalBytes;
                        item.SavedName = savedName;
                        item.Error = null;
                        _received.Add(item.Id);
                        _savedPaths[item.Id] = dest;
                        _donePending[item.Id] = item.TotalBytes;
                    }
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
            {
                _log?.Invoke("files from PC: move " + Reason(ex));
                Fail(item, "unwritable");
                return;
            }

            if (savedName is null || !moved)
            {
                Fail(item, "unwritable");
                return;
            }

            Notify($"{Short(savedName)} is on your Mac");
            ScheduleClear();
            Raise();
            await TryDoneAsync(item.Id, item.TotalBytes, loopCt).ConfigureAwait(false);
        }
        finally
        {
            if (file is not null)
            {
                try
                {
                    await file.DisposeAsync().ConfigureAwait(false);
                }
                catch
                {
                    // Best effort while cleaning up.
                }
            }

            if (!moved)
            {
                TryDelete(partPath);
            }

            bool stuck;
            lock (_gate)
            {
                stuck = item.State == "receiving";
                if (stuck)
                {
                    item.State = "failed";
                    item.Error = "connection";
                    item.Ignored = true;
                    _ignored.Add(item.Id);
                }
            }

            if (stuck)
            {
                ScheduleClear();
                Raise();
            }
        }
    }

    private bool IsCancelled(Item item, CancellationToken loopCt)
        => item.Cancel.IsCancellationRequested || loopCt.IsCancellationRequested ||
           _dispose.IsCancellationRequested || _disposed;

    private async Task<bool> RetryPendingDoneAsync(CancellationToken ct)
    {
        List<(string Id, long Size)> pending;
        lock (_gate)
        {
            pending = _donePending.Select(pair => (pair.Key, pair.Value)).ToList();
        }

        foreach (var (id, size) in pending)
        {
            if (ct.IsCancellationRequested)
            {
                break;
            }

            await TryDoneAsync(id, size, ct).ConfigureAwait(false);
        }

        lock (_gate)
        {
            return _donePending.Count > 0;
        }
    }

    private async Task TryDoneAsync(string id, long size, CancellationToken ct)
    {
        if (!_link.IsConnected)
        {
            return;
        }

        bool ok;
        try
        {
            ok = await _link.MarkDoneAsync(id, size, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            return;
        }
        catch (Exception ex)
        {
            _log?.Invoke("files from PC: done " + Reason(ex));
            return;
        }

        if (ok)
        {
            lock (_gate)
            {
                _donePending.Remove(id);
            }
        }
    }

    private (string? Path, string? Name) MoveIntoPlace(string partPath, string safeName)
    {
        for (var number = 1; number <= 9999; number++)
        {
            var name = number == 1 ? safeName : LimitBytes(Numbered(safeName, number), MaxNameBytes);
            var dest = Path.Combine(_folder, name);
            if (File.Exists(dest) || Directory.Exists(dest))
            {
                continue;
            }

            try
            {
                File.Move(partPath, dest, overwrite: false);
                return (dest, name);
            }
            catch (IOException) when (File.Exists(dest))
            {
                // Somebody took the name in between: try the next one.
            }
        }

        return (null, null);
    }

    private void UpdateProgress(Item item, long received)
    {
        bool raise = false;
        lock (_gate)
        {
            if (item.State != "receiving")
            {
                return;
            }

            if (received < 0)
            {
                received = 0;
            }

            if (item.TotalBytes > 0 && received > item.TotalBytes)
            {
                received = item.TotalBytes;
            }

            item.ReceivedBytes = received;
            var now = Environment.TickCount64;
            if (now - _lastProgressRaiseAt >= (long)ProgressMinInterval.TotalMilliseconds)
            {
                _lastProgressRaiseAt = now;
                raise = true;
            }
        }

        if (raise)
        {
            Raise();
        }
    }

    private void Fail(Item item, string error)
    {
        bool already;
        lock (_gate)
        {
            already = IsTerminal(item.State);
            if (!already)
            {
                item.State = "failed";
                item.Error = error;
                if (error is "noRoom" or "connection")
                {
                    item.RetryOnListChange = true;
                    _noRoom.Add(item.Id);
                }
                else
                {
                    item.Ignored = true;
                    _ignored.Add(item.Id);
                }
            }
        }

        if (already)
        {
            return;
        }

        ScheduleClear();
        Raise();
    }

    /// <summary>The PC or the link went away: the file is still queued on the PC for next time.</summary>
    private void AbortConnection(Item item)
    {
        bool already;
        lock (_gate)
        {
            already = IsTerminal(item.State);
            if (!already)
            {
                item.AbortedByState = true;
                item.State = "failed";
                item.Error = "connection";
            }
        }

        if (already)
        {
            return;
        }

        ScheduleClear();
        Raise();
    }

    private void ScheduleClear()
    {
        if (!AutoClear)
        {
            return;
        }

        var token = _dispose.Token;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(TerminalLinger, token).ConfigureAwait(false);
                bool removed;
                lock (_gate)
                {
                    removed = _items.RemoveAll(item => IsTerminal(item.State) &&
                        Environment.TickCount64 - item.EndedAt >= TerminalLinger.TotalMilliseconds - 50) > 0;
                }

                if (removed)
                {
                    Raise();
                }
            }
            catch (OperationCanceledException)
            {
            }
        });
    }

    private bool EnsureFolder()
    {
        try
        {
            var info = new DirectoryInfo(_folder);
            if (info.Exists)
            {
                return !IsLink(info);
            }

            if (File.Exists(_folder))
            {
                return false;
            }

            Directory.CreateDirectory(_folder);
            info.Refresh();
            return info.Exists && !IsLink(info);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            _log?.Invoke("files from PC: folder " + Reason(ex));
            return false;
        }
    }

    private bool FolderLooksReal()
    {
        try
        {
            var info = new DirectoryInfo(_folder);
            return info.Exists && !IsLink(info);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    private static bool IsLink(DirectoryInfo info)
        => info.LinkTarget is not null ||
           (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
           !info.Attributes.HasFlag(FileAttributes.Directory);

    private bool TrySetQuarantine(string path, string value)
    {
        if (QuarantineWriter is not null)
        {
            try
            {
                return QuarantineWriter("com.apple.quarantine", path);
            }
            catch
            {
                return false;
            }
        }

        if (Quarantine.TrySet(path, value))
        {
            return true;
        }

        try
        {
            var start = new ProcessStartInfo("/usr/bin/xattr")
            {
                UseShellExecute = false,
                RedirectStandardError = true,
                RedirectStandardOutput = true
            };
            start.ArgumentList.Add("-w");
            start.ArgumentList.Add("com.apple.quarantine");
            start.ArgumentList.Add(value);
            start.ArgumentList.Add(path);
            using var process = Process.Start(start);
            if (process is null)
            {
                return false;
            }

            if (!process.WaitForExit(5000))
            {
                try
                {
                    process.Kill();
                }
                catch
                {
                    // It may have just ended.
                }

                return false;
            }

            return process.ExitCode == 0;
        }
        catch (Exception ex)
        {
            if (!_disposeWarned)
            {
                _disposeWarned = true;
                _log?.Invoke("files from PC: xattr " + Reason(ex));
            }

            return false;
        }
    }

    private void RunOpener(string path, bool reveal)
    {
        try
        {
            if (Opener is not null)
            {
                Opener("/usr/bin/open", reveal ? ["-R", path] : [path]);
                return;
            }

            var start = new ProcessStartInfo("/usr/bin/open")
            {
                UseShellExecute = false,
                RedirectStandardError = true,
                RedirectStandardOutput = true
            };
            if (reveal)
            {
                start.ArgumentList.Add("-R");
            }

            start.ArgumentList.Add(path);
            Process.Start(start)?.Dispose();
        }
        catch (Exception ex)
        {
            _log?.Invoke("files from PC: show " + Reason(ex));
        }
    }

    private void Notify(string text)
    {
        try
        {
            Note?.Invoke(text);
        }
        catch
        {
            // A missing stream must never break receiving.
        }
    }

    private void Raise()
    {
        UiFileFetch status;
        lock (_gate)
        {
            status = BuildLocked();
        }

        try
        {
            Changed?.Invoke(this, status);
        }
        catch (Exception ex)
        {
            _log?.Invoke("files from PC: status " + Reason(ex));
        }
    }

    private UiFileFetch BuildLocked()
        => new(_helper, _folderName, _skipped, _items.Select(item => item.ToUi()).ToList());

    private static bool IsTerminal(string state) => state is "done" or "cancelled" or "failed";

    private static bool IsLive(SessionState state)
        => state is SessionState.Ready or SessionState.Connecting or
            SessionState.Streaming or SessionState.KeepAlive;

    private static string DefaultFolder()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (string.IsNullOrEmpty(home))
        {
            home = Environment.GetEnvironmentVariable("HOME") ?? string.Empty;
        }

        return Path.Combine(home, "Downloads", "From PC");
    }

    private static bool MatchesExisting(string path, OutboxFile file)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || info.Length != file.Size)
            {
                return false;
            }

            if (!TryParseModified(file.Modified, out var modified))
            {
                return false;
            }

            // A same-size edit within the same second is still a different file.
            return info.LastWriteTimeUtc == modified;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            return false;
        }
    }

    internal static bool TryParseModified(string? text, out DateTime utc)
    {
        utc = default;
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        if (DateTimeOffset.TryParse(
                text, CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var parsed))
        {
            utc = parsed.UtcDateTime;
            return true;
        }

        if (long.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out var seconds) &&
            seconds > 0)
        {
            try
            {
                utc = DateTimeOffset.FromUnixTimeSeconds(seconds).UtcDateTime;
                return true;
            }
            catch (ArgumentOutOfRangeException)
            {
                return false;
            }
        }

        return false;
    }

    /// <summary>A name that is safe to create in the Mac's folder, even if the PC sent a path.</summary>
    internal static string SafeName(string? raw)
    {
        var name = raw ?? string.Empty;
        var slash = name.LastIndexOfAny(['/', '\\']);
        if (slash >= 0)
        {
            name = name[(slash + 1)..];
        }

        var builder = new StringBuilder(name.Length);
        foreach (var ch in name)
        {
            if (ch == ':' || char.IsControl(ch))
            {
                continue;
            }

            builder.Append(ch);
        }

        name = builder.ToString().Trim(' ');
        name = name.TrimStart('.');
        if (name.Length == 0 || name is "." or "..")
        {
            name = "file";
        }

        name = LimitBytes(name, MaxNameBytes);
        if (name.Length == 0 || name is "." or "..")
        {
            name = "file";
        }

        return name;
    }

    private static string Numbered(string name, int number)
    {
        var dot = name.LastIndexOf('.');
        if (dot > 0)
        {
            return name[..dot] + " (" + number.ToString(CultureInfo.InvariantCulture) + ")" + name[dot..];
        }

        return name + " (" + number.ToString(CultureInfo.InvariantCulture) + ")";
    }

    /// <summary>Keeps at most <paramref name="max"/> UTF-8 bytes, cutting from the front so the ending stays.</summary>
    internal static string LimitBytes(string name, int max)
    {
        if (Encoding.UTF8.GetByteCount(name) <= max)
        {
            return name;
        }

        // Drop whole runes from the front until the rest fits.
        var index = 0;
        var bytes = Encoding.UTF8.GetByteCount(name);
        while (index < name.Length && bytes > max)
        {
            var width = 1;
            if (char.IsHighSurrogate(name[index]) && index + 1 < name.Length && char.IsLowSurrogate(name[index + 1]))
            {
                width = 2;
            }

            bytes -= Encoding.UTF8.GetByteCount(name, index, width);
            index += width;
        }

        return index >= name.Length ? string.Empty : name[index..];
    }

    private static string Short(string name, int max = 34)
    {
        if (name.Length <= max)
        {
            return name;
        }

        var end = max - 1;
        if (char.IsHighSurrogate(name[end - 1]))
        {
            end--;
        }

        return name[..end] + "…";
    }

    private static string Reason(Exception ex) => ex.GetType().Name + " 0x" + ex.HResult.ToString("X8");

    private static void CancelQuietly(CancellationTokenSource source)
    {
        try
        {
            source.Cancel();
        }
        catch (ObjectDisposedException)
        {
        }
    }

    private static void Kick(Timer timer, TimeSpan timeout)
    {
        try
        {
            timer.Change(timeout, Timeout.InfiniteTimeSpan);
        }
        catch (ObjectDisposedException)
        {
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch
        {
            // Cleanup of the temporary file is best effort.
        }
    }

    private sealed class Item
    {
        private string _state = "queued";

        public string Id { get; init; } = string.Empty;
        public string Name { get; set; } = string.Empty;
        public string SafeName { get; set; } = string.Empty;
        public string? Modified { get; set; }
        public long TotalBytes { get; set; }
        public long ReceivedBytes { get; set; }
        public string State
        {
            get => _state;
            set
            {
                _state = value;
                EndedAt = Environment.TickCount64;
            }
        }

        public long EndedAt { get; private set; }
        public string? SavedName { get; set; }
        public string? Error { get; set; }
        public bool CancelRequested { get; set; }
        public bool AbortedByState { get; set; }
        public bool RetryOnListChange { get; set; }
        public bool Ignored { get; set; }
        public CancellationTokenSource Cancel { get; } = new();

        public UiFileFetchItem ToUi()
            => new(Id, Name, TotalBytes, ReceivedBytes, State, SavedName, Error);
    }

    private static class Quarantine
    {
        [DllImport("libc", EntryPoint = "setxattr", SetLastError = true)]
        private static extern int SetXattr(
            string path, string name, byte[] value, nint size, int position, int options);

        public static bool TrySet(string path, string value)
        {
            try
            {
                var bytes = Encoding.UTF8.GetBytes(value);
                return SetXattr(path, "com.apple.quarantine", bytes, bytes.Length, 0, 0) == 0;
            }
            catch
            {
                return false;
            }
        }
    }
}
