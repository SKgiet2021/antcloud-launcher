// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
#pragma once

#include "settings/streamingpreferences.h"
#ifdef Q_OS_DARWIN
#include "streaming/input/commandkey.h"
#include <utility>
#endif
#include "backend/computermanager.h"

#include <SDL.h>
#include <QList>

// SDL user event code: a gamepad's mouse timer asks the SDL thread for a tick.
#define SDL_CODE_GAMEPAD_MOUSE_TICK 116

struct GamepadState {
    SDL_GameController* controller;
    SDL_JoystickID jsId;
    short index;

#if !SDL_VERSION_ATLEAST(2, 0, 9)
    SDL_Haptic* haptic;
    int hapticMethod;
    int hapticEffectId;
#endif

    SDL_TimerID mouseEmulationTimer;
    SDL_atomic_t mouseTickPending;
    uint32_t lastStartDownTime;

    bool clickpadButtonEmulationEnabled;
    bool emulatedClickpadButtonDown;

#if SDL_VERSION_ATLEAST(2, 0, 14)
    uint8_t gyroReportPeriodMs;
    float lastGyroEventData[SDL_arraysize(SDL_ControllerSensorEvent::data)];
    uint32_t lastGyroEventTime;

    uint8_t accelReportPeriodMs;
    float lastAccelEventData[SDL_arraysize(SDL_ControllerSensorEvent::data)];
    uint32_t lastAccelEventTime;
#endif

    int buttons;
    int emulatedMouseButtons; // PC mouse buttons this gamepad holds in mouse mode
    short lsX, lsY;
    short rsX, rsY;
    unsigned char lt, rt;
};

// activeGamepadMask is a short, so we're bounded by the number of mask bits
#define MAX_GAMEPADS 16

#define MAX_FINGERS 2

#define GAMEPAD_HAPTIC_METHOD_NONE 0
#define GAMEPAD_HAPTIC_METHOD_LEFTRIGHT 1
#define GAMEPAD_HAPTIC_METHOD_SIMPLERUMBLE 2

#define GAMEPAD_HAPTIC_SIMPLE_HIFREQ_MOTOR_WEIGHT 0.33
#define GAMEPAD_HAPTIC_SIMPLE_LOWFREQ_MOTOR_WEIGHT 0.8

class SdlInputHandler
{
public:
    explicit SdlInputHandler(StreamingPreferences& prefs, int streamWidth, int streamHeight);

    ~SdlInputHandler();

    void setWindow(SDL_Window* window);

    void handleKeyEvent(SDL_KeyboardEvent* event);

    void handleMouseButtonEvent(SDL_MouseButtonEvent* event);

    void handleMouseMotionEvent(SDL_MouseMotionEvent* event);

    void handleMouseWheelEvent(SDL_MouseWheelEvent* event);

    void handleControllerAxisEvent(SDL_ControllerAxisEvent* event);

    void handleControllerButtonEvent(SDL_ControllerButtonEvent* event);

    void handleControllerDeviceEvent(SDL_ControllerDeviceEvent* event);

#if SDL_VERSION_ATLEAST(2, 0, 14)
    void handleControllerSensorEvent(SDL_ControllerSensorEvent* event);

    void handleControllerTouchpadEvent(SDL_ControllerTouchpadEvent* event);
#endif

#if SDL_VERSION_ATLEAST(2, 24, 0)
    void handleJoystickBatteryEvent(SDL_JoyBatteryEvent* event);
#endif

    void handleJoystickArrivalEvent(SDL_JoyDeviceEvent* event);

    void handleMouseEmulationTick(SDL_JoystickID id);

    // Repeats the owner's refused releases in order; false while the PC still refuses.
    bool retryPendingReleases();
    bool hasPendingReleases() const { return !m_PendingReleases.isEmpty(); }
    void clearPendingReleases() { m_PendingReleases.clear(); }

    void sendText(QString& string);

    void rumble(uint16_t controllerNumber, uint16_t lowFreqMotor, uint16_t highFreqMotor);

    void rumbleTriggers(uint16_t controllerNumber, uint16_t leftTrigger, uint16_t rightTrigger);

