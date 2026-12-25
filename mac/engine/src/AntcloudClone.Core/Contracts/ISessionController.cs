using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Contracts;

public interface ISessionController
{
    SessionSnapshot Snapshot { get; }
    PlanSnapshot? Plan { get; }
    string? LastStopReason { get; }
    event EventHandler<SessionSnapshot>? SnapshotChanged;
    event EventHandler<StreamStatus>? StreamStatusChanged;
    event EventHandler<int>? TimeLeftWarning;
    /// <summary>The client asked to be hidden into keep-alive (Ctrl+F9).</summary>
    event EventHandler? KeepAliveRequested;
    /// <summary>The microphone key (Ctrl+F2) was pressed in the stream window.</summary>
    event EventHandler? MicToggleRequested { add { } remove { } }
    /// <summary>The launcher key (Ctrl+Alt+N) was pressed in the stream window.</summary>
    event EventHandler? LauncherRequested { add { } remove { } }
    /// <summary>Redacted, human-readable trace of socket events for host logs.</summary>
    event EventHandler<string>? Diagnostic;

    Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default);
    Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default);
    Task SendOtpAsync(string phone, CancellationToken ct = default);
    Task ForgotPasswordAsync(string email, CancellationToken ct = default);
    Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default);
    Task LogoutAsync(CancellationToken ct = default);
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
    ClipboardCommand CreateClipboardPasteCommand(string? text = null);
    /// <summary>Show a short text on top of the stream for a moment.</summary>
    Task ShowStreamNoteAsync(string text) => Task.CompletedTask;
}
