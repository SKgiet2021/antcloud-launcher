import Darwin
import Foundation

/// Checks one job's model with a key, runs a TinyFish search, and lists a service's models.
/// The real one talks to the services; tests use a small stand-in.
public protocol VegaTester: Sendable {
    func test(job: VegaJob, settings: VegaSettings, key: String) async throws -> String
    func testSearch(key: String) async throws -> String
    func models(service: VegaService, key: String) async throws -> [ModelInfo]
}

/// The native side of the Vega settings page: keeps the settings in a small
/// JSON file, keeps the keys in the Keychain through `VegaKeys`, and answers
/// the page's calls. No answer ever contains a key.
@MainActor
public final class VegaDesk {
    public static let shortcut = "⌃⌥Space"
    public static let limit = 300
    /// TinyFish keeps its key under this id, at its own host.
    static let searchID = "search"
    static let searchAddress = "https://api.search.tinyfish.ai"
    static let mostServices = 20

    nonisolated public static var defaultFile: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return support.appending(path: "Antcloud/vega.json")
    }

    private let file: URL
    private let keys: VegaKeys
    private let tester: any VegaTester
    private let onChange: (VegaSettings) -> Void
    private let timeout: TimeInterval?
    public private(set) var settings: VegaSettings

    /// Called for `vega.show`, to open Vega's panel.
    public var onShow: (() -> Void)?
    /// Called for `vega.forget`, to forget how tasks were done.
    public var onForget: (() throws -> Void)?
    /// Called for `vega.ask`, with the trimmed words and what to do. A returned sentence says why it was not taken.
    public var onAsk: ((String, VegaAsk) -> String?)?

    public init(
        file: URL = VegaDesk.defaultFile,
        keys: VegaKeys = VegaKeys(),
        tester: any VegaTester,
        onChange: @escaping (VegaSettings) -> Void = { _ in },
        timeout: TimeInterval? = nil
    ) {
        self.file = file
        self.keys = keys
        self.tester = tester
        self.onChange = onChange
        self.timeout = timeout
        self.settings = VegaDesk.load(from: file)
    }

    /// Handles one call from the page. Errors carry a sentence the page can show.
    public func handle(method: String, payload: Data) async -> Result<Data, VegaFailure> {
        do {
            return .success(try await answer(method, payload: payload))
        } catch let failure as VegaFailure {
            return .failure(failure)
        } catch {
            return .failure(VegaFailure(VegaDesk.sentence(for: error)))
        }
    }

    // MARK: Calls

    private func answer(_ method: String, payload: Data) async throws -> Data {
        switch method {
        case "vega.get":
            return try await stateData()

        case "vega.set":
            let request = try decode(SetRequest.self, payload)
            let next = try applying(request.settings)
            try write(next)
            settings = next
            onChange(next)
            return try await stateData()

        case "vega.addService":
            let request = try decode(AddServiceRequest.self, payload)
            return try await addService(request)

        case "vega.removeService":
            let request = try decode(ServiceRequest.self, payload)
            return try await removeService(request.service)

        case "vega.setKey":
            let request = try decode(SetKeyRequest.self, payload)
            let target = try keyTarget(for: request.service)
            let key = request.key.trimmingCharacters(in: .whitespacesAndNewlines)
            try await keys.save(key, id: target.id, address: target.address)
            return try await stateData()

        case "vega.removeKey":
            let request = try decode(ServiceRequest.self, payload)
            let target = try keyTarget(for: request.service)
            try await keys.remove(id: target.id, address: target.address)
            return try await stateData()

        case "vega.models":
            let request = try decode(ServiceRequest.self, payload)
            guard let service = settings.service(request.service) else {
                throw VegaFailure("That service isn't there any more.")
            }
            let keys = self.keys, tester = self.tester
            let readLimit = keyLimit()
            let found: [ModelInfo]
            do {
                let key = try await VegaDesk.limited(readLimit, timedOut: { VegaFailure(VegaKeys.didNotAnswer) }) {
                    try await VegaDesk.savedKey(for: service, keys: keys)
                }
                found = try await VegaDesk.limited(limitForModels(service)) {
                    try await tester.models(service: service, key: key)
                }
            } catch let failure as VegaFailure {
                throw failure
            } catch {
                throw VegaFailure(VegaDesk.sentence(for: error))
            }
            return try encode(ModelsReply(models: found))

        case "vega.test":
            let request = try decode(TestRequest.self, payload)
            let reply: TestReply
            do {
                let message: String
                switch request.job {
                case .search:
                    let keys = self.keys, tester = self.tester
                    let id = VegaDesk.searchID, address = VegaDesk.searchAddress
                    let readLimit = keyLimit()
                    let key = try await VegaDesk.limited(readLimit, timedOut: { VegaFailure(VegaKeys.didNotAnswer) }) {
                        guard let key = try await keys.key(id: id, address: address) else {
                            throw VegaFailure("Add a key for this service first.")
                        }
                        return key
                    }
                    message = try await VegaDesk.limited(limitForSearch()) {
                        try await tester.testSearch(key: key)
                    }
                case .job(let job):
                    // One snapshot for the choice, the key's service and the test itself, so a change
                    // made while the key is read can never send this key to another service.
                    let current = settings
                    let pick = current.pick(for: job)
                    guard !pick.service.isEmpty else { throw VegaFailure("Choose a model for this job first.") }
                    guard let service = current.service(pick.service) else {
                        throw VegaFailure("That service isn't there any more.")
                    }
                    if job != .live && pick.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw VegaFailure("Choose a model for this job first.")
                    }
                    let keys = self.keys, tester = self.tester
                    let readLimit = keyLimit()
                    let key = try await VegaDesk.limited(readLimit, timedOut: { VegaFailure(VegaKeys.didNotAnswer) }) {
                        try await VegaDesk.savedKey(for: service, keys: keys)
                    }
                    message = try await VegaDesk.limited(limitForTest(service)) {
                        try await tester.test(job: job, settings: current, key: key)
                    }
                }
                reply = TestReply(ok: true, message: message)
            } catch let failure as VegaFailure {
                reply = TestReply(ok: false, message: failure.message)
            } catch {
                reply = TestReply(ok: false, message: VegaDesk.sentence(for: error))
            }
            return try encode(reply)

        case "vega.show":
            onShow?()
            return try await stateData()

        case "vega.forget":
            do {
                try onForget?()
            } catch {
                throw VegaFailure(VegaDesk.sentence(for: error))
            }
            return try await stateData()

        case "vega.ask":
            let request = try decode(AskRequest.self, payload)
            let words = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...2000).contains(words.count) else {
                throw VegaFailure("A message for Vega can be 1 to 2000 characters long.")
            }
            guard settings.enabled else { throw VegaFailure("Vega is off. Turn it on in Settings, Vega.") }
            guard let onAsk else { throw VegaFailure("Vega isn't ready yet. Try again in a moment.") }
            if let why = onAsk(words, request.ask) { throw VegaFailure(why) }
            return try await stateData()

        default:
            throw VegaFailure("Vega can't do that.")
        }
    }

    // MARK: Services

    private func addService(_ request: AddServiceRequest) async throws -> Data {
        let name = (request.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var address = request.address.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") { address.removeLast() }
        guard let base = ServiceAddress(address) else { throw VegaFailure(VegaKeys.addressProblem) }
        let key = (request.key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let format = request.format
        let chosenName = name.isEmpty ? base.host : name
        guard (1...40).contains(chosenName.count) else {
            throw VegaFailure("A service name can be 1 to 40 characters long.")
        }
        if settings.services.contains(where: { $0.format == format && sameAddress($0.address, base) }) {
            throw VegaFailure("You already added this service.")
        }
        guard settings.services.count < VegaDesk.mostServices else {
            throw VegaFailure("You can add up to 20 services.")
        }
        if key.isEmpty && !base.isLocal { throw VegaFailure(VegaKeys.keyProblem) }
        if !key.isEmpty, let problem = VegaKeys.problem(with: key) { throw VegaFailure(problem) }

        var id = ""
        repeat {
            let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            id = String(raw.prefix(8))
        } while settings.services.contains { $0.id == id }

        // The key goes in first, so a service never points at a key that is not there yet.
        if !key.isEmpty {
            try await keys.save(key, id: id, address: address)
        }
        // Look at the settings again after the wait, then write without waiting in between.
        let nameNow = name.isEmpty ? base.host : name
        if settings.services.contains(where: { $0.format == format && sameAddress($0.address, base) }) {
            if !key.isEmpty { try? await keys.remove(id: id, address: address) }
            throw VegaFailure("You already added this service.")
        }
        guard settings.services.count < VegaDesk.mostServices else {
            if !key.isEmpty { try? await keys.remove(id: id, address: address) }
            throw VegaFailure("You can add up to 20 services.")
        }
        let service = VegaService(id: id, name: nameNow, format: format, address: address)
        var next = settings
        next.services.append(service)
        do {
            try write(next)
        } catch {
            if !key.isEmpty { try? await keys.remove(id: id, address: address) }
            throw error
        }
        settings = next
        onChange(next)
        let state = await makeState(added: id)
        return try encode(state)
    }

    private func removeService(_ id: String) async throws -> Data {
        guard let service = settings.service(id) else { throw VegaFailure("That service isn't there any more.") }
        // The key goes first, so a Keychain error leaves the service and its settings as they were.
        let key = try? await keys.key(id: service.id, address: service.address)
        try await keys.remove(id: service.id, address: service.address)
        // Look at the settings again after the wait, then write without waiting in between.
        guard settings.service(id) != nil else { throw VegaFailure("That service isn't there any more.") }
        var next = settings
        next.services.removeAll { $0.id == id }
        if next.brain.service == id { next.brain = ModelPick() }
        if next.hearing.pick.service == id { next.hearing.pick = ModelPick() }
        if next.speaking.pick.service == id { next.speaking.pick = ModelPick() }
        if next.live.pick.service == id { next.live.pick = ModelPick() }
        do {
            try write(next)
        } catch {
            if let key { try? await keys.save(key, id: service.id, address: service.address) }
            throw error
        }
        settings = next
        onChange(next)
        return try await stateData()
    }

    /// The id and address a key call is for. "search" means TinyFish at its own host.
    private func keyTarget(for id: String) throws -> (id: String, address: String) {
        if id == VegaDesk.searchID { return (VegaDesk.searchID, VegaDesk.searchAddress) }
        guard let service = settings.service(id) else { throw VegaFailure("That service isn't there any more.") }
        return (service.id, service.address)
    }

    private func sameAddress(_ text: String, _ base: ServiceAddress) -> Bool {
        guard let other = ServiceAddress(text) else { return false }
        return other.base.scheme?.lowercased() == base.base.scheme?.lowercased()
            && other.base.host()?.lowercased() == base.base.host()?.lowercased()
            && other.base.port == base.base.port
            && other.base.path() == base.base.path()
    }

    // MARK: State

    private struct State: Encodable {
        let settings: VegaSettings
        let keys: [String: Bool]
        let needsKey: [String: Bool]
        let live: [String: String]
        let shortcut: String
        let ready: Bool
        let added: String?
    }

    private func stateData(added: String? = nil) async throws -> Data {
        let state = await makeState(added: added)
        return try encode(state)
    }

    private func makeState(added: String? = nil) async -> State {
        let current = settings
        var saved: [String: Bool] = [:]
        var needed: [String: Bool] = [:]
        var live: [String: String] = [:]
        for service in current.services {
            needed[service.id] = VegaDesk.needsKey(service)
            saved[service.id] = await keys.has(id: service.id, address: service.address)
            if let kind = service.liveKind { live[service.id] = kind.rawValue }
        }
        saved[VegaDesk.searchID] = await keys.has(id: VegaDesk.searchID, address: VegaDesk.searchAddress)
        needed[VegaDesk.searchID] = true

        let brain = current.brain
        let picked = !brain.service.isEmpty && !brain.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let exists = current.service(brain.service) != nil
        let hasKey = saved[brain.service] ?? false
        let wantsKey = needed[brain.service] ?? true
        let ready = current.enabled && picked && exists && (hasKey || !wantsKey)
        return State(settings: current, keys: saved, needsKey: needed, live: live,
                     shortcut: VegaDesk.shortcut, ready: ready, added: added)
    }

    /// Whether this service's address wants a key. A model on this Mac does not.
    private nonisolated static func needsKey(_ service: VegaService) -> Bool {
        guard let address = ServiceAddress(service.address) else { return true }
        return !address.isLocal
    }

    // MARK: Keys for a call

    /// The key the tester should use: "" when the service needs none.
    private nonisolated static func savedKey(for service: VegaService, keys: VegaKeys) async throws -> String {
        if needsKey(service) {
            guard let saved = try await keys.key(id: service.id, address: service.address) else {
                throw VegaFailure("Add a key for this service first.")
            }
            return saved
        }
        return (try? await keys.key(id: service.id, address: service.address)) ?? ""
    }

    private nonisolated static let slowMessage = "It took too long. Check your internet and try again."

    /// VegaKeys may wait 90 seconds for the owner to answer the keychain question, and a little more.
    private static let keyReadLimit: TimeInterval = 95

    private func keyLimit() -> TimeInterval {
        timeout ?? VegaDesk.keyReadLimit
    }

    private func limitForTest(_ service: VegaService) -> TimeInterval {
        if let timeout { return timeout }
        let local = ServiceAddress(service.address)?.isLocal == true
        return ServiceTimes.call(isLocal: local) + ServiceTimes.settingsMargin
    }

    private func limitForModels(_ service: VegaService) -> TimeInterval {
        if let timeout { return timeout }
        return ServiceAddress(service.address)?.isLocal == true ? 60 : 30
    }

    private func limitForSearch() -> TimeInterval {
        timeout ?? 30
    }

    // MARK: Settings rules

    /// Puts the changed parts into the current settings. Parts not sent stay as they are.
    private func applying(_ patch: SettingsPatch) throws -> VegaSettings {
        var next = settings
        if let value = patch.enabled { next.enabled = value }
        if let value = patch.search { next.search = value }
        if let value = patch.everyStep { next.everyStep = value }
        if let value = patch.remembers { next.remembers = value }
        if let value = patch.agent { next.agent = value }
        if let value = patch.confirm { next.confirm = value }
        if let value = patch.brain {
            var pick = value
            pick.service = clean(pick.service)
            pick.model = clean(pick.model)
            next.brain = try checked(pick)
        }
        if let value = patch.hearing {
            var hearing = value
            hearing.pick.service = clean(hearing.pick.service)
            hearing.pick.model = clean(hearing.pick.model)
            hearing.pick = try checked(hearing.pick)
            next.hearing = hearing
        }
        if let value = patch.speaking {
            var speaking = value
            speaking.pick.service = clean(speaking.pick.service)
            speaking.pick.model = clean(speaking.pick.model)
            speaking.pick = try checked(speaking.pick)
            speaking.speaker = clean(speaking.speaker)
            next.speaking = speaking
        }
        if let value = patch.live {
            var live = value
            live.pick.service = clean(live.pick.service)
            live.pick.model = clean(live.pick.model)
            live.pick = try checked(live.pick)
            live.speaker = clean(live.speaker)
            next.live = live
        }
        return next
    }

    /// A pick either names a service we have or is empty. Empty model is fine for live (their default).
    private func checked(_ pick: ModelPick) throws -> ModelPick {
        let service = pick.service.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = pick.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if service.isEmpty {
            if model.isEmpty { return ModelPick() }
            throw VegaFailure("That service isn't there any more.")
        }
        guard settings.service(service) != nil else { throw VegaFailure("That service isn't there any more.") }
        return ModelPick(service: service, model: model)
    }

    private func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(VegaDesk.limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: File

    private static func load(from file: URL) -> VegaSettings {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(VegaSettings.self, from: data)
        else { return VegaSettings() }
        return cleaned(saved)
    }

    /// Drops what a hand-edited or older file could hold that the app cannot use.
    private static func cleaned(_ saved: VegaSettings) -> VegaSettings {
        var next = saved
        var seen = Set<String>()
        next.services = saved.services.filter { service in
            guard VegaKeys.isValidID(service.id), ServiceAddress(service.address) != nil else { return false }
            return seen.insert(service.id).inserted
        }
        let ids = Set(next.services.map(\.id))
        func kept(_ pick: ModelPick) -> ModelPick {
            if pick.service.isEmpty { return .init() }
            return ids.contains(pick.service) ? pick : .init()
        }
        next.brain = kept(next.brain)
        next.hearing.pick = kept(next.hearing.pick)
        next.speaking.pick = kept(next.speaking.pick)
        next.live.pick = kept(next.live.pick)
        return next
    }

    /// Writes a sibling file with 0600 and renames it over the old one, so a
    /// crash or a full disk never leaves half a settings file behind.
    private func write(_ settings: VegaSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(settings) else { throw VegaFailure("Vega settings could not be saved.") }
        let folder = file.deletingLastPathComponent()
        let manager = FileManager.default
        let temp = folder.appendingPathComponent(".vega-\(UUID().uuidString).tmp")
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard descriptor >= 0 else { throw VegaFailure("Vega settings could not be saved.") }
            var failed = false
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(descriptor, base.advanced(by: offset), raw.count - offset)
                    if written <= 0 { failed = true; break }
                    offset += written
                }
            }
            if failed || fsync(descriptor) != 0 { close(descriptor); throw VegaFailure("Vega settings could not be saved.") }
            close(descriptor)
            guard rename(temp.path, file.path) == 0 else { throw VegaFailure("Vega settings could not be saved.") }
        } catch {
            try? manager.removeItem(at: temp)
            if let failure = error as? VegaFailure { throw failure }
            throw VegaFailure("Vega settings could not be saved.")
        }
    }

    // MARK: JSON

    private struct SetRequest: Decodable { let settings: SettingsPatch }

    /// Only the top-level parts that changed. "services" is refused here.
    private struct SettingsPatch: Decodable {
        var enabled: Bool?
        var brain: ModelPick?
        var hearing: HearingChoice?
        var speaking: SpeakingChoice?
        var live: LiveChoice?
        var search: Bool?
        var everyStep: Bool?
        var remembers: Bool?
        var agent: VegaAgentChoice?
        var confirm: VegaConfirm?

        enum CodingKeys: String, CodingKey {
            case enabled, services, brain, hearing, speaking, live, search, everyStep, remembers, agent, confirm
        }

        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            if box.contains(.services) { throw VegaFailure("Vega can't do that.") }
            enabled = try box.decodeIfPresent(Bool.self, forKey: .enabled)
            brain = try box.decodeIfPresent(ModelPick.self, forKey: .brain)
            hearing = try box.decodeIfPresent(HearingChoice.self, forKey: .hearing)
            speaking = try box.decodeIfPresent(SpeakingChoice.self, forKey: .speaking)
            live = try box.decodeIfPresent(LiveChoice.self, forKey: .live)
            search = try box.decodeIfPresent(Bool.self, forKey: .search)
            everyStep = try box.decodeIfPresent(Bool.self, forKey: .everyStep)
            remembers = try box.decodeIfPresent(Bool.self, forKey: .remembers)
            agent = try box.decodeIfPresent(VegaAgentChoice.self, forKey: .agent)
            confirm = try box.decodeIfPresent(VegaConfirm.self, forKey: .confirm)
        }
    }

    private struct AddServiceRequest: Decodable {
        let name: String?
        let format: ServiceFormat
        let address: String
        let key: String?
    }

    private struct ServiceRequest: Decodable { let service: String }
    private struct SetKeyRequest: Decodable { let service: String; let key: String }
    private struct TestRequest: Decodable { let job: TestTarget }

    private struct AskRequest: Decodable {
        let text: String
        let ask: VegaAsk

        enum CodingKeys: String, CodingKey { case text, ask = "as" }
    }

    private enum TestTarget: Decodable {
        case job(VegaJob)
        case search

        init(from decoder: any Decoder) throws {
            let box = try decoder.singleValueContainer()
            let raw = try box.decode(String.self)
            if raw == "search" {
                self = .search
            } else if let job = VegaJob(rawValue: raw) {
                self = .job(job)
            } else {
                throw DecodingError.dataCorruptedError(in: box, debugDescription: "Unknown job")
            }
        }
    }

    private struct TestReply: Encodable { let ok: Bool; let message: String }
    private struct ModelsReply: Encodable { let models: [ModelInfo] }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch let failure as VegaFailure {
            throw failure
        } catch {
            throw VegaFailure("Vega could not read that request.")
        }
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(value)
        } catch {
            throw VegaFailure("Vega could not answer.")
        }
    }

    private nonisolated static func sentence(for error: any Error) -> String {
        if let failure = error as? VegaFailure { return failure.message }
        if let description = (error as? LocalizedError)?.errorDescription, !description.isEmpty { return description }
        let text = error.localizedDescription
        return text.isEmpty ? "That did not work." : text
    }

    // MARK: Time limit

    /// Runs `work`, but gives up after `seconds`. The work runs apart from the
    /// caller, so a service that ignores being cancelled cannot hold the answer.
    /// Cancelling the caller stops the work and the timer at once.
    private nonisolated static func limited<T: Sendable>(
        _ seconds: TimeInterval,
        timedOut: @escaping @Sendable () -> VegaFailure = { VegaFailure("It took too long. Check your internet and try again.") },
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let state = VegaTimeout<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                guard state.start(continuation) else { return }
                let timer = Task.detached {
                    try? await Task.sleep(for: .seconds(max(0.001, seconds)))
                    if Task.isCancelled { return }
                    state.stop(with: timedOut())
                }
                state.setTimer(timer)
                let worker = Task.detached {
                    guard !Task.isCancelled else { return }
                    do {
                        let value = try await work()
                        state.complete(.success(value))
                    } catch {
                        state.complete(.failure(error))
                    }
                }
                state.setWorker(worker)
            }
        } onCancel: {
            state.cancel()
        }
    }
}

