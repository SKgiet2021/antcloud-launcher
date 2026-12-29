import CoreGraphics
import Foundation
import ImageIO

/// A model the person chose, with the key for it. Speaks OpenAI's format or Anthropic's.
public struct ServiceBrain: Brain {
    private let model: String
    private let format: ServiceFormat
    private let base: ServiceAddress
    private let client: ServiceClient
    private let tuning: ServiceTuning
    /// One name per conversation; a task copy gets a new one. CommandCode uses it to keep a task together.
    private(set) var conversation = UUID().uuidString
    /// Only a JSON object may come back. Without it DeepSeek at times answers in the form of its own tool calls, and then goes on that way.
    private var json = false
    /// Seconds of silence before a step is asked a second time. Only tests set it.
    var patience: Double?

    /// nil when the address is not allowed, the model has no name, or a key is missing for a service far away.
    public init?(choice: BrainChoice, key: String) {
        self.init(choice: choice, key: key, pause: ServiceRetry.pause, protocols: [])
    }

    init?(choice: BrainChoice, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) {
        guard let base = ServiceAddress(choice.address) else { return nil }
        let model = choice.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServiceClient.emptyKeyAllowed(cleanKey, base: base) else { return nil }
        self.model = model
        format = choice.format
        self.base = base
        self.tuning = ServiceTuning()
        client = ServiceClient(base: base, format: choice.format, key: cleanKey, pause: pause, protocols: protocols)
    }

    /// The name a person knows a service by, from its host.
    public static func name(for host: String) -> String {
        let raw = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bare = bareHost(raw)
        if ["localhost", "127.0.0.1", "::1", "0.0.0.0"].contains(bare) { return "the model on this Mac" }
        // Google is recognised only at its usual port; another port is some other service.
        if bare == "generativelanguage.googleapis.com", !ServiceHost.isUsualPort(raw) { return raw }
        let known: [String: String] = [
            "api.openai.com": "OpenAI", "openai.com": "OpenAI",
            "api.anthropic.com": "Anthropic", "anthropic.com": "Anthropic",
            "api.commandcode.ai": "CommandCode", "commandcode.ai": "CommandCode",
            "openrouter.ai": "OpenRouter",
            "generativelanguage.googleapis.com": "Google",
            "api.groq.com": "Groq", "groq.com": "Groq",
            "api.mistral.ai": "Mistral", "mistral.ai": "Mistral",
            "api.x.ai": "xAI", "x.ai": "xAI",
            "api.deepseek.com": "DeepSeek", "deepseek.com": "DeepSeek",
        ]
        if let name = known[bare] { return name }
        let domains = [
            ("openai.com", "OpenAI"), ("anthropic.com", "Anthropic"), ("commandcode.ai", "CommandCode"),
            ("openrouter.ai", "OpenRouter"), ("groq.com", "Groq"), ("mistral.ai", "Mistral"),
            ("x.ai", "xAI"), ("deepseek.com", "DeepSeek"),
        ]
        for (domain, name) in domains where bare.hasSuffix("." + domain) { return name }
        return raw
    }

