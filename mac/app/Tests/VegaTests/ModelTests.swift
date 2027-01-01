import Foundation
import Testing
import VegaKit
@testable import Vega

@Suite("Model")
struct ModelTests {
    @MainActor private static func makeModel(speaker: Speaker? = nil) -> Model {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        return Model(supply: Supply(settings: VegaSettings(), keys: keys), speaker: speaker ?? Speaker())
    }

    @Test @MainActor func aLiveTalkStopsAnAnswerStillOnItsWayToTheVoice() async {
        var stops = 0
        let speaker = Speaker(fetch: { _, _ in Data() }, play: { _ in false }, stopMac: { stops += 1 })
        let model = Self.makeModel(speaker: speaker)
        let line = PretendLine()
        model.beginTalking(line, web: nil, choice: LiveChoice(), alone: true)
        #expect(stops == 1)
        model.endTalking()
        await line.close()
    }

    @Test @MainActor func forgettingTheSessionAlsoEmptiesTheTalk() {
        let model = Self.makeModel()
        model.talk.append((asked: "Open Notepad", said: "Opened."))
        model.forgetSession()
        #expect(model.talk.isEmpty)
    }

    @Test func aScreenChangeCanEndOnlyAWaitWithNothingAfterIt() {
        let wait = AgentStep(see: "", point: 1, act: .wait(4))
        let chain = AgentStep(see: "", point: 1, act: .wait(4), then: [.mute(true)])
        #expect(Model.canWakeWait(wait))
        #expect(!Model.canWakeWait(chain))
        #expect(!Model.canWakeWait(AgentStep(see: "", point: 1, act: .mute(true))))
    }

    @Test func addedWordsBecomeANewJobOnlyWhenTheJobEndedByItself() {
        #expect(Model.nextJob(after: .done, news: ["Open Discord", "Mute the sound"]) == "Open Discord. Mute the sound")
        #expect(Model.nextJob(after: .gaveUp, news: ["Open Discord"]) == "Open Discord")
        #expect(Model.nextJob(after: .done, news: []) == nil)
        #expect(Model.nextJob(after: .done, news: ["", "   "]) == nil)
        #expect(Model.nextJob(after: .stopped, news: ["Open Discord"]) == nil)
        #expect(Model.nextJob(after: .failed, news: ["Open Discord"]) == nil)
    }

    @Test @MainActor func addedWordsDuringAQuickOrSoundJobBecomeTheNextJobOnAGoodEnd() {
        // An instant job or a sound job ending well hands its added words on as the next job.
        let next = Model.followUp(after: .done, news: ["Mute the sound", "Open Discord"], mode: .pc, lookOnly: false, stopped: false, closing: false)
        #expect(next == Model.FollowUp(task: "Mute the sound. Open Discord", mode: .pc, restoreOwn: false))
        // After a stop or a failure they are dropped, as drive() does.
        #expect(Model.followUp(after: .stopped, news: ["Open Discord"], mode: .pc, lookOnly: false, stopped: false, closing: false).task == nil)
        #expect(Model.followUp(after: .failed, news: ["Open Discord"], mode: .pc, lookOnly: false, stopped: false, closing: false).task == nil)
        #expect(Model.followUp(after: .done, news: ["Open Discord"], mode: .pc, lookOnly: false, stopped: true, closing: false).task == nil)
    }

    @Test @MainActor func aShortcutJobPassesAddedWordsOnInItsOwnModeAndTheOwnersModeComesBackAfterTheChain() {
        // Picker on Ask, Shortcuts gave a "Do it" job: the added words start the next job in "Do it".
        let next = Model.followUp(after: .done, news: ["Open Discord"], mode: .pc, lookOnly: false, stopped: false, closing: false)
        #expect(next == Model.FollowUp(task: "Open Discord", mode: .pc, restoreOwn: false))
        // When nothing follows, the person's own mode comes back.
        let over = Model.followUp(after: .done, news: [], mode: .pc, lookOnly: false, stopped: false, closing: false)
        #expect(over == Model.FollowUp(task: nil, mode: .pc, restoreOwn: true))
        // A question that only looks answers added words the same looking-only way.
        let looking = Model.followUp(after: .done, news: ["Open Discord"], mode: .pc, lookOnly: true, stopped: false, closing: false)
        #expect(looking == Model.FollowUp(task: "Open Discord (Only look and answer. Click and type nothing.)", mode: .pc, restoreOwn: false))
    }

