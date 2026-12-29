import Foundation

/// Waiting between tries, passed in so tests do not wait for real seconds.
typealias ServicePause = @Sendable (TimeInterval) async throws -> Void

enum ServiceRetry {
    static let pause: ServicePause = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }
}

/// The words a person reads when a service says no. Every sentence names the service, and none ever holds the key.
enum ServiceText {
    static let vision = "This model can't see pictures. Choose one that can."

    static func key(_ name: String) -> String { "\(name) doesn't accept the saved key." }
    static func credit(_ name: String) -> String { "Your \(name) plan has no credit left." }
    static func noModel(_ name: String) -> String { "\(name) has no model with that name." }
    static func busy(_ name: String) -> String { "\(name) is too busy right now. Try again in a minute." }
    static func offline(_ name: String) -> String { "\(name) can't be reached. Check the internet and try again." }
    static func unreadable(_ name: String) -> String { "\(name) sent an answer I can't read." }
    static func slow(_ name: String) -> String { "\(name) took too long to answer. Try again." }
    static let localDown = "The program on this Mac doesn't answer. Check that it is running."

    static func refused(_ name: String, _ status: Int, detail: String = "", key: String = "", subject: String = "question") -> String {
        let clean = clipped(detail, key: key)
        guard !clean.isEmpty else { return "\(name) refused the \(subject) (\(status))." }
        // A full stop already in the service's words should not be doubled.
        return "\(name) refused the \(subject) (\(status)): \(clean)" + (clean.hasSuffix(".") ? "" : ".")
    }

    /// At most 160 characters of the service's own error message, with the key scrubbed out.
    static func clipped(_ message: String, key: String) -> String {
        var text = message
        if !key.isEmpty { text = text.replacingOccurrences(of: key, with: "***") }
        // Keys often start with "sk-"; scrub any that look like one even if the service echoed another.
        text = text.replacingOccurrences(of: #"(?i)\bsk-[a-z0-9_\-]{8,}"#, with: "***", options: .regularExpression)
        let flat = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(flat.prefix(160))
    }

    /// The service's own error message, from the shapes services use, or plain text if the body is not JSON.
    static func errorMessage(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if let root = try? JSONSerialization.jsonObject(with: data) {
            return findMessage(root) ?? ""
        }
        return String(decoding: data.prefix(2000), as: UTF8.self)
    }

    private static func findMessage(_ value: Any) -> String? {
        if let text = value as? String {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }
        if let list = value as? [Any] {
            for item in list { if let found = findMessage(item) { return found } }
            return nil
        }
        if let map = value as? [String: Any] {
            // OpenRouter hides the real reason in error.metadata.raw, as JSON text or plain words.
            if let metadata = map["metadata"] as? [String: Any], let raw = metadata["raw"] as? String {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    if let data = clean.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data) {
                        if let found = findMessage(parsed) { return found }
                    } else {
                        return clean
                    }
                }
            }
            if let error = map["error"], let found = findMessage(error) { return found }
            for key in ["message", "detail", "reason", "description"] {
                if let text = map[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
            }
            if let errors = map["errors"], let found = findMessage(errors) { return found }
        }
        return nil
    }

    /// A 400 that says the key itself is not valid, as Google says it.
    static func saysBadKey(_ data: Data) -> Bool {
        let lower = String(decoding: data.prefix(8000), as: UTF8.self).lowercased()
        if lower.contains("api_key_invalid") || lower.contains("api key not valid") || lower.contains("api key is not valid") || lower.contains("pass a valid api key") {
            return true
        }
        return lower.contains("invalid_api_key") || lower.contains("invalid api key")
    }

    /// A 429 whose words say the account has no credit or quota left, not a passing rate limit.
    static func saysNoCredit(_ data: Data) -> Bool {
        let lower = String(decoding: data.prefix(8000), as: UTF8.self).lowercased()
        if lower.contains("insufficient_quota") || lower.contains("insufficient quota")
            || lower.contains("insufficient_credit") || lower.contains("insufficient credit") {
            return true
        }
        // Google's per-minute limit says "quota" too; RESOURCE_EXHAUSTED and RetryInfo are a passing limit.
        if lower.contains("resource_exhausted") || lower.contains("retryinfo") || lower.contains("retrydelay")
            || lower.contains("retry delay") || lower.contains("retry in") {
            return false
        }
        let phrases = [
            "exceeded your current quota", "exceeded your quota", "quota exceeded",
            "credit balance is too low", "out of credits", "no credit left", "billing hard limit",
        ]
        return phrases.contains { lower.contains($0) }
    }