    /// The host without its port or IPv6 brackets.
    private static func bareHost(_ host: String) -> String {
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }
            return String(host[host.index(after: host.startIndex)..<close])
        }
        // An IPv6 literal such as "::1" has more than one colon and no port.
        if host.filter({ $0 == ":" }).count > 1 { return host }
        if let colon = host.firstIndex(of: ":") { return String(host[..<colon]) }
        return host
    }

    private var optionEndpoint: URL {
        base.endpoint(format == .openai ? "chat/completions" : "messages")
    }

    private var isCommandCode: Bool { client.bareHost == "api.commandcode.ai" }

    public func forTask() -> any Brain {
        var fresh = self
        fresh.conversation = UUID().uuidString
        return fresh
    }

    public var window: Int { ModelWindow.tokens(for: model) }

    public func withConversation(_ id: String) -> any Brain {
        var same = self
        same.conversation = id
        return same
    }

    public func strict() -> any Brain {
        var same = self
        same.json = true
        return same
    }

    public func prepare(system: String) async {
        guard !Task.isCancelled else { return }
        var request = URLRequest(url: optionEndpoint)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        _ = try? await client.session.data(for: request)
    }

    public func think(system: String, text: String, jpeg: Data?, careful: Bool = true) async throws -> Thought {
        try await think(system: system, text: text, jpeg: jpeg, film: nil, careful: careful)
    }

    public func think(system: String, text: String, jpeg: Data?, film: Data?, careful: Bool) async throws -> Thought {
        let effort: Effort = careful ? .normal : .quick
        var pictures: [Data] = []
        if let jpeg { pictures.append(jpeg) }
        if let film { pictures.append(film) }
        return try await think(
            system: system,
            turns: [Turn(role: .user, text: text, pictures: pictures)],
            effort: effort,
            maxTokens: effort.maxTokens
        )
    }

    public func think(system: String, turns: [Turn], effort: Effort, maxTokens: Int) async throws -> Thought {
        var room = maxTokens
        var doubled = false
        var changes = 0
        // Some hosts behind a service refuse a question that must come back as JSON. Then it is asked once more without that:
        // Step.read understands the other forms too.
        var strict = json
        let hasPicture = turns.contains { $0.role == .user && !$0.pictures.isEmpty }
        while true {
            try Task.checkCancellation()
            let state = tuning.current
            let asksJSON = strict && !state.dropJSON && format == .openai
            var body = makeBody(system: system, turns: turns, effort: effort, maxTokens: room, state: state)
            if asksJSON { body["response_format"] = ["type": "json_object"] }
            var request = URLRequest(url: optionEndpoint)
            request.httpMethod = "POST"
            // A model on this Mac first has to load, which can take minutes.
            request.timeoutInterval = ServiceTimes.call(isLocal: base.isLocal)
            client.authorize(&request)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if isCommandCode { request.setValue(conversation, forHTTPHeaderField: "CommandCode-Session-Id") }
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

            // The steps of a job wait for no request that got lost. A model on this Mac would only get slower by a second one.
            let answer = json && !base.isLocal
                ? try await sendAgainWhenSilent(request, after: patience ?? (effort == .quick ? 3 : effort == .deep ? 25 : 12))
                : try await client.send(request, subject: "question", allowOptions: true)
            if answer.status == 400 || answer.status == 422 {
                if changes < 5, tuning.learn(from: answer.message, format: format) {
                    changes += 1
                    continue
                }
                if asksJSON, !ServiceText.saysContextTooLong(PilotError.brain(answer.message)), !ServiceText.saysCantSeeInError(answer.message) {
                    strict = false
                    continue
                }
                if hasPicture, ServiceText.saysCantSeeInError(answer.message) {
                    throw PilotError.brain(ServiceText.vision)
                }
                throw PilotError.brain(ServiceText.refused(client.name, answer.status, detail: answer.message, key: client.key))
            }

            let parsed = try Self.parse(answer.data, format: format, name: client.name)
            // Vega's own answers are JSON. "I can't see a photo there" inside one is about the PC, not about the model.
            if hasPicture, !parsed.text.contains("{"), ServiceText.saysCantSeeInAnswer(parsed.text) {
                throw PilotError.brain(ServiceText.vision)
            }
            // All the room went to thinking and none to the answer: ask once more with twice the room.
            if parsed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, parsed.truncatedEmpty, !doubled {
                doubled = true
                room *= 2
                continue
            }
            return Thought(text: parsed.text, tokens: parsed.tokens, prompt: parsed.prompt)
        }
    }

    private enum Heard { case answer(Result<ServiceResponse, any Error>), silence(after: Int) }

    /// Now and then a service takes a question and never answers it, while the next one is answered at once (CommandCode on
    /// 2026-12-27: one in eight). So after some silence the same question goes out again, up to three in all, and the first answer counts.
    private func sendAgainWhenSilent(_ request: URLRequest, after seconds: Double) async throws -> ServiceResponse {
        try await withThrowingTaskGroup(of: Heard.self) { group in
            defer { group.cancelAll() }
            var sent = 0, open = 0
            func ask() {
                var copy = request
                // The same name may lead to the same stuck host.
                if sent > 0, isCommandCode { copy.setValue(UUID().uuidString, forHTTPHeaderField: "CommandCode-Session-Id") }
                let question = copy
                sent += 1
                open += 1
                group.addTask {
                    do { return .answer(.success(try await client.send(question, subject: "question", allowOptions: true))) } catch { return .answer(.failure(error)) }
                }
                let number = sent
                if number < 3 { group.addTask { try await Task.sleep(for: .seconds(seconds)); return .silence(after: number) } }
            }
            ask()
            while let heard = try await group.next() {
                try Task.checkCancellation()
                switch heard {
                case .answer(.success(let answer)): return answer
                case .answer(.failure(let error)):
                    open -= 1
                    guard case PilotError.brain(let why) = error, why == ServiceText.slow(client.name) else { throw error }
                    if open > 0 { continue }
                    guard sent < 3 else { throw error }
                    ask()
                case .silence(let number):
                    // The clock of an older question says nothing about the newer one.
                    if number == sent { ask() }
                }
            }
            throw CancellationError()
        }
    }

    private func makeBody(system: String, turns: [Turn], effort: Effort, maxTokens: Int, state: ServiceTuning.State) -> [String: Any] {
        switch format {
        case .openai:
            func picture(_ data: Data) -> [String: Any] {
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + data.base64EncodedString()]]
            }
            var messages: [[String: Any]] = [["role": "system", "content": system]]
            for turn in turns {
                switch turn.role {
                case .assistant:
                    messages.append(["role": "assistant", "content": turn.text])
                case .user:
                    let pictures = turn.pictures.map(picture)
                    messages.append(["role": "user", "content": pictures + [["type": "text", "text": turn.text]]])
                }
            }
            var body: [String: Any] = ["model": model, "messages": messages]
            body[state.swapMaxTokens ? "max_completion_tokens" : "max_tokens"] = maxTokens
            if !state.dropTemperature { body["temperature"] = 0 }
            if !state.dropReasoning { body["reasoning_effort"] = effort.reasoning }
            return body
        case .anthropic:
            func picture(_ data: Data) -> [String: Any] {
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()]]
            }
            // Roles must alternate: neighbours of the same role join into one message.
            var joined: [(role: Turn.Role, pictures: [Data], texts: [String])] = []
            for turn in turns {
                if let last = joined.indices.last, joined[last].role == turn.role {
                    joined[last].texts.append(turn.text)
                    if turn.role == .user { joined[last].pictures += turn.pictures }
                } else {
                    joined.append((role: turn.role, pictures: turn.role == .user ? turn.pictures : [], texts: [turn.text]))
                }
            }
            // A conversation starts with the owner's side, never with the model's.
            while let first = joined.first, first.role == .assistant { joined.removeFirst() }
            var messages: [[String: Any]] = []
            for (index, message) in joined.enumerated() {
                var content: [[String: Any]] = []
                if message.role == .user { content += message.pictures.map(picture) }
                var block: [String: Any] = ["type": "text", "text": message.texts.joined(separator: "\n\n")]
                // The cache marker sits on the system block and on the last user block only.
                let lastUser = message.role == .user && !joined[(index + 1)...].contains { $0.role == .user }
                if lastUser, !state.dropCacheControl { block["cache_control"] = ["type": "ephemeral"] }
                content.append(block)
                messages.append(["role": message.role.rawValue, "content": content])
            }
            var systemBlock: [String: Any] = ["type": "text", "text": system]
            if !state.dropCacheControl { systemBlock["cache_control"] = ["type": "ephemeral"] }
            var body: [String: Any] = ["model": model, "max_tokens": maxTokens, "system": [systemBlock], "messages": messages]
            if !state.dropTemperature { body["temperature"] = 0 }
            return body
        }
    }

    private struct Parsed {
        let text: String
        let tokens: Int
        let prompt: Int
        /// The answer was empty only because the model ran out of room mid-thought.
        let truncatedEmpty: Bool
    }

    private static func parse(_ data: Data, format: ServiceFormat, name: String) throws -> Parsed {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PilotError.brain(ServiceText.unreadable(name))
        }
        switch format {
        case .openai:
            guard let choices = raw["choices"] as? [[String: Any]], let first = choices.first,
                  let message = first["message"] as? [String: Any] else {
                throw PilotError.brain(ServiceText.unreadable(name))
            }
            let text = message["content"] as? String ?? ""
            let usage = raw["usage"] as? [String: Any] ?? [:]
            let reason = first["finish_reason"] as? String
            let prompt = integer(usage["prompt_tokens"]) > 0 ? integer(usage["prompt_tokens"]) : integer(usage["input_tokens"])
            return Parsed(
                text: text,
                tokens: integer(usage["total_tokens"]),
                prompt: prompt,
                truncatedEmpty: text.isEmpty && ["length", "max_tokens"].contains(reason ?? "")
            )
        case .anthropic:
            guard let blocks = raw["content"] as? [[String: Any]] else {
                throw PilotError.brain(ServiceText.unreadable(name))
            }
            let text = blocks
                .filter { ($0["type"] as? String) == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
            let usage = raw["usage"] as? [String: Any] ?? [:]
            let prompt = integer(usage["input_tokens"])
                + integer(usage["cache_creation_input_tokens"]) + integer(usage["cache_read_input_tokens"])
            let tokens = prompt + integer(usage["output_tokens"])
            let reason = raw["stop_reason"] as? String
            return Parsed(text: text, tokens: tokens, prompt: prompt, truncatedEmpty: text.isEmpty && reason == "max_tokens")
        }
    }

    private static func integer(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) ?? 0 }
        return 0
    }
}

