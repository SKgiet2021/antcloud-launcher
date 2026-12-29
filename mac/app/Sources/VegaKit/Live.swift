import CoreFoundation
import Foundation
import os

/// One thing the voice can ask the Mac to do. Every parameter is a string; those named in `optional` may be left out.
public struct LiveTool: Sendable {
    public let name: String
    public let description: String
    public let parameters: [(name: String, description: String)]
    public let optional: Set<String>
    /// The JSON schema of a parameter that is not a plain text, by its name. Its value then arrives as JSON text.
    public let shapes: [String: String]
    /// The voice waits for the answer before it goes on (Google only). Without it, it rushes ahead of its own steps.
    public let waits: Bool

    public init(name: String, description: String, parameters: [(name: String, description: String)] = [], optional: Set<String> = [], shapes: [String: String] = [:], waits: Bool = false) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.optional = optional
        self.shapes = shapes
        self.waits = waits
    }
}

/// What comes out of a voice connection, already read and ordered.
public enum LiveEvent: Sendable, Equatable {
    case ready
    case heard(String)
    case said(String)
    case sound(Data)
    case interrupted
    case turnDone
    case call(id: String, name: String, arguments: [String: String])
    case cancelled([String])
    case reconnecting
}

/// The JSON on the wire, as pure functions so the shape can be tested without a socket.
enum LiveWire {
    static let model = "models/gemini-4-live"

