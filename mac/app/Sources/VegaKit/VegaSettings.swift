import Foundation

/// How a service wants to be asked. Nearly every service speaks one of these two.
public enum ServiceFormat: String, Codable, Sendable, CaseIterable { case openai, anthropic }

/// The jobs a model can do for Vega. The person picks one model for each.
public enum VegaJob: String, Codable, Sendable, CaseIterable {
    /// Looks at the PC and decides each step. The only one Vega needs.
    case brain
    /// Speech to text.
    case hearing
    /// Text to speech.
    case speaking
    /// A spoken conversation, both ways at once.
    case live
}

/// A place that offers models: a base address, how it wants to be asked, and a key in the Keychain.
/// The person adds it once and can then use its models for every job.
public struct VegaService: Codable, Equatable, Sendable, Identifiable {
    /// Made when the service is added and never used again for another address. Its key is kept under this name.
    public var id: String
    public var name: String
    public var format: ServiceFormat
    /// The base address, for example "https://api.openai.com/v1". It never changes: another address is another service.
    public var address: String
    public init(id: String, name: String, format: ServiceFormat, address: String) {
        self.id = id
        self.name = name
        self.format = format
        self.address = address
    }
}

/// One model of one service.
public struct ModelPick: Codable, Equatable, Sendable {
    public var service: String
    public var model: String
    public init(service: String = "", model: String = "") {
        self.service = service
        self.model = model
    }
    public var isEmpty: Bool { service.isEmpty || model.isEmpty }
}

public struct HearingChoice: Codable, Equatable, Sendable {
    /// mac: this Mac turns speech into text. service: the picked model does.
    public enum How: String, Codable, Sendable, CaseIterable { case mac, service }
    public var how: How
    public var pick: ModelPick
    public init(how: How = .mac, pick: ModelPick = .init()) {
        self.how = how
        self.pick = pick
    }
}

public struct SpeakingChoice: Codable, Equatable, Sendable {
    /// off: answers are only shown. mac: a voice of this Mac reads them. service: the picked model does.
    public enum How: String, Codable, Sendable, CaseIterable { case off, mac, service }
    public var how: How
    public var pick: ModelPick
    /// The name of the service's voice, for example "alloy".
    public var speaker: String
    public init(how: How = .off, pick: ModelPick = .init(), speaker: String = "") {
        self.how = how
        self.pick = pick
        self.speaker = speaker
    }
}

public struct LiveChoice: Codable, Equatable, Sendable {
    public var on: Bool
    public var pick: ModelPick
    /// Empty: the usual voice.
    public var speaker: String
    public init(on: Bool = false, pick: ModelPick = .init(), speaker: String = "") {
        self.on = on
        self.pick = pick
        self.speaker = speaker
    }
}

/// Which spoken-conversation line a service has. Only these two companies offer one.
public enum LiveKind: String, Sendable { case gemini, openai }

/// Who works on the PC when the owner talks to Vega.
public enum VegaAgentChoice: String, Codable, Sendable, CaseIterable {
    /// Google's live voice does everything itself. Fast.
    case live
    /// The live voice does the everyday things and hands long, hard jobs to the assistant. Slower.
    case both
}

/// How the owner agrees to a risky step.
public enum VegaConfirm: String, Codable, Sendable, CaseIterable {
    /// Normal: a click on Go ahead in the bar.
    case click
    /// Jarvis: during live talk Vega asks aloud and the owner's spoken yes counts. Without a talk it stays the click.
    case voice
}

