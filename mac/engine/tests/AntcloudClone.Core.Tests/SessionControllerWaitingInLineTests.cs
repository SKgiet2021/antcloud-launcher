using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>
/// A wait in line can last for hours, so the sign-in it began with is renewed
/// before the next request, and answers that asking again cannot change end it.
/// </summary>
public class SessionControllerWaitingInLineTests
{
    private static StreamSettings Settings => SessionSetup.Settings;

    /// <summary>With <paramref name="signInGetsOld"/> 11 minutes pass, with <paramref name="clockSetBack"/> the clock goes back 11 minutes, before the first new request.</summary>
    private static SessionSetup QueueSetup(bool signInGetsOld = false, bool clockSetBack = false)
    {
        var retry = TimeSpan.FromMilliseconds(10);
        var t = new SessionSetup(new SessionControllerOptions
        {
            PinFactory = () => 1234,
            CapacityRetryDelays = new[] { retry }
        });
        t.Clock.DelayHandler = (delay, ct) =>
        {
            if (signInGetsOld && delay == retry)
            {
                signInGetsOld = false;
                t.Clock.UtcNow = t.Clock.UtcNow.AddMinutes(11);
            }

            if (clockSetBack && delay == retry)
            {
                clockSetBack = false;
                t.Clock.UtcNow = t.Clock.UtcNow.AddMinutes(-11);
            }

            return delay == TimeSpan.FromMilliseconds(250) ? Task.Delay(20, ct) : Task.Delay(1, ct);
        };
        return t;
    }

    private static async Task<SessionSetup> WaitingAtTheNextProbeAsync()
    {
        var t = QueueSetup();
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        t.Socket.Raise(new InactiveEvent("serversfull"));
        await Wait.UntilAsync(() =>
            t.Socket.ConnectCalls >= 2 &&
            t.Socket.IsConnected &&
            t.Controller.Snapshot.QueuePosition == -1);
        return t;
    }

    [Fact]
    public async Task A_failed_stop_as_the_probe_gets_a_PC_is_not_a_queue_cancellation()
    {
        var t = await WaitingAtTheNextProbeAsync();
        t.Socket.EmitGate = name => name == "closestream"
            ? Task.FromException(new IOException()) : Task.CompletedTask;
        Task<StopResult>? stop = null;
        t.Controller.SnapshotChanged += (_, s) =>
        {
            if (s.State == SessionState.Booting && s.QueuePosition is null)
                stop ??= t.Controller.StopWithResultAsync();
        };

        t.Socket.Raise(new StatusEvent("starting"));
        var result = await stop!;
        Assert.False(result.Sent);
        Assert.False(result.Cancelled);
        Assert.Equal(SessionState.Cooldown, t.State);
        Assert.Equal("stopNotSent", t.Controller.Snapshot.Error);
    }

