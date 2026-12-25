using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Contracts;

public interface IAntcloudApi
{
    Task<RefreshResult> RefreshAsync(string refreshToken, CancellationToken ct = default);
    Task<AccountUser> GetMeAsync(string accessToken, CancellationToken ct = default);
    Task<LoginResult> LoginAsync(string email, string password, CancellationToken ct = default);
    Task<OtpSendResult> SendOtpAsync(string phone, CancellationToken ct = default);
    Task ForgotPasswordAsync(string email, CancellationToken ct = default);
    Task<LoginResult> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default);
    Task<string> GetVmIpAsync(string accessToken, CancellationToken ct = default);
    Task<bool> CheckConnectionAsync(string accessToken, CancellationToken ct = default);
    Task<bool> VmAuthAsync(string accessToken, string pin, CancellationToken ct = default);
    Task<DateTimeOffset> GetRealtimeAsync(CancellationToken ct = default);
    Task<ServiceVersion> GetVersionAsync(CancellationToken ct = default);
    Task<MaintenanceStatus> GetMaintenanceAsync(CancellationToken ct = default);
    Task LogoutAsync(string accessToken, CancellationToken ct = default);
}
