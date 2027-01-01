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

    /// An answer still counts for the same act asked straight after, until it is carried out.
    static let repeated: TimeInterval = 10

    private var installing: (at: Date, window: String?, button: String)?
    private var deleted: Date?
    /// The last yes, for a second act asking the same thing before anything was carried out.
    private var recent: (step: Step, why: String, front: String, at: Date, used: Bool)?

    public init() {}

    /// Whether this step may go without a question. `why` is Guard's own sentence: with anything added to it
    /// (a page gave orders, a game is open, every step is asked), it is always asked.
    /// `front`: the title of the window in front, when the last look knew it.
    public mutating func covers(_ step: Step, why: String, now: Date = Date(), front: String? = nil) -> Bool {
        let first = deleted
        // The next question consumes the one possible follow-up.
        deleted = nil
        // Deleting for good is its own question, never covered by an earlier yes.
        if case .press(let keys) = step.move, keys.key == "delete", keys.modifiers.contains("shift") { return false }
        switch why {
        case Self.plainClose, "This closes a tab.":
            // Windows and the pages ask by themselves when something is not saved, and that is asked aloud.
            return true
        default:
            break
        }
        if let recent, !recent.used, now >= recent.at, now.timeIntervalSince(recent.at) <= Self.repeated,
           let front = front.map(Self.cleanWindow), !front.isEmpty, front == recent.front,
           Self.sameThing(step, why: why, step: recent.step, why: recent.why) {
            self.recent = (recent.step, recent.why, recent.front, recent.at, true)
            return true
        }
        switch why {
        case "This installs something.":
            guard let installing, now >= installing.at, now.timeIntervalSince(installing.at) < Self.installer,
                  case .click(_, .left, 1, let on) = step.move,
                  let known = installing.window,
                  let current = Self.installerIdentity(front: front, on: on), current == known else { return false }
            // The pages of the same installer. A button that names another program is asked about.
            return on.caseInsensitiveCompare(installing.button) == .orderedSame
                || Self.matches(#"^\s*(install( now)?|next|continue)\W*$"#, on)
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
    public mutating func agreed(_ step: Step, why: String, now: Date = Date(), front: String? = nil) {
        if why == "This installs something." {
            var button = ""
            if case .click(_, _, _, let on) = step.move { button = on }
            installing = (now, Self.installerIdentity(front: front, on: button), button)
            deleted = nil
            recent = nil
            return
        }
        if let front = front.map(Self.cleanWindow), !front.isEmpty {
            recent = (step, why, front, now, false)
        } else {
            recent = nil
        }
        // Only starting a deletion can lead to a Windows confirmation. Answering it cannot.
        deleted = nil
        guard why == "This can delete something." else { return }
        switch step.move {
        case .click(_, .left, 1, let on) where !Self.matches(Guard.yes, on): deleted = now
        case .press(let keys) where keys.key == "delete" && keys.modifiers.isEmpty || keys.text == "ctrl+d": deleted = now
        default: break
        }
    }

    /// The step was carried out: the last yes covers nothing more.
    public mutating func carriedOut() { recent = nil }

    private static func cleanWindow(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// Exactly the same step with exactly the same question, or the same window closed in another way.
    /// Paying is always asked again, and so is anything with a warning added to the question.
    static func sameThing(_ a: Step, why aWhy: String, step b: Step, why bWhy: String) -> Bool {
        if closes.contains(aWhy), closes.contains(bWhy) { return true }
        guard aWhy == bWhy, plain.contains(aWhy), a.held == b.held else { return false }
        if a.move == b.move { return true }
        // The same button may have moved a little.
        if case .click(_, .left, 1, let one) = a.move, case .click(_, .left, 1, let two) = b.move {
            return !one.isEmpty && one == two
        }
        return false
    }

    private static let closes: Set<String> = [
        "This closes a window.", plainClose, "The game may not have saved your progress.",
        "The game may not have saved your progress. This closes a window.",
    ]
    private static let plain: Set<String> = [
        "This can delete something.", "This throws away changes that are not saved.", "This sends something in your name.",
        "This installs something.", "This starts a download.",
    ]

    /// Which installer a window title or a button names. nil when it is not known.
    static func installerIdentity(front: String?, on: String) -> String? {
        guard let front, !front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let title = installerWindow(front)
        let named = programNamed(on)
        if let title, let named {
            let have = Set(title.split(separator: " ").map(String.init))
            let want = named.split(separator: " ").map(String.init)
            guard want.allSatisfy({ have.contains($0) }) else { return nil }
        }
        return title ?? named
    }

    /// A window title without the installer's page or progress parts.
    static func installerWindow(_ title: String) -> String? {
        var text = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        // A page or progress note in brackets belongs to no installer's name.
        text = text.replacingOccurrences(
            of: #"[\(\[][^\)\]]*(?:\d+\s*%|\b(?:page|step|part|stage|phase)\b|\d+\s*(?:of|/)\s*\d+)[^\)\]]*[\)\]]"#,
            with: " ", options: .regularExpression)
        let progress = #"^(?:(?:page|step|part|stage|phase)\s*)?\d*\s*(?:of|/)?\s*\d*\s*%?$"#
        let leading = #"^(?:installing|downloading|copying|extracting|updating|preparing|verifying|finishing|install|setup|installer)\s+"#
        let trailing = #"\s+(?:setup|installer|installation|install|wizard|installshield)$"#
        let marked = text
            .replacingOccurrences(of: #"\s+[-–—|:]\s+|\s*[|:]\s*"#, with: "|", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: "|")
        var kept: [String] = []
        for raw in marked.split(separator: "|") {
            var part = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if part.isEmpty || installerNoise.contains(part) || matches(progress, part) { continue }
            while let range = part.range(of: leading, options: .regularExpression), range.lowerBound == part.startIndex {
                part.removeSubrange(range)
            }
            while let range = part.range(of: trailing, options: .regularExpression), range.upperBound == part.endIndex {
                part.removeSubrange(range)
            }
            part = part.trimmingCharacters(in: .whitespaces)
            if part.isEmpty || installerNoise.contains(part) || matches(progress, part) { continue }
            if part.split(separator: " ").allSatisfy({ installerNoise.contains(String($0)) }) { continue }
            kept.append(part)
        }
        return kept.isEmpty ? nil : kept.joined(separator: " ")
    }

    /// The program named by a button such as "Install Notes"; nil for a plain "Install" or "Next".
    private static func programNamed(_ label: String) -> String? {
        let tokens = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        let kept = tokens.filter { token in
            if token.allSatisfy(\.isNumber) { return false }
            return !actionNoise.contains(token)
        }
        return kept.isEmpty ? nil : kept.joined(separator: " ")
    }

    private static let installerNoise: Set<String> = [
        "setup", "install", "installing", "installer", "installation", "installshield", "installshield wizard",
        "wizard", "welcome", "progress", "please wait", "loading", "downloading", "downloaded", "copying",
        "copy", "extracting", "extract", "preparing", "verify", "verifying", "finishing", "finish", "complete",
        "completed", "completing", "ready", "done", "success", "successful",
    ]

    private static let actionNoise: Set<String> = [
        "install", "installing", "download", "downloading", "and", "now", "next", "continue", "run", "open",
        "setup", "update", "updating", "start", "launch", "the", "this", "that", "it", "program", "app",
        "software", "to", "finish", "done", "get", "go", "on", "yes", "ok", "okay",
    ]

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
