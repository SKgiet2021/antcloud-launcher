import CoreFoundation
import CoreGraphics
import Foundation
import os

/// Teaching: notes beside the things on the screen while the owner does it by hand.
extension AgentHand {
    static let teachSeconds: Double = 45
    static let teachHidden = "The owner can't see the stream window now. Tell them in words."
    static let teachStopped = "The owner spoke. The notes are gone. Listen, then show the note again if it is still needed."

    func teach(_ notes: [AgentNote], marks: [Int: AgentMark], view: AgentView) async throws -> AgentResult {
        guard let teacher else { return cant(Self.teachHidden, view: view) }
        guard let note = notes.first else {
            return cant("Notes cannot be shown now. Tell the owner in words where to click.", view: view)
        }
        let extra = max(0, notes.count - 1)
        let box: CGRect
        if note.mark > 0 {
            guard let mark = marks[note.mark] else {
                return cant("There is no number \(note.mark) in the newest picture.", view: view)
            }
            if let why = Self.targetMismatch(note, mark: mark, target: stepTarget, in: view) {
                return cant(why, view: view)
            }
            box = mark.box
        } else {
            guard let place = stepPlace, let point = screenPoint(for: place) else {
                return cant("This note has no number and no x and y. Give the number in the newest list, or x and y.", view: view)
            }
            box = Self.pointBox(point, in: view)
        }
        let placed = [PlacedNote(number: 1, words: note.words, box: box)]
        let outcome: OwnerDid
        do {
            switch try await Self.showNotes(teacher, placed, seconds: Self.teachSeconds, signal: AgentTeachGate.signal) {
            case .did(let answer):
                outcome = answer
            case .stopped:
                return AgentResult(end: .did, say: Self.teachStopped, view: view, changed: false)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PilotError {
            if case .noStream = error { throw error }
            return cant(Self.reason(error), view: current)
        } catch {
            try Task.checkCancellation()
            return cant(Self.reason(error), view: current)
        }
        if outcome == .hidden { return cant(Self.teachHidden, view: view) }
        let after = try await takeLook()
        let leftOut = Self.leftOut(extra)
        let say: String
        switch outcome {
        case .all:
            say = Self.allClicked(placed.count) + (leftOut.isEmpty ? "" : " " + leftOut)
        case .some(let clicked):
            let known = Set(placed.map(\.number))
            let ordered = clicked.sorted().filter { known.contains($0) }
            guard !ordered.isEmpty else {
                say = "The owner has not clicked yet. Ask in one short sentence if they need help." + (leftOut.isEmpty ? "" : " " + leftOut)
                return did(say, before: view, view: after)
            }
            let done = Set(ordered)
            let missed = placed.map(\.number).filter { !done.contains($0) }
            if missed.isEmpty {
                say = Self.allClicked(placed.count) + (leftOut.isEmpty ? "" : " " + leftOut)
            } else {
                say = "The owner clicked \(Self.noteList(ordered)), not \(Self.numberList(missed)). Look where they are and help."
                    + (leftOut.isEmpty ? "" : " " + leftOut)
            }
        case .nothing:
            say = "The owner has not clicked yet. Ask in one short sentence if they need help." + (leftOut.isEmpty ? "" : " " + leftOut)
        case .hidden:
            return cant(Self.teachHidden, view: view)
        }
        return did(say, before: view, view: after)
    }

    private static func allClicked(_ count: Int) -> String {
        let note = count == 1 ? "note" : "notes"
        return "The owner clicked all \(count) \(note). Show the next notes from the new picture."
    }

    private static func leftOut(_ count: Int) -> String {
        guard count > 0 else { return "" }
        return count == 1
            ? "The other note was left out because it belongs to a later screen; notes for later screens come one at a time."
            : "The other \(count) notes were left out because they belong to later screens."
    }

    /// The check clicks use, with the note's words in place of a missing target. Nameless marks pass.
    private static func targetMismatch(_ note: AgentNote, mark: AgentMark, target given: String?, in view: AgentView) -> String? {
        let name = AgentEyes.cleanName(mark.name)
        guard !name.isEmpty, !AgentEyes.nameless(name) else { return nil }
        let explicit = (given ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = explicit.isEmpty ? note.words.trimmingCharacters(in: .whitespacesAndNewlines) : explicit
        var parts = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        // "Click the Settings icon" names the Settings icon.
        if explicit.isEmpty {
            let lead: Set<String> = ["click", "double", "right", "tap", "press", "open", "here", "now", "then", "on", "the", "to"]
            parts = Array(parts.drop { lead.contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) })
        }
        let target = parts.joined(separator: " ")
        guard !target.isEmpty else { return nil }
        let act: AgentDo = .click(mark: mark.number, double: false, right: false)
        if let why = AgentTarget.mismatch(target, act: act, in: view) { return why }
        // The words are the owner's, in any language: only a name given as target must fit.
        guard !explicit.isEmpty, !AgentTarget.fits(target, name), Self.namesAThing(target) else { return nil }
        let shownName = Self.flatText(name), shownTarget = Self.flatText(target)
        let others = view.marks.filter { other in
            guard other.number != mark.number else { return false }
            let otherName = AgentEyes.cleanName(other.name)
            return !otherName.isEmpty && !AgentEyes.nameless(otherName) && AgentTarget.fits(target, otherName)
        }.sorted { $0.number < $1.number }
        if let other = others.first {
            let otherName = Self.flatText(AgentEyes.cleanName(other.name))
            return "Not done: number \(mark.number) is \"\(Self.quotedName(shownName))\", not \"\(Self.quotedName(shownTarget))\". \"\(Self.quotedName(otherName))\" is number \(other.number)."
        }
        return "Not done: number \(mark.number) is \"\(Self.quotedName(shownName))\", not \"\(Self.quotedName(shownTarget))\". Nothing with that name has a number now: do not take a neighbour. Take a fresh look, or give x and y of its middle in the picture."
    }

    private static let namingWords: Set<String> = [
        "click", "double", "right", "tap", "press", "type", "enter", "fill", "pick", "select", "choose",
        "tick", "check", "uncheck", "hover", "point", "drag", "slide", "scroll", "here", "there",
        "it", "this", "that", "these", "those", "then", "now", "please", "again", "first", "second", "third",
        "step", "steps", "once", "twice", "more", "other", "same", "the", "a", "an", "of", "to", "for",
        "with", "at", "by", "and", "or", "on", "off", "in", "into", "out", "up", "down", "left",
        "my", "your", "our", "their", "its", "is", "are", "be", "do", "does", "did", "not", "no", "yes",
        "button", "icon", "symbol", "field", "box", "link", "tab", "menu", "option", "entry", "list", "text",
        "label", "item", "area", "window", "screen",
    ]

    /// Whether the target or note words name a thing, not only say what to do ("click here").
    private static func namesAThing(_ text: String) -> Bool {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let tokens = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return tokens.contains { !namingWords.contains($0) }
    }

    private static func flatText(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func quotedName(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "'")
    }

    /// A small box around a place given as x and y: the same 24 px box the app uses for a pointed place.
    private static func pointBox(_ point: CGPoint, in view: AgentView) -> CGRect {
        let size = view.sight.size.width > 0 && view.sight.size.height > 0 ? view.sight.size : CGSize(width: 1280, height: 720)
        let h1280 = 1280 * size.height / max(1, size.width)
        let width: CGFloat = 24 / 1280
        let height: CGFloat = 24 / max(1, h1280)
        return CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
    }

    private static func noteList(_ numbers: [Int]) -> String {
        "\(numbers.count == 1 ? "note" : "notes") \(numberList(numbers))"
    }

    private static func numberList(_ numbers: [Int]) -> String {
        let words = numbers.map(String.init)
        switch words.count {
        case 0: return ""
        case 1: return words[0]
        case 2: return words[0] + " and " + words[1]
        default: return words.dropLast().joined(separator: ", ") + " and " + words[words.count - 1]
        }
    }
}

// MARK: - Ending a teach wait at once

/// Ends the wait of a teach step: when the owner speaks, its call is cancelled or a newer call arrives.
final class AgentTeachSignal: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State: Sendable {
        var stopped = false
        var observers: [UUID: @Sendable () -> Void] = [:]
    }

    var isStopped: Bool { state.withLock { $0.stopped } }

    /// Runs `action` now when already stopped. nil means it already ran.
    func onStop(_ action: @escaping @Sendable () -> Void) -> UUID? {
        let id = UUID()
        let ran = state.withLock { current -> Bool in
            if current.stopped { return true }
            current.observers[id] = action
            return false
        }
        if ran {
            action()
            return nil
        }
        return id
    }

    func remove(_ id: UUID) {
        state.withLock { _ = $0.observers.removeValue(forKey: id) }
    }

    func stop() {
        let actions = state.withLock { current -> [@Sendable () -> Void] in
            guard !current.stopped else { return [] }
            current.stopped = true
            let all = Array(current.observers.values)
            current.observers.removeAll()
            return all
        }
        for action in actions { action() }
    }
}

/// Carries the running step's signal to the teach wait, also through the app's own task.
enum AgentTeachGate {
    @TaskLocal static var signal: AgentTeachSignal?
}

private enum TeachWaitOutcome: Sendable {
    case did(OwnerDid)
    case stopped
}

private final class TeachRaceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<TeachWaitOutcome, any Error>?
    private var work: Task<Void, Never>?
    private var signal: AgentTeachSignal?
    private var observer: UUID?
    private var finished = false

