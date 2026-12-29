import Carbon.HIToolbox
import Foundation

/// One system-wide shortcut; its object is the shortcut.
///
/// Every Carbon handler on the application's event target sees every hot key of the app,
/// so each one reads the event's id and acts only on its own.
@MainActor
public final class HotKey {
    private let signature: OSType
    private let id: UInt32
    private let pressed: @MainActor () -> Void
    private let released: (@MainActor () -> Void)?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Numbers are handed out so that two live shortcuts never share both signature and number.
    private static var nextID: UInt32 = 1

    /// nil when macOS refuses the shortcut, for example because another app has it.
    public init?(
        signature: OSType,
        key: Int,
        modifiers: Int,
        pressed: @escaping @MainActor () -> Void,
        released: (@MainActor () -> Void)? = nil
    ) {
        self.signature = signature
        let number = Self.nextID
        Self.nextID &+= 1
        id = number
        self.pressed = pressed
        self.released = released

        var kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        // passUnretained, not passRetained: the system keeps the handler installed until it is removed,
        // so a retained pointer would keep this object alive for ever. The handler only borrows the object
        // while the main thread dispatches an event, and deinit also runs on the main actor and removes the
        // handler and unregisters the shortcut before the memory is freed, so no event can reach a gone object.
        var installed: EventHandlerRef?
        let install = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var received = EventHotKeyID()
                let got = withUnsafeMutablePointer(to: &received) { pointer in
                    GetEventParameter(
                        event,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        UnsafeMutableRawPointer(pointer)
                    )
                }
                guard got == noErr else { return OSStatus(eventNotHandledErr) }
                return MainActor.assumeIsolated {
                    let mine = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
                    return mine.receive(received, kind: GetEventKind(event))
                }
            },
            2,
            &kinds,
            Unmanaged.passUnretained(self).toOpaque(),
            &installed
        )
        guard install == noErr, let installed else { return nil }
        handler = installed

        var ref: EventHotKeyRef?
        let registered = RegisterEventHotKey(
            UInt32(key),
            UInt32(modifiers),
            EventHotKeyID(signature: signature, id: number),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard registered == noErr, let ref else {
            // macOS refused it: leave nothing behind.
            RemoveEventHandler(installed)
            handler = nil
            return nil
        }
        hotKey = ref
    }

    /// Whether an event from the system is for this shortcut. Pure, so the rule can be tested without the system.
    nonisolated static func isMine(_ event: EventHotKeyID, signature: OSType, id: UInt32) -> Bool {
        event.signature == signature && event.id == id
    }

    /// noErr for its own event; eventNotHandledErr lets the app's other shortcuts look at the event.
    private func receive(_ event: EventHotKeyID, kind: UInt32) -> OSStatus {
        guard Self.isMine(event, signature: signature, id: id) else { return OSStatus(eventNotHandledErr) }
        if kind == UInt32(kEventHotKeyPressed) {
            pressed()
        } else if kind == UInt32(kEventHotKeyReleased) {
            released?()
        }
        return noErr
    }

    isolated deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
