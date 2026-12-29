import Foundation
import Testing
@testable import Vega
@testable import VegaKit

/// Pretends to be `/usr/bin/security`: keeps entries in memory so no test touches the real Keychain.
private final class SupplyKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private var calls: [(arguments: [String], input: String?)] = []
    /// Makes every key read take a moment, so two calls can really be in flight at once.
    private let readDelay: Duration?

    init(readDelay: Duration? = nil) {
        self.readDelay = readDelay
    }

    func run(_ arguments: [String], _ input: String?) async throws -> VegaKeys.Outcome {
        if arguments.first == "find-generic-password", let readDelay {
            try await Task.sleep(for: readDelay)
        }
        return perform(arguments, input)
    }

    private func perform(_ arguments: [String], _ input: String?) -> VegaKeys.Outcome {
        lock.lock()
        defer { lock.unlock() }
        calls.append((arguments, input))
        guard let verb = arguments.first else { return VegaKeys.Outcome(status: 1) }
        switch verb {
        case "-i":
            guard let input else { return VegaKeys.Outcome(status: 1) }
            let words = SupplyKeychain.words(input)
            guard words.first == "add-generic-password",
                  let account = SupplyKeychain.value(of: "-a", in: words),
                  let service = SupplyKeychain.value(of: "-s", in: words),
                  let hex = SupplyKeychain.value(of: "-X", in: words),
                  let bytes = SupplyKeychain.bytes(fromHex: hex)
            else { return VegaKeys.Outcome(status: 1) }
            storage["\(account)|\(service)"] = String(decoding: bytes, as: UTF8.self)
            return VegaKeys.Outcome(status: 0)
        case "find-generic-password":
            guard let account = SupplyKeychain.value(of: "-a", in: arguments),
                  let service = SupplyKeychain.value(of: "-s", in: arguments)
            else { return VegaKeys.Outcome(status: 1) }
            if let stored = storage["\(account)|\(service)"] {
                return VegaKeys.Outcome(status: 0, output: Data((stored + "\n").utf8))
            }
            return VegaKeys.Outcome(status: 44)
        case "delete-generic-password":
            guard let account = SupplyKeychain.value(of: "-a", in: arguments),
                  let service = SupplyKeychain.value(of: "-s", in: arguments)
            else { return VegaKeys.Outcome(status: 1) }
            if storage.removeValue(forKey: "\(account)|\(service)") != nil { return VegaKeys.Outcome(status: 0) }
            return VegaKeys.Outcome(status: 44)
        default:
            return VegaKeys.Outcome(status: 1)
        }
    }

    /// The accounts of every key read so far.
    func reads() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls.filter { $0.arguments.first == "find-generic-password" }.compactMap { SupplyKeychain.value(of: "-a", in: $0.arguments) }
    }

    /// Splits a command line the way the security tool does: quotes hold a word together.
    private static func words(_ line: String) -> [String] {
        var out: [String] = [], current = "", quoted = false, escaped = false
        for character in line {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" && quoted {
                escaped = true
                continue
            }
            if character == "\"" {
                quoted.toggle()
                continue
            }
            if (character == " " || character == "\n" || character == "\t") && !quoted {
                if !current.isEmpty {
                    out.append(current)
                    current = ""
                }
                continue
            }
            current.append(character)
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private static func value(of flag: String, in words: [String]) -> String? {
        guard let index = words.firstIndex(of: flag), words.indices.contains(index + 1) else { return nil }
        return words[index + 1]
    }

    private static func bytes(fromHex hex: String) -> [UInt8]? {
        let characters = Array(hex)
        guard !characters.isEmpty, characters.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = 0
        while index < characters.count {
            guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else { return nil }
            bytes.append(byte)
            index += 2
        }
        return bytes
    }
}

@Suite("Supply")
@MainActor
struct SupplyTests {
    private let openAI = "https://api.openai.com/v1"
    private let anthropic = "https://api.anthropic.com/v1"
    private let gemini = "https://generativelanguage.googleapis.com/v1beta/openai"
    private let local = "http://localhost:11434/v1"
    private let searchAddress = "https://api.search.tinyfish.ai"

