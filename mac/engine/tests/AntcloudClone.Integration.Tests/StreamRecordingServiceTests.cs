using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using AntcloudClone.Host;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Integration.Tests;

public class StreamRecordingServiceTests
{
    private const string Recording =
        """{"type":"recording","state":"Recording","width":1920,"height":1080,"audio":"system","hardware":true}""";
    private const string Paused = """{"type":"recording","state":"Paused"}""";
    private const string Finalizing = """{"type":"recording","state":"Finalizing"}""";
    private const string Idle = """{"type":"recording","state":"Idle"}""";

    /// <summary>Plays the stream window: hears commands and answers as the test says.</summary>
    private sealed class FakeWindow : IAsyncDisposable
    {
        private readonly CancellationTokenSource _stop = new();
        private readonly ConcurrentQueue<JsonElement> _commands = new();
        private readonly ConcurrentDictionary<NamedPipeServerStream, byte> _open = new();
        private readonly Func<JsonElement, IEnumerable<string>> _answer;
        private readonly Task _accepting;

        public FakeWindow(Func<JsonElement, IEnumerable<string>>? answer = null)
        {
            _answer = answer ?? Obedient;
            _accepting = Task.Run(AcceptAsync);
        }

        // Unix socket paths are short, so the name is one too.
        public string Name { get; } = "/tmp/ant-" + Guid.NewGuid().ToString("N")[..8] + ".s";

        public string[] Heard => _commands.Select(c => c.GetProperty("cmd").GetString()!).ToArray();

        public JsonElement Command(string name) => _commands.First(c => c.GetProperty("cmd").GetString() == name);

        /// <summary>What the real window does when nothing goes wrong.</summary>
        public static IEnumerable<string> Obedient(JsonElement command) => command.GetProperty("cmd").GetString() switch
        {
            "record.start" or "record.resume" => [Recording],
            "record.pause" => [Paused],
            "record.stop" => [Finalizing, Idle],
            "screenshot" => [Shot(command.GetProperty("id").GetString()!, command.GetProperty("path").GetString()!)],
            "ping" => ["""{"type":"pong"}"""],
            _ => []
        };

        public static string Shot(string id, string path)
            => JsonSerializer.Serialize(new { type = "screenshot", id, ok = true, path });

        public async Task SayAsync(string line)
        {
            foreach (var pipe in _open.Keys)
            {
                await pipe.WriteAsync(Encoding.UTF8.GetBytes(line + "\n"));
            }
        }

        public void HangUp()
        {
            foreach (var pipe in _open.Keys)
            {
                _open.TryRemove(pipe, out _);
                pipe.Dispose();
            }
        }

        private async Task AcceptAsync()
        {
            while (!_stop.IsCancellationRequested)
            {
                var pipe = new NamedPipeServerStream(
                    Name, PipeDirection.InOut, 4, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
                try
                {
                    await pipe.WaitForConnectionAsync(_stop.Token);
                }
                catch
                {
                    await pipe.DisposeAsync();
                    continue;
                }

                _open[pipe] = 0;
                _ = Task.Run(() => ServeAsync(pipe));
            }
        }

        private async Task ServeAsync(NamedPipeServerStream pipe)
        {
            try
            {
                await pipe.WriteAsync("{\"type\":\"hello\",\"pid\":1,\"role\":\"stream\"}\n"u8.ToArray());
                using var reader = new StreamReader(pipe, leaveOpen: true);
                while (await reader.ReadLineAsync(_stop.Token) is { } line)
                {
                    using var json = JsonDocument.Parse(line);
                    var command = json.RootElement.Clone();
                    _commands.Enqueue(command);
                    foreach (var answer in _answer(command))
                    {
                        await pipe.WriteAsync(Encoding.UTF8.GetBytes(answer + "\n"));
                    }
                }
            }
            catch
            {
                // Hung up.
            }
            finally
            {
                _open.TryRemove(pipe, out _);
                await pipe.DisposeAsync();
            }
        }

        public async ValueTask DisposeAsync()
        {
            await _stop.CancelAsync();
            HangUp();
            await _accepting.WaitAsync(TimeSpan.FromSeconds(5));
            File.Delete(Name);
        }
    }

