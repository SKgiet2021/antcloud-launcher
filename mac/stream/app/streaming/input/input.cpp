// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
#include <Limelight.h>
#include <SDL.h>
#include "streaming/session.h"
#include "settings/mappingmanager.h"
#include "path.h"
#include "backend/seconddisplay.h"
#include "utils.h"
#ifdef Q_OS_DARWIN
#include "backend/macrawmouse.h"
#endif

#include <QtGlobal>
#include <QDir>
#include <QGuiApplication>

SdlInputHandler::SdlInputHandler(StreamingPreferences& prefs, int streamWidth, int streamHeight)
    : m_MultiController(prefs.multiController),
      m_GamepadMouse(prefs.gamepadMouse),
      m_SwapMouseButtons(prefs.swapMouseButtons),
      m_ReverseScrollDirection(prefs.reverseScrollDirection),
      m_SwapFaceButtons(prefs.swapFaceButtons),
#ifdef Q_OS_DARWIN
      m_CommandShortcuts(prefs.commandShortcuts),
      m_CommandKey([this](short keyCode, bool down) { sendStandInKey(keyCode, down); }),
#endif
      m_MouseWasInVideoRegion(false),
      m_PendingMouseButtonsAllUpOnVideoRegionLeave(false),
      m_PointerRegionLockActive(false),
      m_PointerRegionLockToggledByUser(false),
      m_MouseButtonHolds(),
      m_MouseButtonsDown(),
      m_ButtonsHeldFromCapture(0),
      m_FakeCaptureActive(false),
      m_Watching(false),
      m_CaptureSystemKeysMode(prefs.captureSysKeysMode),
      m_ShortcutKeysHeld(false),
      m_MouseCursorCapturedVisibilityState(SDL_DISABLE),
      m_LongPressTimer(0),
      m_StreamWidth(streamWidth),
      m_StreamHeight(streamHeight),
      m_AbsoluteMouseMode(prefs.absoluteMouseMode),
      m_AbsoluteTouchMode(prefs.absoluteTouchMode),
      m_DisabledTouchFeedback(false),
      m_LeftButtonReleaseTimer(0),
      m_RightButtonReleaseTimer(0),
      m_DragTimer(0),
      m_DragButton(0),
      m_NumFingersDown(0)
{
    // System keys are always captured when running without a DE
    if (!WMUtils::isRunningDesktopEnvironment()) {
        m_CaptureSystemKeysMode = StreamingPreferences::CSK_ALWAYS;
    }

    if (SecondDisplay::isEnabled()) {
        // Always absolute and never captured, with no keyboard grab.
        m_AbsoluteMouseMode = true;
        m_CaptureSystemKeysMode = StreamingPreferences::CSK_OFF;
    }

    // Allow gamepad input when the app doesn't have focus if requested
    SDL_SetHint(SDL_HINT_JOYSTICK_ALLOW_BACKGROUND_EVENTS, prefs.backgroundGamepad ? "1" : "0");

#if !SDL_VERSION_ATLEAST(2, 0, 15)
    // For older versions of SDL (2.0.14 and earlier), use SDL_HINT_GRAB_KEYBOARD
    SDL_SetHintWithPriority(SDL_HINT_GRAB_KEYBOARD,
                            m_CaptureSystemKeysMode != StreamingPreferences::CSK_OFF ? "1" : "0",
                            SDL_HINT_OVERRIDE);
#endif

    // Opt-out of SDL's built-in Alt+Tab handling while keyboard grab is enabled
    SDL_SetHint("SDL_ALLOW_ALT_TAB_WHILE_GRABBED", "0");

    // Allow clicks to pass through to us when focusing the window. If we're in
    // absolute mouse mode, this will avoid the user having to click twice to
    // trigger a click on the host if the Moonlight window is not focused. In
    // relative mode, the click event will trigger the mouse to be recaptured.
    SDL_SetHint(SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH, "1");

    // Enabling extended input reports allows rumble to function on Bluetooth PS4/PS5
    // controllers, but breaks DirectInput applications. We will enable it because
    // it's likely that working rumble is what the user is expecting. If they don't
    // want this behavior, they can override it with the environment variable.
    SDL_SetHint("SDL_JOYSTICK_HIDAPI_PS4_RUMBLE", "1");
    SDL_SetHint("SDL_JOYSTICK_HIDAPI_PS5_RUMBLE", "1");

    // Populate special key combo configuration
    // The Ctrl-only function keys are handled in keyboard.cpp. macOS keeps
    // Ctrl+F2 to Ctrl+F8 for itself unless the stream has the whole keyboard, so
    // everything works with Ctrl+Alt+Shift and a letter as well.
    //
    // Quit is available on the stock Ctrl+Alt+Shift+Q combo and, by request, on
    // exact Ctrl+F9 (the Ctrl-only handler in keyboard.cpp). Ctrl+F9 requires no
    // Alt/Shift so the old accidental Ctrl+Alt+F9/Ctrl+Shift+F9 triggers are gone.
    m_SpecialKeyCombos[KeyComboQuit].keyCombo = KeyComboQuit;
    m_SpecialKeyCombos[KeyComboQuit].keyCode = SDLK_q;
    m_SpecialKeyCombos[KeyComboQuit].scanCode = SDL_SCANCODE_Q;
    m_SpecialKeyCombos[KeyComboQuit].enabled = true;

    m_SpecialKeyCombos[KeyComboUngrabInput].keyCombo = KeyComboUngrabInput;
    m_SpecialKeyCombos[KeyComboUngrabInput].keyCode = SDLK_z;
    m_SpecialKeyCombos[KeyComboUngrabInput].scanCode = SDL_SCANCODE_Z;
    m_SpecialKeyCombos[KeyComboUngrabInput].enabled = QGuiApplication::platformName() != "eglfs";

    m_SpecialKeyCombos[KeyComboToggleFullScreen].keyCombo = KeyComboToggleFullScreen;
    m_SpecialKeyCombos[KeyComboToggleFullScreen].keyCode = SDLK_x;
    m_SpecialKeyCombos[KeyComboToggleFullScreen].scanCode = SDL_SCANCODE_X;
    m_SpecialKeyCombos[KeyComboToggleFullScreen].enabled = QGuiApplication::platformName() != "eglfs";

    m_SpecialKeyCombos[KeyComboToggleStatsOverlay].keyCombo = KeyComboToggleStatsOverlay;
    m_SpecialKeyCombos[KeyComboToggleStatsOverlay].keyCode = SDLK_s;
    m_SpecialKeyCombos[KeyComboToggleStatsOverlay].scanCode = SDL_SCANCODE_S;
    m_SpecialKeyCombos[KeyComboToggleStatsOverlay].enabled = true;

    m_SpecialKeyCombos[KeyComboToggleMouseMode].keyCombo = KeyComboToggleMouseMode;
    m_SpecialKeyCombos[KeyComboToggleMouseMode].keyCode = SDLK_l;
    m_SpecialKeyCombos[KeyComboToggleMouseMode].scanCode = SDL_SCANCODE_L;
    m_SpecialKeyCombos[KeyComboToggleMouseMode].enabled = true;

    m_SpecialKeyCombos[KeyComboToggleCursorHide].keyCombo = KeyComboToggleCursorHide;
    m_SpecialKeyCombos[KeyComboToggleCursorHide].keyCode = SDLK_c;
    m_SpecialKeyCombos[KeyComboToggleCursorHide].scanCode = SDL_SCANCODE_C;
    m_SpecialKeyCombos[KeyComboToggleCursorHide].enabled = false;

    m_SpecialKeyCombos[KeyComboToggleMinimize].keyCombo = KeyComboToggleMinimize;
    m_SpecialKeyCombos[KeyComboToggleMinimize].keyCode = SDLK_d;
    m_SpecialKeyCombos[KeyComboToggleMinimize].scanCode = SDL_SCANCODE_D;
    m_SpecialKeyCombos[KeyComboToggleMinimize].enabled = QGuiApplication::platformName() != "eglfs";

    m_SpecialKeyCombos[KeyComboPasteText].keyCombo = KeyComboPasteText;
    m_SpecialKeyCombos[KeyComboPasteText].keyCode = SDLK_v;
    m_SpecialKeyCombos[KeyComboPasteText].scanCode = SDL_SCANCODE_V;
    m_SpecialKeyCombos[KeyComboPasteText].enabled = true;

    m_SpecialKeyCombos[KeyComboTogglePointerRegionLock].keyCombo = KeyComboTogglePointerRegionLock;
    m_SpecialKeyCombos[KeyComboTogglePointerRegionLock].keyCode = SDLK_l;
    m_SpecialKeyCombos[KeyComboTogglePointerRegionLock].scanCode = SDL_SCANCODE_L;
    m_SpecialKeyCombos[KeyComboTogglePointerRegionLock].enabled = false;

    m_SpecialKeyCombos[KeyComboToggleCaptureSysKeys].keyCombo = KeyComboToggleCaptureSysKeys;
    m_SpecialKeyCombos[KeyComboToggleCaptureSysKeys].keyCode = SDLK_k;
    m_SpecialKeyCombos[KeyComboToggleCaptureSysKeys].scanCode = SDL_SCANCODE_K;
    m_SpecialKeyCombos[KeyComboToggleCaptureSysKeys].enabled = QGuiApplication::platformName() != "eglfs";

    m_SpecialKeyCombos[KeyComboToggleMic].keyCombo = KeyComboToggleMic;
    m_SpecialKeyCombos[KeyComboToggleMic].keyCode = SDLK_m;
    m_SpecialKeyCombos[KeyComboToggleMic].scanCode = SDL_SCANCODE_M;
    m_SpecialKeyCombos[KeyComboToggleMic].enabled = true;

    m_SpecialKeyCombos[KeyComboDismissWarning].keyCombo = KeyComboDismissWarning;
    m_SpecialKeyCombos[KeyComboDismissWarning].keyCode = SDLK_w;
    m_SpecialKeyCombos[KeyComboDismissWarning].scanCode = SDL_SCANCODE_W;
    m_SpecialKeyCombos[KeyComboDismissWarning].enabled = true;

    // Ctrl+Alt+Shift+T asks the launcher to lower the picture for this stream.
    m_SpecialKeyCombos[KeyComboLowerQuality].keyCombo = KeyComboLowerQuality;
    m_SpecialKeyCombos[KeyComboLowerQuality].keyCode = SDLK_t;
    m_SpecialKeyCombos[KeyComboLowerQuality].scanCode = SDL_SCANCODE_T;
    m_SpecialKeyCombos[KeyComboLowerQuality].enabled = true;
    m_SpecialKeyCombos[KeyComboToggleMini].keyCombo = KeyComboToggleMini;
    m_SpecialKeyCombos[KeyComboToggleMini].keyCode = SDLK_p;
    m_SpecialKeyCombos[KeyComboToggleMini].scanCode = SDL_SCANCODE_P;
    m_SpecialKeyCombos[KeyComboToggleMini].enabled = true;
    m_SpecialKeyCombos[KeyComboSaveReplay].keyCombo = KeyComboSaveReplay;
    m_SpecialKeyCombos[KeyComboSaveReplay].keyCode = SDLK_r;
    m_SpecialKeyCombos[KeyComboSaveReplay].scanCode = SDL_SCANCODE_R;
#ifdef Q_OS_DARWIN
    m_SpecialKeyCombos[KeyComboSaveReplay].enabled = true;
#else
    m_SpecialKeyCombos[KeyComboSaveReplay].enabled = false;
#endif

    SDL_zero(m_GamepadState);
    SDL_zero(m_LastTouchDownEvent);
    SDL_zero(m_LastTouchUpEvent);
    SDL_zero(m_TouchDownEvent);
    if (SecondDisplay::isEnabled()) {
        // Only the main connection should add controllers to the PC.
        m_GamepadMask = 0;
        return;
    }

    m_OldIgnoreDevices = SDL_GetHint(SDL_HINT_GAMECONTROLLER_IGNORE_DEVICES);
    m_OldIgnoreDevicesExcept = SDL_GetHint(SDL_HINT_GAMECONTROLLER_IGNORE_DEVICES_EXCEPT);

    QString streamIgnoreDevices = qgetenv("STREAM_GAMECONTROLLER_IGNORE_DEVICES");
    QString streamIgnoreDevicesExcept = qgetenv("STREAM_GAMECONTROLLER_IGNORE_DEVICES_EXCEPT");

    if (!streamIgnoreDevices.isEmpty() && !streamIgnoreDevices.endsWith(',')) {
        streamIgnoreDevices += ',';
    }
    streamIgnoreDevices += m_OldIgnoreDevices;

    // STREAM_IGNORE_DEVICE_GUIDS allows to specify additional devices to be ignored when starting
    // the stream in case the scope of STREAM_GAMECONTROLLER_IGNORE_DEVICES is too broad. One such
    // case is "Steam Virtual Gamepad" where everything is under the same VID/PID, but different GUIDs.
    // Multiple GUIDs can be provided, but need to be separated by commas:
    //
    //     <GUID>,<GUID>,<GUID>,...
    //
    QString streamIgnoreDeviceGuids = qgetenv("STREAM_IGNORE_DEVICE_GUIDS");
#if QT_VERSION >= QT_VERSION_CHECK(5, 14, 0)
    m_IgnoreDeviceGuids = streamIgnoreDeviceGuids.split(',', Qt::SkipEmptyParts);
#else
    m_IgnoreDeviceGuids = streamIgnoreDeviceGuids.split(',', QString::SkipEmptyParts);
#endif

    // For SDL_HINT_GAMECONTROLLER_IGNORE_DEVICES, we use the union of SDL_GAMECONTROLLER_IGNORE_DEVICES
    // and STREAM_GAMECONTROLLER_IGNORE_DEVICES while streaming. STREAM_GAMECONTROLLER_IGNORE_DEVICES_EXCEPT
    // overrides SDL_GAMECONTROLLER_IGNORE_DEVICES_EXCEPT while streaming.
    SDL_SetHint(SDL_HINT_GAMECONTROLLER_IGNORE_DEVICES, streamIgnoreDevices.toUtf8());
    SDL_SetHint(SDL_HINT_GAMECONTROLLER_IGNORE_DEVICES_EXCEPT, streamIgnoreDevicesExcept.toUtf8());

    // We must initialize joystick explicitly before gamecontroller in order
    // to ensure we receive gamecontroller attach events for gamepads where
    // SDL doesn't have a built-in mapping. By starting joystick first, we
    // can allow mapping manager to update the mappings before GC attach
    // events are generated.
    SDL_assert(!SDL_WasInit(SDL_INIT_JOYSTICK));
    if (SDL_InitSubSystem(SDL_INIT_JOYSTICK) != 0) {
        SDL_LogError(SDL_LOG_CATEGORY_APPLICATION,
                     "SDL_InitSubSystem(SDL_INIT_JOYSTICK) failed: %s",
                     SDL_GetError());
    }

    MappingManager mappingManager;
    mappingManager.applyMappings();

    // Flush gamepad arrival and departure events which may be queued before
    // starting the gamecontroller subsystem again. This prevents us from
    // receiving duplicate arrival and departure events for the same gamepad.
    SDL_FlushEvent(SDL_CONTROLLERDEVICEADDED);
    SDL_FlushEvent(SDL_CONTROLLERDEVICEREMOVED);

    // We need to reinit this each time, since you only get
    // an initial set of gamepad arrival events once per init.
    SDL_assert(!SDL_WasInit(SDL_INIT_GAMECONTROLLER));
    if (SDL_InitSubSystem(SDL_INIT_GAMECONTROLLER) != 0) {
        SDL_LogError(SDL_LOG_CATEGORY_APPLICATION,
                     "SDL_InitSubSystem(SDL_INIT_GAMECONTROLLER) failed: %s",
                     SDL_GetError());
    }

#if !SDL_VERSION_ATLEAST(2, 0, 9)
    SDL_assert(!SDL_WasInit(SDL_INIT_HAPTIC));
    if (SDL_InitSubSystem(SDL_INIT_HAPTIC) != 0) {
        SDL_LogError(SDL_LOG_CATEGORY_APPLICATION,
                     "SDL_InitSubSystem(SDL_INIT_HAPTIC) failed: %s",
                     SDL_GetError());
    }
#endif

    // Initialize the gamepad mask with currently attached gamepads to avoid
    // causing gamepads to unexpectedly disappear and reappear on the host
    // during stream startup as we detect currently attached gamepads one at a time.
    m_GamepadMask = getAttachedGamepadMask();
}

