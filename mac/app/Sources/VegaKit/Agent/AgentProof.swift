import CoreGraphics
import Foundation

/// Whether the words that were just typed can be read on the screen afterwards.
extension AgentHand {
    enum TypingOutcome: Equatable {
        case seen
        /// Only a part of the text fits in the field, and that part is right.
        case partlySeen
        /// The words are there, but a line break between two lines is lost.
        case missingLineBreak(String, String)
        case notSeen
        case movedOn
        /// Nothing in it that can be read back, like a lone sign.
        case unclear
    }

    func typingOutcome(text: String, mark: AgentMark?, enter: Bool, initial: AgentView, beforeEnter: AgentView?, final: AgentView) -> TypingOutcome {
        if enter {
            if let mark, !Self.fieldStillThere(mark, in: final) { return .movedOn }
            if let beforeEnter, !Self.sameWork(beforeEnter, final) { return .movedOn }
        }
        let wanted = Self.words(text)
        if wanted.isEmpty { return .unclear }
        let scope: CGRect?
        if let mark {
            if let found = Self.sameMark(mark, in: final), found.box.intersects(mark.box.insetBy(dx: -0.03, dy: -0.03)) {
                scope = found.box.insetBy(dx: -0.012, dy: -0.01)
            } else {
                scope = mark.box.insetBy(dx: -0.012, dy: -0.01)
            }
        } else {
            scope = nil
        }
        if let pair = Self.missingLineBreak(text: text, initial: initial, final: final, box: scope) {
            return .missingLineBreak(pair.0, pair.1)
        }
        var pieces = Self.candidates(in: final, box: scope, initial: initial)
        if mark == nil, !screenChanged(initial, final) {
            let before = Set(Self.words(initial.sight.words.map(\.text).joined(separator: " ")))
            pieces = pieces.filter { piece in
                let words = Self.words(piece)
                return !words.isEmpty && !words.allSatisfy { before.contains($0) }
            }
        }
        if Self.contains(wanted, in: pieces) {
            // Without a chosen field the same words may have stood there before.
            if mark == nil {
                let before = Self.times(wanted, in: initial)
                if before > 0, Self.times(wanted, in: final) <= before { return .unclear }
            }
            return .seen
        }
        if let mark, Self.partlyVisible(text: text, mark: mark, initial: initial, final: final) {
            return .partlySeen
        }
        if enter, let beforeEnter, Self.movedOn(beforeEnter: beforeEnter, final: final, changed: handChanged) {
            return .movedOn
        }
        return .notSeen
    }

    /// Whether the field shows a wide enough part of the typed text at its start or end.
    private static func partlyVisible(text: String, mark: AgentMark, initial: AgentView, final: AgentView) -> Bool {
        guard !text.contains("\n"), !text.contains("\r") else { return false }
        guard isSingleLineField(mark, in: final) else { return false }
        let field = sameMark(mark, in: final).map(\.box) ?? mark.box
        let seen = flatten(wordsInside(field, in: final).joined())
        let typed = flatten(text)
        guard seen.count >= 6, seen.count <= typed.count,
              Double(seen.count) >= 0.4 * Double(typed.count) else { return false }
        // The same words already stood in the box before typing, and they are not the typed text.
        let beforeField = sameMark(mark, in: initial)?.box ?? mark.box
        if flatten(wordsInside(beforeField, in: initial).joined()) == seen, typed != seen { return false }
        return closePart(seen, String(typed.prefix(seen.count))) || closePart(seen, String(typed.suffix(seen.count)))
    }

    private static func isSingleLineField(_ mark: AgentMark, in view: AgentView) -> Bool {
        let kind = mark.kind.lowercased()
        guard typableKind(kind), !kind.contains("document"), !kind.contains("rich"), !kind.contains("page"),
              !kind.contains("textarea"), !kind.contains("text area") else { return false }
        if let list = view.sight.controls,
           let under = list.all.filter({ $0.box.contains(mark.middle) || sameBox($0.box, mark.box) })
               .min(by: { $0.box.width * $0.box.height < $1.box.width * $1.box.height }) {
            let k = under.kind.lowercased()
            if k.contains("document") || k.contains("rich") || k == "pane" || k == "text"
                || k.contains("textarea") || k.contains("text area") { return false }
        }
        return true
    }

    /// Words read inside this box, in reading order.
    private static func wordsInside(_ box: CGRect, in view: AgentView) -> [String] {
        let w = view.sight.size.width, h = view.sight.size.height
        guard w > 0, h > 0 else { return [] }
        return view.sight.words.compactMap { word in
            let b = word.box.standardized
            let norm = CGRect(x: b.minX / w, y: b.minY / h, width: b.width / w, height: b.height / h)
            let point = CGPoint(x: norm.midX, y: norm.midY)
            return box.intersects(norm) || box.contains(point) ? word.text : nil
        }
    }

    private static func flatten(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .filter { !$0.isWhitespace }
    }