    /// A 400/422 that says the model cannot take pictures, in the many ways services say it.
    static func saysCantSeeInError(_ message: String) -> Bool {
        let lower = message.lowercased()
        let aboutImage = ["image", "vision", "multimodal", "picture", "photo"].contains { lower.contains($0) }
        guard aboutImage else { return false }
        let refuses = [
            "not support", "unsupported", "does not support", "doesn't support", "can't", "cannot", "can not", "unable",
            "not allowed", "not permitted", "only support text", "only supports text", "only accept text", "only accepts text",
            "text-only", "text only", "invalid", "not valid", "unknown variant", "expected `text`", "no image",
            "not a vision", "not capable", "not accept", "doesn't accept", "does not accept", "unrecognized", "not available",
        ]
        return refuses.contains { lower.contains($0) }
    }

    /// Whether a service's words say that the conversation is longer than the model's context window.
    static func saysContextTooLong(_ message: String) -> Bool {
        let lower = message.lowercased()
        let phrases = [
            "context length", "context_length", "context window", "maximum context", "max context",
            "prompt is too long", "input is too long", "message is too long", "messages is too long",
            "too many tokens", "exceeds the maximum", "exceeded the maximum", "exceeds the context",
            "request too large", "request is too large", "reduce the length", "too long for this model",
            "input length and `max_tokens`", "tokens in the request",
        ]
        return phrases.contains { lower.contains($0) }
    }

    /// Whether a brain error is the service saying the conversation is too long. A timeout is not one.
    static func saysContextTooLong(_ error: any Error) -> Bool {
        guard case PilotError.brain(let why) = error else { return false }
        return saysContextTooLong(why)
    }

    /// A short answer that says the model cannot see the picture it was sent.
    static func saysCantSeeInAnswer(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 500 else { return false }
        let lower = clean.lowercased()
        let phrases = [
            "i'm a text-only", "i am a text-only", "i'm text-only", "i am text-only", "as a text-only",
            "i don't have vision", "i do not have vision", "i have no vision", "no vision capability",
        ]
        if phrases.contains(where: { lower.contains($0) }) { return true }
        let pattern = #"(?i)(can'?t|cannot|can not|unable to|not able to|don'?t|do not|doesn'?t|no ability to|not capable of)\s+(\w+\s+){0,5}(see|view|read|process|interpret|look at)\s+(\w+\s+){0,3}(image|images|picture|pictures|photo|photos)"#
        return clean.range(of: pattern, options: .regularExpression) != nil
    }
}

/// What a model learned to dislike about our request body. One lock, shared by a brain and every task's copy.
final class ServiceTuning: @unchecked Sendable {
    struct State: Sendable {
        var dropTemperature = false
        var dropReasoning = false
        var swapMaxTokens = false
        var dropCacheControl = false
        var dropJSON = false
    }

    private let lock = NSLock()
    private var state = State()

    var current: State { lock.withLock { state } }

    /// Reads a 400/422 message. When it names an option we sent, forget only that option and say so.
    func learn(from message: String, format: ServiceFormat) -> Bool {
        let lower = message.lowercased()
        return lock.withLock {
            if format == .openai && !state.dropJSON
                && ["response_format", "response format", "json_object", "json mode"].contains(where: { lower.contains($0) }) {
                state.dropJSON = true
                return true
            }
            if !state.dropTemperature && lower.contains("temperature") {
                state.dropTemperature = true
                return true
            }
            if format == .openai && !state.dropReasoning
                && (lower.contains("reasoning_effort") || lower.contains("reasoning effort")) {
                state.dropReasoning = true
                return true
            }
            if format == .openai && !state.swapMaxTokens
                && (lower.contains("max_tokens") || lower.contains("max_completion_tokens")) {
                state.swapMaxTokens = true
                return true
            }
            if format == .anthropic && !state.dropCacheControl && lower.contains("cache_control") {
                state.dropCacheControl = true
                return true
            }
            return false
        }
    }
}

/// How long one call to a service may take. A model on this Mac may first have to load.
enum ServiceTimes {
    static let localCall: TimeInterval = 240
    static let otherCall: TimeInterval = 60
    /// A little longer than a call, so the settings wait for the service's own answer.
    static let settingsMargin: TimeInterval = 15
    static func call(isLocal: Bool) -> TimeInterval { isLocal ? localCall : otherCall }
}

/// Recognising a known host, with the port taken into account.
enum ServiceHost {
    /// Google's host only at its usual port; another port may be another service on the same machine.
    static func isGoogle(_ base: ServiceAddress) -> Bool {
        let host = (base.base.host() ?? "").lowercased()
        let port = base.base.port
        return host == "generativelanguage.googleapis.com" && (port == nil || port == 443)
    }

