using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>The instant replay save from the menu bar reaches the stream window.</summary>
public class SessionControllerReplaySaveTests
{
    [Fact]
    public async Task Replay_save_request_reaches_the_client()
    {
        var t = await new SessionSetup().StreamAsync();
        var client = Assert.IsType<FakeClientProcess>(t.Launcher.Process);

        Assert.True(await t.Controller.SaveReplayAsync());
        Assert.Equal(1, client.ReplaySaveCalls);

        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task There_is_no_replay_save_when_nothing_is_streaming()
    {
        var t = new SessionSetup();

        Assert.False(await t.Controller.SaveReplayAsync());
    }
}
