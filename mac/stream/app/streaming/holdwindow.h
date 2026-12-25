#ifndef R2_WINDOW_HOLDWINDOW_H
#define R2_WINDOW_HOLDWINDOW_H

#ifdef _WIN32
#include <Windows.h>

// Windows lets only the foreground process hand focus to another one. Without
// this the launcher flashes in the taskbar instead of coming forward.
inline void allowLauncherForeground()
{
    AllowSetForegroundWindow(ASFW_ANY);
}

inline bool isLauncherHeldWindow(HWND hwnd)
{
    if (hwnd == nullptr) {
        return false;
    }

    SetLastError(ERROR_SUCCESS);
    const LONG_PTR exStyle = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (exStyle == 0 && GetLastError() != ERROR_SUCCESS) {
        return false;
    }

    const LONG_PTR requiredStyle = WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE;
    if ((exStyle & requiredStyle) != requiredStyle) {
        return false;
    }

    COLORREF colorKey = 0;
    BYTE alpha = 0;
    DWORD flags = 0;
    if (!GetLayeredWindowAttributes(hwnd, &colorKey, &alpha, &flags)) {
        return false;
    }

    return (flags & LWA_ALPHA) != 0 && alpha == 0;
}
#endif

#endif
