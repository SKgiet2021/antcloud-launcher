using System.Collections.Concurrent;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Files;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Integration.Tests;

public sealed class FileFetchTests : IDisposable
{
    private readonly string _directory =
        Path.Combine(Path.GetTempPath(), "nova-fetch-" + Guid.NewGuid().ToString("N"));
    private readonly string _folder;

    public FileFetchTests()
    {
        Directory.CreateDirectory(_directory);
        _folder = Path.Combine(_directory, "From PC");
    }

    public void Dispose()
    {
        if (Directory.Exists(_directory))
        {
            Directory.Delete(_directory, recursive: true);
        }
    }

    private sealed class FakeOutbox : IOutboxLink
    {
        private readonly object _lock = new();
        private readonly SemaphoreSlim _signal = new(0);
        private readonly Dictionary<string, byte[]> _contents = new();

        public bool IsConnected { get; set; } = true;
        public OutboxListStatus Status { get; set; } = OutboxListStatus.Ok;
        public string Token { get; set; } = "t1";
        public string Folder { get; set; } = "To Mac";
        public int Skipped { get; set; }
        public List<OutboxFile> Files { get; } = new();
        public List<string?> ListSince { get; } = new();
        public List<long> OpenOffsets { get; } = new();
        public List<(string Id, long Size)> DoneCalls { get; } = new();
        public int ListCalls;
        public Func<string?, CancellationToken, Task<OutboxListResult>>? OnList { get; set; }
        public Func<string, long, CancellationToken, Task<OutboxReadResult>>? OnOpen { get; set; }
        public Func<string, long, CancellationToken, Task<bool>>? OnDone { get; set; }

        public void AddFile(string id, string name, byte[] content, string? modified = null)
        {
            lock (_lock)
            {
                _contents[id] = content;
                Files.RemoveAll(f => f.Id == id);
                Files.Add(new OutboxFile(id, name, content.Length, modified));
            }
        }

        public void RemoveFile(string id)
        {
            lock (_lock)
            {
                Files.RemoveAll(f => f.Id == id);
            }
        }

        public byte[] Content(string id)
        {
            lock (_lock)
            {
                return _contents[id];
            }
        }

        public void Signal()
        {
            try
            {
                _signal.Release();
            }
            catch (SemaphoreFullException)
            {
            }
        }

        public async Task<OutboxListResult> ListAsync(string? since, TimeSpan wait, CancellationToken ct)
        {
            Interlocked.Increment(ref ListCalls);
            lock (_lock)
            {
                ListSince.Add(since);
            }

            if (OnList is not null)
            {
                return await OnList(since, ct);
            }

            await _signal.WaitAsync(ct);
            lock (_lock)
            {
                if (Status != OutboxListStatus.Ok)
                {
                    return new OutboxListResult(Status);
                }

                return new OutboxListResult(
                    OutboxListStatus.Ok, new OutboxListing(Token, Folder, Skipped, Files.ToArray()));
            }
        }

        public async Task<OutboxReadResult> OpenAsync(string id, long offset, CancellationToken ct)
        {
            lock (_lock)
            {
                OpenOffsets.Add(offset);
            }

            if (OnOpen is not null)
            {
                return await OnOpen(id, offset, ct);
            }

            var data = Content(id);
            var slice = offset >= data.Length ? [] : data[(int)offset..];
            return new OutboxReadResult(
                OutboxReadStatus.Ok, new MemoryStream(slice), slice.Length, offset > 0);
        }

        public async Task<bool> MarkDoneAsync(string id, long size, CancellationToken ct)
        {
            lock (_lock)
            {
                DoneCalls.Add((id, size));
            }

            if (OnDone is not null)
            {
                return await OnDone(id, size, ct);
            }

            RemoveFile(id);
            return true;
        }
    }