    private func makeStore(delay: Duration? = nil) -> (store: SupplyKeychain, keys: VegaKeys) {
        let store = SupplyKeychain(readDelay: delay)
        let keys = VegaKeys(service: "Antcloud Vega Supply Test", runner: { [store] arguments, input in
            try await store.run(arguments, input)
        })
        return (store, keys)
    }

    private func expectNoKey(_ work: () async throws -> Void) async {
        do {
            try await work()
            Issue.record("expected PilotError.noKey")
        } catch let error as PilotError {
            guard case .noKey = error else {
                Issue.record("expected PilotError.noKey, got \(error)")
                return
            }
        } catch {
            Issue.record("expected PilotError.noKey, got \(error)")
        }
    }

    private func expectFailure(_ work: () async throws -> Void, mentions words: [String]) async {
        do {
            try await work()
            Issue.record("expected a failure")
        } catch let failure as VegaFailure {
            for word in words {
                #expect(failure.message.contains(word), "the sentence should mention \(word): \(failure.message)")
            }
        } catch {
            Issue.record("expected a VegaFailure, got \(error)")
        }
    }

    // MARK: Brain

    @Test func brainNeedsAPickedModelItsServiceAndItsKey() async throws {
        let (_, keys) = makeStore()
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        var settings = VegaSettings()
        settings.services = [open]
        let supply = Supply(settings: settings, keys: keys)

        // Nothing is picked yet.
        #expect(!supply.isReady)
        #expect(supply.brainName == "")
        await expectNoKey { _ = try await supply.brain() }

        // The service and model are picked, but no key is saved.
        settings.brain = ModelPick(service: "openai", model: "gpt-5")
        supply.update(settings)
        #expect(supply.isReady)
        #expect(supply.brainName == "My OpenAI")
        await expectNoKey { _ = try await supply.brain() }

        // With the key saved, the brain is made.
        try await keys.save("sk-first-12345678", id: "openai", address: openAI)
        _ = try await supply.brain()

        // A model with only spaces is no pick.
        var emptyModel = settings
        emptyModel.brain.model = "  "
        supply.update(emptyModel)
        #expect(!supply.isReady)
        await expectNoKey { _ = try await supply.brain() }

        // A pick that names a service which is not there is no pick either.
        var gone = settings
        gone.services = []
        supply.update(gone)
        #expect(!supply.isReady)
        #expect(supply.brainName == "")
        await expectNoKey { _ = try await supply.brain() }
    }

    @Test func theBrainIsReusedWhileServiceModelAndKeyStayTheSame() async throws {
        let (store, keys) = makeStore(delay: .milliseconds(30))
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        var settings = VegaSettings()
        settings.services = [open]
        settings.brain = ModelPick(service: "openai", model: "gpt-5")
        try await keys.save("sk-same-12345678", id: "openai", address: openAI)
        let supply = Supply(settings: settings, keys: keys)

        let first = try await supply.brain()
        let second = try await supply.brain()
        #expect(first.conversation == second.conversation)
        // The key is read at that moment, not kept from the call before.
        #expect(store.reads().filter { $0 == "openai@api.openai.com" }.count >= 2)

        // Two calls at once share one brain as well.
        async let one = supply.brain()
        async let two = supply.brain()
        let (left, right) = try await (one, two)
        #expect(left.conversation == first.conversation)
        #expect(right.conversation == first.conversation)
    }

    @Test func aChangedKeyOrModelMakesANewBrain() async throws {
        let (_, keys) = makeStore()
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        var settings = VegaSettings()
        settings.services = [open]
        settings.brain = ModelPick(service: "openai", model: "gpt-5")
        try await keys.save("sk-first-12345678", id: "openai", address: openAI)
        let supply = Supply(settings: settings, keys: keys)

        let first = try await supply.brain()
        try await keys.save("sk-second-87654321", id: "openai", address: openAI)
        let withNewKey = try await supply.brain()
        #expect(withNewKey.conversation != first.conversation)

        settings.brain.model = "gpt-6"
        supply.update(settings)
        let withNewModel = try await supply.brain()
        #expect(withNewModel.conversation != withNewKey.conversation)

        let again = try await supply.brain()
        #expect(again.conversation == withNewModel.conversation)
    }

