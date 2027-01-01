import CoreFoundation
import Foundation
import os

/// Turns the microphone's 16 kHz 16-bit mono PCM into the 24 kHz OpenAI wants.
/// Position is kept in thirds of an input sample, so 16 to 24 kHz is exact. The output grid starts
/// one third of a sample early, which avoids needing a future sample and still gives exactly 3/2 as
/// many samples; pieces join through the previous sample, so there is no jump at a border.
struct PCMResampler: Sendable {
    static let inputRate = 16000
    static let outputRate = 24000

    private var inputCount = 0
    /// Twice the output index; the coordinate is `(nextP3 - 1) / 3` input samples.
    private var nextP3 = 0
    private var previous: Int16 = 0
    private var hasPrevious = false
    /// The low byte of a sample that was split across two pieces.
    private var pendingByte: UInt8?

    mutating func reset() {
        inputCount = 0
        nextP3 = 0
        previous = 0
        hasPrevious = false
        pendingByte = nil
    }

    mutating func resample(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        let bytes = [UInt8](data)
        var samples: [Int16] = []
        samples.reserveCapacity((bytes.count + 1) / 2)
        var index = 0
        if let low = pendingByte {
            pendingByte = nil
            guard index < bytes.count else { return Data() }
            samples.append(Int16(bitPattern: UInt16(low) | UInt16(bytes[index]) << 8))
            index += 1
        }
        while index < bytes.count {
            let low = bytes[index]
            index += 1
            guard index < bytes.count else {
                pendingByte = low
                break
            }
            let high = bytes[index]
            index += 1
            samples.append(Int16(bitPattern: UInt16(low) | UInt16(high) << 8))
        }
        let output = resample(samples)
        guard !output.isEmpty else { return Data() }
        var out = Data(capacity: output.count * 2)
        for sample in output {
            let value = UInt16(bitPattern: sample)
            out.append(UInt8(truncatingIfNeeded: value))
            out.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        return out
    }

    mutating func resample(_ samples: [Int16]) -> [Int16] {
        let n = samples.count
        guard n > 0 else { return [] }
        let base = inputCount
        var output: [Int16] = []
        output.reserveCapacity(n * 3 / 2 + 2)
        while true {
            if nextP3 == 0 {
                // The very first output sits one third of a sample before the first sample; hold it.
                output.append(samples[0])
                nextP3 = 2
                continue
            }
            let numerator = nextP3 - 1
            let index = numerator / 3
            let remainder = numerator % 3
            if index >= base + n { break }
            if index < base {
                // Only the last sample of the previous piece can be needed here, with the first of this piece.
                guard hasPrevious, index == base - 1 else { break }
                let a = previous
                let b = samples[0]
                if remainder == 0 {
                    output.append(a)
                } else {
                    output.append(Self.between(a, b, remainder))
                }
            } else {
                let local = index - base
                let a = samples[local]
                if remainder == 0 {
                    output.append(a)
                } else {
                    guard local + 1 < n else { break }
                    output.append(Self.between(a, samples[local + 1], remainder))
                }
            }
            nextP3 += 2
        }
        previous = samples[n - 1]
        hasPrevious = true
        inputCount = base + n
        return output
    }

    /// `remainder` is one or two thirds of the way from `a` to `b`.
    private static func between(_ a: Int16, _ b: Int16, _ remainder: Int) -> Int16 {
        let value = (Double(a) * Double(3 - remainder) + Double(b) * Double(remainder)) / 3.0
        return Int16(clamping: Int(value.rounded()))
    }
}

/// The recent words, kept so a new OpenAI session can be told what was said before.
struct OpenAIConversationHistory: Sendable {
    struct Entry: Equatable, Sendable {
        let role: String
        let text: String
    }

    private(set) var entries: [Entry] = []

    mutating func add(role: String, text: String) {
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return }
        entries.append(Entry(role: role, text: flat))
        // Only the newest part can ever be replayed; keep memory bounded on a long call.
        if entries.count > 200 { entries.removeFirst(entries.count - 200) }
    }

    /// The last turns that fit in the limit, oldest first, as text items for the new session.
    func recent(maxEntries: Int = 20, maxCharacters: Int = 6000) -> [Entry] {
        var chosen: [Entry] = []
        var total = 0
        for entry in entries.reversed() {
            if chosen.count >= maxEntries || total >= maxCharacters { break }
            let room = maxCharacters - total
            if entry.text.count <= room {
                chosen.append(entry)
                total += entry.text.count
            } else {
                let tail = String(entry.text.suffix(room))
                if !tail.isEmpty {
                    chosen.append(Entry(role: entry.role, text: tail))
                    total += tail.count
                }
                break
            }
        }
        return chosen.reversed()
    }
}

/// The JSON on OpenAI's Realtime wire, as pure functions so the shape can be tested without a socket.
enum OpenAILiveWire {
    private static let transcriptionModel = "gpt-live-transcribe"

