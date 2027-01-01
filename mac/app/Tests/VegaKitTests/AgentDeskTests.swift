import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

@MainActor final class DeskGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    var waiting: Bool { continuation != nil }
    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor final class DeskBox {
    var begins: [AgentJob] = []
    var changes: [AgentJob] = []
    var acts: [AgentStep] = []
    var finishes: [(say: String, done: Bool, job: AgentJob)] = []
    var sent: [(id: String, name: String, result: String, when: String, picture: Data?)] = []
    var parsed: [String: AgentCall] = [:]
    var readError: String?
    var beginReply = AgentReply(text: "Started.", jpeg: Data([1]))
    var changeReply = AgentReply(text: "List changed.", jpeg: Data([2]))
    var actReply: @MainActor (AgentStep) -> AgentReply = { _ in AgentReply(text: "Acted.", jpeg: Data([3])) }
    var onBegin: (@MainActor (AgentJob) async -> AgentReply)?
    var onChange: (@MainActor (AgentJob) async -> AgentReply)?
    var onAct: (@MainActor (AgentStep, AgentJob) async -> AgentReply)?
    var onFinish: (@MainActor (String, Bool, AgentJob) async -> Void)?
    var web: (any WebLook)?
    var notes: Notes?
    var remembers = true
    var checksDone = false
    var lookView: AgentView?
    weak var desk: AgentDesk?

    var app: AgentApp {
        AgentApp(
            begin: { [self] job in
                begins.append(job)
                if let onBegin { return await onBegin(job) }
                return beginReply
            },
            change: { [self] job in
                changes.append(job)
                if let onChange { return await onChange(job) }
                return changeReply
            },
            act: { [self] step, job in
                acts.append(step)
                if let onAct { return await onAct(step, job) }
                return actReply(step)
            },
            finish: { [self] say, done, job in
                finishes.append((say, done, job))
                if let onFinish { await onFinish(say, done, job) }
            },
            look: { [self] in lookView },
            web: { [self] in web },
            notes: notes,
            remembers: { [self] in remembers },
            checksDone: checksDone
        )
    }
}

@MainActor func makeDesk(_ box: DeskBox) -> AgentDesk {
    let desk = AgentDesk(app: box.app) { id, name, result, when, picture in
        box.sent.append((id, name, result, when, picture))
    }
    desk.read = { _, arguments in
        if let error = box.readError { throw PilotError.brain(error) }
        guard let key = arguments["key"], let call = box.parsed[key] else {
            throw PilotError.brain("Not done: bad test call.")
        }
        return call
    }
    desk.wordWait = .milliseconds(80)
    box.desk = desk
    return desk
}

@MainActor func deskSend(_ desk: AgentDesk, _ box: DeskBox, _ id: String, _ call: AgentCall) {
    box.parsed[id] = call
    let name: String
    switch call {
    case .plan: name = "plan"
    case .act: name = "act"
    case .finish: name = "finish"
    }
    desk.call(id: id, name: name, arguments: ["key": id])
}

@MainActor func step(_ point: Int, _ act: AgentDo = .wait(0.1)) -> AgentCall {
    .act(AgentStep(see: "the screen", point: point, act: act))
}

