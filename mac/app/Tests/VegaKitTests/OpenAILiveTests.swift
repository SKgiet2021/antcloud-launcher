import Foundation
import Network
import Testing
@testable import VegaKit

private func oaiParse(_ text: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
}

private actor OAIEventLog {
    private(set) var events: [LiveEvent] = []
    private(set) var done = false
    private(set) var failure: String?

    func add(_ event: LiveEvent) { events.append(event) }

    func finish(_ error: (any Error)?) {
        if let error {
            failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        done = true
    }

    func until(_ predicate: @Sendable ([LiveEvent]) -> Bool, timeout: Duration = .seconds(5)) async throws -> [LiveEvent] {
        let start = ContinuousClock.now
        while true {
            if predicate(events) { return events }
            if done { throw PilotError.cant(failure ?? "The voice stream ended early.") }
            if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private func oaiCollect(_ stream: AsyncThrowingStream<LiveEvent, any Error>, into log: OAIEventLog) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream { await log.add(event) }
            await log.finish(nil)
        } catch {
            await log.finish(error)
        }
    }
}

private func oaiPoll(timeout: Duration = .seconds(5), _ check: @Sendable () -> Bool) async throws {
    let start = ContinuousClock.now
    while !check() {
        if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private func oaiWaitDone(_ log: OAIEventLog, timeout: Duration = .seconds(5)) async throws {
    let start = ContinuousClock.now
    while !(await log.done) {
        if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// A tiny WebSocket server on 127.0.0.1 that lets a test script each connection.
private final class OAIFakeServer: @unchecked Sendable {
    struct Message: Sendable {
        let connection: Int
        let text: String
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-openai-test-server")
    private var listener: NWListener?
    private var connections: [Int: NWConnection] = [:]
    private var nextConnection = 0
    private var port: UInt16?
    private var startFailure: String?
    private var _messages: [Message] = []
    private var _headers: [[(name: String, value: String)]] = []

    func start() async throws -> UInt16 {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(queue) { [weak self] _, headers in
            self?.lock.withLock { self?._headers.append(headers) }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let listener = try NWListener(using: params, on: .any)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let value = listener.port?.rawValue { lock.withLock { port = value } }
            case .failed(let error):
                lock.withLock { startFailure = String(describing: error) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(5) {
            if let value = lock.withLock({ port }) { return value }
            if let why = lock.withLock({ startFailure }) { throw PilotError.cant("Test server failed: \(why)") }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PilotError.cant("The test server did not start.")
    }

    private func accept(_ connection: NWConnection) {
        let index = lock.withLock { () -> Int in
            let index = nextConnection
            nextConnection += 1
            connections[index] = connection
            return index
        }
        connection.start(queue: queue)
        receive(connection, index: index)
    }

    private func receive(_ connection: NWConnection, index: Int) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if meta?.opcode == .text || meta?.opcode == .binary {
                    let text = String(decoding: data, as: UTF8.self)
                    lock.withLock { _messages.append(Message(connection: index, text: text)) }
                }
            }
            if error == nil { receive(connection, index: index) }
        }
    }

    func send(_ text: String, to connection: Int = 0) {
        let socket = lock.withLock { connections[connection] }
        guard let socket else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "oai-message", metadata: [meta])
        socket.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    func drop(_ connection: Int) {
        lock.withLock { connections[connection] }?.cancel()
    }

    func messages(on connection: Int? = nil) -> [Message] {
        lock.withLock { connection.map { wanted in _messages.filter { $0.connection == wanted } } ?? _messages }
    }

    func connectionCount() -> Int { lock.withLock { nextConnection } }

    func header(_ name: String, on connection: Int) -> String? {
        guard let set = lock.withLock({ connection < _headers.count ? _headers[connection] : nil }) else { return nil }
        return set.first { $0.name.lowercased() == name.lowercased() }?.value
    }

    func headers(on connection: Int) -> [(name: String, value: String)] {
        lock.withLock { connection < _headers.count ? _headers[connection] : [] }
    }

    func stop() {
        let closing = lock.withLock { () -> [NWConnection] in
            listener?.cancel()
            listener = nil
            let all = Array(connections.values)
            connections.removeAll()
            return all
        }
        for socket in closing { socket.cancel() }
    }
}

/// Answers a WebSocket handshake with a plain HTTP error, the way OpenAI does for a bad key or model.
private final class OAIRawHTTPServer: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-openai-http-server")
    private let status: Int
    private var listener: NWListener?
    private var port: UInt16?
    private var startFailure: String?

    init(status: Int) { self.status = status }

    func start() async throws -> UInt16 {
        let params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        let listener = try NWListener(using: params, on: .any)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let value = listener.port?.rawValue { lock.withLock { port = value } }
            case .failed(let error):
                lock.withLock { startFailure = String(describing: error) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: queue)
            let reply = Data("HTTP/1.1 \(status) Refused\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
        }
        listener.start(queue: queue)
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(5) {
            if let value = lock.withLock({ port }) { return value }
            if let why = lock.withLock({ startFailure }) { throw PilotError.cant("Test server failed: \(why)") }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PilotError.cant("The test server did not start.")
    }

    func stop() {
        lock.withLock {
            listener?.cancel()
            listener = nil
        }
    }
}

private func oaiWaitConnected(_ server: OAIFakeServer, _ connection: Int = 0, header: String = "Authorization") async throws {
    try await oaiPoll {
        server.connectionCount() > connection && server.header(header, on: connection) != nil
    }
}

/// Opens a fresh session on the given connection and waits for it to be ready.
private func oaiReadyOn(_ server: OAIFakeServer, _ log: OAIEventLog, connection: Int) async throws {
    try await oaiWaitConnected(server, connection)
    server.send(#"{"type":"session.created","session":{}}"#, to: connection)
    try await oaiPoll { server.messages(on: connection).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#, to: connection)
    _ = try await log.until { $0.filter { $0 == .ready }.count == connection + 1 }
}

/// Starts a talk against a local server and opens the session up to ready.
private func oaiReady(
    key: String = "key-stays-in-the-header",
    tools: [LiveTool] = [],
    model: String = OpenAILiveTalk.model,
    voice: String = OpenAILiveTalk.voice,
    backoff: [Duration] = [.milliseconds(2), .milliseconds(2)],
    sessionLength: Duration = .seconds(60)
) async throws -> (OAIFakeServer, OpenAILiveTalk, OAIEventLog, Task<Void, Never>, URL) {
    let server = OAIFakeServer()
    let port = try await server.start()
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: key, instructions: "Be the voice.", tools: tools, model: model, voice: voice,
        url: url, backoff: backoff, sessionLength: sessionLength
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    try await oaiWaitConnected(server)
    server.send(#"{"type":"session.created","session":{}}"#)
    try await oaiPoll { server.messages(on: 0).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#)
    _ = try await log.until { $0.contains(.ready) }
    return (server, talk, log, reader, url)
}

private func oaiClose(_ talk: OpenAILiveTalk, _ log: OAIEventLog, _ reader: Task<Void, Never>) async throws {
    reader.cancel()
    await talk.close()
    try await oaiWaitDone(log)
}

// MARK: Wire

@Test @MainActor func openAIWireSessionUpdateCarriesDoOnPcEffortAsOptional() throws {
    let root = try #require(oaiParse(String(decoding: OpenAILiveWire.sessionUpdate(instructions: "Be brief.", tools: Conversation.tools(web: true), voice: "marin"), as: UTF8.self)))
    let session = try #require(root["session"] as? [String: Any])
    let tools = try #require(session["tools"] as? [[String: Any]])
    let declaration = try #require(tools.first)
    #expect(declaration["name"] as? String == "do_on_pc")
    let parameters = try #require(declaration["parameters"] as? [String: Any])
    #expect(parameters["required"] as? [String] == ["task", "sure"])
    let properties = try #require(parameters["properties"] as? [String: Any])
    #expect(properties.keys.sorted() == ["effort", "sure", "task"])
    let effort = try #require(properties["effort"] as? [String: Any])
    #expect(effort["type"] as? String == "string")
    let words = try #require(effort["description"] as? String)
    #expect(words.contains("\"quick\"") && words.contains("\"normal\"") && words.contains("\"deep\""))
    #expect(words.contains("careful") && words.contains("never mention it"))
}

@Test func openAIWireSessionUpdateAndClientMessages() throws {
    let tool = LiveTool(name: "open_app", description: "Open an app on the PC.", parameters: [("task", "What to open.")])
    let root = try #require(oaiParse(String(decoding: OpenAILiveWire.sessionUpdate(instructions: "Be brief.", tools: [tool], voice: "marin"), as: UTF8.self)))
    #expect(root["type"] as? String == "session.update")
    let session = try #require(root["session"] as? [String: Any])
    #expect(session["type"] as? String == "realtime")
    #expect(session["instructions"] as? String == "Be brief.")
    #expect(session["output_modalities"] as? [String] == ["audio"])
    #expect(session["tool_choice"] as? String == "auto")

    let audio = try #require(session["audio"] as? [String: Any])
    let input = try #require(audio["input"] as? [String: Any])
    let inputFormat = try #require(input["format"] as? [String: Any])
    #expect(inputFormat["type"] as? String == "audio/pcm")
    #expect(inputFormat["rate"] as? Int == 24000)
    let transcription = try #require(input["transcription"] as? [String: Any])
    #expect(transcription["model"] as? String == "gpt-live-transcribe")
    let turn = try #require(input["turn_detection"] as? [String: Any])
    #expect(turn["type"] as? String == "semantic_vad")
    #expect(turn["create_response"] as? Bool == true)
    #expect(turn["interrupt_response"] as? Bool == true)
    let output = try #require(audio["output"] as? [String: Any])
    let outputFormat = try #require(output["format"] as? [String: Any])
    #expect(outputFormat["type"] as? String == "audio/pcm")
    #expect(outputFormat["rate"] as? Int == 24000)
    #expect(output["voice"] as? String == "marin")

    let tools = try #require(session["tools"] as? [[String: Any]])
    let declaration = try #require(tools.first)
    #expect(tools.count == 1)
    #expect(declaration["type"] as? String == "function")
    #expect(declaration["name"] as? String == "open_app")
    #expect(declaration["description"] as? String == "Open an app on the PC.")
    let parameters = try #require(declaration["parameters"] as? [String: Any])
    #expect(parameters["type"] as? String == "object")
    #expect(parameters["required"] as? [String] == ["task"])
    let task = try #require((parameters["properties"] as? [String: Any])?["task"] as? [String: Any])
    #expect(task["type"] as? String == "string")
    #expect(task["description"] as? String == "What to open.")
    let wireText = String(decoding: OpenAILiveWire.sessionUpdate(instructions: "", tools: [], voice: "marin"), as: UTF8.self)
    #expect(!wireText.contains("OpenAI-Beta"))

    let pcm = Data([0, 1, 2, 3, 250])
    let audioFrame = try #require(oaiParse(String(decoding: OpenAILiveWire.appendAudio(pcm), as: UTF8.self)))
    #expect(audioFrame["type"] as? String == "input_audio_buffer.append")
    #expect(audioFrame["audio"] as? String == pcm.base64EncodedString())

    let user = try #require(oaiParse(String(decoding: OpenAILiveWire.message("hello there"), as: UTF8.self)))
    #expect(user["type"] as? String == "conversation.item.create")
    let userItem = try #require(user["item"] as? [String: Any])
    #expect(userItem["type"] as? String == "message")
    #expect(userItem["role"] as? String == "user")
    let userPart = try #require((userItem["content"] as? [[String: Any]])?.first)
    #expect(userPart["type"] as? String == "input_text")
    #expect(userPart["text"] as? String == "hello there")

    let assistant = try #require(oaiParse(String(decoding: OpenAILiveWire.message("I said", role: "assistant"), as: UTF8.self)))
    let assistantPart = try #require(((assistant["item"] as? [String: Any])?["content"] as? [[String: Any]])?.first)
    #expect(assistantPart["type"] as? String == "output_text")

    let answer = try #require(oaiParse(String(decoding: OpenAILiveWire.functionCallOutput(callId: "c1", output: "Opened Steam."), as: UTF8.self)))
    #expect(answer["type"] as? String == "conversation.item.create")
    let answerItem = try #require(answer["item"] as? [String: Any])
    #expect(answerItem["type"] as? String == "function_call_output")
    #expect(answerItem["call_id"] as? String == "c1")
    #expect(answerItem["output"] as? String == "Opened Steam.")

    #expect(oaiParse(String(decoding: OpenAILiveWire.responseCreate(id: "ask-1"), as: UTF8.self))?["type"] as? String == "response.create")
    #expect(oaiParse(String(decoding: OpenAILiveWire.responseCancel(), as: UTF8.self))?["type"] as? String == "response.cancel")
    let truncate = try #require(oaiParse(String(decoding: OpenAILiveWire.truncate(itemId: "item_1", audioEndMs: 1500), as: UTF8.self)))
    #expect(truncate["type"] as? String == "conversation.item.truncate")
    #expect(truncate["item_id"] as? String == "item_1")
    #expect(truncate["content_index"] as? Int == 0)
    #expect(truncate["audio_end_ms"] as? Int == 1500)

    #expect(OpenAILiveWire.arguments(#"{"task":"Steam","count":3,"flag":true,"nested":{"a":1},"nothing":null}"#)
        == ["task": "Steam", "count": "3", "flag": "true", "nested": "{\"a\":1}", "nothing": "null"])
    #expect(OpenAILiveWire.arguments("") == [:])
    #expect(OpenAILiveWire.arguments("not json") == [:])

    let base = URL(string: "wss://api.openai.com/v1/realtime")!
    #expect(OpenAILiveTalk.endpoint(base, model: "gpt-realtime-2.1").absoluteString == "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1")
    let withQuery = OpenAILiveTalk.endpoint(URL(string: "ws://127.0.0.1:9000/ws?x=1&model=old")!, model: "m")
    #expect(withQuery.absoluteString == "ws://127.0.0.1:9000/ws?x=1&model=m")
    #expect(OpenAILiveTalk.model == "gpt-realtime-2.1")
    #expect(OpenAILiveTalk.voice == "marin")
}

@Test func openAIWireReadsServerEvents() throws {
    func frames(_ json: String) throws -> [OpenAILiveWire.Frame] {
        try OpenAILiveWire.read(Data(json.utf8))
    }
    #expect(try frames(#"{"type":"session.created","session":{}}"#) == [.sessionCreated])
    #expect(try frames(#"{"type":"session.updated","session":{}}"#) == [.sessionUpdated])
    #expect(try frames(#"{"type":"input_audio_buffer.speech_started","item_id":"u1","audio_start_ms":0}"#) == [.speechStarted(itemId: "u1")])
    #expect(try frames(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"u1","delta":"Hel"}"#) == [.heardDelta(itemId: "u1", text: "Hel")])
    #expect(try frames(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"u1","transcript":"Hello"}"#) == [.heardCompleted(itemId: "u1", transcript: "Hello")])
    #expect(try frames(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"Hi"}"#) == [.saidDelta(itemId: "a1", text: "Hi")])
    #expect(try frames(#"{"type":"response.output_audio_transcript.done","item_id":"a1","transcript":"Hi there"}"#) == [.saidDone(itemId: "a1", transcript: "Hi there")])
    #expect(try frames(#"{"type":"response.output_audio.delta","item_id":"a1","delta":"AQIDBA=="}"#) == [.audioDelta(itemId: "a1", pcm: Data([1, 2, 3, 4]))])
    #expect(try frames(#"{"type":"response.output_audio.delta","item_id":"a1","delta":"not base64!!!"}"#) == [])
    #expect(try frames(#"{"type":"response.output_item.added","item":{"id":"a1","type":"message"}}"#) == [.itemAdded(itemId: "a1", type: "message")])
    #expect(try frames(#"{"type":"response.function_call_arguments.done","item_id":"fc1","call_id":"call_1","name":"open_app","arguments":"{\"task\":\"Steam\"}"}"#)
        == [.functionCall(.init(itemId: "fc1", callId: "call_1", name: "open_app", arguments: #"{"task":"Steam"}"#), responseId: "")])
    #expect(try frames(#"{"type":"response.function_call_arguments.done","response_id":"r1","item_id":"fc1","call_id":"call_1","name":"open_app","arguments":"{}"}"#)
        == [.functionCall(.init(itemId: "fc1", callId: "call_1", name: "open_app", arguments: "{}"), responseId: "r1")])
    #expect(try frames(#"{"type":"response.created","response":{"id":"r1"}}"#) == [.responseCreated(id: "r1")])
    let done = try frames(#"{"type":"response.done","response":{"id":"r1","status":"cancelled","output":[{"type":"function_call","id":"fc1","call_id":"call_1","name":"do_on_pc","arguments":"{}"}]}}"#)
    #expect(done == [.responseDone(id: "r1", status: "cancelled", calls: [.init(itemId: "fc1", callId: "call_1", name: "do_on_pc", arguments: "{}")])])
    #expect(try frames(#"{"type":"error","error":{"code":"insufficient_quota","type":"insufficient_quota","message":"no credit"}}"#)
        == [.serverError(code: "insufficient_quota", type: "insufficient_quota", message: "no credit", about: nil)])
    #expect(try frames(#"{"type":"unknown.event","x":1}"#) == [])
    #expect(try frames(#"{"no_type":true}"#) == [])
    for broken in ["{", "not json", "[1,2]", "{\"type\":"] {
        do {
            _ = try OpenAILiveWire.read(Data(broken.utf8))
            Issue.record("read accepted broken JSON: \(broken)")
        } catch {
            #expect(error is PilotError)
            let why = (error as? LocalizedError)?.errorDescription ?? ""
            #expect(why.contains("can't read"))
        }
    }
}

// MARK: Resampling

private func oaiSine(count: Int, frequency: Double, amplitude: Double = 0.8) -> Data {
    var data = Data(capacity: count * 2)
    for index in 0..<count {
        let value = sin(2 * .pi * frequency * Double(index) / 16000.0) * amplitude * 32767.0
        let sample = Int16(clamping: Int(value.rounded()))
        let raw = UInt16(bitPattern: sample)
        data.append(UInt8(truncatingIfNeeded: raw))
        data.append(UInt8(truncatingIfNeeded: raw >> 8))
    }
    return data
}

private func oaiSamples(_ data: Data) -> [Int16] {
    let bytes = [UInt8](data)
    var samples: [Int16] = []
    samples.reserveCapacity(bytes.count / 2)
    var index = 0
    while index + 1 < bytes.count {
        samples.append(Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8))
        index += 2
    }
    return samples
}

@Test func resamplerLengthKeepsFrequencyAndJoinsPieces() throws {
    let input = oaiSine(count: 16000, frequency: 1000)
    var whole = PCMResampler()
    let output = whole.resample(input)
    let samples = oaiSamples(output)
    #expect(samples.count == 24000)
    #expect(output.count == 48000)
    #expect(samples.contains { abs(Int($0)) > 10000 })

    // A 1000 Hz tone crosses zero about 2000 times a second.
    var crossings = 0
    for index in 1..<samples.count {
        if (samples[index - 1] < 0) != (samples[index] < 0) { crossings += 1 }
    }
    #expect(abs(crossings - 2000) <= 20)

    // No click: adjacent output samples stay close for a 1 kHz sine at this amplitude.
    var largestStep = 0
    for index in 1..<samples.count {
        largestStep = max(largestStep, abs(Int(samples[index]) - Int(samples[index - 1])))
    }
    #expect(largestStep < 10000)

    // Split the same audio at odd byte lengths (including between a sample's two bytes): same output, no jump.
    var pieces = PCMResampler()
    var streamed = Data()
    let bytes = [UInt8](input)
    var offset = 0
    let lengths = [7, 1, 101, 513, 1600, 3, 997]
    var which = 0
    while offset < bytes.count {
        let take = min(lengths[which % lengths.count], bytes.count - offset)
        streamed.append(pieces.resample(Data(bytes[offset..<(offset + take)])))
        offset += take
        which += 1
    }
    #expect(streamed == output)
}

@Test func historyReplayKeepsLastTwentyAndSixThousandCharacters() {
    var short = OpenAIConversationHistory()
    for index in 0..<30 { short.add(role: index % 2 == 0 ? "user" : "assistant", text: "turn \(index)") }
    let recent = short.recent()
    #expect(recent.count == 20)
    #expect(recent.first?.text == "turn 10")
    #expect(recent.last?.text == "turn 29")

    var long = OpenAIConversationHistory()
    for index in 0..<10 { long.add(role: "user", text: String(repeating: String(index % 10), count: 1000)) }
    let fit = long.recent()
    #expect(fit.map(\.text).joined().count <= 6000)
    #expect(fit.last?.text == String(repeating: "9", count: 1000))
    #expect(fit.count == 6)

    var huge = OpenAIConversationHistory()
    huge.add(role: "user", text: String(repeating: "x", count: 7000))
    #expect(huge.recent().map(\.text).joined().count == 6000)
    #expect(huge.recent().first?.text == String(repeating: "x", count: 6000))
}

// MARK: Session and events

@Test func openAISessionSendsHeadersSetupAndMapsEvents() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let key = "sk-test-secret-never-shared"
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let tool = LiveTool(name: "open_app", description: "Open an app.", parameters: [("task", "Which app.")])
    let talk = try OpenAILiveTalk(key: key, instructions: "Be the voice.", tools: [tool], url: url, backoff: [.milliseconds(2), .milliseconds(2)])
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }

    try await oaiPoll { server.header("Authorization", on: 0) == "Bearer \(key)" }
    #expect(server.header("Authorization", on: 0) == "Bearer \(key)")
    #expect(!url.absoluteString.contains(key))
    #expect(server.header("OpenAI-Beta", on: 0) == nil)
    for (name, value) in server.headers(on: 0) {
        #expect(!value.contains(key) || name.lowercased() == "authorization")
    }

    // Nothing may be sent until session.created, even when the caller speaks early.
    await talk.send(sound: Data([1, 2, 3, 4]))
    await talk.tell("words before ready")
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).isEmpty)

    server.send(#"{"type":"session.created","session":{}}"#, to: 0)
    try await oaiPoll { server.messages(on: 0).count == 1 }
    let setup = try #require(oaiParse(server.messages(on: 0)[0].text))
    #expect(setup["type"] as? String == "session.update")
    let session = try #require(setup["session"] as? [String: Any])
    #expect(session["type"] as? String == "realtime")
    #expect(session["instructions"] as? String == "Be the voice.")
    #expect((session["audio"] as? [String: Any])?["output"].flatMap { ($0 as? [String: Any])?["voice"] as? String } == "marin")
    #expect(((session["tools"] as? [[String: Any]])?.first)?["name"] as? String == "open_app")

    // Still nothing else until session.updated.
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).count == 1)

    server.send(#"{"type":"session.updated","session":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    try await oaiPoll { server.messages(on: 0).count == 3 }
    let queued = server.messages(on: 0).map(\.text)
    let queuedMessage = try #require(oaiParse(queued[1]))
    #expect(queuedMessage["type"] as? String == "conversation.item.create")
    #expect(((queuedMessage["item"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String == "words before ready")
    #expect(oaiParse(queued[2])?["type"] as? String == "response.create")
    #expect(!queued.contains { oaiParse($0)?["type"] as? String == "input_audio_buffer.append" })

    server.send(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"u1","delta":"Hel"}"#, to: 0)
    server.send(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"u1","delta":"lo"}"#, to: 0)
    server.send(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"u1","transcript":"Hello"}"#, to: 0)
    server.send(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"u2","transcript":"Whole"}"#, to: 0)
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#, to: 0)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"Hi"}"#, to: 0)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":" there"}"#, to: 0)
    server.send(#"{"type":"response.output_audio.delta","item_id":"a1","delta":"AQIDBA=="}"#, to: 0)
    server.send(#"{"type":"response.output_audio.delta","item_id":"a1","delta":"BQY="}"#, to: 0)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#, to: 0)
    _ = try await log.until { events in
        events.contains(.turnDone) && events.contains(.sound(Data([1, 2, 3, 4]))) && events.contains(.sound(Data([5, 6])))
    }
    let events = await log.events
    #expect(events.prefix(9) == [.ready, .heard("Hel"), .heard("lo"), .heard("Whole"), .said("Hi"), .said(" there"), .sound(Data([1, 2, 3, 4])), .sound(Data([5, 6])), .turnDone])
    #expect(events.filter { $0 == .heard("Hello") }.isEmpty)

    // Microphone audio is resampled to 24 kHz and sent as base64 PCM.
    let mic = oaiSine(count: 160, frequency: 500)
    var checker = PCMResampler()
    let expected = checker.resample(mic)
    await talk.send(sound: mic)
    try await oaiPoll {
        server.messages(on: 0).contains { oaiParse($0.text)?["type"] as? String == "input_audio_buffer.append" }
    }
    let sentAudio = try #require(server.messages(on: 0).compactMap { oaiParse($0.text) }.first { $0["type"] as? String == "input_audio_buffer.append" })
    #expect(sentAudio["audio"] as? String == expected.base64EncodedString())

    await talk.close()
    try await oaiWaitDone(log)
    try await Task.sleep(for: .milliseconds(25))
    #expect(await log.failure == nil)
    #expect(server.connectionCount() == 1)
}

@Test func openAIInterruptionTruncatesPlayedAudio() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    let pcm = Data(repeating: 7, count: 4800) // 100 ms at 24 kHz, 16-bit mono
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.output_item.added","item":{"id":"item_1","type":"message"}}"#)
    server.send(#"{"type":"response.output_audio.delta","item_id":"item_1","delta":"\#(pcm.base64EncodedString())"}"#)
    _ = try await log.until { $0.contains(.sound(pcm)) }

    // Speech while the answer is being spoken hushes it and truncates at what was handed to the app.
    server.send(#"{"type":"input_audio_buffer.speech_started","item_id":"u1"}"#)
    _ = try await log.until { $0.contains(.interrupted) }
    try await oaiPoll {
        server.messages(on: 0).contains { oaiParse($0.text)?["type"] as? String == "conversation.item.truncate" }
    }
    let truncate = try #require(server.messages(on: 0).compactMap { oaiParse($0.text) }.first { $0["type"] as? String == "conversation.item.truncate" })
    #expect(truncate["item_id"] as? String == "item_1")
    #expect(truncate["content_index"] as? Int == 0)
    // Only what was really heard so far, which is less than the whole piece.
    #expect(try #require(truncate["audio_end_ms"] as? Int) < 100)
    let truncateCount = server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "conversation.item.truncate" }.count
    #expect(truncateCount == 1)

    // Speech while idle asks for nothing.
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"cancelled","output":[]}}"#)
    _ = try await log.until { $0.contains(.turnDone) }
    server.send(#"{"type":"input_audio_buffer.speech_started","item_id":"u2"}"#)
    try await Task.sleep(for: .milliseconds(25))
    #expect(await log.events.filter { $0 == .interrupted }.count == 1)

    // Audio without an item id: the played length is unknown, so no truncate is sent.
    server.send(#"{"type":"response.created","response":{"id":"r2"}}"#)
    server.send(#"{"type":"response.output_audio.delta","item_id":"","delta":"\#(Data(repeating: 1, count: 480).base64EncodedString())"}"#)
    _ = try await log.until { $0.filter { $0 == .interrupted }.count == 2 || $0.contains(.sound(Data(repeating: 1, count: 480))) }
    server.send(#"{"type":"input_audio_buffer.speech_started","item_id":"u3"}"#)
    _ = try await log.until { $0.filter { $0 == .interrupted }.count == 2 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "conversation.item.truncate" }.count == 1)

    // Only words had been said so far: still interrupted, still no truncate because no audio was played.
    server.send(#"{"type":"response.done","response":{"id":"r2","status":"completed","output":[]}}"#)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 2 }
    server.send(#"{"type":"response.created","response":{"id":"r3"}}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a3","delta":"Words"}"#)
    _ = try await log.until { $0.contains(.said("Words")) }
    server.send(#"{"type":"input_audio_buffer.speech_started","item_id":"u4"}"#)
    _ = try await log.until { $0.filter { $0 == .interrupted }.count == 3 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "conversation.item.truncate" }.count == 1)

    try await oaiClose(talk, log, reader)
}

@Test func openAISpeechStopsAnAnswerThatIsStillPlaying() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    // Two seconds of sound arrive at once, and OpenAI is done long before they are played.
    let pcm = Data(repeating: 7, count: 96000)
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.output_audio.delta","item_id":"item_1","delta":"\#(pcm.base64EncodedString())"}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#)
    _ = try await log.until { $0.contains(.turnDone) }
    server.send(#"{"type":"input_audio_buffer.speech_started","item_id":"u1"}"#)
    _ = try await log.until { $0.contains(.interrupted) }
    try await oaiPoll { server.messages(on: 0).contains { oaiParse($0.text)?["type"] as? String == "conversation.item.truncate" } }
    let cut = try #require(server.messages(on: 0).compactMap { oaiParse($0.text) }.first { $0["type"] as? String == "conversation.item.truncate" })
    #expect(try #require(cut["audio_end_ms"] as? Int) < 1500)

    // The next answer is heard again.
    server.send(#"{"type":"response.created","response":{"id":"r2"}}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a2","delta":"Next"}"#)
    _ = try await log.until { $0.contains(.said("Next")) }
    try await oaiClose(talk, log, reader)
}

@Test func openAISmallErrorsDoNotEndTheTalk() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }
    @Sendable func asked() -> Int { server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count }

    /// The name we gave to the request for an answer.
    func name(_ number: Int) -> String {
        server.messages(on: 0).compactMap { oaiParse($0.text) }.filter { $0["type"] as? String == "response.create" }[number - 1]["event_id"] as? String ?? ""
    }

    server.send(#"{"type":"error","error":{"type":"invalid_request_error","code":"response_cancel_not_active","message":"Cancellation failed: no active response found"}}"#)
    await talk.tell("Hello")
    try await oaiPoll { asked() == 1 }
    // The person spoke at the same moment, so OpenAI is already answering: ask again afterwards.
    server.send(#"{"type":"error","error":{"type":"invalid_request_error","event_id":"\#(name(1))","code":"conversation_already_has_active_response","message":"Conversation already has an active response"}}"#)
    try await Task.sleep(for: .milliseconds(30))
    #expect(asked() == 1)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#)
    try await oaiPoll { asked() == 2 }
    // Any other refusal must not block the next request.
    server.send(#"{"type":"error","error":{"type":"invalid_request_error","event_id":"\#(name(2))","code":"invalid_value","message":"Invalid value"}}"#)
    try await Task.sleep(for: .milliseconds(30))
    await talk.tell("Still there?")
    try await oaiPoll { asked() == 3 }
    #expect(await !log.events.contains(.reconnecting))
    try await oaiClose(talk, log, reader)
}

@Test func openAIToolCallAndAnswer() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"On it"}"#)
    _ = try await log.until { $0.contains(.said("On it")) }
    server.send(#"{"type":"response.function_call_arguments.done","item_id":"fc1","call_id":"call_1","name":"do_on_pc","arguments":"{\"task\":\"Open Steam\",\"count\":2,\"flag\":true,\"nested\":{\"a\":1},\"nothing\":null}"}"#)
    // The call is held until its response finishes, but its answer can go out already.
    try await Task.sleep(for: .milliseconds(25))
    #expect(await log.events.filter { if case .call = $0 { true } else { false } }.isEmpty)
    await talk.answer(id: "call_1", name: "do_on_pc", result: "Done. Opened Steam.", when: "WHEN_IDLE")
    try await oaiPoll {
        server.messages(on: 0).contains { oaiParse($0.text)?["item"].flatMap { ($0 as? [String: Any])?["type"] as? String } == "function_call_output" }
    }
    let output = try #require(server.messages(on: 0).compactMap { oaiParse($0.text) }.first { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" })
    let item = try #require(output["item"] as? [String: Any])
    #expect(item["call_id"] as? String == "call_1")
    #expect(item["output"] as? String == "Done. Opened Steam.")
    let createsSoFar = server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }
    #expect(createsSoFar.isEmpty)

    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#)
    _ = try await log.until { $0.contains(.call(id: "call_1", name: "do_on_pc", arguments: ["task": "Open Steam", "count": "2", "flag": "true", "nested": "{\"a\":1}", "nothing": "null"])) && $0.contains(.turnDone) }
    try await oaiPoll { server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count == 1 }

    // SILENT sends the result only; WHEN_IDLE while idle asks for a response straight away.
    server.send(#"{"type":"response.done","response":{"id":"r2","status":"completed","output":[{"type":"function_call","id":"fc2","call_id":"call_2","name":"do_on_pc","arguments":"{}"},{"type":"function_call","id":"fc3","call_id":"call_3","name":"stop_task","arguments":"{}"}]}}"#)
    _ = try await log.until { events in
        events.filter { $0 == .turnDone }.count == 2
            && events.contains(.call(id: "call_2", name: "do_on_pc", arguments: [:]))
            && events.contains(.call(id: "call_3", name: "stop_task", arguments: [:]))
    }
    await talk.answer(id: "call_2", name: "do_on_pc", result: "Added.", when: "SILENT")
    try await oaiPoll { server.messages(on: 0).contains { oaiParse($0.text).flatMap { ($0["item"] as? [String: Any])?["call_id"] as? String } == "call_2" } }
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count == 1)

    await talk.answer(id: "call_3", name: "stop_task", result: "Stopped.", when: "WHEN_IDLE")
    try await oaiPoll { server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count == 2 }

    try await oaiClose(talk, log, reader)
}

@Test func openAIQueuesResponseCreateUntilDone() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    await talk.tell("one")
    try await oaiPoll {
        let sent = server.messages(on: 0).compactMap { oaiParse($0.text) }
        return sent.filter { $0["type"] as? String == "response.create" }.count == 1
            && sent.contains { ($0["item"] as? [String: Any])?["type"] as? String == "message" }
    }
    await talk.tell("two")
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r1","item_id":"fc9","call_id":"c9","name":"stop_task","arguments":"{}"}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a9","delta":"Working"}"#)
    _ = try await log.until { $0.contains(.said("Working")) }
    await talk.answer(id: "c9", name: "stop_task", result: "Stopped.", when: "WHEN_IDLE")
    try await oaiPoll {
        let sent = server.messages(on: 0).compactMap { oaiParse($0.text) }
        return sent.contains { ($0["item"] as? [String: Any])?["content"].flatMap { ($0 as? [[String: Any]])?.first?["text"] as? String } == "two" }
            && sent.contains { ($0["item"] as? [String: Any])?["call_id"] as? String == "c9" }
    }
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count == 1)

    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 1 }
    try await oaiPoll { server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count == 2 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count == 2)

    server.send(#"{"type":"response.done","response":{"id":"r2","status":"completed","output":[]}}"#)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 2 }
    try await oaiPoll { server.messages(on: 0).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count == 3 }

    try await oaiClose(talk, log, reader)
}

// MARK: Reconnect

@Test func openAIReconnectReplaysRecentConversationAndKeepsWaitingAnswers() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let key = "key-for-reconnect"
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: key, instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2), .milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }

    try await oaiWaitConnected(server)
    server.send(#"{"type":"session.created","session":{}}"#)
    try await oaiPoll { server.messages(on: 0).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#)
    _ = try await log.until { $0.contains(.ready) }

    // A user turn and an assistant turn become history.
    server.send(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"u1","transcript":"Hello there."}"#)
    _ = try await log.until { $0.contains(.heard("Hello there.")) }
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"Hi "}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"back."}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#)
    _ = try await log.until { $0.contains(.turnDone) && $0.contains(.said("Hi ")) && $0.contains(.said("back.")) }

    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }
    await talk.tell("words during the gap")
    await talk.answer(id: "a1", name: "do_on_pc", result: "Done.", when: "WHEN_IDLE")

    try await oaiWaitConnected(server, 1)
    #expect(server.header("Authorization", on: 1) == "Bearer \(key)")
    server.send(#"{"type":"session.created","session":{}}"#, to: 1)
    try await oaiPoll { server.messages(on: 1).count == 1 }
    #expect(oaiParse(server.messages(on: 1)[0].text)?["type"] as? String == "session.update")

    // Nothing is sent on the new connection until session.updated.
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 1).count == 1)
    server.send(#"{"type":"session.updated","session":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await oaiPoll { server.messages(on: 1).count >= 6 }

    let sent = server.messages(on: 1).compactMap { oaiParse($0.text) }
    #expect(sent[0]["type"] as? String == "session.update")
    let replayUser = try #require(sent[1]["item"] as? [String: Any])
    #expect(replayUser["role"] as? String == "user")
    #expect(((replayUser["content"] as? [[String: Any]])?.first)?["type"] as? String == "input_text")
    #expect(((replayUser["content"] as? [[String: Any]])?.first)?["text"] as? String == "Hello there.")
    let replayAssistant = try #require(sent[2]["item"] as? [String: Any])
    #expect(replayAssistant["role"] as? String == "assistant")
    #expect(((replayAssistant["content"] as? [[String: Any]])?.first)?["type"] as? String == "output_text")
    #expect(((replayAssistant["content"] as? [[String: Any]])?.first)?["text"] as? String == "Hi back.")
    let waitingTell = try #require(sent[3]["item"] as? [String: Any])
    #expect(((waitingTell["content"] as? [[String: Any]])?.first)?["text"] as? String == "words during the gap")
    let waitingAnswer = try #require(sent[4]["item"] as? [String: Any])
    #expect(waitingAnswer["type"] as? String == "message")
    #expect(waitingAnswer["role"] as? String == "user")
    let waitingPart = try #require((waitingAnswer["content"] as? [[String: Any]])?.first)
    #expect(waitingPart["type"] as? String == "input_text")
    #expect(waitingPart["text"] as? String == "[From the app, not the owner] do_on_pc: Done.")
    #expect(sent[5]["type"] as? String == "response.create")
    #expect(sent.filter { $0["type"] as? String == "response.create" }.count == 1)

    try await oaiClose(talk, log, reader)
    try await Task.sleep(for: .milliseconds(25))
    #expect(await log.failure == nil)
    #expect(server.connectionCount() == 2)
}

@Test func openAIPlannedEndOfSessionReconnectsNormally() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2)], sessionLength: .milliseconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }

    try await oaiWaitConnected(server)
    server.send(#"{"type":"session.created","session":{}}"#)
    try await oaiPoll { server.messages(on: 0).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#)
    _ = try await log.until { $0.contains(.ready) }

    _ = try await log.until { $0.contains(.reconnecting) }
    try await oaiWaitConnected(server, 1)
    server.send(#"{"type":"session.created","session":{}}"#, to: 1)
    try await oaiPoll { server.messages(on: 1).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    #expect(await log.failure == nil)
    #expect(server.connectionCount() == 2)

    try await oaiClose(talk, log, reader)
}

@Test func openAIKeepsUnsentItemsAcrossReconnectCappedAtTwenty() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }

    try await oaiWaitConnected(server)
    server.send(#"{"type":"session.created","session":{}}"#)
    try await oaiPoll { server.messages(on: 0).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#)
    _ = try await log.until { $0.contains(.ready) }
    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }
    for index in 0..<25 {
        await talk.answer(id: "id\(index)", name: "open_app", result: "r\(index)", when: "SILENT")
    }
    try await oaiWaitConnected(server, 1)
    server.send(#"{"type":"session.created","session":{}}"#, to: 1)
    try await oaiPoll { server.messages(on: 1).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await oaiPoll { server.messages(on: 1).count >= 21 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 1).count == 21)
    let ids = server.messages(on: 1).dropFirst().compactMap { message -> String? in
        let item = oaiParse(message.text)?["item"] as? [String: Any]
        return ((item?["content"] as? [[String: Any]])?.first)?["text"] as? String
    }
    #expect(ids == (0..<20).map { "[From the app, not the owner] open_app: r\($0)" })

    try await oaiClose(talk, log, reader)
}

@Test func openAIServerStartedAnswerIsAskedAgainAfterReconnect() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2), .milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }
    @Sendable func creates(on connection: Int) -> Int {
        server.messages(on: connection).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count
    }

    try await oaiReadyOn(server, log, connection: 0)
    // The server begins an answer by itself after the owner spoke.
    server.send(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"u1","transcript":"Hello there."}"#)
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"Hi"}"#)
    _ = try await log.until { $0.contains(.said("Hi")) }
    #expect(creates(on: 0) == 0)
    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }

    try await oaiReadyOn(server, log, connection: 1)
    try await oaiPoll { creates(on: 1) >= 1 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(creates(on: 1) == 1)
    let replayed = server.messages(on: 1).compactMap { message -> String? in
        let item = oaiParse(message.text)?["item"] as? [String: Any]
        return ((item?["content"] as? [[String: Any]])?.first)?["text"] as? String
    }
    #expect(replayed.contains("Hello there."))

    // A waiting turn already asks once; the lost server answer is not asked for twice.
    server.send(#"{"type":"response.created","response":{"id":"r2"}}"#, to: 1)
    server.send(#"{"type":"response.done","response":{"id":"r2","status":"completed","output":[]}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 1 }
    server.send(#"{"type":"response.created","response":{"id":"r5"}}"#, to: 1)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a5","delta":"More"}"#, to: 1)
    _ = try await log.until { $0.contains(.said("More")) }
    await talk.tell("another thing")
    try await Task.sleep(for: .milliseconds(25))
    #expect(creates(on: 1) == 1)
    server.drop(1)
    _ = try await log.until { $0.filter { $0 == .reconnecting }.count == 2 }
    try await oaiReadyOn(server, log, connection: 2)
    try await oaiPoll { creates(on: 2) >= 1 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(creates(on: 2) == 1)

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

private func oaiCreatesAfterServerResponse(_ frames: [String], until wait: @escaping @Sendable ([LiveEvent]) -> Bool) async throws -> Int {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2), .milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }
    try await oaiReadyOn(server, log, connection: 0)
    for frame in frames { server.send(frame) }
    _ = try await log.until(wait)
    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }
    try await oaiReadyOn(server, log, connection: 1)
    try await Task.sleep(for: .milliseconds(25))
    let creates = server.messages(on: 1).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count
    try await oaiClose(talk, log, reader)
    return creates
}

@Test func openAIExistingCancelledOrInterruptedServerAnswerIsNotAskedAgain() async throws {
    let pcm = Data(repeating: 7, count: 4800)
    let finished = try await oaiCreatesAfterServerResponse([
        #"{"type":"response.created","response":{"id":"r1"}}"#,
        #"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"Done"}"#,
        #"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#,
    ], until: { $0.contains(.turnDone) && $0.contains(.said("Done")) })
    #expect(finished == 0)
    let cancelled = try await oaiCreatesAfterServerResponse([
        #"{"type":"response.created","response":{"id":"r1"}}"#,
        #"{"type":"response.done","response":{"id":"r1","status":"cancelled","output":[]}}"#,
    ], until: { $0.contains(.turnDone) })
    #expect(cancelled == 0)
    let interrupted = try await oaiCreatesAfterServerResponse([
        #"{"type":"response.created","response":{"id":"r1"}}"#,
        #"{"type":"response.output_audio.delta","item_id":"item_1","delta":"\#(pcm.base64EncodedString())"}"#,
        #"{"type":"input_audio_buffer.speech_started","item_id":"u1"}"#,
    ], until: { $0.contains(.sound(pcm)) && $0.contains(.interrupted) })
    #expect(interrupted == 0)
}

@Test func openAIAnswerForCallNotOnCurrentSessionIsReportedAsMessage() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }

    try await oaiReadyOn(server, log, connection: 0)
    // Two calls are made on the first session and delivered to the app.
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[{"type":"function_call","id":"fc1","call_id":"call_old","name":"open_app","arguments":"{}"},{"type":"function_call","id":"fc2","call_id":"call_wait","name":"stop_task","arguments":"{}"}]}}"#)
    _ = try await log.until { events in
        events.contains(.call(id: "call_old", name: "open_app", arguments: [:]))
            && events.contains(.call(id: "call_wait", name: "stop_task", arguments: [:]))
            && events.contains(.turnDone)
    }
    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }

    // A result that waited while the connection was down becomes a report.
    await talk.answer(id: "call_wait", name: "stop_task", result: "yes", when: "SILENT")
    try await oaiReadyOn(server, log, connection: 1)
    // A result that comes after the reconnect also becomes a report.
    await talk.answer(id: "call_old", name: "open_app", result: "Opened Steam.", when: "WHEN_IDLE")

    try await oaiPoll {
        let sent = server.messages(on: 1).compactMap { oaiParse($0.text) }
        return sent.filter { $0["type"] as? String == "conversation.item.create" }.count == 2
            && sent.contains { $0["type"] as? String == "response.create" }
    }
    try await Task.sleep(for: .milliseconds(25))
    let sent = server.messages(on: 1).compactMap { oaiParse($0.text) }
    #expect(!sent.contains { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" })
    let texts = sent.compactMap { message -> String? in
        let item = message["item"] as? [String: Any]
        guard item?["type"] as? String == "message" else { return nil }
        return ((item?["content"] as? [[String: Any]])?.first?["text"] as? String)
    }
    #expect(texts == [
        "[From the app, not the owner] stop_task: yes",
        "[From the app, not the owner] open_app: Opened Steam.",
    ])
    #expect(sent.filter { $0["type"] as? String == "response.create" }.count == 1)
    #expect(sent.last?["type"] as? String == "response.create")
    let heard = await log.events.compactMap { event -> String? in
        if case .heard(let text) = event { return text } else { return nil }
    }
    #expect(heard.isEmpty)

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func openAISentAnswersSurviveADropAsReportsUntilAResponseCompletes() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2), .milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }
    let reportPrefix = "[From the app, not the owner] "
    @Sendable func reports(on connection: Int) -> [String] {
        server.messages(on: connection).compactMap { message -> String? in
            let item = oaiParse(message.text)?["item"] as? [String: Any]
            guard item?["type"] as? String == "message" else { return nil }
            return ((item?["content"] as? [[String: Any]])?.first?["text"] as? String)
        }
    }
    @Sendable func creates(on connection: Int) -> Int {
        server.messages(on: connection).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count
    }

    try await oaiReadyOn(server, log, connection: 0)
    // Two calls are made on the first session and both answers go out on the wire.
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[{"type":"function_call","id":"fc1","call_id":"call_a","name":"open_app","arguments":"{}"},{"type":"function_call","id":"fc2","call_id":"call_b","name":"quick_on_pc","arguments":"{}"}]}}"#)
    _ = try await log.until { events in
        events.contains(.call(id: "call_a", name: "open_app", arguments: [:]))
            && events.contains(.call(id: "call_b", name: "quick_on_pc", arguments: [:]))
            && events.contains(.turnDone)
    }
    await talk.answer(id: "call_a", name: "open_app", result: "Opened Notepad.", when: "WHEN_IDLE")
    await talk.answer(id: "call_b", name: "quick_on_pc", result: "Scrolled.", when: "SILENT")
    try await oaiPoll {
        let sent = server.messages(on: 0).compactMap { oaiParse($0.text) }
        let outputs = sent.filter { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" }
        return outputs.count == 2 && sent.contains { $0["type"] as? String == "response.create" }
    }
    // The connection drops before any response after those answers completes.
    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }
    try await oaiReadyOn(server, log, connection: 1)
    try await oaiPoll { reports(on: 1).count == 2 && creates(on: 1) == 1 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(reports(on: 1) == [
        reportPrefix + "open_app: Opened Notepad.",
        reportPrefix + "quick_on_pc: Scrolled.",
    ])
    let sentOnOne = server.messages(on: 1).compactMap { oaiParse($0.text) }
    #expect(!sentOnOne.contains { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" })
    #expect(creates(on: 1) == 1)
    #expect(sentOnOne.last?["type"] as? String == "response.create")

    // The response that answers the reports completes.
    server.send(#"{"type":"response.created","response":{"id":"r2"}}"#, to: 1)
    server.send(#"{"type":"response.done","response":{"id":"r2","status":"completed","output":[]}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 2 }
    // A SILENT answer sent now is kept until the next completed response, even one the server begins itself.
    server.send(#"{"type":"response.done","response":{"id":"r3","status":"completed","output":[{"type":"function_call","id":"fc3","call_id":"call_c","name":"open_app","arguments":"{}"}]}}"#, to: 1)
    _ = try await log.until { events in
        events.contains(.call(id: "call_c", name: "open_app", arguments: [:]))
            && events.filter { $0 == .turnDone }.count == 3
    }
    await talk.answer(id: "call_c", name: "open_app", result: "Opened Photos.", when: "SILENT")
    try await oaiPoll {
        server.messages(on: 1).compactMap { oaiParse($0.text) }.contains {
            ($0["item"] as? [String: Any])?["call_id"] as? String == "call_c"
        }
    }
    server.send(#"{"type":"response.created","response":{"id":"r4"}}"#, to: 1)
    server.send(#"{"type":"response.done","response":{"id":"r4","status":"completed","output":[]}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 4 }

    // Once a completed response followed, another drop reports none of those answers again.
    server.drop(1)
    _ = try await log.until { $0.filter { $0 == .reconnecting }.count == 2 }
    try await oaiReadyOn(server, log, connection: 2)
    try await Task.sleep(for: .milliseconds(25))
    #expect(reports(on: 2).isEmpty)
    #expect(!server.messages(on: 2).compactMap { oaiParse($0.text) }.contains { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" })

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

// MARK: Errors and key safety

private func oaiHTTPRefusal(_ status: Int, key: String = "key-with-bad-luck") async throws -> String {
    let server = OAIRawHTTPServer(status: status)
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(key: key, instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }
    try await oaiWaitDone(log)
    let failure = await log.failure ?? ""
    #expect(!failure.contains(key))
    return failure
}

private func oaiServerError(code: String?, type: String?, message: String, key: String = "key-with-bad-luck") async throws -> String {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(key: key, instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }
    try await oaiWaitConnected(server)
    var error: [String: Any] = ["message": message]
    if let code { error["code"] = code }
    if let type { error["type"] = type }
    let frame = ["type": "error", "error": error] as [String: Any]
    let data = try JSONSerialization.data(withJSONObject: frame)
    server.send(String(decoding: data, as: UTF8.self))
    try await oaiWaitDone(log)
    let failure = await log.failure ?? ""
    #expect(!failure.contains(key))
    return failure
}

@Test func openAIReportsSurviveASecondDrop() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2), .milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }
    let reportPrefix = "[From the app, not the owner] "
    @Sendable func reports(on connection: Int) -> [String] {
        server.messages(on: connection).compactMap { message -> String? in
            let item = oaiParse(message.text)?["item"] as? [String: Any]
            guard item?["type"] as? String == "message" else { return nil }
            return ((item?["content"] as? [[String: Any]])?.first?["text"] as? String)
        }
    }
    @Sendable func creates(on connection: Int) -> Int {
        server.messages(on: connection).filter { oaiParse($0.text)?["type"] as? String == "response.create" }.count
    }

    try await oaiReadyOn(server, log, connection: 0)
    // Two calls are made on the first session and both answers go out on the wire.
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[{"type":"function_call","id":"fc1","call_id":"call_a","name":"open_app","arguments":"{}"},{"type":"function_call","id":"fc2","call_id":"call_b","name":"quick_on_pc","arguments":"{}"}]}}"#)
    _ = try await log.until { events in
        events.contains(.call(id: "call_a", name: "open_app", arguments: [:]))
            && events.contains(.call(id: "call_b", name: "quick_on_pc", arguments: [:]))
            && events.contains(.turnDone)
    }
    await talk.answer(id: "call_a", name: "open_app", result: "Opened Notepad.", when: "WHEN_IDLE")
    await talk.answer(id: "call_b", name: "quick_on_pc", result: "Scrolled.", when: "SILENT")
    try await oaiPoll {
        let sent = server.messages(on: 0).compactMap { oaiParse($0.text) }
        let outputs = sent.filter { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" }
        return outputs.count == 2 && sent.contains { $0["type"] as? String == "response.create" }
    }
    // The connection drops before any response after those answers completes.
    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }
    try await oaiReadyOn(server, log, connection: 1)
    try await oaiPoll { reports(on: 1).count == 2 && creates(on: 1) == 1 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(reports(on: 1) == [
        reportPrefix + "open_app: Opened Notepad.",
        reportPrefix + "quick_on_pc: Scrolled.",
    ])
    let sentOnOne = server.messages(on: 1).compactMap { oaiParse($0.text) }
    #expect(!sentOnOne.contains { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" })
    #expect(creates(on: 1) == 1)
    #expect(sentOnOne.last?["type"] as? String == "response.create")

    server.drop(1)
    _ = try await log.until { $0.filter { $0 == .reconnecting }.count == 2 }
    try await oaiReadyOn(server, log, connection: 2)
    try await oaiPoll { reports(on: 2).count == 2 && creates(on: 2) == 1 }
    #expect(reports(on: 2) == reports(on: 1))
    await talk.close()
}

@Test func openAIErrorsAreShortPlainSentences() async throws {
    #expect(try await oaiHTTPRefusal(401) == "OpenAI does not accept the key.")
    #expect(try await oaiHTTPRefusal(402) == "Your OpenAI account has no credit left.")
    #expect(try await oaiHTTPRefusal(403) == "OpenAI does not accept the key.")
    #expect(try await oaiHTTPRefusal(503) == "OpenAI has a problem right now. Try again in a minute.")
    #expect(try await oaiHTTPRefusal(404) == "OpenAI does not offer that model to this key.")
    #expect(try await oaiHTTPRefusal(429) == "OpenAI's limit is reached for the moment. Try again in a minute.")

    #expect(try await oaiServerError(code: "insufficient_quota", type: "insufficient_quota", message: "You exceeded your current quota.") == "Your OpenAI account has no credit left.")
    #expect(try await oaiServerError(code: "invalid_api_key", type: "invalid_request_error", message: "Incorrect API key provided.") == "OpenAI does not accept the key.")
    #expect(try await oaiServerError(code: "model_not_found", type: "invalid_request_error", message: "The model does not exist.") == "OpenAI does not offer that model to this key.")
    #expect(try await oaiServerError(code: "rate_limit_exceeded", type: "requests", message: "Rate limit reached.") == "OpenAI's limit is reached for the moment. Try again in a minute.")
    let unknown = try await oaiServerError(code: nil, type: nil, message: "boom key-with-bad-luck")
    #expect(unknown.hasPrefix("The voice connection ended: "))
    #expect(!unknown.contains("key-with-bad-luck"))

    let unreachable = OAIFakeServer()
    let port = try await unreachable.start()
    unreachable.stop()
    let talk = try OpenAILiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: URL(string: "ws://127.0.0.1:\(port)/ws")!)
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }
    try await oaiWaitDone(log)
    #expect(await log.failure == "I can't reach OpenAI right now. Check your internet.")
}

