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
    /// A done and proven point of the list gives this many more acts.
    static let stepsPerPoint = 15
    /// No one request takes more acts than this.
    static let mostSteps = 150

    static func refused(_ head: String) -> String { head + " " + advice }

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
        case .wait, .scroll, .owner: return false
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
        if codePhrases.contains(where: { text.contains($0) }) { return .code }
        if cardPhrases.contains(where: { text.contains($0) }) { return .card }
        return nil
    }

    static func refusal(for secret: Secret) -> String {
        switch secret {
        case .password: return refused(passwordMessage)
        case .code: return refused(codeMessage)
        case .card: return refused(cardMessage)
        }
    }

    private static func words(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }

    private static let codePhrases: [String] = [
        " verification code", " security code", " confirmation code", " confirm code",
        " one time code", " one time password", " one time pin", " otp ",
        " 2fa", " two factor", " two step", " authenticator", " login code", " log in code",
        " sign in code", " sms code", " text code", " text message code", " email code",
        " recovery code", " backup code", " passcode", " access code",
        " verification pin", " security pin", " code sent", " sent you a code", " sent a code",
        " we sent you a code", " verification number", " bestatigungscode", " sicherheitscode",
        " einmalcode", " einmal code", " verifizierungscode", " zugangscode",
    ]
    private static let cardPhrases: [String] = [
        " card number", " credit card", " debit card", " cardholder", " card holder",
        " name on card", " card expiry", " card expiration", " cvv", " cvc",
        " kreditkarte", " kartennummer", " prufziffer",
    ]

    // MARK: Captcha

    /// Read text or a name that shows a captcha is on the page.
    static func isCaptchaText(_ raw: String) -> Bool {
        var text = raw
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "`", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, !isCaptchaNotice(text) else { return false }
        return text.range(of: captchaPattern, options: .regularExpression) != nil
    }

    /// The small print "protected by reCAPTCHA" under many forms asks nothing of anybody.
    private static func isCaptchaNotice(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("protected by") || t.contains("geschutzt") || t.contains("geschützt")
    }

    private static let captchaPattern = #"captcha|not a robot|not a human|are you (?:a )?robot|verify (?:that )?you(?:'re| are) (?:a )?human|confirm (?:that )?you(?:'re| are) (?:a )?human|prove (?:that )?you(?:'re| are) (?:a )?human|are you (?:a )?human|human verification|robot check|slide to verify|drag to verify|hold to verify|verify to continue|checking your browser|eres humano|vous etes humain|kein roboter|bist du (?:ein )?mensch|sind sie (?:ein )?mensch|no soy un robot|je ne suis pas un robot|non sono un robot|nao sou um robo"#

    /// Every place on the screen that shows a captcha, in 0...1 of the picture.
    static func captchaBoxes(in view: AgentView) -> [CGRect] {
        var boxes: [CGRect] = []
        for mark in view.marks where isCaptchaText(mark.name) { boxes.append(mark.box) }
        if let list = view.sight.controls {
            for control in list.all where isCaptchaText(control.name) { boxes.append(control.box) }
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
            if isCaptchaText(text) { boxes.append(box) }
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
                if isCaptchaText(text) { boxes.append(box) }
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
        guard !targets.isEmpty else { return nil }
        let boxes = captchaBoxes(in: view)
        guard targets.contains(where: { isCaptchaPart($0, in: view, boxes: boxes) }) else { return nil }
        return refused(captchaMessage)
    }
}
