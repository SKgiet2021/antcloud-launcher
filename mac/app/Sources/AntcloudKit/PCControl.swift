import Foundation

/// Words Siri and the Shortcuts app show or say. Plain and short, like the window.
public enum PCMessage {
    public static let notReady = "Antcloud is not ready yet. Open Antcloud, then try again."
    public static let signIn = "Open Antcloud and sign in first."
    public static let started = "Starting your PC."
    public static let alreadyOn = "Your PC is already on."
    public static let alreadyStarting = "Your PC is already starting."
    public static let stillShuttingDown = "Your PC is still shutting down. Try again in a moment."
    public static let couldNotStart = "Your PC could not start. Open Antcloud to see what happened."
    public static let stopQuestion = "Turn off your PC? Your PC shuts down and saves its disk. Save your open work first."
    public static let stopNotConnected = "This Mac is not connected to your PC, so it could not stop it. Connect first and then stop it, or stop it on the device that is streaming it."
    public static let stopNotSent = "The stop may not have reached your PC. Without a connection it usually turns itself off after about 90 seconds."
    /// When session.current gave no reconnect flag, say what is true either way.
    public static let stopNotSentUnknown = "The stop did not reach your PC, so it may still be on. Open Antcloud to see it."
    public static let stopping = "Turning off your PC."
    public static let alreadyOff = "Your PC is already off."
    public static let nothingStopped = "Nothing was turned off."
    public static let couldNotStop = "Could not turn off your PC. Open Antcloud to see what happened."
    public static let openingStream = "Opening the stream."
    public static let openingStreamSlow = "Opening your stream. It can take a moment."
    public static let pcOff = "Your PC is off. Start it first."
    public static let stillStarting = "Your PC is still starting. Try again in a moment."
    public static let pcShuttingDown = "Your PC is shutting down."
    public static let streamDidNotOpen = "The stream did not open. Open Antcloud to try again."
    public static let problem = "Something went wrong with your PC. Open Antcloud to see what happened."
    public static let unknownTime = "I don't know how much time is left."
    public static let noTime = "No plan time left."
}

public struct PCReply: Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public enum PCStopStep: Equatable, Sendable {
    case ask(onSince: Date?)
    case reply(PCReply)
}

public enum PCControlFailure: Error, Equatable, Sendable {
    case notReady
    case failed(String)
    /// A connect or start reached the engine and the answer did not arrive in time.
    case underWay
}

public enum EngineCallResult: Equatable, Sendable {
    case success(JSONValue)
    case failure(PCControlFailure)
}

/// What the engine last said about the PC, in the app's own words.
public struct PCStatus: Equatable, Sendable {
    public var state: PCState
    public var placeInLine: Int?
    public var minutesLeft: Int?
    public var onSince: Date?
    /// Nil when the engine's snapshot does not say whether this is a reconnect offer.
    public var reconnectOffered: Bool?
    private(set) var stopNotSent = false

    public init(
        state: PCState,
        placeInLine: Int? = nil,
        minutesLeft: Int? = nil,
        onSince: Date? = nil,
        reconnectOffered: Bool? = nil
    ) {
        self.state = state
        self.placeInLine = placeInLine
        self.minutesLeft = minutesLeft
        self.onSince = onSince
        self.reconnectOffered = reconnectOffered
    }

    /// Reads the answer to `session.current`, or a snapshot event plus the last plan.
    /// `rememberedMinutes` stands in for a missing time left before the plan's own value.
    public init?(snapshot: JSONValue, plan: JSONValue?, rememberedMinutes: Int? = nil) {
        guard let rawState = snapshot["state"]?.stringValue else { return nil }
        switch rawState {
        case "LoggedOut": state = .loggedOut
        case "Idle": state = .off
        case "Starting", "Booting": state = .starting
        case "Ready": state = .ready
        case "Connecting": state = .connecting
        case "Streaming": state = .streaming
        case "KeepAlive": state = .kept
        case "Cooldown":
            if snapshot["startWaits"]?.boolValue == true {
                state = .starting
            } else if snapshot["error"]?.stringValue == "stopNotSent" {
                stopNotSent = true
                state = .problem
            } else {
                state = .shuttingDown
            }
        case "Error": state = .problem
        default: state = .problem
        }

        let queue = snapshot["queuePosition"]?.intValue.map { Int($0) }
        if state == .loggedOut {
            placeInLine = nil
        } else if queue == -1 || (queue ?? 0) > 0 {
            placeInLine = queue
        } else {
            placeInLine = nil
        }

        let timeLeft = snapshot["timeLeftMinutes"]?.intValue.map { Int($0) }
        let planLeft = plan?["leftMinutes"]?.intValue.map { Int($0) }
        if state == .loggedOut {
            minutesLeft = nil
            onSince = nil
        } else {
            if let minutes = timeLeft ?? rememberedMinutes ?? planLeft {
                minutesLeft = max(0, minutes)
            } else {
                minutesLeft = nil
            }
            onSince = snapshot["onSince"]?.stringValue.flatMap(Self.parseDate)
        }
        reconnectOffered = snapshot["reconnectOffered"]?.boolValue
    }

