import Foundation

/// When the model takes its time to think. That costs seconds at every step, so only where a quick look is often wrong.
enum Care {
    /// Sums, sorting, counting and puzzles.
    static func pays(_ task: String) -> Bool {
        task.lowercased().contains(/\b(sum|sums|add up|calculate|average|sort|sorted|sorting|in order|alphabetical|alphabetically|how many|count|counting|puzzle|puzzles|solve|sudoku|chess|minesweeper|solitaire|date|dates)\b/)
    }

    /// One more careful look before a done answer is accepted, where a quick look is often wrong.
    static let recheckNote = "Before you finish: read the result on the screen item by item, from top to bottom, as it really is now, and compare it with the task. If anything is wrong, correct it; if everything is right, answer done."

    /// The same look, and for a task that asks for an order, the order itself goes in "order", while "answer" says only what was asked.
    static func recheckNote(_ task: String) -> String {
        guard orders(task) else { return recheckNote }
        return recheckNote + " For the order, put the items in their real order on the screen in \"order\" as a comma-separated list, not in \"answer\"; \"answer\" says only what the task asked for."
    }

    /// Whether an answer says that something is not there.
    static func saysMissing(_ words: String) -> Bool {
        words.range(of: #"(?i)\b(there (is|are|was|were) no|there (isn['’]t|aren['’]t)|(is|are|was|were) not (there|in|on|listed|shown)|(isn|aren|wasn)['’]t (there|in|on|listed|shown)|(could ?n['’]t|could not|cannot|can['’]t|did ?n['’]t|did not) (find|see)|not found|does(n['’]t| not) exist|no [^.]{1,40} (named|called|folder|file|contact|entry|item|option|button|setting)( |\.|,|$)|not in th(is|e) [^.]{0,30}list)"#, options: .regularExpression) != nil
    }

    static let searchNote = "You say that something is not there, but nothing was scrolled or searched yet. A list, page or folder often goes on below or above what the screenshot shows. If one here can go on, look for the words with \"scroll_to\" first. Only if nothing here can go on, answer done."

    /// Tells the model that what the owner adds during a job belongs to that job.
    static let ownerAdds = "This belongs to the job from now on. If it adds something, do it as well: right away when it takes only a few steps where you are now, otherwise as soon as you can, in the order the owner wants. If it changes or takes back something, the newest words count."

    /// Before a done is accepted, anything the owner added while the model worked gets one look on the whole screen.
    /// Each addition keeps the log's start "The owner now says:" so the model knows which line it is.
    static func addedNote(task: String, added: [String]) -> String {
        let list = added.enumerated().map { "\($0.offset + 1). \"The owner now says: \($0.element)\"" }.joined(separator: " ")
        return "Before you finish: besides the first task (\"\(task)\") the owner added while you worked: \(list). Look at the screenshot and at what came of your actions: something you chose or set, after which nothing went wrong, is done. Do not open anything again only to check it, and do not set it a second time. If one of these is not done yet, do it now with the next action. If the owner took something back, leave it. If all is done, answer done and say what became of each."
    }

    /// What stands in the log for a step the owner said yes to. The look before "done" goes by it.
    static let allowed = "the owner allowed exactly this one"

    /// After an allowed step, "it is not there" is mostly its own doing: what was deleted is gone.
    static let ownDoingNote = "A step that the owner allowed was really carried out by you. What it deleted, moved or closed was there before and is missing now because of you. Then say that you did it, never that it was not there or that you did nothing. Only if it still stands on the screen did the step not work: say that instead."

    /// Whether the task asks for things in an order: sorting, alphabetical, A to Z and the like.
    static func orders(_ task: String) -> Bool {
        let t = task.lowercased()
        return t.contains(/\b(sort|sorted|sorting|alphabetical|alphabetically|in order)\b/)
            || t.contains(/\ba\s*(?:to|[-–—→])\s*z\b/)
            || t.contains(/\bz\s*(?:to|[-–—→])\s*a\b/)
    }

    /// Whether a done answer waits for that look: where a quick look is often wrong, only the first done in a run,
    /// and only after at least one real action on the PC.
    static func rechecks(_ task: String, acted: Bool, checked: Bool) -> Bool {
        pays(task) && acted && !checked
    }

    /// Which way alphabetical order goes: true for Z to A, false for A to Z, nil when the task does not ask for it.
    static func reversedAlphabet(_ task: String) -> Bool? {
        let t = task.lowercased()
        let reverse = t.contains(/\breverse\w*\b[^.\n]{0,30}\balphabet\w*\b/)
            || t.contains(/\balphabet\w*\b[^.\n]{0,30}\breverse\w*\b/)
            || t.contains(/\b(?:backwards?|descending)\b[^.\n]{0,30}\balphabet\w*\b/)
            || t.contains(/\balphabet\w*\b[^.\n]{0,30}\b(?:backwards?|descending)\b/)
            || t.contains(/\bz\s*(?:to|[-–—→])\s*a\b/)
        if reverse { return true }
        let forward = t.contains(/\balphabetic(?:al(?:ly)?)?\b/)
            || t.contains(/\balphabet\s+order\b/)
            || t.contains(/\ba\s*(?:to|[-–—→])\s*z\b/)
        return forward ? false : nil
    }

    /// The first pair of neighbours in the longest list in the answer that stands in the wrong order for an
    /// alphabetical task. nil when the task is not alphabetical, or when no clear list of three or more is there.
    static func misplaced(in answer: String, task: String) -> (first: String, second: String)? {
        guard let reverse = reversedAlphabet(task), let items = listed(in: answer), items.count >= 3 else { return nil }
        for i in 0..<(items.count - 1) {
            let order = items[i].localizedStandardCompare(items[i + 1])
            if reverse ? order == .orderedAscending : order == .orderedDescending {
                return (items[i], items[i + 1])
            }
        }
        return nil
    }

    /// What to tell the model when its done answer gave two items in the wrong order.
    static func misplacedNote(_ pair: (first: String, second: String), task: String) -> String {
        let order = reversedAlphabet(task) == true ? "reverse alphabetical order" : "alphabetical order"
        return "You listed \"\(pair.first)\" before \"\(pair.second)\". In \(order) \"\(pair.second)\" comes first. Look at the screen and correct it, then finish."
    }

    /// The longest clear list of three or more items in the answer: after the last colon that holds one,
    /// otherwise anywhere in the answer.
    private static func listed(in answer: String) -> [String]? {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        var colons: [String.Index] = []
        var search = text.startIndex
        while let found = text[search...].firstIndex(of: ":") {
            colons.append(found)
            search = text.index(after: found)
        }
        for colon in colons.reversed() {
            let after = String(text[text.index(after: colon)...])
            if let items = bestList(in: after) { return items }
        }
        return bestList(in: text)
    }

    private static func bestList(in raw: String) -> [String]? {
        let region = tidy(raw)
        guard !region.isEmpty else { return nil }
        var candidates: [[String]] = []
        if let items = numberedItems(region) { candidates.append(items) }
        if let items = lineItems(region) { candidates.append(items) }
        if let items = commaItems(region) { candidates.append(items) }
        var best: [String]?
        for items in candidates where items.count >= 3 {
            if best == nil || items.count > best!.count { best = items }
        }
        return best
    }

    /// Removes surrounding quotes, a final full stop and a trailing remark in brackets, layer by layer.
    private static func tidy(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            let before = s
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasSuffix(".") { s = String(s.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
            s = removingTrailingRemark(s)
            s = strippingQuotes(s)
            if s != before { changed = true }
        }
        return s
    }

    private static func strippingQuotes(_ s: String) -> String {
        let pairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("‘", "’"), ("'", "'"), ("`", "`")]
        guard s.count >= 2, let first = s.first, let last = s.last else { return s }
        for (open, close) in pairs where first == open && last == close {
            let opens = s.filter { $0 == open }.count
            if open == close {
                if opens == 2 { return String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
            } else {
                let closes = s.filter { $0 == close }.count
                if opens == 1, closes == 1 { return String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }
        return s
    }

    /// A bracketed remark at the very end, such as "(6 items)" or "(in alphabetical order)".
    private static func removingTrailingRemark(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let closer: Character
        let opener: Character
        if t.hasSuffix(")") { closer = ")"; opener = "(" }
        else if t.hasSuffix("]") { closer = "]"; opener = "[" }
        else { return s }
        var depth = 0, start: String.Index?
        var i = t.endIndex
        while i > t.startIndex {
            i = t.index(before: i)
            if t[i] == closer { depth += 1 }
            else if t[i] == opener {
                depth -= 1
                if depth == 0 { start = i; break }
            }
        }
        guard let start else { return s }
        let before = String(t[..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !before.isEmpty else { return s }
        let insideStart = t.index(after: start)
        let insideEnd = t.index(before: t.endIndex)
        let inside = insideStart < insideEnd ? String(t[insideStart..<insideEnd]).lowercased() : ""
        let words = ["item", "entry", "total", "altogether", "in all", "in order", "sorted", "alphabetical", "count"]
        let named = words.contains { inside.contains($0) }
        let pureCount = !inside.isEmpty && inside.allSatisfy { $0.isNumber || $0.isWhitespace } && inside.count <= 4
        return named || pureCount ? before : s
    }

    /// Strips list markers, surrounding quotes, a final full stop and a trailing remark from one item.
    private static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "^\\s*(?:\\d+[.)]|[-*•])\\s+", options: .regularExpression) {
            s = String(s[range.upperBound...])
        }
        return tidy(s)
    }

    /// Cuts off a normal sentence that follows the list, so that it cannot join the last item or add items.
    private static func cutTrailingSentence(_ text: String) -> String {
        let chars = Array(text)
        guard chars.count > 2 else { return text }
        let abbreviations: Set<String> = ["st", "dr", "mr", "mrs", "ms", "jr", "sr", "inc", "ltd", "co", "corp", "vs", "etc", "no", "fig", "ave", "blvd", "rd", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec", "u.s", "d.c", "a.m", "p.m"]
        for i in 0..<(chars.count - 1) {
            let c = chars[i]
            guard c == "." || c == "!" || c == "?" else { continue }
            // Numbering "1. ..." and decimals are not the end of a sentence.
            if i > 0, chars[i - 1].isNumber { continue }
            var j = i + 1
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            guard j > i + 1, j < chars.count else { continue }
            let next = chars[j]
            guard next.isUppercase || next == "\"" || next == "“" || next == "'" || next == "‘" else { continue }
            let prefix = String(chars[..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = String(chars[j...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty, suffix.contains(where: { $0.isLowercase }) else { continue }
            let words = suffix.split(whereSeparator: { $0.isWhitespace })
            guard words.count >= 2 else { continue }
            let lastToken = prefix.split(whereSeparator: { $0.isWhitespace }).last.map { String($0).lowercased() } ?? ""
            if abbreviations.contains(lastToken) { continue }
            if lastToken.count <= 2, lastToken.allSatisfy({ $0.isLetter }) { continue }
            if lastToken.contains("."), lastToken.allSatisfy({ $0.isLetter || $0 == "." }), lastToken.filter({ $0.isLetter }).count <= 4 { continue }
            return prefix
        }
        return text
    }

    private static func numberedItems(_ raw: String) -> [String]? {
        let text = cutTrailingSentence(raw)
        let matches = Array(text.matches(of: /(?:^|\s)(\d+)[.)]\s+/))
        var marks: [(number: Int, range: Range<String.Index>)] = []
        for match in matches {
            guard let number = Int(String(match.1)) else { continue }
            if let last = marks.last {
                if number == last.number + 1 { marks.append((number, match.range)) }
            } else {
                marks.append((number, match.range))
            }
        }
        guard marks.count >= 3 else { return nil }
        var items: [String] = []
        for (i, mark) in marks.enumerated() {
            let start = mark.range.upperBound
            let end = i + 1 < marks.count ? marks[i + 1].range.lowerBound : text.endIndex
            var piece = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            while piece.hasSuffix(",") || piece.hasSuffix(";") {
                piece.removeLast()
                piece = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let cleaned = clean(piece)
            if !cleaned.isEmpty { items.append(cleaned) }
        }
        return items.count >= 3 ? items : nil
    }

    private static func lineItems(_ raw: String) -> [String]? {
        let text = raw
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard lines.count >= 3 else { return nil }
        let marker = "^\\s*(?:\\d+[.)]|[-*•])\\s+"
        let marked = lines.contains { $0.range(of: marker, options: .regularExpression) != nil }
        if !marked {
            // Plain prose broken over three lines is not a list: its lines are long or end like sentences.
            for (i, line) in lines.enumerated() {
                if line.split(whereSeparator: { $0.isWhitespace }).count > 12 { return nil }
                if i < lines.count - 1, let last = line.last, ".!?".contains(last) { return nil }
            }
        }
        let items = lines.map(clean).filter { !$0.isEmpty }
        return items.count >= 3 ? items : nil
    }

    private static func splitAnd(_ s: String) -> [String] {
        let chars = Array(s)
        var pieces: [String] = []
        var current = ""
        var straight = false, curly = 0, parens = 0, brackets = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" { straight.toggle(); current.append(c); i += 1; continue }
            if c == "“" { curly += 1; current.append(c); i += 1; continue }
            if c == "”" { curly = max(0, curly - 1); current.append(c); i += 1; continue }
            if c == "(" { parens += 1; current.append(c); i += 1; continue }
            if c == ")" { parens = max(0, parens - 1); current.append(c); i += 1; continue }
            if c == "[" { brackets += 1; current.append(c); i += 1; continue }
            if c == "]" { brackets = max(0, brackets - 1); current.append(c); i += 1; continue }
            if i + 5 <= chars.count, !straight, curly == 0, parens == 0, brackets == 0,
               String(chars[i..<(i + 5)]).lowercased() == " and " {
                pieces.append(current)
                current = ""
                i += 5
                continue
            }
            current.append(c)
            i += 1
        }
        pieces.append(current)
        return pieces
    }

    private static func commaItems(_ raw: String) -> [String]? {
        let text = cutTrailingSentence(raw)
        let chars = Array(text)
        var parts: [String] = []
        var current = ""
        var straight = false, curly = 0, parens = 0, brackets = 0
        for i in chars.indices {
            let c = chars[i]
            switch c {
            case "\"": straight.toggle(); current.append(c)
            case "“": curly += 1; current.append(c)
            case "”": curly = max(0, curly - 1); current.append(c)
            case "(": parens += 1; current.append(c)
            case ")": parens = max(0, parens - 1); current.append(c)
            case "[": brackets += 1; current.append(c)
            case "]": brackets = max(0, brackets - 1); current.append(c)
            case ",":
                let prev = i > 0 ? chars[i - 1] : Character(" ")
                let next = i + 1 < chars.count ? chars[i + 1] : Character(" ")
                // A comma inside a number, like 1,000, is not a separator.
                if straight || curly > 0 || parens > 0 || brackets > 0 || (prev.isNumber && next.isNumber) {
                    current.append(c)
                } else {
                    parts.append(current)
                    current = ""
                }
            default: current.append(c)
            }
        }
        parts.append(current)
        guard parts.count >= 2 else { return nil }
        var items: [String] = []
        for (i, part) in parts.enumerated() {
            var s = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if i == parts.count - 1 {
                if s.lowercased().hasPrefix("and ") { s = String(s.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines) }
                for piece in splitAnd(s) {
                    let cleaned = clean(piece)
                    if !cleaned.isEmpty { items.append(cleaned) }
                }
            } else {
                let cleaned = clean(s)
                if !cleaned.isEmpty { items.append(cleaned) }
            }
        }
        return items.count >= 3 ? items : nil
    }

    /// Copying shows nothing on the screen. That is no failed step.
    static func showsNothing(_ move: Move) -> Bool {
        if case .press(let keys) = move { ["ctrl+c", "ctrl+insert"].contains(keys.text) } else { false }
    }
}
