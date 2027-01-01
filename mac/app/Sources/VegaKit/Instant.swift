import CoreGraphics
import Foundation

/// Commands that are simple enough to do at once, without asking a model.
public enum Instant {
    /// A step that was done just now, for "again" and "more".
    public struct Last: Sendable {
        public let step: Step
        public let at: Date

        public init(step: Step, at: Date) {
            self.step = step
            self.at = at
        }
    }

    /// Whether a sentence asks about what the PC shows now, which only a look at it can tell. Complaints about the
    /// picture itself ("my screen is black") are the app's own.
    public static func asksAboutScreen(_ text: String) -> Bool {
        let s = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        func has(_ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
        guard !has(#"\b(black|blank|frozen|freez\w*|blurry|lag\w*|stutter\w*|flicker\w*|resolution|full ?screen|bright\w*|antcloud)\b"#) else { return false }
        return has(#"\b(what|what's|whats|who|which|read|describe|explain|translate|summari[sz]e)\b.*\b(on|at|in) (my|the|this) (screen|page|window)\b"#)
            || has(#"\bwhat (am i looking at|do you see|can you see)\b"#)
            || has(#"\b(read|describe|explain|translate|summari[sz]e) (my|the|this) (screen|page|window)\b"#)
    }

    /// The PC's sound, which the helper there sets at once and surely. Never by key: the server that streams the PC
    /// turns the volume keys into plain letters, and Windows' own mute key only switches over.
    public static func sound(for text: String) -> (command: Command, say: String)? {
        let s = clean(text)
        if let on = mutes[s] { return (Command(act: "mute", on: on), on ? "Your PC is muted" : "The sound is on") }
        guard let found = groups(#"^(?:set )?(?:the |my )?(?:pc )?volume(?: to| at)? ([0-9]{1,3})(?: ?%| percent)?$"#, in: s),
              let percent = Int(found[1]), percent <= 100 else { return nil }
        return (Command(act: "set_volume", percent: percent), "The volume is \(percent)")
    }

    private static let mutes: [String: Bool] = [
        "mute": true, "mute it": true, "mute the pc": true, "mute my pc": true, "mute the sound": true, "sound off": true,
        "awaaz band karo": true, "आवाज़ बंद करो": true,
        "unmute": false, "unmute it": false, "unmute the pc": false, "unmute my pc": false, "unmute the sound": false, "sound on": false,
        "awaaz chalu karo": false, "आवाज़ चालू करो": false,
    ]

    public static func step(for text: String, after last: Last? = nil, now: Date = .now) -> Step? {
        let s = clean(text)
        guard !s.isEmpty else { return nil }
        if let found = table[s], let keys = KeyPress(found.keys) {
            return Step(say: found.say, move: .press(keys), risk: nil, note: nil)
        }
        if let step = scroll(s) { return step }
        if let step = more(s, after: last, now: now) { return step }
        if let step = press(s) { return step }
        return nil
    }

    /// A letter can type into a private field or answer a dialog.
    public static func checkedKey(_ step: Step) -> KeyPress? {
        guard case .press(let keys) = step.move else { return nil }
        if AgentOwner.protectedKey(keys) != nil || keys.key == "enter" || keys.key == "space" { return keys }
        return keys.modifiers.contains("alt") && keys.key.count == 1 ? keys : nil
    }

    /// Does it at once. Only what `step` can return.
    public static func run(_ step: Step, on pc: any PC) async throws {
        guard checkedKey(step) == nil else { throw PilotError.cant("That needs a look at the screen first.") }
        switch step.move {
        case .press(let keys): try await pc.press(keys)
        case .scroll(let point, let down, let notches): try await pc.scroll(at: point, down: down, notches: notches)
        default: throw PilotError.cant("That needs a look at the screen first.")
        }
    }

    // MARK: Words

    private static func clean(_ text: String) -> String {
        var s = collapsed(text.lowercased())
        if let last = s.last, ".!?।".contains(last) { s.removeLast() }
        s = collapsed(s.replacingOccurrences(of: ",", with: " "))
        let polite = ["hey vega", "can you", "please", "now", "for me", "kripya", "कृपया"]
        while true {
            var changed = false
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            for p in polite {
                if s == p { s = ""; changed = true; break }
                if s.hasPrefix(p + " ") { s = String(s.dropFirst(p.count + 1)); changed = true; break }
                if s.hasSuffix(" " + p) { s = String(s.dropLast(p.count + 1)); changed = true; break }
            }
            if !changed { return s }
        }
    }

    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: Scrolling

    private static let amounts = "a bit|a little bit|a little|a lot|thoda|thodi|zara|जरा|ज़रा|थोड़ा|थोड़ी|थोडा|थोडी|bahut|zyada|jyada|बहुत|ज़्यादा|ज्यादा|[0-9]+"
    private static let directions = "up|down|upar|oopar|उपर|ऊपर|neeche|neechey|neechay|niche|nichey|nichay|नीचे"
    private static let verbs = "scroll|स्क्रॉल|स्क्रोल"
    private static let karo = "(?: karo| करो)?"

    private static func scroll(_ s: String) -> Step? {
        let A = amounts, D = directions, V = verbs, K = karo
        // Direction and amount tokens sit in different places in English and Hindi.
        let patterns: [(pattern: String, dir: Int, amount: Int)] = [
            ("^(?:\(V)) (\(D))(?: (\(A)))?\(K)$", 1, 2),
            ("^(\(D)) (?:\(V))\(K)$", 1, 0),
            ("^(\(A)) (\(D)) (?:\(V))\(K)$", 2, 1),
            ("^(\(D)) (\(A)) (?:\(V))\(K)$", 1, 2),
            ("^(\(A)) (?:\(V)) (\(D))\(K)$", 2, 1),
        ]
        for p in patterns {
            guard let g = groups(p.pattern, in: s) else { continue }
            guard let down = isDown(g[p.dir]) else { continue }
            let token = p.amount == 0 ? "" : g[p.amount]
            guard let notches = token.isEmpty ? 5 : amount(token) else { continue }
            return scrolling(down: down, notches: notches)
        }
        return nil
    }

    private static func isDown(_ token: String) -> Bool? {
        switch token {
        case "down", "neeche", "neechey", "neechay", "niche", "nichey", "nichay", "नीचे": true
        case "up", "upar", "oopar", "उपर", "ऊपर": false
        default: nil
        }
    }

    private static func amount(_ token: String) -> Int? {
        if ["a bit", "a little", "a little bit", "thoda", "thodi", "zara", "जरा", "ज़रा", "थोड़ा", "थोड़ी", "थोडा", "थोडी"].contains(token) { return 2 }
        if ["a lot", "bahut", "zyada", "jyada", "बहुत", "ज़्यादा", "ज्यादा"].contains(token) { return 15 }
        if let n = Int(token), (1...20).contains(n) { return n }
        return nil
    }

    private static func scrolling(down: Bool, notches: Int) -> Step {
        Step(say: down ? "Scrolling down" : "Scrolling up",
             move: .scroll(CGPoint(x: 0.5, y: 0.5), down: down, notches: max(1, min(20, notches))),
             risk: nil, note: nil)
    }

    private static func more(_ s: String, after last: Last?, now: Date) -> Step? {
        let half = ["a little more", "a bit more", "thoda aur", "zara aur", "थोड़ा और", "जरा और", "ज़रा और"]
        let same = ["again", "more", "aur", "और", "phir se", "फिर से"]
        guard half.contains(s) || same.contains(s), let last,
              case .scroll(_, let down, let notches) = last.step.move else { return nil }
        let ago = now.timeIntervalSince(last.at)
        guard ago >= 0, ago < 15 else { return nil }
        return scrolling(down: down, notches: half.contains(s) ? max(1, notches / 2) : notches)
    }

    // MARK: Pressing keys

    private static func press(_ s: String) -> Step? {
        let raw: String
        if s.hasPrefix("press ") { raw = String(s.dropFirst("press ".count)) }
        else if s.hasSuffix(" dabao") { raw = String(s.dropLast(" dabao".count)) }
        else if s.hasSuffix(" दबाओ") { raw = String(s.dropLast(" दबाओ".count)) }
        else { return nil }
        guard let keys = KeyPress(raw) else { return nil }
        let mods = keys.modifiers, key = keys.key
        // Keys that can confirm, delete, open Windows or close things need a look at the screen.
        if ["enter", "space", "delete", "backspace", "win", "escape"].contains(key) { return nil }
        if mods.contains("win") { return nil }
        if mods.contains("ctrl"), mods.contains("alt") { return nil }
        if mods.contains("alt"), key == "f4" { return nil }
        if mods.contains("ctrl"), key == "w" { return nil }
        return Step(say: "Pressing \(keys.text)", move: .press(keys), risk: nil, note: nil)
    }

    // MARK: Fixed sentences

    private static let table: [String: (keys: String, say: String)] = [
        "next tab": ("ctrl+tab", "Next tab"),
        "agla tab": ("ctrl+tab", "Next tab"),
        "agli tab": ("ctrl+tab", "Next tab"),
        "agla tab kholo": ("ctrl+tab", "Next tab"),
        "अगला टैब": ("ctrl+tab", "Next tab"),
        "अगले टैब": ("ctrl+tab", "Next tab"),
        "अगला टैब खोलो": ("ctrl+tab", "Next tab"),
        "previous tab": ("ctrl+shift+tab", "Previous tab"),
        "prev tab": ("ctrl+shift+tab", "Previous tab"),
        "pichla tab": ("ctrl+shift+tab", "Previous tab"),
        "pichli tab": ("ctrl+shift+tab", "Previous tab"),
        "पिछला टैब": ("ctrl+shift+tab", "Previous tab"),
        "पिछले टैब": ("ctrl+shift+tab", "Previous tab"),
        "पिछला टैब खोलो": ("ctrl+shift+tab", "Previous tab"),
        "new tab": ("ctrl+t", "New tab"),
        "naya tab": ("ctrl+t", "New tab"),
        "nayi tab": ("ctrl+t", "New tab"),
        "नया टैब": ("ctrl+t", "New tab"),
        "नई टैब": ("ctrl+t", "New tab"),
        "नया टैब खोलो": ("ctrl+t", "New tab"),
        "zoom in": ("ctrl+=", "Zooming in"),
        "zoom badhao": ("ctrl+=", "Zooming in"),
        "ज़ूम इन": ("ctrl+=", "Zooming in"),
        "जूम इन": ("ctrl+=", "Zooming in"),
        "zoom out": ("ctrl+-", "Zooming out"),
        "zoom ghatao": ("ctrl+-", "Zooming out"),
        "zoom kam karo": ("ctrl+-", "Zooming out"),
        "ज़ूम आउट": ("ctrl+-", "Zooming out"),
        "जूम आउट": ("ctrl+-", "Zooming out"),
        "reset zoom": ("ctrl+0", "Resetting zoom"),
        "zoom reset": ("ctrl+0", "Resetting zoom"),
        "zoom reset karo": ("ctrl+0", "Resetting zoom"),
        "ज़ूम रीसेट": ("ctrl+0", "Resetting zoom"),
        "ज़ूम रीसेट करो": ("ctrl+0", "Resetting zoom"),
        "go back": ("alt+left", "Going back"),
        "back": ("alt+left", "Going back"),
        "wapas": ("alt+left", "Going back"),
        "wapas jao": ("alt+left", "Going back"),
        "wapas karo": ("alt+left", "Going back"),
        "वापस जाओ": ("alt+left", "Going back"),
        "पीछे जाओ": ("alt+left", "Going back"),
        "go forward": ("alt+right", "Going forward"),
        "forward": ("alt+right", "Going forward"),
        "aage jao": ("alt+right", "Going forward"),
        "आगे जाओ": ("alt+right", "Going forward"),
        "refresh": ("f5", "Refreshing"),
        "reload": ("f5", "Refreshing"),
        "refresh karo": ("f5", "Refreshing"),
        "reload karo": ("f5", "Refreshing"),
        "refresh page": ("f5", "Refreshing"),
        "reload page": ("f5", "Refreshing"),
        "refresh the page": ("f5", "Refreshing"),
        "reload the page": ("f5", "Refreshing"),
        "रिफ्रेश": ("f5", "Refreshing"),
        "रिफ्रेश करो": ("f5", "Refreshing"),
        "रीलोड": ("f5", "Refreshing"),
        "रीलोड करो": ("f5", "Refreshing"),
        "copy": ("ctrl+c", "Copying"),
        "copy karo": ("ctrl+c", "Copying"),
        "कॉपी": ("ctrl+c", "Copying"),
        "कॉपी करो": ("ctrl+c", "Copying"),
        "paste": ("ctrl+v", "Pasting"),
        "paste karo": ("ctrl+v", "Pasting"),
        "पेस्ट": ("ctrl+v", "Pasting"),
        "पेस्ट करो": ("ctrl+v", "Pasting"),
        "select all": ("ctrl+a", "Selecting all"),
        "sab select karo": ("ctrl+a", "Selecting all"),
        "सब सिलेक्ट करो": ("ctrl+a", "Selecting all"),
        "सब चुनो": ("ctrl+a", "Selecting all"),
        "सब कुछ चुनो": ("ctrl+a", "Selecting all"),
        "undo": ("ctrl+z", "Undoing"),
        "undo karo": ("ctrl+z", "Undoing"),
        "अनडू": ("ctrl+z", "Undoing"),
        "अनडू करो": ("ctrl+z", "Undoing"),
        "redo": ("ctrl+y", "Redoing"),
        "redo karo": ("ctrl+y", "Redoing"),
        "रीडू": ("ctrl+y", "Redoing"),
        "रीडू करो": ("ctrl+y", "Redoing"),
        "page up": ("pageup", "Page up"),
        "page up karo": ("pageup", "Page up"),
        "पेज अप": ("pageup", "Page up"),
        "पेज ऊपर": ("pageup", "Page up"),
        "page down": ("pagedown", "Page down"),
        "page down karo": ("pagedown", "Page down"),
        "पेज डाउन": ("pagedown", "Page down"),
        "पेज नीचे": ("pagedown", "Page down"),
        "go to the top": ("ctrl+home", "Going to the top"),
        "go to top": ("ctrl+home", "Going to the top"),
        "jump to top": ("ctrl+home", "Going to the top"),
        "sabse upar jao": ("ctrl+home", "Going to the top"),
        "sabse upar": ("ctrl+home", "Going to the top"),
        "top par jao": ("ctrl+home", "Going to the top"),
        "सबसे ऊपर जाओ": ("ctrl+home", "Going to the top"),
        "सबसे ऊपर": ("ctrl+home", "Going to the top"),
        "ऊपर तक जाओ": ("ctrl+home", "Going to the top"),
        "go to the bottom": ("ctrl+end", "Going to the bottom"),
        "go to bottom": ("ctrl+end", "Going to the bottom"),
        "jump to bottom": ("ctrl+end", "Going to the bottom"),
        "sabse neeche jao": ("ctrl+end", "Going to the bottom"),
        "sabse neeche": ("ctrl+end", "Going to the bottom"),
        "sabse niche jao": ("ctrl+end", "Going to the bottom"),
        "सबसे नीचे जाओ": ("ctrl+end", "Going to the bottom"),
        "सबसे नीचे": ("ctrl+end", "Going to the bottom"),
        "नीचे तक जाओ": ("ctrl+end", "Going to the bottom"),
        "open the start menu": ("win", "Opening the Start menu"),
        "open start menu": ("win", "Opening the Start menu"),
        "start menu": ("win", "Opening the Start menu"),
        "start menu kholo": ("win", "Opening the Start menu"),
        "start menu open karo": ("win", "Opening the Start menu"),
        "स्टार्ट मेनू खोलो": ("win", "Opening the Start menu"),
        "स्टार्ट मेन्यू खोलो": ("win", "Opening the Start menu"),
        "स्टार्ट मेनू": ("win", "Opening the Start menu"),
    ]

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: whole) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            let r = match.range(at: index)
            return r.location == NSNotFound ? "" : (Range(r, in: text).map { String(text[$0]) } ?? "")
        }
    }
}