SdlInputHandler::~SdlInputHandler()
{
#ifdef Q_OS_DARWIN
    macStopRawMouse();
#endif

    for (int i = 0; i < MAX_GAMEPADS; i++) {
        if (m_GamepadState[i].mouseEmulationTimer != 0) {
            Session::get()->notifyMouseEmulationMode(false);
            SDL_RemoveTimer(m_GamepadState[i].mouseEmulationTimer);
        }
#if !SDL_VERSION_ATLEAST(2, 0, 9)
        if (m_GamepadState[i].haptic != nullptr) {
            SDL_HapticClose(m_GamepadState[i].haptic);
        }
#endif
        if (m_GamepadState[i].controller != nullptr) {
            SDL_GameControllerClose(m_GamepadState[i].controller);
        }
    }

    SDL_RemoveTimer(m_LongPressTimer);
    SDL_RemoveTimer(m_LeftButtonReleaseTimer);
    SDL_RemoveTimer(m_RightButtonReleaseTimer);
    SDL_RemoveTimer(m_DragTimer);

    if (SecondDisplay::isEnabled()) {
        return;
    }

#if !SDL_VERSION_ATLEAST(2, 0, 9)
    SDL_QuitSubSystem(SDL_INIT_HAPTIC);
    SDL_assert(!SDL_WasInit(SDL_INIT_HAPTIC));
#endif

    SDL_QuitSubSystem(SDL_INIT_GAMECONTROLLER);
    SDL_assert(!SDL_WasInit(SDL_INIT_GAMECONTROLLER));

    SDL_QuitSubSystem(SDL_INIT_JOYSTICK);
    SDL_assert(!SDL_WasInit(SDL_INIT_JOYSTICK));

    // Return background event handling to off
    SDL_SetHint(SDL_HINT_JOYSTICK_ALLOW_BACKGROUND_EVENTS, "0");

    // Restore the ignored devices
    SDL_SetHint(SDL_HINT_GAMECONTROLLER_IGNORE_DEVICES, m_OldIgnoreDevices.toUtf8());
    SDL_SetHint(SDL_HINT_GAMECONTROLLER_IGNORE_DEVICES_EXCEPT, m_OldIgnoreDevicesExcept.toUtf8());

#ifdef STEAM_LINK
    // Hide SDL's cursor on Steam Link after quitting the stream.
    // FIXME: We should also do this for other situations where SDL
    // and Qt will draw their own mouse cursors like KMSDRM or RPi
    // video backends.
    SDL_ShowCursor(SDL_DISABLE);
#endif
}

