import Foundation
import VegaKit

/// Makes what Vega needs for the services the person chose, from the settings and keys of this moment.
/// Keys are read anew on every call, so a removed key or service stops working at once.
@MainActor
final class Supply {
    enum Speaking {
        case off
        case mac
        case service(ServiceVoice)
    }

    /// TinyFish's key, saved under the same id and host that VegaDesk uses.
    private static let searchID = "search"
    private static let searchAddress = "https://api.search.tinyfish.ai"

    /// Where the routines the owner taught are kept, next to Vega's notes.
    nonisolated static let routinesFile = URL.applicationSupportDirectory.appending(path: "Antcloud/vega-routines.json")

    private static let keyMissing = "Add a key for this service in Antcloud, Settings, Vega."
    private static let serviceGone = "That service isn't there any more; pick another in Antcloud, Settings, Vega."
    private static let serviceBroken = "That service isn't set up right; check it in Antcloud, Settings, Vega."
    private static let noLive = "That service can't hold a live conversation; pick another in Antcloud, Settings, Vega."
    private static let changed = "The settings changed while I was getting ready. Try again."

    /// A brain that was made and the service, model and key it was made for.
    private struct Held {
        let serviceID: String
        let choice: BrainChoice
        let key: String
        let brain: ServiceBrain
    }

    private let keys: VegaKeys
    private var kept: Held?
    private(set) var settings: VegaSettings
    let routinesFile: URL
    let routines: Routines

    init(settings: VegaSettings, keys: VegaKeys, routinesFile: URL = Supply.routinesFile) {
        self.settings = settings
        self.keys = keys
        self.routinesFile = routinesFile
        self.routines = Routines(file: routinesFile)
    }

    func update(_ settings: VegaSettings) {
        self.settings = settings
        guard let held = kept else { return }
        let pick = settings.brain
        let model = pick.model.trimmingCharacters(in: .whitespacesAndNewlines)
        // Let go of a kept brain whose service, address, format or model is no longer the chosen one.
        guard let service = settings.service(pick.service), service.id == held.serviceID,
              service.address == held.choice.address, service.format == held.choice.format,
              model == held.choice.model else {
            kept = nil
            return
        }
    }

    // MARK: Reading the settings

    /// A brain is picked and the service it names is still there.
    var isReady: Bool {
        let pick = settings.brain
        let model = pick.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return !pick.service.isEmpty && !model.isEmpty && settings.service(pick.service) != nil
    }

    /// The name of the picked brain's service, as the person called it.
    var brainName: String {
        let pick = settings.brain
        guard !pick.service.isEmpty, let service = settings.service(pick.service) else { return "" }
        return service.name
    }

    /// Live conversation is on and its service offers one.
    var hasLive: Bool {
        guard settings.live.on else { return false }
        let pick = settings.live.pick
        guard !pick.service.isEmpty, let service = settings.service(pick.service) else { return false }
        return service.liveKind != nil
    }

    /// The company whose line live conversation uses, or "" without one.
    var liveCompany: String {
        guard let service = settings.service(settings.live.pick.service), let kind = service.liveKind else { return "" }
        switch kind {
        case .gemini: return "Google"
        case .openai: return "OpenAI"
        }
    }

    /// Live conversation is on and its service is Gemini.
    var liveGemini: Bool {
        guard settings.live.on, let service = settings.service(settings.live.pick.service) else { return false }
        return service.liveKind == .gemini
    }

    /// The kind of live line of the service picked now, or nil without one.
    var liveKind: LiveKind? {
        guard let service = settings.service(settings.live.pick.service) else { return nil }
        return service.liveKind
    }

    /// Whether the live voice hands a wish to the assistant in a talk.
    /// OpenAI's line has no box of its own, so it always hands over. Google's own box hands over only when the owner
    /// chose "both". Without an assistant set up (no model or its key), "both" is the same as "live" and do_on_pc is
    /// not offered. One function for every place that asks, so no two can disagree.
    nonisolated static func handsOver(choice: VegaAgentChoice, kind: LiveKind?, assistantReady: Bool) -> Bool {
        guard assistantReady else { return false }
        switch kind {
        case .openai: return true
        case .gemini: return choice == .both
        case nil: return false
        }
    }

