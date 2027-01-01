import Foundation

/// One way of doing something in Windows, as the book tells it.
public struct Page: Sendable, Equatable {
    public let title: String
    /// The words a task uses for this page, comma separated in the book.
    public let words: [String]
    /// 10, 11, or both.
    public let systems: [Int]
    public let text: String

    public init(title: String, words: [String], systems: [Int], text: String) {
        self.title = title; self.words = words; self.systems = systems; self.text = text
    }

    public var windows: [Int] { systems }
    public var on: [Int] { systems }
    public var body: String { text }
}

/// The known ways in Windows, and choosing the pages that fit a task.
public enum Book {
    static let all: [Page] = parse(pages)

    /// The pages that fit this task best, at most `most`. Empty when none fits well.
    public static func fitting(_ task: String, windows: Int?, most: Int = 3) -> [Page] {
        fitting(task, windows: windows, most: most, among: all)
    }

    /// The same, over a given book, for tests and for other texts.
    static func fitting(_ task: String, windows: Int?, most: Int = 3, among pages: [Page]) -> [Page] {
        guard most > 0, !pages.isEmpty else { return [] }
        let taskTokens = tokens(task)
        let taskWords = plain(task)
        guard !taskTokens.isEmpty else { return [] }
        let taskSet = Set(taskTokens)

        // How many pages use each word. Rarer words count more.
        var seen: [String: Int] = [:]
        for page in pages {
            for word in Set(page.words.flatMap { tokens($0) }) { seen[word, default: 0] += 1 }
        }
        func rarity(_ word: String) -> Double { log(Double(pages.count + 1) / Double(max(seen[word] ?? 1, 1))) }

        var scored: [(page: Page, score: Double, order: Int)] = []
        for (index, page) in pages.enumerated() {
            if let windows, windows == 10 || windows == 11, !page.systems.contains(windows) { continue }
            // "off screen" without its "off" would fit every task with a screen, so a phrase that loses
            // all but one word to the stop words counts only when it stands whole in the task.
            let phrases = page.words.compactMap { words -> [String]? in
                let kept = tokens(words)
                guard !kept.isEmpty else { return nil }
                if kept.count == 1 {
                    let spoken = plain(words)
                    if spoken.count > 1, !stands(spoken, in: taskWords) { return nil }
                }
                return kept
            }
            // One word in common says little. A page fits only when a whole phrase of its words is in the task, in any order.
            var score = 0.0
            for phrase in phrases where taskSet.isSuperset(of: phrase) {
                let worth = phrase.reduce(0.0) { $0 + rarity($1) }
                score = max(score, stands(phrase, in: taskTokens) ? worth * 1.3 : worth)
            }
            guard score > 0 else { continue }
            for word in Set(tokens(page.title)) where taskSet.contains(word) { score += 0.3 * rarity(word) }
            scored.append((page, score, index))
        }
        // A page that fits much less than the best one would only distract.
        let best = scored.map(\.score).max() ?? 0
        scored.removeAll { $0.score < best * 0.5 }
        scored.sort { $0.score == $1.score ? $0.order < $1.order : $0.score > $1.score }
        return scored.prefix(most).map(\.page)
    }

    /// The prompt text for these pages, heading and whole pages, at most 1500 characters.
    public static func rules(for pages: [Page], helper: Bool = true) -> String {
        let heading = "How this is done in Windows (known ways; what you see on the screen counts more, and no step only to check something you can already see):"
        guard !pages.isEmpty else { return "" }
        var text = heading
        for page in pages {
            let windows = page.systems.map { String($0) }.joined(separator: ", ")
            let head = windows.isEmpty ? "# \(page.title)" : "# \(page.title) (Windows \(windows))"
            let way = withoutChecks(page.text)
            let block = "\n\n\(head)\n\(helper ? way : withoutHelper(way))"
            guard text.count + block.count <= 1500 else { continue }
            text += block
        }
        return text == heading ? "" : text
    }

