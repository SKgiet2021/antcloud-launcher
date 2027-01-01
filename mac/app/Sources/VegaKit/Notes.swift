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
                guard !Self.opposite(task, note.task), !Self.shownSteps(note.steps).isEmpty else { continue }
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
        try lock.withLock { state in
            let manager = FileManager.default
            if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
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

    /// Short words for a step of the live voice's own box, like `click "Insert"` or `press ctrl+s`.
    /// Without coordinates and without typed text: only `type the text` and the field's name.
    static func line(for action: AgentDo, marks: [Int: String] = [:]) -> String {
        func quote(_ text: String) -> String {
            let one = flat(text, most: 60).replacingOccurrences(of: "\"", with: "'")
            return one.isEmpty ? "" : "\"\(one)\""
        }
        func name(_ mark: Int) -> String {
            let words = quote(marks[mark] ?? "")
            return words.isEmpty ? "" : " \(words)"
        }
        func field(_ mark: Int) -> String {
            let words = quote(marks[mark] ?? "")
            return words.isEmpty ? "" : " in \(words)"
        }
        switch action {
        case .open(let name, _):
            let words = quote(name)
            return words.isEmpty ? "open" : "open \(words)"
        case .site(let name, _):
            let words = quote(name)
            return words.isEmpty ? "site" : "site \(words)"
        case .folder(let name):
            let words = quote(name)
            return words.isEmpty ? "folder" : "folder \(words)"
        case .show(let name):
            let words = quote(name)
            return words.isEmpty ? "show" : "show \(words)"
        case .close(let name):
            let words = quote(name)
            return words.isEmpty ? "close" : "close \(words)"
        case .click(let mark, let double, let right):
            let kind = double ? "double_click" : right ? "right_click" : "click"
            return kind + name(mark)
        case .type(_, let mark, let enter):
            return "type the text" + (mark.map(field) ?? "") + (enter ? " and press enter" : "")
        case .fill(_, let mark):
            return "type the text" + field(mark)
        case .pick(let value, let mark):
            let chosen = quote(value)
            return "pick" + (chosen.isEmpty ? "" : " \(chosen)") + field(mark)
        case .tick(let mark, let on):
            return (on ? "tick" : "untick") + name(mark)
        case .press(let keys, let times):
            return "press \(keys.text)" + (times > 1 ? " \(times) times" : "")
        case .hover(let mark):
            let words = name(mark)
            return words.isEmpty ? "hover" : "hover" + words
        case .point(let p):
            let kind = p.action == .hover ? "hover" : p.action == .double ? "double_click" : p.action == .right ? "right_click" : "click"
            let words = quote(p.target)
            return kind + (words.isEmpty ? "" : " \(words)")
        case .lookClose:
            return "look closer"
        case .slide(let mark, let percent):
            return "slide" + name(mark) + " to \(Int(percent.rounded()))"
        case .place(let name, let place):
            let target = quote(name ?? "")
            return target.isEmpty ? "place \(place)" : "place \(target) \(place)"
        case .scroll(let down, let pages, _):
            return "scroll \(down ? "down" : "up") \(pages)"
        case .drag(let from, let to):
            let a = quote(marks[from] ?? ""), b = quote(marks[to] ?? "")
            return a.isEmpty || b.isEmpty ? "drag" : "drag \(a) to \(b)"
        case .volume(let percent):
            return "volume \(percent)"
        case .mute(let on):
            return on ? "mute" : "unmute"
        case .wait(let seconds):
            return "wait \(seconds == seconds.rounded() ? String(Int(seconds)) : String(seconds))"
        case .deleteFile(let name, _):
            let file = quote(name)
            return file.isEmpty ? "delete_file" : "delete_file \(file)"
        case .renameFile(let name, _, let to):
            let file = quote(name), newer = quote(to)
            return newer.isEmpty ? "rename_file \(file)" : "rename_file \(file) to \(newer)"
        case .moveFile(let name, _, let to):
            let file = quote(name), folder = quote(to)
            return folder.isEmpty ? "move_file \(file)" : "move_file \(file) to \(folder)"
        case .sendToMac(let name, _):
            let file = quote(name)
            return file.isEmpty ? "send_to_mac" : "send_to_mac \(file)"
        case .emptyBin: return "empty_bin"
        case .openBin: return "open_bin"
        case .owner: return "ask the owner"
        case .teach: return "show the owner where to click"
        case .draw: return "draw"
        }
    }

    /// Up to 8 lines for these actions; a step repeated directly after itself is written once.
    /// Key presses are left out, except a plain enter, so a note never pushes her to the keyboard.
    static func lines(for actions: [AgentDo], marks: [Int: String] = [:]) -> [String] {
        var lines: [String] = []
        for action in actions {
            if case .press(let keys, let times) = action, keys.text.lowercased() != "enter" || times != 1 { continue }
            let one = line(for: action, marks: marks)
            guard !one.isEmpty, one != lines.last else { continue }
            lines.append(one)
            if lines.count == 8 { break }
        }
        return lines
    }

    /// Text the model must never keep in a note: addresses, links, long numbers and secrets by name.
    static func privateWords(_ text: String) -> Bool {
        if Lookup.privateWords(text) || Routines.secret(text) { return true }
        // "VS Code", "graphics card" and "pin the folder" are everyday words. "My PIN" and "the code" are not.
        let everyday = #"(?im)\b(?:vs|visual studio|source|qr) code\b|\b(?:graphics?|video|sound|network|memory|sd) cards?\b|(?:^|[,.;:]|\b(?:and|then|please)\b)\s*pin (?:the|this|that|it|these|those)\b"#
        let rest = text.replacingOccurrences(of: everyday, with: " ", options: .regularExpression)
        return rest.range(of: #"(?i)\b(password|pin|code|card|login|otp|totp|2fa|mfa|one[\s._-]*time|cvv|cvc|passcode)s?\b"#, options: .regularExpression) != nil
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
        !opposite(a, b) && similarity(tokens(a), tokens(b)) >= enough
    }

    private static let opposites: [(String, String)] = [
        ("on", "off"), ("up", "down"), ("in", "out"), ("open", "close"), ("show", "hide"),
        ("enable", "disable"), ("start", "stop"), ("install", "uninstall"), ("mute", "unmute"),
        ("lock", "unlock"), ("connect", "disconnect"), ("add", "remove"),
        ("bigger", "smaller"), ("louder", "quieter"),
    ]

    private static let negatives: Set<String> = ["not", "no", "don't", "never", "without"]

    /// Words as written, keeping the short and negative words that Book.tokens leaves out.
    private static func words(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "`", with: "'")
        var out = Set<String>(), current = ""
        for character in folded {
            if character.isLetter || character.isNumber || (character == "'" && !current.isEmpty) {
                current.append(character)
            } else if !current.isEmpty {
                out.insert(current)
                current = ""
            }
        }
        if !current.isEmpty { out.insert(current) }
        return out
    }

    /// True when two tasks ask for opposite things, or only one of them says not, no, don't, never or without.
    private static func opposite(_ a: String, _ b: String) -> Bool {
        let first = words(a), second = words(b)
        for (left, right) in opposites {
            let one = (first.contains(left), first.contains(right)), other = (second.contains(left), second.contains(right))
            // "Open the mail and close the browser" has both words and is still the same task as itself.
            if one != other, (one.0 && other.1) || (one.1 && other.0) { return true }
        }
        return first.contains(where: negatives.contains) != second.contains(where: negatives.contains)
    }

    /// Steps of an older note that still help: key presses are left out, except a plain enter.
    static func shownSteps(_ steps: [String]) -> [String] {
        steps.filter { step in
            let one = step.trimmingCharacters(in: .whitespaces).lowercased()
            return !one.hasPrefix("press ") || one == "press enter"
        }
    }

    private static func text(_ note: Note) -> String {
        var lines = [note.task]
        for (i, step) in shownSteps(note.steps).enumerated() { lines.append("\(i + 1). \(step)") }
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
