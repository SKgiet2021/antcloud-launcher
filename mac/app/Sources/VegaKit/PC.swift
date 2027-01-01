import CoreGraphics
import Foundation

/// A Windows PC that can be looked at and used. Points run from 0 to 1 across the picture,
/// so nothing here cares how big the stream is.
public protocol PC: Sendable {
    func look() async throws -> CGImage
    /// hold: seconds the button stays down before it is let go.
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws
    /// with: "ctrl", "shift" or "alt", held down during the click.
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double, with keys: [String]) async throws
    func hover(_ point: CGPoint) async throws
    /// Where the pointer is, when this PC knows it.
    func pointerSpot() async -> PointerSpot?
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws
    /// One drag through these points, with this button, and "ctrl", "shift" or "alt" held throughout.
    func sweep(_ sweep: Sweep, with keys: [String]) async throws
    /// Draws a whole picture: every stroke with the left button held down, every dot as a click, in order.
    func draw(_ drawing: Drawing) async throws
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws
    /// Scrolls in any direction, with "ctrl", "shift" or "alt" held meanwhile.
    func scroll(at point: CGPoint, direction: ScrollDirection, notches: Int, with keys: [String]) async throws
    /// Moves the pointer by an amount, with an optional button and keys held meanwhile.
    func turn(_ turn: MouseTurn, with keys: [String]) async throws
    func type(_ text: String) async throws
    func press(_ keys: KeyPress) async throws
    /// Holds the key and its modifiers down for a while, then lets go.
    func hold(_ keys: KeyPress, seconds: Double) async throws
}

/// Where the pointer is, 0 to 1 across the picture. After a relative move it is only a guess: Windows speeds such moves up.
public struct PointerSpot: Sendable, Equatable {
    public let at: CGPoint
    public let sure: Bool
    public init(at: CGPoint, sure: Bool) { self.at = at; self.sure = sure }
}

public extension PC {
    func pointerSpot() async -> PointerSpot? { nil }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double, with keys: [String]) async throws {
        guard keys.isEmpty else { throw PilotError.cant("Keys cannot be held during a click here.") }
        try await click(point, button: button, count: count, hold: hold)
    }
    func click(_ point: CGPoint, button: MouseButton, count: Int) async throws { try await click(point, button: button, count: count, hold: 0) }
    func drag(from a: CGPoint, to b: CGPoint) async throws { try await drag(from: a, to: b, hold: 0) }
    func sweep(_ sweep: Sweep, with keys: [String]) async throws {
        throw PilotError.cant("Dragging like that is not possible here.")
    }
    func scroll(at point: CGPoint, direction: ScrollDirection, notches: Int, with keys: [String]) async throws {
        guard keys.isEmpty, direction == .up || direction == .down else {
            throw PilotError.cant("Scrolling like that is not possible here.")
        }
        try await scroll(at: point, down: direction == .down, notches: notches)
    }
    func turn(_ turn: MouseTurn, with keys: [String]) async throws {
        throw PilotError.cant("Turning the view is not possible here.")
    }
    /// A PC that cannot draw by itself drags along each stroke and clicks each dot.
    func draw(_ drawing: Drawing) async throws {
        for op in drawing.ops {
            try Task.checkCancellation()
            switch op {
            case .stroke(let points):
                guard let first = points.first else { continue }
                if points.count == 1 {
                    try await click(first, button: .left, count: 1, hold: 0)
                    continue
                }
                for i in 1..<points.count {
                    try Task.checkCancellation()
                    try await drag(from: points[i - 1], to: points[i], hold: 0)
                }
            case .dot(let point):
                try await click(point, button: .left, count: 1, hold: 0)
            }
        }
    }
}

public enum MouseButton: String, Sendable, Codable { case left, right, middle, back, forward }

/// "ctrl+s", "alt+f4", "enter".
public struct KeyPress: Sendable, Equatable {
    public static let modifiers = ["ctrl", "alt", "shift", "win"]
    static let named: Set<String> = [
        "enter", "escape", "tab", "space", "backspace", "delete", "insert", "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "win",
        "plus", "minus",
    ]
    public let modifiers: [String]
    public let key: String

    public init?(_ text: String) {
        let other = ["control": "ctrl", "esc": "escape", "return": "enter", "windows": "win", "meta": "win", "super": "win", "cmd": "win",
                     "del": "delete", "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right", "page_up": "pageup", "page_down": "pagedown"]
        let lower = text.lowercased()
        var tokens = lower.split(whereSeparator: { $0 == "+" || $0 == " " }).map { String($0) }
        // A '+' at the end is the key itself, not a separator: "ctrl++" is Ctrl and plus.
        if lower.trimmingCharacters(in: .whitespaces).hasSuffix("+") { tokens.append("plus") }
        var parts = tokens.map { other[$0] ?? $0 }
        guard let last = parts.popLast(), parts.allSatisfy(Self.modifiers.contains) else { return nil }
        // A modifier's name is never the final key, except the single "win" that already means the Windows key.
        if Self.modifiers.contains(last), !(parts.isEmpty && last == "win") { return nil }
        let isF = last.hasPrefix("f") && (1...12).contains(Int(last.dropFirst()) ?? 0)
        guard Self.named.contains(last) || isF || (last.count == 1 && last.first!.isASCII) else { return nil }
        modifiers = Self.modifiers.filter(parts.contains)
        key = last
    }

    public var text: String { (modifiers + [key]).joined(separator: "+") }
}

public enum PilotError: LocalizedError {
    case noStream, noKey, brain(String), pc(String)
    /// This one thing can't be done, but another way may work.
    case cant(String)
    public var errorDescription: String? {
        switch self {
        case .noStream: "Start your PC in Antcloud first, then ask me again."
        case .noKey: "Add a service and its key in Antcloud, Settings, Vega."
        case .brain(let why): why
        case .pc(let why), .cant(let why): why
        }
    }
}
