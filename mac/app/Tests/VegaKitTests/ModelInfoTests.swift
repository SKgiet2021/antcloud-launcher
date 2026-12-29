import Foundation
import Testing
@testable import VegaKit

/// The model suite has its own script, so it never mixes answers with another suite.
final class ModelStub: ServiceStub, @unchecked Sendable {
    override class var storeName: String { "models" }
}

private let openAIService = VegaService(id: "openai", name: "OpenAI", format: .openai, address: "https://api.openai.com/v1")
private let anthropicService = VegaService(id: "anthropic", name: "Anthropic", format: .anthropic, address: "https://api.anthropic.com/v1")
private let googleService = VegaService(id: "google", name: "Google", format: .openai, address: "https://generativelanguage.googleapis.com/v1beta/openai")
private let commandCodeService = VegaService(id: "commandcode", name: "CommandCode", format: .openai, address: "https://api.commandcode.ai/provider/v1")
private let localService = VegaService(id: "ollama", name: "Ollama", format: .openai, address: "http://localhost:11434/v1")

private func find(_ id: String, in models: [ModelInfo]) throws -> ModelInfo {
    try #require(models.first { $0.id == id })
}

@Suite(.serialized) struct ModelInfoTests {
    // MARK: Reading names and the catalogue

    @Test func plainNameIsLowerCaseAfterTheLastSlashWithoutItsTag() {
        #expect(ModelCatalogue.plain("deepseek/deepseek-v4.1-flash") == "deepseek-v4.1-flash")
        #expect(ModelCatalogue.plain("Qwen/Qwen3-VL:8B") == "qwen3-vl")
        #expect(ModelCatalogue.plain("gpt-4o:latest") == "gpt-4o")
        #expect(ModelCatalogue.plain("models/gemini-4-live") == "gemini-4-live")
        #expect(ModelCatalogue.plain("plain-name") == "plain-name")
    }