    private static func encode(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// JSON Schema kinds, as Google spells them.
    private static let types: [String: String] = [
        "string": "STRING", "number": "NUMBER", "integer": "INTEGER", "boolean": "BOOLEAN",
        "array": "ARRAY", "object": "OBJECT", "null": "NULL",
    ]
    /// What Google's Schema knows; it has no "default" here and knows none of the other JSON Schema keys.
    private static let googleFields: Set<String> = [
        "type", "format", "title", "description", "nullable", "enum", "items", "maxItems", "minItems",
        "properties", "required", "minProperties", "maxProperties", "minimum", "maximum", "minLength", "maxLength",
        "pattern", "example", "anyOf", "propertyOrdering",
    ]
    /// Google writes these counts as 64-bit integers given as text.
    private static let googleCounts: Set<String> = [
        "minItems", "maxItems", "minProperties", "maxProperties", "minLength", "maxLength",
    ]

    /// The JSON schema text of a shaped parameter, or nil when the text cannot be sent as a schema.
    /// Google takes upper-case types and only its own fields; OpenAI takes the rest as written with lower-case types.
    static func shape(_ text: String, description: String, google: Bool) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        let converted = google ? googleSchema(parsed) : openAISchema(parsed)
        guard var schema = converted, schema["type"] is String else { return nil }
        if let own = schema["description"] as? String, !own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return schema
        }
        schema["description"] = description
        return schema
    }

    private static func typeName(_ value: Any, upper: Bool) -> String? {
        guard let raw = value as? String, let name = types[raw.lowercased()] else { return nil }
        return upper ? name : name.lowercased()
    }

    private static func googleSchema(_ schema: [String: Any]) -> [String: Any]? {
        var out: [String: Any] = [:]
        for (key, value) in schema where googleFields.contains(key) {
            if key == "type" {
                guard let name = typeName(value, upper: true) else { return nil }
                out[key] = name
            } else if key == "properties" {
                // Names are the user's; only each value is a schema.
                guard let map = value as? [String: Any] else { return nil }
                var next: [String: Any] = [:]
                for (name, one) in map {
                    guard let sub = one as? [String: Any], let converted = googleSchema(sub) else { return nil }
                    next[name] = converted
                }
                out[key] = next
            } else if key == "items" {
                if let one = value as? [String: Any] {
                    guard let converted = googleSchema(one) else { return nil }
                    out[key] = converted
                } else if let many = value as? [[String: Any]] {
                    guard let converted = googleSchemas(many) else { return nil }
                    out[key] = converted
                } else {
                    return nil
                }
            } else if key == "anyOf" {
                guard let list = value as? [[String: Any]], let converted = googleSchemas(list) else { return nil }
                out[key] = converted
            } else if googleCounts.contains(key) {
                if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                    out[key] = number.stringValue
                } else if let text = value as? String {
                    out[key] = text
                } else {
                    return nil
                }
            } else {
                out[key] = value
            }
        }
        return out
    }

    private static func googleSchemas(_ list: [[String: Any]]) -> [[String: Any]]? {
        var out: [[String: Any]] = []
        for one in list {
            guard let converted = googleSchema(one) else { return nil }
            out.append(converted)
        }
        return out
    }

    private static func openAISchema(_ schema: [String: Any]) -> [String: Any]? {
        var out: [String: Any] = [:]
        for (key, value) in schema {
            switch key {
            case "type":
                guard let name = typeName(value, upper: false) else { return nil }
                out[key] = name
            case "properties", "$defs", "definitions":
                // Names are the user's; only each value is a schema.
                guard let map = value as? [String: Any] else { return nil }
                var next: [String: Any] = [:]
                for (name, one) in map {
                    guard let sub = one as? [String: Any], let converted = openAISchema(sub) else { return nil }
                    next[name] = converted
                }
                out[key] = next
            case "items":
                if let one = value as? [String: Any] {
                    guard let converted = openAISchema(one) else { return nil }
                    out[key] = converted
                } else if let many = value as? [[String: Any]] {
                    var next: [[String: Any]] = []
                    for one in many {
                        guard let converted = openAISchema(one) else { return nil }
                        next.append(converted)
                    }
                    out[key] = next
                } else {
                    return nil
                }
            case "not":
                guard let one = value as? [String: Any], let converted = openAISchema(one) else { return nil }
                out[key] = converted
            case "additionalProperties":
                if let one = value as? [String: Any] {
                    guard let converted = openAISchema(one) else { return nil }
                    out[key] = converted
                } else {
                    out[key] = value
                }
            case "anyOf", "oneOf", "allOf", "prefixItems":
                guard let list = value as? [[String: Any]] else { return nil }
                var next: [[String: Any]] = []
                for one in list {
                    guard let converted = openAISchema(one) else { return nil }
                    next.append(converted)
                }
                out[key] = next
            default:
                out[key] = value
            }
        }
        return out
    }

    /// The first message. A nil handle starts fresh; a string resumes the old session.
    static func setup(instructions: String, tools: [LiveTool], handle: String? = nil, model: String = LiveWire.model, voice: String = "", compress: Bool = false) -> Data {
        let declarations: [[String: Any]] = tools.map { tool in
            var properties: [String: Any] = [:]
            var required: [String] = []
            for parameter in tool.parameters {
                let plain: [String: Any] = ["type": "STRING", "description": parameter.description]
                if let text = tool.shapes[parameter.name] {
                    properties[parameter.name] = shape(text, description: parameter.description, google: true) ?? plain
                } else {
                    properties[parameter.name] = plain
                }
                if !tool.optional.contains(parameter.name) { required.append(parameter.name) }
            }
            return [
                "name": tool.name,
                "description": tool.description,
                "behavior": tool.waits ? "BLOCKING" : "NON_BLOCKING",
                "parameters": ["type": "OBJECT", "properties": properties, "required": required],
            ]
        }
        let resumption: [String: Any] = handle.flatMap { $0.isEmpty ? nil : $0 }.map { ["handle": $0] } ?? [:]
        var generation: [String: Any] = ["responseModalities": ["AUDIO"]]
        if !voice.isEmpty {
            generation["speechConfig"] = ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]
        }
        let setup: [String: Any] = [
            "model": model,
            "generationConfig": generation,
            "systemInstruction": ["parts": [["text": instructions]]],
            "tools": [["functionDeclarations": declarations]],
            "inputAudioTranscription": [:],
            "outputAudioTranscription": [:],
            "sessionResumption": resumption,
        ]
        var message = setup
        if compress {
            message["contextWindowCompression"] = [
                "triggerTokens": "24000",
                "slidingWindow": ["targetTokens": "12000"],
            ]
        }
        return encode(["setup": message])
    }

    /// Sixteen kilohertz mono PCM, as base64.
    static func sound(_ pcm: Data) -> Data {
        encode(["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }

    static func text(_ text: String) -> Data {
        encode(["realtimeInput": ["text": text]])
    }

    static func answer(id: String, name: String, result: String, when: String = "WHEN_IDLE", picture: Data? = nil, closeUp: Data? = nil) -> Data {
        let asked = when.uppercased()
        let scheduling = ["WHEN_IDLE", "SILENT", "INTERRUPT"].contains(asked) ? asked : "WHEN_IDLE"
        var response: [String: Any] = [
            "id": id, "name": name, "response": ["result": result], "scheduling": scheduling,
        ]
        var parts: [[String: Any]] = []
        if let picture {
            parts.append(["inlineData": ["mimeType": "image/jpeg", "data": picture.base64EncodedString()]])
        }
        if let closeUp {
            parts.append(["inlineData": ["mimeType": "image/jpeg", "data": closeUp.base64EncodedString()]])
        }
        if !parts.isEmpty { response["parts"] = parts }
        return encode(["toolResponse": ["functionResponses": [response]]])
    }

    /// Read one server frame. Events come in a fixed order: words and sound before interrupted,
    /// then turnDone. Interrupted drops the sound of its own message. Handle is the newest one.
    static func read(_ data: Data) throws -> (events: [LiveEvent], handle: String?, leaving: Bool) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw PilotError.brain("Google's voice sent a message I can't read.")
        }
        var events: [LiveEvent] = []
        var handle: String?
        var leaving = false

        if root["setupComplete"] != nil { events.append(.ready) }

        if let content = root["serverContent"] as? [String: Any] {
            if let heard = (content["inputTranscription"] as? [String: Any])?["text"] as? String {
                events.append(.heard(heard))
            }
            if let said = (content["outputTranscription"] as? [String: Any])?["text"] as? String {
                events.append(.said(said))
            }
            let interrupted = content["interrupted"] as? Bool ?? false
            if !interrupted, let turn = content["modelTurn"] as? [String: Any], let parts = turn["parts"] as? [[String: Any]] {
                for part in parts {
                    guard let inline = part["inlineData"] as? [String: Any],
                          let mime = inline["mimeType"] as? String, mime.hasPrefix("audio/pcm"),
                          let encoded = inline["data"] as? String,
                          let pcm = Data(base64Encoded: encoded), !pcm.isEmpty
                    else { continue }
                    events.append(.sound(pcm))
                }
            }
            if interrupted { events.append(.interrupted) }
            if content["turnComplete"] as? Bool == true { events.append(.turnDone) }
        }

        if let toolCall = root["toolCall"] as? [String: Any], let calls = toolCall["functionCalls"] as? [[String: Any]] {
            for item in calls {
                var arguments: [String: String] = [:]
                if let raw = item["args"] as? [String: Any] {
                    for (name, value) in raw { arguments[name] = words(value) }
                }
                events.append(.call(id: item["id"] as? String ?? "", name: item["name"] as? String ?? "", arguments: arguments))
            }
        }

        if let cancel = root["toolCallCancellation"] as? [String: Any], let ids = cancel["ids"] as? [String] {
            events.append(.cancelled(ids))
        }

        if let update = root["sessionResumptionUpdate"] as? [String: Any],
           update["resumable"] as? Bool == true,
           let newHandle = update["newHandle"] as? String, !newHandle.isEmpty {
            handle = newHandle
        }
        if root["goAway"] != nil { leaving = true }
        return (events, handle, leaving)
    }

    /// Any argument that is not a string becomes text the model and the Mac can read.
    static func words(_ value: Any) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return number.stringValue
        }
        if value is NSNull { return "null" }
        if let raw = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
           let text = String(data: raw, encoding: .utf8) {
            return text
        }
        return String(describing: value)
    }
}

