import CoreGraphics
import Foundation

/// Whether the number she gave stands on the thing she named.
enum AgentTarget {
    /// nil when they fit or can't be compared; otherwise what to tell her instead of doing the step.
    static func mismatch(_ target: String?, act: AgentDo, in view: AgentView) -> String? {
        guard var raw = target?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let number = markNumber(in: act), let mark = view.marks.first(where: { $0.number == number }) else { return nil }
        let name = AgentEyes.cleanName(mark.name)
        guard !name.isEmpty, !AgentEyes.nameless(name) else { return nil }
        raw = withoutLeadingNumber(raw, mark: number)
        let shownTarget = line(raw)
        guard !shownTarget.isEmpty else { return nil }
        let shownName = line(name)
        if fitScore(shownTarget, shownName) != nil { return nil }
        // Picking "English" in the box "Language": naming the entry instead of the box is no mix-up.
        if case .pick(let words, _) = act, fitScore(shownTarget, line(words)) != nil { return nil }
        // Another mark that fits is a much better place for her to go.
        let bareTarget = bare(shownTarget)
        let others = view.marks.compactMap { other -> (mark: AgentMark, score: Int, name: String)? in
            guard other.number != mark.number else { return nil }
            let n = bare(AgentEyes.cleanName(other.name))
            guard !n.isEmpty, !AgentEyes.nameless(n), let score = fitScore(bareTarget, n), score >= 3 else { return nil }
            // One word somewhere in a longer description, or in a longer name, proves nothing.
            let a = tokens(bareTarget).count, b = tokens(n).count
            guard score == 4 || min(a, b) * 2 >= max(a, b) else { return nil }
            return (other, score, n)
        }
        if let best = others.max(by: { a, b in
            if a.score != b.score { return a.score < b.score }
            return a.mark.number > b.mark.number
        }) {
            return "Not done: number \(mark.number) is \"\(quote(shownName))\", not \"\(quote(shownTarget))\". \"\(quote(line(best.name)))\" is number \(best.mark.number)."
        }
        let isText = mark.kind.lowercased() == "text"
        let isTaskbar = mark.kind.lowercased().contains("taskbar") || AgentEyes.onTaskbar(mark.box, in: view.sight.controls)
        // She may translate what a page in another writing says.
        func writing(_ text: String) -> Bool { text.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F } }
        if writing(shownName) != writing(shownTarget) { return nil }
        let missing = "Not done: number \(mark.number) is \"\(quote(shownName))\", not \"\(quote(shownTarget))\". Nothing with that name has a number now: do not take a neighbour. Try hover, scrolling or a fresh look, or look in the taskbar."
        // A target that says it is on the taskbar, or names a kind of control that is not this mark's, is a wrong click.
        if mentionsTaskbar(shownTarget), !isTaskbar { return missing }
        if kindsContradict(target: shownTarget, markKind: mark.kind) { return missing }
        let guessed = AgentHand.typableKind(mark.kind) || isCheckBox(mark.kind) || isList(mark.kind)
        // Down on the taskbar a neighbour is a real danger, and a text is never an icon.
        // Elsewhere on a page the text may say the same in other words.
        let icon = shownTarget.range(of: #"(?i)\b(icons?|symbol)\b"#, options: .regularExpression) != nil
        if (isTaskbar || isText && (icon || mark.box.midY > 0.93)), !guessed, namesControl(shownTarget, in: view) {
            return missing
        }
        return nil
    }

    /// Whether a name fits what is meant, generously: same reading, a shared word, a synonym or another writing.
    static func fits(_ target: String?, _ name: String?) -> Bool {
        let t = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !n.isEmpty else { return false }
        if writing(t) != writing(n) { return true }
        if AgentEyes.sameText(t, n) || AgentEyes.sameReading(t, n) || AgentHand.alike(t, n) { return true }
        return fitScore(t, n) != nil
    }