    /// Allow one misread letter in ten, never a different digit.
    private static func closePart(_ shown: String, _ part: String) -> Bool {
        let a = Array(shown), b = Array(part)
        guard a.count == b.count else { return false }
        guard a.filter(\.isNumber) == b.filter(\.isNumber) else { return false }
        let differences = zip(a, b).count { $0 != $1 }
        return differences == 0 || (a.count >= 10 && differences == 1)
    }

    /// Two short neighbouring lines that are read as one word or line after typing.
    private static func missingLineBreak(text: String, initial: AgentView, final: AgentView, box: CGRect?) -> (String, String)? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2, lines.count <= 60, lines.allSatisfy({ $0.count <= 40 }) else { return nil }
        let nonEmpty = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard nonEmpty.count >= 2 else { return nil }
        let lowerLines = lines.map { $0.lowercased() }
        let readings = screenReadings(final, box: box)
        let before = clean(initial.sight.words.map(\.text).joined(separator: " "))
        for index in 0..<(nonEmpty.count - 1) {
            let a = nonEmpty[index], b = nonEmpty[index + 1]
            guard a.count >= 3, b.count >= 3 else { continue }
            let la = a.lowercased(), lb = b.lowercased()
            let joined = la + lb, spaced = la + " " + lb
            // The joined text belongs to no single typed line.
            if lowerLines.contains(where: { $0.contains(joined) || $0.contains(spaced) }) { continue }
            let read = readings.contains { shown in
                let text = shown.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return text == joined || text == spaced
            }
            guard read else { continue }
            // The joined text was already on the screen before typing.
            if before.contains(joined) || before.contains(spaced) { continue }
            return (a, b)
        }
        return nil
    }

    /// A preview elsewhere on the page can show the same lines joined together.
    private static func screenReadings(_ view: AgentView, box: CGRect?) -> [String] {
        let size = view.sight.size
        let area = box?.applying(CGAffineTransform(scaleX: size.width, y: size.height))
        let words = view.sight.words.filter { area?.intersects($0.box) ?? true }
        var readings = words.map(\.text)
        var rows: [(box: CGRect, words: [Word])] = []
        for word in words.sorted(by: { $0.box.midY < $1.box.midY }) {
            let box = word.box.standardized
            if let index = rows.firstIndex(where: { row in
                let overlap = min(row.box.maxY, box.maxY) - max(row.box.minY, box.minY)
                let smaller = min(row.box.height, box.height)
                if smaller > 0 { return overlap >= 0.5 * smaller }
                return abs(row.box.midY - box.midY) <= 4
            }) {
                rows[index].box = rows[index].box.union(box)
                rows[index].words.append(word)
            } else {
                rows.append((box, [word]))
            }
        }
        readings.append(contentsOf: rows.map { row in
            row.words.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        })
        return readings
    }

    /// How often these words stand on the screen one after the other.
    private static func times(_ wanted: [String], in view: AgentView) -> Int {
        let all = words(view.sight.words.map(\.text).joined(separator: " "))
        guard !wanted.isEmpty, all.count >= wanted.count else { return 0 }
        return (0...(all.count - wanted.count)).count { Array(all[$0..<($0 + wanted.count)]) == wanted }
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// What can be read in the field's box, or anywhere on the page when no field was chosen.
    static func candidates(in view: AgentView, box: CGRect?, initial: AgentView? = nil) -> [String] {
        var pieces: [String] = []
        let w = view.sight.size.width, h = view.sight.size.height
        if w > 0, h > 0 {
            for word in view.sight.words {
                if let box {
                    let b = word.box.standardized
                    let norm = CGRect(x: b.minX / w, y: b.minY / h, width: b.width / w, height: b.height / h)
                    let point = CGPoint(x: norm.midX, y: norm.midY)
                    guard box.intersects(norm) || box.contains(point) else { continue }
                }
                pieces.append(word.text)
            }
        }
        if let list = view.sight.controls {
            let known = Set((initial?.sight.controls?.all ?? []).map { clean(AgentEyes.cleanName($0.name)) })
            for c in list.all {
                let kind = c.kind.lowercased()
                let fieldLike = typableKind(kind) || kind.contains("combo") || kind.contains("text")
                if let box {
                    guard c.box.intersects(box) || box.contains(c.middle) else { continue }
                } else {
                    guard fieldLike else { continue }
                }
                let name = AgentEyes.cleanName(c.name)
                guard !name.isEmpty, !known.contains(clean(name)) else { continue }
                pieces.append(name)
            }
        }
        return pieces
    }

    static func contains(_ wanted: [String], in pieces: [String]) -> Bool {
        let seen = pieces.flatMap(words)
        // A long text wraps, scrolls and is never read without a slip: most of its last words are proof enough.
        if wanted.count > 6 {
            let last = wanted.suffix(12)
            let found = last.count { word in seen.contains { tokenSame(word, $0) } }
            return Double(found) >= 0.7 * Double(last.count)
        }
        guard !wanted.isEmpty, wanted.count <= seen.count else { return false }
        for start in 0...(seen.count - wanted.count) {
            if wanted.indices.allSatisfy({ tokenSame(wanted[$0], seen[start + $0]) }) { return true }
        }
        return false
    }

    static func tokenSame(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if AgentEyes.sameReading(a, b) || AgentEyes.sameText(a, b) { return true }
        guard a.count >= 5, b.count >= 5, abs(a.count - b.count) <= 1 else { return false }
        let da = a.filter(\.isNumber), db = b.filter(\.isNumber)
        guard da == db else { return false }
        let x = Array(a), y = Array(b)
        if x.count == y.count { return zip(x, y).count(where: { $0 != $1 }) <= 1 }
        let short = x.count < y.count ? x : y, long = x.count < y.count ? y : x
        var i = 0, j = 0, missed = false
        while i < short.count, j < long.count {
            if short[i] == long[j] { i += 1; j += 1 }
            else if missed { return false }
            else { missed = true; j += 1 }
        }
        return true
    }

    /// After Enter the page has moved on.
    static func movedOn(beforeEnter: AgentView, final: AgentView, changed: (AgentView, AgentView) -> Bool) -> Bool {
        if front(beforeEnter) != front(final) { return true }
        if changed(beforeEnter, final) { return true }
        return !AgentEyes.difference(beforeEnter, final).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func fieldStillThere(_ mark: AgentMark, in view: AgentView) -> Bool {
        let area = mark.box.insetBy(dx: -0.02, dy: -0.02)
        if let found = sameMark(mark, in: view), found.box.intersects(area) { return true }
        if view.marks.contains(where: { m in
            (typableKind(m.kind) || m.kind == "field") && m.box.intersects(area)
        }) { return true }
        if let list = view.sight.controls,
           list.all.contains(where: { c in typableKind(c.kind) && c.enabled && c.box.intersects(area) }) { return true }
        return false
    }

    /// Where a lost line break goes, when the typed text and the screen leave no doubt.
    struct LineBreakFix: Equatable {
        let a: String
        let b: String
        /// Left (then right) presses from the end of the typed text; a line break counts as one.
        let steps: Int
    }

    /// Extra Enter presses go only into a known multi-line field: in a one-line field Enter may send or submit.
    static func canRepairLineBreaks(mark: AgentMark?, in view: AgentView) -> Bool {
        guard let mark else { return false }
        let kind = mark.kind.lowercased()
        guard typableKind(kind) else { return false }
        if kind.contains("document") || kind.contains("rich") || kind.contains("page")
            || kind.contains("textarea") || kind.contains("text area")
            || kind.contains("multiline") || kind.contains("multi-line") { return true }
        if let list = view.sight.controls,
           let under = list.all.filter({ $0.box.contains(mark.middle) || sameBox($0.box, mark.box) })
               .min(by: { $0.box.width * $0.box.height < $1.box.width * $1.box.height }) {
            let k = under.kind.lowercased()
            if k.contains("document") || k.contains("rich") || k.contains("textarea") || k.contains("text area")
                || k.contains("multiline") || k.contains("multi-line") { return true }
            if k.contains("combo") || k.contains("password") || k == "text" || k == "pane" { return false }
            if k.contains("edit") || k.contains("field") || k.contains("textbox") || k.contains("text box")
                || k.contains("text field") || k.contains("textfield") { return mark.box.height > 0.1 }
        }
        // A tall editable box holds several lines; a one-line field is short.
        return mark.box.height > 0.1
    }

    /// The last lost line break, with the characters after it in the typed text.
    /// Only plain adjacent lines count, so the break has one exact place.
    static func lineBreakFix(text: String, initial: AgentView, final: AgentView, field: AgentMark) -> LineBreakFix? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2, lines.count <= 60, lines.allSatisfy({ $0.count <= 40 }) else { return nil }
        guard lines.allSatisfy({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespaces) }) else { return nil }
        // One arrow press moves one ASCII character; other scripts may count differently.
        guard normalized.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        let lowerLines = lines.map { $0.lowercased() }
        let readings = screenReadings(final, box: field.box)
        let before = clean(initial.sight.words.map(\.text).joined(separator: " "))
        var starts: [Int] = []
        var offset = 0
        for line in lines {
            starts.append(offset)
            offset += line.count + 1
        }
        var found: [(key: String, fix: LineBreakFix)] = []
        for index in 0..<(lines.count - 1) {
            let a = lines[index], b = lines[index + 1]
            guard a.count >= 3, b.count >= 3 else { continue }
            let la = a.lowercased(), lb = b.lowercased()
            let joined = la + lb, spaced = la + " " + lb
            if lowerLines.contains(where: { $0.contains(joined) || $0.contains(spaced) }) { continue }
            let read = readings.contains { shown in
                let text = shown.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return text == joined || text == spaced
            }
            guard read else { continue }
            if before.contains(joined) || before.contains(spaced) { continue }
            let newline = starts[index] + a.count
            let steps = normalized.count - (newline + 1)
            guard steps >= 0 else { continue }
            found.append((joined + "|" + spaced, LineBreakFix(a: a, b: b, steps: steps)))
        }
        guard let last = found.last else { return nil }
        // The same joined words at two places leave no doubt where the break belongs.
        guard found.count(where: { $0.key == last.key }) == 1 else { return nil }
        return last.fix
    }
}