    /// The pages also tell a person how to see that it worked. The model sees the screen after every step anyway,
    /// and would open menus and windows again only to check what is done.
    static func withoutChecks(_ text: String) -> String {
        let kept = text.replacing(#/;\ confirm\ [^.]*\./#, with: ".").replacing(#/(^|[.!?]\ )(?:Confirm|It\ worked\ when)\ [^.]*(\.[A-Za-z0-9][^.]*)*\.(?=\ |$)/#) { $0.1.trimmingCharacters(in: .whitespaces) }
        return kept.trimmingCharacters(in: .whitespaces)
    }

    /// Without the helper there is no open_setting, only the way by mouse.
    static func withoutHelper(_ text: String) -> String {
        var text = text.replacing(#/ \(open_setting "[^"]+"\)/#, with: "").replacing(#/Use open_setting "[^"]+", or /#, with: "Open ")
        text = text.replacing(#/open_setting "([^"]+)"/#) { "the page \"\($0.1)\" of Settings" }
        return text
    }

    /// Reads the book: blocks separated by empty lines, each with title, words, systems and text.
    /// A block that does not have all of them is skipped.
    static func parse(_ book: String) -> [Page] {
        let lines = book.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [[String]] = [], block: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !block.isEmpty { blocks.append(block); block = [] }
            } else {
                block.append(line)
            }
        }
        if !block.isEmpty { blocks.append(block) }
        return blocks.compactMap(parseBlock)
    }

    private static func parseBlock(_ raw: [String]) -> Page? {
        var title: String?, words: [String]?, systems: [Int]?
        var body: [String] = []
        var reading = true
        for line in raw {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if reading {
                let lower = trimmed.lowercased()
                if trimmed.hasPrefix("#"), title == nil {
                    title = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                    continue
                }
                if lower.hasPrefix("words:"), words == nil {
                    words = trimmed.dropFirst("words:".count).split(separator: ",")
                        .map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    continue
                }
                if lower.hasPrefix("on:"), systems == nil {
                    systems = trimmed.dropFirst("on:".count).split(separator: ",")
                        .map { String($0).trimmingCharacters(in: .whitespaces) }.compactMap(Int.init)
                        .filter { $0 == 10 || $0 == 11 }
                    continue
                }
                reading = false
            }
            body.append(line)
        }
        guard let title, !title.isEmpty, let words, !words.isEmpty, let systems, !systems.isEmpty else { return nil }
        let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return Page(title: title, words: words, systems: systems, text: text)
    }

    private static func stands(_ phrase: [String], in tokens: [String]) -> Bool {
        guard phrase.count <= tokens.count else { return false }
        if phrase.count == 1 { return tokens.contains(phrase[0]) }
        for start in 0...(tokens.count - phrase.count) where Array(tokens[start..<start + phrase.count]) == phrase { return true }
        return false
    }

    private static let stop: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "of", "to", "in", "on", "at", "by", "for", "with", "from",
        "into", "onto", "as", "is", "are", "was", "were", "be", "been", "being", "am", "it", "its", "this", "that",
        "these", "those", "i", "you", "he", "she", "we", "they", "me", "my", "your", "his", "her", "our", "their",
        "them", "us", "do", "does", "did", "done", "doing", "have", "has", "had", "having", "will", "would", "can",
        "could", "should", "may", "might", "must", "shall", "not", "no", "so", "than", "then", "there", "here",
        "where", "when", "what", "which", "who", "whom", "whose", "why", "how", "all", "any", "both", "each", "few",
        "more", "most", "other", "some", "such", "only", "own", "same", "too", "very", "just", "also", "about",
        "over", "after", "before", "between", "under", "again", "further", "once", "up", "down", "out", "off", "please",
    ]

    /// Lower case, no accents or punctuation, simple endings removed, stop words dropped.
    static func tokens(_ text: String) -> [String] {
        plain(text).map { stem($0) }.filter { !$0.isEmpty && !stop.contains($0) }
    }

    /// Lower case, no accents or punctuation, nothing removed.
    private static func plain(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        return folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    private static func stem(_ word: String) -> String {
        var w = word
        var chopped = false, doubled = false
        if w.count > 5, w.hasSuffix("ings") {
            w.removeLast(4)
            chopped = true
        } else if w.count > 4, w.hasSuffix("ing") {
            w.removeLast(3)
            chopped = true
        } else if w.count > 3, w.hasSuffix("ed") {
            w.removeLast(2)
            chopped = true
        } else if w.count > 3, w.hasSuffix("es") {
            let base = String(w.dropLast(2))
            if base.hasSuffix("s") || base.hasSuffix("x") || base.hasSuffix("z") || base.hasSuffix("ch") || base.hasSuffix("sh") {
                w = base
            } else {
                w.removeLast()
            }
        } else if w.count > 2, w.hasSuffix("s"), !w.hasSuffix("ss") {
            w.removeLast()
        }
        // "snapping" is "snap", "renaming" is "rename".
        if w.count < word.count, w.count > 3, let last = w.last, !"lsz".contains(last), w.dropLast().last == last {
            w.removeLast()
            doubled = true
        }
        if w.count > 4, w.hasSuffix("e") { w.removeLast() }
        // "saving" is "save", "typing" is "type": put back the silent e that -ing and -ed drop.
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        if chopped, !doubled, let last = w.last, !vowels.contains(last), last != "x" {
            let letters = Array(w)
            let returns = letters.count == 2
                || (letters.count == 3 && !vowels.contains(letters[0]) && vowels.contains(letters[1]))
            if returns { w.append("e") }
        }
        return w
    }
}
