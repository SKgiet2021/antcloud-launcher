using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace AntcloudClone.Desktop;

internal readonly record struct ClientWindow(
    IntPtr Handle,
    int ProcessId,
    string ImagePath,
    string ClassName,
    string Title);

internal static class ClientWindowFinder
{
    public static IntPtr FindStreamWindow(string? clientPath, Func<int?>? excludedProcessId = null)
    {
        var currentProcessId = Environment.ProcessId;
        var excluded = new HashSet<int>();
        var secondDisplayPid = excludedProcessId?.Invoke();
        if (secondDisplayPid is > 0)
        {
            excluded.Add(secondDisplayPid.Value);
        }

        var windows = new List<ClientWindow>();
        foreach (var process in Process.GetProcessesByName("Antcloud"))
        {
            try
            {
                if (process.Id == currentProcessId || process.HasExited)
                {
                    continue;
                }

                var imagePath = process.MainModule?.FileName ?? string.Empty;
                foreach (var window in EnumerateProcessWindows(process.Id, imagePath))
                {
                    windows.Add(window);
                }
            }
            catch
            {
                // Protected or exiting process: skip it.
            }
            finally
            {
                process.Dispose();
            }
        }

        return ChooseStreamWindow(windows, currentProcessId, clientPath, excluded);
    }

    internal static IntPtr ChooseStreamWindow(
        IEnumerable<ClientWindow> windows,
        int currentProcessId,
        string? clientPath,
        ISet<int>? excludedProcessIds = null)
    {
        foreach (var window in windows)
        {
            if (window.Handle == IntPtr.Zero || window.ProcessId == currentProcessId)
            {
                continue;
            }

            if (excludedProcessIds?.Contains(window.ProcessId) == true)
            {
                continue;
            }

            if (!string.IsNullOrWhiteSpace(clientPath) &&
                (string.IsNullOrWhiteSpace(window.ImagePath) ||
                 !string.Equals(
                     Path.GetFullPath(window.ImagePath),
                     Path.GetFullPath(clientPath),
                     StringComparison.OrdinalIgnoreCase)))
            {
                continue;
            }

            if (IsStreamWindow(window.ClassName, window.Title))
            {
                return window.Handle;
            }
        }

        return IntPtr.Zero;
    }

    internal static bool IsStreamWindow(string? className, string? title)
    {
        if (string.Equals(className, "SDL_app", StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        return !string.IsNullOrEmpty(title) &&
               title.EndsWith(" - Antcloud", StringComparison.OrdinalIgnoreCase) &&
               !string.Equals(title, "Antcloud", StringComparison.OrdinalIgnoreCase);
    }

    private static IEnumerable<ClientWindow> EnumerateProcessWindows(int processId, string imagePath)
    {
        var windows = new List<ClientWindow>();
        EnumWindows((handle, _) =>
        {
            GetWindowThreadProcessId(handle, out var ownerProcessId);
            // The client also creates short-lived hidden windows while it probes decoders.
            if (ownerProcessId != processId || !IsWindowVisible(handle))
            {
                return true;
            }

            var title = new StringBuilder(512);
            GetWindowText(handle, title, title.Capacity);
            var className = new StringBuilder(256);
            GetClassName(handle, className, className.Capacity);
            windows.Add(new ClientWindow(handle, processId, imagePath, className.ToString(), title.ToString()));
            return true;
        }, IntPtr.Zero);
        return windows;
    }

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out int processId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int maxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, StringBuilder className, int maxCount);
}