    private sealed class BlockingStream : Stream
    {
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
        {
            await Task.Delay(Timeout.Infinite, ct);
            return 0;
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private sealed class DropStream(byte[] data, int give) : Stream
    {
        private int _position;

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => data.Length;
        public override long Position
        {
            get => _position;
            set => throw new NotSupportedException();
        }

        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
        {
            if (_position >= give)
            {
                throw new IOException("connection dropped");
            }

            var take = Math.Min(Math.Min(buffer.Length, give - _position), data.Length - _position);
            data.AsSpan(_position, take).CopyTo(buffer.Span);
            _position += take;
            return new ValueTask<int>(take);
        }
    }

    private sealed class StallAfterStream(byte[] data, int give) : Stream
    {
        private int _position;

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => data.Length;
        public override long Position
        {
            get => _position;
            set => throw new NotSupportedException();
        }

        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
        {
            if (_position >= give)
            {
                await Task.Delay(Timeout.Infinite, ct);
            }

            var take = Math.Min(Math.Min(buffer.Length, give - _position), data.Length - _position);
            data.AsSpan(_position, take).CopyTo(buffer.Span);
            _position += take;
            return take;
        }
    }

    private static async Task Until(Func<bool> condition, int milliseconds = 3000)
    {
        var deadline = DateTime.UtcNow.AddMilliseconds(milliseconds);
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "Timed out waiting.");
            await Task.Delay(5);
        }
    }

    private FileFetchService Create(FakeOutbox link, Action<string>? note = null, Action<string>? log = null)
        => new(link, log ?? (_ => { }), _folder)
        {
            Note = note,
            AutoClear = false,
            BreakPause = TimeSpan.Zero,
            RetryDelays = [TimeSpan.FromMilliseconds(20)],
            ScanInterval = TimeSpan.FromMilliseconds(10),
            LongPollWait = TimeSpan.FromMilliseconds(50),
            DoneRetryDelay = TimeSpan.FromMilliseconds(15)
        };

    private static byte[] Bytes(string text) => Encoding.UTF8.GetBytes(text);

    private static string? ReadXattr(string path)
    {
        var buffer = new byte[512];
        var size = GetXattr(path, "com.apple.quarantine", buffer, buffer.Length, 0, 0);
        return size <= 0 ? null : Encoding.UTF8.GetString(buffer, 0, (int)size);
    }

    [DllImport("libc", EntryPoint = "getxattr", SetLastError = true)]
    private static extern nint GetXattr(string path, string name, byte[] value, nint size, int position, int options);

    [Fact]
    public async Task Happy_way_saves_the_file_with_quarantine_and_says_so()
    {
        var link = new FakeOutbox();
        var content = Bytes("hello from the PC");
        link.AddFile("f1", "report.pdf", content, "2026-01-02T03:04:05Z");
        var notes = new ConcurrentQueue<string>();
        var events = 0;
        using var service = Create(link, notes.Enqueue);
        service.Changed += (_, _) => Interlocked.Increment(ref events);

        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");

        var item = service.Current.Items[0];
        Assert.Equal("report.pdf", item.SavedName);
        Assert.Equal((long)content.Length, item.TotalBytes);
        Assert.Equal((long)content.Length, item.ReceivedBytes);
        Assert.Null(item.Error);
        Assert.Equal("ok", service.Current.Helper);
        Assert.Equal("To Mac", service.Current.Folder);
        Assert.False(service.Busy);

        var saved = Path.Combine(_folder, "report.pdf");
        Assert.True(File.Exists(saved));
        Assert.True(content.SequenceEqual(File.ReadAllBytes(saved)));
        Assert.Empty(Directory.GetFiles(_folder, ".antcloud-*.part"));
        Assert.Single(link.DoneCalls);
        Assert.Equal(("f1", (long)content.Length), link.DoneCalls[0]);
        Assert.Contains("report.pdf is on your Mac", notes);
        Assert.True(events >= 2);
        Assert.Equal(new DateTime(2026, 1, 2, 3, 4, 5, DateTimeKind.Utc), File.GetLastWriteTimeUtc(saved));

        var quarantine = ReadXattr(saved);
        Assert.NotNull(quarantine);
        Assert.StartsWith("0081;", quarantine);
        Assert.EndsWith(";Antcloud;", quarantine);
    }

