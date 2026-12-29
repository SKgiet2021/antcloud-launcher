import Foundation

public struct Thought: Sendable {
    public let text: String
    public let tokens: Int
    /// Prompt tokens the service reported for this request; 0 when it said none.
    public let prompt: Int
    public init(text: String, tokens: Int, prompt: Int = 0) { self.text = text; self.tokens = tokens; self.prompt = prompt }
}

/// One message of a conversation, exactly as it goes to the brain.
public struct Turn: Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public let role: Role
    /// What was said. In a user turn with pictures, the pictures come before the words.
    public let text: String
    /// JPEG screenshots sent with a user turn.
    public let pictures: [Data]
    public init(role: Role, text: String, pictures: [Data] = []) {
        self.role = role; self.text = text; self.pictures = pictures
    }
}

public protocol Brain: Sendable {
    /// A lab exam can run several pilots with the same brain. Keep their conversations apart.
    func forTask() -> any Brain
    func prepare(system: String) async
    /// careful: something is not going to plan, so take the time to think.
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought
    /// film: a strip of moments between the last step and now, as the second picture.
    func think(system: String, text: String, jpeg: Data?, film: Data?, careful: Bool) async throws -> Thought
    /// A whole conversation. turns alternate as they came; the first is a user turn.
    func think(system: String, turns: [Turn], effort: Effort, maxTokens: Int) async throws -> Thought
    /// How many tokens one request may hold.
    var window: Int { get }
    /// The same brain, sending this conversation id to services that keep one conversation together.
    func withConversation(_ id: String) -> any Brain
    /// The same brain, whose service lets it answer with one JSON object and nothing else, where the service can do that.
    func strict() -> any Brain
}

public extension Brain {
    func forTask() -> any Brain { self }
    func prepare(system: String) async {}
    var window: Int { ModelWindow.fallback }
    func withConversation(_ id: String) -> any Brain { self }
    func strict() -> any Brain { self }
    /// Brains without film answer from the one screenshot as before.
    func think(system: String, text: String, jpeg: Data?, film: Data?, careful: Bool) async throws -> Thought {
        try await think(system: system, text: text, jpeg: jpeg, careful: careful)
    }
    /// Brains that only know single questions get the newest user turn and its pictures.
    func think(system: String, turns: [Turn], effort: Effort, maxTokens: Int) async throws -> Thought {
        let last = turns.last(where: { $0.role == .user })
        return try await think(
            system: system,
            text: last?.text ?? "",
            jpeg: last?.pictures.first,
            film: last?.pictures.dropFirst().first,
            careful: effort == .deep
        )
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
}
