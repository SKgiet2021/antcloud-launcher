import Darwin
import Foundation

/// The few things the widget and the spoken answers need to know about the PC.
public enum PCState: String, Codable, Equatable, Sendable {
    case loggedOut
    case off
    case starting
    case ready
    case connecting
    case streaming
    case kept
    case shuttingDown
    case problem
}

/// What the app writes for the widget. No names, addresses or account details.
public struct SessionSummary: Codable, Equatable, Sendable {
    public var state: PCState
    public var placeInLine: Int?
    public var minutesLeft: Int?
    public var onSince: Date?
    public var checkedAt: Date

    public init(state: PCState, placeInLine: Int? = nil, minutesLeft: Int? = nil, onSince: Date? = nil, checkedAt: Date) {
        self.state = state
        self.placeInLine = placeInLine
        self.minutesLeft = minutesLeft
        self.onSince = onSince
        self.checkedAt = checkedAt
    }

    private enum CodingKeys: String, CodingKey {
        case state, placeInLine, minutesLeft, onSince, checkedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(PCState.self, forKey: .state)
        placeInLine = try container.decodeIfPresent(Int.self, forKey: .placeInLine)
        minutesLeft = try container.decodeIfPresent(Int.self, forKey: .minutesLeft)
        onSince = try container.decodeIfPresent(Date.self, forKey: .onSince)
        checkedAt = try container.decode(Date.self, forKey: .checkedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state, forKey: .state)
        if let placeInLine { try container.encode(placeInLine, forKey: .placeInLine) } else { try container.encodeNil(forKey: .placeInLine) }
        if let minutesLeft { try container.encode(minutesLeft, forKey: .minutesLeft) } else { try container.encodeNil(forKey: .minutesLeft) }
        if let onSince { try container.encode(onSince, forKey: .onSince) } else { try container.encodeNil(forKey: .onSince) }
        try container.encode(checkedAt, forKey: .checkedAt)
    }

    /// Whether the widget would show anything different, apart from the check time.
    public func sameMeaning(as other: SessionSummary) -> Bool {
        state == other.state && placeInLine == other.placeInLine &&
            minutesLeft == other.minutesLeft && onSince == other.onSince
    }

    public var title: String {
        switch state {
        case .loggedOut: "Signed out"
        case .off: "PC is off"
        case .starting: "Starting"
        case .ready: "PC is ready"
        case .connecting: "Opening stream"
        case .streaming: "Streaming"
        case .kept: "PC kept on"
        case .shuttingDown: "Shutting down"
        case .problem: "Problem"
        }
    }

    public func detail(now: Date = Date(), timeZone: TimeZone = .current) -> String? {
        switch state {
        case .starting:
            guard let placeInLine else { return nil }
            if placeInLine == -1 { return "Waiting for a free PC" }
            return placeInLine > 0 ? "\(placeInLine) in line" : nil
        case .ready, .connecting, .streaming, .kept:
            guard let onSince else { return nil }
            return "On since \(SummaryText.datePhrase(onSince, now: now, timeZone: timeZone))"
        case .problem:
            return "Open Antcloud to see what happened"
        default:
            return nil
        }
    }

    public var leftText: String? {
        minutesLeft.map { SummaryText.left(minutes: $0) }
    }

    public func checkedText(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        "Last checked \(SummaryText.datePhrase(checkedAt, now: now, timeZone: timeZone))"
    }
}

/// The app writes this file; the sandboxed widget only reads it.
public enum SummaryFile {
    public static func homeDirectory() -> URL {
        // In the widget's sandbox NSHomeDirectory() is the container, so ask the
        // account database for the real home folder.
        if let account = getpwuid(getuid()), let directory = account.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return URL(fileURLWithPath: "/var/empty", isDirectory: true)
    }

    public static func url(home: URL = homeDirectory()) -> URL {
        home.appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Antcloud", isDirectory: true)
            .appendingPathComponent("widget", isDirectory: true)
            .appendingPathComponent("summary.json")
    }

    public static func read(home: URL = homeDirectory()) -> SessionSummary? {
        guard let data = try? Data(contentsOf: url(home: home)) else { return nil }
        return try? decoder().decode(SessionSummary.self, from: data)
    }

    /// Writes with mode 0600, replacing the old file in one step. Failures leave
    /// the last good file in place.
    @discardableResult
    public static func write(_ summary: SessionSummary, home: URL = homeDirectory()) -> Bool {
        let destination = url(home: home)
        guard let data = try? encoder().encode(summary) else { return false }
        return writeAtomically(data, to: destination)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func writeAtomically(_ data: Data, to destination: URL) -> Bool {
        let directory = destination.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return false
        }

        let temporary = directory.appendingPathComponent(
            ".summary-\(getpid())-\(UUID().uuidString).json"
        )
        let descriptor = temporary.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
        }
        guard descriptor >= 0 else { return false }

        var succeeded = true
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(descriptor, base.advanced(by: offset), raw.count - offset)
                if written <= 0 {
                    succeeded = false
                    break
                }
                offset += written
            }
        }
        if succeeded, fsync(descriptor) != 0 { succeeded = false }
        close(descriptor)
        if succeeded {
            succeeded = temporary.path.withCString { source in
                destination.path.withCString { target in
                    rename(source, target) == 0
                }
            }
        }
        if !succeeded {
            _ = temporary.path.withCString { unlink($0) }
        }
        return succeeded
    }
}

public enum SummaryText {
    /// "5h 12m left", "46m left", "No time left".
    public static func left(minutes: Int) -> String {
        guard minutes > 0 else { return "No time left" }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)m left" }
        return "\(hours)h \(String(format: "%02d", rest))m left"
    }

    /// "5 hours and 12 minutes", "1 hour 1 minute", "0 minutes".
    public static func spokenMinutes(_ minutes: Int) -> String {
        let m = max(0, minutes)
        let hours = m / 60
        let rest = m % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) \(hours == 1 ? "hour" : "hours")") }
        if rest > 0 { parts.append("\(rest) \(rest == 1 ? "minute" : "minutes")") }
        return parts.isEmpty ? "0 minutes" : parts.joined(separator: " and ")
    }

    /// "3:15 pm", "yesterday at 11:20 pm", "Mon 3 Nov at 3:15 pm".
    public static func datePhrase(
        _ date: Date,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = timeFormatter(timeZone: timeZone).string(from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            return time
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday at \(time)"
        }
        return "\(dayFormatter(timeZone: timeZone).string(from: date)) at \(time)"
    }

    private static func timeFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "h:mm a"
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        return formatter
    }

    private static func dayFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE d MMM"
        return formatter
    }
}
