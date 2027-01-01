using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;
using Setup = AntcloudClone.Core.Tests.SessionSetup;

namespace AntcloudClone.Core.Tests;

/// <summary>
/// What happens when something comes in between: a Stop while a stream is being
/// opened, a lost connection, a sign-out, a sign-in store that refuses to write.
/// What the user sees about the PC must stay true in every one of these.
/// </summary>
public class SessionControllerInterruptionTests
{
    private const string VideoLine = SessionSetup.VideoLine;
    private static readonly TimeSpan Soon = TimeSpan.FromSeconds(5);

    private static StreamSettings Settings => SessionSetup.Settings;

    /// <summary>A server that never answers once <see cref="Mute"/> is set, as without internet.</summary>
    private sealed class MuteSocket : ISocketSession
    {
        private readonly FakeSocketSession _inner;

        public MuteSocket(FakeSocketSession inner) => _inner = inner;

        public bool Mute { get; set; }
        public bool IsConnected => _inner.IsConnected;

        public event EventHandler<SocketEvent>? EventReceived
        {
            add => _inner.EventReceived += value;
            remove => _inner.EventReceived -= value;
        }

        public event EventHandler<string>? Disconnected
        {
            add => _inner.Disconnected += value;
            remove => _inner.Disconnected -= value;
        }

        public Task ConnectAsync(SocketConnectionOptions options, CancellationToken ct = default)
            => _inner.ConnectAsync(options, ct);

        public Task EmitAsync(string eventName, object? payload, CancellationToken ct = default)
            => Mute ? Task.Delay(Timeout.Infinite, ct) : _inner.EmitAsync(eventName, payload, ct);

        public Task DisconnectAsync(CancellationToken ct = default)
            => Mute ? Task.Delay(Timeout.Infinite, ct) : _inner.DisconnectAsync(ct);

        public ValueTask DisposeAsync() => _inner.DisposeAsync();
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Stop_while_a_connect_is_getting_ready_is_not_undone_by_it(bool renewingSignIn)
    {
        var t = await new Setup().HoldAsync();
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var checks = t.Api.CheckConnectionCalls;
        t.Api.RefreshStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        if (renewingSignIn)
        {
            t.Api.RefreshGate = gate;
        }
        else
        {
            t.Api.CheckConnectionGate = gate;
        }

        var connecting = t.Controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => renewingSignIn
            ? t.Api.RefreshStarted.Task.IsCompleted
            : t.Api.CheckConnectionCalls > checks);
        await t.Controller.StopAsync();
        gate.SetResult();
        await connecting.WaitAsync(Soon);

        Assert.Equal(SessionState.Cooldown, t.State);
        Assert.Null(t.Controller.Snapshot.Error);
        Assert.Equal(2, t.Launcher.LaunchCalls);
        Assert.All(t.Launcher.Processes, client => Assert.True(client.HasExited));
        Assert.False(t.Socket.IsConnected);
    }

    // The hidden stream is closed first, so giving up here would cost the PC.
    [Fact]
    public async Task Continue_goes_on_when_Antcloud_cannot_say_whether_the_old_stream_is_gone()
    {
        var t = await new Setup().HoldAsync();
        t.Api.CheckConnectionException = new HttpRequestException("no network");
        t.Launcher.LaunchGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var connecting = t.Controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => t.Launcher.LaunchCalls == 3 || connecting.IsCompleted);
        t.Api.CheckConnectionException = null;
        t.Launcher.LaunchGate.SetResult();
        await connecting.WaitAsync(Soon);

