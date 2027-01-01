// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
#include "streaming/session.h"
#include "backend/ipcmanager.h"
#include "backend/seconddisplay.h"
#ifdef Q_OS_DARWIN
#include "backend/macvisibility.h"
#include "streaming/macreplay.h"
#include <CoreFoundation/CoreFoundation.h>
#endif
#include "streaming/holdwindow.h"

#include <Limelight.h>
#include <SDL.h>
#ifdef Q_OS_DARWIN
#include <utility>
#endif

#define VK_0 0x30
#define VK_A 0x41

// These are real Windows VK_* codes
#ifndef VK_F1
#define VK_F1 0x70
#define VK_F13 0x7C
#define VK_NUMPAD0 0x60
#endif

void SdlInputHandler::typeText(char* text)
{
    if (m_Watching) {
        return;
    }

    // Force raise all keys to ensure that none of them interfere
    // with the text we're going to type.
    raiseAllKeys();

    // Sending both CR and LF will lead to two newlines in the destination for
    // each newline in the source, so we fix up any CRLFs into just a single LF.
    char* out = text;
    for (const char* c = text; *c != 0; c++) {
        if (*c != '\r' || *(c + 1) != '\n') {
            *out++ = *c;
        }
    }
    *out = 0;

    // Send this text to the PC
    LiSendUtf8TextEvent(text, (unsigned int)strlen(text));
}

#ifdef Q_OS_DARWIN
void SdlInputHandler::requestLauncher()
{
    if (SecondDisplay::isEnabled()) {
        return;
    }
    macYieldToLauncher();
    SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                "Antcloud launcher requested");
    raiseAllKeys();
}
#endif

void SdlInputHandler::leaveStream()
{
    performSpecialKeyCombo(KeyComboQuit);
}

void SdlInputHandler::performSpecialKeyCombo(KeyCombo combo)
{
    if (SecondDisplay::isEnabled()) {
        // The second display never announces the main stream's shortcuts.
        if (combo == KeyComboQuit) {
            SDL_Event event {};
            event.type = SDL_QUIT;
            event.quit.timestamp = SDL_GetTicks();
            SDL_PushEvent(&event);
        }
        return;
    }

    switch (combo) {
    case KeyComboQuit:
#ifdef Q_OS_DARWIN
        // The launcher may have a question for the user now.
        macYieldToLauncher();
#endif
        // With Keep-alive enabled the launcher hides this same client
        // instead of ending the stream and launching a second one (which
        // the vendor rejects while the old RTSP session is still held).
        if (IpcManager::instance() != nullptr && IpcManager::instance()->isKeepAliveEnabled()) {
#ifdef _WIN32
            allowLauncherForeground();
#endif
            SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                        "Antcloud keepalive hide requested");
            setCaptureActive(false);
            raiseAllKeys();
            break;
        }

        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected quit key combo");

        // Push a quit event to the main loop
        SDL_Event event;
        event.type = SDL_QUIT;
        event.quit.timestamp = SDL_GetTicks();
        SDL_PushEvent(&event);
        break;

    case KeyComboUngrabInput:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected mouse capture toggle combo");

        // Stop handling future input
        setCaptureActive(!isCaptureActive());

        // Force raise all keys to ensure they aren't stuck,
        // since we won't get their key up events.
        raiseAllKeys();
        break;

    case KeyComboToggleFullScreen:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected full-screen toggle combo");
        Session::s_ActiveSession->toggleFullscreen();

        // Force raise all keys just be safe across this full-screen/windowed
        // transition just in case key events get lost.
        raiseAllKeys();
        break;

    case KeyComboToggleStatsOverlay:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected stats toggle combo");

        // Toggle the stats overlay
        Session::get()->getOverlayManager().setOverlayState(Overlay::OverlayDebug,
                                                            !Session::get()->getOverlayManager().isOverlayEnabled(Overlay::OverlayDebug));
        break;

    case KeyComboToggleMouseMode:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected mouse mode toggle combo");

        setMouseFree(!m_AbsoluteMouseMode);
        break;

    case KeyComboToggleCursorHide:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected show mouse combo");

        if (!SDL_GetRelativeMouseMode()) {
            m_MouseCursorCapturedVisibilityState = !m_MouseCursorCapturedVisibilityState;
            SDL_ShowCursor(m_MouseCursorCapturedVisibilityState);
        }
        else {
            SDL_LogWarn(SDL_LOG_CATEGORY_APPLICATION,
                        "Cursor can only be shown in remote desktop mouse mode");
        }
        break;

    case KeyComboToggleMinimize:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected minimize combo");
#ifdef Q_OS_DARWIN
        if (SDL_GetWindowFlags(m_Window) & SDL_WINDOW_FULLSCREEN) {
            // macOS cannot minimize a window in its own Space. Going to the
            // launcher leaves that Space, and the stream stays one swipe away.
            requestLauncher();
            break;
        }
#endif
        SDL_MinimizeWindow(m_Window);
        break;

    case KeyComboPasteText:
    {
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected type clipboard text combo");

        char* text;
        if (SDL_HasClipboardText() && (text = SDL_GetClipboardText()) != nullptr) {
            typeText(text);

            // SDL_GetClipboardText() allocates, so we must free
            SDL_free((void*)text);
        }
        else {
            SDL_LogWarn(SDL_LOG_CATEGORY_APPLICATION,
                        "No text in clipboard to paste!");
        }
        break;
    }

    case KeyComboTogglePointerRegionLock:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected pointer region lock toggle combo");
        m_PointerRegionLockActive = !m_PointerRegionLockActive;

        // Remember that the user changed this manually, so we don't mess with it anymore
        // during windowed <-> full-screen transitions.
        m_PointerRegionLockToggledByUser = true;

        // Apply the new region lock
        updatePointerRegionLock();
        break;

    case KeyComboToggleCaptureSysKeys:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected keyboard grab toggle combo");

        // Toggle runtime keyboard capture and update SDL's grab immediately.
        m_CaptureSystemKeysMode = isSystemKeyCaptureActive() ?
                    StreamingPreferences::CSK_OFF : StreamingPreferences::CSK_ALWAYS;
        updateKeyboardGrabState();
        break;

    case KeyComboToggleMic:
        // The launcher owns the microphone. It answers with a note.
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Antcloud mic toggle requested");
        break;

    case KeyComboDismissWarning:
        Session::get()->dismissConnectionWarning();
        break;

    case KeyComboLowerQuality:
        // The launcher owns the bitrate. It answers with a note, or reopens the stream lower.
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Antcloud lower quality requested");
        break;

    case KeyComboToggleMini:
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Detected mini stream toggle combo");
        Session::s_ActiveSession->toggleMiniStream();
        raiseAllKeys();
        break;

    case KeyComboSaveReplay:
#ifdef Q_OS_DARWIN
        SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                    "Antcloud replay requested");
        MacReplay::save();
