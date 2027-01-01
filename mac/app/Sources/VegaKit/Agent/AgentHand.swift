import CoreGraphics
import Foundation
import os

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
        /// Time between two peeks while waiting for something to change.
        var peekPoll = 0.05
        /// Time between the peeks of a calm pair.
        var peekCalm = 0.08
        /// How long the picture must stand still after the last change.
        var peekStill = 0.12
        /// How often a loading page may be read with a full look.
        var peekLoad = 0.5
        /// How long a picture may keep changing before it counts as a film.
        var peekChange = 0.6
        /// How long to wait for a change after hover or a plain key when nothing happens.
        var settleQuick = 0.8
        /// How long to wait for the real effect when only the clicked thing itself changed, like a pressed button.
        var settleLocal = 1.0
        /// After Enter the first change is often only a closing list: no look before this.
        var settleEnter = 0.7
        var localAll: Double { settleLocal * settleAll / 1.5 }
        var enterAll: Double { settleEnter * settleAll / 1.5 }
        /// The quick limit, scaled with settleAll when a test makes the normal wait shorter.
        var quickAll: Double { settleQuick * settleAll / 1.5 }
        /// How long peeks without the mask must keep differing before a motion mask is believed.
        var peekConfirm = 0.3
        /// How many more times a picture that changed during the text reading is read again.
        var peekRereads = 2
    }

    let pc: any PC
    let helper: (any Helper)?
    let on: @Sendable (String) async -> Void
    let approve: @Sendable (Step, String) async -> Bool
    /// When the app can say more than yes or no: the owner's answer that refuses the way.
    let answer: (@Sendable (Step, String) async -> ApprovalReply)?
    // The real eyes and the clock, unless a test puts its own in.
    let lookAt: @Sendable (any PC, (any Helper)?) async throws -> AgentView
    /// Reads a picture that is already in hand, instead of asking the PC for another one.
    let readImage: (@Sendable (CGImage) async throws -> AgentView)?
    let peek: @Sendable (any PC) async throws -> CGImage?
    let handChanged: @Sendable (AgentView, AgentView) -> Bool
    let now: @Sendable () -> Date
    let timings: Timings
    /// The owner's own words for this request, as the app heard them from microphone or keyboard.
    let ownerWords: @Sendable () async -> String
    /// Whether the step being carried out says the owner's words for this job said not to save.
    private var stepOwnerSaidNotToSave = false
    /// What the step names and where it points, for a slider without a number and for a note at x and y.
    var stepTarget: String?
    var stepPlace: AgentPoint?
    /// Shows notes over the stream, when the app can.
    let teacher: (any AgentTeacher)?

    var current: AgentView?
    var currentAt = Date.distantPast
    /// The picture of the look before the newest one, for spotting areas that were already moving.
    var previousSource: CGImage?
    var trap = Trap()
    var typed = ""
    /// The part of it in the field that has the focus. What was typed elsewhere names no file.
    var fieldText = ""
    var busy = false
    var waiters: [CheckedContinuation<Void, Never>] = []
    /// Where the last act touched the screen, in 0...1, for the close-up.
    var lastFocus: CGPoint?
    /// The area of the last close-up handed out, in 0...1, for a point given on picture 2.
    var lastCloseUpArea: CGRect?
    /// The place whose picture had changed at the last try to point there. A video or a game changes all the time.
    var movingPlace: CGPoint?
    /// The small place whose close-up she got last, to point there once more or at its neighbour.
    var checkedPlace: CGPoint?
    /// The words that popped up while the mouse rested there, like "Delete": they say what the icon does.
    var checkedWords = ""
    /// The number whose place did not fit it in the last step.
    var clashedMark: AgentMark?
    /// She was told that picture 2 has places of its own.
    var askedPicture = false
    /// Where the last picture was drawn, so that more can be added at the same place.
    var lastDrawn: AgentDrawCall.Drawn?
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
    /// The last yes to a question, for a second act asking the same thing before it is carried out.
    private var recentAnswer: (step: Step, why: String, front: String?, at: Date, used: Bool)?
    /// The owner's "don't save it" was already used for one window.
    var ownerDiscardUsed = false
    /// The last submit-like button pressed without any change, to refuse a second press that would send twice.
    var lastSubmit: (name: String, at: Date, view: AgentView)?
    var knownGames: [String]?
    /// The control the mouse clicked last, and whether that did nothing: the next click on it lets Windows press it.
    var mouseClick: (control: Control, window: String, dead: Bool)?
    /// The mark that was clicked last, for knowing where the keyboard focus is.
    var lastClicked: AgentMark?
    /// The field the last step typed into. The cursor still stands behind those words, so the next part needs no click.
    var typedInto: AgentMark?
    private let ownerMoved = OSAllocatedUnfairLock(initialState: false)
    var needsFieldClick = false
    /// The owner took over since the newest view, so only a full look is safe.
    private var ownerMovedSinceLook = false

    /// The next step must see the handover even if it starts straight away.
    public nonisolated func ownerInput() {
        ownerMoved.withLock { $0 = true }
    }

    private func checkOwnerInput() {
        let changed = ownerMoved.withLock { moved in
            defer { moved = false }
            return moved
        }
        if changed {
            forgetField()
            typed = ""
            needsFieldClick = true
            ownerMovedSinceLook = true
        }
    }

    func checkTypingFocus() throws {
        if ownerMoved.withLock({ $0 }) { throw PilotError.cant("The owner moved the focus. Choose the field again.") }
    }

    static let slowUnchanged = "Nothing has changed yet. The site may be slow: use wait and look before you click it again."
    static let sendsAsk = "This sends something in your name."
    static let repeatSubmitWindow: TimeInterval = 10
    static let repeatAnswerWindow: TimeInterval = 10

    /// `on`: a short line for the bar before each step. `approve`: the owner's click on Go ahead.
    public init(pc: any PC, helper: (any Helper)?, on: @escaping @Sendable (String) async -> Void, approve: @escaping @Sendable (Step, String) async -> Bool,
                ownerWords: @escaping @Sendable () async -> String = { "" }, teacher: (any AgentTeacher)? = nil,
                answer: (@Sendable (Step, String) async -> ApprovalReply)? = nil) {
        let words = ownerWords
        self.init(pc: pc, helper: helper, on: on, approve: approve, answer: answer,
                  lookAt: { pc, helper in try await AgentEyes.look(pc, helper, ownerWords: await words()) },
                  changed: AgentEyes.changed, now: { Date() }, timings: Timings(), ownerWords: ownerWords, teacher: teacher,
                  readImage: { image in try await AgentHand.readPicture(image, helper: helper, ownerWords: await words()) })
    }

    init(
        pc: any PC, helper: (any Helper)?,
        on: @escaping @Sendable (String) async -> Void,
        approve: @escaping @Sendable (Step, String) async -> Bool,
        answer: (@Sendable (Step, String) async -> ApprovalReply)? = nil,
        lookAt: @escaping @Sendable (any PC, (any Helper)?) async throws -> AgentView,
        changed: @escaping @Sendable (AgentView, AgentView) -> Bool,
        now: @escaping @Sendable () -> Date,
        timings: Timings,
        ownerWords: @escaping @Sendable () async -> String = { "" },
        teacher: (any AgentTeacher)? = nil,
        peek: @escaping @Sendable (any PC) async throws -> CGImage? = { try await $0.look() },
        readImage: (@Sendable (CGImage) async throws -> AgentView)? = nil
    ) {
        self.pc = pc; self.helper = helper; self.on = on; self.approve = approve; self.answer = answer
        self.lookAt = lookAt; self.readImage = readImage; self.handChanged = changed; self.now = now; self.timings = timings; self.ownerWords = ownerWords
        self.teacher = teacher
        self.peek = peek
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
        checkOwnerInput()
        let known = current, knownAt = currentAt, knownOwner = ownerMovedSinceLook
        defer { current = known; currentAt = knownAt; ownerMovedSinceLook = knownOwner }
        return try await takeLook()
    }

    public func perform(_ step: AgentStep) async throws -> AgentResult {
        await lock()
        defer {
            stepOwnerSaidNotToSave = false
            stepTarget = nil
            stepPlace = nil
            unlock()
        }
        let result = try await performLocked(step)
        // A step that really happened uses up the last yes. One that could not be carried out keeps it for a retry.
        if result.end == .did || result.changed { recentAnswer = nil }
        return result
    }

    private func performLocked(_ step: AgentStep) async throws -> AgentResult {
        try Task.checkCancellation()
        stepOwnerSaidNotToSave = step.ownerSaidNotToSave
        stepTarget = step.target
        stepPlace = step.place
        if step.worked == .no { mouseClick?.dead = true }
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

        // The number may stand on another thing than the one she means: nothing is touched then.
        if let seen = current, let why = AgentTarget.mismatch(step.target, act: step.act, in: seen) {
            return addingCloseUp(to: cant(why, view: seen), previous: before, focus: nil)
        }

        // Check the place when the name alone cannot confirm the number.
        var first = step.act
        if let seen = current, let place = step.place {
            switch checkPlace(place, for: step.act, in: seen) {
            case .fits: break
            case .use(let act): first = act
            case .clash(let why): return addingCloseUp(to: cant(why, view: seen), previous: before, focus: nil)
            }
        }

        if case .point = first {} else { checkedPlace = nil }
        if step.place == nil { clashedMark = nil }

        var lines: [String] = []
        var changes: [Bool] = []
        var changed = false
        var end = AgentResult.End.did
        var fixedArea: CGRect?
        for (i, act) in actions.enumerated() {
            guard end == .did else {
                lines.append("\(i + 1). Skipped.")
                changes.append(false)
                continue
            }
            let result: AgentResult
            do {
                result = try await run(i == 0 ? first : act, chained: actions.count > 1)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let pilot = error as? PilotError, case .noStream = pilot { throw error }
                result = cant(Self.reason(error), view: current)
            }
            try Task.checkCancellation()
            if result.end == .did || result.changed { recentAnswer = nil }
            if focus == nil { focus = lastFocus }
            let effect = result.changes.first ?? result.changed
            if actions.count == 1 {
                return addingCloseUp(to: Self.withChanges(result, [effect]), previous: before, focus: focus)
            }
            fixedArea = result.closeUpArea
            changed = changed || result.changed
            changes.append(effect)
            end = result.end
            lines.append("\(i + 1). " + result.say.split(whereSeparator: \.isNewline).joined(separator: " "))
        }
        return addingCloseUp(to: AgentResult(end: end, say: lines.joined(separator: "\n"), view: current, changed: changed, changes: changes, closeUpArea: fixedArea), previous: before, focus: focus)
    }

    private static func withChanges(_ result: AgentResult, _ changes: [Bool]) -> AgentResult {
        AgentResult(end: result.end, say: result.say, view: result.view, changed: result.changed, changes: changes, closeUpArea: result.closeUpArea)
    }

    /// Where an act touched the screen, from the marks it used.
    static func focus(of act: AgentDo, marks: [Int: AgentMark], in view: AgentView) -> CGPoint? {
        func point(_ mark: AgentMark) -> CGPoint { clickPoint(for: mark, in: view) }
        switch act {
        case .click(let mark, _, _), .hover(let mark), .slide(let mark, _):
            return marks[mark].map(point)
        case .type(_, let mark, _), .scroll(_, _, let mark):
            return mark.flatMap { marks[$0].map(point) }
        case .fill(_, let mark), .pick(_, let mark), .tick(let mark, _):
            return marks[mark].map(point)
        case .drag(let from, let to):
            guard let a = marks[from], let b = marks[to] else { return nil }
            let pa = point(a), pb = point(b)
            return CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)
        default:
            return nil
        }
    }

    func addingCloseUp(to result: AgentResult, previous: AgentView?, focus: CGPoint?) -> AgentResult {
        guard let view = result.view else { return result }
        let full = addingCloseUp(to: view, previous: previous, focus: focus, fixed: result.closeUpArea)
        return AgentResult(end: result.end, say: result.say, view: full, changed: result.changed, changes: result.changes)
    }

    @discardableResult
    func addingCloseUp(to view: AgentView, previous: AgentView?, focus: CGPoint?, fixed: CGRect? = nil) -> AgentView {
        let area = fixed ?? AgentCloseUp.area(view: view, previous: previous, focus: focus)
        let data = area.flatMap { AgentCloseUp.closeUp(view: view, area: $0) }
        lastCloseUpArea = data == nil ? nil : area
        let full = view.withCloseUp(data)
        trackFront(full)
        current = full
        return full
    }

    func forgetField() {
        fieldText = ""
        lastClicked = nil
        typedInto = nil
    }

    /// Remembers which window was in front before the newest front change.
    func trackFront(_ view: AgentView) {
        if let current, lastClicked != nil, Self.newQuestion(in: view, after: current, typed: typed) != nil {
            forgetField()
        }
        guard let new = Self.front(view), !Self.clean(new).isEmpty else { return }
        if let last = lastKnownFront, Self.clean(last) != Self.clean(new) {
            frontBefore = last
            uploadApproved = nil
            forgetField()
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
        return try await finishLook(view) { try await picture() }
    }

    /// The window title repair and slow-helper retry after a picture, shared by a fresh look and a handed-over one.
    func finishLook(_ view: AgentView, retry: () async throws -> AgentView) async throws -> AgentView {
        guard let helper, !view.windows.contains(where: { $0.front == true }),
              Self.front(view) == nil || Self.front(view)?.count == 80 else { return view }
        let lists = try? await helper.lists()
        try Task.checkCancellation()
        if now().timeIntervalSince(currentAt) > timings.stale { return try await retry() }
        return withWindows(view, lists)
    }

    func picture(using shared: (any Helper)? = nil) async throws -> AgentView {
        try Task.checkCancellation()
        let view = try await lookAt(pc, shared ?? helper)
        try Task.checkCancellation()
        notePicture(view)
        return view
    }

    /// Remembers the picture before this one, so areas that were already moving can be left out.
    /// `pair`: both pictures were looked at without a step between them; a picture read after a step
    /// differs from the one before the step by the step's own change, not by a video playing.
    func notePicture(_ view: AgentView, pair: Bool = true) {
        if pair, let last = current?.source {
            previousSource = last
        } else if !pair {
            previousSource = nil
        }
        trackFront(view)
        current = view
        currentAt = now()
        ownerMovedSinceLook = false
        trap.look(at: view.sight.words)
    }

    /// Reads one picture that was already handed over: the same text and control reading as a full look.
    static func readPicture(_ image: CGImage, helper: (any Helper)?, ownerWords: String) async throws -> AgentView {
        try await AgentEyes.look(helper, ownerWords: ownerWords, picture: { image }, read: { try await Eyes.see($0) })
    }

    /// The calm picture the peeks found, read with text and controls, without asking the PC for another one.
    func readCalm(_ calm: AgentPeek) async throws -> AgentView {
        guard let readImage else { return try await takeLook() }
        let view: AgentView
        do {
            view = try await readImage(calm.image)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return try await takeLook()
        }
        try Task.checkCancellation()
        notePicture(view, pair: false)
        return try await finishLook(view) { try await picture() }
    }

    func withWindows(_ view: AgentView, _ lists: HelperLists?) -> AgentView {
        guard let lists else { return view }
        knownGames = lists.games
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

    /// The eyes and the opening step need the same list, just for this picture.
    private struct PictureHelper: Helper {
        let base: any Helper
        let listing: Task<HelperLists, any Error>
        func lists() async throws -> HelperLists { try await listing.value }
        func controls() async throws -> ControlList? { try await base.controls() }
        func run(_ command: Command) async throws -> String { try await base.run(command) }
    }

    /// The window list and the picture describe the same moment as closely as possible.
    func lookWithLists() async throws -> (AgentView, HelperLists?) {
        guard let helper else { return (try await picture(), nil) }
        let listing = Task { try await helper.lists() }
        defer { listing.cancel() }
        var view = try await picture(using: PictureHelper(base: helper, listing: listing))
        var lists = await withTaskCancellationHandler {
            try? await listing.value
        } onCancel: {
            listing.cancel()
        }
        try Task.checkCancellation()
        if now().timeIntervalSince(currentAt) > timings.stale { view = try await picture() }
        if !view.windows.isEmpty, lists?.states?.isEmpty ?? true { lists?.states = view.windows }
        return (withWindows(view, lists), lists)
    }

    // MARK: Peeks

    /// One picture only, when the PC can give one without a full look.
    func peekNow() async throws -> CGImage? {
        try Task.checkCancellation()
        do {
            let image = try await peek(pc)
            try Task.checkCancellation()
            return image
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    /// The acts whose marks come from the current picture.
    static func usesCurrentPicture(_ act: AgentDo) -> Bool {
        switch act {
        case .click, .type, .fill, .tick, .pick, .hover, .point, .lookClose, .slide, .scroll, .drag, .press:
            return true
        default:
            return false
        }
    }

    /// The newest view again, when a peek shows that nothing changed since it was taken.
    func currentByPeek() async throws -> AgentView? {
        guard let view = current, let source = view.source, !ownerMovedSinceLook,
              now().timeIntervalSince(currentAt) <= 20 else { return nil }
        guard let image = try await peekNow(), !ownerMoved.withLock({ $0 }),
              AgentPeek.same(source, image) else { return nil }
        currentAt = now()
        return view
    }

    /// The same view when a peek shows nothing changed, else a full look.
    func refreshed(_ view: AgentView) async throws -> AgentView {
        if let source = view.source, let image = try await peekNow(), !ownerMoved.withLock({ $0 }), AgentPeek.same(source, image) {
            currentAt = now()
            return view
        }
        return try await takeLook()
    }

    /// After a click: the earlier view when a peek shows only the clicked box may have changed.
    func focusedLook(after mark: AgentMark, before view: AgentView) async throws -> AgentView {
        guard let source = view.source, let image = try await peekNow() else { return try await takeLook() }
        if !ownerMoved.withLock({ $0 }), AgentPeek.focusOnly(source, image, box: mark.box) {
            currentAt = now()
            return view
        }
        return try await takeLook()
    }

    func scene(_ view: AgentView, ownerWords: String = "") -> Guard.Scene {
        let made = Guard.Scene(words: view.sight.words, size: view.sight.size, typed: typed, fieldText: fieldText, trap: trap, controls: view.sight.controls, previousWindow: frontBefore, ownerWords: ownerWords, front: Self.front(view), field: lastClicked.flatMap { $0.name.isEmpty ? nil : $0.name })
        trap = made.trap
        return made
    }

    struct Pass {
        let end: AgentResult?
        let fresh: AgentView?
        var approved: String?
    }

    /// Checks a step with Guard. On a yes from the owner, looks again before anyone acts.
    func guardStep(_ step: Step, view: AgentView, already: String? = nil, closingGame: Bool = false, noGame: Bool = false, allowFrontMove: Bool = false) async throws -> Pass {
        var latest = view
        // A yes covers only the act it was given for, never another one.
        var approved = already.flatMap { why in
            granted.contains { $0.why == why && Self.overlaps($0.step, step) } ? why : nil
        }
        let ownerNow = await ownerWords()
        let spoken = ownerSubmitUsed ? "" : ownerNow
        // Said once, it counts for one window: another file later in the same job is asked about.
        let saidNotSave = !ownerDiscardUsed && (stepOwnerSaidNotToSave || AgentPopup.saveChoice(ownerNow) == .doNotSave)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            switch Guard.check(step, on: scene(latest, ownerWords: spoken), ownerSaidNotToSave: saidNotSave) {
            case .go:
                // The owner's words were the go-ahead for this one plain submit press.
                if !spoken.isEmpty, case .ask(let plain) = Guard.check(step, on: scene(latest)), plain == Self.sendsAsk {
                    ownerSubmitUsed = true
                }
                if saidNotSave, case .ask(let plain) = Guard.check(step, on: scene(latest)), plain == Guard.discardAsk {
                    ownerDiscardUsed = true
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
                // The same question answered yes a moment ago, before that step was carried out, counts here once.
                // With the app's own answer closure the app keeps track of that yes itself.
                if answer == nil, attempt == 0, let recent = recentAnswer, !recent.used, now().timeIntervalSince(recent.at) >= 0,
                   now().timeIntervalSince(recent.at) <= Self.repeatAnswerWindow,
                   Self.sameQuestion(recent, step: step, why: why, front: Self.front(latest)) {
                    recentAnswer?.used = true
                    approved = why
                    granted.append((step, why))
                    if why == Self.sendsAsk { ownerSubmitUsed = true }
                    return Pass(end: nil, fresh: attempt == 0 ? nil : latest, approved: why)
                }
                guard attempt < 2 else { return Pass(end: cant("The question keeps changing.", view: latest), fresh: nil) }
                attempt += 1
                let game = "The game may not have saved your progress."
                let message = closingGame ? (why == "This closes a window." ? game : game + " " + why)
                    : noGame && why == "This closes a window." ? SpokenTrust.plainClose : why
                let askedFront = Self.front(latest)
                let reply: ApprovalReply
                if let answer {
                    reply = await answer(step, message)
                } else {
                    reply = await approve(step, message) ? .yes : .no
                }
                try Task.checkCancellation()
                switch reply {
                case .otherWay(let said):
                    recentAnswer = nil
                    return Pass(end: cant(SpokenApproval.otherWayMessage(said), view: latest), fresh: nil)
                case .no:
                    recentAnswer = nil
                    return Pass(end: refused("The owner said no.", view: latest), fresh: nil)
                case .yes:
                    break
                }
                approved = why
                if answer == nil { recentAnswer = (step: step, why: why, front: askedFront, at: now(), used: false) }
                granted.append((step, why))
                if why == Self.sendsAsk { ownerSubmitUsed = true }
                // An unnamed file can't be recognized on the next step.
                if why.contains("to the web site.") { uploadApproved = why.contains("This gives the file \"") ? why : nil }
                latest = try await takeLook()
                if !Self.sameFront(view, latest) {
                    if allowFrontMove { return Pass(end: nil, fresh: latest, approved: approved) }
                    return Pass(end: unexpected(latest), fresh: nil)
                }
                if let prompt = Self.newQuestion(in: latest, after: view) {
                    return Pass(end: cant(prompt, view: latest), fresh: nil)
                }
            }
        }
    }

    private static func sameQuestion(_ recent: (step: Step, why: String, front: String?, at: Date, used: Bool), step: Step, why: String, front: String?) -> Bool {
        guard let then = recent.front.map(clean), let now = front.map(clean), !then.isEmpty, then == now else { return false }
        return SpokenTrust.sameThing(step, why: why, step: recent.step, why: recent.why)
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
        checkOwnerInput()
        defer { checkOwnerInput() }
        let previous = current
        lastFocus = nil
        if case .type(_, let number, _) = act {
            // Wait until the fresh password check before putting words in the bar.
            if let previous, let reason = passwordReason(in: previous, mark: number.flatMap { n in previous.marks.first { $0.number == n } }) {
                return refused(reason, view: previous)
            }
            if let previous, let number, let old = previous.marks.first(where: { $0.number == number }),
               AgentOwner.isCaptchaPart(old, in: previous) {
                return refused(AgentOwner.refused(AgentOwner.captchaMessage), view: previous)
            }
        } else if case .fill(_, let number) = act {
            if let previous, let reason = passwordReason(in: previous, mark: previous.marks.first { $0.number == number }) {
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
            let numbers = Self.numbers(in: act)
            let watched = !(previous?.marks.contains { numbers.contains($0.number) && AgentPeek.isUnwatched($0.box) } ?? false)
            if watched, Self.usesCurrentPicture(act), let fresh = try await currentByPeek() {
                view = fresh
            } else {
                view = try await takeLook()
            }
        }
        try Task.checkCancellation()
        let numbers = Self.numbers(in: act)
        let original = previous ?? view
        if case .point = act {
            guard Self.sameWork(original, view) else { return unexpected(view) }
        }
        if case .lookClose(let x, let y, let mark) = act {
            if chained, let question = Self.newQuestion(in: view, after: original) { return cant(question, view: view) }
            return try await lookClose(x: x, y: y, mark: mark, original: original, view: view)
        }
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
        lastFocus = Self.focus(of: act, marks: marks, in: view)

        let result: AgentResult
        do {
            if case .point = act {
                result = try await runPoint(act, original: original, view: view)
            } else {
                result = try await execute(act, view: view, marks: marks, lists: lists, mustConfirm: chained)
            }
        } catch {
            typedInto = nil
            throw error
        }
        switch act {
        case .type(_, _, false) where result.end == .did && Self.front(view) == lastKnownFront:
            typedInto = Self.clickedMark(of: act, marks: marks)
        case .wait: break
        default: typedInto = nil
        }
        if case .type = act, result.end != .did { lastClicked = nil }
        if case .press(let keys, _) = act, result.end != .refused, Self.movesFocus(keys) {
            fieldText = ""
            lastClicked = nil
        }
        if result.end == .did {
            if case .press = act {
                // Focus-moving keys were already handled above.
            } else if case .type(_, _, true) = act {
                lastClicked = nil
            } else if let clicked = Self.clickedMark(of: act, marks: marks), Self.front(view) == lastKnownFront {
                switch act {
                case .type: break // Already recorded the new text.
                case .fill: fieldText = Guard.fileNameField(clicked.name) ? "" : typed
                default: fieldText = ""
                }
                if case .click(_, _, false) = act, Self.typableKind(clicked.kind) || clicked.kind == "text" {
                    needsFieldClick = false
                }
                lastClicked = clicked
            }
            switch act {
            case .slide, .drag, .place: forgetField()
            default: break
            }
            if let after = result.view, Self.newQuestion(in: after, after: view, typed: typed) != nil {
                forgetField()
            }
        }
        guard chained, result.end == .did, let after = result.view else { return result }
        // A close-up in place of a click needs another look before any keys go out.
        if case .point = act, let area = result.closeUpArea {
            return AgentResult(end: .cant, say: result.say, view: after, changed: false, closeUpArea: area)
        }
        if let question = Self.newQuestion(in: after, after: view) {
            return AgentResult(end: .cant, say: result.say + " " + question, view: after, changed: result.changed, changes: result.changes)
        }
        switch act {
        case .open, .show, .site, .folder, .close, .deleteFile, .renameFile, .moveFile, .sendToMac, .emptyBin, .openBin:
            break // These verify the new front window themselves.
        default:
            if !Self.sameWork(view, after) {
                return AgentResult(end: .cant, say: result.say + " " + Self.frontWarning(after), view: after, changed: result.changed, changes: result.changes)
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
            guard number == 0 || marks[number] != nil else { return cant("There is no number \(number) in the newest picture.", view: view) }
            let point = number == 0 ? stepPlace.flatMap { screenPoint(for: $0) }
                .map { AgentPoint(x: Int(($0.x * 1000).rounded()), y: Int(($0.y * 1000).rounded()), target: stepTarget ?? "") } : nil
            return try await slide(mark: marks[number], number: number, percent: percent, view: view, target: stepTarget, point: point)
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
        case .sendToMac(let name, let folder):
            return try await sendToMac(name: name, folder: folder, view: view)
        case .emptyBin:
            return try await emptyBin(view: view)
        case .openBin:
            return try await openBin(view: view)
        case .owner(let words):
            ownerInput()
            return AgentResult(end: .did, say: "Waiting for the owner: \(Self.clip(words, 80)).", view: view, changed: false)
        case .teach(let notes):
            return try await teach(notes, marks: marks, view: view)
        case .draw(let parts, let number):
            return try await drawPicture(parts, mark: number.flatMap { marks[$0] }, number: number, view: view)
        case .point, .lookClose:
            return cant("That place cannot be used here.", view: view)
        }
    }

    static func numbers(in act: AgentDo) -> [Int] {
        switch act {
        case .click(let number, _, _): return [number]
        case .type(_, let mark, _), .draw(_, let mark): return mark.map { [$0] } ?? []
        case .teach(let notes): return notes.prefix(1).compactMap { $0.mark > 0 ? $0.mark : nil }
        case .fill(_, let mark), .pick(_, let mark): return [mark]
        case .tick(let mark, _): return [mark]
        case .scroll(_, _, let mark): return mark.map { [$0] } ?? []
        case .drag(let from, let to): return from == to ? [from] : [from, to]
        case .slide(0, _): return []
        case .hover(let number), .slide(let number, _): return [number]
        default: return []
        }
    }

    /// The mark an act clicks, so the next keys know where the focus is.
    static func clickedMark(of act: AgentDo, marks: [Int: AgentMark]) -> AgentMark? {
        switch act {
        case .click(let number, _, _), .fill(_, let number), .pick(_, let number), .tick(let number, _):
            return marks[number]
        case .type(_, let mark, _):
            return mark.flatMap { marks[$0] }
        default:
            return nil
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

    private static let desktopTitles: Set<String> = [
        "program manager", "desktop", "windows desktop", "desktop window", "the screen", "programm-manager",
        "gestionnaire de programmes", "administrador de programas", "gestione programmi",
    ]

    /// Sure that the desktop or no window is in front, so typed words would go nowhere.
    static func noWindowTakesText(_ view: AgentView) -> Bool {
        if let title = front(view) {
            return desktopTitles.contains(clean(title).lowercased())
        }
        // A window without a title still has buttons or boxes. Without a list nobody knows, so she may type.
        return view.sight.controls.map { $0.all.isEmpty } ?? false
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

    /// Whether a mark found at the old place still means the same thing: same kind and name, and same state.
    private static func sameAtPlace(_ old: AgentMark, _ hit: AgentMark) -> Bool {
        guard AgentSamePlace.sameKindAtPlace(old.kind, hit.kind), old.on == hit.on else { return false }
        let a = clean(old.name), b = clean(hit.name)
        if a.isEmpty && b.isEmpty { return true }
        if a.isEmpty || b.isEmpty { return AgentSamePlace.isFieldKind(old.kind) || AgentSamePlace.isTickKind(old.kind) }
        if AgentSamePlace.isFieldKind(old.kind) || AgentSamePlace.isTickKind(old.kind) {
            return !AgentSamePlace.namesClearlyDiffer(hit.name, old.name)
        }
        return alike(old.name, hit.name) || AgentSamePlace.sameName(old.name, hit.name) || AgentEyes.sameReading(old.name, hit.name)
    }

    // Only a helper control in the same box may change its counter. Text and moved marks need the same name.
    static func sameMark(_ old: AgentMark, in view: AgentView, from original: AgentView? = nil) -> AgentMark? {
        // Pixels first: when the place did not change and the same work is in front, the number means the same thing.
        if let original, sameWork(original, view), AgentSamePlace.unchanged(old: original, new: view, box: old.box) {
            let hit = AgentSamePlace.markAtPlace(of: old, in: view)
            let named = AgentSamePlace.isFieldKind(old.kind) || AgentSamePlace.isTickKind(old.kind)
            let atPlace = view.marks.filter { AgentSamePlace.samePlace(old.box, $0.box) || $0.box.contains(old.middle) }
            let placed = atPlace.isEmpty || (view.marks.contains(hit) && sameAtPlace(old, hit))
            if placed, !(named && AgentSamePlace.fieldClearlyDiffers(hit, old: old, in: view, from: original)),
               clear(clickPoint(for: hit, in: view), for: hit, in: view) { return hit }
        }
        // Things without a name are only told apart by their place.
        if AgentEyes.nameless(old.name) {
            if let original, !sameWork(original, view) { return nil }
            let hits = view.marks.filter { $0.kind == old.kind && AgentEyes.nameless($0.name) && sameBox($0.box, old.box) }
            guard hits.count == 1, clear(clickPoint(for: hits[0], in: view), for: hits[0], in: view) else { return nil }
            return hits[0]
        }
        // A field whose place still holds a field is the same field, even if focus or a caret changed its pixels.
        if AgentSamePlace.isFieldKind(old.kind) {
            let fields = view.marks.filter { m in
                m.kind == old.kind && m.on == old.on
                    && AgentSamePlace.fieldsOverlap(old.box, m.box)
                    && !AgentSamePlace.fieldClearlyDiffers(m, old: old, in: view, from: original)
                    && clear(clickPoint(for: m, in: view), for: m, in: view)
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
                guard let hit = markFor(control), clear(clickPoint(for: hit, in: view), for: hit, in: view) else { return nil }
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
                if let hit = targets.first { return clear(clickPoint(for: hit, in: view), for: hit, in: view) ? hit : nil }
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
                return clear(clickPoint(for: field, in: view), for: field, in: view) ? field : nil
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
        if candidates.count == 1, let hit = candidates.first, clear(clickPoint(for: hit, in: view), for: hit, in: view) {
            return !old.name.isEmpty || sameBox(old.box, hit.box) ? hit : nil
        }
        let oldIsRow = AgentSamePlace.isRowMark(old, in: view)
        if let list, let under = Controls.under(old.middle, in: list),
           Controls.smallKinds.contains(under.kind) || Controls.listKinds.contains(under.kind) {
            if !(oldIsRow && AgentSamePlace.partOfRow(under.box, row: old.box)) { return nil }
        }
        guard candidates.isEmpty, !old.name.isEmpty,
              !view.marks.contains(where: { m in
                  guard m.box.contains(old.middle) else { return false }
                  return !(oldIsRow && AgentSamePlace.partOfRow(m.box, row: old.box))
              }),
              (original?.marks.filter(exact).count ?? 1) == 1 else { return nil }
        let found = view.marks.filter(exact)
        // "Open (next to Report)" had a twin. Once one of the two is gone, a plain "Open" elsewhere may be the other one.
        guard AgentEyes.plain(old.name) == old.name || found.allSatisfy({ $0.name == old.name }) else { return nil }
        guard found.count == 1, let one = found.first, distance(one.middle, old.middle) <= 0.15,
              clear(clickPoint(for: one, in: view), for: one, in: view) else { return nil }
        return one
    }

    /// The same thing again in a fresh view: same cleaned name and kind, at nearly the same place,
    /// or the only thing with that name and kind in the whole view, which may have moved.
    static func refind(_ old: AgentMark, in view: AgentView) -> AgentMark? {
        let same = view.marks.filter { mark in
            guard mark.kind.lowercased() == old.kind.lowercased() else { return false }
            let left = clean(old.name), right = clean(mark.name)
            if left.isEmpty || right.isEmpty { return left.isEmpty && right.isEmpty }
            return alike(old.name, mark.name) || left == right
        }
        guard !same.isEmpty else { return nil }
        let placed = same.filter { samePlace(old, $0) }
        if placed.count == 1 { return placed[0] }
        if placed.count > 1 { return nil }
        return same.count == 1 ? same[0] : nil
    }

    private static func samePlace(_ old: AgentMark, _ mark: AgentMark) -> Bool {
        if old.box.width > 0, old.box.height > 0, sameBox(old.box, mark.box) { return true }
        let slack: CGFloat = 0.01
        if mark.box.insetBy(dx: -slack, dy: -slack).contains(old.middle) { return true }
        if old.box.width > 0, old.box.height > 0, old.box.insetBy(dx: -slack, dy: -slack).contains(mark.middle) { return true }
        return distance(old.middle, mark.middle) <= 0.02
    }

    static func sameBox(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        return !overlap.isNull && !overlap.isEmpty &&
            overlap.width * overlap.height >= 0.8 * max(a.width * a.height, b.width * b.height)
    }

    // MARK: Click point of a row

    private struct RowCell {
        let box: CGRect
        let name: String
    }

    private static let actionKinds: Set<String> = ["button", "checkbox", "radio", "switch", "slider", "menu", "tab"]

    /// Where a mark is really clicked: its middle, except for a row. A row with column cells is clicked on its name cell,
    /// and a child with an action of its own is never clicked by accident.
    static func clickPoint(for mark: AgentMark, in view: AgentView) -> CGPoint {
        guard AgentSamePlace.isRowMark(mark, in: view) else { return mark.middle }
        let actions = rowActions(for: mark, in: view)
        let cells = rowCells(for: mark, in: view)
        if !cells.isEmpty {
            let ordered = cells.sorted { a, b in
                if abs(a.box.minY - b.box.minY) > max(a.box.height, b.box.height) * 0.5 { return a.box.minY < b.box.minY }
                return a.box.minX < b.box.minX
            }
            let named = ordered.first { cell in
                let name = foldedCellName(cell.name)
                return name == "name" || name == "file name" || name == "filename"
            }
            let cell = named ?? ordered[0]
            let x = cell.box.minX + min(cell.box.width * 0.15, 0.03)
            let preferred = CGPoint(x: min(cell.box.maxX - 0.001, max(cell.box.minX + 0.001, x)), y: cell.box.midY)
            // A checkbox or a button can take up the entire first cell.
            if let point = freePoint(in: cell.box, preferred: preferred, avoiding: actions) { return point }
        }
        if !blocked(mark.middle, by: actions) { return mark.middle }
        return freePoint(in: mark.box, preferred: nil, avoiding: actions) ?? mark.middle
    }

    private static func foldedCellName(_ name: String) -> String {
        AgentEyes.cleanName(name).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private static func freePoint(in box: CGRect, preferred: CGPoint?, avoiding actions: [CGRect]) -> CGPoint? {
        if let preferred, box.contains(preferred), !blocked(preferred, by: actions) { return preferred }
        let ys: [CGFloat] = [0.5, 0.25, 0.75, 0.12, 0.88]
        let steps = 24
        for fy in ys {
            for i in 0..<steps {
                let fx = 0.02 + CGFloat(i) / CGFloat(steps - 1) * 0.96
                let p = CGPoint(x: box.minX + box.width * fx, y: box.minY + box.height * fy)
                if !blocked(p, by: actions) { return p }
            }
        }
        return nil
    }

    private static func blocked(_ point: CGPoint, by actions: [CGRect]) -> Bool {
        actions.contains { $0.insetBy(dx: -0.0015, dy: -0.0015).contains(point) }
    }

    /// The cells of a row: edit or text children, from the controls or from marks already built.
    private static func rowCells(for mark: AgentMark, in view: AgentView) -> [RowCell] {
        var out: [RowCell] = []
        if let list = view.sight.controls {
            for c in list.all where AgentSamePlace.partOfRow(c.box, row: mark.box) && AgentSamePlace.isRowCellControlKind(c.kind) {
                if !out.contains(where: { sameBox($0.box, c.box) }) {
                    out.append(RowCell(box: c.box, name: AgentEyes.cleanName(c.name)))
                }
            }
        }
        for m in view.marks where m != mark && AgentSamePlace.partOfRow(m.box, row: mark.box) {
            guard m.kind == "field" || m.kind == "cell" else { continue }
            // A combobox inside a row is an action of its own, not a cell.
            if let list = view.sight.controls,
               let c = list.all.first(where: { sameBox($0.box, m.box) }),
               c.kind.lowercased().contains("combo") { continue }
            if !out.contains(where: { sameBox($0.box, m.box) }) {
                out.append(RowCell(box: m.box, name: m.name))
            }
        }
        return out
    }

    /// Child controls and marks inside the row that have an action of their own.
    private static func rowActions(for mark: AgentMark, in view: AgentView) -> [CGRect] {
        var out: [CGRect] = []
        if let list = view.sight.controls {
            for c in list.all where AgentSamePlace.partOfRow(c.box, row: mark.box) {
                let raw = c.kind.lowercased()
                let isLink = raw.contains("hyperlink") || raw == "link"
                let isAction = isLink || raw.contains("button") || raw.contains("check") || raw.contains("radio")
                    || raw.contains("switch") || raw.contains("toggle") || raw == "slider"
                    || raw.contains("combo") || raw.contains("menuitem") || raw.contains("menu item")
                    || raw.contains("tabitem")
                guard isAction else { continue }
                if isLink, AgentSamePlace.sameName(c.name, mark.name) { continue }
                if !out.contains(where: { sameBox($0, c.box) }) { out.append(c.box) }
            }
        }
        for m in view.marks where m != mark && AgentSamePlace.partOfRow(m.box, row: mark.box) {
            let kind = m.kind.lowercased()
            var action = actionKinds.contains(kind)
            // An entry inside a bigger entry is a thing of its own too.
            if kind == "link" || kind == "list" { action = !AgentSamePlace.sameName(m.name, mark.name) }
            guard action else { continue }
            if !out.contains(where: { sameBox($0, m.box) }) { out.append(m.box) }
        }
        return out
    }

    static func clear(_ point: CGPoint, for mark: AgentMark, in view: AgentView) -> Bool {
        guard mark.box.contains(point), CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) else { return false }
        let row = AgentSamePlace.isRowMark(mark, in: view)
        if row, blocked(point, by: rowActions(for: mark, in: view)) { return false }
        // An outside dialog or menu over the row's middle still covers its place.
        if row, point != mark.middle, !clearOne(mark.middle, for: mark, in: view, row: true) { return false }
        return clearOne(point, for: mark, in: view, row: row)
    }

    /// An invisible control like the light dismiss Windows puts over a window or behind a popup is no obstacle.
    private static func invisibleControl(_ control: Control, over mark: AgentMark) -> Bool {
        guard control.enabled else { return false }
        let kind = control.kind.lowercased()
        if AgentSamePlace.isFieldControl(kind) { return false }
        let box = control.box.standardized
        guard box.width > 0, box.height > 0 else { return false }
        // Covers (almost) the whole window.
        if box.width >= 0.85, box.height >= 0.85 { return true }
        let area = box.width * box.height
        if area >= 0.8 { return true }
        // Much bigger than the mark and shows nothing of its own at that place.
        let markArea = mark.box.width * mark.box.height
        guard markArea > 0, area >= 4 * markArea, box.contains(mark.middle) else { return false }
        let name = AgentEyes.cleanName(control.name).lowercased()
        if name.isEmpty { return true }
        let dismiss: Set<String> = ["close", "light dismiss", "lightdismiss", "dismiss", "close popup", "close menu", "popup"]
        if dismiss.contains(name) { return true }
        let markName = AgentEyes.cleanName(mark.name)
        return !markName.isEmpty && !AgentSamePlace.namesClearlyDiffer(control.name, markName)
    }

    private static func clearOne(_ point: CGPoint, for mark: AgentMark, in view: AgentView, row: Bool) -> Bool {
        guard mark.box.contains(point), CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) else { return false }
        if view.marks.contains(where: { other in
            guard other != mark, other.box.contains(point) else { return false }
            // Cells and texts inside a row are its own parts, never another thing over it.
            if row, AgentSamePlace.partOfRow(other.box, row: mark.box) { return false }
            // A field inside a field (a combobox and its edit) is the same field, unless it has another real name.
            if AgentSamePlace.isFieldKind(mark.kind), AgentSamePlace.isFieldKind(other.kind),
               AgentSamePlace.fieldsOverlap(other.box, mark.box) {
                // A bigger box around this one is no obstacle, whatever it is called.
                if other.box.contains(mark.box), !sameBox(other.box, mark.box) { return false }
                return AgentSamePlace.namesClearlyDiffer(other.name, mark.name)
            }
            // A drop-down and its chosen entry at the same place are the same thing for a click.
            if AgentSamePlace.isComboPair(mark.kind, other.kind), AgentSamePlace.fieldsOverlap(other.box, mark.box),
               !AgentSamePlace.namesClearlyDiffer(other.name, mark.name) { return false }
            return !other.box.contains(mark.box) || sameBox(other.box, mark.box)
        }) { return false }
        guard let list = view.sight.controls else { return true }
        for control in list.all where control.box.contains(point) {
            if row, AgentSamePlace.partOfRow(control.box, row: mark.box) { continue }
            if invisibleControl(control, over: mark) { continue }
            let kind = control.kind.lowercased()
            if AgentSamePlace.isFieldKind(mark.kind), AgentSamePlace.isFieldControl(kind),
               AgentSamePlace.fieldsOverlap(control.box, mark.box) {
                guard control.enabled else { return false }
                let around = control.box.contains(mark.box) && !sameBox(control.box, mark.box)
                if !around, AgentSamePlace.namesClearlyDiffer(control.name, mark.name) { return false }
                continue
            }
            // A drop-down and its chosen entry at the same place are the same thing for a click.
            if AgentSamePlace.isComboPair(mark.kind, kind), AgentSamePlace.fieldsOverlap(control.box, mark.box) {
                guard control.enabled else { return false }
                if AgentSamePlace.namesClearlyDiffer(control.name, mark.name) { return false }
                continue
            }
            guard Controls.smallKinds.contains(kind) || Controls.listKinds.contains(kind) || AgentSamePlace.isRowControlKind(kind) else { continue }
            if !sameBox(control.box, mark.box) {
                if control.box.contains(mark.box) && (Controls.listKinds.contains(kind) || typableKind(kind) || kind == "tabitem" || AgentSamePlace.isRowControlKind(kind)) {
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
            case "edit", "combobox", "combo box": "field"
            case "button": control.on == nil ? "button" : "switch"
            case "splitbutton", "split button": "button"
            case "tabitem", "tab item": "tab"
            case "listitem", "treeitem", "list item", "tree item": "list"
            case "dataitem", "data item", "cell", "tablecell", "table cell", "datacell", "data cell": "cell"
            case "hyperlink": "link"
            case "menuitem", "menu item": "menu"
            case "radiobutton", "radio button": "radio"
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
        Self.missingResult(old, in: view)
    }

    nonisolated static func missingResult(_ old: AgentMark, in view: AgentView) -> AgentResult {
        func cant(_ why: String) -> AgentResult {
            AgentResult(end: .cant, say: why, view: view, changed: false)
        }
        // The same thing, once, somewhere else: say its new number so she can go on at once.
        if !old.name.isEmpty {
            let key = Self.clean(old.name)
            let same = view.marks.filter { $0.kind == old.kind && $0.on == old.on && Self.clean($0.name) == key }
            if same.count == 1, let one = same.first, one.number != old.number,
               !Self.sameBox(one.box, old.box), !one.box.contains(old.middle) {
                return cant("Number \(old.number) moved: \(one.name) is now \(one.number).")
            }
        }
        let there = view.marks.filter { $0.box.contains(old.middle) }.min {
            $0.box.width * $0.box.height < $1.box.width * $1.box.height
        }
        let control = view.sight.controls.flatMap { Controls.under(old.middle, in: $0) }
        let size = view.sight.size
        let at = CGPoint(x: old.middle.x * size.width, y: old.middle.y * size.height)
        let word = view.sight.words.first { $0.box.insetBy(dx: -8, dy: -8).contains(at) }?.text ?? ""
        let name = [control?.name, there?.name, word, there?.kind, control?.kind]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        // Never say "I can't find X again. I see X there now."
        if !old.name.isEmpty, !name.isEmpty,
           Self.clean(name) == Self.clean(old.name) || Self.alike(name, old.name) || AgentEyes.sameReading(name, old.name) {
            if let cover = Self.coverName(over: old, in: view) {
                return cant("I can't find number \(old.number) again. \"\(Self.clip(old.name, 60))\" is covered by \"\(Self.clip(cover, 60))\" there now.")
            }
            return cant("I can't find number \(old.number) again. \"\(Self.clip(old.name, 60))\" is there, but I can't click it safely now.")
        }
        let now = name.isEmpty ? "There is no clear target there now." : "I see \"\(Self.clip(name, 60))\" there now."
        return cant("I can't find number \(old.number) again. " + now)
    }

    /// What stands over the old place that is not the thing she saw there.
    private static func coverName(over old: AgentMark, in view: AgentView) -> String? {
        var found: [(name: String, area: CGFloat)] = []
        if let list = view.sight.controls {
            for control in list.all where control.box.contains(old.middle) {
                let kind = control.kind.lowercased()
                let real = AgentEyes.cleanName(control.name)
                if !real.isEmpty, Self.alike(real, old.name) || AgentEyes.sameReading(real, old.name) { continue }
                if AgentSamePlace.isFieldKind(old.kind), AgentSamePlace.isFieldControl(kind),
                   AgentSamePlace.fieldsOverlap(control.box, old.box) { continue }
                if AgentSamePlace.isComboPair(old.kind, kind), AgentSamePlace.fieldsOverlap(control.box, old.box) { continue }
                guard !real.isEmpty || Controls.smallKinds.contains(kind) || Controls.listKinds.contains(kind)
                        || AgentSamePlace.isRowControlKind(kind) else { continue }
                let label = real.isEmpty ? kind : real
                if !label.isEmpty { found.append((label, control.box.width * control.box.height)) }
            }
        }
        for mark in view.marks where mark.box.contains(old.middle) && mark != old {
            let real = AgentEyes.cleanName(mark.name)
            if !real.isEmpty, Self.alike(real, old.name) || AgentEyes.sameReading(real, old.name) { continue }
            if AgentSamePlace.isFieldKind(old.kind), AgentSamePlace.isFieldKind(mark.kind),
               AgentSamePlace.fieldsOverlap(mark.box, old.box) { continue }
            if AgentSamePlace.isComboPair(old.kind, mark.kind), AgentSamePlace.fieldsOverlap(mark.box, old.box) { continue }
            if mark.box.contains(old.box), !sameBox(mark.box, old.box) { continue }
            let label = real.isEmpty ? mark.kind : real
            if !label.isEmpty { found.append((label, mark.box.width * mark.box.height)) }
        }
        return found.min { $0.area < $1.area }?.name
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

    static func seconds(since instant: ContinuousClock.Instant) -> Double {
        elapsed(instant)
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
    /// `near`: the clicked place, when a change there alone does not yet show what the click did.
    func settle(before: AgentView, slow: Bool = false, quick: Bool = false, near: CGRect? = nil) async throws -> AgentView {
        if before.source != nil, let view = try await settleByPeeks(before: before, slow: slow, quick: quick, near: near) {
            return view
        }
        return try await settleFully(before: before, slow: slow)
    }

    /// Peeks until the picture changes, then until it stands still, and only then reads one full view.
    /// nil when peeking is not possible, so the caller runs the full look path.
    func settleByPeeks(before: AgentView, slow: Bool, quick: Bool, near: CGRect? = nil) async throws -> AgentView? {
        guard let source = before.source, let sourcePeek = AgentPeek(source) else { return nil }
        let start = ContinuousClock.now
        let limit = slow ? timings.slowAll : (quick ? timings.quickAll : timings.settleAll)
        let wasLoading = Self.loading(before)
        let waitLimit = slow ? limit / 2 : limit
        let localLimit = min(limit, timings.localAll)
        // Areas that were already moving before the step, like a playing video, may be left out once confirmed.
        var motion = previousSource.flatMap { AgentPeek.motion($0, source) }
        var previous: AgentPeek?
        var lastPeek: AgentPeek?
        var delay = 0.0
        var firstPeekAt: ContinuousClock.Instant?
        // A change only inside the mask counts as soon as the picture without the mask stands still.
        var insideStillAt: ContinuousClock.Instant?
        var insideAcceptedAt: ContinuousClock.Instant?
        // The first picture is compared at once, with no blind rest.
        while previous == nil {
            let elapsed = Self.elapsed(start)
            if elapsed >= waitLimit { return try await takeLook() }
            let pause = min(delay, waitLimit - elapsed)
            if pause > 0 { try await rest(pause) }
            guard let image = try await peekNow(), let peek = AgentPeek(image) else { return nil }
            if firstPeekAt == nil { firstPeekAt = .now }
            if AgentPeek.faintlyDiffers(sourcePeek, peek, ignoring: motion) {
                previous = peek
                break
            }
            if motion != nil, AgentPeek.faintlyDiffers(sourcePeek, peek) {
                if let last = lastPeek {
                    if insideStillAt == nil || !AgentPeek.calm(last, peek) {
                        insideStillAt = .now
                    } else if let stillSince = insideStillAt, Self.seconds(since: stillSince) >= timings.peekStill {
                        // The mask hid no video: the picture only inside it stood still.
                        motion = nil
                        previous = peek
                        insideAcceptedAt = stillSince
                        break
                    }
                } else {
                    insideStillAt = .now
                }
            } else {
                insideStillAt = nil
            }
            lastPeek = peek
            delay = timings.peekPoll
        }
        guard var previous else { return try await takeLook() }
        var lastChanged = previous
        let changeStart = ContinuousClock.now
        var lastChangeAt = insideAcceptedAt ?? changeStart
        var lastFullLookAt: ContinuousClock.Instant?
        var sawWide = false
        // The mask is used for calm and rereading only once it is confirmed as really moving.
        var confirmed = false
        var movedInside = false
        func calmNow(_ a: AgentPeek, _ b: AgentPeek) -> Bool {
            if AgentPeek.calm(a, b) { return true }
            // Motion elsewhere says nothing about a popup inside the mask.
            guard let motion, AgentPeek.calm(a, b, ignoring: motion) else { return false }
            if movedInside, let first = firstPeekAt, Self.seconds(since: first) >= timings.peekConfirm {
                confirmed = true
            }
            movedInside = true
            return confirmed
        }
        // Then wait until it stands still, for a while after the last change.
        while true {
            let elapsed = Self.elapsed(start)
            if elapsed >= limit { return try await takeLook() }
            let activeMotion = confirmed ? motion : nil
            // A film plays on; one that keeps changing for long is one too.
            let film = sawWide && elapsed >= limit * 0.4
            let keepsChanging = !sawWide && Self.seconds(since: changeStart) > timings.peekChange
                && Self.seconds(since: lastChangeAt) < timings.peekStill
            if film || keepsChanging {
                if slow {
                    let due = lastFullLookAt.map { Self.seconds(since: $0) >= timings.peekLoad } ?? true
                    if due {
                        let view = try await takeLook()
                        lastFullLookAt = .now
                        if wasLoading || !Self.loading(view) { return view }
                    }
                } else {
                    return try await takeLook()
                }
            }
            try await rest(min(timings.peekCalm, max(0, limit - elapsed)))
            guard let image = try await peekNow(), let peek = AgentPeek(image) else { return nil }
            if !calmNow(previous, peek) {
                if AgentPeek.moving(previous, peek, ignoring: activeMotion) || AgentPeek.moving(lastChanged, peek, ignoring: activeMotion) { sawWide = true }
                previous = peek
                lastChanged = peek
                lastChangeAt = .now
                continue
            }
            // Two peeks agree. Hold still for the full calm time after the last change.
            let still = Self.seconds(since: lastChangeAt)
            if still < timings.peekStill {
                try await rest(timings.peekStill - still)
                guard let againImage = try await peekNow(), let again = AgentPeek(againImage) else { return nil }
                if !calmNow(peek, again) {
                    let motionNow = confirmed ? motion : nil
                    if AgentPeek.moving(peek, again, ignoring: motionNow) || AgentPeek.moving(lastChanged, again, ignoring: motionNow) { sawWide = true }
                    previous = again
                    lastChanged = again
                    lastChangeAt = .now
                    continue
                }
                previous = again
            } else {
                previous = peek
            }
            // It stands still, but maybe only the clicked control itself or a loading sign did something so far.
            let usedMotion = confirmed ? motion : nil
            let waited = Self.elapsed(start)
            if waited < waitLimit, !AgentPeek.faintlyDiffers(sourcePeek, previous, ignoring: usedMotion) { continue }
            if slow, near == nil, waited < timings.enterAll { continue }
            if waited < localLimit,
               AgentPeek.same(sourcePeek, previous, ignoring: usedMotion)
                || near.map({ AgentPeek.sameOutside(sourcePeek, previous, box: $0, ignoring: usedMotion) }) ?? false { continue }
            let due = lastFullLookAt.map { Self.seconds(since: $0) >= timings.peekLoad } ?? true
            if !due { continue }
            let view = try await readCalm(previous)
            lastFullLookAt = .now
            if !wasLoading, Self.loading(view) { continue }
            return try await rereadIfChanged(view, fallback: previous, motion: confirmed ? motion : nil)
        }
    }

    /// After reading: if the screen changed meanwhile, read the newer picture, at most a few times.
    func rereadIfChanged(_ view: AgentView, fallback: AgentPeek, motion: AgentPeek.Motion?) async throws -> AgentView {
        var view = view
        var rereads = 0
        while rereads < timings.peekRereads {
            guard let image = try await peekNow(), let peek = AgentPeek(image) else { return view }
            let base = view.source.flatMap { AgentPeek($0) } ?? fallback
            if AgentPeek.same(base, peek, ignoring: motion) { return view }
            // Without a handed-over picture, a film or game changing widely stays as today: no reread.
            if readImage == nil, AgentPeek.moving(base, peek, ignoring: motion) { return view }
            view = try await readCalm(peek)
            rereads += 1
        }
        return view
    }

    /// Today's settling with full looks: the fallback when peeking is not possible.
    func settleFully(before: AgentView, slow: Bool) async throws -> AgentView {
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
        guard let command else {
            var said = "I could not find an app or game called \"\(spoken)\" on the PC."
            if let onScreen = Self.onScreenNamed(spoken, in: view) {
                said += " \"\(spoken)\" is on the screen as number \(onScreen.number): double_click it."
            }
            return cant(said, view: view)
        }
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
            let gameCheck = try await guardStep(close, view: view, closingGame: true, allowFrontMove: true)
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
            if Self.elapsed(start) >= timings.closeFront { return cant("\(title) is not in front, so I did not close it.", view: view) }
            try await rest(timings.closePoll)
        } while true

        if let question = Self.question(in: view) { return cant(question + Self.remaining(count, app), view: view) }
        let check = try await guardStep(close, view: view, already: gameApproval, noGame: !game, allowFrontMove: true)
        if let end = check.end { return end }
        view = check.fresh ?? view
        var confirmed = try? await helper.controls()
        // A yes may have been given while another window came forward: show the same window again, under that yes.
        if !Self.frontIs(title, view: view, controls: confirmed) {
            _ = try await helper.run(command)
            let retry = ContinuousClock.now
            repeat {
                view = try await takeLook()
                confirmed = try? await helper.controls()
                if Self.frontIs(title, view: view, controls: confirmed) { break }
                if Self.elapsed(retry) >= timings.closeFront {
                    return cant("\(title) is not in front, so I did not close it.", view: view)
                }
                try await rest(timings.closePoll)
            } while true
        }
        guard let confirmed, Self.frontIs(title, view: view, controls: confirmed) else {
            return cant("\(title) is not in front, so I did not close it.", view: view)
        }
        if let question = Self.question(in: view, extra: confirmed.all.map(\.name)) {
            return cant(question + Self.remaining(count, app), view: view)
        }
        try Task.checkCancellation()
        try await pc.press(keys)
        return try await waitClosed(title, app: app, count: count, tab: tab, before: view)
    }

    private static func frontIs(_ title: String, view: AgentView, controls: ControlList?) -> Bool {
        guard let controls, Self.same(controls.window, title), Self.consistentFront(view),
              Self.same(Self.front(view) ?? "", title) else { return false }
        return true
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

    func repeatsSubmit(_ name: String, in view: AgentView) -> Bool {
        guard Self.submits(name), let last = lastSubmit, last.name == Self.clean(name) else { return false }
        return now().timeIntervalSince(last.at) < Self.repeatSubmitWindow && !screenChanged(last.view, view)
    }

    func rememberSubmit(_ name: String, changed: Bool, in view: AgentView) {
        if Self.submits(name) { lastSubmit = changed ? nil : (Self.clean(name), now(), view) }
    }

    func click(mark initial: AgentMark, number: Int, double: Bool, right: Bool, view initialView: AgentView, freshCheck: ((AgentView) -> String?)? = nil) async throws -> AgentResult {
        var view = initialView
        var mark = initial
        let name = mark.name.isEmpty ? mark.kind : mark.name
        let button: MouseButton = right ? .right : .left
        let count = double ? 2 : 1
        let word = right ? "Right-click" : (double ? "Double-click" : "Click")
        let slow = button == .left && ["button", "link"].contains(mark.kind.lowercased())
        let controlName = mark.name.isEmpty ? (view.sight.controls.flatMap { Controls.under(mark.middle, in: $0)?.name } ?? "") : mark.name
        if slow, repeatsSubmit(controlName, in: view) {
            return refused(Self.slowUnchanged, view: view)
        }
        var point = Self.clickPoint(for: mark, in: view)
        if AgentSamePlace.isRowMark(mark, in: view), !Self.clear(point, for: mark, in: view) {
            return missing(mark, in: view)
        }
        let step = Step(say: "\(word) \"\(name)\"", move: .click(point, button, count: count, on: AgentEyes.onWords(name)), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        if let fresh = pass.fresh {
            let before = view
            view = fresh
            if let why = freshCheck?(fresh) { return cant(why, view: fresh) }
            guard let moved = Self.sameMark(mark, in: fresh, from: before),
                  AgentSamePlace.sameAfterClick(old: mark, new: moved, oldView: before, newView: fresh) else {
                return missing(mark, in: fresh)
            }
            mark = moved
            point = Self.clickPoint(for: mark, in: view)
        }
        let control = !double && !right ? Self.pressableControl(for: mark, in: view) : nil
        if let stop = try await sendClick(at: point, button: button, count: count, control: control, in: view) { return stop }
        // A tick or a caret in the clicked thing is all that such a click does; a button's own pressed look is not.
        let own: Set<String> = ["checkbox", "radio", "switch", "slider", "field"]
        let settled = try await settle(before: view, slow: slow, near: own.contains(mark.kind.lowercased()) ? nil : mark.box)
        let label = mark.name.isEmpty ? "\(number)" : "\(number), \(mark.name)"
        let verb = right ? "Right-clicked" : (double ? "Double-clicked" : "Clicked")
        let result = did("\(verb) \(label).", before: view, view: settled, unchanged: slow ? Self.slowUnchanged : nil)
        if slow { rememberSubmit(controlName, changed: result.changed, in: settled) }
        if !result.changed { mouseClick?.dead = true }
        return result
    }

    func typeText(_ words: String, markNumber: Int?, mark initialMark: AgentMark?, enter: Bool, view initial: AgentView) async throws -> AgentResult {
        if needsFieldClick, initialMark == nil { return cant("Choose the number of the field to type in.", view: initial) }
        if markNumber == nil, Self.noWindowTakesText(initial) {
            return cant("No window takes the text now. Click into the window first, then type again.", view: initial)
        }
        guard words.count <= 6000 else {
            return cant("That text is too long to type at once. It can be at most 6,000 characters.", view: initial)
        }
        if let refusal = passwordReason(in: initial, mark: initialMark) { return refused(refusal, view: initial) }
        if let initialMark, initialMark.kind != "text", !Self.typableKind(initialMark.kind) {
            return cant("That number isn't a text field.", view: initial)
        }
        // The words go there: Enter in a search box is no sending, Enter in a form's field may be.
        if let initialMark, initialMark != lastClicked {
            fieldText = ""
            lastClicked = initialMark
        }
        var view = initial
        var mark = initialMark
        let text = words.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let say = Self.bar(.type(text, mark: markNumber, enter: enter), view: initial)
        let preview = "Type \"\(Self.clip(text, 40))\"" + (enter ? " and press Enter" : "")
        let typeStep = Step(say: preview, move: .type(text, enter: enter), risk: nil, note: nil)
        await on(say)
        if now().timeIntervalSince(currentAt) > timings.stale {
            view = try await refreshed(initial)
            guard Self.sameWork(initial, view) else { return unexpected(view) }
            if let prompt = Self.newQuestion(in: view, after: initial) { return cant(prompt, view: view) }
            if let reason = passwordReason(in: view, mark: mark) { return refused(reason, view: view) }
        }
        let pass = try await guardStep(typeStep, view: view)
        if let end = pass.end { return end }
        view = pass.fresh ?? view
        var approved = pass.approved

        // Only in a text area: a small field may have handed the focus on to the next one by itself.
        if let target = initialMark, target.box.height > 0.1, let last = typedInto, last.kind == target.kind, last.name == target.name, Self.sameBox(last.box, target.box) {
            // A click would put the cursor in the middle of what is there already.
            guard let found = Self.sameMark(target, in: view, from: initial) else { return missing(target, in: view) }
            mark = found
        } else if let target = initialMark {
            guard let found = Self.sameMark(target, in: view, from: initial) else { return missing(target, in: view) }
            if let reason = passwordReason(in: view, mark: found) { return refused(reason, view: view) }
            let name = found.name.isEmpty ? found.kind : found.name
            let foundPoint = Self.clickPoint(for: found, in: view)
            let click = Step(say: "Click \"\(name)\"", move: .click(foundPoint, .left, count: 1, on: AgentEyes.onWords(name)), risk: nil, note: nil)
            let check = try await guardStep(click, view: view)
            if let end = check.end { return end }
            let before = view
            view = check.fresh ?? view
            guard let ready = Self.sameMark(found, in: view, from: before),
                  AgentSamePlace.sameAfterClick(old: found, new: ready, oldView: before, newView: view) else {
                return missing(found, in: view)
            }
            if let reason = passwordReason(in: view, mark: ready) { return refused(reason, view: view) }
            try Task.checkCancellation()
            let readyPoint = Self.clickPoint(for: ready, in: view)
            try await pc.click(readyPoint, button: .left, count: 1, hold: 0)
            if let last = typedInto, last.kind == target.kind, last.name == target.name, Self.sameBox(last.box, target.box), let end = KeyPress("end") {
                // More words for the same line go behind the ones that are there.
                try await pc.press(end)
            }
            let focused = try await focusedLook(after: ready, before: view)
            guard Self.sameWork(view, focused) else { return unexpected(focused) }
            if let prompt = Self.newQuestion(in: focused, after: view) { return cant(prompt, view: focused) }
            if let reason = passwordReason(in: focused, mark: ready) { return refused(reason, view: focused) }
            guard let field = Self.sameMark(ready, in: focused), field.box.contains(readyPoint) else {
                return missing(ready, in: focused)
            }
            let typing = try await guardStep(typeStep, view: focused, already: approved)
            if let end = typing.end { return end }
            view = typing.fresh ?? focused
            guard let still = Self.sameMark(field, in: view), still.box.contains(readyPoint) else { return missing(field, in: view) }
            mark = still
            approved = typing.approved
        }
        if let reason = passwordReason(in: view, mark: mark) { return refused(reason, view: view) }
        try Task.checkCancellation()
        try checkTypingFocus()
        try await pc.type(text)
        needsFieldClick = false
        // An Enter inside the text has run what stood before it.
        if let end = text.lastIndex(of: "\n") { typed = String(text[text.index(after: end)...]) } else { typed += text }
        fieldText = text.contains("\n") ? typed : fieldText + text
        var said = text.count <= 40 ? "Typed \"\(Self.clip(text, 40))\"" : "Typed \(text.count) characters"
        if let mark, let markNumber { said += " in \(markNumber)" + (mark.name.isEmpty ? "" : ", \(mark.name)") }
        var beforeEnter: AgentView?
        func receipt(_ action: String, in final: AgentView, end: AgentResult.End = .did) -> AgentResult {
            if passwordReason(in: final, mark: mark) != nil {
                return did("I typed the text. A password field is now on the screen.", before: initial, view: final, end: .cant)
            }
            let proof: String
            let outcome = typingOutcome(text: text, mark: mark, enter: enter, initial: initial, beforeEnter: beforeEnter, final: final)
            switch outcome {
            case .seen:
                proof = " I can read it on the screen."
            case .partlySeen:
                proof = " The box shows only a part of it, and that part is right."
            case .missingLineBreak(let a, let b):
                proof = " NOT RIGHT: the line break between \"\(Self.clip(a, 30))\" and \"\(Self.clip(b, 30))\" is missing. Put only that right: click between them and press Enter, or clear it and type it again."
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
            // The text itself changed the screen. Only a change after Enter can prove sending.
            if enter, end == .did, let beforeEnter {
                return Self.withChanges(answer, [screenChanged(beforeEnter, final)])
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
            if let prompt = Self.newQuestion(in: after, after: view, typed: words) {
                return receipt(stopped + prompt, in: after, end: .cant)
            }
            if let reason = passwordReason(in: after, mark: mark) { return refused(reason, view: after) }
            let press = Step(say: "Press Enter", move: .press(key), risk: nil, note: nil)
            let check = try await guardStep(press, view: after, already: approved)
            if let end = check.end {
                return receipt(stopped + end.say, in: end.view ?? after, end: end.end)
            }
            if let fresh = check.fresh, let reason = passwordReason(in: fresh, mark: mark) {
                return refused(reason, view: fresh)
            }
            try Task.checkCancellation()
            try checkTypingFocus()
            beforeEnter = check.fresh ?? after
            try await pc.press(key)
            typed = ""
            fieldText = ""
            said += " and pressed Enter"
        }
        var settled = try await settle(before: view, slow: enter || text.contains("\n"))
        var outcome = typingOutcome(text: text, mark: mark, enter: enter, initial: initial, beforeEnter: beforeEnter, final: settled)
        // Put a lost line break right by itself, at most twice, only when the field is certainly
        // multi-line, the text is known, and nothing moved: the cursor is at the end of what was typed.
        if !enter, case .missingLineBreak = outcome {
            var repairs = 0
            while repairs < 2, case .missingLineBreak = outcome {
                try Task.checkCancellation()
                if ownerMoved.withLock({ $0 }) { break }
                guard let field = mark, Self.sameWork(view, settled), Self.fieldStillThere(field, in: settled),
                      Self.canRepairLineBreaks(mark: field, in: settled),
                      let fix = Self.lineBreakFix(text: text, initial: initial, final: settled, field: field),
                      let left = KeyPress("left"), let right = KeyPress("right"), let enterKey = KeyPress("enter") else { break }
                var stopped = false
                for _ in 0..<fix.steps {
                    try Task.checkCancellation()
                    if ownerMoved.withLock({ $0 }) { stopped = true; break }
                    try await pc.press(left)
                    try await rest(min(timings.repeatKey, 0.015))
                }
                if stopped { break }
                try Task.checkCancellation()
                if ownerMoved.withLock({ $0 }) { break }
                try await pc.press(enterKey)
                try await rest(min(timings.repeatKey, 0.015))
                for _ in 0..<fix.steps {
                    try Task.checkCancellation()
                    if ownerMoved.withLock({ $0 }) { stopped = true; break }
                    try await pc.press(right)
                    try await rest(min(timings.repeatKey, 0.015))
                }
                if stopped { break }
                repairs += 1
                settled = try await settle(before: settled, slow: false)
                outcome = typingOutcome(text: text, mark: mark, enter: enter, initial: initial, beforeEnter: beforeEnter, final: settled)
            }
        }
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
        if let mark { point = Self.clickPoint(for: mark, in: view) }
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
                point = Self.clickPoint(for: moved, in: view)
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
        var fromPoint = Self.clickPoint(for: a, in: view)
        var toPoint = Self.clickPoint(for: b, in: view)
        let step = Step(say: say, move: .drag(fromPoint, toPoint, hold: 0), risk: nil, note: nil)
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
            fromPoint = Self.clickPoint(for: a, in: view)
            toPoint = Self.clickPoint(for: b, in: view)
        }
        try Task.checkCancellation()
        try await pc.drag(from: fromPoint, to: toPoint, hold: 0)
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

    /// The field clicked last, when it is a field and this view still shows it.
    private func lastClickedField(in view: AgentView) -> AgentMark? {
        guard let clicked = lastClicked, Self.typableKind(clicked.kind) else { return nil }
        return Self.sameMark(clicked, in: view)
    }

    /// The password rule for a step: a step without a mark judges by the field clicked last.
    func passwordReason(in view: AgentView, mark: AgentMark?) -> String? {
        let clicked = mark == nil ? lastClickedField(in: view) : nil
        return Self.passwordRefusal(in: view, mark: mark, clicked: clicked)
    }

    /// Keys that can move the keyboard focus away from the field clicked last.
    static func movesFocus(_ keys: KeyPress) -> Bool {
        if AgentOwner.clearsFocus(keys) { return true }
        // Keys that move the focus or open a bar without changing the window title.
        if keys.modifiers.isEmpty, ["f3", "f6", "f10"].contains(keys.key) { return true }
        if keys.modifiers == ["ctrl"], ["e", "f", "g", "k", "l"].contains(keys.key) { return true }
        return keys.modifiers == ["ctrl", "shift"] && keys.key == "g"
    }

    static func passwordRefusal(in view: AgentView, mark: AgentMark?, clicked: AgentMark? = nil) -> String? {
        if mark == nil, let clicked {
            // A field was clicked before: only that field says whether the keys are safe.
            switch AgentOwner.secretFocus(in: view, clicked: clicked) {
            case nil, .other:
                return nil
            case .secret(let secret):
                return AgentOwner.refusal(for: secret)
            case .unknown:
                return AgentOwner.secretField(in: view).map { AgentOwner.refusal(for: $0) }
            }
        }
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
        case .point(let p):
            let verb: String
            switch p.action {
            case .double: verb = "Double-click"
            case .right: verb = "Right-click"
            case .hover: verb = "Point at"
            case .click: verb = "Click"
            }
            return "\(verb) \"\(clip(p.target, 40))\""
        case .lookClose:
            return "Look closer"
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
        case .sendToMac(let name, _): return "Send \(name) to your Mac"
        case .emptyBin: return "Empty the Recycle Bin"
        case .openBin: return "Open the Recycle Bin"
        case .owner(let words): return "Wait for the owner: \(clip(words, 40))"
        case .teach: return "Show where to click"
        case .draw: return "Draw the picture"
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

    static let noHelper = "Click it in the picture: the start menu or the taskbar."

    static func several(_ kind: String, _ name: String, _ matches: [String]) -> String {
        "Several \(kind) match \"\(name)\". I found \(matches.joined(separator: ", "))."
    }

    static func isGame(_ title: String, _ games: [String]) -> Bool {
        !isBrowser(title) && !isLauncherOrStore(title) && games.contains { belongs(title, to: $0) || fits(title, $0) }
    }

    /// Program words that name a shop, a launcher or a helper, never a running game.
    private static let notGameSuffix: Set<String> = [
        "launcher", "store", "client", "library", "hub", "settings", "updater", "installer", "wallpaper",
    ]
    private static let notGamePrograms: Set<String> = [
        "steam", "steam client", "steam library", "steam store",
        "epic games", "epic games launcher", "epic games store", "epic games library",
        "battle net", "blizzard battle net", "blizzards battle net", "blizzard battle.net",
        "gog galaxy", "gog com", "gog",
        "ea app", "ea desktop", "ea", "origin", "electronic arts",
        "ubisoft connect", "ubisoft", "uplay",
        "xbox", "xbox app", "xbox console companion",
        "discord", "discord ptb", "discord canary", "discord beta",
        "wallpaper engine", "microsoft store", "windows store",
        "riot client", "rockstar games launcher", "amazon games", "itch", "itch io",
    ]

    static func isLauncherOrStore(_ title: String) -> Bool {
        let name = program(of: title)
        var plain = clean(name)
            .replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !plain.isEmpty else { return false }
        if notGamePrograms.contains(plain) { return true }
        let tokens = plain.split(separator: " ").map(String.init)
        if let last = tokens.last, notGameSuffix.contains(last) { return true }
        // Drop a trailing edition mark such as "beta" or "preview" and look again.
        if tokens.count > 1, ["beta", "preview", "insider", "ptb", "canary", "dev"].contains(tokens.last ?? "") {
            plain = tokens.dropLast().joined(separator: " ")
            if notGamePrograms.contains(plain) { return true }
            if let previous = tokens.dropLast().last, notGameSuffix.contains(previous) { return true }
        }
        return false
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
