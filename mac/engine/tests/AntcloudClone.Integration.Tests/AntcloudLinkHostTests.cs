using System.Diagnostics;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Integration.Tests;

public sealed class AntcloudLinkHostTests : IDisposable
{
    // Like the helper, cat runs until its input closes and then ends with code 0.
    private static readonly string StandIn = "/bin/cat";
    private readonly string _status = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());

    public AntcloudLinkHostTests() => File.WriteAllText(_status, """{ "state": "connected" }""");

    public void Dispose() => File.Delete(_status);

    private AntcloudLinkHost Host(string? executable = null) => new(
        executable ?? StandIn, string.Empty, _status, TimeSpan.FromMilliseconds(50));

    private static async Task<int> PidOf(AntcloudLinkHost host, int? not = null)
    {
        var limit = Stopwatch.StartNew();
        while (host.Pid is null || host.Pid == not)
        {
            Assert.True(limit.Elapsed < TimeSpan.FromSeconds(10), "the helper did not start");
            await Task.Delay(20);
        }

        return host.Pid.Value;
    }

    [Fact]
    public async Task Runs_the_helper_until_stopped_and_lets_it_close_by_itself()
    {
        using var host = Host();
        Assert.Equal(AntcloudLinkStatus.Off, host.Status.State);

        host.Start();
        host.Start(); // every settings change calls this
        using var helper = Process.GetProcessById(await PidOf(host));
        _ = helper.SafeHandle; // keeps the exit code readable
        Assert.Equal(AntcloudLinkStatus.Connected, host.Status.State);

        host.Stop();

        Assert.True(helper.WaitForExit(5000));
        Assert.Equal(0, helper.ExitCode); // closed, not killed
        Assert.Equal(AntcloudLinkStatus.Off, host.Status.State);
    }

    [Fact]
    public async Task Starts_the_helper_again_when_it_dies()
    {
        using var host = Host();
        host.Start();
        var first = await PidOf(host);

        using (var helper = Process.GetProcessById(first))
        {
            helper.Kill();
        }

        Assert.NotEqual(first, await PidOf(host, not: first));
    }

    [Fact]
    public void Does_nothing_when_the_helper_is_not_bundled()
    {
        using var host = Host(Path.Combine(Path.GetTempPath(), "missing", "antcloud-link"));

        host.Start();

        Assert.False(host.IsAvailable);
        Assert.Equal(AntcloudLinkStatus.Off, host.Status.State);
    }
}
