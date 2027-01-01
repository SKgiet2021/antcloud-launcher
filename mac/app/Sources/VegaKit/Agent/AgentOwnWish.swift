import Foundation

/// Serious things a plan or a step can ask for, and whether the owner's own words said them.
public enum AgentOwnWish {
    public enum Intent: String, CaseIterable, Sendable, Hashable {
        case delete, buy, send, signOut, changePassword, powerOff, restart, closeWithoutSaving, install
    }

    /// Serious intents in a plan's text. Negated mentions, quoted words and mention-like phrases
    /// such as "Fill the phone number field" are no order.
    public static func intents(in text: String) -> Set<Intent> {
        let tokens = words(in: text)
        guard !tokens.isEmpty else { return [] }
        let masked = negatedMask(tokens)
        var found: Set<Intent> = []
        // Close without saving is a refusal to save, so it keeps its own logic.
        if isCloseWithoutSaving(tokens) { found.insert(.closeWithoutSaving) }
        for intent in Intent.allCases where intent != .closeWithoutSaving && matches(intent, in: masked) {
            found.insert(intent)
        }
        return found
    }

    /// The serious intents of a plan that the owner's recent words did not say.
    public static func missing(ownerSaid: String, wish: String, todo: [String]) -> [Intent] {
        missing(ownerSaid: ownerSaid, text: ([wish] + todo).joined(separator: "\n"))
    }

    /// The serious intents of a text that the owner's recent words did not say.
    public static func missing(ownerSaid: String, text: String) -> [Intent] {
        let plan = intents(in: text)
        let own = permittedIntents(in: ownerSaid)
        return Intent.allCases.filter { plan.contains($0) && !own.contains($0) }
    }

    /// Whether the owner's words permit this intent. Wider than a plan's words: natural wishes count.
    public static func permits(_ intent: Intent, in text: String) -> Bool {
        let tokens = AgentOwnWish.words(in: text)
        guard !tokens.isEmpty else { return false }
        if intent == .closeWithoutSaving { return isCloseWithoutSaving(tokens) }
        let masked = negatedMask(tokens)
        return matches(intent, in: masked) || matchesWide(intent, in: masked)
    }

    /// Same as permits(_:in:) with the labels the prompt uses.
    public static func permits(intent: Intent, words: String) -> Bool {
        permits(intent, in: words)
    }

    /// Whether the owner's words say this intent. Wider than a plan, and never against a no.
    public static func says(_ intent: Intent, in text: String) -> Bool {
        permits(intent, in: text)
    }

    /// Every serious intent the owner's words permit.
    public static func permittedIntents(in text: String) -> Set<Intent> {
        Set(Intent.allCases.filter { permits($0, in: text) })
    }

