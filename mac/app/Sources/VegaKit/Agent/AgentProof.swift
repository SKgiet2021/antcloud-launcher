import CoreGraphics
import Foundation

/// Whether the words that were just typed can be read on the screen afterwards.
extension AgentHand {
    enum TypingOutcome: Equatable {
        case seen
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
        if Self.contains(wanted, in: Self.candidates(in: final, box: scope)) {
            return .seen
        }
        if enter, let beforeEnter, Self.movedOn(beforeEnter: beforeEnter, final: final, changed: handChanged) {
            return .movedOn
        }
        return .notSeen
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// What can be read in the field's box, or anywhere on the page when no field was chosen.
    static func candidates(in view: AgentView, box: CGRect?) -> [String] {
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
            for c in list.all {
                let kind = c.kind.lowercased()
                let fieldLike = typableKind(kind) || kind.contains("combo") || kind.contains("text")
                if let box {
                    guard c.box.intersects(box) || box.contains(c.middle) else { continue }
                } else {
                    guard fieldLike else { continue }
                }
                let name = AgentEyes.cleanName(c.name)
                if !name.isEmpty { pieces.append(name) }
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
}
