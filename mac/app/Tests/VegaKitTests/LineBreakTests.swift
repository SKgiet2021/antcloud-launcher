import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

// MARK: - A fake line that records what the typing sends and when

private final class TypedRecorder: @unchecked Sendable {
    struct Event {
        let cmd: String
        let text: String?
        let vk: Int?
        let down: Bool?
        let at: TimeInterval
    }
    private let lock = NSLock()
    private var _events: [Event] = []

    var events: [Event] { lock.withLock { _events } }

    func text(_ part: String) {
        lock.withLock {
            _events.append(Event(cmd: "vega.text", text: part, vk: nil, down: nil,
                                 at: Date().timeIntervalSinceReferenceDate))
        }
    }

    func key(_ vk: Int, _ down: Bool) {
        lock.withLock {
            _events.append(Event(cmd: "vega.key", text: nil, vk: vk, down: down,
                                 at: Date().timeIntervalSinceReferenceDate))
        }
    }
}

// MARK: - A fake document that keeps its cursor and can lose line breaks

private let lbScreen = CGSize(width: 1280, height: 720)

private func lbMark(_ number: Int, _ kind: String, _ name: String = "", x: CGFloat = 0.1, y: CGFloat = 0.1, w: CGFloat = 0.5, h: CGFloat = 0.6) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h))
}

private func lbView(_ marks: [AgentMark] = [], words: [String], window: String? = nil, jpeg: String) -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    let seen = Sight(jpeg: Data(jpeg.utf8), size: lbScreen, words: list, thumb: [])
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class DeskPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var cells: [Character] = []
    private var cursor = 0
    private var _acts: [String] = []
    private let drop: Set<Int>
    private let cancelAfter: Int?
    private let focusChanges: Bool
    private var typed = false

    init(drop: Set<Int> = [], cancelAfter: Int? = nil, focusChanges: Bool = false) {
        self.drop = drop
        self.cancelAfter = cancelAfter
        self.focusChanges = focusChanges
    }

    var acts: [String] { lock.withLock { _acts } }
    var content: String { lock.withLock { String(cells) } }
    var caret: Int { lock.withLock { cursor } }
    var movedOn: Bool { lock.withLock { focusChanges && typed } }

    private func note(_ act: String) -> Int {
        lock.lock()
        _acts.append(act)
        let count = _acts.count
        lock.unlock()
        return count
    }

    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        _ = note("click")
    }
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}

    func type(_ text: String) async throws {
        lock.withLock {
            _acts.append("type \(text)")
            var breakIndex = 0
            for character in text {
                if character == "\n" {
                    let dropped = drop.contains(breakIndex)
                    breakIndex += 1
                    if dropped { continue }
                }
                cells.insert(character, at: cursor)
                cursor += 1
            }
            typed = true
        }
    }

    func press(_ keys: KeyPress) async throws {
        let count: Int = lock.withLock {
            switch keys.key {
            case "left":
                cursor = max(0, cursor - 1)
                _acts.append("left")
            case "right":
                cursor = min(cells.count, cursor + 1)
                _acts.append("right")
            case "enter":
                cells.insert("\n", at: cursor)
                cursor += 1
                _acts.append("enter")
            default:
                _acts.append("press \(keys.text)")
            }
            return _acts.count
        }
        if let cancelAfter, count == cancelAfter {
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
}

private func lbTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.open = 0.08; t.openPoll = 0.01
    t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func lbHand(_ pc: DeskPC, field: AgentMark? = nil, window: String = "Notepad", fast: Bool = true) -> AgentHand {
    AgentHand(
        pc: pc, helper: nil,
        on: { _ in },
        approve: { _, _ in true },
        lookAt: { _, _ in
            let words = pc.content.split { $0 == " " || $0 == "\n" || $0 == "\t" }.map(String.init)
            let changed = pc.movedOn
            return lbView(changed || field == nil ? [] : [field!], words: words,
                          window: changed ? "Chat" : window, jpeg: pc.content)
        },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date(timeIntervalSinceReferenceDate: 1000) },
        timings: lbTimings()
    )
}

