import CoreGraphics
import Foundation
import ImageIO
import Network
import Testing
@testable import VegaKit

// MARK: - Helpers

private func freshParse(_ text: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
}

private func freshPCM(_ samples: [Int16]) -> Data {
    var data = Data(capacity: samples.count * 2)
    for value in samples {
        let bits = UInt16(bitPattern: value)
        data.append(UInt8(bits & 0xFF))
        data.append(UInt8(bits >> 8))
    }
    return data
}

private func freshSilence(seconds: Double) -> Data {
    freshPCM([Int16](repeating: 0, count: Int(16000 * seconds)))
}

private func freshTone(seconds: Double, amplitude: Double, frequency: Double = 220) -> Data {
    let count = Int(16000 * seconds)
    var samples = [Int16](repeating: 0, count: count)
    for i in 0..<count {
        let value = sin(2 * Double.pi * frequency * Double(i) / 16000) * amplitude
        samples[i] = Int16(clamping: Int(value.rounded()))
    }
    return freshPCM(samples)
}

private func freshClick(amplitude: Double, milliseconds: Double) -> Data {
    let count = Int(16 * milliseconds)
    var samples = [Int16](repeating: 0, count: count)
    for i in 0..<count {
        samples[i] = i % 2 == 0 ? Int16(clamping: Int(amplitude)) : Int16(clamping: -Int(amplitude))
    }
    return freshPCM(samples)
}

private func freshVideos(on server: FreshServer, connection: Int) -> [Data] {
    server.messages(on: connection).compactMap { message in
        guard let root = freshParse(message.text),
              let input = root["realtimeInput"] as? [String: Any],
              let video = input["video"] as? [String: Any],
              let encoded = video["data"] as? String else { return nil }
        return Data(base64Encoded: encoded)
    }
}

private actor FreshLog {
    private(set) var events: [LiveEvent] = []
    private(set) var done = false

    func add(_ event: LiveEvent) { events.append(event) }
    func finish() { done = true }

    func until(_ predicate: @Sendable ([LiveEvent]) -> Bool, timeout: Duration = .seconds(10)) async throws -> [LiveEvent] {
        let start = ContinuousClock.now
        while true {
            if predicate(events) { return events }
            if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private func freshCollect(_ stream: AsyncThrowingStream<LiveEvent, any Error>, into log: FreshLog) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream { await log.add(event) }
        } catch {}
        await log.finish()
    }
}

