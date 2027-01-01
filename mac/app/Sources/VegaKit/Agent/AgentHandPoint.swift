import CoreGraphics
import Foundation
import ImageIO

/// Pointing by x and y on the whole screen or the newest close-up, and looking closer at a place.
extension AgentHand {
    static let changedPointSays = "The screen changed at that place. Look at the new picture and point again."

    /// A list, cell or text mark with exactly this name, for suggesting a double_click.
    static func onScreenNamed(_ name: String, in view: AgentView) -> AgentMark? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        return view.marks.first { mark in
            let kind = mark.kind.lowercased()
            guard kind == "list" || kind == "cell" || kind == "text" else { return false }
            return mark.name == wanted || same(mark.name, wanted)
        }
    }

    /// The place on the whole screen in 0...1. nil when picture 2 is asked without a close-up.
    func screenPoint(for point: AgentPoint) -> CGPoint? {
        let sx = min(1, max(0, CGFloat(point.x) / 1000))
        let sy = min(1, max(0, CGFloat(point.y) / 1000))
        switch point.picture {
        case 1:
            return CGPoint(x: sx, y: sy)
        case 2:
            guard let area = lastCloseUpArea else { return nil }
            return CGPoint(x: min(1, max(0, area.minX + sx * area.width)),
                           y: min(1, max(0, area.minY + sy * area.height)))
        default:
            return nil
        }
    }

    enum PlaceCheck: Equatable { case fits, use(AgentDo), clash(String) }

    /// When the name confirms the number, a miss on the picture doesn't matter.
    func checkPlace(_ point: AgentPoint, for act: AgentDo, in view: AgentView) -> PlaceCheck {
        let last = clashedMark
        clashedMark = nil
        guard let number = AgentTarget.markNumber(in: act), let mark = view.marks.first(where: { $0.number == number }),
              let place = screenPoint(for: point) else { return .fits }
        let again = last.map { $0.number == number && $0.name == mark.name && Self.sameBox($0.box, mark.box) } ?? false
        let size = view.sight.size.width > 0 && view.sight.size.height > 0 ? view.sight.size : CGSize(width: 1280, height: 720)
        let name = AgentEyes.cleanName(mark.name)
        let target = point.target.trimmingCharacters(in: .whitespacesAndNewlines)
        // A small icon without a name is only known by its picture: the place decides, after a close-up.
        if AgentEyes.nameless(name), mark.box.width < 0.035 {
            if !target.isEmpty, !AgentEyes.nameless(target) { return .use(.point(point)) }
            let others = view.marks.contains { $0.number != number && $0.box.width < 0.035 && AgentEyes.nameless(AgentEyes.cleanName($0.name)) }
            if others, !again {
                clashedMark = mark
                return .clash("Not done: several things here have no name. Say in target what the one you mean is, like \"red heart icon\", with its x and y.")
            }
        }
        let near = mark.box.insetBy(dx: -0.008, dy: -0.008 * size.width / size.height)
        guard near.contains(place) else {
            let named = !name.isEmpty && !AgentEyes.nameless(name)
            if named, Self.sameThing(target, name) { return .fits }
            let specific = !target.isEmpty && !AgentEyes.nameless(target)
                && target.range(of: #"(?i)^(the |a |an )?(button|icon|link|tab|menu|field|box|item|text)$"#, options: .regularExpression) == nil
            if named && specific {
                if AgentTarget.fits(target, name), !view.marks.contains(where: { Self.sameThing(target, $0.name) }) { return .fits }
            } else if again { return .fits }
            clashedMark = mark
            let there = Self.markUnder(place, in: view)
            let what = there.map { "number \($0.number), \"\(Self.quoted(AgentEyes.cleanName($0.name)))\"" } ?? "nothing of the list"
            return .clash("Not done: number \(number), \"\(Self.quoted(AgentEyes.cleanName(mark.name)))\", is at \(Int((mark.box.midX * 1000).rounded())),\(Int((mark.box.midY * 1000).rounded())), but x and y point at \(what). Look which one is really meant, then give number and place of the same thing, or only x and y.")
        }
        return .fits
    }

    func runPoint(_ act: AgentDo, original: AgentView, view: AgentView) async throws -> AgentResult {
        guard case .point(let point) = act else { return cant("That place cannot be used here.", view: view) }
        guard var place = screenPoint(for: point) else {
            return cant(point.picture == 2
                ? "There is no close-up from the newest answer. Point on the whole screen with picture 1."
                : "picture must be 1 for the whole screen or 2 for the close-up.", view: view)
        }
        // After a close-up she often gives the right place as it is on the whole screen, but says picture 2.
        if point.picture == 2, let last = checkedPlace {
            let whole = CGPoint(x: CGFloat(point.x) / 1000, y: CGFloat(point.y) / 1000)
            let apart = abs(place.x - last.x) > 0.01 || abs(place.y - last.y) > 0.018
            if !askedPicture, apart, abs(whole.x - last.x) < 0.016, abs(whole.y - last.y) < 0.028 {
                askedPicture = true
                lastFocus = last
                return AgentResult(end: .did, say: "Not clicked yet: these are the numbers of the whole screen. Do you mean the place where the mouse rests? Then call act again with picture 1. Another place in the close-up: count x and y from 0 to 1000 across the close-up itself, with picture 2.",
                                   view: view, changed: false, closeUpArea: lastCloseUpArea)
            }
        }
        askedPicture = false
        // b) The place changed since the picture the AI got last. Pointed at again after a fresh picture, it is a
        // place that always moves, like a video or a game: then the point counts.
        let moves = movingPlace.map { abs($0.x - place.x) < 0.03 && abs($0.y - place.y) < 0.03 } ?? false
        movingPlace = nil
        if !moves, Self.screenChangedAt(place, old: original, new: view) {
            movingPlace = place
            return cant(Self.changedPointSays, view: view)
        }
        let stays = checkedPlace.map { abs($0.x - place.x) < 0.012 && abs($0.y - place.y) < 0.02 } ?? false
        let target = point.target.trimmingCharacters(in: .whitespacesAndNewlines)
        var markUnder = Self.markUnder(place, in: view)
        // A hair beside the one thing of that name: that thing is meant.
        if markUnder == nil, let one = Self.onlyFit(target, in: view), one.box.width < 0.3, one.box.height < 0.12,
           one.box.insetBy(dx: -0.012, dy: -0.018).contains(place) {
            markUnder = one
            place = Self.clickPoint(for: one, in: view)
        }
        let controlUnder = Self.smallControlUnder(place, in: view)
        var markNamed = markUnder.flatMap { mark -> (mark: AgentMark, name: String)? in
            let name = AgentEyes.cleanName(mark.name)
            return !name.isEmpty && !AgentEyes.nameless(name) ? (mark, name) : nil
        }
        var controlNamed = controlUnder.flatMap { control -> String? in
            let name = AgentEyes.cleanName(control.name)
            return !name.isEmpty && !AgentEyes.nameless(name) ? name : nil
        }
        let appRead = Self.appName(at: place, control: controlUnder, in: view)
        let underName = Self.combinedName(appRead, markNamed?.name ?? "")

        // e) All safety checks of a normal click, at the real place.
        if let refusal = safetyRefusal(in: view, place: place, kind: controlUnder?.kind ?? markUnder?.kind ?? "", name: underName, target: target) {
            return refusal
        }

        // A row, a cell, a card or a text holds more than its name says: the small thing pointed at may be one of its
        // parts that Windows does not name, like the bin at the end of a mail. Then the exact place counts, not the row.
        // Only when the wish names another thing of the list is the place wrong.
        var inside = false
        if let named = markNamed, Self.holdsMore(named.mark), !Self.sameThing(target, named.name) {
            let fits = AgentTarget.fits(target, named.name)
            if fits ? named.mark.kind.lowercased() != "text" : Self.onlyFit(target, in: original) == nil {
                inside = true
                markNamed = nil
                if controlNamed.map({ AgentEyes.sameText($0, named.name) }) == true { controlNamed = nil }
            }
        }

        // c) A thing under the point with another clear name.
        if let markNamed {
            guard AgentTarget.fits(target, markNamed.name) else {
                return cant(Self.wrongPlace(markNamed.name, target: target, in: original), view: view)
            }
            let result: AgentResult
            if point.action == .hover {
                result = try await hover(mark: markNamed.mark, number: markNamed.mark.number, view: view)
            } else {
                let freshCheck: (AgentView) -> String? = { fresh in
                    !moves && Self.screenChangedAt(place, old: original, new: fresh) ? Self.changedPointSays : nil
                }
                result = try await click(mark: markNamed.mark, number: markNamed.mark.number,
                                         double: point.action == .double, right: point.action == .right,
                                         view: view, freshCheck: freshCheck)
            }
            lastFocus = Self.clickPoint(for: markNamed.mark, in: view)
            if result.end == .did, point.action != .hover, Self.front(view) == lastKnownFront {
                lastClicked = markNamed.mark
                fieldText = ""
                if point.action == .click, Self.typableKind(markNamed.mark.kind) || markNamed.mark.kind == "text" {
                    needsFieldClick = false
                }
            }
            return result
        }
        if let controlNamed, !AgentTarget.fits(target, controlNamed) {
            return cant(Self.wrongPlace(controlNamed, target: target, in: original), view: view)
        }

        // d) Something without a name on the whole picture that looks small: show a close-up first.
        if point.picture == 1, controlNamed == nil,
           Self.needsCloseUp(place, in: view, target: target, control: inside ? nil : controlUnder) {
            // The close-up of this very place was just looked at and she stays with it: then it counts.
            if !stays {
                // Resting the mouse on an icon makes most programs show its name, as for a person.
                try await pc.hover(place)
                try await rest(timings.hover * 1.6)
                let resting = try await takeLook()
                // A window or a question can appear while the mouse rests there.
                guard Self.sameWork(view, resting) else { return unexpected(resting) }
                if let question = Self.newQuestion(in: resting, after: view) { return cant(question, view: resting) }
                lastFocus = place
                checkedPlace = place
                checkedWords = Self.poppedUp(at: place, before: view, after: resting)
                // Measured: her first answer is nearly always right, and asking "are you sure?" talks her out of it. Only
                // a name that pops up and says something else is a doubt, or a small part of a row, like the bin of a mail.
                let same = Self.smallControlUnder(place, in: resting)?.box == controlUnder?.box
                if !inside, same, checkedWords.isEmpty || AgentTarget.fits(target, checkedWords) {
                    // A place that always moves stays one while the owner is asked.
                    movingPlace = moves ? place : nil
                    return try await runPoint(act, original: resting, view: resting)
                }
                let area = AgentCloseUp.fixedArea(around: place)
                let said = "Not clicked yet: this is too small to be sure. The mouse rests there now and picture 2 is a close-up of that place: read the name that popped up, if there is one. Is it \"\(Self.quoted(target))\"? Then call act now with the same x and y and picture 1 again. If not, call act with the right place."
                return AgentResult(end: .did, say: said, view: resting, changed: false, closeUpArea: area)
            }
        }
        checkedPlace = nil

        let button: MouseButton = point.action == .right ? .right : .left
        let count = point.action == .double ? 2 : 1
        let verb: String
        switch point.action {
        case .hover: verb = "Pointed at"
        case .double: verb = "Double-clicked"
        case .right: verb = "Right-clicked"
        case .click: verb = "Clicked"
        }
        let shown = Self.quoted(target)
        let sayBase = point.action == .hover ? "Pointed at \"\(shown)\"." : "\(verb) at \"\(shown)\"."
        let stepSay: String
        switch point.action {
        case .hover: stepSay = "Point at \"\(shown)\""
        case .double: stepSay = "Double-click \"\(shown)\""
        case .right: stepSay = "Right-click \"\(shown)\""
        case .click: stepSay = "Click \"\(shown)\""
        }
        // What the program itself calls the icon counts for the safety question too.
        let placed = stays ? Self.combinedName(appRead, checkedWords) : appRead
        let guardName = guardPlaceName(appRead: placed, target: target, place: place, action: point.action, say: stepSay, in: view)
        let move: Move
        if point.action == .hover {
            move = .hover(place, on: guardName)
        } else {
            move = .click(place, button, count: count, on: guardName)
        }
        let step = Step(say: stepSay, move: move, risk: nil, note: nil, target: target)
        let slow = point.action == .click && Self.isButtonKind(markUnder, control: controlUnder)
        if slow, let controlNamed, repeatsSubmit(controlNamed, in: view) {
            return refused(Self.slowUnchanged, view: view)
        }
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        var before = view
        if let fresh = pass.fresh {
            if !moves, Self.screenChangedAt(place, old: original, new: fresh) {
                return cant(Self.changedPointSays, view: fresh)
            }
            let freshControl = Self.smallControlUnder(place, in: fresh)
            if point.action == .click, controlNamed != nil, let controlUnder, Self.pressKind(controlUnder.kind),
               freshControl?.name != controlUnder.name || freshControl?.kind != controlUnder.kind {
                return cant(Self.changedPointSays, view: fresh)
            }
            let freshRead = Self.appName(at: place, control: freshControl, in: fresh)
            let freshName = Self.combinedName(freshRead, markNamed?.name ?? "")
            if let refusal = safetyRefusal(in: fresh, place: place, kind: freshControl?.kind ?? markUnder?.kind ?? "", name: freshName, target: target) {
                return refusal
            }
            before = fresh
        }
        try Task.checkCancellation()
        if point.action == .hover {
            try await pc.hover(place)
            let after: AgentView
            if before.source != nil, let peeked = try await settleByPeeks(before: before, slow: false, quick: true) {
                after = peeked
            } else {
                try await rest(timings.hover)
                after = try await takeLook()
            }
            lastFocus = place
            return did(sayBase, before: before, view: after)
        }
        let control = controlNamed == nil ? nil : controlUnder
        if let stop = try await sendClick(at: place, button: button, count: count, control: control, in: before) { return stop }
        let settled = try await settle(before: before, slow: slow, near: nil)
        lastFocus = place
        let result = did(sayBase, before: before, view: settled, unchanged: slow ? Self.slowUnchanged : nil)
        if slow, let controlNamed { rememberSubmit(controlNamed, changed: result.changed, in: settled) }
        if !result.changed { mouseClick?.dead = true }
        if result.end == .did, Self.front(before) == lastKnownFront {
            let kind = markUnder?.kind ?? controlUnder?.kind ?? ""
            lastClicked = AgentMark(number: 0, kind: kind, name: placed.isEmpty ? target : placed,
                                    box: CGRect(x: place.x, y: place.y, width: 0, height: 0))
            fieldText = ""
            if point.action == .click, Self.typableKind(kind) || kind == "text" {
                needsFieldClick = false
            }
        }
        return result
    }

    /// look_close: a fixed close-up of a third of the screen around a place or mark, with no click.
    func lookClose(x: Int?, y: Int?, mark: Int?, original: AgentView, view: AgentView) async throws -> AgentResult {
        var place: CGPoint
        var name = ""
        var number: Int?
        if let mark {
            guard let old = original.marks.first(where: { $0.number == mark }) else {
                return cant("There is no number \(mark) in the newest picture.", view: view)
            }
            let fresh = Self.sameMark(old, in: view, from: original)
            place = (fresh ?? old).middle
            name = old.name
            number = mark
        } else if let x, let y {
            place = CGPoint(x: min(1, max(0, CGFloat(x) / 1000)), y: min(1, max(0, CGFloat(y) / 1000)))
        } else {
            return cant("look_close needs x and y from 0 to 1000, or mark.", view: view)
        }
        let area = AgentCloseUp.fixedArea(around: place)
        lastFocus = place
        let say: String
        if let number {
            say = name.isEmpty ? "Looked closer at \(number)." : "Looked closer at \(number), \(name)."
        } else {
            say = "Looked closer at that place."
        }
        return AgentResult(end: .did, say: say, view: view, changed: false, closeUpArea: area)
    }

    // MARK: What lies under a place

    /// The words that are new right beside a place, like the little label of an icon under the mouse.
    static func poppedUp(at place: CGPoint, before: AgentView, after: AgentView) -> String {
        let size = after.sight.size
        guard size.width > 0, size.height > 0 else { return "" }
        let around = CGRect(x: place.x - 0.12, y: place.y - 0.09, width: 0.24, height: 0.18)
        let old = Set(before.sight.words.map { $0.text.lowercased() })
        let new = after.sight.words.filter { word in
            around.contains(CGPoint(x: word.box.midX / size.width, y: word.box.midY / size.height)) && !old.contains(word.text.lowercased())
        }
        return String(new.map(\.text).joined(separator: " ").prefix(80))
    }

    static func markUnder(_ place: CGPoint, in view: AgentView) -> AgentMark? {
        view.marks.filter { $0.box.contains(place) }.min { a, b in
            let aa = a.box.width * a.box.height, ab = b.box.width * b.box.height
            if aa != ab { return aa < ab }
            return a.number < b.number
        }
    }

    static func smallControlUnder(_ place: CGPoint, in view: AgentView) -> Control? {
        guard let list = view.sight.controls else { return nil }
        return (list.all + list.taskbar).filter { control in
            let kind = control.kind.lowercased()
            return control.enabled && control.box.contains(place)
                && (Controls.smallKinds.contains(kind) || kind == "radio" || pressKind(kind))
        }.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    }

    /// What the app itself reads at or next to the place: control name, else the OCR words there.
    static func appName(at place: CGPoint, control: Control?, in view: AgentView) -> String {
        if let control {
            let name = AgentEyes.cleanName(control.name)
            if !name.isEmpty { return name }
        }
        if let list = view.sight.controls {
            let under = (list.all + list.taskbar).filter { $0.enabled && $0.box.contains(place) }
                .min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
            if let under {
                let name = AgentEyes.cleanName(under.name)
                if !name.isEmpty { return name }
            }
        }
        let size = view.sight.size
        guard size.width > 0, size.height > 0 else { return "" }
        let pixel = CGPoint(x: place.x * size.width, y: place.y * size.height)
        let words = view.sight.words.filter { $0.box.insetBy(dx: -8, dy: -8).contains(pixel) }
            .map { AgentEyes.cleanName($0.text) }.filter { !$0.isEmpty }
        return words.joined(separator: " ")
    }

    static func needsCloseUp(_ place: CGPoint, in view: AgentView, target: String, control: Control?) -> Bool {
        if bigCanvasFits(target, place: place, in: view) { return false }
        guard let control else { return true }
        return control.box.width < 0.035
    }

    static let canvasKinds = ["canvas", "picture", "image", "photo", "drawing", "video", "pane", "document", "map", "chart"]

    static func bigCanvasFits(_ target: String, place: CGPoint, in view: AgentView) -> Bool {
        for mark in view.marks where mark.box.contains(place) && mark.box.width > 0.15 {
            if canvasKinds.contains(where: { mark.kind.lowercased().contains($0) }), AgentTarget.fits(target, mark.name) { return true }
        }
        for control in (view.sight.controls?.all ?? []) + (view.sight.controls?.taskbar ?? []) {
            guard control.enabled, control.box.contains(place), control.box.width > 0.15 else { continue }
            if canvasKinds.contains(where: { control.kind.lowercased().contains($0) }), AgentTarget.fits(target, control.name) { return true }
        }
        return false
    }

    static func wrongPlace(_ name: String, target: String, in original: AgentView) -> String {
        let said = "That place is \"\(quoted(name))\", not \"\(quoted(target))\"."
        if let one = onlyFit(target, in: original) {
            return said + " \"\(quoted(AgentEyes.cleanName(one.name)))\" is number \(one.number)."
        }
        return said + " If that is the thing you mean, give \"\(quoted(name))\" as target. If not, use look_close there."
    }

    /// The one thing of the list that fits what is meant, nil when none or several do.
    static func onlyFit(_ target: String, in view: AgentView) -> AgentMark? {
        let fits = view.marks.filter { mark in
            let n = AgentEyes.cleanName(mark.name)
            guard !n.isEmpty, !AgentEyes.nameless(n) else { return false }
            return AgentTarget.fits(target, n)
        }
        return fits.count == 1 ? fits[0] : nil
    }

    static func sameThing(_ target: String, _ name: String) -> Bool {
        AgentEyes.sameText(target, name) || AgentEyes.sameReading(target, name) || same(target, name)
    }

    /// Things with room for parts of their own: rows, cells, texts, and big cards and areas of any kind.
    static func holdsMore(_ mark: AgentMark) -> Bool {
        ["list", "cell", "text"].contains(mark.kind.lowercased()) || (mark.box.width > 0.12 && mark.box.height > 0.06)
    }

    // MARK: Safety checks at a place

    func safetyRefusal(in view: AgentView, place: CGPoint, kind: String, name: String, target: String) -> AgentResult? {
        let synthetic = AgentMark(number: 0, kind: kind, name: name.isEmpty ? target : name,
                                  box: CGRect(x: place.x, y: place.y, width: 0, height: 0))
        if let why = Self.passwordRefusal(in: view, mark: synthetic) {
            return refused(why, view: view)
        }
        if let why = AgentOwner.captchaClickRefusal(at: place, name: Self.combinedName(name, target), in: view.sight) {
            return refused(why, view: view)
        }
        return nil
    }

    /// The name handed to Guard: the app's own reading and the target, the stricter of the two.
    func guardPlaceName(appRead: String, target: String, place: CGPoint, action: AgentPoint.Action, say: String, in view: AgentView) -> String {
        let app = appRead.trimmingCharacters(in: .whitespacesAndNewlines)
        let want = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if want.isEmpty || AgentEyes.sameText(app, want) { return app }
        let probe = scene(view)
        func verdict(_ name: String) -> Guard.Verdict {
            let move: Move
            if action == .hover {
                move = .hover(place, on: name)
            } else {
                move = .click(place, action == .right ? .right : .left, count: action == .double ? 2 : 1, on: name)
            }
            let step = Step(say: say, move: move, risk: nil, note: nil, target: want)
            return Guard.check(step, on: probe)
        }
        // Without a name of its own the words around the place count, as for a click by number.
        let a = verdict(app), b = verdict(want)
        if app.isEmpty { return Self.severity(a) > Self.severity(b) ? app : want }
        return Self.severity(b) > Self.severity(a) ? want : app
    }

    static func severity(_ verdict: Guard.Verdict) -> Int {
        switch verdict {
        case .go: return 0
        case .never: return 1000
        case .ask(let why):
            if let i = Guard.careful.firstIndex(where: { $0.1 == why }) { return 100 - i }
            return 50
        }
    }

    // MARK: Pictures

    /// Whether the picture around a place looks clearly different, about 48x48 px of the 1280 picture.
    static func screenChangedAt(_ place: CGPoint, old: AgentView, new: AgentView) -> Bool {
        let oldData = old.sight.jpeg.isEmpty ? old.jpeg : old.sight.jpeg
        let newData = new.sight.jpeg.isEmpty ? new.jpeg : new.sight.jpeg
        if oldData == newData, !oldData.isEmpty { return false }
        if !old.sight.jpeg.isEmpty, !new.sight.jpeg.isEmpty, readable(oldData), readable(newData) {
            let width = old.sight.size.width > 0 ? old.sight.size.width : 1280
            let height = old.sight.size.height > 0 ? old.sight.size.height : 720
            let h1280 = 1280 * height / max(1, width)
            // 24 px box with the 12 px margin of AgentSamePlace: about 48x48 in all.
            let box = CGRect(x: place.x - 12 / 1280, y: place.y - 12 / max(1, h1280),
                             width: 24 / 1280, height: 24 / max(1, h1280))
            return !AgentSamePlace.unchanged(old: old, new: new, box: box)
        }
        return oldData != newData
    }

    static func readable(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "'")
    }

    static func combinedName(_ a: String, _ b: String) -> String {
        [a, b].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func isButtonKind(_ mark: AgentMark?, control: Control?) -> Bool {
        let kind = (mark?.kind ?? control?.kind ?? "").lowercased()
        return ["button", "link", "hyperlink", "splitbutton", "split button"].contains(kind)
    }
}
