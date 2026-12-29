using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

/// <summary>
/// The small stream window: the launcher sends the wish to the client, and the
/// client's own log line is the truth about whether it is small.
/// </summary>
public class SessionControllerMiniStreamTests
{
    private static StreamSettings Settings => SessionSetup.Settings;

    [Fact]
    public async Task Mini_stream_request_reaches_the_client_and_its_log_lines_set_the_state()
    {
        var t = await new SessionSetup().StreamAsync();
        var client = Assert.IsType<FakeClientProcess>(t.Launcher.Process);

        Assert.True(await t.Controller.SetStreamMiniAsync(true));
        Assert.Equal(new[] { true }, client.MiniStreamRequests);
        Assert.False(t.Controller.Snapshot.MiniStream);

        client.EmitLine("Antcloud mini stream on");
        await Wait.UntilAsync(() => t.Controller.Snapshot.MiniStream);

        Assert.True(await t.Controller.SetStreamMiniAsync(false));
        Assert.Equal(new[] { true, false }, client.MiniStreamRequests);

        client.EmitLine("Antcloud mini stream off");
        await Wait.UntilAsync(() => !t.Controller.Snapshot.MiniStream);

        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task A_small_stream_flag_goes_away_when_the_stream_is_hidden()
    {
        var t = await new SessionSetup().StreamAsync();
        var client = Assert.IsType<FakeClientProcess>(t.Launcher.Process);

        client.EmitLine("Antcloud mini stream on");
        await Wait.UntilAsync(() => t.Controller.Snapshot.MiniStream);

        await t.Controller.SwitchToKeepAliveAsync(Settings);

        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.False(t.Controller.Snapshot.MiniStream);
        await t.Controller.StopAsync();
    }

    [Fact]
    public async Task There_is_no_small_stream_when_nothing_is_streaming()
    {
        var t = new SessionSetup();

        Assert.False(await t.Controller.SetStreamMiniAsync(true));
    }
}