    /// Whether a host written as "name:port" has no port, or port 443.
    static func isUsualPort(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return true }
            let rest = trimmed[trimmed.index(after: close)...]
            guard rest.hasPrefix(":") else { return true }
            return rest.dropFirst() == "443"
        }
        let colons = trimmed.filter { $0 == ":" }.count
        if colons == 0 || colons > 1 { return true }
        return trimmed.split(separator: ":", maxSplits: 1).last == "443"
    }
}

/// The headers a key rides in. The key only ever goes to the base address the person chose.
enum ServiceHeaders {
    static func apply(to request: inout URLRequest, format: ServiceFormat, host: String, key: String) {
        switch format {
        case .openai:
            if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        case .anthropic:
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if !key.isEmpty {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                // Only Anthropic's own host knows x-api-key; every other Anthropic-shaped service also wants Bearer.
                if host != "api.anthropic.com" {
                    request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
                }
            }
        }
    }
}

struct ServiceResponse: Sendable {
    let data: Data
    let status: Int
    /// The service's own error message, only kept for 400/422 so the brain can learn which option it dislikes.
    let message: String
}

/// One place for the session, the key, the retries and the sentences, shared by the brain and the voice.
struct ServiceClient: Sendable {
    let base: ServiceAddress
    let format: ServiceFormat
    let key: String
    let name: String
    let bareHost: String
    let session: URLSession
    let pause: ServicePause

    init(base: ServiceAddress, format: ServiceFormat, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) {
        self.base = base
        self.format = format
        self.key = key
        self.bareHost = (base.base.host() ?? "").lowercased()
        self.name = ServiceBrain.name(for: base.host)
        self.pause = pause
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 60
        if !protocols.isEmpty { setup.protocolClasses = protocols }
        // NoRedirects keeps the key on the host the person chose.
        session = URLSession(configuration: setup, delegate: NoRedirects(), delegateQueue: nil)
    }

    func authorize(_ request: inout URLRequest) {
        ServiceHeaders.apply(to: &request, format: format, host: bareHost, key: key)
    }

    static func emptyKeyAllowed(_ key: String, base: ServiceAddress) -> Bool {
        !key.isEmpty || base.isLocal
    }

    /// Sends, retrying network trouble twice and a busy service three times. 400/422 comes back for the brain;
    /// every other failure becomes a sentence for the person. A timed out POST is never sent again.
    func send(_ request: URLRequest, subject: String = "question", allowOptions: Bool = false, allowNotFound: Bool = false) async throws -> ServiceResponse {
        var retries = 0
        let post = request.httpMethod?.uppercased() == "POST"
        let local = base.isLocal
        while true {
            try Task.checkCancellation()
            let data: Data, status: Int
            do {
                let (got, response) = try await session.data(for: request)
                data = got
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError where error.code == .timedOut && post {
                throw PilotError.brain(ServiceText.slow(name))
            } catch {
                if retries < (local ? 1 : 2) {
                    try await pause(local ? 0.5 : TimeInterval(2 << retries))
                    retries += 1
                    continue
                }
                throw PilotError.brain(local ? ServiceText.localDown : ServiceText.offline(name))
            }
            switch status {
            case 200:
                return ServiceResponse(data: data, status: status, message: "")
            case 400, 422:
                let message = ServiceText.errorMessage(data)
                if status == 400, ServiceText.saysBadKey(data) {
                    throw PilotError.brain(ServiceText.key(name))
                }
                if allowOptions { return ServiceResponse(data: data, status: status, message: message) }
                throw PilotError.brain(ServiceText.refused(name, status, detail: message, key: key, subject: subject))
            case 401, 403:
                throw PilotError.brain(ServiceText.key(name))
            case 402:
                throw PilotError.brain(ServiceText.credit(name))
            case 404:
                if allowNotFound { return ServiceResponse(data: data, status: status, message: ServiceText.errorMessage(data)) }
                throw PilotError.brain(ServiceText.noModel(name))
            case 429, 500...599:
                if status == 429, ServiceText.saysNoCredit(data) {
                    throw PilotError.brain(ServiceText.credit(name))
                }
                if retries < 3 {
                    try await pause(TimeInterval(2 << retries))
                    retries += 1
                    continue
                }
                throw PilotError.brain(ServiceText.busy(name))
            default:
                let message = ServiceText.errorMessage(data)
                throw PilotError.brain(ServiceText.refused(name, status, detail: message, key: key, subject: subject))
            }
        }
    }
}