void SdlInputHandler::setWindow(SDL_Window *window)
{
#ifdef Q_OS_DARWIN
    if (window != nullptr && !SecondDisplay::isEnabled()) {
        macStartRawMouse([this](int dx, int dy) {
            if (!m_Watching && !m_AbsoluteMouseMode && isCaptureActive() && SDL_GetKeyboardFocus() == m_Window) {
                LiSendMouseMoveEvent((short)dx, (short)dy);
            }
        });
    }
#endif

    m_Window = window;
}

void SdlInputHandler::raiseAllKeys()
{
#ifdef Q_OS_DARWIN
    m_CommandKey.reset();
#endif

    if (m_KeysDown.isEmpty()) {
        return;
    }

    SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                "Raising %d keys",
                (int)m_KeysDown.count());

    for (auto keyDown : m_KeysDown) {
        PendingRelease release = {};
        release.isKey = true;
        release.highBit = false;
        release.keyCode = keyDown;
        release.modifiers = 0;
        release.flags = 0;
        sendOrQueueRelease(release);
    }

    m_KeysDown.clear();
}

void SdlInputHandler::raiseAllMouseButtons()
{
    for (int i = SDL_BUTTON_LEFT; i <= SDL_BUTTON_X2; i++) {
        if (m_MouseButtonsDown[i] != 0) {
            const int button = m_MouseButtonsDown[i];
            m_MouseButtonsDown[i] = 0;
            m_ButtonsHeldFromCapture |= SDL_BUTTON(i);
            releaseMouseButton(button, MouseButtonHolderMouse);
        }
    }
}