private func freshPoll(timeout: Duration = .seconds(10), _ check: @Sendable () -> Bool) async throws {
    let start = ContinuousClock.now
    while !check() {
        if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

private func freshWaitDone(_ log: FreshLog, timeout: Duration = .seconds(10)) async throws {
    let start = ContinuousClock.now
    while !(await log.done) {
        if start.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor private func freshUntil(_ what: @MainActor () -> Bool, timeout: Duration = .seconds(10)) async throws {
    let start = ContinuousClock.now
    while !what() {
        if ContinuousClock.now - start > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// A tiny WebSocket server on 127.0.0.1 for the clean picture wire tests.
private final class FreshServer: @unchecked Sendable {
    struct Message: Sendable {
        let connection: Int
        let text: String
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-fresh-test-server")
    private var listener: NWListener?
    private var connections: [Int: NWConnection] = [:]
    private var nextConnection = 0
    private var port: UInt16?
    private var startFailure: String?
    private var _messages: [Message] = []

    func start() async throws -> UInt16 {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(queue) { _, _ in
            NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        params.allowLocalEndpointReuse = true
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
        let context = NWConnection.ContentContext(identifier: "vega-fresh-message", metadata: [meta])
        socket.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    func messages(on connection: Int? = nil) -> [Message] {
        lock.withLock { connection.map { wanted in _messages.filter { $0.connection == wanted } } ?? _messages }
    }

    func connectionCount() -> Int { lock.withLock { nextConnection } }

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

private final class FreshLine: LiveLine, @unchecked Sendable {
    struct Answer: Equatable, Sendable {
        let id: String, name: String, result: String, when: String, picture: Data?
    }

    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    let stream: AsyncThrowingStream<LiveEvent, any Error>
    private var _answers: [Answer] = []
    private var _shows: [Data] = []
    private var _closed = false

    init() {
        (stream, continuation) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
    }

    func start() async -> AsyncThrowingStream<LiveEvent, any Error> { stream }
    func send(sound: Data) async {}
    func tell(_ text: String) async {}
    func answer(id: String, name: String, result: String, when: String) async {}
    func answer(id: String, name: String, result: String, when: String, picture: Data?) async {
        lock.withLock { _answers.append(Answer(id: id, name: name, result: result, when: when, picture: picture)) }
    }
    func answer(id: String, name: String, result: String, when: String, picture: Data?, closeUp: Data?) async {
        lock.withLock { _answers.append(Answer(id: id, name: name, result: result, when: when, picture: picture)) }
    }
    func show(_ jpeg: Data) async { lock.withLock { _shows.append(jpeg) } }
    func close() async { lock.withLock { _closed = true } }
    func push(_ event: LiveEvent) { continuation.yield(event) }

    var answers: [Answer] { lock.withLock { _answers } }
    var shows: [Data] { lock.withLock { _shows } }
    var closed: Bool { lock.withLock { _closed } }
}

/// A voice with no pictures of its own: it keeps the default `show`.
private final class OtherLine: LiveLine, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    let stream: AsyncThrowingStream<LiveEvent, any Error>
    private(set) var closed = false

    init() {
        (stream, continuation) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
    }

    func start() async -> AsyncThrowingStream<LiveEvent, any Error> { stream }
    func send(sound: Data) async {}
    func tell(_ text: String) async {}
    func answer(id: String, name: String, result: String, when: String) async {}
    func close() async { closed = true }
}

@MainActor private final class CleanBox {
    var calls = 0
    var cancelled = 0
    var reasons: [AgentCleanReason] = []
    var picture = Data([7, 7])
}

// MARK: - Wire

@Test func wirePictureIsRealtimeVideoWithBase64JPEG() throws {
    let jpeg = Data([0xFF, 0xD8, 0x01, 0x02, 0x03, 0xFF, 0xD9])
    let root = try #require(freshParse(String(decoding: LiveWire.picture(jpeg), as: UTF8.self)))
    #expect(root.keys.sorted() == ["realtimeInput"])
    let input = try #require(root["realtimeInput"] as? [String: Any])
    #expect(input.keys.sorted() == ["video"])
    let video = try #require(input["video"] as? [String: Any])
    #expect(video.keys.sorted() == ["data", "mimeType"])
    #expect(video["mimeType"] as? String == "image/jpeg")
    #expect(video["data"] as? String == jpeg.base64EncodedString())
}

@Test func cleanPictureIsWholeScreenAt1280Wide() throws {
    let width = 1920, height = 1080
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.4, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let data = try #require(AgentClean.picture(image))
    #expect(data.starts(with: [0xFF, 0xD8]))
    #expect(data.count <= 250_000)
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    #expect(props?[kCGImagePropertyPixelWidth] as? Int == 1280)
    #expect(props?[kCGImagePropertyPixelHeight] as? Int == 720)
}

// MARK: - Speech start

@Test func speechStartTellsSpeechFromSilenceNoiseClicksAndEcho() {
    var detector = SpeechStart()
    var started = detector.feed(freshSilence(seconds: 1))
    #expect(!started)
    #expect(!detector.isSpeaking)

    detector = SpeechStart()
    started = detector.feed(freshTone(seconds: 1, amplitude: 120))
    #expect(!started)
    #expect(!detector.isSpeaking)

    detector = SpeechStart()
    started = detector.feed(freshTone(seconds: 0.4, amplitude: 4000))
    #expect(started)
    #expect(detector.isSpeaking)
    started = detector.feed(freshTone(seconds: 0.4, amplitude: 4000))
    #expect(!started)
    _ = detector.feed(freshSilence(seconds: 0.4))
    #expect(!detector.isSpeaking)
    started = detector.feed(freshTone(seconds: 0.3, amplitude: 4000))
    #expect(started)

    detector = SpeechStart()
    _ = detector.feed(freshTone(seconds: 0.6, amplitude: 120))
    #expect(!detector.isSpeaking)
    started = detector.feed(freshTone(seconds: 0.5, amplitude: 700))
    #expect(started)
    #expect(detector.isSpeaking)

    detector = SpeechStart()
    _ = detector.feed(freshSilence(seconds: 0.2))
    let click = freshClick(amplitude: 30_000, milliseconds: 5) + freshSilence(seconds: 0.4)
    started = detector.feed(click)
    #expect(!started)
    #expect(!detector.isSpeaking)

    detector = SpeechStart()
    _ = detector.feed(freshSilence(seconds: 0.2), whileVoiceSpeaks: true)
    started = detector.feed(freshTone(seconds: 0.4, amplitude: 3000), whileVoiceSpeaks: true)
    #expect(!started)
    #expect(!detector.isSpeaking)
    detector = SpeechStart()
    started = detector.feed(freshTone(seconds: 0.4, amplitude: 12_000), whileVoiceSpeaks: true)
    #expect(started)
    #expect(detector.isSpeaking)
}

// MARK: - Conversation limits and triggers

@Test @MainActor func cleanPicturesWaitAtLeastOneAndAHalfSeconds() async throws {
    let line = FreshLine()
    let box = CleanBox()
    var next = 0
    let app = AgentApp(clean: { _ in
        next += 1
        box.calls += 1
        return Data([UInt8(truncatingIfNeeded: next), 9])
    })
    let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300), agent: app)
    let runner = Task { await conversation.run() }
    defer { conversation.end() }
    line.push(.ready)
    try await freshUntil { conversation.state == .listening }

    line.push(.reconnecting)
    line.push(.ready)
    try await freshUntil { line.shows.count == 1 }
    line.push(.reconnecting)
    line.push(.ready)
    try await Task.sleep(for: .milliseconds(150))
    #expect(line.shows.count == 1)

    try await Task.sleep(for: .milliseconds(1550))
    line.push(.reconnecting)
    line.push(.ready)
    try await freshUntil { line.shows.count == 2 }
    conversation.end()
    _ = await runner.value
}

@Test @MainActor func cleanPicturesStopAtTwelvePerMinute() async throws {
    let line = FreshLine()
    let box = CleanBox()
    var next = 0
    let app = AgentApp(clean: { _ in
        next += 1
        box.calls += 1
        return Data([UInt8(truncatingIfNeeded: next), 9])
    })
    let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300), agent: app)
    conversation.cleanGap = .milliseconds(10)
    let runner = Task { await conversation.run() }
    defer { conversation.end() }
    line.push(.ready)
    try await freshUntil { conversation.state == .listening }

    for _ in 0..<15 {
        line.push(.reconnecting)
        line.push(.ready)
        try await Task.sleep(for: .milliseconds(25))
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(line.shows.count == 12)
    #expect(box.calls == 12)
    conversation.end()
    _ = await runner.value
}

@Test @MainActor func speechStartShowsOneCleanPictureAndSkipsAnUnchangedScreen() async throws {
    let line = FreshLine()
    let box = CleanBox()
    let app = AgentApp(clean: { _ in
        box.calls += 1
        return box.picture
    })
    let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300), agent: app)
    conversation.cleanGap = .milliseconds(10)
    let runner = Task { await conversation.run() }
    defer { conversation.end() }
    line.push(.ready)
    try await freshUntil { conversation.state == .listening }

    let tone = freshTone(seconds: 0.3, amplitude: 4000)
    conversation.hears(tone)
    try await freshUntil { line.shows.count == 1 }
    #expect(line.shows == [Data([7, 7])])

    conversation.hears(freshSilence(seconds: 0.4))
    try await Task.sleep(for: .milliseconds(60))
    conversation.hears(tone)
    try await Task.sleep(for: .milliseconds(150))
    #expect(line.shows.count == 1)

    box.picture = Data([8, 8])
    conversation.hears(freshSilence(seconds: 0.4))
    try await Task.sleep(for: .milliseconds(60))
    conversation.hears(tone)
    try await freshUntil { line.shows.count == 2 }
    #expect(line.shows == [Data([7, 7]), Data([8, 8])])
    conversation.end()
    _ = await runner.value
}

@Test @MainActor func returningToAnEarlierScreenAfterANumberedPictureShowsItAgain() async throws {
    let line = FreshLine()
    let clean = Data([7, 7])
    let agent = AgentApp(
        begin: { _ in AgentReply(text: "New window.", jpeg: Data([9])) },
        clean: { _ in clean }
    )
    let conv = Conversation(line: line, app: .init(), agent: agent)
    conv.cleanGap = .zero
    let task = Task { await conv.run() }
    defer { conv.end() }
    line.push(.ready)
    try await freshUntil { conv.state == .listening }
    let tone = freshTone(seconds: 0.3, amplitude: 4000)
    conv.hears(tone)
    try await freshUntil { line.shows == [clean] }
    line.push(.heard("Look at the screen"))
    line.push(.call(id: "p", name: "plan", arguments: ["wish": "Look at the screen", "todo": "[\"Look\"]"]))
    try await freshUntil { line.answers.first?.picture == Data([9]) }
    conv.hears(freshSilence(seconds: 0.4))
    conv.hears(tone)
    try await freshUntil { line.shows == [clean, clean] }
    conv.end()
    await task.value
}

@Test @MainActor func aCleanPictureHeldBackByASecretFieldIsStillNeeded() async throws {
    let line = FreshLine(), box = CleanBox()
    var secret = true
    let agent = AgentApp(clean: { _ in box.calls += 1; return box.picture })
    let conv = Conversation(line: line, app: .init(secretOnScreen: { secret }), agent: agent)
    conv.cleanGap = .zero
    let task = Task { await conv.run() }
    defer { conv.end() }
    line.push(.ready)
    try await freshUntil { conv.state == .listening }
    let tone = freshTone(seconds: 0.3, amplitude: 4000)
    conv.hears(tone)
    try await freshUntil { box.calls == 1 }
    line.push(.call(id: "s", name: "task_status", arguments: [:]))
    try await freshUntil { line.answers.count == 1 }
    #expect(line.shows.isEmpty)
    secret = false
    conv.hears(tone)
    try await freshUntil { line.shows == [box.picture] }
    conv.end()
    await task.value
}

@Test @MainActor func aLostNumberedPictureLeadsToOneCleanPicture() async throws {
    let line = FreshLine()
    let box = CleanBox()
    let numbered = Data([9, 9, 9])
    let clean = Data([7, 7, 7])
    box.picture = clean
    let app = AgentApp(
        begin: { _ in AgentReply(text: "This is the screen now.", jpeg: numbered) },
        change: { _ in AgentReply(text: "Changed.", jpeg: numbered) },
        act: { _, _ in AgentReply(text: "Stepped.", jpeg: numbered) },
        clean: { reason in
            box.reasons.append(reason)
            box.calls += 1
            return box.picture
        }
    )
    let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300), agent: app)
    let runner = Task { await conversation.run() }
    defer { conversation.end() }
    line.push(.ready)
    try await freshUntil { conversation.state == .listening }

    line.push(.heard("What folders do you see?"))
    line.push(.call(id: "p1", name: "plan", arguments: ["wish": "Look at the screen", "todo": "[\"Look\"]"]))
    try await freshUntil { line.answers.count == 1 }
    #expect(line.answers[0].picture == numbered)

    line.push(.cancelled(["p1"]))
    try await freshUntil { line.shows.count == 1 }
    #expect(line.shows == [clean])
    #expect(box.reasons == [.lost])

    line.push(.cancelled(["another"]))
    try await Task.sleep(for: .milliseconds(100))
    #expect(line.shows.count == 1)
    #expect(box.calls == 1)
    conversation.end()
    _ = await runner.value
}

@Test @MainActor func otherVoicesGetNoCleanPictures() async throws {
    let line = FreshLine()
    let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300))
    let runner = Task { await conversation.run() }
    defer { conversation.end() }
    line.push(.ready)
    try await freshUntil { conversation.state == .listening }
    conversation.hears(freshTone(seconds: 0.2, amplitude: 4000))
    try await Task.sleep(for: .milliseconds(150))
    #expect(line.shows.isEmpty)

    let other = OtherLine()
    let voice: any LiveLine = other
    await voice.show(Data([1, 2, 3]))
    #expect(!other.closed)
    conversation.end()
    _ = await runner.value
}

