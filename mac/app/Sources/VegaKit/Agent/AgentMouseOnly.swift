import Foundation

/// The owner's rule "only the mouse": what their heard words say about it, and which acts it allows.
public enum AgentMouseOnly {
    public enum Change: Sendable, Equatable {
        case on, off, noChange
    }

    /// One short sentence for the model when an act is refused.
    public static let refusal = "Not done: the owner wants only the mouse now. Do it by clicking: for a program open the Start menu or its icon, for a window its own buttons."

    /// Reads the owner's heard words: switch the rule on, switch it off, or no change.
    /// When the words hold more than one instruction, the last one counts.
    public static func read(_ words: String) -> Change {
        // Commas separate short orders too: "no, only the mouse".
        let text = words.replacingOccurrences(of: ",", with: ". ").replacingOccurrences(of: "،", with: ". ")
        let raw = AgentOwnWish.words(in: text)
        guard !raw.isEmpty else { return .noChange }
        var clauses: [[String]] = [[]]
        for token in raw {
            if token == "|" {
                if !clauses[clauses.count - 1].isEmpty { clauses.append([]) }
            } else {
                clauses[clauses.count - 1].append(normalize(token))
            }
        }
        var change = Change.noChange
        for clause in clauses where !clause.isEmpty {
            if isOff(clause) { change = .off }
            else if isOn(clause) { change = .on }
        }
        return change
    }

    /// Whether the action may be carried out while the rule is on.
    /// Every action of AgentDo is named here on purpose, so a new one must be sorted in by hand.
    public static func allows(_ act: AgentDo) -> Bool {
        switch act {
        case .click, .type, .fill, .pick, .tick, .hover, .point, .lookClose, .scroll, .drag, .wait, .teach, .slide, .draw, .owner:
            return true
        case .open, .site, .folder, .show, .close, .press, .place, .volume, .mute,
             .deleteFile, .renameFile, .moveFile, .sendToMac, .emptyBin, .openBin:
            return false
        }
    }

    // MARK: Words

    private static func normalize(_ token: String) -> String {
        let scalars = token.unicodeScalars
        if scalars.contains(where: { (0x0900...0x097F).contains($0.value) }) {
            // The nukta and joiners only change how a word looks, not what it means.
            var out = ""
            for scalar in scalars where scalar.value != 0x093C && scalar.value != 0x200C && scalar.value != 0x200D {
                out.unicodeScalars.append(scalar)
            }
            return out.lowercased()
        }
        let latin = token.replacingOccurrences(of: "œ", with: "oe").replacingOccurrences(of: "æ", with: "ae")
        return latin.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }

    private static let mouseWords: Set<String> = [
        "mouse", "maus", "mause", "raton", "ratones", "souris", "माउस", "माऊस", "माइस",
    ]

    private static let keyboardWords: Set<String> = [
        "keyboard", "keyboards", "tastatur", "tastaturen", "clavier", "claviers", "teclado", "teclados",
        "कीबोर्ड", "कीबोर्ड्स", "किबोर्ड",
    ]

    private static let shortcutWords: Set<String> = [
        "shortcut", "shortcuts", "hotkey", "hotkeys",
        "tastenkurzel", "tastenkurzeln", "tastenkombination", "tastenkombinationen",
        "kurzbefehl", "kurzbefehle", "kurzbefehlen",
        "raccourci", "raccourcis", "atajo", "atajos",
        "शॉर्टकट", "शॉर्टकट्स", "शार्टकट", "शार्टकट्स",
    ]

    private static let commandWords: Set<String> = [
        "command", "commands", "befehl", "befehle", "befehlen", "kommando", "kommandos",
        "commande", "commandes", "comando", "comandos",
        "कमांड", "कमांड्स", "कमाण्ड", "कमाण्ड्स", "आदेश",
    ]

    private static let keyWords: Set<String> = [
        "key", "keys", "keypress", "keypresses", "keystroke", "keystrokes",
        "taste", "tasten", "tastendruck", "tastendrucke", "touche", "touches", "tecla", "teclas",
        "कुंजी", "कुंजियाँ",
    ]