    init(_ continuation: CheckedContinuation<TeachWaitOutcome, any Error>) {
        self.continuation = continuation
    }

    var isFinished: Bool { lock.withLock { finished } }

    func attach(work: Task<Void, Never>, signal: AgentTeachSignal, observer: UUID?) {
        let done: Bool
        lock.lock()
        done = finished
        if !done {
            self.work = work
            self.signal = signal
            self.observer = observer
        }
        lock.unlock()
        if done {
            work.cancel()
            if let observer { signal.remove(observer) }
        }
    }

    func finish(_ outcome: TeachWaitOutcome, cancelWork: Bool) {
        let taken = take()
        if let observer = taken.observer, let signal = taken.signal { signal.remove(observer) }
        if cancelWork { taken.work?.cancel() }
        taken.continuation?.resume(returning: outcome)
    }

    func fail(_ error: any Error) {
        let taken = take()
        if let observer = taken.observer, let signal = taken.signal { signal.remove(observer) }
        taken.continuation?.resume(throwing: error)
    }

    func cancel() {
        let taken = take()
        if let observer = taken.observer, let signal = taken.signal { signal.remove(observer) }
        taken.work?.cancel()
        taken.continuation?.resume(throwing: CancellationError())
    }

    private func take() -> (continuation: CheckedContinuation<TeachWaitOutcome, any Error>?, work: Task<Void, Never>?, signal: AgentTeachSignal?, observer: UUID?) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return (continuation: nil, work: nil, signal: nil, observer: nil) }
        finished = true
        let taken = (continuation: continuation, work: work, signal: signal, observer: observer)
        continuation = nil
        work = nil
        signal = nil
        observer = nil
        return taken
    }
}