    @Test func aRemovedKeyOrServiceStopsWorkingThroughTheKeptBrain() async throws {
        let (_, keys) = makeStore()
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        var settings = VegaSettings()
        settings.services = [open]
        settings.brain = ModelPick(service: "openai", model: "gpt-5")
        try await keys.save("sk-first-12345678", id: "openai", address: openAI)
        let supply = Supply(settings: settings, keys: keys)

        let first = try await supply.brain()
        // Taking the key away stops the kept brain.
        try await keys.remove(id: "openai", address: openAI)
        await expectNoKey { _ = try await supply.brain() }
        // Saving the key again makes a fresh brain, not the one that was let go.
        try await keys.save("sk-first-12345678", id: "openai", address: openAI)
        let second = try await supply.brain()
        #expect(second.conversation != first.conversation)

        // A service that left the settings stops working too, even with its pick still written down.
        var gone = settings
        gone.services = []
        supply.update(gone)
        await expectNoKey { _ = try await supply.brain() }
        #expect(!supply.isReady)
        #expect(supply.brainName == "")
    }

    @Test func aModelOnThisMacNeedsNoKey() async throws {
        let (store, keys) = makeStore()
        let onThisMac = VegaService(id: "local", name: "On this Mac", format: .openai, address: local)
        var settings = VegaSettings()
        settings.services = [onThisMac]
        settings.brain = ModelPick(service: "local", model: "qwen3-vl")
        settings.hearing = HearingChoice(how: .service, pick: ModelPick(service: "local", model: "whisper-1"))
        settings.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: "local", model: "tts-1"), speaker: "alloy")
        let supply = Supply(settings: settings, keys: keys)

        let brain = try await supply.brain()
        #expect(!brain.conversation.isEmpty)
        let heard = try await supply.hearing()
        #expect(heard?.canHear == true)
        let spoken = try await supply.speaking()
        switch spoken {
        case .service(let voice):
            #expect(voice.canSpeak)
        default:
            Issue.record("expected a service voice")
        }
        #expect(store.reads().contains("local@localhost:11434"))
    }

    // MARK: Hearing and speaking

    @Test func hearingIsNilForThisMacAndThePickedServiceOtherwise() async throws {
        let (_, keys) = makeStore()
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        var settings = VegaSettings()
        settings.services = [open]
        let supply = Supply(settings: settings, keys: keys)

        let onThisMac = try await supply.hearing()
        #expect(onThisMac == nil)

        settings.hearing = HearingChoice(how: .service, pick: ModelPick(service: "openai", model: "whisper-1"))
        supply.update(settings)
        await expectFailure({ _ = try await supply.hearing() }, mentions: ["key", "Settings, Vega"])

        try await keys.save("sk-voice-12345678", id: "openai", address: openAI)
        let maybeVoice = try await supply.hearing()
        let voice = try #require(maybeVoice)
        #expect(voice.canHear)
        #expect(!voice.canSpeak)

        // Without a model there is nothing to hear with.
        var noModel = settings
        noModel.hearing.pick.model = ""
        supply.update(noModel)
        await expectFailure({ _ = try await supply.hearing() }, mentions: ["Settings, Vega"])
    }

    @Test func speakingFollowsTheChoice() async throws {
        let (_, keys) = makeStore()
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        var settings = VegaSettings()
        settings.services = [open]
        let supply = Supply(settings: settings, keys: keys)

        let off = try await supply.speaking()
        if case .off = off {} else { Issue.record("expected off") }

        settings.speaking = SpeakingChoice(how: .mac, pick: ModelPick(), speaker: "")
        supply.update(settings)
        let mac = try await supply.speaking()
        if case .mac = mac {} else { Issue.record("expected this Mac's voice") }

        settings.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: "openai", model: "tts-1"), speaker: "nova")
        supply.update(settings)
        await expectFailure({ _ = try await supply.speaking() }, mentions: ["key", "Settings, Vega"])

        try await keys.save("sk-voice-12345678", id: "openai", address: openAI)
        let line = try await supply.speaking()
        switch line {
        case .off, .mac:
            Issue.record("expected a service voice")
        case .service(let voice):
            #expect(voice.canSpeak)
            #expect(!voice.canHear)
        }

        // Without a model there is nothing to speak with.
        var noModel = settings
        noModel.speaking.pick.model = ""
        supply.update(noModel)
        await expectFailure({ _ = try await supply.speaking() }, mentions: ["Settings, Vega"])
    }

    // MARK: Live

    @Test func liveUsesTheRightLineForTheKindOfService() async throws {
        let (_, keys) = makeStore()
        let google = VegaService(id: "google", name: "My Google", format: .openai, address: gemini)
        let open = VegaService(id: "openai", name: "My OpenAI", format: .openai, address: openAI)
        let plain = VegaService(id: "anthropic", name: "My Anthropic", format: .anthropic, address: anthropic)
        var settings = VegaSettings()
        settings.services = [google, open, plain]
        let supply = Supply(settings: settings, keys: keys)

        #expect(!supply.hasLive)
        #expect(supply.liveCompany == "")

        // Google's service offers Gemini's line.
        settings.live = LiveChoice(on: true, pick: ModelPick(service: "google", model: "gemini-4-live"), speaker: "Puck")
        supply.update(settings)
        #expect(supply.hasLive)
        #expect(supply.liveCompany == "Google")
        await expectFailure({ _ = try await supply.live(web: true) }, mentions: ["key", "Settings, Vega"])
        try await keys.save("sk-google-12345678", id: "google", address: gemini)
        let geminiLine = try await supply.live(web: true)
        #expect(geminiLine is LiveTalk)
        if let talk = geminiLine as? LiveTalk { await talk.close() }

        // OpenAI's service offers OpenAI's line, with the default model when none is named.
        settings.live = LiveChoice(on: true, pick: ModelPick(service: "openai", model: ""), speaker: "")
        supply.update(settings)
        #expect(supply.hasLive)
        #expect(supply.liveCompany == "OpenAI")
        try await keys.save("sk-openai-12345678", id: "openai", address: openAI)
        let openLine = try await supply.live(web: false)
        #expect(openLine is OpenAILiveTalk)
        if let talk = openLine as? OpenAILiveTalk { await talk.close() }

        // A service without a live line is not offered, even when the pick names it.
        try await keys.save("sk-anthropic-12345678", id: "anthropic", address: anthropic)
        settings.live = LiveChoice(on: true, pick: ModelPick(service: "anthropic", model: "claude-sonnet-5-6"), speaker: "")
        supply.update(settings)
        #expect(!supply.hasLive)
        #expect(supply.liveCompany == "")
        await expectFailure({ _ = try await supply.live(web: false) }, mentions: ["live conversation", "Settings, Vega"])

        // Off is off, though the company of the picked line is still known.
        settings.live = LiveChoice(on: false, pick: ModelPick(service: "openai", model: "gpt-realtime-2.1"), speaker: "")
        supply.update(settings)
        #expect(!supply.hasLive)
        #expect(supply.liveCompany == "OpenAI")
    }

    // MARK: Web

    @Test func webNeedsTheSwitchAndTheKey() async throws {
        let (store, keys) = makeStore()
        let supply = Supply(settings: VegaSettings(), keys: keys)
        try await keys.save("tinyfish-key-12345678", id: "search", address: searchAddress)

        // The key is there, but web search is off.
        var found = await supply.web()
        #expect(found == nil)

        var settings = VegaSettings()
        settings.search = true
        supply.update(settings)
        found = await supply.web()
        if let found {
            #expect(found is TinyFish)
        } else {
            Issue.record("expected a web look-up")
        }
        #expect(store.reads().contains("search@api.search.tinyfish.ai"))

        // Without the key it stays nil even with the switch on.
        try await keys.remove(id: "search", address: searchAddress)
        found = await supply.web()
        #expect(found == nil)

        // Turning the switch off hides it again.
        try await keys.save("tinyfish-key-12345678", id: "search", address: searchAddress)
        let before = await supply.web()
        if let before {
            #expect(before is TinyFish)
        } else {
            Issue.record("expected a web look-up")
        }
        settings.search = false
        supply.update(settings)
        let after = await supply.web()
        #expect(after == nil)
    }
}
