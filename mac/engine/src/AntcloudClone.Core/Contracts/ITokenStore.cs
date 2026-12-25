namespace AntcloudClone.Core.Contracts;

public interface ITokenStore
{
    Task<string?> LoadRefreshTokenAsync(CancellationToken ct = default);
    Task SaveRefreshTokenAsync(string token, CancellationToken ct = default);
    Task ClearAsync(CancellationToken ct = default);
}

public interface IClock
{
    DateTimeOffset UtcNow { get; }
    Task DelayAsync(TimeSpan delay, CancellationToken ct = default);
}
