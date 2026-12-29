import Foundation
import Testing
import VegaKit
@testable import Vega

@Suite("Model")
struct ModelTests {
    @MainActor private static func makeModel() -> Model {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        return Model(supply: Supply(settings: VegaSettings(), keys: keys))
    }

    @Test func addedWordsBecomeANewJobOnlyWhenTheJobEndedByItself() {
        #expect(Model.nextJob(after: .done, news: ["Open Discord", "Mute the sound"]) == "Open Discord. Mute the sound")
        #expect(Model.nextJob(after: .gaveUp, news: ["Open Discord"]) == "Open Discord")
        #expect(Model.nextJob(after: .done, news: []) == nil)
        #expect(Model.nextJob(after: .done, news: ["", "   "]) == nil)
        #expect(Model.nextJob(after: .stopped, news: ["Open Discord"]) == nil)
        #expect(Model.nextJob(after: .failed, news: ["Open Discord"]) == nil)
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
