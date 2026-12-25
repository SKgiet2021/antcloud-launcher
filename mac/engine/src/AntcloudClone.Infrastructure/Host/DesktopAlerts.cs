using System.Runtime.InteropServices;

namespace AntcloudClone.Infrastructure.Host;

public static class DesktopAlerts
{
    private const string Title = "Antcloud";
    private const int IconResourceId = 32516;
    private const int IconRetentionMilliseconds = 30000;

    private const uint NIM_ADD = 0x00000000;
    private const uint NIM_MODIFY = 0x00000001;
    private const uint NIM_DELETE = 0x00000002;

    private const uint NIF_ICON = 0x00000002;
    private const uint NIF_TIP = 0x00000004;
    private const uint NIF_INFO = 0x00000010;

    private const uint NIIF_INFO = 0x00000001;
    private const uint NIIF_RESPECT_QUIET_TIME = 0x00000080;

    private static readonly object Gate = new();
    private static readonly uint IconId = unchecked((uint)Environment.ProcessId);
    private static int _generation;
    private static bool _iconAdded;
    private static IntPtr _ownerWindow;
    private static System.Threading.Timer? _cleanupTimer;

    public static bool Show(string kind)
    {
        if (!TryGetMessage(kind, out var message) || !OperatingSystem.IsWindows())
        {
            return false;
        }

        try
        {
            lock (Gate)
            {
                return ShowCore(message);
            }
        }
        catch
        {
            return false;
        }
    }

    private static bool ShowCore(string message)
    {
        var added = false;
        var handed = false;

        IntPtr owner = IntPtr.Zero;
        try
        {
            owner = ResolveOwnerWindow();
            if (owner == IntPtr.Zero)
            {
                return false;
            }

            var icon = LoadIcon(IntPtr.Zero, new IntPtr(IconResourceId));
            if (icon == IntPtr.Zero)
            {
                return false;
            }

            if (!_iconAdded)
            {
                var add = CreateBaseData(owner);
                add.uFlags = NIF_ICON | NIF_TIP;
                add.hIcon = icon;
                add.szTip = Title;
                if (!Shell_NotifyIcon(NIM_ADD, ref add))
                {
                    return false;
                }

                _iconAdded = true;
                added = true;
            }

            var info = CreateInfoData(message, owner);
            if (!Shell_NotifyIcon(NIM_MODIFY, ref info))
            {
                DeleteIcon(owner);
                _iconAdded = false;
                added = false;

                var replacement = CreateBaseData(owner);
                replacement.uFlags = NIF_ICON | NIF_TIP;
                replacement.hIcon = icon;
                replacement.szTip = Title;
                if (!Shell_NotifyIcon(NIM_ADD, ref replacement))
                {
                    return false;
                }

                _iconAdded = true;
                added = true;

                info = CreateInfoData(message, owner);
                if (!Shell_NotifyIcon(NIM_MODIFY, ref info))
                {
                    return false;
                }
            }

            var nextGeneration = unchecked(_generation + 1);
            var nextTimer = new System.Threading.Timer(
                static state => Expire(((CleanupState)state!).Generation),
                new CleanupState(nextGeneration),
                IconRetentionMilliseconds,
                Timeout.Infinite);
            _generation = nextGeneration;
            var previousTimer = _cleanupTimer;
            _cleanupTimer = nextTimer;
            previousTimer?.Dispose();
            handed = true;
            return true;
        }
        finally
        {
            if (!handed && added)
            {
                DeleteIcon(owner);
                _iconAdded = false;
            }
        }
    }

    private static bool TryGetMessage(string? kind, out string message)
    {
        switch (kind)
        {
            case "ready":
                message = "PC ready to connect";
                return true;
            case "failed":
                message = "PC did not start";
                return true;
            case "low":
                message = "10 min or less remaining";
                return true;
            case "lost":
                message = "Stream interrupted, check launcher";
                return true;
            case "done":
                message = "Recording saved";
                return true;
            case "test":
                message = "Desktop alerts configured";
                return true;
            default:
                message = string.Empty;
                return false;
        }
    }

    private static IntPtr ResolveOwnerWindow()
    {
        if (_ownerWindow != IntPtr.Zero && IsWindow(_ownerWindow))
        {
            return _ownerWindow;
        }

        _ownerWindow = IntPtr.Zero;
        using var process = System.Diagnostics.Process.GetCurrentProcess();
        var handle = process.MainWindowHandle;
        if (handle == IntPtr.Zero || !IsWindow(handle))
        {
            return IntPtr.Zero;
        }

        _ownerWindow = handle;
        return handle;
    }

    private static NotifyIconData CreateBaseData(IntPtr owner)
        => new()
        {
            cbSize = (uint)Marshal.SizeOf<NotifyIconData>(),
            hWnd = owner,
            uID = IconId,
            szTip = string.Empty,
            szInfo = string.Empty,
            szInfoTitle = string.Empty
        };

    private static NotifyIconData CreateInfoData(string message, IntPtr owner)
    {
        var data = CreateBaseData(owner);
        data.uFlags = NIF_INFO;
        data.szInfo = message;
        data.szInfoTitle = Title;
        data.uTimeout = 10000;
        data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
        return data;
    }

    private static void DeleteIcon(IntPtr owner)
    {
        try
        {
            var data = CreateBaseData(owner);
            Shell_NotifyIcon(NIM_DELETE, ref data);
        }
        catch
        {
        }
    }

    private static void Expire(int generation)
    {
        System.Threading.Timer? expiredTimer = null;
        try
        {
            lock (Gate)
            {
                if (generation != _generation)
                {
                    return;
                }

                if (_iconAdded)
                {
                    DeleteIcon(_ownerWindow);
                    _iconAdded = false;
                }

                expiredTimer = _cleanupTimer;
                _cleanupTimer = null;
            }

            expiredTimer?.Dispose();
        }
        catch
        {
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NotifyIconData
    {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szTip;

        public uint dwState;
        public uint dwStateMask;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string szInfo;

        public uint uTimeout;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string szInfoTitle;

        public uint dwInfoFlags;
        public Guid guidItem;
        public IntPtr hBalloonIcon;
    }

    private sealed class CleanupState
    {
        public CleanupState(int generation)
        {
            Generation = generation;
        }

        public int Generation { get; }
    }

    [DllImport("shell32.dll", EntryPoint = "Shell_NotifyIconW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool Shell_NotifyIcon(uint dwMessage, ref NotifyIconData lpData);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll", EntryPoint = "LoadIconW", SetLastError = true)]
    private static extern IntPtr LoadIcon(IntPtr hInstance, IntPtr lpIconName);
}