    private static let forbiddenWords: Set<String> = keyboardWords
        .union(shortcutWords).union(commandWords).union(keyWords)

    private static let negWords: Set<String> = [
        "no", "not", "never", "without", "avoid", "stop", "none", "zero",
        "dont", "doesnt", "didnt", "isnt", "arent", "wasnt", "werent", "wont", "cant", "cannot",
        "couldnt", "shouldnt", "wouldnt",
        "kein", "keine", "keinen", "keiner", "keines", "keinem", "nicht", "ohne", "nie", "niemals", "nichts",
        "pas", "sans", "aucun", "aucune", "jamais", "non", "ni", "ne",
        "sin", "nunca", "ningun", "ninguna", "ninguno", "jamas",
        "mat", "na", "nahi", "nahin", "nahee", "bina",
        "मत", "नहीं", "नहि", "ना", "बिना",
    ]

    private static let postfixNegations: Set<String> = [
        "mat", "na", "nahi", "nahin", "nahee", "bina", "nicht", "off", "band", "bandh",
        "मत", "नहीं", "नहि", "ना", "बिना", "बंद", "बन्द",
    ]

    /// Words that tell the keyboard is broken, not that its use is forbidden.
    private static let failureWords: Set<String> = [
        "broken", "broke", "breaks", "kaputt", "defekt",
        "works", "work", "working", "funciona", "funcionan", "funcionar",
        "funktioniert", "funktionniert", "marche", "marchent", "fonctionne", "fonctionnent",
        "trabaja", "trabajan", "chalta", "chalte", "chalega", "chal", "kaam", "kharab",
        "geht", "da", "vorhanden", "angeschlossen",
        "खराब", "काम", "चलता", "चलते", "चल", "चलेगा", "टूट", "टूटा",
    ]

    private static let onlyWords: Set<String> = [
        "only", "just", "solely", "nur", "bloss", "lediglich", "einzig",
        "seulement", "uniquement", "juste", "solo", "solamente", "unicamente",
        "sirf", "sirff", "bas", "keval", "kewal",
        "सिर्फ", "केवल", "बस", "मात्र",
    ]

    private static let indefiniteWords: Set<String> = [
        "a", "an", "one", "einen", "eine", "einem", "einer", "ein", "un", "una", "uno", "unos", "unas",
    ]

    private static let conjunctions: Set<String> = [
        "and", "or", "und", "oder", "ou", "et", "y", "o", "ve", "aur", "और", "या",
    ]

    private static let mouseNounBlockers: Set<String> = [
        "settings", "setting", "options", "option", "properties", "property", "driver", "drivers",
        "pad", "pads", "pointer", "pointers", "cursor", "cursors", "battery", "batteries",
        "wheel", "buttons", "button", "scroll", "sensitivity", "speed", "acceleration",
        "file", "files", "folder", "folders", "app", "apps", "application", "applications",
        "program", "programs", "software", "hardware", "cable", "cables", "usb", "port", "ports",
        "sensor", "icon", "icons", "device", "devices", "model", "models", "brand", "price", "cost",
        "shop", "store", "einstellungen", "einstellung", "optionen", "treiber", "zeiger", "mauszeiger",
        "datei", "dateien", "ordner", "parametres", "reglages", "fichier", "fichiers", "dossier", "dossiers",
        "configuracion", "ajustes", "archivo", "archivos", "carpeta", "carpetas",
        "vitesse", "sensibilite", "velocidad", "sensibilidad", "geschwindigkeit", "empfindlichkeit",
    ]

    private static let copulaWords: Set<String> = [
        "is", "are", "was", "were", "ist", "sind", "war", "waren", "est", "sont", "es", "son", "esta", "estan", "hai",
    ]

    private static let afterMouseVerbs: Set<String> = [
        "works", "work", "working", "needs", "need", "moves", "move", "moved", "clicks", "clicked",
        "opens", "selects", "changes", "lets", "helps", "takes", "uses", "does", "did", "has", "have",
        "funktioniert", "geht", "marche", "fonctionne", "funciona", "chalta",
    ]

