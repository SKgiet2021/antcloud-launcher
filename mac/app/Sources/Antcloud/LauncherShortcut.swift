import AppKit
import Carbon.HIToolbox
import Vega

/// Control-Option-N brings Antcloud in front of the stream, from any app.
/// These older system shortcuts need no permission, unlike watching the keyboard.
@MainActor
final class LauncherShortcut {
    /// The shortcut is the hot key object: it works as long as this one is kept, and only on key down.
    private let hotKey: HotKey?

    /// Keep the object for as long as the shortcut should work.
    init(action: @escaping @MainActor () -> Void) {
        // If macOS refuses the shortcut nothing else changes.
        hotKey = HotKey(
            signature: 0x4E4F_5641,
            key: kVK_ANSI_N,
            modifiers: controlKey | optionKey,
            pressed: action
        )
    }
}