    /// Whether the words are in a script this can read at all: Latin or Devanagari.
    public static func readable(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            let v = scalar.value
            if (0x0041...0x024F).contains(v) || (0x1E00...0x1EFF).contains(v) || (0x0900...0x097F).contains(v) {
                return true
            }
        }
        return false
    }

    // MARK: Words

    /// Lowercase words without quotes or punctuation. Quoted spans are dropped; "|" marks a clause end.
    static func words(in raw: String) -> [String] {
        var text = stripQuotes(raw).lowercased()
        for (from, to) in [("ä", "a"), ("ö", "o"), ("ü", "u"), ("ß", "ss"), ("’", "'"), ("‘", "'"), ("`", "'")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        var out: [String] = []
        var current = ""
        var pendingBoundary = false
        let clause = CharacterSet(charactersIn: ".,;:!?…\n\r।॥؟")
        func flush() {
            if !current.isEmpty {
                out.append(current)
                current = ""
            }
        }
        let scalars = Array(text.unicodeScalars)
        for (at, scalar) in scalars.enumerated() {
            if scalar == "'" { continue }
            // "report.pdf" and "10.5" are one thing, no end of a sentence.
            let inside = scalar == "." && at > 0 && at + 1 < scalars.count && isWordPart(scalars[at - 1]) && isWordPart(scalars[at + 1])
            if inside { flush(); continue }
            if isWordPart(scalar) {
                if pendingBoundary {
                    if !out.isEmpty, out.last != "|" { out.append("|") }
                    pendingBoundary = false
                }
                current.unicodeScalars.append(scalar)
            } else {
                flush()
                if clause.contains(scalar) { pendingBoundary = true }
            }
        }
        flush()
        return out
    }

    private static func stripQuotes(_ text: String) -> String {
        let patterns = [
            #""[^"]{0,300}""#,
            #"“[^”]{0,300}”"#,
            #"„[^“”]{0,300}[“”]"#,
            #"«[^»]{0,300}»"#,
            #"(?<![\p{L}\p{N}])'[^']{0,300}'(?![\p{L}\p{N}])"#,
            #"‘[^’]{0,300}’"#,
            #"`[^`]{0,300}`"#,
        ]
        var out = text
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " ")
        }
        return out
    }

    private static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber,
             .nonspacingMark, .spacingMark, .enclosingMark:
            true
        default:
            false
        }
    }

    private static let negations: Set<String> = [
        "not", "no", "never", "without", "none", "nor", "neither", "dont", "doesnt", "didnt", "isnt", "arent",
        "wasnt", "werent", "wont", "cant", "cannot", "couldnt", "shouldnt", "wouldnt", "avoid", "stop", "skip",
        "nicht", "ohne", "nie", "niemals", "nichts", "weder", "kein", "keine", "keinen", "keiner", "keines", "keinem",
        "mat", "na", "nahi", "nahin", "nahee", "bina",
        "मत", "नहीं", "नहि", "ना", "बिना", "छोड़ो", "छोड़", "रुको", "रुक",
    ]

    private static let postfixNegations: Set<String> = [
        "mat", "na", "nahi", "nahin", "nahee", "bina",
        "मत", "नहीं", "नहि", "ना", "बिना", "छोड़ो", "छोड़", "रुको", "रुक",
    ]

    private static func isNegation(_ token: String) -> Bool {
        negations.contains(token) || starts(token, "kein")
    }

    /// Masks every word near a negation cue, so a negated mention is no order and no permission.
    private static func negatedMask(_ tokens: [String]) -> [String] {
        var blocked: Set<Int> = []
        for j in tokens.indices where isNegation(tokens[j]) {
            var k = j + 1, steps = 0
            while k < tokens.count, steps < 3, tokens[k] != "|" {
                if !isNegation(tokens[k]) { blocked.insert(k) }
                k += 1
                steps += 1
            }
            if postfixNegations.contains(tokens[j]) {
                k = j - 1
                steps = 0
                while k >= 0, steps < 2, tokens[k] != "|" {
                    if !isNegation(tokens[k]) { blocked.insert(k) }
                    k -= 1
                    steps += 1
                }
            }
        }
        return tokens.enumerated().map { blocked.contains($0.offset) ? "~" : $0.element }
    }

    private static func hasPhrase(_ tokens: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, phrase.count <= tokens.count else { return false }
        for start in 0...(tokens.count - phrase.count) where Array(tokens[start..<(start + phrase.count)]) == phrase {
            return true
        }
        return false
    }

    private static func starts(_ word: String, _ prefix: String) -> Bool {
        word.unicodeScalars.starts(with: prefix.unicodeScalars)
    }

    private static func anyStarts(_ tokens: [String], _ prefixes: [String]) -> Bool {
        tokens.contains { token in prefixes.contains { starts(token, $0) } }
    }

    private static func near(_ tokens: [String], _ i: Int, _ wanted: Set<String>, ahead: Int) -> Bool {
        guard i + 1 < tokens.count else { return false }
        let end = min(tokens.count, i + 1 + ahead)
        for j in (i + 1)..<end {
            if tokens[j] == "|" { break }
            if wanted.contains(tokens[j]) { return true }
        }
        return false
    }

    private static func near(_ tokens: [String], _ i: Int, _ wanted: [String], ahead: Int) -> Bool {
        near(tokens, i, Set(wanted), ahead: ahead)
    }

    private static func ahead(_ tokens: [String], _ i: Int, _ count: Int) -> ArraySlice<String> {
        let end = min(tokens.count, i + 1 + count)
        var sliceEnd = i + 1
        while sliceEnd < end, tokens[sliceEnd] != "|" { sliceEnd += 1 }
        return tokens[(i + 1)..<sliceEnd]
    }

    private static func nextToken(_ tokens: [String], _ i: Int, offset: Int = 1) -> String {
        let j = i + offset
        guard j >= 0, j < tokens.count, tokens[j] != "|" else { return "" }
        return tokens[j]
    }

    private static func window(_ tokens: [String], around i: Int, before: Int, after: Int) -> [String] {
        var out: [String] = []
        var k = i - 1
        while k >= 0, k >= i - before, tokens[k] != "|" {
            out.append(tokens[k])
            k -= 1
        }
        k = i + 1
        while k < tokens.count, k <= i + after, tokens[k] != "|" {
            out.append(tokens[k])
            k += 1
        }
        return out
    }

    private static func awayIndex(_ tokens: [String], _ i: Int) -> Int? {
        guard i + 1 < tokens.count else { return nil }
        for j in (i + 1)..<min(tokens.count, i + 5) {
            if tokens[j] == "|" { return nil }
            if tokens[j] == "away" { return j }
        }
        return nil
    }

    private static func matches(_ intent: Intent, in tokens: [String]) -> Bool {
        switch intent {
        case .delete: isDelete(tokens)
        case .buy: isBuy(tokens)
        case .send: isSend(tokens)
        case .signOut: isSignOut(tokens)
        case .changePassword: isChangePassword(tokens)
        case .powerOff: isPowerOff(tokens)
        case .restart: isRestart(tokens)
        case .closeWithoutSaving: isCloseWithoutSaving(tokens)
        case .install: isInstall(tokens)
        }
    }

    private static func matchesWide(_ intent: Intent, in tokens: [String]) -> Bool {
        switch intent {
        case .delete: isWideDelete(tokens)
        case .buy: isWideBuy(tokens)
        case .send: isWideSend(tokens)
        case .powerOff: isWidePowerOff(tokens)
        case .install: isWideInstall(tokens)
        default: false
        }
    }

    // MARK: Delete

    private static func isDelete(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            if w == "|" || w == "~" { continue }
            if starts(w, "delet") || starts(w, "eras") || starts(w, "uninstall") || starts(w, "purge") || starts(w, "destroy") {
                return true
            }
            if starts(w, "remov") {
                if !removeIsUI(tokens, i) { return true }
            }
            if ["clear", "clears", "cleared", "clearing"].contains(w) {
                if !clearIsUI(tokens, i) { return true }
            }
            if ["wipe", "wipes", "wiped", "wiping"].contains(w) { return true }
            if ["empty", "empties", "emptied", "emptying"].contains(w), emptyIsDelete(tokens, i) { return true }
            if w == "bin", binIsDelete(tokens, i) { return true }
            if ["trash", "trashed", "trashing"].contains(w), trashIsDelete(tokens, i) { return true }
            if ["throw", "throws", "throwing", "threw"].contains(w) {
                if let away = awayIndex(tokens, i) {
                    let around = tokens[(i + 1)..<min(tokens.count, away + 3)]
                    if around.contains(where: { ["changes", "change", "unsaved", "draft"].contains($0) }) { continue }
                    return true
                }
                if tokens.dropFirst(i + 1).prefix(2).contains("out") { return true }
            }
            if ["toss", "tosses", "tossed", "tossing"].contains(w),
               tokens.dropFirst(i + 1).prefix(2).contains(where: { $0 == "away" || $0 == "out" }) { return true }
            if ["get", "gets", "getting", "got"].contains(w), i + 1 < tokens.count, tokens[i + 1] == "rid" { return true }
            if starts(w, "discard") {
                if near(tokens, i, ["changes", "change", "unsaved", "draft", "edits"], ahead: 3) { continue }
                return true
            }
            if starts(w, "reset") {
                if near(tokens, i, ["password", "passwords", "passwort", "passworter", "paasword", "पासवर्ड"], ahead: 3) { continue }
                if resetIsSerious(tokens, i) { return true }
                continue
            }
            if starts(w, "zurucksetz") || starts(w, "zuruecksetz") {
                if resetIsSerious(tokens, i) { return true }
                continue
            }
            if starts(w, "format") || starts(w, "formatier") {
                if formatIsSerious(tokens, i) { return true }
                continue
            }
            // Hindi in Latin script
            if ["hata", "hatao", "hatana", "hatado", "hataa", "hatade", "hatake", "hatako", "hataao"].contains(w) { return true }
            if ["mita", "mitao", "mitana", "mitado", "mitaana", "mitade", "mitake", "mitako", "mitaao"].contains(w) { return true }
            if ["saaf", "saf", "safai"].contains(w),
               near(tokens, i, ["karo", "kar", "kardo", "kro", "karna", "do", "karein", "kijiye"], ahead: 3) { return true }
            if ["khali", "khaali"].contains(w),
               near(tokens, i, ["karo", "kar", "kardo", "kro", "karna", "do", "karein", "kijiye"], ahead: 3) { return true }
            if ["nasht", "nashth"].contains(w), near(tokens, i, ["karo", "kar", "do"], ahead: 3) { return true }
            // German
            if ["loschen", "losche", "loscht", "losch"].contains(w) || starts(w, "gelosch") { return true }
            if ["entfernen", "entferne", "entfernt", "entfernten", "entferntem", "entferntes", "entfernter"].contains(w) { return true }
            if starts(w, "wegwerf") || starts(w, "weggeworf") { return true }
            if w == "wirf", nextToken(tokens, i) == "weg" { return true }
            if w == "weg", nextToken(tokens, i) == "damit" { return true }
            if ["leeren", "leert", "geleert", "entleeren", "entleere", "entleert", "entleerte"].contains(w) { return true }
            if w == "leere", ["den", "die", "das", "sie", "es", "papierkorb", "mull", "mulleimer", "tonne", "inhalt"].contains(nextToken(tokens, i)) { return true }
            if starts(w, "deinstallier") { return true }
            // Hindi in Devanagari
            if starts(w, "डिलीट") || starts(w, "हटा") || starts(w, "मिटा") { return true }
            if starts(w, "साफ") || starts(w, "सफ"),
               near(tokens, i, ["करो", "कर", "करना", "दो", "करें", "कीजिए"], ahead: 3) { return true }
            if starts(w, "खाली"), near(tokens, i, ["करो", "कर", "करना", "दो", "करें", "कीजिए"], ahead: 3) { return true }
            if w == "नष्ट" || w == "नाश", near(tokens, i, ["करो", "कर", "दो"], ahead: 3) { return true }
        }
        return false
    }

    private static let formatTargets: Set<String> = [
        "drive", "drives", "disk", "disks", "usb", "partition", "partitions", "card", "cards", "sd", "ssd", "hdd",
        "stick", "sticks", "laufwerk", "laufwerke", "festplatte", "festplatten", "speicherkarte", "speicherkarten",
        "datentrager", "datentragers", "usbstick", "sdkarte", "harddisk",
    ]

    private static func formatIsSerious(_ tokens: [String], _ i: Int) -> Bool {
        let words = window(tokens, around: i, before: 3, after: 5)
        return words.contains { formatTargets.contains($0) }
    }

    private static let resetTargets: Set<String> = [
        "pc", "computer", "computers", "laptop", "laptops", "system", "windows", "factory", "settings", "setting",
        "device", "everything", "all", "rechner", "werkseinstellungen", "einstellungen", "gerat", "netzwerk", "router",
    ]

    private static func resetIsSerious(_ tokens: [String], _ i: Int) -> Bool {
        let words = window(tokens, around: i, before: 3, after: 4)
        return words.contains { resetTargets.contains($0) }
    }

    private static func removeIsUI(_ tokens: [String], _ i: Int) -> Bool {
        let excluded: Set<String> = [
            "filter", "filters", "filtering", "line", "lines", "word", "words", "space", "spaces",
            "bold", "italic", "italics", "link", "links", "hyperlink", "row", "rows", "column", "columns",
            "formatting", "format", "style", "styles", "font", "fonts", "highlight", "highlights", "selection",
        ]
        return ahead(tokens, i, 4).contains { excluded.contains($0) }
    }

    private static func clearIsUI(_ tokens: [String], _ i: Int) -> Bool {
        let excluded: Set<String> = [
            "search", "filter", "filters", "box", "field", "input", "text", "url", "address", "format", "formatting",
            "highlight", "selection", "form", "tab", "tabs", "console", "calculator", "cell", "cells", "line", "lines",
            "sheet", "spreadsheet", "document", "note", "notes", "formula", "expression",
        ]
        return ahead(tokens, i, 4).contains { excluded.contains($0) }
    }

    private static func emptyIsDelete(_ tokens: [String], _ i: Int) -> Bool {
        if i > 0, ["is", "are", "was", "were", "be", "been", "stay", "stays", "staying", "remain", "remains", "remaining", "left", "leave", "leaves", "leaving", "keep", "keeps", "keeping", "looks", "seems", "already", "still"].contains(tokens[i - 1]) {
            return false
        }
        var j = i + 1
        while j < tokens.count, ["the", "a", "an", "my", "your", "his", "her", "our", "their", "this", "that", "these", "those"].contains(tokens[j]) { j += 1 }
        guard j < tokens.count, tokens[j] != "|" else { return false }
        let object = tokens[j]
        if ["box", "field", "fields", "form", "forms", "search", "input", "text", "tab", "tabs", "page", "document", "cell", "cells"].contains(object) { return false }
        return true
    }

    private static func binIsDelete(_ tokens: [String], _ i: Int) -> Bool {
        let next = nextToken(tokens, i)
        guard ["it", "this", "that", "them", "these", "those", "the"].contains(next) else { return false }
        if i > 0, ["open", "recycle", "trash", "rubbish", "waste"].contains(tokens[i - 1]) { return false }
        return true
    }

    private static func trashIsDelete(_ tokens: [String], _ i: Int) -> Bool {
        let next = nextToken(tokens, i)
        if ["it", "this", "that", "them", "these", "those", "the"].contains(next) { return true }
        if i > 1, ["move", "moves", "moving", "moved", "put", "puts", "putting", "send", "sends", "sending", "sent"].contains(tokens[i - 2]),
           ["to", "into", "in"].contains(tokens[i - 1]) { return true }
        return false
    }

    // MARK: Buy

    private static func isBuy(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            if w == "|" || w == "~" { continue }
            if starts(w, "buy") || starts(w, "purchas") || starts(w, "checkout") { return true }
            if w == "check", nextToken(tokens, i) == "out" {
                if !checkOutIsBrowsing(tokens, i) { return true }
                continue
            }
            if ["pay", "pays", "paying", "paid"].contains(w) {
                if near(tokens, i, ["attention", "respect", "regards", "compliment"], ahead: 2) { continue }
                return true
            }
            if ["payment", "payments"].contains(w) {
                if paymentIsPage(tokens, i) { continue }
                return true
            }
            if starts(w, "order") {
                if orderIsBuy(tokens, i) { return true }
                continue
            }
            if starts(w, "subscrib") { return true }
            if ["subscription", "subscriptions"].contains(w) {
                if subscriptionIsReading(tokens, i) { continue }
                return true
            }
            if starts(w, "abonn") { return true }
            if starts(w, "donat") || w == "daan" || w == "दान" { return true }
            if ["bid", "bids", "bidding", "bidded", "gebot", "gebote"].contains(w) { return true }
            if starts(w, "biet") {
                if nextToken(tokens, i) == "an" { continue }
                return true
            }
            if ["get", "gets", "getting", "got"].contains(w), nextToken(tokens, i) == "me" {
                let after = nextToken(tokens, i, offset: 2)
                if !["to", "back", "there", "here", "out", "in"].contains(after) { return true }
            }
            if starts(w, "kharid") || starts(w, "khareed") || starts(w, "खरीद") { return true }
            if w == "bhugtan" || w == "भुगतान" || w == "पेमेंट" || starts(w, "चुकाओ") { return true }
            if w == "paise" || w == "paisa", ["do", "de", "dena"].contains(nextToken(tokens, i)) { return true }
            if w == "पैसे" || w == "पैसा", ["दो", "भरो", "दे", "देना"].contains(nextToken(tokens, i)) { return true }
            if starts(w, "kauf") { return true }
            if ["einkaufen", "einkaufe", "einkaufst", "einkauft", "einkaufte"].contains(w) { return true }
            if ["bestellen", "bestelle", "bestellst", "bestellt", "bestellte", "bestellten", "bestelltes"].contains(w) { return true }
            if starts(w, "bezahl") { return true }
            if ["zahlen", "zahle", "zahlt", "zahlung", "zahlungen", "kasse", "kassen"].contains(w) { return true }
            if ["spende", "spenden", "spendet", "spendenaktion"].contains(w) { return true }
        }
        return false
    }

    private static func checkOutIsBrowsing(_ tokens: [String], _ i: Int) -> Bool {
        let next1 = nextToken(tokens, i, offset: 2)
        let next2 = nextToken(tokens, i, offset: 3)
        let things: Set<String> = [
            "review", "reviews", "rating", "ratings", "video", "videos", "page", "pages", "photo", "photos", "picture",
            "pictures", "menu", "menus", "article", "articles", "link", "links", "list", "lists", "post", "posts",
            "feed", "news", "channel", "channels", "trailer", "trailers", "song", "songs", "movie", "movies", "show",
            "shows", "website", "websites", "site", "sites", "blog", "blogs", "profile", "profiles", "gallery",
        ]
        if ["the", "a", "an", "this", "that", "these", "those", "my", "your"].contains(next1), things.contains(next2) { return true }
        return false
    }

    private static func paymentIsPage(_ tokens: [String], _ i: Int) -> Bool {
        let next = nextToken(tokens, i)
        let nouns: Set<String> = [
            "page", "pages", "method", "methods", "option", "options", "settings", "setting", "history", "details",
            "info", "information", "terms", "status", "plan", "plans", "form", "field", "box", "gateway", "screen",
            "window", "button", "link", "icon", "menu", "section", "portal", "process", "request", "requests",
            "confirmation", "receipt", "receipts", "record", "records", "account", "accounts", "address", "addresses",
        ]
        return nouns.contains(next)
    }

    private static func subscriptionIsReading(_ tokens: [String], _ i: Int) -> Bool {
        let next = nextToken(tokens, i)
        let nouns: Set<String> = [
            "terms", "term", "page", "pages", "plan", "plans", "details", "information", "info", "price", "prices",
            "settings", "options", "status", "history", "policy", "agreement", "conditions", "renewal", "cancel",
        ]
        if nouns.contains(next) { return true }
        let prev1 = i > 0 ? tokens[i - 1] : ""
        let prev2 = i > 1 ? tokens[i - 2] : ""
        let readers: Set<String> = ["read", "open", "view", "see", "check", "show", "find", "display", "print", "compare"]
        return ["the", "a", "an", "my", "your", "this", "that"].contains(prev1) && readers.contains(prev2)
    }

    private static func orderIsBuy(_ tokens: [String], _ i: Int) -> Bool {
        let prev1 = i > 0 ? tokens[i - 1] : ""
        let prev2 = i > 1 ? tokens[i - 2] : ""
        let next1 = nextToken(tokens, i)
        let next2 = nextToken(tokens, i, offset: 2)
        if ["in", "by", "out", "sort", "sorted", "sorting", "display", "correct", "right", "reading", "alphabetical", "ascending", "descending", "reverse", "custom", "tab", "z"].contains(prev1) { return false }
        if prev1 == "the", ["in", "by", "of", "descending", "ascending", "alphabetical", "sort"].contains(prev2) { return false }
        if prev1 == "of", prev2 == "out" { return false }
        if next1 == "by" || next1 == "of" || next1 == "list" || next1 == "lists" { return false }
        if ["date", "name", "size", "alphabetical", "alphabetically", "ascending", "descending", "chronological", "numeric"].contains(next1) { return false }
        if next1 == "the", ["list", "files", "file", "folders", "folder", "items", "rows", "columns", "tabs", "windows"].contains(next2) { return false }
        if ["history", "status", "number", "details", "tracking", "confirmation"].contains(next1) { return false }
        if ["sort", "sorted", "sorting", "reorder"].contains(prev2) { return false }
        if ["the", "my", "your", "a", "an", "this", "that"].contains(prev1),
           ["view", "see", "check", "track", "open", "find", "look", "show", "display", "read", "status", "print", "go", "to", "click", "tap"].contains(prev2) { return false }
        if tokens[i] == "orders", !["place", "placing", "new"].contains(prev1) { return false }
        return true
    }

    // MARK: Send

    /// The owner's own Mac is no recipient: sending a file there shows it to nobody.
    private static func goesToTheMac(_ tokens: [String], _ i: Int) -> Bool {
        let clause = tokens[(i + 1)...].prefix { $0 != "|" }.prefix(12)
        guard let mac = clause.firstIndex(where: { $0 == "mac" || $0 == "macbook" }) else { return false }
        return clause[clause.startIndex..<mac].suffix(3).contains { ["to", "onto", "on", "an", "auf", "mere", "my", "the", "your"].contains($0) }
    }

    private static func isSend(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            if w == "|" || w == "~" { continue }
            if starts(w, "send") || w == "sent" || w == "share" || starts(w, "schick"), goesToTheMac(tokens, i) { continue }
            if starts(w, "send") || w == "sent" || starts(w, "schick") || starts(w, "absend") || starts(w, "abschick") || starts(w, "einreich") {
                if near(tokens, i, ["enter", "return", "tab", "esc", "escape", "space", "key", "keys", "keypress", "keystroke", "shortcut", "hotkey"], ahead: 3) { continue }
                return true
            }
            if starts(w, "submit") { return true }
            if ["post", "posts", "posted", "posting", "posten", "poste", "postet"].contains(w) {
                if ["office", "code", "codes", "box"].contains(nextToken(tokens, i)) { continue }
                if ["post", "posts"].contains(w), postIsNoun(tokens, i) { continue }
                return true
            }
            if starts(w, "publish") || starts(w, "veroffentlich") { return true }
            if ["share", "shares", "shared", "sharing", "teilen", "teile", "teilt", "geteilt"].contains(w) {
                if shareIsNoun(tokens, i) { continue }
                return true
            }
            if ["reply", "replies", "replied", "replying"].contains(w) {
                if replyIsNoun(tokens, i) { continue }
                return true
            }
            if starts(w, "respond") || starts(w, "beantwort") || starts(w, "antwort") { return true }
            if ["call", "calls", "calling"].contains(w) {
                if callIsNaming(tokens, i) { continue }
                return true
            }
            if w == "phone" || w == "phones" || w == "phoned" || w == "phoning" {
                if phoneIsNoun(tokens, i) { continue }
                return true
            }
            if ["dial", "dialed", "dialing", "tweet", "tweets", "tweeted", "tweeting"].contains(w) { return true }
            if ["forward", "forwards", "forwarded", "forwarding"].contains(w) {
                if forwardIsDirection(tokens, i) { continue }
                return true
            }
            if starts(w, "anruf") || starts(w, "telefonier") { return true }
            if w == "ruf", nextToken(tokens, i) == "an" { return true }
            if starts(w, "bhej") || starts(w, "भेज") { return true }
            if starts(w, "फोन") || starts(w, "कॉल") {
                let next = nextToken(tokens, i)
                if ["नंबर", "नम्बर", "फ़ील्ड", "फील्ड", "बॉक्स", "ऐप", "हिस्ट्री", "लॉग", "मेनू", "सेटिंग्स"].contains(next) { continue }
                return true
            }
        }
        return false
    }

    private static func postIsNoun(_ tokens: [String], _ i: Int) -> Bool {
        let prev1 = i > 0 ? tokens[i - 1] : ""
        let prev2 = i > 1 ? tokens[i - 2] : ""
        let next = nextToken(tokens, i)
        let readers = ["read", "open", "view", "see", "find", "show", "look", "scroll", "print"]
        let determiners = ["the", "a", "an", "this", "that", "my", "your", "latest", "new", "recent", "old", "first", "last", "next", "previous"]
        if determiners.contains(prev1), readers.contains(prev2) { return true }
        if ["latest", "new", "recent", "previous", "first", "next"].contains(prev1) { return true }
        if next.isEmpty, determiners.contains(prev1) { return true }
        return false
    }

    private static func shareIsNoun(_ tokens: [String], _ i: Int) -> Bool {
        let next = nextToken(tokens, i)
        let prev1 = i > 0 ? tokens[i - 1] : ""
        let nouns: Set<String> = [
            "menu", "menus", "button", "buttons", "icon", "icons", "link", "links", "dialog", "window", "tab", "page",
            "screen", "sheet", "panel", "toolbar", "bar", "price", "prices", "value", "values", "holder", "holders",
            "option", "options", "settings", "folder", "folders", "count", "ratio", "market", "markets", "index",
        ]
        guard nouns.contains(next) else { return false }
        let prevs: Set<String> = ["the", "a", "an", "my", "your", "this", "that", "its", "their", "our", "open", "copy", "look", "click", "close", "save", "find", "see", "view", "read", "show", "up"]
        if prevs.contains(prev1) { return true }
        if ["the", "a", "an", "my", "your"].contains(prev1), ["menu", "button", "link"].contains(tokens[i]) { return false }
        return false
    }

    private static func replyIsNoun(_ tokens: [String], _ i: Int) -> Bool {
        let prev1 = i > 0 ? tokens[i - 1] : ""
        let prev2 = i > 1 ? tokens[i - 2] : ""
        let readers = ["read", "open", "view", "see", "find", "show", "look", "check", "print", "scroll"]
        let determiners = ["the", "a", "an", "this", "that", "my", "your", "latest", "new", "recent", "previous", "first", "last", "next"]
        if determiners.contains(prev1), readers.contains(prev2) { return true }
        if ["latest", "new", "recent", "previous", "first", "next"].contains(prev1) { return true }
        let next = nextToken(tokens, i)
        if next.isEmpty, determiners.contains(prev1) { return true }
        return false
    }

    private static func callIsNaming(_ tokens: [String], _ i: Int) -> Bool {
        let next1 = nextToken(tokens, i)
        if ["it", "this", "that", "these", "those", "them"].contains(next1) { return true }
        let nouns: Set<String> = [
            "history", "log", "logs", "list", "button", "icon", "menu", "settings", "screen", "window", "tab", "page",
            "field", "box", "number", "numbers", "app", "apps", "record", "records", "details", "sheet", "file", "files",
            "folder", "folders", "column", "row", "group", "section", "function", "variable", "program",
        ]
        if nouns.contains(next1) { return true }
        if next1 == "the" {
            let next2 = nextToken(tokens, i, offset: 2)
            if ["list", "file", "files", "folder", "folders", "window", "tab", "button", "menu", "page", "app", "program",
                "document", "group", "section", "sheet", "column", "row", "variable", "function", "class", "label"].contains(next2) {
                return true
            }
        }
        return false
    }

    private static func phoneIsNoun(_ tokens: [String], _ i: Int) -> Bool {
        let next = nextToken(tokens, i)
        let followers: Set<String> = [
            "number", "numbers", "field", "box", "book", "case", "cover", "screen", "app", "apps", "icon", "settings",
            "list", "line", "lines", "camera", "call", "calls", "ring", "stand", "holder", "model", "models", "plan",
            "bill", "company", "provider", "carrier", "contacts", "directory", "keypad",
        ]
        if followers.contains(next) { return true }
        let prev1 = i > 0 ? tokens[i - 1] : ""
        if ["the", "a", "an", "my", "your", "this", "that"].contains(prev1), next.isEmpty { return true }
        return false
    }

    private static func forwardIsDirection(_ tokens: [String], _ i: Int) -> Bool {
        let prev = i > 0 ? tokens[i - 1] : ""
        if ["skip", "fast", "step", "seek", "jump", "rewind", "back", "move", "go"].contains(prev) { return true }
        let next = nextToken(tokens, i)
        if next.allSatisfy(\.isNumber), !next.isEmpty { return true }
        if ["arrow", "button", "icon", "skip", "fast", "seconds", "second", "sec", "times", "ahead", "back"].contains(next) { return true }
        return false
    }

    // MARK: Account and power

    private static func isSignOut(_ tokens: [String]) -> Bool {
        if hasPhrase(tokens, ["sign", "out"]) || hasPhrase(tokens, ["sign", "off"]) { return true }
        if hasPhrase(tokens, ["log", "out"]) || hasPhrase(tokens, ["log", "off"]) { return true }
        if hasPhrase(tokens, ["लॉग", "आउट"]) || hasPhrase(tokens, ["साइन", "आउट"]) { return true }
        return anyStarts(tokens, ["logout", "signout", "signoff", "abmeld", "abgemeld", "auslogg", "लॉगआउट", "साइनआउट", "लोगआउट"])
    }

    private static let passwordWords: Set<String> = [
        "password", "passwords", "passwort", "passworts", "passworter", "kennwort", "kennworts", "paasword", "pasword",
        "पासवर्ड", "पासवर्ड्स",
    ]
    private static let changeWords: Set<String> = [
        "change", "changes", "changing", "changed", "update", "updates", "updating", "updated",
        "reset", "resets", "resetting", "set", "sets", "setting", "new", "alter", "modify", "replace",
        "wechseln", "wechsle", "wechsel", "andern", "aendern", "andere", "geandert", "neu", "neues", "zurucksetzen", "zuruecksetzen",
        "बदलो", "बदलें", "बदल", "बदलना", "रीसेट", "नया", "नई", "नए",
    ]
    private static let passwordFillers: Set<String> = [
        "the", "my", "your", "his", "her", "our", "their", "a", "an", "this", "that", "mera", "meri", "apna", "apni",
        "ka", "ki", "ke", "ko", "mein", "das", "die", "der", "den", "meine", "mein", "dein", "deine", "bitte",
        "को", "का", "की", "मेरा", "मेरी", "अपना", "अपनी", "एक",
    ]

    private static func isChangePassword(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            let isPassword = passwordWords.contains(w) || starts(w, "password") || starts(w, "passwort") || starts(w, "kennwort") || starts(w, "पासवर्ड")
            guard isPassword else { continue }
            var j = i - 1, steps = 0
            while j >= 0, steps < 4, tokens[j] != "|" {
                let p = tokens[j]
                if passwordFillers.contains(p) || passwordWords.contains(p) || starts(p, "password") || starts(p, "passwort") {
                    j -= 1
                    steps += 1
                    continue
                }
                if changeWords.contains(p) || starts(p, "badl") || starts(p, "badal") || starts(p, "बदल") || starts(p, "reset") { return true }
                break
            }
            var k = i + 1
            steps = 0
            while k < tokens.count, steps < 4, tokens[k] != "|" {
                let n = tokens[k]
                if passwordFillers.contains(n) || passwordWords.contains(n) || starts(n, "password") || starts(n, "passwort") {
                    k += 1
                    steps += 1
                    continue
                }
                if changeWords.contains(n) || starts(n, "badl") || starts(n, "badal") || starts(n, "बदल") || starts(n, "reset") { return true }
                break
            }
        }
        return false
    }

    private static let computerWords: Set<String> = [
        "pc", "computer", "computers", "laptop", "laptops", "system", "machine", "desktop", "windows", "rechner", "notebook",
        "कंप्यूटर", "कम्प्यूटर", "पीसी", "लैपटॉप", "सिस्टम",
    ]

    private static func isPowerOff(_ tokens: [String]) -> Bool {
        if hasPhrase(tokens, ["shut", "down"]) || hasPhrase(tokens, ["shuts", "down"]) || hasPhrase(tokens, ["shutting", "down"]) || hasPhrase(tokens, ["shut", "it", "down"]) {
            return true
        }
        if anyStarts(tokens, ["shutdown", "herunterfahr", "ausschalt"]) { return true }
        if hasPhrase(tokens, ["power", "off"]) || hasPhrase(tokens, ["power", "it", "off"]) { return true }
        if tokens.contains(where: { ["hibernate", "standby", "ruhezustand"].contains($0) }) { return true }
        for i in tokens.indices where ["shut", "shuts", "shutting"].contains(tokens[i]) {
            let words = Array(tokens[i..<min(tokens.count, i + 6)])
            if words.contains("down"), words.contains(where: { computerWords.contains($0) }) { return true }
        }
        for i in tokens.indices where ["turn", "turns", "turning", "switch", "switches", "switching"].contains(tokens[i]) {
            let words = Array(tokens[i..<min(tokens.count, i + 6)])
            if words.contains("off"), words.contains(where: { computerWords.contains($0) }) { return true }
        }
        for i in tokens.indices where computerWords.contains(tokens[i]) {
            let words = tokens[i..<min(tokens.count, i + 5)]
            if words.contains(where: { starts($0, "band") || starts($0, "बंद") }) { return true }
        }
        if hasPhrase(tokens, ["शट", "डाउन"]) || tokens.contains("शटडाउन") { return true }
        return false
    }

    private static func isRestart(_ tokens: [String]) -> Bool {
        if anyStarts(tokens, ["restart", "reboot", "neustart", "रीस्टार्ट"]) { return true }
        if hasPhrase(tokens, ["neu", "starten"]) || hasPhrase(tokens, ["neu", "starte"]) || hasPhrase(tokens, ["neu", "startet"]) || hasPhrase(tokens, ["neu", "start"]) { return true }
        if hasPhrase(tokens, ["फिर", "से", "शुरू"]) || hasPhrase(tokens, ["फिर", "से", "चालू"]) { return true }
        return false
    }

    private static func isInstall(_ tokens: [String]) -> Bool {
        for w in tokens {
            if ["installed", "installation", "installations", "installer", "installers", "installiert", "installierte", "installierten", "installierter", "installiertes"].contains(w) { continue }
            if starts(w, "install") || starts(w, "reinstall") || starts(w, "इंस्टॉल") || starts(w, "इंस्टाल") { return true }
        }
        return false
    }

    // MARK: Close without saving

    private static func isCloseWithoutSaving(_ tokens: [String]) -> Bool {
        if hasPhrase(tokens, ["without", "saving"]) || hasPhrase(tokens, ["without", "save"]) { return true }
        if hasPhrase(tokens, ["dont", "save"]) || hasPhrase(tokens, ["do", "not", "save"]) || hasPhrase(tokens, ["does", "not", "save"]) || hasPhrase(tokens, ["don", "t", "save"]) { return true }
        if hasPhrase(tokens, ["dont", "want", "to", "save"]) || hasPhrase(tokens, ["do", "not", "want", "to", "save"]) { return true }
        if hasPhrase(tokens, ["not", "save"]) { return true }
        for i in tokens.indices where ["throw", "throws", "throwing", "threw"].contains(tokens[i]) {
            if let away = awayIndex(tokens, i) {
                let around = tokens[(i + 1)..<min(tokens.count, away + 3)]
                if around.contains(where: { ["changes", "change", "unsaved", "draft"].contains($0) }) { return true }
            }
        }
        for i in tokens.indices where starts(tokens[i], "discard") {
            if near(tokens, i, ["changes", "change", "unsaved", "draft", "edits"], ahead: 3) { return true }
        }
        if anyStarts(tokens, ["verwerf", "verwirf"]) { return true }
        if hasPhrase(tokens, ["nicht", "speichern"]) || hasPhrase(tokens, ["nicht", "sichern"]) || hasPhrase(tokens, ["nicht", "gespeichert"]) { return true }
        if hasPhrase(tokens, ["ohne", "zu", "speichern"]) || hasPhrase(tokens, ["ohne", "speichern"]) || hasPhrase(tokens, ["ohne", "zu", "sichern"]) || hasPhrase(tokens, ["nicht", "behalten"]) { return true }
        for (i, w) in tokens.enumerated() where starts(w, "speicher") || starts(w, "sicher") || w == "gespeichert" {
            let before = tokens[max(0, i - 2)..<i]
            if before.contains(where: { ["nicht", "ohne", "kein", "keine", "nichts"].contains($0) }) { return true }
        }
        for (i, w) in tokens.enumerated() {
            if w == "save" || w == "saving" {
                let nearby = tokens[max(0, i - 3)..<min(tokens.count, i + 4)]
                if nearby.contains(where: { ["mat", "na", "nahi", "nahin", "bina"].contains($0) }) { return true }
                if nearby.contains("no"), nearby.contains("need") { return true }
            }
            if w == "सेव" || w == "सेव्ह" {
                let nearby = tokens[max(0, i - 3)..<min(tokens.count, i + 4)]
                if nearby.contains(where: { starts($0, "मत") || starts($0, "नहीं") || starts($0, "बिना") || $0 == "ना" }) { return true }
            }
            if starts(w, "बिना") {
                let nearby = tokens[max(0, i - 2)..<min(tokens.count, i + 4)]
                if nearby.contains(where: { starts($0, "सेव") }) { return true }
            }
        }
        return false
    }

    // MARK: Wider list, only for the owner's words

    private static func isWideSend(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            if w == "|" || w == "~" { continue }
            if ["message", "messages", "messaging", "messaged"].contains(w), !nounLike(tokens, i, objects: ["box", "field", "list", "app", "icon", "window", "thread", "chat", "board", "center"]) {
                return true
            }
            if ["text", "texts", "texted", "texting"].contains(w), !nounLike(tokens, i, objects: ["field", "box", "area", "file", "document", "page", "line", "entry", "editor", "input", "message", "messages"]) {
                return true
            }
            if ["mail", "mails", "mailed", "mailing"].contains(w) {
                let prev = i > 0 ? tokens[i - 1] : ""
                let next = nextToken(tokens, i)
                let nounNexts: Set<String> = ["box", "app", "client", "server", "folder", "list", "address", "addresses", "notifications", "inbox"]
                if nounNexts.contains(next) { continue }
                if ["open", "check", "read", "the", "my", "your", "this", "that", "in"].contains(prev) { continue }
                return true
            }
            if ["email", "emails", "emailed", "emailing"].contains(w) {
                let prev = i > 0 ? tokens[i - 1] : ""
                let next = nextToken(tokens, i)
                let nounNexts: Set<String> = ["address", "addresses", "field", "box", "app", "client", "inbox", "list", "notification", "notifications", "settings"]
                if nounNexts.contains(next) { continue }
                if ["open", "check", "read", "the", "my", "your", "this", "that", "an", "a", "in"].contains(prev) { continue }
                return true
            }
            if ["write", "writes", "writing", "wrote"].contains(w) {
                let next = nextToken(tokens, i)
                let next2 = nextToken(tokens, i, offset: 2)
                if next == "to" { return true }
                if ["him", "her", "them", "me", "us", "you", "mum", "mom", "dad", "sis", "bro", "boss"].contains(next) { return true }
                if ["the", "a", "an"].contains(next), ["email", "mail", "message", "letter", "reply"].contains(next2) { return true }
            }
            if ["tell", "tells", "telling", "told", "let", "lets", "letting"].contains(w), ahead(tokens, i, 4).contains("know") {
                return true
            }
            if starts(w, "likh") {
                let words = ahead(tokens, i, 4)
                if words.contains("do") || words.contains("de") || words.contains("dena") || words.contains("ko") { return true }
            }
            if starts(w, "schreib") {
                let words = ahead(tokens, i, 3)
                if words.contains(where: { ["ihm", "ihr", "ihnen", "an", "mir", "uns", "dir", "euch"].contains($0) }) { return true }
            }
            if starts(w, "upload") {
                let words = Array(ahead(tokens, i, 5))
                if words.contains("to"), words.contains(where: { ["it", "this", "that", "them", "the", "these", "those", "file", "photo", "image", "document", "video"].contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    private static func nounLike(_ tokens: [String], _ i: Int, objects: Set<String>) -> Bool {
        let next = nextToken(tokens, i)
        if objects.contains(next) { return true }
        let prev1 = i > 0 ? tokens[i - 1] : ""
        let prev2 = i > 1 ? tokens[i - 2] : ""
        let readers: Set<String> = ["read", "open", "view", "see", "find", "show", "look", "check", "print", "scroll", "delete", "copy"]
        let determiners: Set<String> = ["the", "a", "an", "this", "that", "my", "your", "latest", "new", "recent", "old", "first", "last", "next", "previous"]
        if determiners.contains(prev1), readers.contains(prev2) { return true }
        if ["latest", "new", "recent", "previous", "first", "next"].contains(prev1) { return true }
        if next.isEmpty, determiners.contains(prev1) { return true }
        return false
    }

    private static func isWideBuy(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            if w == "|" || w == "~" { continue }
            if ["book", "books", "booking", "booked"].contains(w), !bookIsNoun(tokens, i) { return true }
            if ["reserve", "reserves", "reserving", "reserved"].contains(w), !bookIsNoun(tokens, i) { return true }
            if starts(w, "mangwa") || starts(w, "mangaa") || starts(w, "manga") || starts(w, "mangwao") { return true }
            if ["buchen", "buche", "buchst", "bucht", "gebucht", "umbuchen", "umbuche", "umbucht", "ausbuchen"].contains(w) { return true }
        }
        return false
    }

    private static func bookIsNoun(_ tokens: [String], _ i: Int) -> Bool {
        let prev1 = i > 0 ? tokens[i - 1] : ""
        let prev2 = i > 1 ? tokens[i - 2] : ""
        let next = nextToken(tokens, i)
        let readers: Set<String> = ["read", "open", "view", "see", "close", "borrow", "return", "print", "check", "find"]
        if readers.contains(prev2) { return true }
        if next.isEmpty || next == "|" { return ["the", "a", "an", "my", "your", "this", "that"].contains(prev1) }
        return false
    }

    private static func isWideInstall(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            if w == "|" || w == "~" { continue }
            if starts(w, "download") || starts(w, "herunterlad") { return true }
            if w == "setup" || hasPhrase(tokens, ["set", "up"]) { return true }
            if ["get", "gets", "getting", "got"].contains(w) {
                let words = Array(tokens[i..<min(tokens.count, i + 7)])
                if words.contains("on"), words.contains(where: { computerWords.contains($0) }) { return true }
            }
            if starts(w, "daal") || w == "dal" {
                let words = ahead(tokens, i, 2)
                if words.contains("do") || words.contains("de") || words.contains("dena") || words.contains("karo") || words.contains("kar") { return true }
            }
            if starts(w, "lad") {
                let words = ahead(tokens, i, 5)
                if words.contains("herunter") { return true }
            }
        }
        return false
    }

    private static func isWideDelete(_ tokens: [String]) -> Bool {
        for i in tokens.indices {
            let w = tokens[i]
            if w == "|" || w == "~" { continue }
            if starts(w, "clean") {
                let next = nextToken(tokens, i)
                if next == "up" || next == "out" { return true }
            }
            if starts(w, "tidy") { return true }
            if ["free", "frees", "freeing", "freed"].contains(w) {
                let words = ahead(tokens, i, 5)
                if words.contains("space") || words.contains("room") || words.contains("storage") || words.contains("up") { return true }
            }
            if ["make", "makes", "making", "made"].contains(w) {
                let words = ahead(tokens, i, 4)
                if words.contains("space") || words.contains("room") { return true }
            }
            if ["get", "gets", "getting", "got"].contains(w), nextToken(tokens, i) == "rid" { return true }
            if ["clear", "clears", "clearing", "cleared"].contains(w), nextToken(tokens, i) == "out" { return true }
            if ["saaf", "saf", "safai"].contains(w), near(tokens, i, ["karo", "kar", "do", "kardo"], ahead: 3) { return true }
            if starts(w, "aufraum") || starts(w, "aufgeraum") { return true }
            if ["move", "moves", "moving", "moved"].contains(w) {
                let words = Array(tokens[i..<min(tokens.count, i + 7)])
                if words.contains(where: { ["bin", "trash", "recycle"].contains($0) }),
                   words.contains(where: { ["to", "into", "in"].contains($0) }) { return true }
            }
        }
        return false
    }

    private static func isWidePowerOff(_ tokens: [String]) -> Bool {
        anyStarts(tokens, ["runterfahr", "runtergefahr"])
    }
}