private final class TeachRaceHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var race: TeachRaceBox?
    private var cancelled = false

    func set(_ race: TeachRaceBox) {
        let cancelNow: Bool
        lock.lock()
        if cancelled {
            cancelNow = true
        } else {
            self.race = race
            cancelNow = false
        }
        lock.unlock()
        if cancelNow { race.cancel() }
    }

    func cancel() {
        let race: TeachRaceBox?
        lock.lock()
        cancelled = true
        race = self.race
        self.race = nil
        lock.unlock()
        race?.cancel()
    }
}

extension AgentHand {
    /// Shows the notes and waits, or ends at once when the signal stops or the step is cancelled.
    private static func showNotes(_ teacher: any AgentTeacher, _ placed: [PlacedNote], seconds: Double,
                                  signal: AgentTeachSignal?) async throws -> TeachWaitOutcome {
        guard let signal else { return .did(try await teacher.teach(placed, seconds: seconds)) }
        if signal.isStopped { return .stopped }
        try Task.checkCancellation()
        let holder = TeachRaceHolder()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TeachWaitOutcome, any Error>) in
                let race = TeachRaceBox(continuation)
                holder.set(race)
                if race.isFinished { return }
                if signal.isStopped {
                    race.finish(.stopped, cancelWork: false)
                    return
                }
                let observer = signal.onStop {
                    race.finish(.stopped, cancelWork: true)
                }
                if race.isFinished { return }
                let work = Task {
                    do {
                        let outcome = try await teacher.teach(placed, seconds: seconds)
                        race.finish(.did(outcome), cancelWork: false)
                    } catch {
                        race.fail(error)
                    }
                }
                race.attach(work: work, signal: signal, observer: observer)
            }
        } onCancel: {
            holder.cancel()
        }
    }
}

enum AgentTeachCall {
    private static let example = #"[{"mark": 12, "words": "Click File"}]"#
    private static let oneExample = #"{"mark": 12, "words": "Click File"}"#

