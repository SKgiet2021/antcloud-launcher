import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

@MainActor private func repairStarted(_ box: DeskBox, _ todo: [String], wish: String = "Wish", ownerWords: String = "") async throws -> AgentDesk {
    let desk = makeDesk(box)
    desk.ownerWords = { ownerWords }
    desk.ownerSpoke()
    deskSend(desk, box, "p", .plan(wish: wish, todo: todo))
    try await until { box.sent.count == 1 }
    return desk
}

private func repairWords(_ count: Int) -> String {
    Array(repeating: "word", count: count).joined(separator: " ")
}

@Suite("Finish repairs")
@MainActor
struct AgentDeskFinishRepairTests {
    // MARK: 1. Not-tried refusals and old failures

    @Test(arguments: [
        "There is no number 6 in the newest picture.",
        "I can't find number 7 again. It is there, but it moved.",
        "click needs mark: the number in the newest list.",
        "Not clicked yet: this is too small to be sure.",
        "The owner spoke. The notes are gone.",
    ])
    func notTriedRefusalDoesNotKeepAnOldFailure(answer: String) async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Open Notepad"])
        box.actReply = { _ in AgentReply(text: "Opened Notepad.", jpeg: Data([2])) }
        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        box.actReply = { _ in AgentReply(text: answer, jpeg: Data([3]), stuck: true) }
        deskSend(desk, box, "a2", step(1, .click(mark: 6, double: false, right: false)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"]))
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func laterRealWorkClearsADeadClickFailure() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Open Notepad"])
        box.actReply = { _ in AgentReply(text: "Could not click 57. Nothing changed.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .click(mark: 57, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("Could not click 57.") && box.finishes.isEmpty)
        box.actReply = { _ in AgentReply(text: "Opened Notepad.", jpeg: Data([3])) }
        deskSend(desk, box, "a2", step(1, .open("Notepad")))
        try await until { box.sent.count == 4 }
        deskSend(desk, box, "f2", .finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"]))
        try await until { box.sent.count == 5 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func deadClickStillBlocksFinish() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Click Save"])
        box.actReply = { _ in AgentReply(text: "Could not click 5. Nothing changed on the screen.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Saved", say: "Saved.", checks: ["Saved"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("Point 1 (Click Save)"))
        #expect(box.sent[2].result.contains("Could not click 5."))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func windowShowFailureClearsWhenThatWindowIsInFront() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Show Notes"])
        box.actReply = { _ in AgentReply(text: "Windows could not show that window.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .show("Notes")))
        try await until { box.sent.count == 2 }
        box.actReply = { _ in AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Notes.\n4 text Notes", jpeg: Data([3])) }
        deskSend(desk, box, "look", step(1, .wait(0.1)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Notes in front", say: "Notes is shown.", checks: ["Notes is in front"]))
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func windowCloseFailureClearsOnlyWhenTheWindowIsGone() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Close Notepad"])
        box.actReply = { _ in
            AgentReply(text: "I can't confirm that Notepad closed. \(AgentEyes.notice)\nIn front: Desktop.\nOther windows: Untitled - Notepad.",
                       jpeg: Data([2]), stuck: true)
        }
        deskSend(desk, box, "a1", step(1, .close("Notepad")))
        try await until { box.sent.count == 2 }
        // Still open: the failure must stay.
        box.actReply = { _ in
            AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Desktop.\nOther windows: Untitled - Notepad.", jpeg: Data([3]))
        }
        deskSend(desk, box, "look", step(1, .wait(0.1)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "Closed", say: "Closed.", checks: ["Notepad closed"]))
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result.contains("Notepad closed") && box.finishes.isEmpty)
        // Gone now: finish passes.
        box.actReply = { _ in
            AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Desktop.\nOther windows: Mail.", jpeg: Data([4]))
        }
        deskSend(desk, box, "look2", step(1, .wait(0.1)))
        try await until { box.sent.count == 5 }
        deskSend(desk, box, "f2", .finish(done: true, proof: "Closed", say: "Closed.", checks: ["Notepad closed"]))
        try await until { box.sent.count == 6 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func windowOpenFailureClearsWhenAWindowIsOpen() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Open Notepad"])
        box.actReply = { _ in
            AgentReply(text: "Notepad was started, but I can't confirm its window yet. \(AgentEyes.notice)\nIn front: Desktop.", jpeg: Data([2]), stuck: true)
        }
        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        box.actReply = { _ in
            AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Desktop.\nOther windows: Untitled - Notepad (minimized).", jpeg: Data([3]))
        }
        deskSend(desk, box, "look", step(1, .wait(0.1)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"]))
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func afterOneRefusalASucceededLastRealActLetsFinishPass() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Click Play"])
        box.actReply = { _ in AgentReply(text: "Clicked.", jpeg: Data([2])) }
        for i in 0..<Agent.steps {
            deskSend(desk, box, "a\(i)", step(1, .click(mark: i + 1, double: false, right: false)))
            try await until { box.sent.count == 2 + i }
        }
        deskSend(desk, box, "over", step(1, .click(mark: 99, double: false, right: false)))
        try await until { box.sent.count == 2 + Agent.steps }
        #expect(box.sent[1 + Agent.steps].result.contains("lot of steps"))
        let finish = AgentCall.finish(done: true, proof: "Clicked", say: "Clicked.", checks: ["It is done"])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 3 + Agent.steps }
        #expect(box.sent[2 + Agent.steps].result.hasPrefix("Not finished") && box.finishes.isEmpty)
        deskSend(desk, box, "f2", finish)
        try await until { box.finishes.count == 1 && desk.job == nil }
        #expect(box.finishes[0].done == true)
    }

    // MARK: 2. Gone checks use the whole name phrase

    @Test func systemTraySentenceDoesNotMatchSystemClock() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Remove the Ollama icon from the system tray"])
        box.actReply = { _ in
            AgentReply(text: "Clicked. \(AgentEyes.notice)\nIn front: Desktop.\n3 text System Clock", jpeg: Data([2]))
        }
        deskSend(desk, box, "a", step(1, .click(mark: 4, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Gone", say: "Removed.", checks: ["The system tray no longer shows the Ollama icon"]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func browserTabSentenceForChopChopIncDoesNotMatchChop() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Close the browser tab for Chop Chop Inc"])
        box.actReply = { _ in
            AgentReply(text: "Clicked. \(AgentEyes.notice)\nIn front: Desktop.\n12 text Chop", jpeg: Data([2]))
        }
        deskSend(desk, box, "a", step(1, .click(mark: 4, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Closed", say: "Closed.", checks: ["The browser tab for Chop Chop Inc is closed"]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func missingOllamaButtonIsStillCaught() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Remove the Ollama icon"])
        box.actReply = { _ in
            AgentReply(text: "Clicked. \(AgentEyes.notice)\nIn front: Desktop.\n2 button Ollama", jpeg: Data([2]))
        }
        deskSend(desk, box, "a", step(1, .click(mark: 4, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Gone", say: "Removed.", checks: ["Ollama icon is not visible"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Not finished: \"Ollama\" is still on the screen as number 2. Look again.")
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    // MARK: 3. No act at all

    @Test func singlePointWithNoActIsRefusedOnceOnly() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Open Notepad"])
        let finish = AgentCall.finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result.contains("point 1 (Open Notepad) had no act at all"))
        #expect(box.finishes.isEmpty && desk.job != nil)
        deskSend(desk, box, "f2", finish)
        try await until { box.finishes.count == 1 && desk.job == nil }
        #expect(box.finishes[0].done == true)
    }

    @Test func refusedActDoesNotCountAsAnAct() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Open Notepad"])
        box.actReply = { _ in AgentReply(text: "There is no number 6 in the newest picture.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a", step(1, .click(mark: 6, double: false, right: false)))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("no act has worked yet for point 1 (Open Notepad)"))
        #expect(box.finishes.isEmpty && desk.job != nil)
        deskSend(desk, box, "f2", finish)
        try await until { box.finishes.count == 1 && desk.job == nil }
        #expect(box.finishes[0].done == false)
    }

    @Test func anActThatRanWhileTheOwnerSpokeStillCounts() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Open Notepad"])
        let gate = DeskGate()
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Opened Notepad.", jpeg: Data([2]))
        }
        deskSend(desk, box, "a", step(1, .open("Notepad")))
        try await until { gate.waiting }
        desk.cancelled(["a"])
        gate.open()
        try await until { !desk.liveBusy }
        deskSend(desk, box, "p2", .plan(wish: "Wish", todo: ["Open Notepad"]))
        try await until { box.sent.last?.id == "p2" }
        let finish = AgentCall.finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"])
        deskSend(desk, box, "f1", finish)
        try await until { box.finishes.count == 1 && desk.job == nil }
        #expect(box.finishes[0].done == true)
    }

    @Test func lookOnlyPointNeedsNoAct() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Scroll down to the reviews"])
        deskSend(desk, box, "f", .finish(done: true, proof: "Shown", say: "It shows reviews.", checks: ["Reviews are shown"]))
        try await until { box.finishes.count == 1 && desk.job == nil }
        #expect(box.finishes[0].done == true)
    }

    // MARK: 4. Long texts

    @Test(arguments: [
        ("Write 1000 words about the sea", 1000),
        ("Write a 500-word essay", 500),
        ("Schreibe 500 Wörter über das Meer", 500),
        ("500 शब्द लिखो", 500),
    ])
    func longTextRequestAsksForMoreText(wish: String, words: Int) async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Write the text"], wish: wish)
        box.actReply = { _ in AgentReply(text: "Typed.", jpeg: Data([2])) }
        deskSend(desk, box, "a", step(1, .type(repairWords(10), mark: nil, enter: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Typed", say: "Typed.", checks: ["Text typed"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Not finished: the owner asked for about \(words) words, 10 were typed in this job. Go on typing at the end of the text, in several parts. Is the whole text already that long? Then finish again.")
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func enoughWordsLetFinishPassAndShortTextDoesNot() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Write the essay"], wish: "Write a 100-word essay")
        box.actReply = { _ in AgentReply(text: "Typed.", jpeg: Data([2])) }
        deskSend(desk, box, "a1", step(1, .type(repairWords(84), mark: nil, enter: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "Typed", say: "Typed.", checks: ["Text typed"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Not finished: the owner asked for about 100 words, 84 were typed in this job. Go on typing at the end of the text, in several parts. Is the whole text already that long? Then finish again.")
        deskSend(desk, box, "a2", step(1, .type("one", mark: nil, enter: false)))
        try await until { box.sent.count == 4 }
        deskSend(desk, box, "f2", .finish(done: true, proof: "Typed", say: "Typed.", checks: ["Text typed"]))
        try await until { box.finishes.count == 1 && desk.job == nil }
        #expect(box.finishes[0].done == true)
    }

    @Test func longTextRefusalsStopAfterTwo() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Write the text"], wish: "Write 1000 words")
        box.actReply = { _ in AgentReply(text: "Typed.", jpeg: Data([2])) }
        deskSend(desk, box, "a", step(1, .type(repairWords(10), mark: nil, enter: false)))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "Typed", say: "Typed.", checks: ["Text typed"])
        for i in 1...2 {
            deskSend(desk, box, "f\(i)", finish)
            try await until { box.sent.count == 2 + i }
            #expect(box.sent[1 + i].result.hasPrefix("Not finished: the owner asked for about 1000 words, 10 were typed in this job."))
        }
        deskSend(desk, box, "f3", finish)
        try await until { box.finishes.count == 1 && desk.job == nil }
        #expect(box.finishes[0].done == true)
    }

    @Test func twoTypingActsThatAddedNothingStopTheLongTextRefusal() async throws {
        let box = DeskBox(), desk = try await repairStarted(box, ["Write the text"], wish: "Write 1000 words")
        box.actReply = { _ in AgentReply(text: "Typed.", jpeg: Data([2])) }
        deskSend(desk, box, "a0", step(1, .type("hello world", mark: nil, enter: false)))
        try await until { box.sent.count == 2 }
        box.actReply = { _ in AgentReply(text: "There is no number 6 in the newest picture.", jpeg: Data([3]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .type("more words", mark: 6, enter: false)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "a2", step(1, .type("more words", mark: 6, enter: false)))
        try await until { box.sent.count == 4 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Typed", say: "Typed.", checks: ["Text typed"]))
        try await until { box.sent.count == 5 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func instructionSaysLongTextsAreTypedInSeveralSteps() {
        let text = AgentTalk.instructions(for: Tongue(languages: ["en"], region: "US"), web: true, handOver: true, extras: true)
        #expect(text.contains("Type long texts in several steps until the length is reached."))
    }
}

// MARK: 5. Typing into nothing

private let repairScreen = CGSize(width: 1280, height: 720)

private func repairView(window: String?, controls: [Control] = [], words: [String] = []) -> AgentView {
    var seen = Sight(jpeg: Data("a".utf8), size: repairScreen,
                     words: words.enumerated().map { Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 100, height: 16)) },
                     thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data("a".utf8), marks: [], window: window, sight: seen)
}

private final class RepairFakePC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {}
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws { lock.withLock { _acts.append("type \(text)") } }
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

@Suite("Typing into nothing")
@MainActor
struct AgentDeskTypingIntoNothingTests {
    private func hand(_ view: AgentView, pc: RepairFakePC = RepairFakePC()) -> AgentHand {
        var timings = AgentHand.Timings()
        timings.settleFirst = 0.01; timings.settleAgain = 0.01; timings.settleAll = 0.05; timings.settlePoll = 0.01
        timings.open = 0.05; timings.openPoll = 0.01; timings.hover = 0.001; timings.repeatKey = 0.001
        return AgentHand(pc: pc, helper: nil, on: { _ in }, approve: { _, _ in true },
                         lookAt: { _, _ in view },
                         changed: { old, new in old.jpeg != new.jpeg || old.window != new.window },
                         now: { Date() }, timings: timings)
    }

    @Test(arguments: ["Desktop", "Program Manager"])
    func typeWithoutMarkOnDesktopIsRefused(window: String) async throws {
        let pc = RepairFakePC()
        let hand = hand(repairView(window: window), pc: pc)
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .type("hello", mark: nil, enter: false)))
        #expect(result.end == .cant)
        #expect(result.say.contains("No window takes the text now"))
        #expect(result.say.contains("Click into the window first"))
        #expect(pc.acts.isEmpty)
    }

    @Test func typeWithoutMarkWhenNoWindowIsInFrontIsRefused() async throws {
        let pc = RepairFakePC()
        let hand = hand(repairView(window: ""), pc: pc)
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .type("hello", mark: nil, enter: false)))
        #expect(result.end == .cant && result.say.contains("No window takes the text now"))
        #expect(pc.acts.isEmpty)
    }

    @Test func fullscreenGameWithoutAListStillGetsTheText() async throws {
        for view in [repairView(window: "Fullscreen Game", controls: []), repairView(window: nil)] {
            let pc = RepairFakePC()
            let hand = hand(view, pc: pc)
            _ = try await hand.look()
            let result = try await hand.perform(AgentStep(see: "", point: 1, act: .type("hello", mark: nil, enter: false)))
            #expect(result.end == .did)
            #expect(pc.acts == ["type hello"])
        }
    }
}