/// Lists a service's models and tries it with a picture to be sure it can see.
public enum ServiceCheck {
    /// The models the service offers, with what each can do, sorted and without repeats.
    public static func models(service: VegaService, key: String) async throws -> [ModelInfo] {
        try await models(service: service, key: key, pause: ServiceRetry.pause, protocols: [])
    }

    static func models(service: VegaService, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) async throws -> [ModelInfo] {
        guard let base = ServiceAddress(service.address) else {
            throw PilotError.brain("The service address isn't right.")
        }
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServiceClient.emptyKeyAllowed(cleanKey, base: base) else {
            throw PilotError.brain("The key is missing.")
        }
        let client = ServiceClient(base: base, format: service.format, key: cleanKey, pause: pause, protocols: protocols)
        let host = (base.base.host() ?? "").lowercased()
        let raw: [ModelInfo]
        if service.format == .anthropic {
            raw = try await anthropicModels(client: client, service: service)
        } else if isGoogleNative(base: base) {
            if let google = try await googleModels(client: client, key: cleanKey, service: service) {
                raw = google
            } else {
                raw = try await openAIModels(client: client, base: base, host: host, service: service)
            }
        } else if base.isLocal {
            if let ollama = try await ollamaModels(client: client, base: base, service: service) {
                raw = ollama
            } else {
                raw = try await openAIModels(client: client, base: base, host: host, service: service)
            }
        } else {
            raw = try await openAIModels(client: client, base: base, host: host, service: service)
        }
        return sorted(raw)
    }