@Suite("Agent Desk")
@MainActor
struct AgentDeskTests {
    @Test func planActActFinishFlow() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad and write", todo: ["Open Notepad", "Write text"]))
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].id == "p")
        #expect(box.sent[0].result == "Started.")
        #expect(box.sent[0].picture == Data([1]))
        #expect(box.begins.count == 1)
        #expect(desk.job?.todo.map(\.state) == [.open, .open])

        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result == "Acted.\nList: 1 working now: Open Notepad, 2 open: Write text")
        #expect(box.sent[1].picture == Data([3]))
        #expect(desk.job?.todo.map(\.state) == [.working, .open])

        deskSend(desk, box, "a2", step(2, .type("hi", mark: nil, enter: false)))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Acted.\nList: 1 done, 2 working now: Write text")
        #expect(desk.job?.todo.map(\.state) == [.done, .working])

        deskSend(desk, box, "f", .finish(done: true, proof: "written", say: "Notepad has the text.", checks: ["Notepad is open", "hi is on the page"]))
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result == "The job is closed. Tell the owner in one short sentence. For a new wish, call plan first.")
        #expect(box.sent[3].when == "WHEN_IDLE")
        #expect(box.finishes.count == 1)
        #expect(box.finishes[0].say == "Notepad has the text." && box.finishes[0].done)
        #expect(desk.job == nil)
    }

    @Test func doneIsCheckedOnceMoreWithTheNewestPicture() async throws {
        let box = DeskBox()
        box.checksDone = true
        box.changeReply = AgentReply(text: "The screen now.", jpeg: Data([9]))
        var dead = true
        box.actReply = { _ in
            defer { dead = false }
            return dead ? AgentReply(text: "Clicked 4. Nothing changed.", jpeg: Data([3]), stuck: true) : AgentReply(text: "Acted.", jpeg: Data([4]))
        }
        let desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .show("Notes")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(1, .open("Notepad")))
        try await until { box.sent.count == 3 }

        let done = AgentCall.finish(done: true, proof: "it is open", say: "Notepad is open.", checks: ["Notepad is open"])
        deskSend(desk, box, "f1", done)
        try await until { box.sent.count == 4 }
        #expect(box.finishes.isEmpty)
        #expect(box.sent[3].picture == Data([9]))
        #expect(box.sent[3].result.contains("The screen now."))
        #expect(box.sent[3].result.contains("Not closed yet"))
        #expect(box.sent[3].result.contains("These steps changed nothing: "))

        deskSend(desk, box, "f2", done)
        try await until { box.sent.count == 5 }
        #expect(box.finishes.count == 1)
        #expect(desk.job == nil)
    }

    @Test func aFailedLastLookIsNoProofForDone() async throws {
        let box = DeskBox()
        box.checksDone = true
        box.changeReply = AgentReply(text: "I could not look.", stuck: true)
        let desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        let done = AgentCall.finish(done: true, proof: "it is open", say: "Notepad is open.", checks: ["Notepad is open"])
        deskSend(desk, box, "f1", done)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].picture == nil)
        #expect(!box.sent[2].result.contains("newest picture"))
        #expect(box.finishes.isEmpty)
        box.changeReply = AgentReply(text: "The stream is gone.", over: true)
        deskSend(desk, box, "f2", done)
        try await until { box.sent.count == 4 }
        #expect(box.finishes.isEmpty)
        #expect(desk.job == nil)
    }

    @Test func planWaitsForTheWordsAfterTheCall() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.wordWait = .milliseconds(400)
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await Task.sleep(for: .milliseconds(60))
        #expect(box.sent.isEmpty)
        #expect(box.begins.isEmpty)
        desk.ownerSpoke()
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].result == "Started.")
        #expect(box.begins.count == 1)
        #expect(desk.job != nil)
    }

    @Test func planWithoutWordsIsNotDone() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.wordWait = .milliseconds(60)
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].result == "Not done: the owner has not asked for anything new.")
        #expect(box.begins.isEmpty)
        #expect(desk.job == nil)
    }

    @Test func queuedActsRunInOrderOneAtATime() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let gate = DeskGate()
        box.onAct = { step, _ in
            if step.point == 1 { await gate.wait() }
            return AgentReply(text: "Reply \(step.point)", jpeg: Data([UInt8(step.point)]))
        }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Three", todo: ["One", "Two", "Three"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .wait(1)))
        try await until { gate.waiting }
        deskSend(desk, box, "a2", step(2, .wait(2)))
        deskSend(desk, box, "a3", step(3, .wait(3)))
        #expect(box.acts.map(\.point) == [1])
        gate.open()
        try await until { box.sent.count == 4 }
        #expect(box.sent.map(\.id) == ["p", "a1", "a2", "a3"])
        #expect(box.sent[1].result == "Reply 1\nList: 1 working now: One, 2 open: Two, 3 open: Three")
        #expect(box.sent[2].result == "Reply 2\nList: 1 done, 2 working now: Two, 3 open: Three")
        #expect(box.sent[3].result == "Reply 3\nList: 1 done, 2 done, 3 working now: Three")
        #expect(box.acts.map(\.point) == [1, 2, 3])
    }

    @Test func stuckStepStopsTheQueue() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let gate = DeskGate()
        box.onAct = { step, _ in
            if step.point == 1 {
                await gate.wait()
                return AgentReply(text: "Stuck.", jpeg: Data([7]), stuck: true)
            }
            return AgentReply(text: "Later.", jpeg: Data([8]))
        }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Three", todo: ["One", "Two", "Three"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .wait(1)))
        try await until { gate.waiting }
        deskSend(desk, box, "a2", step(2, .wait(2)))
        deskSend(desk, box, "a3", step(3, .wait(3)))
        gate.open()
        try await until { box.sent.count == 4 }
        #expect(box.sent[1].id == "a1")
        #expect(box.sent[1].result.hasPrefix("Stuck.\nList: "))
        for index in 2...3 {
            #expect(box.sent[index].result == "Not done: the step before it did not work. Look at the newest picture.")
            #expect(box.sent[index].picture == Data([7]))
            #expect(box.sent[index].when == "WHEN_IDLE")
        }
        #expect(box.acts.count == 1)
    }

    @Test func sameStuckActThreeTimesIsNotCarriedOut() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        box.actReply = { _ in AgentReply(text: "Did not work.", jpeg: Data([4]), stuck: true) }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Click Play", todo: ["Click Play"]))
        try await until { box.sent.count == 1 }
        let act: AgentDo = .click(mark: 5, double: false, right: false)
        deskSend(desk, box, "a1", step(1, act))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(1, act))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "a3", step(1, act))
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result == "Not done: this did not work twice. This is the same step again. Do it another way: click the field first, or open the menu.")
        #expect(box.sent[3].when == "WHEN_IDLE")
        #expect(box.acts.count == 2)
    }

    @Test func tooManyStepsAndNewWordsStartTheCountAgain() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Click", todo: ["Click"]))
        try await until { box.sent.count == 1 }
        for i in 1...Agent.steps {
            deskSend(desk, box, "a\(i)", step(1, .click(mark: i, double: false, right: false)))
            try await until { box.sent.count == 1 + i }
        }
        deskSend(desk, box, "over", step(1, .click(mark: 99, double: false, right: false)))
        try await until { box.sent.count == 2 + Agent.steps }
        #expect(box.sent[1 + Agent.steps].result == "Not done: that is a lot of steps. Finish, and tell the owner how far you got.")
        #expect(box.acts.count == Agent.steps)
        desk.ownerSpoke()
        deskSend(desk, box, "again", step(1, .click(mark: 100, double: false, right: false)))
        try await until { box.sent.count == 3 + Agent.steps }
        #expect(box.sent[2 + Agent.steps].result.hasPrefix("Acted.\nList: "))
        #expect(box.acts.count == Agent.steps + 1)
    }

    @Test func finishMissingTheSecondCheckAsksOnce() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Write a poem", todo: ["Open Notepad", "Write text"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "looks done", say: "Done.", checks: ["Notepad is open"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("Point 2 (Write text) has no check"))
        #expect(box.finishes.isEmpty)
        #expect(desk.job != nil)
        deskSend(desk, box, "f2", .finish(done: true, proof: "it shows", say: "Done."))
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result.contains("point 2 (Write text)") && box.finishes.isEmpty)
        deskSend(desk, box, "f3", .finish(done: true, proof: "it shows", say: "Done."))
        try await until { box.sent.count == 5 }
        #expect(box.sent[4].result == "The job is closed. Tell the owner in one short sentence. For a new wish, call plan first.")
        #expect(box.finishes.count == 1)
        #expect(desk.job == nil)
    }

    @Test func finishGivingUpIsAcceptedWithOpenPoints() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Write a poem", todo: ["Open Notepad", "Write text"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "f", .finish(done: false, proof: "", say: "I could not open Notepad."))
        try await until { box.sent.count == 2 }
        #expect(box.finishes.count == 1)
        #expect(box.finishes[0].done == false)
        #expect(box.finishes[0].say == "I could not open Notepad.")
        #expect(desk.job == nil)
    }

    @Test func finishIsSilentWhenTheVoiceAlreadySpoke() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        box.onFinish = { [weak box] _, _, _ in box?.desk?.voiceSpoke() }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "open", say: "Done.", checks: ["Notepad window"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "The job is closed. For a new wish, call plan first.")
        #expect(box.sent[2].when == "SILENT")
    }

    @Test func actWithoutAJobAsksForPlan() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        deskSend(desk, box, "a1", step(1))
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].result == "For a new wish, call plan first. It gives you the picture and the list.")
        #expect(box.acts.isEmpty)
    }

    /// A second wish where she acts at once: the job opens with the owner's words, nothing runs yet, and it can't be forgotten.
    @Test func actingAtOnceOpensTheJobAndRunsNothing() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerWords = { "Click the\nsearch box" }
        desk.ownerSpoke()
        deskSend(desk, box, "a1", step(1))
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].result.contains(AgentDesk.notYet))
        #expect(box.acts.isEmpty)
        #expect(desk.job?.todo.map(\.text) == ["Click the search box"])
        deskSend(desk, box, "f", .finish(done: true, proof: "Clicked", say: "It is clicked.", checks: ["clicked"]))
        try await until { box.sent.count == 2 }
        #expect(box.finishes.isEmpty && desk.job != nil)
        deskSend(desk, box, "a2", step(1))
        try await until { box.acts.count == 1 }
    }

    @Test func stoppedEndsTheJobAndWaitsForTheOwner() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 1 }
        desk.stopped()
        #expect(desk.job == nil)
        deskSend(desk, box, "a1", step(1))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result == "The owner stopped it. Wait for them.")
        desk.ownerSpoke()
        deskSend(desk, box, "a2", step(1))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "For a new wish, call plan first. It gives you the picture and the list.")
        #expect(box.acts.isEmpty)
    }

    @Test func cancelledRunningAndWaitingCalls() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let gate = DeskGate()
        box.onAct = { step, _ in
            if step.point == 1 { await gate.wait() }
            return AgentReply(text: "Reply \(step.point)", jpeg: Data([UInt8(step.point)]))
        }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Two", todo: ["One", "Two"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1))
        try await until { gate.waiting }
        deskSend(desk, box, "a3", step(2, .wait(3)))
        deskSend(desk, box, "a2", step(2, .wait(2)))
        desk.cancelled(["a1", "a3"])
        gate.open()
        try await until { box.sent.count == 2 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(box.sent.count == 2)
        #expect(box.sent[1].id == "a2")
        #expect(box.sent[1].result.hasPrefix("While the owner spoke"))
        #expect(box.sent[1].result.contains("Do not repeat"))
        #expect(box.sent[1].result.contains("Reply 1\nList: 1 working now: One, 2 open: Two\nReply 2\nList: 1 done, 2 working now: Two"))
        #expect(desk.job != nil)
        #expect(box.acts.map(\.point) == [1, 2])
    }

    @Test func idleEndsTheJobUnlessAStepRuns() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.idle = .milliseconds(60)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.finishes.count == 1 }
        #expect(box.finishes[0].say == "I stopped, since nothing more happened.")
        #expect(box.finishes[0].done == false)
        #expect(desk.job == nil)

        let box2 = DeskBox(), desk2 = makeDesk(box2)
        let gate = DeskGate()
        desk2.idle = .milliseconds(60)
        box2.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Done.", jpeg: Data([5]))
        }
        desk2.ownerSpoke()
        deskSend(desk2, box2, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box2.sent.count == 1 }
        deskSend(desk2, box2, "a1", step(1))
        try await until { gate.waiting }
        try await Task.sleep(for: .milliseconds(180))
        #expect(box2.finishes.isEmpty)
        #expect(desk2.job != nil)
        gate.open()
        try await until { box2.sent.count == 2 }
        try await until { box2.finishes.count == 1 }
        #expect(desk2.job == nil)
    }

    @Test func planAgainReplacesTheListAndKeepsStates() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p1", .plan(wish: "Set up", todo: ["A", "B", "C"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "p2", .plan(wish: "Set up more", todo: ["C", "A", "D"]))
        try await until { box.changes.count == 1 && box.sent.count == 3 }
        #expect(box.sent[2].id == "p2")
        #expect(box.sent[2].result == "List changed.")
        #expect(box.sent[2].picture == Data([2]))
        #expect(box.changes[0].todo.map(\.text) == ["C", "A", "D"])
        #expect(box.changes[0].todo.map(\.state) == [.open, .working, .open])
        #expect(desk.job?.todo.map(\.state) == [.open, .working, .open])
    }

    @Test func readErrorsAreAnsweredAndCountForNothing() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        box.readError = "Not done: the list was not readable."
        desk.call(id: "x", name: "plan", arguments: [:])
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].result == "Not done: the list was not readable.")
        #expect(box.begins.isEmpty)
        #expect(desk.job == nil)

        box.readError = nil
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 2 }
        box.readError = "Not done: those words did not make sense."
        desk.call(id: "bad", name: "act", arguments: [:])
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Not done: those words did not make sense.")
        #expect(box.acts.isEmpty)
        #expect(desk.job?.todo.map(\.state) == [.open])
    }

    @Test func overEndsTheJobAndAnswersWaitingCalls() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let gate = DeskGate()
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "The PC went away.", jpeg: Data([6]), over: true)
        }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Two", todo: ["One", "Two"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1))
        try await until { gate.waiting }
        deskSend(desk, box, "a2", step(2))
        gate.open()
        try await until { box.sent.count == 3 }
        #expect(box.sent[1].result == "The PC went away.")
        #expect(box.sent[2].result == "Not done: the step before it did not work. Look at the newest picture.")
        #expect(desk.job == nil)
    }

    private func started(_ box: DeskBox, _ todo: [String] = ["Write"]) async throws -> AgentDesk {
        let desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Write", todo: todo))
        try await until { box.sent.count == 1 }
        return desk
    }

    @Test func astraReviewSixPointsTwoLostAnswersAndOneFinish() async throws {
        let box = DeskBox(), todo = (1...6).map { "Write line \($0)" }
        let desk = try await started(box, todo)
        box.actReply = { AgentReply(text: "Wrote line \($0.point).", jpeg: Data([UInt8($0.point)])) }
        for point in 1...6 {
            let id = "a\(point)"
            let group = AgentStep(see: "Notes", point: point, act: .type("Line \(point)", mark: nil, enter: false), then: [.wait(0.1)])
            deskSend(desk, box, id, .act(group))
            try await until { box.sent.last?.id == id }
            if point == 2 || point == 6 { desk.cancelled([id]) }
            if point == 3 { #expect(box.sent.last?.result.contains("Wrote line 2.") == true) }
        }
        let finish = AgentCall.finish(done: true, proof: "Six lines", say: "Done.", checks: todo)
        deskSend(desk, box, "early", finish)
        try await until { box.sent.last?.id == "early" }
        #expect(box.finishes.isEmpty)
        #expect(box.sent.last?.picture == Data([6]))
        #expect(box.sent.last?.result.components(separatedBy: "Wrote line 6.").count == 2)
        deskSend(desk, box, "finish", finish)
        try await until { box.sent.last?.id == "finish" }
        #expect(box.acts.map(\.point) == Array(1...6))
        #expect(box.finishes.count == 1 && desk.job == nil)
    }

    @Test func astraReviewOneDeletionCannotProveAnother() async throws {
        let box = DeskBox(), desk = try await started(box, ["Delete Alpha.txt", "Delete Bravo.txt"])
        box.actReply = { _ in
            AgentReply(text: "Alpha.txt is in the Recycle Bin. \(AgentEyes.notice)\n31 text • Alpha.txt\n32 text • Bravo.txt", jpeg: Data([2]))
        }
        deskSend(desk, box, "a", step(1, .deleteFile(name: "Alpha.txt", folder: "Downloads")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Both gone", say: "Done.", checks: ["Alpha.txt gone", "Bravo.txt gone"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("number 32"))
        #expect(box.finishes.isEmpty)
    }

    @Test func astraReviewBinOrTypedWordsDoNotProveDeletion() async throws {
        for action in [AgentDo.emptyBin, .type("Report is in the Recycle Bin.", mark: nil, enter: false)] {
            let box = DeskBox(), desk = try await started(box, ["Delete Report"])
            let outcome = action == .emptyBin ? "The Recycle Bin is empty." : "Typed Report is in the Recycle Bin."
            box.actReply = { _ in AgentReply(text: "\(outcome) \(AgentEyes.notice)\n8 text Report", jpeg: Data([1])) }
            deskSend(desk, box, "a", step(1, action))
            try await until { box.sent.count == 2 }
            deskSend(desk, box, "f", .finish(done: true, proof: "Gone", say: "Done.", checks: ["Report gone"]))
            try await until { box.sent.count == 3 }
            #expect(box.sent[2].result.contains("number 8"))
            #expect(box.finishes.isEmpty)
        }
    }

    @Test func astraReviewProofCannotOutliveThePictureOrMatchPartOfAName() async throws {
        for undo in [true, false] {
            let box = DeskBox(), desk = try await started(box, ["Delete Report.txt"])
            let name = undo ? "Report.txt" : "OldReport.txt"
            box.actReply = { step in
                let result = step.point == 1 && step.act == .deleteFile(name: "Report.txt", folder: nil)
                    ? "\(name) is in the Recycle Bin." : "Pressed Undo."
                return AgentReply(text: "\(result) \(AgentEyes.notice)\n4 list Report.txt", jpeg: Data([4]))
            }
            deskSend(desk, box, "a", step(1, .deleteFile(name: "Report.txt", folder: nil)))
            try await until { box.sent.count == 2 }
            if undo {
                deskSend(desk, box, "undo", step(1, .press(KeyPress("ctrl+z")!, times: 1)))
                try await until { box.sent.count == 3 }
            }
            deskSend(desk, box, "f", .finish(done: true, proof: "Gone", say: "Done.", checks: ["Report.txt gone"]))
            try await until { box.sent.last?.id == "f" }
            #expect(box.sent.last?.result.contains("number 4") == true)
            #expect(box.finishes.isEmpty)
        }
    }

    @Test func astraReviewReorderingKeepsTriesWithTheirPoint() async throws {
        let todo = ["Open Notes", "Open Mail"]
        let box = DeskBox(), desk = try await started(box, todo)
        box.actReply = { _ in AgentReply(text: "Nothing changed.", jpeg: Data([4]), stuck: true) }
        for i in 1...6 {
            if i == 3 {
                deskSend(desk, box, "swap", .plan(wish: "Both", todo: todo.reversed()))
                try await until { box.sent.last?.id == "swap" }
            }
            deskSend(desk, box, "a\(i)", step(i < 3 ? 1 : 2, .hover(mark: i)))
            try await until { box.sent.last?.id == "a\(i)" }
            if i == 3 { #expect(box.sent.last?.result.contains("Three tries") == true) }
        }
        #expect(box.sent.last?.result.contains("Stop trying") == true)
        deskSend(desk, box, "back", .plan(wish: "Both", todo: todo))
        try await until { box.sent.last?.id == "back" }
        deskSend(desk, box, "blocked", step(1, .hover(mark: 7)))
        try await until { box.sent.last?.id == "blocked" }
        #expect(box.acts.count == 6)
        deskSend(desk, box, "other", step(2, .hover(mark: 8)))
        try await until { box.sent.last?.id == "other" }
        #expect(box.acts.count == 7 && box.acts.last?.point == 2)
    }

    @Test func theSameWordsAreNotTypedTwiceByMistake() async throws {
        let box = DeskBox(), desk = try await started(box)
        let eight = AgentDo.type("8", mark: nil, enter: true)
        deskSend(desk, box, "a", step(1, eight))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "b", step(1, eight))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1 && box.sent[2].result.hasPrefix("Not typed again") && box.sent[2].picture != nil)
        // Asked once more, it is meant.
        deskSend(desk, box, "c", step(1, eight))
        try await until { box.sent.count == 4 }
        #expect(box.acts.count == 2)
        // New words of the owner may ask for the same again.
        desk.ownerSpoke()
        deskSend(desk, box, "d", step(1, eight))
        try await until { box.sent.count == 5 }
        #expect(box.acts.count == 3)
    }

    @Test func finishAfterAStepThatDidNothingIsRefusedThenClosedUnconfirmed() async throws {
        let box = DeskBox(), desk = try await started(box)
        box.actReply = { _ in AgentReply(text: "Clicked.", jpeg: Data([3]), stuck: true) }
        deskSend(desk, box, "a", step(1))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "x", say: "Done.", checks: ["Text is there"])
        deskSend(desk, box, "f", finish)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.hasPrefix("Not finished: the last step changed nothing") && desk.job != nil)
        #expect(box.sent[2].result.contains("Point 1 (Write)") && box.sent[2].result.hasSuffix("Do not tell the owner it is done."))
        deskSend(desk, box, "g", finish)
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result.hasPrefix("Not finished: the last step changed nothing") && desk.job != nil)
        deskSend(desk, box, "h", finish)
        try await until { box.sent.count == 5 }
        #expect(box.sent[4].result.hasPrefix("Closed, but the app could not confirm: point 1 (Write)."))
        #expect(desk.job == nil && box.finishes.count == 1 && box.finishes[0].done == false)
    }

    @Test func aSilentVoiceIsRemindedOfAnOpenJob() async throws {
        let box = DeskBox(), desk = try await started(box, ["Open Notepad", "Write"])
        desk.hush = .milliseconds(10)
        desk.ownerQuiet = .zero
        var told: [String] = []
        desk.remind = { told.append($0) }
        deskSend(desk, box, "a", step(1))
        try await until { box.sent.count == 2 }
        desk.turnDone()
        try await until { told.count == 1 }
        #expect(told[0].contains("Not worked on yet: point 2 (Write)"))
        // A question to the owner waits for the owner.
        desk.voiceSpoke("Which one do you want?")
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(30))
        #expect(told.count == 1)
        desk.voiceSpoke(" Fine.")
        desk.turnDone()
        try await until { told.count == 2 }
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(30))
        #expect(told.count == 2)
        desk.stopped()
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(30))
        #expect(told.count == 2)
    }

    @Test func cancellationsBeforeTheStartDoNotChangeTheJob() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let plan = AgentCall.plan(wish: "Write", todo: ["Open", "Write"])
        deskSend(desk, box, "early", plan)
        desk.cancelled(["early"])
        desk.ownerSpoke()
        deskSend(desk, box, "start", plan)
        desk.cancelled(["start"])
        deskSend(desk, box, "p", plan)
        try await until { box.sent.count == 1 }
        #expect(box.begins.count == 1 && box.changes.isEmpty)
        deskSend(desk, box, "act", step(1, .open("Editor")))
        desk.cancelled(["act"])
        deskSend(desk, box, "change", .plan(wish: "Change", todo: ["Close"]))
        deskSend(desk, box, "finish", .finish(done: false, proof: "", say: "Bye."))
        desk.cancelled(["change", "finish"])
        deskSend(desk, box, "next", step(2))
        try await until { box.sent.count == 2 }
        #expect(box.sent.map(\.id) == ["p", "next"])
        #expect(box.acts.map(\.point) == [2])
        #expect(box.finishes.isEmpty && box.changes.isEmpty)
        #expect(desk.job?.todo.map(\.state) == [.open, .working])
    }

    @Test func queuedPlacesAndNotesBelongToThePictureTheyCameFrom() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Go", todo: ["Next"]))
        try await until { box.sent.count == 1 }
        let actions: [AgentDo] = [
            .point(AgentPoint(x: 400, y: 500, target: "Next")),
            .point(AgentPoint(x: 400, y: 500, picture: 2, target: "Next")),
            .lookClose(x: nil, y: nil, mark: 3), .lookClose(x: 400, y: 500, mark: nil),
            .teach([AgentNote(mark: 3, words: "Click here")]), .draw("[]", mark: 3)
        ]
        deskSend(desk, box, "open", step(1, .open("Notes")))
        for (i, action) in actions.enumerated() {
            deskSend(desk, box, "old\(i)", step(1, action))
        }
        try await until { box.sent.count == actions.count + 2 }
        #expect(box.acts.map(\.act) == [.open("Notes")])
        #expect(box.sent.dropFirst(2).allSatisfy { $0.result.contains("Those numbers may have changed") })
        deskSend(desk, box, "fresh", step(1, actions[0]))
        try await until { box.sent.last?.id == "fresh" }
        #expect(box.acts.last?.act == actions[0])
    }

    @Test func lostPlansAndNumberedActionsNeedTheNewestPicture() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let gate = DeskGate()
        box.onBegin = { _ in
            await gate.wait()
            return AgentReply(text: "Start. 7 button Next", jpeg: Data([7]))
        }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Go", todo: ["Next"]))
        try await until { gate.waiting }
        desk.cancelled(["p"])
        let numbered: [AgentDo] = [.click(mark: 7, double: false, right: false), .drag(from: 2, to: 3),
                                   .scroll(down: true, pages: 1, mark: 2), .type("Hi", mark: 3, enter: false),
                                   .hover(mark: 8), .slide(mark: 5, percent: 60)]
        for (i, action) in numbered.enumerated() {
            deskSend(desk, box, "stale\(i)", step(1, action))
        }
        gate.open()
        try await until { box.sent.count == numbered.count }
        #expect(box.acts.isEmpty)
        #expect(box.sent[0].result.contains("Start. 7 button Next"))
        #expect(box.sent.allSatisfy { $0.picture == Data([7]) && $0.result.contains("step again") })
        deskSend(desk, box, "fresh", step(1, numbered[0]))
        try await until { box.sent.last?.id == "fresh" }
        #expect(box.acts.map(\.act) == [numbered[0]])
        deskSend(desk, box, "change", .plan(wish: "Back", todo: ["Return"]))
        try await until { box.sent.last?.id == "change" }
        desk.cancelled(["change"])
        deskSend(desk, box, "retry", step(1, .hover(mark: 6)))
        try await until { box.sent.last?.id == "retry" }
        #expect(box.sent.last?.picture == Data([2]))
        #expect(box.sent.last?.result.contains("List changed.") == true)
        #expect(box.acts.count == 1 && desk.job?.wish == "Back")
    }

    @Test func twoCutOffsAndALostRecoveryKeepTheResultsInOrder() async throws {
        let box = DeskBox(), desk = try await started(box, ["First", "Second"])
        let first = DeskGate(), second = DeskGate()
        box.onAct = { step, _ in
            await (step.point == 1 ? first : second).wait()
            return AgentReply(text: step.point == 1 ? "Closed." : "Typed. 4 link Home", jpeg: Data([UInt8(step.point)]))
        }
        deskSend(desk, box, "a", step(1, .close("Notes")))
        try await until { first.waiting }
        desk.cancelled(["a"])
        deskSend(desk, box, "b", step(2, .type("hi", mark: nil, enter: false)))
        first.open()
        try await until { second.waiting }
        desk.cancelled(["b"])
        let click = step(1, .click(mark: 4, double: false, right: true))
        deskSend(desk, box, "c", click)
        second.open()
        try await until { box.sent.count == 2 }
        desk.cancelled(["c", "b"])
        deskSend(desk, box, "d", click)
        try await until { box.sent.count == 3 }
        for sent in box.sent.dropFirst() {
            let lines = sent.result.components(separatedBy: "\n")
            #expect(lines.filter { $0 == "Closed." || $0 == "Typed. 4 link Home" } == ["Closed.", "Typed. 4 link Home"])
            #expect(sent.picture == Data([2]))
        }
        #expect(box.acts.count == 2)
        box.onAct = nil
        deskSend(desk, box, "e", click)
        try await until { box.sent.count == 4 }
        #expect(box.acts.count == 3)
        #expect(!box.sent[3].result.contains("Closed."))
    }

    @Test func lateCancelProtectsAgainstExactlyOneRepeat() async throws {
        for action in [AgentDo.close("Notes"), .type("8", mark: nil, enter: false), .click(mark: 1, double: false, right: false)] {
            let box = DeskBox(), desk = try await started(box)
            deskSend(desk, box, "a", step(1, action))
            try await until { box.sent.count == 2 }
            desk.cancelled(["a"])
            desk.ownerSpoke()
            deskSend(desk, box, "b", .act(AgentStep(see: "different words", point: 1, act: action)))
            try await until { box.sent.count == 3 }
            #expect(box.acts.count == 1)
            #expect(box.sent[2].result.contains("already worked") && box.sent[2].result.contains("Acted."))
            deskSend(desk, box, "c", step(1, action))
            try await until { box.sent.count == 4 }
            #expect(box.acts.count == 2)
        }
    }

    @Test func aLostFailureIsReportedButCanBeTriedAgain() async throws {
        let box = DeskBox(), desk = try await started(box)
        let action = step(1, .open("Notes"))
        box.actReply = { _ in AgentReply(text: "Did not open.", jpeg: Data([8]), stuck: true) }
        deskSend(desk, box, "a", action)
        try await until { box.sent.count == 2 }
        desk.cancelled(["a"])
        box.actReply = { _ in AgentReply(text: "Now open.", jpeg: Data([9])) }
        deskSend(desk, box, "b", action)
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 2)
        #expect(box.sent[2].result.contains("Did not open.") && box.sent[2].result.contains("Now open."))
        #expect(box.sent[2].picture == Data([9]))
    }

    @Test func cancellingFinishDoesNotReviveTheJob() async throws {
        let box = DeskBox(), desk = try await started(box)
        let gate = DeskGate()
        box.onFinish = { _, _, _ in await gate.wait() }
        deskSend(desk, box, "f", .finish(done: false, proof: "", say: "I stopped."))
        try await until { gate.waiting }
        desk.cancelled(["f"])
        desk.ownerSpoke()
        deskSend(desk, box, "queued", step(1))
        gate.open()
        try await until { desk.job == nil }
        deskSend(desk, box, "late", step(1))
        #expect(box.sent.map(\.id) == ["p", "queued", "late"])
        #expect(box.sent.dropFirst().allSatisfy { $0.result.contains("new wish") && $0.result.contains("plan") })
        #expect(box.finishes.count == 1 && box.acts.isEmpty)
        deskSend(desk, box, "new", .plan(wish: "New", todo: ["Read"]))
        try await until { box.sent.count == 4 }
        #expect(box.begins.count == 2 && desk.job?.wish == "New")
    }

    @Test func approvalAnswersEarlyAndHoldsEveryCall() async throws {
        for bySpeech in [false, true] {
            let box = DeskBox(), desk = try await started(box)
            let gate = DeskGate()
            var told: [String] = []
            desk.remind = { told.append($0) }
            box.onAct = { [weak desk] _, _ in
                let answered = desk?.asking("Close Notes", why: "Unsaved changes may be lost.", bySpeech: bySpeech)
                #expect(answered == true)
                await gate.wait()
                return AgentReply(text: "Closed Notes.", jpeg: Data([6]))
            }
            #expect(!desk.asking("Idle", why: ""))
            deskSend(desk, box, "act", step(1, .close("Notes")))
            try await until { gate.waiting }
            try #require(box.sent.count == 2)
            let early = box.sent[1]
            #expect(early.id == "act" && early.result.contains("Close Notes") && early.result.contains("Unsaved"))
            if bySpeech {
                #expect(early.result.contains("aloud in one short question") && early.result.contains("stay silent"))
                #expect(early.result.contains("call nothing") && early.result.contains("app hears"))
                #expect(early.result.contains("cannot approve"))
            } else {
                #expect(early.result.contains("Go ahead") && early.result.contains("one sentence"))
                #expect(early.result.contains("call act with do wait"))
            }
            desk.voiceSpoke("Yes, go ahead")
            desk.ownerSpoke()
            deskSend(desk, box, "wait", step(1))
            deskSend(desk, box, "cancel", step(1, .open("Other")))
            deskSend(desk, box, "newPlan", .plan(wish: "Changed", todo: ["Change"]))
            deskSend(desk, box, "f", .finish(done: false, proof: "", say: "Stop"))
            desk.call(id: "bad", name: "act", arguments: [:])
            desk.cancelled(["cancel"])
            desk.turnDone()
            #expect(box.sent.count == 2 && told.isEmpty && gate.waiting)
            gate.open()
            try await until { box.sent.count == 6 }
            #expect(box.sent.dropFirst(2).map(\.id) == ["wait", "newPlan", "f", "bad"])
            #expect(box.sent.dropFirst(2).allSatisfy { $0.picture == Data([6]) && $0.result.contains("Closed Notes.") })
            #expect(box.acts.count == 1 && box.changes.isEmpty && box.finishes.isEmpty && told.isEmpty)
        }
    }

    @Test func aNoIsLeftOutWithoutRetryOrEndingTheJob() async throws {
        for bySpeech in [true, false] {
            let box = DeskBox(), desk = try await started(box, ["Close", "Write text"])
            let gate = DeskGate()
            var told: [String] = []
            desk.remind = { told.append($0) }
            box.onAct = { [weak desk] _, _ in
                #expect(desk?.asking("Close", why: "Work might be lost.", bySpeech: bySpeech) == true)
                await gate.wait()
                return AgentReply(text: "The owner said no. 8 button Close. Do not try this another way. Tell the owner.",
                                  jpeg: Data([8]), stuck: true)
            }
            deskSend(desk, box, "close", step(1, .close("Notes")))
            try await until { gate.waiting }
            if !bySpeech { deskSend(desk, box, "held", step(1)) }
            gate.open()
            try await until { told.count == 1 || box.sent.count == 3 }
            #expect(desk.job != nil && box.acts.count == 1)
            #expect(bySpeech ? box.sent.count == 2 : told.isEmpty)
            let result = bySpeech ? told[0] : box.sent[2].result
            #expect(result.contains("left out") && result.contains("rest of the list"))
            #expect(result.contains("Do not try it another way") && !result.contains("did not work"))
            deskSend(desk, box, "f", .finish(done: true, proof: "Visible.", say: "I left it open.", checks: ["Left open", "Text visible"]))
            try await until { box.sent.last?.id == "f" }
            #expect(box.sent.last?.result.contains("point 2 (Write text)") == true)
            #expect(box.finishes.isEmpty && desk.job != nil)
            deskSend(desk, box, "f2", .finish(done: true, proof: "Visible.", say: "I left it open.", checks: ["Left open", "Text visible"]))
            try await until { box.finishes.count == 1 && desk.job == nil }
            #expect(box.finishes[0].done == true)
        }
    }

    @Test func approvalWithoutAHeldCallTellsOnceAndProtectsTheUnseenNumbers() async throws {
        let box = DeskBox(), desk = try await started(box)
        let gate = DeskGate()
        var told: [String] = []
        desk.remind = { told.append($0) }
        box.onAct = { [weak desk] _, _ in
            #expect(desk?.asking("Send", why: "It goes to Pat.") == true)
            await gate.wait()
            return AgentReply(text: "Sent. \(AgentEyes.notice)\n3 link Mail", jpeg: Data([7]))
        }
        deskSend(desk, box, "a", step(1, .open("Mail")))
        try await until { gate.waiting }
        deskSend(desk, box, "w", step(1))
        desk.cancelled(["w", "a"])
        gate.open()
        try await until { told.count == 1 }
        #expect(told[0].contains("Sent.") && box.sent.map(\.id) == ["p", "a"])
        deskSend(desk, box, "b", step(1, .hover(mark: 3)))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1 && told.count == 1)
        #expect(box.sent[2].picture == Data([7]) && box.sent[2].result.contains("3 link Mail"))
        #expect(!box.sent[2].result.contains("Sent."))
    }

    @Test func cancelledApprovalCannotAnswerAndStopWinsOverALateResult() async throws {
        for held in [true, false] {
            let box = DeskBox(), desk = try await started(box)
            let gate = DeskGate()
            var told: [String] = []
            desk.remind = { told.append($0) }
            box.onAct = { _, _ in
                await gate.wait()
                return AgentReply(text: "Late.", over: true)
            }
            deskSend(desk, box, "a", step(1))
            try await until { gate.waiting }
            if held { desk.cancelled(["a"]) }
            let answered = desk.asking("Close", why: "Unsaved changes")
            #expect(answered == !held)
            if held { deskSend(desk, box, "b", step(1)) }
            desk.stopped("Stopped here.")
            desk.stopped()
            gate.open()
            desk.ownerSpoke()
            deskSend(desk, box, "new", .plan(wish: "Next", todo: ["Go"]))
            try await until { box.sent.last?.id == "new" }
            #expect(box.sent.map(\.id) == ["p", held ? "b" : "a", "new"])
            let stops = (told + box.sent.map(\.result)).filter { $0.contains("Stopped here.") }
            #expect(stops.count == 1 && told.count == (held ? 0 : 1))
            #expect(desk.job?.wish == "Next")
        }
    }

    @Test func aScreenQuestionCanFinishWithoutAnyActions() async throws {
        let box = DeskBox(), desk = try await started(box, ["What is open?", "What time is it?"])
        deskSend(desk, box, "f", .finish(done: true, proof: "Screen", say: "Notes at noon.", checks: ["Notes window", "12:00 in the bar"]))
        try await until { box.sent.count == 2 }
        #expect(box.finishes.count == 1 && box.acts.isEmpty && desk.job == nil)
        deskSend(desk, box, "late", step(1))
        #expect(box.sent.suffix(2).allSatisfy { $0.result.contains("new wish") && $0.result.contains("plan") })
    }

    @Test func queuedFinishesWarnOnceForEachReasonThenClose() async throws {
        let box = DeskBox(), desk = try await started(box, ["Write", "Read", "Close"])
        box.actReply = { _ in AgentReply(text: "Unchanged.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a", step(1))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "It shows.", say: "Done.", checks: ["Here", " \n ", ""])
        deskSend(desk, box, "one", finish)
        deskSend(desk, box, "two", finish)
        deskSend(desk, box, "three", finish)
        deskSend(desk, box, "four", finish)
        deskSend(desk, box, "five", step(1))
        try await until({ box.sent.count == 7 }, timeout: .seconds(1))
        #expect(box.sent[2].result.contains("Point 2 (Read)"))
        #expect(box.sent[3].result.contains("last step changed nothing"))
        #expect(box.sent[4].result.contains("last step changed nothing") && box.sent[4].result.hasSuffix("Do not tell the owner it is done."))
        #expect(box.sent[5].result.hasPrefix("Closed, but the app could not confirm: point 1 (Write)"))
        #expect(box.sent[6].result.contains("new wish"))
        #expect(box.acts.count == 1 && box.finishes.count == 1 && box.finishes[0].done == false)
    }

    @Test func stepLimitCountsTheWholeGroupBeforeItRuns() async throws {
        let box = DeskBox(), desk = try await started(box)
        let right = AgentDo.press(KeyPress("right")!, times: 1)
        let six = AgentCall.act(AgentStep(see: "Ready", point: 1, act: right, then: Array(repeating: right, count: 5)))
        for i in 0..<(Agent.steps / 6) { deskSend(desk, box, "\(i)", six) }
        deskSend(desk, box, "over", six)
        deskSend(desk, box, "fits", step(1))
        try await until { box.sent.last?.id == "fits" }
        #expect(box.sent.dropLast().last?.result.contains("lot of steps") == true)
        #expect(box.acts.count == Agent.steps / 6 + 1)
        desk.ownerSpoke()
        deskSend(desk, box, "new", six)
        try await until { box.sent.last?.id == "new" }
        #expect(box.acts.last?.then.count == 5)
    }

    @Test func repeatsCompareEveryActionIncludingTypingInsideAGroup() async throws {
        let box = DeskBox(), desk = try await started(box)
        let eight = AgentDo.type("8", mark: nil, enter: false)
        let twice = AgentCall.act(AgentStep(see: "Empty", point: 1, act: eight, then: [eight]))
        let other = AgentCall.act(AgentStep(see: "Text", point: 1, act: eight, then: [.wait(1)]))
        deskSend(desk, box, "a", twice)
        deskSend(desk, box, "b", other)
        deskSend(desk, box, "c", other)
        try await until { box.sent.count == 4 }
        #expect(box.acts.map(\.then) == [[eight], [.wait(1)]])
        #expect(box.sent[3].result.contains("Not typed again"))
        desk.cancelled(["b"])
        deskSend(desk, box, "d", twice)
        try await until { box.sent.count == 5 }
        #expect(box.acts.count == 3)
        box.actReply = { _ in AgentReply(text: "Stuck.", stuck: true) }
        for (index, group) in [other, other, twice, twice, twice].enumerated() {
            deskSend(desk, box, "x\(index)", group)
            try await until { box.sent.count == index + 6 }
        }
        #expect(box.acts.count == 7)
        #expect(box.sent.last?.result.contains("did not work twice") == true)
    }

    @Test func aRewordedPlanKeepsProgressOnlyOnceAndSkipsNoPoint() async throws {
        let box = DeskBox(), desk = try await started(box, ["Open Notepad", "Type the note", "Close tab 2"])
        for i in [1, 3] { deskSend(desk, box, "\(i)", step(i)) }
        let todo = ["Close tab 3", "Open Notepad again", "Type note", "CLOSE tab 2.", "Please open the Notepad!"]
        deskSend(desk, box, "change", .plan(wish: "Edit", todo: todo))
        try await until { box.sent.count == 4 }
        #expect(desk.job?.todo.map(\.state) == [.open, .open, .open, .working, .done])
    }

    @Test func requestsAndRecentOwnerSpeechKeepTheDeskQuiet() async throws {
        let box = DeskBox(), desk = try await started(box)
        desk.hush = .milliseconds(5)
        desk.ownerQuiet = .zero
        var told: [String] = []
        desk.remind = { told.append($0) }
        for line in ["Which one？", "Please click Go ahead.", "Tell me when you're ready.", "Can you sign in", "I need your help.", "Are you ready", "Sag mir bitte Bescheid."] {
            for word in line.split(separator: " ") { desk.voiceSpoke("\(word) ") }
            desk.turnDone()
            try await Task.sleep(for: .milliseconds(15))
            #expect(told.isEmpty)
        }
        desk.voiceSpoke("Here we go.")
        desk.turnDone()
        desk.ownerQuiet = .seconds(1)
        desk.ownerSpoke()
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(15))
        #expect(told.isEmpty)
        desk.ownerQuiet = .zero
        desk.turnDone()
        try await until({ told.count == 1 }, timeout: .seconds(1))
    }

    @Test func noNudgeDuringACallOrApprovalAndOnlyOneToFinish() async throws {
        let box = DeskBox(), desk = try await started(box)
        let gate = DeskGate()
        var told: [String] = []
        desk.remind = { told.append($0) }
        desk.ownerQuiet = .zero
        desk.hush = .milliseconds(5)
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Approved.", jpeg: Data([5]))
        }
        desk.turnDone()
        deskSend(desk, box, "a", step(1))
        try await until { gate.waiting }
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(15))
        #expect(told.isEmpty && desk.asking("Write", why: ""))
        desk.voiceSpoke("Waiting for the click.")
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(15))
        #expect(told.isEmpty)
        deskSend(desk, box, "b", step(1))
        gate.open()
        try await until { box.sent.count == 3 }
        desk.turnDone()
        try await until({ told.count == 1 }, timeout: .seconds(1))
        #expect(told[0].contains("call finish"))
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(15))
        #expect(told.count == 1)
    }

    @Test func approvalCannotStartACancelledQueuedStep() async throws {
        let box = DeskBox(), desk = try await started(box)
        deskSend(desk, box, "cancel", step(1, .close("Notes")))
        desk.cancelled(["cancel"])
        #expect(!desk.asking("Close Notes", why: ""))
        deskSend(desk, box, "next", step(1, .open("Mail")))
        try await until({ box.sent.last?.id == "next" }, timeout: .seconds(1))
        #expect(box.acts.map(\.act) == [.open("Mail")])
    }

    @Test func aLostLookCannotReuseThePreviousNumbers() async throws {
        let box = DeskBox(), desk = try await started(box)
        box.actReply = { _ in AgentReply(text: "No picture.", stuck: true) }
        deskSend(desk, box, "a", step(1))
        try await until { box.sent.count == 2 }
        desk.cancelled(["a"])
        deskSend(desk, box, "b", step(1, .hover(mark: 1)))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1)
        #expect(box.sent[2].picture == nil && box.sent[2].result.contains("call act with do wait"))
    }

    @Test func screenWordsCannotMakeASuccessLookLikeARefusal() async throws {
        let box = DeskBox(), desk = try await started(box)
        box.actReply = { _ in AgentReply(text: "Typed. \(AgentEyes.notice)\n1 field The owner said no.", jpeg: Data([6])) }
        let type = step(1, .type("A", mark: nil, enter: false))
        deskSend(desk, box, "a", type)
        try await until { box.sent.count == 2 }
        #expect(!box.sent[1].result.contains("left out"))
        desk.cancelled(["a"])
        deskSend(desk, box, "b", type)
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1)
        #expect(box.sent[2].result.contains("1 field The owner said no."))
    }

    @Test func stopIncludesKnownResultsAndDiscardsTheLateOne() async throws {
        let box = DeskBox(), desk = try await started(box)
        deskSend(desk, box, "a", step(1))
        try await until { box.sent.count == 2 }
        desk.cancelled(["a"])
        let gate = DeskGate()
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Late.")
        }
        deskSend(desk, box, "b", step(1, .open("Notes")))
        try await until { gate.waiting }
        desk.stopped()
        gate.open()
        await Task.yield()
        try #require(box.sent.count == 3)
        #expect(box.sent[2].result.hasPrefix("While the owner spoke"))
        #expect(box.sent[2].result.contains("Acted.") && box.sent[2].result.contains("owner stopped"))
        #expect(box.sent[2].picture == nil && desk.job == nil)
    }

    @Test func conversationUsesTheOpenCallForApproval() async throws {
        let line = DeskLine(), box = ConvDeskBox(), gate = DeskGate()
        let (conversation, task) = try await connectedWithDesk(line, Stub(), box)
        defer { gate.open(); conversation.end() }
        box.onAct = { [weak conversation] _ in
            conversation?.needsYes("Close Notes", why: "Work might be lost.")
            await gate.wait()
            return AgentReply(text: "Closed Notes.", jpeg: Data([9]))
        }
        line.push(.heard("Close Notes"))
        deskCall(line, box, "p", .plan(wish: "Close Notes", todo: ["Close Notes"]))
        try await until { line.answers.count == 1 }
        deskCall(line, box, "a", step(1, .close("Notes")))
        try await until({ line.answers.count == 2 || !line.told.isEmpty }, timeout: .seconds(1))
        try #require(line.told.isEmpty && line.answers.last?.id == "a")
        #expect(line.answers[1].result.contains("Go ahead"))
        deskCall(line, box, "w", step(1))
        line.push(.said("I am waiting."))
        try await until { conversation.said == "I am waiting." }
        #expect(gate.waiting && line.answers.count == 2)
        gate.open()
        try await until { line.answers.count == 3 }
        #expect(line.answers[2].id == "w" && line.answers[2].picture == Data([9]))
        #expect(box.acts.count == 1 && line.told.isEmpty)
        conversation.end()
        await task.value
    }

    @Test func theOwnersWordsOfTheWholeJobAreKept() async throws {
        let line = DeskLine(), box = ConvDeskBox()
        let (conversation, task) = try await connectedWithDesk(line, Stub(), box)
        line.push(.heard("How are you?"))
        line.push(.said("Fine."))
        line.push(.turnDone)
        line.push(.heard("Fill in the form "))
        line.push(.heard("and submit it"))
        try await until { conversation.requestWords == "Fill in the form and submit it" }
        deskCall(line, box, "p", .plan(wish: "Fill in the form", todo: ["Fill it in"]))
        try await until { line.answers.count == 1 }
        line.push(.said("What is your number?"))
        line.push(.turnDone)
        line.push(.heard("12345"))
        try await until { conversation.requestWords == "Fill in the form and submit it\n12345" }
        conversation.end()
        await task.value
    }

    @Test func seededCallsAreAnsweredOnceAndNeverAfterTheEnd() async throws {
        for seed: UInt64 in [7, 1123, 20261227, 98131] {
            var state = seed
            func draw(_ count: Int) -> Int {
                state = state &* 6364136223846793005 &+ 1
                return Int(state >> 32) % count
            }
            for round in 0..<24 {
                let box = DeskBox(), desk = makeDesk(box), gate = DeskGate()
                var expected: Set<String> = []
                var ids: [String] = []
                var notices: [String] = []
                var returned = false
                let outcome = draw(5)
                box.onAct = { [weak box] _, _ in
                    box?.onAct = nil
                    await gate.wait()
                    returned = true
                    return AgentReply(text: outcome == 0 ? "The owner said no." : "Result.",
                                      jpeg: Data([4]), stuck: outcome < 2, over: outcome == 2)
                }
                desk.ownerQuiet = .zero
                desk.hush = .zero
                desk.remind = { [weak box] message in
                    let answered = Set(box?.sent.map(\.id) ?? [])
                    #expect(expected.isSubset(of: answered), "Reminder during a call, seed \(seed), round \(round)")
                    notices.append(message)
                }
                let plan = AgentCall.plan(wish: "Write", todo: ["Read", "Write"])
                let finish = AgentCall.finish(done: false, proof: "", say: "Stopped.")
                func issue(_ call: AgentCall) {
                    let id = "\(ids.count)"
                    ids.append(id)
                    expected.insert(id)
                    deskSend(desk, box, id, call)
                }
                func cancel(_ id: String) {
                    if !box.sent.contains(where: { $0.id == id }) { expected.remove(id) }
                    desk.cancelled([id])
                }
                func settle(_ condition: () -> Bool) async throws {
                    let deadline = ContinuousClock.now + .seconds(1)
                    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
                    try #require(condition(), "Seed \(seed), round \(round)")
                }
                if draw(2) == 0 { issue(plan); cancel("0") }
                if draw(2) == 0 { desk.ownerSpoke() }
                issue(plan)
                let planID = ids.last
                desk.ownerSpoke()
                try await settle { box.sent.last?.id == planID }
                issue(step(1, .open("Notes")))
                try await settle { gate.waiting }

                var stopped = false
                for _ in 0..<(6 + draw(14)) {
                    switch draw(15) {
                    case 0, 1, 2: issue(step(2, .wait(1)))
                    case 3: issue(step(1, .type("Hello", mark: nil, enter: false)))
                    case 4: issue(plan)
                    case 5: issue(finish)
                    case 6: issue(.finish(done: true, proof: "Visible", say: "Done."))
                    case 7, 8: cancel(ids[draw(ids.count)])
                    case 9, 10: _ = desk.asking("Send it", why: "It goes to Sam.", bySpeech: draw(2) == 0)
                    case 11: desk.ownerSpoke()
                    case 12: desk.voiceSpoke("Yes."); desk.turnDone()
                    case 13: gate.open()
                    default:
                        desk.stopped("Owner stopped.")
                        stopped = true
                    }
                    if stopped { break }
                    if draw(3) == 0 { await Task.yield() }
                    if desk.job == nil { break }
                }
                let atEnd = (box.sent.count, notices.count)
                let ended = desk.job == nil
                gate.open()
                try await settle { returned && box.sent.count >= expected.count }
                if ended { #expect(box.sent.count == atEnd.0 && notices.count == atEnd.1) }
                if desk.job != nil {
                    issue(finish)
                    try await settle { desk.job == nil }
                }
                let finalCount = box.sent.count
                let finalNotices = notices.count
                desk.turnDone()
                for _ in 0..<3 { await Task.yield() }
                let sent = box.sent.map(\.id)
                #expect(Set(sent) == expected, "Seed \(seed), round \(round)")
                #expect(sent.count == expected.count, "Seed \(seed), round \(round)")
                #expect(sent.count == finalCount && notices.count == finalNotices)
                #expect(box.finishes.count <= 1 && desk.job == nil)
            }
        }
    }

    /// Stop in the middle must not leave any open call.
    @Test func stopAnswersEveryOpenCallOnce() async throws {
        let box = DeskBox(), desk = try await started(box, ["One", "Two"])
        let gate = DeskGate()
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Late.")
        }
        deskSend(desk, box, "a", step(1))
        deskSend(desk, box, "b", step(2))
        try await until { gate.waiting }
        desk.stopped("You took the mouse, so I stopped.")
        #expect(box.sent.dropFirst().map(\.id) == ["a", "b"])
        #expect(box.sent.last?.result == "You took the mouse, so I stopped. Wait for the owner.")
        gate.open()
        try await Task.sleep(for: .milliseconds(60))
        #expect(box.sent.count == 3 && desk.job == nil)
    }

    // MARK: Faults from real sessions

    @Test func finishBeforeTheStepResultIsNotAFinish() async throws {
        let box = DeskBox(), desk = try await started(box, ["Delete the Vega file"])
        let gate = DeskGate()
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "The file is still there.", jpeg: Data([9]), stuck: true)
        }
        deskSend(desk, box, "a", step(1, .click(mark: 31, double: false, right: false)))
        try await until { gate.waiting }
        deskSend(desk, box, "f", .finish(done: true, proof: "The file is no longer visible", say: "I have deleted the Vega file.", checks: ["Vega file is removed from Downloads folder"]))
        try await Task.sleep(for: .milliseconds(30))
        gate.open()
        try await until { box.sent.count == 3 }
        #expect(box.sent.map(\.id) == ["p", "a", "f"])
        #expect(box.sent[2].result.hasPrefix("Not finished: you called finish before the step had run. This is what it really did:"))
        #expect(box.sent[2].result.contains("The file is still there."))
        #expect(box.sent[2].picture == Data([9]))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func finishWhileAQuestionToTheOwnerIsOpenIsNotAFinish() async throws {
        let box = DeskBox(), desk = try await started(box, ["Delete the Vega file"])
        let gate = DeskGate()
        box.onAct = { [weak desk] _, _ in
            #expect(desk?.asking("Delete Vega", why: "This removes the file.") == true)
            await gate.wait()
            return AgentReply(text: "Deleted Vega.", jpeg: Data([8]))
        }
        deskSend(desk, box, "a", step(1, .click(mark: 31, double: false, right: false)))
        try await until { gate.waiting && box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "gone", say: "Deleted.", checks: ["Vega is removed"]))
        try await Task.sleep(for: .milliseconds(30))
        gate.open()
        try await until { box.sent.count == 3 }
        #expect(box.sent.map(\.id) == ["p", "a", "f"])
        #expect(box.sent[2].result.hasPrefix("Not finished: you called finish before the step had run. This is what it really did:"))
        #expect(box.sent[2].result.contains("Deleted Vega."))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func finishFromAnOlderPictureIsNotAFinish() async throws {
        let box = DeskBox(), desk = try await started(box, ["Read"])
        let gate = DeskGate()
        box.onChange = { _ in
            await gate.wait()
            return AgentReply(text: "List changed.", jpeg: Data([2]))
        }
        deskSend(desk, box, "p2", .plan(wish: "Read more", todo: ["Read more"]))
        try await until { gate.waiting }
        deskSend(desk, box, "f", .finish(done: true, proof: "it shows", say: "Done.", checks: ["Read"]))
        gate.open()
        try await until { box.sent.count == 3 }
        #expect(box.sent.map(\.id) == ["p", "p2", "f"])
        let answer = try #require(box.sent.first(where: { $0.id == "f" }))
        #expect(answer.result.hasPrefix("Not finished: you called finish from an older picture than the newest one."))
        #expect(answer.result.contains("List changed."))
        #expect(answer.picture == Data([2]))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func finishClaimingGoneWhileTheNameStandsIsRefusedOnce() async throws {
        let box = DeskBox(), desk = try await started(box, ["Delete the Vega file"])
        box.actReply = { _ in
            AgentReply(text: "Pressed Delete. \(AgentEyes.notice)\nIn front: Downloads.\n31 text • Vega", jpeg: Data([9]))
        }
        deskSend(desk, box, "a", step(1, .click(mark: 31, double: false, right: false)))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "The file is no longer visible", say: "I have deleted the Vega file.",
                                      checks: ["Vega file is removed from Downloads folder"])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Not finished: \"Vega\" is still on the screen as number 31. Look again.")
        #expect(box.finishes.isEmpty && desk.job != nil)
        // The same name is not refused twice in one job.
        deskSend(desk, box, "f2", finish)
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && desk.job == nil)
    }

    @Test func finishClaimingGoneInGermanAndWithAFileNameIsCheckedToo() async throws {
        let box = DeskBox(), desk = try await started(box, ["Lösche die Datei Vega"])
        box.actReply = { _ in
            AgentReply(text: "Gelöscht. \(AgentEyes.notice)\nIn front: Downloads.\n31 text • Vega", jpeg: Data([9]))
        }
        deskSend(desk, box, "a", step(1, .click(mark: 31, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "weg", say: "Gelöscht.", checks: ["Vega ist gelöscht"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Not finished: \"Vega\" is still on the screen as number 31. Look again.")
        #expect(box.finishes.isEmpty && desk.job != nil)

        let box2 = DeskBox(), desk2 = try await started(box2, ["Delete report.pdf"])
        box2.actReply = { _ in
            AgentReply(text: "Pressed Delete. \(AgentEyes.notice)\nIn front: Downloads.\n12 text • report.pdf", jpeg: Data([9]))
        }
        deskSend(desk2, box2, "a", step(1, .click(mark: 12, double: false, right: false)))
        try await until { box2.sent.count == 2 }
        deskSend(desk2, box2, "f", .finish(done: true, proof: "gone", say: "Deleted.", checks: ["report.pdf is removed"]))
        try await until { box2.sent.count == 3 }
        #expect(box2.sent[2].result == "Not finished: \"report.pdf\" is still on the screen as number 12. Look again.")
        #expect(box2.finishes.isEmpty && desk2.job != nil)
        deskSend(desk2, box2, "f2", .finish(done: true, proof: "gone", say: "Deleted.", checks: ["report.pdf is removed"]))
        try await until { box2.sent.count == 4 }
        #expect(box2.finishes.count == 1 && desk2.job == nil)
    }

    @Test func finishWithCommonWordsOrDirectFileProofIsAccepted() async throws {
        // Common words such as window or folder are no name to look for.
        let box = DeskBox(), desk = try await started(box, ["Close the window"])
        box.actReply = { _ in
            AgentReply(text: "Closed. \(AgentEyes.notice)\nIn front: Notes.\n1 button Close window", jpeg: Data([9]))
        }
        deskSend(desk, box, "a", step(1, .click(mark: 1, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "closed", say: "Closed.", checks: ["The window is closed"]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == 1 && desk.job == nil)

        // A direct file command's own result is proof, even while an old mark still stands.
        for outcome in ["Vega is in the Recycle Bin.", "Moved Vega to the Recycle Bin."] {
            let box2 = DeskBox(), desk2 = try await started(box2, ["Delete the Vega file"])
            box2.actReply = { _ in
                AgentReply(text: "\(outcome) \(AgentEyes.notice)\nIn front: Downloads.\n31 text • Vega", jpeg: Data([9]))
            }
            deskSend(desk2, box2, "a", step(1, .deleteFile(name: "Vega", folder: "Downloads")))
            try await until { box2.sent.count == 2 }
            deskSend(desk2, box2, "f", .finish(done: true, proof: "The file is no longer visible", say: "Deleted.", checks: ["Vega file is removed"]))
            try await until { box2.sent.count == 3 }
            #expect(box2.finishes.count == 1 && desk2.job == nil)
        }
    }

    @Test func threeStuckTriesForAPointBringADifferentWayLine() async throws {
        let box = DeskBox(), desk = try await started(box, ["Open Recycle Bin"])
        box.actReply = { _ in AgentReply(text: "Nothing changed.", jpeg: Data([4]), stuck: true) }
        for i in 0..<3 {
            deskSend(desk, box, "a\(i)", step(1, .click(mark: i + 1, double: false, right: false)))
            try await until { box.sent.count == 2 + i }
        }
        #expect(!box.sent[1].result.contains("Three tries"))
        #expect(!box.sent[2].result.contains("Three tries"))
        #expect(box.sent[3].result.contains("Three tries for this point came to nothing. Do it in a completely different way: open the program or folder by name, use the direct command for files, look closer at the place, or use the keyboard as the very last way."))
        #expect(box.acts.count == 3)
    }

    @Test func sixStuckTriesStopThePointUntilTheOwnerSpeaks() async throws {
        let box = DeskBox(), desk = try await started(box, ["Open Recycle Bin"])
        desk.hush = .milliseconds(5)
        desk.ownerQuiet = .zero
        var told: [String] = []
        desk.remind = { told.append($0) }
        box.actReply = { _ in AgentReply(text: "Nothing changed.", jpeg: Data([4]), stuck: true) }
        for i in 0..<6 {
            deskSend(desk, box, "a\(i)", step(1, .click(mark: i + 1, double: false, right: false)))
            try await until { box.sent.count == 2 + i }
        }
        let stop = "Stop trying. Tell the owner in one short sentence what does not work and ask how to go on."
        #expect(box.sent[6].result.contains(stop))
        deskSend(desk, box, "a6", step(1, .click(mark: 7, double: false, right: false)))
        try await until { box.sent.count == 8 }
        #expect(box.sent[7].result == stop)
        #expect(box.acts.count == 6)
        desk.turnDone()
        try await Task.sleep(for: .milliseconds(40))
        #expect(told.isEmpty)
        desk.ownerSpoke()
        deskSend(desk, box, "a7", step(1, .click(mark: 8, double: false, right: false)))
        try await until { box.sent.count == 9 }
        #expect(box.acts.count == 7)
        #expect(!box.sent[8].result.contains(stop))
    }

    @Test func trivialWorkHalvesTheStuckCountAndRealWorkClearsIt() async throws {
        let trivials: [AgentDo] = [.wait(0.1), .press(KeyPress("win")!, times: 1), .press(KeyPress("win+r")!, times: 1), .press(KeyPress("escape")!, times: 1)]
        for trivial in trivials {
            let box = DeskBox(), desk = try await started(box, ["Open Recycle Bin"])
            box.actReply = { step in
                step.act == trivial ? AgentReply(text: "Waited.", jpeg: Data([5])) : AgentReply(text: "Nothing changed.", jpeg: Data([4]), stuck: true)
            }
            for i in 0..<3 {
                deskSend(desk, box, "a\(i)", step(1, .click(mark: i + 1, double: false, right: false)))
                try await until { box.sent.count == 2 + i }
            }
            #expect(box.sent[3].result.contains("Three tries"))
            deskSend(desk, box, "trivial", step(1, trivial))
            try await until { box.sent.count == 5 }
            // Halved from 3 to 1: two more failures reach 3 again, neither earlier.
            deskSend(desk, box, "b0", step(1, .click(mark: 4, double: false, right: false)))
            try await until { box.sent.count == 6 }
            #expect(!box.sent[5].result.contains("Three tries"))
            deskSend(desk, box, "b1", step(1, .click(mark: 5, double: false, right: false)))
            try await until { box.sent.count == 7 }
            #expect(box.sent[6].result.contains("Three tries"))
        }

        let box = DeskBox(), desk = try await started(box, ["Open Recycle Bin"])
        box.actReply = { step in
            if case .open = step.act { return AgentReply(text: "Opened.", jpeg: Data([5])) }
            return AgentReply(text: "Nothing changed.", jpeg: Data([4]), stuck: true)
        }
        for i in 0..<3 {
            deskSend(desk, box, "a\(i)", step(1, .click(mark: i + 1, double: false, right: false)))
            try await until { box.sent.count == 2 + i }
        }
        deskSend(desk, box, "real", step(1, .open("Recycle Bin")))
        try await until { box.sent.count == 5 }
        deskSend(desk, box, "b0", step(1, .click(mark: 4, double: false, right: false)))
        try await until { box.sent.count == 6 }
        deskSend(desk, box, "b1", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box.sent.count == 7 }
        #expect(!box.sent[5].result.contains("Three tries"))
        #expect(!box.sent[6].result.contains("Three tries"))
    }

    @Test func cleanThreeStepJobIsUnchanged() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notepad, write and close", todo: ["Open Notepad", "Write text", "Close it"]))
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].result == "Started.")
        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result == "Acted.\nList: 1 working now: Open Notepad, 2 open: Write text, 3 open: Close it")
        deskSend(desk, box, "a2", step(2, .type("hi", mark: nil, enter: false)))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Acted.\nList: 1 done, 2 working now: Write text, 3 open: Close it")
        deskSend(desk, box, "a3", step(3, .press(KeyPress("escape")!, times: 1)))
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result == "Acted.\nList: 1 done, 2 done, 3 working now: Close it")
        deskSend(desk, box, "f", .finish(done: true, proof: "written", say: "Done.", checks: ["Notepad is open", "hi is on the page", "Notepad closed"]))
        try await until { box.sent.count == 5 }
        #expect(box.sent[4].result == "The job is closed. Tell the owner in one short sentence. For a new wish, call plan first.")
        #expect(box.sent.map(\.id) == ["p", "a1", "a2", "a3", "f"])
        #expect(box.acts.count == 3 && box.finishes.count == 1 && desk.job == nil)
    }

    @Test func aFillThenTabIsNoProofOfSending() async throws {
        let box = DeskBox(), desk = try await started(box, ["Submit the form"])
        box.actReply = { _ in AgentReply(text: "Filled in the box. The page changed.", jpeg: Data([4])) }
        let step = AgentStep(see: "the form", point: 1, act: .fill("hello", mark: 3), then: [.press(KeyPress("tab")!, times: 1)])
        deskSend(desk, box, "a", .act(step))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "Sent.", say: "Sent.", checks: ["The form was sent"])
        deskSend(desk, box, "f", finish)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.hasPrefix("Not finished"))
        #expect(box.sent[2].result.contains("submitting or sending"))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    /// Sending by pointing at the button is proof like a click by number; pointing at Cancel is not.
    @Test(arguments: [("Send button", true), ("Cancel", false)])
    func pointingAtSendProvesSending(target: String, proves: Bool) async throws {
        let box = DeskBox(), desk = try await started(box, ["Submit the form"])
        box.actReply = { _ in AgentReply(text: "Clicked. The page changed.", jpeg: Data([4])) }
        deskSend(desk, box, "a", .act(AgentStep(see: "the form", point: 1, act: .point(AgentPoint(x: 600, y: 800, target: target)), target: target)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Sent.", say: "Sent.", checks: ["The form was sent"]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == (proves ? 1 : 0))
        #expect(box.sent[2].result.contains("submitting or sending") == !proves)
    }

    @Test func onlyASendingActionThatItselfChangedProvesSending() async throws {
        let box = DeskBox(), desk = try await started(box, ["Submit the form"])
        let step = AgentStep(see: "the form", point: 1, act: .fill("hello", mark: 3), then: [.press(KeyPress("enter")!, times: 1)])
        let finish = AgentCall.finish(done: true, proof: "Sent.", say: "Sent.", checks: ["The form was sent"])

        box.actReply = { _ in AgentReply(text: "Filled. Pressed Enter.", jpeg: Data([4]), actionChanges: [true, false]) }
        deskSend(desk, box, "a", .act(step))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("submitting or sending"))
        #expect(box.finishes.isEmpty && desk.job != nil)

        box.actReply = { _ in AgentReply(text: "Filled. Pressed Enter.", jpeg: Data([5]), actionChanges: [true, true]) }
        deskSend(desk, box, "b", .act(step))
        try await until { box.sent.count == 4 }
        deskSend(desk, box, "f2", finish)
        try await until { box.sent.count == 5 }
        #expect(box.finishes.count == 1 && desk.job == nil)
    }

    @Test func aClickOnAFieldIsNoProofOfSending() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\n3 field Name", jpeg: Data([1]))
        let desk = try await started(box, ["Submit the form"])
        box.actReply = { _ in AgentReply(text: "Filled. The page changed.", jpeg: Data([4])) }
        let click = AgentStep(see: "the form", point: 1, act: .click(mark: 3, double: false, right: false))
        deskSend(desk, box, "a", .act(click))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", AgentCall.finish(done: true, proof: "Sent.", say: "Sent.", checks: ["The form was sent"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("submitting or sending"))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func closingAFormDoesNotProveItWasSent() async throws {
        let dismiss = ["Cancel", "← Back", "Close", "Close window: Survey", "Close tab: Survey", "Discard changes", "Reset", "Cancel (Esc)", "Abbrechen",
                       "Zurück", "Schließen", "Verwerfen", "Zurücksetzen", "Nicht senden"]
        for name in dismiss + ["Submit", "Send and close", "Absenden und schließen", "Reset password", "Continue"] {
            let box = DeskBox()
            box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\n2 button Submit, 3 button \(name)", jpeg: Data([1]))
            let desk = try await started(box, ["Submit the form"])
            box.actReply = { _ in AgentReply(text: "The form closed.", jpeg: Data([4]), actionChanges: [true]) }
            let click = AgentStep(see: "the form", point: 1, act: .click(mark: 3, double: false, right: false))
            deskSend(desk, box, "a", .act(click))
            try await until { box.sent.count == 2 }
            deskSend(desk, box, "f", .finish(done: true, proof: "The form closed", say: "Submitted.", checks: ["The form closed"]))
            try await until { box.sent.count == 3 }
            if dismiss.contains(name) {
                #expect(box.finishes.isEmpty && box.sent[2].result.contains("submitting or sending"), "\(name)")
            } else {
                #expect(box.finishes.count == 1, "\(name)")
            }
        }
    }

    @Test func aClickWithoutTheHelperCountsAsSending() async throws {
        for kind in ["text", "menu", "list", "icon"] {
            let box = DeskBox()
            box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\n3 \(kind) Send", jpeg: Data([1]))
            let desk = try await started(box, ["Send the form"])
            box.actReply = { _ in AgentReply(text: "Clicked Send. The page changed.", jpeg: Data([4])) }
            let click = AgentStep(see: "the form", point: 1, act: .click(mark: 3, double: false, right: false))
            deskSend(desk, box, "a", .act(click))
            try await until { box.sent.count == 2 }
            deskSend(desk, box, "f", AgentCall.finish(done: true, proof: "Sent.", say: "Sent.", checks: ["The form was sent"]))
            try await until { box.sent.count == 3 }
            #expect(box.finishes.count == 1 && desk.job == nil, "\(kind): \(box.sent[2].result)")
        }
    }
}

