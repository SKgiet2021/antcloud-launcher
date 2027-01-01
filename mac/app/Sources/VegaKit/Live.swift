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
    case transcript(itemId: String, piece: String, final: String?)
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
        if model == LiveWire.model || model == "gemini-4-live" {
            message["realtimeInputConfig"] = ["automaticActivityDetection": [
                "startOfSpeechSensitivity": "START_SENSITIVITY_HIGH",
                "prefixPaddingMs": 300,
                "silenceDurationMs": 500,
            ]]
        }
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

    /// A clean picture of the screen, as the voice sees what is on it right now.
    static func picture(_ jpeg: Data) -> Data {
        encode(["realtimeInput": ["video": ["data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"]]])
    }

    /// One message that shows the voice a full look of the screen with its numbered list and starts no answer:
    /// tried against the real service, she stays silent and knows the new numbers.
    static func screen(picture: Data, list: String) -> Data {
        let words = "[From the app, not the owner] The screen changed. This is the screen now, older numbers are void. Say nothing and do nothing because of this."
        let clean = list.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = clean.isEmpty ? words : words + "\n" + list
        let turn: [String: Any] = [
            "role": "user",
            "parts": [
                ["text": text],
                ["inlineData": ["mimeType": "image/jpeg", "data": picture.base64EncodedString()]],
            ],
        ]
        return encode(["clientContent": ["turns": [turn], "turnComplete": false]])
    }

    static func text(_ text: String) -> Data {
        encode(["realtimeInput": ["text": text]])
    }

    static func answer(id: String, name: String, result: String, when: String = "WHEN_IDLE") -> Data {
        let asked = when.uppercased()
        let scheduling = ["WHEN_IDLE", "SILENT", "INTERRUPT"].contains(asked) ? asked : "WHEN_IDLE"
        let response: [String: Any] = [
            "id": id, "name": name, "response": ["result": result], "scheduling": scheduling,
        ]
        return encode(["toolResponse": ["functionResponses": [response]]])
    }

    // Gemini shrinks pictures inside function responses. A separate user turn keeps the numbers readable.
    static func resultTurn(result: String, when: String, picture: Data?, closeUp: Data? = nil) -> Data? {
        guard picture != nil || closeUp != nil else { return nil }
        let caption = picture == nil ? "Close-up of the screen." :
            (closeUp == nil ? "The numbered screen." : "The numbered screen, then a close-up.")
        var parts: [[String: Any]] = [["text": "[From the app, not the owner] " + result + "\n" + caption]]
        for jpeg in [picture, closeUp].compactMap({ $0 }) {
            parts.append(["inlineData": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]])
        }
        let turn: [String: Any] = ["role": "user", "parts": parts]
        return encode(["clientContent": ["turns": [turn], "turnComplete": when.uppercased() != "SILENT"]])
    }

    typealias Frame = (events: [LiveEvent], handle: String?, leaving: Bool, generating: Bool?)

    /// Read one server frame. Events come in a fixed order: words and sound before interrupted,
    /// then turnDone. Interrupted drops the sound of its own message. Handle is the newest one.
    static func read(_ data: Data) throws -> Frame {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw PilotError.brain("Google's voice sent a message I can't read.")
        }
        var events: [LiveEvent] = []
        var handle: String?
        var leaving = false
        var generating: Bool?
        var turnDone = false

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
                    if content["outputTranscription"] == nil, part["thought"] as? Bool != true,
                       let text = part["text"] as? String, !text.isEmpty {
                        events.append(.said(text))
                    }
                    guard let inline = part["inlineData"] as? [String: Any],
                          let mime = inline["mimeType"] as? String, mime.hasPrefix("audio/pcm"),
                          let encoded = inline["data"] as? String,
                          let pcm = Data(base64Encoded: encoded), !pcm.isEmpty
                    else { continue }
                    events.append(.sound(pcm))
                }
            }
            if interrupted { events.append(.interrupted) }
            turnDone = content["turnComplete"] as? Bool == true
            if interrupted || turnDone || content["generationComplete"] as? Bool == true {
                generating = false
            } else if content["modelTurn"] != nil || content["outputTranscription"] != nil {
                generating = true
            }
        }

        if let toolCall = root["toolCall"] as? [String: Any], let calls = toolCall["functionCalls"] as? [[String: Any]] {
            if !calls.isEmpty, generating == nil { generating = true }
            for item in calls {
                var arguments: [String: String] = [:]
                if let raw = item["args"] as? [String: Any] {
                    for (name, value) in raw { arguments[name] = words(value) }
                }
                events.append(.call(id: item["id"] as? String ?? "", name: item["name"] as? String ?? "", arguments: arguments))
            }
        }

        if turnDone { events.append(.turnDone) }
        if let cancel = root["toolCallCancellation"] as? [String: Any], let ids = cancel["ids"] as? [String] {
            events.append(.cancelled(ids))
        }

        if let update = root["sessionResumptionUpdate"] as? [String: Any],
           update["resumable"] as? Bool == true,
           let newHandle = update["newHandle"] as? String, !newHandle.isEmpty {
            handle = newHandle
        }
        if root["goAway"] != nil { leaving = true }
        return (events, handle, leaving, generating)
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
    /// The status of a refused connection. 101 only says that it was open: a later loss is judged by its own reason.
    func refusal(for task: URLSessionTask) -> Int? {
        let code = status(for: task) ?? (task.response as? HTTPURLResponse)?.statusCode
        return code == 101 ? nil : code
    }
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
    /// A picture that could not go out at once is dropped when it is older than this.
    private static let pictureLife: Duration = .seconds(2)

    struct Outbound: Sendable {
        struct Answer: Sendable {
            let id: String
            let name: String
            let result: String
            let when: String
        }

        let data: Data
        let reliable: Bool
        var picture = false
        var answer: Answer?
        var followUp: Data?
        var deadline: ContinuousClock.Instant?

        static func response(id: String, name: String, result: String, when: String, picture: Data? = nil, closeUp: Data? = nil,
                             now: ContinuousClock.Instant = .now) -> Self {
            let turn = LiveWire.resultTurn(result: result, when: when, picture: picture, closeUp: closeUp)
            let data = LiveWire.answer(id: id, name: name, result: turn == nil ? result : "Done; the result and the picture follow.",
                                       when: turn == nil ? when : "SILENT")
            return Self(data: data, reliable: true, answer: Answer(id: id, name: name, result: result, when: when),
                        followUp: turn, deadline: turn == nil ? nil : now + .milliseconds(1500))
        }

        /// After the response went out only its turn is left. It must not be sent twice when the line drops in between.
        func onlyTurn(_ turn: Data) -> Self {
            Self(data: turn, reliable: true, answer: answer)
        }

        func droppingPicture() -> Self {
            guard let answer, followUp != nil else { return self }
            return .response(id: answer.id, name: answer.name, result: answer.result, when: answer.when)
        }
    }

    struct Outbox {
        /// A noisy room counts as speech without end: after this an answer goes out all the same.
        static let longestHold: Duration = .milliseconds(4500)
        var items: [Outbound] = []
        var sending: Outbound?
        var waiting: [Outbound] = []
        var generating = false
        private var deliveredCalls: Set<String> = []
        var ownerUntil: ContinuousClock.Instant?
        var wordsUntil: ContinuousClock.Instant?
        private var audioInTurn = false
        /// She is saying something. A call alone leaves `generating` on until its answer is there, and nothing waits for that.
        var speaking = false
        private var pictureInterrupted = false

        mutating func sendingPicture() {
            pictureInterrupted = audioInTurn
        }

        mutating func receive(_ frame: LiveWire.Frame, at now: ContinuousClock.Instant) -> [LiveEvent] {
            if let active = frame.generating { generating = active }
            // A replay on a resumed line must never press the same control twice.
            var events = frame.events.filter { event in
                guard case .call(let id, _, _) = event, !id.isEmpty else { return true }
                return deliveredCalls.insert(id).inserted
            }
            for event in frame.events {
                switch event {
                case .heard(let text) where text.contains(where: \.isLetter):
                    // Words come late, often after the call they led to: a longer wait would hold up that call's answer.
                    wordsUntil = now + .milliseconds(800)
                    pictureInterrupted = false
                case .interrupted:
                    // Our picture can end generation. Let the loudspeaker finish the sound it already has.
                    if pictureInterrupted, quietAt(now) <= now {
                        events.removeAll { $0 == .interrupted }
                        if !events.contains(.turnDone) { events.append(.turnDone) }
                    }
                    audioInTurn = false
                    speaking = false
                    pictureInterrupted = false
                case .turnDone:
                    audioInTurn = false
                    speaking = false
                    pictureInterrupted = false
                    wordsUntil = nil
                case .sound:
                    audioInTurn = true
                    speaking = true
                    wordsUntil = nil
                case .said:
                    speaking = true
                    wordsUntil = nil
                case .call:
                    wordsUntil = nil
                default: break
                }
            }
            return events
        }

        private func quietAt(_ now: ContinuousClock.Instant) -> ContinuousClock.Instant {
            max(ownerUntil ?? now, wordsUntil ?? now)
        }

        mutating func takeNext(at now: ContinuousClock.Instant) -> Outbound? {
            guard let index = items.firstIndex(where: { item in
                guard let deadline = item.deadline else { return true }
                return (!(generating && speaking) || deadline <= now) && quietAt(now) <= now || deadline + Self.longestHold <= now
            }) else { return nil }
            sending = items.remove(at: index)
            return sending
        }

        func nextWake(at now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
            guard let deadline = items.first?.deadline else { return nil }
            let next = min(max(generating && speaking ? deadline : now, quietAt(now)), deadline + Self.longestHold)
            return next > now ? next : nil
        }

        mutating func dropAnswers(_ ids: Set<String>) {
            func withdrawn(_ item: Outbound) -> Bool { item.answer.map { ids.contains($0.id) } ?? false }
            deliveredCalls.subtract(ids)
            items.removeAll(where: withdrawn)
            waiting.removeAll(where: withdrawn)
            if let sending, withdrawn(sending) { self.sending = nil }
        }

        mutating func keepNewestPicture() {
            guard let newest = waiting.lastIndex(where: { $0.followUp != nil }) else { return }
            for index in 0..<newest where waiting[index].followUp != nil {
                waiting[index] = waiting[index].droppingPicture()
            }
        }

        mutating func keepUnsent() {
            if let sending, sending.reliable { waiting.append(sending) }
            waiting.append(contentsOf: items.filter(\.reliable))
            waiting = Array(waiting.prefix(LiveTalk.maxWaiting))
            keepNewestPicture()
            items.removeAll()
            sending = nil
            generating = false
            speaking = false
            audioInTurn = false
            pictureInterrupted = false
            wordsUntil = nil
        }

        mutating func orphanOldCalls(_ orphaned: inout Set<String>) {
            orphaned.formUnion(deliveredCalls)
            deliveredCalls.removeAll()
            for index in waiting.indices {
                guard let answer = waiting[index].answer, orphaned.remove(answer.id) != nil else { continue }
                let report = LiveTalk.reportText(name: answer.name, result: answer.result)
                waiting[index] = Outbound(data: LiveWire.text(report), reliable: true)
            }
        }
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
    private var outbox = Outbox()
    private var pictureTimer: Task<Void, Never>?
    private var wakeAt: ContinuousClock.Instant?
    /// The newest clean picture that came while the session was not ready yet.
    private var pendingPicture: (jpeg: Data, at: ContinuousClock.Instant)?
    /// The newest silent screen look that came while the session was not ready yet.
    private var pendingScreen: (picture: Data, list: String, at: ContinuousClock.Instant)?
    private var pump: Task<Void, Never>?
    private var wake: AsyncStream<Void>.Continuation?
    /// Calls Google withdrew; late answers to them must not go out.
    private var cancelled: Set<String> = []
    /// Calls Google made on a session and that were not withdrawn. A reconnect without a handle starts a new
    /// session that never made them, so their answers go as a report instead of a function response.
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

    public func send(sound: Data, speaking: Bool) async {
        outbox.ownerUntil = speaking ? .now + .milliseconds(500) : nil
        send(sound: sound)
    }

    /// Shows the voice a clean picture of the screen right now. Sent at once when the session is ready;
    /// never kept for a reconnect, and at most the newest one waits, only while younger than 2 s.
    public func show(_ jpeg: Data) async {
        guard !closed, !jpeg.isEmpty else { return }
        // A newer clean picture makes any silent look waiting to go out stale.
        pendingScreen = nil
        guard ready, socket != nil else {
            pendingPicture = (jpeg, .now)
            return
        }
        pendingPicture = nil
        append(Outbound(data: LiveWire.picture(jpeg), reliable: false, picture: true))
    }

    /// The one way a full look goes out silently: one clientContent message that carries the numbered list and the
    /// picture, so she reads them without answering. Never call it while she speaks, thinks over the owner's words,
    /// or a tool answer is open: it would cut her off.
    public func showScreen(picture: Data, list: String) async {
        guard !closed, !picture.isEmpty else { return }
        guard ready, socket != nil else {
            pendingScreen = (picture, list, .now)
            return
        }
        pendingScreen = nil
        append(Outbound(data: LiveWire.screen(picture: picture, list: list), reliable: false), always: true)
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

    /// The same as answer, with the newest picture of the screen after the function response.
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
        reliable(.response(id: id, name: name, result: result, when: when, picture: picture, closeUp: closeUp))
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
        reliable(Outbound(data: data, reliable: true))
    }

    private func reliable(_ item: Outbound) {
        guard !closed else { return }
        if ready, socket != nil {
            append(item)
        } else if outbox.waiting.count < Self.maxWaiting {
            outbox.waiting.append(item)
            outbox.keepNewestPicture()
        }
    }

    /// `always`: a screen with new numbers must never be lost behind waiting sound, or old numbers would still count.
    private func append(_ item: Outbound, always: Bool = false) {
        if item.picture {
            // Only the newest picture waits. It goes ahead of the sound waiting to be sent, never ahead of an answer.
            outbox.items.removeAll { $0.picture }
            let at = outbox.items.lastIndex { $0.reliable }.map { $0 + 1 } ?? 0
            outbox.items.insert(item, at: at)
            wake?.yield()
            return
        }
        if !item.reliable, !always, outbox.items.count >= Self.audioBacklog { return }
        outbox.items.append(item)
        wake?.yield()
    }

    private func flushPendingPicture() {
        if let pending = pendingPicture {
            pendingPicture = nil
            if ContinuousClock.now - pending.at < Self.pictureLife {
                append(Outbound(data: LiveWire.picture(pending.jpeg), reliable: false, picture: true))
            }
        }
        if let pending = pendingScreen {
            pendingScreen = nil
            if ContinuousClock.now - pending.at < Self.pictureLife {
                append(Outbound(data: LiveWire.screen(picture: pending.picture, list: pending.list), reliable: false), always: true)
            }
        }
    }

    private func flushWaiting() {
        guard !outbox.waiting.isEmpty else { return }
        outbox.items.append(contentsOf: outbox.waiting)
        outbox.waiting.removeAll()
        wake?.yield()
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
        outbox = Outbox()
        pendingPicture = nil
        pendingScreen = nil
        orphanedCalls.removeAll()
        let ending = continuation
        continuation = nil
        if let error { ending?.finish(throwing: error) } else { ending?.finish() }
    }

    private func stopPump() {
        pictureTimer?.cancel()
        pictureTimer = nil
        wakeAt = nil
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
        guard !closed, ready, socket === task else { return nil }
        let now = ContinuousClock.now
        if let item = outbox.takeNext(at: now) { return item }
        let next = outbox.nextWake(at: now)
        if next != wakeAt {
            pictureTimer?.cancel()
            wakeAt = next
            if let next {
                pictureTimer = Task { [wake] in
                    do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                    wake?.yield()
                }
            }
        }
        return nil
    }

    private func pumpLoop(_ signals: AsyncStream<Void>) async {
        for await _ in signals {
            if closed || Task.isCancelled { return }
            guard ready, let task = socket else { continue }
            while let item = takeNext(for: task) {
                do {
                    try await task.send(.string(String(decoding: item.data, as: UTF8.self)))
                    guard !closed, ready, socket === task else { return }
                    if let turn = item.followUp, outbox.sending != nil {
                        outbox.sending = item.onlyTurn(turn)
                        outbox.sendingPicture()
                        try await task.send(.string(String(decoding: turn, as: UTF8.self)))
                        guard !closed, ready, socket === task else { return }
                    }
                    outbox.sending = nil
                } catch {
                    guard !closed, socket === task else { return }
                    outbox.keepUnsent()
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
            // No network yet: keep the handle, the same session may still resume once the line is back.
            if case .failed(let failure) = outcome, handle != nil, !triedWithoutHandle, index < Self.backoff.count,
               !failure.noConnection {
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
        // A screen look waits for the session it belongs to; after a reconnect a newer one comes.
        pendingScreen = nil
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
        if socket === task { outbox.keepUnsent() }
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
            let read: LiveWire.Frame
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
                if !resumedSession { outbox.orphanOldCalls(&orphanedCalls) }
                flushWaiting()
                flushPendingPicture()
            }
            let events = outbox.receive(read, at: .now)
            if outbox.items.first?.followUp != nil { wake?.yield() }
            for event in events {
                if event == .ready {
                    if !wasReady { emit(.ready) }
                } else if case .cancelled(let ids) = event {
                    let known = ids.filter { !$0.isEmpty }
                    cancelled.formUnion(known)
                    orphanedCalls.subtract(known)
                    outbox.dropAnswers(Set(known))
                    emit(event)
                } else if case .call(let id, _, _) = event {
                    // The server asked again: the call is live once more.
                    if !id.isEmpty {
                        cancelled.remove(id)
                        orphanedCalls.remove(id)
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
        var status = delegate.refusal(for: task)
        var close = delegate.close(for: task)
        if status == nil && close == nil && !closed && !Task.isCancelled {
            // The close frame and the receive error can arrive on different queues; give the reason a moment.
            for _ in 0..<10 where !closed && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
                status = delegate.refusal(for: task)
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
