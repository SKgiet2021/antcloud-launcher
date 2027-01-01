import Foundation

/// One usable thing on the screen as the list showed it: its name, kind and state or value words.
struct AgentScreenThing: Equatable, Sendable {
    let name: String
    let kind: String
    let state: String
    let nameKey: String

    /// An entry of an open list, menu or dropdown is never proof that it was chosen.
    var isOpenEntry: Bool {
        ["menu", "list", "option", "cell"].contains(kind)
    }

    func sameThing(_ other: AgentScreenThing) -> Bool {
        kind == other.kind && nameKey == other.nameKey
    }
}

/// Reads the screen list into things, for quotes that must be new or changed since a failed step.
enum AgentScreenList {
    private static let kinds: Set<String> = [
        "button", "link", "field", "checkbox", "switch", "tab", "menu", "list", "slider", "radio", "text", "image", "icon",
        "cell", "option",
    ]

    static func things(in list: String) -> [AgentScreenThing] {
        var raw: [(kind: String, text: String)] = []
        for rawLine in list.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.components(separatedBy: ", ")
            for (offset, part) in parts.enumerated() {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                let fields = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                if fields.count >= 2, fields[0].allSatisfy(\.isNumber), Int(fields[0]) != nil,
                   kinds.contains(fields[1].lowercased()) {
                    raw.append((fields[1].lowercased(), fields.count >= 3 ? String(fields[2]) : ""))
                } else if offset > 0, !raw.isEmpty {
                    raw[raw.count - 1].text += ", " + trimmed
                }
            }
        }
        return raw.map { thing(kind: $0.kind, text: $0.text) }
    }

    private static func thing(kind: String, text: String) -> AgentScreenThing {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let at = name.range(of: #"\s@\d{1,4},\d{1,4}$"#, options: .regularExpression) {
            name.removeSubrange(at)
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var state: [String] = []
        var again = true
        while again {
            again = false
            for suffix in [" (taskbar)", " (empty)", " (on)", " (off)"] where name.hasSuffix(suffix) {
                if suffix != " (taskbar)" {
                    state.insert(String(suffix.dropFirst(2).dropLast()), at: 0)
                }
                name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                again = true
            }
        }
        return AgentScreenThing(name: name, kind: kind, state: state.joined(separator: ","), nameKey: key(name))
    }

    static func key(_ name: String) -> String {
        words(name).joined(separator: " ")
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    static func contains(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        for start in 0...(haystack.count - needle.count) where Array(haystack[start..<(start + needle.count)]) == needle {
            return true
        }
        return false
    }

    /// The on or off state the point asks for, from its own words.
    static func wantedState(for point: String) -> String? {
        let words = Set(self.words(point))
        let onWords: Set<String> = [
            "enable", "activate", "einschalten", "aktivieren", "encender", "activar", "habilitar", "allumer", "activer",
            "accendere", "attivare", "ligar", "ativar", "on",
        ]
        let offWords: Set<String> = [
            "disable", "deactivate", "ausschalten", "deaktivieren", "apagar", "desactivar", "eteindre", "desactiver",
            "spegnere", "disattivare", "desligar", "off",
        ]
        if !words.isDisjoint(with: offWords) { return "off" }
        if !words.isDisjoint(with: onWords) { return "on" }
        return nil
    }
}

/// Points whose work is only looking at or moving the view of the screen.
enum AgentLookWork {
    private static let singleWords: [String] = [
        // English
        "scroll", "scrolls", "scrolling", "look", "looks", "looking", "check", "checks", "checking", "see", "seeing",
        "read", "reading", "find", "finding", "show", "showing", "tell", "telling", "wait", "waiting", "watch", "watching",
        "verify", "verifying", "compare", "comparing", "review", "reviewing", "describe", "describing", "count", "counting",
        "navigate", "navigating", "browse", "browsing", "inspect", "inspecting", "view", "viewing", "examine", "examining",
        "locate", "locating", "search", "searching", "explore", "exploring",
        // German
        "schauen", "gucken", "ansehen", "anschauen", "sehen", "lesen", "prufen", "uberprufen", "nachsehen", "nachschauen",
        "finden", "suchen", "zeigen", "sagen", "warten", "beobachten", "vergleichen", "beschreiben", "zahlen", "zahlten",
        "scrollen", "blattern", "durchsuchen", "navigieren", "betrachten",
        // Spanish
        "desplazar", "desplazarse", "deslizar", "mirar", "ver", "leer", "comprobar", "revisar", "buscar", "encontrar",
        "mostrar", "decir", "esperar", "observar", "comparar", "describir", "contar", "navegar", "explorar", "recorrer",
        // French
        "defiler", "regarder", "voir", "lire", "verifier", "controler", "trouver", "chercher", "montrer", "dire",
        "attendre", "observer", "comparer", "decrire", "compter", "naviguer", "parcourir",
        // Italian
        "scorrere", "scorrimento", "guardare", "vedere", "leggere", "controllare", "verificare", "trovare", "cercare",
        "mostrare", "dire", "aspettare", "attendere", "osservare", "confrontare", "descrivere", "contare", "navigare",
        "sfogliare",
        // Portuguese
        "rolar", "olhar", "ler", "verificar", "conferir", "procurar", "dizer", "aguardar", "observar", "comparar",
        "descrever", "contar", "navegar", "percorrer",
        // Hindi in Latin letters
        "dekho", "dekhna", "dekh", "dekhein", "dekhiye", "padho", "padhna", "padh", "padhein", "padhiye", "batao",
        "batana", "batayein", "bataiye", "bata", "dikhao", "dikhana", "dikhaiye", "sunao", "sunana", "dhoondo", "dhundna",
        "khojo", "khojna", "ruko", "rukna", "intezaar", "intezar", "samjhao", "samjhana", "tulna", "ginti", "gino", "ginno",
    ]
    private static let phraseTexts: [String] = [
        "go to", "scroll to", "jump to", "move to", "look up", "look for", "find out", "read through",
        "gehe zu", "navigiere zu", "ir a", "ve a", "vaya a", "aller a", "vai a", "ir para", "va para",
        "faire defiler", "scroll karo", "check karo", "padh kar batao",
    ]
    private static let words: Set<String> = Set(singleWords.flatMap { AgentScreenList.words($0) }).subtracting([""])
    private static let phrases: [[String]] = phraseTexts.map { AgentScreenList.words($0) }.filter { !$0.isEmpty }

    static func isLookPoint(_ text: String) -> Bool {
        let tokens = AgentScreenList.words(text)
        guard !tokens.isEmpty else { return false }
        if !Set(tokens).isDisjoint(with: words) { return true }
        for phrase in phrases where AgentScreenList.contains(tokens, phrase) { return true }
        return false
    }
}

/// Remembers the toggles that worked in the open job, so asking the same one again does not undo it.
@MainActor final class AgentToggles {
    private struct Record {
        var step: Int
        let did: String
        var keys: Set<String>
        var warned: Bool
    }

    private struct Candidate {
        let keys: Set<String>
        let label: String
        var often = false
    }

    private var records: [Record] = []
    private var stepCount = 0
    private var typing = false
    private var seenOwner = false
    private var lastOwner: ContinuousClock.Instant?

    private static let allowedKeys: Set<String> = ["f", "f11", "m", "k", "space"]

    func reset() {
        records = []
        stepCount = 0
        typing = false
        seenOwner = false
        lastOwner = nil
    }

    private func syncOwner(_ at: ContinuousClock.Instant?) {
        if !seenOwner {
            seenOwner = true
            lastOwner = at
            return
        }
        if at != lastOwner {
            lastOwner = at
            records = []
            typing = false
            stepCount = 0
        }
    }

    /// A refusal once per toggle and job, when the same toggle that worked is asked for again.
    func refusal(_ actions: [AgentDo], list: String, ownerSpokeAt: ContinuousClock.Instant?) -> String? {
        syncOwner(ownerSpokeAt)
        var names: [Int: String] = [:]
        var kinds: [Int: String] = [:]
        for mark in AgentDesk.marks(in: list) where names[mark.number] == nil {
            names[mark.number] = mark.name
            kinds[mark.number] = mark.kind
        }
        for action in actions {
            guard let candidate = candidate(action, names: names, kinds: kinds) else { continue }
            guard let index = find(candidate) else { continue }
            if records[index].warned { continue }
            // "Like", "Bold" and the like are often wanted again, for another post or another word:
            // only the very same click straight after is a slip.
            if candidate.often, records[index].step != stepCount { continue }
            records[index].warned = true
            records[index].keys.formUnion(candidate.keys)
            return "Not done: you already did this in step \(records[index].step) and it worked. Doing it again would undo it. "
                + "Look at the picture; if it really is off now, call it again."
        }
        return nil
    }

    /// Remembers what worked, and whether she is typing in a text field.
    func afterAct(actions: [AgentDo], names: [Int: String], kinds: [Int: String], worked: Bool, outcome: String,
                  ownerSpokeAt: ContinuousClock.Instant?) {
        syncOwner(ownerSpokeAt)
        stepCount += 1
        // The hand may have only shown a close-up and asked for the point again.
        guard worked, !outcome.hasPrefix("Not clicked yet:") else { return }
        if !actions.allSatisfy(Self.isPlainLook) {
            updateTyping(actions: actions, kinds: kinds)
        }
        let did = Self.clip(outcome)
        for action in actions {
            guard let candidate = candidate(action, names: names, kinds: kinds) else { continue }
            if let index = find(candidate) {
                records[index].keys.formUnion(candidate.keys)
                records[index].step = stepCount
            } else {
                records.append(Record(step: stepCount, did: did, keys: candidate.keys, warned: false))
            }
        }
    }

    private func find(_ candidate: Candidate) -> Int? {
        records.firstIndex { !$0.keys.isDisjoint(with: candidate.keys) }
    }

    private func updateTyping(actions: [AgentDo], kinds: [Int: String]) {
        let hasType = actions.contains { action in
            switch action {
            case .type, .fill: true
            default: false
            }
        }
        let clickedField = actions.contains { action in
            guard case .click(let mark, _, _) = action else { return false }
            return Self.isFieldKind(kinds[mark] ?? "")
        }
        if hasType || clickedField {
            typing = true
            return
        }
        for action in actions {
            switch action {
            case .click(let mark, _, _):
                if !Self.isFieldKind(kinds[mark] ?? "") { typing = false }
            case .tick, .point, .pick, .open, .site, .folder, .show, .close, .slide, .drag, .deleteFile, .renameFile,
                 .moveFile, .sendToMac, .emptyBin, .openBin, .place, .volume, .mute:
                typing = false
            case .press(let keys, _):
                if ["escape", "tab", "enter"].contains(keys.key.lowercased()) { typing = false }
            default:
                break
            }
        }
    }

    private func candidate(_ action: AgentDo, names: [Int: String], kinds: [Int: String]) -> Candidate? {
        switch action {
        case .click(let mark, let double, let right):
            guard !double, !right, let raw = names[mark], !raw.isEmpty else { return nil }
            return markCandidate(raw, kind: (kinds[mark] ?? "").lowercased())
        case .point(let point):
            guard point.action == .click else { return nil }
            return markCandidate(point.target, kind: "button")
        case .tick(let mark, let on):
            guard let raw = names[mark], !raw.isEmpty else { return nil }
            let kind = (kinds[mark] ?? "").lowercased()
            guard kind == "switch" || kind == "checkbox" else { return nil }
            return markCandidate(raw, kind: kind, tickState: on ? "tick on" : "tick off")
        case .press(let keys, _):
            guard keys.modifiers.isEmpty else { return nil }
            return keyCandidate(keys.key)
        default:
            return nil
        }
    }

    private func markCandidate(_ raw: String, kind: String, tickState: String? = nil) -> Candidate? {
        let isSwitch = kind == "switch" || kind == "checkbox"
        guard isSwitch || kind == "button" else { return nil }
        let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !Self.isCounterLabel(label) else { return nil }
        let parts = Self.splitHint(label)
        let tokens = Self.toggleWords(parts.text)
        guard !tokens.isEmpty else { return nil }
        var keys = Set<String>()
        if let family = Self.family(tokens) {
            keys.insert("toggle:" + family)
            if family == "fullscreen" { keys.insert("key:f11") }
            if family == "mute" { keys.insert("key:m") }
            if family == "playpause" { keys.insert("key:k"); keys.insert("key:space") }
        } else if isSwitch {
            keys.insert("toggle:switch:" + tokens.joined(separator: " "))
        } else {
            return nil
        }
        if let tickState { keys.insert("tick:" + tickState + ":" + tokens.joined(separator: " ")) }
        if let hint = parts.hint, Self.allowedKeys.contains(hint) {
            keys.insert("key:" + hint)
        }
        let often: Set<String> = ["like", "follow", "subscribe", "bookmark", "favourite", "bold", "italic", "underline",
                                  "strikethrough", "pin", "lock", "record"]
        return Candidate(keys: keys, label: label, often: !isSwitch && often.contains(Self.family(tokens) ?? ""))
    }

    private func keyCandidate(_ raw: String) -> Candidate? {
        let key = raw.lowercased()
        guard Self.allowedKeys.contains(key) else { return nil }
        if typing, key != "f11" { return nil }
        switch key {
        case "f":
            return Candidate(keys: ["key:f"], label: key)
        case "f11":
            return Candidate(keys: ["toggle:fullscreen", "key:f11"], label: key)
        case "m":
            return Candidate(keys: ["toggle:mute", "key:m"], label: key)
        case "k":
            return Candidate(keys: ["toggle:playpause", "key:k"], label: key)
        case "space":
            return Candidate(keys: ["toggle:playpause", "key:space"], label: key)
        default:
            return nil
        }
    }

    private static func splitHint(_ raw: String) -> (text: String, hint: String?) {
        // "Full screen (f)", and as some pages name it for screen readers: "Full screen keyboard shortcut f".
        guard let range = raw.range(of: #"(?i)\s*(\([A-Za-z0-9+]{1,5}\)|keyboard shortcut [A-Za-z0-9+]{1,5})$"#, options: .regularExpression) else {
            return (raw, nil)
        }
        let hint = (raw[range].split(separator: " ").last.map(String.init) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ()")).lowercased()
        let text = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.isEmpty ? raw : text, hint)
    }

    private static func toggleWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "-" }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
            .filter { !$0.isEmpty }
    }

    private static func normWords(_ list: [String]) -> Set<String> {
        Set(list.flatMap { toggleWords($0) })
    }

    private static func normPhrases(_ list: [String]) -> [[String]] {
        list.map { toggleWords($0) }.filter { !$0.isEmpty }
    }

    private static func hasAny(_ tokens: [String], _ set: Set<String>) -> Bool {
        !set.isDisjoint(with: Set(tokens))
    }

    private static func hasPhrase(_ tokens: [String], _ phrases: [[String]]) -> Bool {
        phrases.contains { AgentScreenList.contains(tokens, $0) }
    }

    private static func remaining(_ tokens: [String], removing words: Set<String>) -> String {
        tokens.filter { !words.contains($0) }.joined(separator: " ")
    }

    private static let muteWords = normWords([
        "mute", "unmute", "muted", "unmuted", "stumm", "stummschalten", "stummschaltung", "lautlos", "silenciar",
        "silencio", "silenciado", "ensordecer", "desmutear",
    ])
    private static let mutePhrases = normPhrases([
        "ton aus", "ton an", "sound on", "sound off", "sound aus", "activar sonido", "desactivar sonido",
        "couper le son", "activer le son", "desativar som", "ativar som",
    ])
    private static let fullscreenWords = normWords([
        "fullscreen", "full-screen", "vollbild", "vollbildmodus", "theatermodus", "theater", "cine",
    ])
    private static let fullscreenPhrases = normPhrases([
        "full screen", "exit full screen", "enter full screen", "theater mode", "pantalla completa",
        "salir de pantalla completa", "modo cine", "plein ecran", "tutto schermo", "tela cheia",
    ])
    private static let playPauseWords = normWords([
        "play", "pause", "paused", "playing", "reproducir", "reproduccion", "pausar", "pausa", "abspielen",
        "wiedergabe", "pausieren", "jouer", "lecture", "lire", "reproduzir", "tocar", "riproduci", "riproduzione",
    ])
    private static let playPausePhrases = normPhrases(["play pause", "pause play", "reproduire pause"])
    private static let showHideWords = normWords([
        "show", "hide", "shown", "hidden", "mostrar", "ocultar", "anzeigen", "ausblenden", "einblenden", "zeigen",
        "verbergen", "afficher", "masquer", "cacher", "mostra", "nascondi", "exibir", "esconder", "dikhao", "chhupao",
    ])
    private static let expandWords = normWords([
        "expand", "collapse", "expanded", "collapsed", "erweitern", "einklappen", "ausklappen", "reduzieren", "expandir",
        "contraer", "ampliar", "plegar", "developper", "plier", "reduire", "espandi", "comprimi", "amplia", "recolher",
        "expandir", "phailao", "sametao",
    ])
    private static let pinWords = normWords([
        "pin", "unpin", "pinned", "anheften", "anpinnen", "fixieren", "fijar", "desfijar", "anclar", "desanclar",
        "epingler", "desepingler", "fissare", "appuntare", "fixar", "desafixar",
    ])
    private static let lockWords = normWords([
        "lock", "unlock", "locked", "unlocked", "sperren", "entsperren", "abschliessen", "abschließen", "aufschliessen",
        "aufschließen", "bloquear", "desbloquear", "verrouiller", "deverrouiller", "blocca", "sblocca", "trancar",
        "destrancar",
    ])
    private static let enableWords = normWords([
        "enable", "disable", "enabled", "disabled", "aktivieren", "deaktivieren", "activar", "desactivar", "habilitar",
        "deshabilitar", "activer", "desactiver", "attivare", "disattivare", "ativar", "desativar",
    ])
    private static let powerWords = normWords([
        "einschalten", "ausschalten", "encender", "apagar", "allumer", "eteindre", "accendere", "spegnere", "ligar",
        "desligar",
    ])
    private static let powerPhrases = normPhrases([
        "turn on", "turn off", "switch on", "switch off", "power on", "power off", "on karo", "off karo",
    ])
    private static let likeWords = normWords(["like", "dislike", "liked", "mag", "gustar", "aimer", "gostar", "curtir"])
    private static let likePhrases = normPhrases([
        "gefällt mir", "gefallt mir", "mag nicht", "me gusta", "no me gusta", "jaime", "mi piace", "pasand",
    ])
    private static let followWords = normWords([
        "follow", "unfollow", "following", "folgen", "entfolgen", "seguir", "siguiendo", "suivre", "seguire",
    ])
    private static let followPhrases = normPhrases([
        "dejar de seguir", "ne plus suivre", "smetti di seguire", "deixar de seguir", "follow karo",
    ])
    private static let subscribeWords = normWords([
        "subscribe", "unsubscribe", "subscribed", "abonnieren", "abbestellen", "deabonnieren", "suscribirse",
        "suscribir", "suscripto", "sabonner", "desabonner", "iscriviti", "disiscriviti", "inscrever",
    ])
    private static let subscribePhrases = normPhrases(["cancelar suscripcion", "cancelar inscricao"])
    private static let bookmarkWords = normWords([
        "bookmark", "bookmarked", "lesezeichen", "merken", "gespeichert", "marcador", "guardar", "marcar", "signet",
        "enregistrer", "segnalibro", "salva",
    ])
    private static let favouriteWords = normWords([
        "favourite", "favorite", "favourited", "favorited", "favorit", "favoriten", "favorito", "favorita", "favoris",
        "preferito",
    ])
    private static let boldWords = normWords(["bold", "fett", "negrita", "gras", "grassetto", "negrito"])
    private static let italicWords = normWords(["italic", "italics", "kursiv", "cursiva", "italique", "corsivo", "italico"])
    private static let underlineWords = normWords([
        "underline", "underlined", "unterstrichen", "unterstreichen", "subrayado", "subrayar", "souligne", "souligner",
        "sottolineato", "sottolinea", "sublinhado", "sublinhar",
    ])
    private static let strikeWords = normWords([
        "strikethrough", "durchgestrichen", "durchstreichen", "tachado", "tachar", "barrer", "barrato", "risca",
    ])
    private static let captionWords = normWords([
        "captions", "caption", "subtitles", "subtitle", "untertitel", "untertitelung", "subtitulos", "subtitulo",
        "leyendas", "sous-titres", "sous-titre", "sottotitoli", "legendas", "legenda",
    ])
    private static let shuffleWords = normWords([
        "shuffle", "shuffled", "zufall", "zufallswiedergabe", "mischen", "aleatorio", "mezclar", "azar", "aleatoire",
        "melanger", "casuale", "mescola", "embaralhar",
    ])
    private static let repeatWords = normWords([
        "repeat", "repeating", "wiederholen", "wiederholung", "repetir", "repeticion", "repeter", "ripeti", "ripetere",
        "repeticao", "loop",
    ])
    private static let recordWords = normWords([
        "record", "recording", "rec", "aufnehmen", "aufnahme", "grabar", "grabacion", "enregistrer", "enregistrement",
        "registra", "registrare", "gravar", "gravacao",
    ])
    private static let themeWords = normWords([
        "dark", "light", "dunkel", "hell", "oscuro", "claro", "sombre", "clair", "scuro", "chiaro", "escuro",
        "dunkelmodus", "hellmodus",
    ])
    private static let themeModeWords = normWords(["mode", "modus", "modo", "theme"])

    private static func family(_ tokens: [String]) -> String? {
        let tokenSet = Set(tokens)
        if hasAny(tokens, muteWords) || hasPhrase(tokens, mutePhrases) { return "mute" }
        if hasAny(tokens, fullscreenWords) || hasPhrase(tokens, fullscreenPhrases) { return "fullscreen" }
        if hasAny(tokens, playPauseWords) || hasPhrase(tokens, playPausePhrases) {
            // "Play Song A" and "Play Song B" are two things; "Play" and "Pause" are one.
            let rest = remaining(tokens, removing: playPauseWords)
            return rest.isEmpty ? "playpause" : "playpause:" + rest
        }
        if hasAny(tokens, pinWords) { return "pin" }
        if hasAny(tokens, lockWords) { return "lock" }
        if hasAny(tokens, likeWords) || hasPhrase(tokens, likePhrases) { return "like" }
        if hasAny(tokens, followWords) || hasPhrase(tokens, followPhrases) { return "follow" }
        if hasAny(tokens, subscribeWords) || hasPhrase(tokens, subscribePhrases) { return "subscribe" }
        if hasAny(tokens, bookmarkWords) { return "bookmark" }
        if hasAny(tokens, favouriteWords) { return "favourite" }
        if hasAny(tokens, boldWords) { return "bold" }
        if hasAny(tokens, italicWords) { return "italic" }
        if hasAny(tokens, underlineWords) { return "underline" }
        if hasAny(tokens, strikeWords) { return "strikethrough" }
        if hasAny(tokens, captionWords) { return "captions" }
        if hasAny(tokens, shuffleWords) { return "shuffle" }
        if hasAny(tokens, repeatWords) { return "repeat" }
        if hasAny(tokens, recordWords) { return "record" }
        if hasAny(tokens, powerWords) || hasPhrase(tokens, powerPhrases) {
            let rest = remaining(tokens, removing: powerWords.union(["turn", "switch", "power", "on", "off"]))
            return rest.isEmpty ? "power" : "power:" + rest
        }
        if tokenSet.contains("dark") || tokenSet.contains("light") || hasAny(tokens, themeWords) {
            let rest = remaining(tokens, removing: themeWords)
            if rest.isEmpty {
                return hasAny(tokens, ["dunkelmodus", "hellmodus"]) ? "theme" : (tokens.count == 1 ? "theme" : nil)
            }
            let restSet = Set(rest.split(separator: " ").map(String.init))
            if !restSet.isDisjoint(with: themeModeWords) {
                let tail = remaining(rest.split(separator: " ").map(String.init), removing: themeModeWords)
                return tail.isEmpty ? "theme" : "theme:" + tail
            }
            return nil
        }
        if let rest = optionalRest(tokens, removing: showHideWords, also: ["show", "hide"]) {
            return rest.isEmpty ? "showhide" : "showhide:" + rest
        }
        if let rest = optionalRest(tokens, removing: expandWords, also: ["expand", "collapse"]) {
            return rest.isEmpty ? "expandcollapse" : "expandcollapse:" + rest
        }
        if let rest = optionalRest(tokens, removing: enableWords, also: ["enable", "disable"]) {
            return rest.isEmpty ? "enabledisable" : "enabledisable:" + rest
        }
        return nil
    }

    private static func optionalRest(_ tokens: [String], removing words: Set<String>, also extra: [String]) -> String? {
        let all = words.union(extra)
        guard hasAny(tokens, all) else { return nil }
        return remaining(tokens, removing: all)
    }

    private static func isFieldKind(_ kind: String) -> Bool {
        let k = kind.lowercased()
        return k.contains("field") || k.contains("edit") || k.contains("combo") || k.contains("textbox")
            || (k.contains("text") && k.contains("box"))
    }

    private static func isPlainLook(_ action: AgentDo) -> Bool {
        switch action {
        case .wait, .scroll, .hover, .lookClose: true
        default: false
        }
    }

    private static func isCounterLabel(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        let arrows: Set<Character> = ["+", "-", "−", "–", ">", "›", "»", "→", "▶"]
        if trimmed.allSatisfy({ arrows.contains($0) }) { return true }
        let words = AgentScreenList.words(trimmed)
        let wordSet = Set(words)
        let counters: Set<String> = [
            "next", "add", "more", "plus", "weiter", "nächste", "naechste", "suivant", "siguiente", "prossimo", "seguinte",
            "hinzufügen", "hinzufuegen", "añadir", "adicionar", "ajouter", "aggiungi",
        ]
        if !wordSet.isDisjoint(with: counters) { return true }
        if wordSet.contains("page"), wordSet.contains("down") || wordSet.contains("up") { return true }
        return false
    }

    private static func clip(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").split(separator: " ").joined(separator: " ")
        return flat.count > 120 ? String(flat.prefix(119)) + "…" : flat
    }
}