    /// Whether the assistant can be used right now: a model and its service are picked and its key reads (a model on this Mac needs none).
    func assistantReady() async -> Bool {
        guard isReady else { return false }
        return (try? await brain()) != nil
    }

    /// Whether a talk with this choice hands wishes to the assistant now.
    func handsOver(_ choice: VegaAgentChoice) async -> Bool {
        let kind = liveKind
        let needsAssistant = kind == .openai || choice == .both
        let ready = needsAssistant ? await assistantReady() : false
        return Self.handsOver(choice: choice, kind: kind, assistantReady: ready)
    }

    /// What one talk is given: its instructions and its tools. `handOver` comes from `handsOver`.
    func talkParts(kind: LiveKind, handOver: Bool, web: Bool, pc: HelperLists? = nil) -> (instructions: String, tools: [LiveTool]) {
        let agent = Agent.on && kind == .gemini
        let told = settings.remembers ? routines.rules() : ""
        let instructions = agent
            ? AgentTalk.instructions(for: Tongue(), on: pc, web: web, handOver: handOver, extras: true, routines: told)
            : Conversation.instructions(for: Tongue(), on: pc, web: web, alone: !handOver)
        let tools = agent
            ? AgentTalk.tools(web: web, handOver: handOver, extras: true)
            : Conversation.tools(web: web, alone: !handOver)
        return (instructions, tools)
    }

    // MARK: Making the parts

    /// The kept brain while service, address, format, model and key are the same; a new one otherwise.
    func brain() async throws -> ServiceBrain {
        for _ in 0..<3 {
            let pick = settings.brain
            let model = pick.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pick.service.isEmpty, !model.isEmpty, let service = settings.service(pick.service) else {
                kept = nil
                throw PilotError.noKey
            }
            guard let key = try await usableKey(for: service) else {
                kept = nil
                throw PilotError.noKey
            }
            // The settings may have changed while the key was being read; start again then.
            guard settings.brain.service == pick.service,
                  settings.brain.model.trimmingCharacters(in: .whitespacesAndNewlines) == model,
                  still(service) else {
                kept = nil
                continue
            }
            let choice = BrainChoice(format: service.format, address: service.address, model: model)
            if let kept, kept.serviceID == service.id, kept.choice == choice, kept.key == key {
                return kept.brain
            }
            // Nothing waits between the check above and the storing below, so two calls at once share one brain.
            guard let made = ServiceBrain(choice: choice, key: key) else {
                kept = nil
                throw VegaFailure(Self.serviceBroken)
            }
            kept = Held(serviceID: service.id, choice: choice, key: key, brain: made)
            return made
        }
        kept = nil
        throw VegaFailure(Self.changed)
    }

    /// nil when this Mac listens; the picked speech-to-text model otherwise.
    func hearing() async throws -> ServiceVoice? {
        for _ in 0..<3 {
            guard settings.hearing.how == .service else { return nil }
            let choice = settings.hearing
            let (service, model) = try checked(.hearing)
            guard let key = try await usableKey(for: service) else { throw VegaFailure(Self.keyMissing) }
            guard settings.hearing == choice, still(service) else { continue }
            let voice = VoiceChoice(address: service.address, hearingModel: model)
            guard let made = ServiceVoice(choice: voice, key: key) else { throw VegaFailure(Self.serviceBroken) }
            return made
        }
        throw VegaFailure(Self.changed)
    }

    /// Off, this Mac's voice, or the picked speaking model with its speaker.
    func speaking() async throws -> Speaking {
        for _ in 0..<3 {
            switch settings.speaking.how {
            case .off: return .off
            case .mac: return .mac
            case .service: break
            }
            let choice = settings.speaking
            let (service, model) = try checked(.speaking)
            guard let key = try await usableKey(for: service) else { throw VegaFailure(Self.keyMissing) }
            guard settings.speaking == choice, still(service) else { continue }
            let voice = VoiceChoice(address: service.address, speakingModel: model, speaker: choice.speaker)
            guard let made = ServiceVoice(choice: voice, key: key) else { throw VegaFailure(Self.serviceBroken) }
            return .service(made)
        }
        throw VegaFailure(Self.changed)
    }

