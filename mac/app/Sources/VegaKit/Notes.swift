import Foundation
import os

/// Short notes of how a task was done before, in words only, as a hint for the model next time.
/// Never a coordinate, never a text that was typed. A hint is all it is: nothing is ever replayed.
public final class Notes: Sendable {
    private struct Note: Codable, Sendable {
        var task: String
        var steps: [String]
        /// When the note was last kept or shown, so that the oldest unused leaves first.
        var used: Int
    }

    private struct Stored: Codable, Sendable {
        var notes: [Note]
    }

    private struct State: Sendable {
        var notes: [Note] = []
        var tick = 0
    }

    private static let most = 200
    private static let enough = 0.6
    private static let longest = 500

    private let file: URL
    private let lock: OSAllocatedUnfairLock<State>

    public init(file: URL) {
        self.file = file
        lock = OSAllocatedUnfairLock(initialState: Self.load(file))
    }

    /// The best note whose task has the same meaning by its words, at most 500 characters. nil when none fits.
    public func find(_ task: String) -> String? {
        let wanted = Self.tokens(task)
        guard !wanted.isEmpty else { return nil }
        return lock.withLock { state in
            var best: (index: Int, score: Double)?
            for (i, note) in state.notes.enumerated() {
                let score = Self.similarity(wanted, Self.tokens(note.task))
                guard score >= Self.enough else { continue }
                // A better match wins; on a tie the one used more recently.
                if let b = best, score < b.score || (score == b.score && note.used <= state.notes[b.index].used) { continue }
                best = (i, score)
            }
            guard let best else { return nil }
            state.tick += 1
            state.notes[best.index].used = state.tick
            let answer = Self.text(state.notes[best.index])
            Self.save(state.notes, to: file)
            return answer
        }
    }

    /// Keeps a note of a task and its short step lines. A private task is never kept.
    /// If the same task is known, only a run with fewer steps replaces it: the shorter way is the better hint.
    public func keep(task: String, steps: [String]) {
        let cleanTask = Self.flat(task, most: 500)
        let cleanSteps = Array(steps.compactMap(Self.cleanStep).prefix(8))
        guard !cleanTask.isEmpty, !cleanSteps.isEmpty else { return }
        guard !Self.privateWords(cleanTask), !cleanSteps.contains(where: Self.privateWords) else { return }
        lock.withLock { state in
            state.tick += 1
            let stamp = state.tick
            if let i = state.notes.firstIndex(where: { Self.same($0.task, cleanTask) }) {
                if cleanSteps.count < state.notes[i].steps.count {
                    state.notes[i] = Note(task: cleanTask, steps: cleanSteps, used: stamp)
                } else {
                    state.notes[i].used = stamp
                }
            } else {
                state.notes.append(Note(task: cleanTask, steps: cleanSteps, used: stamp))
            }
            Self.trim(&state)
            Self.save(state.notes, to: file)
        }
    }

