import AppKit
import Carbon.HIToolbox

/// Control-Option-N brings Antcloud in front of the stream, from any app.
/// These older system shortcuts need no permission, unlike watching the keyboard.
@MainActor
final class LauncherShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    /// Keep the object for as long as the shortcut should work.
    init(action: @escaping @MainActor () -> Void) {
        self.action = action

        var pressed = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return noErr }
                let shortcut = Unmanaged<LauncherShortcut>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { shortcut.action() }
                return noErr
            },
            1,
            &pressed,
            Unmanaged.passUnretained(self).toOpaque(),
            &handler
        )
        RegisterEventHotKey(
            UInt32(kVK_ANSI_N),
            UInt32(controlKey | optionKey),
            EventHotKeyID(signature: 0x4E4F_5641, id: 1),
            GetApplicationEventTarget(),
            0,
            &hotKey
        )
    }
}