void SdlInputHandler::releaseOwnerMouseButtons()
{
    raiseAllMouseButtons();
    for (GamepadState& state : m_GamepadState) {
        if (state.controller != nullptr) {
            releaseControllerMouseButtons(&state);
        }
    }
}

bool SdlInputHandler::pressMouseButton(int button, MouseButtonHolder holder)
{
    if (button < BUTTON_LEFT || button > BUTTON_X2) {
        return false;
    }
    if (holder != MouseButtonHolderGamepad && m_MouseButtonHolds[holder][button] > 0) {
        return true;
    }

    // A press must not jump ahead of a release of the same button the PC refused.
    flushPendingRelease(false, 0, button);

    int holders = 0;
    for (int i = 0; i < MouseButtonHolderCount; i++) {
        holders += m_MouseButtonHolds[i][button];
    }
    if (holders == 0 && LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button) != 0) {
        return false;
    }
    m_MouseButtonHolds[holder][button]++;
    return true;
}

bool SdlInputHandler::releaseMouseButton(int button, MouseButtonHolder holder)
{
    if (button < BUTTON_LEFT || button > BUTTON_X2 ||
            m_MouseButtonHolds[holder][button] <= 0) {
        return true;
    }
    m_MouseButtonHolds[holder][button]--;

    int holders = 0;
    for (int i = 0; i < MouseButtonHolderCount; i++) {
        holders += m_MouseButtonHolds[i][button];
    }
    if (holders != 0) {
        return true;
    }

    PendingRelease release = {};
    release.isKey = false;
    release.button = button;
    if (holder == MouseButtonHolderVega) {
        // Vega retries a refused release itself, so its hold stays until then.
        if (!sendRelease(release)) {
            m_MouseButtonHolds[holder][button]++;
            return false;
        }
        return true;
    }
    sendOrQueueRelease(release);
    return true;
}

