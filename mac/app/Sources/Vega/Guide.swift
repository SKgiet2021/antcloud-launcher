import AppKit
import VegaKit

@MainActor final class Nudge { var count = 0 }

/// "Show me": points at each step on the stream and waits until the person has done it. Touches nothing,
/// so it needs no permission to use the mouse.
struct GuidePC: PC {
    static let rules = """
    This time you are teaching. The owner does each action by hand while you point at it. So:
    - Prefer clicks over keys and scrolling, the way a person would do it with the mouse. Use double_click for icons on the desktop.
    - Never press "win": click the Start button on the taskbar instead.
    - "say" tells the owner in a few words what this step is for.
    """
    private static let patience = 180.0
    private static let hidden = "Open the stream window first, so I can show you where."

    /// The open line to the stream, used only to look at the PC's picture.
    let stream: StreamLinePC
    let pointer: Pointer
    let nudge: Nudge
    /// What the bar says for steps that have no place on the screen.
    let hint: @MainActor @Sendable (String) -> Void

    init(stream: StreamLinePC, pointer: Pointer, nudge: Nudge, hint: @escaping @MainActor @Sendable (String) -> Void) {
        self.stream = stream
        self.pointer = pointer
        self.nudge = nudge
        self.hint = hint
    }

    func look() async throws -> CGImage { try await stream.look() }

