using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Contracts;

public readonly record struct StopResult(bool Sent, bool Cancelled = false);

public interface ISessionController
{
    SessionSnapshot Snapshot { get; }
    PlanSnapshot? Plan { get; }
    IClock? Clock => null;
    string? LastStopReason { get; }
    bool HasRecordedVm => false;
    event EventHandler<SessionSnapshot>? SnapshotChanged;
    /// <summary>The plan was read or changed, for example renewed.</summary>
    event EventHandler<PlanSnapshot>? PlanChanged { add { } remove { } }
    event EventHandler<StreamStatus>? StreamStatusChanged;
    event EventHandler<int>? TimeLeftWarning;
    /// <summary>The client asked to be hidden into keep-alive (Ctrl+F9).</summary>
    event EventHandler? KeepAliveRequested;
    /// <summary>The microphone key (Ctrl+F2) was pressed in the stream window.</summary>
    event EventHandler? MicToggleRequested { add { } remove { } }
    /// <summary>The launcher key (Ctrl+Alt+N) was pressed in the stream window.</summary>
    event EventHandler? LauncherRequested { add { } remove { } }
    /// <summary>The lower-quality key was pressed in the stream window.</summary>
    event EventHandler? LowerQualityRequested { add { } remove { } }
    /// <summary>The stream window was replaced while the state stayed Streaming.</summary>
    event EventHandler? StreamReopened { add { } remove { } }
    /// <summary>Whether an offer is open, the stream is lowered, and recording blocks it.</summary>
    event EventHandler<StreamQualityState>? QualityChanged { add { } remove { } }
    /// <summary>Redacted, human-readable trace of socket events for host logs.</summary>
    event EventHandler<string>? Diagnostic;

    Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default);
    Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default);
    Task SendOtpAsync(string phone, CancellationToken ct = default);
    Task ForgotPasswordAsync(string email, CancellationToken ct = default);
    Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default);
    Task LogoutAsync(CancellationToken ct = default);
    /// <summary>Reads the plan again from the account service. False when it could not be refreshed.</summary>
    Task<bool> RefreshPlanAsync(CancellationToken ct = default) => Task.FromResult(false);
    Task StartAsync(StartSessionOptions options, CancellationToken ct = default);
    Task<bool> AdoptRunningClientAsync(CancellationToken ct = default);
    Task<bool> TryOfferReconnectAsync(CancellationToken ct = default) => Task.FromResult(false);
    Task ConnectAsync(StreamSettings settings, CancellationToken ct = default);
    Task EnableKeepAliveAsync(StreamSettings settings, CancellationToken ct = default);
    Task SwitchToKeepAliveAsync(StreamSettings settings, CancellationToken ct = default);
    /// <summary>Set whether End session should park the VM, without changing state.</summary>
    void SetKeepAliveIntent(bool enabled);
    /// <summary>What a client-side exit (Ctrl+F9) does with the VM.</summary>
    StreamLeaveAction LeaveAction { get => StreamLeaveAction.Ask; set { } }
    /// <summary>Answer the pending <see cref="SessionSnapshot.LeavePrompt"/>.</summary>
    Task ResolveLeaveAsync(bool keep, CancellationToken ct = default) => Task.CompletedTask;
    void DismissError();
    void EndCooldown();
    Task DisconnectAsync(CancellationToken ct = default);
    Task StopAsync(CancellationToken ct = default);
    async Task<StopResult> StopWithResultAsync(CancellationToken ct = default)
    {
        await StopAsync(ct);
        return default;
    }
    ClipboardCommand CreateClipboardPasteCommand(string? text = null);
    /// <summary>Show a short text on top of the stream for a moment.</summary>
    Task ShowStreamNoteAsync(string text) => Task.CompletedTask;
    /// <summary>Lock or free the mouse in the visible running stream. False when it could not be done.</summary>
    Task<bool> SetMouseFreeAsync(bool free, CancellationToken ct = default) => Task.FromResult(false);
    /// <summary>Lower the picture for this stream now (offer button, key).</summary>
    Task<StreamQualityState> LowerQualityAsync(CancellationToken ct = default)
        => Task.FromResult(new StreamQualityState());
    /// <summary>"Keep it as it is": no more offers during this stream.</summary>
    StreamQualityState DeclineQualityOffer() => new();
    /// <summary>Recording stops a lower picture from being offered with a button.</summary>
    void SetRecordingActive(bool active) { }
    /// <summary>Turn the small floating stream window on or off. False if the client could not take it.</summary>
    Task<bool> SetStreamMiniAsync(bool on, CancellationToken ct = default) => Task.FromResult(false);
    /// <summary>Save an instant replay from the running stream window. False if the client could not take it.</summary>
    Task<bool> SaveReplayAsync(CancellationToken ct = default) => Task.FromResult(false);
}
