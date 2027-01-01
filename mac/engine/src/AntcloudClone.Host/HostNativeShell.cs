using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Host;

/// <summary>
/// INativeShell implemented with <c>__host_call</c> messages to the native macOS
/// app, which opens links and folders and brings its own or the stream window forward.
/// </summary>
public sealed class HostNativeShell : INativeShell
{
    private readonly Func<string, object?, CancellationToken, Task<JsonElement?>> _callHost;
    private readonly Action<string>? _logError;
    private readonly Func<string, Task<bool>>? _typeText;

    public HostNativeShell(
        Func<string, object?, CancellationToken, Task<JsonElement?>> callHost,
        Action<string>? logError = null,
        Func<string, Task<bool>>? typeText = null)
    {
        _callHost = callHost ?? throw new ArgumentNullException(nameof(callHost));
        _logError = logError;
        _typeText = typeText;
    }

    public void OpenPlans() => Send("shell.openUrl", new { url = "https://antcloud.co/pricing" });

    public void OpenSignup() => Send("shell.openUrl", new { url = "https://antcloud.co/signup" });

    public void OpenSupport() => Send("shell.openUrl", new { url = "mailto:support@antcloud.co" });

    public void OpenUpdate() => Send("shell.openUrl", new { url = "https://download.antcloud.co/Antcloudpc.msi" });

    public void OpenLinkSignIn(string url) => Send("shell.openUrl", new { url });

    public void OpenMicSettings(bool access) => Send("shell.openSettings", new { pane = access ? "microphone" : "sound" });

    public void ShowStream() => Send("window.showStream", null);

    /// <summary>Brings the launcher window forward.</summary>
    public void ShowLauncher() => Send("window.show", null);

    public void ShowInFolder(string path) => Send("shell.revealFile", new { path });

    public void Minimize() => Send("window.minimize", null);

    public void Maximize() => Send("window.maximize", null);

    public void Close() => Send("window.close", null);

    /// <summary>
    /// Types the text on the cloud PC. The stream window takes it directly, so
    /// it needs no clipboard and no keyboard focus, unlike on Windows.
    /// </summary>
    public async Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            text = await ReadClipboardAsync(ct).ConfigureAwait(false);
        }

        if (string.IsNullOrWhiteSpace(text))
        {
            return new UiClipboardResult { Ok = false, Message = "There is no text on the clipboard." };
        }

        if (_typeText is null)
        {
            return new UiClipboardResult { Ok = false, Message = "Start a stream first. The stream window is not open." };
        }

        if (!await _typeText(text).ConfigureAwait(false))
        {
            return new UiClipboardResult { Ok = false, Message = "Open the stream in its full size first, then send the text." };
        }

        ShowStream();
        return new UiClipboardResult { Ok = true, Message = "Text sent to your PC." };
    }

    public async Task<bool> NotifyAsync(string kind, CancellationToken ct = default)
    {
        if (AlertText(kind) is not var (title, body))
        {
            return false;
        }

        return await NotifyAsync(kind, title, body, ct).ConfigureAwait(false);
    }

    public async Task<bool> NotifyAsync(string kind, string title, string body, CancellationToken ct = default)
    {
        try
        {
            var result = await _callHost("notify", new { title, body, kind }, ct).ConfigureAwait(false);
            return result is { ValueKind: JsonValueKind.Object } element &&
                element.TryGetProperty("ok", out var ok) &&
                ok.ValueKind == JsonValueKind.True;
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            Log("notify: " + ex.Message);
            return false;
        }
    }

    // macOS already shows the app's name and icon, so the title says what happened.
    private static (string Title, string Body)? AlertText(string kind) => kind switch
    {
        "ready" => ("Your PC is ready", "You can connect to it now."),
        "low" => ("10 minutes or less left", "Your plan's hours are almost used up."),
        "failed" => ("Your PC didn't start", "Open Antcloud to try again."),
        "lost" => ("Stream interrupted", "Open Antcloud to see what happened."),
        "done" => ("Recording saved", "It is in the Antcloud folder in Movies."),
        "turnoff" => ("Downloads finished", "Your PC turns off in 2 minutes. Open Antcloud to keep it on."),
        "test" => ("Notifications work", "This is how Antcloud tells you things while you do something else."),
        _ => null
    };

    /// <summary>Reads the native clipboard text via <c>clipboard.read</c>.</summary>
    public async Task<string?> ReadClipboardAsync(CancellationToken ct = default)
    {
        try
        {
            var result = await _callHost("clipboard.read", null, ct).ConfigureAwait(false);
            if (result is { ValueKind: JsonValueKind.Object } element &&
                element.TryGetProperty("text", out var text) &&
                text.ValueKind == JsonValueKind.String)
            {
                return text.GetString();
            }
        }
        catch (Exception ex)
        {
            Log("clipboard.read: " + ex.Message);
        }

        return null;
    }

    private void Send(string method, object? payload)
    {
        try
        {
            var task = _callHost(method, payload, CancellationToken.None);
            if (task is null)
            {
                return;
            }

            _ = task.ContinueWith(
                completed =>
                {
                    var error = completed.Exception?.GetBaseException().Message;
                    if (!string.IsNullOrEmpty(error))
                    {
                        Log(method + ": " + error);
                    }
                },
                CancellationToken.None,
                TaskContinuationOptions.OnlyOnFaulted,
                TaskScheduler.Default);
        }
        catch (Exception ex)
        {
            Log(method + ": " + ex.Message);
        }
    }

    private void Log(string message) => _logError?.Invoke(message);
}
