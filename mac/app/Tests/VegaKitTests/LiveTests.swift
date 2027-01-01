import Foundation
import Network
import Testing
@testable import VegaKit

private func parse(_ text: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
}

private actor EventLog {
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

    func until(_ predicate: @Sendable ([LiveEvent]) -> Bool, timeout: Duration = .seconds(10)) async throws -> [LiveEvent] {
        let start = ContinuousClock.now
        while true {
            if predicate(events) { return events }
            if done {
                throw PilotError.cant(failure ?? "The voice stream ended early.")
            }
            if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private func collect(_ stream: AsyncThrowingStream<LiveEvent, any Error>, into log: EventLog) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream { await log.add(event) }
            await log.finish(nil)
        } catch {
            await log.finish(error)
        }
    }
}

private func readUntilReady(_ stream: AsyncThrowingStream<LiveEvent, any Error>, into log: EventLog) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream {
                await log.add(event)
                if event == .ready { break }
            }
        } catch {}
    }
}

private func poll(timeout: Duration = .seconds(10), _ check: @Sendable () -> Bool) async throws {
    let start = ContinuousClock.now
    while !check() {
        if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

private func waitDone(_ log: EventLog, timeout: Duration = .seconds(10)) async throws {
    let start = ContinuousClock.now
    while !(await log.done) {
        if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// A tiny WebSocket server on 127.0.0.1 that lets a test script each connection.
private final class FakeServer: @unchecked Sendable {
    struct Message: Sendable {
        let connection: Int
        let text: String
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-live-test-server")
    private var listener: NWListener?
    private var connections: [Int: NWConnection] = [:]
    private var nextConnection = 0
    private var port: UInt16?
    private var startFailure: String?
    private var _messages: [Message] = []
    private var _headers: [[(name: String, value: String)]] = []

    func start(port fixedPort: UInt16? = nil) async throws -> UInt16 {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(queue) { [weak self] _, headers in
            self?.lock.withLock { self?._headers.append(headers) }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        params.allowLocalEndpointReuse = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let wanted = fixedPort.flatMap { NWEndpoint.Port(rawValue: $0) }
        let listener = try NWListener(using: params, on: wanted ?? .any)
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
            try await Task.sleep(for: .milliseconds(20))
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
        let context = NWConnection.ContentContext(identifier: "live-message", metadata: [meta])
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

@Test func wireSetupBuildsExactShape() throws {
    let tool = LiveTool(name: "open_app", description: "Open an app on the PC.", parameters: [("task", "What to open.")])
    let root = try #require((try JSONSerialization.jsonObject(with: LiveWire.setup(instructions: "Be brief.", tools: [tool]))) as? [String: Any])
    let setup = try #require(root["setup"] as? [String: Any])
    #expect(setup["model"] as? String == "models/gemini-4-live")
    #expect((setup["generationConfig"] as? [String: Any])?["responseModalities"] as? [String] == ["AUDIO"])
    #expect(((setup["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String == "Be brief.")
    #expect(setup["inputAudioTranscription"] as? [String: Any] != nil)
    #expect(setup["outputAudioTranscription"] as? [String: Any] != nil)
    let resumption = try #require(setup["sessionResumption"] as? [String: Any])
    #expect(resumption.isEmpty)
    let declaration = try #require(((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])?.first)
    #expect(declaration["name"] as? String == "open_app")
    #expect(declaration["description"] as? String == "Open an app on the PC.")
    #expect(declaration["behavior"] as? String == "NON_BLOCKING")
    let parameters = try #require(declaration["parameters"] as? [String: Any])
    #expect(parameters["type"] as? String == "OBJECT")
    #expect(parameters["required"] as? [String] == ["task"])
    let task = try #require((parameters["properties"] as? [String: Any])?["task"] as? [String: Any])
    #expect(task["type"] as? String == "STRING")
    #expect(task["description"] as? String == "What to open.")
    #expect(((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])?.count == 1)

    let resumed = try #require((try JSONSerialization.jsonObject(with: LiveWire.setup(instructions: "", tools: [], handle: "h-9"))) as? [String: Any])
    let resumedSetup = try #require(resumed["setup"] as? [String: Any])
    #expect((resumedSetup["sessionResumption"] as? [String: Any])?["handle"] as? String == "h-9")
    let emptyTools = try #require((resumedSetup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])
    #expect(emptyTools.isEmpty)
}

@Test @MainActor func wireSetupCarriesDoOnPcEffortAsOptional() throws {
    let root = try #require((try JSONSerialization.jsonObject(with: LiveWire.setup(instructions: "Be brief.", tools: Conversation.tools(web: true)))) as? [String: Any])
    let setup = try #require(root["setup"] as? [String: Any])
    let declarations = try #require((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])
    let declaration = try #require(declarations.first)
    #expect(declaration["name"] as? String == "do_on_pc")
    let parameters = try #require(declaration["parameters"] as? [String: Any])
    #expect(parameters["required"] as? [String] == ["task", "sure"])
    let properties = try #require(parameters["properties"] as? [String: Any])
    #expect(properties.keys.sorted() == ["effort", "sure", "task"])
    let effort = try #require(properties["effort"] as? [String: Any])
    #expect(effort["type"] as? String == "STRING")
    let words = try #require(effort["description"] as? String)
    #expect(words.contains("\"quick\"") && words.contains("\"normal\"") && words.contains("\"deep\""))
    #expect(words.contains("careful") && words.contains("never mention it"))
}

@Test func wireClientMessagesAreExact() throws {
    let pcm = Data([0, 1, 2, 3, 250])
    let sound = try #require(parse(String(decoding: LiveWire.sound(pcm), as: UTF8.self)))
    let audio = try #require((sound["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any])
    #expect(audio["data"] as? String == pcm.base64EncodedString())
    #expect(audio["mimeType"] as? String == "audio/pcm;rate=16000")

    let text = try #require(parse(String(decoding: LiveWire.text("hello there"), as: UTF8.self)))
    #expect((text["realtimeInput"] as? [String: Any])?["text"] as? String == "hello there")

    let answer = try #require(parse(String(decoding: LiveWire.answer(id: "c1", name: "open_app", result: "Opened Steam.", when: "SILENT"), as: UTF8.self)))
    let response = try #require(((answer["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
    #expect(response["id"] as? String == "c1")
    #expect(response["name"] as? String == "open_app")
    #expect((response["response"] as? [String: Any])?["result"] as? String == "Opened Steam.")
    #expect(response["scheduling"] as? String == "SILENT")
    let defaultAnswer = try #require(parse(String(decoding: LiveWire.answer(id: "c2", name: "mute", result: "Muted."), as: UTF8.self)))
    let defaultResponse = try #require(((defaultAnswer["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
    #expect(defaultResponse["scheduling"] as? String == "WHEN_IDLE")
}

@Test func wireReadsSeveralThingsAtOnceAndIgnoresUnknown() throws {
    let pcm = Data([1, 2, 3, 4])
    let json = """
    {"setupComplete":{},"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"AQIDBA=="}},{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"not base64!!!"}},{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":""}}]},"inputTranscription":{"text":"hello"},"outputTranscription":{"text":"hi there"},"turnComplete":true},"toolCall":{"functionCalls":[{"id":"c1","name":"open_app","args":{"task":"Steam","count":3,"flag":true,"nested":{"a":1},"nothing":null}}]},"toolCallCancellation":{"ids":["old","older"]},"sessionResumptionUpdate":{"resumable":true,"newHandle":"h-7"},"voiceActivity":{},"usageMetadata":{"x":1},"mystery":{"anything":true}}
    """
    let read = try LiveWire.read(Data(json.utf8))
    #expect(read.events == [
        .ready, .heard("hello"), .said("hi there"), .sound(pcm),
        .call(id: "c1", name: "open_app", arguments: ["task": "Steam", "count": "3", "flag": "true", "nested": "{\"a\":1}", "nothing": "null"]),
        .turnDone, .cancelled(["old", "older"]),
    ])
    #expect(read.handle == "h-7")
    #expect(!read.leaving)
}

@Test func wireInterruptedDropsSoundAndKeepsWords() throws {
    let json = """
    {"serverContent":{"inputTranscription":{"text":"stop"},"outputTranscription":{"text":"par"},"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"AQIDBA=="}}]},"interrupted":true,"turnComplete":true}}
    """
    let read = try LiveWire.read(Data(json.utf8))
    #expect(read.events == [.heard("stop"), .said("par"), .interrupted, .turnDone])
    #expect(read.handle == nil)
    #expect(!read.leaving)
}

@Test func wireReadsGoAwayAndBrokenInput() throws {
    let leaving = try LiveWire.read(Data(#"{"goAway":{"timeLeft":"50s"},"sessionResumptionUpdate":{"resumable":true,"newHandle":"next"},"unknown":{"x":1}}"#.utf8))
    #expect(leaving.events.isEmpty)
    #expect(leaving.handle == "next")
    #expect(leaving.leaving)

    let onlyUnknown = try LiveWire.read(Data(#"{"voiceActivity":{},"usageMetadata":{"tokens":2}}"#.utf8))
    #expect(onlyUnknown.events.isEmpty && onlyUnknown.handle == nil && !onlyUnknown.leaving)

    let binaryFriendly = try LiveWire.read(Data(#"{"serverContent":{"outputTranscription":{"text":"hi"}}}"#.utf8))
    #expect(binaryFriendly.events == [.said("hi")])

    let noAudioMime = try LiveWire.read(Data(#"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"image/png","data":"AQIDBA=="}}]}}}"#.utf8))
    #expect(noAudioMime.events.isEmpty)

    for broken in ["{", "not json", "[1,2]", "{\"serverContent\":"] {
        do {
            _ = try LiveWire.read(Data(broken.utf8))
            Issue.record("read accepted broken JSON: \(broken)")
        } catch {
            #expect(error is PilotError)
            let why = (error as? LocalizedError)?.errorDescription ?? ""
            #expect(why.contains("can't read"))
        }
    }
}

@Test func foreignHostsAreRefusedBeforeTheKeyLeaves() throws {
    let key = "never-send-this-key"
    let bad = [
        "wss://evil.example/ws",
        "wss://generativelanguage.googleapis.com.evil.example/ws",
        "ws://127.0.0.2:9000/ws",
        "http://127.0.0.1:9000/ws",
        "ws://generativelanguage.googleapis.com/ws",
    ]
    for address in bad {
        do {
            _ = try LiveTalk(key: key, instructions: "x", tools: [], url: URL(string: address)!)
            Issue.record("accepted foreign host: \(address)")
        } catch PilotError.cant(let why) {
            #expect(!why.contains(key))
            #expect(why.contains("Google"))
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }
    _ = try LiveTalk(key: key, instructions: "x", tools: [], url: LiveTalk.address)
    _ = try LiveTalk(key: key, instructions: "x", tools: [], url: URL(string: "ws://127.0.0.1:12345/ws")!)
}

@Test func liveSessionWaitsForSetupAnswersAndCloses() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let key = "key-stays-in-the-header"
    let url = URL(string: "ws://127.0.0.1:\(port)/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
    let tool = LiveTool(name: "open_app", description: "Open an app.", parameters: [("task", "Which app.")])
    let talk = try LiveTalk(key: key, instructions: "Be the voice.", tools: [tool], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }

    try await poll { server.messages(on: 0).count == 1 }
    let setup = try #require(parse(server.messages(on: 0)[0].text)?["setup"] as? [String: Any])
    #expect((setup["sessionResumption"] as? [String: Any])?.isEmpty == true)
    try await poll { server.header("x-goog-api-key", on: 0) == key }
    #expect(server.header("x-goog-api-key", on: 0) == key)
    #expect(!url.absoluteString.contains(key))
    for (name, value) in server.headers(on: 0) {
        #expect(!value.contains(key) || name.lowercased() == "x-goog-api-key")
    }

    // Nothing may be sent until setupComplete, even when the caller speaks early.
    await talk.send(sound: Data([1, 2, 3]))
    await talk.tell("words before ready")
    try await Task.sleep(for: .milliseconds(250))
    #expect(server.messages(on: 0).count == 1)

    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    try await poll { server.messages(on: 0).count == 2 }
    let queued = try #require(parse(server.messages(on: 0)[1].text)?["realtimeInput"] as? [String: Any])
    #expect(queued["text"] as? String == "words before ready")

    server.send(#"{"toolCall":{"functionCalls":[{"id":"c-1","name":"open_app","args":{"task":"Steam"}}]}}"#, to: 0)
    _ = try await log.until { $0.contains(.call(id: "c-1", name: "open_app", arguments: ["task": "Steam"])) }
    await talk.answer(id: "c-1", name: "open_app", result: "Opened Steam.", when: "WHEN_IDLE")
    try await poll { server.messages(on: 0).contains { parse($0.text)?["toolResponse"] != nil } }
    let sentAnswer = try #require(server.messages(on: 0).first { parse($0.text)?["toolResponse"] != nil })
    let response = try #require(((parse(sentAnswer.text)?["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
    #expect(response["id"] as? String == "c-1")
    #expect(response["name"] as? String == "open_app")
    #expect((response["response"] as? [String: Any])?["result"] as? String == "Opened Steam.")
    #expect(response["scheduling"] as? String == "WHEN_IDLE")

    server.send(#"{"serverContent":{"inputTranscription":{"text":"are you there"},"outputTranscription":{"text":"I am here"},"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"AQIDBA=="}}]},"turnComplete":true}}"#, to: 0)
    let pcm = Data([1, 2, 3, 4])
    _ = try await log.until { events in
        Array(events.suffix(4)) == [.heard("are you there"), .said("I am here"), .sound(pcm), .turnDone]
    }

    await talk.send(sound: Data([9, 8, 7]))
    try await poll {
        server.messages(on: 0).contains { message in
            let audio = ((parse(message.text)?["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any])
            return audio?["data"] as? String == Data([9, 8, 7]).base64EncodedString()
        }
    }

    await talk.close()
    try await waitDone(log)
    try await Task.sleep(for: .milliseconds(200))
    #expect(await log.failure == nil)
    #expect(server.connectionCount() == 1)
}

@Test func goAwayReconnectsWithNewestHandleAndQueuedAnswersInOrder() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let key = "key-for-reconnect"
    let url = URL(string: "ws://127.0.0.1:\(port)/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
    let talk = try LiveTalk(key: key, instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }

    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-42"},"goAway":{"timeLeft":"50s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }
    await talk.answer(id: "a1", name: "open_app", result: "one", when: "WHEN_IDLE")
    await talk.answer(id: "a2", name: "open_app", result: "two", when: "WHEN_IDLE")

    try await poll { server.messages(on: 1).count == 1 }
    let setup = try #require(parse(server.messages(on: 1)[0].text)?["setup"] as? [String: Any])
    let resumption = try #require(setup["sessionResumption"] as? [String: Any])
    #expect(resumption["handle"] as? String == "resume-42")
    try await poll { server.header("x-goog-api-key", on: 1) == key }
    #expect(server.header("x-goog-api-key", on: 1) == key)

    // Answers wait while the new session is not ready yet.
    try await Task.sleep(for: .milliseconds(250))
    #expect(server.messages(on: 1).count == 1)
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await poll { server.messages(on: 1).count >= 3 }
    let answers = server.messages(on: 1).dropFirst().map { message -> String? in
        let response = ((parse(message.text)?["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first
        return (response?["response"] as? [String: Any])?["result"] as? String
    }
    #expect(Array(answers.prefix(2)) == ["one", "two"])

    await talk.close()
    try await waitDone(log)
    try await Task.sleep(for: .milliseconds(200))
    #expect(server.connectionCount() == 2)
}

@Test func refusedHandleGetsOneTryWithoutIt() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }

    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"old-handle"},"goAway":{"timeLeft":"10s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }

    try await poll { server.messages(on: 1).count == 1 }
    let firstTry = try #require(parse(server.messages(on: 1)[0].text)?["setup"] as? [String: Any])
    #expect((firstTry["sessionResumption"] as? [String: Any])?["handle"] as? String == "old-handle")
    server.drop(1)

    try await poll { server.messages(on: 2).count == 1 }
    #expect(server.connectionCount() == 3)
    let fallback = try #require(parse(server.messages(on: 2)[0].text)?["setup"] as? [String: Any])
    #expect((fallback["sessionResumption"] as? [String: Any])?.isEmpty == true)
    server.send(#"{"setupComplete":{}}"#, to: 2)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }

    await talk.close()
    try await waitDone(log)
}

@Test func noNetworkKeepsTheHandleForTheNextTry() async throws {
    let server = FakeServer()
    let port = try await server.start()
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    var later: FakeServer?
    defer {
        reader.cancel()
        server.stop()
        later?.stop()
    }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-net"},"goAway":{"timeLeft":"1s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }
    // The first try finds no network; bring the line back before the next try.
    server.stop()
    try await Task.sleep(for: .milliseconds(800))
    let again = FakeServer()
    later = again
    _ = try await again.start(port: port)
    try await poll(timeout: .seconds(5)) { again.messages(on: 0).count >= 1 }
    let setup = try #require(parse(again.messages(on: 0)[0].text)?["setup"] as? [String: Any])
    let resumption = try #require(setup["sessionResumption"] as? [String: Any])
    #expect(resumption["handle"] as? String == "resume-net")
    await talk.close()
    try await waitDone(log)
}

@Test func waitingIsCappedAtTwenty() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }

    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    server.send(#"{"goAway":{"timeLeft":"50s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }
    for index in 0..<25 {
        await talk.answer(id: "id\(index)", name: "open_app", result: "r\(index)")
    }
    try await poll { server.messages(on: 1).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await poll { server.messages(on: 1).count >= 21 }
    try await Task.sleep(for: .milliseconds(250))
    #expect(server.messages(on: 1).count == 21)
    let ids = server.messages(on: 1).dropFirst().compactMap { message -> String? in
        ((parse(message.text)?["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first?["id"] as? String
    }
    #expect(ids == (0..<20).map { "id\($0)" })

    await talk.close()
    try await waitDone(log)
}

/// Answers a WebSocket handshake with a plain HTTP error, the way Google does for a bad key.
private final class RawHTTPServer: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-live-http-server")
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
            try await Task.sleep(for: .milliseconds(20))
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

private func httpRefusal(_ status: Int) async throws -> String {
    let server = RawHTTPServer(status: status)
    let port = try await server.start()
    defer { server.stop() }
    let talk = try LiveTalk(key: "key-with-bad-luck", instructions: "Be the voice.", tools: [], url: URL(string: "ws://127.0.0.1:\(port)/ws")!)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await waitDone(log, timeout: .seconds(5))
    return await log.failure ?? ""
}

@Test func refusedHandshakeNamesKeyAndQuota() async throws {
    #expect(try await httpRefusal(403) == "Google does not accept the Gemini key.")
    #expect(try await httpRefusal(400) == "Google does not accept the Gemini key.")
    #expect(try await httpRefusal(429) == "Google's free limit is reached for the moment. Try again in a minute.")
}

@Test func cancelledReaderClosesTheSocket() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)

    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    reader.cancel()
    try await Task.sleep(for: .milliseconds(150))
    server.send(#"{"goAway":{"timeLeft":"50s"}}"#, to: 0)
    try await Task.sleep(for: .milliseconds(800))
    #expect(server.connectionCount() == 1)
}

@Test func droppingTheStreamClosesTheSocket() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    var stream: AsyncThrowingStream<LiveEvent, any Error>? = await talk.start()
    let log = EventLog()
    let reader = readUntilReady(stream!, into: log)

    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    await reader.value
    stream = nil
    try await Task.sleep(for: .milliseconds(150))
    server.send(#"{"goAway":{"timeLeft":"50s"}}"#, to: 0)
    try await Task.sleep(for: .milliseconds(800))
    #expect(server.connectionCount() == 1)
}

@Test func unreachableServerSaysCheckInternet() async throws {
    let server = FakeServer()
    let port = try await server.start()
    server.stop()
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await waitDone(log)
    #expect(await log.failure == "I can't reach Google right now. Check your internet.")
}

// MARK: Shapes, arguments and call paths

@Test func wireSetupSendsShapedParameterAsGoogleSchema() throws {
    let shape = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "type": "array",
      "description": "",
      "minItems": 1,
      "maxItems": 4,
      "additionalProperties": false,
      "default": [],
      "items": {
        "type": "object",
        "additionalProperties": false,
        "properties": {
          "type": {"type": "string", "enum": ["open", "close"], "default": "open"},
          "name": {"type": "STRING", "description": "Which app."},
          "percent": {"type": "integer", "minimum": 0, "maximum": 100},
          "enter": {"type": "boolean"},
          "keys": {"type": "string", "minLength": 1},
          "extra": {
            "anyOf": [
              {"type": "string"},
              {"type": "object", "properties": {"pages": {"type": "array", "items": {"type": "number"}}}}
            ]
          }
        },
        "required": ["type"]
      }
    }
    """
    let own = #"{"type":"object","description":"Own words.","additionalProperties":false,"properties":{"x":{"type":"string","default":"y"}}}"#
    let tool = LiveTool(
        name: "quick_on_pc",
        description: "Do small steps.",
        parameters: [("steps", "The steps to do."), ("own", "Fallback words."), ("task", "The wish.")],
        optional: ["own"],
        shapes: ["steps": shape, "own": own]
    )
    let root = try #require(parse(String(decoding: LiveWire.setup(instructions: "Be brief.", tools: [tool]), as: UTF8.self)))
    let setup = try #require(root["setup"] as? [String: Any])
    let declaration = try #require(((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])?.first)
    #expect(declaration["name"] as? String == "quick_on_pc")
    #expect(declaration["behavior"] as? String == "NON_BLOCKING")
    let parameters = try #require(declaration["parameters"] as? [String: Any])
    #expect(parameters["required"] as? [String] == ["steps", "task"])
    let properties = try #require(parameters["properties"] as? [String: Any])
    #expect(properties.keys.sorted() == ["own", "steps", "task"])

    let steps = try #require(properties["steps"] as? [String: Any])
    #expect(steps["type"] as? String == "ARRAY")
    #expect(steps["description"] as? String == "The steps to do.")
    #expect(steps["minItems"] as? String == "1")
    #expect(steps["maxItems"] as? String == "4")
    #expect(steps["additionalProperties"] == nil)
    #expect(steps["$schema"] == nil)
    #expect(steps["default"] == nil)
    let items = try #require(steps["items"] as? [String: Any])
    #expect(items["type"] as? String == "OBJECT")
    #expect(items["additionalProperties"] == nil)
    #expect(items["required"] as? [String] == ["type"])
    let itemProperties = try #require(items["properties"] as? [String: Any])
    let namedType = try #require(itemProperties["type"] as? [String: Any])
    #expect(namedType["type"] as? String == "STRING")
    #expect(namedType["enum"] as? [String] == ["open", "close"])
    #expect(namedType["default"] == nil)
    let name = try #require(itemProperties["name"] as? [String: Any])
    #expect(name["type"] as? String == "STRING")
    #expect(name["description"] as? String == "Which app.")
    let percent = try #require(itemProperties["percent"] as? [String: Any])
    #expect(percent["type"] as? String == "INTEGER")
    #expect(percent["minimum"] as? Int == 0)
    #expect(percent["maximum"] as? Int == 100)
    #expect((itemProperties["enter"] as? [String: Any])?["type"] as? String == "BOOLEAN")
    let keys = try #require(itemProperties["keys"] as? [String: Any])
    #expect(keys["type"] as? String == "STRING")
    #expect(keys["minLength"] as? String == "1")
    let extra = try #require(itemProperties["extra"] as? [String: Any])
    let branches = try #require(extra["anyOf"] as? [[String: Any]])
    #expect(branches.count == 2)
    #expect(branches.first?["type"] as? String == "STRING")
    #expect(branches.last?["type"] as? String == "OBJECT")
    let pages = try #require((branches.last?["properties"] as? [String: Any])?["pages"] as? [String: Any])
    #expect(pages["type"] as? String == "ARRAY")
    #expect((pages["items"] as? [String: Any])?["type"] as? String == "NUMBER")

    let ownProperty = try #require(properties["own"] as? [String: Any])
    #expect(ownProperty["type"] as? String == "OBJECT")
    #expect(ownProperty["description"] as? String == "Own words.")
    #expect(ownProperty["additionalProperties"] == nil)
    let ownX = try #require((ownProperty["properties"] as? [String: Any])?["x"] as? [String: Any])
    #expect(ownX["type"] as? String == "STRING")
    #expect(ownX["default"] == nil)

    let task = try #require(properties["task"] as? [String: Any])
    #expect(task["type"] as? String == "STRING")
    #expect(task["description"] as? String == "The wish.")
}

@Test func brokenShapeTextFallsBackToPlainStringAndKeepsTool() throws {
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
    let root = try #require(parse(String(decoding: LiveWire.setup(instructions: "Be brief.", tools: [tool]), as: UTF8.self)))
    let setup = try #require(root["setup"] as? [String: Any])
    let declaration = try #require(((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])?.first)
    #expect(declaration["name"] as? String == "quick_on_pc")
    #expect((declaration["parameters"] as? [String: Any])?["required"] as? [String] == parameters.map(\.name))
    let properties = try #require((declaration["parameters"] as? [String: Any])?["properties"] as? [String: Any])
    #expect(properties.count == parameters.count)
    for index in broken.indices {
        let plain = try #require(properties["p\(index)"] as? [String: Any])
        #expect(plain.keys.sorted() == ["description", "type"])
        #expect(plain["type"] as? String == "STRING")
        #expect(plain["description"] as? String == "Words \(index).")
    }
    let steps = try #require(properties["steps"] as? [String: Any])
    #expect(steps["type"] as? String == "ARRAY")
    #expect((steps["items"] as? [String: Any])?["type"] as? String == "STRING")
}

@Test func wireWordsKeepsArrayAndObjectJsonIntact() throws {
    let raw = #"""
    {"steps":[{"do":"type","words":"say \"hi\"\nनमस्ते 😀 https://example.com/a/b","percent":30,"enter":true,"pages":1.5},[1,[2,true,null]]],"task":"{\"already\":\"json\"}","sure":"yes"}
    """#
    let object = try #require((try JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any])
    let stepsText = LiveWire.words(try #require(object["steps"]))
    #expect(!stepsText.contains("\\/"))
    #expect(stepsText.contains("https://example.com/a/b"))
    #expect(stepsText.contains("नमस्ते"))
    #expect(stepsText.contains("😀"))
    #expect(stepsText.contains("\"percent\":30"))
    #expect(stepsText.contains("\"enter\":true"))
    #expect(!stepsText.contains("\"enter\":\"true\""))
    let back = try JSONSerialization.jsonObject(with: Data(stepsText.utf8))
    let again = try JSONSerialization.data(withJSONObject: back, options: [.sortedKeys, .withoutEscapingSlashes])
    #expect(String(decoding: again, as: UTF8.self) == stepsText)
    #expect(LiveWire.words(try #require(object["task"])) == #"{"already":"json"}"#)
    #expect(LiveWire.words("https://example.com/a/b") == "https://example.com/a/b")
    #expect(LiveWire.words(30) == "30")
    #expect(LiveWire.words(1.5) == "1.5")
    #expect(LiveWire.words(true) == "true")
    #expect(LiveWire.words(NSNull()) == "null")

    let frame = try JSONSerialization.data(withJSONObject: ["toolCall": ["functionCalls": [["id": "c1", "name": "quick_on_pc", "args": object]]]])
    let read = try LiveWire.read(frame)
    guard case .call(let id, let name, let arguments)? = read.events.first else {
        Issue.record("No call event.")
        return
    }
    #expect(id == "c1" && name == "quick_on_pc")
    #expect(arguments["steps"] == stepsText)
    #expect(arguments["task"] == #"{"already":"json"}"#)
    #expect(arguments["sure"] == "yes")
}

@Test func wireAnswerSchedulesKnownValuesAndCarriesHardText() throws {
    func answer(_ when: String, _ result: String = "ok") throws -> (raw: String, response: [String: Any]) {
        let raw = String(decoding: LiveWire.answer(id: "c1", name: "quick_on_pc", result: result, when: when), as: UTF8.self)
        let root = try #require(parse(raw))
        let response = try #require(((root["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
        return (raw, response)
    }
    #expect((try answer("WHEN_IDLE").response["scheduling"] as? String) == "WHEN_IDLE")
    #expect((try answer("SILENT").response["scheduling"] as? String) == "SILENT")
    #expect((try answer("INTERRUPT").response["scheduling"] as? String) == "INTERRUPT")
    #expect((try answer("silent").response["scheduling"] as? String) == "SILENT")
    #expect((try answer("interrupt").response["scheduling"] as? String) == "INTERRUPT")
    #expect((try answer("later").response["scheduling"] as? String) == "WHEN_IDLE")
    #expect((try answer("").response["scheduling"] as? String) == "WHEN_IDLE")

    let long = "He said \"hi\"\nनमस्ते 😀\t\\ " + String(repeating: "a/b ", count: 1300)
    #expect(long.count > 5000)
    let sent = try answer("WHEN_IDLE", long)
    #expect(sent.response["id"] as? String == "c1")
    #expect(sent.response["name"] as? String == "quick_on_pc")
    #expect((sent.response["response"] as? [String: Any])?["result"] as? String == long)
    #expect(!sent.raw.contains("\\/"))
}

@Test func googleTwoCallsInOneMessageAreBothDeliveredAndAnswered() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    let frame = #"{"toolCall":{"functionCalls":[{"id":"c1","name":"open_app","args":{"name":"Notepad"}},{"id":"c2","name":"quick_on_pc","args":{"steps":[{"do":"type","words":"hello \"you\"\nनमस्ते 😀"}],"task":"write hello","sure":"yes"}}]}}"#
    server.send(frame, to: 0)
    let events = try await log.until { events in events.filter { if case .call = $0 { true } else { false } }.count == 2 }
    let calls = events.filter { if case .call = $0 { true } else { false } }
    guard calls.count == 2,
          case .call(id: "c1", name: "open_app", arguments: let first) = calls[0],
          case .call(id: "c2", name: "quick_on_pc", arguments: let second) = calls[1] else {
        Issue.record("Unexpected calls: \(calls)")
        return
    }
    #expect(first == ["name": "Notepad"])
    #expect(second["task"] == "write hello" && second["sure"] == "yes")
    let stepsText = try #require(second["steps"])
    let steps = try #require((try JSONSerialization.jsonObject(with: Data(stepsText.utf8))) as? [[String: Any]])
    #expect(steps.count == 1)
    #expect(steps.first?["do"] as? String == "type")
    #expect(steps.first?["words"] as? String == "hello \"you\"\nनमस्ते 😀")

    await talk.answer(id: "c1", name: "open_app", result: "Opened.", when: "WHEN_IDLE")
    await talk.answer(id: "c2", name: "quick_on_pc", result: "Typed.", when: "silent")
    try await poll { server.messages(on: 0).filter { parse($0.text)?["toolResponse"] != nil }.count == 2 }
    let sent = server.messages(on: 0).compactMap { parse($0.text)?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }
    #expect(sent.map { $0["id"] as? String } == ["c1", "c2"])
    #expect(sent.map { ($0["response"] as? [String: Any])?["result"] as? String } == ["Opened.", "Typed."])
    #expect(sent.map { $0["scheduling"] as? String } == ["WHEN_IDLE", "SILENT"])

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

@Test func googleAnswerToCancelledCallIsDroppedUntilAskedAgain() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    server.send(#"{"toolCall":{"functionCalls":[{"id":"c1","name":"open_app","args":{"name":"Steam"}},{"id":"c2","name":"open_app","args":{"name":"Notepad"}}]}}"#, to: 0)
    _ = try await log.until { events in
        events.contains(.call(id: "c1", name: "open_app", arguments: ["name": "Steam"]))
            && events.contains(.call(id: "c2", name: "open_app", arguments: ["name": "Notepad"]))
    }
    server.send(#"{"toolCallCancellation":{"ids":["c1"]}}"#, to: 0)
    _ = try await log.until { $0.contains(.cancelled(["c1"])) }

    await talk.answer(id: "c1", name: "open_app", result: "Too late.", when: "WHEN_IDLE")
    await talk.answer(id: "c2", name: "open_app", result: "Opened.", when: "WHEN_IDLE")
    try await poll { server.messages(on: 0).contains { parse($0.text)?["toolResponse"] != nil } }
    try await Task.sleep(for: .milliseconds(200))
    let sent = server.messages(on: 0).compactMap { parse($0.text)?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }
    #expect(sent.compactMap { $0["id"] as? String } == ["c2"])
    #expect((sent.first?["response"] as? [String: Any])?["result"] as? String == "Opened.")

    // Asked again with the same id: the call is live once more.
    server.send(#"{"toolCall":{"functionCalls":[{"id":"c1","name":"open_app","args":{"name":"Steam"}}]}}"#, to: 0)
    _ = try await log.until { events in events.filter { if case .call(let id, _, _) = $0 { return id == "c1" } else { return false } }.count == 2 }
    await talk.answer(id: "c1", name: "open_app", result: "Opened now.", when: "INTERRUPT")
    try await poll { server.messages(on: 0).contains { message in
        let responses = (parse(message.text)?["toolResponse"] as? [String: Any]).flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] } ?? []
        return responses.contains { $0["id"] as? String == "c1" }
    } }
    let last = server.messages(on: 0).compactMap { parse($0.text)?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }.last
    #expect((last?["response"] as? [String: Any])?["result"] as? String == "Opened now.")
    #expect(last?["scheduling"] as? String == "INTERRUPT")

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

@Test func googleCallAroundResumeIsAnsweredOnTheResumedLine() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    // A call arrives with the go-away; its answer is given while the line reconnects.
    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-7"},"toolCall":{"functionCalls":[{"id":"c0","name":"open_app","args":{"name":"Steam"}}]},"goAway":{"timeLeft":"20s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.call(id: "c0", name: "open_app", arguments: ["name": "Steam"])) && $0.contains(.reconnecting) }
    await talk.answer(id: "c0", name: "open_app", result: "Steam opened.", when: "WHEN_IDLE")

    try await poll { server.messages(on: 1).count == 1 }
    let setup = try #require(parse(server.messages(on: 1)[0].text)?["setup"] as? [String: Any])
    #expect((setup["sessionResumption"] as? [String: Any])?["handle"] as? String == "resume-7")
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await poll { server.messages(on: 1).count >= 2 }
    let resumed = server.messages(on: 1).dropFirst().compactMap { parse($0.text)?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }
    #expect(resumed.first?["id"] as? String == "c0")
    #expect((resumed.first?["response"] as? [String: Any])?["result"] as? String == "Steam opened.")

    // A call that comes right after the session resumed is delivered and answered on the same line.
    server.send(#"{"toolCall":{"functionCalls":[{"id":"c1","name":"quick_on_pc","args":{"steps":[{"do":"scroll_down"}],"task":"scroll down","sure":"yes"}}]}}"#, to: 1)
    let events = try await log.until { events in events.contains { if case .call(let id, _, _) = $0 { return id == "c1" } else { return false } } }
    let call = events.compactMap { event -> [String: String]? in
        if case .call(let id, let name, let arguments) = event, id == "c1", name == "quick_on_pc" { return arguments }
        return nil
    }.last
    let arguments = try #require(call)
    #expect(arguments["task"] == "scroll down")
    let stepsText = try #require(arguments["steps"])
    let steps = try #require((try JSONSerialization.jsonObject(with: Data(stepsText.utf8))) as? [[String: Any]])
    #expect(steps.first?["do"] as? String == "scroll_down")

    await talk.answer(id: "c1", name: "quick_on_pc", result: "Scrolled.", when: "WHEN_IDLE")
    try await poll { server.messages(on: 1).contains { message in
        let responses = (parse(message.text)?["toolResponse"] as? [String: Any]).flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] } ?? []
        return responses.contains { $0["id"] as? String == "c1" }
    } }

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

@Test func googleLongAnswerWithQuotesAndBreaksArrivesWhole() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    let result = "He said \"hi\"\nनमस्ते 😀\t\\ " + String(repeating: "a/b ", count: 1300)
    #expect(result.count > 5000)
    await talk.answer(id: "c9", name: "quick_on_pc", result: result, when: "WHEN_IDLE")
    try await poll { server.messages(on: 0).contains { parse($0.text)?["toolResponse"] != nil } }
    let message = try #require(server.messages(on: 0).last { parse($0.text)?["toolResponse"] != nil })
    #expect(!message.text.contains("\\/"))
    let root = try #require(parse(message.text))
    let response = try #require(((root["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
    #expect((response["response"] as? [String: Any])?["result"] as? String == result)

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

// MARK: Pictures in answers and context compression

private func checkPictureTurn(_ text: String, result: String, picture: Data, complete: Bool = true) throws {
    let root = try #require(parse(text))
    #expect(Set(root.keys) == ["clientContent"])
    let content = try #require(root["clientContent"] as? [String: Any])
    #expect(content["turnComplete"] as? Bool == complete)
    let turns = try #require(content["turns"] as? [[String: Any]])
    #expect(turns.count == 1)
    let turn = try #require(turns.first)
    #expect(turn["role"] as? String == "user")
    let parts = try #require(turn["parts"] as? [[String: Any]])
    #expect(parts.count == 2)
    #expect(parts.first?["text"] as? String == "[From the app, not the owner] " + result + "\nThe numbered screen.")
    let inline = try #require(parts.last?["inlineData"] as? [String: Any])
    #expect(inline["mimeType"] as? String == "image/jpeg")
    #expect(inline["data"] as? String == picture.base64EncodedString())
}

@Test func wireAnswerWithPictureIsByteForByte() throws {
    let noPicture = LiveWire.answer(id: "c1", name: "act", result: "Opened.", when: "SILENT")
    let explicitNil = LiveTalk.Outbound.response(id: "c1", name: "act", result: "Opened.", when: "SILENT", picture: nil).data
    #expect(noPicture == explicitNil)
    let expectedNoPicture = try JSONSerialization.data(withJSONObject: [
        "toolResponse": ["functionResponses": [[
            "id": "c1", "name": "act", "response": ["result": "Opened."], "scheduling": "SILENT",
        ]]]
    ], options: [.sortedKeys, .withoutEscapingSlashes])
    #expect(noPicture == expectedNoPicture)
    let text = String(decoding: noPicture, as: UTF8.self)
    #expect(!text.contains("parts"))

    let picture = Data([0xFF, 0xD8, 0x11, 0x22, 0x33, 0xFF, 0xD9])
    for when in ["SILENT", "WHEN_IDLE", "INTERRUPT"] {
        let item = LiveTalk.Outbound.response(id: "c1", name: "act", result: "Opened.", when: when, picture: picture)
        let expected = try JSONSerialization.data(withJSONObject: [
            "toolResponse": ["functionResponses": [[
                "id": "c1", "name": "act", "response": ["result": "Done; the result and the picture follow."], "scheduling": "SILENT",
            ]]]
        ], options: [.sortedKeys, .withoutEscapingSlashes])
        #expect(item.data == expected)
        let turn = try #require(item.followUp)
        try checkPictureTurn(String(decoding: turn, as: UTF8.self), result: "Opened.", picture: picture, complete: when != "SILENT")
    }
    let defaults = try #require(parse(String(decoding: LiveWire.answer(id: "c2", name: "plan", result: "x", when: "later"), as: UTF8.self)))
    let defaultResponse = try #require(((defaults["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
    #expect(defaultResponse["scheduling"] as? String == "WHEN_IDLE")
    #expect(defaultResponse["parts"] == nil)
}

@Test func wireSetupCompressionSwitch() throws {
    let plain = LiveWire.setup(instructions: "Be brief.", tools: [])
    let off = LiveWire.setup(instructions: "Be brief.", tools: [], compress: false)
    #expect(plain == off)
    let plainRoot = try #require(parse(String(decoding: plain, as: UTF8.self)))
    let plainSetup = try #require(plainRoot["setup"] as? [String: Any])
    #expect(plainSetup["contextWindowCompression"] == nil)

    let on = LiveWire.setup(instructions: "Be brief.", tools: [], compress: true)
    let root = try #require(parse(String(decoding: on, as: UTF8.self)))
    let setup = try #require(root["setup"] as? [String: Any])
    let compression = try #require(setup["contextWindowCompression"] as? [String: Any])
    #expect(compression.keys.sorted() == ["slidingWindow", "triggerTokens"])
    #expect(compression["triggerTokens"] as? String == "24000")
    let window = try #require(compression["slidingWindow"] as? [String: Any])
    #expect(window["targetTokens"] as? String == "12000")
    #expect((setup["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]] != nil)
    #expect(setup["model"] as? String == "models/gemini-4-live")
}

@Test func liveAnswerCarriesPictureAndEmptyAnswerDoesNot() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url, compress: true)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }

    try await poll { server.messages(on: 0).count == 1 }
    let setup = try #require(parse(server.messages(on: 0)[0].text)?["setup"] as? [String: Any])
    let compression = try #require(setup["contextWindowCompression"] as? [String: Any])
    #expect(compression["triggerTokens"] as? String == "24000")
    #expect((compression["slidingWindow"] as? [String: Any])?["targetTokens"] as? String == "12000")
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    let jpeg = Data([0xFF, 0xD8, 0x11, 0x22, 0xFF, 0xD9])
    await talk.answer(id: "c1", name: "act", result: "Opened Notepad.", when: "WHEN_IDLE", picture: jpeg)
    await talk.answer(id: "c2", name: "act", result: "Clicked.", when: "SILENT")
    try await poll { server.messages(on: 0).filter { parse($0.text)?["toolResponse"] != nil }.count == 2 }
    let sent = server.messages(on: 0).compactMap { parse($0.text)?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }
    #expect(sent.compactMap { $0["id"] as? String } == ["c1", "c2"])
    let first = try #require(sent.first)
    #expect(first["parts"] == nil)
    #expect(first["scheduling"] as? String == "SILENT")
    #expect((first["response"] as? [String: Any])?["result"] as? String == "Done; the result and the picture follow.")
    #expect(server.messages(on: 0).count == 4)
    try checkPictureTurn(server.messages(on: 0)[2].text, result: "Opened Notepad.", picture: jpeg)
    let second = try #require(sent.last)
    #expect(second["parts"] == nil)
    #expect((second["response"] as? [String: Any])?["result"] as? String == "Clicked.")

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

@Test func liveWaitingAnswersKeepOnlyTheNewestPicture() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }

    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }
    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-9"},"goAway":{"timeLeft":"50s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }

    let firstPicture = Data([1, 1, 1])
    let newPicture = Data([2, 2, 2])
    await talk.answer(id: "a1", name: "act", result: "one", when: "WHEN_IDLE", picture: firstPicture)
    await talk.answer(id: "a2", name: "act", result: "two", when: "WHEN_IDLE")
    await talk.answer(id: "a3", name: "act", result: "three", when: "WHEN_IDLE", picture: newPicture)

    try await poll { server.messages(on: 1).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await poll { server.messages(on: 1).count >= 5 }
    let sent = server.messages(on: 1).dropFirst().compactMap { parse($0.text)?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }
    #expect(sent.compactMap { $0["id"] as? String } == ["a1", "a2", "a3"])
    #expect(sent.compactMap { ($0["response"] as? [String: Any])?["result"] as? String } == ["one", "two", "Done; the result and the picture follow."])
    #expect(sent[0]["parts"] == nil)
    #expect(sent[1]["parts"] == nil)
    #expect(sent[2]["parts"] == nil)
    #expect(server.messages(on: 1).count == 5)
    try checkPictureTurn(server.messages(on: 1)[4].text, result: "three", picture: newPicture)

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

// MARK: A session closes while a call of the desk is open

@Test func resumeDuringOpenPlanCallAnswersOnResumedLine() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-plan"},"toolCall":{"functionCalls":[{"id":"p1","name":"plan","args":{"wish":"Open Notepad"}}]}}"#, to: 0)
    _ = try await log.until { $0.contains(.call(id: "p1", name: "plan", arguments: ["wish": "Open Notepad"])) }
    server.send(#"{"goAway":{"timeLeft":"1s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }

    try await poll { server.messages(on: 1).count >= 1 }
    let setup = try #require(parse(server.messages(on: 1)[0].text)?["setup"] as? [String: Any])
    #expect((setup["sessionResumption"] as? [String: Any])?["handle"] as? String == "resume-plan")
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }

    let picture = Data([0xFF, 0xD8, 0x11, 0x22, 0xFF, 0xD9])
    await talk.answer(id: "p1", name: "plan", result: "Look at this.", when: "WHEN_IDLE", picture: picture)
    try await poll { server.messages(on: 1).contains { parse($0.text)?["toolResponse"] != nil } }
    let sent = server.messages(on: 1).compactMap { parse($0.text)?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }
    #expect(sent.count == 1)
    #expect(sent.first?["id"] as? String == "p1")
    #expect((sent.first?["response"] as? [String: Any])?["result"] as? String == "Done; the result and the picture follow.")
    #expect(sent.first?["parts"] == nil)
    try await poll { server.messages(on: 1).count >= 3 }
    try checkPictureTurn(server.messages(on: 1)[2].text, result: "Look at this.", picture: picture)
    #expect(server.messages(on: 0).count == 1)

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

@Test func resumedReconnectKeepsTellAndPictureOrder() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"h-order"},"toolCall":{"functionCalls":[{"id":"a1","name":"act","args":{"see":"screen","point":"1"}}]},"goAway":{"timeLeft":"1s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.call(id: "a1", name: "act", arguments: ["see": "screen", "point": "1"])) && $0.contains(.reconnecting) }
    await talk.tell("[From the app, not the owner] one")
    await talk.answer(id: "a1", name: "act", result: "Stepped.", when: "WHEN_IDLE", picture: Data([7, 8]))
    await talk.tell("[From the app, not the owner] two")

    try await poll { server.messages(on: 1).count >= 1 }
    let setup = try #require(parse(server.messages(on: 1)[0].text)?["setup"] as? [String: Any])
    #expect((setup["sessionResumption"] as? [String: Any])?["handle"] as? String == "h-order")
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await poll { server.messages(on: 1).count >= 5 }
    let sent = server.messages(on: 1).dropFirst().map(\.text)
    #expect(sent.count == 4)
    #expect(parse(sent[0])?["realtimeInput"] != nil)
    #expect((((parse(sent[0])?["realtimeInput"] as? [String: Any])?["text"]) as? String) == "[From the app, not the owner] one")
    let response = try #require(((parse(sent[1])?["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
    #expect(response["id"] as? String == "a1")
    #expect((response["response"] as? [String: Any])?["result"] as? String == "Done; the result and the picture follow.")
    #expect(response["parts"] == nil)
    try checkPictureTurn(sent[2], result: "Stepped.", picture: Data([7, 8]))
    #expect((((parse(sent[3])?["realtimeInput"] as? [String: Any])?["text"]) as? String) == "[From the app, not the owner] two")

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

@Test func freshReconnectDuringOpenCallsReportsInsteadOfAnsweringOldSession() async throws {
    let server = FakeServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = EventLog()
    let reader = collect(stream, into: log)
    defer { reader.cancel() }
    try await poll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"h-gone"},"toolCall":{"functionCalls":[{"id":"p1","name":"plan","args":{"wish":"Open Notepad"}},{"id":"p2","name":"act","args":{"see":"screen","point":"1"}}]}}"#, to: 0)
    _ = try await log.until { events in
        events.contains(.call(id: "p1", name: "plan", arguments: ["wish": "Open Notepad"]))
            && events.contains(.call(id: "p2", name: "act", arguments: ["see": "screen", "point": "1"]))
    }
    server.send(#"{"goAway":{"timeLeft":"1s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }
    // One answer and one text wait during the reconnect; the other answer comes after the fresh session is up.
    await talk.tell("[From the app, not the owner] early")
    await talk.answer(id: "p2", name: "act", result: "Stepped.", when: "WHEN_IDLE", picture: Data([9, 9]))

    try await poll { server.messages(on: 1).count >= 1 }
    let resume = try #require(parse(server.messages(on: 1)[0].text)?["setup"] as? [String: Any])
    #expect((resume["sessionResumption"] as? [String: Any])?["handle"] as? String == "h-gone")
    // The resume is refused: the line falls back to a fresh session.
    server.drop(1)
    try await poll { server.messages(on: 2).count >= 1 }
    let fresh = try #require(parse(server.messages(on: 2)[0].text)?["setup"] as? [String: Any])
    #expect((fresh["sessionResumption"] as? [String: Any])?.isEmpty == true)
    server.send(#"{"setupComplete":{}}"#, to: 2)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }

    await talk.answer(id: "p1", name: "plan", result: "Look at this.", when: "WHEN_IDLE", picture: Data([1, 1]))
    await talk.tell("[From the app, not the owner] late")
    try await poll { server.messages(on: 2).count >= 5 }
    let sent = server.messages(on: 2).dropFirst().map(\.text)
    #expect(sent.count == 4)
    // A fresh session never made those calls, so nothing is a function response on it.
    #expect(!sent.contains { parse($0)?["toolResponse"] != nil })
    let texts = sent.compactMap { text -> String? in
        (parse(text)?["realtimeInput"] as? [String: Any])?["text"] as? String
    }
    #expect(texts.count == 4)
    #expect(texts[0] == "[From the app, not the owner] early")
    #expect(texts[1].hasPrefix("[From the app, not the owner] "))
    #expect(texts[1].contains("act") && texts[1].contains("Stepped."))
    #expect(texts[2].hasPrefix("[From the app, not the owner] "))
    #expect(texts[2].contains("plan") && texts[2].contains("Look at this."))
    #expect(texts[3] == "[From the app, not the owner] late")
    #expect(server.messages(on: 0).count == 1)

    await talk.close()
    try await waitDone(log)
    #expect(await log.failure == nil)
}

@Suite struct LiveAnswerTests {
    @Test func onlyGeminiFourUsesFasterSpeechDetection() throws {
        for model in [LiveWire.model, "gemini-4-live", "models/gemini-3-live"] {
            let data = LiveWire.setup(instructions: "", tools: [], model: model)
            let setup = try #require(parse(String(decoding: data, as: UTF8.self))?["setup"] as? [String: Any])
            if model.contains("3-live") {
                #expect(setup["realtimeInputConfig"] == nil)
                continue
            }
            let config = try #require(setup["realtimeInputConfig"] as? [String: Any])
            let detection = try #require(config["automaticActivityDetection"] as? [String: Any])
            #expect(detection["startOfSpeechSensitivity"] as? String == "START_SENSITIVITY_HIGH")
            #expect(detection["prefixPaddingMs"] as? Int == 300)
            #expect(detection["silenceDurationMs"] as? Int == 500)
        }
    }

    @Test func generationStartsAndEndsWithoutWaitingForTurnComplete() throws {
        func generating(_ json: String) throws -> Bool? { try LiveWire.read(Data(json.utf8)).generating }
        #expect(try generating(#"{"serverContent":{"inputTranscription":{"text":"hello"}}}"#) == nil)
        #expect(try generating(#"{"serverContent":{"modelTurn":{"parts":[]}}}"#) == true)
        #expect(try generating(#"{"serverContent":{"outputTranscription":{"text":"hello"}}}"#) == true)
        #expect(try generating(#"{"toolCall":{"functionCalls":[{"id":"1","name":"act"}]}}"#) == true)
        #expect(try generating(#"{"serverContent":{"generationComplete":true}}"#) == false)
        #expect(try generating(#"{"serverContent":{"turnComplete":true}}"#) == false)
        #expect(try generating(#"{"serverContent":{"interrupted":true}}"#) == false)
    }

    @Test func pictureInterruptionPreservesAudioButTheOwnerCanStillInterrupt() throws {
        var box = LiveTalk.Outbox()
        let audio = try LiveWire.read(Data(#"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm","data":"AQID"}}]}}}"#.utf8))
        let interruption = try LiveWire.read(Data(#"{"serverContent":{"interrupted":true,"turnComplete":true}}"#.utf8))
        _ = box.receive(audio, at: .now)
        box.sendingPicture()
        let ended = box.receive(interruption, at: .now)
        #expect(ended == [.turnDone])
        _ = box.receive(audio, at: .now)
        box.sendingPicture()
        box.ownerUntil = .now + .seconds(1)
        let stopped = box.receive(interruption, at: .now)
        #expect(stopped == [.interrupted, .turnDone])
    }

    @Test func modelTextCountsAsWordsWithoutReadingPrivateThoughts() throws {
        let data = Data(#"{"serverContent":{"modelTurn":{"parts":[{"thought":true,"text":"thinking"},{"text":"Done"}]},"turnComplete":true}}"#.utf8)
        let frame = try LiveWire.read(data)
        #expect(frame.events == [.said("Done"), .turnDone])
    }

    @Test func onlyPairsWaitForGenerationAndNeverPastTheirDeadline() throws {
        let now = ContinuousClock.now
        var box = LiveTalk.Outbox()
        box.generating = true
        box.speaking = true
        box.items = [
            .response(id: "a", name: "act", result: "one", when: "WHEN_IDLE", picture: Data([1]), now: now),
            .init(data: Data([2]), reliable: false),
            .response(id: "b", name: "plan", result: "two", when: "SILENT"),
        ]
        let sound = box.takeNext(at: now)
        #expect(sound?.data == Data([2]))
        let text = box.takeNext(at: now)
        #expect(text?.answer?.id == "b")
        let held = box.takeNext(at: now + .milliseconds(1499))
        #expect(held == nil)
        #expect(box.nextWake(at: now) == now + .milliseconds(1500))
        let sent = box.takeNext(at: now + .milliseconds(1500))
        let pair = try #require(sent)
        #expect(pair.answer?.id == "a" && pair.followUp != nil)
        box.items = [pair]
        box.generating = false
        box.ownerUntil = now + .seconds(2)
        let speaking = box.takeNext(at: now + .milliseconds(1600))
        #expect(speaking == nil)
        box.ownerUntil = nil
        let released = box.takeNext(at: now + .milliseconds(10))
        #expect(released?.followUp == pair.followUp)
    }

    @Test func aCallWithoutWordsHoldsNoAnswer() throws {
        let now = ContinuousClock.now
        var box = LiveTalk.Outbox()
        func frame(_ json: String) throws -> LiveWire.Frame { try LiveWire.read(Data(json.utf8)) }
        let call = try frame(#"{"toolCall":{"functionCalls":[{"id":"a","name":"act"}]}}"#)
        func pair() -> LiveTalk.Outbound { .response(id: "a", name: "act", result: "one", when: "WHEN_IDLE", picture: Data([1]), now: now) }
        _ = box.receive(call, at: now)
        box.items = [pair()]
        #expect(box.generating && box.nextWake(at: now) == nil)
        let sent = box.takeNext(at: now)
        #expect(sent?.followUp != nil)
        // While she speaks the picture still waits, or it would cut her off.
        _ = box.receive(try frame(#"{"serverContent":{"outputTranscription":{"text":"Opening it"}}}"#), at: now)
        box.items = [pair()]
        let held = box.takeNext(at: now)
        #expect(held == nil)
        _ = box.receive(try frame(#"{"serverContent":{"generationComplete":true}}"#), at: now)
        let after = box.takeNext(at: now)
        #expect(after != nil)
    }

    @Test func aNoisyRoomCannotHoldAnAnswerForEver() throws {
        let now = ContinuousClock.now
        var box = LiveTalk.Outbox()
        box.items = [.response(id: "a", name: "act", result: "one", when: "WHEN_IDLE", picture: Data([1]), now: now)]
        box.ownerUntil = now + .seconds(60)
        let held = box.takeNext(at: now + .milliseconds(5900))
        #expect(held == nil)
        #expect(box.nextWake(at: now) == now + .milliseconds(6000))
        let sent = box.takeNext(at: now + .milliseconds(6000))
        #expect(sent?.answer?.id == "a")
    }

    @Test func aResponseThatWentOutIsNotSentAgainWithItsTurn() throws {
        var box = LiveTalk.Outbox()
        let pair = LiveTalk.Outbound.response(id: "a", name: "act", result: "one", when: "WHEN_IDLE", picture: Data([1]))
        let turn = try #require(pair.followUp)
        box.sending = pair.onlyTurn(turn)
        box.keepUnsent()
        #expect(box.waiting.map(\.data) == [turn])
        #expect(box.waiting.first?.followUp == nil && box.waiting.first?.answer?.id == "a")
    }

    @Test func replayedActRunsOnlyOnceOnAResumedLine() throws {
        var box = LiveTalk.Outbox()
        let frame = try LiveWire.read(Data(#"{"toolCall":{"functionCalls":[{"id":"a","name":"act"}]}}"#.utf8))
        let first = box.receive(frame, at: .now)
        box.keepUnsent()
        let replay = box.receive(frame, at: .now)
        #expect(first == [.call(id: "a", name: "act", arguments: [:])])
        #expect(replay.isEmpty)
        box.dropAnswers(["a"])
        let requestedAgain = box.receive(frame, at: .now)
        #expect(requestedAgain == first)
        var orphaned: Set<String> = []
        box.orphanOldCalls(&orphaned)
        #expect(orphaned == ["a"])
        let fresh = box.receive(frame, at: .now)
        #expect(fresh == first)
    }

    @Test func replayAndCancellationKeepBothHalvesTogether() throws {
        var box = LiveTalk.Outbox()
        box.sending = .response(id: "a", name: "act", result: "first", when: "INTERRUPT", picture: Data([1]))
        box.items = [
            .init(data: Data([0]), reliable: false),
            .response(id: "b", name: "act", result: "second", when: "WHEN_IDLE", picture: Data([2]), closeUp: Data([3])),
        ]
        box.keepUnsent()
        #expect(box.waiting.count == 2)
        #expect(box.waiting.first?.data == LiveWire.answer(id: "a", name: "act", result: "first", when: "INTERRUPT"))
        #expect(box.waiting.first?.followUp == nil)
        #expect(box.waiting.last?.followUp == LiveWire.resultTurn(result: "second", when: "WHEN_IDLE", picture: Data([2]), closeUp: Data([3])))
        var orphaned: Set<String> = ["b"]
        box.orphanOldCalls(&orphaned)
        #expect(box.waiting.last?.data == LiveWire.text("[From the app, not the owner] act: second"))
        #expect(box.waiting.last?.followUp == nil)
        let pair = LiveTalk.Outbound.response(id: "c", name: "act", result: "third", when: "SILENT", picture: Data([1]))
        box.items.append(pair)
        box.waiting.append(pair)
        box.sending = pair
        box.dropAnswers(["c"])
        #expect(box.items.isEmpty && box.sending == nil && box.waiting.count == 2)
    }
}