/// Everything about Vega that the person can set. Keys are never in here: they are in the Keychain.
public struct VegaSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var services: [VegaService]
    public var brain: ModelPick
    public var hearing: HearingChoice
    public var speaking: SpeakingChoice
    public var live: LiveChoice
    /// Look things up on the web through TinyFish.
    public var search: Bool
    /// Ask before every step.
    public var everyStep: Bool
    /// Remember how tasks were done, on this Mac only.
    public var remembers: Bool
    public var agent: VegaAgentChoice
    public var confirm: VegaConfirm
    /// Vega watches the PC's screen while a talk is open and gets a fresh picture when it changes by itself.
    public var watchesLive: Bool

    public init(enabled: Bool = false, services: [VegaService] = [], brain: ModelPick = .init(), hearing: HearingChoice = .init(),
                speaking: SpeakingChoice = .init(), live: LiveChoice = .init(), search: Bool = false, everyStep: Bool = false,
                remembers: Bool = true, agent: VegaAgentChoice = .live, confirm: VegaConfirm = .click, watchesLive: Bool = true) {
        self.enabled = enabled
        self.services = services
        self.brain = brain
        self.hearing = hearing
        self.speaking = speaking
        self.live = live
        self.search = search
        self.everyStep = everyStep
        self.remembers = remembers
        self.agent = agent
        self.confirm = confirm
        self.watchesLive = watchesLive
    }

    /// Settings saved by an older version may lack a part. It then has its first value.
    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self), first = VegaSettings()
        enabled = (try? box.decodeIfPresent(Bool.self, forKey: .enabled)) ?? first.enabled
        services = (try? box.decodeIfPresent([VegaService].self, forKey: .services)) ?? first.services
        brain = (try? box.decodeIfPresent(ModelPick.self, forKey: .brain)) ?? first.brain
        hearing = (try? box.decodeIfPresent(HearingChoice.self, forKey: .hearing)) ?? first.hearing
        speaking = (try? box.decodeIfPresent(SpeakingChoice.self, forKey: .speaking)) ?? first.speaking
        live = (try? box.decodeIfPresent(LiveChoice.self, forKey: .live)) ?? first.live
        search = (try? box.decodeIfPresent(Bool.self, forKey: .search)) ?? first.search
        everyStep = (try? box.decodeIfPresent(Bool.self, forKey: .everyStep)) ?? first.everyStep
        remembers = (try? box.decodeIfPresent(Bool.self, forKey: .remembers)) ?? first.remembers
        agent = (try? box.decodeIfPresent(VegaAgentChoice.self, forKey: .agent)) ?? first.agent
        confirm = (try? box.decodeIfPresent(VegaConfirm.self, forKey: .confirm)) ?? first.confirm
        watchesLive = (try? box.decodeIfPresent(Bool.self, forKey: .watchesLive)) ?? first.watchesLive
    }

    public func service(_ id: String) -> VegaService? { services.first { $0.id == id } }

    public func pick(for job: VegaJob) -> ModelPick {
        switch job {
        case .brain: brain
        case .hearing: hearing.pick
        case .speaking: speaking.pick
        case .live: live.pick
        }
    }
}

public extension VegaService {
    /// The spoken-conversation line of this service, if it has one.
    var liveKind: LiveKind? {
        switch ServiceAddress(address)?.host {
        case "generativelanguage.googleapis.com": .gemini
        case "api.openai.com": .openai
        default: nil
        }
    }
}

// MARK: What the parts that talk to a service need, put together from a service and a pick

public struct BrainChoice: Equatable, Sendable {
    public var format: ServiceFormat
    public var address: String
    public var model: String
    public init(format: ServiceFormat = .openai, address: String = "", model: String = "") {
        self.format = format
        self.address = address
        self.model = model
    }
}

public struct VoiceChoice: Equatable, Sendable {
    public var address: String
    public var hearingModel: String
    public var speakingModel: String
    public var speaker: String
    public init(address: String = "", hearingModel: String = "", speakingModel: String = "", speaker: String = "") {
        self.address = address
        self.hearingModel = hearingModel
        self.speakingModel = speakingModel
        self.speaker = speaker
    }
}

/// An address that may get a key: https anywhere, or plain http to a model that runs on this Mac.
public struct ServiceAddress: Equatable, Sendable {
    public let base: URL
    public init?(_ text: String) {
        var clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") { clean.removeLast() }
        guard let parts = URLComponents(string: clean), let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(),
              !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, let url = parts.url
        else { return nil }
        guard scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)) else { return nil }
        base = url
    }
    public var isLocal: Bool { base.scheme?.lowercased() == "http" }
    /// Names the saved key: a key belongs to a slot and a host, so a new address never gets the old key.
    public var host: String { (base.host() ?? "").lowercased() + (base.port.map { ":\($0)" } ?? "") }
    /// "chat/completions" after the base path.
    public func endpoint(_ path: String) -> URL { base.appending(path: path) }
}