    private sealed class Folder : IDisposable
    {
        public string Path { get; } = System.IO.Path.Combine(
            System.IO.Path.GetTempPath(), "antrec-" + Guid.NewGuid().ToString("N")[..8]);

        public void Dispose()
        {
            if (Directory.Exists(Path))
            {
                Directory.Delete(Path, recursive: true);
            }
        }
    }

    private static StreamRecordingService Service(string pipe, Folder folder)
        => new(() => Environment.ProcessId, folder.Path, _ => pipe);

    private static async Task Until(Func<bool> condition, string what)
    {
        var clock = Stopwatch.StartNew();
        while (!condition())
        {
            Assert.True(clock.Elapsed < TimeSpan.FromSeconds(10), "never happened: " + what);
            await Task.Delay(10);
        }
    }

    [Fact]
    public async Task Without_a_stream_window_there_is_nothing_to_record()
    {
        using var folder = new Folder();
        using var service = new StreamRecordingService(() => null, folder.Path);

        await Assert.ThrowsAsync<InvalidOperationException>(() => service.StartAsync(null));
        Assert.False(service.Screenshot().Ok);
        Assert.Equal("Idle", service.Status.State);
    }

    [Fact]
    public async Task Replay_configuration_sends_the_setting_and_folder_to_the_stream_window()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);

        await service.ConfigureReplayAsync(true, 30).WaitAsync(TimeSpan.FromSeconds(5));