#endif
        break;

    default:
        Q_UNREACHABLE();
    }
}

#ifdef Q_OS_DARWIN
namespace {
// The modifier flags for the modifier keys Vega currently holds down.
char vegaModifiers(const QList<int>& keys)
{
    char modifiers = 0;
    for (int vk : keys) {
        switch (vk) {
        case 0x10: case 0xA0: case 0xA1: // Shift
            modifiers |= MODIFIER_SHIFT;
            break;
        case 0x11: case 0xA2: case 0xA3: // Control
            modifiers |= MODIFIER_CTRL;
            break;
        case 0x12: case 0xA4: case 0xA5: // Alt
            modifiers |= MODIFIER_ALT;
            break;
        case 0x5B: case 0x5C: // Windows key
            modifiers |= MODIFIER_META;
            break;
        default:
            break;
        }
    }
    return modifiers;
}
}

SdlInputHandler::VegaResult SdlInputHandler::VegaHeld::key(int vk, bool down)
{
    if (vk <= 0 || vk > 0xFF) {
        return VegaResult::Invalid;
    }
    // A modifier sends its own flag on the way down and not on the way up.
    auto nextKeys = keys;
    if (down) {
        if (!nextKeys.contains(vk)) {
            nextKeys.append(vk);
        }
    }
    else {
        nextKeys.removeAll(vk);
    }
    if (LiSendKeyboardEvent((short)(0x8000 | vk), down ? KEY_ACTION_DOWN : KEY_ACTION_UP,
                            vegaModifiers(nextKeys)) != 0) {
        return VegaResult::Busy;
    }
    keys = std::move(nextKeys);
    return VegaResult::Sent;
}

