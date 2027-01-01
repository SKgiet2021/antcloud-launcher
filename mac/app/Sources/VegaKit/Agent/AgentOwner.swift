import CoreGraphics
import Foundation

/// The owner's turn: she waits while the owner does what only they can do, like type a password or solve a captcha.
enum AgentOwner {
    /// The answer to do owner, at once, so that the voice can speak to the owner.
    static let line = "Tell the owner this and wait."
    /// Told once through the reminder path when the screen changed while the owner worked.
    static let changedLine = "The screen changed while the owner worked. Look: if it is done, go on with the list; if not, use owner again."
    /// The one honest sentence the job ends with after five minutes.
    static let timeUpSay = "I waited five minutes for you, but the job is not finished, so I stopped."
    /// Added to every refusal about something only the owner can do.
    static let advice = "Use act with do owner (do=owner) and tell the owner what to do."
    static let passwordMessage = "Passwords are for the owner to type."
    static let codeMessage = "Codes for signing in are for the owner to type."
    static let cardMessage = "Card details are for the owner to type."
    static let captchaMessage = "A captcha is for the owner to solve."
    static let captchaKeysMessage = "A captcha is for the owner to solve. For another field or button, use its box number."
    /// A done and proven point of the list gives this many more acts.
    static let stepsPerPoint = 15
    /// No one request takes more acts than this.
    static let mostSteps = 150

    static func refused(_ head: String) -> String { head + " " + advice }

    static func message(for secret: Secret) -> String {
        switch secret {
        case .password: return passwordMessage
        case .code: return codeMessage
        case .card: return cardMessage
        }
    }

    /// Says to type in another field by its box number, when the focus is not known.
    static let otherFieldAdvice = "To type somewhere else, use the box number of another field."

    static func otherFieldMessage(_ secret: Secret?) -> String {
        (secret.map(message(for:)) ?? passwordMessage) + " " + otherFieldAdvice
    }

    /// Adds the owner advice to a refusal that says a password box, a captcha or a code is in the way.
    static func adviceIfNeeded(_ text: String) -> String {
        let lower = text.lowercased()
        guard !lower.contains("do owner") else { return text }
        let aboutOwnerOnly = lower.contains("password") || lower.contains("passwort")
            || lower.contains("captcha") || lower.contains("robot") || lower.contains("human")
            || lower.contains("code") || lower.contains("card number") || lower.contains("card details")
            || lower.contains("only the owner") || lower.contains("for the owner to")
        let refusal = lower.contains("for the owner to") || lower.contains("only the owner")
            || lower.contains("ask the owner") || lower.contains("owner to solve")
        guard aboutOwnerOnly, refusal else { return text }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? text : clean + " " + advice
    }

    /// Whether this act counts against the step limit. Looks, waits, scrolls and the owner's turn do not.
    static func counts(_ act: AgentDo) -> Bool {
        switch act {
        case .wait, .scroll, .owner, .lookClose: return false
        default: return true
        }
    }

    /// The front window or its content changed clearly.
    static func changed(_ old: AgentView, _ new: AgentView) -> Bool {
        if AgentHand.front(old) != AgentHand.front(new) { return true }
        return AgentEyes.changed(old, new)
    }

    // MARK: Secrets only the owner types

    enum Secret: Sendable { case password, code, card }

    /// What kind of secret field this kind and name are, by the words Windows and the page use.
    static func secret(_ kind: String, _ name: String) -> Secret? {
        let k = kind.lowercased(), n = name.lowercased()
        if k.contains("password") || k.contains("passwort") || n.contains("password") || n.contains("passwort") {
            return .password
        }
        let text = " " + words(k + " " + n) + " "
        if passwordPhrases.contains(where: { text.contains($0) }) { return .password }
        if codePhrases.contains(where: { text.contains($0) }) { return .code }
        if cardPhrases.contains(where: { text.contains($0) }) { return .card }
        return nil
    }

    static func refusal(for secret: Secret) -> String { refused(message(for: secret)) }

    private static func words(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }

    private static let passwordPhrases: [String] = [
        " mot de passe", " contrasena", " senha ", " palavra passe",
    ]
    private static let codePhrases: [String] = [
        " verification code", " security code", " confirmation code", " confirm code",
        " one time code", " one time password", " one time pin", " otp ",
        " 2fa", " two factor", " two step", " authenticator", " login code", " log in code",
        " sign in code", " sms code", " text code", " text message code", " email code",
        " recovery code", " backup code", " passcode", " access code",
        " verification pin", " security pin", " code sent", " sent you a code", " sent a code",
        " we sent you a code", " verification number", " bestatigungscode", " sicherheitscode",
        " einmalcode", " einmal code", " verifizierungscode", " zugangscode",
        " code de verification", " code de securite", " code de confirmation", " code d acces",
        " codigo de verificac", " codigo de seguridad", " codigo de seguranca", " codigo de confirmac", " codigo de acces",
        " codice di verifica", " codice di sicurezza", " codice di conferma", " codice di accesso",
    ]
    private static let cardPhrases: [String] = [
        " card number", " credit card", " debit card", " cardholder", " card holder",
        " name on card", " card expiry", " card expiration", " cvv", " cvc",
        " card pin", " credit card pin", " debit card pin", " debit pin", " atm pin", " atm card pin",
        " bank pin", " upi pin",
        " kreditkarte", " kartennummer", " prufziffer",
        " numero de carte", " numero de la carte", " carte bancaire", " carte de credit", " carte de debit",
        " numero de tarjeta", " numero de la tarjeta", " tarjeta de credito", " tarjeta de debito",
        " numero do cartao", " cartao de credito", " cartao de debito",
        " numero di carta", " numero della carta", " carta di credito", " carta di debito",
    ]

    // MARK: Captcha

    /// Read text or a name that shows a captcha is on the page.
    static func isCaptchaText(_ raw: String) -> Bool {
        let text = normalizedCaptcha(raw)
        guard !text.isEmpty, !isCaptchaNotice(text) else { return false }
        return text.range(of: captchaPattern, options: .regularExpression) != nil
    }

    private static func normalizedCaptcha(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "`", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text
    }

    /// The small print "protected by reCAPTCHA" under many forms asks nothing of anybody.
    private static func isCaptchaNotice(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("protected by") || t.contains("geschutzt") || t.contains("geschützt")
    }

    private static let captchaPattern = #"captcha|not a robot|not a human|are you (?:a )?robot|verify (?:that )?you(?:'re| are) (?:a )?human|confirm (?:that )?you(?:'re| are) (?:a )?human|prove (?:that )?you(?:'re| are) (?:a )?human|are you (?:a )?human|human verification|robot check|slide to verify|drag to verify|hold to verify|verify to continue|checking your browser|eres humano|vous etes humain|kein roboter|bist du (?:ein )?mensch|sind sie (?:ein )?mensch|no soy un robot|je ne suis pas un robot|non sono un robot|nao sou um robo"#