        await Until(() => window.Heard.Contains("replay.configure"), "the replay configuration");
        var command = window.Command("replay.configure");
        Assert.True(command.GetProperty("enabled").GetBoolean());
        Assert.Equal(30, command.GetProperty("seconds").GetInt32());
        Assert.Equal(folder.Path, command.GetProperty("folder").GetString());
    }

    [Fact]
    public async Task Replay_configuration_gives_up_when_the_stream_window_is_gone()
    {
        using var folder = new Folder();
        using var service = new StreamRecordingService(() => Environment.ProcessId, folder.Path, _ => "/tmp/ant-missing-" + Guid.NewGuid().ToString("N")[..8] + ".s")
        {
            ConnectTimeout = TimeSpan.FromMilliseconds(40),
            ReplayConfigureBudget = TimeSpan.FromMilliseconds(120),
            ReplayRetryDelay = TimeSpan.FromMilliseconds(10)
        };

        await service.ConfigureReplayAsync(false, 60).WaitAsync(TimeSpan.FromSeconds(2));
    }

    [Fact]
    public async Task Start_passes_on_the_chosen_settings()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);

        var status = await service.StartAsync(new UiRecordingRequest
        {
            Fps = 30, BitrateKbps = 12_000, Hardware = false, IncludeSystemAudio = true, IncludeMic = false
        });

        var start = window.Command("record.start");
        var path = start.GetProperty("path").GetString()!;
        Assert.Equal(folder.Path, Path.GetDirectoryName(path));
        Assert.EndsWith(".mp4", path);
        Assert.Equal(30, start.GetProperty("fps").GetInt32());
        Assert.Equal(12_000, start.GetProperty("bitrateKbps").GetInt32());
        Assert.False(start.GetProperty("hardware").GetBoolean());
        Assert.True(start.GetProperty("systemAudio").GetBoolean());
        Assert.False(start.GetProperty("mic").GetBoolean());

        Assert.Equal("Recording", status.State);
        Assert.Equal((1920, 1080, "system"), (status.Width, status.Height, status.Audio));
        Assert.Equal(path, status.FilePath);
    }

    [Fact]
    public async Task Finish_waits_until_the_video_is_complete()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow(command =>
            command.GetProperty("cmd").GetString() == "record.stop" ? [Finalizing] : FakeWindow.Obedient(command));
        using var service = Service(window.Name, folder);

        await service.FinishAsync().WaitAsync(TimeSpan.FromSeconds(5)); // nothing is running yet
        await service.StartAsync(null);

        var finish = service.FinishAsync();
        await Until(() => window.Heard.Contains("record.stop"), "the stop command");
        await Task.Delay(50);
        Assert.False(finish.IsCompleted);

        await window.SayAsync(Idle);
        await finish.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("Idle", service.Status.State);
    }

    [Fact]
    public async Task Finish_does_not_wait_for_a_window_that_is_gone()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow(command =>
            command.GetProperty("cmd").GetString() == "record.stop" ? [] : FakeWindow.Obedient(command));
        using var service = Service(window.Name, folder);
        await service.StartAsync(null);

        var finish = service.FinishAsync();
        await Until(() => window.Heard.Contains("record.stop"), "the stop command");
        window.HangUp();

        await finish.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("Error", service.Status.State);
    }

    [Theory]
    [InlineData("Cannot Save", "Cannot Save. The recording file may be incomplete.")]
    [InlineData("The disk is full.", "The disk is full. The recording file may be incomplete.")]
    public void A_failure_reads_as_whole_sentences(string error, string shown)
        => Assert.Equal(shown, RecordingRules.DescribeFailure(error));

    [Fact]
    public async Task Start_without_settings_records_everything_at_60()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);

        await service.StartAsync(null);

        var start = window.Command("record.start");
        Assert.Equal(60, start.GetProperty("fps").GetInt32());
        Assert.Equal(20_000, start.GetProperty("bitrateKbps").GetInt32());
        Assert.True(start.GetProperty("hardware").GetBoolean());
        Assert.True(start.GetProperty("systemAudio").GetBoolean());
        Assert.True(start.GetProperty("mic").GetBoolean());
    }

    [Fact]
    public async Task A_refused_start_shows_the_reason_and_can_be_tried_again()
    {
        const string reason = "No picture has arrived from your PC yet. Try again in a moment.";
        var refuse = true;
        using var folder = new Folder();
        await using var window = new FakeWindow(command =>
        {
            if (!refuse || command.GetProperty("cmd").GetString() != "record.start")
            {
                return FakeWindow.Obedient(command);
            }

            refuse = false;
            return [JsonSerializer.Serialize(new { type = "recording", state = "Error", error = reason })];
        });
        using var service = Service(window.Name, folder);

        var refused = await service.StartAsync(null);
        Assert.Equal("Error", refused.State);
        Assert.Equal(reason, refused.Error); // Nothing was recorded, so nothing is "incomplete".

        var second = await service.StartAsync(null);
        Assert.Equal("Recording", second.State);
        Assert.Null(second.Error);
    }

    [Fact]
    public async Task A_start_without_an_answer_is_taken_back()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow(_ => []);
        using var service = Service(window.Name, folder);
        service.StartReplyTimeout = TimeSpan.FromMilliseconds(300);

        Assert.Equal("Error", (await service.StartAsync(null)).State);
        await Until(() => window.Heard.SequenceEqual(["record.start", "record.stop"]), "the stop after the start");
    }

    [Fact]
    public async Task A_missing_window_fails_quickly()
    {
        using var folder = new Folder();
        using var service = Service("/tmp/ant-none-" + Guid.NewGuid().ToString("N")[..6] + ".s", folder);
        service.ConnectTimeout = TimeSpan.FromMilliseconds(300);

        var clock = Stopwatch.StartNew();
        Assert.Equal("Error", (await service.StartAsync(null)).State);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(5), clock.Elapsed.ToString());
    }

    [Fact]
    public async Task A_full_disk_refuses_the_start_and_says_why()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);
        service.FreeSpace = _ => 999_000_000;

        var status = await service.StartAsync(null);

        Assert.Equal("Error", status.State);
        Assert.Contains("enough room", status.Error);
        Assert.Empty(window.Heard);

        service.FreeSpace = _ => null; // unknown is no reason to refuse
        Assert.Equal("Recording", (await service.StartAsync(null)).State);
    }

    [Fact]
    public async Task A_disk_that_fills_up_warns_and_then_stops_the_recording_cleanly()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        var notes = new ConcurrentQueue<string>();
        long free = 50_000_000_000;
        using var service = new StreamRecordingService(
            () => Environment.ProcessId, folder.Path, _ => window.Name, note: notes.Enqueue)
        {
            FreeSpace = _ => Interlocked.Read(ref free)
        };
        await service.StartAsync(new UiRecordingRequest { BitrateKbps = 20_000 });
        Assert.Null(service.Status.Warning);

        Interlocked.Exchange(ref free, 1_200_000_000); // 700 MB until it stops, 750 MB are 5 minutes
        await Until(() => service.Status.Warning?.Contains("less than 5 minutes") == true, "the warning");
        Assert.Equal("Recording", service.Status.State);

        Interlocked.Exchange(ref free, 50_000_000_000);
        await Until(() => service.Status.Warning is null, "the warning goes away with new space");

        Interlocked.Exchange(ref free, 400_000_000);
        await Until(() => service.Status.State == "Idle", "the stop");
        Assert.Contains("almost out of space", service.Status.Warning);
        Assert.Null(service.Status.Error);
        Assert.Equal(1, window.Heard.Count(c => c == "record.stop"));
        Assert.Equal(2, notes.Count);
        Assert.All(notes, note => Assert.InRange(note.Length, 1, 100)); // the window cuts longer notes

        Interlocked.Exchange(ref free, 50_000_000_000);
        await service.StartAsync(null);
        Assert.Null(service.Status.Warning);
    }

    [Fact]
    public async Task Pause_resume_and_stop_reach_the_window_once_each()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);
        await service.StartAsync(null);

        Assert.Equal("Paused", service.Pause().State);
        await Until(() => window.Heard.Contains("record.pause"), "pause");
        Assert.Equal("Recording", service.Resume().State);
        await Until(() => window.Heard.Contains("record.resume") && service.Status.State == "Recording", "resume");
        service.Stop();
        await Until(() => service.Status.State == "Idle", "the end");

        Assert.Equal(["record.start", "record.pause", "record.resume", "record.stop"], window.Heard);
        Assert.NotNull(service.Status.FilePath);
        Assert.Null(service.Status.Error);
    }

    [Fact]
    public async Task The_clock_stands_still_while_paused()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);
        await service.StartAsync(null);
        await Until(() => service.Status.ElapsedMs > 50, "the clock to run");

        service.Pause();
        await Until(() => window.Heard.Contains("record.pause"), "pause");
        var paused = service.Status.ElapsedMs;
        await Task.Delay(200);
        Assert.InRange(service.Status.ElapsedMs, paused - 5, paused + 5);

        service.Resume();
        await Until(() => service.Status.ElapsedMs > paused + 50, "the clock to go on");
    }

    [Fact]
    public async Task A_second_start_keeps_the_running_video()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);

        var first = await service.StartAsync(null);
        var second = await service.StartAsync(new UiRecordingRequest { Fps = 30 });

        Assert.Equal("Recording", second.State);
        Assert.Equal(first.FilePath, second.FilePath);
        Assert.Single(window.Heard);
    }

    [Fact]
    public async Task A_window_that_goes_away_is_reported()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);
        await service.StartAsync(null);

        window.HangUp();

        await Until(() => service.Status.State == "Error", "the error");
        Assert.Contains("closed", service.Status.Error);
    }

    [Fact]
    public async Task Odd_messages_are_ignored_and_warnings_are_shown()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);
        await service.StartAsync(null);

        await window.SayAsync("{not json");
        await window.SayAsync("""{"type":"something","state":"Idle"}""");
        await window.SayAsync("[1,2]");
        await window.SayAsync("""{"type":"recording","state":"Recording","warning":"Microphone access is off."}""");

        await Until(() => service.Status.Warning == "Microphone access is off.", "the warning");
        Assert.Equal("Recording", service.Status.State);
    }

    [Fact]
    public async Task Progress_is_reported_while_recording()
    {
        var states = new ConcurrentQueue<string>();
        using var folder = new Folder();
        await using var window = new FakeWindow();
        using var service = Service(window.Name, folder);
        service.Changed += (_, status) => states.Enqueue(status.State);

        await service.StartAsync(null);
        var before = states.Count;
        await Until(() => states.Count >= before + 2, "two progress reports");
        service.Stop();
        await Until(() => states.Contains("Idle"), "the end");
    }

    [Fact]
    public async Task Closing_the_app_waits_until_the_video_is_complete()
    {
        using var folder = new Folder();
        FakeWindow? window = null;
        window = new FakeWindow(command =>
        {
            if (command.GetProperty("cmd").GetString() != "record.stop")
            {
                return FakeWindow.Obedient(command);
            }

            _ = Task.Run(async () =>
            {
                await Task.Delay(300);
                await window!.SayAsync(Idle);
            });
            return [Finalizing];
        });
        await using var closing = window;
        var service = Service(window.Name, folder);
        await service.StartAsync(null);

        var clock = Stopwatch.StartNew();
        service.Dispose();

        Assert.InRange(clock.ElapsedMilliseconds, 250, 5000);
        Assert.Equal("Idle", service.Status.State);
        Assert.Contains("record.stop", window.Heard);
    }

    [Fact]
    public async Task Closing_the_app_does_not_wait_for_ever()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow(command =>
            command.GetProperty("cmd").GetString() == "record.stop" ? [] : FakeWindow.Obedient(command));
        var service = Service(window.Name, folder);
        service.DisposeTimeout = TimeSpan.FromMilliseconds(300);
        await service.StartAsync(null);

        var clock = Stopwatch.StartNew();
        service.Dispose();

        Assert.InRange(clock.ElapsedMilliseconds, 250, 5000);
    }

    [Theory]
    [InlineData("PNG", ".png", false)]
    [InlineData("JPEG", ".jpg", false)]
    [InlineData("PNG", ".png", true)]
    public async Task A_screenshot_works_with_and_without_a_recording(string format, string ending, bool recording)
    {
        using var folder = new Folder();
        await using var window = new FakeWindow(command => command.GetProperty("cmd").GetString() == "screenshot"
            ? [FakeWindow.Shot("someone-else", "/wrong"), .. FakeWindow.Obedient(command)]
            : FakeWindow.Obedient(command));
        using var service = Service(window.Name, folder);
        if (recording)
        {
            await service.StartAsync(null);
        }

        var result = service.Screenshot(format);

        var command = window.Command("screenshot");
        Assert.True(result.Ok, result.Error);
        Assert.Equal(command.GetProperty("path").GetString(), result.Path);
        Assert.Equal(folder.Path, Path.GetDirectoryName(result.Path));
        Assert.EndsWith(ending, result.Path);
        Assert.Equal(format, command.GetProperty("format").GetString());
        Assert.Equal(recording ? "Recording" : "Idle", service.Status.State);
    }

    [Fact]
    public async Task A_failed_screenshot_says_why()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow(command =>
            [JsonSerializer.Serialize(new
            {
                type = "screenshot", id = command.GetProperty("id").GetString(), ok = false, error = "No picture yet."
            })]);
        using var service = Service(window.Name, folder);

        var result = service.Screenshot();

        Assert.False(result.Ok);
        Assert.Equal("No picture yet.", result.Error);
    }

    [Fact]
    public async Task A_screenshot_without_an_answer_gives_up()
    {
        using var folder = new Folder();
        await using var window = new FakeWindow(_ => []);
        using var service = Service(window.Name, folder);
        service.ScreenshotReplyTimeout = TimeSpan.FromMilliseconds(300);

        Assert.False(service.Screenshot().Ok);
    }
}
