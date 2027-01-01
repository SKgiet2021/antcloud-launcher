using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

public class SecondDisplayControllerTests
{
    private sealed class StubLocator : ITailscaleLocator
    {
        public string? Ip { get; set; } = "100.64.0.66";
        public int Calls { get; private set; }

        public Task<string?> FindPeerIpAsync(IReadOnlyList<string> hostHints, CancellationToken ct = default)
        {
            Calls++;
            return Task.FromResult(Ip);
        }
    }

    private sealed class StubHostStore : IMoonlightHostStore
    {
        public MoonlightHostTarget? Target { get; set; } =
            new("Apollo2", "100.64.0.66", 48989, "SERVER", "CLIENT", "KEY");

        public string? Error { get; set; }
        public int Calls { get; private set; }
        public string? LastAddress { get; private set; }
        public int LastPort { get; private set; }

        public MoonlightHostTarget? EnsureHost(string hostName, string address, int port, out string? error)
        {
            Calls++;
            LastAddress = address;
            LastPort = port;
            error = Error;
            return Target;
        }
    }

    private sealed class StubApollo : IApolloControl
    {
        private readonly TaskCompletionSource _stopped =
            new(TaskCreationOptions.RunContinuationsAsynchronously);

        public int Stops { get; private set; }
        public Task Stopped => _stopped.Task;

        public Task<bool> StopAppAsync(MoonlightHostTarget target, int httpsPort, CancellationToken ct = default)
        {
            Stops++;
            _stopped.TrySetResult();
            return StopThrows
                ? Task.FromException<bool>(new InvalidOperationException("no"))
                : Task.FromResult(StopResult);
        }

        public bool StopResult { get; set; } = true;
        public bool StopThrows { get; set; }
    }

    private static SecondDisplayController Create(
        out StubLocator locator,
        out StubHostStore host,
        out FakeClientLauncher launcher,
        out StubApollo apollo)
    {
        locator = new StubLocator();
        host = new StubHostStore();
        launcher = new FakeClientLauncher();
        apollo = new StubApollo();
        return new SecondDisplayController(locator, host, launcher, apollo, new FakeClock());
    }

    [Fact]
    public async Task Start_resolves_the_vm_and_launches_a_windowed_second_client()
    {
        var controller = Create(out var locator, out var host, out var launcher, out _);

        var status = await controller.StartAsync(StreamSettings.Default);

        Assert.True(status.Running);
        Assert.Equal(4242, status.Pid);
        Assert.Equal("100.64.0.66", status.Address);
        Assert.Equal(1, locator.Calls);
        Assert.Equal(1, host.Calls);
        Assert.Equal("100.64.0.66", host.LastAddress);
        Assert.Equal(48989, host.LastPort);
        Assert.Equal(1, launcher.LaunchCalls);
        Assert.Equal("Apollo2", launcher.LastVmIp);
        Assert.Equal("Virtual Display", launcher.LastAppName);
        Assert.NotNull(launcher.LastSettings);
        Assert.Equal(1240, launcher.LastSettings!.PacketSize);
        Assert.Equal(DisplayMode.Windowed, launcher.LastSettings.DisplayMode);
        Assert.True(launcher.LastSettings.AbsoluteMouse);
        Assert.False(launcher.LastSettings.AutoPair);
        Assert.False(launcher.LastSettings.QuitAfter);
        Assert.Equal(1234, launcher.LastPin);
    }

    [Fact]
    public async Task Start_forces_a_windowed_free_cursor_stream()
    {
        var controller = Create(out _, out _, out var launcher, out _);
        var main = StreamSettings.Default with
        {
            DisplayMode = DisplayMode.Fullscreen,
            AbsoluteMouse = false
        };

        await controller.StartAsync(main);

        Assert.NotNull(launcher.LastSettings);
        Assert.Equal(DisplayMode.Windowed, launcher.LastSettings!.DisplayMode);
        Assert.True(launcher.LastSettings.AbsoluteMouse);
    }

    [Fact]
    public async Task Start_without_tailscale_returns_an_error_without_launching()
    {
        var controller = Create(out var locator, out _, out var launcher, out _);
        locator.Ip = null;

        var status = await controller.StartAsync(StreamSettings.Default);

        Assert.False(status.Running);
        Assert.Contains("link to the Virtual PC is not ready", status.Error);
        Assert.Equal(0, launcher.LaunchCalls);
    }

    [Fact]
    public async Task Start_without_a_paired_host_returns_the_store_error()
    {
        var controller = Create(out _, out var host, out var launcher, out _);
        host.Target = null;
        host.Error = "Pair the \"Apollo2\" host once before adding the second display.";

        var status = await controller.StartAsync(StreamSettings.Default);

        Assert.False(status.Running);
        Assert.Contains("Pair", status.Error);
        Assert.Equal(0, launcher.LaunchCalls);
    }

    [Fact]
    public async Task Start_twice_keeps_one_client()
    {
        var controller = Create(out _, out _, out var launcher, out _);

        var first = await controller.StartAsync(StreamSettings.Default);
        var second = await controller.StartAsync(StreamSettings.Default);

        Assert.True(first.Running);
        Assert.Equal(first.Pid, second.Pid);
        Assert.Equal(1, launcher.LaunchCalls);
    }

    [Fact]
    public async Task Stop_quits_the_client_and_cancels_the_apollo_app()
    {
        var controller = Create(out _, out _, out var launcher, out var apollo);
        await controller.StartAsync(StreamSettings.Default);

        var status = await controller.StopAsync();

        Assert.False(status.Running);
        Assert.True(launcher.Process.HasExited);
        Assert.Equal(1, apollo.Stops);
    }

    [Fact]
    public async Task Stop_says_so_when_the_pc_did_not_remove_the_screen()
    {
        var controller = Create(out _, out _, out _, out var apollo);
        await controller.StartAsync(StreamSettings.Default);
        apollo.StopResult = false;

        var status = await controller.StopAsync();

        Assert.False(status.Running);
        Assert.NotNull(status.Error);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Client_exit_says_so_when_the_pc_did_not_remove_the_screen(bool throws)
    {
        var controller = Create(out _, out _, out var launcher, out var apollo);
        await controller.StartAsync(StreamSettings.Default);
        apollo.StopResult = false;
        apollo.StopThrows = throws;

        launcher.Process.Exit();

        var completed = await Task.WhenAny(apollo.Stopped, Task.Delay(TimeSpan.FromSeconds(2)));
        Assert.Same(apollo.Stopped, completed);
        await Wait.UntilAsync(() => !controller.Status.Running);
        Assert.Equal(
            "The second display closed, but the PC did not confirm removing its screen.",
            controller.Status.Error);
    }

    [Fact]
    public async Task Client_exit_cancels_the_apollo_app_and_reports_the_closure()
    {
        var controller = Create(out _, out _, out var launcher, out var apollo);
        await controller.StartAsync(StreamSettings.Default);

        launcher.Process.Exit();

        var completed = await Task.WhenAny(apollo.Stopped, Task.Delay(TimeSpan.FromSeconds(2)));
        Assert.Same(apollo.Stopped, completed);
        await Task.Delay(50);

        Assert.Equal(1, apollo.Stops);
        var status = controller.Status;
        Assert.False(status.Running);
        Assert.Contains("closed", status.Error);
    }
}