void SdlInputHandler::releaseControllerMouseButtons(GamepadState* state)
{
    for (int button = BUTTON_LEFT; button <= BUTTON_X2; button++) {
        const int bit = 1 << (button - 1);
        if (state->emulatedMouseButtons & bit) {
            state->emulatedMouseButtons &= ~bit;
            releaseMouseButton(button, MouseButtonHolderGamepad);
        }
    }
}

bool SdlInputHandler::sendRelease(const PendingRelease& release)
{
    if (release.isKey) {
        const short keyCode = release.highBit ? (short)(0x8000 | release.keyCode) : release.keyCode;
        return LiSendKeyboardEvent2(keyCode, KEY_ACTION_UP, release.modifiers, release.flags) == 0;
    }
    return LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, release.button) == 0;
}

void SdlInputHandler::sendOrQueueRelease(const PendingRelease& release)
{
    if (!sendRelease(release)) {
        m_PendingReleases.append(release);
    }
}

void SdlInputHandler::flushPendingRelease(bool isKey, short keyCode, int button)
{
    for (int i = 0; i < m_PendingReleases.size(); ) {
        const PendingRelease& release = m_PendingReleases[i];
        if (release.isKey == isKey &&
                (isKey ? release.keyCode == keyCode : release.button == button)) {
            // The new press decides the order: send the old release now or drop it.
            sendRelease(release);
            m_PendingReleases.removeAt(i);
        }
        else {
            i++;
        }
    }
}