    private static let afterOnlyVerbs: Set<String> = [
        "works", "work", "working", "needs", "need", "moves", "move", "moved", "clicks", "clicked",
        "opens", "selects", "changes", "lets", "helps", "takes", "uses",
        "funktioniert", "geht", "marche", "fonctionne", "funciona", "chalta",
    ]

    private static let afterClickBlockers: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "on", "at", "in", "into", "its", "my", "your",
        "his", "her", "their", "our", "it", "le", "la", "les", "un", "une", "des", "du", "ce", "cette",
        "der", "die", "das", "den", "dem", "ein", "eine", "einen", "einem", "el", "los", "las", "una", "unos", "unas",
        "button", "link", "icon", "field", "box", "item", "entry", "option", "menu", "tab", "file", "folder", "app",
        "save", "submit", "ok", "okay", "cancel", "close", "next", "back", "accept", "allow", "yes", "continue", "play", "pause", "open",
    ]

    private static let goodUseWords: Set<String> = [
        "use", "uses", "using", "with", "by", "click", "clicking", "work", "working", "operate",
        "control", "play", "move", "navigate", "browse", "do", "utilise", "utiliser", "benutze", "benutzen",
        "nutze", "nutzen", "usa", "usar", "utiliza", "utilizar", "chalao", "karo", "kar", "se",
    ]

    private static let badObjectVerbs: Set<String> = [
        "buy", "buys", "buying", "bought", "purchase", "purchases", "purchasing", "purchased",
        "order", "orders", "ordering", "ordered", "sell", "sells", "selling", "sold",
        "get", "gets", "getting", "got", "delete", "deletes", "deleting", "deleted",
        "remove", "removes", "removing", "removed", "open", "opens", "opening", "opened",
        "close", "closes", "closing", "closed", "rename", "renames", "renaming", "renamed",
        "move", "moves", "moving", "moved", "copy", "copies", "copying", "copied",
        "send", "sends", "sending", "sent", "save", "saves", "saving", "saved",
        "find", "finds", "finding", "found", "show", "shows", "showing", "showed",
        "look", "looks", "looking", "search", "searches", "searching", "clean", "cleans", "cleaning",
        "format", "formats", "formatting", "scan", "scans", "scanning", "plug", "plugs", "connect", "connects",
        "install", "installs", "installing", "uninstall", "uninstalls", "download", "downloads",
        "kauf", "kaufen", "kaufe", "bestell", "bestellen", "losch", "loschen", "offne", "offnen",
        "acheter", "achete", "supprimer", "ouvrir", "trouver",
        "comprar", "compra", "borrar", "abrir", "encontrar",
        "kharido", "kharid", "kharidna", "hatao", "hata", "mita", "mitao", "kholo", "khol",
    ]

    private static let clickWords: Set<String> = [
        "click", "clicks", "clicking", "clicked",
        "klick", "klicks", "klicken", "klicke", "klickt",
        "clic", "clics", "cliquer", "clique", "cliquez",
        "क्लिक", "क्लिक्स", "क्लिकिंग",
    ]

    private static let disableWords: Set<String> = [
        "off", "stop", "end", "cancel", "disable", "disabled", "deactivate", "deactivated",
        "over", "forget", "anymore",
        "aus", "ausschalten", "ausmachen", "beenden", "deaktivieren", "stoppen", "vergiss", "vergessen",
        "desactive", "desactiver", "desactivez", "desactivado", "desactivar", "oublie", "oublier",
        "olvida", "olvidar", "cancelar", "anular", "bhool", "bhoolo", "khatam",
        "खत्म", "भूल", "रद्द",
    ]

    private static let hindiNoWords: Set<String> = [
        "nahi", "nahin", "na", "mat", "band", "bandh", "नहीं", "नहि", "ना", "मत", "बंद", "बन्द",
    ]

    private static let modeWords: Set<String> = [
        "mode", "modus", "modo", "mausmodus", "mouseonly", "rule", "regel", "regle", "regla", "niyam",
        "नियम",
    ]

    private static let normalPhrases: [[String]] = [
        ["back", "to", "normal"], ["wie", "immer"], ["comme", "dhabitude"], ["comme", "habitude"],
        ["revenir", "a", "la", "normale"], ["retour", "a", "la", "normale"],
        ["volver", "a", "lo", "normal"], ["vuelve", "a", "lo", "normal"],
    ]

    private static let normalOffWords: Set<String> = [
        "again", "back", "fine", "okay", "ok", "wieder", "zuruck", "zurueck", "retour", "volver", "vuelve",
        "karo", "wapas", "modus", "modo", "mode", "normalmodus",
    ]

    private static let permissionWords: Set<String> = [
        "can", "could", "may", "might", "allowed", "allows", "allow", "permitted", "permit", "permits", "free",
        "darf", "darfst", "durfen", "kann", "kannst", "konnen",
        "peux", "peut", "pouvez", "puis",
        "puedes", "puede", "podemos", "pueden",
        "sakte", "sakta", "sakti", "sakthe", "सकते", "सकती", "सकता", "सकें", "सको", "सके",
    ]

    private static let stateOkWords: Set<String> = [
        "okay", "ok", "fine", "allowed", "permitted", "works", "working", "work", "usable", "available",
        "erlaubt", "geht", "funktioniert", "funktionniert", "ordnung",
        "marche", "fonctionne", "permis",
        "funciona", "sirve", "permitido",
        "chalta", "chalega", "theek", "thik",
        "चलेगा", "ठीक", "चलता", "इस्तेमाल",
    ]

    private static let wantWords: Set<String> = [
        "want", "wants", "wanted", "like", "likes", "liked", "wish", "wishes", "need", "needs", "needed",
        "prefer", "prefers", "willst", "will", "wollt", "wollen", "magst", "mag", "mochtest", "moechtest",
        "brauchst", "brauchen", "veux", "voulez", "souhaites", "souhaitez", "desires",
        "quieres", "quiere", "necesitas", "deseas", "chaho", "chahe", "chahiye", "chahte",
        "चाहो", "चाहे", "चाहिए", "चाहते",
    ]

    // MARK: On

    private static func isOn(_ t: [String]) -> Bool {
        if negatedForbidden(t) { return true }
        if onlyMouseOrClicks(t) { return true }
        if mouseForEverything(t) { return true }
        return false
    }

    private static func negatedForbidden(_ t: [String]) -> Bool {
        for i in t.indices {
            let w = t[i]
            if negWords.contains(w) {
                if w == "no", i > 0, ["there", "is", "are", "was", "were", "have", "has", "had", "got"].contains(t[i - 1]) {
                    continue
                }
                let end = min(t.count - 1, i + 5)
                if i < end {
                    var hit = false
                    for j in (i + 1)...end {
                        // "don't delete the shortcut", "don't open the command prompt" are about a thing, not about how to work.
                        if failureWords.contains(t[j]) || badObjectVerbs.contains(t[j]) { break }
                        if j + 1 < t.count, t[j] == "command", ["prompt", "line", "window"].contains(t[j + 1]) { break }
                        if forbiddenWords.contains(t[j]) { hit = true; break }
                    }
                    if hit { return true }
                }
            }
            if postfixNegations.contains(w), i > 0 {
                let start = max(0, i - 5)
                var found: Int?
                for j in stride(from: i - 1, through: start, by: -1) where forbiddenWords.contains(t[j]) {
                    found = j
                    break
                }
                if let k = found {
                    let low = max(0, k - 1), high = min(t.count - 1, i + 1)
                    if !(low...high).contains(where: { failureWords.contains(t[$0]) }) { return true }
                }
            }
        }
        return false
    }

    private static func exclusiveStart(_ t: [String], at i: Int) -> Int? {
        let w = t[i]
        if w == "nothing" || w == "rien" {
            guard i + 1 < t.count else { return nil }
            if w == "nothing", t[i + 1] == "but" { return i + 2 }
            if w == "rien", t[i + 1] == "que" { return i + 2 }
            return nil
        }
        if w == "que" {
            guard i + 2 < t.count, ["des", "la", "le", "les"].contains(t[i + 1]),
                  mouseWords.contains(t[i + 2]) || clickWords.contains(t[i + 2]) else { return nil }
            if i > 0, ["pense", "penses", "sait", "sais", "dit", "dis", "crois", "croit", "espere", "semble",
                       "parait", "veut", "veux", "peux", "faut"].contains(t[i - 1]) { return nil }
            return i + 1
        }
        return onlyWords.contains(w) ? i + 1 : nil
    }

    private static func onlyMouseOrClicks(_ t: [String]) -> Bool {
        let count = t.count
        for i in t.indices {
            // "mouse only", "clicks only"
            if i + 1 < count, onlyWords.contains(t[i + 1]) {
                if mouseWords.contains(t[i]) {
                    if i > 0, conjunctions.contains(t[i - 1]), i > 1, forbiddenWords.contains(t[i - 2]) { continue }
                    if i + 2 < count {
                        let after = t[i + 2]
                        if mouseNounBlockers.contains(after) || afterOnlyVerbs.contains(after) { continue }
                        if conjunctions.contains(after), i + 3 < count, forbiddenWords.contains(t[i + 3]) { continue }
                        if copulaWords.contains(after), i + 3 < count,
                           negWords.contains(t[i + 3]) || failureWords.contains(t[i + 3]) || disableWords.contains(t[i + 3]) {
                            continue
                        }
                    }
                    return true
                }
                if clickWords.contains(t[i]) {
                    if i + 2 < count {
                        let after = t[i + 2]
                        if afterClickBlockers.contains(after) { continue }
                        if conjunctions.contains(after), i + 3 < count, forbiddenWords.contains(t[i + 3]) { continue }
                    }
                    return true
                }
            }
            // "only the mouse", "only clicks"
            guard let start = exclusiveStart(t, at: i) else { continue }
            if i > 0, negWords.contains(t[i - 1]) { continue }
            if i > 0, t[max(0, i - 3)..<i].contains(where: { badObjectVerbs.contains($0) }) { continue }
            let limit = min(count - 1, i + 5)
            guard start <= limit else { continue }
            for j in start...limit {
                if mouseWords.contains(t[j]) {
                    let between = Array(t[start..<j])
                    let beforeGood = i > 0 && goodUseWords.contains(t[i - 1])
                    if between.contains(where: { mouseNounBlockers.contains($0) }) { continue }
                    if between.contains(where: { indefiniteWords.contains($0) }), !beforeGood { continue }
                    if j + 1 < count {
                        let after = t[j + 1]
                        if mouseNounBlockers.contains(after) || afterMouseVerbs.contains(after) { continue }
                        if conjunctions.contains(after), j + 2 < count, forbiddenWords.contains(t[j + 2]) { continue }
                        if copulaWords.contains(after), j + 2 < count,
                           negWords.contains(t[j + 2]) || failureWords.contains(t[j + 2]) || disableWords.contains(t[j + 2]) {
                            continue
                        }
                    }
                    if j > 1, conjunctions.contains(t[j - 1]), forbiddenWords.contains(t[j - 2]) { continue }
                    return true
                }
                if clickWords.contains(t[j]) {
                    if j + 1 < count {
                        let after = t[j + 1]
                        if afterClickBlockers.contains(after) { continue }
                        if conjunctions.contains(after), j + 2 < count, forbiddenWords.contains(t[j + 2]) { continue }
                    }
                    return true
                }
            }
        }
        return false
    }

    private static func mouseForEverything(_ t: [String]) -> Bool {
        let allWords: Set<String> = ["everything", "all", "alles", "tout", "toda", "todo", "sab", "सब", "सभी"]
        let beforeConnectors: Set<String> = ["with", "by", "using", "use", "mit", "avec", "con", "se", "para", "por", "pour", "fur"]
        let afterConnectors: Set<String> = ["for", "fur", "pour", "para", "por"]
        let count = t.count
        for i in t.indices {
            let upper = min(count - 1, i + 4)
            guard i + 2 <= upper else { continue }
            if allWords.contains(t[i]) {
                for j in (i + 2)...upper where mouseWords.contains(t[j]) {
                    if t[(i + 1)..<j].contains(where: beforeConnectors.contains) { return true }
                }
            }
            if mouseWords.contains(t[i]) {
                for j in (i + 2)...upper where allWords.contains(t[j]) {
                    if t[(i + 1)..<j].contains(where: afterConnectors.contains) { return true }
                }
            }
        }
        return false
    }

    // MARK: Off

    private static func isOff(_ t: [String]) -> Bool {
        let hasMouse = t.contains(where: mouseWords.contains)
        let hasOnly = t.contains(where: onlyWords.contains)
        let hasMode = t.contains(where: modeWords.contains)
        if hasMouse, hasOnly || hasMode {
            let standardDisable = t.contains { disableWords.contains($0) }
            let mouseIndex = t.firstIndex(where: mouseWords.contains) ?? 0
            let postfixDisable = t.indices.contains { index in
                index > mouseIndex && (hindiNoWords.contains(t[index]) || darkWords.contains(t[index]))
            }
            let notAllowed = hasPhrase(t, ["not", "allowed"]) || hasPhrase(t, ["nicht", "erlaubt"])
                || hasPhrase(t, ["pas", "permis"]) || hasPhrase(t, ["no", "permitido"])
            var anywhere = false
            for i in t.indices where i + 1 < t.count {
                switch (t[i], t[i + 1]) {
                case ("no", "more"), ("not", "anymore"), ("nicht", "mehr"), ("ne", "plus"), ("ya", "no"):
                    anywhere = true
                case ("ab", "nahi"), ("ab", "nahin"), ("ab", "na"), ("ab", "नहीं"), ("ab", "नहि"), ("ab", "ना"),
                     ("now", "nahi"), ("now", "nahin"), ("now", "na"), ("now", "नहीं"), ("now", "नहि"), ("now", "ना"):
                    anywhere = true
                default:
                    break
                }
                if anywhere { break }
            }
            if standardDisable || postfixDisable || notAllowed || anywhere { return true }
        }
        if normalOff(t) { return true }
        if wayOff(t) { return true }
        if permissionOff(t) { return true }
        return false
    }

    private static let darkWords: Set<String> = ["band", "bandh", "बंद", "बन्द"]

    private static func normalOff(_ t: [String]) -> Bool {
        if normalPhrases.contains(where: { hasPhrase(t, $0) }) { return true }
        for i in t.indices where ["normal", "normale", "normalen"].contains(t[i]) {
            let low = max(0, i - 2), high = min(t.count - 1, i + 2)
            if (low...high).contains(where: { normalOffWords.contains(t[$0]) }) { return true }
        }
        return false
    }

    private static func wayOff(_ t: [String]) -> Bool {
        if t.contains(where: { mouseWords.contains($0) || negWords.contains($0) }) { return false }
        let count = t.count
        if t.contains(where: { ["whatever", "anything", "everything"].contains($0) }),
           t.contains(where: { ["need", "needs", "want", "wants", "like", "likes", "works", "work", "help", "helps",
                               "prefer", "prefers"].contains($0) }) {
            return true
        }
        if hasPhrase(t, ["any", "way"]) || t.contains("anyway") { return true }
        for i in t.indices {
            let w = t[i]
            if w == "however" {
                let high = min(count - 1, i + 3)
                if i + 1 <= high, t[(i + 1)...high].contains(where: {
                    ["you", "want", "wants", "like", "likes", "wish", "prefer", "i", "we", "they"].contains($0)
                }) { return true }
            }
            if w == "wie" {
                let high = min(count - 1, i + 2)
                if i + 1 <= high, t[(i + 1)...high].contains(where: {
                    ["du", "sie", "ihr", "willst", "will", "wollt", "wollen", "magst", "mag", "mochtest", "moechtest",
                     "beliebst", "meinst", "brauchst", "brauchen", "passt"].contains($0)
                }) { return true }
            }
            if w == "como" {
                let high = min(count - 1, i + 2)
                if i + 1 <= high, t[(i + 1)...high].contains(where: {
                    ["quieras", "quiera", "quieres", "necesites", "guste", "veas", "te"].contains($0)
                }) { return true }
            }
            if w == "comme" {
                let high = min(count - 1, i + 2)
                if i + 1 <= high, t[(i + 1)...high].contains(where: {
                    ["tu", "vous", "veux", "voulez", "voulais", "souhaites", "souhaitez", "dhabitude", "habitude"].contains($0)
                }) { return true }
            }
            let wildFrenchSpanish = ["quieras", "quiera", "necesites", "necesitas", "quieres", "veux", "voulez", "souhaites", "souhaitez"]
            if wildFrenchSpanish.contains(w) {
                if t.contains(where: { ["lo", "que", "ce", "quoi", "como", "manera", "tu", "vous"].contains($0) }) {
                    let low = max(0, i - 2), high = min(count - 1, i + 1)
                    if !(low...high).contains(where: { negWords.contains(t[$0]) }) { return true }
                }
            }
            if w == "besoin" {
                let low = max(0, i - 2), high = min(count - 1, i + 1)
                if t.contains(where: { ["ce", "tu", "vous", "que", "lo"].contains($0) }),
                   !(low...high).contains(where: { negWords.contains(t[$0]) }) { return true }
            }
            let wildHindi = ["chaho", "chahe", "chahiye", "chahte", "marzi", "चाहो", "चाहे", "चाहिए", "चाहते", "मर्जी"]
            if wildHindi.contains(w) {
                if t.contains(where: { ["jo", "wo", "jaisa", "jaise", "man", "जो", "जैसा", "जैसे", "मन"].contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    private static func permissionOff(_ t: [String]) -> Bool {
        let modality = forbiddenWords.union(["anything", "everything", "both", "whatever"])
        let questionNext: Set<String> = ["you", "i", "we", "he", "she", "they", "it", "tu", "vous", "je", "du", "ich", "er", "sie", "es", "wir", "ihr", "man", "on"]
        let modalFirst: Set<String> = [
            "can", "could", "may", "might", "peux", "peut", "pouvez", "puis",
            "kannst", "kann", "darfst", "darf", "konnen", "puedes", "puede",
        ]
        for i in t.indices where permissionWords.contains(t[i]) {
            if modalFirst.contains(t[i]), i + 1 < t.count, questionNext.contains(t[i + 1]) { continue }
            for j in t.indices where modality.contains(t[j]) && abs(i - j) <= 8 {
                let low = max(0, min(i, j) - 1), high = min(t.count - 1, max(i, j))
                if (low...high).contains(where: { negWords.contains(t[$0]) }) { continue }
                return true
            }
        }
        for j in t.indices where modality.contains(t[j]) {
            let lowJ = max(0, j - 4), highJ = min(t.count - 1, j + 4)
            guard lowJ <= highJ else { continue }
            for k in lowJ...highJ where stateOkWords.contains(t[k]) {
                let low = max(0, min(j, k) - 1), high = min(t.count - 1, max(j, k) + 1)
                if (low...high).contains(where: { negWords.contains(t[$0]) }) { continue }
                return true
            }
        }
        // "use shortcuts again", "use the keyboard too": using is named, and again or too allows it.
        let allowMarks: Set<String> = ["again", "too", "also", "auch", "aussi", "tambien", "bhi", "भी"]
        let useWords: Set<String> = ["use", "using", "with", "by", "benutze", "benutzen", "nutze", "nutzen", "utilise", "utiliser", "usa", "usar", "utiliza", "chalao", "karo"]
        if t.contains(where: modality.contains), t.contains(where: allowMarks.contains),
           t.contains(where: useWords.contains) {
            return true
        }
        return ifWantOff(t)
    }

    private static func ifWantOff(_ t: [String]) -> Bool {
        let guardWords: Set<String> = ["if", "when", "wenn", "si", "agar", "jab", "जब", "अगर", "यदि"]
        let modality = forbiddenWords
        guard let m = t.firstIndex(where: modality.contains),
              let c = t.firstIndex(where: guardWords.contains),
              let w = t.firstIndex(where: wantWords.contains) else { return false }
        let low = max(0, min(m, min(c, w)) - 2), high = min(t.count - 1, max(m, max(c, w)) + 1)
        if (low...high).contains(where: { negWords.contains(t[$0]) }) { return false }
        return true
    }

    // MARK: Helpers

    private static func hasPhrase(_ t: [String], _ p: [String]) -> Bool {
        guard !p.isEmpty, p.count <= t.count else { return false }
        for start in 0...(t.count - p.count) where Array(t[start..<(start + p.count)]) == p { return true }
        return false
    }
}
