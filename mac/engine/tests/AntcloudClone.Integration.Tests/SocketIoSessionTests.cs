using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Client;
using AntcloudClone.Infrastructure.Socket;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class SocketIoSessionTests
{
    private static readonly SocketConnectionOptions Options = new() { Token = "test" };

    [Fact]
    public async Task Connect_honors_a_cancelled_token_without_hanging()
    {
        var session = new SocketIoSession("ws://127.0.0.1:9");
        using var cts = new CancellationTokenSource();
        cts.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => session.ConnectAsync(Options, cts.Token));

        await session.DisposeAsync();
    }

    // A connection asks Antcloud for the PC. One that opens by itself can turn the
    // PC on, or keep it on, while the app says that nothing is running.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_cut_connection_never_comes_back_by_itself(bool closedInTheDropEvent)
    {
        using var server = new LocalSocketServer();
        await using var session = new SocketIoSession(server.Url);
        var drops = 0;
        session.Disconnected += (_, _) =>
        {
            Interlocked.Increment(ref drops);
            if (closedInTheDropEvent)
            {
                _ = session.DisconnectAsync();
            }
        };
        await session.ConnectAsync(Options);
        Assert.True(session.IsConnected);

        server.CutAll();
        await WaitUntilAsync(() => Volatile.Read(ref drops) > 0);
        await Task.Delay(3000);

        Assert.Equal(1, server.Connections);
        Assert.Equal(0, server.Open);
        Assert.False(session.IsConnected);
    }

    [Fact]
    public async Task The_first_connection_is_tried_again_until_the_server_answers()
    {
        using var server = new LocalSocketServer { Reachable = false };
        await using var session = new SocketIoSession(server.Url);
        var drops = 0;
        session.Disconnected += (_, _) => Interlocked.Increment(ref drops);

        var connecting = session.ConnectAsync(Options);
        await Task.Delay(1500);
        Assert.False(connecting.IsCompleted);
        server.Reachable = true;
        await connecting.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.True(session.IsConnected);
        Assert.Equal(1, server.Connections);
        Assert.Equal(0, Volatile.Read(ref drops));
    }

    [Fact]
    public async Task Closing_ends_the_attempts_to_connect()
    {
        using var server = new LocalSocketServer { Reachable = false };
        await using var session = new SocketIoSession(server.Url);

        var connecting = session.ConnectAsync(Options);
        await Task.Delay(300);
        await session.DisconnectAsync();
        server.Reachable = true;

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => connecting.WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Equal(0, server.Connections);
    }

    // The server refuses a second connection ("dual") for as long as it holds the
    // first one. Only the controller knows that this answer means nothing here.
    [Fact]
    public async Task A_cut_control_connection_does_not_end_the_stream()
    {
        using var server = new LocalSocketServer
        {
            Greeting = number => [number == 1 ? "42[\"status\",\"done\"]" : "42[\"inactive\",\"dual\"]"]
        };
        var launcher = new FakeClientLauncher();
        var controller = new SessionController(
            new FakeAntcloudApi(),
            new SocketIoSession(server.Url),
            launcher,
            new FakeTokenStore { Token = "refresh" },
            new SystemClock(),
            new SessionControllerOptions { ReconnectSocketRetryDelays = [TimeSpan.FromSeconds(1)] });
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = new StreamSettings() });
        await WaitUntilAsync(() => controller.Snapshot.State == SessionState.Ready);
        var connecting = controller.ConnectAsync(new StreamSettings());
        await WaitUntilAsync(() =>
        {
            if (launcher.LaunchCalls > 0)
            {
                launcher.Process.EmitLine("00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)");
            }

            return controller.Snapshot.State == SessionState.Streaming;
        });
        await connecting;

        server.CutAll();
        await WaitUntilAsync(() => server.Connections >= 2);
        await Task.Delay(1000);

        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.False(launcher.Process.Killed);
    }

    [Fact]
    public async Task A_server_that_goes_silent_counts_as_a_lost_connection()
    {
        using var server = new LocalSocketServer { PingEvery = TimeSpan.FromMilliseconds(200) };
        await using var session = new SocketIoSession(server.Url)
        {
            WatchInterval = TimeSpan.FromMilliseconds(50),
            SilenceMargin = TimeSpan.FromSeconds(1)
        };
        var lost = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        session.Disconnected += (_, reason) => lost.TrySetResult(reason);
        await session.ConnectAsync(Options);

        await Task.Delay(3000);
        Assert.False(lost.Task.IsCompleted);
        Assert.True(session.IsConnected);

        server.Pinging = false;
        Assert.Contains("no sign", await lost.Task.WaitAsync(TimeSpan.FromSeconds(10)));
        Assert.False(session.IsConnected);
    }

    [Theory]
    [InlineData(false)] // after its very first ping
    [InlineData(true)] // before the first one, on a second connection
    public async Task A_connection_that_goes_silent_early_counts_as_lost_too(bool second)
    {
        using var server = new LocalSocketServer { PingEvery = TimeSpan.FromMilliseconds(700) };
        await using var session = new SocketIoSession(server.Url)
        {
            WatchInterval = TimeSpan.FromMilliseconds(50),
            SilenceMargin = TimeSpan.FromMilliseconds(500)
        };
        var lost = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        session.Disconnected += (_, reason) => lost.TrySetResult(reason);
        await session.ConnectAsync(Options);
        await WaitUntilAsync(() => session.SinceHeartbeat is not null);
        server.Pinging = false;
        if (second)
        {
            await session.ConnectAsync(Options);
            Assert.Null(session.SinceHeartbeat);
        }

        Assert.Contains("no sign", await lost.Task.WaitAsync(TimeSpan.FromSeconds(10)));
        Assert.False(session.IsConnected);
    }

    // Without internet the goodbye is never answered, and Stop waits for this call.
    [Fact]
    public async Task Closing_does_not_wait_for_a_server_that_went_silent()
    {
        using var silent = new ManualResetEventSlim();
        using var server = new LocalSocketServer
        {
            Greeting = _ =>
            {
                silent.Wait();
                return [];
            }
        };
        await using var session = new SocketIoSession(server.Url);
        await session.ConnectAsync(Options);

        try
        {
            await session.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(10));
        }
        finally
        {
            silent.Set();
        }

        Assert.False(session.IsConnected);
    }

    private static async Task WaitUntilAsync(Func<bool> condition)
    {
        for (var i = 0; i < 100 && !condition(); i++)
        {
            await Task.Delay(100);
        }

        Assert.True(condition());
    }
}
