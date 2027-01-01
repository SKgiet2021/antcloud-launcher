using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>Signing in, signing out and the first connection on a slow or broken line.</summary>
public class SessionControllerSignInTests
{
    private static readonly TimeSpan Soon = TimeSpan.FromSeconds(5);
    private static TaskCompletionSource Gate() => new(TaskCreationOptions.RunContinuationsAsynchronously);

    [Fact]
    public async Task A_scheduled_owner_needs_a_positive_match_before_connecting()
    {
        var t = new SessionSetup();
        var plan = await t.Controller.LoginWithRefreshAsync();
        Assert.Null(plan.AccountHash);
        await t.Controller.StartAsync(new StartSessionOptions
        {
            Settings = SessionSetup.Settings,
            ScheduledAccountHash = "acct-a"
        });
        Assert.Equal(0, t.Socket.ConnectCalls);
        Assert.Equal(SessionState.Idle, t.State);
    }

    [Fact]
    public async Task A_late_saved_sign_in_does_not_replace_the_one_by_hand()
    {
        var tokens = new FakeTokenStore { Token = "old-refresh" };
        var t = new SessionSetup(tokens: tokens);
        t.Api.RefreshGate = Gate();
        t.Api.RefreshStarted = Gate();
        t.Api.RefreshResult = new RefreshResult("first-account", "first-account-refresh");
        var saved = t.Controller.LoginWithRefreshAsync();
        await t.Api.RefreshStarted.Task.WaitAsync(Soon);

        await t.Controller.LoginAsync("me@example.com", "secret");
        var plan = t.Controller.Plan;
        t.Api.RefreshGate.SetResult();

        await Assert.ThrowsAsync<InvalidOperationException>(() => saved.WaitAsync(Soon));
        Assert.Same(plan, t.Controller.Plan);
        Assert.Equal("rotated-refresh", tokens.Token);
        Assert.Equal(SessionState.Idle, t.State);
    }

    [Fact]
    public async Task A_refused_password_leaves_the_saved_sign_in_alone()
    {
        var t = new SessionSetup();
        t.Api.RefreshGate = Gate();
        t.Api.LoginGate = Gate();
        var saved = t.Controller.LoginWithRefreshAsync();
        var byHand = t.Controller.LoginAsync("me@example.com", "wrong");
        t.Api.LoginGate.SetException(new InvalidOperationException("wrong password"));
        await Assert.ThrowsAsync<InvalidOperationException>(() => byHand.WaitAsync(Soon));
        t.Api.RefreshGate.SetResult();

        Assert.NotNull(await saved.WaitAsync(Soon));
        Assert.Equal(SessionState.Idle, t.State);
    }

    [Fact]
    public async Task A_sign_in_that_ends_after_a_sign_out_is_no_sign_in()
    {
        var t = new SessionSetup();
        t.Api.LoginGate = Gate();
        var login = t.Controller.LoginAsync("me@example.com", "secret");
        await t.Controller.LogoutAsync().WaitAsync(Soon);
        t.Api.LoginGate.SetResult();

        await Assert.ThrowsAsync<InvalidOperationException>(() => login.WaitAsync(Soon));
        Assert.Null(t.Controller.Plan);
        Assert.Equal(SessionState.LoggedOut, t.State);
    }

    [Fact]
    public async Task Two_saved_sign_ins_at_once_use_the_token_once()
    {
        var t = new SessionSetup();
        t.Api.RefreshGate = Gate();
        t.Api.RefreshStarted = Gate();
        var first = t.Controller.LoginWithRefreshAsync();
        await t.Api.RefreshStarted.Task.WaitAsync(Soon);
        using var impatient = new CancellationTokenSource();
        var second = t.Controller.LoginWithRefreshAsync(impatient.Token);
        impatient.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => second);
        t.Api.RefreshGate.SetResult();

        Assert.NotNull(await first.WaitAsync(Soon));
        Assert.Equal(1, t.Api.RefreshCalls);
        await t.Controller.LoginWithRefreshAsync().WaitAsync(Soon);
        Assert.Equal(2, t.Api.RefreshCalls);
    }

    [Fact]
    public async Task A_sign_out_whose_caller_gave_up_still_forgets_the_sign_in()
    {
        var tokens = new FakeTokenStore { Token = "old-refresh" };
        var t = new SessionSetup(tokens: tokens);
        await t.Controller.LoginWithRefreshAsync();

        await t.Controller.LogoutAsync(new CancellationToken(canceled: true)).WaitAsync(Soon);

        Assert.Null(tokens.Token);
        Assert.Null(t.Controller.Plan);
        Assert.Equal(SessionState.LoggedOut, t.State);
    }

    [Fact]
    public async Task A_slow_stop_of_the_last_account_does_not_reach_the_next_one()
    {
        var t = await new SessionSetup(new SessionControllerOptions { PinFactory = () => 1234, StopMessageLimit = TimeSpan.FromMinutes(1) }).StreamAsync();
        var closing = Gate();
        t.Socket.DisconnectGate = closing;
        var stop = t.Controller.StopAsync();
        await Wait.UntilAsync(() => t.Socket.DisconnectCalls == 1);
        await t.Controller.LogoutAsync().WaitAsync(TimeSpan.FromSeconds(10));
        await t.Controller.LoginAsync("next@example.com", "secret");

        closing.SetResult();
        await stop.WaitAsync(Soon);

        Assert.Equal(SessionState.Idle, t.State);
        t.Socket.DisconnectGate = null;
        await t.Controller.StartAsync(new StartSessionOptions { Settings = SessionSetup.Settings }).WaitAsync(Soon);
        Assert.Equal(SessionState.Starting, t.State);
    }

    [Fact]
    public async Task One_status_question_without_an_answer_does_not_end_the_connection()
    {
        var t = new SessionSetup();
        t.Clock.DelayHandler = (_, ct) => Task.Delay(1, ct);
        t.Api.CheckConnectionException = new TaskCanceledException("The request was canceled due to the configured HttpClient.Timeout.");
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = SessionSetup.Settings });
        t.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => t.State == SessionState.Ready && t.Controller.Snapshot.VmIp is not null);

        var connect = t.Controller.ConnectAsync(SessionSetup.Settings);
        await Wait.UntilAsync(() => t.Api.CheckConnectionCalls >= 2 || connect.IsCompleted);
        t.Api.CheckConnectionException = null;
        await connect.WaitAsync(Soon);

        Assert.Equal(SessionState.Streaming, t.State);
        Assert.False(t.Launcher.Process.HasExited);
    }

    [Fact]
    public async Task A_broken_address_is_asked_for_again_and_never_dialled()
    {
        const string broken = "203.0.113.fe80::1%7";
        var resolver = new FakeVmAddressResolver { Handler = a => a == broken ? null : a };
        var t = new SessionSetup(resolver: resolver);
        t.Clock.DelayHandler = (_, ct) => Task.Delay(1, ct);
        t.Api.VmIp = broken;
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = SessionSetup.Settings });
        t.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => t.State == SessionState.Ready && t.Controller.Snapshot.VmIp is not null);

        t.Api.VmIp = "203.0.113.20";
        await t.Controller.ConnectAsync(SessionSetup.Settings).WaitAsync(Soon);

        Assert.Equal("203.0.113.20", t.Launcher.LastVmIp);
        Assert.Equal(SessionState.Streaming, t.State);
    }
}
