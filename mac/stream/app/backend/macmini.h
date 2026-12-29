#pragma once

// The small floating stream window on macOS. All calls are on the main thread
// that runs the SDL event loop.
//
// We keep SDL's titled window (titled NSWindows can become key, so the stream
// shortcut works after a click) and hide the title bar instead of making it
// borderless. The window's old state is saved and put back on leave.
//
// The callbacks tell whether the change happened. It did not when macOS refused it or
// took too long. Leave and cleanup also work without a window: they end all that waits.

// Before the window leaves full screen: from here on the shortcut reaches onShortcut, also
// while macOS moves the window and no window gets keys.
void macPrepareMiniWindow(void (*onShortcut)());
void macEnterMiniWindow(void* nsWindow, int streamWidth, int streamHeight,
                        void (*onDoubleClick)(), void (*onEntered)(bool done));
void macLeaveMiniWindow(void* nsWindow, bool activate);
void macNotifyWhenEnteredFullScreen(void* nsWindow, void (*onDone)(bool done));
void macCleanupMiniWindow(void* nsWindow);