    private static func encode(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])) ?? Data()
    }

    /// The GA Realtime session setup. Named `session.update` is sent only after `session.created`.
    static func sessionUpdate(instructions: String, tools: [LiveTool], voice: String) -> Data {
        let declarations: [[String: Any]] = tools.map { tool in
            var properties: [String: Any] = [:]
            var required: [String] = []
            for parameter in tool.parameters {
                let plain: [String: Any] = ["type": "string", "description": parameter.description]
                if let text = tool.shapes[parameter.name] {
                    properties[parameter.name] = LiveWire.shape(text, description: parameter.description, google: false) ?? plain
                } else {
                    properties[parameter.name] = plain
                }
                if !tool.optional.contains(parameter.name) { required.append(parameter.name) }
            }
            return [
                "type": "function",
                "name": tool.name,
                "description": tool.description,
                "parameters": ["type": "object", "properties": properties, "required": required],
            ]
        }
        let session: [String: Any] = [
            "type": "realtime",
            "instructions": instructions,
            "output_modalities": ["audio"],
            "audio": [
                "input": [
                    "format": ["type": "audio/pcm", "rate": PCMResampler.outputRate],
                    "transcription": ["model": transcriptionModel],
                    "turn_detection": [
                        "type": "semantic_vad",
                        "eagerness": "auto",
                        "create_response": true,
                        "interrupt_response": true,
                    ],
                ],
                "output": [
                    "format": ["type": "audio/pcm", "rate": PCMResampler.outputRate],
                    "voice": voice,
                ],
            ],
            "tools": declarations,
            "tool_choice": "auto",
        ]
        return encode(["type": "session.update", "session": session])
    }

    /// Twenty-four kilohertz mono PCM, as base64.
    static func appendAudio(_ pcm: Data) -> Data {
        encode(["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()])
    }

    static func message(_ text: String, role: String = "user") -> Data {
        // Assistant history is written back as output text; people and the app write input text.
        let part = role == "assistant" ? "output_text" : "input_text"
        return encode([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": role,
                "content": [["type": part, "text": text]],
            ],
        ])
    }

    static func functionCallOutput(callId: String, output: String) -> Data {
        encode([
            "type": "conversation.item.create",
            "item": ["type": "function_call_output", "call_id": callId, "output": output],
        ])
    }

    /// The name comes back in an error about this very request.
    static func responseCreate(id: String) -> Data {
        encode(["type": "response.create", "event_id": id])
    }

    static func responseCancel() -> Data {
        encode(["type": "response.cancel"])
    }

    static func truncate(itemId: String, audioEndMs: Int) -> Data {
        encode([
            "type": "conversation.item.truncate",
            "item_id": itemId,
            "content_index": 0,
            "audio_end_ms": audioEndMs,
        ])
    }

    /// A function call's arguments arrive as a JSON string; the app's tools take strings.
    static func arguments(_ raw: String) -> [String: String] {
        guard let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        var result: [String: String] = [:]
        for (name, value) in object { result[name] = LiveWire.words(value) }
        return result
    }

    struct Call: Equatable, Sendable {
        let itemId: String
        let callId: String
        let name: String
        let arguments: String
    }

    enum Frame: Equatable, Sendable {
        case sessionCreated
        case sessionUpdated
        case heardDelta(itemId: String, text: String)
        case heardCompleted(itemId: String, transcript: String)
        case saidDelta(itemId: String, text: String)
        case saidDone(itemId: String, transcript: String)
        case audioDelta(itemId: String, pcm: Data)
        case itemAdded(itemId: String, type: String)
        case speechStarted(itemId: String)
        case functionCall(Call, responseId: String)
        case responseCreated(id: String)
        case responseDone(id: String, status: String, calls: [Call])
        case serverError(code: String?, type: String?, message: String, about: String?)
    }

    static func read(_ data: Data) throws -> [Frame] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw PilotError.brain("OpenAI's voice sent a message I can't read.")
        }
        guard let type = root["type"] as? String else { return [] }
        switch type {
        case "session.created":
            return [.sessionCreated]
        case "session.updated":
            return [.sessionUpdated]
        case "input_audio_buffer.speech_started":
            return [.speechStarted(itemId: root["item_id"] as? String ?? "")]
        case "conversation.item.input_audio_transcription.delta":
            guard let delta = root["delta"] as? String, !delta.isEmpty else { return [] }
            return [.heardDelta(itemId: root["item_id"] as? String ?? "", text: delta)]
        case "conversation.item.input_audio_transcription.completed":
            guard let transcript = root["transcript"] as? String, !transcript.isEmpty else { return [] }
            return [.heardCompleted(itemId: root["item_id"] as? String ?? "", transcript: transcript)]
        case "response.output_audio_transcript.delta":
            guard let delta = root["delta"] as? String, !delta.isEmpty else { return [] }
            return [.saidDelta(itemId: root["item_id"] as? String ?? "", text: delta)]
        case "response.output_audio_transcript.done":
            guard let transcript = root["transcript"] as? String, !transcript.isEmpty else { return [] }
            return [.saidDone(itemId: root["item_id"] as? String ?? "", transcript: transcript)]
        case "response.output_audio.delta":
            guard let encoded = root["delta"] as? String,
                  let pcm = Data(base64Encoded: encoded), !pcm.isEmpty
            else { return [] }
            return [.audioDelta(itemId: root["item_id"] as? String ?? "", pcm: pcm)]
        case "response.output_item.added":
            guard let item = root["item"] as? [String: Any], let id = item["id"] as? String, !id.isEmpty else { return [] }
            return [.itemAdded(itemId: id, type: item["type"] as? String ?? "")]
        case "response.function_call_arguments.done":
            return [.functionCall(
                call(from: root, itemId: root["item_id"] as? String ?? ""),
                responseId: root["response_id"] as? String ?? ""
            )]
        case "response.created":
            let response = root["response"] as? [String: Any]
            return [.responseCreated(id: response?["id"] as? String ?? "")]
        case "response.done":
            let response = root["response"] as? [String: Any]
            var calls: [Call] = []
            if let output = response?["output"] as? [[String: Any]] {
                for item in output where item["type"] as? String == "function_call" {
                    calls.append(call(from: item, itemId: item["id"] as? String ?? ""))
                }
            }
            return [.responseDone(
                id: response?["id"] as? String ?? "",
                status: response?["status"] as? String ?? "completed",
                calls: calls
            )]
        case "error":
            let error = root["error"] as? [String: Any] ?? [:]
            return [.serverError(
                code: error["code"] as? String,
                type: error["type"] as? String,
                message: error["message"] as? String ?? "",
                about: error["event_id"] as? String
            )]
        default:
            return []
        }
    }

    private static func call(from item: [String: Any], itemId: String) -> Call {
        let callId = item["call_id"] as? String ?? itemId
        return Call(
            itemId: itemId,
            callId: callId,
            name: item["name"] as? String ?? "",
            arguments: item["arguments"] as? String ?? ""
        )
    }
}

