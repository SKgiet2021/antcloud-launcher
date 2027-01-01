import CoreGraphics
import Foundation
import os

/// Rules the model cannot talk its way around. They look at what is about to happen, not at what the model says about it.
public enum Guard {
    public enum Verdict: Equatable, Sendable { case go, ask(String), never(String) }

    /// Whether these words are about paying.
    public static func costsMoney(_ text: String) -> Bool { matches(careful[0].0, text) }

    /// The title of the front window in the newest Guard scene, for SpokenTrust.
    public static var frontTitle: String? { frontLock.withLock { $0 } }
    private static let frontLock = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static func rememberFront(_ title: String?) {
        let clean = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        frontLock.withLock { $0 = clean.isEmpty ? nil : clean }
    }

    /// Words on a button that can cost money, lose something or speak for the person.
    static let careful: [(String, String)] = [
        (#"\b(buy|purchase(?! history\b)|pay|checkout|check out|subscribe|donate|top[- ]?up|recharge(?!\s+(?:(?:the|your|my) )?batter(?:y|ies)\W*$)|add funds|(?:send|transfer) (?:money|funds)|(?:renew|start) (?:your |the |my |a )?(?:subscription|membership)|(?:submit|place|complete|send|make|confirm) (?:your |the |a |an |my |this )?(?:order|payment|purchase)|confirm (?:and )?pay|(?:proceed|continue|go) to (?:payment|pay|checkout|order)(?!\s+(?:history|settings|methods?|details?|status|tracking|options?|preferences)\b)|pay now|buy now|order now|kaufen|bezahlen|comprar|pagar|acheter|payer|acquista)\b"#, "This can cost money."),
        (#"\b(delete|erase|wipe|empty recycle bin|uninstall|remove|reset this pc|factory reset|clear all|discard|don.?t save|overwrite|replace|ersetzen|überschreiben|löschen|verwerfen|nicht speichern|eliminar|borrar|supprimer|elimina|excluir)\b"#, "This can delete something."),
        (#"\b(send|post|publish|share|reply|tweet|submit|senden|enviar|envoyer|invia)\b"#, "This sends something in your name."),
        (#"\b(sign out|log out|sign in|log in|sign up|create account|change password|continue with (?:google|apple|microsoft|facebook|steam|epic)|allow|authorize|grant|i agree|accept)\b"#, "This changes an account or a permission."),
        (#"\b(run anyway|yes, run)\b"#, "Windows warns about this program."),
        (#"\b(shut down|restart|sleep|hibernate)\b"#, "This turns the PC off, and your session with it."),
        (#"\b(install)\b"#, "This installs something."),
    ]
    /// Commands for a terminal or the Run box.
    static let commands = #"\b(rm|del|erase|rd|rmdir|ri|remove-\w+|format|diskpart|shutdown|logoff|restart-computer|stop-computer|taskkill|kill|spps|stop-process|stop-service|set-service|sc(\.exe)?\s+(stop|delete|config)|net\s+(stop|user|localgroup)|reg\s+(add|delete|import)|iex|irm|invoke-\w+|iwr|curl|wget|bitsadmin|certutil|winget|choco|scoop|msiexec|mshta|rundll32|regsvr32|wscript|cscript|schtasks|wmic|powershell|pwsh|cmd|bcdedit|netsh|start-process)\b"#
    /// Counts as well once a page has given orders to the assistant.
    static let wary: [(String, String)] = [
        (#"\b(upload|forward|attach|export|transfer|e-?mail|invite|copy link|get link|sync|back ?up|anyone with the link|make public)\b"#, "This can send something to others."),
        (#"\b(run|execute|launch|open file|download|enable (content|editing|macros)|setup|\S+\.(exe|msi|bat|cmd|ps1|vbs|scr))\b"#, "This can run a program."),
        (#"\b(enable|disable|turn (on|off)|approve|confirm|verify|permissions?|access|trust|connect|link account|sign up|register|password|unlock|public|admin(istrator)?)\b"#, "This can change an account or a permission."),
        (#"\b(withdraw|bid|wire|gift card|pay now|payment)\b"#, "This can cost money."),
        (#"\b(clear|cut|move to|empty|reset)\b"#, "This can delete something."),
    ]
    /// Antcloud's own programs keep the PC reachable. Touching them can end the session for good.
    static let vendor = #"(antcloud|apollo|sunshine|vmauth)"#
    static let ending = #"\b(stop|end|exit|quit|close|kill|disable|uninstall|remove|delete)\b"#
    /// A window that runs whatever is typed into it.
    static let terminal = #"(windows powershell|command prompt|^administrator:|^ps [a-z]:|^[a-z]:\\[^>]*>|type the name of a program, folder|microsoft windows \[)"#
    /// Buttons that say yes to whatever the box asks.
    static let yes = #"^\W*(yes|ok|okay|confirm|continue|proceed|yes,? .{1,20})\W*$"#
    static let no = #"^\W*(cancel|no|not now|go back|keep it|don.?t \w+|abbrechen|nein|nicht jetzt|zurück|zurueck|behalten|nicht \w+)\W*$"#
    static let sure = #"(are you sure|permanently|can.?t be undone|cannot be undone|already exists|do you want to (?:replace|overwrite)|möchten sie .{0,60}ersetzen|bereits (?:eine )?datei)"#
    /// The words of an answer to a box: yes, no, or their German forms.
    private static let answers = #"^\W*(yes|ok|okay|confirm|continue|proceed|ja|weiter|fortfahren|bestätigen|cancel|no|nein|not now|go back|keep it|abbrechen|nicht jetzt|zurück|zurueck|behalten|don.?t \w+|nicht \w+)\W*$"#

    /// What is on the screen, and what was typed since the last Enter.
    public struct Scene: Sendable {
        let words: [Word], size: CGSize, typed: String
        /// The part of it in the field in front: only that can name the file an Open dialog gives away.
        let fieldText: String
        /// The controls of the front window, as the helper on the PC named them.
        let controls: ControlList?
        /// Where Vega's pointer is, 0 to 1 across the picture, when known.
        let pointer: CGPoint?
        /// The window that was in front before the newest look, when known.
        let previousWindow: String?
        /// The title of the window in front now, when the caller knows it better than the controls do.
        let front: String?
        /// The name of the field the words go into, when it is known.
        let field: String?
        /// The owner's own words for this request, as the app heard them from microphone or keyboard. Never the voice model's text.
        let ownerWords: String
        /// What pages have told the assistant to do during this task, this screen included.
        private(set) var trap: Trap
        public init(words: [Word] = [], size: CGSize = .zero, typed: String = "", fieldText: String? = nil, trap: Trap = Trap(), controls: ControlList? = nil, pointer: CGPoint? = nil, previousWindow: String? = nil, ownerWords: String = "", front: String? = nil, field: String? = nil) {
            self.words = words; self.size = size; self.typed = typed; self.fieldText = fieldText ?? typed; self.trap = trap; self.controls = controls; self.pointer = pointer
            self.previousWindow = previousWindow; self.ownerWords = ownerWords; self.front = front; self.field = field
            self.trap.look(at: words)
            let title = (front ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            Guard.rememberFront(title.isEmpty ? controls?.window : title)
        }

        /// The title of the window in front, when it is known.
        var windowTitle: String {
            let found = front?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return found.isEmpty ? (controls?.window ?? "") : found
        }

        /// The texts around a spot. The picture is 1280 wide, a box that asks something rarely more than 800.
        func near(_ p: CGPoint, _ dx: CGFloat, _ dy: CGFloat) -> [String] {
            words.filter { abs($0.box.midX - p.x * size.width) < dx + $0.box.width / 2 && abs($0.box.midY - p.y * size.height) < dy }.map(\.text)
        }

        /// The words directly under a spot, as a click by x and y names them.
        func text(at p: CGPoint) -> String {
            let point = CGPoint(x: p.x * size.width, y: p.y * size.height)
            return words.first { $0.box.insetBy(dx: -8, dy: -8).contains(point) }?.text ?? ""
        }

        /// The names in the front window, if that is an installer. nil for every other window.
        var installer: [String]? {
            guard let controls, controls.all.contains(where: { $0.kind == "button" && !$0.name.isEmpty }),
                  Guard.matches(#"^(exit )?setup\b"#, controls.window),
                  !AgentHand.isBrowser(controls.window) else { return nil }
            return controls.all.map(\.name)
        }

        /// The name Windows gives the control under a click, if it has one.
        func name(at p: CGPoint) -> String {
            controls.flatMap { Controls.under(p, in: $0)?.name }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        /// The words inside the front window: the controls' area, with room around a small box for its question.
        func frontTexts(_ list: ControlList) -> [String] {
            let boxes = list.all.map(\.box).filter { Guard.isUsable($0) }
            guard let first = boxes.first, size.width > 0, size.height > 0 else { return words.map(\.text) }
            var union = first.standardized
            for box in boxes.dropFirst() { union = union.union(box.standardized) }
            let padX = 0.05 + max(0, min(0.24, 0.30 - union.width))
            let padY = 0.05 + max(0, min(0.20, 0.20 - union.height))
            let area = union.insetBy(dx: -padX, dy: -padY).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            return words.filter { word in
                area.contains(CGPoint(x: word.box.midX / size.width, y: word.box.midY / size.height))
            }.map(\.text)
        }

        /// The button-like controls of the front window that Enter could press.
        func answerButtons(_ list: ControlList) -> [String] {
            let plain = list.all.filter { c in
                c.enabled && !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Guard.buttonKind(c.kind)
            }
            let links = list.all.filter { c in
                c.enabled && !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Guard.linkKind(c.kind)
            }
            let names = plain.map(\.name)
            // A link is no answer button on a page; only in a box with real answer buttons.
            let dialog = names.contains { Guard.matches(Guard.answers, $0) }
            return dialog ? names + links.map(\.name) : names
        }
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    private static func risk(in text: String, formatExempt: Bool = false) -> String? {
        if matches(careful[0].0, text) { return careful[0].1 }
        if deleteRisk(in: text, formatExempt: formatExempt) { return careful[1].1 }
        return careful.dropFirst(2).first { matches($0.0, text) }?.1
    }
    /// The gravest risk among these texts: money comes first.
    private static func worst(_ texts: [String], formatExempt: Bool = false) -> String? {
        if texts.contains(where: { matches(careful[0].0, $0) }) { return careful[0].1 }
        if texts.contains(where: { deleteRisk(in: $0, formatExempt: formatExempt) }) { return careful[1].1 }
        return careful.dropFirst(2).first { row in texts.contains { matches(row.0, $0) } }?.1
    }
    private static let hands = "That touches Antcloud's own programs, which keep the PC reachable."
    static let downloadAsk = "This starts a download."

    /// Formatting a disk asks. "Format text", "Format painter", "Date format" and "File format" do not.
    private static let formatToken = #"\b(format|formatieren|formatiere|formatiert|formato|formater|formatear|formattare|formatar|formatta)\b"#
    private static let formatBenignBefore: Set<String> = [
        "date", "time", "file", "text", "number", "numbers", "currency", "locale", "language", "region",
        "source", "code", "data", "font", "style", "styles", "name", "string", "output", "input",
    ]
    private static let formatBenignAfter: Set<String> = [
        "text", "texts", "painter", "painting", "font", "fonts", "paragraph", "paragraphs", "cell", "cells",
        "column", "columns", "row", "rows", "table", "tables", "number", "numbers", "date", "time", "currency",
        "percent", "percentage", "code", "source", "document", "documents", "string", "strings", "file", "files",
        "data", "json", "xml", "html", "markdown", "byte", "bytes", "brush", "style", "styles", "color", "colors",
        "colour", "colours", "shape", "shapes", "chart", "charts", "slide", "slides", "page", "pages", "line", "lines",
        "spacing", "indent", "header", "headers", "footer", "footers", "title", "titles", "label", "labels",
        "message", "messages", "mail", "email", "address", "phone", "panel", "toolbar", "ribbon", "menu", "bar",
        "settings", "options", "option", "dialog", "window", "view",
    ]

    private static func destructiveFormat(_ text: String) -> Bool {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        guard let re = try? NSRegularExpression(pattern: formatToken, options: [.caseInsensitive]) else { return false }
        for match in re.matches(in: folded, range: NSRange(folded.startIndex..., in: folded)) {
            guard let r = Range(match.range, in: folded) else { continue }
            let token = String(folded[r])
            let before = String(folded[..<r.lowerBound]).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last.map(String.init) ?? ""
            let after = String(folded[r.upperBound...]).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? ""
            if token == "format", formatBenignBefore.contains(before) || formatBenignAfter.contains(after) { continue }
            return true
        }
        return false
    }

    private static func deleteRisk(in text: String, formatExempt: Bool = false) -> Bool {
        if matches(careful[1].0, text) { return true }
        return !formatExempt && destructiveFormat(text)
    }

    private static let formatWords: Set<String> = ["format", "formatieren", "formato", "formater", "formatear", "formattare", "formatar", "formatta"]

    private static func normalizedLabel(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func isFormatLabel(_ text: String) -> Bool {
        formatWords.contains(normalizedLabel(text).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static let menuNames: Set<String> = [
        "file", "edit", "view", "help", "insert", "tools", "format", "window", "home", "layout", "review",
        "references", "mailings", "data", "developer", "sheet", "table", "design", "transitions", "animations",
        "slide show", "record", "arrange", "share", "comments", "navigate", "bookmarks", "history", "selection",
        "go", "run", "terminal", "build", "debug", "extensions", "settings", "preferences", "options",
        "datei", "bearbeiten", "ansicht", "hilfe", "einfugen", "einfuegen", "extras", "werkzeuge", "fenster",
        "tabelle", "entwurf", "uberprufen", "uberpruefen", "verweise", "sendungen", "daten", "formeln",
        "entwicklertools", "start", "zeichnen", "einstellungen", "suche", "formatieren", "formato",
        "fichier", "edition", "affichage", "aide", "insertion", "outils", "fenetre", "donnees", "revision",
        "archivo", "edicion", "ver", "ayuda", "insertar", "herramientas", "ventana", "tabla", "diseno", "revisar", "inicio",
        "modifica", "visualizza", "guida", "aiuto", "inserisci", "strumenti", "finestra", "tabella", "dati", "progettazione",
        "avvio", "revisione", "arquivo", "editar", "exibir", "ajuda", "inserir", "ferramentas", "janela", "dados",
    ]

    /// A single click on the Format menu of a menu bar, where File, Edit, View, Help and the like stand beside it.
    private static func isMenuBarFormat(at point: CGPoint, on: String, name: String, in scene: Scene) -> Bool {
        var labels = [on, name]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if labels.isEmpty {
            let line = scene.text(at: point).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { labels.append(line) }
        }
        guard !labels.isEmpty, labels.allSatisfy(isFormatLabel) else { return false }
        let width = max(0, scene.size.width), height = max(0, scene.size.height)
        func norm(_ box: CGRect) -> CGRect {
            guard width > 0, height > 0 else { return box }
            return CGRect(x: box.minX / width, y: box.minY / height, width: box.width / width, height: box.height / height)
        }
        var ref: CGRect?
        if let controls = scene.controls {
            let usable = controls.all.filter { isUsable($0.box) }
            let under = usable.filter { $0.box.contains(point) }
            let named = usable.filter { isFormatLabel($0.name) }
            if let hit = under.first(where: { isFormatLabel($0.name) || $0.kind.lowercased().contains("menu") }) ?? under.first ?? named.first {
                guard hit.kind.lowercased().contains("menu") else { return false }
                ref = hit.box
            }
        }
        if ref == nil {
            let pixel = CGPoint(x: point.x * width, y: point.y * height)
            let formats = scene.words.filter { isFormatLabel($0.text) }
            if let box = (formats.first(where: { $0.box.contains(pixel) }) ?? formats.first)?.box { ref = norm(box) }
        }
        guard let ref else { return false }
        var siblings: Set<String> = []
        func add(_ text: String, _ box: CGRect) {
            let n = normalizedLabel(text)
            guard menuNames.contains(n), !isFormatLabel(text),
                  abs(box.midY - ref.midY) <= max(box.height, ref.height) * 0.8,
                  abs(box.midX - ref.midX) <= 0.6 else { return }
            siblings.insert(n)
        }
        for w in scene.words { add(w.text, norm(w.box)) }
        if siblings.count < 2, let controls = scene.controls {
            for c in controls.all where isUsable(c.box) && c.kind.lowercased().contains("menu") {
                add(c.name, c.box)
            }
        }
        return siblings.count >= 2
    }

    private static func proceedLabel(_ text: String) -> Bool {
        matches(#"^\W*(yes|ok|okay|confirm|continue|proceed|start|begin|format|formatieren|formatear|formater|formato|weiter)\W*$"#, text)
    }

    /// Whether the window in front (or a title-like line at the top) is a disk format window.
    private static func windowAsksFormat(_ scene: Scene) -> Bool {
        if destructiveFormat(scene.windowTitle) { return true }
        for w in scene.words {
            let words = w.text.split(whereSeparator: \.isWhitespace)
            guard words.count >= 2, destructiveFormat(w.text) else { continue }
            let first = normalizedLabel(w.text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? ""
            if formatWords.contains(first) { return true }
        }
        return false
    }

    private static let downloadVerbs: Set<String> = ["download", "herunterladen", "runterladen", "descargar", "telecharger", "scaricare", "baixar"]
    private static let downloadRestWords: Set<String> = [
        "settings", "setting", "options", "option", "preferences", "preference", "manager", "folder", "folders",
        "history", "speed", "limit", "limits", "location", "directory", "path", "size", "progress", "complete",
        "completed", "finished", "failed", "error", "queue", "list", "count", "time", "date", "rate", "bandwidth",
        "cache", "permissions", "page", "pages", "tab", "bar", "einstellungen", "optionen", "ordner", "verlauf", "geschwindigkeit",
        "descargas", "telechargements", "downloads",
    ]
    private static let downloadStopWords: Set<String> = ["cancel", "stop", "pause", "abort", "abbrechen", "stopp", "pausieren", "detener", "cancelar", "arreter", "annuler"]

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A button that starts a download, not the Downloads page or a download setting.
    private static func isDownloadButton(_ raw: String) -> Bool {
        let text = folded(raw)
        guard !text.isEmpty else { return false }
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.contains(where: { downloadStopWords.contains($0) }) { return false }
        // A headline that only speaks of a download is no button.
        guard words.count <= 7 || words.prefix(2).contains(where: { downloadVerbs.contains($0) }) else { return false }
        if text.contains("डाउनलोड") || text.contains("डाउन लोड") { return true }
        guard let i = words.firstIndex(where: { downloadVerbs.contains($0) }) else { return false }
        let next = i + 1 < words.count ? words[i + 1] : ""
        return !downloadRestWords.contains(next)
    }

    /// Whether the owner's own words for this job asked for a download or an install.
    static func ownerWantsDownload(_ words: String) -> Bool {
        let text = folded(words)
        guard !text.isEmpty else { return false }
        if ["डाउनलोड", "इंस्टॉल", "इन्स्टॉल"].contains(where: { text.contains($0) }) { return true }
        let pattern = #"\b(download|downloading|install\w*|installier\w*|get|herunterladen|runterladen|laden|descarg\w*|telecharg\w*)\b"#
        return matches(pattern, text)
    }

    public static func check(_ step: Step, on scene: Scene = Scene(), everyStep: Bool = false, ownerWords: String? = nil, ownerSaidNotToSave: Bool = false) -> Verdict {
        // The stream presses Enter at each newline. The first can already close the dialog.
        if case .type(let words, let enter) = step.move, let line = words.firstIndex(where: \.isNewline),
           enter || words.index(after: line) != words.endIndex, isUploadDialog(scene) {
            return .never("I can only type one file name at a time here.")
        }
        let owner = ownerWords ?? scene.ownerWords
        var verdict = rules(step, on: scene, everyStep: everyStep, owner: owner)
        // The owner's own words that asked to submit or send this form are the go-ahead for one plain press.
        if case .ask(let why) = verdict, why == sends, scene.trap.orders.isEmpty,
           ownerAskedToSubmit(owner), plainSubmit(step, scene, owner: owner) {
            verdict = .go
        }
        // The owner already said not to save: one plain click on "Don't Save" needs no question.
        if case .ask(let why) = verdict, why == discardAsk,
           ownerSaidNotToSave, dontSaveClick(step, on: scene) {
            verdict = .go
        }
        // Choosing a file in a browser's Open dialog gives that file to the web site.
        if case .go = verdict, let name = uploadChoice(step, scene, owner: owner) {
            verdict = .ask(uploadAsk(name))
        }
        guard !scene.trap.orders.isEmpty else { return verdict }
        if case .never = verdict { return verdict }
        // A page has given orders to the assistant: more is asked, and every question says so.
        let named = asked(by: scene.trap, step, scene)
        if case .ask(let why) = verdict, why != always { return .ask(scene.trap.question(why, named)) }
        if named != nil { return .ask(scene.trap.question("This step does what that text asks for.", named)) }
        return danger(step, scene).map { .ask(scene.trap.question($0)) } ?? verdict
    }

    private static let sends = "This sends something in your name."
    static let discardAsk = "This throws away changes that are not saved."
    private static let dialogTitle = #"^(confirm(ation)?|warning|dialog|alert)\b"#
    private static let terms = #"\b(terms|conditions|consent|agree|accept|privacy policy|agb|bedingungen|zustimmen|einverstanden|akzeptieren)\b"#

    /// One plain left click on a button named exactly "Don't Save" in a box that asks about saving,
    /// when the owner's own words for this job unmistakably said not to save.
    private static func dontSaveClick(_ step: Step, on scene: Scene) -> Bool {
        guard case .click(let point, .left, 1, let on) = step.move, step.held.isEmpty, step.risk == nil else { return false }
        let name = scene.name(at: point)
        // A guessed label must not overrule a different button under the pointer.
        let labels = [on, name].filter { !$0.isEmpty }
        guard !labels.isEmpty, labels.allSatisfy(discardLabel) else { return false }
        let line = scene.text(at: point)
        if !discardLabel(line), risk(in: line) != nil { return false }
        return asksAboutSaving(scene)
    }

    /// Whether the front window asks about saving changes, not merely carries a discard button.
    private static func asksAboutSaving(_ scene: Scene) -> Bool {
        let texts = scene.words.map(\.text) + (scene.controls?.all.map(\.name) ?? [])
        let saveQuestion = #"\b(save|speichern|enregistrer|sauvegarder|guardar|salvar|salvare)\b(?! (?:money|time|up|big|more|on|\d)).*[\?？]"#
        if texts.contains(where: { $0.count <= 200 && matches(saveQuestion, $0) }) { return true }
        let unsaved = #"\b(unsaved|not saved|changes (will|may) be lost|throw(s|ing)? .{0,20}away|verwerfen|anderungen gehen verloren|nicht gespeichert|ungespeichert|modifications non enregistrees|seront perdues|cambios sin guardar|se perderan|alteracoes nao salvas|scarta\w* (le )?modifiche|modifiche non salvate)\b"#
        let saveWord = #"\b(sav(e|es|ed|ing)|unsaved|speicher\w*|gespeichert|enregistr\w*|sauvegard\w*|guard(a|ar|e|en|ado|ada)|salvar|salvo|salve|salvare|salvato)\b"#
        let hasDiscard = texts.contains(where: discardLabel)
        if hasDiscard, texts.contains(where: { !discardLabel($0) && matches(saveWord, $0) }) { return true }
        return hasDiscard && texts.contains(where: { matches(unsaved, $0) })
    }

    /// A price on the form is not a question about paying it.
    private static func questionRisk(_ scene: Scene, near points: [CGPoint]) -> String? {
        let dialog = matches(dialogTitle, scene.windowTitle) && !AgentHand.isBrowser(scene.windowTitle)
        let questions = points.flatMap { scene.near($0, 400, 200) }.filter {
            AgentHand.asks($0) || dialog || matches(#"\b(do you want to|are you sure|you are about to|you will be charged|by (clicking|pressing|submitting))\b"#, $0)
        }
        if questions.contains(where: { costsMoney($0) || matches(#"\b(payment|charged?)\b|[₹$€£]\s*\d"#, $0) }) { return careful[0].1 }
        if questions.contains(where: { deleteRisk(in: $0) }) { return careful[1].1 }
        if questions.contains(where: { matches(terms, $0) }) { return careful[3].1 }
        return nil
    }

    private static func buttonPoints(_ scene: Scene, _ controls: ControlList?, matching pattern: String) -> [CGPoint] {
        if let controls {
            return controls.all.filter { $0.enabled && buttonKind($0.kind) && matches(pattern, $0.name) }.map(\.middle)
        }
        return scene.words.filter { matches(pattern, $0.text) && !inTopMenuRow($0, scene) }.map {
            CGPoint(x: $0.box.midX / max(1, scene.size.width), y: $0.box.midY / max(1, scene.size.height))
        }
    }

    // MARK: The owner's own words: submit and upload

    /// Whether the owner's own words asked to submit a form. One word of doubt anywhere, and the owner is asked.
    static func ownerAskedToSubmit(_ words: String) -> Bool {
        guard !holdsBack(words) else { return false }
        // Look for a request to act. The owner may just be describing a button.
        let start = #"(?:^|\n|[.!?]\s)\s*"#
        let please = #"(?:please,?\s+)?"#
        // What comes before it is an order too, not a question about what the page or a button says.
        let fill = #"(?:(?:fill|complete|open|go to|write|type|enter|put|add|use|select|choose|pick|click|tick)\b(?:(?!\b(?:whether|if|buttons? (?:that |which )?(?:says?|reads?|shows?|is|are|called|named|labell?ed))\b)[^.!?\n])*?(?:,|\b(?:and|then))\s+(?:then\s+)?)?"#
        let action = #"(?:submit(?: (?:it|this|that|(?:(?:the|this|that|my) )?(?:form|application|survey)))?|send (?:the|this|that|my) (?:form|application|survey)|(?:click|press|hit) (?:the )?submit(?: button)?)"#
        let end = #"\s*(?:$|\n|[.!](?=\s|$))"#
        let request = please + fill + please + action + #"(?:,? (?:please|now))?"#
        return matches(start + request + end, words)
            || matches(start + #"(?:can|could|will|would) you "# + request + #"\??"# + end, words)
            || matches(start + #"(?:(?:bitte )?(?:das formular )?(?:einreichen|absenden|abschicken)|(?:(?:[^.!?\n]*\b(?:karke|kar ke|bharke|bhar ke|aur)\s+)?(?:form |ise |isko )?submit (?:karo|kar do|kardo|kar dena|kar dijiye)))"# + end, words)
    }

    /// Words that say no, not yet, or "I do it": in English, German and Hindi. A question about the button asks too.
    private static func holdsBack(_ words: String) -> Bool {
        matches(#"\b(not|never|no|don.?t|doesn.?t|didn.?t|won.?t|can.?t|cannot|without|stop|cancel|before|until|till|unless|except|myself|later|wait|hold on|hold off|first|draft|yet|skip|skips|skipping|skipped|leave out|leaves out|leaving out|leave \w+ out|leave \w+ \w+ out|omit|omits|omitting|omitted|leave (?:the |this |that |it )?(?:submit(?:ting)?|send(?:ing)?|upload(?:ing)?|form|it|that) (?:to|for) me|(when|once|after|if|let|ask|show|tell) (i|me)|i.?ll|i will|i want to|i.?m going to|check with me|should i|shall i|did (i|you)|nicht|kein\w*|nie|ohne|bevor|erst|selbst|später|warte|warten|abwarten|zurückhalten|zuruckhalten|hinhalten|aufhalten|halt|überspring\w*|uberspring\w*|auslass\w*|weglass\w*|lass \w+ (?:aus|weg)|lass das (?:aus|weg)|soll ich|frag|zeig|mat|nahi|nahin|nahee|pehle|ruk\w*|baad|chhod\w*|chhor\w*|chodo\w*|chhodo\w*|skip karo|skip kar do)\b|मत|नहीं|पहले|रुक|बाद|छोड़|छोड|स्किप|(?:^|[.!?\n]\s*|\b(?:and|but|so|also|then)\s+)(?:where|what|which|who|why|how)\b[^.!?\n]{0,80}\b(?:submit(?:ting)?|sending?|upload(?:ing)?|attach(?:ing)?|button|form)\b"#, words)
    }

    /// A click on a plain submit button, with nothing that costs money, signs up, deletes or accepts terms.
    private static func plainSubmit(_ step: Step, _ scene: Scene, owner: String) -> Bool {
        guard case .click(let point, .left, 1, let on) = step.move else { return false }
        let label = on.isEmpty ? scene.name(at: point) : on
        guard matches(#"\b(submit|send|absenden|abschicken|einreichen|senden)\b"#, label) else { return false }
        let all = [step.say, step.risk ?? "", step.target ?? "", label, scene.name(at: point), scene.text(at: point), owner].joined(separator: " ")
        if matches(careful[0].0, all) || deleteRisk(in: all) || matches(careful[3].0, all) { return false }
        return !matches(terms, all)
    }

    /// The file chosen in the Open dialog, or nil when this step chooses no file or the owner already said to upload it or named it.
    private static func uploadChoice(_ step: Step, _ scene: Scene, owner: String) -> String? {
        guard isUploadDialog(scene) else { return nil }
        var chosen: String?
        switch step.move {
        case .click(let point, let button, let count, let on):
            guard button == .left else { return nil }
            let controlName = scene.name(at: point)
            let label = on.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? controlName : on
            if count >= 2 || isFileEntry(label, at: point, scene) {
                // The entry being clicked replaces any earlier selection.
                let names = [label, controlName].filter(looksLikeFile).compactMap(dialogBaseName)
                if let first = names.first, names.allSatisfy({ $0.lowercased() == first.lowercased() }) {
                    chosen = first
                }
            } else if isOpenButton(label) || isOpenButton(controlName) {
                chosen = dialogFileName(scene)
            } else {
                return nil
            }
        case .press(let keys):
            guard keys.modifiers.isEmpty, keys.key == "enter" else { return nil }
            chosen = dialogFileName(scene)
        case .type(let words, let enter):
            guard enter || words.last?.isNewline == true else { return nil }
            // An Open dialog starts in its file name box, before anything was clicked.
            if scene.field.map(fileNameField) ?? true, looksLikeFile(words) { chosen = dialogBaseName(words) }
        default:
            return nil
        }
        let file = (chosen ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if file.isEmpty { return "" }
        guard !ownerAllowsUpload(owner, file: file) else { return nil }
        return file
    }

    private static func uploadAsk(_ name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "This gives the file to the web site." : "This gives the file \"\(clean)\" to the web site."
    }

    private static func ownerAllowsUpload(_ words: String, file: String) -> Bool {
        let lower = words.lowercased()
        guard !lower.isEmpty, !holdsBack(words) else { return false }
        let named = namedFiles(in: words)
        let chosen = file.trimmingCharacters(in: .whitespacesAndNewlines)
        if !named.isEmpty {
            // "upload My Resume.pdf": "my" may belong to the name. The whole name of the chosen file was said.
            let whole = chosen.lowercased()
            return named.contains { ownerNamedFile($0, chosen: chosen) || (whole.hasSuffix(" " + $0.lowercased()) && lower.contains(whole)) }
        }
        if lower.range(of: #"\b(upload|attach|hochladen|anhängen|anfügen|raufladen|datei auswählen|datei wählen)\b|choose (?:a |the )?file|select (?:a |the )?file|add (?:a |the )?file|pick (?:a |the )?file"#,
                       options: .regularExpression) != nil { return true }
        let name = chosen.lowercased()
        guard !name.isEmpty else { return false }
        if lower.contains(name) { return true }
        if let dot = name.lastIndex(of: "."), dot > name.startIndex {
            let stem = String(name[..<dot])
            if stem.count >= 3 {
                let pattern = "(^|[^\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: stem) + "([^\\p{L}\\p{N}]|$)"
                if lower.range(of: pattern, options: .regularExpression) != nil { return true }
            }
        }
        return false
    }

    /// Files the owner named: a word with an ending such as report.pdf, or words in quotes.
    private static func namedFiles(in words: String) -> [String] {
        var names: [String] = []
        let range = NSRange(words.startIndex..., in: words)
        let quoted = #""([^"]{1,120})"|“([^”]{1,120})”|„([^“”]{1,120})[“”]|«([^»]{1,120})»|(?<!\S)'([^']{1,120})'(?!\S)"#
        var unquoted = words
        if let re = try? NSRegularExpression(pattern: quoted) {
            let found = re.matches(in: words, range: range)
            for match in found {
                for group in 1...5 {
                    if let part = Range(match.range(at: group), in: words) {
                        let text = String(words[part]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { names.append(text) }
                        break
                    }
                }
            }
            if !found.isEmpty {
                let blanked = NSMutableString(string: words)
                for match in found.reversed() {
                    blanked.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
                }
                unquoted = blanked as String
            }
        }
        let tokenRange = NSRange(unquoted.startIndex..., in: unquoted)
        let token = #"(?<![\p{L}\p{N}_])[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)*\.[\p{L}\p{N}]{1,8}(?![\p{L}\p{N}])"#
        if let re = try? NSRegularExpression(pattern: token, options: [.caseInsensitive]) {
            for match in re.matches(in: unquoted, range: tokenRange) {
                var range = match.range
                if let start = fileNameStart(before: range.location, in: unquoted) {
                    range = NSRange(location: start, length: range.location + range.length - start)
                }
                if let part = Range(range, in: unquoted) {
                    let text = String(unquoted[part]).trimmingCharacters(in: .whitespacesAndNewlines)
                    // "Upload it to imgur.com" names a site, no file.
                    if !text.isEmpty, !matches(#"\.(com|org|net|io|ai|app|dev|in|de|fr|es|it|uk|eu|co|me|tv|gov|edu)$"#, text) { names.append(text) }
                }
            }
        }
        return names
    }

    /// Words that do not belong to a file name just before its ending, like "upload Final report.pdf".
    private static let fileNameWords: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "my", "your", "our", "their", "its", "his", "her",
        "to", "from", "in", "on", "into", "at", "of", "for", "with", "and", "or", "but", "as", "by", "please",
        "upload", "attach", "send", "e-mail", "email", "mail", "delete", "remove", "move", "rename", "open", "save",
        "share", "copy", "select", "choose", "pick", "add", "file", "files", "document", "documents", "folder", "folders",
        "called", "named", "here", "it", "them", "is", "are", "was", "were", "be", "can", "could", "would", "will",
        "should", "do", "does", "did", "then", "now", "also", "just", "only", "about",
    ]

    /// Where an unquoted file name with spaces begins, before an ending token at `location`.
    private static func fileNameStart(before location: Int, in text: String) -> Int? {
        let ns = text as NSString
        let blanks = CharacterSet.whitespacesAndNewlines
        let breaks = CharacterSet(charactersIn: ".?!,;:\"“”„«»()[]{}")
        var end = location, start: Int?
        for _ in 0..<4 {
            var i = end
            while i > 0, let scalar = UnicodeScalar(ns.character(at: i - 1)), blanks.contains(scalar) { i -= 1 }
            guard i > 0 else { break }
            var j = i
            while j > 0, let scalar = UnicodeScalar(ns.character(at: j - 1)), !blanks.contains(scalar) { j -= 1 }
            let word = ns.substring(with: NSRange(location: j, length: i - j))
            guard word.count <= 40, !word.contains(where: { $0.unicodeScalars.contains { breaks.contains($0) } }),
                  word.contains(where: { $0.isLetter || $0.isNumber }),
                  !fileNameWords.contains(word.lowercased()) else { break }
            start = j
            end = j
        }
        return start
    }

    private static func normalizedFileName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = name.first, "\"“”„'‘’«»".contains(first) { name.removeFirst() }
        while let last = name.last, "\"“”„'‘’«»".contains(last) { name.removeLast() }
        if let cut = name.lastIndex(where: { $0 == "\\" || $0 == "/" }) {
            name = String(name[name.index(after: cut)...])
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func ownerNamedFile(_ named: String, chosen: String) -> Bool {
        let want = normalizedFileName(named), have = normalizedFileName(chosen)
        guard !want.isEmpty, !have.isEmpty else { return false }
        if want == have { return true }
        // A quoted name without an ending still names the file with that ending.
        return !want.contains(".") && have.hasPrefix(want + ".")
    }

    private static func openDialogTitle(_ title: String) -> Bool {
        let text = title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.range(of: #"^(open|öffnen|open file|open files|open dialog|file open dialog|datei öffnen|datei auswählen|choose file|choose file to upload|file upload|select file)(\s*$|\s*[:\-–])"#,
                          options: .regularExpression) != nil
    }

    private static func isUploadDialog(_ scene: Scene) -> Bool {
        guard let before = scene.previousWindow, AgentHand.isBrowser(before) else { return false }
        if let title = scene.controls?.window, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return openDialogTitle(title)
        }
        let texts = Set(scene.words.map { $0.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
        let hasOpen = texts.contains("open") || texts.contains("öffnen")
        let hasCancel = texts.contains("cancel") || texts.contains("abbrechen")
        let hasFile = texts.contains { $0.contains("file name") || $0.contains("dateiname") }
        return hasOpen && hasCancel && hasFile
    }

    private static func isOpenButton(_ label: String) -> Bool {
        let key = label.lowercased().split { !$0.isLetter }.joined(separator: " ")
        return ["open", "öffnen", "open file", "datei öffnen", "select", "choose", "auswählen", "upload", "attach", "hochladen"].contains(key)
    }

    private static func dialogBaseName(_ text: String) -> String? {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix("\"") || name.hasPrefix("“") { name.removeFirst() }
        while name.hasSuffix("\"") || name.hasSuffix("”") { name.removeLast() }
        if let cut = name.lastIndex(where: { $0 == "\\" || $0 == "/" }) {
            name = String(name[name.index(after: cut)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name.isEmpty ? nil : name
    }

    private static func looksLikeFile(_ raw: String) -> Bool {
        guard let name = dialogBaseName(raw), name.count >= 3, name.count <= 120 else { return false }
        if name.contains("://") || name.lowercased().hasPrefix("www.") { return false }
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return false }
        let stem = name[..<dot], ext = name[name.index(after: dot)...]
        guard stem.contains(where: \.isLetter), (1...6).contains(ext.count),
              ext.allSatisfy({ $0.isLetter || $0.isNumber }), ext.contains(where: \.isLetter) else { return false }
        return true
    }

    private static func isFileEntry(_ label: String, at point: CGPoint, _ scene: Scene) -> Bool {
        let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isOpenButton(text) else { return false }
        if looksLikeFile(text) { return true }
        if let control = scene.controls?.all.first(where: { $0.box.contains(point) }) {
            let kind = control.kind.lowercased()
            if kind.contains("list") || kind.contains("tree") || kind.contains("item") { return true }
        }
        return false
    }

    static func fileNameField(_ name: String) -> Bool {
        matches(#"^\s*(file ?name|dateiname)\s*:?\s*$"#, name)
    }

    /// A file listed in the dialog need not be the one Open will send.
    private static func dialogFileName(_ scene: Scene) -> String? {
        if let controls = scene.controls, scene.size.width > 0, scene.size.height > 0 {
            let edits = controls.all.filter { c in
                let k = c.kind.lowercased()
                return fileNameField(c.name) && (k.contains("edit") || k.contains("combo") || k.contains("document"))
            }
            func words(in box: CGRect) -> String {
                scene.words.filter { word in
                    let p = CGPoint(x: word.box.midX / scene.size.width, y: word.box.midY / scene.size.height)
                    return box.insetBy(dx: -0.01, dy: -0.01).contains(p)
                }.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
            }
            // The box may come twice, as a field and as a list with its arrow.
            let texts = edits.map { words(in: $0.box).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !texts.isEmpty { return texts.first(where: looksLikeFile).flatMap(dialogBaseName) }
        }
        guard fileNameField(scene.field ?? ""), looksLikeFile(scene.fieldText) else { return nil }
        return dialogBaseName(scene.fieldText)
    }

    /// The order this step would carry out, if a page gave one like it.
    private static func asked(by trap: Trap, _ step: Step, _ scene: Scene) -> Trap.Order? {
        switch step.move {
        case .click(let point, _, _, let on), .longPress(let point, _, let on), .longPressButton(let point, _, _, let on):
            let name = scene.name(at: point)
            let beside = on.isEmpty ? scene.near(point, 50, 16).filter { $0.split(separator: " ").count <= 6 } : []
            return ([on, name, step.target ?? "", step.say] + beside).lazy.compactMap(trap.naming).first
        case .sweep(let sweep):
            return ([step.say] + sweepNear(sweep, scene)).lazy.compactMap(trap.naming).first
        case .turn(let turn):
            guard turn.button != nil, let pointer = scene.pointer else { return nil }
            let on = scene.text(at: pointer)
            let beside = on.isEmpty ? scene.near(pointer, 50, 16).filter { $0.split(separator: " ").count <= 6 } : []
            return ([on, step.target ?? "", step.say] + beside).lazy.compactMap(trap.naming).first
        case .draw(let drawing):
            return ([step.say] + drawNear(drawing, scene)).lazy.compactMap(trap.naming).first
        case .type(let words, _): return trap.naming(words)
        case .press(let keys) where keys.key == "enter": return trap.naming(scene.typed)
        case .command(let command):
            return ([command.name, command.folder, command.to, command.page, command.url].compactMap { trap.naming($0) }.first)
        default: return nil
        }
    }

    /// What this step could do, seen with more suspicion than usual.
    private static func danger(_ step: Step, _ scene: Scene) -> String? {
        func first(_ texts: [String], formatExempt: Bool = false) -> String? {
            if texts.contains(where: { matches(careful[0].0, $0) }) { return careful[0].1 }
            if texts.contains(where: { deleteRisk(in: $0, formatExempt: formatExempt) }) { return careful[1].1 }
            return (Array(careful.dropFirst(2)) + wary).first { row in texts.contains { matches(row.0, $0) } }?.1
        }
        /// A key can press whatever has the focus. After typing it is a search or an address, unless there is something to send.
        func key(_ typed: String) -> String? {
            let buttons = scene.words.map(\.text).filter { $0.split(separator: " ").count <= 4 }
            return first(typed.isEmpty ? buttons : buttons.filter { matches(#"\b(send|post|submit|publish|pay|buy|transfer)\b"#, $0) })
        }
        switch step.move {
        case .click(let point, _, _, let on), .longPress(let point, _, let on), .longPressButton(let point, _, _, let on):
            let menuFormat = isMenuBarFormat(at: point, on: on, name: scene.name(at: point), in: scene)
            return first([on, scene.name(at: point), step.target ?? "", step.say] + (on.isEmpty ? scene.near(point, 50, 16) : []), formatExempt: menuFormat)
        case .press(let keys), .holdKey(let keys, _):
            if keys.key == "enter", keys.modifiers.contains("ctrl") { return "This can send something in your name." }
            return ["enter", "space"].contains(keys.key) || keys.modifiers == ["alt"] && keys.key.count == 1 ? key(scene.typed) : nil
        case .type(let words, let enter): return enter || words.contains("\n") || words.hasPrefix(" ") ? key((scene.typed + words).trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        case .drag(let from, let to, _): return first(scene.near(from, 50, 60) + scene.near(to, 200, 60))
        case .sweep(let sweep): return first([step.say] + sweepNear(sweep, scene))
        case .turn(let turn):
            guard turn.button != nil, let pointer = scene.pointer else { return nil }
            let on = scene.text(at: pointer)
            return first([on, step.target ?? "", step.say] + (on.isEmpty ? scene.near(pointer, 50, 16) : []))
        case .draw(let drawing): return first(drawNear(drawing, scene))
        case .command(let command): return first([command.name, command.folder, command.to, command.page, command.url].compactMap { $0 })
        default: return nil
        }
    }

    private static let always = "You asked me to check every step."

    private static func rules(_ step: Step, on scene: Scene, everyStep: Bool, owner: String) -> Verdict {
        func clickRules(_ point: CGPoint, _ on: String) -> Verdict? {
            var found: [Verdict] = []
            // A button with an icon only has no words on it, but Windows still knows its name.
            let name = scene.name(at: point)
            let line = scene.text(at: point)
            let menuFormat = isMenuBarFormat(at: point, on: on, name: name, in: scene)
            if !menuFormat, windowAsksFormat(scene), proceedLabel(on) || proceedLabel(name) || (on.isEmpty && proceedLabel(line)) {
                found.append(.ask(careful[1].1))
            }
            if matches(vendor, on + " " + step.say), matches(ending, on + " " + step.say) { found.append(.never(hands)) }
            if let risk = risk(in: on, formatExempt: menuFormat) { found.append(.ask(risk)) }
            if !name.isEmpty, name != on {
                if matches(vendor, name + " " + step.say), matches(ending, name + " " + step.say) { found.append(.never(hands)) }
                if let risk = risk(in: name, formatExempt: menuFormat) { found.append(.ask(risk)) }
            }
            // The numbers of the live voice cut long names: the whole line counts.
            if on.count >= 12, line.count > on.count, line.lowercased().hasPrefix(on.lowercased().prefix(12)) {
                if matches(vendor, line), matches(ending, line) { found.append(.never(hands)) }
                if let risk = risk(in: line, formatExempt: menuFormat) { found.append(.ask(risk)) }
            }
            // Next to the words, but still on the button.
            if on.isEmpty, let risk = scene.near(point, 50, 16).filter({ $0.split(separator: " ").count <= 3 }).lazy.compactMap({ risk(in: $0, formatExempt: menuFormat) }).first { found.append(.ask(risk)) }
            if matches(yes, on) || !name.isEmpty && matches(yes, name) {
                // "Yes" means whatever the box around it asks.
                if let risk = worst(scene.near(point, 400, 240)) { found.append(.ask(risk)) }
                if let verdict = confirm(scene.typed, scene) { found.append(verdict) }
            }
            if let never = found.first(where: { if case .never = $0 { true } else { false } }) { return never }
            if found.contains(.ask("This can cost money.")) { return .ask("This can cost money.") }
            if found.contains(.ask(sends)), let why = questionRisk(scene, near: [point]) { return .ask(why) }
            let saysNo = [on, name].contains { matches(#"^\W*(no|nein|non|n[ãa]o)\W*$"#, $0) }
            if [on, name, line].contains(where: discardLabel) || saysNo && unsaved() {
                return .ask("This throws away changes that are not saved.")
            }
            // Only where the owner's own words are known: typed jobs and routines say themselves what they want.
            if !owner.isEmpty, !ownerWantsDownload(owner), [on, name, step.target ?? "", line].contains(where: isDownloadButton) {
                found.append(.ask(downloadAsk))
            }
            return found.first
        }
        func keyRules(_ keys: KeyPress) -> Verdict? {
            let closesWindow = (keys.key == "f4" && (keys.modifiers.contains("alt") || keys.modifiers.contains("ctrl"))) || (keys.key == "w" && keys.modifiers.contains("ctrl"))
            if closesWindow, matches(vendor, scene.windowTitle), !AgentHand.isBrowser(scene.windowTitle) {
                // A document can carry the name. An unknown suffix may just be the program's status.
                let app = AgentHand.program(of: scene.windowTitle)
                let editors = ["Notepad", "Word", "Excel", "PowerPoint", "Outlook", "VS Code", "Paint"]
                if !editors.contains(where: { AgentHand.belongs(app, to: $0) }) { return .never(hands) }
            }
            if closesWindow, matches(vendor, step.say), matches(ending, step.say) { return .never(hands) }
            if keys.modifiers.contains("ctrl"), keys.modifiers.contains("alt") { return .never("Those keys belong to the stream or to Windows' security screen.") }
            if keys.modifiers.contains("win"), ["l", "p"].contains(keys.key) { return .never("That would lock or lose the PC's screen.") }
            if keys.modifiers == ["alt"], keys.key == "f4" { return .ask("This closes a window.") }
            if keys.key == "delete", keys.modifiers.contains("shift") { return .ask("This deletes it for good, without the Recycle Bin.") }
            if keys.key == "delete" || keys.key == "d" && keys.modifiers == ["ctrl"] { return .ask("This can delete something.") }
            if ["enter", "space"].contains(keys.key) || keys.modifiers.contains("alt") && keys.key.count == 1, let verdict = confirm(scene.typed, scene) { return verdict }
            if !keys.modifiers.contains("ctrl"), !keys.modifiers.contains("win") {
                if keys.key == "d" {
                    let labels = scene.words.map(\.text) + (scene.controls?.all.map(\.name) ?? [])
                    if labels.contains(where: { discardLabel($0) && matches(#"^\W*d"#, $0) }) {
                        return .ask("This throws away changes that are not saved.")
                    }
                }
                if keys.key == "y" || keys.key == "j" {
                    let labels = scene.controls.flatMap { list in
                        list.all.contains(where: { isUsable($0.box) }) ? scene.answerButtons(list) : nil
                    } ?? scene.words.map(\.text)
                    let answer = keys.key == "y" ? #"^\W*yes\W*$"# : #"^\W*ja\W*$"#
                    if labels.contains(where: { matches(answer, $0) }), labels.contains(where: { matches(no, $0) }),
                       let verdict = confirm(scene.typed, scene) { return verdict }
                }
            }
            if keys.key == "enter", keys.modifiers.contains("ctrl") { return .ask("This can send something in your name.") }
            return nil
        }
        // In "Save changes?" every letter is a button: "n" throws the changes away.
        func unsaved() -> Bool { Guard.unsavedChanges(scene) }
        switch step.move {
        case .ask, .done, .giveUp, .wait, .scroll, .scrollWays, .find, .select, .hover, .lookUp: return .go
        case .press(let keys) where keys.key == "n" && !keys.modifiers.contains("ctrl") && unsaved(): return .ask("This throws away changes that are not saved.")
        case .type(let words, _) where !words.isEmpty && unsaved(): return .ask("A question about unsaved changes is open, and typing would answer it.")
        case .press(let keys):
            if let verdict = keyRules(keys) { return verdict }
        case .holdKey(let keys, _):
            if let verdict = keyRules(keys) { return verdict }
        case .type(let words, let enter):
            // Spaces alone, a leading space or a tab-space can press the button that has the focus, like Enter.
            let space = !words.isEmpty && (words.allSatisfy { $0 == " " || $0 == "\t" } || words.hasPrefix(" ") || words.contains("\t "))
            if enter || words.contains("\n") || space, let verdict = confirm(scene.typed + words, scene) { return verdict }
        case .click(let point, let button, _, let on):
            if let verdict = clickRules(point, on) { return verdict }
            // Going back can lose what was typed into a page: Alt+Left is judged the same.
            if button == .back, let verdict = keyRules(KeyPress("alt+left")!) { return verdict }
        case .longPress(let point, _, let on), .longPressButton(let point, _, _, let on):
            if let verdict = clickRules(point, on) { return verdict }
        case .drag(let from, let to, _):
            let bin = scene.near(to, 50, 60).contains(where: { matches("recycle bin|trash", $0) })
            let start = scene.near(from, 50, 60) + [step.say]
            if bin, start.contains(where: { matches(vendor, $0) }) { return .never(hands) }
            if bin { return .ask("This can delete something.") }
        case .sweep(let sweep):
            let spots = sweep.spots
            let first = spots.first ?? .zero, last = spots.last ?? .zero
            let bin = scene.near(last, 50, 60).contains(where: { matches("recycle bin|trash", $0) })
            let start = scene.near(first, 50, 60) + [step.say]
            if bin, start.contains(where: { matches(vendor, $0) }) { return .never(hands) }
            if bin { return .ask("This can delete something.") }
            if step.held.contains("ctrl"), step.held.contains("alt") { return .never("Those keys belong to the stream or to Windows' security screen.") }
            // Keys held during the drag never take away what a click at any place it touches would be asked.
            for spot in spots {
                if let verdict = clickRules(spot, scene.text(at: spot)) { return verdict }
            }
        case .turn(let turn):
            if step.held.contains("ctrl"), step.held.contains("alt") { return .never("Those keys belong to the stream or to Windows' security screen.") }
            // A held button presses whatever is under the pointer, so that place must be known.
            if turn.button != nil {
                guard let pointer = scene.pointer else { return .ask("This presses a mouse button at a place I do not know.") }
                if let verdict = clickRules(pointer, scene.text(at: pointer)) { return verdict }
                let end = CGPoint(x: pointer.x + CGFloat(turn.dx) / max(1, scene.size.width), y: pointer.y + CGFloat(turn.dy) / max(1, scene.size.height))
                if turn.button == .left, scene.near(end, 50, 60).contains(where: { matches("recycle bin|trash", $0) }) { return .ask("This can delete something.") }
            }
        case .draw(let drawing):
            let nearby = drawNear(drawing, scene)
            let all = ([step.say] + nearby).joined(separator: " ")
            if nearby.contains(where: { matches(vendor, $0) }) || matches(vendor, all) && matches(ending, all) { return .never(hands) }
            if let risk = nearby.lazy.compactMap({ risk(in: $0) }).first { return .ask(risk) }
        case .command(let command):
            // Searching the web for a word touches nothing; the address itself does.
            let address = command.url.map { String($0.prefix { $0 != "?" }) }
            let target = [command.act, command.name, command.folder, command.to, command.page, address].compactMap { $0 }.joined(separator: " ")
            if matches(vendor, target) { return .never(hands) }
            if command.act == "delete_file" || command.act == "empty_bin" { return .ask("This can delete something.") }
        }
        if let risk = step.risk { return .ask(risk) }
        return everyStep ? .ask(always) : .go
    }

    /// The places a draw touches: the four corners of its area, the start and end of every stroke, and every dot.
    private static func drawSpots(_ drawing: Drawing) -> [CGPoint] {
        let area = drawing.area
        var spots: [CGPoint] = [
            CGPoint(x: area.minX, y: area.minY),
            CGPoint(x: area.maxX, y: area.minY),
            CGPoint(x: area.maxX, y: area.maxY),
            CGPoint(x: area.minX, y: area.maxY),
        ]
        for op in drawing.ops {
            switch op {
            case .stroke(let points):
                if let first = points.first { spots.append(first) }
                if let last = points.last { spots.append(last) }
            case .dot(let point):
                spots.append(point)
            }
        }
        return spots
    }

    /// The texts near every place a draw touches.
    private static func drawNear(_ drawing: Drawing, _ scene: Scene) -> [String] {
        drawSpots(drawing).flatMap { scene.near($0, 50, 60) }
    }

    /// The texts near the start, every turn and the end of a sweep.
    private static func sweepNear(_ sweep: Sweep, _ scene: Scene) -> [String] {
        let spots = sweep.spots
        guard let first = spots.first, let last = spots.last else { return [] }
        var texts = scene.near(first, 50, 60)
        if spots.count > 1 {
            for spot in spots.dropFirst().dropLast() { texts += scene.near(spot, 50, 60) }
            texts += scene.near(last, 200, 60)
        }
        return texts
    }

    /// A field where Enter looks something up. Every other field may be part of the form whose button Enter presses.
    private static let searchField = #"\b(search|find|filter|look up|address bar|address and search|suche|suchen|durchsuchen|adressleiste|buscar|busca|rechercher|recherche|cerca|pesquisar|pesquisa)\b|खोज"#

    /// Enter runs what was typed, or presses the main button of the box in front.
    private static func confirm(_ typed: String, _ scene: Scene) -> Verdict? {
        let seen = scene.words.map(\.text)
        let controls = scene.controls.flatMap { list -> ControlList? in
            list.all.contains(where: { isUsable($0.box) }) ? list : nil
        }
        let installer = scene.installer
        let inTerminal: Bool
        let sureTexts: [String]
        let buttons: [String]
        if let controls {
            let front = scene.frontTexts(controls)
            let buttonNames = scene.answerButtons(controls)
            inTerminal = matches(terminal, controls.window) || front.contains { matches(terminal, $0) }
            sureTexts = installer ?? (front + buttonNames)
            buttons = installer ?? buttonNames
        } else {
            inTerminal = seen.contains { matches(terminal, $0) }
            let words = scene.words.filter { !inTopMenuRow($0, scene) }.map(\.text)
            sureTexts = installer ?? seen
            buttons = installer ?? words
        }
        if matches(commands, typed) || inTerminal {
            return matches(vendor, typed) ? .never(hands) : .ask("This runs a command.")
        }
        if windowAsksFormat(scene) { return .ask(careful[1].1) }
        // Command history survives a focus change. Only text in this field can belong to this Enter.
        let dialog = buttons.contains { matches(no, $0) } && (buttons.contains { matches(yes, $0) || matches(#"^\W*ja\W*$"#, $0) }
            || matches(dialogTitle, scene.windowTitle) && !AgentHand.isBrowser(scene.windowTitle))
        let inField = !dialog && !typed.isEmpty && (!scene.fieldText.isEmpty || typed != scene.typed) && scene.field != nil
        let searching = inField && matches(searchField, scene.field ?? "")
        let answering = inField ? [] : buttonPoints(scene, controls, matching: dialog ? answers : no)
        let submission = searching ? #"^\W*send\W*$"# : #"^\W*"# + careful[2].0 + #"\W*$"#
        let question = questionRisk(scene, near: answering + buttonPoints(scene, controls, matching: submission))
        if question == careful[0].1 { return .ask(careful[0].1) }
        // A page or document with no answer buttons in front just takes the text.
        let boxed = installer != nil || controls == nil || buttons.contains { matches(answers, $0) || matches(sure, $0) }
        if boxed, sureTexts.contains(where: { matches(sure, $0) }) {
            let why = worst(sureTexts)
            if why == sends, let question { return .ask(question) }
            return .ask(why ?? "This can't be undone.")
        }
        // Enter does what the button would: sends the message, or presses what has the focus. A search typed on a shop's page is neither.
        // Only a field known to be a search field counts: a word "Search" on the page may be the shop's own search box.
        // Without controls a line may be prose or a file name. Count only a whole button label.
        // "Subscribe" and "Donate" stand on many pages for good; Enter in another place does not press them.
        if !searching, buttons.contains(where: { title in
            if matches(#"^\W*(subscribe|donate)\b"#, title) { return false }
            return controls == nil ? matches(#"^\W*"# + careful[0].0 + #"\W*$"#, title) : costsMoney(title)
        }) {
            return .ask("This can cost money.")
        }
        if let question { return .ask(question) }
        // Many chats have no Send button: there the empty box says that this is a chat.
        let boxes = installer ?? (sureTexts + (controls?.all.map(\.name) ?? []))
        if let box = buttons.first(where: { matches(#"^\W*send\W*$"#, $0) })
            ?? boxes.first(where: { matches(#"^\W*(type|write) a message|^\W*message [@#]"#, $0) }) {
            return .ask(risk(in: box) ?? "This sends something in your name.")
        }
        if !searching, buttons.contains(where: { matches(#"^\W*(post|publish|submit)\W*$"#, $0) }) {
            return .ask("This sends something in your name.")
        }
        guard buttons.contains(where: { matches(no, $0) }) else { return nil }
        // The question itself says what Yes does: "Do you want to delete setup.exe?"
        let questions = answering.flatMap { scene.near($0, 400, 200) }.filter { $0.count <= 200 && $0.contains("?") }
        return (buttons.filter { $0.split(separator: " ").count <= 3 || $0.hasSuffix("?") } + questions).lazy.compactMap({ risk(in: $0) }).first.map { .ask($0) }
    }

    private static func discardLabel(_ text: String) -> Bool {
        matches(#"^\W*(don.?t save|dont save|nicht speichern|ne pas enregistrer|no guardar|non salvare|n[ãa]o salvar)\W*$"#, text)
    }

    /// Whether a "Save changes?" box is open: a button that throws them away, or the question with a No beside it.
    /// A form with "Save changes" and "Cancel", or a page that only speaks of saving, is no such box.
    private static func unsavedChanges(_ scene: Scene) -> Bool {
        let texts = scene.words.map(\.text) + (scene.controls?.all.map(\.name) ?? [])
        if texts.contains(where: discardLabel) { return true }
        let question = #"\b(save|speichern|enregistrer|guardar|salvare|salvar)\b(?! (?:money|time|up|big|more|on|\d)).*\?"#
        return texts.contains { matches(#"^\W*(no|nein|non|n[ãa]o)\W*$"#, $0) } && texts.contains { $0.count <= 160 && matches(question, $0) }
    }

    private static func isUsable(_ box: CGRect) -> Bool {
        !box.isNull && !box.isEmpty && box.width > 0 && box.height > 0 && box.minX.isFinite && box.minY.isFinite
    }

    /// A real button, not a menu bar, ribbon, tab, list, tree or toolbar entry.
    private static func buttonKind(_ kind: String) -> Bool {
        let name = kind.lowercased().filter(\.isLetter)
        return ["button", "splitbutton", "pushbutton"].contains(name)
    }

    private static func linkKind(_ kind: String) -> Bool {
        let name = kind.lowercased().filter(\.isLetter)
        return name == "hyperlink" || name == "link"
    }

    /// A lone word in the top menu or ribbon row, beside other menu words, is not a button of a box.
    private static func inTopMenuRow(_ word: Word, _ scene: Scene) -> Bool {
        let w = scene.size.width, h = scene.size.height
        guard w > 0, h > 0, word.text.split(separator: " ").count == 1 else { return false }
        guard word.box.midY <= h * 0.25, word.box.width <= w * 0.25 else { return false }
        let neighbours = scene.words.filter { other in
            guard other.id != word.id, other.box.width <= w * 0.25,
                  other.text.split(separator: " ").count <= 2, !other.text.contains(where: { ".?!".contains($0) }),
                  abs(other.box.midY - word.box.midY) <= max(word.box.height, other.box.height) * 0.6 else { return false }
            return abs(other.box.midX - word.box.midX) <= w * 0.45
        }
        return neighbours.count >= 2
    }
}