/// Keeps the HTTP handshake status and close reason URLSession hands to its delegate.
final class LiveSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [Int: Int] = [:]
    private var closes: [Int: (code: Int, reason: String)] = [:]

    func status(for task: URLSessionTask) -> Int? { lock.withLock { statuses[task.taskIdentifier] } }
    func close(for task: URLSessionTask) -> (code: Int, reason: String)? { lock.withLock { closes[task.taskIdentifier] } }
    func forget(_ task: URLSessionTask) {
        lock.withLock {
            statuses[task.taskIdentifier] = nil
            closes[task.taskIdentifier] = nil
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let codes = metrics.transactionMetrics.compactMap { ($0.response as? HTTPURLResponse)?.statusCode }
        guard let code = codes.last else { return }
        lock.withLock { statuses[task.taskIdentifier] = code }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError _: Error?) {
        if let code = (task.response as? HTTPURLResponse)?.statusCode {
            lock.withLock { statuses[task.taskIdentifier] = code }
        }
    }

    func urlSession(_: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol _: String?) {}

    func urlSession(_: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let text = reason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        lock.withLock { closes[webSocketTask.taskIdentifier] = (Int(closeCode.rawValue), text) }
    }

    /// Never follow a redirect: the key must not go to another host.
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
}

/// The ears and the voice. It owns a Gemini Live socket and never touches the PC itself.
public actor LiveTalk {
    public static let address = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
    public static let model = LiveWire.model
    /// Gemini's own default voice, so choosing none sounds the same as before.
    public static let voice = "Puck"
    private static let maxWaiting = 20
    private static let audioBacklog = 256
    private static let setupTimeout: Duration = .seconds(15)
    private static let pingEvery: Duration = .seconds(20)
    private static let pongWait: Duration = .seconds(10)
    private static let backoff: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]

    private struct Outbound: Sendable {
        let data: Data
        let reliable: Bool
    }

    private struct Failure: Sendable {
        let status: Int?
        let closeCode: Int?
        let reason: String
        let noConnection: Bool
    }

    private enum AttemptOutcome: Sendable {
        case closed
        case failed(Failure)
        case ended(Failure?)
    }

    private enum ReconnectResult: Sendable {
        case stopped
        case reached
        case gaveUp(Failure)
    }

    private let key: String
    private let instructions: String
    private let tools: [LiveTool]
    private let model: String
    private let voice: String
    private let url: URL
    private let compress: Bool
    private let delegate: LiveSocketDelegate
    private let session: URLSession

    private var continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation?
    private var lifecycle: Task<Void, Never>?
    private var closed = false
    private var ready = false
    private var socket: URLSessionWebSocketTask?
    private var handle: String?
    private var setupTimer: Task<Void, Never>?
    private var setupTimedOut = false
    /// Connections in a row that ended right after they began.
    private var brief = 0
    private var outbox: [Outbound] = []
    private var sending: Outbound?
    private var waiting: [Data] = []
    private var pump: Task<Void, Never>?
    private var wake: AsyncStream<Void>.Continuation?
    /// Calls Google withdrew; late answers to them must not go out.
    private var cancelled: Set<String> = []
    /// Calls Google made on a session and that were not withdrawn. A reconnect without a handle starts a new
    /// session that never made them, so their answers go as a report instead of a function response.
    private var deliveredCalls: Set<String> = []
    private var orphanedCalls: Set<String> = []
    /// The connection tries to resume the same session with a handle from Google.
    private var resumedSession = false

    /// Throws before the key can ever be sent anywhere but Google (or a local test server).
    public init(
        key: String,
        instructions: String,
        tools: [LiveTool],
        model: String = LiveTalk.model,
        voice: String = LiveTalk.voice,
        url: URL = LiveTalk.address,
        compress: Bool = false
    ) throws {
        let host = url.host()?.lowercased()
        let scheme = url.scheme?.lowercased()
        let google = host == "generativelanguage.googleapis.com" && scheme == "wss"
        let local = host == "127.0.0.1" && scheme == "ws"
        guard google || local else {
            throw PilotError.cant("The voice can only talk to Google, not to that address.")
        }
        self.key = key
        self.instructions = instructions
        self.tools = tools
        // Google wants the kind in front of the name; people write only the name.
        self.model = model.hasPrefix("models/") ? model : "models/" + model
        self.voice = voice
        self.url = url
        self.compress = compress
        let delegate = LiveSocketDelegate()
        self.delegate = delegate
        let setup = URLSessionConfiguration.ephemeral
        session = URLSession(configuration: setup, delegate: delegate, delegateQueue: nil)
    }

    /// Start talking. Dropping, finishing or cancelling the stream closes the socket.
    public func start() -> AsyncThrowingStream<LiveEvent, any Error> {
        let (newStream, continuation) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
        if closed || self.continuation != nil {
            continuation.finish()
            return newStream
        }
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.close() }
        }
        lifecycle = Task { await self.run() }
        return newStream
    }

    /// Audio is only useful live, so it is dropped until the session is ready.
    public func send(sound: Data) {
        guard !closed, ready, socket != nil else { return }
        append(Outbound(data: LiveWire.sound(sound), reliable: false))
    }

    /// Kept in order and sent once ready or after a reconnect.
    public func tell(_ text: String) {
        guard !closed else { return }
        reliable(LiveWire.text(text))
    }

    /// Kept in order and sent once ready or after a reconnect. An answer to a call that was cancelled is dropped.
    public func answer(id: String, name: String, result: String, when: String = "WHEN_IDLE") {
        respond(id: id, name: name, result: result, when: when, picture: nil, closeUp: nil)
    }

    /// The same as answer, with the newest picture of the screen in the function response.
    /// Async like the default of LiveLine, or Swift would pick that one, which drops the picture.
    public func answer(id: String, name: String, result: String, when: String, picture: Data?) async {
        respond(id: id, name: name, result: result, when: when, picture: picture, closeUp: nil)
    }

    /// The numbered whole picture first, the close-up of the place in use after it.
    public func answer(id: String, name: String, result: String, when: String, picture: Data?, closeUp: Data?) async {
        respond(id: id, name: name, result: result, when: when, picture: picture, closeUp: closeUp)
    }

    private func respond(id: String, name: String, result: String, when: String, picture: Data?, closeUp: Data?) {
        guard !closed, !cancelled.contains(id) else { return }
        // The call was made on a session that is gone: the new one has no call to answer, so the voice hears the result as a report.
        if orphanedCalls.remove(id) != nil {
            reliable(LiveWire.text(LiveTalk.reportText(name: name, result: result)))
            return
        }
        reliable(LiveWire.answer(id: id, name: name, result: result, when: when, picture: picture, closeUp: closeUp))
    }

    /// A report for the voice, like the ones Conversation sends.
    private static func reportText(name: String, result: String) -> String {
        let flat = result
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
        return "[From the app, not the owner] " + (name.isEmpty ? flat : "\(name): \(flat)")
    }

    /// Ends the stream and stops everything. Nothing reconnects afterwards.
    public func close() {
        finish(with: nil)
    }

    /// Connects with the given key and model, waits for the session to be ready, then closes.
    /// Throws a short sentence the person can act on if the key or the connection is not accepted.
    public static func test(key: String, model: String = LiveTalk.model, url: URL = LiveTalk.address) async throws -> String {
        let talk = try LiveTalk(key: key, instructions: "Connectivity check.", tools: [], model: model, url: url)
        let began = ContinuousClock.now
        let stream = await talk.start()
        do {
            for try await event in stream {
                if event == .ready {
                    let words = liveTestResult(since: began)
                    await talk.close()
                    return words
                }
            }
            await talk.close()
            throw PilotError.brain("Google closed the connection before it was ready.")
        } catch {
            await talk.close()
            throw error
        }
    }

    private func reliable(_ data: Data) {
        guard !closed else { return }
        if ready, socket != nil {
            append(Outbound(data: data, reliable: true))
        } else if waiting.count < Self.maxWaiting {
            waiting.append(data)
            keepNewestPicture()
        }
    }

    /// Answers waiting for a reconnect carry their picture only once: the newest one keeps it.
    private func keepNewestPicture() {
        var kept = false
        for index in waiting.indices.reversed() where LiveTalk.hasPicture(waiting[index]) {
            if kept {
                waiting[index] = LiveTalk.droppingPicture(waiting[index])
            } else {
                kept = true
            }
        }
    }

    private static func hasPicture(_ data: Data) -> Bool {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let responses = (root["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]]
        else { return false }
        return responses.contains { $0["parts"] != nil }
    }

    private static func droppingPicture(_ data: Data) -> Data {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var tool = root["toolResponse"] as? [String: Any],
              let responses = tool["functionResponses"] as? [[String: Any]],
              responses.contains(where: { $0["parts"] != nil })
        else { return data }
        tool["functionResponses"] = responses.map { response -> [String: Any] in
            guard response["parts"] != nil else { return response }
            var copy = response
            copy.removeValue(forKey: "parts")
            return copy
        }
        var out = root
        out["toolResponse"] = tool
        return (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes])) ?? data
    }

    private func append(_ item: Outbound) {
        if !item.reliable, outbox.count >= Self.audioBacklog { return }
        outbox.append(item)
        wake?.yield()
    }

    private func flushWaiting() {
        guard !waiting.isEmpty else { return }
        let queued = waiting
        waiting.removeAll()
        for data in queued { outbox.append(Outbound(data: data, reliable: true)) }
        wake?.yield()
    }

    /// Drops answers to withdrawn calls that were still waiting to go out.
    private func dropAnswers(_ ids: Set<String>) {
        func keep(_ data: Data) -> Bool {
            guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let responses = (root["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]]
            else { return true }
            return !responses.contains { ($0["id"] as? String).map(ids.contains) ?? false }
        }
        outbox.removeAll { !keep($0.data) }
        waiting.removeAll { !keep($0) }
    }

    /// Keep what was not sent yet for the next connection. Audio is dropped; answers and words wait.
    private func keepUnsent(including item: Outbound?) {
        var kept: [Data] = []
        if let item, item.reliable { kept.append(item.data) }
        kept.append(contentsOf: outbox.compactMap { $0.reliable ? $0.data : nil })
        outbox.removeAll()
        sending = nil
        guard !kept.isEmpty else { return }
        // What already waited is older than what the broken connection had in its outbox.
        waiting = Array((waiting + kept).prefix(Self.maxWaiting))
        keepNewestPicture()
    }

    /// A fresh session knows nothing of the calls of the session before it. Their waiting answers become reports.
    private func orphanOldCalls() {
        guard !deliveredCalls.isEmpty else { return }
        orphanedCalls.formUnion(deliveredCalls)
        deliveredCalls.removeAll()
        var converted: Set<String> = []
        waiting = waiting.map { data in
            guard let (text, id) = LiveTalk.convertingAnswer(data, orphaned: orphanedCalls) else { return data }
            converted.insert(id)
            return text
        }
        orphanedCalls.subtract(converted)
    }

    private static func convertingAnswer(_ data: Data, orphaned: Set<String>) -> (Data, String)? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tool = root["toolResponse"] as? [String: Any],
              let responses = tool["functionResponses"] as? [[String: Any]],
              responses.count == 1,
              let id = responses[0]["id"] as? String, orphaned.contains(id),
              let name = responses[0]["name"] as? String,
              let result = (responses[0]["response"] as? [String: Any])?["result"] as? String
        else { return nil }
        return (LiveWire.text(reportText(name: name, result: result)), id)
    }

    private func emit(_ event: LiveEvent) {
        guard !closed, let continuation else { return }
        if case .terminated = continuation.yield(event) {
            finish(with: nil)
        }
    }

    private func finish(with error: (any Error)?) {
        guard !closed else { return }
        closed = true
        ready = false
        setupTimer?.cancel()
        setupTimer = nil
        let task = socket
        socket = nil
        task?.cancel(with: .normalClosure, reason: nil)
        // The session keeps its delegate, and so itself, alive until it is told to end.
        session.finishTasksAndInvalidate()
        lifecycle?.cancel()
        lifecycle = nil
        stopPump()
        outbox.removeAll()
        sending = nil
        waiting.removeAll()
        deliveredCalls.removeAll()
        orphanedCalls.removeAll()
        let ending = continuation
        continuation = nil
        if let error { ending?.finish(throwing: error) } else { ending?.finish() }
    }

    private func stopPump() {
        pump?.cancel()
        pump = nil
        wake?.finish()
        wake = nil
    }

    private func startPump() {
        stopPump()
        let (signals, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.wake = wake
        pump = Task { await self.pumpLoop(signals) }
    }

    private func takeNext(for task: URLSessionWebSocketTask) -> Outbound? {
        guard !closed, ready, socket === task, !outbox.isEmpty else { return nil }
        let item = outbox.removeFirst()
        sending = item
        return item
    }

    private func pumpLoop(_ signals: AsyncStream<Void>) async {
        for await _ in signals {
            if closed || Task.isCancelled { return }
            guard ready, let task = socket else { continue }
            while let item = takeNext(for: task) {
                do {
                    try await task.send(.string(String(decoding: item.data, as: UTF8.self)))
                    guard !closed, ready, socket === task else { return }
                    sending = nil
                } catch {
                    guard !closed, socket === task else { return }
                    keepUnsent(including: sending)
                    task.cancel(with: .normalClosure, reason: nil)
                    return
                }
            }
        }
    }

    private func makeRequest() -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    private func run() async {
        let first = await attempt(handle: nil)
        switch first {
        case .closed:
            return
        case .failed(let failure):
            finish(with: PilotError.brain(sentence(for: failure)))
            return
        case .ended:
            while !closed && !Task.isCancelled {
                emit(.reconnecting)
                switch await reconnectCycle() {
                case .stopped:
                    return
                case .reached:
                    continue
                case .gaveUp(let failure):
                    finish(with: PilotError.brain(sentence(for: failure)))
                    return
                }
            }
        }
    }

    private func reconnectCycle() async -> ReconnectResult {
        var last: Failure?
        var triedWithoutHandle = false
        var index = 0
        while index < Self.backoff.count {
            if closed || Task.isCancelled { return .stopped }
            do { try await Task.sleep(for: Self.backoff[index]) } catch { return .stopped }
            index += 1
            if closed || Task.isCancelled { return .stopped }
            var began = ContinuousClock.now
            var outcome = await attempt(handle: handle)
            if case .failed = outcome, handle != nil, !triedWithoutHandle, index < Self.backoff.count {
                triedWithoutHandle = true
                handle = nil
                do { try await Task.sleep(for: Self.backoff[index]) } catch { return .stopped }
                index += 1
                if closed || Task.isCancelled { return .stopped }
                began = .now
                outcome = await attempt(handle: nil)
            }
            switch outcome {
            case .closed:
                return .stopped
            case .ended(let failure):
                // Google lets us in and hangs up at once, again and again: no use going on.
                brief = began.duration(to: .now) < .seconds(10) ? brief + 1 : 0
                if brief > 2 { return .gaveUp(failure ?? Failure(status: nil, closeCode: nil, reason: "Google keeps hanging up.", noConnection: false)) }
                return .reached
            case .failed(let failure):
                last = failure
            }
        }
        return .gaveUp(last ?? Failure(status: nil, closeCode: nil, reason: "Google did not answer.", noConnection: false))
    }

    private func attempt(handle usedHandle: String?) async -> AttemptOutcome {
        guard !closed, !Task.isCancelled else { return .closed }
        resumedSession = !(usedHandle ?? "").isEmpty
        ready = false
        setupTimedOut = false
        outbox.removeAll()
        sending = nil
        let task = session.webSocketTask(with: makeRequest())
        task.maximumMessageSize = 16 * 1024 * 1024
        socket = task
        startPump()
        task.resume()
        let timer = Task {
            try? await Task.sleep(for: Self.setupTimeout)
            guard !Task.isCancelled else { return }
            await self.setupExpired(task)
        }
        setupTimer = timer
        let setup = LiveWire.setup(instructions: instructions, tools: tools, handle: usedHandle, model: model, voice: voice, compress: compress)
        let outcome = await serve(task, setup: setup)
        timer.cancel()
        setupTimer = nil
        if socket === task { keepUnsent(including: sending) }
        stopPump()
        ready = false
        if socket === task { socket = nil }
        task.cancel(with: .normalClosure, reason: nil)
        delegate.forget(task)
        return outcome
    }

    private func setupExpired(_ task: URLSessionWebSocketTask) async {
        guard !closed, !ready, socket === task else { return }
        setupTimedOut = true
        task.cancel(with: .goingAway, reason: nil)
    }

    private func serve(_ task: URLSessionWebSocketTask, setup: Data) async -> AttemptOutcome {
        await withTaskGroup(of: AttemptOutcome.self) { group in
            group.addTask { await self.sendSetupLoop(task, data: setup) }
            group.addTask { await self.receiveLoop(task) }
            group.addTask { await self.pingLoop(task) }
            let first = await group.next() ?? .closed
            group.cancelAll()
            task.cancel(with: .normalClosure, reason: nil)
            return first
        }
    }

    /// Sending the setup must not block reading: a refused handshake answers with an error, not a reply.
    private func sendSetupLoop(_ task: URLSessionWebSocketTask, data: Data) async -> AttemptOutcome {
        do {
            try await task.send(.string(String(decoding: data, as: UTF8.self)))
        } catch {
            if closed || Task.isCancelled || socket !== task { return .closed }
            return .failed(await failure(for: task, error: error))
        }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(60)) } catch { break }
        }
        return .closed
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async -> AttemptOutcome {
        var gotReady = false
        while !closed && !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                if closed || Task.isCancelled || socket !== task { return .closed }
                let info = await failure(for: task, error: error)
                return gotReady ? .ended(info) : .failed(info)
            }
            if closed || Task.isCancelled || socket !== task { return .closed }
            let data: Data
            switch message {
            case .data(let raw): data = raw
            case .string(let words): data = Data(words.utf8)
            @unknown default: continue
            }
            let read: (events: [LiveEvent], handle: String?, leaving: Bool)
            do {
                read = try LiveWire.read(data)
            } catch {
                let info = Failure(status: nil, closeCode: nil, reason: "Google sent a message the voice could not read.", noConnection: false)
                return gotReady ? .ended(info) : .failed(info)
            }
            if let newest = read.handle { handle = newest }
            let wasReady = gotReady
            if !gotReady {
                guard read.events.contains(.ready) else { continue }
                gotReady = true
                ready = true
                setupTimer?.cancel()
                setupTimer = nil
                if !resumedSession { orphanOldCalls() }
                flushWaiting()
            }
            for event in read.events {
                if event == .ready {
                    if !wasReady { emit(.ready) }
                } else if case .cancelled(let ids) = event {
                    let known = ids.filter { !$0.isEmpty }
                    cancelled.formUnion(known)
                    deliveredCalls.subtract(known)
                    orphanedCalls.subtract(known)
                    dropAnswers(Set(known))
                    emit(event)
                } else if case .call(let id, _, _) = event {
                    // The server asked again: the call is live once more.
                    if !id.isEmpty {
                        cancelled.remove(id)
                        orphanedCalls.remove(id)
                        deliveredCalls.insert(id)
                    }
                    emit(event)
                } else {
                    emit(event)
                }
            }
            if closed { return .closed }
            if read.leaving {
                return gotReady ? .ended(nil) : .failed(Failure(status: nil, closeCode: nil, reason: "Google left before the session was ready.", noConnection: false))
            }
        }
        return .closed
    }

    private func pingLoop(_ task: URLSessionWebSocketTask) async -> AttemptOutcome {
        while !closed && !Task.isCancelled {
            do {
                try await Task.sleep(for: Self.pingEvery)
            } catch {
                return .closed
            }
            if closed || Task.isCancelled || socket !== task { return .closed }
            let error = await ping(task)
            if closed || Task.isCancelled || socket !== task { return .closed }
            if let error {
                let info = await failure(for: task, error: error)
                return ready ? .ended(info) : .failed(info)
            }
        }
        return .closed
    }

    private func ping(_ task: URLSessionWebSocketTask) async -> Error? {
        let watchdog = Task {
            try? await Task.sleep(for: Self.pongWait)
            guard !Task.isCancelled else { return }
            task.cancel(with: .goingAway, reason: nil)
        }
        let error: Error? = await withCheckedContinuation { continuation in
            // Foundation may call this twice when the socket goes away meanwhile, and a second resume crashes.
            let answered = OSAllocatedUnfairLock(initialState: false)
            task.sendPing { error in
                guard answered.withLock({ was in defer { was = true }; return !was }) else { return }
                continuation.resume(returning: error)
            }
        }
        watchdog.cancel()
        return error
    }

    private func failure(for task: URLSessionWebSocketTask, error: Error?) async -> Failure {
        if setupTimedOut {
            return Failure(status: nil, closeCode: nil, reason: "Google did not finish setup within 15 seconds.", noConnection: false)
        }
        var status = delegate.status(for: task) ?? (task.response as? HTTPURLResponse)?.statusCode
        var close = delegate.close(for: task)
        if status == nil && close == nil && !closed && !Task.isCancelled {
            // The close frame and the receive error can arrive on different queues; give the reason a moment.
            for _ in 0..<10 where !closed && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
                status = delegate.status(for: task) ?? (task.response as? HTTPURLResponse)?.statusCode
                close = delegate.close(for: task)
                if status != nil || close != nil { break }
            }
        }
        var reason = close?.reason.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if reason.isEmpty, let close { reason = "Google closed the connection (\(close.code))." }
        if reason.isEmpty, let error { reason = error.localizedDescription }
        if reason.isEmpty { reason = "Google closed the connection." }
        if !key.isEmpty { reason = reason.replacingOccurrences(of: key, with: "") }
        return Failure(status: status, closeCode: close?.code, reason: reason, noConnection: status == nil && close == nil && isOffline(error))
    }

    private func isOffline(_ error: Error?) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .timedOut,
             .networkConnectionLost, .internationalRoamingOff, .callIsActive, .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    /// Sentences a person can act on. Never contains the key.
    private func sentence(for failure: Failure) -> String {
        let lower = failure.reason.lowercased()
        let namesKey = lower.contains("api key") || lower.contains("api_key") || lower.contains("api-key")
        if namesKey { return "Google does not accept the Gemini key." }
        if let status = failure.status, [400, 401, 403].contains(status) {
            return "Google does not accept the Gemini key."
        }
        if failure.status == 429 || lower.contains("quota") {
            return "Google's free limit is reached for the moment. Try again in a minute."
        }
        if failure.noConnection { return "I can't reach Google right now. Check your internet." }
        var cleaned = failure.reason
        if !key.isEmpty { cleaned = cleaned.replacingOccurrences(of: key, with: "") }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { cleaned = "Google closed the connection." }
        return "The voice connection ended: \(String(cleaned.prefix(160)))"
    }
}