bool SdlInputHandler::retryPendingReleases()
{
    while (!m_PendingReleases.isEmpty()) {
        if (!sendRelease(m_PendingReleases.first())) {
            return false;
        }
        m_PendingReleases.removeFirst();
    }
    return true;
}

void SdlInputHandler::notifyMouseLeave()
{
    // SDL on Windows doesn't send the mouse button up until the mouse re-enters the window
    // after leaving it. This breaks some of the Aero snap gestures, so we'll capture it to
    // allow us to receive the mouse button up events later.
    //
    // On macOS and X11, capturing the mouse allows us to receive mouse motion outside the
    // window (button up already worked without capture).
    if (m_AbsoluteMouseMode && isCaptureActive() && !SecondDisplay::isEnabled()) {
        // NB: Not using SDL_GetGlobalMouseState() because we want our state not the system's
        Uint32 mouseState = SDL_GetMouseState(nullptr, nullptr);
        for (Uint32 button = SDL_BUTTON_LEFT; button <= SDL_BUTTON_X2; button++) {
            if (mouseState & SDL_BUTTON(button)) {
                SDL_CaptureMouse(SDL_TRUE);
                break;
            }
        }
    }
}

void SdlInputHandler::notifyFocusLost()
{
    // Release mouse cursor when another window is activated (e.g. by using ALT+TAB).
    // This lets user to interact with our window's title bar and with the buttons in it.
    // Doing this while the window is full-screen breaks the transition out of FS
    // (desktop and exclusive), so we must check for that before releasing mouse capture.
    if (!(SDL_GetWindowFlags(m_Window) & SDL_WINDOW_FULLSCREEN) && !m_AbsoluteMouseMode) {
        setCaptureActive(false);
    }

    // Raise all keys that are currently pressed. If we don't do this, certain keys
    // used in shortcuts that cause focus loss (such as Alt+Tab) may get stuck down.
    raiseAllKeys();

    // The same goes for a mouse button: Mission Control keeps its release to itself.
    raiseAllMouseButtons();

    // The keys were let go elsewhere, so the stream has the whole keyboard when it comes back.
    if (m_ShortcutKeysHeld) {
        m_ShortcutKeysHeld = false;
        updateKeyboardGrabState();
    }
}

