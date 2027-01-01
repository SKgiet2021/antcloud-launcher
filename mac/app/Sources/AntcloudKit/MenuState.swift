import Foundation

/// What the pages say about the session, so that menu items can be named,
/// ticked and greyed out.
public struct MenuState: Equatable, Sendable {
    public enum Recording: String, Sendable {
        case idle = "Idle"
        case recording = "Recording"
        case paused = "Paused"
        case finalizing = "Finalizing"
    }

    /// The page reports changes with this call. It never reaches the engine.
    public static let method = "app.menuState"

    public var signedIn = false
    public var canStart = false
    public var machineOn = false
    public var sessionID: String?
    /// A start that has no PC yet. Nothing is lost by quitting then.
    public var waiting = false
    public var startWaits = false
    public var streaming = false
    public var kept = false
    public var recording = Recording.idle
    public var microphone = false
    public var mini = false

    public init() {}

    public init(payload: JSONValue) {
        signedIn = payload["signedIn"]?.boolValue ?? false
        canStart = payload["canStart"]?.boolValue ?? false
        machineOn = payload["machineOn"]?.boolValue ?? false
        sessionID = payload["sessionId"]?.stringValue
        waiting = payload["waiting"]?.boolValue ?? false
        startWaits = payload["startWaits"]?.boolValue ?? false
        streaming = payload["streaming"]?.boolValue ?? false
        kept = payload["kept"]?.boolValue ?? false
        recording = payload["recording"]?.stringValue.flatMap(Recording.init(rawValue:)) ?? .idle
        microphone = payload["microphone"]?.boolValue ?? false
        mini = payload["mini"]?.boolValue ?? false
    }

    public func canTurnOff(_ id: String) -> Bool {
        (machineOn || startWaits) && sessionID == id && !id.isEmpty
    }

    public func allows(_ command: MenuCommand) -> Bool {
        switch command {
        case .home, .history, .speedTest, .settings, .logs: signedIn
        case .start: canStart
        case .stop: machineOn || waiting
        case .showStream: streaming || kept
        case .record: (streaming && recording != .finalizing) || recording == .recording || recording == .paused
        case .pause: recording == .recording || recording == .paused
        case .screenshot, .saveReplay, .sendClipboard: streaming
        case .smallStream: streaming && !kept
        case .microphone, .vega: signedIn
        case .shortcuts, .legal: true
        }
    }

    public func title(for command: MenuCommand) -> String {
        switch command {
        case .record: recording == .recording || recording == .paused ? "Stop Recording" : "Start Recording"
        case .pause: recording == .paused ? "Resume Recording" : "Pause Recording"
        case .stop where waiting: "Stop Waiting…"
        case .showStream: kept ? "Return to Stream" : "Show Stream"
        default: command.title
        }
    }
}

/// Menu items that the pages carry out. The raw value is what the page hears.
public enum MenuCommand: String, CaseIterable, Sendable {
    case home, history, settings, logs, start, stop, record, pause, screenshot, microphone, vega, shortcuts, legal
    case speedTest = "speedtest"
    case showStream = "return"
    case sendClipboard = "send-clipboard"
    case smallStream = "small-stream"
    case saveReplay = "save-replay"

    public var title: String {
        switch self {
        case .home: "Home"
        case .history: "History"
        case .speedTest: "Speed Test"
        case .settings: "Settings…"
        case .logs: "Logs"
        case .start: "Start PC"
        case .stop: "Stop PC…"
        case .showStream: "Show Stream"
        case .record: "Start Recording"
        case .pause: "Pause Recording"
        case .screenshot: "Take Screenshot"
        case .microphone: "Microphone"
        case .sendClipboard: "Type Clipboard Text on PC"
        case .smallStream: "Small Stream"
        case .saveReplay: "Save Instant Replay"
        case .vega: "Ask Vega"
        case .shortcuts: "Keyboard Shortcuts"
        case .legal: "Terms and Legal"
        }
    }

    /// These change what the window shows, so the window has to be visible.
    public var needsWindow: Bool {
        switch self {
        case .home, .history, .speedTest, .settings, .logs, .start, .stop, .vega, .shortcuts, .legal: true
        case .showStream, .record, .pause, .screenshot, .saveReplay, .microphone, .sendClipboard, .smallStream: false
        }
    }
}