private let week = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
private let weekText = week.joined(separator: "\n")
private func lbStep(_ text: String, mark: Int?) -> AgentStep {
    AgentStep(see: "", point: mark ?? 1, act: .type(text, mark: mark, enter: false))
}

@Suite(.serialized)
struct LineBreakTests {
    @Test func sevenShortLinesArriveInOrderWithRoomAroundEnter() async throws {
        let recorder = TypedRecorder()
        let clock = ContinuousClock(), began = clock.now
        try await StreamLinePC.sendTypedLines(
            weekText,
            sendText: { recorder.text($0) },
            sendKey: { recorder.key($0, $1) },
            sign: { _ in }
        )
        let took = began.duration(to: clock.now)
        let made = recorder.events
        let expected = week.enumerated().flatMap { index, _ in
            index < week.count - 1 ? ["vega.text", "vega.key", "vega.key"] : ["vega.text"]
        }
        #expect(made.map(\.cmd) == expected)
        #expect(made.compactMap(\.text) == week)
        let keys = made.filter { $0.cmd == "vega.key" }
        #expect(keys.count == 12)
        #expect(keys.compactMap(\.vk) == Array(repeating: 0x0D, count: 12))
        #expect(keys.compactMap(\.down) == (0..<6).flatMap { _ in [true, false] })
        if made.count == 19 {
            for index in 0..<6 {
                let text = made[index * 3].at, down = made[index * 3 + 1].at, up = made[index * 3 + 2].at
                // Room for the letters before Enter, a clear hold, then room for Enter to be handled.
                #expect(down - text >= 0.08, "line \(index) before Enter: \(down - text)")
                #expect(up - down >= 0.026, "line \(index) hold: \(up - down)")
                if index < 5 {
                    let next = made[index * 3 + 3].at
                    #expect(next - up >= 0.058, "line \(index) after Enter: \(next - up)")
                }
            }
        }
        #expect(took < .milliseconds(1500), "seven short lines took \(took)")
        #expect(StreamLinePC.beforeEnterMs(count: 30) > StreamLinePC.beforeEnterMs(count: 5))
        #expect(StreamLinePC.afterEnterMs(count: 30) > StreamLinePC.afterEnterMs(count: 5))
        #expect(StreamLinePC.beforeEnterMs(count: 600) <= 500)
    }

    @Test func aPreviewOutsideTheEditorDoesNotAddAnotherBreak() async throws {
        let pc = DeskPC()
        let field = lbMark(5, "document", "Text", x: 0.03, y: 0.04)
        let hand = AgentHand(pc: pc, helper: nil, on: { _ in }, approve: { _, _ in true },
                             lookAt: { _, _ in
            let text = pc.content
            let words = text.split(separator: "\n").map(String.init)
            let editor = lbView([field], words: words, window: "Editor", jpeg: text)
            guard !text.isEmpty else { return editor }
            let preview = Word(id: 10, text: "Monday Tuesday", box: CGRect(x: 850, y: 60, width: 160, height: 16))
            let sight = Sight(jpeg: editor.jpeg, size: lbScreen, words: editor.sight.words + [preview], thumb: [])
            return AgentView(jpeg: editor.jpeg, marks: [field], window: "Editor", sight: sight)
        }, changed: { $0.jpeg != $1.jpeg }, now: { Date() }, timings: lbTimings())
        _ = try await hand.look()
        let result = try await hand.perform(lbStep("Monday\nTuesday", mark: 5))
        #expect(!result.say.contains("NOT RIGHT"))
        #expect(pc.content == "Monday\nTuesday")
        #expect(!pc.acts.contains("enter"))
    }