    @Test func realNamesGetTheirKindsModalitiesAndFits() throws {
        // Live lines: OpenAI's realtime and Google's live.
        let realtime = ModelCatalogue.info(id: "gpt-realtime-2.1", name: nil, context: nil, told: nil, service: openAIService)
        #expect(realtime.kind == .live)
        #expect(realtime.known)
        #expect(realtime.takes == [.text, .audio])
        #expect(realtime.gives == [.text, .audio])
        #expect(realtime.fits.contains(.live))
        #expect(realtime.suggested.contains(.live))
        #expect(!ModelCatalogue.info(id: "gpt-realtime-2.1", name: nil, context: nil, told: nil, service: anthropicService).fits.contains(.live))

        // A live transcription line is for living talk, not plain hearing.
        let liveTranscribe = ModelCatalogue.info(id: "gpt-live-transcribe", name: nil, context: nil, told: nil, service: openAIService)
        #expect(liveTranscribe.kind == .hears)
        #expect(liveTranscribe.known)
        #expect(liveTranscribe.takes == [.audio])
        #expect(liveTranscribe.gives == [.text])
        #expect(!liveTranscribe.fits.contains(.hearing))
        #expect(!liveTranscribe.fits.contains(.live))

        // Plain transcription is suggested for hearing on an OpenAI-shaped service.
        let transcribe = ModelCatalogue.info(id: "gpt-transcribe", name: nil, context: nil, told: nil, service: openAIService)
        #expect(transcribe.kind == .hears)
        #expect(transcribe.takes == [.audio])
        #expect(transcribe.gives == [.text])
        #expect(transcribe.fits.contains(.hearing))
        #expect(transcribe.suggested == [.hearing])
        let transcribeAnthropic = ModelCatalogue.info(id: "gpt-transcribe", name: nil, context: nil, told: nil, service: anthropicService)
        #expect(!transcribeAnthropic.fits.contains(.hearing))
        #expect(transcribeAnthropic.suggested.isEmpty)

        // Text to speech.
        let speech = ModelCatalogue.info(id: "tts-1", name: nil, context: nil, told: nil, service: openAIService)
        #expect(speech.kind == .speaks)
        #expect(speech.known)
        #expect(speech.takes == [.text])
        #expect(speech.gives == [.audio])
        #expect(speech.fits.contains(.speaking))
        #expect(speech.suggested.isEmpty)
        #expect(!ModelCatalogue.info(id: "tts-1", name: nil, context: nil, told: nil, service: anthropicService).fits.contains(.speaking))

        // Whisper hears.
        let whisper = ModelCatalogue.info(id: "whisper-large-v3", name: nil, context: nil, told: nil, service: openAIService)
        #expect(whisper.kind == .hears)
        #expect(whisper.takes == [.audio])
        #expect(whisper.gives == [.text])
        #expect(whisper.known)
        #expect(whisper.fits.contains(.hearing))

        // Google's live line: not in the catalogue, decided by its name, and its modalities are a guess.
        let geminiLive = ModelCatalogue.info(id: "gemini-4-live", name: nil, context: nil, told: nil, service: googleService)
        #expect(geminiLive.kind == .live)
        #expect(geminiLive.known)
        #expect(geminiLive.takes == [.text, .audio])
        #expect(geminiLive.gives == [.text, .audio])
        #expect(geminiLive.fits.contains(.live))
        #expect(geminiLive.suggested.contains(.live))
        let geminiLiveOnOpenAI = ModelCatalogue.info(id: "gemini-4-live", name: nil, context: nil, told: nil, service: openAIService)
        #expect(geminiLiveOnOpenAI.kind == .live)
        #expect(!geminiLiveOnOpenAI.fits.contains(.live))
        #expect(geminiLiveOnOpenAI.suggested.isEmpty)
        let duplex = ModelCatalogue.info(id: "gemini-4-live-duplex", name: nil, context: nil, told: nil, service: googleService)
        #expect(duplex.kind == .live)
        #expect(!duplex.fits.contains(.live))

        // Live translation is nothing Vega can use.
        let translate = ModelCatalogue.info(id: "gemini-4-live-translate", name: nil, context: nil, told: nil, service: googleService)
        #expect(translate.kind == .other)
        #expect(translate.known)
        #expect(translate.fits.isEmpty)
        #expect(translate.suggested.isEmpty)

        // A catalogue chat model that sees pictures and fits the brain.
        let geminiFlash = ModelCatalogue.info(id: "gemini-3.8-flash", name: nil, context: nil, told: nil, service: googleService)
        #expect(geminiFlash.kind == .chat)
        #expect(geminiFlash.known)
        #expect(geminiFlash.takes.contains(.image))
        #expect(geminiFlash.gives == [.text])
        #expect(geminiFlash.fits.contains(.brain))
        #expect(geminiFlash.suggested == [.brain])

        // Claude fits the brain and is suggested on Anthropic's own host.
        let claude = ModelCatalogue.info(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", context: nil, told: nil, service: anthropicService)
        #expect(claude.kind == .chat)
        #expect(claude.name == "Claude Sonnet 5.6")
        #expect(claude.takes.contains(.image))
        #expect(claude.takes.contains(.file))
        #expect(claude.gives == [.text])
        #expect(claude.known)
        #expect(claude.fits.contains(.brain))
        #expect(claude.suggested == [.brain])
        #expect(ModelCatalogue.info(id: "claude-sonnet-5-6", name: nil, context: nil, told: nil, service: openAIService).suggested.isEmpty)

        // Our own correction: DeepSeek on CommandCode sees pictures.
        let deepseek = ModelCatalogue.info(id: "deepseek/deepseek-v4.1-flash", name: nil, context: nil, told: nil, service: commandCodeService)
        #expect(deepseek.kind == .chat)
        #expect(deepseek.takes == [.text, .image])
        #expect(deepseek.gives == [.text])
        #expect(deepseek.known)
        #expect(deepseek.fits.contains(.brain))
        #expect(deepseek.suggested == [.brain])

        // Embeddings are other; no job fits.
        let embedding = ModelCatalogue.info(id: "text-embedding-3-large", name: nil, context: nil, told: nil, service: openAIService)
        #expect(embedding.kind == .other)
        #expect(embedding.known)
        #expect(embedding.fits.isEmpty)
        #expect(embedding.suggested.isEmpty)

        // A name nobody knows is a guess, and still fits the brain so the person can try.
        let unknown = ModelCatalogue.info(id: "my-own-model", name: nil, context: nil, told: nil, service: openAIService)
        #expect(unknown.kind == .chat)
        #expect(unknown.takes == [.text])
        #expect(unknown.gives == [.text])
        #expect(!unknown.known)
        #expect(unknown.fits.contains(.brain))
        #expect(unknown.suggested.isEmpty)
        #expect(unknown.name == "my-own-model")
    }

    @Test func catalogueIgnoresTrailingDatesAndLineTags() {
        for id in ["gemini-3.8-flash-20260304", "gemini-3.8-flash-2026-03-04", "gemini-3.8-flash-1017", "gemini-3.8-flash-latest", "gemini-3.8-flash-preview"] {
            let model = ModelCatalogue.info(id: id, name: nil, context: nil, told: nil, service: googleService)
            #expect(model.known, "\(id) should be known")
            #expect(model.kind == .chat, "\(id) should be chat")
            #expect(model.takes.contains(.image), "\(id) should see pictures")
            // Only the plain name is suggested, so a list never shows five suggestions for one model.
            #expect(model.suggested.isEmpty, "\(id) should not be suggested")
            #expect(model.fits.contains(.brain), "\(id) should fit the brain")
        }
    }

    @Test func suggestionsFollowTheHost() {
        let openAI = ModelCatalogue.info(id: "gpt-6.2-sol", name: nil, context: nil, told: nil, service: openAIService)
        #expect(openAI.fits.contains(.brain))
        #expect(openAI.suggested == [.brain])
        let commandCode = ModelCatalogue.info(id: "deepseek/deepseek-v4.1-flash", name: nil, context: nil, told: nil, service: commandCodeService)
        #expect(commandCode.suggested == [.brain])
        let local = ModelCatalogue.info(id: "qwen3-vl:8b", name: nil, context: nil, told: nil, service: localService)
        #expect(local.plainNameForTests == "qwen3-vl")
        #expect(local.known)
        #expect(local.takes.contains(.image))
        #expect(local.fits.contains(.brain))
        #expect(local.suggested == [.brain])
        let localOther = ModelCatalogue.info(id: "llama3:8b", name: nil, context: nil, told: nil, service: localService)
        #expect(!localOther.suggested.contains(.brain))
    }

    // MARK: What services say

    @Test func anthropicItemsTellNamesContextAndCapabilitiesAndPage() async throws {
        let firstPage: [String: Any] = [
            "data": [
                ["id": "claude-opus-4-6", "display_name": "Claude Opus 4.6", "max_input_tokens": 200_000,
                 "capabilities": ["image_input": ["supported": true], "pdf_input": ["supported": true]]],
                ["id": "claude-haiku-4-5", "display_name": "Claude Haiku 4.5", "max_input_tokens": 200_000,
                 "capabilities": ["image_input": ["supported": false]]],
            ],
            "has_more": true,
            "last_id": "claude-haiku-4-5",
        ]
        let secondPage: [String: Any] = [
            "data": [
                ["id": "claude-text", "capabilities": ["pdf_input": ["supported": true]]],
            ],
            "has_more": false,
        ]
        ModelStub.queue([.response(status: 200, body: jsonData(firstPage)), .response(status: 200, body: jsonData(secondPage))])
        let models = try await ServiceCheck.models(service: anthropicService, key: "sk-ant-key", pause: noPause, protocols: [ModelStub.self])
        #expect(models.count == 3)
        let records = ModelStub.records
        #expect(records.count == 2)
        #expect(records[0].url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        let secondURL = try #require(records[1].url?.absoluteString)
        #expect(secondURL.contains("after_id=claude-haiku-4-5"))
        #expect(secondURL.contains("limit=1000"))
        #expect(records[1].header("x-api-key") == "sk-ant-key")

        let opus = try find("claude-opus-4-6", in: models)
        #expect(opus.name == "Claude Opus 4.6")
        #expect(opus.context == 200_000)
        #expect(opus.takes == [.text, .image, .file])
        #expect(opus.gives == [.text])
        #expect(opus.kind == .chat)
        #expect(opus.known)
        #expect(opus.fits.contains(.brain))

        let haiku = try find("claude-haiku-4-5", in: models)
        #expect(haiku.name == "Claude Haiku 4.5")
        #expect(haiku.takes == [.text])
        #expect(!haiku.fits.contains(.brain))

        let text = try find("claude-text", in: models)
        #expect(text.name == "claude-text")
        #expect(text.context == nil)
        #expect(text.takes == [.text, .file])
    }

    @Test func anthropicStopsAfterFivePages() async throws {
        let pages: [ServiceStub.Reply] = (0..<6).map { index -> ServiceStub.Reply in
            .response(status: 200, body: jsonData([
                "data": [["id": "claude-page-\(index)"]],
                "has_more": true,
                "last_id": "claude-page-\(index)",
            ]))
        }
        ModelStub.queue(pages)
        let models = try await ServiceCheck.models(service: anthropicService, key: "sk-ant-key", pause: noPause, protocols: [ModelStub.self])
        #expect(ModelStub.records.count == 5)
        #expect(models.count == 5)
        #expect(models.map(\.id).contains("claude-page-4"))
        #expect(!models.map(\.id).contains("claude-page-5"))
    }

    @Test func openRouterArchitectureTellsWhatAModelTakesAndGives() async throws {
        let openRouter = VegaService(id: "openrouter", name: "OpenRouter", format: .openai, address: "https://openrouter.ai/api/v1")
        let data: [String: Any] = [
            "data": [
                ["id": "openai/gpt-4o", "name": "GPT-4o", "context_length": 128_000,
                 "architecture": ["input_modalities": ["text", "image", "file"], "output_modalities": ["text"]]],
                ["id": "some/voice-line", "name": "Voice", "context_length": 4096,
                 "architecture": ["input_modalities": ["text"], "output_modalities": ["speech"]]],
                ["id": "some/ear-line", "name": "Ear",
                 "architecture": ["input_modalities": ["audio"], "output_modalities": ["transcription"]]],
                ["id": "openai/text-embedding-3-large", "name": "Embedding",
                 "architecture": ["input_modalities": ["text"], "output_modalities": ["embeddings"]]],
                ["id": "some/image-model", "name": "Picture Maker",
                 "architecture": ["input_modalities": ["text"], "output_modalities": ["image"]]],
                ["id": "some/video-model", "name": "Video Maker",
                 "architecture": ["input_modalities": ["text", "image"], "output_modalities": ["video"]]],
            ],
        ]
        ModelStub.queue([.response(status: 200, body: jsonData(data))])
        let models = try await ServiceCheck.models(service: openRouter, key: "sk-or-key", pause: noPause, protocols: [ModelStub.self])
        let record = try #require(ModelStub.records.first)
        #expect(record.url?.absoluteString == "https://openrouter.ai/api/v1/models?output_modalities=all")
        #expect(record.header("Authorization") == "Bearer sk-or-key")

        let gpt = try find("openai/gpt-4o", in: models)
        #expect(gpt.name == "GPT-4o")
        #expect(gpt.context == 128_000)
        #expect(gpt.kind == .chat)
        #expect(gpt.takes == [.text, .image, .file])
        #expect(gpt.gives == [.text])
        #expect(gpt.known)
        #expect(gpt.fits.contains(.brain))

        let voice = try find("some/voice-line", in: models)
        #expect(voice.kind == .speaks)
        #expect(voice.gives == [.audio])
        #expect(voice.fits.contains(.speaking))

        let ear = try find("some/ear-line", in: models)
        #expect(ear.kind == .hears)
        #expect(ear.takes == [.audio])
        #expect(ear.gives == [.text])
        #expect(ear.fits.contains(.hearing))

        let embedding = try find("openai/text-embedding-3-large", in: models)
        #expect(embedding.kind == .other)
        #expect(embedding.fits.isEmpty)
        let image = try find("some/image-model", in: models)
        #expect(image.kind == .other)
        #expect(image.fits.isEmpty)
        let video = try find("some/video-model", in: models)
        #expect(video.kind == .other)
        #expect(video.fits.isEmpty)
    }

    @Test func googleNativeListUsesTheHeaderAndNeverPutsTheKeyInTheAddress() async throws {
        let data: [String: Any] = [
            "models": [
                ["name": "models/gemini-4-live", "displayName": "Gemini 4 Live", "inputTokenLimit": 1_048_576,
                 "supportedGenerationMethods": ["bidiGenerateContent"]],
                ["name": "models/gemini-3.8-flash", "displayName": "Gemini 3.8 Flash", "inputTokenLimit": 1_000_000,
                 "supportedGenerationMethods": ["generateContent"]],
                ["name": "models/embedding-001", "displayName": "Embedding",
                 "supportedGenerationMethods": ["embedContent"]],
            ],
        ]
        ModelStub.queue([.response(status: 200, body: jsonData(data))])
        let key = "sk-google-key-123"
        let models = try await ServiceCheck.models(service: googleService, key: key, pause: noPause, protocols: [ModelStub.self])
        let record = try #require(ModelStub.records.first)
        #expect(ModelStub.records.count == 1)
        #expect(record.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")
        #expect(record.header("x-goog-api-key") == key)
        #expect(record.url?.absoluteString.contains(key) == false)
        #expect(record.body.isEmpty)

        let live = try find("gemini-4-live", in: models)
        #expect(live.name == "Gemini 4 Live")
        #expect(live.context == 1_048_576)
        #expect(live.kind == .live)
        #expect(live.fits.contains(.live))
        #expect(live.suggested.contains(.live))

        let flash = try find("gemini-3.8-flash", in: models)
        #expect(flash.name == "Gemini 3.8 Flash")
        #expect(flash.context == 1_000_000)
        #expect(flash.kind == .chat)
        #expect(flash.takes.contains(.image))
        #expect(flash.fits.contains(.brain))
        #expect(flash.suggested == [.brain])

        let embedding = try find("embedding-001", in: models)
        #expect(embedding.kind == .other)
        #expect(embedding.known)
        #expect(embedding.fits.isEmpty)
        #expect(!models.map(\.id).contains("models/gemini-3.8-flash"))
    }

    @Test func googleFallsBackToTheOpenAIListWhenItsOwnFails() async throws {
        ModelStub.queue([
            .response(status: 404),
            .response(status: 200, body: jsonData(["data": [["id": "gemini-3.8-flash", "name": "Gemini 3.8 Flash"]]])),
        ])
        let models = try await ServiceCheck.models(service: googleService, key: "sk-google-key-123", pause: noPause, protocols: [ModelStub.self])
        let records = ModelStub.records
        #expect(records.count == 2)
        #expect(records[0].url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")
        #expect(records[1].url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/models")
        #expect(records[1].header("Authorization") == "Bearer sk-google-key-123")
        #expect(models.map(\.id) == ["gemini-3.8-flash"])
        #expect(models.first?.suggested == [.brain])
    }

    @Test func ollamaTagsTellCapabilitiesAndContext() async throws {
        let data: [String: Any] = [
            "models": [
                ["name": "qwen3-vl:8b", "capabilities": ["completion", "vision", "tools"], "details": ["context_length": 32_768]],
                ["name": "text-only:latest", "capabilities": ["completion"], "details": ["context_length": 8_192]],
                ["name": "nomic-embed-text:latest", "capabilities": ["embedding"]],
                ["name": "tts-1:latest", "capabilities": ["speech"]],
                ["name": "mystery:7b"],
            ],
        ]
        ModelStub.queue([.response(status: 200, body: jsonData(data))])
        let models = try await ServiceCheck.models(service: localService, key: "", pause: noPause, protocols: [ModelStub.self])
        let record = try #require(ModelStub.records.first)
        #expect(ModelStub.records.count == 1)
        #expect(record.url?.absoluteString == "http://localhost:11434/api/tags")
        #expect(record.header("Authorization") == nil)

        let qwen = try find("qwen3-vl:8b", in: models)
        #expect(qwen.context == 32_768)
        #expect(qwen.takes == [.text, .image])
        #expect(qwen.gives == [.text])
        #expect(qwen.kind == .chat)
        #expect(qwen.known)
        #expect(qwen.fits.contains(.brain))
        #expect(qwen.suggested == [.brain])

        let textOnly = try find("text-only:latest", in: models)
        #expect(textOnly.context == 8_192)
        #expect(textOnly.takes == [.text])
        #expect(textOnly.gives == [.text])
        #expect(textOnly.known)
        #expect(textOnly.kind == .chat)
        #expect(!textOnly.fits.contains(.brain))

        let embedding = try find("nomic-embed-text:latest", in: models)
        #expect(embedding.kind == .other)
        #expect(embedding.known)
        #expect(embedding.fits.isEmpty)

        let speech = try find("tts-1:latest", in: models)
        #expect(speech.kind == .speaks)
        #expect(speech.gives == [.audio])
        #expect(speech.fits.contains(.speaking))

        let mystery = try find("mystery:7b", in: models)
        #expect(!mystery.known)
        #expect(mystery.kind == .chat)
        #expect(mystery.takes == [.text])
        #expect(mystery.gives == [.text])
        #expect(mystery.fits.contains(.brain))
    }

    @Test func ollamaFallsBackToOpenAIListForLMStudio() async throws {
        let lmStudio = VegaService(id: "lmstudio", name: "LM Studio", format: .openai, address: "http://127.0.0.1:1234/v1")
        ModelStub.queue([
            .response(status: 200, body: jsonData(["data": [["id": "not-ollama"]]])),
            .response(status: 200, body: jsonData(["data": [["id": "local-model", "name": "Local Model"]]])),
        ])
        let models = try await ServiceCheck.models(service: lmStudio, key: "", pause: noPause, protocols: [ModelStub.self])
        let records = ModelStub.records
        #expect(records.count == 2)
        #expect(records[0].url?.absoluteString == "http://127.0.0.1:1234/api/tags")
        #expect(records[1].url?.absoluteString == "http://127.0.0.1:1234/v1/models")
        #expect(models.map(\.id) == ["local-model"])
        #expect(models.first?.name == "Local Model")
    }

    @Test func plainOpenAIListUsesNamesAndContext() async throws {
        let groq = VegaService(id: "groq", name: "Groq", format: .openai, address: "https://api.groq.com/openai/v1")
        let data: [String: Any] = [
            "data": [
                ["id": "llama-3.3-70b", "name": "Llama 3.3 70B", "context_length": 131_072],
                ["id": "whisper-large-v3", "display_name": "Whisper Large", "context_length": 448],
                ["id": "gpt-4o"],
            ],
        ]
        ModelStub.queue([.response(status: 200, body: jsonData(data))])
        let models = try await ServiceCheck.models(service: groq, key: "sk-groq-key-123", pause: noPause, protocols: [ModelStub.self])
        let record = try #require(ModelStub.records.first)
        #expect(record.url?.absoluteString == "https://api.groq.com/openai/v1/models")
        #expect(record.header("Authorization") == "Bearer sk-groq-key-123")

        let llama = try find("llama-3.3-70b", in: models)
        #expect(llama.name == "Llama 3.3 70B")
        #expect(llama.context == 131_072)
        #expect(llama.kind == .chat)

        let whisper = try find("whisper-large-v3", in: models)
        #expect(whisper.name == "Whisper Large")
        #expect(whisper.context == 448)
        #expect(whisper.kind == .hears)
        #expect(whisper.fits.contains(.hearing))

        let four = try find("gpt-4o", in: models)
        #expect(four.name == "gpt-4o")
        #expect(four.context == nil)
        #expect(four.known)
    }

    @Test func modelsSortSuggestedThenFittingThenKnownAndByNameNumericAware() async throws {
        let data: [String: Any] = [
            "data": [
                ["id": "text-embedding-3-large", "name": "Zzz Embedding"],
                ["id": "model-10", "name": "Model 10"],
                ["id": "model-2", "name": "model 2"],
                ["id": "model-2", "name": "model 2"],
                ["id": "apple-model", "name": "Apple model"],
                ["id": "gpt-6.2-sol", "name": "Zeta Brain"],
                ["id": "gpt-transcribe", "name": "Alpha Transcribe"],
            ],
        ]
        ModelStub.queue([.response(status: 200, body: jsonData(data))])
        let models = try await ServiceCheck.models(service: openAIService, key: testKey, pause: noPause, protocols: [ModelStub.self])
        #expect(models.count == 6)
        #expect(models.map(\.name) == ["Alpha Transcribe", "Zeta Brain", "Apple model", "model 2", "Model 10", "Zzz Embedding"])
    }
}

private extension ModelInfo {
    var plainNameForTests: String { ModelCatalogue.plain(id) }
}