// MARK: - Harmless pop-ups, the owner's save answer and window news

private final class NewsHelper: Helper, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Result<WindowNews, Error>, Never>] = []
    private var ready: [Result<WindowNews, Error>] = []
    private var _calls: [Int?] = []
    private var _cancelled = false

    var calls: [Int?] { lock.withLock { _calls } }
    var cancelled: Bool { lock.withLock { _cancelled } }

    func push(_ news: WindowNews) { send(.success(news)) }
    func fail(_ error: any Error) { send(.failure(error)) }

    private func send(_ result: Result<WindowNews, Error>) {
        let waiter: CheckedContinuation<Result<WindowNews, Error>, Never>?
        lock.lock()
        if !waiting.isEmpty {
            waiter = waiting.removeFirst()
        } else {
            waiter = nil
            ready.append(result)
        }
        lock.unlock()
        waiter?.resume(returning: result)
    }

    func windowNews(since: Int?) async throws -> WindowNews {
        let immediate: Result<WindowNews, Error>? = lock.withLock {
            _calls.append(since)
            if !ready.isEmpty { return ready.removeFirst() }
            if _cancelled { return .failure(CancellationError()) }
            return nil
        }
        if let immediate { return try immediate.get() }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<WindowNews, Error>, Never>) in
                let first: Result<WindowNews, Error>? = lock.withLock {
                    if !ready.isEmpty { return ready.removeFirst() }
                    if _cancelled { return .failure(CancellationError()) }
                    waiting.append(continuation)
                    return nil
                }
                if let first { continuation.resume(returning: first) }
            }
        } onCancel: {
            self.cancelWaiter()
        }
        return try result.get()
    }

    private func cancelWaiter() {
        let all: [CheckedContinuation<Result<WindowNews, Error>, Never>]
        lock.lock()
        _cancelled = true
        all = waiting
        waiting = []
        lock.unlock()
        for continuation in all { continuation.resume(returning: .failure(CancellationError())) }
    }

    func lists() async throws -> HelperLists { HelperLists() }
    func run(_ command: Command) async throws -> String { "Done." }
}