    // MARK: The shapes services use

    /// Anthropic lists models with names, context and capabilities, and pages with has_more/last_id.
    private static func anthropicModels(client: ServiceClient, service: VegaService) async throws -> [ModelInfo] {
        var list: [ModelInfo] = []
        var after: String?
        for _ in 0..<5 {
            var request = URLRequest(url: anthropicURL(base: client.base, after: after))
            request.httpMethod = "GET"
            request.timeoutInterval = 60
            client.authorize(&request)
            let answer = try await client.send(request, subject: "request")
            guard let root = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
                  let items = root["data"] as? [[String: Any]] else {
                throw PilotError.brain(ServiceText.unreadable(client.name))
            }
            for item in items {
                guard let id = item["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                var takes: [ModelSense] = [.text]
                if let capabilities = item["capabilities"] as? [String: Any] {
                    if supported(capabilities["image_input"]) { add(.image, to: &takes) }
                    if supported(capabilities["pdf_input"]) { add(.file, to: &takes) }
                }
                let told = ModelCatalogue.Told(takes: takes, gives: [.text], live: nil)
                let itemName = item["display_name"] as? String
                let context = number(item["max_input_tokens"])
                list.append(ModelCatalogue.info(id: id, name: itemName, context: context, told: told, service: service))
            }
            guard (root["has_more"] as? Bool) == true, let last = root["last_id"] as? String, !last.isEmpty else { break }
            after = last
        }
        return list
    }

    /// OpenAI-style lists. OpenRouter adds "architecture" with what a model takes and gives.
    private static func openAIModels(client: ServiceClient, base: ServiceAddress, host: String, service: VegaService) async throws -> [ModelInfo] {
        var request = URLRequest(url: modelsURL(base: base, host: host))
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        client.authorize(&request)
        let answer = try await client.send(request, subject: "request")
        guard let root = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else {
            throw PilotError.brain(ServiceText.unreadable(client.name))
        }
        return items.compactMap { item in
            guard let id = item["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let context = number(item["context_length"])
            let told = architectureTold(item)
            return ModelCatalogue.info(id: id, name: displayName(item), context: context, told: told, service: service)
        }
    }

    /// OpenRouter says what a model takes and gives as modality names.
    private static func architectureTold(_ item: [String: Any]) -> ModelCatalogue.Told? {
        guard let architecture = item["architecture"] as? [String: Any] else { return nil }
        let inputs = (architecture["input_modalities"] as? [String] ?? []).map { $0.lowercased() }
        let outputs = (architecture["output_modalities"] as? [String] ?? []).map { $0.lowercased() }
        if inputs.isEmpty && outputs.isEmpty { return nil }
        var takes: [ModelSense] = []
        for value in inputs {
            switch value {
            case "text": add(.text, to: &takes)
            case "image": add(.image, to: &takes)
            case "file", "pdf": add(.file, to: &takes)
            case "audio": add(.audio, to: &takes)
            case "video": add(.video, to: &takes)
            default: break
            }
        }
        var gives: [ModelSense] = []
        for value in outputs {
            switch value {
            case "text": add(.text, to: &gives)
            case "image": add(.image, to: &gives)
            case "audio", "speech": add(.audio, to: &gives)
            case "transcription": add(.text, to: &gives)
            case "video": add(.video, to: &gives)
            default: break // embeddings, rerank and decisions are nothing Vega can use
            }
        }
        // A speech-only line speaks and a transcription-only line hears, whatever else was listed beside it.
        if outputs.contains("transcription") {
            takes = [.audio]
            gives = [.text]
        } else if outputs.contains("speech") {
            gives = [.audio]
            if takes.isEmpty { add(.text, to: &takes) }
        }
        return ModelCatalogue.Told(takes: takes, gives: gives, live: nil)
    }

    /// Google's own model list has the live line and which methods a model answers.
    private static func googleModels(client: ServiceClient, key: String, service: VegaService) async throws -> [ModelInfo]? {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        // The key goes in the header, never in the address, so it cannot leak into a URL.
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
        let answer = try await client.send(request, subject: "request", allowNotFound: true)
        if answer.status == 404 { return nil }
        guard let root = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
              let items = root["models"] as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            guard var id = item["name"] as? String else { return nil }
            if id.hasPrefix("models/") { id.removeFirst("models/".count) }
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let methods = Set((item["supportedGenerationMethods"] as? [String] ?? []).map { $0.lowercased() })
            let told: ModelCatalogue.Told
            if methods.contains("bidigeneratecontent") {
                told = ModelCatalogue.Told(live: true)
            } else if methods.contains("generatecontent") {
                told = ModelCatalogue.Told()
            } else {
                told = ModelCatalogue.Told(takes: [.text], gives: [])
            }
            return ModelCatalogue.info(id: id, name: item["displayName"] as? String, context: number(item["inputTokenLimit"]),
                                       told: told, service: service)
        }
    }

    /// Ollama on this Mac lists its own tags with capabilities; anything else returns nil and uses the OpenAI-style list.
    private static func ollamaModels(client: ServiceClient, base: ServiceAddress, service: VegaService) async throws -> [ModelInfo]? {
        guard let url = ollamaTagsURL(base: base) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        client.authorize(&request)
        let answer = try await client.send(request, subject: "request", allowNotFound: true)
        if answer.status == 404 { return nil }
        guard let root = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
              let items = root["models"] as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            guard let id = (item["name"] as? String) ?? (item["model"] as? String),
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var context = number(item["context_length"])
            if let details = item["details"] as? [String: Any], let inDetails = number(details["context_length"]) {
                context = inDetails
            }
            var told: ModelCatalogue.Told?
            if let capabilities = item["capabilities"] as? [String] {
                let caps = Set(capabilities.map { $0.lowercased() })
                var takes: [ModelSense] = [], gives: [ModelSense] = []
                if caps.contains("completion") {
                    add(.text, to: &takes)
                    add(.text, to: &gives)
                }
                if caps.contains("vision") {
                    add(.image, to: &takes)
                    if takes.isEmpty { add(.text, to: &takes) }
                }
                if caps.contains("audio") { add(.audio, to: &takes) }
                if caps.contains("speech") { add(.audio, to: &gives) }
                let embeds = caps.contains("embedding") || caps.contains("embed")
                if embeds {
                    if takes.isEmpty { add(.text, to: &takes) }
                    gives = []
                }
                if !takes.isEmpty || !gives.isEmpty || embeds {
                    told = ModelCatalogue.Told(takes: takes, gives: gives, live: nil)
                }
            }
            return ModelCatalogue.info(id: id, name: nil, context: context, told: told, service: service)
        }
    }