    static func read(_ arguments: [String: String]) throws -> AgentDo {
        guard let raw = value(arguments, ["notes", "note", "steps"]) else {
            throw PilotError.brain("teach needs notes: one note at a time for what the newest picture shows, like \(example).")
        }
        guard let array = notesArray(raw) else {
            throw PilotError.brain("notes must be a JSON array of one note at a time like \(example).")
        }
        guard !array.isEmpty else {
            throw PilotError.brain("teach needs at least one note like \(oneExample).")
        }
        guard array.count <= 6 else {
            throw PilotError.brain("notes has \(array.count) notes; use one note at a time, like \(oneExample).")
        }
        var notes: [AgentNote] = []
        for (index, one) in array.enumerated() {
            let label = "note \(index + 1)"
            guard let object = one as? [String: Any] else {
                throw PilotError.brain("\(label) must be an object like \(oneExample).")
            }
            let mark: Int
            if let rawMark = [object["mark"], object["number"], object["num"]].compactMap({ $0 }).first(where: { !($0 is NSNull) }) {
                guard let number = wholeNumber(rawMark), number >= 1 else {
                    throw PilotError.brain("\(label) needs mark as a whole number from 1, like \(oneExample).")
                }
                mark = number
            } else if hasPoint(object, arguments) {
                mark = 0
            } else {
                throw PilotError.brain("\(label) needs mark: the number in the newest list, or x and y, like \(oneExample).")
            }
            guard let rawWords = object["words"] ?? object["text"], let text = rawWords as? String else {
                throw PilotError.brain("\(label) needs words: a few words on what to do there, like \(oneExample).")
            }
            let words = oneLine(text)
            guard !words.isEmpty else {
                throw PilotError.brain("\(label) needs words: a few words on what to do there, like \(oneExample).")
            }
            notes.append(AgentNote(mark: mark, words: AgentHand.clip(words, 60)))
        }
        return .teach(notes)
    }

    /// The x and y of the first note, when the note itself gives a place instead of a number.
    static func firstPoint(_ arguments: [String: String], target: String?) -> AgentPoint? {
        guard let raw = value(arguments, ["notes", "note", "steps"]),
              let array = notesArray(raw),
              let first = array.first as? [String: Any] else { return nil }
        guard let rawX = first["x"] ?? first["to_x"], let rawY = first["y"] ?? first["to_y"],
              let x = wholeNumber(rawX), let y = wholeNumber(rawY), (0...1000).contains(x), (0...1000).contains(y) else {
            return nil
        }
        var picture = 1
        if let rawPicture = first["picture"], let number = wholeNumber(rawPicture), number == 1 || number == 2 {
            picture = number
        }
        return AgentPoint(x: x, y: y, picture: picture, action: .click, target: target ?? "")
    }

    private static func notesArray(_ raw: String) -> [Any]? {
        var text = stripFences(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.hasPrefix("\""), let data = text.data(using: .utf8),
           let inner = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? String, inner != text {
            text = stripFences(inner.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard text.hasPrefix("["), let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let array = root as? [Any] else { return nil }
        return array
    }

    private static func hasPoint(_ object: [String: Any], _ arguments: [String: String]) -> Bool {
        if let rawX = object["x"] ?? object["to_x"], let rawY = object["y"] ?? object["to_y"],
           let x = wholeNumber(rawX), let y = wholeNumber(rawY), (0...1000).contains(x), (0...1000).contains(y) {
            return true
        }
        guard let rawX = value(arguments, ["x"]), let rawY = value(arguments, ["y"]),
              let x = wholeNumber(rawX), let y = wholeNumber(rawY) else { return false }
        return (0...1000).contains(x) && (0...1000).contains(y)
    }

    private static func value(_ arguments: [String: String], _ keys: [String]) -> String? {
        let lowered = Dictionary(arguments.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        for key in keys {
            if let raw = arguments[key] ?? lowered[key.lowercased()], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return raw
            }
        }
        return nil
    }

    private static func stripFences(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("```") {
            text.removeFirst(3)
            if text.lowercased().hasPrefix("json") { text.removeFirst(4) }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.hasSuffix("```") {
            text.removeLast(3)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// Trimmed, without line breaks, with single spaces.
    private static func oneLine(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A whole number, also as JSON text or "12.0". JSON true and false do not count.
    private static func wholeNumber(_ value: Any) -> Int? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let double = number.doubleValue
            return double.isFinite ? Int(exactly: double) : nil
        }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let whole = Int(trimmed) { return whole }
            if let double = Double(trimmed), double.isFinite { return Int(exactly: double) }
        }
        return nil
    }
}