/// The sentence test(key:model:) returns: one decimal, always a plain dot.
func liveTestResult(since began: ContinuousClock.Instant) -> String {
    let elapsed = began.duration(to: .now)
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    let text = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), max(0, seconds))
    return "Works. Connected in \(text) s."
}

/// The ears and the voice over OpenAI's Realtime API. It emits the same LiveEvent values as LiveTalk.
public actor OpenAILiveTalk {
    public static let address = URL(string: "wss://api.openai.com/v1/realtime")!
    /// The current recommended Realtime model in OpenAI's documentation.
    public static let model = "gpt-realtime-2.1"
    /// Recommended natural voice, still listed in the Realtime documentation.
    public static let voice = "marin"
    /// OpenAI ends a realtime session after one hour.
    private static let maxSessionLength: Duration = .seconds(3600)
    private static let maxWaiting = 20
    private static let audioBacklog = 256
    private static let setupTimeout: Duration = .seconds(15)
    private static let pingEvery: Duration = .seconds(20)
    private static let pongWait: Duration = .seconds(10)
    private static let backoff: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]

    private struct Answer: Sendable {
        let id = UUID()
        let name: String
        let result: String
    }

    private struct Outbound: Sendable {
        let data: Data
        let reliable: Bool
        let response: Bool
        let historyRole: String?
        let historyText: String?
        let answer: Answer?

        init(data: Data, reliable: Bool, response: Bool = false, historyRole: String? = nil, historyText: String? = nil, answer: Answer? = nil) {
            self.data = data
            self.reliable = reliable
            self.response = response
            self.historyRole = historyRole
            self.historyText = historyText
            self.answer = answer
        }
    }

    private struct Failure: Sendable {
        let status: Int?
        let closeCode: Int?
        let reason: String
        let noConnection: Bool
        let errorCode: String?
        let errorType: String?

        init(status: Int? = nil, closeCode: Int? = nil, reason: String, noConnection: Bool = false, errorCode: String? = nil, errorType: String? = nil) {
            self.status = status
            self.closeCode = closeCode
            self.reason = reason
            self.noConnection = noConnection
            self.errorCode = errorCode
            self.errorType = errorType
        }
    }

    private enum AttemptOutcome: Sendable {
        case closed
        case failed(Failure)
        case fatal(Failure)
        case ended(Failure?, planned: Bool)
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
    private let backoff: [Duration]
    private let sessionLength: Duration
    private let delegate: LiveSocketDelegate
    private let session: URLSession

    private var continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation?
    private var lifecycle: Task<Void, Never>?
    private var closed = false
    private var ready = false
    private var socket: URLSessionWebSocketTask?
    private var setupTimer: Task<Void, Never>?
    private var lengthTimer: Task<Void, Never>?
    private var setupTimedOut = false
    private var plannedEnd = false
    private var probeOnly = false
    /// Connections in a row that ended right after they began.
    private var brief = 0
    private var outbox: [Outbound] = []
    private var sending: Outbound?
    private var waiting: [Outbound] = []
    private var pump: Task<Void, Never>?
    private var wake: AsyncStream<Void>.Continuation?

    private var hasConnected = false
    /// One response at a time: further response.create calls wait for response.done.
    private var responseActive = false
    private var clientResponsePending = false
    /// The name of our last request for an answer.
    private var asking: String?
    private var responseSentOnWire = false
    private var responseOnServer = false
    private var pendingResponses = 0
    private var responseInterrupted = false
    private var playingItemId: String?
    private var playedBytes = 0
    /// When everything handed to the app will have been played. Sound comes faster than it plays, so an answer
    /// is often still heard long after OpenAI is done with it.
    private var soundEnds: ContinuousClock.Instant?
    /// Answers sent on the wire that no completed response has covered yet, oldest first.
    private var openAnswers: [Answer] = []
    /// The answers that were before the response now on the wire; dropped from `openAnswers` when it completes.
    private var responseAnswers: [Answer] = []
    private var includeTranscripts = false
    private var heardItems: [String: String] = [:]
    private var saidItems: [String: String] = [:]
    private var saidOrder: [String] = []
    private var calledIds: Set<String> = []
    /// Calls the current session has made; a new session knows none of the old ones.
    private var sessionCalls: Set<String> = []
    /// Calls whose arguments finished, held by response id until that response completes.
    private var heldCalls: [String: [OpenAILiveWire.Call]] = [:]
    private var activeResponseId: String?
    private var history = OpenAIConversationHistory()
    private var resampler = PCMResampler()

    /// Throws before the key can ever be sent anywhere but OpenAI (or a local test server).
    public init(
        key: String,
        instructions: String,
        tools: [LiveTool],
        model: String = OpenAILiveTalk.model,
        voice: String = OpenAILiveTalk.voice,
        url: URL = OpenAILiveTalk.address,
        backoff: [Duration]? = nil,
        sessionLength: Duration? = nil
    ) throws {
        let host = url.host()?.lowercased()
        let scheme = url.scheme?.lowercased()
        let openai = host == "api.openai.com" && scheme == "wss"
        let local = host == "127.0.0.1" && scheme == "ws"
        guard openai || local else {
            throw PilotError.cant("The voice can only talk to OpenAI, not to that address.")
        }
        self.key = key
        self.instructions = instructions
        self.tools = tools
        self.model = model
        self.voice = voice
        self.url = url
        self.backoff = backoff ?? Self.backoff
        self.sessionLength = sessionLength ?? Self.maxSessionLength
        let delegate = LiveSocketDelegate()
        self.delegate = delegate
        let setup = URLSessionConfiguration.ephemeral
        session = URLSession(configuration: setup, delegate: delegate, delegateQueue: nil)
    }

    /// The address the socket opens, with the model in the query as the Realtime docs show.
    static func endpoint(_ base: URL, model: String) -> URL {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        var items = parts.queryItems ?? []
        items.removeAll { $0.name == "model" }
        items.append(URLQueryItem(name: "model", value: model))
        parts.queryItems = items
        return parts.url ?? base
    }

    /// Used only by test(key:model:): stop at session.created instead of setting up a whole session.
    func enableProbe() {
        probeOnly = true
    }

    /// Approval needs the final words even when there is nothing new to display.
    public func startWithTranscripts() async -> AsyncThrowingStream<LiveEvent, any Error> {
        if continuation == nil { includeTranscripts = true }
        return start()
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

    /// Resamples the microphone's 16 kHz PCM to 24 kHz. Audio is dropped until the session is ready.
    public func send(sound: Data) {
        guard !closed, ready, socket != nil else { return }
        let pcm = resampler.resample(sound)
        guard !pcm.isEmpty else { return }
        append(Outbound(data: OpenAILiveWire.appendAudio(pcm), reliable: false))
    }

    /// A text item from the person or the app, then a response. Kept in order until ready.
    public func tell(_ text: String) {
        guard !closed else { return }
        reliable(OpenAILiveWire.message(text, role: "user"), historyRole: "user", historyText: text)
        requestResponse()
    }

    /// The tool's result, then a response according to `when`: SILENT asks for none, INTERRUPT
    /// cancels what is being said first, and WHEN_IDLE waits until no response is running.
    public func answer(id: String, name: String, result: String, when: String = "WHEN_IDLE") {
        guard !closed else { return }
        if sessionCalls.contains(id) {
            reliable(OpenAILiveWire.functionCallOutput(callId: id, output: result),
                     answer: Answer(name: name, result: result))
        } else {
            // The current session never made this call; give the voice the result as a report.
            reliable(OpenAILiveWire.message(Self.reportText(name: name, result: result)),
                     answer: Answer(name: name, result: result))
        }
        switch when.uppercased() {
        case "SILENT":
            break
        case "INTERRUPT":
            if responseActive, responseSentOnWire || responseOnServer {
                reliable(OpenAILiveWire.responseCancel())
            }
            requestResponse()
        default:
            requestResponse()
        }
    }

    /// A report for the voice, like the ones LiveTalk sends.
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

    /// Connects with the given key and model, waits for session.created, then closes.
    public static func test(key: String, model: String = OpenAILiveTalk.model, url: URL = OpenAILiveTalk.address) async throws -> String {
        let talk = try OpenAILiveTalk(key: key, instructions: "", tools: [], model: model, url: url)
        await talk.enableProbe()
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
            throw PilotError.brain("OpenAI closed the connection before it was ready.")
        } catch {
            await talk.close()
            throw error
        }
    }

    // MARK: Sending

    private func reliable(_ data: Data, historyRole: String? = nil, historyText: String? = nil, answer: Answer? = nil) {
        guard !closed else { return }
        let item = Outbound(data: data, reliable: true, historyRole: historyRole, historyText: historyText, answer: answer)
        if ready, socket != nil {
            append(item)
        } else if waiting.count < Self.maxWaiting {
            waiting.append(item)
        }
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
        for item in queued { outbox.append(item) }
        wake?.yield()
    }

    /// Keep what was not sent yet for the next connection. Audio is dropped; words and answers wait.
    private func keepUnsent(including item: Outbound?) {
        var kept: [Outbound] = []
        func keep(_ one: Outbound) {
            if one.response {
                // A response.create that never reached the wire is requested again once ready.
                requeueResponse()
            } else if one.reliable {
                kept.append(one)
            }
        }
        if let item { keep(item) }
        for one in outbox { keep(one) }
        outbox.removeAll()
        sending = nil
        guard !kept.isEmpty else { return }
        waiting = Array((kept + waiting).prefix(Self.maxWaiting))
    }

    private func requeueResponse() {
        if pendingResponses < Self.maxWaiting { pendingResponses += 1 }
    }

    private func requestResponse() {
        guard !closed else { return }
        if pendingResponses < Self.maxWaiting { pendingResponses += 1 }
        startNextResponseIfIdle()
    }

    private func startNextResponseIfIdle() {
        guard !closed, ready, socket != nil, !responseActive, pendingResponses > 0 else { return }
        pendingResponses -= 1
        responseActive = true
        clientResponsePending = true
        responseSentOnWire = false
        responseOnServer = false
        let id = "ask-" + UUID().uuidString
        asking = id
        append(Outbound(data: OpenAILiveWire.responseCreate(id: id), reliable: true, response: true))
    }

    // MARK: Stream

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
        lengthTimer?.cancel()
        lengthTimer = nil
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
        openAnswers.removeAll()
        responseAnswers.removeAll()
        sessionCalls.removeAll()
        pendingResponses = 0
        responseActive = false
        clientResponsePending = false
        responseSentOnWire = false
        responseOnServer = false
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
                    if item.response {
                        responseSentOnWire = true
                        if activeResponseId == nil { responseAnswers = openAnswers }
                    }
                    if let answer = item.answer { openAnswers.append(answer) }
                    if let role = item.historyRole, let text = item.historyText {
                        history.add(role: role, text: text)
                    }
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
        var request = URLRequest(url: Self.endpoint(url, model: model))
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: Life

    private func run() async {
        let first = await attempt()
        switch first {
        case .closed:
            return
        case .failed(let failure), .fatal(let failure):
            finish(with: PilotError.brain(sentence(for: failure)))
            return
        case .ended:
            if probeOnly {
                finish(with: nil)
                return
            }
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

    /// OpenAI has no resumption handle: every reconnect starts a fresh session and replays the recent words.
    private func reconnectCycle() async -> ReconnectResult {
        var last: Failure?
        var index = 0
        while index < backoff.count {
            if closed || Task.isCancelled { return .stopped }
            do { try await Task.sleep(for: backoff[index]) } catch { return .stopped }
            index += 1
            if closed || Task.isCancelled { return .stopped }
            let began = ContinuousClock.now
            let outcome = await attempt()
            switch outcome {
            case .closed:
                return .stopped
            case .fatal(let failure):
                return .gaveUp(failure)
            case .failed(let failure):
                if isFatal(failure) { return .gaveUp(failure) }
                last = failure
            case .ended(let failure, let planned):
                if planned {
                    // The planned end of a session is a normal reconnect, never a brief connection.
                    brief = 0
                } else {
                    brief = began.duration(to: .now) < .seconds(10) ? brief + 1 : 0
                }
                if brief > 2 {
                    return .gaveUp(failure ?? Failure(reason: "OpenAI keeps hanging up."))
                }
                return .reached
            }
        }
        return .gaveUp(last ?? Failure(reason: "OpenAI did not answer."))
    }

    private func attempt() async -> AttemptOutcome {
        guard !closed, !Task.isCancelled else { return .closed }
        ready = false
        setupTimedOut = false
        plannedEnd = false
        responseActive = false
        clientResponsePending = false
        responseSentOnWire = false
        responseOnServer = false
        responseInterrupted = false
        playingItemId = nil
        playedBytes = 0
        resampler.reset()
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
        let outcome = await serve(task)
        timer.cancel()
        setupTimer = nil
        lengthTimer?.cancel()
        lengthTimer = nil
        if socket === task { keepUnsent(including: sending) }
        orphanAnswers()
        orphanSentAnswers()
        if clientResponsePending {
            // A response we asked for was cut off by the lost connection; ask again once ready.
            if responseSentOnWire { requeueResponse() }
            clientResponsePending = false
        } else if responseActive, responseOnServer, !responseInterrupted, pendingResponses == 0 {
            // The server began this answer by itself; the new session must answer the owner again.
            requeueResponse()
        }
        responseActive = false
        responseSentOnWire = false
        responseOnServer = false
        stopPump()
        ready = false
        if !closed, !probeOnly { preserveUnfinishedHistory() }
        clearConnectionState()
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

    private func startLengthTimer(_ task: URLSessionWebSocketTask) {
        lengthTimer?.cancel()
        let span = sessionLength
        lengthTimer = Task {
            try? await Task.sleep(for: span)
            guard !Task.isCancelled else { return }
            await self.sessionExpired(task)
        }
    }

    private func sessionExpired(_ task: URLSessionWebSocketTask) async {
        guard !closed, socket === task else { return }
        plannedEnd = true
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func serve(_ task: URLSessionWebSocketTask) async -> AttemptOutcome {
        await withTaskGroup(of: AttemptOutcome.self) { group in
            group.addTask { await self.receiveLoop(task) }
            group.addTask { await self.pingLoop(task) }
            let first = await group.next() ?? .closed
            group.cancelAll()
            task.cancel(with: .normalClosure, reason: nil)
            return first
        }
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async -> AttemptOutcome {
        var gotReady = false
        var sentUpdate = false
        let setupData = OpenAILiveWire.sessionUpdate(instructions: instructions, tools: tools, voice: voice)
        while !closed && !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                if closed || Task.isCancelled || socket !== task { return .closed }
                let info = await failure(for: task, error: error)
                return gotReady ? .ended(info, planned: plannedEnd) : .failed(info)
            }
            if closed || Task.isCancelled || socket !== task { return .closed }
            let data: Data
            switch message {
            case .data(let raw): data = raw
            case .string(let words): data = Data(words.utf8)
            @unknown default: continue
            }
            let frames: [OpenAILiveWire.Frame]
            do {
                frames = try OpenAILiveWire.read(data)
            } catch {
                let info = Failure(reason: "OpenAI sent a message the voice could not read.")
                return gotReady ? .ended(info, planned: false) : .failed(info)
            }
            for frame in frames {
                if closed { return .closed }
                switch frame {
                case .sessionCreated:
                    if probeOnly {
                        if !gotReady {
                            gotReady = true
                            ready = true
                            setupTimer?.cancel()
                            setupTimer = nil
                            emit(.ready)
                        }
                    } else if !sentUpdate {
                        sentUpdate = true
                        do {
                            try await task.send(.string(String(decoding: setupData, as: UTF8.self)))
                        } catch {
                            if closed || Task.isCancelled || socket !== task { return .closed }
                            let info = await failure(for: task, error: error)
                            return gotReady ? .ended(info, planned: false) : .failed(info)
                        }
                        if closed || Task.isCancelled || socket !== task { return .closed }
                    }
                case .sessionUpdated:
                    if probeOnly { continue }
                    if !gotReady {
                        gotReady = true
                        ready = true
                        setupTimer?.cancel()
                        setupTimer = nil
                        startLengthTimer(task)
                        if hasConnected { replayRecentConversation() }
                        hasConnected = true
                        flushWaiting()
                        startNextResponseIfIdle()
                        emit(.ready)
                    }
                case .heardDelta(let itemId, let text):
                    heardItems[itemId, default: ""] += text
                    emit(includeTranscripts ? .transcript(itemId: itemId, piece: text, final: nil) : .heard(text))
                case .heardCompleted(let itemId, let transcript):
                    let accumulated = heardItems[itemId] ?? ""
                    heardItems[itemId] = nil
                    let remaining = Self.remaining(final: transcript, accumulated: accumulated)
                    if includeTranscripts {
                        emit(.transcript(itemId: itemId, piece: remaining, final: transcript))
                    } else if !remaining.isEmpty { emit(.heard(remaining)) }
                    let final = transcript.isEmpty ? accumulated : transcript
                    if !final.isEmpty { history.add(role: "user", text: final) }
                case .saidDelta(let itemId, let text):
                    noteSaidItem(itemId)
                    saidItems[itemId, default: ""] += text
                    if !responseInterrupted {
                        emit(.said(text))
                    }
                    markResponseActive()
                case .saidDone(let itemId, let transcript):
                    noteSaidItem(itemId)
                    let accumulated = saidItems[itemId] ?? ""
                    let remaining = Self.remaining(final: transcript, accumulated: accumulated)
                    if !responseInterrupted, !remaining.isEmpty {
                        emit(.said(remaining))
                    }
                    saidItems[itemId] = transcript.isEmpty ? accumulated : transcript
                    markResponseActive()
                case .audioDelta(let itemId, let pcm):
                    markResponseActive()
                    if responseInterrupted { continue }
                    if playingItemId != itemId {
                        playingItemId = itemId
                        playedBytes = 0
                    }
                    playedBytes += pcm.count
                    let now = ContinuousClock.now
                    soundEnds = max(now, soundEnds ?? now) + .milliseconds(Self.milliseconds(pcm.count))
                    emit(.sound(pcm))
                case .itemAdded:
                    markResponseActive()
                case .speechStarted:
                    let left = soundEnds.map { ContinuousClock.now.duration(to: $0) } ?? .zero
                    if !responseInterrupted, responseOnServer || left > .zero {
                        responseInterrupted = responseActive
                        emit(.interrupted)
                        // Tell OpenAI how much was really heard, so it does not believe the rest was said too.
                        // Without a sound or its item id nothing is known, and nothing is cut.
                        if let item = playingItemId, !item.isEmpty, playedBytes > 0 {
                            let unheard = max(0, Int(left / .milliseconds(1)))
                            let endMs = max(0, Self.milliseconds(playedBytes) - unheard)
                            reliable(OpenAILiveWire.truncate(itemId: item, audioEndMs: endMs))
                        }
                        playingItemId = nil
                        playedBytes = 0
                        soundEnds = nil
                    }
                case .functionCall(let call, let responseId):
                    markResponseActive()
                    holdCall(call, responseId: responseId)
                case .responseCreated(let id):
                    markResponseActive()
                    // A new response means the one before it is over: its held calls must not run now.
                    activeResponseId = id.isEmpty ? nil : id
                    heldCalls.removeAll()
                    responseInterrupted = false
                    playingItemId = nil
                    playedBytes = 0
                    if !responseSentOnWire { responseAnswers = openAnswers }
                case .responseDone(let id, let status, let calls):
                    // A cancelled or cut-off response can hold half a call; only a finished response runs
                    // the calls held for it, together with those in its final list, each exactly once.
                    for call in calls where !call.callId.isEmpty { sessionCalls.insert(call.callId) }
                    let key = id.isEmpty ? (activeResponseId ?? "") : id
                    var held = heldCalls.removeValue(forKey: key) ?? []
                    if let orphan = heldCalls.removeValue(forKey: "") { held += orphan }
                    heldCalls.removeAll()
                    activeResponseId = nil
                    // The owner can cut in while a call is being written, before any sound.
                    if status == "completed", !responseInterrupted {
                        for call in held + calls where !calledIds.contains(call.callId) {
                            emitCall(call)
                        }
                    }
                    recordAssistantHistory()
                    if status == "completed" {
                        let done = Set(responseAnswers.map(\.id))
                        openAnswers.removeAll { done.contains($0.id) }
                    }
                    responseAnswers.removeAll()
                    responseActive = false
                    clientResponsePending = false
                    responseSentOnWire = false
                    responseOnServer = false
                    responseInterrupted = false
                    emit(.turnDone)
                    startNextResponseIfIdle()
                case .serverError(let code, let type, let message, let about):
                    let info = Failure(reason: message, errorCode: code, errorType: type)
                    guard gotReady, !isFatal(info) else { return .fatal(info) }
                    // Most errors are about one message, and the talk goes on.
                    if let about, about == asking { refused(code: code) }
                }
            }
            if plannedEnd, gotReady { return .ended(nil, planned: true) }
        }
        return .closed
    }

    /// OpenAI turned one message down. If that was our request for an answer, it must not block the next one.
    private func refused(code: String?) {
        asking = nil
        clientResponsePending = false
        responseSentOnWire = false
        responseAnswers.removeAll()
        if code == "conversation_already_has_active_response" {
            // The person spoke at the same moment. Ask again when that answer is done.
            responseActive = true
            responseOnServer = true
            requeueResponse()
        } else {
            responseActive = false
        }
    }

    /// How long this much 24 kHz, 16-bit, one-channel sound is.
    private static func milliseconds(_ bytes: Int) -> Int { bytes * 1000 / (PCMResampler.outputRate * 2) }

    private func markResponseActive() {
        responseActive = true
        responseOnServer = true
    }

    private func noteSaidItem(_ itemId: String) {
        if !saidOrder.contains(itemId) { saidOrder.append(itemId) }
    }

    private func holdCall(_ call: OpenAILiveWire.Call, responseId: String) {
        if !call.callId.isEmpty { sessionCalls.insert(call.callId) }
        let key = responseId.isEmpty ? (activeResponseId ?? "") : responseId
        // A late call from another response must never run with the one that is active now.
        if let active = activeResponseId, !active.isEmpty, !key.isEmpty, active != key { return }
        heldCalls[key, default: []].append(call)
    }

    private func emitCall(_ call: OpenAILiveWire.Call) {
        guard !calledIds.contains(call.callId) else { return }
        calledIds.insert(call.callId)
        if !call.callId.isEmpty { sessionCalls.insert(call.callId) }
        emit(.call(id: call.callId, name: call.name, arguments: OpenAILiveWire.arguments(call.arguments)))
    }

    private func recordAssistantHistory() {
        for id in saidOrder {
            guard let text = saidItems[id], !text.isEmpty else { continue }
            history.add(role: "assistant", text: text)
        }
        saidItems.removeAll()
        saidOrder.removeAll()
    }

    /// Still an answer: until a completed response covers it, a second lost connection does not lose it either.
    private static func report(of answer: Answer) -> Outbound {
        Outbound(data: OpenAILiveWire.message(reportText(name: answer.name, result: answer.result)), reliable: true, answer: answer)
    }

    /// Unsent answers from the lost session become reports for the next one, which never made those calls.
    private func orphanAnswers() {
        for index in waiting.indices {
            guard let answer = waiting[index].answer else { continue }
            waiting[index] = Self.report(of: answer)
        }
    }

    /// Answers that went out on the lost session but had no completed response after them also become
    /// reports for the new session, once each and in order, before anything queued meanwhile.
    private func orphanSentAnswers() {
        let reports = openAnswers.map(Self.report(of:))
        openAnswers.removeAll()
        responseAnswers.removeAll()
        guard !reports.isEmpty else { return }
        waiting = Array((reports + waiting).prefix(Self.maxWaiting))
    }

    private func preserveUnfinishedHistory() {
        recordAssistantHistory()
        for (_, text) in heardItems where !text.isEmpty {
            history.add(role: "user", text: text)
        }
        heardItems.removeAll()
    }

    private func clearConnectionState() {
        responseInterrupted = false
        playingItemId = nil
        playedBytes = 0
        openAnswers.removeAll()
        responseAnswers.removeAll()
        heardItems.removeAll()
        saidItems.removeAll()
        saidOrder.removeAll()
        calledIds.removeAll()
        sessionCalls.removeAll()
        heldCalls.removeAll()
        activeResponseId = nil
    }

    private func replayRecentConversation() {
        for entry in history.recent() {
            reliable(OpenAILiveWire.message(entry.text, role: entry.role))
        }
    }

    /// What still has to be sent after a final transcript. When the final text corrects what
    /// came before, the whole final text is sent again so a refusal can win in the reader.
    static func remaining(final: String, accumulated: String) -> String {
        if accumulated.isEmpty { return final }
        if final.hasPrefix(accumulated) { return String(final.dropFirst(accumulated.count)) }
        // Only commas or capitals differ: these words were sent already.
        func plain(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        if plain(final) == plain(accumulated) { return "" }
        return " " + final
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
                return ready ? .ended(info, planned: plannedEnd) : .failed(info)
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

    // MARK: Errors

    private func failure(for task: URLSessionWebSocketTask, error: Error?) async -> Failure {
        if setupTimedOut {
            return Failure(reason: "OpenAI did not finish setup within 15 seconds.")
        }
        var status = delegate.refusal(for: task)
        var close = delegate.close(for: task)
        if status == nil && close == nil && !closed && !Task.isCancelled && !isOffline(error) {
            // The close frame and the receive error can arrive on different queues; give the reason a moment.
            for _ in 0..<10 where !closed && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                status = delegate.refusal(for: task)
                close = delegate.close(for: task)
                if status != nil || close != nil { break }
            }
        }
        var reason = close?.reason.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if reason.isEmpty, let close { reason = "OpenAI closed the connection (\(close.code))." }
        if reason.isEmpty, let error { reason = error.localizedDescription }
        if reason.isEmpty { reason = "OpenAI closed the connection." }
        reason = redact(reason)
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

    private func redact(_ text: String) -> String {
        guard !key.isEmpty else { return text }
        return text.replacingOccurrences(of: key, with: "")
    }

    private func isFatal(_ failure: Failure) -> Bool {
        let all = redact(failure.reason + " " + (failure.errorCode ?? "") + " " + (failure.errorType ?? "")).lowercased()
        if all.contains("quota") || all.contains("billing") || all.contains("credit") { return true }
        if failure.status == 404 || all.contains("model_not_found") { return true }
        if all.contains("api key") || all.contains("api_key") || all.contains("api-key") || all.contains("invalid_api_key") || all.contains("authentication") || all.contains("unauthorized") { return true }
        if let status = failure.status, [400, 401, 402, 403].contains(status) { return true }
        if failure.status == 429 || all.contains("rate_limit") || all.contains("rate limit") { return true }
        return false
    }

    /// Short plain sentences a person can act on. Never contains the key.
    private func sentence(for failure: Failure) -> String {
        let reason = redact(failure.reason)
        let lower = (reason + " " + (failure.errorCode ?? "") + " " + (failure.errorType ?? "")).lowercased()
        if lower.contains("insufficient_quota") || lower.contains("insufficient quota") || lower.contains("quota") || lower.contains("billing") || lower.contains("credit") || failure.status == 402 {
            return "Your OpenAI account has no credit left."
        }
        let modelProblem = lower.contains("model_not_found") || lower.contains("model not found")
            || (lower.contains("model") && (lower.contains("does not exist") || lower.contains("not found") || lower.contains("not allowed")
                || lower.contains("not have access") || lower.contains("don't have access") || lower.contains("does not have access")
                || lower.contains("unsupported") || lower.contains("not available")))
        if failure.status == 404 || modelProblem {
            return "OpenAI does not offer that model to this key."
        }
        let namesKey = lower.contains("api key") || lower.contains("api_key") || lower.contains("api-key")
            || lower.contains("invalid_api_key") || lower.contains("incorrect api key") || lower.contains("authentication") || lower.contains("unauthorized")
        if namesKey || (failure.status.map { [400, 401, 403].contains($0) } ?? false) {
            return "OpenAI does not accept the key."
        }
        if failure.status == 429 || lower.contains("rate_limit") || lower.contains("rate limit") || lower.contains("too many requests") {
            return "OpenAI's limit is reached for the moment. Try again in a minute."
        }
        if let status = failure.status, (500...599).contains(status) {
            return "OpenAI has a problem right now. Try again in a minute."
        }
        if failure.noConnection {
            return "I can't reach OpenAI right now. Check your internet."
        }
        var cleaned = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { cleaned = "OpenAI closed the connection." }
        return "The voice connection ended: \(String(cleaned.prefix(160)))"
    }
}

extension OpenAILiveTalk: LiveLine {}
