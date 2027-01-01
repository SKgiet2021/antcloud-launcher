import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let screenSize = CGSize(width: 1280, height: 720)

private func mark(_ number: Int, _ kind: String = "button", _ name: String = "",
                  x: CGFloat = 0.2, y: CGFloat = 0.4, w: CGFloat = 0.1, h: CGFloat = 0.1) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h))
}

private func view(_ marks: [AgentMark] = [], words: [String] = [], window: String? = nil, controls: [Control] = [], jpeg: String = "a") -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    var seen = Sight(jpeg: Data(jpeg.utf8), size: screenSize, words: list, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class TeachPC: PC, @unchecked Sendable {
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {}
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class TeachSource: @unchecked Sendable {
    private let lock = NSLock()
    private let views: [AgentView]
    private var used = 0
    init(_ views: [AgentView]) { self.views = views }
    func next() -> AgentView {
        lock.withLock {
            let pick = views[min(used, views.count - 1)]
            used += 1
            return pick
        }
    }
}

private final class RecordingTeacher: AgentTeacher, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [([PlacedNote], Double)] = []
    private let outcome: Result<OwnerDid, any Error>

    init(_ outcome: Result<OwnerDid, any Error>) { self.outcome = outcome }

    var calls: [([PlacedNote], Double)] { lock.withLock { _calls } }

    func teach(_ notes: [PlacedNote], seconds: Double) async throws -> OwnerDid {
        lock.withLock { _calls.append((notes, seconds)) }
        return try outcome.get()
    }
}

/// Waits like the real notes until the task is cancelled.
private final class WaitingTeacher: AgentTeacher, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [([PlacedNote], Double)] = []
    private var _started = false
    private var _cancelled = false

    var started: Bool { lock.withLock { _started } }
    var cancelled: Bool { lock.withLock { _cancelled } }
    var calls: [([PlacedNote], Double)] { lock.withLock { _calls } }

    func teach(_ notes: [PlacedNote], seconds: Double) async throws -> OwnerDid {
        lock.withLock {
            _calls.append((notes, seconds))
            _started = true
        }
        do {
            try await Task.sleep(for: .seconds(30))
        } catch {
            lock.withLock { _cancelled = true }
            throw error
        }
        return .nothing
    }
}

private func teachTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.open = 0.08; t.openPoll = 0.01; t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func teachHand(_ source: TeachSource, teacher: (any AgentTeacher)? = nil) -> AgentHand {
    AgentHand(pc: TeachPC(), helper: nil, on: { _ in }, approve: { _, _ in true },
              lookAt: { _, _ in source.next() },
              changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
              now: { Date(timeIntervalSinceReferenceDate: 1000) },
              timings: teachTimings(), teacher: teacher)
}

private func teachStep(_ notes: [AgentNote], target: String? = nil, place: AgentPoint? = nil) -> AgentStep {
    AgentStep(see: "", point: 1, act: .teach(notes), target: target, place: place)
}

private func readAct(_ extra: [String: String]) throws -> AgentStep {
    var arguments = ["see": "the desktop", "point": "1"]
    arguments.merge(extra) { _, new in new }
    guard case .act(let step) = try AgentTalk.read("act", arguments) else {
        throw PilotError.brain("not an act")
    }
    return step
}

