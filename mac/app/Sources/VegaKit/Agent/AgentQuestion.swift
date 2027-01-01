import Foundation

/// Questions and small windows that come up on the PC while she works.
extension AgentHand {
    static func newQuestion(in view: AgentView, after before: AgentView, typed: String = "") -> String? {
        // The same small window may carry another number in the next picture.
        func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: #"number \d+"#, with: "number", options: .regularExpression) }
        guard let prompt = question(in: view, typed: typed), plain(prompt) != plain(question(in: before, typed: typed)) else { return nil }
        return prompt
    }

    /// A question mark that ends a sentence, not the one inside a web address.
    static func asks(_ text: String) -> Bool {
        text.contains("？") || text.range(of: #"\?["”’')\]]*(\s|$)"#, options: .regularExpression) != nil
    }

    /// What the PC asks, and whether she may answer it herself. nil: nothing is asked, so no step stops.
    static func question(in view: AgentView, after before: AgentView? = nil, extra: [String] = [], typed: String = "") -> String? {
        guard let line = questionLine(in: view, after: before, extra: extra, typed: typed) else { return nil }
        if case .harmless(let button, let words)? = AgentPopup.sort(view, extra: extra) {
            return AgentPopup.harmlessSentence(button: button, words: words)
        }
        return AgentPopup.askSentence(words: line, view: view, extra: extra)
    }

    private static func questionLine(in view: AgentView, after before: AgentView?, extra: [String], typed: String) -> String? {
        func lines(_ v: AgentView) -> [String] {
            // Names of other windows and apps stand on the taskbar; they ask nothing.
            let words: [String] = v.sight.words.filter { !AgentEyes.wordOnTaskbar($0, in: v.sight) }.map(\.text)
            let names: [String] = v.sight.controls?.all.map(\.name) ?? []
            let marks: [String] = v.marks.filter { !AgentEyes.onTaskbar($0.box, in: v.sight.controls) }.map(\.name)
            return words + names + marks + [front(v) ?? ""]
        }
        // What she just typed herself is no question of the PC's.
        func letters(_ text: String) -> String { clean(text).filter { $0.isLetter || $0.isNumber } }
        let own = letters(typed)
        let texts = (lines(view) + extra).filter { line in
            guard !own.isEmpty else { return true }
            let part = letters(line)
            return part.count < 4 || !own.contains(part)
        }
        let old = Set(before.map(lines) ?? [])
        let cancel = texts.first { ["cancel", "abbrechen", "no", "nein", "stay", "keep editing", "annuler", "non", "cancelar", "annulla", "não",
                                    "not now", "maybe later", "no thanks", "nicht jetzt", "nein danke", "später"].contains(clean($0)) }
        if let prompt = texts.first(where: { Self.asks($0) && (cancel != nil || before != nil && !old.contains($0)) }) { return prompt }
        let pattern = #"(?i)\b(don['’]?t save|want to save|save changes|save your|unsaved changes|nicht speichern|änderungen speichern|discard changes|leave (this )?(site|page)|are you sure|close all tabs|changes (you made )?may not be saved)\b"#
        if let line = texts.first(where: { $0.range(of: pattern, options: .regularExpression) != nil }) {
            return texts.first(where: Self.asks) ?? line
        }
        if let cancel, let choice = texts.first(where: { ["yes", "ja", "save", "discard", "leave", "quit", "ok"].contains(clean($0)) }) {
            return "\(choice) or \(cancel)"
        }
        return nil
    }
}