@Test func openAIRefusesForeignHostsAndNeverRedirects() async throws {
    let key = "never-send-this-key"
    let bad = [
        "wss://evil.example/ws",
        "wss://api.openai.com.evil.example/v1/realtime",
        "ws://127.0.0.2:9000/ws",
        "http://127.0.0.1:9000/ws",
        "ws://api.openai.com/v1/realtime",
        "wss://127.0.0.1:9000/ws",
    ]
    for address in bad {
        do {
            _ = try OpenAILiveTalk(key: key, instructions: "x", tools: [], url: URL(string: address)!)
            Issue.record("accepted foreign host: \(address)")
        } catch PilotError.cant(let why) {
            #expect(!why.contains(key))
            #expect(why.contains("OpenAI"))
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }
    _ = try OpenAILiveTalk(key: key, instructions: "x", tools: [], url: OpenAILiveTalk.address)
    _ = try OpenAILiveTalk(key: key, instructions: "x", tools: [], url: URL(string: "ws://127.0.0.1:12345/ws")!)
    _ = try OpenAILiveTalk(key: key, instructions: "x", tools: [], model: "gpt-realtime-2.1", voice: "coral", url: URL(string: "ws://127.0.0.1:12345/ws")!)

    let delegate = LiveSocketDelegate()
    let session = URLSession(configuration: .ephemeral)
    let task = session.dataTask(with: URL(string: "wss://api.openai.com/v1/realtime")!)
    let response = try #require(HTTPURLResponse(url: URL(string: "wss://api.openai.com/v1/realtime")!, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://evil.example"]))
    let redirected = await delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: "https://evil.example")!))
    #expect(redirected == nil)
    session.finishTasksAndInvalidate()
}