    [Fact]
    public async Task A_broken_transfer_resumes_with_Range_where_it_stopped()
    {
        var link = new FakeOutbox();
        var content = Bytes("0123456789abcdef");
        link.AddFile("f1", "big.bin", content);
        link.OnOpen = (id, offset, ct) =>
        {
            if (offset == 0)
            {
                return Task.FromResult(new OutboxReadResult(
                    OutboxReadStatus.Ok, new DropStream(content, 5), null, false));
            }

            var slice = content[(int)offset..];
            return Task.FromResult(new OutboxReadResult(
                OutboxReadStatus.Ok, new MemoryStream(slice), slice.Length, true));
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");

        Assert.Equal(new long[] { 0L, 5L }, link.OpenOffsets);
        Assert.True(content.SequenceEqual(File.ReadAllBytes(Path.Combine(_folder, "big.bin"))));
        Assert.Single(link.DoneCalls);
    }

    [Fact]
    public async Task A_stalled_transfer_is_a_break_and_goes_on_with_Range()
    {
        var link = new FakeOutbox();
        var content = Bytes("0123456789");
        link.AddFile("f1", "stall.bin", content);
        link.OnOpen = (id, offset, ct) =>
        {
            if (offset == 0)
            {
                return Task.FromResult(new OutboxReadResult(
                    OutboxReadStatus.Ok, new StallAfterStream(content, 4), null, false));
            }

            var slice = content[(int)offset..];
            return Task.FromResult(new OutboxReadResult(
                OutboxReadStatus.Ok, new MemoryStream(slice), slice.Length, true));
        };
        using var service = Create(link);
        service.StallTimeout = TimeSpan.FromMilliseconds(60);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");

        Assert.Equal(new long[] { 0L, 4L }, link.OpenOffsets);
        Assert.True(content.SequenceEqual(File.ReadAllBytes(Path.Combine(_folder, "stall.bin"))));
    }

    [Fact]
    public async Task Length_must_match_exactly_or_the_file_fails_after_five_Range_tries()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "short.bin", Bytes("0123456789"));
        link.OnOpen = (id, offset, ct) =>
        {
            // Always hands back three bytes, whatever Range asks for.
            var three = Bytes("abc");
            return Task.FromResult(new OutboxReadResult(
                OutboxReadStatus.Ok, new MemoryStream(three), null, offset > 0));
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "failed");

