using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>A controller with fakes around it, and the way to the usual starting points.</summary>
internal sealed class SessionSetup
{
    public const string VideoLine = "00:00:14 - SDL Info (0): Video stream is 1920x1080x60 (format 0x100)";

    public static StreamSettings Settings => StreamSettings.Default with
    {
        Resolution = ResolutionTier.P1080,
        Aspect = AspectRatio.R16x9,
        Fps = 60,
        BitrateKbps = 10000
    };

    public FakeAntcloudApi Api { get; } = new();
    public FakeSocketSession Socket { get; } = new();
    public FakeClientLauncher Launcher { get; } = new();
    public FakeClock Clock { get; } = new();
    public SessionController Controller { get; }
    public SessionState State => Controller.Snapshot.State;

    public SessionSetup(SessionControllerOptions? options = null, ISocketSession? socket = null, ITokenStore? tokens = null,
        IVmAddressResolver? resolver = null)
        => Controller = new SessionController(
            Api,
            socket ?? Socket,
            Launcher,
            tokens ?? new FakeTokenStore { Token = "old-refresh" },
            Clock,
            options ?? new SessionControllerOptions { PinFactory = () => 1234 },
            resolver);

    public async Task<SessionSetup> StreamAsync()
    {
        await Controller.LoginWithRefreshAsync();
        await Controller.StartAsync(new StartSessionOptions { Settings = Settings });
        Socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => State == SessionState.Ready);
        await Controller.ConnectAsync(Settings);
        Assert.Equal(SessionState.Streaming, State);
        Launcher.Process.EmitLine(VideoLine);
        return this;
    }

    /// <summary>The stream window was closed and a hidden stream keeps the PC on.</summary>
    public async Task<SessionSetup> HoldAsync()
    {
        await StreamAsync();
        await ReplaceByHoldAsync(() => Launcher.Process.Exit());
        return this;
    }

    /// <summary>The stream window is there, and Antcloud has not said yet that it is connected.</summary>
    public async Task<(Task Connect, TaskCompletionSource Answer)> ConnectingAsync(bool controlConnection = true)
    {
        await Controller.LoginWithRefreshAsync();
        if (controlConnection)
        {
            await Controller.StartAsync(new StartSessionOptions { Settings = Settings });
            Socket.Raise(new NewConnectionEvent(2, true));
        }
        else
        {
            Socket.ConnectException = new InvalidOperationException("no answer");
            Assert.True(await Controller.TryOfferReconnectAsync());
        }

        await Wait.UntilAsync(() => State == SessionState.Ready && Controller.Snapshot.VmIp is not null);
        var answer = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Api.CheckConnectionGate = answer;
        var connect = Controller.ConnectAsync(Settings);
        await Wait.UntilAsync(() => State == SessionState.Connecting && Launcher.Processes.Count == 1);
        return (connect, answer);
    }

    public async Task ReplaceByHoldAsync(Action leave)
    {
        var launches = Launcher.Processes.Count;
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Clock.DelayHandler = (delay, ct) =>
            delay == TimeSpan.FromMilliseconds(250) ? gate.Task.WaitAsync(ct)
            : delay >= TimeSpan.FromMinutes(1) ? Task.Delay(Timeout.Infinite, ct)
            : Task.CompletedTask;
        leave();
        await Wait.UntilAsync(() => State == SessionState.KeepAlive && Launcher.Processes.Count == launches + 1);
        await Wait.UntilAsync(() =>
        {
            Launcher.Process.EmitLine(VideoLine);
            return !Controller.Snapshot.HoldAtRisk;
        });
        await Wait.UntilAsync(() => !Launcher.Process.Visible);
        gate.TrySetResult();
        Clock.DelayHandler = null;
    }
}