    /// Deletes the file and forgets every note.
    public func forget() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
        lock.withLock { state in
            state.notes = []
            state.tick = 0
        }
    }

    // MARK: Words for steps

    /// Short words for what a step did, like `click "Insert"` or `press ctrl+s`.
    /// Without coordinates; typed text is only `type the text`.
    static func line(for step: Step) -> String {
        func quote(_ text: String) -> String {
            // The words stand in quotation marks, so none may be inside.
            let one = flat(text, most: 60).replacingOccurrences(of: "\"", with: "'")
            return one.isEmpty ? "" : "\"\(one)\""
        }
        /// The words on the target, or the step's own words when nothing was written on it.
        func target(_ on: String, _ say: String) -> String {
            let words = quote(on.isEmpty ? say : on)
            return words.isEmpty ? "" : " \(words)"
        }
        switch step.move {
        case .click(_, let button, let count, let on):
            let kind: String
            switch (count, button) {
            case (2, _): kind = "double_click"
            case (3, _): kind = "triple_click"
            case (_, .right): kind = "right_click"
            case (_, .middle): kind = "middle_click"
            case (_, .back): kind = "back_click"
            case (_, .forward): kind = "forward_click"
            default: kind = "click"
            }
            let held = step.held.isEmpty ? "" : step.held.joined(separator: "+") + "+"
            return held + kind + target(on, step.say)
        case .longPress(_, _, let on), .longPressButton(_, _, _, let on): return "long_press" + target(on, step.say)
        case .hover(_, let on): return "hover" + target(on, step.say)
        case .drag:
            // A drag has no words of its own at its two ends: the model's sentence names them.
            let said = flat(step.say, most: 100)
            let rest = said.lowercased().hasPrefix("drag ") ? String(said.dropFirst(5)) : said
            if let range = rest.range(of: " to ", options: .caseInsensitive) {
                let from = quote(String(rest[..<range.lowerBound])), to = quote(String(rest[range.upperBound...]))
                if !from.isEmpty, !to.isEmpty { return "drag \(from) to \(to)" }
            }
            return quote(said).isEmpty ? "drag" : "drag \(quote(said))"
        case .sweep(let sweep):
            let held = step.held.isEmpty ? "" : step.held.joined(separator: "+") + "+"
            let button = sweep.button == .left ? "" : " \(sweep.button.rawValue)"
            return "\(held)drag\(button) through \(sweep.points.count) points"
        case .draw: return "draw"
        case .scroll(_, let down, let notches): return "scroll \(down ? "down" : "up") \(notches)"
        case .scrollWays(_, let direction, let notches):
            let held = step.held.isEmpty ? "" : step.held.joined(separator: "+") + "+"
            return "\(held)scroll \(direction.rawValue) \(notches)"
        case .turn(let turn):
            let held = step.held.isEmpty ? "" : step.held.joined(separator: "+") + "+"
            let button = turn.button.map { " \($0.rawValue)" } ?? ""
            return "\(held)turn\(button) \(turn.dx),\(turn.dy)"
        case .find(let words, _, _):
            let asked = quote(words)
            return asked.isEmpty ? "scroll_to" : "scroll_to \(asked)"
        case .type(_, let enter): return "type the text" + (enter ? " and press enter" : "")
        case .select: return "select the text"
        case .press(let keys): return "press \(keys.text)"
        case .holdKey(let keys, _): return "hold \(keys.text)"
        // A web address is a private thing like any web text, so only the act itself is kept.
        case .command(let command): return command.act == "open_web" ? "open_web" : command.text
        case .lookUp(let words):
            let asked = quote(words)
            return asked.isEmpty ? "look_up" : "look_up \(asked)"
        case .wait(let seconds): return "wait \(seconds == seconds.rounded() ? String(Int(seconds)) : String(seconds))"
        case .ask: return "ask the owner"
        case .done, .giveUp: return "finish"
        }
    }

    /// Up to 8 lines for these steps; a step repeated directly after itself is written once.
    static func lines(for steps: [Step]) -> [String] {
        var lines: [String] = []
        for step in steps {
            let one = line(for: step)
            guard !one.isEmpty, one != lines.last else { continue }
            lines.append(one)
            if lines.count == 8 { break }
        }
        return lines
    }

    /// Text the model must never keep in a note: addresses, links, long numbers and secrets by name.
    static func privateWords(_ text: String) -> Bool {
        if Lookup.privateWords(text) { return true }
        return text.range(of: #"(?i)\b(password|pin|code|card|login)s?\b"#, options: .regularExpression) != nil
    }

    // MARK: Meaning

    /// The words of a task, without numbers: 30 and 50 name the same task.
    static func tokens(_ text: String) -> Set<String> {
        Set(Book.tokens(text).filter { !$0.allSatisfy(\.isNumber) })
    }

    static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        similarity(tokens(a), tokens(b)) >= enough
    }

    private static func text(_ note: Note) -> String {
        var lines = [note.task]
        for (i, step) in note.steps.enumerated() { lines.append("\(i + 1). \(step)") }
        return String(lines.joined(separator: "\n").prefix(longest))
    }

    // MARK: File

    private static func load(_ file: URL) -> State {
        var state = State()
        guard let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            // A damaged file counts as empty.
            return state
        }
        for note in stored.notes where !note.task.isEmpty && !note.steps.isEmpty {
            state.notes.append(Note(task: note.task, steps: Array(note.steps.prefix(8)), used: note.used))
        }
        state.tick = state.notes.map(\.used).max() ?? 0
        trim(&state)
        return state
    }

    /// Written atomically. The file belongs only to the owner, and the folder made for it too.
    private static func save(_ notes: [Note], to file: URL) {
        let manager = FileManager.default, folder = file.deletingLastPathComponent()
        do {
            if !manager.fileExists(atPath: folder.path) {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            ownerOnly(folder, 0o700)
            guard let data = try? JSONEncoder().encode(Stored(notes: notes)) else { return }
            try data.write(to: file, options: .atomic)
            ownerOnly(file, 0o600)
        } catch {
            // A hint is never worth failing a task for: a file that cannot be written stays as it was.
        }
    }

    private static func ownerOnly(_ url: URL, _ mode: Int) {
        // Never narrow shared or home folders themselves, only a folder made for the notes.
        let shared: Set<String> = ["/", "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", NSHomeDirectory()]
        if mode == 0o700, shared.contains(url.standardizedFileURL.path) { return }
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private static func trim(_ state: inout State) {
        while state.notes.count > most {
            let oldest = state.notes.indices.min { state.notes[$0].used < state.notes[$1].used } ?? 0
            state.notes.remove(at: oldest)
        }
    }

    private static func cleanStep(_ text: String) -> String? {
        let one = flat(text, most: 120)
        return one.isEmpty ? nil : one
    }

    private static func flat(_ text: String, most: Int) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines).joined(separator: " ")
        let clean = lines.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(clean.prefix(most))
    }
}
