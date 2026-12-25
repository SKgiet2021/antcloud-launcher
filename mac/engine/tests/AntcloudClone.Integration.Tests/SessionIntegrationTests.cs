using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Api;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class SessionIntegrationTests
{
    private static FakeHttpHandler CreateApiHandler()
    {
        var handler = new FakeHttpHandler();
        handler.Handler = request =>
        {
            var path = request.RequestUri?.AbsolutePath ?? string.Empty;
            return path switch
            {
                "/api/users/refreshToken" => HttpResponses.Json("{\"accessToken\":\"access-1\",\"refreshToken\":\"refresh-2\"}"),
                "/api/myself" => HttpResponses.Json("""
                    {"id":"u1","currentPlan":"Supultimate","subscriptionStatus":"paid","totalTimeMonth":9000,"timeUsedMonth":224,"resolution":"2160","win11":false}
                    """),
                "/api/vm/getControllVmIp" => HttpResponses.Json("{\"vmip\":\"203.0.113.143\"}"),
                "/api/vm/checkVmConnectionStatus" => HttpResponses.Json("{\"connected\":true}"),
                "/api/vm/vmAuthentication" => HttpResponses.Json("{\"message\":\"success\",\"data\":{\"status\":true}}"),
                _ => HttpResponses.Json("{}", System.Net.HttpStatusCode.NotFound)
            };
        };
        return handler;
    }

    [Fact]
    public async Task Api_client_and_session_controller_complete_the_flow()
    {
        var handler = CreateApiHandler();
        var api = new AntcloudApiClient(new HttpClient(handler));
        var socket = new FakeSocketSession();
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var tokens = new FakeTokenStore { Token = "old-refresh" };
        var controller = new SessionController(api, socket, launcher, tokens, clock, new SessionControllerOptions
        {
            PinFactory = () => 4321,
            VmAuthRetryInterval = TimeSpan.FromSeconds(2),
            ConnectionPollInterval = TimeSpan.FromMilliseconds(500)
        });

        var plan = await controller.LoginWithRefreshAsync();
        Assert.Equal(8776, plan.LeftMinutes);
        Assert.Equal("refresh-2", tokens.Token);

        await controller.StartAsync(new StartSessionOptions { Settings = StreamSettings.Default });
        socket.Raise(new NewConnectionEvent(2, true));
        await Wait.UntilAsync(() => controller.Snapshot.State == SessionState.Ready);

        await controller.ConnectAsync(StreamSettings.Default with { BitrateKbps = 15000, Fps = 60 });
        Assert.Equal(SessionState.Streaming, controller.Snapshot.State);
        Assert.Equal(1, launcher.LaunchCalls);
        Assert.Equal(4321, launcher.LastPin);
        Assert.Equal(15000, launcher.LastSettings!.BitrateKbps);
        Assert.Contains(socket.Emits, e => e.Name == "control" && Equals(e.Payload, "video"));

        await controller.StopAsync();
        Assert.Equal(SessionState.Cooldown, controller.Snapshot.State);
        Assert.True(launcher.Process.Killed);
    }
}
