import CoreGraphics
import Foundation

/// Filling boxes, picking from lists and setting ticks: the helper first, else the mouse.
extension AgentHand {
    /// The helper when it knows the form acts; nil for no helper or an older one.
    private func formHelper() async throws -> (any Helper)? {
        guard let helper else { return nil }
        do {
            let lists = try await helper.lists()
            try Task.checkCancellation()
            return lists.can?.contains("fields") == true ? helper : nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func formWindow(_ view: AgentView) -> String { Self.front(view) ?? "" }

    /// The words now in the box, as the Guard knows them after filling a box.
    private func rememberTyped(_ text: String) {
        if let end = text.lastIndex(of: "\n") { typed = String(text[text.index(after: end)...]) } else { typed = text }
    }

    private enum FormAct { case fill, pick, tick, press }

    /// A mark that came from the helper's own control list brings its real name and kind along.
    private static func helperControl(for mark: AgentMark, in view: AgentView, act: FormAct) -> Control? {
        guard let list = view.sight.controls else { return nil }
        let size = view.sight.size
        let compatible = list.all.filter { c in
            c.enabled && controlPlainKind(c) == mark.kind
                && (AgentHand.sameBox(c.box, mark.box)
                    || AgentSamePlace.fieldsOverlap(c.box, mark.box)
                    || AgentSamePlace.boxesNearly(c.box, mark.box, size: size))
        }
        guard !compatible.isEmpty else { return nil }
        let inside = compatible.filter { $0.box.contains(mark.middle) || AgentHand.sameBox($0.box, mark.box) }
        let eligible = inside.filter { actAllows($0, act) }
        if case .press = act {
            guard !AgentEyes.onWords(mark.name).isEmpty else { return nil }
            return eligible.first { $0.box.contains(mark.middle) && alike(AgentEyes.cleanName($0.name), mark.name) }
        }
        if case .pick = act, eligible.isEmpty { return nil }
        let pool = !eligible.isEmpty ? eligible : (!inside.isEmpty ? inside : compatible)
        if pool.count == 1 { return pool[0] }
        let named = pool.filter { c in
            let clean = AgentEyes.cleanName(c.name)
            return !clean.isEmpty && (clean == mark.name || AgentEyes.sameText(clean, mark.name))
        }
        let choices = named.isEmpty ? pool : named
        return choices.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    }

    private static func controlPlainKind(_ c: Control) -> String? {
        let raw = c.kind.lowercased()
        var kind: String?
        switch raw {
        case "button", "splitbutton", "split button", "pushbutton": kind = "button"
        case "hyperlink", "link": kind = "link"
        case "edit", "textbox", "text field", "textfield", "document", "documentarea", "document area", "richtext", "textinput", "combobox", "combo box": kind = "field"
        case "checkbox", "check box": kind = "checkbox"
        case "switch", "togglebutton", "toggle button", "toggle": kind = "switch"
        case "tabitem", "tab", "tab item": kind = "tab"
        case "menuitem", "menu item": kind = "menu"
        case "listitem", "treeitem", "list item", "tree item": kind = "list"
        case "slider": kind = "slider"
        case "radiobutton", "radio button", "radio": kind = "radio"
        case "cell", "tablecell", "table cell", "datacell", "data cell", "dataitem", "data item": kind = "cell"
        default:
            if raw.contains("cell") || raw.contains("dataitem") || raw.contains("data item") { kind = "cell" }
            else if raw.contains("document") || raw.contains("textbox") || raw.contains("edit") { kind = "field" }
            else if raw.contains("checkbox") { kind = "checkbox" }
            else if raw.contains("switch") || raw.contains("toggle") { kind = "switch" }
            else if raw.contains("tab") { kind = "tab" }
            else if raw.contains("menuitem") || raw.contains("menu item") { kind = "menu" }
            else if raw.contains("listitem") || raw.contains("treeitem") || raw.contains("list item") { kind = "list" }
            else if raw.contains("hyperlink") || raw.contains("link") { kind = "link" }
            else if raw.contains("button") { kind = "button" }
        }
        if raw.contains("button"), c.on != nil, kind == "button" { kind = "switch" }
        return kind
    }

    private static func actAllows(_ control: Control, _ act: FormAct) -> Bool {
        let k = control.kind.lowercased()
        switch act {
        case .fill:
            return k.contains("edit") || k.contains("combo") || k.contains("document") || k.contains("textbox")
                || k.contains("text field") || k.contains("textfield") || k.contains("textinput") || k.contains("richtext")
                || k.contains("cell") || k.contains("dataitem") || k.contains("data item")
        case .pick:
            return k.contains("combo") || k == "list" || k.contains("list control")
        case .tick:
            return k.contains("checkbox") || k.contains("check box") || k.contains("radio") || k.contains("switch")
                || k.contains("toggle") || (k.contains("button") && control.on != nil)
        case .press:
            return pressKind(k) && controlPlainKind(control) != "switch"
                && !AgentEyes.onWords(AgentEyes.cleanName(control.name)).isEmpty
        }
    }

    /// A 409 means the screen changed under the act: look again, never use the mouse instead.
    private static func lookAgain(_ error: any Error) -> String? {
        let raw: String
        if let pilot = error as? PilotError, let text = pilot.errorDescription { raw = text }
        else { raw = error.localizedDescription }
        let said = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return said.range(of: "look again", options: .caseInsensitive) != nil ? said : nil
    }

    /// Before the mouse, a fresh look and the same mark again when the picture is over a second old.
    private func beforeMouse(_ mark: AgentMark, view: AgentView, relook: Bool) async throws -> (mark: AgentMark, view: AgentView, failure: AgentResult?) {
        guard relook || now().timeIntervalSince(currentAt) > 1 else { return (mark, view, nil) }
        let fresh = try await refreshed(view)
        guard Self.sameWork(view, fresh) else { return (mark, fresh, unexpected(fresh)) }
        if let prompt = Self.newQuestion(in: fresh, after: view) { return (mark, fresh, cant(prompt, view: fresh)) }
        guard let moved = Self.sameMark(mark, in: fresh, from: view),
              AgentSamePlace.sameAfterClick(old: mark, new: moved, oldView: view, newView: fresh) else {
            return (mark, fresh, missing(mark, in: fresh))
        }
        return (moved, fresh, nil)
    }

    private func formRefusal(_ answer: FormAnswer, view: AgentView) -> AgentResult {
        let said = answer.say.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.passwordSays("", said) {
            return refused(said.isEmpty ? "Passwords are for the owner to type." : said, view: view)
        }
        return cant(said.isEmpty ? "The helper could not do that." : said, view: view)
    }

    // MARK: Click

    static func pressKind(_ kind: String) -> Bool {
        ["button", "pushbutton", "splitbutton", "split button", "hyperlink", "link",
         "tabitem", "tab item", "tab", "menuitem", "menu item"].contains(kind)
    }

    static func pressableControl(for mark: AgentMark, in view: AgentView) -> Control? {
        guard ["button", "link", "tab", "menu"].contains(mark.kind) else { return nil }
        return helperControl(for: mark, in: view, act: .press)
    }

    private func checkPress(_ control: Control, at point: CGPoint, before: AgentView, now view: AgentView) -> AgentResult? {
        guard Self.sameFront(before, view) else { return unexpected(view) }
        if let question = Self.newQuestion(in: view, after: before) { return cant(question, view: view) }
        if let refusal = safetyRefusal(in: view, place: point, kind: control.kind, name: control.name, target: "") { return refusal }
        guard let here = Self.smallControlUnder(point, in: view), here.kind == control.kind,
              here.name == control.name, here.on == control.on, Self.sameBox(here.box, control.box) else {
            return cant(Self.changedPointSays, view: view)
        }
        return nil
    }

    private static func pressMoved(_ text: String) -> Bool {
        let said = text.lowercased()
        return ["look again", "another window", "no window is in front", "moved", "another one now",
                "not there any more", "no longer there"].contains { said.contains($0) }
    }

    /// A real mouse click first, as a person would. Only when that did nothing does the next click on the same control let
    /// Windows press it. nil continues with the usual settling and click report.
    func sendClick(at point: CGPoint, button: MouseButton, count: Int, control: Control?, in view: AgentView) async throws -> AgentResult? {
        func mouse() async throws -> AgentResult? {
            try Task.checkCancellation()
            try await pc.click(point, button: button, count: count, hold: 0)
            return nil
        }
        let last = mouseClick
        mouseClick = nil
        guard button == .left, count == 1, let helper, let control, control.enabled,
              Self.actAllows(control, .press), let window = Self.front(view) else { return try await mouse() }
        guard let last, last.dead, last.window == window, last.control.kind == control.kind,
              last.control.name == control.name, Self.sameBox(last.control.box, control.box) else {
            mouseClick = (control, window, false)
            return try await mouse()
        }
        if knownGames == nil {
            do { knownGames = try await helper.lists().games }
            catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        guard let knownGames, !Self.isGame(window, knownGames) else {
            if now().timeIntervalSince(currentAt) > timings.stale {
                let fresh = try await takeLook()
                if let stop = checkPress(control, at: point, before: view, now: fresh) { return stop }
            }
            return try await mouse()
        }

        try Task.checkCancellation()
        try await pc.hover(point)
        try await rest(min(0.08, timings.hover))
        // Its own highlight is no change, and the helper checks window, name and kind once more itself.
        let spot = AgentMark(number: 0, kind: control.kind, name: control.name, box: control.box)
        let resting = try await focusedLook(after: spot, before: view)
        if let stop = checkPress(control, at: point, before: view, now: resting) { return stop }
        let answer: FormAnswer
        do {
            try Task.checkCancellation()
            answer = try await helper.pressControl(x: point.x, y: point.y, window: window, name: control.name, kind: control.kind)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            let said = Self.reason(error)
            if Self.pressMoved(said) || Self.passwordSays("", said) {
                return formRefusal(FormAnswer(say: said, done: false), view: try await takeLook())
            }
            // Windows may have pressed it before the answer was lost.
            return nil
        }
        guard answer.done != true, answer.done == false || answer.unsupported else { return nil }
        let fresh = try await takeLook()
        if Self.pressMoved(answer.say) || Self.passwordSays("", answer.say) { return formRefusal(answer, view: fresh) }
        if let stop = checkPress(control, at: point, before: view, now: fresh) { return stop }
        return try await mouse()
    }

    // MARK: Fill

    func fillText(_ rawWords: String, mark initialMark: AgentMark, number: Int, view initial: AgentView) async throws -> AgentResult {
        guard rawWords.count <= 20_000 else {
            return cant("That text is too long to fill in at once. It can be at most 20,000 characters.", view: initial)
        }
        if let refusal = Self.passwordRefusal(in: initial, mark: initialMark) { return refused(refusal, view: initial) }
        let text = rawWords.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var view = initial
        var mark = initialMark
        let label = mark.name.isEmpty ? "the box" : "\"\(Self.clip(mark.name, 40))\""
        let say = Self.bar(.fill(text, mark: number), view: initial)
        let preview = text.isEmpty ? "Clear \(label)" : "Fill in \(label) with \"\(Self.clip(text, 40))\""
        let typeStep = Step(say: preview, move: .type(text, enter: false), risk: nil, note: nil)
        await on(say)
        if now().timeIntervalSince(currentAt) > timings.stale {
            view = try await refreshed(initial)
            guard Self.sameWork(initial, view) else { return unexpected(view) }
            if let prompt = Self.newQuestion(in: view, after: initial) { return cant(prompt, view: view) }
            if let reason = Self.passwordRefusal(in: view, mark: mark) { return refused(reason, view: view) }
        }
        let pass = try await guardStep(typeStep, view: view)
        if let end = pass.end { return end }
        view = pass.fresh ?? view
        guard let found = Self.sameMark(mark, in: view, from: initial) else { return missing(mark, in: view) }
        if let reason = Self.passwordRefusal(in: view, mark: found) { return refused(reason, view: view) }
        mark = found
        let approved = pass.approved

        if let helper = try await formHelper() {
            let answer: FormAnswer
            do {
                let control = Self.helperControl(for: mark, in: view, act: .fill)
                answer = try await helper.fillField(x: mark.middle.x, y: mark.middle.y, window: formWindow(view), text: text, name: control?.name, kind: control?.kind)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let again = Self.lookAgain(error) { return cant(again, view: view) }
                return try await fillWithMouse(text, mark: mark, number: number, initial: initial, view: view, typeStep: typeStep, approved: approved, relook: true)
            }
            if !answer.unsupported {
                if answer.done == true {
                    rememberTyped(text)
                    let after = try await settle(before: view)
                    if Self.passwordRefusal(in: after, mark: mark) != nil {
                        return did("I filled in the box. A password field is now on the screen.", before: initial, view: after, end: .cant)
                    }
                    return fillReadBack(answer, label: label, text: text, mark: mark, initial: initial, before: view, after: after)
                }
                if answer.done == false {
                    if Self.passwordSays("", answer.say) { return formRefusal(answer, view: view) }
                    if Self.readOnlySays(answer.say) { return cant(Self.readOnlyBox, view: view) }
                    return formRefusal(answer, view: view)
                }
            } else if Self.readOnlySays(answer.say) {
                return cant(Self.readOnlyBox, view: view)
            }
        }
        return try await fillWithMouse(text, mark: mark, number: number, initial: initial, view: view, typeStep: typeStep, approved: approved)
    }

    static let readOnlyBox = "Nobody can type into that box. If it opens a list, use pick with the entry's name."

    private static func readOnlySays(_ said: String) -> Bool {
        let text = said.lowercased()
        return text.contains("read only") || text.contains("read-only")
    }

    static func normalizeSpaces(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The helper's read-back is not the whole truth: the box may read back empty, old or cut.
    /// Judge the picture in the box after it settled, and say what is really there.
    private func fillReadBack(_ answer: FormAnswer, label: String, text: String, mark: AgentMark,
                              initial: AgentView, before: AgentView, after: AgentView) -> AgentResult {
        if answer.match == true {
            return AgentResult(end: .did, say: "Filled in \(label). The box now says exactly that.", view: after, changed: true)
        }
        let scope = (Self.sameMark(mark, in: after)?.box ?? mark.box).insetBy(dx: -0.012, dy: -0.01)
        let pieces = Self.candidates(in: after, box: scope, initial: before)
        let shown = Self.normalizeSpaces(pieces.joined(separator: " "))
        let target = Self.normalizeSpaces(text)
        if !shown.isEmpty, !target.isEmpty {
            let changed = handChanged(initial, after) || Self.front(initial) != Self.front(after)
                || !AgentEyes.difference(initial, after).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if shown == target {
                return AgentResult(end: .did, say: "Filled in \(label). The box now says exactly that.", view: after, changed: changed)
            }
            // An l read as an I is the reading's fault, not the box's. Other capitals are the box's.
            if shown.lowercased() != target.lowercased(), AgentEyes.sameText(shown, target) {
                return AgentResult(end: .did, say: "Filled in \(label). It looks right, check it in the close-up.", view: after, changed: changed)
            }
            if shown.count < target.count, target.hasPrefix(shown) {
                return AgentResult(end: .did, say: "Filled in \(label). The box shows only a part of it, and that part is right.", view: after, changed: changed)
            }
            return did("Filled in \(label), but the box holds something else now (some sites reformat it). Read it in the close-up.", before: initial, view: after)
        }
        return did("Filled in \(label). I could not read it back, look in the close-up.", before: initial, view: after)
    }

    private func fillWithMouse(_ text: String, mark initialMark: AgentMark, number: Int, initial: AgentView, view initialView: AgentView,
                               typeStep: Step, approved: String?, relook: Bool = false) async throws -> AgentResult {
        let checked = try await beforeMouse(initialMark, view: initialView, relook: relook)
        var view = checked.view
        var mark = checked.mark
        if let failure = checked.failure { return failure }
        if let reason = Self.passwordRefusal(in: view, mark: mark) { return refused(reason, view: view) }
        if text.isEmpty, !Self.selectsWholeField(mark, in: view) {
            return cant("I can't clear this box this way. It is not a box I can select and replace.", view: view)
        }
        let name = mark.name.isEmpty ? mark.kind : mark.name
        let click = Step(say: "Click \"\(name)\"", move: .click(mark.middle, .left, count: 1, on: AgentEyes.onWords(name)), risk: nil, note: nil)
        let check = try await guardStep(click, view: view)
        if let end = check.end { return end }
        let before = view
        view = check.fresh ?? view
        guard let ready = Self.sameMark(mark, in: view, from: before),
              AgentSamePlace.sameAfterClick(old: mark, new: ready, oldView: before, newView: view) else {
            return missing(mark, in: view)
        }
        if let reason = Self.passwordRefusal(in: view, mark: ready) { return refused(reason, view: view) }
        try Task.checkCancellation()
        try await pc.click(ready.middle, button: .left, count: 1, hold: 0)
        let focused = try await focusedLook(after: ready, before: view)
        guard Self.sameWork(view, focused) else { return unexpected(focused) }
        if let prompt = Self.newQuestion(in: focused, after: view) { return cant(prompt, view: focused) }
        if let reason = Self.passwordRefusal(in: focused, mark: ready) { return refused(reason, view: focused) }
        guard let field = Self.sameMark(ready, in: focused), field.box.contains(ready.middle) else {
            return missing(ready, in: focused)
        }
        let typing = try await guardStep(typeStep, view: focused, already: approved)
        if let end = typing.end { return end }
        view = typing.fresh ?? focused
        guard let still = Self.sameMark(field, in: view), still.box.contains(ready.middle) else { return missing(field, in: view) }
        mark = still
        if let reason = Self.passwordRefusal(in: view, mark: mark) { return refused(reason, view: view) }
        let replace = Self.selectsWholeField(ready, in: view)
        if text.isEmpty, !replace {
            return cant("I can't clear this box this way. It is not a box I can select and replace.", view: view)
        }
        try Task.checkCancellation()
        try checkTypingFocus()
        if replace {
            guard let selectAll = KeyPress("ctrl+a") else { return cant("I can't select the text in that box.", view: view) }
            try await pc.press(selectAll)
            try checkTypingFocus()
        }
        if text.isEmpty {
            guard let delete = KeyPress("delete") else { return cant("I can't clear that box.", view: view) }
            try await pc.press(delete)
        } else {
            try await pc.type(text)
        }
        rememberTyped(text)
        var said = text.isEmpty ? "Cleared the box" : (text.count <= 40 ? "Filled in \"\(Self.clip(text, 40))\"" : "Filled in \(text.count) characters")
        said += " in \(number)" + (mark.name.isEmpty ? "" : ", \(mark.name)")
        if !replace { said += ". This box can't be replaced as a whole: the words were added, and what it held before is still there" }
        let settled = try await settle(before: view)
        return fillReceipt(said + ".", in: settled, mark: mark, initial: initial, text: text)
    }

    /// Clicks Ctrl+A only on a field or combo box, never on a text mark, page or document.
    static func selectsWholeField(_ mark: AgentMark, in view: AgentView) -> Bool {
        let kind = mark.kind.lowercased()
        if kind == "text" || kind.contains("page") || kind.contains("document") || kind.contains("rich") { return false }
        if let list = view.sight.controls {
            let under = list.all.filter { $0.box.contains(mark.middle) || sameBox($0.box, mark.box) }
                .min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
            if let under {
                let k = under.kind.lowercased()
                if k.contains("document") || k.contains("rich") || k == "pane" { return false }
                return k.contains("edit") || k.contains("combo") || k.contains("textbox") || k.contains("text box")
                    || k.contains("textinput") || k.contains("text input")
            }
        }
        return kind == "field" || kind.contains("combo") || kind.contains("edit") || kind.contains("textbox")
    }

    private func fillReceipt(_ action: String, in final: AgentView, mark: AgentMark?, initial: AgentView, text: String,
                             end: AgentResult.End = .did) -> AgentResult {
        if Self.passwordRefusal(in: final, mark: mark) != nil {
            return did("I filled in the box. A password field is now on the screen.", before: initial, view: final, end: .cant)
        }
        let proof: String
        let outcome = typingOutcome(text: text, mark: mark, enter: false, initial: initial, beforeEnter: nil, final: final)
        switch outcome {
        case .seen: proof = " I can read it on the screen."
        case .partlySeen: proof = " The box shows only a part of it, and that part is right."
        case .missingLineBreak(let a, let b):
            proof = " NOT RIGHT: the line break between \"\(Self.clip(a, 30))\" and \"\(Self.clip(b, 30))\" is missing. Put only that right: click between them and press Enter, or clear it and type it again."
        case .movedOn: proof = " The window moved on after Enter."
        case .notSeen: proof = " NOT SEEN: I can't find the text on the screen. Read the close-up: if it is not there, click into the field and type again."
        case .unclear: proof = " I can't check this text by reading. Look at the close-up."
        }
        let answer = did(action + proof, before: initial, view: final, end: end)
        if outcome == .notSeen {
            let other = !AgentEyes.difference(initial, final).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || Self.front(initial) != Self.front(final) || !Self.sameWork(initial, final)
            if !other { return AgentResult(end: end, say: answer.say, view: answer.view, changed: false) }
        }
        return answer
    }

    // MARK: Pick

    func pickEntry(_ rawWords: String, mark initialMark: AgentMark, number: Int, view initial: AgentView) async throws -> AgentResult {
        // The hint mark has zero width, so read it before trimming.
        if rawWords.hasPrefix(AgentTalk.pickHintMark) {
            let body = String(rawWords.dropFirst(AgentTalk.pickHintMark.count))
            let hints = body.components(separatedBy: AgentTalk.pickHintMark)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return try await pickFromHint(hints, mark: initialMark, number: number, view: initial)
        }
        let wanted = rawWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else {
            return try await pickFromHint([], mark: initialMark, number: number, view: initial)
        }
        var view = initial
        var mark = initialMark
        let fieldName = mark.name.isEmpty ? "the list" : "\"\(Self.clip(mark.name, 40))\""
        let label = "\"\(Self.clip(wanted, 60))\""
        let on = AgentEyes.onWords([wanted, mark.name].filter { !$0.isEmpty }.joined(separator: " "))
        let guarded = Step(say: "Pick \(label) in \(fieldName)", move: .click(mark.middle, .left, count: 1, on: on), risk: nil, note: nil)
        let pass = try await guardStep(guarded, view: view)
        if let end = pass.end { return end }
        if let fresh = pass.fresh {
            let before = view
            view = fresh
            guard let moved = Self.sameMark(mark, in: fresh, from: before),
                  AgentSamePlace.sameAfterClick(old: mark, new: moved, oldView: before, newView: fresh) else {
                return missing(mark, in: fresh)
            }
            mark = moved
        }
        if let reason = Self.passwordRefusal(in: view, mark: mark) { return refused(reason, view: view) }
        if let refusal = AgentOwner.captchaRefusal(for: .pick(wanted, mark: number), marks: [number: mark], in: view) {
            return refused(refusal, view: view)
        }

        // The mark itself is an entry of an open list and it is the wanted one: click it.
        let namedEntry = AgentPickList.surelyEntry(mark) && Self.same(AgentPickList.displayName(mark), wanted)
        if namedEntry || AgentPickList.isOpenEntry(mark, named: wanted, in: view) {
            let box = AgentPickList.boxAbove(mark, in: view)
            let name = box.map { Self.clip(AgentPickList.displayName($0), 40) } ?? ""
            let where_ = name.isEmpty ? "the list" : "\"\(name)\""
            let chips = box.map { AgentPickList.chosenChips(in: view, box: $0.box, excluding: wanted) } ?? []
            return try await clickEntry(mark, wanted: wanted, label: label, fieldName: where_, box: box ?? mark, chips: chips, stepView: view, current: view)
        }

        if let helper = try await formHelper() {
            let answer: FormAnswer
            do {
                let control = Self.helperControl(for: mark, in: view, act: .pick)
                answer = try await helper.pickOption(x: mark.middle.x, y: mark.middle.y, window: formWindow(view), text: wanted, name: control?.name, kind: control?.kind)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let again = Self.lookAgain(error) { return cant(again, view: view) }
                return try await pickList(wanted, mark: mark, number: number, label: label, fieldName: fieldName, initial: view, relook: true)
            }
            if !answer.unsupported {
                if answer.done == true {
                    let after = try await settle(before: view)
                    let said = answer.match == true
                        ? "Chose \(label) in \(fieldName)."
                        : "Chose \(label) in \(fieldName), but it now shows something else. Read it in the close-up."
                    // The helper read the right value back: that counts, even when the picture is the same as before.
                    return answer.match == true ? AgentResult(end: .did, say: said, view: after, changed: true) : did(said, before: initial, view: after, end: .cant)
                }
                if let options = answer.options, !options.isEmpty { return cant(Self.missingChoice(wanted, options: options), view: view) }
                if answer.done == false {
                    if Self.passwordSays("", answer.say) { return formRefusal(answer, view: view) }
                    // No native list here: a list the page draws itself is next.
                    if !Self.noNativeList(answer.say) { return formRefusal(answer, view: view) }
                }
            }
        }
        return try await pickList(wanted, mark: mark, number: number, label: label, fieldName: fieldName, initial: view, relook: false)
    }

    /// Pick without words: read the entry from the fields that came along, or open the list and say what it shows.
    private func pickFromHint(_ hints: [String], mark: AgentMark, number: Int, view: AgentView) async throws -> AgentResult {
        let own = AgentPickList.displayName(mark)
        let isEntry = AgentPickList.surelyEntry(mark) && !own.isEmpty
        var rows = AgentPickList.entries(in: view, around: mark, appearedSince: nil, minCount: 1)
        let sure = rows.filter(AgentPickList.surelyEntry)
        if !sure.isEmpty { rows = sure }
        if isEntry, !rows.contains(where: { $0.number == mark.number && Self.sameBox($0.box, mark.box) }) {
            rows.append(mark)
        }
        if rows.isEmpty {
            return try await openPickList(mark: mark, number: number, view: view)
        }
        let matched = Self.hintMatches(entries: rows, in: view, box: mark, hints: hints)
        if matched.count == 1 {
            let name = AgentPickList.displayName(matched[0])
            if !name.isEmpty { return try await pickEntry(name, mark: mark, number: number, view: view) }
        }
        return cant(Self.hintListSays(matched.count > 1, names: AgentPickList.names(of: rows)), view: view)
    }

    private static func hintListSays(_ several: Bool, names: [String]) -> String {
        let head = several ? "I can't tell which entry you mean." : "Tell me which entry to pick."
        var shown: [String] = []
        for raw in names {
            let name = AgentEyes.cleanName(raw)
            if !name.isEmpty, !shown.contains(where: { same($0, name) }) { shown.append(name) }
            if shown.count == 25 { break }
        }
        guard !shown.isEmpty else { return head }
        return head + " The list shows: " + shown.map { "\"\($0)\"" }.joined(separator: ", ") + "."
    }

    /// The entries that the notes name, never a guess between several and never the value already shown.
    private static func hintMatches(entries: [AgentMark], in view: AgentView, box: AgentMark, hints: [String]) -> [AgentMark] {
        guard !hints.isEmpty else { return [] }
        let boxName = AgentHand.clean(AgentEyes.cleanName(AgentEyes.plain(box.name)))
        let boxIsEntry = AgentPickList.surelyEntry(box)
        let usable = hints.filter { hint in
            let h = AgentHand.clean(AgentEyes.cleanName(AgentEyes.plain(hint)))
            guard !h.isEmpty else { return false }
            guard !boxIsEntry, !boxName.isEmpty else { return true }
            return h != boxName && !AgentHand.fits(h, boxName) && !AgentHand.fits(boxName, h)
        }
        var hit: [AgentMark] = []
        for entry in entries {
            let name = AgentPickList.displayName(entry)
            guard !name.isEmpty, usable.contains(where: { hintNames($0, name: name) }) else { continue }
            if !hit.contains(where: { $0.number == entry.number && sameBox($0.box, entry.box) }) { hit.append(entry) }
        }
        if hit.count > 1 {
            let others = hit.filter { !isCurrentValue($0, in: view, box: box) }
            if !others.isEmpty, others.count < hit.count { return others }
        }
        if hit.count == 1, isCurrentValue(hit[0], in: view, box: box) { return [] }
        return hit
    }

    private static func hintNames(_ hint: String, name: String) -> Bool {
        let a = AgentHand.clean(AgentEyes.cleanName(AgentEyes.plain(hint)))
        let b = AgentHand.clean(name)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        guard b.count >= 2 else { return false }
        return AgentHand.fits(a, b)
    }

    private static func isCurrentValue(_ entry: AgentMark, in view: AgentView, box: AgentMark) -> Bool {
        if entry.number == box.number, sameBox(entry.box, box.box) { return false }
        let key = AgentHand.clean(AgentPickList.displayName(entry))
        guard !key.isEmpty else { return false }
        if AgentHand.clean(box.name) == key { return true }
        let area = box.box.insetBy(dx: -0.005, dy: -0.005)
        for m in view.marks where m.number != entry.number && m.number != box.number && area.contains(m.middle) {
            if AgentHand.clean(AgentEyes.cleanName(AgentEyes.plain(m.name))) == key { return true }
        }
        if let list = view.sight.controls {
            for c in list.all where area.contains(c.middle) {
                if AgentHand.clean(AgentEyes.cleanName(c.name)) == key { return true }
            }
        }
        return false
    }

    /// No words and no list in sight: click the box once, then say which entries it shows.
    private func openPickList(mark: AgentMark, number: Int, view: AgentView) async throws -> AgentResult {
        let fieldName = mark.name.isEmpty ? "the list" : "\"\(Self.clip(mark.name, 40))\""
        if let reason = Self.passwordRefusal(in: view, mark: mark) { return refused(reason, view: view) }
        if let refusal = AgentOwner.captchaRefusal(for: .pick("", mark: number), marks: [number: mark], in: view) {
            return refused(refusal, view: view)
        }
        let step = Step(say: "Open \(fieldName)", move: .click(mark.middle, .left, count: 1, on: AgentEyes.onWords(mark.name)), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        let before = pass.fresh ?? view
        guard let now = Self.sameMark(mark, in: before, from: view) else { return missing(mark, in: before) }
        try Task.checkCancellation()
        try await pc.click(now.middle, button: .left, count: 1, hold: 0)
        let looked = try await lookForList(before)
        guard Self.sameWork(before, looked) else { return unexpected(looked) }
        if let prompt = Self.newQuestion(in: looked, after: before) { return cant(prompt, view: looked) }
        var rows = AgentPickList.entries(in: looked, around: now, appearedSince: before, minCount: 1)
        let sure = rows.filter(AgentPickList.surelyEntry)
        if !sure.isEmpty { rows = sure }
        var names: [String] = []
        for raw in AgentPickList.names(of: rows) {
            let name = AgentEyes.cleanName(raw)
            if !name.isEmpty, !names.contains(where: { Self.same($0, name) }) { names.append(name) }
        }
        guard !names.isEmpty else {
            return cant("I opened \(fieldName), but I can't read any entry in the list. Look at the picture.", view: looked)
        }
        let shown = names.prefix(25).map { "\"\(Self.clip($0, 60))\"" }.joined(separator: ", ")
        return cant("I opened \(fieldName). The list shows: \(shown). Pick again with the name of the entry.", view: looked)
    }

    private static func noNativeList(_ said: String) -> Bool {
        let text = said.lowercased()
        return text.contains("no list") || text.contains("not a list") || text.contains("read only") || text.contains("read-only")
            || text.contains("there is no box") || text.contains("not in the list")
    }

    private func lookAfterChange(_ before: AgentView) async throws -> AgentView {
        if before.source != nil, let peeked = try await settleByPeeks(before: before, slow: false, quick: true) {
            return peeked
        }
        try await rest(timings.settleFirst)
        return try await takeLook()
    }

    /// The view after a click on a box, once something of the list shows or the time is up.
    private func lookForList(_ before: AgentView) async throws -> AgentView {
        if before.source != nil, let peeked = try await settleByPeeks(before: before, slow: false, quick: true) { return peeked }
        try await rest(timings.settleFirst)
        var seen = try await takeLook()
        var wait = 0.0
        while !handChanged(before, seen), wait < timings.settleAll {
            try Task.checkCancellation()
            try await rest(timings.settleAgain)
            wait += timings.settleAgain
            seen = try await takeLook()
        }
        return seen
    }

    private func pickList(_ wanted: String, mark markIn: AgentMark, number: Int, label: String, fieldName: String,
                          initial: AgentView, relook: Bool) async throws -> AgentResult {
        let checked = try await beforeMouse(markIn, view: initial, relook: relook)
        var current = checked.view
        let mark = checked.mark
        if let failure = checked.failure { return failure }
        if let reason = Self.passwordRefusal(in: current, mark: mark) { return refused(reason, view: current) }
        if let refusal = AgentOwner.captchaRefusal(for: .pick(wanted, mark: number), marks: [number: mark], in: current) {
            return refused(refusal, view: current)
        }
        let stepView = current
        var listWasOpen = false
        var openedByStep = false
        /// The view the list opened over: what stood there before is page, not list.
        var closedView: AgentView?
        func rows(in view: AgentView) -> [AgentMark] {
            let all = AgentPickList.entries(in: view, around: mark, appearedSince: closedView, minCount: 1)
            let real = all.filter(AgentPickList.surelyEntry)
            return real.isEmpty ? all : real
        }
        // Words and links stand below every box. Only real list entries prove that a list is already open.
        var listEntries = AgentPickList.entries(in: current, around: mark, appearedSince: nil, minCount: 2).filter(AgentPickList.surelyEntry)
        if listEntries.count < 2 { listEntries = [] }
        if listEntries.isEmpty {
            // One real entry already open: choose it, never click the box again and close the list.
            let single = AgentPickList.entries(in: current, around: mark, appearedSince: nil, minCount: 1).filter(AgentPickList.surelyEntry)
            if single.count == 1, case .one = AgentPickList.bestMatch(wanted, in: single) { listEntries = single }
        }
        if listEntries.isEmpty {
            // No list open yet: click the box once and take the new stacked entries as the list.
            openedByStep = true
            for turn in 0..<2 {
                let closed = current
                try Task.checkCancellation()
                try await pc.click(mark.middle, button: .left, count: 1, hold: 0)
                let looked = try await lookForList(closed)
                guard Self.sameWork(closed, looked) else { return unexpected(looked) }
                if let prompt = Self.newQuestion(in: looked, after: closed) { return cant(prompt, view: looked) }
                current = looked
                closedView = closed
                listEntries = rows(in: current)
                // The list was open already, drawn as plain words, and the click closed it: open it again.
                let gone = AgentPickList.entries(in: closed, around: mark, appearedSince: looked, minCount: 2)
                guard turn == 0, listEntries.isEmpty, gone.count >= 2 else { break }
                // Closing a list can move the form. Never repeat the click on its replacement.
                guard let box = Self.sameMark(mark, in: looked, from: closed), box.box.contains(mark.middle),
                      AgentSamePlace.sameAfterClick(old: mark, new: box, oldView: closed, newView: looked) else {
                    return missing(mark, in: looked)
                }
                if let reason = Self.passwordRefusal(in: looked, mark: box) { return refused(reason, view: looked) }
                if let refusal = AgentOwner.captchaRefusal(for: .pick(wanted, mark: number), marks: [number: box], in: looked) {
                    return refused(refusal, view: looked)
                }
            }
        }
        if !listEntries.isEmpty { listWasOpen = true }
        var seen = AgentPickList.names(of: listEntries)
        func note(_ rows: [AgentMark]) {
            for name in AgentPickList.names(of: rows) where !seen.contains(where: { Self.same($0, name) }) {
                if seen.count < 100 { seen.append(name) }
            }
        }
        func outcome(_ rows: [AgentMark]) -> (entry: AgentMark?, several: [AgentMark]?) {
            switch AgentPickList.bestMatch(wanted, in: rows) {
            case .one(let entry): return (entry, nil)
            case .several(let many): return (nil, many)
            case .none: return (nil, nil)
            }
        }
        var found = outcome(listEntries)

        // A search field of the list's own, when the entry is not among the visible rows.
        if found.entry == nil, found.several == nil, !listEntries.isEmpty,
           let search = AgentPickList.searchField(in: current, box: mark, entries: listEntries, since: closedView) {
            // In a search box a line break presses Enter and a tab leaves the box.
            guard !wanted.contains(where: { $0.isNewline || $0 == "\t" }) else {
                return cant("I can only search for one line at a time.", view: current)
            }
            let searchStep = Step(say: "Type \(label) in the list's search box", move: .click(search.middle, .left, count: 1, on: AgentEyes.onWords(search.name)), risk: nil, note: nil)
            let searched = try await guardStep(searchStep, view: current)
            if let end = searched.end { return end }
            let typeStep = Step(say: searchStep.say, move: .type(wanted, enter: false), risk: nil, note: nil)
            let typing = try await guardStep(typeStep, view: searched.fresh ?? current)
            if let end = typing.end { return end }
            let beforeTyping = typing.fresh ?? searched.fresh ?? current
            guard Self.sameWork(current, beforeTyping) else { return unexpected(beforeTyping) }
            guard let field = AgentPickList.searchField(in: beforeTyping, box: mark, entries: rows(in: beforeTyping), since: closedView),
                  Self.sameBox(search.box, field.box), Self.alike(search.name, field.name) else {
                return cant("The list changed before I could search it.", view: beforeTyping)
            }
            if let reason = Self.passwordRefusal(in: beforeTyping, mark: field) { return refused(reason, view: beforeTyping) }
            if let refusal = AgentOwner.captchaRefusal(for: .type(wanted, mark: field.number, enter: false),
                                                      marks: [field.number: field], in: beforeTyping) {
                return refused(refusal, view: beforeTyping)
            }
            if let reason = Self.passwordRefusal(in: beforeTyping, mark: mark) { return refused(reason, view: beforeTyping) }
            if let refusal = AgentOwner.captchaRefusal(for: .pick(wanted, mark: number), marks: [number: mark], in: beforeTyping) {
                return refused(refusal, view: beforeTyping)
            }
            try Task.checkCancellation()
            try await pc.click(field.middle, button: .left, count: 1, hold: 0)
            try Task.checkCancellation()
            try checkTypingFocus()
            try await pc.type(wanted)
            let looked = try await lookAfterChange(beforeTyping)
            guard Self.sameWork(beforeTyping, looked) else { return unexpected(looked) }
            if let prompt = Self.newQuestion(in: looked, after: beforeTyping) { return cant(prompt, view: looked) }
            current = looked
            listEntries = rows(in: current)
            note(listEntries)
            found = outcome(listEntries)
        } else if found.entry == nil, found.several == nil, !listEntries.isEmpty {
            // Scroll the list step by step until found, the rows stop changing, or 15 scrolls.
            var scrolls = 0
            while scrolls < 15, found.entry == nil, found.several == nil {
                try Task.checkCancellation()
                let point = AgentPickList.scrollPoint(entries: listEntries, box: mark)
                let scrollStep = Step(say: "Scroll the list", move: .scroll(point, down: true, notches: 3), risk: nil, note: nil)
                let scrolled = try await guardStep(scrollStep, view: current)
                if let end = scrolled.end { return end }
                try Task.checkCancellation()
                try await pc.scroll(at: point, down: true, notches: 3)
                scrolls += 1
                let looked = try await lookAfterChange(current)
                guard Self.sameWork(current, looked) else { return unexpected(looked) }
                if let prompt = Self.newQuestion(in: looked, after: current) { return cant(prompt, view: looked) }
                let oldSign = AgentPickList.signature(listEntries)
                let nextEntries = rows(in: looked)
                let newSign = AgentPickList.signature(nextEntries)
                current = looked
                listEntries = nextEntries
                note(nextEntries)
                found = outcome(nextEntries)
                if nextEntries.isEmpty || newSign == oldSign { break }
            }
        }

        if let entry = found.entry {
            var chips = AgentPickList.chosenChips(in: current, box: mark.box, excluding: wanted)
            for chip in AgentPickList.chosenChips(in: stepView, box: mark.box, excluding: wanted)
            where !chips.contains(where: { Self.same($0, chip) }) {
                chips.append(chip)
            }
            return try await clickEntry(entry, wanted: wanted, label: label, fieldName: fieldName, box: mark, chips: chips, stepView: stepView, current: current)
        }
        if let many = found.several {
            let names = AgentPickList.names(of: listEntries.isEmpty ? many : listEntries)
            let head = "I found \(many.count) entries called \(label), so I can't tell which one."
            let tail = names.isEmpty ? "" : " What stands there: " + names.map { "\"\(Self.clip($0, 60))\"" }.joined(separator: ", ") + "."
            return cant(head + tail, view: current)
        }
        let answer = Self.notFoundList(label, in: fieldName, names: seen)
        if openedByStep, listWasOpen {
            try Task.checkCancellation()
            if let escape = KeyPress("escape") {
                try await pc.press(escape)
                try await rest(timings.settleFirst)
                let closed = try await takeLook()
                if Self.sameWork(current, closed) { current = closed }
            }
        }
        return cant(answer, view: current)
    }

    static func notFoundList(_ label: String, in fieldName: String, names: [String]) -> String {
        let head = "I can't find \(label) in \(fieldName)."
        var shown: [String] = []
        for raw in names {
            let name = AgentEyes.cleanName(raw)
            if !name.isEmpty, !shown.contains(where: { same($0, name) }) { shown.append(name) }
            if shown.count == 25 { break }
        }
        guard !shown.isEmpty else { return head + " The list shows nothing else." }
        return head + " The list shows: " + shown.map { "\"\($0)\"" }.joined(separator: ", ") + "."
    }

    private static func chipsNote(_ chips: [String]) -> String {
        let quoted = chips.prefix(5).map { "\"\(clip($0, 40))\"" }
        guard !quoted.isEmpty else { return "" }
        if quoted.count == 1 { return " \(quoted[0]) is chosen there too." }
        return " " + quoted.dropLast().joined(separator: ", ") + " and \(quoted.last ?? "") are chosen there too."
    }

    private func clickEntry(_ entry: AgentMark, wanted: String, label: String, fieldName: String, box boxMark: AgentMark,
                            chips: [String], stepView: AgentView, current: AgentView) async throws -> AgentResult {
        let name = AgentPickList.displayName(entry)
        let pickStep = Step(say: "Choose \"\(Self.clip(name, 60))\"", move: .click(Self.clickPoint(for: entry, in: current), .left, count: 1, on: AgentEyes.onWords(name)), risk: nil, note: nil)
        let pass = try await guardStep(pickStep, view: current)
        if let end = pass.end { return end }
        let beforeClick = pass.fresh ?? current
        if let reason = Self.passwordRefusal(in: beforeClick, mark: boxMark) { return refused(reason, view: beforeClick) }
        if let refusal = AgentOwner.captchaRefusal(for: .pick(wanted, mark: boxMark.number), marks: [boxMark.number: boxMark], in: beforeClick) {
            return refused(refusal, view: beforeClick)
        }
        let ready: AgentMark?
        if boxMark.number == entry.number, Self.sameBox(boxMark.box, entry.box) {
            ready = Self.sameMark(entry, in: beforeClick, from: current)
        } else {
            ready = AgentPickList.stillThere(entry, in: beforeClick, around: boxMark)
        }
        guard let ready else {
            return cant("The list changed before I could choose \"\(Self.clip(name, 60))\".", view: beforeClick)
        }
        let point = Self.clickPoint(for: ready, in: beforeClick)
        if AgentSamePlace.isRowMark(ready, in: beforeClick), !Self.clear(point, for: ready, in: beforeClick) {
            return missing(ready, in: beforeClick)
        }
        try Task.checkCancellation()
        try await pc.click(point, button: .left, count: 1, hold: 0)
        let settled = try await settle(before: beforeClick)
        if let prompt = Self.newQuestion(in: settled, after: beforeClick) { return cant(prompt, view: settled) }
        // An entry just below the box may still be on screen even if the click did nothing.
        let scope = boxMark.box
        let size = settled.sight.size
        var pieces: [String] = []
        if size.width > 0, size.height > 0, !Self.sameBox(scope, entry.box) {
            pieces = settled.sight.words.filter {
                scope.contains(CGPoint(x: $0.box.midX / size.width, y: $0.box.midY / size.height))
            }.map(\.text)
        }
        // The new value often had the same name in the open list. Compare only inside the box.
        let old = (beforeClick.sight.controls?.all ?? []).filter { scope.contains($0.middle) }
        for control in settled.sight.controls?.all ?? [] where scope.contains(control.middle) {
            if !old.contains(where: { Self.same($0.name, control.name) }) {
                pieces.append(AgentEyes.cleanName(control.name))
            }
        }
        let tokens = Self.words(name.isEmpty ? wanted : name)
        if !tokens.isEmpty, Self.contains(tokens, in: pieces) {
            let changed = handChanged(stepView, settled) || Self.front(stepView) != Self.front(settled)
                || !AgentEyes.difference(stepView, settled).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return AgentResult(end: .did, say: "Chose \(label) in \(fieldName)." + Self.chipsNote(chips), view: settled, changed: changed)
        }
        if pieces.contains(where: { !Self.words($0).isEmpty }) {
            return did("I clicked \(label) in \(fieldName), but the box does not show that. Read it in the close-up.", before: stepView, view: settled, end: .cant)
        }
        return did("I clicked \(label) in \(fieldName), but I can't read the box to check it. Look in the close-up.", before: stepView, view: settled, end: .cant)
    }

    /// Follow the rows above or below the box. A nearby link may have the same name.
    static func pickCandidates(_ wanted: String, from old: AgentView, in open: AgentView, mark: AgentMark) -> [AgentMark] {
        let all = open.marks.filter { same($0.name, wanted) }
        guard !all.isEmpty else { return [] }
        func existed(_ m: AgentMark) -> Bool {
            old.marks.contains { o in
                o.kind == m.kind && same(o.name, m.name)
                    && (sameBox(o.box, m.box) || AgentSamePlace.samePlace(o.box, m.box))
            }
        }
        func isList(_ m: AgentMark) -> Bool { m.kind == "list" || m.kind == "cell" || m.kind == "text" }
        let column = open.marks.filter {
            isList($0) && $0.box.maxX > mark.box.minX && $0.box.minX < mark.box.maxX && !mark.box.contains($0.middle)
        }
        func rows(below: Bool) -> [AgentMark] {
            func gap(_ m: AgentMark) -> CGFloat {
                below ? m.box.minY - mark.box.maxY : mark.box.minY - m.box.maxY
            }
            let side = column.filter { ($0.box.midY > mark.box.midY) == below }.sorted { gap($0) < gap($1) }
            guard let first = side.first, gap(first) <= min(0.16, max(0.08, 2 * mark.box.height)) else { return [] }
            var entries = [first]
            for next in side.dropFirst() {
                if entries.contains(where: { $0.box.insetBy(dx: 0, dy: -0.03).intersects(next.box) }) {
                    entries.append(next)
                }
            }
            // A single row must have appeared right next to the box.
            if entries.count == 1, existed(first) || gap(first) > mark.box.height { return [] }
            return entries
        }
        let entries = rows(below: true) + rows(below: false)
        return all.filter { m in
            guard isList(m) else { return false }
            // Text in the box is its current value.
            if mark.box.contains(m.middle) { return m.kind != "text" }
            return entries.contains(m)
        }
    }

    static func missingChoice(_ wanted: String, options: [String]) -> String {
        var names: [String] = []
        for raw in options {
            let name = AgentEyes.cleanName(raw)
            if !name.isEmpty, !names.contains(name) { names.append(name) }
            if names.count == 40 { break }
        }
        let head = "I did not find \"\(clip(wanted, 60))\" in the list."
        guard !names.isEmpty else { return head + " The list shows nothing else." }
        return head + " The list shows: " + names.map { "\"\($0)\"" }.joined(separator: ", ") + "."
    }

    static func standingThere(in open: AgentView, for mark: AgentMark, from before: AgentView) -> String {
        let old = Set(before.marks.map { clean($0.name) })
        let appeared = open.marks.filter { !$0.name.isEmpty && !old.contains(clean($0.name)) }
        let area = mark.box.insetBy(dx: -0.18, dy: -0.35)
        let near = open.marks.filter { $0.number != mark.number && !$0.name.isEmpty && ($0.box.intersects(area) || area.contains($0.middle)) }
        var names: [String] = []
        for m in (appeared.isEmpty ? near : appeared) {
            let name = AgentEyes.cleanName(m.name)
            if !name.isEmpty, !names.contains(name) { names.append(name) }
            if names.count == 40 { break }
        }
        if names.isEmpty, let list = open.sight.controls {
            for c in list.all where c.box.intersects(area) || area.contains(c.middle) {
                let name = AgentEyes.cleanName(c.name)
                if !name.isEmpty, !names.contains(name) { names.append(name) }
                if names.count == 40 { break }
            }
        }
        return names.map { "\"\($0)\"" }.joined(separator: ", ")
    }

    // MARK: Tick

    func setTick(_ on: Bool, mark initialMark: AgentMark, number: Int, view initial: AgentView) async throws -> AgentResult {
        var view = initial
        var mark = initialMark
        let name = mark.name.isEmpty ? mark.kind : mark.name
        let step = Step(say: "\(on ? "Tick" : "Untick") \"\(Self.clip(name, 40))\"",
                        move: .click(mark.middle, .left, count: 1, on: AgentEyes.onWords(name)), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        if let fresh = pass.fresh {
            let before = view
            view = fresh
            guard let moved = Self.sameMark(mark, in: fresh, from: before),
                  AgentSamePlace.sameAfterClick(old: mark, new: moved, oldView: before, newView: fresh) else {
                return missing(mark, in: fresh)
            }
            mark = moved
        }
        if let helper = try await formHelper() {
            let answer: FormAnswer
            do {
                let control = Self.helperControl(for: mark, in: view, act: .tick)
                answer = try await helper.setTick(x: mark.middle.x, y: mark.middle.y, window: formWindow(view), on: on, name: control?.name, kind: control?.kind)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let again = Self.lookAgain(error) { return cant(again, view: view) }
                // The tick may be set although the answer got lost: look first, a second press would take it away.
                let fresh = try await takeLook()
                guard Self.sameWork(view, fresh) else { return unexpected(fresh) }
                if let prompt = Self.newQuestion(in: fresh, after: view) { return cant(prompt, view: fresh) }
                guard let now = Self.toggledMark(mark, in: fresh), now.on != nil,
                      mark.name.isEmpty || now.name.isEmpty || Self.alike(now.name, mark.name) else {
                    return cant("I lost the helper's answer. Look in the close-up whether it is \(on ? "ticked" : "unticked"), then click it only if needed.", view: fresh)
                }
                return try await tickWithMouse(on, mark: now, name: name, initial: initial, view: fresh)
            }
            if !answer.unsupported {
                if answer.done == true {
                    let after = try await settle(before: view)
                    if answer.match == true {
                        // The helper read the right value back: that counts, even when the picture is the same as before.
                        return AgentResult(end: .did, say: "\(on ? "Ticked" : "Unticked") \"\(Self.clip(name, 40))\".",
                                           view: after, changed: true)
                    }
                    return try await tickReport(on, mark: mark, name: name, before: view, after: after, helperMatched: false)
                }
                if answer.done == false { return formRefusal(answer, view: view) }
            }
        }
        return try await tickWithMouse(on, mark: mark, name: name, initial: initial, view: view)
    }

    private func tickWithMouse(_ on: Bool, mark initialMark: AgentMark, name: String, initial: AgentView, view initialView: AgentView,
                               relook: Bool = false) async throws -> AgentResult {
        let checked = try await beforeMouse(initialMark, view: initialView, relook: relook)
        let mark = checked.mark
        let view = checked.view
        if let failure = checked.failure { return failure }
        if mark.on == on {
            return did("It was already \(on ? "ticked" : "unticked").", before: initial, view: view)
        }
        try Task.checkCancellation()
        try await pc.click(mark.middle, button: .left, count: 1, hold: 0)
        let after = try await settle(before: view)
        return try await tickReport(on, mark: mark, name: name, before: view, after: after, helperMatched: false)
    }

    /// One true sentence about the state, read from a fresh view. Waits up to about a second for it to turn.
    private func tickReport(_ on: Bool, mark: AgentMark, name: String, before: AgentView, after: AgentView, helperMatched: Bool) async throws -> AgentResult {
        let label = "\"\(Self.clip(name, 40))\""
        var view = after
        guard Self.sameWork(before, view) else { return unexpected(view) }
        if let prompt = Self.newQuestion(in: view, after: before) { return cant(prompt, view: view) }
        var state = Self.toggledMark(mark, in: view)?.on
        if state != on {
            let start = ContinuousClock.now
            let limit = min(1.0, max(0.05, timings.settleAll))
            let minPolls = limit < 0.2 ? 6 : 0
            var polls = 0
            while state != on, polls < 12 {
                try Task.checkCancellation()
                let spent = Self.elapsed(start)
                if spent >= limit, polls >= minPolls { break }
                let pause = min(limit < 0.2 ? 0.01 : 0.08, max(0, limit - spent))
                if pause > 0 { try await rest(pause) }
                polls += 1
                let fresh = try await takeLook()
                guard Self.sameWork(view, fresh) || Self.sameWork(before, fresh) else { return unexpected(fresh) }
                if let prompt = Self.newQuestion(in: fresh, after: view) { return cant(prompt, view: fresh) }
                view = fresh
                state = Self.toggledMark(mark, in: view)?.on
            }
        }
        let changed = handChanged(before, view) || Self.front(before) != Self.front(view)
            || !AgentEyes.difference(before, view).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let state {
            if state == on {
                let said = "\(on ? "Ticked" : "Unticked") \(label)."
                return AgentResult(end: .did, say: said, view: view, changed: changed || helperMatched)
            }
            let said = "I clicked \(label), but it is still \(state ? "on" : "off")."
            return AgentResult(end: .cant, say: said, view: view, changed: changed)
        }
        let said = "I clicked \(label). I can't see whether it is now \(on ? "on" : "off"). Look in the close-up."
        return AgentResult(end: .cant, say: said, view: view, changed: changed)
    }

    /// The same toggle after a click, though its on state has changed by now.
    static func toggledMark(_ old: AgentMark, in view: AgentView) -> AgentMark? {
        // Expanding a section can put another switch in the old place.
        let boxes = view.marks.filter {
            $0.kind == old.kind && sameBox($0.box, old.box) && !AgentSamePlace.namesClearlyDiffer($0.name, old.name)
        }
        let clearBoxes = boxes.filter { clear($0.middle, for: $0, in: view) }
        if clearBoxes.count == 1 { return clearBoxes[0] }
        if boxes.count == 1 { return boxes[0] }
        let named = view.marks.filter { m in
            m.kind == old.kind && !m.name.isEmpty && alike(m.name, old.name)
                && distance(m.middle, old.middle) <= 0.05 && clear(m.middle, for: m, in: view)
        }
        return named.count == 1 ? named[0] : nil
    }
}

extension AgentHand {
    func rememberDeadClick(_ control: Control, window: String) { mouseClick = (control, window, true) }
}
