import Foundation
import Testing
@testable import VegaKit

/// Says what each test tells it to, and remembers what it was asked.
final class VegaFakeTester: VegaTester, @unchecked Sendable {
    struct Asked: Sendable, Equatable {
        let job: VegaJob
        let settings: VegaSettings
        let key: String
    }

    struct ServiceAsked: Sendable, Equatable {
        let service: VegaService
        let key: String
    }

    private let lock = NSLock()
    private var testedStore: [Asked] = []
    private var modelStore: [ServiceAsked] = []
    private var searchStore: [String] = []
    private var stoppedStore = 0
    private var testOutcome: Result<String, VegaFailure> = .success("It works. The model answered.")
    private var searchOutcome: Result<String, VegaFailure> = .success("Works. Found 3 results.")
    private var modelsOutcome: Result<[ModelInfo], VegaFailure> = .success([
        ModelInfo(id: "gpt-4o", name: "gpt-4o", kind: .chat, takes: [.text, .image], gives: [.text], known: true, fits: [.brain]),
    ])
    private var delay: Double = 0

    func setTest(_ outcome: Result<String, VegaFailure>) {
        lock.withLock { testOutcome = outcome }
    }

    func setSearch(_ outcome: Result<String, VegaFailure>) {
        lock.withLock { searchOutcome = outcome }
    }

    func setModels(_ outcome: Result<[ModelInfo], VegaFailure>) {
        lock.withLock { modelsOutcome = outcome }
    }

    func setDelay(_ seconds: Double) {
        lock.withLock { delay = seconds }
    }

    var tested: [Asked] {
        lock.withLock { testedStore }
    }

    var modelAsks: [ServiceAsked] {
        lock.withLock { modelStore }
    }

    var searchAsks: [String] {
        lock.withLock { searchStore }
    }

    var stopped: Int {
        lock.withLock { stoppedStore }
    }

    func test(job: VegaJob, settings: VegaSettings, key: String) async throws -> String {
        let asked = Asked(job: job, settings: settings, key: key)
        let (wait, outcome) = lock.withLock { () -> (Double, Result<String, VegaFailure>) in
            testedStore.append(asked)
            return (delay, testOutcome)
        }
        do {
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        } catch {
            lock.withLock { stoppedStore += 1 }
            throw error
        }
        return try outcome.get()
    }

    func testSearch(key: String) async throws -> String {
        let (wait, outcome) = lock.withLock { () -> (Double, Result<String, VegaFailure>) in
            searchStore.append(key)
            return (delay, searchOutcome)
        }
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        return try outcome.get()
    }

    func models(service: VegaService, key: String) async throws -> [ModelInfo] {
        let asked = ServiceAsked(service: service, key: key)
        let (wait, outcome) = lock.withLock { () -> (Double, Result<[ModelInfo], VegaFailure>) in
            modelStore.append(asked)
            return (delay, modelsOutcome)
        }
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        return try outcome.get()
    }
}

private struct DeskState: Decodable {
    let settings: VegaSettings
    let keys: [String: Bool]
    let needsKey: [String: Bool]
    let live: [String: String]
    let shortcut: String
    let ready: Bool
    let added: String?
}

private struct DeskTestReply: Decodable {
    let ok: Bool
    let message: String
}

private struct DeskModelsReply: Decodable {
    let models: [ModelInfo]
}

private struct ForgetTrouble: LocalizedError {
    var errorDescription: String? { "The notes of past tasks could not be forgotten." }
}

/// Holds one Keychain read until the test lets it go.
private actor KeyReadGate {
    private var armed = false
    private var reached = false
    private var released = false
    private var reachedWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func arm() {
        armed = true
        reached = false
        released = false
    }

    func hold() async {
        guard armed else { return }
        armed = false
        reached = true
        reachedWaiter?.resume()
        reachedWaiter = nil
        guard !released else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            releaseWaiter = continuation
        }
    }

    func waitUntilHeld() async {
        guard !reached else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            reachedWaiter = continuation
        }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private struct SetPatchBody: Encodable {
    var enabled: Bool? = nil
    var brain: ModelPick? = nil
    var hearing: HearingChoice? = nil
    var speaking: SpeakingChoice? = nil
    var live: LiveChoice? = nil
    var search: Bool? = nil
    var everyStep: Bool? = nil
    var remembers: Bool? = nil
    var agent: VegaAgentChoice? = nil
    var confirm: VegaConfirm? = nil
}

private struct SetBody: Encodable { let settings: SetPatchBody }
private struct AddBody: Encodable { let name: String; let format: ServiceFormat; let address: String; let key: String }
private struct ServiceBody: Encodable { let service: String }
private struct KeyBody: Encodable { let service: String; let key: String }
private struct JobBody: Encodable { let job: String }

private func vegaTempFolder() -> URL {
    let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("vega-desk-\(UUID().uuidString)", isDirectory: true)
}

private func encodeBody<T: Encodable>(_ value: T) -> Data {
    (try? JSONEncoder().encode(value)) ?? Data()
}

private func askBody(_ text: String, _ ask: VegaAsk) -> Data {
    (try? JSONSerialization.data(withJSONObject: ["text": text, "as": ask.rawValue])) ?? Data()
}

@Suite("Vega desk")
@MainActor
struct VegaDeskTests {
    private func service() -> String { "Antcloud Vega Test \(UUID().uuidString)" }

    private func makeDesk(
        file: URL,
        store: VegaKeychainDouble,
        tester: VegaFakeTester,
        service: String,
        timeout: TimeInterval? = nil,
        onChange: @escaping (VegaSettings) -> Void = { _ in }
    ) -> VegaDesk {
        VegaDesk(
            file: file,
            keys: store.keys(service: service),
            tester: tester,
            onChange: onChange,
            timeout: timeout
        )
    }

    private func ok(_ desk: VegaDesk, _ method: String, _ payload: Data = Data()) async throws -> Data {
        switch await desk.handle(method: method, payload: payload) {
        case .success(let data): return data
        case .failure(let failure): throw failure
        }
    }

    private func failure(_ desk: VegaDesk, _ method: String, _ payload: Data = Data()) async -> VegaFailure? {
        switch await desk.handle(method: method, payload: payload) {
        case .success: return nil
        case .failure(let failure): return failure
        }
    }

    private func state(_ desk: VegaDesk) async throws -> DeskState {
        try JSONDecoder().decode(DeskState.self, from: try await ok(desk, "vega.get"))
    }

    private func add(
        _ desk: VegaDesk,
        name: String = "Test service",
        format: ServiceFormat = .openai,
        address: String,
        key: String
    ) async throws -> DeskState {
        let data = try await ok(desk, "vega.addService", encodeBody(AddBody(name: name, format: format, address: address, key: key)))
        return try JSONDecoder().decode(DeskState.self, from: data)
    }

    private func set(_ desk: VegaDesk, _ patch: SetPatchBody) async throws -> DeskState {
        let data = try await ok(desk, "vega.set", encodeBody(SetBody(settings: patch)))
        return try JSONDecoder().decode(DeskState.self, from: data)
    }

