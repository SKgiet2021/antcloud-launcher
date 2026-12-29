import Foundation

/// Something on the PC's screen the owner wants to be told about.
public struct WatchWish: Sendable, Equatable {
    /// What the owner wants to know, in words for telling them: "the download is finished".
    public var what: String
    /// The words on the screen that show it.
    public var words: String
    /// true: it has happened when the words are gone. false: when they appear.
    public var gone: Bool
    public var minutes: Int
    public init(what: String, words: String, gone: Bool = false, minutes: Int = 60) {
        self.what = what; self.words = words; self.gone = gone; self.minutes = minutes
    }
}

/// Looks at the screen now and then until the words come or go.
@MainActor public final class Watcher {
    public enum End: Sendable, Equatable { case happened, timeUp, lost }

    /// The owner may be playing, and the Mac decodes the stream meanwhile, so looks stay rare.
    private static let firstLook: TimeInterval = 5
    private static let every: TimeInterval = 15
    private static let slowAfter: TimeInterval = 10 * 60
    private static let slowEvery: TimeInterval = 30
    private static let noLook: TimeInterval = 10 * 60
    private static let noLookInARow = 20
    private static let seenWithin: TimeInterval = 2 * 60

    private let look: @MainActor () async -> [String]?
    /// While this is true nobody can look, and that is no sign that anything was lost.
    public var paused: @MainActor () -> Bool = { false }
    private let tell: @MainActor (WatchWish, End) -> Void
    private let now: @MainActor () -> Date
    private let sleep: @MainActor (TimeInterval) async throws -> Void
    private var task: Task<Void, Never>?
    private var run = 0
    public private(set) var wish: WatchWish?

    /// `look`: the words on the screen now, nil when there was no look (a job runs, the stream is closed for a moment).
    public init(look: @escaping @MainActor () async -> [String]?, tell: @escaping @MainActor (WatchWish, End) -> Void) {
        self.look = look
        self.tell = tell
        self.now = { Date() }
        self.sleep = { seconds in try await Task.sleep(for: .seconds(seconds)) }
    }

    /// The clock comes from outside, so that tests need no real time.
    init(
        look: @escaping @MainActor () async -> [String]?,
        tell: @escaping @MainActor (WatchWish, End) -> Void,
        now: @escaping @MainActor () -> Date,
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void
    ) {
        self.look = look; self.tell = tell; self.now = now; self.sleep = sleep
    }

    isolated deinit { task?.cancel() }

    /// Starts, in place of the one before. Gives one plain sentence for the voice.
    public func start(_ wish: WatchWish) -> String {
        let words = Self.flat(wish.words)
        let letters = Self.tokens(words).joined()
        guard !letters.isEmpty else { return "Tell me the words to watch for on the screen." }
        guard letters.count >= 2 else { return "I need at least two letters or digits to watch for on the screen." }
        guard wish.minutes >= 1 else { return "I need at least one minute to watch for." }

        task?.cancel()
        run += 1
        let gen = run
        self.wish = wish
        let look = self.look, tell = self.tell, now = self.now, sleep = self.sleep
        let owner: @MainActor () -> Watcher? = { [weak self] in self }
        task = Task { @MainActor in
            await Self.watch(wish, gen: gen, look: look, tell: tell, now: now, sleep: sleep, owner: owner)
        }
        let what = Self.flat(wish.what).isEmpty ? words : Self.flat(wish.what)
        let minutes = wish.minutes == 1 ? "1 minute" : "\(wish.minutes) minutes"
        return "Watching the PC's screen for \"\(words)\" to \(wish.gone ? "go away" : "appear"), for up to \(minutes). The owner will be told: \(what)."
    }

    /// Gives one plain sentence for the voice.
    @discardableResult public func stop() -> String {
        let wasWatching = task != nil || wish != nil
        run += 1
        task?.cancel()
        task = nil
        wish = nil
        return wasWatching ? "Stopped watching the screen." : "I am not watching anything."
    }

    private func finish(_ wish: WatchWish, _ end: End, gen: Int) {
        guard run == gen, self.wish == wish else { return }
        run += 1
        self.wish = nil
        task = nil
        tell(wish, end)
    }

    // MARK: The watch