// MARK: test(key:model:)

@Test func openAITestConnectsWaitsForSessionCreatedAndCloses() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let key = "sk-probe-key"
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let sender = Task {
        try await oaiWaitConnected(server)
        server.send(#"{"type":"session.created","session":{}}"#)
    }
    let words = try await OpenAILiveTalk.test(key: key, model: "gpt-realtime-test", url: url)
    try await sender.value
    #expect(words.wholeMatch(of: /Works\. Connected in \d+\.\d s\./) != nil)
    #expect(server.header("Authorization", on: 0) == "Bearer \(key)")
    for (name, value) in server.headers(on: 0) {
        #expect(!value.contains(key) || name.lowercased() == "authorization")
    }
    // The probe stops at session.created and sends nothing else.
    try await Task.sleep(for: .milliseconds(25))
    #expect(server.messages(on: 0).isEmpty)

    let refusal = OAIRawHTTPServer(status: 401)
    let badPort = try await refusal.start()
    defer { refusal.stop() }
    do {
        _ = try await OpenAILiveTalk.test(key: key, model: "gpt-realtime-test", url: URL(string: "ws://127.0.0.1:\(badPort)/ws")!)
        Issue.record("test accepted a refused key")
    } catch PilotError.brain(let why) {
        #expect(why == "OpenAI does not accept the key.")
        #expect(!why.contains(key))
    }
}

