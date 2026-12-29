namespace AntcloudClone.Infrastructure.Host;

/// <summary>Built-in recorder control surface used by the Windows host bridge.</summary>
public interface IRecordingService : IDisposable
{
    UiRecordingStatus Status { get; }
    event EventHandler<UiRecordingStatus>? Changed;

    Task<UiRecordingStatus> StartAsync(UiRecordingRequest? request, CancellationToken ct = default);
    UiRecordingStatus Pause();
    UiRecordingStatus Resume();
    UiRecordingStatus Stop();
    /// <param name="format">"PNG" or "JPEG"; null keeps the last used format.</param>
    UiScreenshotResult Screenshot(string? format = null);
    /// <summary>Sends the instant replay setting to the running stream window. No-op on hosts without it.</summary>
    Task ConfigureReplayAsync(bool enabled, int seconds, CancellationToken ct = default) => Task.CompletedTask;
}