bool SdlInputHandler::isCaptureActive()
{
    if (SDL_GetRelativeMouseMode()) {
        return true;
    }

    // Some platforms don't support SDL_SetRelativeMouseMode
    return m_FakeCaptureActive;
}

void SdlInputHandler::updateKeyboardGrabState()
{
    // Always update the grab state so the runtime toggle can ungrab too.
    bool shouldGrab = !SecondDisplay::isEnabled() &&
            m_CaptureSystemKeysMode != StreamingPreferences::CSK_OFF && isCaptureActive();
    Uint32 windowFlags = SDL_GetWindowFlags(m_Window);
    if (m_CaptureSystemKeysMode == StreamingPreferences::CSK_FULLSCREEN &&
            !(windowFlags & SDL_WINDOW_FULLSCREEN)) {
        // Ungrab if it's fullscreen only and we left fullscreen
        shouldGrab = false;
    }

    // The launcher's own shortcuts, Vega's among them, begin with Ctrl+Option.
    if (m_ShortcutKeysHeld) {
        shouldGrab = false;
    }

    // Don't close the window on Alt+F4 when keyboard grab is enabled
    SDL_SetHint(SDL_HINT_WINDOWS_NO_CLOSE_ON_ALT_F4, shouldGrab ? "1" : "0");

#if SDL_VERSION_ATLEAST(2, 0, 15)
    // On SDL 2.0.15+, we can get keyboard-only grab on Win32, X11, and Wayland.
    // SDL 2.0.18 adds keyboard grab on macOS (if built with non-AppStore APIs).
    SDL_SetWindowKeyboardGrab(m_Window, shouldGrab ? SDL_TRUE : SDL_FALSE);
#endif
}

bool SdlInputHandler::isSystemKeyCaptureActive()
{
    if (m_CaptureSystemKeysMode == StreamingPreferences::CSK_OFF) {
        return false;
    }

    if (m_Window == nullptr) {
        return false;
    }

    Uint32 windowFlags = SDL_GetWindowFlags(m_Window);
    if (!(windowFlags & SDL_WINDOW_INPUT_FOCUS)
#if SDL_VERSION_ATLEAST(2, 0, 15)
            || !(windowFlags & SDL_WINDOW_KEYBOARD_GRABBED)
#else
            || !(windowFlags & SDL_WINDOW_INPUT_GRABBED)
#endif
            )
    {
        return false;
    }

    if (m_CaptureSystemKeysMode == StreamingPreferences::CSK_FULLSCREEN &&
            !(windowFlags & SDL_WINDOW_FULLSCREEN)) {
        return false;
    }

    return true;
}

