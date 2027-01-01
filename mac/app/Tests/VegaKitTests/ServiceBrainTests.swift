import CoreGraphics
import Foundation
import ImageIO
import Network
import Testing
@testable import VegaKit

// MARK: Stub transport

/// A URLProtocol that answers from a script, so no test ever touches the network.
/// Each subclass has its own script, so the brain and voice suites can run side by side.
class ServiceStub: URLProtocol, @unchecked Sendable {
    struct Record: @unchecked Sendable {
        let request: URLRequest
        let body: Data
        var url: URL? { request.url }
        var method: String? { request.httpMethod }
        var host: String { request.url?.host() ?? "" }
        var path: String { request.url?.path ?? "" }
        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
    }

    enum Reply: @unchecked Sendable {
        case response(status: Int, headers: [String: String] = [:], body: Data = Data())
        case failure(any Error)
        /// Never answers.
        case silence
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var handler: (@Sendable (Record) -> Reply)?
        var records: [Record] = []
    }

    private final class Stores: @unchecked Sendable {
        private let lock = NSLock()
        private var boxes: [String: Box] = [:]
        func box(_ name: String) -> Box {
            lock.withLock {
                if let found = boxes[name] { return found }
                let made = Box()
                boxes[name] = made
                return made
            }
        }
    }

    private final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var value = 0
        func next() -> Int { lock.withLock { let now = value; value += 1; return now } }
    }

    private static let stores = Stores()
    class var storeName: String { "brain" }
    private class var box: Box { stores.box(storeName) }

    class func reset(_ handler: @escaping @Sendable (Record) -> Reply) {
        let box = Self.box
        box.lock.withLock {
            box.handler = handler
            box.records = []
        }
    }

    /// Answers one reply after another; the last reply repeats if more requests come.
    class func queue(_ replies: [Reply]) {
        let counter = Counter()
        reset { _ in
            let index = counter.next()
            return replies[min(index, replies.count - 1)]
        }
    }

    class var records: [Record] { Self.box.lock.withLock { Self.box.records } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let kind = type(of: self)
        let box = kind.box
        let record = Record(request: request, body: Self.body(of: request))
        let reply = box.lock.withLock { () -> Reply in
            box.records.append(record)
            return box.handler?(record) ?? .response(status: 500)
        }
        switch reply {
        case .response(let status, let headers, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .silence: break
        }
    }

    override func stopLoading() {}

    /// URLSession hands a custom protocol the body as a stream, not as Data.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// A tiny HTTP server on 127.0.0.1 that answers every request the same way and remembers what was asked.
/// Real sockets are used here so macOS's own redirect handling is part of the test.
final class TinyHTTPServer: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-service-test-http")
    private var listener: NWListener?
    private var status = 200
    private var headers: [String: String] = [:]
    private var body = Data()
    private var port: UInt16?
    private var startFailure: String?
    private var asked: [String] = []
    private var seen: [String] = []

    func reply(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        lock.withLock {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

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
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            var collected = buffer
            if let data { collected.append(data) }
            if let range = collected.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: collected[..<range.lowerBound], as: UTF8.self)
                let first = head.components(separatedBy: "\r\n").first ?? ""
                let parts = first.split(separator: " ")
                let path = parts.count > 1 ? String(parts[1]) : ""
                let (status, headers, body) = lock.withLock { () -> (Int, [String: String], Data) in
                    asked.append(path)
                    seen.append(head)
                    return (self.status, self.headers, self.body)
                }
                var answer = "HTTP/1.1 \(status) Status\r\n"
                var all = headers
                all["Content-Length"] = String(body.count)
                all["Connection"] = "close"
                for (name, value) in all { answer += "\(name): \(value)\r\n" }
                answer += "\r\n"
                var bytes = Data(answer.utf8)
                bytes.append(body)
                connection.send(content: bytes, completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            if done || error != nil {
                connection.cancel()
                return
            }
            receive(connection, buffer: collected)
        }
    }

    var paths: [String] { lock.withLock { asked } }
    var requests: [String] { lock.withLock { seen } }

    func stop() {
        lock.withLock {
            listener?.cancel()
            listener = nil
        }
    }
}

/// Remembers the waits asked for between retries, without waiting.
final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TimeInterval] = []
    var pause: ServicePause { { seconds in self.add(seconds) } }
    var values: [TimeInterval] { lock.withLock { stored } }
    private func add(_ seconds: TimeInterval) { lock.withLock { stored.append(seconds) } }
}

let testKey = "sk-secret-key-123456"

func textData(_ string: String) -> Data { Data(string.utf8) }

