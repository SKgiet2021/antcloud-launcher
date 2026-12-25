#pragma once

#include <SDL.h>
#include <functional>
#include <set>

// Lets the left Command key do on the cloud PC what it does on a Mac: with a
// letter it is Ctrl, with Tab it is Alt, and on its own it is the Windows key.
// Which one is known only once the next key comes, so nothing is sent before.
// The right Command key is not touched and stays the Windows key.
class CommandKey
{
public:
    enum Role { None, Control, Alternate, Windows };

    // Windows virtual key codes
    static constexpr short VkLeftControl = 0xA2;
    static constexpr short VkLeftAlt = 0xA4;
    static constexpr short VkLeftWindows = 0x5B;

    // Presses or releases one key on the cloud PC.
    using Send = std::function<void(short keyCode, bool down)>;

    explicit CommandKey(Send send) : m_Send(std::move(send)) {}

    Role role() const { return m_Role; }

    void pressed()
    {
        m_Alone = true;
    }

    // Keys that went down with Command go up with it: macOS can leave out
    // the news that such a key was released.
    void released(bool sendsWindowsKey, Uint16 modifiersStillHeld)
    {
        for (short key : m_Keys) {
            m_Send(key, false);
        }
        m_Keys.clear();

        if (m_Alone && sendsWindowsKey) {
            m_Send(VkLeftWindows, true);
            m_Send(VkLeftWindows, false);
        }
        m_Alone = false;
        become(None, modifiersStillHeld);
    }

    // Another key goes down while Command is held.
    void joined(SDL_Scancode scancode, bool sendsWindowsKey, Uint16 modifiersHeld)
    {
        m_Alone = false;
        if (isModifier(scancode) || m_Role == Alternate) {
            // Shift changes nothing yet, and the window switcher stays open
            // until Command is let go.
            return;
        }

        if (scancode == SDL_SCANCODE_TAB) {
            become(Alternate, modifiersHeld);
        }
        else if (isShortcutKey(scancode)) {
            become(Control, modifiersHeld);
        }
        else {
            become(sendsWindowsKey ? Windows : None, modifiersHeld);
        }
    }

    // Command-click selects several things on a Mac. That is Ctrl-click.
    void clicked(Uint16 modifiersHeld)
    {
        m_Alone = false;
        if (m_Role != Alternate) {
            become(Control, modifiersHeld);
        }
    }

    void remember(short keyCode) { m_Keys.insert(keyCode); }
    void forget(short keyCode) { m_Keys.erase(keyCode); }

    // Every key was released by other means.
    void reset()
    {
        m_Role = None;
        m_Alone = false;
        m_Keys.clear();
    }

private:
    static bool isModifier(SDL_Scancode scancode)
    {
        return (scancode >= SDL_SCANCODE_LCTRL && scancode <= SDL_SCANCODE_RGUI) || scancode == SDL_SCANCODE_CAPSLOCK;
    }

    static bool isShortcutKey(SDL_Scancode scancode)
    {
        // Letters, digits, Return, and the signs beside them. Space and Escape
        // are not shortcuts of a document.
        return (scancode >= SDL_SCANCODE_A && scancode <= SDL_SCANCODE_SLASH &&
                scancode != SDL_SCANCODE_ESCAPE && scancode != SDL_SCANCODE_SPACE && scancode != SDL_SCANCODE_TAB) ||
               (scancode >= SDL_SCANCODE_KP_DIVIDE && scancode <= SDL_SCANCODE_KP_PERIOD) ||
               scancode == SDL_SCANCODE_DELETE;
    }

    void become(Role role, Uint16 modifiersHeld)
    {
        if (role == m_Role) {
            return;
        }

        // A Ctrl or Option key that is really held down stays down.
        if (m_Role == Windows || (m_Role == Control && !(modifiersHeld & KMOD_LCTRL)) ||
                (m_Role == Alternate && !(modifiersHeld & KMOD_LALT))) {
            m_Send(keyFor(m_Role), false);
        }
        m_Role = role;
        if (role != None) {
            m_Send(keyFor(role), true);
        }
    }

    static short keyFor(Role role)
    {
        return role == Control ? VkLeftControl : role == Alternate ? VkLeftAlt : VkLeftWindows;
    }

    Send m_Send;
    Role m_Role = None;
    bool m_Alone = false;
    std::set<short> m_Keys;
};
