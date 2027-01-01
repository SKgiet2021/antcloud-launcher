import Foundation
import Testing
import VegaKit
@testable import Vega
@testable import VegaKit

@Suite("Approval")
struct ApprovalTests {
    @MainActor private static func makeModel() -> Model {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let folder = base.appending(path: "antcloud-approval-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let supply = Supply(settings: VegaSettings(), keys: keys, routinesFile: folder.appending(path: "r.json"))
        return Model(supply: supply, notesFile: folder.appending(path: "n.json"))
    }

    @MainActor private func waitUntil(_ timeout: Duration = .seconds(2), _ what: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if what() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return what()
    }

    @Test @MainActor func theBarShowsGoAheadAtOnceAndTheClickCarriesOnTheSameStep() async {
        let model = Self.makeModel()
        model.pretend(.idle, talk: TalkPretend(state: .listening))
        let gate = AgentGate()
        let call: AgentOnce<AgentReply> = gate.once(of: AgentReply.self)
        let step = Step(say: "Install the game", move: .wait(1), risk: nil, note: nil)
        let asking = Task { await model.approve(step, "It installs a program.") }

        // The bar shows Go ahead at once, and the job stays open.
        let shown = await waitUntil {
            if case .approve(let say, let why) = model.phase, say == "Install the game", why == "It installs a program." { return true }
            return false
        }
        #expect(shown)
        #expect(!gate.isOver)
        #expect(!call.isClosed)

        // The desk may answer the voice's call early and keep the step running: the job must not end.
        call.offer(AgentReply(text: "The owner must press Go ahead or Stop here in the bar.", jpeg: nil))
        #expect(await call.wait()?.text == "The owner must press Go ahead or Stop here in the bar.")
        #expect(!gate.isOver)
        #expect(model.phase == .approve("Install the game", why: "It installs a program."))

        // The click on Go ahead carries on the very same step.
        try? await Task.sleep(for: .milliseconds(750))
        model.goAhead()
        #expect(await asking.value == true)
        #expect(!gate.isOver)
        #expect(model.phase == .working("Install the game"))
    }

    @Test func whatCostsMoneyNeedsMoreThanAYes() {
        #expect(Model.costsMoney("Click Buy now", "This can delete something."))
        #expect(Model.costsMoney("Click OK", "This can cost money."))
        #expect(!Model.costsMoney("Delete notes.txt", "This can delete something."))
        #expect(!Model.costsMoney("Move Buy milk.txt from Documents to the Recycle Bin", "This can delete something.", files: ["Buy milk.txt", "Documents"]))
        #expect(Model.costsMoney("Buy the game", "This can cost money.", files: ["the game"]))
    }
}