func jsonData(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

func okBody(_ words: String, tokens: Int = 10) -> Data {
    jsonData([
        "choices": [["message": ["content": words], "finish_reason": "stop"]],
        "usage": ["total_tokens": tokens],
    ])
}

func integer(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }

func failureReason(_ work: () async throws -> Any) async -> String? {
    do {
        _ = try await work()
        return nil
    } catch {
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

let noPause: ServicePause = { _ in }

func makeBrain(_ choice: BrainChoice, key: String = testKey, pauses: Pauses? = nil) -> ServiceBrain {
    ServiceBrain(choice: choice, key: key, pause: pauses?.pause ?? noPause, protocols: [ServiceStub.self])!
}

let openAIChoice = BrainChoice(format: .openai, address: "https://api.openai.com/v1", model: "gpt-4o")
let anthropicChoice = BrainChoice(format: .anthropic, address: "https://api.anthropic.com/v1", model: "claude-sonnet-4-5")
let commandCodeChoice = BrainChoice(format: .openai, address: "https://api.commandcode.ai/provider/v1", model: "deepseek/deepseek-v4.1-flash")

@Suite(.serialized) struct ServiceBrainTests {
    // MARK: Request bodies and headers

    @Test func prepareSendsAHeadRequest() async throws {
        ServiceStub.queue([.response(status: 200)])
        let brain = makeBrain(openAIChoice)
        await brain.prepare(system: "")
        let record = try #require(ServiceStub.records.first)
        #expect(record.method == "HEAD")
        #expect(record.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(ServiceStub.records.count == 1)
    }

    @Test func openAIAsksWithPictureThenFilmThenWords() async throws {
        ServiceStub.queue([.response(status: 200, body: okBody("Done.", tokens: 321))])
        let brain = makeBrain(openAIChoice)
        let shot = Data([1, 2, 3]), film = Data([4, 5])
        let thought = try await brain.think(system: "Be kind.", text: "Do it.", jpeg: shot, film: film, careful: true)
        #expect(thought.text == "Done.")
        #expect(thought.tokens == 321)

        let record = try #require(ServiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(record.header("Authorization") == "Bearer " + testKey)
        #expect(record.header("Content-Type") == "application/json")
        #expect(record.header("CommandCode-Session-Id") == nil)

        let body = try #require(record.json)
        #expect(body["model"] as? String == "gpt-4o")
        #expect(integer(body["max_tokens"]) == 8000)
        #expect(integer(body["temperature"]) == 0)
        #expect(body["reasoning_effort"] as? String == "medium")
        #expect(body["max_completion_tokens"] == nil)

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[0]["content"] as? String == "Be kind.")
        let content = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(content.count == 3)
        let first = try #require(content[0]["image_url"] as? [String: Any])
        #expect(first["url"] as? String == "data:image/jpeg;base64," + shot.base64EncodedString())
        let second = try #require(content[1]["image_url"] as? [String: Any])
        #expect(second["url"] as? String == "data:image/jpeg;base64," + film.base64EncodedString())
        #expect(content[2]["type"] as? String == "text")
        #expect(content[2]["text"] as? String == "Do it.")
    }

    @Test func notCarefulUsesLessRoomAndLowEffort() async throws {
        ServiceStub.queue([.response(status: 200, body: okBody("Ok"))])
        let brain = makeBrain(openAIChoice)
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: false)
        let body = try #require(ServiceStub.records.first?.json)
        #expect(integer(body["max_tokens"]) == 4000)
        #expect(body["reasoning_effort"] as? String == "low")
    }

    @Test func commandCodeNeverUsesOffEffort() async throws {
        ServiceStub.queue([.response(status: 200, body: okBody("Ok")), .response(status: 200, body: okBody("Ok"))])
        let brain = makeBrain(commandCodeChoice)
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: false)
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        let first = try #require(ServiceStub.records[0].json)
        let second = try #require(ServiceStub.records[1].json)
        #expect(first["reasoning_effort"] as? String == "low")
        #expect(integer(first["max_tokens"]) == 4000)
        #expect(second["reasoning_effort"] as? String == "medium")
        #expect(integer(second["max_tokens"]) == 8000)
    }

    @Test func anthropicOfficialHostBodyAndHeaders() async throws {
        ServiceStub.queue([.response(status: 200, body: jsonData([
            "content": [["type": "text", "text": "Hi there"]],
            "stop_reason": "end_turn",
            "usage": ["input_tokens": 5, "output_tokens": 2],
        ]))])
        let brain = makeBrain(anthropicChoice)
        let shot = Data([7, 8]), film = Data([9])
        let thought = try await brain.think(system: "SYS", text: "Words", jpeg: shot, film: film, careful: true)
        #expect(thought.text == "Hi there")
        #expect(thought.tokens == 7)

        let record = try #require(ServiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(record.header("x-api-key") == testKey)
        #expect(record.header("anthropic-version") == "2023-06-01")
        #expect(record.header("Authorization") == nil)
        #expect(record.header("Content-Type") == "application/json")

        let body = try #require(record.json)
        #expect(body["model"] as? String == "claude-sonnet-4-5")
        #expect(integer(body["max_tokens"]) == 8000)
        #expect(integer(body["temperature"]) == 0)
        #expect(body["reasoning_effort"] == nil)
        #expect(body["max_completion_tokens"] == nil)

        let system = try #require(body["system"] as? [[String: Any]])
        #expect(system.count == 1)
        #expect(system[0]["type"] as? String == "text")
        #expect(system[0]["text"] as? String == "SYS")
        let cache = try #require(system[0]["cache_control"] as? [String: Any])
        #expect(cache["type"] as? String == "ephemeral")

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        let content = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(content.count == 3)
        #expect(content[0]["type"] as? String == "image")
        let first = try #require(content[0]["source"] as? [String: Any])
        #expect(first["type"] as? String == "base64")
        #expect(first["media_type"] as? String == "image/jpeg")
        #expect(first["data"] as? String == shot.base64EncodedString())
        let second = try #require(content[1]["source"] as? [String: Any])
        #expect(second["data"] as? String == film.base64EncodedString())
        #expect(content[2]["type"] as? String == "text")
        #expect(content[2]["text"] as? String == "Words")
    }

    @Test func anthropicOtherHostsGetBothKeyHeaders() async throws {
        ServiceStub.queue([.response(status: 200, body: jsonData(["content": [["type": "text", "text": "Ok"]], "usage": [:]]))])
        let choice = BrainChoice(format: .anthropic, address: "https://openrouter.ai/api/v1", model: "claude")
        let brain = makeBrain(choice)
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        let record = try #require(ServiceStub.records.first)
        #expect(record.url?.absoluteString == "https://openrouter.ai/api/v1/messages")
        #expect(record.header("x-api-key") == testKey)
        #expect(record.header("Authorization") == "Bearer " + testKey)
        #expect(record.header("anthropic-version") == "2023-06-01")
    }

    @Test func anthropicJoinsTextBlocksAndCountsCacheTokens() async throws {
        ServiceStub.queue([.response(status: 200, body: jsonData([
            "content": [
                ["type": "thinking", "thinking": "hidden thoughts"],
                ["type": "text", "text": "Hel"],
                ["type": "text", "text": "lo"],
            ],
            "stop_reason": "end_turn",
            "usage": [
                "input_tokens": 10, "output_tokens": 4,
                "cache_creation_input_tokens": 100, "cache_read_input_tokens": 200,
            ],
        ]))])
        let brain = makeBrain(anthropicChoice)
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "Hello")
        #expect(thought.tokens == 314)
    }

    // MARK: The address, the key and the host name

    @Test func addressAndKeyRules() {
        #expect(ServiceBrain(choice: BrainChoice(format: .openai, address: "https://api.openai.com/v1", model: "m"), key: "") == nil)
        #expect(ServiceBrain(choice: BrainChoice(format: .openai, address: "http://api.openai.com/v1", model: "m"), key: testKey) == nil)
        #expect(ServiceBrain(choice: BrainChoice(format: .openai, address: "https://api.openai.com/v1", model: "   "), key: testKey) == nil)
        #expect(ServiceBrain(choice: BrainChoice(format: .openai, address: "not a web address", model: "m"), key: testKey) == nil)
        #expect(ServiceBrain(choice: BrainChoice(format: .openai, address: "https://api.openai.com/v1?x=1", model: "m"), key: testKey) == nil)
        // A model on this Mac may have no key at all.
        let local = BrainChoice(format: .openai, address: "http://localhost:11434/v1", model: "llama3")
        #expect(ServiceBrain(choice: local, key: "") != nil)
        #expect(ServiceBrain(choice: BrainChoice(format: .openai, address: "http://127.0.0.1:1234/v1", model: "m"), key: "  ") != nil)
    }

    @Test func localModelGetsLongerThanOtherServices() async throws {
        ServiceStub.queue([.response(status: 200, body: okBody("Remote"))])
        _ = try await makeBrain(openAIChoice).think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(ServiceStub.records.first?.request.timeoutInterval == ServiceTimes.otherCall)

        ServiceStub.queue([.response(status: 200, body: okBody("Local"))])
        let local = BrainChoice(format: .openai, address: "http://127.0.0.1:11434/v1", model: "local-model")
        _ = try await makeBrain(local, key: "").think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(ServiceStub.records.first?.request.timeoutInterval == ServiceTimes.localCall)
        #expect(ServiceTimes.localCall > ServiceTimes.otherCall)
        #expect(ServiceTimes.localCall + ServiceTimes.settingsMargin > ServiceTimes.localCall)
        #expect(ServiceTimes.otherCall + ServiceTimes.settingsMargin > ServiceTimes.otherCall)
    }

    @Test func localModelSendsNoAuthHeader() async throws {
        ServiceStub.queue([.response(status: 200, body: okBody("Local"))])
        let choice = BrainChoice(format: .openai, address: "http://127.0.0.1:1234/v1", model: "local-model")
        let brain = makeBrain(choice, key: "")
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "Local")
        let record = try #require(ServiceStub.records.first)
        #expect(record.url?.absoluteString == "http://127.0.0.1:1234/v1/chat/completions")
        #expect(record.header("Authorization") == nil)
        #expect(record.header("x-api-key") == nil)
    }

    @Test func localAnthropicSendsNoKeyButKeepsVersionHeader() async throws {
        ServiceStub.queue([.response(status: 200, body: jsonData(["content": [["type": "text", "text": "Ok"]], "usage": [:]]))])
        let choice = BrainChoice(format: .anthropic, address: "http://localhost:8080/v1", model: "local-claude")
        let brain = makeBrain(choice, key: "")
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        let record = try #require(ServiceStub.records.first)
        #expect(record.header("x-api-key") == nil)
        #expect(record.header("Authorization") == nil)
        #expect(record.header("anthropic-version") == "2023-06-01")
    }

    @Test func friendlyNamesForHosts() {
        #expect(ServiceBrain.name(for: "api.openai.com") == "OpenAI")
        #expect(ServiceBrain.name(for: "api.anthropic.com") == "Anthropic")
        #expect(ServiceBrain.name(for: "api.commandcode.ai") == "CommandCode")
        #expect(ServiceBrain.name(for: "openrouter.ai") == "OpenRouter")
        #expect(ServiceBrain.name(for: "generativelanguage.googleapis.com") == "Google")
        #expect(ServiceBrain.name(for: "api.groq.com") == "Groq")
        #expect(ServiceBrain.name(for: "api.mistral.ai") == "Mistral")
        #expect(ServiceBrain.name(for: "api.x.ai") == "xAI")
        #expect(ServiceBrain.name(for: "api.deepseek.com") == "DeepSeek")
        #expect(ServiceBrain.name(for: "localhost:11434") == "the model on this Mac")
        #expect(ServiceBrain.name(for: "127.0.0.1:8080") == "the model on this Mac")
        #expect(ServiceBrain.name(for: "[::1]:8080") == "the model on this Mac")
        #expect(ServiceBrain.name(for: "api.openai.com:443") == "OpenAI")
        #expect(ServiceBrain.name(for: "models.my-company.example") == "models.my-company.example")
    }

    // MARK: CommandCode session and redirects

    @Test func commandCodeSessionHeaderOnlyForItsHostAndNewForEachTask() async throws {
        ServiceStub.queue([
            .response(status: 200, body: okBody("1")),
            .response(status: 200, body: okBody("2")),
            .response(status: 200, body: okBody("3")),
            .response(status: 200, body: okBody("4")),
        ])
        let brain = makeBrain(commandCodeChoice)
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        let first = try #require(brain.forTask() as? ServiceBrain)
        let second = try #require(brain.forTask() as? ServiceBrain)
        _ = try await first.think(system: "s", text: "t", jpeg: nil, careful: true)
        _ = try await second.think(system: "s", text: "t", jpeg: nil, careful: true)
        let records = ServiceStub.records
        let same = try #require(records[0].header("CommandCode-Session-Id"))
        #expect(records[1].header("CommandCode-Session-Id") == same)
        let one = try #require(records[2].header("CommandCode-Session-Id"))
        let two = try #require(records[3].header("CommandCode-Session-Id"))
        #expect(one != same && two != same && one != two)

        ServiceStub.queue([.response(status: 200, body: okBody("x"))])
        let other = makeBrain(openAIChoice)
        _ = try await other.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(ServiceStub.records.first?.header("CommandCode-Session-Id") == nil)
    }

    @Test func keyNeverFollowsARedirect() async throws {
        let server = TinyHTTPServer()
        server.reply(status: 302, headers: ["Location": "/stolen"])
        let port = try await server.start()
        defer { server.stop() }
        let choice = BrainChoice(format: .openai, address: "http://127.0.0.1:\(port)/v1", model: "m")
        let brain = ServiceBrain(choice: choice, key: testKey, pause: noPause)!
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "the model on this Mac refused the question (302).")
        #expect(server.paths == ["/v1/chat/completions"])
        let first = try #require(server.requests.first)
        #expect(first.contains("Authorization: Bearer \(testKey)"))
        #expect(!first.contains("stolen"))
    }

    @Test func redirectDelegateRefusesToFollow() async {
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://api.openai.com/v1/chat/completions")!)
        let response = HTTPURLResponse(
            url: URL(string: "https://api.openai.com/v1/chat/completions")!,
            statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": "https://evil.example/steal"]
        )!
        let next = URLRequest(url: URL(string: "https://evil.example/steal")!)
        let result = await NoRedirects().urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: next)
        #expect(result == nil)
    }

    // MARK: Option fallback

    @Test func aStrictBrainAsksForJSONAndGoesOnWithoutWhereAServiceCannot() async throws {
        ServiceStub.queue([
            .response(status: 200, body: okBody("Hello")),
            .response(status: 400, body: jsonData(["error": ["message": "'response_format.type' must be 'json_schema' or 'text'"]])),
            .response(status: 200, body: okBody("{}")),
            .response(status: 200, body: okBody("{}")),
        ])
        let brain = makeBrain(openAIChoice), turns = [Turn(role: .user, text: "t", pictures: [])]
        _ = try await brain.think(system: "s", turns: turns, effort: .normal, maxTokens: 100)
        _ = try await brain.strict().think(system: "s", turns: turns, effort: .normal, maxTokens: 100)
        _ = try await brain.withConversation("a").strict().think(system: "s", turns: turns, effort: .normal, maxTokens: 100)
        let asked = try ServiceStub.records.map { (try #require($0.json)["response_format"] as? [String: String])?["type"] }
        #expect(asked == [nil, "json_object", nil, nil])
        #expect(try #require(ServiceStub.records[2].json)["reasoning_effort"] as? String == "medium")
    }

    @Test func openAIDropsOnlyTheOptionTheModelDislikes() async throws {
        ServiceStub.queue([
            .response(status: 400, body: jsonData(["error": ["message": "Unsupported parameter: 'reasoning_effort' is not supported with this model."]])),
            .response(status: 422, body: jsonData(["error": ["message": "temperature is not supported for this model"]])),
            .response(status: 400, body: jsonData(["error": ["message": "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."]])),
            .response(status: 200, body: okBody("Hello")),
        ])
        let brain = makeBrain(openAIChoice)
        let shot = Data([9])
        let thought = try await brain.think(system: "s", text: "t", jpeg: shot, careful: true)
        #expect(thought.text == "Hello")

        let records = ServiceStub.records
        #expect(records.count == 4)
        let first = try #require(records[0].json)
        #expect(first["reasoning_effort"] as? String == "medium")
        #expect(integer(first["temperature"]) == 0)
        #expect(integer(first["max_tokens"]) == 8000)
        let second = try #require(records[1].json)
        #expect(second["reasoning_effort"] == nil)
        #expect(integer(second["temperature"]) == 0)
        #expect(integer(second["max_tokens"]) == 8000)
        let third = try #require(records[2].json)
        #expect(third["reasoning_effort"] == nil)
        #expect(third["temperature"] == nil)
        #expect(integer(third["max_tokens"]) == 8000)
        let fourth = try #require(records[3].json)
        #expect(fourth["reasoning_effort"] == nil)
        #expect(fourth["temperature"] == nil)
        #expect(fourth["max_tokens"] == nil)
        #expect(integer(fourth["max_completion_tokens"]) == 8000)
        // The picture is never dropped while options fall away.
        for record in records {
            let body = try #require(record.json)
            let messages = try #require(body["messages"] as? [[String: Any]])
            let content = try #require(messages[1]["content"] as? [[String: Any]])
            #expect(content.first?["type"] as? String == "image_url")
            #expect(content.last?["type"] as? String == "text")
        }

        // What the model taught us stays learned, also for a task's copy.
        ServiceStub.queue([.response(status: 200, body: okBody("Again"))])
        let copy = try #require(brain.forTask() as? ServiceBrain)
        _ = try await copy.think(system: "s", text: "t", jpeg: shot, careful: true)
        let later = try #require(ServiceStub.records.first?.json)
        #expect(later["reasoning_effort"] == nil)
        #expect(later["temperature"] == nil)
        #expect(later["max_tokens"] == nil)
        #expect(integer(later["max_completion_tokens"]) == 8000)
    }

    @Test func anthropicDropsTemperatureAndCacheControlButKeepsThePicture() async throws {
        ServiceStub.queue([
            .response(status: 400, body: jsonData(["type": "error", "error": ["type": "invalid_request_error", "message": "system.0.cache_control: Extra inputs are not permitted"]])),
            .response(status: 400, body: jsonData(["error": ["message": "temperature: Input should be less than or equal to 1"]])),
            .response(status: 200, body: jsonData([
                "content": [["type": "text", "text": "Hi"]],
                "stop_reason": "end_turn",
                "usage": ["input_tokens": 5, "output_tokens": 2],
            ])),
        ])
        let brain = makeBrain(anthropicChoice)
        let shot = Data([1, 2])
        let thought = try await brain.think(system: "SYS", text: "T", jpeg: shot, careful: true)
        #expect(thought.text == "Hi")

        let records = ServiceStub.records
        #expect(records.count == 3)
        let first = try #require(records[0].json)
        #expect(integer(first["temperature"]) == 0)
        let second = try #require(records[1].json)
        #expect(integer(second["temperature"]) == 0)
        let secondSystem = try #require(second["system"] as? [[String: Any]])
        #expect(secondSystem.first?["type"] as? String == "text")
        #expect(secondSystem.first?["text"] as? String == "SYS")
        #expect(secondSystem.first?["cache_control"] == nil)
        let third = try #require(records[2].json)
        #expect(third["temperature"] == nil)
        let system = try #require(third["system"] as? [[String: Any]])
        #expect(system.first?["type"] as? String == "text")
        #expect(system.first?["cache_control"] == nil)
        let content = try #require((third["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        let image = try #require(content.first?["source"] as? [String: Any])
        #expect(content.first?["type"] as? String == "image")
        #expect(image["data"] as? String == shot.base64EncodedString())
        #expect(content.last?["type"] as? String == "text")
    }

    @Test func stopsAfterLearningEveryOptionAndReportsRefusal() async throws {
        let longWords = String(repeating: "x", count: 300)
        ServiceStub.queue([
            .response(status: 400, body: jsonData(["error": ["message": "temperature is not supported"]])),
            .response(status: 400, body: jsonData(["error": ["message": "reasoning_effort is not supported"]])),
            .response(status: 400, body: jsonData(["error": ["message": "max_tokens is not supported"]])),
            .response(status: 400, body: jsonData(["error": ["message": "Still unhappy: \(longWords)"]])),
        ])
        let brain = makeBrain(openAIChoice)
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(ServiceStub.records.count == 4)
        let prefix = "OpenAI refused the question (400): "
        #expect(why?.hasPrefix(prefix) == true)
        // Only the service's own words, cut to 160 characters.
        let detail = String((why ?? "").dropFirst(prefix.count).dropLast())
        #expect(detail.count == 160)
    }

    // MARK: Errors

    @Test func errorSentencesNameTheService() async throws {
        let choice = BrainChoice(format: .openai, address: "https://api.groq.com/openai/v1", model: "llama")
        let cases: [(Int, String)] = [
            (401, "Groq doesn't accept the saved key."),
            (403, "Groq doesn't accept the saved key."),
            (402, "Your Groq plan has no credit left."),
            (404, "Groq has no model with that name."),
        ]
        for (status, expected) in cases {
            ServiceStub.queue([.response(status: status, body: jsonData(["error": ["message": "Bad key \(testKey)"]]))])
            let brain = makeBrain(choice)
            let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
            #expect(why == expected)
            #expect(why?.contains(testKey) == false)
        }
    }

    @Test func refusalShowsACutErrorMessageAndNeverTheKey() async throws {
        ServiceStub.queue([.response(status: 400, body: jsonData(["error": ["message": "Key \(testKey) is wrong and here is a very long explanation \(String(repeating: "y", count: 500))"]]))])
        let brain = makeBrain(openAIChoice)
        let why = try #require(await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) })
        #expect(why.hasPrefix("OpenAI refused the question (400): Key *** is wrong"))
        #expect(!why.contains(testKey))
        #expect(why.count < 230)
    }

    @Test func busyServiceWaitsThenGivesUp() async throws {
        let pauses = Pauses()
        ServiceStub.queue([.response(status: 429), .response(status: 503), .response(status: 500), .response(status: 500)])
        let brain = makeBrain(openAIChoice, pauses: pauses)
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "OpenAI is too busy right now. Try again in a minute.")
        #expect(ServiceStub.records.count == 4)
        #expect(pauses.values == [2, 4, 8])
    }

    @Test func busyServiceRecoversOnRetry() async throws {
        let pauses = Pauses()
        ServiceStub.queue([.response(status: 429), .response(status: 502), .response(status: 200, body: okBody("Back"))])
        let brain = makeBrain(openAIChoice, pauses: pauses)
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "Back")
        #expect(pauses.values == [2, 4])
        #expect(ServiceStub.records.count == 3)
    }

    @Test func networkTroubleRetriesThenGivesUp() async throws {
        let pauses = Pauses()
        ServiceStub.queue([
            .failure(URLError(.notConnectedToInternet)),
            .failure(URLError(.networkConnectionLost)),
            .failure(URLError(.cannotConnectToHost)),
        ])
        let brain = makeBrain(openAIChoice, pauses: pauses)
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "OpenAI can't be reached. Check the internet and try again.")
        #expect(ServiceStub.records.count == 3)
        #expect(pauses.values == [2, 4])
    }

    @Test func networkTroubleRecoversOnRetry() async throws {
        let pauses = Pauses()
        ServiceStub.queue([.failure(URLError(.cannotConnectToHost)), .response(status: 200, body: okBody("Found"))])
        let brain = makeBrain(openAIChoice, pauses: pauses)
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "Found")
        #expect(pauses.values == [2])
        #expect(ServiceStub.records.count == 2)
    }

    @Test func aStepOfAJobIsAskedOnceMoreWhenTheServiceStalls() async throws {
        let turns = [Turn(role: .user, text: "t", pictures: [])]
        ServiceStub.queue([.failure(URLError(.timedOut)), .response(status: 200, body: okBody("{}"))])
        #expect(try await makeBrain(openAIChoice).strict().think(system: "s", turns: turns, effort: .normal, maxTokens: 100).text == "{}")
        // A host that refuses without saying why.
        ServiceStub.queue([.response(status: 400, body: jsonData(["error": ["message": "The provider rejected this request"]])), .response(status: 200, body: okBody("{}"))])
        #expect(try await makeBrain(openAIChoice).strict().think(system: "s", turns: turns, effort: .normal, maxTokens: 100).text == "{}")
        ServiceStub.queue([.failure(URLError(.timedOut)), .failure(URLError(.timedOut)), .failure(URLError(.timedOut)), .response(status: 200, body: okBody("{}"))])
        await #expect(throws: PilotError.self) { try await makeBrain(openAIChoice).strict().think(system: "s", turns: turns, effort: .normal, maxTokens: 100) }
        // Silence: the second question is answered while the first still hangs.
        ServiceStub.queue([.silence, .response(status: 200, body: okBody("{}"))])
        var quick = makeBrain(openAIChoice)
        quick.patience = 0.5 // Less is too little when the Mac is busy.
        let start = Date.now
        #expect(try await quick.strict().think(system: "s", turns: turns, effort: .normal, maxTokens: 100).text == "{}")
        #expect(ServiceStub.records.count == 2 && Date.now.timeIntervalSince(start) < 20)
        // The settings' own test asks once, as before.
        ServiceStub.queue([.failure(URLError(.timedOut)), .response(status: 200, body: okBody("{}"))])
        await #expect(throws: PilotError.self) { try await quick.think(system: "s", turns: turns, effort: .normal, maxTokens: 100) }
        #expect(ServiceStub.records.count == 1)
    }

    @Test func timedOutPostIsNeverSentAgainAndSaysSo() async throws {
        let pauses = Pauses()
        ServiceStub.queue([
            .failure(URLError(.timedOut)),
            .response(status: 200, body: okBody("Too late")),
        ])
        let brain = makeBrain(openAIChoice, pauses: pauses)
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "OpenAI took too long to answer. Try again.")
        #expect(ServiceStub.records.count == 1)
        #expect(pauses.values.isEmpty)
    }

    @Test func quotaExhaustedOn429ShowsNoCreditAtOnce() async throws {
        let pauses = Pauses()
        let body = jsonData(["error": [
            "message": "You exceeded your current quota, please check your plan and billing details.",
            "type": "insufficient_quota",
            "code": "insufficient_quota",
        ]])
        ServiceStub.queue([.response(status: 429, body: body)])
        let brain = makeBrain(openAIChoice, pauses: pauses)
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "Your OpenAI plan has no credit left.")
        #expect(ServiceStub.records.count == 1)
        #expect(pauses.values.isEmpty)
    }

    @Test func googlesPerMinuteQuotaIsStillBusyAndRetried() async throws {
        let pauses = Pauses()
        let body = jsonData(["error": [
            "code": 429,
            "message": "You exceeded your current quota, please check your plan and billing details. Please retry in 50s.",
            "status": "RESOURCE_EXHAUSTED",
            "details": [["@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": "50s"]],
        ]])
        let choice = BrainChoice(format: .openai, address: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash")
        ServiceStub.queue([
            .response(status: 429, body: body), .response(status: 429, body: body),
            .response(status: 429, body: body), .response(status: 429, body: body),
        ])
        let brain = makeBrain(choice, pauses: pauses)
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "Google is too busy right now. Try again in a minute.")
        #expect(ServiceStub.records.count == 4)
        #expect(pauses.values == [2, 4, 8])
    }

    @Test func openRouterReadsTheRealReasonFromMetadataRaw() async throws {
        let raw = #"{"error":{"message":"Unsupported parameter: 'temperature'"}}"#
        let body = jsonData(["error": [
            "message": "Provider returned error",
            "code": 400,
            "metadata": ["raw": raw],
        ]])
        let choice = BrainChoice(format: .openai, address: "https://openrouter.ai/api/v1", model: "openai/gpt-4o")
        ServiceStub.queue([
            .response(status: 400, body: body),
            .response(status: 200, body: okBody("Fixed")),
        ])
        let brain = makeBrain(choice)
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "Fixed")
        #expect(ServiceStub.records.count == 2)
        let second = try #require(ServiceStub.records[1].json)
        #expect(second["temperature"] == nil)
        #expect(ServiceText.errorMessage(body) == "Unsupported parameter: 'temperature'")
        #expect(ServiceText.errorMessage(jsonData(["error": ["message": "Provider returned error", "metadata": ["raw": "plain reason"]]])) == "plain reason")
    }

    @Test func googleInvalidKeyOn400IsAKeyProblemEvenForLearningOptions() async throws {
        let body = jsonData(["error": [
            "code": 400,
            "message": "API key not valid. Please pass a valid API key.",
            "status": "INVALID_ARGUMENT",
            "details": [["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "API_KEY_INVALID"]],
        ]])
        ServiceStub.queue([.response(status: 400, body: body)])
        let choice = BrainChoice(format: .openai, address: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash")
        let brain = makeBrain(choice)
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "Google doesn't accept the saved key.")
        #expect(ServiceStub.records.count == 1)
    }

    @Test func googleModelsPassErrorsOnAndFallBackOnlyWhenTheRouteIsMissingOrOdd() async throws {
        let service = VegaService(id: "g", name: "Google", format: .openai, address: "https://generativelanguage.googleapis.com/v1beta/openai")
        // Wrong key: one native request, no fallback.
        ServiceStub.queue([.response(status: 401)])
        let denied = await failureReason {
            try await ServiceCheck.models(service: service, key: "sk-google-key", pause: { _ in }, protocols: [ServiceStub.self])
        }
        #expect(denied == "Google doesn't accept the saved key.")
        #expect(ServiceStub.records.count == 1)

        // Busy: all retries on the native route, no fallback.
        let pauses = Pauses()
        ServiceStub.queue([.response(status: 503)])
        let busy = await failureReason {
            try await ServiceCheck.models(service: service, key: "sk-google-key", pause: pauses.pause, protocols: [ServiceStub.self])
        }
        #expect(busy == "Google is too busy right now. Try again in a minute.")
        #expect(ServiceStub.records.count == 4)
        #expect(pauses.values == [2, 4, 8])

        // No internet: one kind of retries, no fallback.
        let pauses2 = Pauses()
        ServiceStub.queue([.failure(URLError(.cannotConnectToHost))])
        let offline = await failureReason {
            try await ServiceCheck.models(service: service, key: "sk-google-key", pause: pauses2.pause, protocols: [ServiceStub.self])
        }
        #expect(offline == "Google can't be reached. Check the internet and try again.")
        #expect(ServiceStub.records.count == 3)
        #expect(pauses2.values == [2, 4])

        // A missing native route falls back to the OpenAI-style list.
        ServiceStub.queue([
            .response(status: 404),
            .response(status: 200, body: jsonData(["data": [["id": "gemini-x"]]])),
        ])
        let fallback = try await ServiceCheck.models(service: service, key: "sk-google-key", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(fallback.map(\.id) == ["gemini-x"])
        #expect(ServiceStub.records.count == 2)
        #expect(ServiceStub.records[1].url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/models")

        // Another answer shape also falls back.
        ServiceStub.queue([
            .response(status: 200, body: jsonData(["unexpected": true])),
            .response(status: 200, body: jsonData(["data": [["id": "gemini-y"]]])),
        ])
        let odd = try await ServiceCheck.models(service: service, key: "sk-google-key", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(odd.map(\.id) == ["gemini-y"])
        #expect(ServiceStub.records.count == 2)
    }

    @Test func localModelsStopQuicklyAndSayTheProgramDoesNotAnswer() async throws {
        let service = VegaService(id: "o", name: "Ollama", format: .openai, address: "http://127.0.0.1:11434/v1")
        let pauses = Pauses()
        ServiceStub.queue([.failure(URLError(.cannotConnectToHost))])
        let why = await failureReason {
            try await ServiceCheck.models(service: service, key: "", pause: pauses.pause, protocols: [ServiceStub.self])
        }
        #expect(why == "The program on this Mac doesn't answer. Check that it is running.")
        #expect(ServiceStub.records.count == 2)
        #expect(pauses.values == [0.5])
        #expect(why?.contains("internet") == false)

        // Ollama's route missing or another shape falls back to the OpenAI-style list.
        ServiceStub.queue([
            .response(status: 404),
            .response(status: 200, body: jsonData(["data": [["id": "local-model"]]])),
        ])
        let models = try await ServiceCheck.models(service: service, key: "", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(models.map(\.id) == ["local-model"])
        #expect(ServiceStub.records.count == 2)
        #expect(ServiceStub.records[0].url?.absoluteString == "http://127.0.0.1:11434/api/tags")
        #expect(ServiceStub.records[1].url?.absoluteString == "http://127.0.0.1:11434/v1/models")

        ServiceStub.queue([
            .response(status: 200, body: jsonData(["object": "list"])),
            .response(status: 200, body: jsonData(["data": [["id": "lm-studio-model"]]])),
        ])
        let lm = try await ServiceCheck.models(service: service, key: "", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(lm.map(\.id) == ["lm-studio-model"])
        #expect(ServiceStub.records.count == 2)
    }

    @Test func googleNeedsItsUsualPort() async throws {
        let otherPort = VegaService(id: "g", name: "Google", format: .openai, address: "https://generativelanguage.googleapis.com:8443/v1beta/openai")
        ServiceStub.queue([.response(status: 200, body: jsonData(["data": [["id": "custom-model"]]]))])
        let models = try await ServiceCheck.models(service: otherPort, key: "sk-key", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(models.map(\.id) == ["custom-model"])
        #expect(ServiceStub.records.count == 1)
        #expect(ServiceStub.records[0].url?.absoluteString == "https://generativelanguage.googleapis.com:8443/v1beta/openai/models")

        let usualPort = VegaService(id: "g", name: "Google", format: .openai, address: "https://generativelanguage.googleapis.com:443/v1beta/openai")
        ServiceStub.queue([.response(status: 200, body: jsonData(["models": [["name": "models/gemini-z"]]]))])
        let native = try await ServiceCheck.models(service: usualPort, key: "sk-key", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(native.map(\.id) == ["gemini-z"])
        #expect(ServiceStub.records.count == 1)
        #expect(ServiceStub.records[0].url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")

        #expect(ServiceBrain.name(for: "generativelanguage.googleapis.com") == "Google")
        #expect(ServiceBrain.name(for: "generativelanguage.googleapis.com:443") == "Google")
        #expect(ServiceBrain.name(for: "generativelanguage.googleapis.com:8443") == "generativelanguage.googleapis.com:8443")
    }

    @Test func unreadableAnswersSaySo() async throws {
        let brain = makeBrain(openAIChoice)
        ServiceStub.queue([.response(status: 200, body: textData("not json"))])
        var why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "OpenAI sent an answer I can't read.")
        ServiceStub.queue([.response(status: 200, body: jsonData(["unexpected": true]))])
        why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "OpenAI sent an answer I can't read.")

        let claude = makeBrain(anthropicChoice)
        ServiceStub.queue([.response(status: 200, body: jsonData(["nothing": true]))])
        why = await failureReason { try await claude.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "Anthropic sent an answer I can't read.")
    }

    @Test func modelThatCannotSeePicturesSaysSo() async throws {
        let brain = makeBrain(openAIChoice)
        let shot = Data([1])
        // A 400 that complains about the picture.
        ServiceStub.queue([.response(status: 400, body: jsonData(["error": ["message": "This model does not support image input."]]))])
        var why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: shot, careful: true) }
        #expect(why == "This model can't see pictures. Choose one that can.")
        // A 200 where the model itself says it cannot see.
        ServiceStub.queue([.response(status: 200, body: okBody("Sorry, I can't see images."))])
        why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: shot, careful: true) }
        #expect(why == "This model can't see pictures. Choose one that can.")
        // About a photo on the PC, inside one of Vega's own answers.
        let own = #"{"say":"I can't see a photo of the dog here."}"#
        ServiceStub.queue([.response(status: 200, body: okBody(own))])
        #expect(try await brain.think(system: "s", text: "t", jpeg: shot, careful: true).text == own)
        // The same words with no picture sent are just an answer.
        ServiceStub.queue([.response(status: 200, body: okBody("I can't see images."))])
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "I can't see images.")
    }

    @Test func unreadableAnswerForAnthropicToo() async throws {
        let brain = makeBrain(anthropicChoice)
        ServiceStub.queue([.response(status: 200, body: textData("nope"))])
        let why = await failureReason { try await brain.think(system: "s", text: "t", jpeg: nil, careful: true) }
        #expect(why == "Anthropic sent an answer I can't read.")
    }

    // MARK: Empty answers

    @Test func emptyThinkingAnswerOpenAIAsksAgainWithDoubleRoom() async throws {
        ServiceStub.queue([
            .response(status: 200, body: jsonData([
                "choices": [["message": ["content": ""], "finish_reason": "length"]],
                "usage": ["total_tokens": 8000],
            ])),
            .response(status: 200, body: okBody("Answer", tokens: 8100)),
        ])
        let brain = makeBrain(openAIChoice)
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "Answer")
        #expect(thought.tokens == 8100)
        let bodies = ServiceStub.records.compactMap(\.json)
        #expect(bodies.count == 2)
        #expect(integer(bodies[0]["max_tokens"]) == 8000)
        #expect(integer(bodies[1]["max_tokens"]) == 16000)
    }

    @Test func emptyThinkingAnswerAnthropicDoublesNotCarefulRoom() async throws {
        ServiceStub.queue([
            .response(status: 200, body: jsonData([
                "content": [["type": "thinking", "thinking": "too long"]],
                "stop_reason": "max_tokens",
                "usage": ["input_tokens": 1, "output_tokens": 4000],
            ])),
            .response(status: 200, body: jsonData([
                "content": [["type": "text", "text": "Thoughts out loud."]],
                "stop_reason": "end_turn",
                "usage": ["input_tokens": 2, "output_tokens": 5],
            ])),
        ])
        let brain = makeBrain(anthropicChoice)
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: false)
        #expect(thought.text == "Thoughts out loud.")
        #expect(thought.tokens == 7)
        let bodies = ServiceStub.records.compactMap(\.json)
        #expect(bodies.count == 2)
        #expect(integer(bodies[0]["max_tokens"]) == 4000)
        #expect(integer(bodies[1]["max_tokens"]) == 8000)
    }

    @Test func emptyThinkingAnswerIsRetriedOnlyOnce() async throws {
        let empty = ServiceStub.Reply.response(status: 200, body: jsonData([
            "choices": [["message": ["content": ""], "finish_reason": "length"]],
            "usage": ["total_tokens": 8000],
        ]))
        ServiceStub.queue([empty, empty])
        let brain = makeBrain(openAIChoice)
        let thought = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        #expect(thought.text == "")
        #expect(ServiceStub.records.count == 2)
    }

    // MARK: Models and check

    @Test func modelsAreFetchedSortedAndUnique() async throws {
        ServiceStub.queue([.response(status: 200, body: jsonData([
            "data": [["id": "z"], ["id": "a"], ["id": "z"], ["id": "m"], ["nope": true]],
        ]))])
        let service = VegaService(id: "openai", name: "OpenAI", format: .openai, address: "https://api.openai.com/v1")
        let models = try await ServiceCheck.models(service: service, key: "sk-list-key", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(models.map(\.id) == ["a", "m", "z"])
        let record = try #require(ServiceStub.records.first)
        #expect(record.method == "GET")
        #expect(record.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(record.header("Authorization") == "Bearer sk-list-key")
        #expect(record.body.isEmpty)
    }

    @Test func anthropicModelsAskForAThousandAndUseItsHeaders() async throws {
        ServiceStub.queue([.response(status: 200, body: jsonData(["data": [["id": "claude-b"], ["id": "claude-a"]]]))])
        let service = VegaService(id: "anthropic", name: "Anthropic", format: .anthropic, address: "https://api.anthropic.com/v1")
        let models = try await ServiceCheck.models(service: service, key: "sk-ant-key", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(models.map(\.id) == ["claude-a", "claude-b"])
        let record = try #require(ServiceStub.records.first)
        #expect(record.method == "GET")
        #expect(record.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(record.header("x-api-key") == "sk-ant-key")
        #expect(record.header("anthropic-version") == "2023-06-01")
        #expect(record.header("Authorization") == nil)
    }

    @Test func modelsErrorsUseTheSameSentences() async throws {
        let openAI = VegaService(id: "openai", name: "OpenAI", format: .openai, address: "https://api.openai.com/v1")
        ServiceStub.queue([.response(status: 401)])
        let denied = await failureReason {
            try await ServiceCheck.models(service: openAI, key: "k", pause: { _ in }, protocols: [ServiceStub.self])
        }
        #expect(denied == "OpenAI doesn't accept the saved key.")

        ServiceStub.queue([.response(status: 200, body: textData("not json"))])
        let broken = await failureReason {
            try await ServiceCheck.models(service: openAI, key: "k", pause: { _ in }, protocols: [ServiceStub.self])
        }
        #expect(broken == "OpenAI sent an answer I can't read.")

        let badService = VegaService(id: "bad", name: "Bad", format: .openai, address: "ftp://example.com")
        let bad = await failureReason {
            try await ServiceCheck.models(service: badService, key: "k", pause: { _ in }, protocols: [ServiceStub.self])
        }
        #expect(bad == "The service address isn't right.")

        let noKey = await failureReason {
            try await ServiceCheck.models(service: openAI, key: " ", pause: { _ in }, protocols: [ServiceStub.self])
        }
        #expect(noKey == "The key is missing.")
    }

    @Test func checkSendsARedShapeAndAcceptsRed() async throws {
        ServiceStub.queue([.response(status: 200, body: okBody("Red"))])
        let message = try await ServiceCheck.test(choice: openAIChoice, key: "sk-check-key", pause: { _ in }, protocols: [ServiceStub.self])
        #expect(message.hasPrefix("Works. Answered in "))
        #expect(message.hasSuffix(" s."))

        let record = try #require(ServiceStub.records.first)
        let body = try #require(record.json)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let content = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(content.last?["text"] as? String == "Which colour is the shape? Answer with one word.")
        let image = try #require(content.first?["image_url"] as? [String: Any])
        let link = try #require(image["url"] as? String)
        let prefix = "data:image/jpeg;base64,"
        #expect(link.hasPrefix(prefix))
        let jpeg = try #require(Data(base64Encoded: String(link.dropFirst(prefix.count))))
        #expect(jpeg.prefix(2) == Data([0xFF, 0xD8]))
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(picture.width == 320)
        #expect(picture.height == 200)
        // It really is mostly red in the middle.
        #expect(body["reasoning_effort"] as? String == "low")
    }

    @Test func checkRejectsAColourThatIsNotThere() async throws {
        ServiceStub.queue([.response(status: 200, body: okBody("Blue"))])
        let why = await failureReason {
            try await ServiceCheck.test(choice: openAIChoice, key: "sk-check-key", pause: { _ in }, protocols: [ServiceStub.self])
        }
        #expect(why == "This model can't see pictures. Choose one that can.")
    }

    @Test func checkFailsWhenTheServiceRefusesTheKey() async throws {
        ServiceStub.queue([.response(status: 401)])
        let why = await failureReason {
            try await ServiceCheck.test(choice: openAIChoice, key: "sk-bad", pause: { _ in }, protocols: [ServiceStub.self])
        }
        #expect(why == "OpenAI doesn't accept the saved key.")
    }

    // MARK: DeepSeek through CommandCode, as a plain service

    @Test func deepSeekOnCommandCodeUsesItsAddressModelAndRefusesAnEmptyKey() async throws {
        let choice = BrainChoice(format: .openai, address: "https://api.commandcode.ai/provider/v1", model: "deepseek/deepseek-v4.1-flash")
        // A key is needed for a service far away; without one there is no brain.
        #expect(ServiceBrain(choice: choice, key: "") == nil)
        ServiceStub.queue([.response(status: 200, body: okBody("Ok"))])
        let brain = makeBrain(choice)
        #expect(brain.forTask() is ServiceBrain)
        _ = try await brain.think(system: "s", text: "t", jpeg: nil, careful: true)
        let record = try #require(ServiceStub.records.first)
        #expect(record.url?.absoluteString == "https://api.commandcode.ai/provider/v1/chat/completions")
        let body = try #require(record.json)
        #expect(body["model"] as? String == "deepseek/deepseek-v4.1-flash")

        ServiceStub.queue([.response(status: 401)])
        let refused = makeBrain(choice)
        let why = await failureReason { try await refused.think(system: "s", text: "t", jpeg: nil) }
        #expect(why == "CommandCode doesn't accept the saved key.")
    }
}

@Test func bothOfGooglesWordsForAWrongKeyCount() {
    for words in ["API key not valid. Please pass a valid API key.", "Please pass a valid API key."] {
        #expect(ServiceText.saysBadKey(Data(#"[{"error":{"code":400,"message":"\#(words)","status":"INVALID_ARGUMENT"}}]"#.utf8)))
    }
    #expect(!ServiceText.saysBadKey(Data(#"{"error":{"message":"Unsupported parameter: temperature"}}"#.utf8)))
}