    private static func watch(
        _ wish: WatchWish,
        gen: Int,
        look: @escaping @MainActor () async -> [String]?,
        tell: @escaping @MainActor (WatchWish, End) -> Void,
        now: @escaping @MainActor () -> Date,
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void,
        owner: @escaping @MainActor () -> Watcher?
    ) async {
        let start = now()
        let deadline = start.addingTimeInterval(Double(wish.minutes) * 60)
        let wanted = tokens(wish.words)
        var firstAttempt = true
        var realLooks = 0
        var lastRealLook = start
        var nils = 0
        var seen = false
        var missing = 0
        var firstSaw = false
        var pausedFor: TimeInterval = 0

        while true {
            if Task.isCancelled { return }
            guard owner()?.run == gen else { return }
            if now() >= deadline {
                owner()?.finish(wish, .timeUp, gen: gen)
                return
            }
            let elapsed = now().timeIntervalSince(start)
            let delay: TimeInterval = firstAttempt ? firstLook : (elapsed >= slowAfter ? slowEvery : every)
            do { try await sleep(delay) } catch { return }
            if Task.isCancelled { return }
            guard owner()?.run == gen else { return }
            let at = now()
            if at >= deadline {
                owner()?.finish(wish, .timeUp, gen: gen)
                return
            }
            if owner()?.paused() == true {
                lastRealLook = at
                nils = 0
                pausedFor += delay
                continue
            }
            if at.timeIntervalSince(lastRealLook) >= noLook {
                owner()?.finish(wish, .lost, gen: gen)
                return
            }
            firstAttempt = false
            let lines = await look()
            if Task.isCancelled { return }
            guard owner()?.run == gen else { return }
            let time = now()
            if time >= deadline {
                owner()?.finish(wish, .timeUp, gen: gen)
                return
            }
            if let lines {
                nils = 0
                lastRealLook = time
                realLooks += 1
                let found = contains(wanted, in: lines)
                if wish.gone {
                    if !seen {
                        if time.timeIntervalSince(start) - pausedFor > seenWithin {
                            owner()?.finish(wish, .lost, gen: gen)
                            return
                        }
                        if found { seen = true; missing = 0 }
                    } else if found {
                        missing = 0
                    } else {
                        missing += 1
                        if missing >= 2 {
                            owner()?.finish(wish, .happened, gen: gen)
                            return
                        }
                    }
                } else if firstSaw {
                    if found {
                        owner()?.finish(wish, .happened, gen: gen)
                        return
                    }
                    firstSaw = false
                } else if found {
                    if realLooks == 1 {
                        // Words already on the screen may be stale: wait for the next look.
                        firstSaw = true
                    } else {
                        owner()?.finish(wish, .happened, gen: gen)
                        return
                    }
                }
            } else {
                nils += 1
                if nils >= noLookInARow || time.timeIntervalSince(lastRealLook) >= noLook {
                    owner()?.finish(wish, .lost, gen: gen)
                    return
                }
            }
        }
    }

    // MARK: Finding the words

    /// Words folded to lower case without accents, punctuation or line breaks.
    nonisolated static func tokens(_ text: String) -> [String] {
        let folded = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        var out: [String] = [], current = ""
        let characters = Array(folded)
        for (index, character) in characters.enumerated() {
            if character == "'" || character == "’" || character == "‘" || character == "`" { continue }
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if character == "." || character == ",",
                      !current.isEmpty, current.allSatisfy(\.isNumber),
                      index + 1 < characters.count, characters[index + 1].isNumber {
                current.append(character)
            } else if !current.isEmpty {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// True when the wanted words are on the screen as neighbouring words, in order.
    nonisolated static func contains(_ wanted: [String], in lines: [String]) -> Bool {
        guard !wanted.isEmpty else { return false }
        let seen = lines.flatMap(tokens)
        guard seen.count >= wanted.count else { return false }
        for start in 0...(seen.count - wanted.count) {
            var all = true
            for offset in wanted.indices where !sameWord(wanted[offset], seen[start + offset]) {
                all = false
                break
            }
            if all { return true }
        }
        return false
    }

    /// Whole words only; numbers exactly; one wrong letter allowed for words of five letters or more.
    nonisolated static func sameWord(_ wanted: String, _ seen: String) -> Bool {
        if wanted == seen { return true }
        if wanted.contains(where: \.isNumber) || seen.contains(where: \.isNumber) { return false }
        guard wanted.count >= 5, abs(wanted.count - seen.count) <= 1 else { return false }
        return editDistance(wanted, seen) <= 1
    }

    nonisolated static func editDistance(_ left: String, _ right: String) -> Int {
        let a = Array(left), b = Array(right)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost))
            }
            previous = current
        }
        return previous[b.count]
    }

    nonisolated static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
