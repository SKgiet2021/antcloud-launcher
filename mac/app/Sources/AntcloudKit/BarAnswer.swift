import Foundation

/// A quick answer from the pages' own knowledge, checked to fit the bar.
public struct BarAnswer: Equatable, Sendable {
    public static let titleLengths = 1...200
    public static let mostText = 600
    public static let mostButtons = 2
    public static let buttonLengths = 1...40

    public var title: String
    public var text: String?
    public var buttons: [String]

    public init(title: String, text: String? = nil, buttons: [String] = []) {
        self.title = title
        self.text = text
        self.buttons = buttons
    }

    /// Reads what the page returned from `answer(words)`. Only an answer that
    /// fits is taken; anything else is nil, and the bar then shows no card.
    /// A missing or empty text is fine; the buttons must be there, at most two.
    public static func read(_ value: Any) -> BarAnswer? {
        guard let object = value as? [String: Any],
              let title = object["title"] as? String,
              titleLengths.contains(title.count)
        else { return nil }

        let text: String?
        if let raw = object["text"], !(raw is NSNull) {
            guard let string = raw as? String, string.count <= mostText else { return nil }
            text = string
        } else {
            text = nil
        }

        guard let rawButtons = object["buttons"] as? [Any], rawButtons.count <= mostButtons else { return nil }
        var buttons: [String] = []
        for raw in rawButtons {
            guard let button = raw as? String, buttonLengths.contains(button.count) else { return nil }
            buttons.append(button)
        }
        return BarAnswer(title: title, text: text, buttons: buttons)
    }
}