extension AgentDeskTests {
    @MainActor private func startDesk(_ box: DeskBox, todo: [String]) async throws -> AgentDesk {
        let desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Write", todo: todo))
        try await until { box.sent.count == 1 }
        return desk
    }

    private func acted(_ point: Int, _ act: AgentDo, _ worked: AgentWorked = .unknown) -> AgentCall {
        .act(AgentStep(see: "the newest picture", point: point, act: act, worked: worked))
    }

    @MainActor private func startedWithNews(_ box: DeskBox, _ helper: NewsHelper, todo: [String] = ["Write"],
                                            _ setup: (AgentDesk) -> Void = { _ in }) async throws -> AgentDesk {
        let desk = makeDesk(box)
        desk.helper = helper
        desk.newsWait = .milliseconds(5)
        desk.ownerQuiet = .zero
        setup(desk)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Write", todo: todo))
        try await until { box.sent.count == 1 }
        return desk
    }

    @Test @MainActor func harmlessPopupIsNotAFailedTryAndTheStepCanRepeat() async throws {
        let box = DeskBox(), desk = try await startDesk(box, todo: ["Click Save"])
        let click = AgentDo.click(mark: 5, double: false, right: false)
        let harmless = "Clicked 5, Save. A small window is in the way: \"What's new in Paint\". You may answer it yourself: click number 12, \"Got it\", then go on. Do not tell the owner."
        let list = "\(AgentEyes.notice)\n5 button Save, 12 button Got it"
        box.actReply = { _ in AgentReply(text: "\(harmless) \(list)", jpeg: Data([4]), stuck: true) }
        deskSend(desk, box, "a1", acted(1, click, .unknown))
        try await until { box.sent.count == 2 }
        #expect(!box.sent[1].result.contains("Three tries"))
        #expect(!box.sent[1].result.contains("did not work twice"))
        #expect(desk.job?.todo.map(\.state) == [.working])

        for i in 0..<4 {
            deskSend(desk, box, "h\(i)", acted(1, click, .yes))
            try await until { box.sent.count == 3 + i }
            #expect(!box.sent[2 + i].result.contains("Three tries"), "\(i)")
            #expect(!box.sent[2 + i].result.contains("Stop trying"), "\(i)")
            #expect(!box.sent[2 + i].result.contains("same step again"), "\(i)")
            #expect(!box.sent[2 + i].result.contains("did not work twice"), "\(i)")
        }

        box.actReply = { _ in AgentReply(text: "Clicked 12, Got it. \(AgentEyes.notice)\n12 button Got it", jpeg: Data([5])) }
        deskSend(desk, box, "g", acted(1, .click(mark: 12, double: false, right: false), .yes))
        try await until { box.sent.count == 7 }

        box.actReply = { _ in AgentReply(text: "Clicked 5, Save. Saved. \(AgentEyes.notice)\n5 button Save", jpeg: Data([6])) }
        deskSend(desk, box, "again", acted(1, click, .yes))
        try await until { box.sent.count == 8 }
        #expect(!box.sent[7].result.contains("same step again"))
        #expect(!box.sent[7].result.contains("already done"))
        #expect(!box.sent[7].result.contains("Not typed again"))
        #expect(box.acts.last?.act == click)

        let finish = AgentCall.finish(done: true, proof: "Saved.", say: "Done.", checks: ["Saved"])
        deskSend(desk, box, "f", finish)
        try await until { box.sent.count == 9 }
        #expect(box.finishes.count == 1 && desk.job == nil)
    }