    /// A captcha that waits for an answer, not a heading or a mention of one.
    /// Typing words such as "text" or "characters" is only a captcha with a real sign: what the owner sees,
    /// shown above or below, or in a picture.
    private static let captchaChallenge = [
        #"^\W*(?:captcha|recaptcha)\W*$|not a robot|not a human|are you (?:a )?robot|verify (?:that )?you(?:'re| are) (?:a )?human|confirm (?:that )?you(?:'re| are) (?:a )?human|prove (?:that )?you(?:'re| are) (?:a )?human|are you (?:a )?human|human verification|robot check|slide to verify|drag to verify|hold to verify|verify to continue|checking your browser|eres humano|vous etes humain|kein roboter|bist du (?:ein )?mensch|sind sie (?:ein )?mensch|no soy un robot|je ne suis pas un robot|non sono un robot|nao sou um robo"#,
        #"(?:enter|type|input|write|copy|retype|re-enter)\s+(?:the\s+|these\s+|those\s+|following\s+)*(?:(?:security|captcha|recaptcha)\s+(?:characters?|chars?|letters?|numbers?|words?|text|captchas?)|(?:characters?|chars?|letters?)(?:\s+(?:you\s+see|(?:as\s+)?shown(?:\s+(?:above|below))?|displayed|above|below|in\s+the\s+(?:image|picture|photo)|from\s+the\s+(?:image|picture|photo))|(?:\s+\w+){0,3}?\s+(?:you\s+see|(?:as\s+)?shown|in\s+the\s+(?:image|picture|photo)))|(?:numbers?|words?|text)(?:\s+(?:you\s+see|(?:as\s+)?shown(?:\s+(?:above|below))?|displayed|in\s+the\s+(?:image|picture|photo)|from\s+the\s+(?:image|picture|photo))|(?:\s+\w+){0,3}?\s+(?:you\s+see|(?:as\s+)?shown|in\s+the\s+(?:image|picture|photo)))|captchas?)"#,
        #"(?:enter|type|input)\s+(?:the\s+)?(?:captcha|recaptcha)|captcha (?:code|characters|letters|text|verification)"#,
        #"(?:escribe|ingresa|introduce|teclea|digita)\s+(?:el\s+|la\s+|los\s+|las\s+|siguientes\s+)*(?:(?:de\s+)?seguridad\s+(?:caracteres|letras|numeros|palabras|texto)|captcha\s+(?:caracteres|letras|numeros|texto)|(?:caracteres|letras)(?:\s+(?:que\s+(?:ves|se\s+ven)|mostrad[oa]s?|(?:de\s+)?arriba|(?:de\s+)?abajo|en\s+la\s+(?:imagen|foto|figura)|de\s+la\s+(?:imagen|foto|figura))|(?:\s+\w+){0,3}?\s+(?:que\s+ves|que\s+se\s+ven|mostrad[oa]s?|en\s+la\s+(?:imagen|foto|figura)))|(?:numeros|palabras|texto)(?:\s+(?:que\s+(?:ves|se\s+ven)|mostrad[oa]s?|en\s+la\s+(?:imagen|foto|figura)|de\s+la\s+(?:imagen|foto|figura))|(?:\s+\w+){0,3}?\s+(?:que\s+ves|que\s+se\s+ven|mostrad[oa]s?|en\s+la\s+(?:imagen|foto|figura))))"#,
        #"(?:saisissez|entrez|tapez|recopiez)\s+(?:les\s+|le\s+|la\s+|ces\s+|suivants\s+)*(?:(?:de\s+)?securite\s+(?:caracteres|lettres|chiffres|mots|texte)|captcha\s+(?:caracteres|lettres|chiffres|texte)|(?:caracteres|lettres)(?:\s+(?:que\s+(?:vous\s+voyez|tu\s+vois)|affiche[e]?s?|ci-dessus|ci-dessous|dans\s+l'image|sur\s+l'image|de\s+l'image|dans\s+la\s+(?:image|photo|figure))|(?:\s+\w+){0,3}?\s+(?:que\s+(?:vous\s+voyez|tu\s+vois)|affiche[e]?s?|dans\s+l'image|sur\s+l'image))|(?:chiffres|mots|texte)(?:\s+(?:que\s+(?:vous\s+voyez|tu\s+vois)|affiche[e]?s?|dans\s+l'image|sur\s+l'image|de\s+l'image|dans\s+la\s+(?:image|photo|figure))|(?:\s+\w+){0,3}?\s+(?:que\s+(?:vous\s+voyez|tu\s+vois)|affiche[e]?s?|dans\s+l'image|sur\s+l'image)))"#,
        #"(?:digite|digita|insira|insere|escreva)\s+(?:os\s+|as\s+|o\s+|a\s+|seguintes\s+)*(?:(?:de\s+)?seguranca\s+(?:caracteres|letras|numeros|palavras|texto)|captcha\s+(?:caracteres|letras|numeros|texto)|(?:caracteres|letras)(?:\s+(?:que\s+(?:voce\s+ve|ve)|mostrad[oa]s?|acima|abaixo|na\s+(?:imagem|figura|foto)|da\s+(?:imagem|figura|foto))|(?:\s+\w+){0,3}?\s+(?:que\s+(?:voce\s+ve|ve)|mostrad[oa]s?|na\s+(?:imagem|figura|foto)))|(?:numeros|palavras|texto)(?:\s+(?:que\s+(?:voce\s+ve|ve)|mostrad[oa]s?|na\s+(?:imagem|figura|foto)|da\s+(?:imagem|figura|foto))|(?:\s+\w+){0,3}?\s+(?:que\s+(?:voce\s+ve|ve)|mostrad[oa]s?|na\s+(?:imagem|figura|foto))))"#,
        #"(?:digita|inserisci|scrivi|batti)\s+(?:i\s+|le\s+|il\s+|la\s+|gli\s+|seguenti\s+)*(?:(?:di\s+)?sicurezza\s+(?:caratteri|lettere|numeri|parole|testo)|captcha\s+(?:caratteri|lettere|numeri|testo)|(?:caratteri|lettere)(?:\s+(?:che\s+(?:vedi|si\s+vedono)|mostrat[ie]|sopra|sotto|nell'immagine|nella\s+(?:immagine|foto|figura)|dall'immagine)|(?:\s+\w+){0,3}?\s+(?:che\s+vedi|che\s+si\s+vedono|mostrat[ie]|nell'immagine|nella\s+(?:immagine|foto|figura)))|(?:numeri|parole|testo)(?:\s+(?:che\s+vedi|che\s+si\s+vedono|mostrat[ie]|nell'immagine|nella\s+(?:immagine|foto|figura)|dall'immagine)|(?:\s+\w+){0,3}?\s+(?:che\s+vedi|che\s+si\s+vedono|mostrat[ie]|nell'immagine|nella\s+(?:immagine|foto|figura))))"#,
        #"(?:zeichen|buchstaben|ziffern|worter|text)(?:\s+ein)?(?:geben|zugeben|tippen)?[,\s]+(?:die\s+(?:sie\s+)?(?:\w+\s+){0,2}sehen|angezeigt|oben|unten|im\s+bild|auf\s+dem\s+bild|aus\s+dem\s+bild)|(?:geben|tippen)\s+sie\s+(?:bitte\s+)?(?:die\s+)?(?:zeichen|buchstaben|ziffern|worter|text)(?:\s+ein)?[,\s]+(?:die\s+(?:sie\s+)?(?:\w+\s+){0,2}sehen|angezeigt|oben|unten|im\s+bild|auf\s+dem\s+bild|aus\s+dem\s+bild)|(?:zeichen|buchstaben|ziffern)\s+(?:oben|unten|im\s+bild)\s+(?:ein\s*)?(?:geben|tippen)|(?:sicherheits|captcha|recaptcha)[\s-]*(?:zeichen|buchstaben|ziffern|code|text)"#,
        #"कैप्चा\s*(?:दर्ज|टाइप)|(?:अक्षरों?|अक्षर)\s*(?:दर्ज|टाइप)[^.]{0,30}(?:जो\s+(?:आप\s+)?देखते|दिखाए|ऊपर|नीचे|तस्वीर|चित्र|सुरक्षा)|(?:सुरक्षा|तस्वीर|चित्र)\s*(?:के\s*)?(?:अक्षरों?|अक्षर)"#,
    ].joined(separator: "|")

