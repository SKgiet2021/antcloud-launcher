using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Contracts;

public sealed record RefreshResult(string AccessToken, string? RefreshToken);

public sealed record LoginResult(string AccessToken, string? RefreshToken, AccountUser User);

public sealed record ServiceVersion(string Version, bool? WindowsTest, string? DownloadUrl = null, string? Sha256 = null);

public sealed record MaintenanceStatus(
    bool Active,
    bool PartialActive,
    string? Message,
    string? StartTime = null,
    bool ShowOnApp = false);

public sealed record OtpSendResult(bool Sent, string? Message);