    @Test @MainActor func ownerSaidDontSaveNamesTheButtonAndWithoutWordsItAsks() async throws {
        let ask = "The PC asks whether to save \"Untitled\". Ask the owner in one short question, naming the choices."
        let list = "\(AgentEyes.notice)\n3 button Don't Save, 2 button Save, 4 button Cancel"

        let box = DeskBox(), desk = try await startDesk(box, todo: ["Close Notepad"])
        desk.ownerWords = { "close it, don't save" }
        box.actReply = { _ in AgentReply(text: "\(ask) \(list)", jpeg: Data([4]), stuck: true) }
        deskSend(desk, box, "a", acted(1, .close("Notepad"), .unknown))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result.contains("The PC asks whether to save \"Untitled\"."))
        #expect(box.sent[1].result.contains("The owner already said not to save: click number 3, \"Don't Save\"."))
        #expect(!box.sent[1].result.contains("Ask the owner"))

        let box2 = DeskBox(), desk2 = try await startDesk(box2, todo: ["Close Notepad"])
        box2.actReply = { _ in AgentReply(text: "\(ask) \(list)", jpeg: Data([4]), stuck: true) }
        desk2.ownerWords = { "close it" }
        deskSend(desk2, box2, "a", acted(1, .close("Notepad"), .unknown))
        try await until { box2.sent.count == 2 }
        #expect(box2.sent[1].result.contains("Ask the owner in one short question, naming the choices."))
        #expect(!box2.sent[1].result.contains("owner already said"))

