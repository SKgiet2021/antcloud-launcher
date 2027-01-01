using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Client;

namespace AntcloudClone.Integration.Tests;

/// <summary>
/// macOS/Linux behaviour of the launcher: the client is a .app bundle, its
/// QLocalServer socket lives at an absolute path in TMPDIR, window visibility
/// is driven over IPC and a missing pipe falls back to SIGTERM.
/// </summary>
public class QtClientLauncherPlatformTests
{
    private static Process StartSleep()
    {
        var startInfo = new ProcessStartInfo
        {
            FileName = "/bin/sleep",
            UseShellExecute = false
        };
        startInfo.ArgumentList.Add("30");
        return Process.Start(startInfo) ?? throw new InvalidOperationException("Failed to start /bin/sleep.");
    }

    private static void Stop(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
                process.WaitForExit(2000);
            }
        }
        catch
        {
            // Best effort teardown.
        }
        finally
        {
            process.Dispose();
        }
    }

    /// <summary>
    /// Accepts the client's successive one-shot pipe connections and records
    /// each JSON line it sends.
    /// </summary>
    private sealed class ClientCommandPipe : IDisposable
    {
        private readonly NamedPipeServerStream _server;
        private readonly CancellationTokenSource _cts = new();
        private readonly Task _serve;
        private readonly ConcurrentQueue<string> _lines = new();

        public ClientCommandPipe(string name)
        {
            _server = new NamedPipeServerStream(
                name,
                PipeDirection.InOut,
                4,
                PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous,
                4096,
                4096);
            _serve = Task.Run(ServeAsync);
        }

        public string[] Snapshot() => _lines.ToArray();

        public bool RefuseType { get; set; }

        public async Task<bool> WaitForAsync(Func<string, bool> predicate, TimeSpan timeout)
        {
            var stopwatch = Stopwatch.StartNew();
            while (stopwatch.Elapsed < timeout)
            {
                if (_lines.Any(predicate))
                {
                    return true;
                }

                await Task.Delay(25);
            }

            return _lines.Any(predicate);
        }

        private async Task ServeAsync()
        {
            var buffer = new List<byte>(64);
            var single = new byte[1];
            try
            {
                while (!_cts.IsCancellationRequested)
                {
                    await _server.WaitForConnectionAsync(_cts.Token);
                    buffer.Clear();
                    while (!_cts.IsCancellationRequested)
                    {
                        var read = await _server.ReadAsync(single.AsMemory(0, 1), _cts.Token);
                        if (read == 0)
                        {
                            break;
                        }

                        if (single[0] == (byte)'\n')
                        {
                            var line = Encoding.UTF8.GetString(buffer.ToArray()).TrimEnd('\r');
                            buffer.Clear();
                            if (line == "{\"cmd\":\"ping\"}")
                            {
                                await _server.WriteAsync("{\"type\":\"pong\"}\n"u8.ToArray(), _cts.Token);
                            }
                            else
                            {
                                if (RefuseType && line.Contains("\"cmd\":\"type\"", StringComparison.Ordinal))
                                {
                                    await _server.WriteAsync(
                                        "{\"type\":\"refused\",\"cmd\":\"type\"}\n"u8.ToArray(), _cts.Token);
                                }

                                _lines.Enqueue(line);
                            }
                        }
                        else
                        {
                            buffer.Add(single[0]);
                        }
                    }

                    _server.Disconnect();
                }
            }
            catch
            {
                // Cancellation or test teardown closed the pipe.
            }
        }

        public void Dispose()
        {
            _cts.Cancel();
            try
            {
                _serve.Wait(TimeSpan.FromSeconds(2));
            }
            catch
            {
                // Best effort.
            }

            _server.Dispose();
            _cts.Dispose();
        }
    }

    [Fact]
    public void PipeName_is_an_absolute_short_socket_path_off_Windows()
    {
        if (OperatingSystem.IsWindows())
        {
            Assert.Equal("antcloud-ipc-1234", QtClientHandshake.PipeName(1234));
            return;
        }

        var name = QtClientHandshake.PipeName(1234);
        Assert.True(Path.IsPathRooted(name), $"pipe name '{name}' is not absolute");
        Assert.EndsWith("antcloud-ipc-1234", name, StringComparison.Ordinal);
        Assert.Equal(Path.Combine(Path.GetTempPath(), "antcloud-ipc-1234"), name);
        Assert.True(name.Length < 104, $"pipe socket path '{name}' is {name.Length} chars");
    }

    [Fact]
    public void DefaultCandidates_follow_the_platform_layout()
    {
        var candidates = QtClientLocator.DefaultCandidates().ToList();
        var env = Environment.GetEnvironmentVariable("ANTCLOUD_CLIENT_PATH");
        var allowOverride = string.Equals(
            Environment.GetEnvironmentVariable("ANTCLOUD_ALLOW_CLIENT_OVERRIDE"), "1", StringComparison.Ordinal);
        if (!string.IsNullOrWhiteSpace(env) && allowOverride)
        {
            candidates.Remove(env);
        }

        if (OperatingSystem.IsWindows())
        {
            Assert.Equal(
                new[] { Path.Combine(AppContext.BaseDirectory, "client", "Antcloud.exe") },
                candidates);
            return;
        }

        var baseDirectory = AppContext.BaseDirectory;
        Assert.Equal(
            new[]
            {
                Path.Combine(baseDirectory, "client", "Antcloud.app", "Contents", "MacOS", "Antcloud"),
                Path.GetFullPath(Path.Combine(
                    baseDirectory, "..", "Antcloud.app", "Contents", "MacOS", "Antcloud"))
            },
            candidates);
    }

    /// <summary>
    /// The stream window reads this variable before it has a window. It must never
    /// be set for a stream that the user opens, not even by the launcher's own
    /// surroundings: that window would not appear.
    /// </summary>
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Only_a_hidden_stream_is_told_to_start_without_a_window(bool hidden)
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var folder = Directory.CreateTempSubdirectory("antcloud-launch-");
        var client = Path.Combine(folder.FullName, "client");
        var told = Path.Combine(folder.FullName, "told");
        File.WriteAllText(client, $"#!/bin/sh\nprintf %s \"${{ANTCLOUD_START_HIDDEN-not set}}\" > '{told}.part' && mv '{told}.part' '{told}'\nexec sleep 30\n");
        File.SetUnixFileMode(client, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        Environment.SetEnvironmentVariable("ANTCLOUD_START_HIDDEN", hidden ? null : "1");
        IClientProcess? launched = null;
        try
        {
            launched = await new QtClientLauncher(client).LaunchAsync(
                "10.0.0.1", "Desktop", StreamSettings.Default, 1234, hidden);
            Assert.Equal(!hidden, launched.IsVisible);

            for (var i = 0; i < 200 && !File.Exists(told); i++)
            {
                await Task.Delay(25);
            }

            Assert.Equal(hidden ? "1" : "not set", File.ReadAllText(told));

            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(launched.Id));
            launched.SetVisible(true);
            Assert.True(launched.IsVisible);
            Assert.True(await pipe.WaitForAsync(
                line => line == "{\"cmd\":\"visible\",\"visible\":true}", TimeSpan.FromSeconds(3)));
        }
        finally
        {
            Environment.SetEnvironmentVariable("ANTCLOUD_START_HIDDEN", null);
            launched?.Kill();
            folder.Delete(recursive: true);
        }
    }

    [Fact]
    public async Task SetVisible_sends_the_visible_command_as_json()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);
            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(process.Id));

            Assert.True(client.IsVisible);
            client.SetVisible(false);
            Assert.False(client.IsVisible);

            var received = await pipe.WaitForAsync(_ => true, TimeSpan.FromSeconds(3));
            Assert.True(received, "client never received a visible command");

            using var document = JsonDocument.Parse(pipe.Snapshot()[0]);
            var root = document.RootElement;
            Assert.Equal("visible", root.GetProperty("cmd").GetString());
            Assert.False(root.GetProperty("visible").GetBoolean());
        }
        finally
        {
            Stop(process);
        }
    }

    [Fact]
    public async Task SetMiniStream_sends_the_mini_command_as_json()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);
            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(process.Id));

            Assert.True(await client.SetMiniStreamAsync(true));

            var line = Assert.Single(pipe.Snapshot());
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            Assert.Equal("mini", root.GetProperty("cmd").GetString());
            Assert.True(root.GetProperty("on").GetBoolean());
        }
        finally
        {
            Stop(process);
        }
    }

    [Fact]
    public async Task Refused_text_is_not_reported_as_sent_but_other_commands_are()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);
            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(process.Id))
            {
                RefuseType = true
            };

            Assert.False(await client.TypeTextAsync("hello"));
            Assert.True(await client.SetMiniStreamAsync(true));
        }
        finally
        {
            Stop(process);
        }
    }

    [Fact]
    public async Task SaveReplay_sends_the_replay_save_command_as_json()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);
            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(process.Id));

            Assert.True(await client.SaveReplayAsync());

            var line = Assert.Single(pipe.Snapshot());
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            Assert.Equal("replay.save", root.GetProperty("cmd").GetString());
        }
        finally
        {
            Stop(process);
        }
    }

    [Fact]
    public async Task Keep_alive_reaches_a_window_that_starts_listening_late_and_the_last_value_wins()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);
            var first = client.SetKeepAliveAsync(false);
            var last = client.SetKeepAliveAsync(true);
            await Task.Delay(1500);
            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(process.Id));

            await Task.WhenAll(first, last).WaitAsync(TimeSpan.FromSeconds(8));

            Assert.Equal("{\"cmd\":\"keepalive\",\"enabled\":true}", Assert.Single(pipe.Snapshot()));
        }
        finally
        {
            Stop(process);
        }
    }

    [Fact]
    public async Task Last_SetVisible_call_wins()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);
            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(process.Id));

            client.SetVisible(false);
            client.SetVisible(true);

            var isVisibleCommand = (string line) =>
            {
                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                return root.TryGetProperty("cmd", out var cmd) &&
                       string.Equals(cmd.GetString(), "visible", StringComparison.Ordinal) &&
                       root.TryGetProperty("visible", out var visible) &&
                       visible.GetBoolean();
            };

            Assert.True(await pipe.WaitForAsync(isVisibleCommand, TimeSpan.FromSeconds(3)),
                "client never received the final visible=true command");

            // Give a superseded false command time to show up if it were going to.
            await Task.Delay(300);

            var lines = pipe.Snapshot();
            Assert.NotEmpty(lines);
            using var last = JsonDocument.Parse(lines[^1]);
            var lastRoot = last.RootElement;
            Assert.Equal("visible", lastRoot.GetProperty("cmd").GetString());
            Assert.True(lastRoot.GetProperty("visible").GetBoolean());
        }
        finally
        {
            Stop(process);
        }
    }

    [Fact]
    public async Task Quit_delivered_over_the_pipe_does_not_kill_the_process()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);
            using var pipe = new ClientCommandPipe(QtClientHandshake.PipeName(process.Id));

            await client.RequestQuitAsync();

            Assert.True(await pipe.WaitForAsync(
                line => line.Contains("\"cmd\":\"quit\"", StringComparison.Ordinal),
                TimeSpan.FromSeconds(2)),
                "quit command never arrived over the pipe");

            await Task.Delay(300);
            Assert.False(process.HasExited, "client was terminated despite the pipe accepting quit");
        }
        finally
        {
            Stop(process);
        }
    }

    [Fact]
    public async Task Quit_without_a_pipe_terminates_the_process_with_SIGTERM()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var process = StartSleep();
        try
        {
            var client = new SystemClientProcess(process);

            await client.RequestQuitAsync();

            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(4));
            try
            {
                await process.WaitForExitAsync(timeout.Token);
            }
            catch (OperationCanceledException)
            {
                // Asserted below with the real exit state.
            }

            Assert.True(process.HasExited, "client without a pipe did not exit after SIGTERM");
        }
        finally
        {
            Stop(process);
        }
    }
}
