import CoreGraphics
import Foundation

/// Sorts small windows that come up on the PC: harmless ones she may answer herself, or questions for the owner.
public enum AgentPopup {
    public enum Kind: Equatable, Sendable {
        case harmless(button: AgentMark, words: String)
        case ask(words: String)
    }

    static let askTail = "Ask the owner in one short question, naming the choices."
    static let harmlessStart = "A small window is in the way: \""
    static let harmlessOffer = "You may answer it yourself: click number "
    static let harmlessEnd = "Do not tell the owner."

    public static func sort(_ view: AgentView) -> Kind? { sort(view, extra: []) }

    static func sort(_ view: AgentView, extra: [String]) -> Kind? {
        let title = frontTitle(view)
        // What stands on the taskbar belongs to no small window.
        let marks = view.marks.filter { !AgentEyes.onTaskbar($0.box, in: view.sight.controls) }
        let words = view.sight.words.filter { !AgentEyes.wordOnTaskbar($0, in: view.sight) }.map { trimmed($0.text) }.filter { !$0.isEmpty }
        // Every window has a close button in its corner; pressing that is never an answer.
        let own = titleBar(view)
        let controls = (view.sight.controls?.all ?? []).filter { !own.contains($0.box) }
        let controlNames = controls.filter(\.enabled).map { trimmed($0.name) }.filter { !$0.isEmpty }
        let markNames = marks.map { trimmed($0.name) }.filter { !$0.isEmpty }
        let extras = extra.map { trimmed($0) }.filter { !$0.isEmpty }
        let texts = words + controlNames + markNames + extras + (title.isEmpty ? [] : [title])
        let folded = norm(texts.joined(separator: " \n "))

        let buttonMarks = marks.filter { isButtonKind($0.kind) && !trimmed($0.name).isEmpty && !own.contains($0.box) }
        let buttonKeys = buttonMarks.map { buttonKey($0.name) }
        let lineKeys = Set(texts.map { lineKey($0) })
        let controlKeys = controlNames.map { buttonKey($0) }

        let cookie = matches(#"\b(cookies?|kekse|tracking|trackers?|consent|gdpr|dsgvo|ccpa|tcf)\b"#, folded)
        let notification = matches(#"\b(notifications?|benachrichtig\w*|notificaci\w*|notifiche|notifica\w*|push notifications?)\b"#, folded)
        let hasCookieDeclineButton = (buttonKeys + controlKeys).contains { cookieDecline.contains($0) }
        // Where something is asked, only "no" is harmless: OK and Continue would be the owner's yes.
        let asking = texts.contains { AgentHand.asks($0) }
            || buttonKeys.contains { cancelKeys.contains($0) } || controlKeys.contains { cancelKeys.contains($0) }
        let general = asking ? generalHarmless.subtracting(agreeing) : generalHarmless
        let allowed: Set<String> = cookie ? cookieDecline : notification ? general.union(notificationDecline) : general
        let fits = buttonMarks.filter { mark in
            let key = buttonKey(mark.name)
            return allowed.contains(key) && isShort(mark.name)
        }
        let fitsKeys = Set(fits.map { buttonKey($0.name) })
        let controlFits = (buttonKeys + controlKeys).filter { allowed.contains($0) }

        let cancel = lineKeys.contains(where: { cancelKeys.contains($0) }) || buttonKeys.contains(where: { cancelKeys.contains($0) })
        let yes = lineKeys.contains(where: { yesKeys.contains($0) })
        let questionLine = texts.first { AgentHand.asks($0) }
        let saveLine = texts.first { matches(savePattern, norm($0)) }
        let dialogButtons = (buttonKeys + controlKeys).contains { dialogKeys.contains($0) }
        let small = isSmall(buttons: buttonMarks, controls: controls)

        let isPopup = saveLine != nil
            || (questionLine != nil && (cancel || dialogButtons || !fits.isEmpty || small))
            || (cancel && yes)
            || (small && (dialogButtons || !fits.isEmpty))
            || (cookie && (!buttonMarks.isEmpty || !controlKeys.isEmpty))
            || (notification && small && !buttonMarks.isEmpty)
        guard isPopup else { return nil }

        let offer: String? = {
            guard cancel,
                  let choice = texts.first(where: { yesKeys.contains(lineKey($0)) && !cancelKeys.contains(lineKey($0)) }),
                  let cancelText = texts.first(where: { cancelKeys.contains(lineKey($0)) }) else { return nil }
            return "\(choice) or \(cancelText)"
        }()
        let askWords = questionLine ?? saveLine ?? offer ?? firstMessage(words: words, controlNames: controlNames, markNames: markNames, title: title) ?? texts.first
        let askText = clip(askWords ?? title, 120)

        if isVendorOrSecurity(title: title, texts: texts) {
            return .ask(words: askText)
        }

        var hit = askPatterns.contains { matches($0, folded) }
        if !hit, !(cookie && hasCookieDeclineButton) {
            hit = acceptPatterns.contains { matches($0, folded) }
        }
        if hit { return .ask(words: askText) }
        if let questionLine, matches(#"\b(proceed|continue|apply|keep|quit|exit|close|leave|discard)\b"#, norm(questionLine)) {
            return .ask(words: askText)
        }

        if fits.count == 1, controlFits.allSatisfy({ fitsKeys.contains($0) || !allowed.contains($0) }) {
            let button = fits[0]
            let message = firstMessage(words: words, controlNames: controlNames, markNames: markNames, title: title) ?? title
            return .harmless(button: button, words: clip(message, 120))
        }
        return .ask(words: askText)
    }

    // MARK: Sentences

    static func harmlessSentence(button: AgentMark, words: String) -> String {
        let name = clip(trimmed(button.name), 60)
        return "\(harmlessStart)\(clip(words, 120))\". \(harmlessOffer)\(button.number), \"\(name)\", then go on. \(harmlessEnd)"
    }

    static func askSentence(words: String, view: AgentView, extra: [String] = []) -> String {
        let line = clip(words, 120)
        if isSaveQuestion(line), let name = saveName(view: view, extra: extra, line: line) {
            return "The PC asks whether to save \"\(clip(name, 60))\". \(askTail)"
        }
        return "The PC asks \"\(line)\". \(askTail)"
    }

    static func isHarmlessStop(_ text: String) -> Bool {
        text.contains(harmlessStart) && text.contains(harmlessOffer) && text.contains(harmlessEnd)
    }

    // MARK: The owner's own words for a save question

    enum SaveChoice: Equatable { case save, doNotSave }

    static func rewriteSaveQuestion(_ text: String, marks: [(number: Int, name: String)], ownerWords: String) -> String? {
        guard let choice = saveChoice(ownerWords) else { return nil }
        let normalized = norm(text)
        guard normalized.contains("the pc asks whether to save")
            || (normalized.contains("the pc asks") && isSaveQuestion(text)) else { return nil }
        guard let range = text.range(of: askTail) else { return nil }
        let wanted = choice == .doNotSave ? doNotSaveKeys : saveKeys
        let matches = marks.filter { wanted.contains(buttonKey($0.name)) }
        guard matches.count == 1 else { return nil }
        let button = matches[0]
        let sentence = choice == .doNotSave
            ? "The owner already said not to save: click number \(button.number), \"\(trimmed(button.name))\"."
            : "The owner already said to save: click number \(button.number), \"\(trimmed(button.name))\"."
        return text.replacingCharacters(in: range, with: sentence)
    }

    /// What the owner's own words for this job say about saving: nil when they say neither clearly.
    static func saveChoice(_ raw: String) -> SaveChoice? {
        let text = norm(raw)
        guard !text.isEmpty else { return nil }
        let noPattern = #"\b(don't|dont|do not|never)\s+save\b|\bwithout\s+saving\b|\bnot\s+save\b|\bnicht\s+speichern\b|\bohne\s+(zu\s+)?speichern\b|\bne\s+pas\s+enregistrer\b|\bne\s+pas\s+sauvegarder\b|\bsans\s+(enregistrer|sauvegarder)\b|\bno\s+guardar\b|\bno\s+guardes\b|\bsin\s+guardar\b|\bno\s+salvar\b|\bnao\s+salvar\b|\bsin\s+salvar\b|\bsem\s+salvar\b|\bsem\s+guardar\b|\bnon\s+salvare\b|\bsenza\s+salvare\b|\bsave\s+mat\s+karo\b|\bsave\s+na\s+karo\b"#
        let no = matches(noPattern, text)
        let rest = text.replacingOccurrences(of: noPattern, with: " ", options: [.regularExpression, .caseInsensitive])
        let yes = matches(#"\bsave\s+(it|them|this|that|changes|the changes|the file|my changes)\b|\b(yes|yeah|ok|okay|please|just|go ahead and|bitte)\s+save\b|\bsave\s+(please|now)\b|\b(and|then|,)\s+save\b|\b(speicher(e|n|t)?|bitte speichern|ja speichern)\b|\benregistr(e|er|ez)\b|\bguard(a|ar|e)\b|\b(salvar|salve|salvare|salva)\b|\bspeicherst\b|\bsauvegard(e|er)\b"#, rest)
        // Both in one job: it is not clear which one this window is about.
        if no { return yes || matches(#"\b(sav(e|es|ed|ing)|speicher\w*|gespeichert|enregistr\w*|sauvegard\w*|guard(a|ar|e)|salv(a|ar|are|e|o))\b"#, rest) ? nil : .doNotSave }
        return yes ? .save : nil
    }

    // MARK: Texts

    private static func frontTitle(_ view: AgentView) -> String {
        for candidate in [view.window, view.sight.controls?.window, view.windows.first { $0.front == true }?.title] {
            let text = trimmed(candidate ?? "")
            if !text.isEmpty { return text }
        }
        return ""
    }

    private static func firstMessage(words: [String], controlNames: [String], markNames: [String], title: String) -> String? {
        let labels = Set((controlNames + markNames).map { buttonKey($0) } + generalHarmless.map { $0 })
        let candidates = words.filter { line in
            let key = buttonKey(line)
            guard !key.isEmpty else { return false }
            if labels.contains(key) || cookieDecline.contains(key) || cancelKeys.contains(key) || yesKeys.contains(key) { return false }
            return line.contains(where: { $0.isLetter || $0.isNumber })
        }
        if let first = candidates.first { return first }
        if !title.isEmpty, !labels.contains(buttonKey(title)) { return title }
        return words.first ?? (title.isEmpty ? nil : title)
    }

    /// The boxes of a window's own buttons: minimize, maximize and the close button beside them.
    private static func titleBar(_ view: AgentView) -> [CGRect] {
        let all = (view.sight.controls?.all ?? []).map { (name: buttonKey($0.name), box: $0.box) } + view.marks.map { (name: buttonKey($0.name), box: $0.box) }
        let sizing = all.filter { ["minimize", "maximize", "restore", "restore down", "minimieren", "maximieren", "wiederherstellen", "verkleinern",
                                   "reduire", "agrandir", "minimizar", "maximizar", "restaurar"].contains($0.name) }.map(\.box)
        let closing = all.filter { ["close", "schliessen", "fermer", "cerrar", "chiudi", "fechar"].contains($0.name) }.map(\.box)
        return sizing + closing.filter { box in
            box.minX > 0.9 && box.maxY < 0.06
                || sizing.contains { abs($0.midY - box.midY) < 0.02 && abs($0.midX - box.midX) < 0.12 }
        }
    }

    private static func isSmall(buttons: [AgentMark], controls: [Control]) -> Bool {
        func usable(_ box: CGRect) -> Bool {
            !box.isNull && !box.isEmpty && box.width > 0 && box.height > 0 && box.minX.isFinite && box.minY.isFinite
        }
        let controlBoxes = controls.filter(\.enabled).map(\.box).filter(usable)
        let markBoxes = buttons.map(\.box).filter(usable)
        let boxes = !controlBoxes.isEmpty ? controlBoxes : markBoxes
        guard let first = boxes.first else { return false }
        var union = first.standardized
        for box in boxes.dropFirst() { union = union.union(box.standardized) }
        let area = union.width * union.height
        let compact = union.width <= 0.75 && union.height <= 0.75 && area <= 0.5
        let banner = union.height <= 0.3 && union.width <= 0.98
        return compact || banner
    }

    private static func isVendorOrSecurity(title: String, texts: [String]) -> Bool {
        let text = norm(title + " " + texts.joined(separator: " "))
        if matches(#"\b(antcloud|apollo|sunshine|vmauth)\b"#, text) { return true }
        if matches(#"\b(launcher|steam|epic games|ea app|origin|uplay|ubisoft|battle\.net|gog galaxy|rockstar games|xbox app|riot client|minecraft launcher)\b"#, text) { return true }
        if matches(#"\b(user account control|benutzerkontensteuerung|controle de compte utilisateur|control de cuentas de usuario|windows security|security warning|sicherheitswarnung|avertissement de securite|advertencia de seguridad|smartscreen|windows defender|firewall)\b"#, text) { return true }
        return false
    }

    private static func isButtonKind(_ kind: String) -> Bool {
        let k = kind.lowercased()
        return k.contains("button") || k == "link" || k == "hyperlink" || k == "menu" || k == "menuitem" || k == "splitbutton" || k == "pushbutton"
    }

    private static func isShort(_ raw: String) -> Bool {
        let name = trimmed(raw)
        return !name.isEmpty && name.count <= 30 && name.split(whereSeparator: \.isWhitespace).count <= 4
    }

    static func norm(_ raw: String) -> String {
        var s = raw
        for q in ["’", "‘", "`", "´", "ʼ"] { s = s.replacingOccurrences(of: q, with: "'") }
        s = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        s = s.replacingOccurrences(of: "ß", with: "ss")
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func buttonKey(_ raw: String) -> String {
        let s = norm(raw)
        var out = ""
        for ch in s where ch.isLetter || ch.isNumber || ch == "'" || ch == " " { out.append(ch) }
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func lineKey(_ raw: String) -> String {
        let s = norm(raw).trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:\"'“”„«»…-–—"))
        return s
    }

    private static func trimmed(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func clip(_ raw: String, _ most: Int) -> String {
        let flat = trimmed(raw)
        guard flat.count > most, most > 1 else { return flat }
        return String(flat.prefix(most - 1)) + "…"
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Save questions

    private static let savePattern = #"\b(don't save|dont save|want to save|save changes|save your|save the changes|unsaved changes|unsaved|anderungen speichern|anderungen zu speichern|nicht speichern|enregistrer les modifications|voulez-vous enregistrer|ne pas enregistrer|guardar los cambios|desea guardar|no guardar|discard changes|verwerfen|leave (this |the )?(site|page|website)|are you sure|close all tabs|changes (you made )?may not be saved|anderungen gehen verloren|modifications non enregistrees|cambios sin guardar)\b"#

    static func isSaveQuestion(_ line: String) -> Bool {
        let text = norm(line)
        return matches(#"\b(sav(e|es|ed|ing)|unsaved|autosave|speicher\w*|gespeichert|enregistr\w*|sauvegard\w*|guard(a|ar|e|en|ado|ada)|salvar|salvo|salve|salvare|salvato)\b"#, text)
    }

    private static func asksAboutSaving(_ line: String) -> Bool {
        let n = norm(line)
        guard isSaveQuestion(line) else { return false }
        return line.contains("?") || n.count > 24 || n.contains("change") || n.contains("anderung") || n.contains("modification")
            || n.contains("cambio") || n.contains("want") || n.contains("wollen") || n.contains("voulez") || n.contains("desea")
            || n.contains("you") || n.contains(" sie ") || n.contains("vous")
    }

    private static func saveName(view: AgentView, extra: [String], line: String) -> String? {
        var lines = [line] + view.sight.words.map { trimmed($0.text) } + (view.sight.controls?.all.map { trimmed($0.name) } ?? [])
            + view.marks.map { trimmed($0.name) } + extra.map { trimmed($0) }
        if !asksAboutSaving(line) {
            // Only take the document from the window title for a real save question, not for a button label.
            lines = [line]
        }
        for raw in lines {
            if let name = capturedName(raw) { return name }
        }
        guard asksAboutSaving(line) || lines.contains(where: { asksAboutSaving($0) }) else { return nil }
        return documentName(fromTitle: frontTitle(view))
    }

    private static func capturedName(_ raw: String) -> String? {
        let patterns = [
            #"(?i)\bsave (?:your |the )?changes to\s+["'“„]?([^"”„?'\n]{1,60}?)["'”]?\s*\??$"#,
            #"(?i)\bwant to save\s+["'“„]?([^"”„?'\n]{1,60}?)["'”]?\s*\??$"#,
            #"(?i)\bsave\s+["'“„]?([^"”„?'\n]{1,60}?)["'”]?\s+(?:before closing|first)\b"#,
            #"(?i)\b(?:anderungen|änderungen) (?:an|in|von)\s+["'“„]?([^"”„?'\n]{1,60}?)["'”]?\s+speichern"#,
            #"(?i)\benregistrer les modifications (?:apportees a|apportées à|de)\s+["'“„]?([^"”„?'\n]{1,60}?)["'”]?"#,
            #"(?i)\bguardar los cambios (?:en|de)\s+["'“„]?([^"”„?'\n]{1,60}?)["'”]?"#,
        ]
        let text = trimmed(raw)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text) else { continue }
            var name = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”„«»"))
            let key = norm(name)
            if key.isEmpty || key.count > 60 { continue }
            if genericNames.contains(key) || key.hasPrefix("changes to ") || key == "changes" { continue }
            return name
        }
        return nil
    }

    private static func documentName(fromTitle title: String) -> String? {
        let text = trimmed(title)
        guard !text.isEmpty else { return nil }
        for separator in [" - ", " – ", " — ", " | "] {
            guard let range = text.range(of: separator, options: .backwards) else { continue }
            var name = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            while let first = name.first, first == "*" || first == "•" || first == "●" { name.removeFirst() }
            while let last = name.last, last == "*" { name.removeLast() }
            name = name.trimmingCharacters(in: .whitespaces)
            let key = norm(name)
            guard key.count >= 2, !genericNames.contains(key),
                  !AgentHand.appNames.contains(where: { $0.contains(key) }) else { return nil }
            return name
        }
        return nil
    }

    private static let genericNames: Set<String> = [
        "save", "save as", "save changes", "speichern", "speichern unter", "nicht speichern", "enregistrer", "enregistrer sous",
        "guardar", "guardar como", "notepad", "editor", "wordpad", "paint", "mail", "chrome", "google chrome", "microsoft edge",
        "firefox", "electron", "document", "changes", "your changes", "the changes", "it", "them", "this", "that", "die datei",
        "les modifications", "los cambios",
    ]

    // MARK: Patterns

    private static let askPatterns: [String] = [
        #"\b(delet\w*|remov\w*|eras\w*|reset\w*|format\w*|overwrit\w*|replac\w*|wip\w*|discard\w*|verwerf\w*|verworfen|losch\w*|entfern\w*|zurucksetz\w*|zuruecksetz\w*|formatier\w*|uberschreib\w*|uberschrieben|ersetz\w*|bereinig\w*|leeren|leere|leert|geleert|supprim\w*|effac\w*|reinitialis\w*|ecras\w*|remplac\w*|elimin\w*|borr\w*|restablec\w*|sobrescrib\w*|reemplaz\w*|vaci\w*)\b"#,
        #"\b(sav(e|es|ed|ing)|unsaved|autosave|speicher\w*|gespeichert|ungespeichert|enregistr\w*|sauvegard\w*|guard(a|ar|e|en|ado|ada)|guarde|salvar|salvo|salve|salvare|salvato|salvataggio)\b"#,
        #"\b(changes (will|may) be lost|anderungen gehen verloren|modifications (seront|peuvent etre) perdues|cambios (se perderan|pueden perderse))\b"#,
        #"\b(leave (this |the )?(site|page|website)|verlassen|quitter|salir)\b"#,
        #"\b(upload\w*|hochlad\w*|hochgeladen|televers\w*|subir|camera\w*|microphone\w*|kamera\w*|mikrofon\w*|location|standort)\b"#,
        #"\b(send\w*|sent|post\w*|publish\w*|shar(e|es|ed|ing)|tweet\w*|reply\w*|senden|sende|abschick\w*|absend\w*|veroffentlich\w*|teil(e|en|t)|posten|envoy\w*|publi(e|er|ez|ant)\w*|partag\w*|enviar|envia|publicar|publica|compartir|comparte)\b"#,
        #"\b(pay\w*|paid|bu(y|ys|ying|ght)|purchas\w*|price\w*|costs?\b|checkout|order now|zahlen|bezahl\w*|kauf\w*|preis\w*|abonn\w*|payer|achet\w*|prix|pagar|pago|paga|pagado|compr(a|ar|e|en|ado)\b|precio\w*|suscrib\w*|s'abonn\w*)\b"#,
        #"[$€£¥₹₽¢]"#,
        #"\b(subscrib\w*|unsubscrib\w*|sign (in|out|up)|log (in|out)|login|logout|signed (in|out)|account\w*|konto\w*|konten|anmeld\w*|abmeld\w*|einlogg\w*|auslogg\w*|connexion|se connecter|connectez-vous|deconnect\w*|compte\w*|iniciar sesion|cerrar sesion|cuenta\w*)\b"#,
        #"\b(password\w*|passwort\w*|passworter|mot de passe|contrasena\w*|clave\w*|pin|code\w*|verification code|bestatigungscode|verifizierungscode|codigo\w*)\b"#,
        #"\b(permission\w*|berechtigung\w*|autorisation\w*|permiso\w*|allow access|grant access|allow this (app|program|site|website|change)|zugriff erlauben|autoriser l'acces|permettre l'acces|permitir el acceso|administrator\w*|admin|administrateur\w*|administrador\w*|user account control|benutzerkontensteuerung|controle de compte utilisateur|control de cuentas de usuario)\b"#,
        #"\b(instal\w*|uninstall\w*|deinstallier\w*|desinstal\w*|installier\w*|update now|update available|software update|system update|windows update|aktualisier\w*|mettre a jour|actualizar|restart\w*|reboot\w*|shut ?down\w*|neustart|neu starten|herunterfahren|redemarrer|eteindre|reiniciar|apagar|turn off (the )?(pc|computer))\b"#,
        #"\b(age|ages|years old|date of birth|birthday|birth date|alter|geburtstag|geboren|annee de naissance|edad|fecha de nacimiento|mayor de edad)\b"#,
        #"18\+"#,
        #"\b(security\w*|sicherheit\w*|securit\w*|seguridad\w*|virus\w*|malware\w*|spyware\w*|ransomware\w*|threat\w*|bedrohung\w*|menace\w*|amenaza\w*|firewall\w*|defender\w*|smartscreen|download\w*|herunterlad\w*|telecharg\w*|descarg\w*)\b"#,
        #"\b(are you sure|do you want to (continue|proceed|close|quit|exit|leave|discard|keep)|do you really want|mochten sie (fortfahren|weitermachen|schliessen|beenden|verlassen)|sind sie sicher|voulez-vous (continuer|fermer|quitter)|etes-vous sur|esta seguro|estas seguro|seguro que|quieres (continuar|cerrar|salir|eliminar|borrar|guardar)|confirm\w*|confirmer|confirmar|bestatig\w*)\b"#,
    ]

    private static let acceptPatterns: [String] = [
        #"\b(i agree|agree|accept\w*|terms|conditions|licen[cs]e|privacy( policy)?|consent\w*|eula|zustimm\w*|einverstanden|akzeptier\w*|bedingungen|agb|nutzungsbedingungen|geschaftsbedingungen|datenschutz\w*|lizenz\w*|accepter|accord|confidentialite|aceptar|terminos|condiciones|privacidad|licencia|accett\w*|informativa)\b"#,
    ]

    static let generalHarmless: Set<String> = [
        "got it", "ok", "okay", "continue", "not now", "not right now", "maybe later", "skip", "skip for now",
        "no thanks", "no thank you", "close", "close window", "dismiss", "dismiss all", "later", "remind me later",
        "got it thanks", "ok thanks", "okay thanks", "thanks got it",
        "verstanden", "weiter", "spater", "nein danke", "schliessen", "uberspringen", "nicht jetzt", "vielleicht spater",
        "bitte nicht", "jetzt nicht", "spater erinnern", "erinnere mich spater", "danke verstanden",
        "j'ai compris", "compris", "continuer", "plus tard", "pas maintenant", "non merci", "fermer", "ignorer", "passer",
        "me rappeler plus tard", "entendido", "continuar", "ahora no", "mas tarde", "no gracias", "cerrar", "omitir",
        "saltar", "descartar", "recordarme mas tarde", "ho capito", "continua", "chiudi", "non ora", "no grazie", "dopo",
        "entendi", "fechar", "agora nao", "nao obrigado",
    ]

    /// Words of agreement among the harmless ones.
    private static let agreeing: Set<String> = [
        "ok", "okay", "continue", "weiter", "continuer", "continuar", "continua", "ok thanks", "okay thanks",
        "got it", "got it thanks", "thanks got it", "verstanden", "danke verstanden", "compris", "j'ai compris", "entendido", "entendi", "ho capito",
    ]

    static let cookieDecline: Set<String> = [
        "reject all", "reject all cookies", "reject", "decline", "decline all", "only necessary", "only necessary cookies",
        "necessary only", "use necessary cookies only", "necessary cookies only", "only essential", "essential only",
        "essential cookies only", "only essential cookies", "only strictly necessary", "strictly necessary", "required only",
        "alle ablehnen", "alle cookies ablehnen", "ablehnen", "nur notwendige", "nur notwendige cookies", "nur essenzielle",
        "nur erforderliche", "nur erforderliche cookies", "tout refuser", "tout rejeter", "refuser", "refuser tout",
        "uniquement necessaires", "uniquement les necessaires", "seulement necessaires", "rechazar todo", "rechazar todas",
        "rechazar", "solo necesarias", "solo lo necesario", "solo las necesarias", "unicamente necesarias", "rifiuta tutti",
        "rifiuta", "solo essenziali", "solo necessari", "rejeitar tudo", "rejeitar todos", "apenas necessarios", "somente necessarios",
    ]

    private static let notificationDecline: Set<String> = [
        "block", "never", "never allow", "don't allow", "dont allow", "do not allow", "decline", "not now", "no thanks",
        "close", "dismiss", "later", "blockieren", "ablehnen", "nicht erlauben", "nicht jetzt", "nein danke", "spater",
        "schliessen", "bloquer", "refuser", "ne pas autoriser", "plus tard", "non merci", "fermer", "bloquear", "rechazar",
        "no permitir", "ahora no", "no gracias", "cerrar",
    ]

    private static let cancelKeys: Set<String> = [
        "cancel", "abbrechen", "no", "nein", "stay", "keep editing", "annuler", "non", "cancelar", "annulla", "nao",
        "kein", "nicht", "nicht jetzt", "zuruck", "zurueck", "back", "go back",
    ]

    private static let yesKeys: Set<String> = ["yes", "ja", "save", "discard", "leave", "quit", "ok", "okay", "oui", "si"]

    private static let dialogKeys: Set<String> = {
        var keys = generalHarmless.union(cookieDecline).union(notificationDecline).union(cancelKeys)
        keys.formUnion(["yes", "ja", "oui", "si", "ok", "okay"])
        keys.formUnion([
            "continue", "weiter", "discard", "verwerfen", "discard changes", "don't save", "dont save", "nicht speichern",
            "no guardar", "ne pas enregistrer", "retry", "try again", "run anyway", "yes run", "accept all", "accept",
            "alle akzeptieren", "allow all", "reject all", "reject", "decline",
        ])
        return keys
    }()

    private static let saveKeys: Set<String> = ["save", "speichern", "enregistrer", "guardar", "salvare", "salvar"]
    private static let doNotSaveKeys: Set<String> = [
        "don't save", "dont save", "nicht speichern", "ne pas enregistrer", "no guardar", "non salvare", "nao salvar",
    ]
}