    // MARK: Small helpers

    private static func isGoogleNative(base: ServiceAddress) -> Bool {
        let path = base.base.path().lowercased()
        return ServiceHost.isGoogle(base) && (path == "/v1beta/openai" || path.hasSuffix("/v1beta/openai"))
    }

    private static func modelsURL(base: ServiceAddress, host: String) -> URL {
        var url = base.endpoint("models")
        guard host == "openrouter.ai", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        // Without this OpenRouter leaves speech models out.
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "output_modalities", value: "all")]
        if let built = parts.url { url = built }
        return url
    }

    private static func anthropicURL(base: ServiceAddress, after: String?) -> URL {
        var url = base.endpoint("models")
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = [URLQueryItem(name: "limit", value: "1000")]
        if let after, !after.isEmpty { items.append(URLQueryItem(name: "after_id", value: after)) }
        parts.queryItems = items
        if let built = parts.url { url = built }
        return url
    }

    private static func ollamaTagsURL(base: ServiceAddress) -> URL? {
        guard var parts = URLComponents(url: base.base, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = "/api/tags"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    private static func supported(_ value: Any?) -> Bool {
        if let map = value as? [String: Any] { return (map["supported"] as? Bool) == true }
        return (value as? Bool) == true
    }

    private static func displayName(_ item: [String: Any]) -> String? {
        for field in ["name", "display_name"] {
            if let text = item[field] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    private static func number(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private static func add(_ sense: ModelSense, to list: inout [ModelSense]) {
        if !list.contains(sense) { list.append(sense) }
    }

    /// Suggested first, then those that fit a job, then known others, then the rest; by name inside each.
    private static func sorted(_ models: [ModelInfo]) -> [ModelInfo] {
        var seen = Set<String>()
        var unique: [ModelInfo] = []
        for model in models where seen.insert(model.id).inserted {
            unique.append(model)
        }
        return unique.sorted { lhs, rhs in
            let one = rank(lhs), two = rank(rhs)
            if one != two { return one < two }
            let byName = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric])
            if byName != .orderedSame { return byName == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private static func rank(_ model: ModelInfo) -> Int {
        if !model.suggested.isEmpty { return 0 }
        if !model.fits.isEmpty { return 1 }
        if model.known { return 2 }
        return 3
    }

    /// Asks the model about a red shape on a white card. If it cannot say red, it cannot see.
    public static func test(choice: BrainChoice, key: String) async throws -> String {
        try await test(choice: choice, key: key, pause: ServiceRetry.pause, protocols: [])
    }

    static func test(choice: BrainChoice, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) async throws -> String {
        guard let brain = ServiceBrain(choice: choice, key: key, pause: pause, protocols: protocols) else {
            throw PilotError.brain("The service address or model name is missing.")
        }
        let jpeg = try picture()
        let start = Date()
        let answer = try await brain.think(
            system: "You look at pictures and answer with one word.",
            text: "Which colour is the shape? Answer with one word.",
            jpeg: jpeg,
            careful: false
        )
        let seconds = Date().timeIntervalSince(start)
        let saysRed = answer.text.range(of: #"(?i)\bred\b"#, options: .regularExpression) != nil
        guard saysRed else { throw PilotError.brain(ServiceText.vision) }
        let when = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), seconds)
        return "Works. Answered in \(when) s."
    }

    /// A 320 by 200 white card with a big red circle, drawn without AppKit.
    static func picture() throws -> Data {
        let width = 320, height = 200
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PilotError.brain("I couldn't make the test picture.")
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fillEllipse(in: CGRect(x: 90, y: 30, width: 140, height: 140))
        guard let image = context.makeImage() else {
            throw PilotError.brain("I couldn't make the test picture.")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            throw PilotError.brain("I couldn't make the test picture.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw PilotError.brain("I couldn't make the test picture.")
        }
        return data as Data
    }
}
