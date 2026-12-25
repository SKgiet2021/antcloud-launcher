using AntcloudClone.Core.Contracts;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

/// <summary>
/// The vendor sets `active` and `partialActive` together while only part of a
/// region is down. Reading `active` first turned that into a full lockout: on
/// 2026-12-05 the REST API answered all day while the realtime socket was gone,
/// and the launcher refused every start behind a modal with no close button.
/// Partial must win, and "full" must mean fully down.
/// </summary>
public class MaintenanceMappingTests
{
    [Fact]
    public async Task Both_flags_read_as_partial_not_full()
    {
        var api = new FakeAntcloudApi
        {
            Maintenance = new MaintenanceStatus(
                Active: true,
                PartialActive: true,
                Message: "Our service is under emergency maintenance.")
        };

        var service = new HostEnvironmentService(api, null);
        var environment = await service.GetAsync();

        Assert.Equal("partial", environment.Maintenance);
    }

    [Fact]
    public async Task Active_alone_reads_as_full()
    {
        var api = new FakeAntcloudApi
        {
            Maintenance = new MaintenanceStatus(true, false, "region down")
        };

        var environment = await new HostEnvironmentService(api, null).GetAsync();

        Assert.Equal("full", environment.Maintenance);
    }

    [Fact]
    public async Task Partial_alone_reads_as_partial()
    {
        var api = new FakeAntcloudApi
        {
            Maintenance = new MaintenanceStatus(false, true, "some hosts down")
        };

        var environment = await new HostEnvironmentService(api, null).GetAsync();

        Assert.Equal("partial", environment.Maintenance);
    }

    [Fact]
    public async Task No_flags_read_as_none()
    {
        var api = new FakeAntcloudApi { Maintenance = new MaintenanceStatus(false, false, null) };

        var environment = await new HostEnvironmentService(api, null).GetAsync();

        Assert.Equal("none", environment.Maintenance);
    }

    [Fact]
    public async Task Message_and_visibility_survive_the_mapping()
    {
        var api = new FakeAntcloudApi
        {
            Maintenance = new MaintenanceStatus(
                true,
                true,
                "We are working to resolve this.",
                StartTime: "2026-12-05T08:00:00Z",
                ShowOnApp: true)
        };

        var environment = await new HostEnvironmentService(api, null).GetAsync();

        Assert.Equal("partial", environment.Maintenance);
        Assert.Equal("We are working to resolve this.", environment.MaintenanceMessage);
        Assert.Equal("2026-12-05T08:00:00Z", environment.MaintenanceStartTime);
        Assert.True(environment.MaintenanceShowOnApp);
    }

    [Fact]
    public async Task A_failing_maintenance_call_is_unknown_not_full()
    {
        var api = new ThrowingApi();

        var environment = await new HostEnvironmentService(api, null).GetAsync();

        Assert.Null(environment.Maintenance);
    }

    [Fact]
    public async Task All_three_questions_go_out_together()
    {
        var gate = new TaskCompletionSource();
        var api = new FakeAntcloudApi { StatusGate = gate.Task };

        var answer = new HostEnvironmentService(api, null).GetAsync();

        Assert.Equal(3, api.StatusCalls);
        Assert.False(answer.IsCompleted);
        gate.SetResult();
        Assert.Equal("none", (await answer).Maintenance);
    }

    private sealed class ThrowingApi : IAntcloudApi
    {
        public Task<MaintenanceStatus> GetMaintenanceAsync(CancellationToken ct = default)
            => throw new HttpRequestException("offline");

        public Task<RefreshResult> RefreshAsync(string refreshToken, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<AntcloudClone.Core.Models.AccountUser> GetMeAsync(string accessToken, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<LoginResult> LoginAsync(string email, string password, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<OtpSendResult> SendOtpAsync(string phone, CancellationToken ct = default) => throw new NotSupportedException();
        public Task ForgotPasswordAsync(string email, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<LoginResult> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<string> GetVmIpAsync(string accessToken, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<bool> CheckConnectionAsync(string accessToken, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<bool> VmAuthAsync(string accessToken, string pin, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<DateTimeOffset> GetRealtimeAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task<ServiceVersion> GetVersionAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task LogoutAsync(string accessToken, CancellationToken ct = default) => throw new NotSupportedException();
    }
}