        var item = service.Current.Items[0];
        Assert.Equal("connection", item.Error);
        Assert.Equal(6, link.OpenOffsets.Count);
        Assert.Empty(link.DoneCalls);
        Assert.Empty(Directory.GetFiles(_folder, ".antcloud-*.part"));
        Assert.Empty(Directory.GetFiles(_folder));
    }

    [Fact]
    public async Task A_changed_file_fails_with_changed_and_is_not_saved()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "changing.bin", Bytes("0123456789"));
        link.OnOpen = (id, offset, ct) =>
            Task.FromResult(new OutboxReadResult(OutboxReadStatus.Changed));
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "failed");

        Assert.Equal("changed", service.Current.Items[0].Error);
        Assert.Empty(link.DoneCalls);
        Assert.Empty(Directory.GetFiles(_folder));
    }

    [Fact]
    public async Task A_gone_file_fails_with_gone()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "gone.bin", Bytes("abc"));
        link.OnOpen = (id, offset, ct) =>
            Task.FromResult(new OutboxReadResult(OutboxReadStatus.Gone));
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "failed");

        Assert.Equal("gone", service.Current.Items[0].Error);
        Assert.Empty(link.DoneCalls);
    }

    [Theory]
    [InlineData("../../etc/passwd", "passwd")]
    [InlineData("C:\\Users\\me\\report.pdf", "report.pdf")]
    [InlineData("a/b.txt", "b.txt")]
    [InlineData("bad:name.txt", "badname.txt")]
    [InlineData("line\nbreak.txt", "linebreak.txt")]
    [InlineData(".hidden", "hidden")]
    [InlineData("...", "file")]
    [InlineData("..", "file")]
    [InlineData("", "file")]
    [InlineData("   ", "file")]
    [InlineData("readme", "readme")]
    public void Name_safety_table(string input, string expected)
    {
        Assert.Equal(expected, FileFetchService.SafeName(input));
    }

    [Fact]
    public void A_very_long_name_is_cut_to_200_bytes_and_keeps_its_ending()
    {
        var safe = FileFetchService.SafeName(new string('a', 300) + ".pdf");
        Assert.True(Encoding.UTF8.GetByteCount(safe) <= 200);
        Assert.EndsWith(".pdf", safe);
        Assert.DoesNotContain("/", safe);
        Assert.DoesNotContain(":", safe);
        Assert.False(safe.StartsWith('.'));

        var emoji = FileFetchService.SafeName(new string('x', 10) + string.Concat(Enumerable.Repeat("😀", 80)) + ".txt");
        Assert.True(Encoding.UTF8.GetByteCount(emoji) <= 200);
        Assert.EndsWith(".txt", emoji);
    }

    [Fact]
    public async Task A_path_from_the_PC_is_saved_as_its_last_part_inside_the_folder()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "../../evil.txt", Bytes("safe?"));
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");

        Assert.Equal("evil.txt", service.Current.Items[0].SavedName);
        Assert.True(File.Exists(Path.Combine(_folder, "evil.txt")));
        Assert.False(File.Exists(Path.Combine(_directory, "evil.txt")));
    }

    [Fact]
    public async Task A_same_size_edit_in_the_same_second_is_received_before_archiving()
    {
        Directory.CreateDirectory(_folder);
        var original = Path.Combine(_folder, "report.txt");
        File.WriteAllText(original, "one");
        File.SetLastWriteTimeUtc(original, new DateTime(2026, 2, 3, 4, 5, 6, DateTimeKind.Utc));
        var link = new FakeOutbox();
        link.AddFile("f2", "report.txt", Bytes("two"), "2026-02-03T04:05:06.1234567Z");
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => link.DoneCalls.Count > 0);

        Assert.Single(link.OpenOffsets);
        Assert.Equal("one", File.ReadAllText(original));
        Assert.Equal("two", File.ReadAllText(Path.Combine(_folder, "report (2).txt")));
    }

    [Fact]
    public async Task A_file_already_saved_is_not_fetched_again_after_a_restart_and_done_is_called_again()
    {
        Directory.CreateDirectory(_folder);
        var content = Bytes("already here");
        var saved = Path.Combine(_folder, "report.pdf");
        File.WriteAllBytes(saved, content);
        File.SetLastWriteTimeUtc(saved, new DateTime(2026, 2, 3, 4, 5, 6, DateTimeKind.Utc));

        var link = new FakeOutbox();
        link.AddFile("f1", "report.pdf", content, "2026-02-03T04:05:06Z");
        var doneCalls = 0;
        link.OnDone = (id, size, ct) =>
        {
            var n = Interlocked.Increment(ref doneCalls);
            if (n == 1)
            {
                return Task.FromResult(false);
            }

            link.RemoveFile(id);
            return Task.FromResult(true);
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");
        await Until(() => link.DoneCalls.Count >= 2);

        Assert.Equal(("f1", (long)content.Length), link.DoneCalls[^1]);
        Assert.Empty(link.OpenOffsets);
        Assert.Equal("done", service.Current.Items[0].State);
        Assert.Equal("report.pdf", service.Current.Items[0].SavedName);
        Assert.True(content.SequenceEqual(File.ReadAllBytes(saved)));
    }

    [Fact]
    public async Task A_failed_done_call_is_retried_without_receiving_the_file_twice()
    {
        var link = new FakeOutbox();
        var content = Bytes("once only");
        link.AddFile("f1", "once.txt", content);
        var calls = 0;
        link.OnDone = (id, size, ct) =>
        {
            var n = Interlocked.Increment(ref calls);
            if (n == 1)
            {
                return Task.FromResult(false);
            }

            link.RemoveFile(id);
            return Task.FromResult(true);
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");
        await Until(() => link.DoneCalls.Count >= 2);

        Assert.Single(link.OpenOffsets);
        Assert.Equal(2, link.DoneCalls.Count);
        Assert.Equal((long)content.Length, link.DoneCalls[1].Size);
        Assert.True(content.SequenceEqual(File.ReadAllBytes(Path.Combine(_folder, "once.txt"))));
    }

    [Fact]
    public async Task Quarantine_is_logged_once_when_it_cannot_be_set_and_the_file_still_arrives()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "a.txt", Bytes("one"));
        link.AddFile("f2", "b.txt", Bytes("two"));
        var logs = new ConcurrentQueue<string>();
        using var service = Create(link, log: logs.Enqueue);
        service.QuarantineWriter = (_, _) => false;
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 2 &&
                          service.Current.Items.All(i => i.State == "done"));

        Assert.True(File.Exists(Path.Combine(_folder, "a.txt")));
        Assert.True(File.Exists(Path.Combine(_folder, "b.txt")));
        Assert.Equal(1, logs.Count(line => line.Contains("quarantine could not be set")));
    }

    [Fact]
    public async Task A_taken_name_gets_a_number_before_its_ending()
    {
        Directory.CreateDirectory(_folder);
        File.WriteAllText(Path.Combine(_folder, "report.pdf"), "old");
        var link = new FakeOutbox();
        var content = Bytes("new");
        link.AddFile("f1", "report.pdf", content, "2026-05-06T07:08:09Z");
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");

        Assert.Equal("report (2).pdf", service.Current.Items[0].SavedName);
        Assert.Equal("old", File.ReadAllText(Path.Combine(_folder, "report.pdf")));
        Assert.True(content.SequenceEqual(File.ReadAllBytes(Path.Combine(_folder, "report (2).pdf"))));
    }

    [Fact]
    public async Task A_symlink_folder_is_refused()
    {
        var real = Path.Combine(_directory, "real");
        Directory.CreateDirectory(real);
        Directory.CreateSymbolicLink(_folder, real);
        var link = new FakeOutbox();
        link.AddFile("f1", "a.txt", Bytes("abc"));
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "failed");

        Assert.Equal("unwritable", service.Current.Items[0].Error);
        Assert.Empty(Directory.GetFiles(real));
        Assert.Empty(link.OpenOffsets);
        Assert.Empty(link.DoneCalls);
    }

    [Fact]
    public async Task Not_enough_room_waits_for_the_list_to_change_or_retry()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "a.bin", Bytes("123456"));
        long free = 100;
        using var service = Create(link);
        service.FreeBytes = _ => Volatile.Read(ref free);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "failed");
        Assert.Equal("noRoom", service.Current.Items[0].Error);
        Assert.Empty(link.OpenOffsets);

        Volatile.Write(ref free, 10L << 30);
        link.Signal();
        await Task.Delay(60);
        Assert.Empty(link.OpenOffsets);

        link.AddFile("f2", "b.bin", Bytes("654321"));
        link.Signal();
        await Until(() => service.Current.Items.All(i => i.State == "done"));
        Assert.Contains(0L, link.OpenOffsets);
    }

    [Fact]
    public async Task Reconnect_retries_an_unchanged_file_after_range_retries_ran_out()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "back.txt", Bytes("back"));
        link.OnOpen = (_, _, _) => Task.FromResult(new OutboxReadResult(OutboxReadStatus.Failed));
        using var service = Create(link);
        service.OnState(SessionState.KeepAlive);
        link.Signal();
        await Until(() => service.Current.Items.FirstOrDefault()?.Error == "connection");
        Assert.False(service.Busy);

        link.IsConnected = false;
        link.Signal(); // End any outstanding long poll.
        await Until(() => service.Current.Helper == "unknown");
        link.OnOpen = null;
        link.IsConnected = true;
        link.Signal();
        await Until(() => service.Current.Items.FirstOrDefault()?.State == "done");
        Assert.Equal("back", File.ReadAllText(Path.Combine(_folder, "back.txt")));
    }

    [Fact]
    public async Task Old_helper_is_asked_again_on_reconnect()
    {
        var link = new FakeOutbox
        {
            OnList = (_, _) => Task.FromResult(new OutboxListResult(OutboxListStatus.HelperOld))
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        await Until(() => service.Current.Helper == "old");
        await Task.Delay(100);
        Assert.Equal(1, link.ListCalls);

        link.IsConnected = false;
        await Until(() => service.Current.Helper == "unknown");
        link.IsConnected = true;
        await Until(() => link.ListCalls >= 2);
        await Until(() => service.Current.Helper == "old");
        var afterReconnect = link.ListCalls;
        await Task.Delay(80);
        Assert.Equal(afterReconnect, link.ListCalls);
    }

    [Fact]
    public async Task Old_helper_is_asked_again_every_five_minutes()
    {
        var link = new FakeOutbox
        {
            OnList = (_, _) => Task.FromResult(new OutboxListResult(OutboxListStatus.HelperOld))
        };
        using var service = Create(link);
        service.OldRetry = TimeSpan.FromMilliseconds(80);
        service.OnState(SessionState.Streaming);
        await Until(() => link.ListCalls >= 2);
        Assert.Equal("old", service.Current.Helper);
    }

    [Fact]
    public async Task List_errors_wait_5_10_20_30_seconds_between_tries()
    {
        var link = new FakeOutbox();
        var calls = 0;
        link.OnList = (_, _) =>
        {
            Interlocked.Increment(ref calls);
            throw new IOException("no answer");
        };
        using var service = Create(link);
        service.RetryDelays =
        [
            TimeSpan.FromMilliseconds(20), TimeSpan.FromMilliseconds(40),
            TimeSpan.FromMilliseconds(80), TimeSpan.FromMilliseconds(160)
        ];
        service.OnState(SessionState.Streaming);
        await Until(() => calls >= 4, 2000);
        Assert.True(calls >= 4);
    }

    [Fact]
    public async Task A_lost_link_releases_the_queue_until_the_PC_returns()
    {
        var link = new FakeOutbox();
        link.AddFile("a", "a.txt", Bytes("one"));
        link.AddFile("b", "b.txt", Bytes("two"));
        link.OnOpen = (_, _, _) =>
        {
            link.IsConnected = false;
            return Task.FromResult(new OutboxReadResult(OutboxReadStatus.Failed));
        };
        using var service = Create(link);
        service.OnState(SessionState.KeepAlive);
        link.Signal();
        await Until(() => service.Current.Items.Count == 2 && !service.Busy);
        Assert.Single(link.OpenOffsets);
        Assert.All(service.Current.Items, item => Assert.Equal("connection", item.Error));

        link.OnOpen = null;
        link.IsConnected = true;
        link.Signal();
        await Until(() => service.Current.Items.All(i => i.State == "done"));
        Assert.Equal("one", File.ReadAllText(Path.Combine(_folder, "a.txt")));
        Assert.Equal("two", File.ReadAllText(Path.Combine(_folder, "b.txt")));
    }

    [Fact]
    public async Task Turning_the_PC_off_stops_at_once_and_fails_active_items()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "a.bin", Bytes("abcdef"));
        link.AddFile("f2", "b.bin", Bytes("ghijkl"));
        link.OnOpen = (id, offset, ct) => Task.FromResult(new OutboxReadResult(
            OutboxReadStatus.Ok, new BlockingStream(), null, offset > 0));
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Any(i => i.State == "receiving"));

        var listCalls = link.ListCalls;
        service.OnState(SessionState.Idle);
        await Until(() => service.Current.Items.All(i => i.State == "failed"));
        Assert.All(service.Current.Items, item => Assert.Equal("connection", item.Error));
        Assert.Equal("unknown", service.Current.Helper);
        await Task.Delay(80);
        Assert.Equal(listCalls, link.ListCalls);
        Assert.Single(link.OpenOffsets);
        Assert.Empty(link.DoneCalls);
        Assert.False(service.Busy);
        Assert.Empty(Directory.GetFiles(_folder, ".antcloud-*.part"));
    }

    [Fact]
    public async Task Retry_while_receiving_is_off_does_not_hold_the_PC_on()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "a.txt", Bytes("abc"));
        using var service = Create(link);
        service.FreeBytes = _ => 0;
        service.OnState(SessionState.KeepAlive);
        link.Signal();
        await Until(() => service.Current.Items.Any(i => i.Error == "noRoom"));

        service.SetEnabled(false);
        Assert.Equal("failed", Assert.Single(service.Retry("f1").Items).State);
        Assert.False(service.Busy);
        service.OnState(SessionState.Idle);
        service.SetEnabled(true);
        Assert.Equal("failed", Assert.Single(service.Retry("f1").Items).State);
        Assert.False(service.Busy);
    }

    [Fact]
    public async Task Off_switch_asks_for_nothing_until_turned_on()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "a.txt", Bytes("abc"));
        using var service = Create(link);
        service.SetEnabled(false);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Task.Delay(80);
        Assert.Equal(0, link.ListCalls);
        Assert.Empty(link.OpenOffsets);

        service.SetEnabled(true);
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");
        Assert.True(link.ListCalls >= 1);
    }

    [Fact]
    public async Task Disabled_before_any_session_asks_for_nothing()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "a.txt", Bytes("abc"));
        using var service = Create(link);
        service.SetEnabled(false);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Task.Delay(60);
        Assert.Equal(0, link.ListCalls);
    }

    [Fact]
    public void FilesFromPc_setting_defaults_to_true_and_is_kept_over_the_store()
    {
        var path = Path.Combine(_directory, "settings.json");
        var store = new HostSettingsStore(path);
        Assert.True(store.Current.FilesFromPc);

        store.ApplyPatch(JsonSerializer.SerializeToElement(new { filesFromPc = false }));
        Assert.False(store.Current.FilesFromPc);
        Assert.False(new HostSettingsStore(path).Current.FilesFromPc);

        store.ApplyPatch(JsonSerializer.SerializeToElement(new { filesFromPc = true }));
        Assert.True(store.Current.FilesFromPc);
    }

    [Fact]
    public async Task Late_failure_from_a_stopped_receive_cannot_fail_its_retry()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "test.txt", Bytes("file"));
        using var service = Create(link);
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var late = new TaskCompletionSource<OutboxReadResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        link.OnOpen = (_, _, _) =>
        {
            started.TrySetResult();
            return late.Task;
        };
        service.OnState(SessionState.Streaming);
        link.Signal();
        await started.Task.WaitAsync(TimeSpan.FromSeconds(3));
        service.Cancel("f1");
        link.OnOpen = null;
        service.Retry("f1");
        late.SetResult(new OutboxReadResult(OutboxReadStatus.Gone));
        await Until(() => !service.Busy);
        Assert.Equal("done", Assert.Single(service.Current.Items).State);
        Assert.Equal(2, link.OpenOffsets.Count);
    }

    [Fact]
    public async Task Cancel_during_quarantine_leaves_the_file_on_the_PC_and_retry_starts_fresh()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "first.txt", Bytes("first"));
        link.AddFile("f2", "next.txt", Bytes("next"));
        using var service = Create(link);
        var calls = 0;
        service.QuarantineWriter = (_, _) =>
        {
            if (++calls == 1) service.Cancel("f1");
            return true;
        };
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => link.DoneCalls.Count > 0 && link.DoneCalls[^1].Id == "f2");
        Assert.Equal("cancelled", service.Current.Items.Single(i => i.Id == "f1").State);
        Assert.False(File.Exists(Path.Combine(_folder, "first.txt")));
        Assert.DoesNotContain(link.DoneCalls, call => call.Id == "f1");
        service.Retry("f1");
        await Until(() => service.Current.Items.All(i => i.State == "done"));
        Assert.Equal(3, link.OpenOffsets.Count);
    }

    [Fact]
    public async Task Cancel_leaves_the_file_on_the_PC_and_retry_fetches_it()
    {
        var link = new FakeOutbox();
        var content = Bytes("wait for me");
        link.AddFile("f1", "later.bin", content);
        var opens = 0;
        link.OnOpen = (id, offset, ct) =>
        {
            var n = Interlocked.Increment(ref opens);
            if (n == 1)
            {
                return Task.FromResult(new OutboxReadResult(
                    OutboxReadStatus.Ok, new BlockingStream(), null, false));
            }

            return Task.FromResult(new OutboxReadResult(
                OutboxReadStatus.Ok, new MemoryStream(content), content.Length, false));
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "receiving");
        Assert.True(service.Busy);

        var cancelled = service.Cancel("f1");
        Assert.Equal("cancelled", cancelled.Items[0].State);
        Assert.Null(cancelled.Items[0].Error);
        await Until(() => !service.Busy);

        link.Signal();
        await Task.Delay(60);
        Assert.Equal(1, opens);
        Assert.Equal("cancelled", service.Current.Items[0].State);
        Assert.Empty(link.DoneCalls);
        Assert.Empty(Directory.GetFiles(_folder));

        service.Retry("f1");
        await Until(() => service.Current.Items[0].State == "done");
        Assert.Equal(2, opens);
        Assert.Single(link.DoneCalls);
        Assert.True(content.SequenceEqual(File.ReadAllBytes(Path.Combine(_folder, "later.bin"))));
    }

    [Fact]
    public async Task Show_opens_only_paths_this_service_saved_or_the_folder()
    {
        var link = new FakeOutbox();
        link.AddFile("f1", "shown.txt", Bytes("abc"));
        var opened = new ConcurrentQueue<(string Program, string[] Args)>();
        using var service = Create(link);
        service.Opener = (program, args) => opened.Enqueue((program, args));
        service.OnState(SessionState.Streaming);
        link.Signal();
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");

        service.Show("f1");
        service.Show(null);
        service.Show("not-ours");

        var calls = opened.ToArray();
        Assert.Equal(2, calls.Length);
        Assert.Equal("/usr/bin/open", calls[0].Program);
        Assert.Equal("-R|" + Path.Combine(_folder, "shown.txt"), string.Join("|", calls[0].Args));
        Assert.Equal(_folder, string.Join("|", calls[1].Args));
    }

    [Fact]
    public async Task Http_link_follows_the_outbox_contract()
    {
        var handler = new OutboxHandler();
        var link = new HttpOutboxLink(
            () => new AntcloudLinkStatus(AntcloudLinkStatus.Connected, null), handler);

        var answer = await link.ListAsync("tok en", TimeSpan.FromSeconds(25), CancellationToken.None);
        Assert.Equal(OutboxListStatus.Ok, answer.Status);
        Assert.NotNull(answer.Listing);
        Assert.Equal("next", answer.Listing!.Token);
        Assert.Equal("To Mac", answer.Listing.Folder);
        Assert.Equal(2, answer.Listing.Skipped);
        var file = Assert.Single(answer.Listing.Files);
        Assert.Equal(("f1", "report.pdf", 1234L, "2026-01-01T00:00:00Z"), (file.Id, file.Name, file.Size, file.Modified));
        Assert.Contains("wait=25", handler.LastUri!.Query);
        Assert.Contains("since=tok%20en", handler.LastUri.Query);
        Assert.Equal("1", handler.LastHeader);

        var read = await link.OpenAsync("f 1", 10, CancellationToken.None);
        Assert.Equal(OutboxReadStatus.Ok, read.Status);
        Assert.True(read.Resumed);
        Assert.Equal("bytes=10-", handler.LastRange);
        read.Content!.Dispose();

        handler.NextStatus = HttpStatusCode.Conflict;
        Assert.Equal(OutboxReadStatus.Changed, (await link.OpenAsync("f1", 0, CancellationToken.None)).Status);
        handler.NextStatus = HttpStatusCode.NotFound;
        Assert.Equal(OutboxReadStatus.Gone, (await link.OpenAsync("f1", 0, CancellationToken.None)).Status);
        handler.NextStatus = HttpStatusCode.NotFound;
        Assert.Equal(OutboxListStatus.HelperOld,
            (await link.ListAsync(null, TimeSpan.FromSeconds(1), CancellationToken.None)).Status);

        handler.NextStatus = HttpStatusCode.OK;
        Assert.True(await link.MarkDoneAsync("f 1", 99, CancellationToken.None));
        Assert.Contains("/outbox/done", handler.LastUri!.AbsolutePath);
        Assert.Contains("id=f%201", handler.LastUri.Query);
        Assert.Contains("size=99", handler.LastUri.Query);
    }

    private sealed class OutboxHandler : HttpMessageHandler
    {
        public HttpStatusCode NextStatus { get; set; } = HttpStatusCode.OK;
        public Uri? LastUri { get; private set; }
        public string? LastHeader { get; private set; }
        public string? LastRange { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            LastUri = request.RequestUri;
            LastHeader = request.Headers.TryGetValues("X-Antcloud-Link", out var values) ? values.Single() : null;
            LastRange = request.Headers.Range?.ToString();
            if (NextStatus != HttpStatusCode.OK)
            {
                return Task.FromResult(new HttpResponseMessage(NextStatus));
            }

            if (request.Method == HttpMethod.Get && request.RequestUri!.AbsolutePath == "/outbox")
            {
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new StringContent(
                        "{\"token\":\"next\",\"folder\":\"To Mac\",\"skipped\":2," +
                        "\"files\":[{\"id\":\"f1\",\"name\":\"report.pdf\",\"size\":1234," +
                        "\"modified\":\"2026-01-01T00:00:00Z\"}]}")
                });
            }

            if (request.Method == HttpMethod.Get && request.RequestUri!.AbsolutePath == "/outbox/file")
            {
                var response = new HttpResponseMessage(HttpStatusCode.PartialContent)
                {
                    Content = new ByteArrayContent([1, 2, 3])
                };
                response.Content.Headers.ContentLength = 3;
                return Task.FromResult(response);
            }

            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("{\"name\":\"report.pdf\"}")
            });
        }
    }
}
