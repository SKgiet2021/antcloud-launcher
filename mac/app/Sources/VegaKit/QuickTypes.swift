import CoreGraphics
import Foundation

/// The small jobs the live voice does on the PC by itself, without the assistant that looks at every step.
/// Everything here is shared by QuickPlan (reads the wish), QuickNames (finds the right name), QuickEyes (sees) and QuickHand (acts).
public enum QuickAct: Sendable, Equatable {
    /// An app or a game, by its name.
    case open(String)
    /// A website by its name or address, with the words to search there, if any.
    case site(String, search: String?)
    case folder(String)
    /// Brings an open window to the front.
    case show(String)
    case close(String)
    case volume(Int)
    case mute(Bool)
    case type(String, enter: Bool)
    case press(KeyPress)
    case scroll(down: Bool, pages: Int)
    /// A button, link, tab or menu entry by the words on it.
    case click(String, double: Bool)
}

/// What the voice asked for: at most four small steps, and the whole wish in words, for the assistant if the steps don't work.
public struct QuickPlan: Sendable, Equatable {
    public let steps: [QuickAct]
    public let task: String
    public init(steps: [QuickAct], task: String) { self.steps = steps; self.task = task }
}

/// How a quick job ended.
public enum QuickEnd: Sendable, Equatable {
    /// Seen or answered by the PC itself, never only believed. The text says what is true now.
    case done(String)
    /// It did not work, or it can't be proven. The assistant goes on: what was done so far, and what is in the way.
    case handOver(String)
    /// The owner said no, or a safety rule forbids it. Nobody goes on.
    case refused(String)
}

/// What a name on the PC could mean.
public enum QuickMatch<Value: Sendable & Equatable>: Sendable, Equatable {
    case one(Value)
    case several([String])
    case none
}

/// A place to click, found by the words on it.
public struct QuickSpot: Sendable, Equatable {
    public let point: CGPoint
    public let name: String
    public let enabled: Bool
    public init(point: CGPoint, name: String, enabled: Bool = true) { self.point = point; self.name = name; self.enabled = enabled }
}
