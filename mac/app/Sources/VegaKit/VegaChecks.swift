import Foundation

/// The real tester behind the settings page. It talks to the person's services only.
public struct VegaChecks: VegaTester {
    public init() {}

    /// Tries the model picked for this job with the key of its service.
    public func test(job: VegaJob, settings: VegaSettings, key: String) async throws -> String {
        let pick = settings.pick(for: job)
        guard !pick.service.isEmpty else { throw VegaFailure("Choose a model for this job first.") }
        guard let service = settings.service(pick.service) else {
            throw VegaFailure("That service isn't there any more.")
        }
        let model = pick.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if job != .live && model.isEmpty { throw VegaFailure("Choose a model for this job first.") }
        switch job {
        case .brain:
            let choice = BrainChoice(format: service.format, address: service.address, model: model)
            return try await ServiceCheck.test(choice: choice, key: key)
        case .hearing:
            let choice = VoiceChoice(address: service.address, hearingModel: model)
            return try await ServiceVoice.testHearing(choice: choice, key: key)
        case .speaking:
            let choice = VoiceChoice(address: service.address, speakingModel: model, speaker: settings.speaking.speaker)
            return try await ServiceVoice.testSpeaking(choice: choice, key: key)
        case .live:
            guard let line = service.liveKind else {
                throw VegaFailure("This service has no live conversation.")
            }
            switch line {
            case .gemini:
                return try await LiveTalk.test(key: key, model: model.isEmpty ? LiveTalk.model : model)
            case .openai:
                return try await OpenAILiveTalk.test(key: key, model: model.isEmpty ? OpenAILiveTalk.model : model)
            }
        }
    }

    /// One small search through TinyFish. The key goes only to TinyFish's own host.
    public func testSearch(key: String) async throws -> String {
        let found = try await TinyFish(key: key).find("Antcloud", news: false)
        return "Works. Found \(found.count) results."
    }

    /// Lists what this service offers, with what each model can do.
    public func models(service: VegaService, key: String) async throws -> [ModelInfo] {
        try await ServiceCheck.models(service: service, key: key)
    }
}