        let box3 = DeskBox(), desk3 = try await startDesk(box3, todo: ["Close Notepad"])
        desk3.ownerWords = { "close it and save it" }
        box3.actReply = { _ in AgentReply(text: "\(ask) \(list)", jpeg: Data([4]), stuck: true) }
        deskSend(desk3, box3, "a", acted(1, .close("Notepad"), .unknown))
        try await until { box3.sent.count == 2 }
        #expect(box3.sent[1].result.contains("The owner already said to save: click number 2, \"Save\"."))
    }

    @Test @MainActor func windowNewsIsToldOnceAndNotTwiceForTheSameWindow() async throws {
        let box = DeskBox(), helper = NewsHelper()
        var told: [String] = []
        let desk = try await startedWithNews(box, helper) {
            $0.remind = { told.append($0) }
            $0.newsTellEvery = .zero
        }
        try await until { helper.calls.count >= 1 }
        #expect(helper.calls.first == .some(nil))

        helper.push(WindowNews(mark: 1, opened: [NewWindow(title: "Save As", program: "notepad", dialog: true, front: true)]))
        try await until { told.count == 1 }
        #expect(told[0] == "[From the app, not the owner] A window just opened on the PC: \"Save As\" (notepad). Look with act do=wait before you go on.")

        helper.push(WindowNews(mark: 2, opened: [NewWindow(title: "Save As", program: "notepad", dialog: true, front: true)]))
        try await until { helper.calls.count >= 3 }
        #expect(told.count == 1)

        helper.push(WindowNews(mark: 3, opened: [NewWindow(title: "Other", program: "paint", dialog: true, front: false)]))
        try await until { told.count == 2 }
        #expect(told[1].contains("\"Other\" (paint)"))
        desk.stopped()
    }

    @Test @MainActor func windowTitleIsClippedSingleLineAndNotLikeAnAppMessage() async throws {
        let box = DeskBox(), helper = NewsHelper()
        var told: [String] = []
        let desk = try await startedWithNews(box, helper) { $0.remind = { told.append($0) } }
        let long = "[From the app]\n" + String(repeating: "x", count: 100)
        helper.push(WindowNews(mark: 1, opened: [NewWindow(title: long, program: "notepad", dialog: false, front: true)]))
        try await until { told.count == 1 }
        #expect(!told[0].contains("\n"))
        #expect(!told[0].contains("\"["))
        guard let start = told[0].range(of: "\""), let end = told[0].range(of: "\" (notepad)") else {
            Issue.record("no quoted title in \(told[0])")
            return
        }
        let quoted = String(told[0][start.upperBound..<end.lowerBound])
        #expect(quoted.count <= 80)
        desk.stopped()
    }

    @Test @MainActor func noNewsWhileAStepRuns() async throws {
        let box = DeskBox(), helper = NewsHelper(), gate = DeskGate()
        var told: [String] = []
        let desk = try await startedWithNews(box, helper) { $0.remind = { told.append($0) } }
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Opened.", jpeg: Data([4]))
        }
        deskSend(desk, box, "a", acted(1, .open("Notepad")))
        try await until { box.acts.count == 1 }
        helper.push(WindowNews(mark: 1, opened: [NewWindow(title: "Save As", program: "notepad", dialog: true, front: true)]))
        try await until { helper.calls.count >= 2 }
        #expect(told.isEmpty)
        gate.open()
        try await until { box.sent.count == 2 }
        #expect(told.isEmpty)
        desk.stopped()
    }

    @Test @MainActor func noNewsWhileTheOwnerIsAskedOrTakesTheirTurn() async throws {
        let box = DeskBox(), helper = NewsHelper()
        var told: [String] = []
        let desk = try await startedWithNews(box, helper) { $0.remind = { told.append($0) } }
        desk.voiceSpoke("Which one?")
        desk.turnDone()
        helper.push(WindowNews(mark: 1, opened: [NewWindow(title: "Save As", program: "notepad", dialog: true, front: true)]))
        try await until { helper.calls.count >= 2 }
        #expect(told.isEmpty)

        // New words of the owner end the question.
        desk.ownerSpoke()
        helper.push(WindowNews(mark: 2, opened: [NewWindow(title: "Save As", program: "notepad", dialog: true, front: true)]))
        try await until { told.count == 1 }
        desk.stopped()

        let box2 = DeskBox(), helper2 = NewsHelper()
        var told2: [String] = []
        let desk2 = try await startedWithNews(box2, helper2) { $0.remind = { told2.append($0) } }
        deskSend(desk2, box2, "o", acted(1, .owner("type the password")))
        try await until { box2.sent.count == 2 }
        helper2.push(WindowNews(mark: 1, opened: [NewWindow(title: "Save As", program: "notepad", dialog: true, front: true)]))
        try await until { helper2.calls.count >= 2 }
        #expect(told2.isEmpty)
        desk2.stopped()
    }

    @Test @MainActor func noNewsForHerOwnOpenAndNotMoreOftenThanEveryFiveSeconds() async throws {
        let box = DeskBox(), helper = NewsHelper()
        var told: [String] = []
        let desk = try await startedWithNews(box, helper) {
            $0.remind = { told.append($0) }
            $0.newsTellEvery = .milliseconds(60)
            $0.newsPause = .milliseconds(1)
        }
        deskSend(desk, box, "a", acted(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        helper.push(WindowNews(mark: 1, opened: [NewWindow(title: "Notepad", program: "notepad", dialog: false, front: true)]))
        try await until { helper.calls.count >= 2 }
        #expect(told.isEmpty)

        // Later the same window is her own no more: it is told once, then the next is held back for a while.
        desk.newsOwnStep = .zero
        try await Task.sleep(for: .milliseconds(20))
        helper.push(WindowNews(mark: 2, opened: [NewWindow(title: "Save As", program: "notepad", dialog: true, front: true)]))
        try await until { told.count == 1 }
        helper.push(WindowNews(mark: 3, opened: [NewWindow(title: "Confirm", program: "paint", dialog: true, front: true)]))
        try await until { helper.calls.count >= 4 }
        #expect(told.count == 1)
        try await Task.sleep(for: .milliseconds(80))
        helper.push(WindowNews(mark: 4, opened: [NewWindow(title: "Confirm", program: "paint", dialog: true, front: true)]))
        try await until { told.count == 2 }
        #expect(told[1].contains("\"Confirm\""))
        desk.stopped()
    }

    @Test @MainActor func newsTaskStopsWithTheJobAndWhenStopped() async throws {
        let box = DeskBox(), helper = NewsHelper()
        var told: [String] = []
        let desk = try await startedWithNews(box, helper) { $0.remind = { told.append($0) } }
        try await until { helper.calls.count == 1 }
        deskSend(desk, box, "f", AgentCall.finish(done: false, proof: "", say: "Not done.", checks: []))
        try await until { box.sent.count == 2 }
        try await until { helper.cancelled }
        let calls = helper.calls.count
        try await Task.sleep(for: .milliseconds(30))
        #expect(helper.calls.count == calls)
        #expect(told.isEmpty)

        let box2 = DeskBox(), helper2 = NewsHelper()
        let desk2 = try await startedWithNews(box2, helper2)
        try await until { helper2.calls.count == 1 }
        desk2.stopped()
        try await until { helper2.cancelled }
        #expect(desk2.job == nil)
    }

    @Test @MainActor func newsStopsQuietlyWhenTheHelperCannotAndRetriesNetworkErrors() async throws {
        let box = DeskBox(), helper = NewsHelper()
        var told: [String] = []
        let desk = try await startedWithNews(box, helper) { $0.remind = { told.append($0) } }
        // Wait for the first call, then fail it with a helper that cannot do this.
        try await until { helper.calls.count == 1 }
        helper.fail(PilotError.cant("This helper does not tell of new windows."))
        try await Task.sleep(for: .milliseconds(40))
        #expect(helper.calls.count == 1)
        #expect(desk.job != nil && told.isEmpty)
        desk.stopped()

        let box2 = DeskBox(), helper2 = NewsHelper()
        var told2: [String] = []
        let desk2 = try await startedWithNews(box2, helper2) { $0.remind = { told2.append($0) } }
        try await until { helper2.calls.count == 1 }
        for _ in 0..<5 { helper2.fail(URLError(.timedOut)) }
        try await until { helper2.calls.count == 5 }
        try await Task.sleep(for: .milliseconds(40))
        #expect(helper2.calls.count == 5)
        #expect(told2.isEmpty)
        desk2.stopped()
    }
}

// MARK: - Stale numbers re-found and cancelled acts reported

private func refindView(_ marks: [AgentMark], window: String = "App") -> AgentView {
    var sight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [], thumb: [])
    sight.controls = ControlList(window: window, all: [])
    return AgentView(jpeg: Data([3]), marks: marks, window: window, sight: sight)
}