    @Test func aLostBreakIsPutRightWithExactKeyPresses() async throws {
        // Wednesday and Thursday lose their break: 31 characters stand after it.
        let pc = DeskPC(drop: [2])
        let field = lbMark(5, "document", "Text")
        let hand = lbHand(pc, field: field)
        _ = try await hand.look()
        let result = try await hand.perform(lbStep(weekText, mark: 5))
        #expect(result.end == .did, "\(result.say)")
        #expect(result.say.contains("I can read it on the screen."))
        #expect(!result.say.contains("NOT RIGHT"))
        #expect(pc.content == weekText)
        #expect(pc.caret == weekText.count)
        let presses = Array(pc.acts.dropFirst())
        let wanted: [String] = ["type \(weekText)"]
            + Array(repeating: "left", count: 31) + ["enter"]
            + Array(repeating: "right", count: 31)
        #expect(presses == wanted)
    }

    @Test func twoLostBreaksAreBothPutRight() async throws {
        // Breaks after Wednesday and after Friday are lost; the last is fixed first.
        let pc = DeskPC(drop: [2, 4])
        let field = lbMark(5, "document", "Text")
        let hand = lbHand(pc, field: field)
        _ = try await hand.look()
        let result = try await hand.perform(lbStep(weekText, mark: 5))
        #expect(result.end == .did, "\(result.say)")
        #expect(result.say.contains("I can read it on the screen."))
        #expect(!result.say.contains("NOT RIGHT"))
        #expect(pc.content == weekText)
        #expect(pc.caret == weekText.count)
        let first: [String] = Array(repeating: "left", count: 15) + ["enter"]
            + Array(repeating: "right", count: 15)
        let second: [String] = Array(repeating: "left", count: 31) + ["enter"]
            + Array(repeating: "right", count: 31)
        let expected: [String] = ["type \(weekText)"] + first + second
        #expect(Array(pc.acts.dropFirst()) == expected)
    }

    @Test func aLostBreakIsNotRepairedWhenFocusChanged() async throws {
        let pc = DeskPC(drop: [2], focusChanges: true)
        let field = lbMark(5, "document", "Text")
        let hand = lbHand(pc, field: field)
        _ = try await hand.look()
        let result = try await hand.perform(lbStep(weekText, mark: 5))
        #expect(result.say.contains("NOT RIGHT: the line break between \"Wednesday\" and \"Thursday\" is missing."))
        #expect(pc.acts == ["click", "type \(weekText)"])
        #expect(!pc.acts.contains("enter") && !pc.acts.contains("left"))
    }

    @Test func aLostBreakIsNotRepairedWhenTheFieldInFrontIsUnknown() async throws {
        let pc = DeskPC(drop: [2])
        let hand = lbHand(pc, field: nil)
        _ = try await hand.look()
        let result = try await hand.perform(lbStep(weekText, mark: nil))
        #expect(result.say.contains("NOT RIGHT: the line break between \"Wednesday\" and \"Thursday\" is missing."))
        #expect(pc.acts == ["type \(weekText)"])
    }

    @Test func aLostBreakIsNotRepairedInAOneLineField() async throws {
        let pc = DeskPC(drop: [2])
        let field = lbMark(5, "field", "Name", h: 0.06)
        let hand = lbHand(pc, field: field)
        _ = try await hand.look()
        let result = try await hand.perform(lbStep(weekText, mark: 5))
        #expect(result.say.contains("NOT RIGHT"))
        #expect(!pc.acts.contains("enter") && !pc.acts.contains("left"))
    }

    @Test func cancellationInTheMiddleOfARepairStopsAtOnce() async throws {
        let pc = DeskPC(drop: [2], cancelAfter: 8)
        let field = lbMark(5, "document", "Text")
        let hand = lbHand(pc, field: field)
        _ = try await hand.look()
        let task = Task { try await hand.perform(lbStep(weekText, mark: 5)) }
        do {
            _ = try await task.value
            Issue.record("the repair went on after cancellation")
        } catch is CancellationError {
            // Stopped as asked.
        } catch {
            Issue.record("wrong error: \(error)")
        }
        // One click and the type, then six Left presses and nothing more.
        let stopped: [String] = ["click", "type \(weekText)"] + Array(repeating: "left", count: 6)
        #expect(pc.acts == stopped)
        #expect(pc.content != weekText)
    }
}
