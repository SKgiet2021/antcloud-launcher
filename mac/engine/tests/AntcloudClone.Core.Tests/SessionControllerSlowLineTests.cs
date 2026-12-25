using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>What happens while something else takes its time: starts, sleep, hours in the background.</summary>
public class SessionControllerSlowLineTests
{
    private static readonly TimeSpan Soon = TimeSpan.FromSeconds(5);
    private static StreamSettings Settings => SessionSetup.Settings;
    private static TaskCompletionSource Gate() => new(TaskCreationOptions.RunContinuationsAsynchronously);

    [Fact]
    public async Task A_second_start_puts_no_error_over_the_one_that_goes_on()
    {
        var t = new SessionSetup();
        await t.Controller.LoginWithRefreshAsync();
        t.Socket.ConnectGate = Gate();
        var first = t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        await Wait.UntilAsync(() => t.Socket.HeldConnects == 1);
        Assert.Equal(SessionState.Starting, t.State);
        t.Clock.DelayHandler = (delay, _) =>
        {
            t.Clock.UtcNow += delay;
            return Task.CompletedTask;
        };

        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings }).WaitAsync(Soon);

        Assert.Equal(SessionState.Starting, t.State);
        Assert.Null(t.Controller.Snapshot.Error);
        t.Socket.ConnectGate.SetResult();
        await first.WaitAsync(Soon);
        Assert.Equal(1, t.Socket.ConnectCalls);
    }

    [Fact]
    public async Task A_stream_window_that_closes_while_it_is_found_again_is_not_shown_as_running()
    {
        var t = new SessionSetup();
        await t.Controller.LoginWithRefreshAsync();
        var window = new FakeClientProcess();
        t.Launcher.AttachResult = window;
        t.Socket.ConnectGate = Gate();
        var found = t.Controller.AdoptRunningClientAsync();
        await Wait.UntilAsync(() => t.Socket.HeldConnects == 1);
        window.Exit();
        t.Socket.ConnectGate.SetResult();

        Assert.False(await found.WaitAsync(Soon));
        Assert.Equal(SessionState.Idle, t.State);
        Assert.False(t.Socket.IsConnected);
    }

    [Fact]
    public async Task After_sleep_the_slow_retry_waits_for_the_stream_to_prove_itself()
    {
        var pace = TimeSpan.FromMilliseconds(600);
        var t = await new SessionSetup(new SessionControllerOptions
        {
            PinFactory = () => 1234,
            ReconnectSocketRetryDelays = [],
            ReconnectSocketRetryInterval = pace
        }).StreamAsync();
        var connects = t.Socket.ConnectCalls;
        t.Socket.RaiseDisconnected("no internet");
        await Task.Delay(100);
        t.Clock.UtcNow += TimeSpan.FromHours(1);

        await Task.Delay(pace + TimeSpan.FromMilliseconds(200));
        Assert.Equal(connects, t.Socket.ConnectCalls);
        await Wait.UntilAsync(() => t.Socket.ConnectCalls == connects + 1);
    }

    [Fact]
    public async Task After_hours_the_hidden_stream_is_replaced_with_a_fresh_sign_in()
    {
        var t = await new SessionSetup().HoldAsync();
        var renewals = t.Api.RefreshCalls;
        t.Clock.UtcNow += TimeSpan.FromHours(3);

        await t.ReplaceByHoldAsync(() => t.Launcher.Process.Exit());

        Assert.Equal(renewals + 1, t.Api.RefreshCalls);
    }

    [Fact]
    public async Task An_address_that_comes_after_the_stop_is_not_kept()
    {
        var t = new SessionSetup();
        await t.Controller.LoginWithRefreshAsync();
        t.Api.GetVmIpGate = Gate();
        t.Api.GetVmIpStarted = Gate();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        t.Socket.Raise(new NewConnectionEvent(2, true));
        await t.Api.GetVmIpStarted.Task.WaitAsync(Soon);
        await t.Controller.StopAsync().WaitAsync(Soon);
        t.Api.GetVmIpGate.SetResult();
        await Task.Delay(100);

        Assert.Null(t.Controller.Snapshot.VmIp);
    }
}
