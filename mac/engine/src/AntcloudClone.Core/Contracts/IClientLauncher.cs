using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Contracts;

public interface IClientProcess
{
    int Id { get; }
    bool HasExited { get; }
    event EventHandler<string>? OutputLine;
    Task WaitForExitAsync(CancellationToken ct = default);
    /// <summary>Ask the client to quit cleanly (WM_CLOSE/IPC) before a forced kill.</summary>
    Task RequestQuitAsync(CancellationToken ct = default);
    /// <summary>Tell the client whether its quit shortcut should hide instead of quit.</summary>
    Task SetKeepAliveAsync(bool enabled);
    /// <summary>Show a short text on top of the stream for a moment.</summary>
    Task ShowNoteAsync(string text) => Task.CompletedTask;
    /// <summary>Type text on the cloud PC. False when the client could not take it.</summary>
    Task<bool> TypeTextAsync(string text) => Task.FromResult(false);
    void SetVisible(bool visible);
    bool IsVisible { get; }
    void Kill();
}

public interface IClientLauncher
{
    string ClientPath { get; }

    /// <summary>
    /// Starts a stream. A <paramref name="hidden"/> one shows neither a window nor
    /// a Dock icon until <see cref="IClientProcess.SetVisible"/> says so.
    /// </summary>
    Task<IClientProcess> LaunchAsync(string vmIp, string appName, StreamSettings settings, int pin, bool hidden, CancellationToken ct = default);

    /// <summary>Attach to a client left running by a previous launcher process.</summary>
    IClientProcess? TryAttachRunning();

    /// <summary>
    /// Kill streaming-client processes left behind by an earlier launcher.
    /// A hidden hold client must never outlive the launcher that owns it: the
    /// vendor sees it as a second stream and resets the session.
    /// </summary>
    void KillRunningClients();
}
