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
        File.WriteAllText(_status, """{ "state": "connected" }""");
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

    // Its file still says "connected". The list of games takes that for an old helper on the cloud PC.
    [Fact]
    public async Task A_helper_that_died_is_not_connected_any_more()
    {
        using var host = new AntcloudLinkHost(StandIn, string.Empty, _status, TimeSpan.FromMinutes(1));
        host.Start();
        using (var helper = Process.GetProcessById(await PidOf(host)))
        {
            helper.Kill();
        }

        var limit = Stopwatch.StartNew();
        while (host.Pid is not null)
        {
            Assert.True(limit.Elapsed < TimeSpan.FromSeconds(10), "the end of the helper was not noticed");
            await Task.Delay(20);
        }

        Assert.Equal(AntcloudLinkStatus.Off, host.Status.State);
    }

    // Someone picked the wrong account. Like the helper, the stand-in still writes to its
    // folder while it closes, so the account may only be dropped after that.
    [Fact]
    public async Task Signing_out_drops_the_account_once_the_helper_has_closed_and_starts_it_again()
    {
        var folder = Directory.CreateTempSubdirectory();
        var node = Path.Combine(folder.FullName, "node");
        using var host = new AntcloudLinkHost(
            "/bin/sh",
            $"-c \"cat; sleep 0.3; mkdir -p '{node}'; echo late > '{node}/account'\"",
            Path.Combine(folder.FullName, "status.json"),
            TimeSpan.FromMilliseconds(50));
        try
        {
            Directory.CreateDirectory(node);
            File.WriteAllText(Path.Combine(node, "account"), "wrong");
            var other = Path.Combine(folder.FullName, "link.log");
            File.WriteAllText(other, "log");
            host.Start();
            var first = await PidOf(host);
            using var helper = Process.GetProcessById(first);

            await host.SignOutAsync();

            Assert.True(helper.HasExited, "the account was dropped under a running helper");
            Assert.False(Directory.Exists(node));
            Assert.True(File.Exists(other));
            Assert.NotEqual(first, await PidOf(host, not: first));
        }
        finally
        {
            host.Dispose();
            var limit = Stopwatch.StartNew();
            while (host.Pid is not null)
            {
                Assert.True(limit.Elapsed < TimeSpan.FromSeconds(10), "the second stand-in did not close");
                await Task.Delay(20);
            }

            folder.Delete(recursive: true);
        }
    }

    [Fact]
    public async Task Signing_out_does_not_start_a_helper_that_was_stopped()
    {
        using var host = Host();
        host.Start();
        var first = await PidOf(host);
        using var helper = Process.GetProcessById(first);
        _ = helper.SafeHandle;
        host.Stop();

        await host.SignOutAsync();

        Assert.True(helper.WaitForExit(5000));
        var limit = Stopwatch.StartNew();
        while (host.Pid is not null)
        {
            Assert.True(limit.Elapsed < TimeSpan.FromSeconds(10), "the old helper did not close");
            await Task.Delay(20);
        }
    }

    [Fact]
    public async Task Stopping_while_signing_out_leaves_the_helper_off()
    {
        var folder = Directory.CreateTempSubdirectory();
        try
        {
            using var host = new AntcloudLinkHost(
                "/bin/sh",
                "-c \"cat; sleep 0.5\"",
                Path.Combine(folder.FullName, "status.json"),
                TimeSpan.FromMilliseconds(50));
            host.Start();
            var first = await PidOf(host);
            using var helper = Process.GetProcessById(first);
            _ = helper.SafeHandle;

            var signOut = host.SignOutAsync();
            host.Stop();
            await signOut;

            Assert.True(helper.HasExited, "the old helper was not awaited");
            var limit = Stopwatch.StartNew();
            while (limit.Elapsed < TimeSpan.FromSeconds(1))
            {
                Assert.Null(host.Pid);
                await Task.Delay(20);
            }
        }
        finally
        {
            folder.Delete(recursive: true);
        }
    }

    [Fact]
    public async Task A_status_from_before_the_helper_started_is_not_reported()
    {
        using var host = Host();
        File.WriteAllText(_status,
            """{ "state": "connected", "account": "old@example.com", "signInUrl": "https://login.tailscale.com/a/old", "detail": "old" }""");
        File.SetLastWriteTimeUtc(_status, DateTime.UtcNow - TimeSpan.FromMinutes(1));
        host.Start();
        await PidOf(host);

        var status = host.Status;
        Assert.Equal(AntcloudLinkStatus.Starting, status.State);
        Assert.Null(status.Account);
        Assert.Null(status.SignInUrl);
        Assert.Null(status.Detail);
    }

    [Fact]
    public async Task A_helper_that_ignores_its_input_closing_is_killed_and_its_folder_is_dropped()
    {
        var folder = Directory.CreateTempSubdirectory();
        try
        {
            var node = Path.Combine(folder.FullName, "node");
            Directory.CreateDirectory(node);
            File.WriteAllText(Path.Combine(node, "account"), "old");
            using var host = new AntcloudLinkHost(
                "/bin/sh",
                "-c \"trap '' TERM; sleep 30\"",
                Path.Combine(folder.FullName, "status.json"),
                TimeSpan.FromMilliseconds(50));
            host.Start();
            var first = await PidOf(host);
            using var helper = Process.GetProcessById(first);
            _ = helper.SafeHandle;

            var signOut = host.SignOutAsync();
            host.Stop();
            await signOut;

            Assert.True(helper.HasExited, "the stubborn helper is still running");
            Assert.False(Directory.Exists(node));
        }
        finally
        {
            folder.Delete(recursive: true);
        }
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
