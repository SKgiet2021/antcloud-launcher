import CoreGraphics
import Foundation

/// Carries out the steps of one job. Remembers the newest view, the typed text and the Trap, so numbers always mean that picture.
public actor AgentHand: AgentHands {
    struct Timings: Sendable {
        var settleFirst = 0.16
        var settleAgain = 0.12
        var settleAll = 1.5
        /// After a click on a button or link, Enter, or a site: wait on up to this long in all.
        var settleSlow: Double? = nil
        var settlePoll = 0.25
        /// The slow limit, scaled with settleAll when a test makes the normal wait shorter.
        var slowAll: Double { settleSlow ?? settleAll * (8.0 / 1.5) }
        var open = 15.0
        var openPoll = 0.25
        var samePage = 2.5
        var hover = 0.5
        var repeatKey = 0.07
        var stale = 0.3
        var closeFront = 2.5
        var closeGone = 4.0
        var closePoll = 0.2
    }

    let pc: any PC
    let helper: (any Helper)?
    let on: @Sendable (String) async -> Void
    let approve: @Sendable (Step, String) async -> Bool
    // The real eyes and the clock, unless a test puts its own in.
    let lookAt: @Sendable (any PC, (any Helper)?) async throws -> AgentView
    let handChanged: @Sendable (AgentView, AgentView) -> Bool
    let now: @Sendable () -> Date
    let timings: Timings
    /// The owner's own words for this request, as the app heard them from microphone or keyboard.
    let ownerWords: @Sendable () async -> String

    var current: AgentView?
    var currentAt = Date.distantPast
    var trap = Trap()
    var typed = ""
    var busy = false
    var waiters: [CheckedContinuation<Void, Never>] = []
    /// Where the last act touched the screen, in 0...1, for the close-up.
    var lastFocus: CGPoint?
    /// What the owner said yes to during this step, with the step it belongs to.
    private var granted: [(step: Step, why: String)] = []
    /// The front window before the newest front change, for Guard's file dialog rule.
    var frontBefore: String?
    /// The last front title that was known, even when one look had no title.
    var lastKnownFront: String?
    /// An upload dialog question the owner already said yes to, while the same dialog stays in front.
    var uploadApproved: String?
    /// The owner's words allowed one plain submit press; later presses ask again.
    var ownerSubmitUsed = false
    /// The last submit-like button pressed without any change, to refuse a second press that would send twice.
    var lastSubmit: (name: String, at: Date, view: AgentView)?

    static let slowUnchanged = "Nothing has changed yet. The site may be slow: use wait and look before you press it again."
    static let sendsAsk = "This sends something in your name."
    static let repeatSubmitWindow: TimeInterval = 10

    /// `on`: a short line for the bar before each step. `approve`: the owner's click on Go ahead.
    public init(pc: any PC, helper: (any Helper)?, on: @escaping @Sendable (String) async -> Void, approve: @escaping @Sendable (Step, String) async -> Bool,
                ownerWords: @escaping @Sendable () async -> String = { "" }) {
        self.init(pc: pc, helper: helper, on: on, approve: approve, lookAt: AgentEyes.look, changed: AgentEyes.changed, now: { Date() }, timings: Timings(), ownerWords: ownerWords)
    }

    init(
        pc: any PC, helper: (any Helper)?,
        on: @escaping @Sendable (String) async -> Void,
        approve: @escaping @Sendable (Step, String) async -> Bool,
        lookAt: @escaping @Sendable (any PC, (any Helper)?) async throws -> AgentView,
        changed: @escaping @Sendable (AgentView, AgentView) -> Bool,
        now: @escaping @Sendable () -> Date,
        timings: Timings,
        ownerWords: @escaping @Sendable () async -> String = { "" }
    ) {
        self.pc = pc; self.helper = helper; self.on = on; self.approve = approve
        self.lookAt = lookAt; self.handChanged = changed; self.now = now; self.timings = timings; self.ownerWords = ownerWords
    }

    // MARK: Calls run one after the other

    func lock() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    func unlock() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    public func look() async throws -> AgentView {
        await lock()
        defer { unlock() }
        let before = current
        let view = try await takeLook()
        return addingCloseUp(to: view, previous: before, focus: nil)
    }

    /// A look for the app alone while the owner works. The numbers she knows stay those of the picture she saw.
    public func quietLook() async throws -> AgentView {
        await lock()
        defer { unlock() }
        let known = current, knownAt = currentAt
        defer { current = known; currentAt = knownAt }
        return try await takeLook()
    }

    public func perform(_ step: AgentStep) async throws -> AgentResult {
        await lock()
        defer { unlock() }
        try Task.checkCancellation()
        let before = current
        var focus: CGPoint?
        lastFocus = nil
        granted = []
        guard step.then.count <= 5 else { return addingCloseUp(to: cant("Use at most six steps at a time.", view: current), previous: before, focus: nil) }
        let actions = [step.act] + step.then
        if let invalid = step.then.firstIndex(where: { !Self.numbers(in: $0).isEmpty }) {
            let lines = actions.indices.map { i in
                "\(i + 1). " + (i == invalid + 1 ? "Only the first step can use a number from the picture." : "Skipped.")
            }
            return addingCloseUp(to: AgentResult(end: .refused, say: lines.joined(separator: "\n"), view: current, changed: false), previous: before, focus: nil)
        }

        var lines: [String] = []
        var changed = false
        var end = AgentResult.End.did
        for (i, act) in actions.enumerated() {
            guard end == .did else {
                lines.append("\(i + 1). Skipped.")
                continue
            }
            let result: AgentResult
            do {
                result = try await run(act, chained: actions.count > 1)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let pilot = error as? PilotError, case .noStream = pilot { throw error }
                result = cant(Self.reason(error), view: current)
            }
            try Task.checkCancellation()
            if focus == nil { focus = lastFocus }
            if actions.count == 1 { return addingCloseUp(to: result, previous: before, focus: focus) }
            changed = changed || result.changed
            end = result.end
            lines.append("\(i + 1). " + result.say.split(whereSeparator: \.isNewline).joined(separator: " "))
        }
        return addingCloseUp(to: AgentResult(end: end, say: lines.joined(separator: "\n"), view: current, changed: changed), previous: before, focus: focus)
    }

    /// Where an act touched the screen, from the marks it used.
    static func focus(of act: AgentDo, marks: [Int: AgentMark]) -> CGPoint? {
        switch act {
        case .click(let mark, _, _), .hover(let mark), .slide(let mark, _):
            return marks[mark]?.middle
        case .type(_, let mark, _), .scroll(_, _, let mark):
            return mark.flatMap { marks[$0]?.middle }
        case .fill(_, let mark), .pick(_, let mark), .tick(let mark, _):
            return marks[mark]?.middle
        case .drag(let from, let to):
            guard let a = marks[from], let b = marks[to] else { return nil }
            return CGPoint(x: (a.middle.x + b.middle.x) / 2, y: (a.middle.y + b.middle.y) / 2)
        default:
            return nil
        }
    }

    func addingCloseUp(to result: AgentResult, previous: AgentView?, focus: CGPoint?) -> AgentResult {
        guard let view = result.view else { return result }
        let full = addingCloseUp(to: view, previous: previous, focus: focus)
        return AgentResult(end: result.end, say: result.say, view: full, changed: result.changed)
    }

    @discardableResult
    func addingCloseUp(to view: AgentView, previous: AgentView?, focus: CGPoint?) -> AgentView {
        let full = view.withCloseUp(AgentCloseUp.closeUp(view: view, previous: previous, focus: focus))
        trackFront(full)
        current = full
        return full
    }

    /// Remembers which window was in front before the newest front change.
    func trackFront(_ view: AgentView) {
        guard let new = Self.front(view), !Self.clean(new).isEmpty else { return }
        if let last = lastKnownFront, Self.clean(last) != Self.clean(new) {
            frontBefore = last
            uploadApproved = nil
        }
        lastKnownFront = new
    }

    // MARK: Looking

    func takeLook() async throws -> AgentView {
        // If the picture lacked a complete title, start both reads together next time.
        if helper != nil, let current,
           current.window == nil || current.window?.count == 80 || current.sight.controls?.window.count == 80 {
            return try await lookWithLists().0
        }
        let view = try await picture()
        guard let helper, !view.windows.contains(where: { $0.front == true }),
              Self.front(view) == nil || Self.front(view)?.count == 80 else { return view }
        let lists = try? await helper.lists()
        try Task.checkCancellation()
        if now().timeIntervalSince(currentAt) > timings.stale { return try await picture() }
        return withWindows(view, lists)
    }

    func picture() async throws -> AgentView {
        try Task.checkCancellation()
        let view = try await lookAt(pc, helper)
        try Task.checkCancellation()
        trackFront(view)
        current = view
        currentAt = now()
        trap.look(at: view.sight.words)
        return view
    }

    func withWindows(_ view: AgentView, _ lists: HelperLists?) -> AgentView {
        guard let lists else { return view }
        let states = lists.states.flatMap { $0.isEmpty ? nil : $0 } ?? view.windows
        var window = view.window ?? Self.front(view)
        // The control list clips long titles before the browser's name.
        if let short = window, short.count == 80 {
            let matches = Self.openWindows(lists).filter { $0.hasPrefix(short) }
            if matches.count == 1 { window = matches[0] }
        }
        let full = AgentView(jpeg: view.jpeg, marks: view.marks, window: window, sight: view.sight, windows: states, closeUp: view.closeUp, source: view.source)
        trackFront(full)
        current = full
        return full
    }

    /// The window list and the picture describe the same moment as closely as possible.
    func lookWithLists() async throws -> (AgentView, HelperLists?) {
        async let listing = try? helper?.lists()
        var view = try await picture()
        var lists = await listing
        try Task.checkCancellation()
        if now().timeIntervalSince(currentAt) > timings.stale { view = try await picture() }
        if !view.windows.isEmpty, lists?.states?.isEmpty ?? true { lists?.states = view.windows }
        return (withWindows(view, lists), lists)
    }

    func scene(_ view: AgentView, ownerWords: String = "") -> Guard.Scene {
        let made = Guard.Scene(words: view.sight.words, size: view.sight.size, typed: typed, trap: trap, controls: view.sight.controls, previousWindow: frontBefore, ownerWords: ownerWords)
        trap = made.trap
        return made
    }

    struct Pass {
        let end: AgentResult?
        let fresh: AgentView?
        var approved: String?
    }

    /// Checks a step with Guard. On a yes from the owner, looks again before anyone acts.
    func guardStep(_ step: Step, view: AgentView, already: String? = nil, closingGame: Bool = false, noGame: Bool = false) async throws -> Pass {
        var latest = view
        // A yes covers only the act it was given for, never another one.
        var approved = already.flatMap { why in
            granted.contains { $0.why == why && Self.overlaps($0.step, step) } ? why : nil
        }
        let spoken = ownerSubmitUsed ? "" : await ownerWords()
        var attempt = 0
        while true {
            try Task.checkCancellation()
            switch Guard.check(step, on: scene(latest, ownerWords: spoken)) {
            case .go:
                // The owner's words were the go-ahead for this one plain submit press.
                if !spoken.isEmpty, case .ask(let plain) = Guard.check(step, on: scene(latest)), plain == Self.sendsAsk {
                    ownerSubmitUsed = true
                }
                return Pass(end: nil, fresh: attempt == 0 ? nil : latest, approved: approved)
            case .never(let why):
                return Pass(end: refused(why, view: latest), fresh: nil)
            case .ask(let why):
                // The same kind of risk, maybe worded differently after the fresh look, is covered by the yes.
                if let approved, Self.sameRisk(approved, why) {
                    if why == Self.sendsAsk { ownerSubmitUsed = true }
                    return Pass(end: nil, fresh: attempt == 0 ? nil : latest, approved: approved)
                }
                // The owner already agreed to this file choice in the same dialog and step.
                if let uploadApproved, uploadApproved.lowercased() == why.lowercased() {
                    return Pass(end: nil, fresh: attempt == 0 ? nil : latest, approved: approved)
                }
                guard attempt < 2 else { return Pass(end: cant("The question keeps changing.", view: latest), fresh: nil) }
                attempt += 1
                let game = "The game may not have saved your progress."
                let message = closingGame ? (why == "This closes a window." ? game : game + " " + why)
                    : noGame && why == "This closes a window." ? SpokenTrust.plainClose : why
                let yes = await approve(step, message)
                try Task.checkCancellation()
                guard yes else { return Pass(end: refused("The owner said no.", view: latest), fresh: nil) }
                approved = why
                granted.append((step, why))
                if why == Self.sendsAsk { ownerSubmitUsed = true }
                if why.contains("to the web site.") { uploadApproved = why }
                latest = try await takeLook()
                guard Self.sameFront(view, latest) else { return Pass(end: unexpected(latest), fresh: nil) }
                if let prompt = Self.newQuestion(in: latest, after: view) {
                    return Pass(end: cant(prompt, view: latest), fresh: nil)
                }
            }
        }
    }

    /// The same act on the PC, or the Enter that belongs to a type step.
    private static func overlaps(_ old: Step, _ new: Step) -> Bool {
        if old.move == new.move && old.held == new.held { return true }
        if case .type(_, true) = old.move, case .press(let keys) = new.move {
            return keys.key == "enter" && keys.modifiers.isEmpty && new.held.isEmpty
        }
        return false
    }

    /// The kind of risk behind Guard's sentence, without the page-order wording around it.
    private static func riskKind(_ why: String) -> (kind: String, trap: Bool) {
        let trap = why.contains("giving orders to the assistant") || why.contains("does what that text asks for")
        let marker = "That is not from you. "
        let inner = why.range(of: marker).map { String(why[$0.upperBound...]) } ?? why
        let text = inner.lowercased()
        let kind: String
        if text.contains("does what that text asks for") { kind = "page" }
        else if text.contains("cost money") || text.contains("costs money") { kind = "money" }
        else if text.contains("can delete") || text.contains("delete something") || text.contains("undone") || text.contains("permanently")
                    || text.contains("overwritten") || text.contains("unsaved") || text.contains("throws away") || text.contains("whole folder")
                    || text.contains("different folder") || text.contains("file name is different") || text.contains("discard") {
            kind = "delete"
        } else if text.contains("sends something") || text.contains("send something") { kind = "send" }
        else if text.contains("account") || text.contains("permission") { kind = "account" }
        else if text.contains("installs") { kind = "install" }
        else if text.contains("runs a command") || text.contains("run a program") || text.contains("warns about this program") { kind = "run" }
        else if text.contains("turns the pc off") { kind = "power" }
        else if text.contains("closes a window") || text.contains("closes a tab") || text.contains("closes one window") || text.contains("saved your progress") {
            kind = "close"
        } else { kind = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return (kind, trap)
    }

    /// Whether a fresh reason is still covered by the yes: same kind of risk, and no new page orders.
    private static func sameRisk(_ old: String, _ new: String) -> Bool {
        let before = riskKind(old), after = riskKind(new)
        if before.kind != after.kind { return false }
        return !(after.trap && !before.trap)
    }

    func refused(_ why: String, view: AgentView) -> AgentResult {
        AgentResult(end: .refused, say: why, view: view, changed: false)
    }

    func cant(_ why: String, view: AgentView?) -> AgentResult {
        AgentResult(end: .cant, say: why, view: view ?? current, changed: false)
    }

    func did(_ say: String, before: AgentView, view: AgentView, end: AgentResult.End = .did, unchanged: String? = nil) -> AgentResult {
        let difference = AgentEyes.difference(before, view).trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = handChanged(before, view) || Self.front(before) != Self.front(view) || !difference.isEmpty
        var text = say
        if !difference.isEmpty { text += " " + difference }
        if !changed {
            text += " " + (unchanged ?? "Nothing changed on the screen.")
        }
        return AgentResult(end: end, say: text, view: view, changed: changed)
    }

    // MARK: One step

    func run(_ act: AgentDo, chained: Bool) async throws -> AgentResult {
        let previous = current
        lastFocus = nil
        if case .type(_, let number, _) = act {
            // Wait until the fresh password check before putting words in the bar.
            if let previous, let reason = Self.passwordRefusal(in: previous, mark: number.flatMap { n in previous.marks.first { $0.number == n } }) {
                return refused(reason, view: previous)
            }
            if let previous, let number, let old = previous.marks.first(where: { $0.number == number }),
               AgentOwner.isCaptchaPart(old, in: previous) {
                return refused(AgentOwner.refused(AgentOwner.captchaMessage), view: previous)
            }
        } else if case .fill(_, let number) = act {
            if let previous, let reason = Self.passwordRefusal(in: previous, mark: previous.marks.first { $0.number == number }) {
                return refused(reason, view: previous)
            }
        } else {
            await on(Self.bar(act, view: previous))
        }
        try Task.checkCancellation()
        let view: AgentView
        var lists: HelperLists?
        switch act {
        case .open, .folder, .show, .close, .site:
            (view, lists) = try await lookWithLists()
        default:
            view = try await takeLook()
        }
        let numbers = Self.numbers(in: act)
        let original = previous ?? view
        if chained || !numbers.isEmpty || Self.usesFront(act) {
            guard Self.sameWork(original, view) else { return unexpected(view) }
            if chained, Self.usesFront(act), Self.front(view) == nil {
                return cant("I can't tell which window is in front.", view: view)
            }
        }
        if chained, let question = Self.newQuestion(in: view, after: original) { return cant(question, view: view) }
        var marks: [Int: AgentMark] = [:]
        for number in numbers {
            guard let old = original.marks.first(where: { $0.number == number }) else {
                return cant("There is no number \(number) in the newest picture.", view: view)
            }
            if case .type = act, let reason = Self.passwordRefusal(in: view, mark: old) {
                return refused(reason, view: view)
            }
            if case .fill = act, let reason = Self.passwordRefusal(in: view, mark: old) {
                return refused(reason, view: view)
            }
            if let found = Self.sameMark(old, in: view, from: original) {
                marks[number] = found
            } else if case .slide = act, Self.isBar(old, in: original), Self.canReveal(old, in: view) {
                marks[number] = old
            } else {
                return missing(old, in: view)
            }
        }
        if let refusal = AgentOwner.captchaRefusal(for: act, marks: marks, in: view) {
            return refused(refusal, view: view)
        }
        lastFocus = Self.focus(of: act, marks: marks)

        let result = try await execute(act, view: view, marks: marks, lists: lists, mustConfirm: chained)
        guard chained, result.end == .did, let after = result.view else { return result }
        if let question = Self.newQuestion(in: after, after: view) {
            return AgentResult(end: .cant, say: result.say + " " + question, view: after, changed: result.changed)
        }
        switch act {
        case .open, .show, .site, .folder, .close, .deleteFile, .renameFile, .moveFile, .emptyBin, .openBin:
            break // These verify the new front window themselves.
        default:
            if !Self.sameWork(view, after) {
                return AgentResult(end: .cant, say: result.say + " " + Self.frontWarning(after), view: after, changed: result.changed)
            }
        }
        return result
    }

    func execute(_ act: AgentDo, view: AgentView, marks: [Int: AgentMark], lists: HelperLists?, mustConfirm: Bool) async throws -> AgentResult {
        switch act {
        case .open(let name, let fresh):
            return try await openProgram(name, fresh: fresh, view: view, lists: lists, mustConfirm: mustConfirm)
        case .site(let name, let search):
            return try await openSite(name, search: search, view: view, mustConfirm: mustConfirm)
        case .folder(let name):
            return try await openFolder(name, view: view, lists: lists, mustConfirm: mustConfirm)
        case .show(let name):
            return try await showWindow(name, view: view, lists: lists, chained: mustConfirm)
        case .close(let name):
            return try await closeWindow(name, view: view, lists: lists)
        case .click(let number, let double, let right):
            guard let mark = marks[number] else { return cant("There is no number \(number) in the newest picture.", view: view) }
            return try await click(mark: mark, number: number, double: double, right: right, view: view)
        case .type(let words, let markNumber, let enter):
            return try await typeText(words, markNumber: markNumber, mark: markNumber.flatMap { marks[$0] }, enter: enter, view: view)
        case .fill(let words, let markNumber):
            guard let mark = marks[markNumber] else { return cant("There is no number \(markNumber) in the newest picture.", view: view) }
            return try await fillText(words, mark: mark, number: markNumber, view: view)
        case .pick(let words, let markNumber):
            guard let mark = marks[markNumber] else { return cant("There is no number \(markNumber) in the newest picture.", view: view) }
            return try await pickEntry(words, mark: mark, number: markNumber, view: view)
        case .tick(let markNumber, let on):
            guard let mark = marks[markNumber] else { return cant("There is no number \(markNumber) in the newest picture.", view: view) }
            return try await setTick(on, mark: mark, number: markNumber, view: view)
        case .press(let keys, let times):
            return try await pressKeys(keys, times: times, view: view)
        case .hover(let number):
            guard let mark = marks[number] else { return cant("There is no number \(number) in the newest picture.", view: view) }
            return try await hover(mark: mark, number: number, view: view)
        case .slide(let number, let percent):
            guard let mark = marks[number] else { return cant("There is no number \(number) in the newest picture.", view: view) }
            return try await slide(mark: mark, number: number, percent: percent, view: view)
        case .place(let name, let place):
            return try await placeWindow(name, place, view: view)
        case .scroll(let down, let pages, let markNumber):
            return try await scrollPage(down: down, pages: pages, markNumber: markNumber, mark: markNumber.flatMap { marks[$0] }, view: view)
        case .drag(let from, let to):
            guard let a = marks[from], let b = marks[to] else { return cant("There is no number in the newest picture.", view: view) }
            return try await drag(from: a, fromNumber: from, to: b, toNumber: to, view: view)
        case .volume(let percent):
            return try await setVolume(percent, view: view)
        case .mute(let muted):
            return try await setMute(muted, view: view)
        case .wait(let seconds):
            return try await pauseStep(seconds, view: view)
        case .deleteFile(let name, let folder):
            return try await deleteFile(name: name, folder: folder, view: view)
        case .renameFile(let name, let folder, let to):
            return try await renameFile(name: name, folder: folder, to: to, view: view)
        case .moveFile(let name, let folder, let to):
            return try await moveFile(name: name, folder: folder, to: to, view: view)
        case .emptyBin:
            return try await emptyBin(view: view)
        case .openBin:
            return try await openBin(view: view)
        case .owner(let words):
            return AgentResult(end: .did, say: "Waiting for the owner: \(Self.clip(words, 80)).", view: view, changed: false)
        }
    }

    static func numbers(in act: AgentDo) -> [Int] {
        switch act {
        case .click(let number, _, _): return [number]
        case .type(_, let mark, _): return mark.map { [$0] } ?? []
        case .fill(_, let mark), .pick(_, let mark): return [mark]
        case .tick(let mark, _): return [mark]
        case .scroll(_, _, let mark): return mark.map { [$0] } ?? []
        case .drag(let from, let to): return from == to ? [from] : [from, to]
        case .hover(let number), .slide(let number, _): return [number]
        default: return []
        }
    }

    // MARK: Marks

    static func usesFront(_ act: AgentDo) -> Bool {
        switch act {
        case .type, .press, .scroll, .place(nil, _): true
        default: false
        }
    }

    static func front(_ view: AgentView) -> String? {
        let names = [view.windows.first { $0.front == true }?.title, view.window, view.sight.controls?.window]
        return names.compactMap { $0 }.first { !clean($0).isEmpty }
    }

    static func sameFront(_ old: AgentView, _ new: AgentView) -> Bool {
        front(old).map(clean) == front(new).map(clean) && consistentFront(new)
    }

    /// The same window, or the same program with a new title: Notepad puts a star before the name while one types,
    /// a browser shows the next page, a picture viewer the next file.
    static func sameWork(_ old: AgentView, _ new: AgentView) -> Bool {
        if sameFront(old, new) { return true }
        guard consistentFront(new), let a = front(old), let b = front(new) else { return false }
        if let brand = browser(a) { return brand == browser(b) }
        let left = program(of: a), right = program(of: b)
        // A title without a program's name says nothing about the program.
        return left != visible(a).trimmingCharacters(in: .whitespaces) && right != visible(b).trimmingCharacters(in: .whitespaces) && same(left, right)
    }

    static func consistentFront(_ view: AgentView) -> Bool {
        guard let title = front(view) else { return true }
        return [view.window, view.sight.controls?.window].compactMap { $0 }.allSatisfy {
            clean($0).isEmpty || same($0, title) || $0.count == 80 && title.hasPrefix($0)
        }
    }

    static func frontWarning(_ view: AgentView) -> String {
        if let title = front(view) { return "\(clip(title, 80)) is now in front. I stopped." }
        return "I lost sight of the front window. I stopped."
    }

    func unexpected(_ view: AgentView) -> AgentResult { cant(Self.frontWarning(view), view: view) }

    // Only a helper control in the same box may change its counter. Text and moved marks need the same name.
    static func sameMark(_ old: AgentMark, in view: AgentView, from original: AgentView? = nil) -> AgentMark? {
        // Pixels first: when the place did not change and the same work is in front, the number means the same thing.
        if let original, sameWork(original, view), AgentSamePlace.unchanged(old: original, new: view, box: old.box) {
            let hit = AgentSamePlace.markAtPlace(of: old, in: view)
            if clear(hit.middle, for: hit, in: view) { return hit }
        }
        // Things without a name are only told apart by their place.
        if AgentEyes.nameless(old.name) {
            if let original, !sameWork(original, view) { return nil }
            let hits = view.marks.filter { $0.kind == old.kind && AgentEyes.nameless($0.name) && sameBox($0.box, old.box) }
            guard hits.count == 1, clear(hits[0].middle, for: hits[0], in: view) else { return nil }
            return hits[0]
        }
        // A field whose place still holds a field is the same field, even if focus or a caret changed its pixels.
        if AgentSamePlace.isFieldKind(old.kind) {
            let fields = view.marks.filter { m in
                m.kind == old.kind && m.on == old.on
                    && AgentSamePlace.fieldsOverlap(old.box, m.box)
                    && !AgentSamePlace.fieldClearlyDiffers(m, old: old, in: view)
                    && clear(m.middle, for: m, in: view)
            }
            if let hit = AgentSamePlace.pickField(fields, old: old) { return hit }
        }
        func exact(_ m: AgentMark) -> Bool {
            m.kind == old.kind && m.on == old.on && alike(m.name, old.name)
        }
        let list = view.sight.controls
        func fieldIsUnnamed(_ mark: AgentMark) -> Bool {
            guard let list else { return false }
            return list.all.contains { sameBox($0.box, mark.box) && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        func markFor(_ control: Control) -> AgentMark? {
            let boxes = view.marks.filter { sameBox($0.box, control.box) }
            if let named = boxes.first(where: { !$0.name.isEmpty && AgentEyes.sameText($0.name, control.name) }) { return named }
            return boxes.count == 1 ? boxes[0] : nil
        }

        // An old text mark that was the label of a control or a field points at that control or field now.
        if old.kind == "text" {
            var controls: [Control] = []
            for c in list?.all ?? [] where c.enabled && !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard AgentEyes.sameText(c.name, old.name), AgentEyes.beside(old.box, c.box, gap: 0.025) else { continue }
                if !controls.contains(where: { sameBox($0.box, c.box) }) { controls.append(c) }
            }
            if controls.count > 1 { return nil }
            if let control = controls.first {
                guard let hit = markFor(control), clear(hit.middle, for: hit, in: view) else { return nil }
                return hit
            }
            if list == nil {
                // A view built from marks alone: the control mark beside the old text is the target.
                let controlKinds: Set<String> = ["button", "link", "field", "checkbox", "switch", "tab", "menu", "list", "slider", "radio"]
                let targets = view.marks.filter {
                    controlKinds.contains($0.kind) && AgentEyes.sameText($0.name, old.name)
                        && AgentEyes.beside(old.box, $0.box, gap: 0.025)
                }
                if targets.count > 1 { return nil }
                if let hit = targets.first { return clear(hit.middle, for: hit, in: view) ? hit : nil }
            }
            let fields = view.marks.filter { m in
                guard m.kind == "field", old.on == nil, m.on == nil, AgentEyes.labelLeftOrAbove(old.box, m.box) else { return false }
                if let c = list?.all.first(where: { sameBox($0.box, m.box) }) {
                    let real = AgentEyes.cleanName(c.name)
                    if !real.isEmpty { return AgentEyes.sameReading(real, old.name) || AgentEyes.sameText(real, old.name) }
                    return true
                }
                return m.name.isEmpty || AgentEyes.sameReading(m.name, old.name) || AgentEyes.sameText(m.name, old.name)
            }
            if fields.count > 1 { return nil }
            if let field = fields.first {
                return clear(field.middle, for: field, in: view) ? field : nil
            }
        }

        let nearby = view.marks.filter { m in
            guard m.kind == old.kind, m.on == old.on, distance(old.middle, m.middle) <= 0.008,
                  m.box.contains(old.middle), old.box.contains(m.middle) else { return false }
            if exact(m) { return true }
            guard ["button", "tab", "switch", "link", "slider", "menu"].contains(m.kind),
                  sameBox(old.box, m.box), let list,
                  list.all.contains(where: { $0.enabled && !$0.name.isEmpty && sameBox($0.box, m.box) }) else { return false }
            return sameCounter(m.name, old.name, slider: m.kind == "slider")
        }
        // OCR texts (and a field named from its label) may read a little differently in practically the same place.
        var candidates = nearby
        for m in view.marks {
            if nearby.contains(m) { continue }
            guard m.kind == old.kind, m.on == old.on else { continue }
            guard old.kind == "text" || (old.kind == "field" && fieldIsUnnamed(m)) else { continue }
            guard AgentEyes.nearlySamePlace(old.box, m.box) else { continue }
            let reads: Bool
            if old.kind == "field" && fieldIsUnnamed(m) {
                if old.name.isEmpty || m.name.isEmpty {
                    reads = sameBox(old.box, m.box)
                } else {
                    reads = exact(m) || AgentEyes.sameReading(m.name, old.name)
                }
            } else {
                reads = exact(m) || AgentEyes.sameReading(m.name, old.name)
            }
            if reads { candidates.append(m) }
        }
        if candidates.count == 1, let hit = candidates.first, clear(hit.middle, for: hit, in: view) {
            return !old.name.isEmpty || sameBox(old.box, hit.box) ? hit : nil
        }
        if let list, let under = Controls.under(old.middle, in: list),
           Controls.smallKinds.contains(under.kind) || Controls.listKinds.contains(under.kind) { return nil }
        guard candidates.isEmpty, !old.name.isEmpty, !view.marks.contains(where: { $0.box.contains(old.middle) }),
              (original?.marks.filter(exact).count ?? 1) == 1 else { return nil }
        let found = view.marks.filter(exact)
        // "Open (next to Report)" had a twin. Once one of the two is gone, a plain "Open" elsewhere may be the other one.
        guard AgentEyes.plain(old.name) == old.name || found.allSatisfy({ $0.name == old.name }) else { return nil }
        guard found.count == 1, let one = found.first, distance(one.middle, old.middle) <= 0.15,
              clear(one.middle, for: one, in: view) else { return nil }
        return one
    }

    static func sameBox(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        return !overlap.isNull && !overlap.isEmpty &&
            overlap.width * overlap.height >= 0.8 * max(a.width * a.height, b.width * b.height)
    }

    static func clear(_ point: CGPoint, for mark: AgentMark, in view: AgentView) -> Bool {
        guard mark.box.contains(point), CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) else { return false }
        if view.marks.contains(where: { other in
            guard other != mark, other.box.contains(point) else { return false }
            // A field inside a field (a combobox and its edit) is the same field, unless it has another real name.
            if AgentSamePlace.isFieldKind(mark.kind), AgentSamePlace.isFieldKind(other.kind),
               AgentSamePlace.fieldsOverlap(other.box, mark.box) {
                // A bigger box around this one is no obstacle, whatever it is called.
                if other.box.contains(mark.box), !sameBox(other.box, mark.box) { return false }
                return AgentSamePlace.namesClearlyDiffer(other.name, mark.name)
            }
            return !other.box.contains(mark.box) || sameBox(other.box, mark.box)
        }) { return false }
        guard let list = view.sight.controls else { return true }
        for control in list.all where control.box.contains(point) {
            let kind = control.kind.lowercased()
            if AgentSamePlace.isFieldKind(mark.kind), AgentSamePlace.isFieldControl(kind),
               AgentSamePlace.fieldsOverlap(control.box, mark.box) {
                guard control.enabled else { return false }
                let around = control.box.contains(mark.box) && !sameBox(control.box, mark.box)
                if !around, AgentSamePlace.namesClearlyDiffer(control.name, mark.name) { return false }
                continue
            }
            guard Controls.smallKinds.contains(kind) || Controls.listKinds.contains(kind) else { continue }
            if !sameBox(control.box, mark.box) {
                if control.box.contains(mark.box) && (Controls.listKinds.contains(kind) || typableKind(kind) || kind == "tabitem") {
                    // A text on a row, field or tab with another real name is another thing. A button inside a row is not.
                    if mark.kind == "text", !control.name.isEmpty {
                        let real = AgentEyes.cleanName(control.name)
                        guard alike(real, mark.name) || AgentEyes.sameText(real, mark.name) else { return false }
                    }
                    continue
                }
                return false
            }
            guard control.enabled else { return false }
            let expected: String = switch kind {
            case "edit", "combobox": "field"
            case "button": control.on == nil ? "button" : "switch"
            case "splitbutton": "button"
            case "tabitem": "tab"
            case "listitem", "treeitem": "list"
            case "hyperlink": "link"
            case "menuitem": "menu"
            case "radiobutton": "radio"
            default: kind
            }
            if expected == "field" {
                guard expected == mark.kind, !AgentSamePlace.namesClearlyDiffer(control.name, mark.name) else { return false }
            } else {
                guard expected == mark.kind, control.name.isEmpty || alike(AgentEyes.cleanName(control.name), mark.name) else { return false }
            }
        }
        return true
    }

    static func alike(_ a: String, _ b: String) -> Bool {
        func label(_ value: String) -> String {
            let text = clean(value)
            return text.count > 1 && text.last == "." ? String(text.dropLast()) : text
        }
        // Two different hints mean two different things; a hint that came or went does not.
        let first = AgentEyes.plain(a) != a, second = AgentEyes.plain(b) != b
        return label(a) == label(b) || first != second && (first ? AgentEyes.names(a, b) : AgentEyes.names(b, a))
    }

    static func sameCounter(_ a: String, _ b: String, slider: Bool) -> Bool {
        func stem(_ text: String) -> String {
            let pattern = slider
                ? #"\b\d+(?::\d+)+(?:\.\d+)?|\b\d+(?:\.\d+)?%|\b\d+(?=\s*(?:seconds?|minutes?|of \d+)\b)"#
                : #"\(\d+\+?\)|\b\d+(?=\s+(?:unread|notifications?|messages?|views?|likes?)\b)"#
            let label = clean(text)
            if !slider, label.range(of: #"^(inbox|notifications|messages|downloads|alerts) \d+\+?$"#, options: .regularExpression) != nil {
                return String(label.prefix(while: { $0.isLetter })) + " #"
            }
            return label.replacingOccurrences(of: pattern, with: "#", options: .regularExpression)
        }
        guard !a.contains("#"), !b.contains("#") else { return false }
        let first = stem(a)
        return first.contains("#") && (slider || first.contains(where: \.isLetter)) && first == stem(b)
    }

    func missing(_ old: AgentMark, in view: AgentView) -> AgentResult {
        // The same thing, once, somewhere else: say its new number so she can go on at once.
        if !old.name.isEmpty {
            let key = Self.clean(old.name)
            let same = view.marks.filter { $0.kind == old.kind && $0.on == old.on && Self.clean($0.name) == key }
            if same.count == 1, let one = same.first, one.number != old.number,
               !Self.sameBox(one.box, old.box), !one.box.contains(old.middle) {
                return cant("Number \(old.number) moved: \(one.name) is now \(one.number).", view: view)
            }
        }
        let there = view.marks.filter { $0.box.contains(old.middle) }.min {
            $0.box.width * $0.box.height < $1.box.width * $1.box.height
        }
        let control = view.sight.controls.flatMap { Controls.under(old.middle, in: $0) }
        let name = [control?.name, there?.name, scene(view).text(at: old.middle), there?.kind, control?.kind]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let now = name.isEmpty ? "There is no clear target there now." : "I see \"\(Self.clip(name, 60))\" there now."
        return cant("I can't find number \(old.number) again. " + now, view: view)
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    // MARK: Settling

    func rest(_ seconds: Double) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(for: .seconds(seconds))
    }

    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let parts = (ContinuousClock.now - start).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    /// Whether the page shows that it is still loading.
    static func loading(_ view: AgentView) -> Bool {
        let words = view.sight.words.map(\.text).joined(separator: " ")
        let names = view.sight.controls?.all.map(\.name).joined(separator: " ") ?? ""
        let text = words + " " + names
        return text.range(of: #"\b(loading|please wait|submitting)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether the picture is still changing widely from one look to the next.
    func movingBetween(_ old: AgentView, _ new: AgentView) -> Bool {
        if old.sight.jpeg == new.sight.jpeg, old.sight.words == new.sight.words { return false }
        if let analysis = AgentChanged.analysis(old.sight, new.sight) { return analysis.moving }
        return handChanged(old, new)
    }

    /// `slow`: after a click on a button or link, Enter or a site, wait up to the slow limit for a change and a calm look.
    func settle(before: AgentView, slow: Bool = false) async throws -> AgentView {
        let start = ContinuousClock.now
        try await rest(timings.settleFirst)
        guard slow else {
            while true {
                let view = try await takeLook()
                if handChanged(before, view) {
                    try await rest(timings.settleAgain)
                    return try await takeLook()
                }
                let left = timings.settleAll - Self.elapsed(start)
                if left <= 0 { return view }
                try await rest(min(timings.settlePoll, left))
            }
        }
        let limit = timings.slowAll
        // Words that stood there before, and a film that plays, are no sign of a page that loads.
        let wasLoading = Self.loading(before)
        var previous: AgentView?
        var sawChange = false
        while true {
            let view = try await takeLook()
            let loading = !wasLoading && Self.loading(view)
            let moving = Self.elapsed(start) < limit * 0.4 && (previous.map { movingBetween($0, view) } ?? false)
            if !sawChange, handChanged(before, view) {
                sawChange = true
                if !loading, !moving {
                    // First calm look after the change: one more look, as for every other step.
                    try await rest(timings.settleAgain)
                    let again = try await takeLook()
                    if wasLoading || !Self.loading(again), !movingBetween(view, again) { return again }
                    previous = again
                    let left = limit - Self.elapsed(start)
                    if left <= 0 { return again }
                    try await rest(min(timings.settlePoll, left))
                    continue
                }
            } else if sawChange {
                // A calm look after the change ends the wait.
                if !loading, !moving { return view }
            }
            previous = view
            // Without any sign of life half the time is enough: she is told to wait and look.
            let left = (sawChange || loading ? limit : limit / 2) - Self.elapsed(start)
            if left <= 0 { return view }
            try await rest(min(timings.settlePoll, left))
        }
    }

    // MARK: Open, folder, site, show

    enum Target {
        case program(String)
        case folder(String)
        case window(String)
        case site(String, host: String)

        var needsFront: Bool {
            if case .window = self { return true }
            return false
        }

        func matches(_ title: String) -> Bool {
            switch self {
            case .program(let name):
                return AgentHand.belongs(title, to: name)
                    // Some Windows versions title Explorer's window with the folder alone.
                    || AgentHand.same(name, "File Explorer") && AgentHand.explorerTitles.contains(AgentHand.clean(title))
            case .folder(let name):
                return AgentHand.same(title, name) ||
                    (AgentHand.belongs(title, to: "File Explorer") && AgentHand.fits(title, name))
            case .window(let name):
                return AgentHand.same(title, name)
            case .site(let name, let host):
                guard AgentHand.isBrowser(title) else { return false }
                let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                let page = AgentHand.page(of: title)
                let brand = String(domain.split(separator: ".").first ?? "")
                return AgentHand.fits(page, name) || AgentHand.fits(page, domain)
                    || brand.count > 2 && AgentHand.fits(page, brand)
            }
        }
    }

    static let explorerTitles: Set<String> = ["home", "this pc", "quick access", "downloads", "documents", "desktop", "pictures", "videos", "music"]

    func openProgram(_ spoken: String, fresh: Bool, view: AgentView, lists: HelperLists?, mustConfirm: Bool) async throws -> AgentResult {
        guard let helper else { return cant(Self.noHelper, view: view) }
        guard let lists else { return cant("I couldn't check which programs are open.", view: view) }
        let match = Self.installedProgram(spoken, in: lists)
        let command: Command?
        switch match {
        case .several(let names): return cant(Self.several("programs", spoken, names), view: view)
        case .one(let found): command = found
        case .none:
            // No app has that name: a well known folder or the Recycle Bin opens as a folder.
            if let known = Self.knownFolder(spoken) {
                if known.bin { return try await openBin(view: view) }
                return try await openFolder(known.folder, view: view, lists: lists, mustConfirm: mustConfirm)
            }
            command = nil
        }
        let name = command?.name ?? spoken
        let target = Target.program(name)
        var existing = Self.openWindows(lists).filter(target.matches)
        if existing.isEmpty, let front = Self.front(view), target.matches(front) { existing = [front] }
        if !fresh, let first = existing.first {
            let preferred = Self.front(view).flatMap { front in existing.first { Self.same($0, front) } } ?? first
            return try await show(preferred, count: existing.count, view: view, helper: helper, chained: mustConfirm)
        }
        guard let command else { return cant("I could not find an app or game called \"\(spoken)\" on the PC.", view: view) }
        return try await launch(command, spoken: spoken, target: target, existing: existing, view: view, helper: helper, mustConfirm: mustConfirm)
    }

    /// The six Windows folders and This PC, English and German, and the Recycle Bin.
    static func knownFolder(_ spoken: String) -> (folder: String, bin: Bool)? {
        var key = clean(spoken)
        if key.hasPrefix("the ") { key.removeFirst(4) }
        if key.hasSuffix(" folder") { key.removeLast(7) }
        switch key {
        case "downloads", "download": return ("Downloads", false)
        case "documents", "dokumente", "my documents": return ("Documents", false)
        case "desktop", "schreibtisch", "my desktop": return ("Desktop", false)
        case "pictures", "bilder", "my pictures": return ("Pictures", false)
        case "music", "musik", "my music": return ("Music", false)
        case "videos", "video", "my videos": return ("Videos", false)
        case "this pc", "dieser pc", "my computer", "computer", "pc", "arbeitsplatz": return ("This PC", false)
        case "recycle bin", "recyclebin", "papierkorb", "trash", "trash bin", "bin", "rubbish bin", "wastebasket": return ("Recycle Bin", true)
        default: return nil
        }
    }

    /// A folder from the PC's list, or one of the well known folders by its own name.
    static func folderCommand(_ spoken: String, in lists: HelperLists) -> QuickMatch<Command> {
        let match = QuickNames.folder(spoken, in: lists)
        if case .none = match, let known = Self.knownFolder(spoken), !known.bin {
            return .one(Command(act: "open_folder", name: known.folder))
        }
        return match
    }

    func openFolder(_ spoken: String, view: AgentView, lists: HelperLists?, mustConfirm: Bool) async throws -> AgentResult {
        if let known = Self.knownFolder(spoken), known.bin { return try await openBin(view: view) }
        guard let helper else { return cant(Self.noHelper, view: view) }
        guard let lists else { return cant("I couldn't check the folders on the PC.", view: view) }
        switch Self.folderCommand(spoken, in: lists) {
        case .several(let names): return cant(Self.several("folders", spoken, names), view: view)
        case .none: return cant("I could not find a folder called \"\(spoken)\".", view: view)
        case .one(let command):
            return try await launch(command, spoken: spoken, target: .folder(command.name ?? spoken), existing: [], view: view, helper: helper, mustConfirm: mustConfirm)
        }
    }

    func launch(_ command: Command, spoken: String, target: Target, existing: [String], view: AgentView, helper: any Helper, mustConfirm: Bool) async throws -> AgentResult {
        let name = command.name ?? spoken
        let step = Step(say: "Open \(name)", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        let before = pass.fresh ?? view
        if pass.fresh != nil {
            let again = try await helper.lists()
            let match = command.act == "open_folder" ? Self.folderCommand(spoken, in: again) : Self.installedProgram(spoken, in: again)
            guard match == .one(command) else { return cant("\(name) is no longer in the PC's list.", view: before) }
            if case .program = target, Self.openWindows(again).filter(target.matches) != existing {
                return cant("The open windows changed. I stopped.", view: before)
            }
        }
        try Task.checkCancellation()
        _ = try await helper.run(command)
        return try await waitOpen(target, before: before, helper: helper, excluding: existing, mustConfirm: mustConfirm,
                                  success: "Opened \(name).", waiting: "\(name) was started, but I can't confirm its window yet.")
    }

    func openSite(_ spoken: String, search: String?, view: AgentView, mustConfirm: Bool) async throws -> AgentResult {
        guard let helper else { return cant(Self.noHelper, view: view) }
        guard let found = QuickNames.site(spoken, search: search), let host = URL(string: found.url)?.host else {
            return cant("I don't know a website called \"\(spoken)\".", view: view)
        }
        let url = found.url
        let command = Command(act: "open_web", url: url)
        let step = Step(say: Self.siteSay(spoken, search), move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        try Task.checkCancellation()
        _ = try await helper.run(command)
        var said = "Opened \(spoken)"
        if let search, !search.isEmpty { said += " with a search for \"\(Self.clip(search, 60))\"" }
        // Told as it is: the picture shows results, not the site.
        var name = spoken
        if case .search = found {
            name = "google"
            said = search?.isEmpty == false ? "Opened a web search for \"\(Self.clip(search ?? "", 60))\" on \(spoken)"
                : "I don't know the address of \(spoken), so I opened a web search for it"
        }
        return try await waitOpen(.site(name, host: host), before: pass.fresh ?? view, helper: helper, excluding: [], mustConfirm: mustConfirm,
                                  success: said + ".", waiting: "I asked the browser to open \(spoken). I can't see it yet.")
    }

    func showWindow(_ spoken: String, view: AgentView, lists: HelperLists?, chained: Bool) async throws -> AgentResult {
        guard let helper else { return cant(Self.noHelper, view: view) }
        guard let lists else { return cant("I couldn't check which windows are open.", view: view) }
        switch Self.window(spoken, in: lists) {
        case .several(let names): return cant(Self.several("windows", spoken, names), view: view)
        case .none: return cant("I could not find a window called \"\(spoken)\".", view: view)
        case .one(let title): return try await show(title, count: 1, view: view, helper: helper, chained: chained)
        }
    }

    func show(_ title: String, count: Int, view: AgentView, helper: any Helper, chained: Bool) async throws -> AgentResult {
        let command = Command(act: "show_window", name: title)
        let step = Step(say: "Show \(title)", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        if let fresh = pass.fresh {
            let again = try await helper.lists()
            guard Self.openWindows(again).contains(where: { Self.same($0, title) }) else {
                return cant("\(title) is no longer open.", view: fresh)
            }
        }
        try Task.checkCancellation()
        _ = try await helper.run(command)
        let total = count > 1 ? " There are \(count) windows." : ""
        return try await waitOpen(.window(title), before: pass.fresh ?? view, helper: helper, excluding: [], mustConfirm: chained,
                                  success: "Showed \(title)." + total, waiting: "I can't confirm that \(title) is in front." + total)
    }

    func waitOpen(_ target: Target, before: AgentView, helper: any Helper, excluding existing: [String],
                  mustConfirm: Bool, success: String, waiting: String) async throws -> AgentResult {
        let start = ContinuousClock.now
        var raised = false
        var limit = timings.open
        if case .window = target { limit = min(limit, timings.closeFront) }
        if case .site = target { limit = min(limit, timings.slowAll) }
        var delay = min(timings.settleFirst, timings.openPoll)
        var confirming = false
        var previousLook: AgentView?
        while true {
            try await rest(delay)
            let (view, lists) = try await lookWithLists()
            var moving = false
            if case .site = target {
                moving = Self.elapsed(start) < limit * 0.4 && (previousLook.map { movingBetween($0, view) } ?? false)
                previousLook = view
            }
            let all = lists.map(Self.openWindows)?.filter(target.matches) ?? []
            var newWindows = all
            for title in existing {
                if let i = newWindows.firstIndex(where: { Self.same($0, title) }) { newWindows.remove(at: i) }
            }
            let front = Self.front(view)
            let visible = front.map(target.matches) == true && Self.consistentFront(view)
            let oldTitle = existing.contains { Self.same($0, front ?? "") }
            let duplicate = all.count { Self.same($0, front ?? "") } > 1
            let ready: Bool
            switch target {
            case .site:
                ready = visible && (Self.loading(before) || !Self.loading(view)) && !moving && (front != Self.front(before) || handChanged(before, view))
            case .window, .folder:
                ready = visible
            case .program:
                ready = visible && (!oldTitle || newWindows.contains { Self.same($0, front ?? "") })
            }
            if ready {
                if duplicate, mustConfirm {
                    return did("There are \(all.count) windows. I can't tell which one is in front.", before: before, view: view, end: .cant)
                }
                if !confirming, front != Self.front(before) {
                    confirming = true
                    delay = timings.settleAgain
                    continue
                }
                let count = !existing.isEmpty && all.count > 1 ? " There are \(all.count) windows." : ""
                return did(success + count, before: before, view: view)
            }
            if front == nil, !mustConfirm, !target.needsFront, existing.isEmpty, view.sight.words.contains(where: {
                $0.box.midY <= view.sight.size.height * 0.08 && target.matches($0.text)
            }) {
                return did(success, before: before, view: view)
            }
            if !raised, let title = newWindows.first, !Self.same(title, front ?? "") {
                switch target {
                case .window, .site: break
                case .program, .folder:
                    let command = Command(act: "show_window", name: title)
                    let step = Step(say: "Show \(title)", move: .command(command), risk: nil, note: nil)
                    let pass = try await guardStep(step, view: view)
                    if let end = pass.end { return end }
                    if let fresh = pass.fresh {
                        let again = try await helper.lists()
                        guard Self.openWindows(again).contains(title) else { return cant("The window changed.", view: fresh) }
                    }
                    try Task.checkCancellation()
                    _ = try await helper.run(command)
                    confirming = false
                    raised = true
                    limit = Self.elapsed(start) + min(timings.open, timings.closeFront)
                    delay = timings.settleFirst
                    continue
                }
            }
            let left = limit - Self.elapsed(start)
            if left <= 0 || confirming {
                return did(waiting, before: before, view: view, end: mustConfirm || target.needsFront ? .cant : .did)
            }
            delay = min(timings.openPoll, left)
        }
    }

    // MARK: Close

    func closeWindow(_ spoken: String, view initial: AgentView, lists: HelperLists?) async throws -> AgentResult {
        guard let helper, let lists else { return cant("I can't check the open windows with the helper.", view: initial) }
        let title: String
        switch Self.window(spoken, in: lists) {
        case .several(let names): return cant(Self.several("windows", spoken, names), view: initial)
        case .none: return cant("I could not find a window called \"\(spoken)\".", view: initial)
        case .one(let found): title = found
        }
        let flat = Self.clean(title)
        if flat == "program manager" { return refused("Program Manager is Windows' desktop, so I won't close it.", view: initial) }
        if flat.contains("taskbar") { return refused("The taskbar belongs to Windows, so I won't close it.", view: initial) }
        let tab = Self.isBrowser(title) && !Self.belongs(title, to: spoken)
        if tab && !Self.fits(Self.page(of: title), spoken) { return cant("I can't tell which tab you mean.", view: initial) }
        let windows = Self.openWindows(lists)
        guard windows.count(where: { Self.same($0, title) }) == 1 else {
            return cant("Several windows have that title.", view: initial)
        }
        let app = Self.program(of: title)
        let count = windows.count { Self.belongs($0, to: app) }
        let game = Self.isGame(title, lists.games)
        let command = Command(act: "show_window", name: title)
        let show = Step(say: "Show \(title)", move: .command(command), risk: nil, note: nil)
        guard let keys = KeyPress(tab ? "ctrl+w" : "alt+f4") else { return cant("I can't use the close keys.", view: initial) }
        let close = Step(say: "Close \(tab ? "the tab " : "")\(title)", move: .press(keys),
                         risk: tab ? "This closes a tab." : nil, note: nil)
        let pass = try await guardStep(show, view: initial)
        if let end = pass.end { return end }
        var view = pass.fresh ?? initial
        var gameApproval: String?
        if game {
            let gameCheck = try await guardStep(close, view: view, closingGame: true)
            if let end = gameCheck.end { return end }
            gameApproval = gameCheck.approved
            view = gameCheck.fresh ?? view
            let recheck = try await guardStep(show, view: view, already: pass.approved)
            if let end = recheck.end { return end }
            view = recheck.fresh ?? view
        }
        if game || pass.fresh != nil {
            let again = try await helper.lists()
            guard Self.window(spoken, in: again) == .one(title),
                  Self.openWindows(again).count(where: { Self.same($0, title) }) == 1 else { return cant("The window changed.", view: view) }
        }
        try Task.checkCancellation()
        _ = try await helper.run(command)
        let start = ContinuousClock.now
        repeat {
            view = try await takeLook()
            if Self.same(Self.front(view) ?? "", title) { break }
            if Self.elapsed(start) >= timings.closeFront { return cant("\(title) is not in front.", view: view) }
            try await rest(timings.closePoll)
        } while true

        if let question = Self.question(in: view) { return cant(question + Self.remaining(count, app), view: view) }
        let check = try await guardStep(close, view: view, already: gameApproval, noGame: !game)
        if let end = check.end { return end }
        view = check.fresh ?? view
        guard let confirmed = try? await helper.controls(), Self.same(confirmed.window, title),
              Self.consistentFront(view) else { return cant("\(title) is not in front, so I did not close it.", view: view) }
        if let question = Self.question(in: view, extra: confirmed.all.map(\.name)) {
            return cant(question + Self.remaining(count, app), view: view)
        }
        try Task.checkCancellation()
        try await pc.press(keys)
        return try await waitClosed(title, app: app, count: count, tab: tab, before: view)
    }

    func waitClosed(_ title: String, app: String, count: Int, tab: Bool, before: AgentView) async throws -> AgentResult {
        let start = ContinuousClock.now
        var gone = false
        try await rest(timings.settleFirst)
        while true {
            let (view, lists) = try await lookWithLists()
            let windows = lists.map(Self.openWindows)
            let left = windows?.count { Self.belongs($0, to: app) }
            let remaining = Self.remaining(left, app)
            if let question = Self.question(in: view, after: before) {
                return did(question + remaining, before: before, view: view, end: .cant)
            }
            let missing = windows?.contains(where: { Self.same($0, title) }) == false
                && !Self.same(Self.front(view) ?? "", title) && (tab || (left ?? count) < count)
            if missing && gone {
                return did("Closed \(tab ? "the tab " : "")\(title)." + remaining, before: before, view: view)
            }
            if Self.elapsed(start) >= timings.closeGone && (!missing || gone) {
                return did("I can't confirm that \(title) closed." + remaining, before: before, view: view, end: .cant)
            }
            gone = missing
            try await rest(gone ? timings.settleAgain : timings.closePoll)
        }
    }

    static func remaining(_ count: Int?, _ app: String) -> String {
        guard let count else { return " I couldn't count the remaining windows." }
        return " \(count) \(count == 1 ? "window" : "windows") of \(app) \(count == 1 ? "is" : "are") still open."
    }

    static func newQuestion(in view: AgentView, after before: AgentView) -> String? {
        guard let prompt = question(in: view), prompt != question(in: before) else { return nil }
        return prompt
    }

    /// A question mark that ends a sentence, not the one inside a web address.
    static func asks(_ text: String) -> Bool {
        text.contains("？") || text.range(of: #"\?["”’')\]]*(\s|$)"#, options: .regularExpression) != nil
    }

    static func question(in view: AgentView, after before: AgentView? = nil, extra: [String] = []) -> String? {
        func lines(_ v: AgentView) -> [String] {
            v.sight.words.map(\.text) + (v.sight.controls?.all.map(\.name) ?? []) + v.marks.map(\.name) + [front(v) ?? ""]
        }
        let texts = lines(view) + extra
        let old = Set(before.map(lines) ?? [])
        let cancel = texts.first { ["cancel", "abbrechen", "no", "nein", "stay", "keep editing", "annuler", "non", "cancelar", "annulla", "não"].contains(clean($0)) }
        let prompt = texts.first { Self.asks($0) && (cancel != nil || before != nil && !old.contains($0)) }
        if let prompt { return "The PC asks \"\(clip(prompt, 120))\". Ask the owner." }
        let pattern = #"(?i)\b(don['’]?t save|want to save|save changes|save your|unsaved changes|nicht speichern|änderungen speichern|discard changes|leave (this )?(site|page)|are you sure|close all tabs|changes (you made )?may not be saved)\b"#
        if let line = texts.first(where: { $0.range(of: pattern, options: .regularExpression) != nil }) {
            return "The PC shows \"\(clip(line, 120))\". Ask the owner."
        }
        if let cancel, let choice = texts.first(where: { ["yes", "ja", "save", "discard", "leave", "quit", "ok"].contains(clean($0)) }) {
            return "The PC offers \"\(choice)\" or \"\(cancel)\". Ask the owner."
        }
        return nil
    }

    // MARK: Click, type, press, scroll, drag

    /// A button or link whose press sends or commits something, so a slow site must not get it twice.
    static func submits(_ name: String) -> Bool {
        let text = clean(name)
        guard !text.isEmpty else { return false }
        return text.range(of: #"\b(submit|send|post|publish|share|reply|tweet|save|apply|confirm|upload|checkout|order|pay|buy|purchase|subscribe|finish|complete|senden|absenden|abschicken|speichern|veröffentlichen|teilen|antworten|bewerben|bestätigen|kaufen|bezahlen|bestellen|abonnieren|hochladen|einreichen)\b"#,
                          options: .regularExpression) != nil
    }

    func screenChanged(_ old: AgentView, _ new: AgentView) -> Bool {
        if handChanged(old, new) || Self.front(old) != Self.front(new) { return true }
        return !AgentEyes.difference(old, new).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func click(mark initial: AgentMark, number: Int, double: Bool, right: Bool, view initialView: AgentView) async throws -> AgentResult {
        var view = initialView
        var mark = initial
        let name = mark.name.isEmpty ? mark.kind : mark.name
        let button: MouseButton = right ? .right : .left
        let count = double ? 2 : 1
        let word = right ? "Right-click" : (double ? "Double-click" : "Click")
        let slow = button == .left && ["button", "link"].contains(mark.kind.lowercased())
        let controlName = mark.name.isEmpty ? (view.sight.controls.flatMap { Controls.under(mark.middle, in: $0)?.name } ?? "") : mark.name
        let submitKey = Self.clean(controlName)
        if slow, Self.submits(controlName), let last = lastSubmit, last.name == submitKey,
           now().timeIntervalSince(last.at) < Self.repeatSubmitWindow, !screenChanged(last.view, view) {
            return refused(Self.slowUnchanged, view: view)
        }
        let step = Step(say: "\(word) \"\(name)\"", move: .click(mark.middle, button, count: count, on: AgentEyes.onWords(name)), risk: nil, note: nil)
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
        try Task.checkCancellation()
        try await pc.click(mark.middle, button: button, count: count, hold: 0)
        let settled = try await settle(before: view, slow: slow)
        let label = mark.name.isEmpty ? "\(number)" : "\(number), \(mark.name)"
        let verb = right ? "Right-clicked" : (double ? "Double-clicked" : "Clicked")
        let result = did("\(verb) \(label).", before: view, view: settled, unchanged: slow ? Self.slowUnchanged : nil)
        if slow, Self.submits(controlName) {
            if result.changed { lastSubmit = nil } else { lastSubmit = (submitKey, now(), settled) }
        }
        return result
    }

    func typeText(_ words: String, markNumber: Int?, mark initialMark: AgentMark?, enter: Bool, view initial: AgentView) async throws -> AgentResult {
        guard words.count <= 6000 else {
            return cant("That text is too long to type at once. It can be at most 6,000 characters.", view: initial)
        }
        if let refusal = Self.passwordRefusal(in: initial, mark: initialMark) { return refused(refusal, view: initial) }
        if let initialMark, initialMark.kind != "text", !Self.typableKind(initialMark.kind) {
            return cant("That number isn't a text field.", view: initial)
        }
        var view = initial
        var mark = initialMark
        let text = words.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let say = Self.bar(.type(text, mark: markNumber, enter: enter), view: initial)
        let preview = "Type \"\(Self.clip(text, 40))\"" + (enter ? " and press Enter" : "")
        let typeStep = Step(say: preview, move: .type(text, enter: enter), risk: nil, note: nil)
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
        var approved = pass.approved

        if let target = initialMark {
            guard let found = Self.sameMark(target, in: view, from: initial) else { return missing(target, in: view) }
            if let reason = Self.passwordRefusal(in: view, mark: found) { return refused(reason, view: view) }
            let name = found.name.isEmpty ? found.kind : found.name
            let click = Step(say: "Click \"\(name)\"", move: .click(found.middle, .left, count: 1, on: AgentEyes.onWords(name)), risk: nil, note: nil)
            let check = try await guardStep(click, view: view)
            if let end = check.end { return end }
            let before = view
            view = check.fresh ?? view
            guard let ready = Self.sameMark(found, in: view, from: before),
                  AgentSamePlace.sameAfterClick(old: found, new: ready, oldView: before, newView: view) else {
                return missing(found, in: view)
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
            approved = typing.approved
        }
        if let reason = Self.passwordRefusal(in: view, mark: mark) { return refused(reason, view: view) }
        try Task.checkCancellation()
        try await pc.type(text)
        // An Enter inside the text has run what stood before it.
        if let end = text.lastIndex(of: "\n") { typed = String(text[text.index(after: end)...]) } else { typed += text }
        var said = text.count <= 40 ? "Typed \"\(Self.clip(text, 40))\"" : "Typed \(text.count) characters"
        if let mark, let markNumber { said += " in \(markNumber)" + (mark.name.isEmpty ? "" : ", \(mark.name)") }
        var beforeEnter: AgentView?
        func receipt(_ action: String, in final: AgentView, end: AgentResult.End = .did) -> AgentResult {
            if Self.passwordRefusal(in: final, mark: mark) != nil {
                return did("I typed the text. A password field is now on the screen.", before: initial, view: final, end: .cant)
            }
            let proof: String
            let outcome = typingOutcome(text: text, mark: mark, enter: enter, initial: initial, beforeEnter: beforeEnter, final: final)
            switch outcome {
            case .seen:
                proof = " I can read it on the screen."
            case .movedOn:
                proof = " The window moved on after Enter."
            case .notSeen:
                proof = " NOT SEEN: I can't find the text on the screen. Read the close-up: if it is not there, click into the field and type again."
            case .unclear:
                proof = " I can't check this text by reading. Look at the close-up."
            }
            let answer = did(action + proof, before: initial, view: final, end: end)
            if outcome == .notSeen {
                let other = !AgentEyes.difference(initial, final).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || Self.front(initial) != Self.front(final) || !Self.sameWork(initial, final)
                if !other { return AgentResult(end: end, say: answer.say, view: answer.view, changed: false) }
            }
            return answer
        }
        if enter, let key = KeyPress("enter") {
            let after = try await takeLook()
            beforeEnter = after
            let stopped = said + ". I didn't press Enter. "
            guard Self.sameWork(view, after) else {
                return receipt(stopped + Self.frontWarning(after), in: after, end: .cant)
            }
            if let prompt = Self.newQuestion(in: after, after: view) {
                return receipt(stopped + prompt, in: after, end: .cant)
            }
            if let reason = Self.passwordRefusal(in: after, mark: mark) { return refused(reason, view: after) }
            let press = Step(say: "Press Enter", move: .press(key), risk: nil, note: nil)
            let check = try await guardStep(press, view: after, already: approved)
            if let end = check.end {
                return receipt(stopped + end.say, in: end.view ?? after, end: end.end)
            }
            if let fresh = check.fresh, let reason = Self.passwordRefusal(in: fresh, mark: mark) {
                return refused(reason, view: fresh)
            }
            try Task.checkCancellation()
            try await pc.press(key)
            typed = ""
            said += " and pressed Enter"
        }
        let settled = try await settle(before: view, slow: enter || text.contains("\n"))
        return receipt(said + ".", in: settled)
    }

    static func readable(_ text: String, in view: AgentView) -> Bool {
        func tokens(_ value: String) -> [Substring] {
            value.lowercased().split { !$0.isLetter && !$0.isNumber }
        }
        func close(_ a: Substring, _ b: Substring) -> Bool {
            if a == b { return true }
            guard a.count >= 5, abs(a.count - b.count) <= 1, a.contains(where: \.isLetter) else { return false }
            let short = a.count <= b.count ? a : b, long = a.count <= b.count ? b : a
            let same = zip(short, long).prefix { $0 == $1 }.count
            return short.dropFirst(same + (short.count == long.count ? 1 : 0)) == long.dropFirst(same + 1)
        }
        let wanted = tokens(text)
        let seen = tokens(view.sight.words.map(\.text).joined(separator: " "))
        guard !wanted.isEmpty, wanted.count <= seen.count else { return false }
        return (0...(seen.count - wanted.count)).contains { start in
            wanted.indices.allSatisfy { close(wanted[$0], seen[start + $0]) }
        }
    }

    func scrollPage(down: Bool, pages: Int, markNumber: Int?, mark initialMark: AgentMark?, view initial: AgentView) async throws -> AgentResult {
        var view = initial
        var mark = initialMark
        guard (1...10).contains(pages) else { return cant("Scroll 1 to 10 pages at a time.", view: view) }
        let notches = pages * 8
        var point = CGPoint(x: 0.5, y: 0.5)
        if let mark { point = mark.middle }
        let say = down ? "Scroll down" : "Scroll up"
        let step = Step(say: say, move: .scroll(point, down: down, notches: notches), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        if let fresh = pass.fresh {
            view = fresh
            if let old = mark {
                guard let moved = Self.sameMark(old, in: fresh) else {
                    return missing(old, in: fresh)
                }
                mark = moved
                point = moved.middle
            }
        }
        try Task.checkCancellation()
        try await pc.scroll(at: point, down: down, notches: notches)
        let settled = try await settle(before: view)
        return did(down ? "Scrolled down." : "Scrolled up.", before: view, view: settled)
    }

    func drag(from initialA: AgentMark, fromNumber: Int, to initialB: AgentMark, toNumber: Int, view initial: AgentView) async throws -> AgentResult {
        var view = initial
        var a = initialA
        var b = initialB
        let shortA = a.name.isEmpty ? "\(fromNumber)" : "\"\(a.name)\""
        let shortB = b.name.isEmpty ? "\(toNumber)" : "\"\(b.name)\""
        let say = "Drag \(shortA) to \(shortB)"
        let step = Step(say: say, move: .drag(a.middle, b.middle, hold: 0), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        if let fresh = pass.fresh {
            let before = view
            view = fresh
            guard let movedA = Self.sameMark(a, in: fresh, from: before),
                  AgentSamePlace.sameAfterClick(old: a, new: movedA, oldView: before, newView: fresh) else { return missing(a, in: fresh) }
            guard let movedB = Self.sameMark(b, in: fresh, from: before),
                  AgentSamePlace.sameAfterClick(old: b, new: movedB, oldView: before, newView: fresh) else { return missing(b, in: fresh) }
            a = movedA
            b = movedB
        }
        try Task.checkCancellation()
        try await pc.drag(from: a.middle, to: b.middle, hold: 0)
        let settled = try await settle(before: view)
        let labelA = a.name.isEmpty ? "\(fromNumber)" : "\(fromNumber), \(a.name)"
        let labelB = b.name.isEmpty ? "\(toNumber)" : "\(toNumber), \(b.name)"
        return did("Dragged \(labelA) to \(labelB).", before: view, view: settled)
    }

    // MARK: Volume, mute, wait

    func setVolume(_ percent: Int, view initial: AgentView) async throws -> AgentResult {
        guard let helper else { return cant("There is no helper on the PC to change the sound.", view: initial) }
        guard (0...100).contains(percent) else { return cant("The volume must be between 0 and 100.", view: initial) }
        let command = Command(act: "set_volume", percent: percent)
        let step = Step(say: "Set the volume to \(percent)%", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, view: initial)
        if let end = pass.end { return end }
        let before = pass.fresh ?? initial
        try Task.checkCancellation()
        _ = try await helper.run(command)
        try await rest(timings.settleFirst)
        let settled = try await takeLook()
        return did("Set the volume to \(percent)%.", before: before, view: settled)
    }

    func setMute(_ muted: Bool, view initial: AgentView) async throws -> AgentResult {
        guard let helper else { return cant("There is no helper on the PC to change the sound.", view: initial) }
        let command = Command(act: "mute", on: muted)
        let step = Step(say: muted ? "Mute the sound" : "Turn the sound on", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, view: initial)
        if let end = pass.end { return end }
        let before = pass.fresh ?? initial
        try Task.checkCancellation()
        _ = try await helper.run(command)
        try await rest(timings.settleFirst)
        let settled = try await takeLook()
        return did(muted ? "Muted the sound." : "Turned the sound on.", before: before, view: settled)
    }

    func pauseStep(_ seconds: Double, view initial: AgentView) async throws -> AgentResult {
        let wait = min(5.0, max(0.5, seconds))
        let step = Step(say: "Wait \(Self.number(wait)) seconds", move: .wait(wait), risk: nil, note: nil)
        let pass = try await guardStep(step, view: initial)
        if let end = pass.end { return end }
        let before = pass.fresh ?? initial
        try Task.checkCancellation()
        try await rest(wait)
        let settled = try await takeLook()
        return did("Waited \(Self.number(wait)) seconds.", before: before, view: settled)
    }

    // MARK: Passwords

    static func passwordSays(_ kind: String, _ name: String) -> Bool {
        let k = kind.lowercased(), n = name.lowercased()
        return k.contains("password") || k.contains("passwort") || n.contains("password") || n.contains("passwort")
    }

    static func typableKind(_ kind: String) -> Bool {
        let k = kind.lowercased()
        return k.contains("field") || k.contains("edit") || k.contains("password") || k.contains("document") || k.contains("textbox")
            || k.contains("cell") || k.contains("dataitem")
    }

    static func secretRefusal(_ kind: String, _ name: String) -> String? {
        AgentOwner.secret(kind, name).map(AgentOwner.refusal)
    }

    static func passwordRefusal(in view: AgentView, mark: AgentMark?) -> String? {
        // With a field chosen, only that field counts: a sign-in page has a place for the name too.
        if let hit = view.marks.first(where: { field in
            typableKind(field.kind) && AgentOwner.secret(field.kind, field.name) != nil
                && (mark.map { field.box.contains($0.middle) } ?? true)
        }) { return AgentOwner.secret(hit.kind, hit.name).map(AgentOwner.refusal) }
        if mark == nil, let list = view.sight.controls {
            for control in list.all where typableKind(control.kind) {
                if let reason = secretRefusal(control.kind, control.name) { return reason }
            }
        }
        guard let mark else { return nil }
        let k = mark.kind.lowercased()
        let fieldLike = typableKind(k) || k.contains("field") || k.contains("password")
        if fieldLike, let reason = secretRefusal(mark.kind, mark.name) { return reason }
        if let list = view.sight.controls {
            for control in list.all where control.box.insetBy(dx: -0.01, dy: -0.01).contains(mark.middle) {
                if typableKind(control.kind), let reason = secretRefusal(control.kind, control.name) { return reason }
            }
        }
        return nil
    }

    // MARK: Words

    static func bar(_ act: AgentDo, view: AgentView?) -> String {
        switch act {
        case .open(let name, _): return "Open \(name)"
        case .site(let name, let search): return siteSay(name, search)
        case .folder(let name): return "Open \(name)"
        case .show(let name): return "Show \(name)"
        case .close(let name): return "Close \(name)"
        case .click(let number, let double, let right):
            let word = right ? "Right-click" : (double ? "Double-click" : "Click")
            let name = markName(number, in: view)
            return name.isEmpty ? "\(word) \(number)" : "\(word) \"\(clip(name, 40))\""
        case .type(let words, _, let enter):
            let what = words.count > 40 ? "\(words.count) characters" : "\"\(clip(words, 40))\""
            return "Type \(what)" + (enter ? " and press Enter" : "")
        case .fill(let words, let mark):
            let name = markName(mark, in: view)
            let where_ = name.isEmpty ? "\(mark)" : "\"\(clip(name, 40))\""
            if words.isEmpty { return "Clear \(where_)" }
            let what = words.count > 40 ? "\(words.count) characters" : "\"\(clip(words, 40))\""
            return "Fill \(where_) with \(what)"
        case .pick(let words, let mark):
            let name = markName(mark, in: view)
            return "Pick \"\(clip(words, 40))\"" + (name.isEmpty ? "" : " in \"\(clip(name, 40))\"")
        case .tick(let mark, let on):
            let name = markName(mark, in: view)
            return "\(on ? "Tick" : "Untick") \(name.isEmpty ? "\(mark)" : "\"\(clip(name, 40))\"")"
        case .press(let keys, let times): return "Press \(pretty(keys))" + (times > 1 ? " \(times) times" : "")
        case .hover(let number):
            let name = markName(number, in: view)
            return "Point at \(name.isEmpty ? String(number) : name)"
        case .slide(let number, let percent):
            let name = markName(number, in: view)
            return "Set \(name.isEmpty ? String(number) : name) to \(Self.number(percent))%"
        case .place(let name, let place): return "\(place == "minimize" ? "Minimize" : "Move") \(name ?? "the window")"
        case .scroll(let down, _, _): return down ? "Scroll down" : "Scroll up"
        case .drag(let from, let to):
            let a = markName(from, in: view), b = markName(to, in: view)
            return "Drag \(a.isEmpty ? "\(from)" : "\"\(clip(a, 40))\"") to \(b.isEmpty ? "\(to)" : "\"\(clip(b, 40))\"")"
        case .volume(let percent): return "Set the volume to \(percent)%"
        case .mute(let on): return on ? "Mute the sound" : "Turn the sound on"
        case .wait(let seconds): return "Wait \(number(min(5.0, max(0.5, seconds)))) seconds"
        case .deleteFile(let name, _): return "Delete \(name)"
        case .renameFile(let name, _, _): return "Rename \(name)"
        case .moveFile(let name, _, _): return "Move \(name)"
        case .emptyBin: return "Empty the Recycle Bin"
        case .openBin: return "Open the Recycle Bin"
        case .owner(let words): return "Wait for the owner: \(clip(words, 40))"
        }
    }

    static func markName(_ number: Int, in view: AgentView?) -> String {
        view?.marks.first(where: { $0.number == number })?.name ?? ""
    }

    static func siteSay(_ name: String, _ search: String?) -> String {
        if let search, !search.isEmpty { return "Search \(name) for \"\(clip(search, 40))\"" }
        return "Open \(name)"
    }

    static func number(_ value: Double) -> String {
        if let whole = Int(exactly: value) { return String(whole) }
        return String(format: "%.1f", value)
    }

    static func reason(_ error: any Error) -> String {
        if let pilot = error as? PilotError, let text = pilot.errorDescription, !text.isEmpty { return clip(text, 160) }
        let text = error.localizedDescription
        return text.isEmpty ? "Something went wrong on the PC." : clip(text, 160)
    }

    static func pretty(_ keys: KeyPress) -> String {
        (keys.modifiers + [keys.key]).map { part in
            switch part {
            case "ctrl": "Ctrl"
            case "shift": "Shift"
            case "alt": "Alt"
            case "win": "Win"
            case "enter": "Enter"
            case "escape": "Escape"
            case "tab": "Tab"
            case "space": "Space"
            case "backspace": "Backspace"
            case "delete": "Delete"
            case "up": "Up"
            case "down": "Down"
            case "left": "Left"
            case "right": "Right"
            case "home": "Home"
            case "end": "End"
            case "pageup": "Page Up"
            case "pagedown": "Page Down"
            default: part.count == 1 ? part.uppercased() : part.prefix(1).uppercased() + String(part.dropFirst())
            }
        }.joined(separator: "+")
    }

    static func clip(_ text: String, _ most: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        guard flat.count > most, most > 1 else { return flat }
        return String(flat.prefix(most - 1)) + "…"
    }

    /// Without invisible characters: Edge writes one inside its own name.
    static func visible(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.properties.generalCategory == .format }) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
    }

    static func clean(_ text: String) -> String {
        visible(text).split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    static func same(_ a: String, _ b: String) -> Bool {
        let left = clean(a), right = clean(b)
        return !left.isEmpty && left == right
    }

    static func fits(_ title: String, _ name: String) -> Bool {
        let t = clean(title), n = clean(name)
        guard !t.isEmpty, !n.isEmpty else { return false }
        if t == n { return true }
        let pattern = "(^|[^\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: n) + "([^\\p{L}\\p{N}]|$)"
        return t.range(of: pattern, options: .regularExpression) != nil
    }

    static let noHelper = "Click it in the picture, or press win and type its name."

    static func several(_ kind: String, _ name: String, _ matches: [String]) -> String {
        "Several \(kind) match \"\(name)\". I found \(matches.joined(separator: ", "))."
    }

    static func isGame(_ title: String, _ games: [String]) -> Bool {
        !isBrowser(title) && games.contains { belongs(title, to: $0) || fits(title, $0) }
    }

    static func program(of title: String) -> String {
        var part = visible(title)
        for separator in [" - ", " – ", " — ", " | "] {
            if let range = part.range(of: separator, options: .backwards) { part = String(part[range.upperBound...]) }
        }
        return part.trimmingCharacters(in: .whitespaces)
    }

    static func page(of title: String) -> String {
        String(visible(title).dropLast(program(of: title).count))
    }

    static func browser(_ title: String) -> String? {
        let part = clean(program(of: title))
        let pattern = #"^(?:(?:google|microsoft|mozilla) )?(chrome|edge|firefox|brave|opera|vivaldi|chromium)(?: (?:browser|gx|beta|dev|canary|developer edition|private browsing|\(.*\)))*$"#
        guard part.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return ["chrome", "edge", "firefox", "brave", "opera", "vivaldi", "chromium"].first { fits(part, $0) }
    }

    static func isBrowser(_ title: String) -> Bool { browser(title) != nil }

    static let appNames = [
        ["notepad", "windows notepad", "windows-editor", "editor", "bloc-notes", "bloc de notas", "blocco note", "bloco de notas", "記事本", "メモ帳", "记事本", "блокнот"],
        ["calculator", "rechner", "calculatrice", "calculadora", "calcolatrice", "калькулятор", "電卓", "计算器"],
        ["settings", "windows settings", "einstellungen", "paramètres", "configuración", "impostazioni", "configurações", "параметры", "設定", "设置"],
        ["file explorer", "explorer", "datei-explorer", "explorateur de fichiers", "explorador de archivos", "esplora file"],
        ["task manager", "task-manager", "gestionnaire des tâches", "administrador de tareas"],
        ["visual studio code", "vs code", "vscode"],
        ["microsoft word", "word"], ["microsoft excel", "excel"], ["microsoft powerpoint", "powerpoint"],
        ["microsoft outlook", "outlook"], ["counter-strike 2", "counter strike 2", "cs2", "cs 2"],
        ["grand theft auto v", "gta v", "gta 5"], ["steam", "steam client"], ["paint", "microsoft paint"]
    ]

    static func belongs(_ title: String, to name: String) -> Bool {
        if same(title, name) { return true }
        if let brand = browser(title) { return brand == browser(name) }
        let part = program(of: title)
        if same(part, name) { return true }
        if let group = appNames.first(where: { $0.contains(clean(name)) }), group.contains(clean(part)) { return true }
        // Spelling guesses can find installed apps, but must not decide where the next input goes.
        func key(_ value: String) -> String {
            clean(value).replacingOccurrences(of: #"[™®©]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #" (?:launcher|game|app|x64|x86|\((?:32|64)[- ]bit\)|v?\d+(?:\.\d+)+)$"#,
                                      with: "", options: .regularExpression)
                .replacingOccurrences(of: "-", with: " ")
        }
        let wanted = key(name)
        return !wanted.isEmpty && (key(part) == wanted || key(title) == wanted)
    }

    static func installedProgram(_ spoken: String, in lists: HelperLists) -> QuickMatch<Command> {
        let match = QuickNames.program(spoken, in: lists)
        guard match == .none, let aliases = appNames.first(where: { $0.contains(clean(spoken)) }) else { return match }
        let names = (lists.apps + lists.games).filter { aliases.contains(clean($0)) }
        guard let name = names.first else { return .none }
        return names.count == 1 ? QuickNames.program(name, in: lists) : .several(names)
    }

    static func window(_ spoken: String, in lists: HelperLists) -> QuickMatch<String> {
        let titles = openWindows(lists)
        if let exact = titles.first(where: { same($0, spoken) }) { return .one(exact) }
        let matches = titles.filter { belongs($0, to: spoken) }
        if let first = matches.first { return matches.count == 1 ? .one(first) : .several(matches) }
        let literal = titles.filter { fits($0, spoken) }
        return QuickNames.window(spoken, in: HelperLists(windows: literal))
    }

    static func openWindows(_ lists: HelperLists) -> [String] {
        var windows = lists.windows
        var paired = windows.map(clean)
        for state in lists.states ?? [] {
            if let index = paired.firstIndex(of: clean(state.title)) { paired.remove(at: index) }
            else { windows.append(state.title) }
        }
        return windows.filter { !clean($0).isEmpty }
    }
}