    public init?(current: JSONValue, rememberedMinutes: Int? = nil) {
        guard let snapshot = current["snapshot"] else { return nil }
        let plan = current["plan"] == .null ? nil : current["plan"]
        self.init(snapshot: snapshot, plan: plan, rememberedMinutes: rememberedMinutes)
    }

    public func summary(checkedAt: Date) -> SessionSummary {
        SessionSummary(
            state: state,
            placeInLine: placeInLine,
            minutesLeft: minutesLeft,
            onSince: onSince,
            checkedAt: checkedAt
        )
    }

    public func spokenAnswer(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        if stopNotSent { return PCMessage.stopNotSent }
        let first: String
        switch state {
        case .loggedOut:
            return PCMessage.signIn
        case .off:
            first = "Your PC is off."
        case .starting:
            if placeInLine == -1 {
                first = "Your PC is starting. Waiting for a free PC."
            } else if let number = placeInLine, number > 0 {
                first = "Your PC is starting. You are number \(number) in line."
            } else {
                first = "Your PC is starting."
            }
        case .ready, .connecting, .streaming, .kept:
            let since = onSince.map { "on since \(SummaryText.datePhrase($0, now: now, timeZone: timeZone))" } ?? "on"
            var sentences = ["Your PC is \(since)."]
            switch state {
            case .ready: sentences.append("It is ready to connect.")
            case .connecting: sentences.append("The stream is opening.")
            case .streaming: sentences.append("The stream is open.")
            case .kept: sentences.append("It is kept on.")
            default: break
            }
            first = sentences.joined(separator: " ")
        case .shuttingDown:
            first = "Your PC is shutting down."
        case .problem:
            first = PCMessage.problem
        }
        return "\(first) \(timeSentence)"
    }

    private var timeSentence: String {
        guard let minutesLeft else { return PCMessage.unknownTime }
        guard minutesLeft > 0 else { return PCMessage.noTime }
        return "\(SummaryText.spokenMinutes(minutesLeft)) left."
    }

    private static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var normalized = trimmed
        if let dot = trimmed.firstIndex(of: ".") {
            let afterDot = trimmed.index(after: dot)
            let end = trimmed[afterDot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" || $0 == "z" })
                ?? trimmed.endIndex
            let fraction = trimmed[afterDot..<end]
            let fixed: String
            if fraction.count > 3 {
                fixed = String(fraction.prefix(3))
            } else if fraction.count < 3 {
                fixed = String(fraction) + String(repeating: "0", count: 3 - fraction.count)
            } else {
                fixed = String(fraction)
            }
            normalized.replaceSubrange(afterDot..<end, with: fixed)
        }
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ssXXXXX"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: normalized) { return date }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: normalized) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: normalized)
    }
}

/// The four spoken actions, working only through the app's bridge to its engine.
public struct PCControl: Sendable {
    public typealias Call = @Sendable (_ method: String, _ payload: JSONValue) async -> EngineCallResult
    public typealias ShowStream = @Sendable () async -> Bool

    private let call: Call
    private let showStream: ShowStream
    private let rememberedMinutes: @Sendable () async -> Int?

    public init(
        call: @escaping Call,
        showStream: @escaping ShowStream = { false },
        rememberedMinutes: @escaping @Sendable () async -> Int? = { nil }
    ) {
        self.call = call
        self.showStream = showStream
        self.rememberedMinutes = rememberedMinutes
    }

