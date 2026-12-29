import Foundation

/// How hard a job is, and so how long the model thinks at every step of it.
/// Never without thinking: measured on 27 Dec 2026, DeepSeek placed 0 of 12 points right without it and 12 of 12 with the least.
public enum Effort: String, Sendable, CaseIterable, Comparable {
    case quick, normal, deep

    /// What the live voice wrote. Anything unclear is normal.
    public init(said: String?) {
        self = said.flatMap { Effort(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) } ?? .normal
    }

    /// One level more, for a step after something went wrong.
    public var raised: Effort { self == .quick ? .normal : .deep }

    /// What the service is told to think. Never "off": measured, DeepSeek placed none right without thinking.
    public var reasoning: String {
        switch self {
        case .quick: "low"
        case .normal: "medium"
        case .deep: "high"
        }
    }

    /// Room for the answer, thinking included.
    public var maxTokens: Int {
        switch self {
        case .quick: 4000
        case .normal: 8000
        case .deep: 16000
        }
    }

    /// Steps a job of this effort may take when no other limit is set.
    public var steps: Int {
        switch self {
        case .quick: 40
        case .normal: 60
        case .deep: 120
        }
    }

    private var rank: Int { self == .quick ? 0 : self == .normal ? 1 : 2 }
    public static func < (a: Effort, b: Effort) -> Bool { a.rank < b.rank }
}

/// How much one request may hold. Only models known to take more are listed; every other gets the small window.
public enum ModelWindow {
    public static let fallback = 128_000
    /// Substrings of model names known to take 1,000,000 tokens.
    private static let large = ["deepseek-v4.1", "deepseek-v4", "gpt-4.1", "gemini-2.5", "gemini-3"]

    public static func tokens(for model: String) -> Int {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return large.contains { name.contains($0) } ? 1_000_000 : fallback
    }
}