    func click(_ point: CGPoint, button: VegaKit.MouseButton, count: Int, hold: Double) async throws {
        let label = hold > 0 ? "Press and hold" : count == 2 ? "Double-click" : button == .right ? "Right-click" : button == .middle ? "Middle-click" : "Click"
        let until: NSEvent.EventTypeMask = button == .right ? .rightMouseUp : button == .middle ? .otherMouseUp : .leftMouseUp
        try await show(point, label, until: until, count: count)
    }
    func click(_ point: CGPoint, button: VegaKit.MouseButton, count: Int, hold: Double, with keys: [String]) async throws {
        guard !keys.isEmpty else { return try await click(point, button: button, count: count, hold: hold) }
        let names = ["alt": "Option", "ctrl": "Control", "shift": "Shift"]
        try await show(point, "Hold \(keys.map { names[$0] ?? $0 }.joined(separator: " + ")) and click", until: .leftMouseUp, count: count)
    }
    func hover(_ point: CGPoint) async throws { try await show(point, "Point here", until: .mouseMoved, rest: 0.8) }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {
        try await show(from, "Press and hold", until: .leftMouseDown)
        try await show(to, "Let go here", until: .leftMouseUp)
    }
    func draw(_ drawing: Drawing) async throws { try await tell("Draw this picture") }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws { try await show(point, down ? "Scroll down here" : "Scroll up here", until: .scrollWheel, rest: 0.8) }
    func sweep(_ sweep: Sweep, with keys: [String]) async throws {
        guard let first = sweep.points.first, let last = sweep.points.last else { return }
        let names = ["alt": "Option", "ctrl": "Control", "shift": "Shift"]
        let hold = keys.isEmpty ? "" : "Hold \(keys.map { names[$0] ?? $0 }.joined(separator: " + ")) and "
        let down: NSEvent.EventTypeMask = sweep.button == .right ? .rightMouseDown : sweep.button == .middle ? .otherMouseDown : .leftMouseDown
        let up: NSEvent.EventTypeMask = sweep.button == .right ? .rightMouseUp : sweep.button == .middle ? .otherMouseUp : .leftMouseUp
        try await show(first, "\(hold)press and hold", until: down)
        try await show(last, "Let go here", until: up)
    }
    func scroll(at point: CGPoint, direction: ScrollDirection, notches: Int, with keys: [String]) async throws {
        let names = ["alt": "Option", "ctrl": "Control", "shift": "Shift"]
        let hold = keys.isEmpty ? "" : "Hold \(keys.map { names[$0] ?? $0 }.joined(separator: " + ")) and "
        let word: String
        switch direction {
        case .down: word = "scroll down here"
        case .up: word = "scroll up here"
        case .left: word = "scroll left here"
        case .right: word = "scroll right here"
        }
        try await show(point, hold + String(word.prefix(1)).uppercased() + String(word.dropFirst()), until: .scrollWheel, rest: 0.8)
    }
    /// The person moves the mouse here, so there is no place of Vega's to know.
    func pointerSpot() async -> PointerSpot? { PointerSpot(at: CGPoint(x: 0.5, y: 0.5), sure: true) }
    func turn(_ turn: MouseTurn, with keys: [String]) async throws {
        let names = ["alt": "Option", "ctrl": "Control", "shift": "Shift"]
        let hold = keys.isEmpty ? "" : "Hold \(keys.map { names[$0] ?? $0 }.joined(separator: " + ")) and "
        let button: String
        switch turn.button {
        case .left: button = "left button"
        case .right: button = "right button"
        case .middle: button = "middle button"
        default: button = ""
        }
        let how = button.isEmpty ? "move the mouse to turn the view" : "hold the \(button) and move the mouse to turn the view"
        try await tell(hold + String(how.prefix(1)).uppercased() + String(how.dropFirst()))
    }
    func type(_ text: String) async throws { try await tell("Type: \(text)") }
    func press(_ keys: KeyPress) async throws { try await say(keys) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { try await say(keys, seconds: seconds) }

    /// The PC's picture on the Mac's screen right now, where the pointer is shown. The window must be on screen:
    /// a hidden, minimised or other-Space stream window is nowhere the person could look.
    @MainActor private static func area() throws -> CGRect {
        guard let area = OpenStream.area() else { throw PilotError.cant(hidden) }
        return area
    }

    @MainActor private func say(_ keys: KeyPress, seconds: Double? = nil) async throws {
        _ = try Keys.press(keys)
        if keys.key == "win" { return try await tell(seconds.map { "Hold Control + Escape for \($0) seconds" } ?? "Press Control + Escape") }
        let names = ["alt": "Option", "ctrl": "Control"]
        let combo = (keys.modifiers + [keys.key]).map { names[$0] ?? $0.capitalized }.joined(separator: " + ")
        try await tell(seconds.map { "Hold \(combo) for \($0) seconds" } ?? "Press \(combo)")
    }

    /// The person's own click says it is done. The picture alone would not do: buttons light up under the mouse.
    @MainActor private func show(_ point: CGPoint, _ label: String, until kind: NSEvent.EventTypeMask, count: Int = 1, rest: Double = 0.1) async throws {
        let area = try Self.area()
        let before = nudge.count
        pointer.show(area: area, point: point, label: label)
        defer { pointer.hide() }
        final class Seen { var last: ContinuousClock.Instant? }
        let seen = Seen(), start = ContinuousClock.now
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: kind) {
            // Clicks beside the stream are the person's own business.
            guard let at = $0.cgEvent?.location, area.contains(at) else { return }
            if kind == .scrollWheel || $0.type == .mouseMoved || $0.clickCount >= count { seen.last = .now }
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        while ContinuousClock.now - start < .seconds(Self.patience) {
            try await Task.sleep(for: .milliseconds(60))
            if nudge.count != before { return }
            if let last = seen.last, ContinuousClock.now - last > .seconds(rest) { return }
        }
        throw PilotError.pc(Self.tired)
    }

    /// Keys can't be heard without another permission, so here the picture has to change and then rest.
    @MainActor private func tell(_ words: String) async throws {
        _ = try Self.area()
        hint(words)
        let before = nudge.count, start = ContinuousClock.now
        var last = Eyes.thumb(try await look()), moved = false, rest = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(Self.patience) {
            try await Task.sleep(for: .milliseconds(200))
            if nudge.count != before { return }
            let now = Eyes.thumb(try await look())
            if Eyes.change(last, now) >= 0.002 { moved = true; rest = .now; last = now }
            if moved, ContinuousClock.now - rest > .seconds(2) { return }
        }
        throw PilotError.pc(Self.tired)
    }
    private static let tired = "I waited three minutes for this step. Ask again when you want to go on."
}