        Assert.Equal(SessionState.Streaming, t.State);
        Assert.Equal(3, t.Launcher.LaunchCalls);
    }

    [Fact]
    public async Task Continue_that_fails_before_the_new_stream_brings_the_hidden_one_back()
    {
        var t = await new Setup().HoldAsync();
        t.Clock.DelayHandler = (_, ct) => Task.Delay(Timeout.Infinite, ct);
        t.Controller.SetHoldTimer(10);
        var off = t.Controller.HoldStopAt;
        Assert.NotNull(off);
        await Task.Delay(50);
        t.Clock.DelayHandler = null;
        var checks = t.Api.CheckConnectionCalls;
        t.Api.CheckConnectionGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var cancelled = new CancellationTokenSource();

        var connecting = t.Controller.ConnectAsync(Settings, cancelled.Token);
        await Wait.UntilAsync(() => t.Api.CheckConnectionCalls > checks);
        Assert.True(t.Launcher.Process.HasExited);
        await t.ReplaceByHoldAsync(cancelled.Cancel);

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => connecting);
        Assert.Equal(off, t.Controller.HoldStopAt);
        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.False(t.Launcher.Process.HasExited);
        Assert.False(t.Launcher.Process.Visible);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task The_last_timer_choice_during_detach_survives_a_cancelled_connect(bool clear)
    {
        var t = await new Setup().HoldAsync();
        t.Clock.DelayHandler = (delay, ct) =>
            delay >= TimeSpan.FromMinutes(1) ? Task.Delay(Timeout.Infinite, ct) : Task.CompletedTask;
        t.Controller.SetHoldTimer(10);
        var checks = t.Api.CheckConnectionCalls;
        t.Api.CheckConnectionGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var cancelled = new CancellationTokenSource();
        var connecting = t.Controller.ConnectAsync(Settings, cancelled.Token);
        await Wait.UntilAsync(() => t.Api.CheckConnectionCalls > checks);

        t.Controller.SetHoldTimer(30);
        DateTimeOffset? due = t.Clock.UtcNow.AddMinutes(30);
        Assert.Equal(due, t.Controller.HoldStopAt);
        if (clear)
        {
            t.Controller.SetHoldTimer(0);
            due = null;
        }

        cancelled.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => connecting);
        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.Equal(due, t.Controller.HoldStopAt);
        t.Controller.Shutdown();
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_timer_that_expires_during_detach_only_stops_a_PC_that_stays_held(bool resume)
    {
        var t = await new Setup().HoldAsync();
        t.Clock.DelayHandler = (delay, ct) =>
            delay >= TimeSpan.FromMinutes(1) ? Task.Delay(Timeout.Infinite, ct) : Task.CompletedTask;
        t.Controller.SetHoldTimer(1);
        var checks = t.Api.CheckConnectionCalls;
        var answer = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        t.Api.CheckConnectionGate = answer;
        using var cancelled = new CancellationTokenSource();
        var connecting = t.Controller.ConnectAsync(Settings, cancelled.Token);
        await Wait.UntilAsync(() => t.Api.CheckConnectionCalls > checks);
        t.Clock.UtcNow = t.Clock.UtcNow.AddSeconds(70);
        Assert.Null(t.Controller.LastStopReason);

        if (resume)
        {
            answer.SetResult();
            await connecting.WaitAsync(Soon);
            Assert.Equal(SessionState.Streaming, t.State);
            Assert.Null(t.Controller.LastStopReason);
        }
        else
        {
            cancelled.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => connecting);
            await Wait.UntilAsync(() => t.State == SessionState.Cooldown);
            Assert.Equal("stopped", t.Controller.LastStopReason);
        }

        Assert.Null(t.Controller.HoldStopAt);
        t.Controller.Shutdown();
    }

    [Fact]
    public async Task Leaving_during_pairing_restores_the_hold_timer()
    {
        var t = await new Setup().HoldAsync();
        var armed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var count = 0;
        t.Clock.DelayHandler = (delay, ct) =>
        {
            if (delay == TimeSpan.FromMinutes(10) && Interlocked.Increment(ref count) == 2)
            {
                armed.SetResult();
            }

            return delay >= TimeSpan.FromMinutes(1) ? Task.Delay(Timeout.Infinite, ct) : Task.CompletedTask;
        };
        t.Controller.SetHoldTimer(10);
        await Wait.UntilAsync(() => Volatile.Read(ref count) == 1);
        var off = t.Controller.HoldStopAt;
        t.Controller.Diagnostic += (_, message) =>
        {
            if (message == "waiting for vm connection status")
            {
                t.Api.CheckConnectionGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            }
        };

        var connecting = t.Controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => t.State == SessionState.Connecting && t.Launcher.Process.IsHeard);
        t.Launcher.Process.EmitLine("Detected quit key combo");
        t.Launcher.Process.Exit();
        await connecting.WaitAsync(Soon);

        await armed.Task.WaitAsync(Soon);
        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.Equal(off, t.Controller.HoldStopAt);
        t.Controller.Shutdown();
    }

    /// <summary>Keychain locked and the question answered with Cancel.</summary>
    private sealed class RefusingTokenStore : ITokenStore
    {
        public Task<string?> LoadRefreshTokenAsync(CancellationToken ct = default)
            => Task.FromResult<string?>("old-refresh");

        public Task SaveRefreshTokenAsync(string token, CancellationToken ct = default)
            => Task.FromException(new InvalidOperationException("could not save"));

        public Task ClearAsync(CancellationToken ct = default)
            => Task.FromException(new InvalidOperationException("could not remove"));
    }

    [Fact]
    public async Task Stop_finishes_when_the_server_never_answers()
    {
        var inner = new FakeSocketSession();
        var socket = new MuteSocket(inner);
        var t = new Setup(
            new SessionControllerOptions { PinFactory = () => 1234, StopMessageLimit = TimeSpan.FromMilliseconds(50) },
            socket);
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        inner.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => t.State == SessionState.Ready);
        await t.Controller.ConnectAsync(Settings);
        socket.Mute = true;

        await t.Controller.StopAsync().WaitAsync(Soon);

        Assert.Equal(SessionState.Cooldown, t.State);
        Assert.True(t.Launcher.Process.Killed);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task An_adopted_client_survives_a_socket_drop_but_only_retries_with_video(bool hidden)
    {
        var t = new Setup();
        var client = new FakeClientProcess(startedHidden: hidden);
        t.Launcher.AttachResult = client;
        await t.Controller.LoginWithRefreshAsync();
        Assert.True(await t.Controller.AdoptRunningClientAsync());
        var connects = t.Socket.ConnectCalls;
        t.Socket.Emits.Clear();
        var secondDelay = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var resume = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var delays = 0;
        t.Clock.DelayHandler = (_, ct) =>
        {
            if (Interlocked.Increment(ref delays) == 1)
            {
                return Task.CompletedTask;
            }

            secondDelay.TrySetResult();
            return resume.Task.WaitAsync(ct);
        };
        t.Socket.ConnectedCallback = () => t.Socket.Raise(new NewConnectionEvent(2, true));

        t.Socket.RaiseDisconnected("transport close");
        await secondDelay.Task.WaitAsync(Soon);
        Assert.False(client.HasExited);
        Assert.Equal(connects, t.Socket.ConnectCalls);

        client.EmitLine(VideoLine);
        resume.SetResult();
        await Wait.UntilAsync(() => t.Socket.Emits.Any(e => Equals(e.Payload, "video")));
        Assert.Equal(hidden ? SessionState.KeepAlive : SessionState.Streaming, t.State);
        t.Controller.Shutdown();
    }

    [Fact]
    public async Task A_lost_connection_does_not_end_keeping_the_PC_on()
    {
        var t = await new Setup().HoldAsync();
        var hold = t.Launcher.Process;
        var connects = t.Socket.ConnectCalls;
        t.Socket.Emits.Clear();
        t.Socket.ConnectedCallback = () => t.Socket.Raise(new NewConnectionEvent(2, true));

        t.Socket.RaiseDisconnected("transport close");
        await Wait.UntilAsync(() => t.Socket.Emits.Any(e => Equals(e.Payload, "video")));

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.Null(t.Controller.Snapshot.Error);
        Assert.False(hold.HasExited);
        Assert.Equal(2, t.Launcher.LaunchCalls);
        Assert.Equal(connects + 1, t.Socket.ConnectCalls);
        // The hidden stream stays small; the full picture is for someone watching.
        var sent = t.Socket.Emits.First(e => e.Name == "setstream").Payload;
        Assert.Equal(StreamSettingsFormatter.ToStreamString(Settings with { Fps = 10, BitrateKbps = 500 }), sent);
    }

    [Fact]
    public async Task The_kept_PC_gets_its_heartbeat_back_with_the_connection()
    {
        var t = await new Setup(new SessionControllerOptions
        {
            PinFactory = () => 1234,
            KeepAliveHeartbeatInterval = TimeSpan.FromMilliseconds(100)
        }).HoldAsync();
        t.Socket.ConnectException = new InvalidOperationException("no internet");
        var tries = 0;
        t.Clock.DelayHandler = async (_, ct) =>
        {
            // The heartbeat has time to notice the missing connection.
            await Task.Delay(300, ct);
            if (Interlocked.Increment(ref tries) == 2)
            {
                t.Socket.ConnectException = null;
            }
        };
        t.Socket.ConnectedCallback = () => t.Socket.Raise(new NewConnectionEvent(2, true));
        t.Socket.RaiseDisconnected("transport close");

        await Wait.UntilAsync(() => t.Socket.IsConnected);
        await Task.Delay(100);
        t.Socket.Emits.Clear();

        await Wait.UntilAsync(() => t.Socket.Emits.Any(e => Equals(e.Payload, "video")));
        Assert.Equal(SessionState.KeepAlive, t.State);
    }

    [Fact]
    public async Task Continue_works_while_the_connection_is_still_lost()
    {
        var t = await new Setup().HoldAsync();
        t.Socket.ConnectException = new InvalidOperationException("no internet");
        t.Socket.RaiseDisconnected("transport close");
        Assert.Equal(SessionState.KeepAlive, t.State);

        await t.Controller.ConnectAsync(Settings).WaitAsync(Soon);

        Assert.Equal(SessionState.Streaming, t.State);
        Assert.Equal(3, t.Launcher.LaunchCalls);
        Assert.False(t.Launcher.Process.HasExited);
    }

    // Neither a stream nor a connection: the PC goes off, and the state says so.
    [Fact]
    public async Task A_hidden_stream_that_ends_without_a_connection_is_not_shown_as_kept_on()
    {
        var t = await new Setup().HoldAsync();
        t.Socket.ConnectException = new InvalidOperationException("no internet");
        t.Socket.RaiseDisconnected("transport close");
        Assert.Equal(SessionState.KeepAlive, t.State);

        t.Launcher.Process.Exit();

        await Wait.UntilAsync(() => t.State == SessionState.Idle);
        Assert.Equal("client exited and socket was gone", t.Controller.LastStopReason);
    }

    [Fact]
    public async Task The_connection_is_asked_for_as_long_as_the_stream_runs()
    {
        var t = await new Setup(new SessionControllerOptions
        {
            PinFactory = () => 1234,
            ReconnectSocketRetryInterval = TimeSpan.FromMilliseconds(20)
        }).StreamAsync();
        var connects = t.Socket.ConnectCalls;
        t.Socket.ConnectException = new InvalidOperationException("no internet");
        t.Socket.RaiseDisconnected("transport close");

        await Wait.UntilAsync(() => t.Socket.ConnectCalls > connects + 6);
        t.Socket.ConnectException = null;
        await Wait.UntilAsync(() => t.Socket.IsConnected);

        Assert.Equal(SessionState.Streaming, t.State);
    }

    [Fact]
    public async Task A_stream_that_began_without_a_connection_gets_one_later()
    {
        var t = new Setup(new SessionControllerOptions
        {
            PinFactory = () => 1234,
            ReconnectSocketRetryInterval = TimeSpan.FromMilliseconds(20)
        });
        await t.Controller.LoginWithRefreshAsync();
        Assert.True(await t.Controller.TryOfferReconnectAsync());
        t.Socket.ConnectException = new InvalidOperationException("refused");
        await t.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, t.State);
        Assert.False(t.Socket.IsConnected);
        var connects = t.Socket.ConnectCalls;
        t.Socket.ConnectException = null;

        // Without a picture nothing proves that the PC is still ours.
        await Task.Delay(100);
        Assert.Equal(connects, t.Socket.ConnectCalls);

        t.Launcher.Process.EmitLine(VideoLine);
        await Wait.UntilAsync(() => t.Socket.IsConnected);
        Assert.Equal(SessionState.Streaming, t.State);
    }

    [Fact]
    public async Task The_window_can_be_hidden_without_a_connection()
    {
        var t = await new Setup().StreamAsync();
        t.Socket.ConnectException = new InvalidOperationException("no internet");
        t.Socket.RaiseDisconnected("transport close");

        t.Launcher.Process.EmitLine("Antcloud keepalive hide requested");

        await Wait.UntilAsync(() => t.State == SessionState.KeepAlive && t.Controller.Snapshot.LeavePrompt);
        Assert.False(t.Launcher.Process.Visible);
        Assert.False(t.Launcher.Process.HasExited);
    }

    [Fact]
    public async Task A_running_PC_can_be_kept_on_without_opening_the_stream()
    {
        var t = new Setup();
        await t.Controller.LoginWithRefreshAsync();
        Assert.True(await t.Controller.TryOfferReconnectAsync());
        Assert.False(t.Socket.IsConnected);

        await t.ReplaceByHoldAsync(() => _ = t.Controller.EnableKeepAliveAsync(Settings));

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.True(t.Controller.Snapshot.KeepAliveEnabled);
        Assert.False(t.Launcher.Process.Visible);
        Assert.False(t.Launcher.Process.HasExited);
    }

    [Fact]
    public async Task A_PC_that_cannot_be_kept_on_is_not_shown_as_kept_on()
    {
        var t = new Setup();
        await t.Controller.LoginWithRefreshAsync();
        Assert.True(await t.Controller.TryOfferReconnectAsync());
        t.Launcher.LaunchException = new InvalidOperationException("no window");

        await t.Controller.EnableKeepAliveAsync(Settings);

        await Wait.UntilAsync(() => t.State == SessionState.Idle);
        Assert.Equal("client exited and socket was gone", t.Controller.LastStopReason);
    }

    // The wait for the previous session takes up to 92 seconds.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_start_that_still_waits_is_over_after_a_stop_or_a_sign_out(bool signOut)
    {
        var t = await WaitingForLeaseAsync();
        var connects = t.Setup.Socket.ConnectCalls;

        if (signOut)
        {
            await t.Setup.Controller.LogoutAsync();
            await t.Setup.Controller.LoginAsync("a@b.c", "test");
        }
        else
        {
            await t.Setup.Controller.StopAsync();
        }

        // Over at once, not only when the wait would have ended.
        await t.Start.WaitAsync(Soon);
        t.Lease.TrySetResult();
        await Task.Delay(50);

        Assert.Equal(signOut ? SessionState.Idle : SessionState.Cooldown, t.Setup.State);
        Assert.Equal(connects, t.Setup.Socket.ConnectCalls);
    }

    [Fact]
    public async Task A_stop_during_the_lease_wait_keeps_the_cooldown_it_had()
    {
        var t = await WaitingForLeaseAsync();
        var cooldown = new DateTimeOffset(2026, 10, 27, 17, 59, 0, TimeSpan.Zero);
        var field = typeof(SessionController).GetField(
            "_lastShutdown", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!;
        field.SetValue(t.Setup.Controller, cooldown);
        var connects = t.Setup.Socket.ConnectCalls;

        var result = await t.Setup.Controller.StopWithResultAsync().WaitAsync(Soon);
        t.Lease.TrySetResult();
        await t.Start.WaitAsync(Soon);

        Assert.False(result.Sent);
        Assert.True(result.Cancelled);
        Assert.Equal(SessionState.Cooldown, t.Setup.State);
        Assert.False(t.Setup.Controller.Snapshot.StartWaits);
        Assert.Null(t.Setup.Controller.Snapshot.Error);
        Assert.Equal(cooldown, field.GetValue(t.Setup.Controller));
        Assert.Equal(connects, t.Setup.Socket.ConnectCalls);
    }

    [Fact]
    public async Task A_stop_during_the_wait_in_line_keeps_the_PC_an_earlier_session_left()
    {
        var store = new InMemoryHeldSessionStore();
        var left = new HeldSessionRecord(
            "203.0.113.143", new DateTimeOffset(2026, 10, 27, 17, 0, 0, TimeSpan.Zero));
        store.Save(left);
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var clock = new FakeClock();
        var controller = new SessionController(
            api,
            socket,
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            clock,
            new SessionControllerOptions { PinFactory = () => 1234 },
            new FakeVmAddressResolver { Handler = _ => null },
            store);
        var diagnostics = new List<string>();
        controller.Diagnostic += (_, message) => { lock (diagnostics) diagnostics.Add(message); };
        await controller.LoginWithRefreshAsync();
        clock.DelayHandler = (_, ct) => Task.Delay(Timeout.Infinite, ct);
        await controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Assert.True(socket.IsConnected);

        socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() => controller.Snapshot.QueuePosition == -1 &&
                                    !socket.IsConnected && clock.Delays.Count > 0);

        var result = await controller.StopWithResultAsync().WaitAsync(Soon);

        Assert.False(result.Sent);
        Assert.True(result.Cancelled);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
        Assert.Equal(left, store.Load());
        Assert.DoesNotContain(diagnostics, message => message.Contains("stop did not reach"));
    }

    [Fact]
    public async Task The_end_of_a_cooldown_does_not_hide_a_start_that_still_waits()
    {
        var t = await WaitingForLeaseAsync();

        t.Setup.Controller.EndCooldown();
        Assert.Equal(SessionState.Cooldown, t.Setup.State);

        t.Lease.SetResult();
        await t.Start.WaitAsync(Soon);
        Assert.Equal(SessionState.Starting, t.Setup.State);
    }

    private static async Task<(Setup Setup, Task Start, TaskCompletionSource Lease)> WaitingForLeaseAsync()
    {
        var t = await new Setup().StreamAsync();
        t.Socket.Raise(new InactiveEvent("vmissue"));
        await Wait.UntilAsync(() => t.State == SessionState.Error);
        t.Api.VmIp = string.Empty; // no running PC to go back to
        t.Controller.DismissError();
        var lease = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        t.Clock.DelayHandler = (delay, ct) =>
            delay >= TimeSpan.FromSeconds(90) ? lease.Task.WaitAsync(ct) : Task.CompletedTask;

        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await Wait.UntilAsync(() => t.State == SessionState.Cooldown);
        return (t, start, lease);
    }

    [Fact]
    public async Task Stop_while_a_start_renews_the_sign_in_keeps_the_PC_off()
    {
        var t = new Setup();
        await t.Controller.LoginWithRefreshAsync();
        t.Api.RefreshStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        t.Api.RefreshGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await t.Api.RefreshStarted.Task.WaitAsync(Soon);

        await t.Controller.StopAsync();
        t.Api.RefreshGate.SetResult();
        await start.WaitAsync(Soon);

        // No PC was asked for, so there is none to wait for either.
        Assert.Equal(SessionState.Idle, t.State);
        Assert.Equal(0, t.Socket.ConnectCalls);
    }

    [Fact]
    public async Task A_sign_out_during_a_stop_stays_signed_out()
    {
        var t = await new Setup().StreamAsync();
        var video = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var asked = false;
        t.Controller.BeforeClientStop = () =>
        {
            asked = true;
            return video.Task;
        };
        t.Clock.DelayHandler = (_, ct) => Task.Delay(Timeout.Infinite, ct);
        var stop = t.Controller.StopAsync();
        await Wait.UntilAsync(() => asked);

        await t.Controller.LogoutAsync();
        video.SetResult();
        await stop.WaitAsync(Soon);

        Assert.Equal(SessionState.LoggedOut, t.State);
        Assert.True(t.Launcher.Process.Killed);
    }

    [Fact]
    public async Task A_start_that_fails_before_it_begins_shows_the_error()
    {
        var t = new Setup();
        await t.Controller.LoginWithRefreshAsync();
        t.Api.RefreshGate = new TaskCompletionSource();
        t.Api.RefreshGate.SetException(new AntcloudApiException("refresh failed.", 502));

        await Assert.ThrowsAsync<AntcloudApiException>(
            () => t.Controller.StartAsync(new StartSessionOptions { Settings = Settings }));

        Assert.Equal(SessionState.Error, t.State);
        Assert.Contains("HTTP 502", t.Controller.Snapshot.Error);
    }

    [Fact]
    public async Task A_sign_in_that_cannot_be_saved_still_works()
    {
        var t = new Setup(tokens: new RefusingTokenStore());

        await t.Controller.LoginAsync("a@b.c", "test");
        Assert.Equal(SessionState.Idle, t.State);

        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Assert.Equal(SessionState.Starting, t.State);
        // The stored one was used up by the sign-in.
        Assert.Equal("rotated-refresh", t.Api.LastRefreshToken);

        await t.Controller.LogoutAsync();
        Assert.Equal(SessionState.LoggedOut, t.State);
        Assert.False(t.Socket.IsConnected);
    }

    // The client may report the end of its connection before it closes.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Leaving_the_stream_asks_once_what_to_do_with_the_PC(bool reportsTheEnd)
    {
        var t = await new Setup().StreamAsync();
        Assert.Equal(StreamLeaveAction.Ask, t.Controller.LeaveAction);

        var window = t.Launcher.Process;
        await t.ReplaceByHoldAsync(() =>
        {
            window.EmitLine("00:01:00 - Detected quit key combo: Ctrl+F9");
            if (reportsTheEnd)
            {
                window.EmitLine("00:01:00 - Connection terminated: 0");
            }

            window.Exit();
        });
        Assert.True(t.Controller.Snapshot.LeavePrompt);

        await t.Controller.ResolveLeaveAsync(keep: true);
        await t.ReplaceByHoldAsync(() => t.Launcher.Process.Exit());

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.False(t.Controller.Snapshot.LeavePrompt);
    }

    [Fact]
    public async Task Only_a_stream_that_keeps_the_PC_on_starts_without_a_window()
    {
        var t = await new Setup().HoldAsync();
        Assert.False(t.Launcher.Processes[0].StartedHidden);
        Assert.True(t.Launcher.Processes[1].StartedHidden);

        await t.Controller.ConnectAsync(Settings);

        Assert.Equal(SessionState.Streaming, t.State);
        Assert.Equal(3, t.Launcher.Processes.Count);
        Assert.False(t.Launcher.Process.StartedHidden);
        Assert.True(t.Launcher.Process.Visible);
    }

    [Theory]
    [InlineData(StreamLeaveAction.Keep)]
    [InlineData(StreamLeaveAction.Ask)]
    public async Task Leaving_the_stream_keeps_the_PC_on_without_a_connection(StreamLeaveAction action)
    {
        var t = await new Setup().StreamAsync();
        t.Controller.LeaveAction = action;
        t.Socket.ConnectException = new InvalidOperationException("no internet");
        t.Socket.RaiseDisconnected("transport close");

        await t.ReplaceByHoldAsync(() =>
        {
            t.Launcher.Process.EmitLine("00:01:00 - Detected quit key combo: Ctrl+F9");
            t.Launcher.Process.Exit();
        });

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.Equal(action == StreamLeaveAction.Ask, t.Controller.Snapshot.LeavePrompt);
    }

    [Theory]
    [InlineData(StreamLeaveAction.Stop, true)]
    [InlineData(StreamLeaveAction.Keep, true)]
    [InlineData(StreamLeaveAction.Ask, true)]
    [InlineData(StreamLeaveAction.Keep, false)]
    [InlineData(StreamLeaveAction.Ask, false)]
    public async Task Leaving_a_stream_that_is_still_connecting_does_what_was_chosen(
        StreamLeaveAction action, bool controlConnection)
    {
        var t = new Setup();
        t.Controller.LeaveAction = action;
        var (connect, answer) = await t.ConnectingAsync(controlConnection);
        Assert.Equal(controlConnection, t.Socket.IsConnected);

        void Leave()
        {
            t.Launcher.Processes[0].EmitLine("00:00:05 - SDL Info (0): Detected quit key combo");
            t.Launcher.Processes[0].Exit();
            t.Api.CheckConnectionGate = null;
            answer.TrySetResult();
        }

        if (action == StreamLeaveAction.Stop)
        {
            Leave();
            await connect.WaitAsync(Soon);
            await Wait.UntilAsync(() => t.State == SessionState.Cooldown);
            Assert.Contains(t.Socket.Emits, e => e.Name == "closestream");
            Assert.False(t.Socket.IsConnected);
            Assert.Single(t.Launcher.Processes);
            return;
        }

        await t.ReplaceByHoldAsync(Leave);
        await connect.WaitAsync(Soon);

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.Equal(action == StreamLeaveAction.Ask, t.Controller.Snapshot.LeavePrompt);
        Assert.Equal(2, t.Launcher.Processes.Count);
    }

    [Theory]
    [InlineData(StreamLeaveAction.Keep)]
    [InlineData(StreamLeaveAction.Ask)]
    public async Task A_stream_that_was_hidden_while_connecting_stays_hidden(StreamLeaveAction action)
    {
        var t = new Setup();
        t.Controller.LeaveAction = action;
        var (connect, answer) = await t.ConnectingAsync();
        var window = t.Launcher.Process;
        window.EmitLine(VideoLine);

        window.EmitLine("00:00:05 - SDL Info (0): Antcloud keepalive hide requested");
        await Wait.UntilAsync(() => t.State == SessionState.KeepAlive && !window.Visible);
        t.Api.CheckConnectionGate = null;
        answer.TrySetResult();
        await connect.WaitAsync(Soon);

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.False(window.Visible);
        Assert.False(window.HasExited);
        Assert.Equal(action == StreamLeaveAction.Ask, t.Controller.Snapshot.LeavePrompt);
        Assert.Single(t.Launcher.Processes);

        await t.Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, t.State);
        Assert.True(window.Visible);
    }

    [Theory]
    [InlineData(StreamLeaveAction.Ask, false)]
    [InlineData(StreamLeaveAction.Keep, true)]
    public async Task A_stream_that_ends_by_itself_or_with_a_fixed_answer_asks_nothing(StreamLeaveAction action, bool left)
    {
        var t = await new Setup().StreamAsync();
        t.Controller.LeaveAction = action;

        await t.ReplaceByHoldAsync(() =>
        {
            if (left)
            {
                t.Launcher.Process.EmitLine("00:01:00 - Detected quit key combo: Ctrl+F9");
            }

            t.Launcher.Process.Exit();
        });

        Assert.False(t.Controller.Snapshot.LeavePrompt);
    }
}
