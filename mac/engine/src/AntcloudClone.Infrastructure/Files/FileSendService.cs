using AntcloudClone.Core.Models;

namespace AntcloudClone.Infrastructure.Files;

public sealed record UiFileSendItem(
    string Id,
    string Name,
    long TotalBytes,
    long SentBytes,
    string State,
    string? SavedName = null,
    string? Error = null);

public sealed record UiFileSend(string Helper, IReadOnlyList<UiFileSendItem> Items);

/// <summary>
/// Sends dropped files to Downloads\From Mac on the cloud PC through the helper. One
/// file goes at a time; a stalled upload (no progress for a while) is a break.
/// </summary>
public sealed class FileSendService : IDisposable
{
    private readonly IFileLink _link;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private readonly List<Item> _items = new();
    private readonly Queue<Item> _queue = new();
    private readonly CancellationTokenSource _dispose = new();
    private bool _processing;
    private bool _disposed;
    private string _helper = "unknown";
    private SessionState _state = SessionState.LoggedOut;

    public FileSendService(IFileLink link, Action<string>? log = null)
    {
        _link = link ?? throw new ArgumentNullException(nameof(link));
        _log = log;
    }

    /// <summary>Shows short text on top of the stream. Set by the bridge.</summary>
    public Action<string>? Note { get; set; }

    public event EventHandler<UiFileSend>? Changed;

    internal TimeSpan StallTimeout { get; set; } = TimeSpan.FromSeconds(30);
    internal TimeSpan TerminalLinger { get; set; } = TimeSpan.FromSeconds(10);
    internal bool AutoClear { get; set; } = true;

    public UiFileSend Current
    {
        get
        {
            lock (_gate)
            {
                return BuildLocked();
            }
        }
    }

    /// <summary>True while a file waits to go or is going. The turn-off guard looks at this.</summary>
    public bool Busy
    {
        get
        {
            lock (_gate)
            {
                return _items.Any(item => item.State is "queued" or "sending");
            }
        }
    }

    /// <summary>Called with every change of the session.</summary>
    public void OnState(SessionState state)
    {
        List<CancellationTokenSource> cancels = new();
        bool changed = false;
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _state = state;
            if (state is SessionState.Ready or SessionState.Connecting or
                SessionState.Streaming or SessionState.KeepAlive)
            {
                return;
            }

            _helper = "unknown";
            _queue.Clear();
            foreach (var item in _items)
            {
                if (item.State is not ("queued" or "sending"))
                {
                    continue;
                }

                var sending = item.State == "sending";
                item.State = "failed";
                item.Error = sending && EverythingWent(item) ? "unconfirmed" : "connection";
                cancels.Add(item.Cancel);
                changed = true;
            }
        }

        foreach (var cancel in cancels)
        {
            CancelQuietly(cancel);
        }