    /// Whether given text waits for a captcha answer (a challenge sentence or label, never a heading or mention).
    static func isCaptchaPrompt(_ raw: String) -> Bool {
        let text = normalizedCaptcha(raw)
        guard !text.isEmpty, !isCaptchaNotice(text) else { return false }
        return text.range(of: captchaChallenge, options: .regularExpression) != nil
    }

    private static func isCaptchaHeading(_ text: String) -> Bool {
        if text.contains("?") { return true }
        return text.range(of: #"^(what|what's|whats|how|why|who|where|when|about|is|are|do|does|can|should|could|would|which)\b"#, options: .regularExpression) != nil
    }

    /// A field, tick box, button or frame whose own name says captcha or "not a robot".
    private static func isCaptchaControlName(_ raw: String) -> Bool {
        let text = normalizedCaptcha(raw)
        guard !text.isEmpty, !isCaptchaNotice(text) else { return false }
        if text.range(of: captchaChallenge, options: .regularExpression) != nil { return true }
        guard !isCaptchaHeading(text) else { return false }
        return text.range(of: #"captcha|not a robot|kein roboter|no soy un robot|je ne suis pas un robot|non sono un robot|nao sou um robo"#, options: .regularExpression) != nil
    }

    private static func captchaControlKind(_ kind: String) -> Bool {
        let k = kind.lowercased().filter(\.isLetter)
        return ["edit", "field", "textbox", "combobox", "document", "checkbox", "check", "tick", "button", "frame", "radio"].contains { k.contains($0) }
    }

    /// Every place on the screen that shows a captcha, in 0...1 of the picture.
    static func captchaBoxes(in view: AgentView) -> [CGRect] {
        captchaBoxes(in: view,
                     markMatches: { isCaptchaText($0.name) },
                     controlMatches: { isCaptchaText($0.name) },
                     textMatches: { isCaptchaText($0) })
    }

    /// The places that hold a captcha waiting for the owner's answer, for keys that would answer it.
    private static func waitingCaptchaBoxes(in view: AgentView) -> [CGRect] {
        captchaBoxes(in: view,
                     markMatches: { mark in
                         isCaptchaPrompt(mark.name) || (captchaControlKind(mark.kind) && isCaptchaControlName(mark.name))
                     },
                     controlMatches: { control in captchaControlKind(control.kind) && isCaptchaControlName(control.name) },
                     textMatches: { isCaptchaPrompt($0) })
    }

    private static func captchaBoxes(in view: AgentView, markMatches: (AgentMark) -> Bool, controlMatches: (Control) -> Bool, textMatches: (String) -> Bool) -> [CGRect] {
        var boxes: [CGRect] = []
        for mark in view.marks where markMatches(mark) { boxes.append(mark.box) }
        if let list = view.sight.controls {
            for control in list.all where controlMatches(control) { boxes.append(control.box) }
        }
        let w = view.sight.size.width, h = view.sight.size.height
        guard w > 0, h > 0 else { return boxes }
        struct Piece { let text: String; let box: CGRect }
        let pieces: [Piece] = view.sight.words.compactMap { word in
            let b = word.box.standardized
            let norm = CGRect(x: b.minX / w, y: b.minY / h, width: b.width / w, height: b.height / h)
            guard !norm.isNull, !norm.isEmpty, norm.width > 0, norm.height > 0 else { return nil }
            return Piece(text: word.text, box: norm)
        }
        let notices = pieces.filter { isCaptchaNotice($0.text) || $0.text.lowercased() == "protected" }.map(\.box)
        for i in pieces.indices {
            // The rest of such a line, read as words of its own.
            if notices.contains(where: { abs($0.midY - pieces[i].box.midY) <= 0.6 * max($0.height, pieces[i].box.height)
                && pieces[i].box.minX >= $0.minX - 0.01 && pieces[i].box.minX - $0.maxX <= 0.12 }) { continue }
            var text = pieces[i].text
            var box = pieces[i].box
            if textMatches(text) { boxes.append(box) }
            var taken: Set<Int> = [i]
            var rowMinY = box.minY, rowMaxY = box.maxY, right = box.maxX
            for _ in 0..<8 {
                var next: (index: Int, gap: CGFloat)?
                for j in pieces.indices where !taken.contains(j) {
                    let p = pieces[j].box
                    let overlap = min(rowMaxY, p.maxY) - max(rowMinY, p.minY)
                    let shorter = min(rowMaxY - rowMinY, p.height)
                    guard shorter > 0, overlap >= 0.5 * shorter else { continue }
                    let gap = p.minX - right
                    guard gap >= -0.01, gap <= 0.06 else { continue }
                    if next == nil || gap < next!.gap { next = (j, gap) }
                }
                guard let hit = next else { break }
                taken.insert(hit.index)
                let p = pieces[hit.index]
                text += " " + p.text
                box = box.union(p.box)
                rowMaxY = max(rowMaxY, p.box.maxY)
                rowMinY = min(rowMinY, p.box.minY)
                right = max(right, p.box.maxX)
                if textMatches(text) { boxes.append(box) }
            }
        }
        return boxes
    }

    /// Whether a mark is a captcha or lies on the captcha's part of the page.
    static func isCaptchaPart(_ mark: AgentMark, in view: AgentView, boxes: [CGRect]? = nil) -> Bool {
        if isCaptchaText(mark.name) { return true }
        let box = mark.box
        if let list = view.sight.controls {
            for c in list.all where isCaptchaText(c.name) {
                let area = c.box.insetBy(dx: -0.01, dy: -0.01)
                if area.intersects(box) || area.contains(mark.middle) { return true }
            }
        }
        for area in boxes ?? captchaBoxes(in: view) {
            let grown = area.insetBy(dx: -0.015, dy: -0.015)
            if grown.intersects(box) || grown.contains(mark.middle) { return true }
            if AgentEyes.beside(area, box, gap: 0.03) || AgentEyes.beside(box, area, gap: 0.03) { return true }
        }
        return false
    }

    /// A click, drag or slide on a captcha part is left to the owner.
    static func captchaRefusal(for act: AgentDo, marks: [Int: AgentMark], in view: AgentView) -> String? {
        switch act {
        case .press(let keys, _) where keys.key == "enter" || keys.key == "space":
            return waitingCaptchaBoxes(in: view).isEmpty ? nil : refused(captchaKeysMessage)
        case .type(_, nil, _):
            return waitingCaptchaBoxes(in: view).isEmpty ? nil : refused(captchaKeysMessage)
        default:
            break
        }
        let boxes = captchaBoxes(in: view)
        let targets: [AgentMark]
        switch act {
        case .click(let number, _, _), .slide(let number, _):
            targets = marks[number].map { [$0] } ?? []
        case .drag(let from, let to):
            targets = [marks[from], marks[to]].compactMap { $0 }
        case .type(_, let mark, _):
            targets = mark.flatMap { marks[$0] }.map { [$0] } ?? []
        case .fill(_, let mark), .pick(_, let mark), .tick(let mark, _):
            targets = marks[mark].map { [$0] } ?? []
        default:
            return nil
        }
        return captchaTargetRefusal(targets, in: view, boxes: boxes)
    }

    /// A click refusal for a spot named by the quick hand, by the same rule as a click on a marked captcha part.
    static func captchaClickRefusal(at point: CGPoint, name: String, in sight: Sight) -> String? {
        let view = AgentView(jpeg: Data(), marks: [], window: nil, sight: sight)
        let mark = AgentMark(number: 0, kind: "", name: name, box: CGRect(origin: point, size: .zero))
        return captchaTargetRefusal([mark], in: view, boxes: captchaBoxes(in: view))
    }

    private static func captchaTargetRefusal(_ targets: [AgentMark], in view: AgentView, boxes: [CGRect]) -> String? {
        guard !targets.isEmpty,
              targets.contains(where: { isCaptchaPart($0, in: view, boxes: boxes) }) else { return nil }
        return refused(captchaMessage)
    }

    // MARK: Keys into fields only the owner types in

    /// Keys that put text into the field that has the focus, or paste it.
    enum ProtectedKey: Equatable { case printable, space, enter, paste }

    static func protectedKey(_ keys: KeyPress) -> ProtectedKey? {
        if keys.modifiers.isEmpty || keys.modifiers == ["shift"] {
            if keys.key == "space" || keys.key == " " { return .space }
            if keys.key == "enter" { return .enter }
            if keys.key == "plus" || keys.key == "minus" { return .printable }
            if keys.key.count == 1, let c = keys.key.first, c.isASCII, !c.isWhitespace { return .printable }
        }
        if keys.key == "v", keys.modifiers == ["ctrl"] || keys.modifiers == ["ctrl", "shift"] { return .paste }
        if keys.modifiers == ["shift"], keys.key == "insert" { return .paste }
        return nil
    }

    /// Keys that may move the focus away from what was clicked last.
    static func clearsFocus(_ keys: KeyPress) -> Bool {
        if keys.modifiers.contains("alt") || keys.modifiers.contains("win") { return true }
        return keys.key == "tab" || keys.key == "escape" || keys.key == "enter"
    }

    enum SecretFocus { case secret(Secret), other, unknown }

    private static func fieldLike(_ kind: String) -> Bool {
        let k = kind.lowercased()
        return AgentHand.typableKind(k) || k.contains("field") || k.contains("password") || k.contains("passwort")
    }

    /// The kind of secret field on this screen, if there is one.
    static func secretField(in view: AgentView) -> Secret? {
        for control in view.sight.controls?.all ?? [] where AgentHand.typableKind(control.kind) {
            if let secret = secret(control.kind, control.name) { return secret }
        }
        for mark in view.marks where fieldLike(mark.kind) {
            if let secret = secret(mark.kind, mark.name) { return secret }
        }
        return nil
    }

    static func secretField(in sight: Sight) -> Secret? {
        for control in sight.controls?.all ?? [] where AgentHand.typableKind(control.kind) {
            if let secret = secret(control.kind, control.name) { return secret }
        }
        return nil
    }

    /// Where the focus is, from what was clicked. nil when the page has no secret field.
    static func secretFocus(in view: AgentView, clicked: AgentMark?) -> SecretFocus? {
        guard secretField(in: view) != nil else { return nil }
        guard let clicked else { return .unknown }
        let point = clicked.middle
        let controls = view.sight.controls?.all.filter { $0.box.insetBy(dx: -0.01, dy: -0.01).contains(point) } ?? []
        let marks = view.marks.filter { $0.box.insetBy(dx: -0.01, dy: -0.01).contains(point) }
        // A secret field anywhere under the click wins over a small control drawn inside it.
        for control in controls where AgentHand.typableKind(control.kind) {
            if let secret = secret(control.kind, control.name) { return .secret(secret) }
        }
        for mark in marks where fieldLike(mark.kind) {
            if let secret = secret(mark.kind, mark.name) { return .secret(secret) }
        }
        if !controls.isEmpty || !marks.isEmpty { return .other }
        return .unknown
    }

    /// The same from a quick look, which has controls but no marks.
    static func secretFocus(in sight: Sight, clicked: CGPoint?) -> SecretFocus? {
        guard secretField(in: sight) != nil else { return nil }
        guard let clicked else { return .unknown }
        guard let list = sight.controls else { return .unknown }
        let hits = list.all.filter { $0.box.insetBy(dx: -0.01, dy: -0.01).contains(clicked) }
        for control in hits where AgentHand.typableKind(control.kind) {
            if let secret = secret(control.kind, control.name) { return .secret(secret) }
        }
        return hits.isEmpty ? .unknown : .other
    }

    /// Whether these keys may go to the focused field. nil: they may.
    static func keyRefusal(_ keys: KeyPress, in view: AgentView, clicked: AgentMark?) -> String? {
        guard let key = protectedKey(keys) else { return nil }
        guard let focus = secretFocus(in: view, clicked: clicked) else { return nil }
        switch focus {
        case .secret(let secret):
            return refusal(for: secret)
        case .other:
            return nil
        case .unknown:
            guard key == .printable || key == .paste else { return nil }
            return otherFieldMessage(secretField(in: view))
        }
    }

    static func keyRefusalPlain(_ keys: KeyPress, in sight: Sight, clicked: CGPoint?) -> String? {
        guard let key = protectedKey(keys) else { return nil }
        guard let focus = secretFocus(in: sight, clicked: clicked) else { return nil }
        switch focus {
        case .secret(let secret):
            return message(for: secret)
        case .other:
            return nil
        case .unknown:
            guard key == .printable || key == .paste else { return nil }
            return otherFieldMessage(secretField(in: sight))
        }
    }

    static func hasCaptcha(in sight: Sight) -> Bool {
        let view = AgentView(jpeg: Data(), marks: [], window: nil, sight: sight)
        return !waitingCaptchaBoxes(in: view).isEmpty
    }
}
