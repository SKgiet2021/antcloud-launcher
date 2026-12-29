import CoreGraphics
import Foundation

/// The step for this picture, and what the model expects to do right after it.
public struct Plan: Sendable {
    public let first: Step
    public let later: [Later]

    static let most = 5

    public static func read(_ answer: String, sight: Sight) throws -> Plan {
        let raw = try Step.object(answer), first = try Step.read(raw, sight: sight)
        let later = (raw["then"] as? [[String: Any]] ?? []).prefix(most).map(Later.init)
        // One unreadable step ends the chain there: what follows it was meant for after it.
        return Plan(first: first, later: Array(later.prefix { $0 != nil }.compactMap { $0 }))
    }
}

/// A step for a picture that is still to come. It names its target in words, and only happens if exactly
/// that is there. Checking it takes this Mac a moment, asking the model takes seconds.
public struct Later: Sendable, Equatable {
    private static let clicks = ["click", "double_click", "triple_click", "right_click", "middle_click", "long_press", "hover"]
    let json: Data
    /// The words on the button to click.
    let on: String?
    /// Words that have to be on the screen first.
    let when: String?

    init?(_ raw: [String: Any]) {
        func text(_ key: String) -> String? { (raw[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        guard let kind = text("do")?.lowercased(), Self.clicks.contains(kind) || ["type", "press", "select_text"].contains(kind) || Command.acts.contains(kind) else { return nil }
        on = Self.clicks.contains(kind) ? text("on") : nil
        when = text("when")
        types = kind == "type"
        presses = kind == "press"
        nudges = kind == "press" && ["left", "right", "up", "down"].contains(text("keys")?.lowercased() ?? "")
        words = kind == "type" ? raw["words"] as? String : nil
        guard on != nil || !Self.clicks.contains(kind) else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: raw.filter { !["text", "x", "y"].contains($0.key) }) else { return nil }
        json = data
    }

    let types: Bool
    let presses: Bool
    /// An arrow key, such as for a slider that was just clicked.
    let nudges: Bool
    let words: String?

    /// The step for this picture, or nil if the picture is not the expected one.
    func step(on sight: Sight) -> Step? {
        guard var raw = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        if let when, !sight.words.contains(where: { Self.plain($0.text).contains(Self.plain(when)) }) { return nil }
        if let on {
            guard let id = Self.find(on, in: sight.words)?.id ?? Controls.called(on, in: sight.controls).map({ Controls.base + $0.id }) else { return nil }
            raw["text"] = id
        }
        return try? Step.read(raw, sight: sight)
    }

    /// The one text that says this. Two of them are a choice, and that is the model's.
    static func find(_ wanted: String, in words: [Word]) -> Word? {
        let wanted = plain(wanted)
        guard !wanted.isEmpty else { return nil }
        let same = words.filter { plain($0.text) == wanted }
        if !same.isEmpty { return same.count == 1 ? same[0] : nil }
        // An icon next to the words is often read as a letter in front of them.
        let near = words.filter { word in
            let parts = word.text.split(separator: " ")
            return parts.count > 1 && plain(String(parts[0])).count <= 1 && plain(parts.dropFirst().joined()) == wanted
        }
        return near.count == 1 ? near[0] : nil
    }

    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
}
