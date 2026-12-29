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

    private func formRefusal(_ answer: FormAnswer, view: AgentView) -> AgentResult {
        let said = answer.say.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.passwordSays("", said) {
            return refused(said.isEmpty ? "Passwords are for the owner to type." : said, view: view)
        }
        return cant(said.isEmpty ? "The helper could not do that." : said, view: view)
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
            view = try await takeLook()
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
                answer = try await helper.fillField(x: mark.middle.x, y: mark.middle.y, window: formWindow(view), text: text)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                return try await fillWithMouse(text, mark: mark, number: number, initial: initial, view: view, typeStep: typeStep, approved: approved)
            }
            if !answer.unsupported {
                if answer.done == true {
                    let after = try await settle(before: view)
                    if Self.passwordRefusal(in: after, mark: mark) != nil {
                        return did("I filled in the box. A password field is now on the screen.", before: initial, view: after, end: .cant)
                    }
                    let said = answer.match == true
                        ? "Filled in \(label). The box now says exactly that."
                        : "Filled in \(label), but the box holds something else now (some sites reformat it). Read it in the close-up."
                    return AgentResult(end: .did, say: said, view: after, changed: true)
                }
                if answer.done == false { return formRefusal(answer, view: view) }
            }
        }
        return try await fillWithMouse(text, mark: mark, number: number, initial: initial, view: view, typeStep: typeStep, approved: approved)
    }

    private func fillWithMouse(_ text: String, mark initialMark: AgentMark, number: Int, initial: AgentView, view initialView: AgentView,
                               typeStep: Step, approved: String?) async throws -> AgentResult {
        var view = initialView
        var mark = initialMark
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
        let focused = try await takeLook()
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
        try Task.checkCancellation()
        if replace {
            guard let selectAll = KeyPress("ctrl+a") else { return cant("I can't select the text in that box.", view: view) }
            try await pc.press(selectAll)
        }
        if text.isEmpty {
            guard let delete = KeyPress("delete") else { return cant("I can't clear that box.", view: view) }
            try await pc.press(delete)
        } else {
            try await pc.type(text)
        }
        if let end = text.lastIndex(of: "\n") { typed = String(text[text.index(after: end)...]) } else { typed = text }
        var said = text.isEmpty ? "Cleared the box" : (text.count <= 40 ? "Filled in \"\(Self.clip(text, 40))\"" : "Filled in \(text.count) characters")
        said += " in \(number)" + (mark.name.isEmpty ? "" : ", \(mark.name)")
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
        let wanted = rawWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return cant("Tell me which entry to pick.", view: initial) }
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

        if let helper = try await formHelper() {
            let answer: FormAnswer
            do {
                answer = try await helper.pickOption(x: mark.middle.x, y: mark.middle.y, window: formWindow(view), text: wanted)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                return try await pickWithMouse(wanted, mark: mark, label: label, fieldName: fieldName, view: view)
            }
            if !answer.unsupported {
                if answer.done == true {
                    let after = try await settle(before: view)
                    let said = answer.match == true
                        ? "Chose \(label) in \(fieldName)."
                        : "Chose \(label) in \(fieldName), but it now shows something else. Read it in the close-up."
                    return AgentResult(end: .did, say: said, view: after, changed: true)
                }
                if let options = answer.options { return cant(Self.missingChoice(wanted, options: options), view: view) }
                if answer.done == false { return formRefusal(answer, view: view) }
            }
        }
        return try await pickWithMouse(wanted, mark: mark, label: label, fieldName: fieldName, view: view)
    }

    private func pickWithMouse(_ wanted: String, mark: AgentMark, label: String, fieldName: String, view: AgentView) async throws -> AgentResult {
        try Task.checkCancellation()
        try await pc.click(mark.middle, button: .left, count: 1, hold: 0)
        try await rest(timings.settleFirst)
        let open = try await takeLook()
        guard Self.sameWork(view, open) else { return unexpected(open) }
        if let prompt = Self.newQuestion(in: open, after: view) { return cant(prompt, view: open) }
        let matches = open.marks.filter { Self.same($0.name, wanted) }
        if matches.count == 1 {
            let choice = matches[0]
            try Task.checkCancellation()
            try await pc.click(choice.middle, button: .left, count: 1, hold: 0)
            let settled = try await settle(before: open)
            return did("Chose \(label) in \(fieldName).", before: view, view: settled)
        }
        let head = matches.isEmpty ? "I can't find \(label) in \(fieldName)." : "I found \(matches.count) entries called \(label), so I can't tell which one."
        let standing = Self.standingThere(in: open, for: mark, from: view)
        let tail = standing.isEmpty ? " Nothing there matches it." : " What stands there: \(standing)."
        return cant(head + tail, view: open)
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
                answer = try await helper.setTick(x: mark.middle.x, y: mark.middle.y, window: formWindow(view), on: on)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                // The tick may be set although the answer got lost: look first, a second press would take it away.
                let fresh = try await takeLook()
                guard Self.sameWork(view, fresh) else { return unexpected(fresh) }
                guard let now = Self.toggledMark(mark, in: fresh), now.on != nil else {
                    return cant("I lost the helper's answer. Look in the close-up whether it is \(on ? "ticked" : "unticked"), then click it only if needed.", view: fresh)
                }
                return try await tickWithMouse(on, mark: now, name: name, initial: initial, view: fresh)
            }
            if !answer.unsupported {
                if answer.done == true {
                    let after = try await settle(before: view)
                    let said = answer.match == true
                        ? "\(on ? "Ticked" : "Unticked") \"\(Self.clip(name, 60))\"."
                        : "I tried to \(on ? "tick" : "untick") \"\(Self.clip(name, 60))\", but it shows the other state. Look in the close-up."
                    return AgentResult(end: .did, say: said, view: after, changed: true)
                }
                if answer.done == false { return formRefusal(answer, view: view) }
            }
        }
        return try await tickWithMouse(on, mark: mark, name: name, initial: initial, view: view)
    }

    private func tickWithMouse(_ on: Bool, mark: AgentMark, name: String, initial: AgentView, view: AgentView) async throws -> AgentResult {
        if mark.on == on {
            return did("It was already \(on ? "ticked" : "unticked").", before: initial, view: view)
        }
        try Task.checkCancellation()
        try await pc.click(mark.middle, button: .left, count: 1, hold: 0)
        let after = try await settle(before: view)
        let label = "\"\(Self.clip(name, 40))\""
        if let state = Self.toggledMark(mark, in: after)?.on {
            if state == on {
                return did("\(on ? "Ticked" : "Unticked") \(label).", before: view, view: after)
            }
            return did("I clicked \(label), but it is still \(state ? "on" : "off").", before: view, view: after, end: .cant)
        }
        return did("I clicked \(label). I can't see whether it is now \(on ? "on" : "off"). Look in the close-up.", before: view, view: after, end: .cant)
    }

    /// The same toggle after a click, though its on state has changed by now.
    static func toggledMark(_ old: AgentMark, in view: AgentView) -> AgentMark? {
        let boxes = view.marks.filter { $0.kind == old.kind && sameBox($0.box, old.box) }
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