    public func status() async -> PCReply {
        switch await readStatus() {
        case .success(let status):
            return PCReply(status.spokenAnswer())
        case .failure(.notReady), .failure(.underWay):
            return PCReply(PCMessage.notReady)
        case .failure(.failed(_)):
            return PCReply(PCMessage.problem)
        }
    }

    public func start() async -> PCReply {
        switch await readStatus() {
        case .failure(.notReady), .failure(.underWay):
            return PCReply(PCMessage.notReady)
        case .failure(.failed(_)):
            return PCReply(PCMessage.couldNotStart)
        case .success(let status):
            if status.stopNotSent { return PCReply(PCMessage.stopNotSent) }
            switch status.state {
            case .loggedOut:
                return PCReply(PCMessage.signIn)
            case .starting:
                return PCReply(PCMessage.alreadyStarting)
            case .ready, .connecting, .streaming, .kept:
                return PCReply(PCMessage.alreadyOn)
            case .shuttingDown:
                return PCReply(PCMessage.stillShuttingDown)
            case .problem:
                switch await call("session.dismissError", .null) {
                case .success:
                    // Dismissing can leave the PC on, so look again before starting.
                    switch await readStatus() {
                    case .failure(.notReady), .failure(.underWay):
                        return PCReply(PCMessage.notReady)
                    case .failure(.failed(_)):
                        return PCReply(PCMessage.couldNotStart)
                    case .success(let after):
                        switch after.state {
                        case .loggedOut:
                            return PCReply(PCMessage.signIn)
                        case .starting:
                            return PCReply(PCMessage.alreadyStarting)
                        case .ready, .connecting, .streaming, .kept:
                            return PCReply(PCMessage.alreadyOn)
                        case .shuttingDown:
                            return PCReply(PCMessage.stillShuttingDown)
                        case .problem:
                            return PCReply(PCMessage.couldNotStart)
                        case .off:
                            break
                        }
                    }
                case .failure(.notReady), .failure(.underWay):
                    return PCReply(PCMessage.notReady)
                case .failure(.failed(_)):
                    return PCReply(PCMessage.couldNotStart)
                }
            case .off:
                break
            }
        }

        let settings: JSONValue
        switch await call("settings.get", .null) {
        case .success(let value) where value.objectValue != nil:
            settings = value
        case .failure(.notReady), .failure(.underWay):
            return PCReply(PCMessage.notReady)
        case .failure(.failed(_)), .success:
            return PCReply(PCMessage.couldNotStart)
        }

        // Exactly what the page sends when the person presses Start.
        let payload = JSONValue.object([
            "settings": settings,
            "keepAlive": .bool(false),
        ])
        switch await call("session.start", payload) {
        case .success:
            return PCReply(PCMessage.started)
        case .failure(.underWay):
            return PCReply(PCMessage.started)
        case .failure(.notReady):
            return PCReply(PCMessage.notReady)
        case .failure(.failed(_)):
            return PCReply(PCMessage.couldNotStart)
        }
    }

    /// Checks the state before asking the person to confirm.
    public func stopStep() async -> PCStopStep {
        switch await readStatus() {
        case .failure(.notReady), .failure(.underWay):
            return .reply(PCReply(PCMessage.notReady))
        case .failure(.failed(_)):
            return .reply(PCReply(PCMessage.couldNotStop))
        case .success(let status):
            if status.stopNotSent { return .reply(PCReply(PCMessage.stopNotSent)) }
            switch status.state {
            case .loggedOut:
                return .reply(PCReply(PCMessage.signIn))
            case .off, .shuttingDown:
                return .reply(PCReply(PCMessage.alreadyOff))
            default:
                return .ask(onSince: status.onSince)
            }
        }
    }