    void setMotionEventState(uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz);

    void setControllerLED(uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b);

    void handleTouchFingerEvent(SDL_TouchFingerEvent* event);

    int getAttachedGamepadMask();

    void raiseAllKeys();

    // Lets go of every button, stick and trigger on the PC.
    void releaseAllGamepads();

    // Lets go of the mouse buttons the person or a gamepad holds, never Vega's.
    void releaseOwnerMouseButtons();

    // Types text on the PC. Line endings in the buffer are tidied in place.
    void typeText(char* text);

    // Does what the quit shortcut does: hides the stream if the launcher keeps
    // the PC on, and ends it otherwise.
    void leaveStream();

#ifdef Q_OS_DARWIN
    // Brings the launcher to the front. The stream goes on.
    void requestLauncher();
#endif

    void notifyMouseLeave();

    void notifyFocusLost();

    bool isCaptureActive();

    bool isSystemKeyCaptureActive();

    void setCaptureActive(bool active);

    // Locks the mouse to the stream or frees it, without leaving keys held on the PC.
    void setMouseFree(bool free, bool capture = true);
    // While the small stream window is only watching, input stops here.
    void setWatching(bool watching);

#ifdef Q_OS_DARWIN
    // The distance of moves the last motion event took along, once.
    double takeBatchedMotion()
    {
        const double distance = m_BatchedMotion;
        m_BatchedMotion = 0;
        return distance;
    }

    // Vega drives the PC straight through the stream, also while the window
    // is small or hidden. These ignore m_Watching and the person's settings.
    bool vegaMove(double x, double y, int streamWidth, int streamHeight);
    enum class VegaResult { Invalid, Busy, Sent };
    VegaResult vegaButton(const QString& button, bool down);
    bool vegaScroll(int amount);
    bool vegaHScroll(int amount);
    bool vegaTurn(int dx, int dy);
    struct VegaHeld {
        QList<int> buttons;
        QList<int> keys;
        VegaResult key(int vk, bool down);
        bool release(SdlInputHandler* handler = nullptr);
    };
    VegaResult vegaKey(int vk, bool down) { return m_VegaHeld.key(vk, down); }
    bool vegaText(const QString& text);
    bool releaseVegaInputs() { return m_VegaHeld.release(this); }
    VegaHeld takeVegaHeld() { return std::exchange(m_VegaHeld, VegaHeld{}); }
#endif

    bool isMouseInVideoRegion(int mouseX, int mouseY, int windowWidth = -1, int windowHeight = -1);

    void updateKeyboardGrabState();

    void updatePointerRegionLock();

    static
    QString getUnmappedGamepads();

private:
    void raiseAllMouseButtons();

    enum MouseButtonHolder {
        MouseButtonHolderMouse,
        MouseButtonHolderGamepad,
        MouseButtonHolderVega,
        MouseButtonHolderCount
    };

    struct PendingRelease {
        bool isKey;
        bool highBit; // key code was sent with 0x8000
        short keyCode;
        char modifiers;
        char flags;
        int button;
    };

    bool pressMouseButton(int button, MouseButtonHolder holder);

    bool releaseMouseButton(int button, MouseButtonHolder holder);

    void releaseControllerMouseButtons(GamepadState* state);

    bool sendRelease(const PendingRelease& release);

    void sendOrQueueRelease(const PendingRelease& release);

    // Sends or drops a waiting release of this key or button before a new press.
    void flushPendingRelease(bool isKey, short keyCode, int button);

    enum KeyCombo {
        KeyComboQuit,
        KeyComboUngrabInput,
        KeyComboToggleFullScreen,
        KeyComboToggleStatsOverlay,
        KeyComboToggleMouseMode,
        KeyComboToggleCursorHide,
        KeyComboToggleMinimize,
        KeyComboPasteText,
        KeyComboTogglePointerRegionLock,
        KeyComboToggleCaptureSysKeys,
        KeyComboToggleMic,
        KeyComboDismissWarning,
        KeyComboLowerQuality,
        KeyComboToggleMini,
        KeyComboSaveReplay,
        KeyComboMax
    };

