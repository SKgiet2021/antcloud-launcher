import Foundation

/// How often the engine may be started again by itself after it ended. Every
/// restart loads the page afresh, so an engine that ends once a minute leaves
/// nothing to work with, and the person has to be told.
public struct RestartRule: Sendable {
    private static let limit = 3
    private static let window: TimeInterval = 5 * 60

    private var restarts: [Date] = []

    public init() {}

    /// Counts the restart when it allows one.
    public mutating func allowsRestart(at now: Date) -> Bool {
        restarts = restarts.filter { now.timeIntervalSince($0) < Self.window }
        guard restarts.count < Self.limit else { return false }
        restarts.append(now)
        return true
    }
}
