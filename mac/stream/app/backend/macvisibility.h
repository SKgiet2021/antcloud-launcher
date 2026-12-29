#pragma once

// Hides or shows the Antcloud windows through AppKit without closing them.
// Called by the IPC "visible" command. Safe from any thread; AppKit calls are
// run on the main thread.
void macSetAppVisible(bool visible);

// Lets SDL leave a full-screen Space that is not in front. Call once the SDL
// window exists, from the main thread.
void macFixFullScreenExit(void* nsWindow);

// Lets the launcher come to the front when it asks for that next. macOS refuses
// it while this app is the active one. Call from the main thread.
void macYieldToLauncher();

// Ctrl+Option+Space reached the stream instead of the launcher.
void macPassVegaShortcut();

// True if macOS wants this app to quit for a logout, a restart or a shutdown.
// Call only while the request to quit is being handled.
bool macAcceptSystemQuit();

// While on, macOS neither slows this process down nor lets the Mac fall asleep
// by itself. The screen may still turn off. Call from the main thread.
void macKeepStreamRunning(bool on);

// While the stream has the whole keyboard, Command shortcuts belong to the
// cloud PC. Without this, Command-Q would also quit this app and Command-H hide
// it, because its own menu hears them too. Pass nullptr to stop.
void macGuardShortcuts(bool (*streamHasKeyboard)());
