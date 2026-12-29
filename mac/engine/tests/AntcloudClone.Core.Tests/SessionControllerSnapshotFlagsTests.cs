using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>
/// Two small truths about the snapshot: a start that is waiting for the old
/// session to let go, and a held PC that only the small hidden stream keeps on.
/// </summary>
public class SessionControllerSnapshotFlagsTests
{
    private static readonly TimeSpan Soon = TimeSpan.FromSeconds(5);
    private static StreamSettings Settings => SessionSetup.Settings;

    private static TaskCompletionSource Gate() => new(TaskCreationOptions.RunContinuationsAsynchronously);

    [Fact]
    public async Task Start_waits_says_so_until_the_lease_wait_is_over()
    {
        var (t, start, lease) = await WaitingForLeaseAsync();

        Assert.Equal(SessionState.Cooldown, t.State);
        Assert.True(t.Controller.Snapshot.StartWaits);

        lease.SetResult();
        await start.WaitAsync(Soon);

        Assert.Equal(SessionState.Starting, t.State);
        Assert.False(t.Controller.Snapshot.StartWaits);
        await t.Controller.StopAsync();
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_stop_or_a_sign_out_ends_start_waits_at_once(bool signOut)
    {
        var (t, start, lease) = await WaitingForLeaseAsync();
        var connects = t.Socket.ConnectCalls;

        await (signOut ? t.Controller.LogoutAsync() : t.Controller.StopAsync());

        Assert.False(t.Controller.Snapshot.StartWaits);
        Assert.Equal(signOut ? SessionState.LoggedOut : SessionState.Cooldown, t.State);
        await start.WaitAsync(Soon);
        lease.TrySetResult();
        await Task.Delay(50);
        Assert.Equal(connects, t.Socket.ConnectCalls);
    }

    [Fact]
    public async Task A_start_that_fails_after_the_lease_wait_does_not_keep_start_waits()
    {
        var (t, start, lease) = await WaitingForLeaseAsync();
        t.Api.RefreshGate = Gate();
        t.Api.RefreshGate.SetException(new HttpRequestException("no internet"));
        lease.SetResult();

        await Assert.ThrowsAnyAsync<HttpRequestException>(() => start);

        Assert.Equal(SessionState.Error, t.State);
        Assert.False(t.Controller.Snapshot.StartWaits);
        await t.Controller.LogoutAsync();
    }

    [Fact]
    public async Task Hold_is_small_while_only_the_hidden_stream_holds_the_pc()
    {
        var t = await new SessionSetup().HoldAsync();

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.True(t.Controller.Snapshot.HoldIsSmall);

        await t.Controller.ConnectAsync(Settings).WaitAsync(Soon);

        Assert.Equal(SessionState.Streaming, t.State);
        Assert.False(t.Controller.Snapshot.HoldIsSmall);
        await t.Controller.StopAsync();
        Assert.False(t.Controller.Snapshot.HoldIsSmall);
    }

    [Fact]
    public async Task A_pc_kept_on_that_nobody_streamed_has_no_stream()
    {
        var t = new SessionSetup();
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        t.Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => t.State == SessionState.Ready);
        Assert.False(t.Controller.Snapshot.HoldHasNoStream);

        await t.Controller.EnableKeepAliveAsync(Settings);

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.True(t.Controller.Snapshot.HoldHasNoStream);
        Assert.False(t.Controller.Snapshot.HoldIsSmall);

        await t.Controller.ConnectAsync(Settings).WaitAsync(Soon);

        Assert.False(t.Controller.Snapshot.HoldHasNoStream);
        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task A_visible_stream_hidden_in_keep_alive_is_not_the_small_stream()
    {
        var t = await new SessionSetup().StreamAsync();
        Assert.False(t.Controller.Snapshot.HoldIsSmall);

        await t.Controller.SwitchToKeepAliveAsync(Settings);

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.False(t.Controller.Snapshot.HoldHasNoStream);
        Assert.False(t.Controller.Snapshot.HoldIsSmall);
        await t.Controller.StopAsync();
        Assert.False(t.Controller.Snapshot.HoldIsSmall);
        await t.Controller.LogoutAsync();
        Assert.False(t.Controller.Snapshot.HoldIsSmall);
    }

    private static async Task<(SessionSetup Setup, Task Start, TaskCompletionSource Lease)> WaitingForLeaseAsync()
    {
        var t = await new SessionSetup().StreamAsync();
        t.Socket.Raise(new InactiveEvent("vmissue"));
        await Wait.UntilAsync(() => t.State == SessionState.Error);
        t.Api.VmIp = string.Empty; // no running PC to go back to
        t.Controller.DismissError();
        var lease = Gate();
        t.Clock.DelayHandler = (delay, ct) =>
            delay >= TimeSpan.FromSeconds(90) ? lease.Task.WaitAsync(ct) : Task.CompletedTask;

        var start = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await Wait.UntilAsync(() => t.State == SessionState.Cooldown);
        return (t, start, lease);
    }
}