private func refindMark(_ number: Int, _ name: String, _ x: CGFloat, _ y: CGFloat, kind: String = "button") -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: 0.1, height: 0.1))
}

extension AgentDeskTests {
    @MainActor private func staleJob(_ box: DeskBox) async throws -> AgentDesk {
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\nIn front: App.\n5 button Save @500,500", jpeg: Data([1]))
        let desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Save", todo: ["Save"]))
        try await until { box.sent.count == 1 }
        let gate = DeskGate()
        box.onAct = { step, _ in
            if step.point == 1 { await gate.wait() }
            return AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: App.\n9 button Save @500,500", jpeg: Data([2]))
        }
        deskSend(desk, box, "a1", step(1, .wait(1)))
        try await until { gate.waiting }
        desk.cancelled(["a1"])
        gate.open()
        try await Task.sleep(for: .milliseconds(60))
        box.onAct = { _, _ in AgentReply(text: "Acted.", jpeg: Data([4])) }
        return desk
    }

    @MainActor private func sendClick(_ desk: AgentDesk, _ box: DeskBox, _ id: String, mark: Int, target: String? = "Save") async throws -> String {
        let click = AgentStep(see: "", point: 1, act: .click(mark: mark, double: false, right: false), target: target)
        deskSend(desk, box, id, .act(click))
        try await until { box.sent.last?.id == id }
        return box.sent.last?.result ?? ""
    }