bool SdlInputHandler::vegaText(const QString& text)
{
    if (text.isEmpty()) {
        return true;
    }
    QByteArray utf8 = text.toUtf8();
    // Like typeText, CRLF is one line ending, not two.
    utf8.replace("\r\n", "\n");
    return LiSendUtf8TextEvent(utf8.constData(), (unsigned int)utf8.size()) == 0;
}

bool SdlInputHandler::VegaHeld::release(SdlInputHandler* handler)
{
    while (!buttons.isEmpty()) {
        const int button = buttons.last();
        const bool sent = handler != nullptr ?
                    handler->releaseMouseButton(button, MouseButtonHolderVega) :
                    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button) == 0;
        if (!sent) {
            return false;
        }
        buttons.removeLast();
    }

    // Newest first, so a modifier is still reported while the key it belongs to goes up.
    while (!keys.isEmpty()) {
        if (key(keys.last(), false) != VegaResult::Sent) {
            return false;
        }
    }
    return true;
}

void SdlInputHandler::sendStandInKey(short keyCode, bool down)
{
    if (down) {
        flushPendingRelease(true, keyCode, 0);
        const char modifiers = keyCode == CommandKey::VkLeftControl ? MODIFIER_CTRL :
                    keyCode == CommandKey::VkLeftAlt ? MODIFIER_ALT : MODIFIER_META;
        if (LiSendKeyboardEvent(0x8000 | keyCode, KEY_ACTION_DOWN, modifiers) != 0) {
            return;
        }
        m_KeysDown.insert(keyCode);
        return;
    }

    if (!m_KeysDown.remove(keyCode)) {
        // Its own release came through already.
        return;
    }

    PendingRelease release = {};
    release.isKey = true;
    release.highBit = true;
    release.keyCode = keyCode;
    release.modifiers = 0;
    release.flags = 0;
    sendOrQueueRelease(release);
}
#endif

void SdlInputHandler::handleKeyEvent(SDL_KeyboardEvent* event)
{
    short keyCode;
    char modifiers;
    char flags = 0;

    if (event->repeat) {
        // Ignore repeat key down events
        SDL_assert(event->state == SDL_PRESSED);
        return;
    }

    if (SecondDisplay::isEnabled() && m_Window != nullptr &&
            (SDL_GetWindowFlags(m_Window) & SDL_WINDOW_INPUT_FOCUS) == 0) {
        // Keys go to the second display only while its window is focused.
        return;
    }

#ifdef Q_OS_DARWIN
    // While the stream has the whole keyboard, macOS keeps every system-wide shortcut from the
    // other apps. It gets them back as long as exactly Ctrl+Option is held, so that the launcher
    // hears its own, their release too. Any other key with them still goes to the PC.
    const Uint16 heldModifiers = event->keysym.mod & (KMOD_CTRL | KMOD_ALT | KMOD_SHIFT | KMOD_GUI);
    const bool shortcutKeysHeld = (heldModifiers & KMOD_CTRL) && (heldModifiers & KMOD_ALT) &&
            !(heldModifiers & (KMOD_SHIFT | KMOD_GUI));
    if (shortcutKeysHeld != m_ShortcutKeysHeld) {
        m_ShortcutKeysHeld = shortcutKeysHeld;
        updateKeyboardGrabState();
    }

    // A very quick press comes before macOS has the shortcuts back, so it is passed on from
    // here. With Vega switched off nobody listens, and the PC gets the keys as ever.
    if (!SecondDisplay::isEnabled() && shortcutKeysHeld && event->state == SDL_PRESSED) {
        if (event->keysym.scancode == SDL_SCANCODE_SPACE) {
            macPassVegaShortcut();
        } else if (event->keysym.scancode == SDL_SCANCODE_M) {
            // Control-Option-M mutes Vega in a live talk. Its own name keeps it apart from Space,
            // which shows, hides or stops the bar.
            CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(),
                                                 CFSTR("com.antcloud-clone.vega-mute-shortcut"),
                                                 NULL, NULL, true);
        }
    }
