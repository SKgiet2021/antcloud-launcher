namespace AntcloudClone.Core.Contracts;

public sealed record SocketConnectionOptions
{
    public string Token { get; init; } = string.Empty;
    public string Resolution { get; init; } = "1080";
    public string Bitrate { get; init; } = "10000";
    public string Fps { get; init; } = "60";
    public string Aspect { get; init; } = "N";
}

public abstract record SocketEvent(string Name);

public sealed record NewConnectionEvent(int Clients, bool ServerConnected) : SocketEvent("new_connection");

public sealed record StatusEvent(string Status) : SocketEvent("status");

public sealed record InactiveEvent(string Reason) : SocketEvent("inactive");

public sealed record ResetEvent() : SocketEvent("reset");

public sealed record ControlEvent(string? Video, int? TimeLeft) : SocketEvent("control");

public sealed record StreamSettingsEvent(string Settings) : SocketEvent("stream");

public interface ISocketSession : IAsyncDisposable
{
    bool IsConnected { get; }
    event EventHandler<SocketEvent>? EventReceived;
    event EventHandler<string>? Disconnected;
    Task ConnectAsync(SocketConnectionOptions options, CancellationToken ct = default);
    Task EmitAsync(string eventName, object? payload, CancellationToken ct = default);
    Task DisconnectAsync(CancellationToken ct = default);
}
