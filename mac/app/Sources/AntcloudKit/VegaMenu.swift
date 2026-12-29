import Foundation

/// The Vega items the app carries out itself. They are not page commands: they
/// open the bar or stop Vega, and only exist while Vega is on.
public enum VegaMenuCommand: String, CaseIterable, Sendable {
    case ask, stop

    public var title: String {
        switch self {
        case .ask: "Ask Vega to Do Something…"
        case .stop: "Stop Vega"
        }
    }
}

/// What the menu bar and the Dock menu offer about Vega.
public struct VegaMenuState: Equatable, Sendable {
    public var isOn: Bool
    public var busy: Bool

    public init(isOn: Bool = false, busy: Bool = false) {
        self.isOn = isOn
        self.busy = busy
    }

    /// Both items stay out of the menu while Vega is off.
    public var showsItems: Bool { isOn }

    /// The Dock menu is short, so there the item says only what it does.
    public static let dockAskTitle = "Ask Vega…"

    /// Stopping only means something while Vega works on something.
    public func allows(_ command: VegaMenuCommand) -> Bool {
        switch command {
        case .ask: isOn
        case .stop: isOn && busy
        }
    }
}