@Test func geminiModelAndVoiceAreChosenAndTestWorks() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let key = "gemini-test-key"
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: key, instructions: "Be brief.", tools: [], model: "models/gemini-test", voice: "Aoede", url: url)
    _ = try LiveTalk(key: key, instructions: "x", tools: [], model: "models/gemini-4-live", voice: "Puck")
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }

    try await oaiPoll { server.messages(on: 0).count == 1 }
    let setup = try #require(oaiParse(server.messages(on: 0)[0].text)?["setup"] as? [String: Any])
    #expect(setup["model"] as? String == "models/gemini-test")
    #expect(((setup["generationConfig"] as? [String: Any])?["speechConfig"] as? [String: Any]).flatMap { ($0["voiceConfig"] as? [String: Any])?["prebuiltVoiceConfig"] as? [String: Any] }?["voiceName"] as? String == "Aoede")
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    reader.cancel()
    await talk.close()
    try await oaiWaitDone(log)

    let probeServer = OAIFakeServer()
    let probePort = try await probeServer.start()
    defer { probeServer.stop() }
    let probeURL = URL(string: "ws://127.0.0.1:\(probePort)/ws")!
    let responder = Task {
        try await oaiPoll { probeServer.header("x-goog-api-key", on: 0) == key }
        try await oaiPoll { probeServer.messages(on: 0).count == 1 }
        let setup = oaiParse(probeServer.messages(on: 0)[0].text)?["setup"] as? [String: Any]
        if setup?["model"] as? String == "models/gemini-probe" {
            probeServer.send(#"{"setupComplete":{}}"#)
        }
    }
    let words = try await LiveTalk.test(key: key, model: "models/gemini-probe", url: probeURL)
    try await responder.value
    #expect(words.wholeMatch(of: /Works\. Connected in \d+\.\d s\./) != nil)
    for (name, value) in probeServer.headers(on: 0) {
        #expect(!value.contains(key) || name.lowercased() == "x-goog-api-key")
    }

    let refusal = OAIRawHTTPServer(status: 403)
    let badPort = try await refusal.start()
    defer { refusal.stop() }
    do {
        _ = try await LiveTalk.test(key: key, model: "models/gemini-probe", url: URL(string: "ws://127.0.0.1:\(badPort)/ws")!)
        Issue.record("test accepted a refused key")
    } catch PilotError.brain(let why) {
        #expect(why == "Google does not accept the Gemini key.")
        #expect(!why.contains(key))
    }
}

