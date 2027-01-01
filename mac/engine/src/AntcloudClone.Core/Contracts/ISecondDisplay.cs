using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Contracts;

/// <summary>The second display, driven by whichever client the platform uses.</summary>
public interface ISecondDisplay
{
    SecondDisplayStatus Status { get; }
    event EventHandler<SecondDisplayStatus>? Changed;
    Task<SecondDisplayStatus> StartAsync(StreamSettings settings, CancellationToken ct = default);
    Task<SecondDisplayStatus> StopAsync(CancellationToken ct = default);
    /// <summary>Pair with the PC and then start. Platforms that pair on their own do nothing here.</summary>
    Task<SecondDisplayStatus> PairAsync(StreamSettings settings, CancellationToken ct = default)
        => Task.FromResult(Status);
    /// <summary>The main session changed state; anything but Streaming means stop.</summary>
    void OnSessionState(SessionState state) { }
    /// <summary>The app is closing; clean up without waiting.</summary>
    void OnAppQuit() { }
}