#endif

    if (m_Watching) {
        // Only the local shortcuts work while the small window is watching.
        if (event->state != SDL_PRESSED) {
            return;
        }
        const SDL_Keycode sym = event->keysym.sym;
        const SDL_Scancode scancode = event->keysym.scancode;
        const Uint16 mods = event->keysym.mod;
        const bool ctrlAltShift = (mods & KMOD_CTRL) && (mods & KMOD_ALT) && (mods & KMOD_SHIFT);
        const auto pressed = [&](SDL_Keycode key, SDL_Scancode code) {
            return sym == key || scancode == code;
        };
        if ((mods & KMOD_CTRL) && pressed(SDLK_F9, SDL_SCANCODE_F9) &&
                !(mods & (KMOD_ALT | KMOD_SHIFT))) {
            performSpecialKeyCombo(KeyComboQuit);
        }
        else if ((mods & KMOD_CTRL) && pressed(SDLK_F5, SDL_SCANCODE_F5)) {
            performSpecialKeyCombo(KeyComboToggleStatsOverlay);
        }
#ifdef Q_OS_DARWIN
        else if ((mods & KMOD_CTRL) && (mods & KMOD_ALT) && !(mods & (KMOD_SHIFT | KMOD_GUI)) &&
                 pressed(SDLK_n, SDL_SCANCODE_N)) {
            requestLauncher();
        }
#endif
        else if (ctrlAltShift && pressed(SDLK_p, SDL_SCANCODE_P)) {
            performSpecialKeyCombo(KeyComboToggleMini);
        }
#ifdef Q_OS_DARWIN
        else if (ctrlAltShift && pressed(SDLK_r, SDL_SCANCODE_R)) {
            performSpecialKeyCombo(KeyComboSaveReplay);
        }
#endif
        return;
    }

    // Ctrl-only function-key shortcuts used by the Antcloud client. These are
    // checked before the stock Ctrl+Alt+Shift combinations, matching the
    // vendor client's key handling.
    if ((event->state == SDL_PRESSED) && (event->keysym.mod & KMOD_CTRL) &&
            Session::get() != nullptr) {
        const SDL_Keycode sym = event->keysym.sym;
        const SDL_Scancode scancode = event->keysym.scancode;

        // Ctrl+F9 is the vendor client's quit shortcut. Restore it, but require
        // exact Ctrl (no Alt/Shift) so chords like Ctrl+Alt+F9 and Ctrl+Shift+F9
        // cannot end a session by accident. Ctrl+Alt+Shift+Q still works too.
        if ((sym == SDLK_F9 || scancode == SDL_SCANCODE_F9) &&
                !(event->keysym.mod & (KMOD_ALT | KMOD_SHIFT))) {
            performSpecialKeyCombo(KeyComboQuit);
            return;
        }
#ifdef Q_OS_DARWIN
        else if ((sym == SDLK_n || scancode == SDL_SCANCODE_N) &&
                 (event->keysym.mod & KMOD_ALT) &&
                 !(event->keysym.mod & (KMOD_SHIFT | KMOD_GUI))) {
            // The launcher's own shortcut. macOS keeps it from the launcher while
            // the stream has the whole keyboard, so it is passed on from here.
            requestLauncher();
            return;
        }
#endif
        else if ((sym == SDLK_F2 || scancode == SDL_SCANCODE_F2) &&
                 !(event->keysym.mod & (KMOD_ALT | KMOD_SHIFT))) {
            performSpecialKeyCombo(KeyComboToggleMic);
            return;
        }
        else if (sym == SDLK_F8 || scancode == SDL_SCANCODE_F8) {
            performSpecialKeyCombo(KeyComboUngrabInput);
            return;
        }
        else if (sym == SDLK_F10 || scancode == SDL_SCANCODE_F10) {
            performSpecialKeyCombo(KeyComboToggleFullScreen);
            return;
        }
        else if (sym == SDLK_F5 || scancode == SDL_SCANCODE_F5) {
            performSpecialKeyCombo(KeyComboToggleStatsOverlay);
            return;
        }
        else if (sym == SDLK_F7 || scancode == SDL_SCANCODE_F7) {
            performSpecialKeyCombo(KeyComboToggleMinimize);
            return;
        }
        else if (sym == SDLK_F6 || scancode == SDL_SCANCODE_F6) {
            performSpecialKeyCombo(KeyComboPasteText);
            return;
        }
        else if (sym == SDLK_F3 || scancode == SDL_SCANCODE_F3) {
            performSpecialKeyCombo(KeyComboToggleCaptureSysKeys);
            return;
        }
        else if (sym == SDLK_F4 || scancode == SDL_SCANCODE_F4) {
            performSpecialKeyCombo(KeyComboDismissWarning);
            return;
        }
    }

    // Check for our special key combos
    if ((event->state == SDL_PRESSED) &&
            (event->keysym.mod & KMOD_CTRL) &&
            (event->keysym.mod & KMOD_ALT) &&
            (event->keysym.mod & KMOD_SHIFT)) {
        // First we test the SDLK combos for matches,
        // that way we ensure that latin keyboard users
        // can match to the key they see on their keyboards.
        // If nothing matches that, we'll then go on to
        // checking scancodes so non-latin keyboard users
        // can have working hotkeys (though possibly in
        // odd positions). We must do all SDLK tests before
        // any scancode tests to avoid issues in cases
        // where the SDLK for one shortcut collides with
        // the scancode of another.

        for (int i = 0; i < KeyComboMax; i++) {
            if (m_SpecialKeyCombos[i].enabled && event->keysym.sym == m_SpecialKeyCombos[i].keyCode) {
                performSpecialKeyCombo(m_SpecialKeyCombos[i].keyCombo);
                return;
            }
        }

        for (int i = 0; i < KeyComboMax; i++) {
            if (m_SpecialKeyCombos[i].enabled && event->keysym.scancode == m_SpecialKeyCombos[i].scanCode) {
                performSpecialKeyCombo(m_SpecialKeyCombos[i].keyCombo);
                return;
            }
        }
    }