    /// The live line of the picked service. An empty model or speaker means the line's own default.
    /// `web` says whether the line gets the web tools and their rules. `handOver`: whether this talk hands wishes
    /// to the assistant; nil here asks the settings of this moment.
    func live(on pc: HelperLists? = nil, web: Bool = false, handOver: Bool? = nil) async throws -> any LiveLine {
        for _ in 0..<3 {
            let choice = settings.live
            let (service, model) = try checked(.live)
            guard let kind = service.liveKind else { throw VegaFailure(Self.noLive) }
            guard let key = try await usableKey(for: service) else { throw VegaFailure(Self.keyMissing) }
            guard settings.live == choice, still(service) else { continue }
            let spoken = choice.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            let gives: Bool
            if let handOver { gives = handOver } else { gives = await handsOver(settings.agent) }
            let parts = talkParts(kind: kind, handOver: gives, web: web, pc: pc)
            let instructions = parts.instructions
            let tools = parts.tools
            switch kind {
            case .gemini:
                return try LiveTalk(
                    key: key, instructions: instructions, tools: tools,
                    model: model.isEmpty ? LiveTalk.model : model,
                    voice: spoken.isEmpty ? LiveTalk.voice : spoken,
                    compress: Agent.on
                )
            case .openai:
                return try OpenAILiveTalk(
                    key: key, instructions: instructions, tools: tools,
                    model: model.isEmpty ? OpenAILiveTalk.model : model,
                    voice: spoken.isEmpty ? OpenAILiveTalk.voice : spoken
                )
            }
        }
        throw VegaFailure(Self.changed)
    }

    /// TinyFish with its saved key, only while web search is on and the key is there.
    func web() async -> (any WebLook)? {
        guard settings.search else { return nil }
        guard let key = try? await keys.key(id: Self.searchID, address: Self.searchAddress), !key.isEmpty else { return nil }
        guard settings.search else { return nil }
        return TinyFish(key: key, country: Locale.current.region?.identifier)
    }

    // MARK: Helpers

    /// Whether the service is still in the settings with the same address and format as when it was read.
    private func still(_ service: VegaService) -> Bool {
        guard let now = settings.service(service.id) else { return false }
        return now.address == service.address && now.format == service.format
    }

    /// Whether this service's address wants a key. A model on this Mac does not.
    private func needsKey(_ service: VegaService) -> Bool {
        guard let address = ServiceAddress(service.address) else { return true }
        return !address.isLocal
    }

    /// The key saved for this service right now. "" for a model on this Mac without one; nil when a remote service has none.
    private func usableKey(for service: VegaService) async throws -> String? {
        if needsKey(service) {
            guard let saved = try await keys.key(id: service.id, address: service.address), !saved.isEmpty else { return nil }
            return saved
        }
        return (try? await keys.key(id: service.id, address: service.address)) ?? ""
    }

    /// The picked service and model for a job, or a sentence about what is missing.
    private func checked(_ job: VegaJob) throws -> (service: VegaService, model: String) {
        let pick = settings.pick(for: job)
        let model = pick.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pick.service.isEmpty, !(model.isEmpty && job != .live) else {
            throw VegaFailure(Self.missingModel(job))
        }
        guard let service = settings.service(pick.service) else { throw VegaFailure(Self.serviceGone) }
        return (service, model)
    }

    private static func missingModel(_ job: VegaJob) -> String {
        switch job {
        case .brain: "Choose a main model in Antcloud, Settings, Vega."
        case .hearing: "Choose a model that turns speech into text in Antcloud, Settings, Vega."
        case .speaking: "Choose a model that reads answers aloud in Antcloud, Settings, Vega."
        case .live: "Choose a model for live conversation in Antcloud, Settings, Vega."
        }
    }
}