@Test @MainActor func noCleanWorkIsLeftAfterTheTalkEnds() async throws {
    let line = FreshLine()
    let box = CleanBox()
    let app = AgentApp(clean: { _ in
        box.calls += 1
        try? await Task.sleep(for: .milliseconds(250))
        if Task.isCancelled { box.cancelled += 1 }
        return box.picture
    })
    let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300), agent: app)
    let runner = Task { await conversation.run() }
    line.push(.ready)
    try await freshUntil { conversation.state == .listening }
    conversation.hears(freshTone(seconds: 0.2, amplitude: 4000))
    try await freshUntil { box.calls == 1 }

    conversation.end()
    await runner.value
    try await Task.sleep(for: .milliseconds(350))
    #expect(line.shows.isEmpty)
    #expect(box.cancelled == 1)

    conversation.hears(freshTone(seconds: 0.2, amplitude: 4000))
    try await Task.sleep(for: .milliseconds(100))
    #expect(box.calls == 1)
    #expect(line.shows.isEmpty)
}

// MARK: - LiveTalk clean picture wire

@Test func liveTalkShowsPictureWhenReadyAndNeverResendsItAfterReconnect() async throws {
    let server = FreshServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = FreshLog()
    let reader = freshCollect(stream, into: log)
    defer { reader.cancel() }

    try await freshPoll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    let first = Data([1, 2, 3])
    await talk.show(first)
    try await freshPoll { freshVideos(on: server, connection: 0).count == 1 }
    #expect(freshVideos(on: server, connection: 0) == [first])

    server.send(#"{"goAway":{"timeLeft":"1s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }
    try await freshPoll { server.messages(on: 1).count >= 1 }
    let old = Data([4, 5])
    let newest = Data([6, 7])
    await talk.show(old)
    await talk.show(newest)
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await freshPoll { freshVideos(on: server, connection: 1).count == 1 }
    #expect(freshVideos(on: server, connection: 1) == [newest])

    try await Task.sleep(for: .milliseconds(200))
    #expect(freshVideos(on: server, connection: 1) == [newest])
    #expect(!freshVideos(on: server, connection: 1).contains(first))
    await talk.close()
    try await freshWaitDone(log)
}

@Test func liveTalkDropsAPictureThatWaitedLongerThanTwoSeconds() async throws {
    let server = FreshServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = FreshLog()
    let reader = freshCollect(stream, into: log)
    defer { reader.cancel() }

    try await freshPoll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    _ = try await log.until { $0.contains(.ready) }

    server.send(#"{"goAway":{"timeLeft":"1s"}}"#, to: 0)
    _ = try await log.until { $0.contains(.reconnecting) }
    try await freshPoll { server.messages(on: 1).count >= 1 }
    await talk.show(Data([8, 9]))
    try await Task.sleep(for: .milliseconds(2100))
    server.send(#"{"setupComplete":{}}"#, to: 1)
    _ = try await log.until { $0.filter { $0 == .ready }.count == 2 }
    try await Task.sleep(for: .milliseconds(200))
    #expect(freshVideos(on: server, connection: 1).isEmpty)

    await talk.close()
    try await freshWaitDone(log)
}

@Test func aSteadyNoiseIsNotSpeechForLongAndWordsAfterItAre() {
    func sound(_ level: Int16, seconds: Double) -> Data {
        var data = Data()
        for i in 0..<Int(16000 * seconds) {
            let v = UInt16(bitPattern: i % 2 == 0 ? level : -level)
            data.append(UInt8(v & 0xff)); data.append(UInt8(v >> 8))
        }
        return data
    }
    var speech = SpeechStart()
    _ = speech.feed(sound(500, seconds: 3))
    #expect(!speech.isSpeaking)
    let heard = speech.feed(sound(3000, seconds: 0.3))
    #expect(heard)
    #expect(speech.isSpeaking)
}

@Test func aNewFileNameIsAnotherScreenAndTheMousePointerIsNot() throws {
    func screen(_ boxes: [CGRect]) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for box in boxes { context.fill(box) }
        return try #require(context.makeImage())
    }
    // The strokes of a short name, and an arrow of the usual size.
    let name = (0..<12).map { CGRect(x: 400 + 8 * $0, y: 500, width: 3, height: 14) }
    let empty = AgentClean.fingerprint(try screen([]))
    #expect(!AgentClean.same(empty, AgentClean.fingerprint(try screen(name))))
    #expect(AgentClean.same(empty, empty))
    #expect(AgentClean.same(empty, AgentClean.fingerprint(try screen([CGRect(x: 800, y: 300, width: 8, height: 14)]))))
}