    public func stopConfirmed(onSince: Date?) async -> PCReply {
        let reconnectOffered: Bool?
        switch await readStatus() {
        case .failure(.notReady), .failure(.underWay):
            return PCReply(PCMessage.notReady)
        case .failure(.failed(_)):
            return PCReply(PCMessage.couldNotStop)
        case .success(let status):
            if status.stopNotSent { return PCReply(PCMessage.stopNotSent) }
            reconnectOffered = status.reconnectOffered
            switch status.state {
            case .loggedOut:
                return PCReply(PCMessage.signIn)
            case .off, .shuttingDown:
                return PCReply(PCMessage.alreadyOff)
            default:
                // A start that finished during the question is still the same PC.
                if let onSince, let now = status.onSince, now != onSince { return PCReply(PCMessage.nothingStopped) }
            }
        }

        switch await call("session.stop", .null) {
        case .success(let result):
            if result["cancelled"]?.boolValue == true { return PCReply("Start cancelled.") }
            if result["sent"]?.boolValue == false {
                switch reconnectOffered {
                case .some(true): return PCReply(PCMessage.stopNotConnected)
                case .some(false): return PCReply(PCMessage.stopNotSent)
                case .none: return PCReply(PCMessage.stopNotSentUnknown)
                }
            }
            return PCReply(PCMessage.stopping)
        case .failure(.notReady), .failure(.underWay):
            return PCReply(PCMessage.notReady)
        case .failure(.failed(_)):
            return PCReply(PCMessage.couldNotStop)
        }
    }

    public func openStream() async -> PCReply {
        switch await readStatus() {
        case .failure(.notReady), .failure(.underWay):
            return PCReply(PCMessage.notReady)
        case .failure(.failed(_)):
            return PCReply(PCMessage.streamDidNotOpen)
        case .success(let status):
            if status.stopNotSent { return PCReply(PCMessage.stopNotSent) }
            switch status.state {
            case .loggedOut:
                return PCReply(PCMessage.signIn)
            case .off:
                return PCReply(PCMessage.pcOff)
            case .starting:
                return PCReply(PCMessage.stillStarting)
            case .shuttingDown:
                return PCReply(PCMessage.pcShuttingDown)
            case .problem:
                return PCReply(PCMessage.streamDidNotOpen)
            case .connecting:
                _ = await showStream()
                return PCReply(PCMessage.openingStream)
            case .streaming:
                let shown = await showStream()
                return PCReply(shown ? PCMessage.openingStream : PCMessage.streamDidNotOpen)
            case .ready, .kept:
                let settings: JSONValue
                switch await call("settings.get", .null) {
                case .success(let value) where value.objectValue != nil:
                    settings = value
                case .failure(.notReady), .failure(.underWay):
                    return PCReply(PCMessage.notReady)
                case .failure(.failed(_)), .success:
                    return PCReply(PCMessage.streamDidNotOpen)
                }
                switch await call("session.connect", .object(["settings": settings])) {
                case .success:
                    _ = await showStream()
                    return PCReply(PCMessage.openingStream)
                case .failure(.underWay):
                    return PCReply(PCMessage.openingStreamSlow)
                case .failure(.notReady):
                    return PCReply(PCMessage.notReady)
                case .failure(.failed(_)):
                    return PCReply(PCMessage.streamDidNotOpen)
                }
            }
        }
    }

    private func readStatus() async -> Result<PCStatus, PCControlFailure> {
        switch await call("session.current", .null) {
        case .success(let value):
            let remembered = await rememberedMinutes()
            guard let status = PCStatus(current: value, rememberedMinutes: remembered) else {
                return .failure(.failed("bad reply"))
            }
            return .success(status)
        case .failure(let failure):
            return .failure(failure)
        }
    }
}

/// What the AppIntents in the app call. The app installs the control it wired to
/// its one engine; before that, every action says the app is not ready.
@MainActor
public final class PCIntentRuntime {
    public static let shared = PCIntentRuntime()
    private var control: PCControl?

    private init() {}

    public func install(_ control: PCControl?) {
        self.control = control
    }

    public func start() async -> PCReply {
        guard let control else { return PCReply(PCMessage.notReady) }
        return await control.start()
    }

    public func stopStep() async -> PCStopStep {
        guard let control else { return .reply(PCReply(PCMessage.notReady)) }
        return await control.stopStep()
    }

    public func stopConfirmed(onSince: Date?) async -> PCReply {
        guard let control else { return PCReply(PCMessage.notReady) }
        return await control.stopConfirmed(onSince: onSince)
    }

    public func openStream() async -> PCReply {
        guard let control else { return PCReply(PCMessage.notReady) }
        return await control.openStream()
    }

    public func status() async -> PCReply {
        guard let control else { return PCReply(PCMessage.notReady) }
        return await control.status()
    }
}
