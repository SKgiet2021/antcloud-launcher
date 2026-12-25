using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Desktop;

internal sealed class NativeShell : INativeShell
{
    private const byte VkControl = 0x11;
    private const byte VkF6 = 0x75;
    private const uint KeyUp = 0x0002;

    private readonly MainWindow _window;
    private readonly string? _clientPath;
    private readonly Func<int?>? _excludedProcessId;

    public NativeShell(MainWindow window, string? clientPath, Func<int?>? excludedProcessId = null)
    {
        _window = window;
        _clientPath = clientPath;
        _excludedProcessId = excludedProcessId;
    }

    public void OpenPlans() => OpenUrl("https://antcloud.co/pricing");

    public void OpenSignup() => OpenUrl("https://antcloud.co/signup");

    public void OpenSupport() => OpenUrl("mailto:support@antcloud.co");

    public void OpenUpdate() => OpenUrl("https://download.antcloud.co/Antcloudpc.msi");

    public void Minimize()
        => _window.Dispatcher.Invoke(() => _window.WindowState = WindowState.Minimized);

    public void Maximize()
        => _window.Dispatcher.Invoke(() =>
        {
            _window.WindowState = _window.WindowState == WindowState.Maximized
                ? WindowState.Normal
                : WindowState.Maximized;
        });

    public void Close() => _window.Dispatcher.Invoke(_window.Close);

    public Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
    {
        try
        {
            var hasText = _window.Dispatcher.Invoke(() =>
            {
                if (!string.IsNullOrWhiteSpace(text))
                {
                    Clipboard.SetText(text);
                    return true;
                }

                return Clipboard.ContainsText();
            });

            if (!hasText)
            {
                return Task.FromResult(new UiClipboardResult
                {
                    Ok = false,
                    Message = "There is no text on the Windows clipboard."
                });
            }

            var client = ClientWindowFinder.FindStreamWindow(_clientPath, _excludedProcessId);

            if (client == IntPtr.Zero)
            {
                return Task.FromResult(new UiClipboardResult
                {
                    Ok = false,
                    Message = "Start a stream first — the VM window is not open."
                });
            }

            var sent = _window.Dispatcher.Invoke(() =>
            {
                if (GetForegroundWindow() != client)
                {
                    SetForegroundWindow(client);
                    for (var attempt = 0; attempt < 15 && GetForegroundWindow() != client; attempt++)
                    {
                        Thread.Sleep(20);
                    }
                }

                if (GetForegroundWindow() != client)
                {
                    return false;
                }

                keybd_event(VkControl, 0, 0, UIntPtr.Zero);
                keybd_event(VkF6, 0, 0, UIntPtr.Zero);
                keybd_event(VkF6, 0, KeyUp, UIntPtr.Zero);
                keybd_event(VkControl, 0, KeyUp, UIntPtr.Zero);
                return true;
            });

            if (!sent)
            {
                return Task.FromResult(new UiClipboardResult
                {
                    Ok = false,
                    Message = "The streaming window is not in the foreground. Click it and try again."
                });
            }

            return Task.FromResult(new UiClipboardResult
            {
                Ok = true,
                Message = "Clipboard text sent to the streaming window."
            });
        }
        catch (Exception ex)
        {
            return Task.FromResult(new UiClipboardResult { Ok = false, Message = ex.Message });
        }
    }

    public void OpenLinkSignIn(string url) => OpenUrl(url);

    public void OpenMicSettings(bool access)
        => OpenUrl(access ? "ms-settings:privacy-microphone" : "ms-settings:sound");

    public void ShowInFolder(string path)
        => Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = false })?.Dispose();

    public void ShowStream()
        => _window.Dispatcher.Invoke(() =>
        {
            var client = ClientWindowFinder.FindStreamWindow(_clientPath, _excludedProcessId);
            if (client != IntPtr.Zero)
            {
                if (IsIconic(client))
                {
                    ShowWindow(client, 9); // SW_RESTORE
                }

                SetForegroundWindow(client);
            }
        });

    private static void OpenUrl(string url)
    {
        try
        {
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        }
        catch
        {
            // External links are best effort.
        }
    }

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int command);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
}
