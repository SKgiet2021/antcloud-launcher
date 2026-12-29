import Foundation
import Testing
import VegaKit
@testable import Vega

@Suite("AgentChoice")
struct AloneModelTests {
    @MainActor private static func makeModel(_ settings: VegaSettings = VegaSettings(), routinesFile: URL? = nil) -> Model {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let file = routinesFile ?? base.appending(path: "antcloud-test-routines-\(UUID().uuidString).json")
        return Model(supply: Supply(settings: settings, keys: keys, routinesFile: file))
    }

    @Test @MainActor func theLiveVoiceStartsNoPilotWhenTheTalkDoesNotHandOver() {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        #expect(model.drive("Make a drawing of a cat", alone: true) == AgentRun.noHandOver)
        #expect(!model.busy)
    }

    @Test @MainActor func quickFromTalkRefusesInsteadOfGoingToDriveWhenTheTalkDoesNotHandOver() {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        let plan = QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")
        #expect(model.quickFromTalk(plan, alone: true) == AgentRun.noHandOver)
        #expect(!model.busy)
        model.mode = .show
        #expect(model.quickFromTalk(plan, alone: true) == AgentRun.noHandOver)
        #expect(!model.busy)
    }

    @Test @MainActor func aHandOverEndsWithNotDoneAndDropsTheAddedWords() async {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        let plan = QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")
        await model.endQuick(.handOver("Notepad did not open."), plan: plan, news: ["Use Word instead"], alone: true)
        #expect(model.phase == .answer("Not done: Notepad did not open.", good: false))
        #expect(!model.busy)
    }

    @Test @MainActor func aFailedQuickWayEndsWithNotDoneWhenTheTalkDoesNotHandOver() async {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let model = Self.makeModel()
        let plan = QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")
        await model.endQuick(.failed("The helper is offline.", streamGone: false), plan: plan, news: [], alone: true)
        #expect(model.phase == .answer("Not done: The quick way did not work: The helper is offline.", good: false))
        #expect(!model.busy)
    }

    @Test @MainActor func whatIsTypedAlwaysGoesToTheAssistantInBothChoices() {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        for choice in VegaAgentChoice.allCases {
            var settings = VegaSettings()
            settings.agent = choice
            let model = Self.makeModel(settings)
            let reason = model.drive("Make a drawing of a cat")
            #expect(reason == "Add a service and its key first. Then I can use your PC.")
            #expect(reason != AgentRun.noHandOver)
            #expect(model.phase == .missing("Add a service and its key first. Then I can use your PC."))
            #expect(!model.busy)
        }
    }

    @Test @MainActor func whatIsDictatedWithTheButtonGoesToTheAssistantInBothChoices() {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        for choice in VegaAgentChoice.allCases {
            var settings = VegaSettings()
            settings.agent = choice
            let model = Self.makeModel(settings)
            model.mode = .show
            let plan = QuickPlan(steps: [.open("Notepad")], task: "Open Notepad")
            // From the talk itself: no hand-over when the talk does not hand over.
            #expect(model.quickFromTalk(plan, alone: true) == AgentRun.noHandOver)
            // Through give, as Shortcuts and Siri ask: always the assistant.
            #expect(model.give("Make a drawing of a cat", as: .pc) == nil)
            #expect(model.phase == .missing("Add a service and its key first. Then I can use your PC."))
            #expect(!model.busy)
        }
    }

    @Test func handsOverCoversEveryServiceChoiceAndAMissingAssistant() {
        // Google's own box: only "both" with an assistant set up hands over.
        #expect(!Supply.handsOver(choice: .live, kind: .gemini, assistantReady: true))
        #expect(Supply.handsOver(choice: .both, kind: .gemini, assistantReady: true))
        // OpenAI's line has no box of its own: it always hands over when the assistant is set up.
        #expect(Supply.handsOver(choice: .live, kind: .openai, assistantReady: true))
        #expect(Supply.handsOver(choice: .both, kind: .openai, assistantReady: true))
        // Without an assistant set up (no model or key), "both" behaves like "live".
        #expect(!Supply.handsOver(choice: .live, kind: .gemini, assistantReady: false))
        #expect(!Supply.handsOver(choice: .both, kind: .gemini, assistantReady: false))
        #expect(!Supply.handsOver(choice: .live, kind: .openai, assistantReady: false))
        #expect(!Supply.handsOver(choice: .both, kind: .openai, assistantReady: false))
        #expect(!Supply.handsOver(choice: .both, kind: nil, assistantReady: true))
    }

    @Test @MainActor func handsOverReadsTheChoiceTheServiceAndTheAssistant() async {
        let openAI = "https://api.openai.com/v1"
        let gemini = "https://generativelanguage.googleapis.com/v1beta/openai"
        let local = "http://localhost:11434/v1"
        let google = VegaService(id: "google", name: "My Google", format: .openai, address: gemini)
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        let onThisMac = VegaService(id: "local", name: "On this Mac", format: .openai, address: local)
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })

        var settings = VegaSettings()
        settings.services = [google, open, onThisMac]
        settings.brain = ModelPick(service: "local", model: "qwen3-vl")
        settings.live = LiveChoice(on: true, pick: ModelPick(service: "google", model: "gemini-4-live"))
        let supply = Supply(settings: settings, keys: keys)
        #expect(await supply.handsOver(.live) == false)
        #expect(await supply.handsOver(.both) == true)

        settings.live.pick = ModelPick(service: "openai", model: "gpt-realtime")
        supply.update(settings)
        #expect(await supply.handsOver(.live) == true)
        #expect(await supply.handsOver(.both) == true)

        // No model picked: the assistant is not set up, so nobody hands over and do_on_pc is not offered.
        settings.brain = ModelPick()
        supply.update(settings)
        #expect(await supply.handsOver(.live) == false)
        #expect(await supply.handsOver(.both) == false)

        // A model whose service has no key: the same.
        settings.brain = ModelPick(service: "openai", model: "gpt-5")
        settings.live.pick = ModelPick(service: "google", model: "gemini-4-live")
        supply.update(settings)
        #expect(await supply.handsOver(.live) == false)
        #expect(await supply.handsOver(.both) == false)
    }

    @Test @MainActor func talkPartsNeverOfferDoOnPCWhenTheTalkDoesNotHandOver() {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let supply = Supply(settings: VegaSettings(), keys: keys, routinesFile: base.appending(path: "antcloud-test-routines-\(UUID().uuidString).json"))
        for kind in [LiveKind.gemini, .openai] {
            let no = supply.talkParts(kind: kind, handOver: false, web: false)
            #expect(!no.tools.contains { $0.name == "do_on_pc" })
            #expect(!no.instructions.contains("do_on_pc"))
            let yes = supply.talkParts(kind: kind, handOver: true, web: false)
            #expect(yes.tools.contains { $0.name == "do_on_pc" })
            #expect(yes.instructions.contains("do_on_pc"))
        }
    }
}