#ifdef Q_OS_DARWIN
    if (m_CommandShortcuts && event->keysym.scancode == SDL_SCANCODE_LGUI) {
        if (event->state == SDL_PRESSED) {
            m_CommandKey.pressed();
        }
        else {
            m_CommandKey.released(isSystemKeyCaptureActive(), event->keysym.mod);
        }
        return;
    }

    const bool commandHeld = m_CommandShortcuts && (event->keysym.mod & KMOD_LGUI);
    if (commandHeld && event->state == SDL_PRESSED) {
        if (!isSystemKeyCaptureActive() &&
                (event->keysym.scancode == SDL_SCANCODE_Q || event->keysym.scancode == SDL_SCANCODE_H)) {
            // This app's own menu quits or hides on these. The program on the
            // cloud PC must not do so as well.
            return;
        }
        m_CommandKey.joined(event->keysym.scancode, isSystemKeyCaptureActive(), event->keysym.mod);
    }
#endif

    // Set modifier flags
    modifiers = 0;
    if (event->keysym.mod & KMOD_CTRL) {
        modifiers |= MODIFIER_CTRL;
    }
    if (event->keysym.mod & KMOD_ALT) {
        modifiers |= MODIFIER_ALT;
    }
    if (event->keysym.mod & KMOD_SHIFT) {
        modifiers |= MODIFIER_SHIFT;
    }
#ifdef Q_OS_DARWIN
    if (commandHeld && !(event->keysym.mod & KMOD_RGUI)) {
        switch (m_CommandKey.role()) {
        case CommandKey::Control:
            modifiers |= MODIFIER_CTRL;
            break;
        case CommandKey::Alternate:
            modifiers |= MODIFIER_ALT;
            break;
        case CommandKey::Windows:
            modifiers |= MODIFIER_META;
            break;
        case CommandKey::None:
            break;
        }
    }
    else