    private static func writing(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F }
    }

    static func markNumber(in act: AgentDo) -> Int? {
        switch act {
        case .click(let mark, _, _), .fill(_, let mark), .pick(_, let mark), .tick(let mark, _), .hover(let mark), .slide(let mark, _):
            return mark
        case .type(_, let mark, _):
            return mark
        case .scroll(_, _, let mark):
            return mark
        case .drag(let from, _):
            return from
        case .teach, .draw:
            return nil
        default:
            return nil
        }
    }

    private static func isCheckBox(_ kind: String) -> Bool {
        let k = kind.lowercased()
        return k.contains("checkbox") || k.contains("check box") || k.contains("kastchen")
    }

    private static func isList(_ kind: String) -> Bool {
        let k = kind.lowercased()
        return k == "list" || k.contains("listitem") || k.contains("treeitem") || k.hasSuffix(" list")
    }

    /// "54 Search" is Search: a leading number that is this mark's number is no part of the name.
    private static func withoutLeadingNumber(_ text: String, mark: Int) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["number ", "no. ", "no ", "#"] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        let digits = t.prefix(while: \.isNumber)
        guard !digits.isEmpty, let value = Int(digits), value == mark else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var rest = t.dropFirst(digits.count)
        while let first = rest.first, [" ", "\t", ".", ")", ":", "-", ",", "#"].contains(String(first)) { rest = rest.dropFirst() }
        return String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func quote(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "'")
    }

    // MARK: - Fitting names

    private static let fillers: Set<String> = [
        "the", "a", "an", "of", "to", "in", "on", "at", "for", "with",
        "button", "icon", "field", "box", "link", "tab", "menu", "checkbox", "check", "radio", "option", "entry", "list", "text", "label", "item", "area",
        "knopf", "feld", "schaltflache", "schaltflaeche", "symbol", "menue", "registerkarte", "reiter", "auswahl", "eintrag", "liste",
        "textfeld", "kastchen", "kontrollkastchen", "optionsfeld", "schalter",
    ]

    private static let synonyms: [String: String] = [
        "speaker": "speaker", "sound": "speaker", "volume": "speaker", "lautsprecher": "speaker", "ton": "speaker", "audio": "speaker",
        "close": "close", "x": "close", "schliessen": "close", "schließen": "close", "exit": "close",
        "search": "search", "suche": "search", "suchen": "search", "find": "search",
        "settings": "settings", "setting": "settings", "gear": "settings", "gears": "settings", "einstellungen": "settings", "einstellung": "settings", "zahnrad": "settings",
        "back": "back", "zuruck": "back", "zurück": "back", "zurueck": "back",
        "menu": "more", "more": "more", "mehr": "more",
        "minimize": "minimize", "minimise": "minimize", "minimieren": "minimize", "verkleinern": "minimize",
        "maximize": "maximize", "maximise": "maximize", "maximieren": "maximize", "vergroessern": "maximize", "vergrössern": "maximize",
        "play": "play", "pause": "play", "abspielen": "play", "wiedergabe": "play",
        "send": "send", "senden": "send", "absenden": "send",
        "save": "save", "speichern": "save",
        "cancel": "cancel", "abbrechen": "cancel",
        "next": "next", "weiter": "next",
        "yes": "yes", "ja": "yes",
        "no": "no", "nein": "no",
        "trash": "bin", "rubbish": "bin", "recycle": "bin", "bin": "bin", "papierkorb": "bin", "garbage": "bin",
        "network": "network", "wifi": "network", "wlan": "network", "internet": "network", "ethernet": "network", "netzwerk": "network", "wireless": "network",
        "clock": "clock", "time": "clock", "date": "clock", "calendar": "clock", "uhr": "clock", "uhrzeit": "clock", "datum": "clock", "kalender": "clock",
        "battery": "power", "power": "power", "akku": "power",
        "notification": "notification", "bell": "notification", "benachrichtigung": "notification", "benachrichtigungen": "notification",
        "hidden": "hidden", "arrow": "hidden", "chevron": "hidden", "overflow": "hidden", "ausgeblendete": "hidden",
        "explorer": "explorer", "folder": "explorer", "ordner": "explorer", "start": "start", "windows": "start", "window": "start",
        "language": "language", "keyboard": "language", "input": "language", "sprache": "language", "tastatur": "language",
    ]

    private static func singular(_ word: String) -> String {
        if word.count > 4, word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if word.count > 4, ["ses", "xes", "ches", "shes", "zes"].contains(where: { word.hasSuffix($0) }) { return String(word.dropLast(2)) }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    private static func tokens(_ text: String) -> [String] {
        var folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        for phrase in ["three dots", "three-dots", "three dot", "three-dot", "drei punkte"] {
            folded = folded.replacingOccurrences(of: phrase, with: " more ")
        }
        folded = folded.replacingOccurrences(of: "wi-fi", with: "wifi").replacingOccurrences(of: "wi fi", with: "wifi")
        let raw = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var out: [String] = []
        for token in raw {
            let base = singular(token)
            if fillers.contains(token) || fillers.contains(base) { continue }
            out.append(synonyms[token] ?? synonyms[base] ?? base)
        }
        return out
    }

    /// "Start (taskbar)", "Dark mode (on)" and "Notes (empty)" compare as "Start", "Dark mode" and "Notes".
    private static func bare(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let range = t.range(of: #"(?i)\s*\((taskbar|on|off|empty)\)\s*$"#, options: .regularExpression) {
            t = String(t[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    private static func mentionsTaskbar(_ text: String) -> Bool {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return words.contains { $0 == "taskbar" || $0 == "taskleiste" }
    }

    private enum KindClass { case button, link, toggle, field }

    private static func markKindClasses(_ kind: String) -> Set<KindClass> {
        let k = kind.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        var out: Set<KindClass> = []
        if k.contains("checkbox") || k.contains("check box") || k.contains("kastchen") || k.contains("radio")
            || k.contains("switch") || k.contains("toggle") || k.contains("schalter") || k.contains("optionsfeld") || k.contains("umschalter") {
            out.insert(.toggle)
        }
        if k.contains("button") || k.contains("knopf") || k.contains("schaltflache") || k.contains("druckknopf") {
            if !k.contains("radio") { out.insert(.button) }
        }
        if k.contains("link") || k.contains("verknupfung") || k.contains("verweis") { out.insert(.link) }
        if AgentHand.typableKind(k) || k.contains("field") || k.contains("feld") || k.contains("combobox") || k.contains("combo") {
            out.insert(.field)
        }
        return out
    }

    private static func targetKindClasses(_ target: String) -> Set<KindClass> {
        let folded = target.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let words = Set(folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        var out: Set<KindClass> = []
        let radioButton = folded.range(of: #"\bradio button\b"#, options: .regularExpression) != nil
        let buttons = words.intersection(["button", "buttons", "knopf", "knopfe", "schaltflache", "pushbutton"])
        if !(radioButton ? buttons.subtracting(["button", "buttons"]) : buttons).isEmpty { out.insert(.button) }
        if !words.isDisjoint(with: ["link", "links", "hyperlink", "verknupfung", "verlinkung", "verweis"]) { out.insert(.link) }
        if !words.isDisjoint(with: ["checkbox", "checkboxes", "switch", "switches", "toggle", "radio", "radiobutton",
                                    "kastchen", "kontrollkastchen", "schalter", "optionsfeld", "umschalter"]) { out.insert(.toggle) }
        if !words.isDisjoint(with: ["field", "fields", "textfield", "textbox", "input", "eingabefeld", "textfeld", "feld", "combobox", "dropdown"]) { out.insert(.field) }
        if folded.range(of: #"\b(text|combo) box\b"#, options: .regularExpression) != nil { out.insert(.field) }
        if folded.range(of: #"\bcheck(?:box|-box| box)\b"#, options: .regularExpression) != nil { out.insert(.toggle) }
        if radioButton { out.insert(.toggle) }
        return out
    }

    private static func kindsContradict(target: String, markKind: String) -> Bool {
        let t = targetKindClasses(target), m = markKindClasses(markKind)
        guard !t.isEmpty, !m.isEmpty else { return false }
        let targetPoints = t.contains(.button) || t.contains(.link)
        let targetChooses = t.contains(.toggle) || t.contains(.field)
        let markPoints = m.contains(.button) || m.contains(.link)
        let markChooses = m.contains(.toggle) || m.contains(.field)
        if targetPoints, !targetChooses, markChooses, !markPoints { return true }
        if targetChooses, !targetPoints, markPoints, !markChooses { return true }
        return false
    }

    /// 4 the same, 3 one contains the other, 2 a shared word, 1 nothing left after fillers; nil when they differ.
    private static func fitScore(_ target: String, _ name: String) -> Int? {
        let goal = bare(target)
        let other = bare(name)
        guard !goal.isEmpty, !other.isEmpty else { return nil }
        if AgentEyes.sameReading(goal, other) || AgentEyes.sameText(goal, other) || AgentHand.alike(goal, other) { return 4 }
        let a = tokens(goal), b = tokens(other)
        if a.isEmpty || b.isEmpty { return 1 }
        if a == b { return 4 }
        if containsWords(a, b) || containsWords(b, a) { return 3 }
        for x in a {
            for y in b where wordMatches(x, y) { return 2 }
        }
        return nil
    }

    private static func containsWords(_ small: [String], _ big: [String]) -> Bool {
        guard !small.isEmpty, small.count <= big.count else { return false }
        for i in 0...(big.count - small.count) where Array(big[i..<i + small.count]) == small { return true }
        return false
    }

    private static func wordMatches(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= 2, b.count >= 2 else { return false }
        if AgentEyes.sameReading(a, b) || AgentHand.alike(a, b) { return true }
        let x = Array(a), y = Array(b)
        guard min(x.count, y.count) >= 4, abs(x.count - y.count) <= 1 else { return false }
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

    private static let controlWords: Set<String> = [
        "button", "icon", "link", "field", "box", "tab", "menu", "checkbox", "check", "radio", "option", "entry", "list",
        "textbox", "slider", "toggle", "knopf", "feld", "schaltflache", "schaltflaeche", "symbol", "eintrag", "liste",
        "auswahl", "regler", "schalter", "kastchen",
    ]

    private static func namesControl(_ target: String, in view: AgentView) -> Bool {
        let folded = target.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let raw = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if raw.contains(where: { controlWords.contains(singular($0)) || controlWords.contains($0) }) { return true }
        let list = view.sight.controls
        for c in (list?.all ?? []) + (list?.taskbar ?? []) {
            let n = AgentEyes.cleanName(c.name)
            if !n.isEmpty, let score = fitScore(target, n), score >= 2 { return true }
        }
        return false
    }
}