/// Lets only the first of work, timer or cancellation finish the continuation.
private final class VegaTimeout<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var finished = false
    private var cancelledEarly = false
    private var timer: Task<Void, Never>?
    private var worker: Task<Void, Never>?

    /// Stores the continuation. Returns false when cancellation came first.
    func start(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
        let early = lock.withLock { () -> Bool in
            if cancelledEarly {
                finished = true
                return true
            }
            self.continuation = continuation
            return false
        }
        if early {
            continuation.resume(throwing: CancellationError())
            return false
        }
        return true
    }

    func setTimer(_ task: Task<Void, Never>) {
        let stop = lock.withLock { () -> Bool in
            if finished { return true }
            timer = task
            return false
        }
        if stop { task.cancel() }
    }

    func setWorker(_ task: Task<Void, Never>) {
        let stop = lock.withLock { () -> Bool in
            if finished { return true }
            worker = task
            return false
        }
        if stop { task.cancel() }
    }

    func complete(_ result: Result<T, any Error>) {
        let resume: CheckedContinuation<T, any Error>? = lock.withLock {
            guard !finished, let continuation else { return nil }
            finished = true
            self.continuation = nil
            timer?.cancel()
            return continuation
        }
        guard let resume else { return }
        switch result {
        case .success(let value): resume.resume(returning: value)
        case .failure(let error): resume.resume(throwing: error)
        }
    }

    /// Ends the work from the timer, cancelling what is already stored and any work stored later.
    func stop(with error: any Error) {
        let resume: CheckedContinuation<T, any Error>? = lock.withLock {
            guard !finished, let continuation else { return nil }
            finished = true
            self.continuation = nil
            timer?.cancel()
            worker?.cancel()
            return continuation
        }
        resume?.resume(throwing: error)
    }

    func cancel() {
        let resume: CheckedContinuation<T, any Error>? = lock.withLock {
            guard !finished else { return nil }
            guard let continuation else {
                cancelledEarly = true
                return nil
            }
            finished = true
            self.continuation = nil
            timer?.cancel()
            worker?.cancel()
            return continuation
        }
        resume?.resume(throwing: CancellationError())
    }
}