#endif
    if (event->keysym.mod & KMOD_GUI) {
        if (isSystemKeyCaptureActive()) {
            modifiers |= MODIFIER_META;
        }
    }

    // Set keycode. We explicitly use scancode here because GFE will try to correct
    // for AZERTY layouts on the host but it depends on receiving VK_ values matching
    // a QWERTY layout to work.
    if (event->keysym.scancode >= SDL_SCANCODE_1 && event->keysym.scancode <= SDL_SCANCODE_9) {
        // SDL defines SDL_SCANCODE_0 > SDL_SCANCODE_9, so we need to handle that manually
        keyCode = (event->keysym.scancode - SDL_SCANCODE_1) + VK_0 + 1;
    }
    else if (event->keysym.scancode >= SDL_SCANCODE_A && event->keysym.scancode <= SDL_SCANCODE_Z) {
        keyCode = (event->keysym.scancode - SDL_SCANCODE_A) + VK_A;
    }
    else if (event->keysym.scancode >= SDL_SCANCODE_F1 && event->keysym.scancode <= SDL_SCANCODE_F12) {
        keyCode = (event->keysym.scancode - SDL_SCANCODE_F1) + VK_F1;
    }
    else if (event->keysym.scancode >= SDL_SCANCODE_F13 && event->keysym.scancode <= SDL_SCANCODE_F24) {
        keyCode = (event->keysym.scancode - SDL_SCANCODE_F13) + VK_F13;
    }
    else if (event->keysym.scancode >= SDL_SCANCODE_KP_1 && event->keysym.scancode <= SDL_SCANCODE_KP_9) {
        // SDL defines SDL_SCANCODE_KP_0 > SDL_SCANCODE_KP_9, so we need to handle that manually
        keyCode = (event->keysym.scancode - SDL_SCANCODE_KP_1) + VK_NUMPAD0 + 1;
    }
    else {
        switch (event->keysym.scancode) {
            case SDL_SCANCODE_BACKSPACE:
                keyCode = 0x08;
                break;
            case SDL_SCANCODE_TAB:
                keyCode = 0x09;
                break;
            case SDL_SCANCODE_CLEAR:
                keyCode = 0x0C;
                break;
            case SDL_SCANCODE_KP_ENTER: // FIXME: Is this correct?
            case SDL_SCANCODE_RETURN:
                keyCode = 0x0D;
                break;
            case SDL_SCANCODE_PAUSE:
                keyCode = 0x13;
                break;
            case SDL_SCANCODE_CAPSLOCK:
                keyCode = 0x14;
                break;
            case SDL_SCANCODE_ESCAPE:
                keyCode = 0x1B;
                break;
            case SDL_SCANCODE_SPACE:
                keyCode = 0x20;
                break;
            case SDL_SCANCODE_PAGEUP:
                keyCode = 0x21;
                break;
            case SDL_SCANCODE_PAGEDOWN:
                keyCode = 0x22;
                break;
            case SDL_SCANCODE_END:
                keyCode = 0x23;
                break;
            case SDL_SCANCODE_HOME:
                keyCode = 0x24;
                break;
            case SDL_SCANCODE_LEFT:
                keyCode = 0x25;
                break;
            case SDL_SCANCODE_UP:
                keyCode = 0x26;
                break;
            case SDL_SCANCODE_RIGHT:
                keyCode = 0x27;
                break;
            case SDL_SCANCODE_DOWN:
                keyCode = 0x28;
                break;
            case SDL_SCANCODE_SELECT:
                keyCode = 0x29;
                break;
            case SDL_SCANCODE_EXECUTE:
                keyCode = 0x2B;
                break;
            case SDL_SCANCODE_PRINTSCREEN:
                keyCode = 0x2C;
                break;
            case SDL_SCANCODE_INSERT:
                keyCode = 0x2D;
                break;
            case SDL_SCANCODE_DELETE:
                keyCode = 0x2E;
                break;
            case SDL_SCANCODE_HELP:
                keyCode = 0x2F;
                break;
            case SDL_SCANCODE_KP_0:
                // See comment above about why we only handle SDL_SCANCODE_KP_0 here
                keyCode = VK_NUMPAD0;
                break;
            case SDL_SCANCODE_0:
                // See comment above about why we only handle SDL_SCANCODE_0 here
                keyCode = VK_0;
                break;
            case SDL_SCANCODE_KP_MULTIPLY:
                keyCode = 0x6A;
                break;
            case SDL_SCANCODE_KP_PLUS:
                keyCode = 0x6B;
                break;
            case SDL_SCANCODE_KP_COMMA:
                keyCode = 0x6C;
                break;
            case SDL_SCANCODE_KP_MINUS:
                keyCode = 0x6D;
                break;
            case SDL_SCANCODE_KP_PERIOD:
                keyCode = 0x6E;
                break;
            case SDL_SCANCODE_KP_DIVIDE:
                keyCode = 0x6F;
                break;
            case SDL_SCANCODE_NUMLOCKCLEAR:
                keyCode = 0x90;
                break;
            case SDL_SCANCODE_SCROLLLOCK:
                keyCode = 0x91;
                break;
            case SDL_SCANCODE_LSHIFT:
                keyCode = 0xA0;
                break;
            case SDL_SCANCODE_RSHIFT:
                keyCode = 0xA1;
                break;
            case SDL_SCANCODE_LCTRL:
                keyCode = 0xA2;
                break;
            case SDL_SCANCODE_RCTRL:
                keyCode = 0xA3;
                break;
            case SDL_SCANCODE_LALT:
                keyCode = 0xA4;
                break;
            case SDL_SCANCODE_RALT:
                keyCode = 0xA5;
                break;
            case SDL_SCANCODE_LGUI:
            case SDL_SCANCODE_RGUI:
                keyCode = event->keysym.scancode == SDL_SCANCODE_LGUI ? 0x5B : 0x5C;
                // The PC must hear the release of a key it was told is down.
                if (!isSystemKeyCaptureActive() &&
                        (event->state == SDL_PRESSED || !m_KeysDown.contains(keyCode))) {
                    return;
                }
                break;
            case SDL_SCANCODE_APPLICATION:
                keyCode = 0x5D;
                break;
            case SDL_SCANCODE_AC_BACK:
                keyCode = 0xA6;
                break;
            case SDL_SCANCODE_AC_FORWARD:
                keyCode = 0xA7;
                break;
            case SDL_SCANCODE_AC_REFRESH:
                keyCode = 0xA8;
                break;
            case SDL_SCANCODE_AC_STOP:
                keyCode = 0xA9;
                break;
            case SDL_SCANCODE_AC_SEARCH:
                keyCode = 0xAA;
                break;
            case SDL_SCANCODE_AC_BOOKMARKS:
                keyCode = 0xAB;
                break;
            case SDL_SCANCODE_AC_HOME:
                keyCode = 0xAC;
                break;
            case SDL_SCANCODE_SEMICOLON:
                keyCode = 0xBA;
                break;
            case SDL_SCANCODE_EQUALS:
                keyCode = 0xBB;
                break;
            case SDL_SCANCODE_COMMA:
                keyCode = 0xBC;
                break;
            case SDL_SCANCODE_MINUS:
                keyCode = 0xBD;
                break;
            case SDL_SCANCODE_PERIOD:
                keyCode = 0xBE;
                break;
            case SDL_SCANCODE_SLASH:
                keyCode = 0xBF;
                break;
            case SDL_SCANCODE_GRAVE:
                keyCode = 0xC0;
                break;
            case SDL_SCANCODE_LEFTBRACKET:
                keyCode = 0xDB;
                break;
            case SDL_SCANCODE_BACKSLASH:
                keyCode = 0xDC;
                break;
            case SDL_SCANCODE_RIGHTBRACKET:
                keyCode = 0xDD;
                break;
            case SDL_SCANCODE_APOSTROPHE:
                keyCode = 0xDE;
                break;
            case SDL_SCANCODE_NONUSBACKSLASH:
                keyCode = 0xE2;
                break;
            // Keys only a Japanese keyboard has. The first two share their code
            // with a key that sits elsewhere on other keyboards, so the PC must
            // not treat them as that one.
            case SDL_SCANCODE_INTERNATIONAL1:
                keyCode = 0xE2;
                flags = SS_KBE_FLAG_NON_NORMALIZED;
                break;
            case SDL_SCANCODE_INTERNATIONAL3:
                keyCode = 0xDC;
                flags = SS_KBE_FLAG_NON_NORMALIZED;
                break;
            case SDL_SCANCODE_LANG1:
                keyCode = 0x1C;
                break;
            case SDL_SCANCODE_LANG2:
                keyCode = 0x1D;
                break;
            default:
                SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                            "Unhandled button event: %d",
                             event->keysym.scancode);
                return;
        }
    }

    // Track the key state so we always know which keys are down
    if (event->state == SDL_PRESSED) {
        // A new press must not jump ahead of a release of this key the PC refused.
        flushPendingRelease(true, keyCode, 0);
        if (LiSendKeyboardEvent2(0x8000 | keyCode, KEY_ACTION_DOWN, modifiers, flags) != 0) {
            // The PC never heard the press.
            return;
        }
        m_KeysDown.insert(keyCode);
#ifdef Q_OS_DARWIN
        if (commandHeld && !(event->keysym.scancode >= SDL_SCANCODE_LCTRL && event->keysym.scancode <= SDL_SCANCODE_RGUI)) {
            m_CommandKey.remember(keyCode);
        }
#endif
    }
    else {
        const bool wasDown = m_KeysDown.remove(keyCode);
#ifdef Q_OS_DARWIN
        m_CommandKey.forget(keyCode);
#endif
        if (!wasDown) {
            return;
        }
        PendingRelease release = {};
        release.isKey = true;
        release.highBit = true;
        release.keyCode = keyCode;
        release.modifiers = modifiers;
        release.flags = flags;
        sendOrQueueRelease(release);
    }
}