    @Test @MainActor func aStaleNumberRunsOnTheSameThingWithItsCurrentNumber() async throws {
        let box = DeskBox(), desk = try await staleJob(box)
        box.lookView = refindView([refindMark(12, "save", 0.45, 0.45)])
        let result = try await sendClick(desk, box, "a2", mark: 5)
        #expect(result.contains("Not done") == false)
        #expect(box.acts.last?.act == .click(mark: 12, double: false, right: false))
        #expect(box.acts.last?.target == "Save")
    }

    @Test @MainActor func aUniqueThingThatMovedIsFoundAndUsed() async throws {
        let box = DeskBox(), desk = try await staleJob(box)
        box.lookView = refindView([refindMark(12, "Save", 0.1, 0.1)])
        _ = try await sendClick(desk, box, "a2", mark: 5)
        #expect(box.acts.last?.act == .click(mark: 12, double: false, right: false))
    }

    @Test @MainActor func aThingAtTheOldPlaceWinsOverAnotherWithTheSameName() async throws {
        let box = DeskBox(), desk = try await staleJob(box)
        box.lookView = refindView([refindMark(12, "Save", 0.45, 0.45), refindMark(13, "Save", 0.1, 0.1)])
        _ = try await sendClick(desk, box, "a2", mark: 5)
        #expect(box.acts.last?.act == .click(mark: 12, double: false, right: false))
    }

    @Test @MainActor func goneRenamedOrTwiceWithoutOldPlaceIsRefused() async throws {
        let gone = DeskBox(), goneDesk = try await staleJob(gone)
        gone.lookView = refindView([refindMark(12, "Cancel", 0.1, 0.1)])
        let goneResult = try await sendClick(goneDesk, gone, "a2", mark: 5)
        #expect(gone.acts.count == 1)
        #expect(goneResult.contains("I can't find number 5 again"))
        #expect(goneResult.contains("Those numbers may have changed"))

        let renamed = DeskBox(), renamedDesk = try await staleJob(renamed)
        renamed.lookView = refindView([refindMark(12, "Cancel", 0.45, 0.45)])
        let renamedResult = try await sendClick(renamedDesk, renamed, "a2", mark: 5)
        #expect(renamed.acts.count == 1)
        #expect(renamedResult.contains("Cancel"))

        let twice = DeskBox(), twiceDesk = try await staleJob(twice)
        twice.lookView = refindView([refindMark(12, "Save", 0.1, 0.1), refindMark(13, "Save", 0.7, 0.7)])
        let twiceResult = try await sendClick(twiceDesk, twice, "a2", mark: 5)
        #expect(twice.acts.count == 1)
        #expect(twiceResult.contains("Those numbers may have changed"))
    }

    @Test @MainActor func anActWithoutANumberIsNeverRefusedForNumbers() async throws {
        let box = DeskBox(), desk = try await staleJob(box)
        deskSend(desk, box, "a2", step(1, .open("Notes")))
        try await until { box.sent.last?.id == "a2" }
        #expect(box.acts.last?.act == .open("Notes"))
        #expect(box.sent.last?.result.contains("Those numbers may have changed") == false)
    }

    @Test @MainActor func actsCancelledBeforeTheyRanSayNotDoneAndDoneActsAreToldOnce() async throws {
        let box = DeskBox(), desk = try await started(box, ["One", "Two"])
        let gate = DeskGate()
        box.onAct = { step, _ in
            if step.point == 1 { await gate.wait() }
            return AgentReply(text: "Did \(step.point).", jpeg: Data([UInt8(step.point)]))
        }
        deskSend(desk, box, "a1", step(1, .wait(1)))
        try await until { gate.waiting }
        deskSend(desk, box, "b", step(2, .open("Notes")))
        deskSend(desk, box, "c", step(2, .wait(2)))
        desk.cancelled(["a1", "b"])
        gate.open()
        try await until { box.sent.last?.id == "c" }
        let report = box.sent.last?.result ?? ""
        #expect(report.hasPrefix("While the owner spoke"))
        #expect(report.contains("Not done: open \"Notes\""))
        #expect(report.contains("Not done: wait 1") == false)
        #expect(report.components(separatedBy: "Did 1.").count == 2)
        #expect(report.components(separatedBy: "Not done: open \"Notes\"").count == 2)
        #expect(box.acts.map(\.point) == [1, 2])

        let early = DeskBox(), earlyDesk = try await started(early, ["One", "Two"])
        deskSend(earlyDesk, early, "early", step(1, .open("Notes")))
        earlyDesk.cancelled(["early"])
        deskSend(earlyDesk, early, "next", step(2, .wait(1)))
        try await until { early.sent.last?.id == "next" }
        let earlyReport = early.sent.last?.result ?? ""
        #expect(earlyReport.hasPrefix("While the owner spoke"))
        #expect(earlyReport.contains("Not done: open \"Notes\""))
        #expect(early.acts.map(\.act) == [.wait(1)])
    }
}