    @Test @MainActor func aQuickJobPassesAddedWordsOnInItsOwnModeNotTheCurrentPicker() async {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        model.mode = .ask
        let plan = QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")
        await model.endQuick(.done("Notepad is open."), plan: plan, news: ["Open Discord"])
        // The next job is tried in the job's own mode ("Do it"), not refused for the Ask picker.
        #expect(model.phase != .answer(QuickRun.askFirst, good: false))
        #expect(model.phase == .answer("Add a service and its key first. Then I can use your PC.", good: false))
    }

    @Test @MainActor func aQuickWishInAskModeGetsTheSameSentenceAsDrive() {
        let model = Self.makeModel()
        model.mode = .ask
        let plan = QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")
        #expect(model.quickFromTalk(plan) == "Switch to \"Do it\" to use your PC.")
        #expect(!model.busy)
    }

    @Test @MainActor func aClosingAppRefusesAQuickWishAndALook() async {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        model.shutdown()
        #expect(model.quickFromTalk(QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")) == "I'm closing.")
        #expect(await model.lookFromTalk() == "Not seen: the PC's screen is not open.")
    }

    @Test @MainActor func withoutAStreamAQuickWishGoesToTheAssistant() {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        let plan = QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")
        let reason = model.quickFromTalk(plan)
        #expect(reason == "Add a service and its key first. Then I can use your PC.")
        #expect(model.phase == .missing("Add a service and its key first. Then I can use your PC."))
        #expect(!model.busy)
    }

    @Test @MainActor func aLookWithoutAStreamSaysTheScreenIsNotOpen() async {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        #expect(await model.lookFromTalk() == "Not seen: the PC's screen is not open.")
    }

    @Test @MainActor func jobStatusIsQuietWhenNothingRuns() {
        let model = Self.makeModel()
        #expect(model.jobStatus() == "Nothing is running on the PC.")
    }

    @Test @MainActor func anAgentJobInAskModeIsRefusedOverAndChangesNothing() async {
        let model = Self.makeModel()
        model.mode = .ask
        let job = AgentJob(wish: "Open Notepad", todo: [AgentJob.Point("Open Notepad")])
        let reply = await model.agentBegin(job)
        #expect(reply.text == "Not done: Switch to \"Do it\" to use your PC.")
        #expect(reply.over)
        #expect(!model.busy)
        #expect(model.phase == .idle)
        #expect(model.todo.isEmpty)
        #expect(model.steps.isEmpty)
        #expect(!model.agentRunning)
    }

    @Test @MainActor func anAgentJobWhileClosingIsRefusedOver() async {
        let model = Self.makeModel()
        model.shutdown()
        let reply = await model.agentBegin(AgentJob(wish: "Open Notepad", todo: [AgentJob.Point("Open Notepad")]))
        #expect(reply.text == "Not done: I'm closing.")
        #expect(reply.over)
        #expect(!model.busy)
        #expect(model.todo.isEmpty)
    }

    @Test @MainActor func anAgentJobWithoutAStreamIsRefusedOver() async {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        let reply = await model.agentBegin(AgentJob(wish: "Open Notepad", todo: [AgentJob.Point("Open Notepad")]))
        #expect(reply.text == "Not done: the PC's screen is not open.")
        #expect(reply.over)
        #expect(!model.busy)
        #expect(model.todo.isEmpty)
    }

    @Test @MainActor func anAgentJobInShowModeIsRefusedWithTheModeSentence() async {
        let model = Self.makeModel()
        model.mode = .show
        let reply = await model.agentBegin(AgentJob(wish: "Open Notepad", todo: [AgentJob.Point("Open Notepad")]))
        #expect(reply.text == AgentRun.switchToDoIt)
        #expect(reply.over)
        #expect(!model.busy)
        #expect(model.todo.isEmpty)
    }
}