@Suite struct AgentTeachRuleTests {
    @Test func onlyTheFirstNoteIsShownAndTheOthersAreSaidToBeLeftOut() async throws {
        let first = mark(1, "button", "File", x: 0.1, y: 0.1)
        let before = view([first], jpeg: "a")
        let after = view([first], words: ["Saved"], jpeg: "b")
        let teacher = RecordingTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([
            AgentNote(mark: 1, words: "Click File"),
            AgentNote(mark: 2, words: "Click Save"),
            AgentNote(mark: 3, words: "Click Done"),
        ]))
        #expect(result.end == .did)
        #expect(result.say.hasPrefix("The owner clicked all 1 note."))
        #expect(result.say.contains("The other 2 notes were left out because they belong to later screens."))
        let call = try #require(teacher.calls.first)
        #expect(call.0.count == 1)
        #expect(call.0.first?.number == 1)
        #expect(call.0.first?.words == "Click File")
        #expect(call.0.first?.box == first.box)
        #expect(call.1 == 45)
        #expect(AgentHand.teachSeconds == 45)
    }

    @Test func aNoteWhoseTargetDoesNotFitTheMarkIsNotShown() async throws {
        let clock = mark(14, "text", "Date and time", x: 0.82, y: 0.94, w: 0.1, h: 0.04)
        let settings = mark(5, "button", "Settings", x: 0.4, y: 0.2)
        let before = view([clock, settings], jpeg: "a")
        let after = view([clock, settings], jpeg: "b")
        let teacher = RecordingTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([AgentNote(mark: 14, words: "Open settings")], target: "Settings icon"))
        #expect(result.end == .cant)
        #expect(result.say == "Not done: number 14 is \"Date and time\", not \"Settings icon\". \"Settings\" is number 5.")
        #expect(teacher.calls.isEmpty)
    }

    @Test func theWordsOfTheNoteAreComparedWhenThereIsNoTarget() async throws {
        let clock = mark(14, "text", "Date and time", x: 0.82, y: 0.94, w: 0.1, h: 0.04)
        let before = view([clock], jpeg: "a")
        let after = view([clock], jpeg: "b")
        let teacher = RecordingTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([AgentNote(mark: 14, words: "Click Settings icon")]))
        #expect(result.end == .cant)
        #expect(result.say.hasPrefix("Not done: number 14 is \"Date and time\", not \"Settings icon\"."))
        #expect(teacher.calls.isEmpty)
    }

    @Test(arguments: ["Abhi yahan click karo", "Click here to change it", "Hier klicken", "यहाँ क्लिक करो"])
    func wordsInAnyLanguageMayDescribeTheThing(words: String) async throws {
        let gear = mark(3, "button", "Settings", x: 0.3, y: 0.3)
        let before = view([gear], jpeg: "a"), after = view([gear], jpeg: "b")
        let teacher = RecordingTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([AgentNote(mark: 3, words: words)]))
        #expect(result.end == .did)
        #expect(teacher.calls.count == 1)
    }

    @Test func aClearlyDifferentNameIsRefusedAlsoOffTheTaskbar() async throws {
        let clock = mark(14, "button", "Clock", x: 0.3, y: 0.3)
        let before = view([clock], jpeg: "a")
        let after = view([clock], jpeg: "b")
        let teacher = RecordingTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([AgentNote(mark: 14, words: "Open settings")], target: "Settings icon"))
        #expect(result.end == .cant)
        #expect(result.say.hasPrefix("Not done: number 14 is \"Clock\", not \"Settings icon\"."))
        #expect(teacher.calls.isEmpty)
    }

    @Test func aMatchingTargetAndAMarkWithoutANameAreAllowed() async throws {
        let settings = mark(5, "button", "Settings", x: 0.4, y: 0.2)
        let before = view([settings], jpeg: "a")
        let after = view([settings], words: ["Opened"], jpeg: "b")
        let teacher = RecordingTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([AgentNote(mark: 5, words: "Open the settings")], target: "Settings icon"))
        #expect(result.end == .did, "\(result.say)")
        #expect(teacher.calls.count == 1)

        let unnamed = mark(7, "button", "", x: 0.2, y: 0.3)
        let before2 = view([unnamed], jpeg: "a")
        let after2 = view([unnamed], words: ["Done"], jpeg: "b")
        let teacher2 = RecordingTeacher(.success(.all))
        let hand2 = teachHand(TeachSource([before2, before2, after2]), teacher: teacher2)
        _ = try await hand2.look()
        let result2 = try await hand2.perform(teachStep([AgentNote(mark: 7, words: "Open settings")], target: "Settings icon"))
        #expect(result2.end == .did, "\(result2.say)")
        #expect(teacher2.calls.count == 1)
    }

    @Test func aNoteAtXAndYIsShownWithASmallBoxAroundThePoint() async throws {
        let before = view([], jpeg: "a")
        let after = view([], words: ["Opened"], jpeg: "b")
        let teacher = RecordingTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let step = teachStep([AgentNote(mark: 0, words: "Click here")], target: "Settings icon",
                             place: AgentPoint(x: 500, y: 500, target: "Settings icon"))
        let result = try await hand.perform(step)
        #expect(result.end == .did, "\(result.say)")
        let placed = try #require(teacher.calls.first?.0.first)
        #expect(placed.number == 1)
        #expect(placed.words == "Click here")
        let width: CGFloat = 24 / 1280
        let height: CGFloat = 24 / 720
        #expect(abs(placed.box.midX - 0.5) < 0.0001)
        #expect(abs(placed.box.midY - 0.5) < 0.0001)
        #expect(abs(placed.box.width - width) < 0.0001)
        #expect(abs(placed.box.height - height) < 0.0001)
    }

    @Test func teachReadsANoteWithXAndYInsteadOfAMark() throws {
        let top = try readAct(["do": "teach", "x": "500", "y": "250", "target": "Settings icon",
                               "notes": #"[{"words": "Click Settings"}]"#])
        guard case .teach(let notes) = top.act else {
            Issue.record("not teach"); return
        }
        #expect(notes == [AgentNote(mark: 0, words: "Click Settings")])
        #expect(top.target == "Settings icon")
        #expect(top.place == AgentPoint(x: 500, y: 250, target: "Settings icon"))

        let inside = try readAct(["do": "teach", "target": "Settings icon",
                                  "notes": #"[{"x": 250, "y": 750, "words": "Click Settings"}]"#])
        #expect(inside.place == AgentPoint(x: 250, y: 750, target: "Settings icon"))
    }

    @Test func aNoteWithoutMarkOrPlaceIsRefusedAndBadNotesStillSayTheExample() {
        for arguments in [
            ["notes": #"[{"words": "Click File"}]"#],
            ["notes": #"[{"mark": 0, "words": "Click File"}]"#],
            ["notes": "[]"],
            [:],
        ] {
            do {
                _ = try AgentTeachCall.read(arguments)
                Issue.record("accepted \(arguments)")
            } catch let PilotError.brain(why) {
                #expect(why.contains("Click File"), "\(arguments) -> \(why)")
            } catch {
                Issue.record("wrong error \(error)")
            }
        }
    }
}

// MARK: - AgentDesk ends the wait of a teach step

@MainActor private func teachDesk(_ teacher: WaitingTeacher) async throws -> (DeskBox, AgentDesk, AgentHand) {
    let box = DeskBox(), desk = makeDesk(box)
    let file = mark(1, "button", "File", x: 0.1, y: 0.1)
    let views = [view([file], jpeg: "a"), view([file], jpeg: "b"), view([file], words: ["Done"], jpeg: "c")]
    let source = TeachSource(views)
    let hand = AgentHand(pc: TeachPC(), helper: nil, on: { _ in }, approve: { _, _ in true },
                         lookAt: { _, _ in source.next() },
                         changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
                         now: { Date(timeIntervalSinceReferenceDate: 1000) },
                         timings: teachTimings(), teacher: teacher)
    _ = try await hand.look()
    box.onAct = { step, _ in
        guard case .teach = step.act else { return AgentReply(text: "Next done.", jpeg: Data([9])) }
        guard let result = try? await hand.perform(step) else { return AgentReply(text: "Not done.", stuck: true) }
        // Like AgentRun: a step that left the picture unchanged counts as stuck.
        let stuck = result.end != .did || !result.changed
        return AgentReply(text: result.say, jpeg: result.view?.jpeg, stuck: stuck)
    }
    desk.ownerSpoke()
    deskSend(desk, box, "p", .plan(wish: "Teach me", todo: ["Show File"]))
    try await until { box.sent.count == 1 }
    let call = AgentCall.act(AgentStep(see: "the screen", point: 1, act: .teach([AgentNote(mark: 1, words: "Click File")]), target: "File"))
    deskSend(desk, box, "t", call)
    try await until { teacher.started }
    return (box, desk, hand)
}

@Suite("Agent Desk teach wait") @MainActor
struct AgentDeskTeachTests {
    @Test func theOwnerSpeakingEndsTheTeachWaitAndTheJobGoesOn() async throws {
        let teacher = WaitingTeacher()
        let (box, desk, _) = try await teachDesk(teacher)
        #expect(teacher.calls.first?.1 == 45)
        desk.ownerSpoke()
        try await until({ box.sent.count == 2 }, timeout: .seconds(2))
        try await until { teacher.cancelled }
        #expect(box.sent.map(\.id) == ["p", "t"])
        #expect(box.sent[1].result.contains(AgentHand.teachStopped))
        #expect(!box.sent[1].result.contains("did not work"))
        #expect(desk.job != nil)
        deskSend(desk, box, "next", step(1, .wait(0.1)))
        try await until({ box.sent.last?.id == "next" }, timeout: .seconds(2))
        #expect(box.sent.last?.result.contains("Next done.") == true)
        #expect(box.acts.count == 2)
        #expect(desk.job != nil)
    }

    @Test func aNewerActEndsTheTeachWaitAndRunsAtOnce() async throws {
        let teacher = WaitingTeacher()
        let (box, desk, _) = try await teachDesk(teacher)
        deskSend(desk, box, "next", step(1, .wait(0.1)))
        try await until({ box.sent.count == 3 }, timeout: .seconds(2))
        try await until { teacher.cancelled }
        #expect(box.sent.map(\.id) == ["p", "t", "next"])
        #expect(box.sent[1].result.contains(AgentHand.teachStopped))
        #expect(!box.sent[1].result.contains("did not work"))
        #expect(box.sent[2].result.contains("Next done."))
        #expect(box.acts.count == 2)
        #expect(desk.job != nil)
    }

    @Test func aNewerPlanEndsTheTeachWait() async throws {
        let teacher = WaitingTeacher()
        let (box, desk, _) = try await teachDesk(teacher)
        deskSend(desk, box, "p2", .plan(wish: "Teach me more", todo: ["Show File"]))
        try await until({ box.sent.count == 3 }, timeout: .seconds(2))
        try await until { teacher.cancelled }
        #expect(box.sent.map(\.id) == ["p", "t", "p2"])
        #expect(box.sent[1].result.contains(AgentHand.teachStopped))
        #expect(box.sent[2].result == "List changed.")
        #expect(box.changes.count == 1)
        #expect(desk.job != nil)
    }

    @Test func aNewerFinishEndsTheTeachWait() async throws {
        let teacher = WaitingTeacher()
        let (box, desk, _) = try await teachDesk(teacher)
        deskSend(desk, box, "f", .finish(done: false, proof: "", say: "I stop."))
        try await until({ box.sent.last?.id == "f" }, timeout: .seconds(2))
        try await until { teacher.cancelled }
        #expect(box.sent.map(\.id) == ["p", "t", "f"])
        #expect(box.sent[1].result.contains(AgentHand.teachStopped))
        #expect(box.finishes.count == 1 && desk.job == nil)
    }

    @Test func cancellingTheTeachCallEndsTheWaitAndTheNextCallGoesOn() async throws {
        let teacher = WaitingTeacher()
        let (box, desk, _) = try await teachDesk(teacher)
        desk.cancelled(["t"])
        deskSend(desk, box, "next", step(1, .wait(0.1)))
        try await until({ box.sent.last?.id == "next" }, timeout: .seconds(2))
        try await until { teacher.cancelled }
        #expect(box.sent.map(\.id) == ["p", "next"])
        #expect(box.sent.last?.result.contains(AgentHand.teachStopped) == true)
        #expect(box.sent.last?.result.contains("Next done.") == true)
        #expect(box.acts.count == 2)
        #expect(desk.job != nil)
    }

    @Test func stoppingEndsTheTeachWait() async throws {
        let teacher = WaitingTeacher()
        let (box, desk, _) = try await teachDesk(teacher)
        desk.stopped("Stopped here.")
        try await until { teacher.cancelled }
        #expect(desk.job == nil)
        #expect(box.sent.contains { $0.id == "t" && $0.result.contains("Stopped here.") })
    }

    @Test func aRunningClickOrTypingIsNotCutShort() async throws {
        for action in [AgentDo.click(mark: 1, double: false, right: false), AgentDo.type("hi", mark: nil, enter: false)] {
            let box = DeskBox(), desk = makeDesk(box), gate = DeskGate()
            box.onAct = { _, _ in
                await gate.wait()
                return AgentReply(text: "Worked.", jpeg: Data([5]))
            }
            desk.ownerSpoke()
            deskSend(desk, box, "p", .plan(wish: "Do", todo: ["Do"]))
            try await until { box.sent.count == 1 }
            deskSend(desk, box, "a", step(1, action))
            try await until { gate.waiting }
            desk.ownerSpoke()
            deskSend(desk, box, "next", step(1, .wait(0.1)))
            try await Task.sleep(for: .milliseconds(40))
            #expect(box.sent.count == 1)
            #expect(box.acts.count == 1)
            gate.open()
            try await until({ box.sent.count == 3 }, timeout: .seconds(2))
            #expect(box.sent.map(\.id) == ["p", "a", "next"])
            #expect(!box.sent[1].result.contains(AgentHand.teachStopped))
            #expect(box.acts.count == 2)
        }
    }
}
