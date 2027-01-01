using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

public class SessionControllerPlanRefreshTests
{
    private static (SessionController Controller, FakeAntcloudApi Api, FakeSocketSession Socket, FakeTokenStore Tokens) Create()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var tokens = new FakeTokenStore { Token = "old-refresh" };
        var controller = new SessionController(
            api,
            socket,
            new FakeClientLauncher(),
            tokens,
            new FakeClock(),
            new SessionControllerOptions { PinFactory = () => 1234 });
        return (controller, api, socket, tokens);
    }

    private static AccountUser RenewedUser(int usedMinutes = 100) => new()
    {
        CurrentPlan = "Supultimate",
        SubscriptionStatus = "paid",
        TotalTimeMonth = 9000,
        TimeUsedMonth = usedMinutes
    };

    [Fact]
    public async Task Refresh_reads_the_plan_again_and_clears_the_last_session_time()
    {
        var (controller, api, socket, _) = Create();
        await controller.LoginWithRefreshAsync();
        socket.Raise(new ControlEvent(null, 20));
        await Wait.UntilAsync(() => controller.Snapshot.TimeLeftMinutes == 20);
        var reads = api.GetMeCalls;
        api.GetMeUser = RenewedUser();
        var changed = new List<PlanSnapshot>();
        controller.PlanChanged += (_, plan) => changed.Add(plan);

        Assert.True(await controller.RefreshPlanAsync());

        Assert.Equal(reads + 1, api.GetMeCalls);
        Assert.Equal(8900, controller.Plan!.LeftMinutes);
        Assert.Null(controller.Snapshot.TimeLeftMinutes);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.Single(changed);
        Assert.Same(controller.Plan, changed[0]);
    }

    [Fact]
    public async Task A_failing_GetMeAsync_changes_nothing()
    {
        var (controller, api, socket, tokens) = Create();
        await controller.LoginWithRefreshAsync();
        socket.Raise(new ControlEvent(null, 20));
        await Wait.UntilAsync(() => controller.Snapshot.TimeLeftMinutes == 20);
        var plan = controller.Plan;
        var token = tokens.Token;
        api.GetMeException = new InvalidOperationException("offline");
        var diagnostics = new List<string>();
        controller.Diagnostic += (_, message) => diagnostics.Add(message);
        var changes = 0;
        controller.PlanChanged += (_, _) => changes++;

        Assert.False(await controller.RefreshPlanAsync());

        Assert.Same(plan, controller.Plan);
        Assert.Equal(SessionState.Idle, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.Error);
        Assert.Equal(20, controller.Snapshot.TimeLeftMinutes);
        Assert.Equal(token, tokens.Token);
        Assert.Equal(0, changes);
        Assert.Contains(diagnostics, message => message.Contains("plan refresh failed", StringComparison.Ordinal));
    }

    [Fact]
    public async Task A_sign_out_during_the_call_keeps_nothing_of_the_old_account()
    {
        var (controller, api, _, _) = Create();
        await controller.LoginWithRefreshAsync();
        api.GetMeUser = RenewedUser();
        api.GetMeStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        api.GetMeGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var changes = 0;
        controller.PlanChanged += (_, _) => changes++;

        var refresh = controller.RefreshPlanAsync();
        await api.GetMeStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await controller.LogoutAsync().WaitAsync(TimeSpan.FromSeconds(5));
        api.GetMeGate.SetResult();

        Assert.False(await refresh.WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Null(controller.Plan);
        Assert.Equal(SessionState.LoggedOut, controller.Snapshot.State);
        Assert.Null(controller.Snapshot.TimeLeftMinutes);
        Assert.Equal(0, changes);
    }

    [Fact]
    public async Task A_controller_that_is_not_idle_is_not_refreshed()
    {
        var (controller, api, _, _) = Create();
        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = SessionSetup.Settings });
        Assert.Equal(SessionState.Starting, controller.Snapshot.State);
        var reads = api.GetMeCalls;

        Assert.False(await controller.RefreshPlanAsync());
        Assert.Equal(reads, api.GetMeCalls);
    }
}