// MARK: Shapes, arguments and call paths

@Test func openAIShapeKeepsSchemaAsIsWithLowerCaseTypes() throws {
    let shape = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "type": "ARRAY",
      "description": "   ",
      "minItems": 1,
      "maxItems": 4,
      "additionalProperties": false,
      "default": [],
      "items": {
        "type": "OBJECT",
        "additionalProperties": false,
        "properties": {
          "type": {"type": "STRING", "enum": ["open", "close"], "default": "open"},
          "name": {"type": "string", "description": "Which app."},
          "percent": {"type": "INTEGER", "minimum": 0, "maximum": 100},
          "enter": {"type": "boolean"},
          "pages": {"type": "NUMBER", "minLength": 1},
          "extra": {"anyOf": [{"type": "STRING"}, {"type": "OBJECT", "properties": {"x": {"type": "ARRAY", "items": {"type": "BOOLEAN"}}}}]}
        },
        "required": ["type"]
      }
    }
    """
    let own = #"{"type":"object","description":"Own words.","properties":{}}"#
    let tool = LiveTool(
        name: "quick_on_pc",
        description: "Do small steps.",
        parameters: [("steps", "The steps to do."), ("own", "Fallback words."), ("task", "The wish.")],
        optional: ["own"],
        shapes: ["steps": shape, "own": own]
    )
    let raw = String(decoding: OpenAILiveWire.sessionUpdate(instructions: "Be brief.", tools: [tool], voice: "marin"), as: UTF8.self)
    #expect(!raw.contains("ARRAY") && !raw.contains("STRING") && !raw.contains("OBJECT"))
    let root = try #require(oaiParse(raw))
    let session = try #require(root["session"] as? [String: Any])
    let tools = try #require(session["tools"] as? [[String: Any]])
    let declaration = try #require(tools.first)
    #expect(declaration["name"] as? String == "quick_on_pc")
    let parameters = try #require(declaration["parameters"] as? [String: Any])
    #expect(parameters["required"] as? [String] == ["steps", "task"])
    let properties = try #require(parameters["properties"] as? [String: Any])
    #expect(properties.keys.sorted() == ["own", "steps", "task"])

    let steps = try #require(properties["steps"] as? [String: Any])
    #expect(steps["type"] as? String == "array")
    #expect(steps["description"] as? String == "The steps to do.")
    #expect(steps["minItems"] as? Int == 1)
    #expect(steps["maxItems"] as? Int == 4)
    #expect(steps["additionalProperties"] as? Bool == false)
    #expect(steps["$schema"] as? String == "https://json-schema.org/draft/2020-12/schema")
    #expect((steps["default"] as? [Any])?.isEmpty == true)
    let items = try #require(steps["items"] as? [String: Any])
    #expect(items["type"] as? String == "object")
    #expect(items["additionalProperties"] as? Bool == false)
    #expect(items["required"] as? [String] == ["type"])
    let itemProperties = try #require(items["properties"] as? [String: Any])
    let namedType = try #require(itemProperties["type"] as? [String: Any])
    #expect(namedType["type"] as? String == "string")
    #expect(namedType["enum"] as? [String] == ["open", "close"])
    #expect(namedType["default"] as? String == "open")
    let name = try #require(itemProperties["name"] as? [String: Any])
    #expect(name["type"] as? String == "string")
    #expect(name["description"] as? String == "Which app.")
    let percent = try #require(itemProperties["percent"] as? [String: Any])
    #expect(percent["type"] as? String == "integer")
    #expect(percent["minimum"] as? Int == 0)
    #expect(percent["maximum"] as? Int == 100)
    #expect((itemProperties["enter"] as? [String: Any])?["type"] as? String == "boolean")
    let pages = try #require(itemProperties["pages"] as? [String: Any])
    #expect(pages["type"] as? String == "number")
    #expect(pages["minLength"] as? Int == 1)
    let extra = try #require(itemProperties["extra"] as? [String: Any])
    let branches = try #require(extra["anyOf"] as? [[String: Any]])
    #expect(branches.map { $0["type"] as? String } == ["string", "object"])
    let x = try #require((branches.last?["properties"] as? [String: Any])?["x"] as? [String: Any])
    #expect(x["type"] as? String == "array")
    #expect((x["items"] as? [String: Any])?["type"] as? String == "boolean")
    let ownProperty = try #require(properties["own"] as? [String: Any])
    #expect(ownProperty["type"] as? String == "object")
    #expect(ownProperty["description"] as? String == "Own words.")
    let task = try #require(properties["task"] as? [String: Any])
    #expect(task["type"] as? String == "string")
    #expect(task["description"] as? String == "The wish.")
}

@Test func openAIBrokenShapeFallsBackToStringAndKeepsTool() throws {
    let broken = ["{", "not json", "[]", "42", #""just text""#, #"{"type":"ARRAY","items":"oops"}"#, #"{"properties":{}}"#, #"{"type":"tuple"}"#, ""]
    var parameters: [(name: String, description: String)] = []
    var shapes: [String: String] = [:]
    for (index, text) in broken.enumerated() {
        parameters.append(("p\(index)", "Words \(index)."))
        shapes["p\(index)"] = text
    }
    parameters.append(("steps", "The steps."))
    shapes["steps"] = #"{"type":"array","items":{"type":"string"}}"#
    let tool = LiveTool(name: "quick_on_pc", description: "Do small steps.", parameters: parameters, shapes: shapes)
    let root = try #require(oaiParse(String(decoding: OpenAILiveWire.sessionUpdate(instructions: "Be brief.", tools: [tool], voice: "marin"), as: UTF8.self)))
    let session = try #require(root["session"] as? [String: Any])
    let declaration = try #require((session["tools"] as? [[String: Any]])?.first)
    #expect(declaration["type"] as? String == "function")
    #expect(declaration["name"] as? String == "quick_on_pc")
    #expect((declaration["parameters"] as? [String: Any])?["required"] as? [String] == parameters.map(\.name))
    let properties = try #require((declaration["parameters"] as? [String: Any])?["properties"] as? [String: Any])
    #expect(properties.count == parameters.count)
    for index in broken.indices {
        let plain = try #require(properties["p\(index)"] as? [String: Any])
        #expect(plain.keys.sorted() == ["description", "type"])
        #expect(plain["type"] as? String == "string")
        #expect(plain["description"] as? String == "Words \(index).")
    }
    let steps = try #require(properties["steps"] as? [String: Any])
    #expect(steps["type"] as? String == "array")
    #expect((steps["items"] as? [String: Any])?["type"] as? String == "string")
}

@Test func openAIArgumentsKeepArraysObjectsUnicodeNumbersAndJsonText() throws {
    let raw = #"""
    {"steps":[{"do":"type","words":"say \"hi\"\nनमस्ते 😀 https://example.com/a/b","percent":30,"enter":true,"pages":1.5},[1,[2,true,null]]],"task":"{\"already\":\"json\"}","sure":"yes"}
    """#
    let arguments = OpenAILiveWire.arguments(raw)
    #expect(arguments["task"] == #"{"already":"json"}"#)
    #expect(arguments["sure"] == "yes")
    let stepsText = try #require(arguments["steps"])
    #expect(!stepsText.contains("\\/"))
    #expect(stepsText.contains("https://example.com/a/b"))
    #expect(stepsText.contains("नमस्ते"))
    #expect(stepsText.contains("😀"))
    #expect(stepsText.contains("\"percent\":30"))
    #expect(stepsText.contains("\"enter\":true"))
    #expect(!stepsText.contains("\"enter\":\"true\""))
    let steps = try #require((try JSONSerialization.jsonObject(with: Data(stepsText.utf8))) as? [Any])
    #expect(steps.count == 2)
    let first = try #require(steps.first as? [String: Any])
    #expect(first["do"] as? String == "type")
    #expect(first["words"] as? String == "say \"hi\"\nनमस्ते 😀 https://example.com/a/b")
    #expect(first["percent"] as? Int == 30)
    #expect(first["enter"] as? Bool == true)
    #expect(first["pages"] as? Double == 1.5)
    let nested = try #require(steps.last as? [Any])
    #expect((nested.first as? Int) == 1)

    // The same text as it arrives inside a real call event.
    let callArguments: [String: Any] = [
        "steps": [["do": "type", "words": "a \"b\"\nनमस्ते 😀 https://x.y/z", "enter": false, "pages": 2]],
        "task": "t", "sure": "yes",
    ]
    let encoded = String(decoding: try JSONSerialization.data(withJSONObject: callArguments, options: [.withoutEscapingSlashes]), as: UTF8.self)
    let frame = try JSONSerialization.data(withJSONObject: [
        "type": "response.function_call_arguments.done", "item_id": "fc1", "call_id": "call_1",
        "name": "quick_on_pc", "arguments": encoded,
    ])
    guard case .functionCall(let call, _)? = try OpenAILiveWire.read(frame).first else {
        Issue.record("No call frame.")
        return
    }
    #expect(call.callId == "call_1" && call.name == "quick_on_pc")
    let read = OpenAILiveWire.arguments(call.arguments)
    #expect(read["task"] == "t" && read["sure"] == "yes")
    let readSteps = try #require(read["steps"])
    #expect(!readSteps.contains("\\/"))
    #expect(readSteps.contains("https://x.y/z"))
    let readList = try #require((try JSONSerialization.jsonObject(with: Data(readSteps.utf8))) as? [[String: Any]])
    #expect(readList.first?["words"] as? String == "a \"b\"\nनमस्ते 😀 https://x.y/z")
    #expect(readList.first?["enter"] as? Bool == false)
    #expect(readList.first?["pages"] as? Int == 2)
}

@Test func openAIInterruptAnswerCancelsActiveResponseThenAsksAgain() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r1","item_id":"fci","call_id":"call_i","name":"quick_on_pc","arguments":"{}"}"#)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"Speaking"}"#)
    _ = try await log.until { $0.contains(.said("Speaking")) }

    await talk.answer(id: "call_i", name: "quick_on_pc", result: "Done.", when: "interrupt")
    try await oaiPoll {
        let sent = server.messages(on: 0).compactMap { oaiParse($0.text) }
        return sent.contains { $0["type"] as? String == "response.cancel" }
            && sent.contains { ($0["item"] as? [String: Any])?["call_id"] as? String == "call_i" }
    }
    let beforeDone = server.messages(on: 0).compactMap { oaiParse($0.text) }
    #expect(beforeDone.filter { $0["type"] as? String == "response.create" }.isEmpty)
    let output = try #require(beforeDone.first { ($0["item"] as? [String: Any])?["call_id"] as? String == "call_i" })
    #expect((output["item"] as? [String: Any])?["output"] as? String == "Done.")
    let outputIndex = try #require(beforeDone.firstIndex { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" })
    let cancelIndex = try #require(beforeDone.firstIndex { $0["type"] as? String == "response.cancel" })
    #expect(outputIndex < cancelIndex)

    server.send(#"{"type":"response.done","response":{"id":"r1","status":"cancelled","output":[]}}"#)
    _ = try await log.until { $0.contains(.turnDone) }
    try await oaiPoll { server.messages(on: 0).compactMap { oaiParse($0.text) }.filter { $0["type"] as? String == "response.create" }.count == 1 }
    let afterDone = server.messages(on: 0).compactMap { oaiParse($0.text) }
    let createIndex = try #require(afterDone.firstIndex { $0["type"] as? String == "response.create" })
    #expect(createIndex > cancelIndex)

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func openAITwoCallsInOneResponseAreEachDeliveredOnce() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","item_id":"fc1","call_id":"call_1","name":"open_app","arguments":"{\"name\":\"Notepad\"}"}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[{"type":"function_call","id":"fc1","call_id":"call_1","name":"open_app","arguments":"{\"name\":\"Notepad\"}"},{"type":"function_call","id":"fc2","call_id":"call_2","name":"quick_on_pc","arguments":"{\"task\":\"scroll\",\"steps\":[{\"do\":\"scroll_down\"}]}"}]}}"#)
    let events = try await log.until { events in
        let ids = events.compactMap { event -> String? in if case .call(let id, _, _) = event { return id } else { return nil } }
        return events.contains(.turnDone) && ids.contains("call_1") && ids.contains("call_2")
    }
    let calls = events.compactMap { event -> (String, String, [String: String])? in
        if case .call(let id, let name, let arguments) = event { return (id, name, arguments) }
        return nil
    }
    #expect(calls.map { $0.0 } == ["call_1", "call_2"])
    #expect(calls[0].2 == ["name": "Notepad"])
    #expect(calls[1].1 == "quick_on_pc")
    #expect(calls[1].2["task"] == "scroll")
    let stepsText = try #require(calls[1].2["steps"])
    let steps = try #require((try JSONSerialization.jsonObject(with: Data(stepsText.utf8))) as? [[String: Any]])
    #expect(steps.first?["do"] as? String == "scroll_down")

    await talk.answer(id: "call_1", name: "open_app", result: "Opened.", when: "WHEN_IDLE")
    await talk.answer(id: "call_2", name: "quick_on_pc", result: "Scrolled.", when: "WHEN_IDLE")
    try await oaiPoll {
        let sent = server.messages(on: 0).compactMap { oaiParse($0.text) }
        let outputs = sent.compactMap { ($0["item"] as? [String: Any])?["call_id"] as? String }
        return outputs.contains("call_1") && outputs.contains("call_2")
    }
    let sent = server.messages(on: 0).compactMap { oaiParse($0.text) }
    let outputs = sent.compactMap { $0["item"] as? [String: Any] }.filter { $0["type"] as? String == "function_call_output" }
    #expect(outputs.compactMap { $0["call_id"] as? String } == ["call_1", "call_2"])
    #expect(outputs.compactMap { $0["output"] as? String } == ["Opened.", "Scrolled."])

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func openAIInterruptDropsCallsEvenWhenCompletionCrossesIt() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r1","call_id":"old","name":"do_on_pc","arguments":"{}"}"#)
    server.send(#"{"type":"input_audio_buffer.speech_started","item_id":"u2"}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[{"type":"function_call","call_id":"old","name":"do_on_pc","arguments":"{}"}]}}"#)
    server.send(#"{"type":"response.created","response":{"id":"r2"}}"#)
    server.send(#"{"type":"response.done","response":{"id":"r2","status":"completed","output":[{"type":"function_call","call_id":"new","name":"task_status","arguments":"{}"}]}}"#)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 2 }
    let calls = await log.events.filter { if case .call = $0 { true } else { false } }
    #expect(calls == [.call(id: "new", name: "task_status", arguments: [:])])
    try await oaiClose(talk, log, reader)
}

@Test func openAICancelledResponseDoesNotRunItsCalls() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"cancelled","output":[{"type":"function_call","id":"fcx","call_id":"call_x","name":"do_on_pc","arguments":"{\"task\":\"half written"}]}}"#)
    _ = try await log.until { $0.contains(.turnDone) }
    server.send(#"{"type":"response.done","response":{"id":"r2","status":"incomplete","output":[{"type":"function_call","id":"fcy","call_id":"call_y","name":"do_on_pc","arguments":"{\"task\":\"cut\"}"}]}}"#)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 2 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(await log.events.filter { if case .call = $0 { true } else { false } }.isEmpty)

    // A finished response does run its calls, once.
    server.send(#"{"type":"response.done","response":{"id":"r3","status":"completed","output":[{"type":"function_call","id":"fcz","call_id":"call_z","name":"open_app","arguments":"{\"name\":\"Steam\"}"}]}}"#)
    _ = try await log.until { $0.contains(.call(id: "call_z", name: "open_app", arguments: ["name": "Steam"])) }
    try await Task.sleep(for: .milliseconds(25))
    let calls = await log.events.filter { if case .call = $0 { true } else { false } }
    #expect(calls.count == 1)

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func openAIHeldCallIsDroppedUnlessItsResponseCompletes() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }
    @Sendable func calls(_ events: [LiveEvent]) -> [String] {
        events.compactMap { event in if case .call(let id, _, _) = event { return id } else { return nil } }
    }

    // Arguments finish, then the response is cancelled: the held call must never run.
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r1","item_id":"fc1","call_id":"call_1","name":"open_app","arguments":"{\"name\":\"Steam\"}"}"#)
    try await Task.sleep(for: .milliseconds(25))
    #expect(await calls(log.events).isEmpty)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"cancelled","output":[{"type":"function_call","id":"fc1","call_id":"call_1","name":"open_app","arguments":"{\"name\":\"Steam\"}"}]}}"#)
    _ = try await log.until { $0.contains(.turnDone) }
    try await Task.sleep(for: .milliseconds(25))
    #expect(await calls(log.events).isEmpty)

    // An incomplete or failed response drops its held call too.
    server.send(#"{"type":"response.created","response":{"id":"r2"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r2","item_id":"fc2","call_id":"call_2","name":"open_app","arguments":"{\"name\":\"Steam\"}"}"#)
    server.send(#"{"type":"response.done","response":{"id":"r2","status":"incomplete","output":[]}}"#)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 2 }
    server.send(#"{"type":"response.created","response":{"id":"r3"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r3","item_id":"fc3","call_id":"call_3","name":"open_app","arguments":"{\"name\":\"Steam\"}"}"#)
    server.send(#"{"type":"response.done","response":{"id":"r3","status":"failed","output":[]}}"#)
    _ = try await log.until { $0.filter { $0 == .turnDone }.count == 3 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(await calls(log.events).isEmpty)

    // A completed response runs held calls in order, once each, even when they also appear in its output.
    server.send(#"{"type":"response.created","response":{"id":"r4"}}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r4","item_id":"fc4","call_id":"call_4","name":"open_app","arguments":"{\"name\":\"Notepad\"}"}"#)
    server.send(#"{"type":"response.function_call_arguments.done","response_id":"r4","item_id":"fc5","call_id":"call_5","name":"quick_on_pc","arguments":"{\"task\":\"scroll\"}"}"#)
    server.send(#"{"type":"response.done","response":{"id":"r4","status":"completed","output":[{"type":"function_call","id":"fc4","call_id":"call_4","name":"open_app","arguments":"{\"name\":\"Notepad\"}"},{"type":"function_call","id":"fc6","call_id":"call_6","name":"stop_task","arguments":"{}"}]}}"#)
    _ = try await log.until { $0.contains(.turnDone) && calls($0) == ["call_4", "call_5", "call_6"] }
    try await Task.sleep(for: .milliseconds(25))
    #expect(await calls(log.events) == ["call_4", "call_5", "call_6"])

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func openAICorrectedTranscriptReachesTheOwnerWords() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    server.send(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"u1","delta":"yes"}"#)
    _ = try await log.until { $0.contains(.heard("yes")) }
    server.send(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"u1","transcript":"no"}"#)
    _ = try await log.until { $0.contains(.heard(" no")) }
    let heard = await log.events.compactMap { event -> String? in
        if case .heard(let text) = event { return text } else { return nil }
    }
    #expect(heard == ["yes", " no"])
    // A refusal anywhere in the owner's words wins over the earlier yes.
    #expect(SpokenAnswer.read(heard.joined(), asked: "Shall I delete the file?", money: false) == .no)

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func openAICallAfterReconnectIsDeliveredAndAnswered() async throws {
    let server = OAIFakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try OpenAILiveTalk(
        key: "key", instructions: "Be the voice.", tools: [], url: url,
        backoff: [.milliseconds(2)], sessionLength: .seconds(60)
    )
    let stream = await talk.start()
    let log = OAIEventLog()
    let reader = oaiCollect(stream, into: log)
    defer { reader.cancel() }

    try await oaiWaitConnected(server)
    server.send(#"{"type":"session.created","session":{}}"#)
    try await oaiPoll { server.messages(on: 0).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#)
    _ = try await log.until { $0.contains(.ready) }

    server.drop(0)
    _ = try await log.until { $0.contains(.reconnecting) }
    try await oaiWaitConnected(server, 1)
    server.send(#"{"type":"session.created","session":{}}"#, to: 1)
    try await oaiPoll { server.messages(on: 1).count == 1 }
    server.send(#"{"type":"session.updated","session":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }

    // The first call of the new line is answered on it and delivered once its response finishes.
    server.send(#"{"type":"response.created","response":{"id":"r1"}}"#, to: 1)
    server.send(#"{"type":"response.function_call_arguments.done","item_id":"fc1","call_id":"call_after","name":"open_app","arguments":"{\"name\":\"Steam\"}"}"#, to: 1)
    server.send(#"{"type":"response.output_audio_transcript.delta","item_id":"a1","delta":"On it"}"#, to: 1)
    _ = try await log.until { $0.contains(.said("On it")) }
    await talk.answer(id: "call_after", name: "open_app", result: "Opened.", when: "WHEN_IDLE")
    try await oaiPoll {
        server.messages(on: 1).compactMap { oaiParse($0.text) }
            .contains { ($0["item"] as? [String: Any])?["call_id"] as? String == "call_after" }
    }
    let sent = server.messages(on: 1).compactMap { oaiParse($0.text) }
    let output = try #require(sent.first { ($0["item"] as? [String: Any])?["call_id"] as? String == "call_after" })
    #expect((output["item"] as? [String: Any])?["output"] as? String == "Opened.")
    // The call's own response is still running, so the request for the next one waits for response.done.
    #expect(sent.filter { $0["type"] as? String == "response.create" }.isEmpty)
    server.send(#"{"type":"response.done","response":{"id":"r1","status":"completed","output":[]}}"#, to: 1)
    _ = try await log.until {
        $0.contains(.turnDone) && $0.contains(.call(id: "call_after", name: "open_app", arguments: ["name": "Steam"]))
    }
    try await oaiPoll { server.messages(on: 1).compactMap { oaiParse($0.text) }.contains { $0["type"] as? String == "response.create" } }

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func openAIAnswerTextWithQuotesBreaksAndFiveThousandCharacters() async throws {
    let (server, talk, log, reader, _) = try await oaiReady()
    defer { server.stop() }
    defer { reader.cancel() }

    let result = "He said \"hi\"\nनमस्ते 😀\t\\ " + String(repeating: "a/b ", count: 1300)
    #expect(result.count > 5000)
    server.send(#"{"type":"response.done","response":{"id":"r0","status":"completed","output":[{"type":"function_call","id":"fc_big","call_id":"call_big","name":"quick_on_pc","arguments":"{}"}]}}"#)
    _ = try await log.until { events in
        events.contains(.call(id: "call_big", name: "quick_on_pc", arguments: [:])) && events.contains(.turnDone)
    }
    await talk.answer(id: "call_big", name: "quick_on_pc", result: result, when: "WHEN_IDLE")
    try await oaiPoll {
        server.messages(on: 0).contains { oaiParse($0.text)?["item"].flatMap { ($0 as? [String: Any])?["call_id"] as? String } == "call_big" }
    }
    let message = try #require(server.messages(on: 0).last { oaiParse($0.text)?["item"].flatMap { ($0 as? [String: Any])?["call_id"] as? String } == "call_big" })
    #expect(!message.text.contains("\\/"))
    let item = try #require(oaiParse(message.text)?["item"] as? [String: Any])
    #expect(item["type"] as? String == "function_call_output")
    #expect(item["call_id"] as? String == "call_big")
    #expect(item["output"] as? String == result)

    try await oaiClose(talk, log, reader)
    #expect(await log.failure == nil)
}

@Test func aFinalTranscriptIsOnlySentAgainWhenItsWordsDiffer() {
    #expect(OpenAILiveTalk.remaining(final: "Yes, please.", accumulated: "yes please") == "")
    #expect(OpenAILiveTalk.remaining(final: "No.", accumulated: "yes") == " No.")
    #expect(OpenAILiveTalk.remaining(final: "yes please", accumulated: "yes") == " please")
}