    GamepadState*
    findStateForGamepad(SDL_JoystickID id);

    void sendGamepadState(GamepadState* state);

    void sendCombinedGamepadState(short index);

    void sendGamepadBatteryState(GamepadState* state, SDL_JoystickPowerLevel level);

    void handleAbsoluteFingerEvent(SDL_TouchFingerEvent* event);

    void emulateAbsoluteFingerEvent(SDL_TouchFingerEvent* event);

    void disableTouchFeedback();

    void handleRelativeFingerEvent(SDL_TouchFingerEvent* event);

    void performSpecialKeyCombo(KeyCombo combo);

#ifdef Q_OS_DARWIN
    // Presses or releases a key that stands in for the Command key.
    void sendStandInKey(short keyCode, bool down);
#endif

    static
    Uint32 longPressTimerCallback(Uint32 interval, void* param);

    static
    Uint32 mouseEmulationTimerCallback(Uint32 interval, void* param);

    static
    Uint32 releaseLeftButtonTimerCallback(Uint32 interval, void* param);

    static
    Uint32 releaseRightButtonTimerCallback(Uint32 interval, void* param);

    static
    Uint32 dragTimerCallback(Uint32 interval, void* param);

    SDL_Window* m_Window;
    bool m_MultiController;
    bool m_GamepadMouse;
    bool m_SwapMouseButtons;
    bool m_ReverseScrollDirection;
    bool m_SwapFaceButtons;
#ifdef Q_OS_DARWIN
    bool m_CommandShortcuts;
    CommandKey m_CommandKey;
#endif

    bool m_MouseWasInVideoRegion;
    bool m_PendingMouseButtonsAllUpOnVideoRegionLeave;
    bool m_PointerRegionLockActive;
    bool m_PointerRegionLockToggledByUser;

    int m_GamepadMask;
    GamepadState m_GamepadState[MAX_GAMEPADS];
    QSet<short> m_KeysDown;
    int m_MouseButtonHolds[MouseButtonHolderCount][SDL_BUTTON_X2 + 1]; // Who holds each PC button
    int m_MouseButtonsDown[SDL_BUTTON_X2 + 1]; // What each button holds down on the PC, or 0
    // Releases the PC refused, in order. SDL thread only.
    QList<PendingRelease> m_PendingReleases;
    Uint32 m_ButtonsHeldFromCapture;
    bool m_FakeCaptureActive;
    bool m_Watching;
    // How far the mouse went in moves that were taken along with an earlier one.
    double m_BatchedMotion = 0;
#ifdef Q_OS_DARWIN
    // What Vega keeps down, so it can let go of all of it at the end of a run.
    VegaHeld m_VegaHeld;
#endif
    QString m_OldIgnoreDevices;
    QString m_OldIgnoreDevicesExcept;
    QStringList m_IgnoreDeviceGuids;
    StreamingPreferences::CaptureSysKeysMode m_CaptureSystemKeysMode;
    bool m_ShortcutKeysHeld;
    int m_MouseCursorCapturedVisibilityState;

    struct {
        KeyCombo keyCombo;
        SDL_Keycode keyCode;
        SDL_Scancode scanCode;
        bool enabled;
    } m_SpecialKeyCombos[KeyComboMax];

    SDL_TouchFingerEvent m_LastTouchDownEvent;
    SDL_TouchFingerEvent m_LastTouchUpEvent;
    SDL_TimerID m_LongPressTimer;
    int m_StreamWidth;
    int m_StreamHeight;
    bool m_AbsoluteMouseMode;
    bool m_AbsoluteTouchMode;
    bool m_DisabledTouchFeedback;

    SDL_TouchFingerEvent m_TouchDownEvent[MAX_FINGERS];
    SDL_TimerID m_LeftButtonReleaseTimer;
    SDL_TimerID m_RightButtonReleaseTimer;
    SDL_TimerID m_DragTimer;
    char m_DragButton;
    int m_NumFingersDown;

    static const int k_ButtonMap[];
};