    private func setKey(_ desk: VegaDesk, service: String, key: String) async throws -> (state: DeskState, raw: String) {
        let data = try await ok(desk, "vega.setKey", encodeBody(KeyBody(service: service, key: key)))
        return (try JSONDecoder().decode(DeskState.self, from: data), String(decoding: data, as: UTF8.self))
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    // MARK: Reading and writing settings

    @Test func getStartsEmptyAndNotReady() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        let start = try await state(desk)
        #expect(start.settings == VegaSettings())
        #expect(start.keys == ["search": false])
        #expect(start.needsKey == ["search": true])
        #expect(start.live.isEmpty)
        #expect(start.shortcut == "⌃⌥Space")
        #expect(!start.ready)
    }

    @Test func setTrimsLimitsPersistsAndCallsOnChange() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        let store = VegaKeychainDouble(), name = service()
        var changes: [VegaSettings] = []
        let desk = makeDesk(file: file, store: store, tester: VegaFakeTester(), service: name, onChange: { changes.append($0) })
        let added = try await add(desk, name: "  OpenAI  ", address: "  https://api.openai.com/v1  ", key: "sk-add-12345678")
        let id = try #require(added.added)
        #expect(added.settings.services.first?.name == "OpenAI")
        changes.removeAll()

        var patch = SetPatchBody()
        patch.enabled = true
        patch.brain = ModelPick(service: id, model: "  " + String(repeating: "m", count: 350) + "  ")
        patch.hearing = HearingChoice(how: .service, pick: ModelPick(service: id, model: " whisper-1 "))
        patch.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: id, model: " tts-1 "), speaker: " alloy ")
        patch.live = LiveChoice(on: true, pick: ModelPick(service: id, model: "  gpt-realtime-2.1 "), speaker: " Puck ")
        patch.search = true
        patch.everyStep = true
        patch.remembers = false

        let saved = try await set(desk, patch)
        #expect(saved.settings.brain.service == id)
        #expect(saved.settings.brain.model == String(repeating: "m", count: 300))
        #expect(saved.settings.hearing.how == .service)
        #expect(saved.settings.hearing.pick == ModelPick(service: id, model: "whisper-1"))
        #expect(saved.settings.speaking.how == .service)
        #expect(saved.settings.speaking.pick == ModelPick(service: id, model: "tts-1"))
        #expect(saved.settings.speaking.speaker == "alloy")
        #expect(saved.settings.live.on)
        #expect(saved.settings.live.pick == ModelPick(service: id, model: "gpt-realtime-2.1"))
        #expect(saved.settings.live.speaker == "Puck")
        #expect(saved.settings.search && saved.settings.everyStep && !saved.settings.remembers)
        #expect(changes == [saved.settings])

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(permissions & 0o777 == 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".vega-") }
        #expect(leftovers.isEmpty)

        let reopened = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: name)
        let after = try await state(reopened)
        #expect(after.settings == saved.settings)
    }

    @Test func setRefusesAnUnknownServiceAndKeepsOldSettings() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        var changes: [VegaSettings] = []
        let desk = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service(), onChange: { changes.append($0) })

        var patch = SetPatchBody()
        patch.brain = ModelPick(service: "nowhere", model: "gpt-4o")
        let first = await failure(desk, "vega.set", encodeBody(SetBody(settings: patch)))
        #expect(first?.message == "That service isn't there any more.")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(changes.isEmpty)
        #expect(try await state(desk).settings == VegaSettings())

        patch.search = true
        patch.hearing = HearingChoice(how: .service, pick: ModelPick(service: "nowhere", model: "whisper-1"))
        let second = await failure(desk, "vega.set", encodeBody(SetBody(settings: patch)))
        #expect(second?.message == "That service isn't there any more.")
        #expect(changes.isEmpty)

        // An empty pick is allowed: nothing picked yet.
        patch.brain = ModelPick()
        patch.hearing = HearingChoice()
        patch.search = false
        let saved = try await set(desk, patch)
        #expect(saved.settings.brain == ModelPick())
        #expect(changes.count == 1)
    }

    @Test func setRefusesServices() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        let desk = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())

        let only = await failure(desk, "vega.set", Data(#"{"settings":{"services":[]}}"#.utf8))
        #expect(only?.message == "Vega can't do that.")
        let mixed = await failure(desk, "vega.set", Data(#"{"settings":{"services":[],"search":true}}"#.utf8))
        #expect(mixed?.message == "Vega can't do that.")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let current = try await state(desk)
        #expect(current.settings == VegaSettings())
        #expect(!current.settings.search)
    }

    @Test func getDefaultsToLiveAndSavesTheAgentChoice() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        let store = VegaKeychainDouble(), name = service()
        var changes: [VegaSettings] = []
        let desk = makeDesk(file: file, store: store, tester: VegaFakeTester(), service: name, onChange: { changes.append($0) })

        let start = try await state(desk)
        #expect(start.settings.agent == .live)

        var patch = SetPatchBody()
        patch.agent = .both
        patch.search = true
        let saved = try await set(desk, patch)
        #expect(saved.settings.agent == .both)
        #expect(saved.settings.search)
        #expect(changes.last?.agent == .both)

        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(raw?["agent"] as? String == "both")

        let reopened = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: name)
        let after = try await state(reopened)
        #expect(after.settings.agent == .both)
        #expect(after.settings == saved.settings)

        patch = SetPatchBody()
        patch.agent = .live
        let back = try await set(desk, patch)
        #expect(back.settings.agent == .live)
        #expect(back.settings.search)
    }

    @Test func setRefusesAnUnknownAgentValueAndChangesNothing() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        var changes: [VegaSettings] = []
        let watched = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service(), onChange: { changes.append($0) })

        var patch = SetPatchBody()
        patch.enabled = true
        patch.search = true
        patch.agent = .both
        let before = try await set(watched, patch)
        let fileBefore = try Data(contentsOf: file)
        changes.removeAll()

        let refused = await failure(
            watched, "vega.set", Data(#"{"settings":{"agent":"turbo","enabled":false,"search":false}}"#.utf8)
        )
        #expect(refused?.message == "Vega could not read that request.")
        #expect(changes.isEmpty)
        #expect(try Data(contentsOf: file) == fileBefore)
        let after = try await state(watched).settings
        #expect(after == before.settings)
        #expect(after.agent == .both)
        #expect(after.enabled && after.search)

        let alone = await failure(watched, "vega.set", Data(#"{"settings":{"agent":"turbo"}}"#.utf8))
        #expect(alone?.message == "Vega could not read that request.")
        #expect(changes.isEmpty)
        #expect(try await state(watched).settings.agent == .both)
    }

    @Test func oldOrUnknownAgentInSettingsFileLoadsAsLiveAndKeepsTheRest() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("vega.json")
        let saved: [String: Any] = [
            "enabled": true,
            "services": [[
                "id": "good1234",
                "name": "OpenAI",
                "format": "openai",
                "address": "https://api.openai.com/v1",
            ]],
            "brain": ["service": "good1234", "model": "gpt-4o"],
            "hearing": ["how": "service", "pick": ["service": "good1234", "model": "whisper-1"]],
            "speaking": ["how": "mac", "pick": ["service": "", "model": ""], "speaker": "nova"],
            "live": ["on": true, "pick": ["service": "good1234", "model": "gpt-realtime-2.1"], "speaker": "Puck"],
            "search": true,
            "everyStep": true,
            "remembers": false,
        ]
        try JSONSerialization.data(withJSONObject: saved).write(to: file)

        let desk = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        let loaded = try await state(desk).settings
        #expect(loaded.agent == .live)
        #expect(loaded.enabled)
        #expect(loaded.services.map(\.id) == ["good1234"])
        #expect(loaded.brain == ModelPick(service: "good1234", model: "gpt-4o"))
        #expect(loaded.hearing == HearingChoice(how: .service, pick: ModelPick(service: "good1234", model: "whisper-1")))
        #expect(loaded.speaking == SpeakingChoice(how: .mac, pick: ModelPick(), speaker: "nova"))
        #expect(loaded.live == LiveChoice(on: true, pick: ModelPick(service: "good1234", model: "gpt-realtime-2.1"), speaker: "Puck"))
        #expect(loaded.search && loaded.everyStep && !loaded.remembers)

        var unknown = saved
        unknown["agent"] = "turbo"
        try JSONSerialization.data(withJSONObject: unknown).write(to: file)
        let other = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        let loadedUnknown = try await state(other).settings
        #expect(loadedUnknown.agent == .live)
        #expect(loadedUnknown.enabled && loadedUnknown.search && loadedUnknown.everyStep && !loadedUnknown.remembers)
        #expect(loadedUnknown.services.map(\.id) == ["good1234"])
        #expect(loadedUnknown.brain == ModelPick(service: "good1234", model: "gpt-4o"))
        #expect(loadedUnknown.live == LiveChoice(on: true, pick: ModelPick(service: "good1234", model: "gpt-realtime-2.1"), speaker: "Puck"))
    }

    @Test func getDefaultsToClickAndSavesTheConfirmChoice() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        let store = VegaKeychainDouble(), name = service()
        var changes: [VegaSettings] = []
        let desk = makeDesk(file: file, store: store, tester: VegaFakeTester(), service: name, onChange: { changes.append($0) })

        let start = try await state(desk)
        #expect(start.settings.confirm == .click)

        var patch = SetPatchBody()
        patch.confirm = .voice
        patch.search = true
        let saved = try await set(desk, patch)
        #expect(saved.settings.confirm == .voice)
        #expect(saved.settings.search)
        #expect(changes.last?.confirm == .voice)

        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(raw?["confirm"] as? String == "voice")

        let reopened = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: name)
        let after = try await state(reopened)
        #expect(after.settings.confirm == .voice)
        #expect(after.settings == saved.settings)

        patch = SetPatchBody()
        patch.confirm = .click
        let back = try await set(desk, patch)
        #expect(back.settings.confirm == .click)
        #expect(back.settings.search)
    }

    @Test func setRefusesAnUnknownConfirmValueAndChangesNothing() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        var changes: [VegaSettings] = []
        let watched = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service(), onChange: { changes.append($0) })

        var patch = SetPatchBody()
        patch.enabled = true
        patch.search = true
        patch.confirm = .voice
        let before = try await set(watched, patch)
        let fileBefore = try Data(contentsOf: file)
        changes.removeAll()

        let refused = await failure(
            watched, "vega.set", Data(#"{"settings":{"confirm":"shout","enabled":false,"search":false}}"#.utf8)
        )
        #expect(refused?.message == "Vega could not read that request.")
        #expect(changes.isEmpty)
        #expect(try Data(contentsOf: file) == fileBefore)
        let after = try await state(watched).settings
        #expect(after == before.settings)
        #expect(after.confirm == .voice)
        #expect(after.enabled && after.search)

        let alone = await failure(watched, "vega.set", Data(#"{"settings":{"confirm":"shout"}}"#.utf8))
        #expect(alone?.message == "Vega could not read that request.")
        #expect(changes.isEmpty)
        #expect(try await state(watched).settings.confirm == .voice)
    }

    @Test func oldOrUnknownConfirmInSettingsFileLoadsAsClickAndKeepsTheRest() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("vega.json")
        let saved: [String: Any] = [
            "enabled": true,
            "services": [[
                "id": "good1234",
                "name": "OpenAI",
                "format": "openai",
                "address": "https://api.openai.com/v1",
            ]],
            "brain": ["service": "good1234", "model": "gpt-4o"],
            "hearing": ["how": "service", "pick": ["service": "good1234", "model": "whisper-1"]],
            "speaking": ["how": "mac", "pick": ["service": "", "model": ""], "speaker": "nova"],
            "live": ["on": true, "pick": ["service": "good1234", "model": "gpt-realtime-2.1"], "speaker": "Puck"],
            "search": true,
            "everyStep": true,
            "remembers": false,
            "agent": "both",
        ]
        try JSONSerialization.data(withJSONObject: saved).write(to: file)

        let desk = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        let loaded = try await state(desk).settings
        #expect(loaded.confirm == .click)
        #expect(loaded.agent == .both)
        #expect(loaded.enabled)
        #expect(loaded.services.map(\.id) == ["good1234"])
        #expect(loaded.brain == ModelPick(service: "good1234", model: "gpt-4o"))
        #expect(loaded.hearing == HearingChoice(how: .service, pick: ModelPick(service: "good1234", model: "whisper-1")))
        #expect(loaded.speaking == SpeakingChoice(how: .mac, pick: ModelPick(), speaker: "nova"))
        #expect(loaded.live == LiveChoice(on: true, pick: ModelPick(service: "good1234", model: "gpt-realtime-2.1"), speaker: "Puck"))
        #expect(loaded.search && loaded.everyStep && !loaded.remembers)

        var unknown = saved
        unknown["confirm"] = "shout"
        try JSONSerialization.data(withJSONObject: unknown).write(to: file)
        let other = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        let loadedUnknown = try await state(other).settings
        #expect(loadedUnknown.confirm == .click)
        #expect(loadedUnknown.agent == .both)
        #expect(loadedUnknown.enabled && loadedUnknown.search && loadedUnknown.everyStep && !loadedUnknown.remembers)
        #expect(loadedUnknown.services.map(\.id) == ["good1234"])
        #expect(loadedUnknown.brain == ModelPick(service: "good1234", model: "gpt-4o"))
        #expect(loadedUnknown.live == LiveChoice(on: true, pick: ModelPick(service: "good1234", model: "gpt-realtime-2.1"), speaker: "Puck"))
    }

    @Test func twoQuickSetsOfDifferentPartsBothSurvive() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        let desk = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())

        var first = SetPatchBody()
        first.search = true
        var second = SetPatchBody()
        second.everyStep = true
        second.remembers = false

        async let one = desk.handle(method: "vega.set", payload: encodeBody(SetBody(settings: first)))
        async let two = desk.handle(method: "vega.set", payload: encodeBody(SetBody(settings: second)))
        let firstResult = await one
        let secondResult = await two
        if case .failure(let failure) = firstResult { Issue.record("first set failed: \(failure.message)") }
        if case .failure(let failure) = secondResult { Issue.record("second set failed: \(failure.message)") }

        let saved = try await state(desk)
        #expect(saved.settings.search)
        #expect(saved.settings.everyStep)
        #expect(!saved.settings.remembers)
    }

    // MARK: Adding and removing services

    @Test func addServiceTrimsStoresAndSavesTheKey() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)
        let rawData = try await ok(desk, "vega.addService", encodeBody(AddBody(
            name: "  My Model  ", format: .openai, address: "  https://api.openai.com/v1///  ", key: "sk-add-12345678"
        )))
        let raw = text(rawData)
        let added = try JSONDecoder().decode(DeskState.self, from: rawData)
        let id = try #require(added.added)
        #expect(id.count == 8)
        #expect(id.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(added.settings.services.count == 1)
        let saved = try #require(added.settings.services.first)
        #expect(saved.id == id)
        #expect(saved.name == "My Model")
        #expect(saved.format == .openai)
        #expect(saved.address == "https://api.openai.com/v1")
        #expect(added.keys[id] == true)
        #expect(added.needsKey[id] == true)
        #expect(added.live[id] == "openai")
        #expect(store.stored(account: "\(id)@api.openai.com", service: name) == "sk-add-12345678")
        #expect(!raw.contains("sk-add-12345678"))

        // No name: the host is the name.
        let unnamed = try await add(desk, name: "  ", address: "https://api.groq.com/openai/v1", key: "sk-add-87654321")
        #expect(unnamed.settings.services.last?.name == "api.groq.com")
        #expect(unnamed.added != id)
    }

    @Test func addServiceRefusesDuplicatesBadInputAndTooMany() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)
        _ = try await add(desk, address: "https://api.openai.com/v1", key: "sk-add-12345678")

        let twice = await failure(desk, "vega.addService", encodeBody(AddBody(
            name: "Again", format: .openai, address: "https://api.openai.com/v1/", key: "sk-add-12345678"
        )))
        #expect(twice?.message == "You already added this service.")

        // Another format is another service, even at the same address.
        let anthropic = try await add(desk, name: "Anthropic shape", format: .anthropic, address: "https://api.openai.com/v1", key: "sk-add-12345678")
        #expect(anthropic.settings.services.count == 2)

        let wrongAddress = await failure(desk, "vega.addService", encodeBody(AddBody(
            name: "Bad", format: .openai, address: "ftp://example.com/v1", key: "sk-add-12345678"
        )))
        #expect(wrongAddress?.message == VegaKeys.addressProblem)

        let noKey = await failure(desk, "vega.addService", encodeBody(AddBody(
            name: "No key", format: .openai, address: "https://api.anthropic.com/v1", key: ""
        )))
        #expect(noKey?.message == VegaKeys.keyProblem)

        let longName = await failure(desk, "vega.addService", encodeBody(AddBody(
            name: String(repeating: "n", count: 41), format: .openai, address: "https://api.anthropic.com/v1", key: "sk-add-12345678"
        )))
        #expect(longName?.message == "A service name can be 1 to 40 characters long.")
        #expect(try await state(desk).settings.services.count == 2)

        // A local model may be added without a key.
        let local = try await add(desk, name: "Ollama", address: "http://localhost:11434/v1", key: "")
        let localService = try #require(local.settings.services.last)
        #expect(local.needsKey[localService.id] == false)
        #expect(local.keys[localService.id] == false)
    }

    @Test func addServiceStopsAtTwenty() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)
        for index in 0..<20 {
            _ = try await add(desk, name: "Service \(index)", address: "https://host\(index).example/v1", key: "sk-add-12345678")
        }
        let full = await failure(desk, "vega.addService", encodeBody(AddBody(
            name: "One more", format: .openai, address: "https://host20.example/v1", key: "sk-add-12345678"
        )))
        #expect(full?.message == "You can add up to 20 services.")
        #expect(try await state(desk).settings.services.count == 20)
    }

    @Test func addServiceRemovesTheKeyWhenSettingsCannotBeWritten() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A folder where the settings file should be makes the final rename fail.
        let file = folder.appendingPathComponent("vega.json", isDirectory: true)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: file, store: store, tester: VegaFakeTester(), service: name)
        let failed = await failure(desk, "vega.addService", encodeBody(AddBody(
            name: "OpenAI", format: .openai, address: "https://api.openai.com/v1", key: "sk-add-12345678"
        )))
        #expect(failed?.message == "Vega settings could not be saved.")
        #expect(try await state(desk).settings.services.isEmpty)

        let calls = store.recorded()
        let delete = try #require(calls.last { $0.arguments.first == "delete-generic-password" })
        let account = try #require(VegaKeychainDouble.value(of: "-a", in: delete.arguments))
        #expect(account.hasSuffix("@api.openai.com"))
        #expect(store.stored(account: account, service: name) == nil)
    }

    @Test func removeServiceRemovesTheKeyFirstAndStopsOnAKeychainError() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)
        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-first-12345678")
        let id = try #require(added.added)

        store.failureStatus = 1
        let failed = await failure(desk, "vega.removeService", encodeBody(ServiceBody(service: id)))
        #expect(failed?.message == "The key could not be removed from the Keychain.")
        #expect(desk.settings.services.map(\.id) == [id])
        #expect(store.stored(account: "\(id)@api.openai.com", service: name) == "sk-first-12345678")

        store.failureStatus = nil
        let kept = try await state(desk)
        #expect(kept.settings.services.map(\.id) == [id])
        #expect(kept.keys[id] == true)
        _ = try await ok(desk, "vega.removeService", encodeBody(ServiceBody(service: id)))
        let gone = try await state(desk)
        #expect(gone.settings.services.isEmpty)
        #expect(store.stored(account: "\(id)@api.openai.com", service: name) == nil)
    }

    @Test func removeServiceKeepsTheKeyWhenTheSettingsCannotBeSaved() async throws {
        let folder = vegaTempFolder()
        let file = folder.appendingPathComponent("vega.json")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: file, store: store, tester: VegaFakeTester(), service: name)
        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-first-12345678")
        let id = try #require(added.added)
        // A folder where the file should be: nothing can be written there.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appendingPathComponent("x"), withIntermediateDirectories: true)
        #expect(await failure(desk, "vega.removeService", encodeBody(ServiceBody(service: id))) != nil)
        #expect(desk.settings.services.map(\.id) == [id])
        #expect(store.stored(account: "\(id)@api.openai.com", service: name) == "sk-first-12345678")
    }

    @Test func removeServiceLooksAtTheSettingsAgainAfterTheKeyWait() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let gate = KeyReadGate()
        let keys = VegaKeys(service: name, runner: { arguments, input in
            if arguments.first == "delete-generic-password" { await gate.hold() }
            return try await store.run(arguments, input)
        })
        let desk = VegaDesk(file: folder.appendingPathComponent("vega.json"), keys: keys, tester: VegaFakeTester())
        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-first-12345678")
        let id = try #require(added.added)
        await gate.arm()
        let first = Task { await desk.handle(method: "vega.removeService", payload: encodeBody(ServiceBody(service: id))) }
        await gate.waitUntilHeld()
        // A second remove gets through while the first waits for the Keychain.
        _ = try await ok(desk, "vega.removeService", encodeBody(ServiceBody(service: id)))
        await gate.release()
        switch await first.value {
        case .success(_):
            Issue.record("The second remove should have found the service gone.")
        case .failure(let failure):
            #expect(failure.message == "That service isn't there any more.")
        }
        #expect(try await state(desk).settings.services.isEmpty)
    }

    @Test func removeServiceEmptiesPicksAndRemovesTheKey() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)
        let first = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-first-12345678")
        let firstID = try #require(first.added)
        let second = try await add(desk, name: "Anthropic", format: .anthropic, address: "https://api.anthropic.com/v1", key: "sk-second-12345678")
        let secondID = try #require(second.added)

        var patch = SetPatchBody()
        patch.brain = ModelPick(service: firstID, model: "gpt-4o")
        patch.hearing = HearingChoice(how: .service, pick: ModelPick(service: firstID, model: "whisper-1"))
        patch.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: secondID, model: "tts-1"), speaker: "nova")
        patch.live = LiveChoice(on: true, pick: ModelPick(service: secondID, model: ""), speaker: "Puck")
        _ = try await set(desk, patch)

        let raw = text(try await ok(desk, "vega.removeService", encodeBody(ServiceBody(service: firstID))))
        let removed = try JSONDecoder().decode(DeskState.self, from: Data(raw.utf8))
        #expect(removed.settings.services.map(\.id) == [secondID])
        #expect(removed.settings.brain == ModelPick())
        #expect(removed.settings.hearing.pick == ModelPick())
        #expect(removed.settings.speaking.pick == ModelPick(service: secondID, model: "tts-1"))
        #expect(removed.settings.live.pick == ModelPick(service: secondID, model: ""))
        #expect(removed.keys[firstID] == nil)
        #expect(removed.keys[secondID] == true)
        #expect(removed.needsKey[firstID] == nil)
        #expect(removed.added == nil)
        #expect(!raw.contains("sk-first-12345678"))
        #expect(!raw.contains("sk-second-12345678"))
        #expect(store.stored(account: "\(firstID)@api.openai.com", service: name) == nil)
        #expect(store.stored(account: "\(secondID)@api.anthropic.com", service: name) == "sk-second-12345678")

        let again = await failure(desk, "vega.removeService", encodeBody(ServiceBody(service: firstID)))
        #expect(again?.message == "That service isn't there any more.")
    }

    @Test func loadingDropsServicesWithBadIdsOrAddressesAndTheirPicks() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        let good = VegaService(id: "good1234", name: "Good", format: .openai, address: "https://api.openai.com/v1")
        let badID = VegaService(id: "Bad ID", name: "Bad", format: .openai, address: "https://api.anthropic.com/v1")
        let badAddress = VegaService(id: "bad12345", name: "Bad address", format: .openai, address: "ftp://example.com/v1")
        var saved = VegaSettings()
        saved.services = [good, badID, badAddress]
        saved.brain = ModelPick(service: "bad12345", model: "m")
        saved.hearing = HearingChoice(how: .service, pick: ModelPick(service: "good1234", model: "whisper-1"))
        saved.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: "Bad ID", model: "tts-1"), speaker: "nova")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: file)

        let desk = makeDesk(file: file, store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        let loaded = try await state(desk).settings
        #expect(loaded.services == [good])
        #expect(loaded.brain == ModelPick())
        #expect(loaded.hearing.pick == ModelPick(service: "good1234", model: "whisper-1"))
        #expect(loaded.speaking.pick == ModelPick())
    }

    // MARK: Ready

    @Test func readyNeedsEnabledServiceModelAndKeyUnlessLocal() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)

        let localState = try await add(desk, name: "Ollama", address: "http://localhost:11434/v1", key: "")
        let local = try #require(localState.settings.services.first)
        var patch = SetPatchBody()
        patch.enabled = true
        patch.brain = ModelPick(service: local.id, model: "llava")
        var current = try await set(desk, patch)
        #expect(current.needsKey[local.id] == false)
        #expect(current.keys[local.id] == false)
        #expect(current.ready)

        patch.enabled = false
        current = try await set(desk, patch)
        #expect(!current.ready)

        let remote = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-ready-1234567890")
        let remoteID = try #require(remote.added)
        #expect(remote.live[remoteID] == "openai")
        _ = try await ok(desk, "vega.removeKey", encodeBody(ServiceBody(service: remoteID)))

        patch.enabled = true
        patch.brain = ModelPick(service: remoteID, model: "gpt-4o")
        current = try await set(desk, patch)
        #expect(current.needsKey[remoteID] == true)
        #expect(current.keys[remoteID] == false)
        #expect(!current.ready)

        patch.brain = ModelPick(service: remoteID, model: "   ")
        current = try await set(desk, patch)
        #expect(!current.ready)

        patch.brain = ModelPick(service: remoteID, model: "gpt-4o")
        _ = try await set(desk, patch)
        let secret = "sk-ready-1234567890"
        let keyed = try await setKey(desk, service: remoteID, key: secret)
        #expect(keyed.state.ready)
        #expect(!keyed.raw.contains(secret))
    }

    // MARK: Keys

    @Test func savedKeysFollowTheServiceAndNeverComeBack() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)
        let secret = "sk-brain-1234567890"

        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-initial-12345678")
        let id = try #require(added.added)
        #expect(added.keys[id] == true)

        let keyed = try await setKey(desk, service: id, key: secret)
        #expect(keyed.state.keys[id] == true)
        #expect(!keyed.raw.contains(secret))
        let getRaw = text(try await ok(desk, "vega.get"))
        #expect(!getRaw.contains(secret))

        // The save call is the last one with ["-i"], not simply the last call.
        let saveCall = try #require(store.recorded().last(where: { $0.arguments == ["-i"] }))
        #expect(!saveCall.arguments.joined(separator: " ").contains(secret))
        let input = try #require(saveCall.input)
        #expect(!input.contains(secret))
        #expect(input.contains("\(id)@api.openai.com"))
        #expect(store.stored(account: "\(id)@api.openai.com", service: name) == secret)

        // A new address is a new service with its own key; the old key never follows it.
        let other = try await add(desk, name: "Anthropic", address: "https://api.anthropic.com/v1", key: "sk-other-12345678")
        let otherID = try #require(other.added)
        #expect(other.keys[otherID] == true)
        #expect(other.keys[id] == true)
        #expect(store.stored(account: "\(otherID)@api.anthropic.com", service: name) == "sk-other-12345678")
        #expect(store.stored(account: "\(id)@api.openai.com", service: name) == secret)

        let removedRaw = text(try await ok(desk, "vega.removeKey", encodeBody(ServiceBody(service: id))))
        #expect(!removedRaw.contains(secret))
        let removed = try await state(desk)
        #expect(removed.keys[id] == false)
        #expect(removed.keys[otherID] == true)
        let deleteCall = try #require(store.recorded().last(where: { $0.arguments.first == "delete-generic-password" }))
        #expect(deleteCall.arguments == ["delete-generic-password", "-a", "\(id)@api.openai.com", "-s", name])
    }

    @Test func noAnswerContainsAnySavedKey() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let tester = VegaFakeTester()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: tester, service: name)

        let openAI = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-initial-11111111")
        let openAIID = try #require(openAI.added)
        let google = try await add(desk, name: "Google", address: "https://generativelanguage.googleapis.com/v1beta/openai", key: "sk-initial-22222222")
        let googleID = try #require(google.added)
        #expect(google.live[googleID] == "gemini")

        var patch = SetPatchBody()
        patch.brain = ModelPick(service: openAIID, model: "gpt-4o")
        patch.hearing = HearingChoice(how: .service, pick: ModelPick(service: openAIID, model: "whisper-1"))
        patch.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: openAIID, model: "tts-1"))
        patch.live = LiveChoice(on: true, pick: ModelPick(service: googleID, model: "gemini-4-live"))
        patch.search = true
        _ = try await set(desk, patch)

        let secrets: [(String, String, String, String)] = [
            (openAIID, "sk-brain-secret-0001", "\(openAIID)@api.openai.com", "brain"),
            (googleID, "sk-live-secret-0003", "\(googleID)@generativelanguage.googleapis.com", "live"),
            ("search", "tf-search-secret-0004", "search@api.search.tinyfish.ai", "search"),
        ]
        for (serviceID, secret, account, job) in secrets {
            let reply = try await setKey(desk, service: serviceID, key: secret)
            #expect(reply.state.keys[serviceID] == true)
            #expect(!reply.raw.contains(secret))
            #expect(store.stored(account: account, service: name) == secret)
            let replyText = text(try await ok(desk, "vega.test", encodeBody(JobBody(job: job))))
            #expect(!replyText.contains(secret))
            #expect(!text(try await ok(desk, "vega.models", encodeBody(ServiceBody(service: openAIID)))).contains(secret))
        }
        let everything = text(try await ok(desk, "vega.get"))
        for (_, secret, _, _) in secrets {
            #expect(!everything.contains(secret))
        }
    }

    @Test func setKeyRefusesABadKeyOrMissingService() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: VegaFakeTester(), service: name)

        let missing = await failure(desk, "vega.setKey", encodeBody(KeyBody(service: "nowhere", key: "sk-test-12345678")))
        #expect(missing?.message == "That service isn't there any more.")

        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-initial-12345678")
        let id = try #require(added.added)
        _ = try await ok(desk, "vega.removeKey", encodeBody(ServiceBody(service: id)))
        let before = store.recorded().count
        let bad = await failure(desk, "vega.setKey", encodeBody(KeyBody(service: id, key: "short")))
        #expect(bad?.message == VegaKeys.keyProblem)
        let spaced = await failure(desk, "vega.setKey", encodeBody(KeyBody(service: id, key: "sk-test 12345678")))
        #expect(spaced?.message == VegaKeys.keyProblem)
        #expect(store.recorded().count == before)
        #expect(try await state(desk).keys[id] == false)
    }

    @Test func searchKeyAndTestGoThroughTinyFish() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let tester = VegaFakeTester()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: tester, service: name)
        let secret = "tf-search-secret-0004"

        let noKey = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "search"))))
        #expect(!noKey.ok)
        #expect(noKey.message == "Add a key for this service first.")
        #expect(tester.searchAsks.isEmpty)

        let keyed = try await setKey(desk, service: "search", key: secret)
        #expect(keyed.state.keys["search"] == true)
        #expect(!keyed.raw.contains(secret))
        #expect(store.stored(account: "search@api.search.tinyfish.ai", service: name) == secret)

        tester.setSearch(.success("Works. Found 2 results."))
        let replyText = text(try await ok(desk, "vega.test", encodeBody(JobBody(job: "search"))))
        let reply = try JSONDecoder().decode(DeskTestReply.self, from: Data(replyText.utf8))
        #expect(reply.ok)
        #expect(reply.message == "Works. Found 2 results.")
        #expect(tester.searchAsks == [secret])
        #expect(!replyText.contains(secret))

        _ = try await ok(desk, "vega.removeKey", encodeBody(ServiceBody(service: "search")))
        let removed = try await state(desk)
        #expect(removed.keys["search"] == false)
        #expect(store.stored(account: "search@api.search.tinyfish.ai", service: name) == nil)
    }

    // MARK: Testing and models

    @Test func testAndModelsUseTheSavedKeyAndGiveSentences() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let tester = VegaFakeTester()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: store, tester: tester, service: name)

        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-initial-12345678")
        let id = try #require(added.added)
        let savedService = try #require(added.settings.services.first)
        var patch = SetPatchBody()
        patch.brain = ModelPick(service: id, model: "gpt-4o")
        patch.hearing = HearingChoice(how: .service, pick: ModelPick(service: id, model: "whisper-1"))
        patch.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: id, model: "tts-1"), speaker: "nova")
        patch.live = LiveChoice(on: true, pick: ModelPick(service: id, model: "gpt-realtime-2.1"))
        let currentState = try await set(desk, patch)
        let current = currentState.settings
        _ = try await ok(desk, "vega.removeKey", encodeBody(ServiceBody(service: id)))
        let secret = "sk-testing-1234567890"

        // A key is needed and there is none yet.
        let noKeyReply = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "hearing"))))
        #expect(!noKeyReply.ok)
        #expect(noKeyReply.message == "Add a key for this service first.")
        let noKeyModels = await failure(desk, "vega.models", encodeBody(ServiceBody(service: id)))
        #expect(noKeyModels?.message == "Add a key for this service first.")
        #expect(tester.tested.isEmpty && tester.modelAsks.isEmpty)

        _ = try await setKey(desk, service: id, key: secret)
        tester.setTest(.success("It works. The model answered."))
        let tested = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "brain"))))
        #expect(tested.ok)
        #expect(tested.message == "It works. The model answered.")
        let asked = try #require(tester.tested.last)
        #expect(asked.job == .brain)
        #expect(asked.settings == current)
        #expect(asked.key == secret)

        tester.setTest(.failure(VegaFailure("The key was refused.")))
        let refused = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "speaking"))))
        #expect(!refused.ok)
        #expect(refused.message == "The key was refused.")
        #expect(tester.tested.last?.job == .speaking)

        let modelsExpected = [
            ModelInfo(id: "gpt-4o", name: "gpt-4o", kind: .chat, takes: [.text, .image], gives: [.text], known: true, fits: [.brain]),
            ModelInfo(id: "gpt-4o-mini", name: "gpt-4o-mini", kind: .chat, takes: [.text], gives: [.text], known: true),
        ]
        tester.setModels(.success(modelsExpected))
        let models = try JSONDecoder().decode(DeskModelsReply.self, from: try await ok(desk, "vega.models", encodeBody(ServiceBody(service: id))))
        #expect(models.models == modelsExpected)
        let askedModels = try #require(tester.modelAsks.last)
        #expect(askedModels.service == savedService)
        #expect(askedModels.key == secret)
    }

    @Test func testKeepsOneSettingsSnapshotWhileTheKeyIsRead() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let gate = KeyReadGate()
        let keys = VegaKeys(service: name, runner: { arguments, input in
            if arguments.first == "find-generic-password" { await gate.hold() }
            return try await store.run(arguments, input)
        })
        let tester = VegaFakeTester()
        let desk = VegaDesk(file: folder.appendingPathComponent("vega.json"), keys: keys, tester: tester)

        let first = try await add(desk, name: "First", address: "https://api.openai.com/v1", key: "sk-first-service-1111")
        let second = try await add(desk, name: "Second", address: "https://api.anthropic.com/v1", key: "sk-second-service-2222")
        let firstID = try #require(first.added)
        let secondID = try #require(second.added)

        func patch(service: String) -> SetPatchBody {
            var patch = SetPatchBody()
            patch.brain = ModelPick(service: service, model: "gpt-4o")
            patch.hearing = HearingChoice(how: .service, pick: ModelPick(service: service, model: "whisper-1"))
            patch.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: service, model: "tts-1"), speaker: "nova")
            patch.live = LiveChoice(on: true, pick: ModelPick(service: service, model: "gpt-realtime-2.1"))
            return patch
        }

        // Changing the choice while the key is read must test the old choice with the old key.
        for job in VegaJob.allCases {
            _ = try await set(desk, patch(service: firstID))
            await gate.arm()
            let run = Task { await desk.handle(method: "vega.test", payload: encodeBody(JobBody(job: job.rawValue))) }
            await gate.waitUntilHeld()
            _ = try await set(desk, patch(service: secondID))
            await gate.release()
            let result = await run.value
            switch result {
            case .success(let data):
                let reply = try JSONDecoder().decode(DeskTestReply.self, from: data)
                #expect(reply.ok)
            case .failure(let failure):
                Issue.record("Test failed: \(failure.message)")
            }
            let asked = try #require(tester.tested.last)
            #expect(asked.job == job)
            #expect(asked.settings.pick(for: job).service == firstID)
            #expect(asked.settings.brain.service == firstID)
            #expect(asked.key == "sk-first-service-1111")
            #expect(asked.settings.services.first { $0.id == firstID }?.address == "https://api.openai.com/v1")
        }
    }

    @Test func testNeedsAChosenModel() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())

        let none = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "brain"))))
        #expect(!none.ok)
        #expect(none.message == "Choose a model for this job first.")

        let added = try await add(desk, name: "Ollama", address: "http://localhost:11434/v1", key: "")
        let id = try #require(added.added)
        var patch = SetPatchBody()
        patch.brain = ModelPick(service: id, model: "")
        _ = try await set(desk, patch)
        let noModel = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "brain"))))
        #expect(!noModel.ok)
        #expect(noModel.message == "Choose a model for this job first.")

        let modelModels = await failure(desk, "vega.models", encodeBody(ServiceBody(service: "gone")))
        #expect(modelModels?.message == "That service isn't there any more.")
    }

    @Test func localModelNeedsNoKey() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tester = VegaFakeTester()
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: tester, service: service())
        let added = try await add(desk, name: "Ollama", address: "http://localhost:11434/v1", key: "")
        let id = try #require(added.added)
        var patch = SetPatchBody()
        patch.brain = ModelPick(service: id, model: "llava")
        _ = try await set(desk, patch)

        let tested = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "brain"))))
        #expect(tested.ok)
        #expect(tester.tested.last?.key == "")
        tester.setModels(.success([ModelInfo(id: "llava", name: "llava", kind: .chat, takes: [.text], gives: [.text], known: true)]))
        let models = try JSONDecoder().decode(DeskModelsReply.self, from: try await ok(desk, "vega.models", encodeBody(ServiceBody(service: id))))
        #expect(models.models.map(\.id) == ["llava"])
        #expect(tester.modelAsks.last?.key == "")
    }

    @Test func testAndModelsStopAtTheTimeLimit() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vega.json")
        let tester = VegaFakeTester()
        tester.setDelay(0.5)
        let desk = makeDesk(file: file, store: VegaKeychainDouble(), tester: tester, service: service(), timeout: 0.05)
        let added = try await add(desk, name: "Ollama", address: "http://localhost:11434/v1", key: "")
        let id = try #require(added.added)
        var patch = SetPatchBody()
        patch.brain = ModelPick(service: id, model: "llava")
        _ = try await set(desk, patch)

        let reply = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "brain"))))
        #expect(!reply.ok)
        #expect(reply.message.contains("took too long"))

        let timedOut = await failure(desk, "vega.models", encodeBody(ServiceBody(service: id)))
        #expect(timedOut?.message.contains("took too long") == true)
    }

    @Test func keyReadIsInsideTheTimeLimit() async throws {
        final class SlowReads: @unchecked Sendable {
            private let lock = NSLock()
            private var on = false
            var enabled: Bool {
                get { lock.withLock { on } }
                set { lock.withLock { on = newValue } }
            }
        }
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let slow = SlowReads()
        let keys = VegaKeys(service: name, runner: { arguments, input in
            if slow.enabled, arguments.first == "find-generic-password" {
                try await Task.sleep(for: .milliseconds(400))
            }
            return try await store.run(arguments, input)
        })
        let tester = VegaFakeTester()
        let desk = VegaDesk(file: folder.appendingPathComponent("vega.json"), keys: keys, tester: tester, timeout: 0.05)
        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-slow-key-123456")
        let id = try #require(added.added)
        var patch = SetPatchBody()
        patch.brain = ModelPick(service: id, model: "gpt-4o")
        patch.hearing = HearingChoice(how: .service, pick: ModelPick(service: id, model: "whisper-1"))
        patch.speaking = SpeakingChoice(how: .service, pick: ModelPick(service: id, model: "tts-1"), speaker: "nova")
        patch.live = LiveChoice(on: true, pick: ModelPick(service: id, model: "gpt-realtime-2.1"))
        _ = try await set(desk, patch)
        _ = try await setKey(desk, service: "search", key: "tf-slow-key-123456")
        slow.enabled = true

        let message = "The Mac's keychain did not answer. Try again."
        for job in VegaJob.allCases {
            let reply = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: job.rawValue))))
            #expect(!reply.ok)
            #expect(reply.message == message)
        }
        let search = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "search"))))
        #expect(!search.ok)
        #expect(search.message == message)
        let models = await failure(desk, "vega.models", encodeBody(ServiceBody(service: id)))
        #expect(models?.message == message)
        #expect(tester.tested.isEmpty && tester.modelAsks.isEmpty && tester.searchAsks.isEmpty)
    }

    @Test func keyReadAndServiceCallHaveTheirOwnTimeLimits() async throws {
        final class Slow: @unchecked Sendable {
            private let lock = NSLock()
            private var on = false
            var enabled: Bool {
                get { lock.withLock { on } }
                set { lock.withLock { on = newValue } }
            }
        }
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VegaKeychainDouble(), name = service()
        let slow = Slow()
        let keys = VegaKeys(service: name, runner: { arguments, input in
            if slow.enabled, arguments.first == "find-generic-password" {
                try await Task.sleep(for: .milliseconds(180))
            }
            return try await store.run(arguments, input)
        })
        let tester = VegaFakeTester()
        tester.setDelay(0.18)
        let desk = VegaDesk(file: folder.appendingPathComponent("vega.json"), keys: keys, tester: tester, timeout: 0.3)
        let added = try await add(desk, name: "OpenAI", address: "https://api.openai.com/v1", key: "sk-own-limits-123456")
        let id = try #require(added.added)
        var patch = SetPatchBody()
        patch.brain = ModelPick(service: id, model: "gpt-4o")
        _ = try await set(desk, patch)
        _ = try await setKey(desk, service: "search", key: "tf-own-limits-123456")
        slow.enabled = true

        // Each part takes 0.18s of its own 0.3s limit: together they pass the old shared limit and still work.
        let tested = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "brain"))))
        #expect(tested.ok, "\(tested.message)")
        let search = try JSONDecoder().decode(DeskTestReply.self, from: try await ok(desk, "vega.test", encodeBody(JobBody(job: "search"))))
        #expect(search.ok, "\(search.message)")
        let models = try JSONDecoder().decode(DeskModelsReply.self, from: try await ok(desk, "vega.models", encodeBody(ServiceBody(service: id))))
        #expect(models.models.count == 1)
    }

    @Test func cancellingTheCallerStopsTheWorkAtOnce() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tester = VegaFakeTester()
        tester.setDelay(10)
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: tester, service: service(), timeout: 30)
        let added = try await add(desk, name: "Ollama", address: "http://localhost:11434/v1", key: "")
        let id = try #require(added.added)
        var patch = SetPatchBody()
        patch.brain = ModelPick(service: id, model: "llava")
        _ = try await set(desk, patch)

        let call = Task { await desk.handle(method: "vega.test", payload: encodeBody(JobBody(job: "brain"))) }
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        call.cancel()
        _ = await call.value
        #expect(start.duration(to: .now) < .seconds(2))
        let began = ContinuousClock.now
        while tester.stopped == 0, began.duration(to: .now) < .seconds(2) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(tester.stopped == 1)
    }

    // MARK: The rest

    @Test func showAndForgetCallTheirClosures() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        var shown = 0, forgotten = 0
        desk.onShow = { shown += 1 }
        desk.onForget = { forgotten += 1 }

        let shownState = try JSONDecoder().decode(DeskState.self, from: try await ok(desk, "vega.show"))
        #expect(shown == 1 && forgotten == 0)
        #expect(shownState.settings == VegaSettings())

        let forgottenState = try JSONDecoder().decode(DeskState.self, from: try await ok(desk, "vega.forget"))
        #expect(shown == 1 && forgotten == 1)
        #expect(forgottenState.settings == VegaSettings())
    }

    @Test func forgetTurnsAThrownErrorIntoSentence() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        desk.onForget = { throw ForgetTrouble() }
        let refused = await failure(desk, "vega.forget")
        #expect(refused?.message == "The notes of past tasks could not be forgotten.")
    }

    // MARK: Asking Vega

    @Test func askPassesTrimmedWordsAndKindToOnAsk() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        var patch = SetPatchBody()
        patch.enabled = true
        let saved = try await set(desk, patch)
        var asked: [(text: String, ask: String)] = []
        desk.onAsk = { text, ask in
            asked.append((text, ask.rawValue))
            return nil
        }

        let pcState = try JSONDecoder().decode(DeskState.self, from: try await ok(desk, "vega.ask", askBody("  open Steam  ", .pc)))
        let askState = try JSONDecoder().decode(DeskState.self, from: try await ok(desk, "vega.ask", askBody("what time is it", .ask)))
        #expect(pcState.settings == saved.settings)
        #expect(askState.settings == saved.settings)
        #expect(asked.count == 2)
        #expect(asked[0].text == "open Steam" && asked[0].ask == "pc")
        #expect(asked[1].text == "what time is it" && asked[1].ask == "ask")
    }

    @Test func askRefusesWordsOutsideTheLength() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        var patch = SetPatchBody()
        patch.enabled = true
        _ = try await set(desk, patch)
        var asked: [String] = []
        desk.onAsk = { text, _ in
            asked.append(text)
            return nil
        }

        for words in ["", "   \n\t ", String(repeating: "a", count: 2001)] {
            let refused = await failure(desk, "vega.ask", askBody(words, .pc))
            #expect(refused?.message == "A message for Vega can be 1 to 2000 characters long.")
        }
        #expect(asked.isEmpty)
        for words in ["a", String(repeating: "b", count: 2000)] {
            _ = try await ok(desk, "vega.ask", askBody(words, .ask))
        }
        #expect(asked.map(\.count) == [1, 2000])
    }

    @Test func askRefusesAnUnknownKind() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        var patch = SetPatchBody()
        patch.enabled = true
        _ = try await set(desk, patch)
        var called = false
        desk.onAsk = { _, _ in called = true; return nil }

        let unknown = await failure(desk, "vega.ask", Data(#"{"text":"open Steam","as":"type"}"#.utf8))
        #expect(unknown?.message == "Vega could not read that request.")
        let missing = await failure(desk, "vega.ask", Data(#"{"text":"open Steam"}"#.utf8))
        #expect(missing?.message == "Vega could not read that request.")
        #expect(!called)
    }

    @Test func askSaysWhenVegaIsOff() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        var called = false
        desk.onAsk = { _, _ in called = true; return nil }
        let refused = await failure(desk, "vega.ask", askBody("open Steam", .pc))
        #expect(refused?.message == "Vega is off. Turn it on in Settings, Vega.")
        #expect(!called)
    }

    @Test func askSaysWhenOnAskIsMissing() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        var patch = SetPatchBody()
        patch.enabled = true
        _ = try await set(desk, patch)
        let refused = await failure(desk, "vega.ask", askBody("open Steam", .pc))
        #expect(refused?.message == "Vega isn't ready yet. Try again in a moment.")
    }

    @Test func askReturnsTheSentenceFromOnAskAsTheError() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())
        var patch = SetPatchBody()
        patch.enabled = true
        _ = try await set(desk, patch)
        desk.onAsk = { _, _ in "Could not start that just now." }
        let refused = await failure(desk, "vega.ask", askBody("open Steam", .pc))
        #expect(refused?.message == "Could not start that just now.")
    }

    @Test func unknownCallsAndBrokenPayloadsGiveSentences() async throws {
        let folder = vegaTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = makeDesk(file: folder.appendingPathComponent("vega.json"), store: VegaKeychainDouble(), tester: VegaFakeTester(), service: service())

        let unknown = await failure(desk, "vega.nope")
        #expect(unknown?.message == "Vega can't do that.")
        for method in ["vega.set", "vega.addService", "vega.removeService", "vega.setKey", "vega.removeKey", "vega.test", "vega.models"] {
            let broken = await failure(desk, method, Data("nope".utf8))
            #expect(broken != nil)
            #expect(!(broken?.message.isEmpty ?? true))
        }
        let unknownJob = await failure(desk, "vega.test", Data(#"{"job":"hands"}"#.utf8))
        #expect(unknownJob != nil)
        #expect(!(unknownJob?.message.isEmpty ?? true))
    }
}