    [Fact]
    public async Task An_old_sign_in_is_renewed_before_the_next_request_in_line()
    {
        var t = QueueSetup(signInGetsOld: true);
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        var refreshes = t.Api.RefreshCalls;
        t.Api.RefreshResult = new RefreshResult("renewed-access", "second-refresh");

        t.Socket.Raise(new InactiveEvent("serversfull"));

        await Wait.UntilAsync(() =>
            t.Api.RefreshCalls > refreshes &&
            t.Socket.ConnectCalls >= 2 &&
            t.Socket.IsConnected);
        Assert.Equal(refreshes + 1, t.Api.RefreshCalls);
        Assert.Equal("renewed-access", t.Socket.LastOptions?.Token);
        Assert.Equal(SessionState.Starting, t.State);
        Assert.Equal(-1, t.Controller.Snapshot.QueuePosition);
        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task A_refused_renewal_ends_the_wait_with_an_error()
    {
        var t = QueueSetup(signInGetsOld: true);
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        var connects = t.Socket.ConnectCalls;
        t.Api.RefreshGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        t.Api.RefreshGate.SetException(new HttpRequestException("HTTP 401 Unauthorized"));

        t.Socket.Raise(new InactiveEvent("serversfull"));

        await Wait.UntilAsync(() => t.State == SessionState.Error, 10_000);
        Assert.Contains("HTTP 401", t.Controller.Snapshot.Error);
        Assert.Equal(connects, t.Socket.ConnectCalls);
    }

    [Theory]
    [InlineData("planover", true)]
    [InlineData("vmissue", false)]
    public async Task An_answer_in_line_ends_the_wait_only_when_asking_again_cannot_help(
        string answer,
        bool ends)
    {
        var t = await WaitingAtTheNextProbeAsync();
        var probes = t.Socket.ConnectCalls;

        t.Socket.Raise(new InactiveEvent(answer));

        if (ends)
        {
            await Wait.UntilAsync(() => t.State == SessionState.Error, 10_000);
            Assert.Contains(answer, t.Controller.Snapshot.Error);
            return;
        }

        await Wait.UntilAsync(() => t.Socket.ConnectCalls > probes && t.Socket.IsConnected);
        Assert.Equal(SessionState.Starting, t.State);
        Assert.Equal(-1, t.Controller.Snapshot.QueuePosition);
        Assert.Null(t.Controller.Snapshot.Error);
        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task Wrong_token_renews_the_sign_in_once_and_then_ends_the_wait()
    {
        var t = await WaitingAtTheNextProbeAsync();
        var refreshes = t.Api.RefreshCalls;
        var probes = t.Socket.ConnectCalls;
        t.Api.RefreshResult = new RefreshResult("renewed-access", "second-refresh");
        t.Clock.UtcNow = t.Clock.UtcNow.AddMinutes(2);

        t.Socket.Raise(new InactiveEvent("wrongtoken"));

        await Wait.UntilAsync(() =>
            t.Api.RefreshCalls > refreshes &&
            t.Socket.ConnectCalls > probes &&
            t.Socket.IsConnected);
        Assert.Equal(refreshes + 1, t.Api.RefreshCalls);
        Assert.Equal("renewed-access", t.Socket.LastOptions?.Token);
        Assert.Equal(SessionState.Starting, t.State);
        Assert.Null(t.Controller.Snapshot.Error);

        t.Socket.Raise(new InactiveEvent("wrongtoken"));

        await Wait.UntilAsync(() => t.State == SessionState.Error, 10_000);
        Assert.Contains("wrongtoken", t.Controller.Snapshot.Error);
    }

    [Fact]
    public async Task A_sign_in_is_renewed_in_line_when_the_clock_was_set_back()
    {
        var t = QueueSetup(clockSetBack: true);
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        var refreshes = t.Api.RefreshCalls;
        t.Api.RefreshResult = new RefreshResult("renewed-access", "second-refresh");

        t.Socket.Raise(new InactiveEvent("serversfull"));

        await Wait.UntilAsync(() =>
            t.Api.RefreshCalls > refreshes &&
            t.Socket.ConnectCalls >= 2 &&
            t.Socket.IsConnected);
        Assert.Equal(refreshes + 1, t.Api.RefreshCalls);
        Assert.Equal("renewed-access", t.Socket.LastOptions?.Token);
        Assert.Equal(SessionState.Starting, t.State);
        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task Wrong_token_when_the_clock_was_set_back_still_renews_the_sign_in_once()
    {
        var t = await WaitingAtTheNextProbeAsync();
        var refreshes = t.Api.RefreshCalls;
        var probes = t.Socket.ConnectCalls;
        t.Api.RefreshResult = new RefreshResult("renewed-access", "second-refresh");
        t.Clock.UtcNow = t.Clock.UtcNow.AddMinutes(-11);

        t.Socket.Raise(new InactiveEvent("wrongtoken"));

        await Wait.UntilAsync(() =>
            t.Api.RefreshCalls > refreshes &&
            t.Socket.ConnectCalls > probes &&
            t.Socket.IsConnected);
        Assert.Equal(refreshes + 1, t.Api.RefreshCalls);
        Assert.Equal("renewed-access", t.Socket.LastOptions?.Token);
        Assert.Equal(SessionState.Starting, t.State);
        Assert.Null(t.Controller.Snapshot.Error);
        await t.Controller.StopAsync();
    }
}