        if (changed)
        {
            Raise();
            ScheduleClear();
        }
    }

    public UiFileSend Send(IEnumerable<string> paths)
    {
        var list = paths
            .Where(path => !string.IsNullOrWhiteSpace(path))
            .ToList();
        List<Item> added = new();
        List<(Item Item, string Note)> immediate = new();
        bool start = false;
        lock (_gate)
        {
            if (_disposed)
            {
                return BuildLocked();
            }

            // The helper may have been updated since: a new drop asks it again.
            if (list.Count > 0)
            {
                _helper = "unknown";
            }

            var gateError = _state switch
            {
                SessionState.Streaming or SessionState.KeepAlive => null,
                SessionState.Ready or SessionState.Connecting => "notConnected",
                _ => "pcOff"
            };
            var linkUp = _link.IsConnected;
            foreach (var path in list)
            {
                var item = new Item
                {
                    Id = "f-" + Guid.NewGuid().ToString("N")[..10],
                    Name = DisplayName(path),
                    FullPath = path
                };
                _items.Add(item);
                added.Add(item);

                string? error = gateError;
                long length = 0;
                if (error is null)
                {
                    try
                    {
                        if (Directory.Exists(path))
                        {
                            error = "folder";
                        }
                        else if (!File.Exists(path))
                        {
                            error = "notFound";
                        }
                        else
                        {
                            length = new FileInfo(path).Length;
                        }
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
                    {
                        _log?.Invoke("file check: " + Reason(ex));
                        error = "unreadable";
                    }
                }

                if (error is null && !linkUp)
                {
                    error = "notConnected";
                }

                if (error is not null)
                {
                    item.State = "failed";
                    item.Error = error;
                    immediate.Add((item, FailureNote(item.Name, error)));
                    continue;
                }

                item.State = "queued";
                item.TotalBytes = length;
                _queue.Enqueue(item);
            }

            if (_queue.Count > 0 && !_processing)
            {
                _processing = true;
                start = true;
            }
        }

        foreach (var (_, note) in immediate)
        {
            Notify(note);
        }

        if (added.Any(item => IsTerminal(item.State)))
        {
            ScheduleClear();
        }

        if (start)
        {
            _ = Task.Run(ProcessQueueAsync);
        }

        Raise();
        return Current;
    }

    public UiFileSend Cancel(string id)
    {
        Item? cancelled = null;
        bool raise = false;
        lock (_gate)
        {
            var item = _items.FirstOrDefault(i => i.Id == id);
            if (item is null || item.State is not ("queued" or "sending"))
            {
                return BuildLocked();
            }

            item.CancelRequested = true;
            item.State = "cancelled";
            item.Error = "cancelled";
            cancelled = item;
            raise = true;
        }

        if (cancelled is not null)
        {
            CancelQuietly(cancelled.Cancel);
            Notify($"Cancelled {Short(cancelled.Name)}.");
            ScheduleClear();
        }

        if (raise)
        {
            Raise();
        }

        return Current;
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
            _queue.Clear();
            foreach (var item in _items)
            {
                if (item.State is "queued" or "sending")
                {
                    item.State = "failed";
                    item.Error = "connection";
                    cancels.Add(item.Cancel);
                }
            }
        }

        CancelQuietly(_dispose);
        foreach (var cancel in cancels)
        {
            CancelQuietly(cancel);
        }
    }

    private async Task ProcessQueueAsync()
    {
        Item? item = null;
        try
        {
            while (true)
            {
                string helper;
                lock (_gate)
                {
                    if (_queue.Count == 0)
                    {
                        _processing = false;
                        break;
                    }

                    item = _queue.Dequeue();
                    if (item.State != "queued")
                    {
                        continue;
                    }

                    helper = _helper;
                }

                if (helper == "old")
                {
                    Fail(item, "helperOld");
                    continue;
                }

                await ProcessOneAsync(item).ConfigureAwait(false);
            }
        }
        catch (Exception ex)
        {
            _log?.Invoke("file queue stopped: " + Reason(ex));
            if (item is not null)
            {
                Fail(item, "failed");
            }

            bool restart = false;
            lock (_gate)
            {
                _processing = false;
                if (!_disposed && _queue.Count > 0)
                {
                    _processing = true;
                    restart = true;
                }
            }

            if (restart)
            {
                _ = Task.Run(ProcessQueueAsync);
            }
        }
    }

    private async Task ProcessOneAsync(Item item)
    {
        // What goes is the file as it is now, not as it was when it was dropped.
        FileStream stream;
        long length;
        DateTime written;
        try
        {
            stream = new FileStream(
                item.FullPath, FileMode.Open, FileAccess.Read, FileShare.Read,
                32 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
            length = stream.Length;
            written = File.GetLastWriteTimeUtc(item.FullPath);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            _log?.Invoke("file open: " + Reason(ex));
            Fail(item, "unreadable");
            return;
        }

        using (stream)
        {
            bool started;
            lock (_gate)
            {
                started = item.State == "queued" && !_disposed;
                if (started)
                {
                    item.State = "sending";
                    item.TotalBytes = length;
                    item.SentBytes = 0;
                    item.LastPercent = 0;
                }
            }

            if (!started)
            {
                return;
            }

            Notify($"Sending {Short(item.Name)} to your PC, 0%");
            Raise();

            using var transfer = CancellationTokenSource.CreateLinkedTokenSource(
                item.Cancel.Token, _dispose.Token);
            var stalled = 0;
            using var watchdog = new Timer(
                _ =>
                {
                    Interlocked.Exchange(ref stalled, 1);
                    CancelQuietly(transfer);
                },
                null, StallTimeout, Timeout.InfiniteTimeSpan);

            void Kick()
            {
                try
                {
                    watchdog.Change(StallTimeout, Timeout.InfiniteTimeSpan);
                }
                catch (ObjectDisposedException)
                {
                }
            }

            var progress = new InlineProgress(sent =>
            {
                Kick();
                UpdateProgress(item, sent);
            });

            FileUploadResult result;
            try
            {
                result = await _link
                    .UploadAsync(item.Name, stream, item.TotalBytes, progress, transfer.Token)
                    .ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                HandleCancel(item, Volatile.Read(ref stalled) == 1);
                return;
            }
            catch (Exception ex)
            {
                _log?.Invoke("file send: " + Reason(ex));
                if (ChangedSince(item, length, written))
                {
                    Fail(item, "changed");
                    return;
                }

                HandleConnectionFailure(item);
                return;
            }

            switch (result.Outcome)
            {
                case FileUploadOutcome.Sent:
                {
                    var saved = string.IsNullOrWhiteSpace(result.SavedName) ? item.Name : result.SavedName!;
                    if (ChangedSince(item, length, written))
                    {
                        // A copy is on the PC, but it may be incomplete.
                        Fail(item, "changedSaved", saved);
                        break;
                    }

                    bool late;
                    bool cancelled;
                    lock (_gate)
                    {
                        // It arrived, whatever was asked for meanwhile: say so. Only
                        // a session that is over gets no more notes on its stream.
                        late = item.State != "sending";
                        cancelled = item.CancelRequested;
                        item.State = "done";
                        item.SentBytes = item.TotalBytes;
                        item.SavedName = saved;
                        item.Error = null;
                    }

                    if (!late)
                    {
                        Notify(SentNote(item.Name, saved));
                    }
                    else if (cancelled)
                    {
                        Notify($"{Short(item.Name)} had already arrived on your PC.");
                    }

                    ScheduleClear();
                    Raise();
                    break;
                }
                case FileUploadOutcome.HelperOld:
                    lock (_gate)
                    {
                        _helper = "old";
                    }

                    Fail(item, "helperOld");
                    break;
                case FileUploadOutcome.NoRoom:
                    Fail(item, "noRoom");
                    break;
                case FileUploadOutcome.BadName:
                    Fail(item, "badName");
                    break;
                default:
                    lock (_gate)
                    {
                        if (item.State != "sending")
                        {
                            break;
                        }
                    }

                    Fail(item, "failed");
                    break;
            }
        }
    }

    private void HandleCancel(Item item, bool stalled)
    {
        bool disposed;
        bool already;
        string? note = null;
        lock (_gate)
        {
            disposed = _disposed;
            already = item.State != "sending";
            if (!already)
            {
                if (item.CancelRequested)
                {
                    item.State = "cancelled";
                    item.Error = "cancelled";
                }
                else
                {
                    item.State = "failed";
                    item.Error = EverythingWent(item) ? "unconfirmed" : "connection";
                    if (!disposed && stalled)
                    {
                        note = FailureNote(item.Name, item.Error);
                    }
                }
            }
        }

        if (note is not null)
        {
            Notify(note);
        }

        if (!already)
        {
            ScheduleClear();
            Raise();
        }
    }

    private void HandleConnectionFailure(Item item)
    {
        bool already;
        lock (_gate)
        {
            already = item.State != "sending";
            if (!already)
            {
                if (item.CancelRequested)
                {
                    item.State = "cancelled";
                    item.Error = "cancelled";
                }
                else
                {
                    item.State = "failed";
                    item.Error = EverythingWent(item) ? "unconfirmed" : "connection";
                }
            }
        }

        if (already)
        {
            return;
        }

        if (item.Error is "connection" or "unconfirmed" && !_dispose.IsCancellationRequested)
        {
            Notify(FailureNote(item.Name, item.Error));
        }

        ScheduleClear();
        Raise();
    }

    private void Fail(Item item, string error, string? savedName = null)
    {
        lock (_gate)
        {
            if (IsTerminal(item.State))
            {
                return;
            }

            item.State = "failed";
            item.Error = error;
            item.SavedName = savedName;
        }

        Notify(FailureNote(item.Name, error));
        ScheduleClear();
        Raise();
    }

    private void UpdateProgress(Item item, long sent)
    {
        string? note = null;
        bool raise = false;
        lock (_gate)
        {
            if (item.State != "sending")
            {
                return;
            }

            if (sent < 0)
            {
                sent = 0;
            }

            if (item.TotalBytes > 0 && sent > item.TotalBytes)
            {
                sent = item.TotalBytes;
            }

            item.SentBytes = sent;
            var percent = item.TotalBytes > 0
                ? (int)Math.Min(100, sent * 100 / item.TotalBytes)
                : 100;
            if (percent > item.LastPercent)
            {
                item.LastPercent = percent;
                note = $"Sending {Short(item.Name)} to your PC, {percent}%";
                raise = true;
            }
        }

        if (note is not null)
        {
            Notify(note);
        }

        if (raise)
        {
            Raise();
        }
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
                    // Each result stays its own ten seconds.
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

    private static bool IsTerminal(string state) => state is "done" or "cancelled" or "failed";

    private static string DisplayName(string path)
    {
        var trimmed = path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        var name = Path.GetFileName(trimmed);
        return name;
    }

    private static string Short(string name, int max = 34)
    {
        if (name.Length <= max) return name;
        var end = max - 1;
        if (char.IsHighSurrogate(name[end - 1])) end--;
        return name[..end] + "…";
    }

    private static string SentNote(string name, string saved)
        => string.Equals(name, saved, StringComparison.Ordinal)
            ? $"Sent {Short(name)} to Downloads\\From Mac"
            : $"Sent {Short(name)} as {Short(saved, 24)} to Downloads\\From Mac";

    private static string FailureNote(string name, string error)
    {
        var reason = error switch
        {
            "folder" => "folders can't be sent. Zip it first.",
            "notFound" => "the file was not found.",
            "unreadable" => "the file cannot be read.",
            "notConnected" => "your PC is not connected yet.",
            "pcOff" => "your PC is off. Start it and its stream first.",
            "helperOld" => "the helper on your PC needs an update.",
            "noRoom" => "there isn't enough room on your PC.",
            "badName" => "the name cannot be used on a PC.",
            "connection" => "the connection stopped.",
            "unconfirmed" => "the connection stopped at the end. Look in Downloads\\From Mac before you send it again.",
            "changedSaved" => "it changed while it was being sent. The copy on your PC may be incomplete. Send it again.",
            "changed" => "it changed while it was being sent. Send it again.",
            _ => "the file was not sent. Try again."
        };
        return $"{Short(name, 24)} not sent: {reason}";
    }

    private void Notify(string text)
    {
        try
        {
            Note?.Invoke(text);
        }
        catch
        {
            // A missing stream must never break sending.
        }
    }

    private void Raise()
    {
        UiFileSend status;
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
            // A listener's mistake must not leave a file "sending" for good.
            _log?.Invoke("file status: " + Reason(ex));
        }
    }

    /// <summary>What went wrong for the log, without the file's name or folder.</summary>
    private static string Reason(Exception ex) => ex.GetType().Name + " 0x" + ex.HResult.ToString("X8");

    /// <summary>Everything went out, only the answer is missing: it may well be there.</summary>
    private static bool EverythingWent(Item item) => item.TotalBytes > 0 && item.SentBytes >= item.TotalBytes;

    private static bool ChangedSince(Item item, long length, DateTime written)
    {
        try
        {
            // A dropped picture can come from a folder that is cleared right after.
            var now = new FileInfo(item.FullPath);
            return now.Exists && (now.Length != length || now.LastWriteTimeUtc != written);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            return false;
        }
    }

    private UiFileSend BuildLocked()
        => new(_helper, _items.Select(item => item.ToUi()).ToList());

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

    private sealed class Item
    {
        private string _state = "queued";

        public string Id { get; init; } = string.Empty;
        public string Name { get; init; } = string.Empty;
        public string FullPath { get; init; } = string.Empty;
        public long TotalBytes { get; set; }
        public long SentBytes { get; set; }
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
        public int LastPercent { get; set; }
        public bool CancelRequested { get; set; }
        public CancellationTokenSource Cancel { get; } = new();

        public UiFileSendItem ToUi()
            => new(Id, Name, TotalBytes, SentBytes, State, SavedName, Error);
    }

    private sealed class InlineProgress(Action<long> report) : IProgress<long>
    {
        public void Report(long value) => report(value);
    }
}
