import Foundation

/// In full Jarvis mode the owner talks and clicks nothing, so Vega only asks where a mistake would hurt.
/// This knows which of Guard's questions need no asking then, and what an earlier yes still covers.
public struct SpokenTrust: Sendable {
    /// Windows' own "Are you sure?" comes right after the owner said yes to deleting.
    static let same: TimeInterval = 20

    /// Guard's words for closing one window, once it is known not to be a game.
    static let plainClose = "This closes one window."

    /// One installer asks on several pages, some after a long copy.
    static let installer: TimeInterval = 300

    private var installing: (at: Date, on: String)?
    private var deleted: Date?

    public init() {}

    /// Whether this step may go without a question. `why` is Guard's own sentence: with anything added to it
    /// (a page gave orders, a game is open, every step is asked), it is always asked.
    public mutating func covers(_ step: Step, why: String, now: Date = Date()) -> Bool {
        let first = deleted
        // The next question consumes the one possible follow-up.
        deleted = nil
        switch why {
        case Self.plainClose, "This closes a tab.":
            // Windows and the pages ask by themselves when something is not saved, and that is asked aloud.
            return true
        case "This installs something.":
            guard let installing, now >= installing.at, now.timeIntervalSince(installing.at) < Self.installer,
                  case .click(_, .left, 1, let on) = step.move else { return false }
            // The pages of the same installer. A button that names another program is asked about.
            return on.caseInsensitiveCompare(installing.on) == .orderedSame || Self.matches(#"^\s*(install( now)?|next|continue)\W*$"#, on)
        case "This can delete something.", "This can't be undone.":
            guard let first, now.timeIntervalSince(first) < Self.same, now >= first else { return false }
            if case .press(let keys) = step.move { return keys.key == "enter" && keys.modifiers.isEmpty && !step.say.hasSuffix(" times") }
            if case .click(_, .left, 1, let on) = step.move { return Self.matches(#"^\s*(yes|ok|okay)\s*$"#, on) }
            return false
        default:
            return false
        }
    }

    /// The owner said yes to this step.
    public mutating func agreed(_ step: Step, why: String, now: Date = Date()) {
        if why == "This installs something." {
            if case .click(_, _, _, let on) = step.move { installing = (now, on) } else { installing = (now, "") }
        }
        // Only starting a deletion can lead to a Windows confirmation. Answering it cannot.
        deleted = nil
        guard why == "This can delete something." else { return }
        switch step.move {
        case .click(_, .left, 1, let on) where !Self.matches(Guard.yes, on): deleted = now
        case .press(let keys) where keys.key == "delete" || keys.text == "ctrl+d": deleted = now
        default: break
        }
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
