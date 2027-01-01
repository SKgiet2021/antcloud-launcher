using System.Collections.Concurrent;
using System.Net;
using System.Text;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Files;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Integration.Tests;

public sealed class FileSendTests : IDisposable
{
    private readonly string _directory =
        Path.Combine(Path.GetTempPath(), "nova-files-" + Guid.NewGuid().ToString("N"));

    public FileSendTests() => Directory.CreateDirectory(_directory);

    public void Dispose()
    {
        if (Directory.Exists(_directory))
        {
            Directory.Delete(_directory, recursive: true);
        }
    }

    private string WriteFile(string name, string text)
    {
        var path = Path.Combine(_directory, name);
        File.WriteAllText(path, text);
        return path;
    }

    private sealed class FakeFileLink : IFileLink
    {
        public bool IsConnected { get; set; } = true;
        public Func<string, Stream, long, IProgress<long>?, CancellationToken, Task<FileUploadResult>>? Upload { get; set; }
        public int Calls;

        public Task<FileUploadResult> UploadAsync(
            string name, Stream content, long length, IProgress<long>? progress, CancellationToken ct)
        {
            Interlocked.Increment(ref Calls);
            return Upload is null
                ? Task.FromResult(new FileUploadResult(FileUploadOutcome.Sent, name))
                : Upload(name, content, length, progress, ct);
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

    private static FileSendService Create(FakeFileLink link, Action<string>? note = null)
        => new(link, _ => { })
        {
            AutoClear = false,
            Note = note
        };

    [Fact]
    public async Task Files_go_one_by_one_with_progress_and_saved_names()
    {
        var link = new FakeFileLink();
        var order = new List<string>();
        link.Upload = async (name, content, length, progress, ct) =>
        {
            order.Add(name);
            using var memory = new MemoryStream();
            await content.CopyToAsync(memory, ct);
            Assert.Equal(length, memory.Length);
            progress?.Report(length / 2);
            progress?.Report(length);
            return new FileUploadResult(FileUploadOutcome.Sent, name == "note.txt" ? "note (2).txt" : name);
        };
        var notes = new ConcurrentQueue<string>();
        var events = 0;
        using var service = Create(link, notes.Enqueue);
        service.Changed += (_, _) => Interlocked.Increment(ref events);
        service.OnState(SessionState.Streaming);
        var first = WriteFile("note.txt", "hello!");
        var second = WriteFile("photo.jpg", "picture");

        var answer = service.Send([first, second]);
        Assert.Equal("queued", answer.Items[1].State);
        await Until(() => service.Current.Items.All(item => item.State == "done"));

        Assert.Equal(["note.txt", "photo.jpg"], order);
        var items = service.Current.Items;
        Assert.Equal("note (2).txt", items[0].SavedName);
        Assert.Equal(items[0].TotalBytes, items[0].SentBytes);
        Assert.Equal("photo.jpg", items[1].SavedName);
        Assert.Contains(notes, note => note.Contains("Sending note.txt to your PC, 50%"));
        Assert.Contains(notes, note => note.Contains("Sent note.txt as note (2).txt to Downloads\\From Mac"));
        Assert.Contains(notes, note => note.Contains("Sent photo.jpg to Downloads\\From Mac"));
        Assert.True(events > 2);
    }

    [Fact]
    public async Task Http_link_streams_with_a_small_buffer_and_headings()
    {
        var data = new byte[200 * 1024];
        Random.Shared.NextBytes(data);
        var handler = new Handler(data.Length);
        var link = new HttpFileLink(
            () => new AntcloudLinkStatus(AntcloudLinkStatus.Connected, null), handler);
        var reports = new List<long>();
        using var source = new MemoryStream(data);

        var result = await link.UploadAsync(
            "my file.bin", source, data.Length, new ProgressReporter(reports.Add), CancellationToken.None);

        Assert.Equal(FileUploadOutcome.Sent, result.Outcome);
        Assert.Equal("saved.bin", result.SavedName);
        Assert.Equal(HttpMethod.Put, handler.Request!.Method);
        Assert.Equal("/files", handler.Request.RequestUri!.AbsolutePath);
        Assert.Contains("name=my%20file.bin", handler.Request.RequestUri.Query);
        Assert.Equal("1", handler.Request.Headers.GetValues("X-Antcloud-Link").Single());
        Assert.Equal((long)data.Length, handler.Request.Content!.Headers.ContentLength.GetValueOrDefault());
        Assert.True(data.SequenceEqual(handler.Body));
        Assert.True(reports.Count >= 6, "the file did not arrive in small pieces");
        Assert.Equal((long)data.Length, reports[^1]);
    }

    private sealed class Handler(int length) : HttpMessageHandler
    {
        public HttpRequestMessage? Request { get; private set; }
        public byte[] Body { get; private set; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Request = request;
            Body = await request.Content!.ReadAsByteArrayAsync(ct);
            Assert.Equal(length, Body.Length);
            return new HttpResponseMessage(HttpStatusCode.Created)
            {
                Content = new StringContent("{\"name\":\"saved.bin\"}", Encoding.UTF8, "application/json")
            };
        }
    }

    private sealed class ProgressReporter(Action<long> action) : IProgress<long>
    {
        public void Report(long value) => action(value);
    }

    [Fact]
    public async Task Review_A_spaces_only_filename_never_sends_its_parent_directory()
    {
        if (OperatingSystem.IsWindows()) return;
        var sent = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var link = new FakeFileLink
        {
            Upload = (name, _, _, _, _) =>
            {
                sent.TrySetResult(name);
                return Task.FromResult(new FileUploadResult(FileUploadOutcome.BadName));
            }
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        var answer = service.Send([WriteFile("   ", "report")]);

        Assert.Equal("   ", await sent.Task.WaitAsync(TimeSpan.FromSeconds(2)));
        Assert.Equal("   ", Assert.Single(answer.Items).Name);
    }

    [Fact]
    public void Review_A_long_name_cannot_leave_half_an_emoji_in_the_stream_message()
    {
        var notes = new List<string>();
        using var service = Create(new FakeFileLink(), notes.Add);
        service.Send([Path.Combine(_directory, new string('x', 22) + "🎮.txt")]);

        var note = Assert.Single(notes);
        Assert.Equal(note, Encoding.UTF8.GetString(Encoding.UTF8.GetBytes(note)));
    }

    [Fact]
    public void A_folder_is_refused_and_nothing_is_uploaded()
    {
        var link = new FakeFileLink();
        var notes = new List<string>();
        using var service = Create(link, notes.Add);
        service.OnState(SessionState.Streaming);

        var answer = service.Send([_directory]);

        var item = Assert.Single(answer.Items);
        Assert.Equal("failed", item.State);
        Assert.Equal("folder", item.Error);
        Assert.Equal(0, link.Calls);
        Assert.Contains(notes, note => note.Contains("folders can't be sent"));
    }

    [Fact]
    public void Missing_connection_and_PC_off_fail_with_their_own_words()
    {
        var link = new FakeFileLink();
        using var service = Create(link);
        var file = WriteFile("a.txt", "a");
        var notes = new List<string>();
        service.Note = notes.Add;

        service.OnState(SessionState.Streaming);
        link.IsConnected = false;
        Assert.Equal("notConnected", service.Send([file]).Items[^1].Error);

        link.IsConnected = true;
        service.OnState(SessionState.Idle);
        Assert.Equal("pcOff", service.Send([file]).Items[^1].Error);

        service.OnState(SessionState.Ready);
        Assert.Equal("notConnected", service.Send([file]).Items[^1].Error);
        Assert.Equal(0, link.Calls);
        Assert.Contains(notes, note => note.Contains("your PC is not connected yet"));
        Assert.Contains(notes, note => note.Contains("your PC is off"));
    }

    [Fact]
    public async Task Old_helper_marks_the_file_and_the_rest_as_needing_an_update()
    {
        var link = new FakeFileLink
        {
            Upload = (_, _, _, _, _) => Task.FromResult(new FileUploadResult(FileUploadOutcome.HelperOld))
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);

        service.Send([WriteFile("one.txt", "1"), WriteFile("two.txt", "2")]);
        await Until(() => service.Current.Items.All(item => item.State == "failed"));

        Assert.Equal("old", service.Current.Helper);
        Assert.All(service.Current.Items, item => Assert.Equal("helperOld", item.Error));
        Assert.Equal(1, link.Calls);
    }

    [Fact]
    public async Task No_room_bad_name_and_a_broken_answer_are_reported()
    {
        var outcomes = new Queue<FileUploadOutcome>([
            FileUploadOutcome.NoRoom,
            FileUploadOutcome.BadName,
            FileUploadOutcome.Failed
        ]);
        var link = new FakeFileLink
        {
            Upload = (_, _, _, _, _) => Task.FromResult(new FileUploadResult(outcomes.Dequeue()))
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);

        service.Send([WriteFile("a.bin", "a"), WriteFile("b.bin", "b"), WriteFile("c.bin", "c")]);
        await Until(() => service.Current.Items.All(item => item.State == "failed"));

        Assert.Equal(["noRoom", "badName", "failed"], service.Current.Items.Select(item => item.Error));
    }

    [Fact]
    public async Task A_thrown_upload_is_a_broken_connection()
    {
        var link = new FakeFileLink
        {
            Upload = (_, _, _, _, _) => Task.FromException<FileUploadResult>(new HttpRequestException("gone"))
        };
        var notes = new ConcurrentQueue<string>();
        using var service = Create(link, notes.Enqueue);
        service.OnState(SessionState.Streaming);

        service.Send([WriteFile("a.bin", "a")]);
        await Until(() => service.Current.Items[0].State == "failed");

        Assert.Equal("connection", service.Current.Items[0].Error);
        Assert.Contains(notes, note => note.Contains("the connection stopped"));
    }

    [Fact]
    public async Task Cancel_stops_the_running_upload_and_says_so()
    {
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var link = new FakeFileLink
        {
            Upload = async (_, _, _, _, ct) =>
            {
                started.TrySetResult();
                await Task.Delay(Timeout.Infinite, ct);
                return new FileUploadResult(FileUploadOutcome.Sent);
            }
        };
        var notes = new ConcurrentQueue<string>();
        using var service = Create(link, notes.Enqueue);
        service.OnState(SessionState.Streaming);

        var id = service.Send([WriteFile("big.bin", "data")]).Items[0].Id;
        await started.Task;
        service.Cancel(id);
        await Until(() => service.Current.Items[0].State == "cancelled");

        Assert.Equal("cancelled", service.Current.Items[0].Error);
        Assert.Contains(notes, note => note == "Cancelled big.bin.");
    }

    [Fact]
    public async Task A_stalled_upload_becomes_a_broken_connection()
    {
        var link = new FakeFileLink
        {
            Upload = async (_, _, _, _, ct) =>
            {
                await Task.Delay(Timeout.Infinite, ct);
                return new FileUploadResult(FileUploadOutcome.Sent);
            }
        };
        using var service = Create(link);
        service.StallTimeout = TimeSpan.FromMilliseconds(80);
        service.OnState(SessionState.Streaming);

        service.Send([WriteFile("stuck.bin", "data")]);
        await Until(() => service.Current.Items[0].State == "failed", 2000);

        Assert.Equal("connection", service.Current.Items[0].Error);
    }

    [Fact]
    public async Task New_progress_keeps_a_long_upload_alive()
    {
        var link = new FakeFileLink
        {
            Upload = async (_, _, length, progress, ct) =>
            {
                for (var step = 1; step <= 4; step++)
                {
                    await Task.Delay(30, ct);
                    progress?.Report(length * step / 4);
                }

                return new FileUploadResult(FileUploadOutcome.Sent, "long.bin");
            }
        };
        using var service = Create(link);
        service.StallTimeout = TimeSpan.FromMilliseconds(100);
        service.OnState(SessionState.Streaming);

        service.Send([WriteFile("long.bin", "data")]);
        await Until(() => service.Current.Items[0].State == "done", 2000);

        Assert.Equal("done", service.Current.Items[0].State);
    }

    [Fact]
    public async Task Turning_the_PC_off_stops_an_upload_and_marks_it_broken()
    {
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var link = new FakeFileLink
        {
            Upload = async (_, _, _, _, ct) =>
            {
                started.TrySetResult();
                await Task.Delay(Timeout.Infinite, ct);
                return new FileUploadResult(FileUploadOutcome.Sent);
            }
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);

        service.Send([WriteFile("open.bin", "data")]);
        await started.Task;
        service.OnState(SessionState.Idle);
        await Until(() => service.Current.Items[0].State == "failed");

        Assert.Equal("connection", service.Current.Items[0].Error);
    }

    [Fact]
    public async Task Finished_files_clear_away_after_a_while()
    {
        var link = new FakeFileLink();
        using var service = new FileSendService(link, _ => { })
        {
            AutoClear = true,
            TerminalLinger = TimeSpan.FromMilliseconds(40)
        };
        service.OnState(SessionState.Streaming);

        service.Send([WriteFile("a.txt", "a")]);
        await Until(() => service.Current.Items.Count == 1 && service.Current.Items[0].State == "done");
        await Until(() => service.Current.Items.Count == 0, 2000);
    }

    [Fact]
    public void Busy_is_true_while_a_file_waits_or_goes()
    {
        var release = new TaskCompletionSource<FileUploadResult>();
        var link = new FakeFileLink { IsConnected = false };
        using var service = Create(link);
        var file = WriteFile("x.bin", "x");

        Assert.False(service.Busy);
        service.OnState(SessionState.Streaming);
        Assert.False(service.Busy);
        link.IsConnected = true;
        link.Upload = (_, _, _, _, _) => release.Task;
        service.Send([file]);
        Assert.True(service.Busy);
        release.SetResult(new FileUploadResult(FileUploadOutcome.Sent));
    }

    [Fact]
    public async Task The_file_goes_as_it_is_when_its_turn_comes()
    {
        var gate = new TaskCompletionSource();
        var sent = new ConcurrentQueue<string>();
        var link = new FakeFileLink
        {
            Upload = async (name, content, length, _, ct) =>
            {
                if (name == "big.bin")
                {
                    await gate.Task;
                }

                using var reader = new StreamReader(content);
                var text = await reader.ReadToEndAsync(ct);
                Assert.Equal(length, text.Length);
                sent.Enqueue(text);
                return new FileUploadResult(FileUploadOutcome.Sent, name);
            }
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        var draft = WriteFile("draft.txt", "blue");
        service.Send([WriteFile("big.bin", "x"), draft]);
        File.WriteAllText(draft, "golden");
        gate.SetResult();
        await Until(() => service.Current.Items.All(item => item.State == "done"));
        Assert.Equal(["x", "golden"], sent);
        Assert.Equal(6, service.Current.Items[1].TotalBytes);
    }

    [Fact]
    public async Task A_file_saved_again_while_it_goes_is_not_called_sent()
    {
        var path = WriteFile("draft.txt", "blue");
        var link = new FakeFileLink
        {
            Upload = (_, _, _, _, _) =>
            {
                File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddSeconds(5));
                return Task.FromResult(new FileUploadResult(FileUploadOutcome.Sent, "draft (2).txt"));
            }
        };
        var notes = new ConcurrentQueue<string>();
        using var service = Create(link, notes.Enqueue);
        service.OnState(SessionState.Streaming);
        service.Send([path]);
        await Until(() => service.Current.Items[0].State == "failed");
        var item = service.Current.Items[0];
        Assert.Equal("changedSaved", item.Error);
        Assert.Equal("draft (2).txt", item.SavedName);
        Assert.Contains(notes, note =>
            note == "draft.txt not sent: it changed while it was being sent. The copy on your PC may be incomplete. Send it again.");
    }

    [Fact]
    public async Task A_file_that_changed_before_the_answer_still_keeps_its_own_words()
    {
        var path = WriteFile("draft.txt", "blue");
        var link = new FakeFileLink
        {
            Upload = (_, _, _, _, _) =>
            {
                File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddSeconds(5));
                return Task.FromException<FileUploadResult>(new IOException("lost"));
            }
        };
        var notes = new ConcurrentQueue<string>();
        using var service = Create(link, notes.Enqueue);
        service.OnState(SessionState.Streaming);
        service.Send([path]);
        await Until(() => service.Current.Items[0].State == "failed");
        Assert.Equal("changed", service.Current.Items[0].Error);
        Assert.Null(service.Current.Items[0].SavedName);
        Assert.Contains(notes, note => note == "draft.txt not sent: it changed while it was being sent. Send it again.");
    }

    [Theory]
    [InlineData(5, "unconfirmed")]
    [InlineData(3, "connection")]
    public async Task Turning_the_PC_off_after_the_last_byte_does_not_claim_the_file_is_missing(long sent, string error)
    {
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var link = new FakeFileLink
        {
            Upload = async (_, _, _, progress, ct) =>
            {
                progress?.Report(sent);
                entered.TrySetResult();
                await Task.Delay(Timeout.Infinite, ct);
                return new FileUploadResult(FileUploadOutcome.Sent);
            }
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        service.Send([WriteFile("a.txt", "hello")]);
        await entered.Task;
        service.OnState(SessionState.Idle);
        await Until(() => service.Current.Items[0].State == "failed");
        Assert.Equal(error, service.Current.Items[0].Error);
    }

    [Theory]
    [InlineData(5, "unconfirmed", "a.txt not sent: the connection stopped at the end. Look in Downloads\\From Mac before you send it again.")]
    [InlineData(3, "connection", "a.txt not sent: the connection stopped.")]
    public async Task A_stalled_upload_after_the_last_byte_says_the_answer_is_missing(long sent, string error, string note)
    {
        var link = new FakeFileLink
        {
            Upload = async (_, _, _, progress, ct) =>
            {
                progress?.Report(sent);
                await Task.Delay(Timeout.Infinite, ct);
                return new FileUploadResult(FileUploadOutcome.Sent);
            }
        };
        var notes = new ConcurrentQueue<string>();
        using var service = Create(link, notes.Enqueue);
        service.StallTimeout = TimeSpan.FromMilliseconds(80);
        service.OnState(SessionState.Streaming);
        service.Send([WriteFile("a.txt", "hello")]);
        await Until(() => service.Current.Items[0].State == "failed", 2000);
        Assert.Equal(error, service.Current.Items[0].Error);
        Assert.Contains(notes, n => n == note);
    }

    [Fact]
    public async Task A_file_deleted_here_after_it_went_counts_as_sent()
    {
        var path = WriteFile("picture.png", "blue");
        var link = new FakeFileLink
        {
            Upload = (name, _, _, _, _) =>
            {
                File.Delete(path);
                return Task.FromResult(new FileUploadResult(FileUploadOutcome.Sent, name));
            }
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        service.Send([path]);
        await Until(() => service.Current.Items[0].State is "done" or "failed");
        Assert.Equal("done", service.Current.Items[0].State);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_file_that_arrived_after_all_is_told_only_in_its_own_session(bool cancel)
    {
        var entered = new TaskCompletionSource();
        var gate = new TaskCompletionSource();
        var link = new FakeFileLink
        {
            Upload = async (name, _, _, _, _) =>
            {
                entered.SetResult();
                await gate.Task;
                return new FileUploadResult(FileUploadOutcome.Sent, name);
            }
        };
        var notes = new ConcurrentQueue<string>();
        using var service = Create(link, notes.Enqueue);
        service.OnState(SessionState.Streaming);
        service.Send([WriteFile("a.txt", "hello")]);
        await entered.Task;
        if (cancel)
        {
            service.Cancel(service.Current.Items[0].Id);
        }
        else
        {
            service.OnState(SessionState.LoggedOut);
        }

        gate.SetResult();
        await Until(() => service.Current.Items[0].State == "done");
        await Task.Delay(30);
        Assert.DoesNotContain(notes, note => note.StartsWith("Sent "));
        Assert.Equal(cancel, notes.Contains("a.txt had already arrived on your PC."));
    }

    [Theory]
    [InlineData(5, "unconfirmed")]
    [InlineData(3, "connection")]
    public async Task A_connection_lost_after_the_last_byte_does_not_claim_the_file_is_missing(long sent, string error)
    {
        var link = new FakeFileLink
        {
            Upload = (_, _, _, progress, _) =>
            {
                progress?.Report(sent);
                throw new IOException("lost a.txt");
            }
        };
        var notes = new ConcurrentQueue<string>();
        var log = new ConcurrentQueue<string>();
        using var service = new FileSendService(link, log.Enqueue) { AutoClear = false, Note = notes.Enqueue };
        service.OnState(SessionState.Streaming);
        service.Send([WriteFile("a.txt", "hello")]);
        await Until(() => service.Current.Items[0].State == "failed");
        Assert.Equal(error, service.Current.Items[0].Error);
        await Until(() => notes.Any(note => note.StartsWith("a.txt not sent: the connection stopped")));
        Assert.NotEmpty(log);
        Assert.DoesNotContain(log, line => line.Contains("a.txt"));
    }

    [Fact]
    public async Task A_listener_that_throws_does_not_leave_the_file_sending()
    {
        using var service = Create(new FakeFileLink());
        service.Changed += (_, status) =>
        {
            if (status.Items.Any(item => item.State == "sending"))
            {
                throw new InvalidOperationException();
            }
        };
        service.OnState(SessionState.Streaming);
        service.Send([WriteFile("a.txt", "hello")]);
        await Until(() => service.Current.Items[0].State == "done");
    }

    [Fact]
    public async Task An_updated_helper_is_asked_again_with_the_next_drop()
    {
        var old = true;
        var link = new FakeFileLink
        {
            Upload = (name, _, _, _, _) => Task.FromResult(
                new FileUploadResult(old ? FileUploadOutcome.HelperOld : FileUploadOutcome.Sent, name))
        };
        using var service = Create(link);
        service.OnState(SessionState.Streaming);
        service.Send([WriteFile("a.txt", "a")]);
        await Until(() => service.Current.Items[0].State == "failed");
        Assert.Equal("old", service.Current.Helper);
        old = false;
        service.Send([WriteFile("b.txt", "b")]);
        await Until(() => service.Current.Items[1].State == "done");
        Assert.Equal("unknown", service.Current.Helper);
    }

    [Fact]
    public async Task Each_result_stays_its_own_time()
    {
        using var service = new FileSendService(new FakeFileLink()) { TerminalLinger = TimeSpan.FromMilliseconds(600) };
        service.OnState(SessionState.Streaming);
        service.Send([WriteFile("a.txt", "a")]);
        await Until(() => service.Current.Items is [{ State: "done" }]);
        await Task.Delay(350);
        service.Send([Path.Combine(_directory, "missing.txt")]);
        await Until(() => service.Current.Items.Count == 1);
        Assert.Equal("missing.txt", service.Current.Items[0].Name);
        await Until(() => service.Current.Items.Count == 0);
    }
}
