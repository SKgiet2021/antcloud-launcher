using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Core.Tests;

public class SessionControllerOnSinceTests
{
    private static StreamSettings Settings => SessionSetup.Settings;

    [Fact]
    public async Task On_since_starts_with_the_pc_and_stays_through_streaming_and_keep_alive()
    {
        var t = await new SessionSetup().StreamAsync();
        var since = t.Controller.Snapshot.OnSince;
        Assert.NotNull(since);
        Assert.Equal(t.Clock.UtcNow, since.Value);

        await t.Controller.SwitchToKeepAliveAsync(Settings);
        Assert.Equal(SessionState.KeepAlive, t.State);
        Assert.Equal(since, t.Controller.Snapshot.OnSince);

        await t.Controller.StopAsync();
        Assert.Null(t.Controller.Snapshot.OnSince);
    }

    [Fact]
    public async Task Waiting_in_line_has_no_on_since_until_booting_begins()
    {
        var t = new SessionSetup();
        await t.Controller.LoginWithRefreshAsync();
        await t.Controller.StartAsync(new StartSessionOptions { Settings = Settings });

        t.Socket.Raise(new StatusEvent("waiting 3"));
        await Wait.UntilAsync(() => t.State == SessionState.Booting && t.Controller.Snapshot.QueuePosition == 3);
        Assert.Null(t.Controller.Snapshot.OnSince);

        t.Clock.UtcNow = t.Clock.UtcNow.AddMinutes(2);
        t.Socket.Raise(new StatusEvent("starting"));
        await Wait.UntilAsync(() => t.State == SessionState.Booting &&
                                   t.Controller.Snapshot.QueuePosition is null &&
                                   t.Controller.Snapshot.OnSince is not null);
        Assert.Equal(t.Clock.UtcNow, t.Controller.Snapshot.OnSince);

        await t.Controller.StopAsync();
        Assert.Null(t.Controller.Snapshot.OnSince);
    }

    [Fact]
    public void Held_session_record_keeps_on_since_through_the_file()
    {
        var path = Path.Combine(Path.GetTempPath(), "held-session-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            var started = new DateTimeOffset(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);
            var since = started.AddMinutes(2);
            var store = new HeldSessionFileStore(path);
            store.Save(new HeldSessionRecord("10.0.0.7", started, OnSince: since));

            var loaded = new HeldSessionFileStore(path).Load();
            Assert.NotNull(loaded);
            Assert.Equal("10.0.0.7", loaded.VmIp);
            Assert.Equal(since, loaded.OnSince);

            File.WriteAllText(path, "{\"VmIp\":\"10.0.0.8\",\"StartedAt\":\"2026-10-27T18:00:00+00:00\",\"Starting\":false}");
            Assert.Null(new HeldSessionFileStore(path).Load()?.OnSince);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }
}
