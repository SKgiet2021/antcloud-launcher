import CoreGraphics
import Foundation

/// Rules the model cannot talk its way around. They look at what is about to happen, not at what the model says about it.
public enum Guard {
    public enum Verdict: Equatable, Sendable { case go, ask(String), never(String) }

    /// Whether these words are about paying.
    public static func costsMoney(_ text: String) -> Bool { matches(careful[0].0, text) }

    /// Words on a button that can cost money, lose something or speak for the person.
    static let careful: [(String, String)] = [
        (#"\b(buy|purchase|pay|checkout|check out|place (?:your )?order|order now|complete (?:your )?(?:order|purchase)|confirm (?:your )?(?:order|purchase|payment)|subscribe|donate|top up|add funds|kaufen|bezahlen|comprar|pagar|acheter|payer|acquista)\b"#, "This can cost money."),
        (#"\b(delete|erase|wipe|format|empty recycle bin|uninstall|remove|reset this pc|factory reset|clear all|discard|don.?t save|overwrite|replace|ersetzen|überschreiben|löschen|verwerfen|nicht speichern|eliminar|borrar|supprimer|elimina|excluir)\b"#, "This can delete something."),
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
        /// The controls of the front window, as the helper on the PC named them.
        let controls: ControlList?
        /// Where Vega's pointer is, 0 to 1 across the picture, when known.
        let pointer: CGPoint?
        /// The window that was in front before the newest look, when known.
        let previousWindow: String?
        /// The owner's own words for this request, as the app heard them from microphone or keyboard. Never the voice model's text.
        let ownerWords: String
        /// What pages have told the assistant to do during this task, this screen included.
        private(set) var trap: Trap
        public init(words: [Word] = [], size: CGSize = .zero, typed: String = "", trap: Trap = Trap(), controls: ControlList? = nil, pointer: CGPoint? = nil, previousWindow: String? = nil, ownerWords: String = "") {
            self.words = words; self.size = size; self.typed = typed; self.trap = trap; self.controls = controls; self.pointer = pointer
            self.previousWindow = previousWindow; self.ownerWords = ownerWords
            self.trap.look(at: words)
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
    private static func risk(in text: String) -> String? { careful.first { matches($0.0, text) }?.1 }
    /// The gravest risk among these texts: money comes first.
    private static func worst(_ texts: [String]) -> String? { careful.first { row in texts.contains { matches(row.0, $0) } }?.1 }
    private static let hands = "That touches Antcloud's own programs, which keep the PC reachable."

    public static func check(_ step: Step, on scene: Scene = Scene(), everyStep: Bool = false, ownerWords: String? = nil) -> Verdict {
        let owner = ownerWords ?? scene.ownerWords
        var verdict = rules(step, on: scene, everyStep: everyStep)
        // The owner's own words that asked to submit or send this form are the go-ahead for one plain press.
        if case .ask(let why) = verdict, why == sends, scene.trap.orders.isEmpty,
           ownerAskedToSubmit(owner), plainSubmit(step, scene, owner: owner) {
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

    // MARK: The owner's own words: submit and upload

    /// Whether the owner's own words asked to submit a form. One word of doubt anywhere, and the owner is asked.
    static func ownerAskedToSubmit(_ words: String) -> Bool {
        guard matches(#"\b(submit|einreichen|absenden|abschicken)\b|\bsend (the|this|that|my) (form|application|survey)\b"#, words) else { return false }
        return !holdsBack(words)
    }

    /// Words that say no, not yet, or "I do it": in English, German and Hindi.
    private static func holdsBack(_ words: String) -> Bool {
        matches(#"\b(not|never|no|don.?t|doesn.?t|didn.?t|won.?t|can.?t|cannot|without|stop|cancel|before|until|till|unless|except|myself|later|wait|hold on|first|draft|yet|(when|once|after|if|let|ask|show|tell) (i|me)|i.?ll|i will|i want to|i.?m going to|check with me|should i|shall i|did (i|you)|nicht|kein\w*|nie|ohne|bevor|erst|selbst|später|warte|soll ich|frag|zeig|mat|nahi|nahin|nahee|pehle|ruk\w*|baad)\b|मत|नहीं|पहले|रुक|बाद"#, words)
    }

    /// A click on a plain submit button, with nothing that costs money, signs up, deletes or accepts terms.
    private static func plainSubmit(_ step: Step, _ scene: Scene, owner: String) -> Bool {
        guard case .click(let point, .left, 1, let on) = step.move else { return false }
        let label = on.isEmpty ? scene.name(at: point) : on
        guard matches(#"\b(submit|send|absenden|abschicken|einreichen|senden)\b"#, label) else { return false }
        let all = [step.say, step.risk ?? "", step.target ?? "", label, scene.name(at: point), scene.text(at: point), owner].joined(separator: " ")
        if [0, 1, 3].contains(where: { matches(careful[$0].0, all) }) { return false }
        return !matches(#"\b(terms|conditions|consent|agree|accept|privacy policy|agb|bedingungen|zustimmen|einverstanden|akzeptieren)\b"#, all)
    }

    /// The file chosen in the Open dialog, or nil when this step chooses no file or the owner already said to upload it or named it.
    private static func uploadChoice(_ step: Step, _ scene: Scene, owner: String) -> String? {
        guard isOpenDialog(scene), let before = scene.previousWindow, AgentHand.isBrowser(before) else { return nil }
        var chosen: String?
        switch step.move {
        case .click(let point, let button, let count, let on):
            guard button == .left else { return nil }
            let controlName = scene.name(at: point)
            let label = on.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? controlName : on
            if count >= 2 {
                chosen = dialogFileName(scene, clicked: label) ?? dialogBaseName(label)
            } else if isOpenButton(label) || isOpenButton(controlName) {
                chosen = dialogFileName(scene, clicked: "")
            } else if isFileEntry(label, at: point, scene) {
                chosen = dialogFileName(scene, clicked: label) ?? dialogBaseName(label)
            } else {
                return nil
            }
        case .press(let keys):
            guard keys.modifiers.isEmpty, keys.key == "enter" else { return nil }
            chosen = dialogFileName(scene, clicked: "")
        case .type(let words, let enter):
            guard enter else { return nil }
            var found = dialogFileName(scene, clicked: "")
            if found == nil, let typed = dialogBaseName(words), looksLikeFile(typed) { found = typed }
            chosen = found
        default:
            return nil
        }
        let file = (chosen ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        if lower.range(of: #"\b(upload|attach|hochladen|anhängen|anfügen|raufladen|datei auswählen|datei wählen)\b|choose (?:a |the )?file|select (?:a |the )?file|add (?:a |the )?file|pick (?:a |the )?file"#,
                       options: .regularExpression) != nil { return true }
        let name = file.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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

    private static func openDialogTitle(_ title: String) -> Bool {
        let text = title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.range(of: #"^(open|öffnen|open file|open files|open dialog|file open dialog|datei öffnen|datei auswählen|choose file|choose file to upload|file upload|select file)(\s*$|\s*[:\-–])"#,
                          options: .regularExpression) != nil
    }

    private static func isOpenDialog(_ scene: Scene) -> Bool {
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

    /// The file name shown in the Open dialog: typed in, inside an edit box, or among the words on the dialog.
    private static func dialogFileName(_ scene: Scene, clicked: String) -> String? {
        let typed = scene.typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if looksLikeFile(typed) { return dialogBaseName(typed) }
        let clickedName = dialogBaseName(clicked)
        if let clickedName, looksLikeFile(clickedName) { return clickedName }
        if let controls = scene.controls, scene.size.width > 0, scene.size.height > 0 {
            let edits = controls.all.filter { c in
                let k = c.kind.lowercased()
                return k.contains("edit") || k.contains("combo") || k.contains("document")
            }
            func words(in box: CGRect) -> String {
                scene.words.filter { word in
                    let p = CGPoint(x: word.box.midX / scene.size.width, y: word.box.midY / scene.size.height)
                    return box.insetBy(dx: -0.01, dy: -0.01).contains(p)
                }.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
            }
            let named = edits.filter { c in
                let n = c.name.lowercased()
                return n.contains("file name") || n.contains("dateiname") || n.contains("filename") || n.contains("file") || n.contains("datei") || n.contains("name")
            }
            for edit in named + edits {
                let text = words(in: edit.box).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, let name = dialogBaseName(text) { return name }
            }
        }
        let words = scene.words.sorted { a, b in
            a.box.minY == b.box.minY ? a.box.minX < b.box.minX : a.box.minY < b.box.minY
        }.map(\.text)
        for word in words where looksLikeFile(word) && !isOpenButton(word) {
            if let name = dialogBaseName(word) { return name }
        }
        if let controls = scene.controls {
            for control in controls.all {
                let k = control.kind.lowercased()
                if (k.contains("list") || k.contains("tree")), looksLikeFile(control.name), !isOpenButton(control.name),
                   let name = dialogBaseName(control.name) { return name }
            }
        }
        return nil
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
        func first(_ texts: [String]) -> String? { texts.lazy.compactMap { text in (careful + wary).first { matches($0.0, text) }?.1 }.first }
        /// A key can press whatever has the focus. After typing it is a search or an address, unless there is something to send.
        func key(_ typed: String) -> String? {
            let buttons = scene.words.map(\.text).filter { $0.split(separator: " ").count <= 4 }
            return first(typed.isEmpty ? buttons : buttons.filter { matches(#"\b(send|post|submit|publish|pay|buy|transfer)\b"#, $0) })
        }
        switch step.move {
        case .click(let point, _, _, let on), .longPress(let point, _, let on), .longPressButton(let point, _, _, let on):
            return first([on, scene.name(at: point), step.target ?? "", step.say] + (on.isEmpty ? scene.near(point, 50, 16) : []))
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

    private static func rules(_ step: Step, on scene: Scene, everyStep: Bool) -> Verdict {
        func clickRules(_ point: CGPoint, _ on: String) -> Verdict? {
            var found: [Verdict] = []
            // A button with an icon only has no words on it, but Windows still knows its name.
            let name = scene.name(at: point)
            if matches(vendor, on + " " + step.say), matches(ending, on + " " + step.say) { found.append(.never(hands)) }
            if let risk = risk(in: on) { found.append(.ask(risk)) }
            if !name.isEmpty, name != on {
                if matches(vendor, name + " " + step.say), matches(ending, name + " " + step.say) { found.append(.never(hands)) }
                if let risk = risk(in: name) { found.append(.ask(risk)) }
            }
            // The numbers of the live voice cut long names: the whole line counts.
            let line = scene.text(at: point)
            if on.count >= 12, line.count > on.count, line.lowercased().hasPrefix(on.lowercased().prefix(12)) {
                if matches(vendor, line), matches(ending, line) { found.append(.never(hands)) }
                if let risk = risk(in: line) { found.append(.ask(risk)) }
            }
            // Next to the words, but still on the button.
            if on.isEmpty, let risk = scene.near(point, 50, 16).filter({ $0.split(separator: " ").count <= 3 }).lazy.compactMap(risk).first { found.append(.ask(risk)) }
            if matches(yes, on) || !name.isEmpty && matches(yes, name) {
                // "Yes" means whatever the box around it asks.
                if let risk = worst(scene.near(point, 400, 240)) { found.append(.ask(risk)) }
                if let verdict = confirm(scene.typed, scene) { found.append(verdict) }
            }
            if let never = found.first(where: { if case .never = $0 { true } else { false } }) { return never }
            if found.contains(.ask("This can cost money.")) { return .ask("This can cost money.") }
            return found.first
        }
        func keyRules(_ keys: KeyPress) -> Verdict? {
            if keys.modifiers.contains("ctrl"), keys.modifiers.contains("alt") { return .never("Those keys belong to the stream or to Windows' security screen.") }
            if keys.modifiers.contains("win"), ["l", "p"].contains(keys.key) { return .never("That would lock or lose the PC's screen.") }
            if keys.modifiers == ["alt"], keys.key == "f4" { return .ask("This closes a window.") }
            if keys.key == "delete" || keys.key == "d" && keys.modifiers == ["ctrl"] { return .ask("This can delete something.") }
            if keys.key == "enter", keys.modifiers.contains("ctrl") { return .ask("This can send something in your name.") }
            if ["enter", "space"].contains(keys.key) || keys.modifiers == ["alt"] && keys.key.count == 1, let verdict = confirm(scene.typed, scene) { return verdict }
            return nil
        }
        // In "Save changes?" every letter is a button: "n" throws the changes away.
        func unsaved() -> Bool { scene.words.contains { matches(#"^\W*don.?t save\W*$"#, $0.text) } }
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
            if let risk = nearby.lazy.compactMap(risk).first { return .ask(risk) }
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
        // A page or document with no answer buttons in front just takes the text.
        let boxed = installer != nil || controls == nil || buttons.contains { matches(answers, $0) || matches(sure, $0) }
        if boxed, sureTexts.contains(where: { matches(sure, $0) }) {
            return .ask(worst(sureTexts) ?? "This can't be undone.")
        }
        // Enter does what the button would: sends the message, or presses what has the focus. A search typed on a shop's page is neither.
        if typed.isEmpty, buttons.contains(where: { matches(#"^\W*(pay|pay now|buy now|place (your )?order)\W*$"#, $0) }) {
            return .ask("This can cost money.")
        }
        // Many chats have no Send button: there the empty box says that this is a chat.
        let boxes = installer ?? (sureTexts + (controls?.all.map(\.name) ?? []))
        if let box = buttons.first(where: { matches(#"^\W*send\W*$"#, $0) })
            ?? boxes.first(where: { matches(#"^\W*(type|write) a message|^\W*message [@#]"#, $0) }) {
            return .ask(risk(in: box) ?? "This sends something in your name.")
        }
        if typed.isEmpty, buttons.contains(where: { matches(#"^\W*(post|publish|submit)\W*$"#, $0) }) {
            return .ask("This sends something in your name.")
        }
        guard buttons.contains(where: { matches(no, $0) }) else { return nil }
        return buttons.filter { $0.split(separator: " ").count <= 3 || $0.hasSuffix("?") }.lazy.compactMap(risk).first.map { .ask($0) }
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