void SdlInputHandler::setWatching(bool watching)
{
    m_Watching = watching;
}

void SdlInputHandler::setCaptureActive(bool active)
{
    if (active) {
        // If we're in relative mode, try to activate SDL's relative mouse mode
        if (m_AbsoluteMouseMode || SecondDisplay::isEnabled() || SDL_SetRelativeMouseMode(SDL_TRUE) < 0) {
            // Relative mouse mode didn't work or was disabled, so we'll just hide the cursor
            SDL_ShowCursor(m_MouseCursorCapturedVisibilityState);
            m_FakeCaptureActive = true;
        }

        // Synchronize the client and host cursor when activating absolute capture
        if (m_AbsoluteMouseMode) {
            int mouseX, mouseY;
            int windowX, windowY;

            // We have to use SDL_GetGlobalMouseState() because macOS may not reflect
            // the new position of the mouse when outside the window.
            SDL_GetGlobalMouseState(&mouseX, &mouseY);

            // Convert global mouse state to window-relative
            SDL_GetWindowPosition(m_Window, &windowX, &windowY);
            mouseX -= windowX;
            mouseY -= windowY;

            if (isMouseInVideoRegion(mouseX, mouseY)) {
                // Synthesize a mouse event to synchronize the cursor
                SDL_MouseMotionEvent motionEvent = {};
                motionEvent.type = SDL_MOUSEMOTION;
                motionEvent.timestamp = SDL_GetTicks();
                motionEvent.windowID = SDL_GetWindowID(m_Window);
                motionEvent.x = mouseX;
                motionEvent.y = mouseY;
                handleMouseMotionEvent(&motionEvent);
            }
        }
    }
    else {
        // The PC won't hear it when these are let go
        raiseAllMouseButtons();

        if (m_FakeCaptureActive) {
            // Display the cursor again
            SDL_ShowCursor(SDL_ENABLE);
            m_FakeCaptureActive = false;
        }
        else {
            SDL_SetRelativeMouseMode(SDL_FALSE);
        }
    }

    // Update mouse pointer region constraints
    updatePointerRegionLock();

    // Now update the keyboard grab
    updateKeyboardGrabState();
}

void SdlInputHandler::setMouseFree(bool free, bool capture)
{
    if (SecondDisplay::isEnabled() || m_AbsoluteMouseMode == free) {
        return;
    }

    setCaptureActive(false);
    raiseAllKeys();
    m_AbsoluteMouseMode = free;
    if (capture) {
        setCaptureActive(true);
    }

    if (Session::get() != nullptr) {
        Session::get()->showNote(m_AbsoluteMouseMode ? "Mouse is free" : "Mouse is locked to the stream");
    }
}

void SdlInputHandler::handleTouchFingerEvent(SDL_TouchFingerEvent* event)
{
    if (m_Watching) {
        return;
    }
#if SDL_VERSION_ATLEAST(2, 0, 10)
    if (SDL_GetTouchDeviceType(event->touchId) != SDL_TOUCH_DEVICE_DIRECT) {
        // Ignore anything that isn't a touchscreen. We may get callbacks
        // for trackpads, but we want to handle those in the mouse path.
        return;
    }
#elif defined(Q_OS_DARWIN)
    // SDL2 sends touch events from trackpads by default on
    // macOS. This totally screws our actual mouse handling,
    // so we must explicitly ignore touch events on macOS
    // until SDL 2.0.10 where we have SDL_GetTouchDeviceType()
    // to tell them apart.
    return;
#endif

    if (m_AbsoluteTouchMode) {
        handleAbsoluteFingerEvent(event);
    }
    else {
        handleRelativeFingerEvent(event);
    }
}
