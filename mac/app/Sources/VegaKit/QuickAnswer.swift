import Foundation

/// What the app itself knows, like the time left: answered at once, without a model.
public struct QuickAnswer: Codable, Equatable, Sendable {
    public var title: String
    public var text: String?
    /// The words on its buttons, at most two. Pressed by their place in this list.
    public var buttons: [String]

    public init(title: String, text: String? = nil, buttons: [String] = []) {
        self.title = title
        self.text = text
        self.buttons = buttons
    }
}

/// What a sentence from the app's own window should become.
public enum VegaAsk: String, Codable, Sendable, CaseIterable {
    /// Do it on the PC.
    case pc
    /// Only answer it.
    case ask
}
