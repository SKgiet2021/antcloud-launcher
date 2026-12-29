import CoreGraphics
import Foundation

/// Pure decisions about the owner's hands and what is in front of the PC on the Mac's screen.
public enum Hands {
    /// Seconds to wait for the owner to let go of Control, Option, Shift or Command.
    public static let releaseWait: Double = 15

    /// Whether waiting for those keys to be let go has gone on too long.
    public static func tooLong(after seconds: Double) -> Bool { seconds >= releaseWait }
}

/// One window as the Mac's window list reports it, for telling what covers a point on the screen.
public struct LayeredWindow: Sendable, Equatable {
    public let owner: Int
    public let layer: Int
    public let alpha: Double
    public let bounds: CGRect

    public init(owner: Int, layer: Int, alpha: Double = 1, bounds: CGRect) {
        self.owner = owner
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
    }

    public init?(_ info: [String: Any]) {
        guard let owner = info[kCGWindowOwnerPID as String] as? Int,
              let layer = info[kCGWindowLayer as String] as? Int,
              let box = info[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: box as CFDictionary) else { return nil }
        let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
        self.init(owner: owner, layer: layer, alpha: alpha, bounds: bounds)
    }
}

/// What a click or hover at a point would meet first.
public enum Coverage: Equatable, Sendable {
    /// The stream window (or another window of the stream) is what is there.
    case clear
    /// A visible window of another process is above the stream at that point.
    case blocked
    /// The point is not inside the stream's main window.
    case notStream
    /// The stream has no main window in the list.
    case missingStream
}

/// Tells what is at a point on the Mac's screen from the window list, front to back.
public enum Front {
    static let pointer = Int(CGWindowLevelForKey(.cursorWindow))
    /// looks at the windows in the order the Mac lists them (front to back).
    /// Vega's own windows never block it. A window with alpha 0 draws nothing and lets clicks through: macOS also keeps
    /// some always-present, screen-sized helpers (window-server overlays) in the list this way, and they are told apart
    /// by that zero alpha, never by their layer or size. Every other visible window blocks regardless of its layer.
    public static func check(_ point: CGPoint, windows: [LayeredWindow], stream: Int, mine: Int) -> Coverage {
        let main = windows.compactMap { window -> (window: LayeredWindow, area: CGFloat)? in
            guard window.owner == stream, window.layer == 0, window.bounds.width > 300, window.bounds.height > 200 else { return nil }
            return (window, window.bounds.width * window.bounds.height)
        }.max(by: { $0.area < $1.area })?.window
        guard let main else { return .missingStream }
        guard main.bounds.contains(point) else { return .notStream }
        for window in windows {
            if window.owner == mine || window.alpha <= 0 { continue }
            // macOS sometimes draws the pointer itself as a small window, right where the click goes.
            if window.layer >= pointer { continue }
            guard window.bounds.contains(point) else { continue }
            return window.owner == stream ? .clear : .blocked
        }
        return .notStream
    }
}
