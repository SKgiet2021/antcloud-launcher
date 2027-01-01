import CoreGraphics
import Foundation

/// The rules between the voice and the PC.
@MainActor public final class AgentDesk {
    /// id, name, result, when ("WHEN_IDLE", "SILENT", "INTERRUPT"), picture, close-up picture.
    public typealias Send = @MainActor (String, String, String, String, Data?, Data?) -> Void
    /// The running job, nil when there is none.
    public private(set) var job: AgentJob?
    /// The tools this desk answers.
    public nonisolated static let names: Set<String> = ["plan", "act", "finish"]

    /// Reads a call of the voice. Replaceable in tests.
    var read: @MainActor (String, [String: String]) throws -> AgentCall = { try AgentTalk.read($0, $1) }
    /// How long a plan waits for the words behind it. Tests may shorten it.
    var wordWait: Duration = .milliseconds(1500)
    /// A job without any call this long ends. Tests may shorten it.
    var idle: Duration = .seconds(60)
    /// How long the owner's turn may take before the job ends. Tests may shorten it.
    var ownerWait: Duration = .seconds(300)
    /// How often the app takes a quiet look while it is the owner's turn. Tests may shorten it.
    var ownerLookEvery: Duration = .seconds(3)
    /// How long the mouse and keyboard must rest before a change on the screen is told. Tests may shorten it.
    var ownerStill: Duration = .seconds(3)
    /// The owner is doing something on the PC themselves: her hands do nothing and the job waits.
    public private(set) var ownerTurn = false

    /// How long a voice that ended its turn in the middle of a job may be silent. Tests may shorten it.
    var hush: Duration = .milliseconds(2500)
    /// Tells the voice that its job is still open.
    var remind: (@MainActor (String) -> Void)?
    /// The newest numbered picture has nobody it was sent to any more: the voice needs a fresh clean picture.
    public var lostPicture: (@MainActor () -> Void)?

    /// Leave room for the last few words of the owner to arrive.
    var ownerQuiet: Duration = .seconds(2)

    /// The owner's own words for this job, as the app heard them. Only what the owner said.
    public var ownerWords: @MainActor () -> String = { "" }
    /// The helper on the PC, for news of windows that open while a job runs.
    /// It may be ready only after the job began.
    public var helper: (any Helper)? { didSet { startNews() } }
    /// How long after her own step a new window is still explained by it. Tests may shorten it.
    var newsOwnStep: Duration = .milliseconds(1500)
    /// Between two news lines about new windows. Tests may shorten it.
    var newsTellEvery: Duration = .seconds(5)
    /// Wait after a network error of the window news. Tests may shorten it.
    var newsWait: Duration = .seconds(2)
    /// Rest between two questions for news. Tests may shorten it.
    var newsPause: Duration = .milliseconds(200)
    /// Network errors in a row before the window news stops. Tests may shorten it.
    var newsTries = 5
    private var newsTask: Task<Void, Never>?
    private var newsToldTitles: Set<String> = []
    private var newsToldAt: ContinuousClock.Instant?
    private var newsStepAt: ContinuousClock.Instant?
    /// When her own step last ran or its answer went out: a live picture waits a moment after it.
    private var liveStepAt: ContinuousClock.Instant?
    /// Words to her since her last step in this job, at most three without a step in between.
    private var nudgesSinceStep = 0
    private var liveLooks = 0
    /// A live look was taken while a step ran or a tool answer was waited for: the answer brings the picture.
    public private(set) var changedSince = false

    private let app: AgentApp
    private let send: Send
    private var remindTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var ownerLookTask: Task<Void, Never>?
    private var ownerEndsAt: ContinuousClock.Instant?
    private var ownerLastHand: ContinuousClock.Instant?
    private var ownerBaseline: AgentView?
    private var ownerTold = 0
    private var ownerToldAt: ContinuousClock.Instant?
    private var ownerEndedAt: ContinuousClock.Instant?
    /// Several changes in a row are told apart by this much. Tests may shorten it.
    var ownerTellAgain: Duration = .seconds(10)
    /// The owner's hand is expected: during their turn, and while it still leaves the mouse after it.
    public var expectsOwnerHand: Bool { ownerTurn || (ownerEndedAt.map { .now - $0 < .seconds(5) } ?? false) }
    private var reminders = 0
    private var lastWords: ContinuousClock.Instant?
    private var spoken = ""
    private var waitingForOwner = false

    private struct OwnConsent {
        var intents: Set<AgentOwnWish.Intent> = []
        var asked: String?
        var wordsBefore = ""
        var granted: Set<AgentOwnWish.Intent> = []
    }
    private var ownConsent: OwnConsent?
    /// The owner asked for the mouse only. Stays on across jobs until they allow commands again.
    private var mouseOnly = false
    private var fieldFocused = false
    private var allSelected = false

    /// A call can already have its answer while the app is still waiting for the owner.
    private final class Call {
        let id: String
        let name: String
        let request: Result<AgentCall, Error>
        let pictureID: String?
        var beforeReconnect = false
        /// Ends a waiting teach step at once when the owner speaks, this call is cancelled or a newer call arrives.
        var teachSignal: AgentTeachSignal?
        enum Stage { case queued, acting, asking, finishing }
        var stage = Stage.queued
        var open = true
        var spoke = false
        /// A finish(done: true) that arrived before the step result or the owner's answer.
        var beforeStep = false
        /// Copies of the same act that arrived during this step. They receive its result and never run.
        var joined: [Call] = []
        /// The step is over and its answer is out: a late copy is a new call.
        var finished = false
        /// Names of the marks in the picture the step was run from, for short note lines.
        var markNames: [Int: String] = [:]
        /// Kinds of the marks in the picture the step was run from.
        var markKinds: [Int: String] = [:]
        /// What worked last time for a similar job, for the answer of a plan.
        var planHint: String?
        /// This call was cancelled before it did anything and its "Not done" line was already recorded.
        var notDoneNoted = false

        init(_ id: String, _ name: String, _ request: Result<AgentCall, Error>, pictureID: String?) {
            self.id = id
            self.name = name
            self.request = request
            self.pictureID = pictureID
        }
    }

    private var words = false
    private var halted = false
    private var active: Call?
    private var queue: [Call] = []
    private var pendingPlans: [Call] = []

    /// Google can cancel a reply just after we sent it, including a reply carrying earlier results.
    private struct ResultLine {
        let text: String
        let worked: [AgentDo]?
        var sentTo: Set<String> = []
    }

    private struct Picture {
        let id: String
        let jpeg: Data
        let closeUp: Data?
        /// What the close-up shows, for the line that tells the voice.
        let closeUpOf: String
        let list: String
        var outcome: String = ""
        var directFileProof: (point: Int, name: String)?
        var told = false
        var sentTo: Set<String> = []
    }

    private var results: [ResultLine] = []
    private var latest: Picture?
    /// The numbered list she was last given: the marks and places of the last delivered picture.
    private var lastGiven: [ListMark]?
    private var refinds = 0
    private var actsSinceWords = 0
    private var lastTyped: [AgentDo]?
    private var lastStuck: [AgentDo]?
    private var stuckCount = 0
    private var lastWorked = false
    private var warnedChecks = false
    private var warnedGoneNames: Set<String> = []
    private var goneWarnings = 0
    private var pointStuck: [Int: Int] = [:]
    private var lockedPoints: Set<Int> = []
    private let rescue = AgentRescue()
    private var workedLines: [String] = []
    private var jobClean = true
    private var frontTitle = ""

    /// Replaceable in tests: the web look-up for help; nil uses what the app gives.
    var webLook: (@MainActor () async -> (any WebLook)?)?
    /// Replaceable in tests: the notes of earlier jobs; nil uses what the app gives.
    var noteStore: Notes?
    /// Replaceable in tests: whether notes are kept now; nil uses what the app gives.
    var remembersNotes: (@MainActor () -> Bool)?
    /// How long help may take before the app goes without the web part. Tests may shorten it.
    var helpWait: Duration {
        get { rescue.wait }
        set { rescue.wait = newValue }
    }
    /// How many help requests were started in this job, and how many finished.
    var helpRequests: Int { rescue.askedTotal }
    var helpFinished: Int { rescue.finished }
    var helpReady: Bool { rescue.hasReady }

    private enum Blocked { case notSeen, notRight, nothingChanged, workedNo }
    private var blockedPoints: [Int: Blocked] = [:]
    private struct PointFailure {
        var answer: String
        var kind: Blocked?
        var lookedAfter = false
        var refusals = 0
        var snapshot: [AgentScreenThing] = []
        var onlyLook = false
        var actions: [AgentDo] = []
    }
    /// Points whose last act failed, with what it answered, and how often finish was refused for them.
    private var pointFailures: [Int: PointFailure] = [:]
    /// For each point: whether its last real act worked, true or false.
    private var lastRealActWorked: [Int: Bool] = [:]
    /// Words she typed in this job, and how many each typing act added.
    private var typedWords = 0
    private var typingAdds: [Int] = []
    private var longTextRefusals = 0
    /// Points that had at least one act in this job.
    private var actedPoints: Set<Int> = []
    /// Points where an act was tried and where a real act worked, checked by finish.
    private var triedPoints: Set<Int> = []
    private var workedPoints: Set<Int> = []
    private var noWorkRefusals: [Int: Int] = [:]
    private var startThings: [AgentScreenThing] = []
    private let toggles = AgentToggles()
    private var warnedNoAct = false
    /// Nothing was done since the owner's PC was looked at once more for "done".
    private var checkedDone = false
    private var doneChecks = 0
    /// Steps that changed nothing and did not work later.
    private var deadSteps: [String] = []
    /// Points where a step really changed the page, for points about submitting or sending.
    private var pageChangedPoints: Set<Int> = []
    private var lastStepPoint: Int?
    private var lastStepCountedStuck = false
    private var lastEndedBlocked: Blocked?
    private var lastActions: [AgentDo]?
    private var streakActions: [AgentDo]?
    private var streakPoint: Int?
    private var streakCount = 0
    private var pendingNote = ""

    public init(app: AgentApp, send: @escaping Send) {
        self.app = app
        self.send = send
        rescue.web = { [weak self] in
            guard let self else { return nil }
            if let webLook = self.webLook { return await webLook() }
            return await self.app.web()
        }
    }

    private func notesStore() -> Notes? { noteStore ?? app.notes }

    private func keepsNotes() -> Bool { (remembersNotes ?? app.remembers)() }

    /// The older answer without a close-up.
    public convenience init(app: AgentApp, send withoutCloseUp: @escaping @MainActor (String, String, String, String, Data?) -> Void) {
        self.init(app: app) { id, name, result, when, picture, _ in
            withoutCloseUp(id, name, result, when, picture)
        }
    }

    /// The owner said something with letters in it.
    public func ownerSpoke() {
        endTeachWait()
        halted = false
        hearMouseOnly()
        lastWords = .now
        remindTask?.cancel()
        spoken = ""
        waitingForOwner = false
        lastTyped = nil
        actsSinceWords = 0
        stuckCount = 0
        pointStuck = [:]
        lockedPoints = []
        blockedPoints = [:]
        lastStepPoint = nil
        lastStepCountedStuck = false
        lastEndedBlocked = nil
        lastActions = nil
        streakActions = nil
        streakPoint = nil
        streakCount = 0
        pendingNote = ""
        if job != nil {
            jobClean = false
            rescue.dropPending()
        }
        if job == nil {
            words = true
            queue += pendingPlans
            pendingPlans = []
            drain()
        } else if active?.stage == .finishing {
            words = true
        }
    }

    /// Reads the owner's words for the mouse-only rule, though a sentence may still be arriving in pieces.
    private func hearMouseOnly() {
        switch AgentMouseOnly.read(ownerWords()) {
        case .on: mouseOnly = true
        case .off: mouseOnly = false
        case .noChange: break
        }
    }

    func voiceSpoke(_ text: String = "") {
        active?.spoke = true
        remindTask?.cancel()
        spoken += text
        if AgentHand.asks(spoken) { noteOwnQuestion(spoken) }
    }

    func turnDone() {
        remindTask?.cancel()
        if !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            waitingForOwner = Self.asksOwner(spoken)
            noteOwnQuestion(spoken)
            spoken = ""
        }
        guard canRemind else { return }
        remindTask = Task { @MainActor [weak self, hush] in
            do { try await Task.sleep(for: hush) } catch { return }
            guard let self, !Task.isCancelled, self.canRemind, let job = self.job else { return }
            self.reminders += 1
            self.remind?(Self.reminder(job.todo, worked: self.lastWorked))
        }
    }

    private var canRemind: Bool {
        guard let job, active == nil, queue.isEmpty, !waitingForOwner, !halted, !ownerTurn, lockedPoints.isEmpty,
              lastWords.map({ .now - $0 >= ownerQuiet }) ?? true else { return false }
        let ready = lastWorked && !job.todo.contains { $0.state == .open }
        return reminders < (ready ? 1 : 2)
    }

    private static func asksOwner(_ text: String) -> Bool {
        let line = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'”’»…")))
        if let last = line.last, "?？؟".contains(last) { return true }
        let sentence = line.split(whereSeparator: { ".!?。！？".contains($0) }).last ?? ""
        let words = sentence.split(whereSeparator: { !$0.isLetter }).joined(separator: " ") + " "
        let requests = [
            "are you ", "can you ", "could you ", "would you ", "do you ", "did you ", "should i ", "shall i ",
            "which ", "what ", "where ", "when ", "how ", "is that ", "is it ", "i need you ", "i need your ",
            "click ", "press ", "type ", "enter ", "choose ", "confirm ", "say ", "pick ", "select ", "sign in ",
            "sag mir ", "kannst du ", "soll ich ", "möchtest du ", "drück ", "klick "
        ]
        let cues = [" please ", " let me know ", " tell me ", " waiting for you ", " i ll wait ", " bitte ", " ich warte "]
        let padded = " " + words
        return requests.contains { words.hasPrefix($0) } || cues.contains { padded.contains($0) }
    }

    static func reminder(_ todo: [AgentJob.Point], worked: Bool = false) -> String {
        let open = todo.enumerated().filter { $0.element.state == .open }.map { "point \($0.offset + 1) (\($0.element.text))" }
        let next: String
        if !open.isEmpty {
            next = "Not worked on yet: \(open.joined(separator: ", ")). Go on with act."
        } else if worked {
            next = "Check each point in the newest picture and call finish."
        } else {
            next = "Look at the newest picture and continue with the list."
        }
        return "[From the app, not the owner] The job is still open. " + next + " If you are waiting for the owner, stay silent."
    }

    // MARK: Calls

    public func call(id: String, name: String, arguments: [String: String]) {
        remindTask?.cancel()
        nudgesSinceStep = 0
        let request = Result { try read(name, arguments) }
        let call = Call(id, name, request, pictureID: latest?.sentTo.isEmpty == false ? latest?.id : nil)
        if case .success(.act(let step)) = request, case .teach = step.act {
            call.teachSignal = AgentTeachSignal()
        }
        if case .success(.finish(let done, _, _, _)) = request, done {
            call.beforeStep = stepIsActive()
        }
        if halted {
            answer([call], Self.stoppedLine)
            return
        }
        if let teaching = teachingCall, teaching.id != call.id {
            teaching.teachSignal?.stop()
        }
        // The model sent the same act again while the step runs or its question is open: it belongs to that step.
        if let active, !active.finished, active.stage == .acting || active.stage == .asking,
           case .success(.act(let running)) = active.request,
           case .success(.act(let mine)) = request,
           Self.sameAct(running, mine) {
            active.joined.append(call)
            return
        }
        if case .success(.plan) = request, job == nil, !words {
            pendingPlans.append(call)
            Task { @MainActor [weak self, wordWait] in
                do { try await Task.sleep(for: wordWait) } catch { return }
                guard let self, let at = self.pendingPlans.firstIndex(where: { $0 === call }) else { return }
                self.pendingPlans.remove(at: at)
                self.answer([call], Self.noNewWords)
            }
            return
        }
        queue.append(call)
        drain()
    }

    /// The same action on the same point: the screen description may be worded differently.
    private nonisolated static func sameAct(_ a: AgentStep, _ b: AgentStep) -> Bool {
        a.point == b.point && a.act == b.act && a.then == b.then
    }

    private func stepIsActive() -> Bool {
        guard let active else { return false }
        if active.stage == .acting || active.stage == .asking { return true }
        if active.stage == .queued, case .success(.act) = active.request { return true }
        return false
    }

    /// The running step when it is a teach step that waits for the owner's clicks.
    private var teachingCall: Call? {
        guard let active, active.teachSignal != nil, !active.finished else { return nil }
        return active
    }

    private func endTeachWait() {
        teachingCall?.teachSignal?.stop()
    }

    /// Only the app can decide the owner's answer. The step keeps its place at the front.
    func asking(_ say: String, why: String) -> Bool {
        asking(say, why: why, bySpeech: false)
    }

    func asking(_ say: String, why: String, bySpeech: Bool) -> Bool {
        guard let active else { return false }
        let call: Call
        switch active.stage {
        case .acting:
            active.stage = .asking
            guard active.open else { return false }
            call = active
        case .asking:
            // Another action in the same step can need its own approval.
            guard !queue.isEmpty else { return false }
            call = queue.removeFirst()
        case .queued, .finishing:
            return false
        }
        let what = [say, why].filter { !$0.isEmpty }.joined(separator: "\n")
        jobClean = false
        let prompt = bySpeech
            ? "Ask the owner aloud in one short question that names exactly what will happen, in their language, without the words yes, no or go ahead. Then stay silent and call nothing. The app hears the owner's answer. You cannot approve it."
            : "Waiting for the owner's click on Go ahead. Say so in one sentence. Then call act with do wait. Only the owner can approve."
        answer([call], "\(what)\n\(prompt)", picture: false)
        return true
    }

    func reconnecting() {
        // A fresh session gets only the text of answers to calls from the old session.
        words = false
        latest?.sentTo.removeAll()
        latest?.told = false
        active?.beforeReconnect = true
        for call in (active?.joined ?? []) + queue + pendingPlans { call.beforeReconnect = true }
    }

    public func cancelled(_ ids: [String]) {
        let cancelled = Set(ids)
        let working = (active.map { cancelled.contains($0.id) } ?? false)
            || (active?.joined.contains { cancelled.contains($0.id) } ?? false)
            || queue.contains { cancelled.contains($0.id) }
            || pendingPlans.contains { cancelled.contains($0.id) }
        pendingPlans.removeAll { cancelled.contains($0.id) }
        for call in queue where cancelled.contains(call.id) { noteNotDone(call) }
        queue.removeAll { cancelled.contains($0.id) }
        if let teaching = teachingCall, cancelled.contains(teaching.id) {
            teaching.teachSignal?.stop()
        }
        if let active, cancelled.contains(active.id) {
            active.open = false
            // Before .acting nothing has been sent to the PC, so this act was not done.
            if active.stage == .queued { noteNotDone(active) }
        }
        active?.joined.removeAll { cancelled.contains($0.id) }
        for i in results.indices { results[i].sentTo.subtract(cancelled) }
        latest?.sentTo.subtract(cancelled)
        if latest?.sentTo.isEmpty == true || working {
            lostPicture?()
        }
    }

    private func noteNotDone(_ call: Call) {
        guard !call.notDoneNoted, case .success(.act(let step)) = call.request else { return }
        call.notDoneNoted = true
        let names = call.markNames.isEmpty ? givenMarkNames() : call.markNames
        let what = Notes.line(for: step.act, marks: names)
        results.append(ResultLine(text: "Not done: \(what)", worked: nil))
    }

    private func givenMarkNames() -> [Int: String] {
        var names: [Int: String] = [:]
        for mark in lastGiven ?? [] where names[mark.number] == nil { names[mark.number] = mark.name }
        if !names.isEmpty { return names }
        return Self.markNames(in: latest?.list ?? "")
    }

    public func stopped(_ why: String? = nil) {
        endTeachWait()
        let line = why.map { $0 + " Wait for the owner." } ?? Self.stoppedLine
        let calls = [active].compactMap { $0 } + (active?.joined ?? []) + queue + pendingPlans
        let approval = active?.stage == .asking
        let message = (missedResults(for: []) + [line]).joined(separator: "\n")
        halted = true
        words = false
        pendingPlans = []
        endJob()
        answer(calls, message, picture: false, approval: approval)
    }

    private func drain() {
        guard active == nil, !halted else { return }
        while !queue.isEmpty {
            let call = queue.removeFirst()
            var request: AgentCall
            do {
                request = try call.request.get()
            } catch {
                answer([call], (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, picture: false)
                continue
            }
            let starting = job == nil
            // She clicked at once, without a plan. A plain no made her say "it is clicked" and stop. So the job is
            // opened with the owner's own words; nothing is clicked before she has seen its picture and list.
            var early = false
            if starting, words, case .act = request {
                let wish = ownerWords().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !wish.isEmpty {
                    request = .plan(wish: wish, todo: [String(wish.prefix(300))])
                    early = true
                }
            }
            if starting {
                guard case .plan(let wish, let todo) = request, words else {
                    if case .finish = request { answer([call], Self.closed) }
                    else { answer([call], Self.callPlanFirst) }
                    continue
                }
                let check = checkPlan(wish: wish, todo: todo, current: nil)
                if let refusal = check.refusal {
                    answer([call], refusal, picture: false)
                    continue
                }
                job = AgentJob(wish: wish, todo: todo.map { AgentJob.Point($0) }, ownerWords: check.ownerSaid, granted: check.granted)
                workedLines = []
                jobClean = true
                rescue.startJob()
            }
            idleTask?.cancel()
            active = call
            Task { @MainActor [weak self, request, early] in
                guard let self, self.active === call else { return }
                // Cancellation before the task got a turn must leave even the list untouched.
                if call.open {
                    await self.run(call, request, starting: starting, early: early)
                } else if starting {
                    self.job = nil
                }
                guard self.active === call else { return }
                self.active = nil
                self.drain()
            }
            return
        }
        restartIdle()
    }

    private func run(_ call: Call, _ request: AgentCall, starting: Bool, early: Bool = false) async {
        var request = request
        guard var current = job else { return }
        let reply: AgentReply
        switch request {
        case .plan(let wish, let todo):
            if starting {
                words = false
                reply = await app.begin(current)
                if !reply.over { startNews() }
                call.planHint = planHint(for: current.wish)
                if let line = Self.ownerLine(current.ownerWords) {
                    call.planHint = [call.planHint, line].compactMap { $0 }.joined(separator: "\n")
                }
                if early {
                    call.planHint = [Self.notYet, call.planHint].compactMap { $0 }.joined(separator: "\n")
                    // She wanted to act, so closing the job without an act that worked is not "done".
                    noteFailure(0, answer: "Nothing was done yet")
                }
            } else {
                let check = checkPlan(wish: wish, todo: todo, current: current)
                if let refusal = check.refusal {
                    answer([call], refusal, picture: false)
                    return
                }
                current.wish = check.keepWish ? current.wish : wish
                current.todo = updated(todo, from: current.todo)
                if !check.ownerSaid.isEmpty { current.ownerWords = check.ownerSaid }
                current.granted = check.granted
                job = current
                if let line = Self.ownerLine(current.ownerWords) { call.planHint = line }
                lastStepPoint = nil
                lastActions = nil
                lastEndedBlocked = nil
                streakActions = nil
                streakPoint = nil
                streakCount = 0
                pendingNote = ""
                rescue.dropPending()
                reply = await app.change(current)
            }
        case .act(let incoming):
            let ownerNotSaving = incoming.ownerSaidNotToSave || AgentPopup.saveChoice(ownerWords()) == .doNotSave
            var step = ownerNotSaving == incoming.ownerSaidNotToSave ? incoming
                : AgentStep(see: incoming.see, point: incoming.point, act: incoming.act, then: incoming.then,
                            worked: incoming.worked, target: incoming.target, ownerSaidNotToSave: ownerNotSaving, place: incoming.place)
            var actions = [step.act] + step.then
            var listForStep = latest?.list ?? ""
            if actions.contains(where: { if case .type = $0 { return true } else { return false } }) {
                typingAdds.append(0)
            }
            hearMouseOnly()
            if mouseOnly, actions.contains(where: { !AgentMouseOnly.allows($0) }) {
                answer([call], AgentMouseOnly.refusal)
                return
            }
            let index = pointIndex(step, todo: current.todo)
            let rawOwner = ownerWords()
            let ownerText = rawOwner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? current.ownerWords : rawOwner.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ownerText.isEmpty, AgentOwnWish.readable(ownerText),
               Self.deletes(actions, inField: fieldFocused, selectedAll: allSelected) {
                var allowed = AgentOwnWish.permits(.delete, in: ownerText) || current.granted.contains(.delete)
                if !allowed, consentAllows(.delete, ownerSaid: rawOwner.isEmpty ? ownerText : rawOwner) {
                    current.granted.insert(.delete)
                    allowed = true
                }
                if !allowed {
                    let text = withNote(refuseOwnIntents([.delete], ownerSaid: ownerText, step: true))
                    noteFailure(index, answer: text, actions: actions)
                    lastRealActWorked[index] = false
                    answer([call], text)
                    return
                }
            }
            if !ownerText.isEmpty, ownerText != current.ownerWords {
                current.ownerWords = ownerText
            }
            job = current
            if case .owner = step.act {
                actedPoints.insert(index)
                jobClean = false
                rescue.dropPending()
                if ownerTurn { endOwnerTurn() }
                reminders = 0
                if !current.todo.isEmpty {
                    for i in current.todo.indices where current.todo[i].state == .working {
                        if blockedPoints[i] != nil { continue }
                        current.todo[i].state = .done
                    }
                    current.todo[index].state = .working
                    job = current
                }
                startOwnerTurn()
                answer([call], AgentOwner.line, picture: false)
                return
            }
            // Waiting is only a look: the owner may still be at it.
            if !ownerTurn || !actions.allSatisfy({ if case .wait = $0 { true } else { false } }) { endOwnerTurn() }
            if lockedPoints.contains(index) {
                let text = lockedLine()
                noteFailure(index, answer: text, actions: actions)
                lastRealActWorked[index] = false
                answer([call], text)
                return
            }
            // Her own look settles what the app could not read. Waiting and scrolling on may be repeated.
            if step.worked == .yes, let last = lastStepPoint, blockedPoints[last] == .notSeen {
                blockedPoints[last] = nil
                lastEndedBlocked = nil
            }
            let goesOn = lastWorked && (lastActions ?? []).allSatisfy(Self.mayRepeat)
            if step.worked == .no, !goesOn, let last = lastStepPoint {
                blockedPoints[last] = .workedNo
                lastEndedBlocked = .workedNo
                lastWorked = false
                noteFailure(last, answer: latest?.outcome ?? Self.lastDidNothing, kind: .workedNo, actions: lastActions ?? [])
                lastRealActWorked[last] = false
                if !lastStepCountedStuck {
                    let count = (pointStuck[last] ?? 0) + 1
                    pointStuck[last] = count
                    if count >= 3, count < 6 {
                        pendingNote = Self.threeTries
                        startHelp(point: last, todo: current.todo)
                    }
                    if count >= 6 {
                        lockedPoints.insert(last)
                        pendingNote = Self.stopTrying
                    }
                    lastStepCountedStuck = true
                }
            }
            if lockedPoints.contains(index) {
                let text = lockedLine()
                noteFailure(index, answer: text, actions: actions)
                lastRealActWorked[index] = false
                answer([call], text)
                return
            }
            if step.worked == .no, !goesOn, let last = lastActions, actions == last {
                let text = withNote(Self.sameStepAgain(actions, told: true))
                noteFailure(index, answer: text, kind: .workedNo, actions: actions)
                answer([call], text)
                return
            }
            if streakActions == actions, streakPoint == index, streakCount >= 2 {
                let text = withNote(Self.sameStepAgain(actions, told: false))
                noteFailure(index, answer: text, actions: actions)
                answer([call], text)
                return
            }
            var numbersChecked = false
            switch await refindNumbers(step, call: call) {
            case .notNeeded:
                break
            case .ok(let updated, let fresh):
                step = updated
                request = .act(updated)
                actions = [step.act] + step.then
                listForStep = AgentEyes.list(fresh)
                numbersChecked = true
            case .failed(let reason):
                if let reason {
                    let text = withNote(reason)
                    noteFailure(index, answer: text)
                    answer([call], text)
                    return
                }
            }
            if let refusal = refuse(actions, pictureID: call.pictureID, limit: stepLimit(for: index, todo: current.todo), numbersChecked: numbersChecked) {
                let text = withNote(refusal)
                noteFailure(index, answer: text, actions: actions)
                answer([call], text)
                return
            }
            if let refusal = toggles.refusal(actions, list: listForStep, ownerSpokeAt: lastWords) {
                answer([call], withNote(refusal))
                return
            }
            reminders = 0
            actsSinceWords += Self.counted(actions)
            if !current.todo.isEmpty {
                for i in current.todo.indices where current.todo[i].state == .working {
                    if blockedPoints[i] != nil { continue }
                    current.todo[i].state = .done
                }
                current.todo[index].state = .working
                job = current
            }
            call.stage = .acting
            if !actions.allSatisfy(Self.isPlainLook) { checkedDone = false }
            lastStepPoint = index
            lastStepCountedStuck = false
            lastActions = actions
            let pointText = index < current.todo.count ? current.todo[index].text : ""
            rescue.setPoint(index, pointText)
            call.markNames = Self.markNames(in: listForStep)
            call.markKinds = Self.markKindsByNumber(in: listForStep)
            updateFocus(actions, kinds: call.markKinds)
            newsStepAt = .now
            liveStepAt = .now
            if let signal = call.teachSignal {
                reply = await AgentTeachGate.$signal.withValue(signal) {
                    await app.act(step, current)
                }
            } else {
                reply = await app.act(step, current)
            }
        case .finish(let done, _, let say, let checks):
            if done {
                if call.beforeStep {
                    // The step it was waiting for never ran.
                    answer([call], latest?.outcome ?? "", lead: [call.id: Self.earlyFinishLine])
                    return
                }
                if let newest = latest, !newest.told, newest.sentTo.isEmpty || call.pictureID != newest.id {
                    let replay = results.last?.sentTo.isEmpty == true && results.last?.text == newest.outcome
                    answer([call], replay ? "" : newest.outcome, lead: [call.id: Self.oldPictureLine])
                    return
                }
                if let reason = checkGone(current.todo, checks: checks) {
                    answer([call], "", lead: [call.id: reason], appendList: false)
                    return
                }
                if let reason = checkFinish(current.todo, checks: checks) {
                    answer([call], reason)
                    return
                }
                if let reason = checkLongText(current) {
                    answer([call], reason)
                    return
                }
                switch checkFailedPoints(current.todo, checks: checks) {
                case .refuse(let reason):
                    answer([call], reason)
                    return
                case .unconfirmed(let reason):
                    call.stage = .finishing
                    jobClean = false
                    await app.finish(self.unconfirmedSay(current.todo), false, current)
                    guard active === call else { return }
                    rescue.dropPending()
                    answer([call], reason, picture: false, when: call.spoke ? "SILENT" : "WHEN_IDLE")
                    answer(queue, Self.closed, picture: false)
                    endJob()
                    return
                case .ok:
                    break
                }
                if let reason = checkNoAct(current.todo) {
                    answer([call], reason)
                    return
                }
                // Measured: with one more look before "done" she noticed every step that had not worked.
                if app.checksDone, !checkedDone, doneChecks < 2, !workedPoints.isEmpty {
                    checkedDone = true
                    doneChecks += 1
                    // No step runs, so what the owner says meanwhile counts as new words.
                    call.stage = .finishing
                    let deleted = latest?.directFileProof
                    let reply = await app.change(current)
                    guard active === call else { return }
                    // Without a new picture there is nothing to check against.
                    guard !reply.over, reply.jpeg != nil else {
                        checkedDone = false
                        answer([call], reply.text, picture: false)
                        if reply.over {
                            answer(queue, Self.closed, picture: false)
                            endJob()
                        }
                        return
                    }
                    call.planHint = Self.onceMore + (deadSteps.isEmpty ? "" : " These steps changed nothing: \(deadSteps.joined(separator: "; ")).")
                    complete(call, request, reply)
                    latest?.directFileProof = deleted
                    return
                }
            }
            call.stage = .finishing
            await app.finish(say, done, current)
            guard active === call else { return }
            if done { keepNote(current) }
            rescue.dropPending()
            answer([call], call.spoke ? Self.closed : Self.closedTell, picture: false, when: call.spoke ? "SILENT" : "WHEN_IDLE")
            answer(queue, Self.closed, picture: false)
            endJob()
            return
        }
        guard active === call else { return }
        complete(call, request, reply)
    }

    // MARK: The owner's own wish

    private struct PlanCheck {
        var refusal: String?
        var granted: Set<AgentOwnWish.Intent>
        var ownerSaid: String
        var keepWish: Bool
    }

    /// Refuses serious intents in a plan that the owner's own words do not cover.
    private func checkPlan(wish: String, todo: [String], current: AgentJob?) -> PlanCheck {
        let rawOwner = ownerWords()
        let fallback = current?.ownerWords ?? ""
        let ownerText = rawOwner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? fallback : rawOwner
        let said = ownerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingGranted = current?.granted ?? []
        guard !said.isEmpty, AgentOwnWish.readable(said) else {
            return PlanCheck(refusal: nil, granted: existingGranted, ownerSaid: said, keepWish: false)
        }
        let ownerIntents = Set(AgentOwnWish.Intent.allCases.filter { AgentOwnWish.permits($0, in: said) })
        let planIntents = AgentOwnWish.intents(in: ([wish] + todo).joined(separator: "\n"))
        let allowed = ownerIntents.union(existingGranted)
        var consented: Set<AgentOwnWish.Intent> = []
        var missing: [AgentOwnWish.Intent] = []
        for intent in AgentOwnWish.Intent.allCases where planIntents.contains(intent) && !allowed.contains(intent) {
            if consentAllows(intent, ownerSaid: rawOwner.isEmpty ? said : rawOwner) {
                consented.insert(intent)
            } else {
                missing.append(intent)
            }
        }
        if !missing.isEmpty {
            let refusal = refuseOwnIntents(missing, ownerSaid: said, step: false)
            return PlanCheck(refusal: refusal, granted: existingGranted, ownerSaid: said, keepWish: false)
        }
        ownConsent = nil
        let keepWish: Bool
        if let current {
            let start = current.startWords.trimmingCharacters(in: .whitespacesAndNewlines)
            keepWish = !start.isEmpty && start == said
        } else {
            keepWish = false
        }
        return PlanCheck(refusal: nil, granted: existingGranted.union(consented), ownerSaid: said, keepWish: keepWish)
    }

    private func noteOwnQuestion(_ text: String) {
        let asked = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var consent = ownConsent, consent.asked == nil, !asked.isEmpty,
              AgentHand.asks(asked) || Self.asksOwner(asked) else { return }
        consent.asked = asked
        consent.wordsBefore = ownerWords()
        ownConsent = consent
    }

    private func wordsAfterQuestion(_ before: String, current: String) -> String {
        guard !before.isEmpty else { return current == before ? "" : current }
        if current == before { return "" }
        if let range = current.range(of: before) {
            return String(current[range.upperBound...])
        }
        return current
    }

    private func consentAllows(_ intent: AgentOwnWish.Intent, ownerSaid: String) -> Bool {
        guard var consent = ownConsent else { return false }
        if consent.granted.contains(intent) { return true }
        guard consent.intents.contains(intent), let asked = consent.asked, !asked.isEmpty else { return false }
        let heard = wordsAfterQuestion(consent.wordsBefore, current: ownerSaid)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty else { return false }
        guard SpokenAnswer.read(heard, asked: asked, money: intent == .buy, names: []) == .yes else { return false }
        consent.granted.insert(intent)
        ownConsent = consent
        return true
    }

    private func refuseOwnIntents(_ missing: [AgentOwnWish.Intent], ownerSaid: String, step: Bool) -> String {
        var next = OwnConsent()
        if let old = ownConsent {
            next.granted = old.granted
            if old.asked != nil, missing.allSatisfy({ old.granted.contains($0) || old.intents.contains($0) }) {
                next.asked = old.asked
                next.wordsBefore = old.wordsBefore
            }
        }
        next.intents = Set(missing)
        ownConsent = next
        let list = Self.joinPhrases(missing.map { Self.intentPhrase($0) })
        let said = Self.flat(ownerSaid)
        let head = step ? "Not done: that step would also \(list)" : "Not done: the plan would also \(list)"
        return "\(head), and the owner did not say that. The owner said: \"\(said)\". Plan exactly that and nothing more. If you think they want it, ask them aloud first."
    }

    private nonisolated static func intentPhrase(_ intent: AgentOwnWish.Intent) -> String {
        switch intent {
        case .delete: "delete something"
        case .buy: "buy or pay for something"
        case .send: "send or submit something"
        case .signOut: "sign out"
        case .changePassword: "change the password"
        case .powerOff: "turn the PC off"
        case .restart: "restart the PC"
        case .closeWithoutSaving: "close without saving"
        case .install: "install something"
        }
    }

    private nonisolated static func joinPhrases(_ parts: [String]) -> String {
        guard parts.count > 2 else {
            return parts.count == 2 ? "\(parts[0]) or \(parts[1])" : (parts.first ?? "")
        }
        return parts.dropLast().joined(separator: ", ") + " or " + (parts.last ?? "")
    }

    private nonisolated static func flat(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private nonisolated static func ownerLine(_ words: String) -> String? {
        let said = flat(words)
        return said.isEmpty ? nil : "The owner said: \"\(said)\""
    }

    private nonisolated static func isFieldKind(_ kind: String?) -> Bool {
        guard let k = kind?.lowercased() else { return false }
        let plain = k.filter(\.isLetter)
        return ["field", "edit", "textbox", "textfield", "document", "richtext", "textinput", "combobox"].contains { plain.contains($0) }
    }

    /// Delete key, Ctrl+A then Delete or Backspace outside a text field, or a direct file delete.
    private nonisolated static func deletes(_ actions: [AgentDo], inField: Bool, selectedAll: Bool) -> Bool {
        var selected = selectedAll
        for action in actions {
            switch action {
            case .deleteFile, .emptyBin:
                return true
            case .press(let keys, _):
                if keys.key == "delete" {
                    if !inField { return true }
                    selected = false
                } else if keys.key == "backspace" {
                    if !inField, selected { return true }
                } else if keys.key == "a", keys.modifiers == ["ctrl"] {
                    if !inField { selected = true }
                } else if keys.key == "escape" || keys.key == "tab" || keys.modifiers.contains("alt") || keys.modifiers.contains("win") {
                    selected = false
                } else if keys.key.count == 1 || keys.key == "space" {
                    selected = false
                }
            case .type, .fill, .pick, .tick, .click, .point, .open, .folder, .site, .show, .close, .drag, .place, .renameFile, .moveFile:
                selected = false
            default:
                break
            }
        }
        return false
    }

    private func updateFocus(_ actions: [AgentDo], kinds: [Int: String]) {
        for action in actions {
            switch action {
            case .click(let mark, _, let right):
                if !right { fieldFocused = Self.isFieldKind(kinds[mark]) }
                allSelected = false
            case .point(let point):
                if point.action != .hover {
                    let target = point.target.lowercased()
                    fieldFocused = ["field", "search box", "text box", "textbox", "input", "document"].contains { target.contains($0) }
                }
                allSelected = false
            case .type, .fill:
                fieldFocused = true
                allSelected = false
            case .pick, .tick:
                fieldFocused = false
                allSelected = false
            case .press(let keys, _):
                if keys.key == "a", keys.modifiers == ["ctrl"] {
                    allSelected = !fieldFocused
                } else if keys.key == "escape" || keys.key == "tab" || keys.modifiers.contains("alt") || keys.modifiers.contains("win") {
                    fieldFocused = false
                    allSelected = false
                } else if keys.key == "delete" || keys.key == "backspace" || keys.key.count == 1 || keys.key == "space" {
                    allSelected = false
                }
            case .open, .folder, .site, .show, .close, .deleteFile, .emptyBin, .place, .renameFile, .moveFile:
                fieldFocused = false
                allSelected = false
            default:
                break
            }
        }
    }

    private enum Refound {
        case notNeeded
        case ok(AgentStep, AgentView)
        case failed(String?)
    }

    /// Numbered acts from a picture she was not confirmed to hold are looked at again in a fresh view.
    private func refindNumbers(_ step: AgentStep, call: Call) async -> Refound {
        let actions = [step.act] + step.then
        guard actions.contains(where: Self.usesNumber) else { return .notNeeded }
        guard let latest else { return .failed(nil) }
        guard latest.sentTo.isEmpty || call.pictureID != latest.id else { return .notNeeded }
        // Already done while the owner spoke, and she has not heard of it yet: never a second time.
        guard !results.contains(where: { $0.sentTo.isEmpty && $0.worked == actions }) else { return .failed(nil) }
        guard let given = lastGiven, !given.isEmpty else { return .failed(nil) }
        let numbers = AgentHand.numbers(in: step.act)
        guard !numbers.isEmpty else { return .failed(nil) }
        guard let fresh = await app.look() else { return .failed(nil) }
        // The hand works with this view now, so a refusal below must show her this one and not the older list.
        refinds += 1
        self.latest = Picture(id: "refind-\(refinds)", jpeg: fresh.jpeg, closeUp: nil, closeUpOf: "the whole screen",
                              list: AgentEyes.list(fresh), outcome: latest.outcome)
        var map: [Int: Int] = [:]
        for number in numbers {
            guard let ref = given.first(where: { $0.number == number }) else { return .failed(nil) }
            let old = ref.mark
            guard let hit = AgentHand.refind(old, in: fresh) else {
                return .failed(AgentHand.missingResult(old, in: fresh).say + " " + Self.newNumbers)
            }
            map[number] = hit.number
        }
        return .ok(Self.renumber(step, map), fresh)
    }

    private nonisolated static func renumber(_ step: AgentStep, _ map: [Int: Int]) -> AgentStep {
        func renumber(_ action: AgentDo) -> AgentDo {
            switch action {
            case .click(let mark, let double, let right):
                return .click(mark: map[mark] ?? mark, double: double, right: right)
            case .type(let words, let mark, let enter):
                return .type(words, mark: mark.map { map[$0] ?? $0 }, enter: enter)
            case .fill(let words, let mark):
                return .fill(words, mark: map[mark] ?? mark)
            case .pick(let value, let mark):
                return .pick(value, mark: map[mark] ?? mark)
            case .tick(let mark, let on):
                return .tick(mark: map[mark] ?? mark, on: on)
            case .hover(let mark):
                return .hover(mark: map[mark] ?? mark)
            case .slide(let mark, let percent):
                return mark == 0 ? action : .slide(mark: map[mark] ?? mark, percent: percent)
            case .scroll(let down, let pages, let mark):
                return .scroll(down: down, pages: pages, mark: mark.map { map[$0] ?? $0 })
            case .drag(let from, let to):
                return .drag(from: map[from] ?? from, to: map[to] ?? to)
            case .teach(let notes):
                return .teach(notes.map { AgentNote(mark: map[$0.mark] ?? $0.mark, words: $0.words) })
            case .draw(let parts, let mark):
                return .draw(parts, mark: mark.map { map[$0] ?? $0 })
            default:
                return action
            }
        }
        return AgentStep(see: step.see, point: step.point, act: renumber(step.act), then: step.then.map(renumber),
                         worked: step.worked, target: step.target, ownerSaidNotToSave: step.ownerSaidNotToSave, place: step.place)
    }

    private func refuse(_ actions: [AgentDo], pictureID: String?, limit: Int, numbersChecked: Bool = false) -> String? {
        let repeated = results.contains { $0.sentTo.isEmpty && $0.worked == actions }
        if repeated { lastTyped = nil }
        if !numbersChecked, actions.contains(where: Self.usesNumber) {
            guard let latest else { return "I have no new picture. First call act with do wait to get one." }
            if latest.sentTo.isEmpty || pictureID != latest.id {
                return repeated ? Self.alreadyDone + " " + Self.newNumbers : Self.newNumbers
            }
        }
        if repeated { return Self.alreadyDone }
        if actsSinceWords + Self.counted(actions) > limit { return Self.tooManySteps }
        if actions == lastStuck, stuckCount >= 2 { return Self.triedTwice }
        if actions == lastTyped {
            lastTyped = nil
            return Self.typedAlready
        }
        return nil
    }

    private nonisolated static func counted(_ actions: [AgentDo]) -> Int {
        actions.count { AgentOwner.counts($0) }
    }

    /// 40 acts for a request, 15 more for every list point done and proven, never above 150.
    private func stepLimit(for index: Int, todo: [AgentJob.Point]) -> Int {
        var done = 0
        for i in todo.indices where blockedPoints[i] == nil {
            if todo[i].state == .done { done += 1 }
            else if todo[i].state == .working, i != index { done += 1 }
        }
        return min(AgentOwner.mostSteps, Agent.steps + AgentOwner.stepsPerPoint * done)
    }

    private nonisolated static func usesNumber(_ action: AgentDo) -> Bool {
        switch action {
        case .click, .hover, .slide, .drag: true
        case .fill, .pick, .tick, .point, .lookClose: true
        case .teach(let notes): notes.first.map { $0.mark > 0 } ?? false
        case .type(_, let mark, _), .scroll(_, _, let mark), .draw(_, let mark): mark != nil
        default: false
        }
    }

    private func checkFinish(_ todo: [AgentJob.Point], checks: [String]) -> String? {
        if !warnedChecks, let i = todo.indices.first(where: { $0 >= checks.count || checks[$0].allSatisfy(\.isWhitespace) }) {
            warnedChecks = true
            return "Not finished. Point \(i + 1) (\(todo[i].text)) has no check. Say what the newest picture shows for each point and call finish again."
        }
        if let reason = missingPageChange(todo) { return reason }
        return nil
    }

    private enum FailedFinish {
        case ok
        case refuse(String)
        case unconfirmed(String)
    }

    /// Refuses finish while the last act of a point failed; a plain look plus a quoted check word may lift it.
    private func checkFailedPoints(_ todo: [AgentJob.Point], checks: [String]) -> FailedFinish {
        let list = latest?.list ?? ""
        var blocked: [Int] = []
        for index in pointFailures.keys.sorted() {
            guard index < todo.count, let failure = pointFailures[index] else {
                pointFailures[index] = nil
                continue
            }
            let check = index < checks.count ? checks[index] : ""
            let allowChange = failure.onlyLook ? true : (failure.lookedAfter && !failure.onlyLook)
            let since = failure.onlyLook ? startThings : failure.snapshot
            let repaired = Self.windowFailureRepaired(failure, list: list)
                || (failure.refusals >= 1 && lastRealActWorked[index] == true)
            if repaired || Self.quoteInScreen(check, list: list, since: since, from: startThings,
                                              point: index < todo.count ? todo[index].text : "", allowChange: allowChange) {
                pointFailures[index] = nil
                blockedPoints[index] = nil
                workedPoints.insert(index)
                noWorkRefusals[index] = nil
                if lastStepPoint == index { lastEndedBlocked = nil }
                continue
            }
            blocked.append(index)
        }
        guard !blocked.isEmpty else {
            let noWork = todo.indices.filter { index in
                triedPoints.contains(index) && !workedPoints.contains(index) && pointFailures[index] == nil
                    && todo[index].state != .left && !Self.needsNoAct(todo[index].text)
                    && !AgentLookWork.isLookPoint(todo[index].text) && !Self.isQuestion(todo[index].text)
            }
            guard !noWork.isEmpty else { return .ok }
            for index in noWork { noWorkRefusals[index, default: 0] += 1 }
            let names = noWork.map { "point \($0 + 1) (\(todo[$0].text))" }.joined(separator: ", ")
            if noWork.contains(where: { (noWorkRefusals[$0] ?? 0) >= 2 }) {
                return .unconfirmed("Closed, but the app could not confirm: \(names). Still wrong: no act has worked yet for \(names). Tell the owner honestly in one short sentence that this part is not confirmed. Never say it is done.")
            }
            return .refuse("Not finished: no act has worked yet for \(names). Waiting, hovering, scrolling and looking are not work. Act on it first, or say why nothing needs doing.")
        }
        for index in blocked { pointFailures[index]?.refusals += 1 }
        let points = Self.pointList(blocked, todo: todo)
        if blocked.contains(where: { (pointFailures[$0]?.refusals ?? 0) >= 3 }) {
            let still = blocked.compactMap { index -> String? in
                guard let failure = pointFailures[index] else { return nil }
                let what = Self.firstSentence(failure.answer, limit: 80)
                let text = index < todo.count ? todo[index].text : ""
                if what.isEmpty { return text.isEmpty ? nil : text }
                return text.isEmpty ? what : "\(text): \(what)"
            }.joined(separator: "; ")
            let sayIt = still.isEmpty ? points : still
            let wrong = still.isEmpty ? "" : " Still wrong: \(still)."
            return .unconfirmed("Closed, but the app could not confirm: \(points).\(wrong) Tell the owner honestly in one short sentence that this part is not confirmed. Say it in your own words, like: \"I could not confirm this: \(sayIt).\" Never say it is done.")
        }
        let lead = Self.failureLead(pointFailures[blocked[0]]?.kind)
        let bodies = blocked.map { index -> String in
            let failure = pointFailures[index]
            let name = index < todo.count ? " (\(todo[index].text))" : ""
            let answer = Self.firstSentence(failure?.answer ?? "", limit: 140)
            let shown = answer.isEmpty ? "nothing" : answer
            return "Point \(index + 1)\(name): its last step answered \"\(shown)\"."
        }
        return .refuse("\(lead) \(bodies.joined(separator: " ")) \(Self.howToConfirm) \(Self.doNotTellDone)")
    }

    private func checkNoAct(_ todo: [AgentJob.Point]) -> String? {
        guard !warnedNoAct else { return nil }
        let missing = todo.indices.filter { index in
            !actedPoints.contains(index) && todo[index].state != .left
                && !Self.needsNoAct(todo[index].text) && !AgentLookWork.isLookPoint(todo[index].text)
                && !Self.isQuestion(todo[index].text)
        }
        guard !missing.isEmpty else { return nil }
        warnedNoAct = true
        let names = missing.map { "point \($0 + 1) (\(todo[$0].text))" }.joined(separator: ", ")
        let others = actedPoints.contains { todo.indices.contains($0) }
        let tail = others ? " while other points did" : ""
        return "Not finished: \(names) had no act at all\(tail). Act on it first, or say why nothing needs doing."
    }

    private func noteFailure(_ index: Int, answer: String, kind: Blocked? = nil, onlyLook: Bool = false, actions: [AgentDo] = []) {
        // A refusal that only says the step was not tried never makes the point a failure.
        if Self.notTriedOutcome(answer) { return }
        let clean = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = pointFailures[index]?.refusals ?? 0
        pointFailures[index] = PointFailure(answer: clean, kind: kind, lookedAfter: false, refusals: count,
                                            snapshot: AgentScreenList.things(in: latest?.list ?? ""), onlyLook: onlyLook,
                                            actions: actions)
    }

    /// Refusals that only mean the step was not tried: stale or wrong number, a missing argument,
    /// a look that was not a click, or a step the owner's speech cancelled.
    private nonisolated static func notTriedOutcome(_ text: String) -> Bool {
        let lower = text.lowercased()
        let markers = [
            "those numbers may have changed", "there is no number ", "i can't find number ",
            "needs mark", "not done: number ", "not clicked yet:", "i have no new picture", "i did not repeat that step",
            "not typed again:", "no window takes the text now", "is too long to type",
            "isn't a text field", "choose the number of the field",
            "the owner spoke.", "the owner stopped it.", "while the owner spoke", "the owner moved the focus",
        ]
        return markers.contains { lower.contains($0) }
    }

    private nonisolated static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// N when the owner asked for a text of about N words (50 to 5000).
    private nonisolated static func requestedWordCount(in text: String) -> Int? {
        let pattern = #"(?i)(\d[\d,.]*)\s*(?:[-‐‑–—]\s*)?(?:words?|wörter|worte|wort|शब्द|palabras?|mots?|parole|palavras?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let digits = String(text[range]).filter(\.isNumber)
            guard let number = Int(digits), (50...5000).contains(number) else { continue }
            return number
        }
        return nil
    }

    private func checkLongText(_ job: AgentJob) -> String? {
        let asked = [job.ownerWords, job.wish] + job.todo.map(\.text)
        guard let wanted = Self.requestedWordCount(in: asked.joined(separator: " ")) else { return nil }
        guard !typingAdds.isEmpty, longTextRefusals < 2 else { return nil }
        if typingAdds.count >= 2, typingAdds.suffix(2).allSatisfy({ $0 == 0 }) { return nil }
        guard Double(typedWords) < Double(wanted) * 0.85 else { return nil }
        longTextRefusals += 1
        return "Not finished: the owner asked for about \(wanted) words, \(typedWords) were typed in this job. Go on typing at the end of the text, in several parts. Is the whole text already that long? Then finish again."
    }

    private nonisolated static func isPlainLook(_ act: AgentDo) -> Bool {
        switch act {
        case .wait, .scroll, .hover, .lookClose: true
        default: false
        }
    }

    private nonisolated static func failureLead(_ kind: Blocked?) -> String {
        switch kind {
        case .notSeen: "Not finished: the last step did not show the typed text on the screen."
        case .notRight: "Not finished: the last step typed the text with a line break missing."
        case .nothingChanged, .workedNo: "Not finished: the last step changed nothing on the screen."
        case nil: "Not finished: the last step was refused."
        }
    }

    /// The first sentence of an answer, made one line and at most `limit` characters long.
    private nonisolated static func firstSentence(_ text: String, limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !flat.isEmpty else { return "" }
        let chars = Array(flat)
        var out = ""
        for (i, ch) in chars.enumerated() {
            out.append(ch)
            if ch == "." || ch == "!" || ch == "?" || ch == "…" {
                // The number in front of a step, like "1.", is no sentence.
                if ch == ".", i > 0, out.dropLast().allSatisfy(\.isNumber) { continue }
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                if next.isWhitespace || i + 1 == chars.count { break }
            }
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= limit { return trimmed }
        return String(trimmed.prefix(max(0, limit - 1))) + "…"
    }

    /// A window failure is repaired when the newest view shows the window it asked for or gone.
    private nonisolated static func windowFailureRepaired(_ failure: PointFailure, list: String) -> Bool {
        guard !failure.actions.isEmpty, !list.isEmpty else { return false }
        let answer = failure.answer.lowercased()
        let windowHints = [
            "could not show", "could not open", "could not close", "can't confirm", "cannot confirm",
            "not in front", "could not find a window", "could not find an app", "could not find a folder",
            "no longer open", "no longer in the pc", "window changed", "windows changed", "several windows",
            "couldn't check which windows", "started, but i can't confirm", "did not close it",
        ]
        guard windowHints.contains(where: { answer.contains($0) }) else { return false }
        guard !answer.contains("do not try this another way"), !answer.hasPrefix("the owner said no") else { return false }
        let windows = windowNames(in: list)
        guard let front = windows.front else { return false }
        for action in failure.actions {
            switch action {
            case .show(let name):
                if matchesWindow(front, name) { return true }
            case .open(let name, _), .folder(let name):
                if windows.open.contains(where: { matchesWindow($0, name) }) { return true }
            case .close(let name):
                if !windows.open.contains(where: { matchesWindow($0, name) }) { return true }
            default:
                break
            }
        }
        return false
    }

    private nonisolated static func matchesWindow(_ title: String, _ name: String) -> Bool {
        AgentHand.fits(title, name) || AgentHand.same(title, name)
    }

    /// The window in front and the other windows the screen list names.
    private nonisolated static func windowNames(in list: String) -> (front: String?, open: [String]) {
        var front: String?
        var open: [String] = []
        for raw in list.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("In front: ") {
                var title = String(line.dropFirst("In front: ".count))
                if title.hasSuffix(".") { title.removeLast() }
                title = title.trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { continue }
                front = title
                if title.lowercased() != "the screen" { open.append(title) }
            } else if line.hasPrefix("Other windows: ") {
                var body = String(line.dropFirst("Other windows: ".count))
                if body.hasSuffix(".") { body.removeLast() }
                for part in body.components(separatedBy: ", ") {
                    var name = part.trimmingCharacters(in: .whitespaces)
                    for suffix in [" (not minimized)", " (minimized)"] where name.hasSuffix(suffix) {
                        name.removeLast(suffix.count)
                    }
                    name = name.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { open.append(name) }
                }
            }
        }
        return (front, open)
    }

    private nonisolated static func quoteInScreen(_ check: String, list: String, since: [AgentScreenThing],
                                                  from start: [AgentScreenThing], point: String,
                                                  allowChange: Bool) -> Bool {
        let quotes = quotedParts(check)
        guard !quotes.isEmpty else { return false }
        let things = AgentScreenList.things(in: list)
        guard !things.isEmpty else { return false }
        let wanted = AgentScreenList.wantedState(for: point)
        for quote in quotes {
            let words = matchWords(quote)
            guard !words.isEmpty else { continue }
            for thing in things {
                if thing.isOpenEntry { continue }
                let search = matchWords(thing.name + " " + thing.state)
                guard AgentScreenList.contains(search, words) else { continue }
                // The state was already on the screen at the start and the check names it.
                if let wanted, thing.state == wanted, words.contains(wanted),
                   start.contains(where: { $0.sameThing(thing) && $0.state == thing.state }) {
                    return true
                }
                guard allowChange else { continue }
                if let old = since.first(where: { $0.sameThing(thing) }) {
                    if old.state != thing.state { return true }
                } else {
                    return true
                }
            }
        }
        return false
    }

    private nonisolated static func quotedParts(_ text: String) -> [String] {
        let patterns = [
            #""([^"]{1,120})""#,
            #"“([^”]{1,120})”"#,
            #"„([^“”]{1,120})[“”]""#,
            #"«([^»]{1,120})»"#,
            #"(?<![\p{L}\p{N}])'([^']{1,120})'(?![\p{L}\p{N}])"#,
        ]
        var out: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let part = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !part.isEmpty { out.append(part) }
            }
        }
        return out
    }

    private nonisolated static func matchWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private nonisolated static func pointList(_ indices: [Int], todo: [AgentJob.Point]) -> String {
        indices.sorted().map { index in
            let text = index < todo.count ? todo[index].text : ""
            return "point \(index + 1) (\(text))"
        }.joined(separator: ", ")
    }

    private func unconfirmedSay(_ todo: [AgentJob.Point]) -> String {
        let points = Self.pointList(Array(pointFailures.keys), todo: todo)
        return points.isEmpty ? "This part is not confirmed." : "This part is not confirmed: \(points)."
    }

    private nonisolated static func isQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = trimmed.last, "?？؟".contains(last) { return true }
        let words = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().split { !$0.isLetter }.map(String.init)
        guard let first = words.first else { return false }
        return ["what", "where", "when", "who", "whom", "whose", "which", "why", "how", "is", "are", "was", "were",
                "do", "does", "did", "can", "could", "should", "would", "will", "has", "have", "had"].contains(first)
    }

    private nonisolated static func needsNoAct(_ text: String) -> Bool {
        let lower = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let patterns = [
            #"\b(leave|keep|let)\b[^.!?]{0,40}\b(empty|blank)\b"#,
            #"\b(empty|blank)\b[^.!?]{0,25}\b(left|remain|stay|leave)\b"#,
            #"\b(do not|don't|dont|never|no need to|without)\b[^.!?]{0,20}\b(submit|send|fill|enter|type|click|press|pay|sign|complete)\b"#,
            #"\bnothing to (do|fill|submit|send|enter|change)\b"#,
            #"\bskip\b[^.!?]{0,25}\b(submit|sending|fill|field|form)\b"#,
            #"\bnicht\s+(ausfullen|absenden|senden|eintragen|ausfullen)\b"#,
            #"\bleer\s+(lassen|bleiben)\b"#,
            #"\bohne\s+zu\s+(senden|absenden|ausfullen|eintragen)\b"#,
            #"\b(no|sin)\s+(enviar|rellenar|guardar)\b"#,
            #"\bdejar\b[^.!?]{0,25}\b(vacio|en blanco)\b"#,
            #"\b(ne pas|sans)\s+(envoyer|remplir|soumettre|saisir)\b"#,
            #"\blaisser\b[^.!?]{0,25}\b(vide|vierge)\b"#,
            #"\b(non|senza)\s+(inviare|compilare|salvare)\b"#,
            #"\blasciare\b[^.!?]{0,25}\b(vuoto|bianco)\b"#,
            #"\bnao\s+(enviar|preencher|salvar)\b"#,
            #"\bdeixar\b[^.!?]{0,25}\b(vazio|em branco)\b"#,
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private func pointIndex(_ step: AgentStep, todo: [AgentJob.Point]) -> Int {
        if todo.isEmpty { return max(step.point, 1) - 1 }
        return min(max(step.point, 1), todo.count) - 1
    }

    /// A point about submitting or sending counts as done only after the app proved that the page changed.
    private func missingPageChange(_ todo: [AgentJob.Point]) -> String? {
        for (index, point) in todo.enumerated() {
            guard Self.speaksSubmit(point.text) else { continue }
            guard !pageChangedPoints.contains(index) else { continue }
            return "Not finished: point \(index + 1) (\(point.text)) is about submitting or sending, and there is no proven change of the page yet. Look at the picture: it is only sent when the page shows it. If it cannot be sent, finish with done false and say why."
        }
        return nil
    }

    private nonisolated static func speaksSubmit(_ text: String) -> Bool {
        // The order itself, not "read the latest post" or "open the shared folder".
        text.range(of: #"(?i)(?:^\W*|\b(?:and|then|und|dann)\s+)(?:click |press )?(?:submit|send|post|publish|share|reply|tweet|senden|sende|absenden|abschicken|einreichen|veröffentlichen|teilen|antworten)\b"#,
                   options: .regularExpression) != nil
    }

    // Match whole labels: "Send and close" and "Reset password" can submit a form.
    private nonisolated static let dismissals: Set<String> = [
        "cancel", "cancel and close", "back", "go back", "previous", "close", "close dialog", "close window",
        "discard", "discard changes", "discard draft", "reset", "reset form", "clear form", "dismiss", "exit",
        "skip", "never mind", "no", "no thanks", "not now", "keep editing", "don t send", "do not send",
        "abbrechen", "zurück", "zurueck", "schließen", "schliessen", "fenster schließen", "dialog schließen",
        "verwerfen", "änderungen verwerfen", "entwurf verwerfen", "zurücksetzen", "zuruecksetzen",
        "formular zurücksetzen", "schließen ohne zu senden", "überspringen", "nein", "nein danke", "jetzt nicht",
        "weiter bearbeiten", "nicht senden", "nicht absenden"
    ]

    /// An action that can send in the owner's name: a click on a button or link, Enter, or a tick or
    /// slide that is itself the point. Typing without Enter, filling, picking and moving keys are none.
    private nonisolated static func canSend(_ action: AgentDo, point: String, kinds: [Int: String], names: [Int: String]) -> Bool {
        switch action {
        case .click(let mark, _, let right):
            guard !right else { return false }
            if let name = names[mark] {
                // Without the words added for the assistant, such as the window's name.
                let label = AgentHand.clean(AgentEyes.plain(name)).replacingOccurrences(of: "&", with: "")
                    .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
                    .replacingOccurrences(of: #"( esc| escape)?( and \d+ more)?$"#, with: "", options: .regularExpression)
                if dismissals.contains(label) { return false }
            }
            guard let kind = kinds[mark]?.lowercased() else { return true }
            // Without the helper every mark is only "text", so everything counts except a place to fill in.
            let filling = ["field", "edit", "text box", "textbox", "combo box", "combobox", "check box", "checkbox",
                           "radio", "switch", "slider", "tab", "scroll bar", "scrollbar"]
            return !filling.contains { kind.contains($0) }
        case .point(let point):
            // Pointed at: the words she named it with say what it is.
            guard point.action == .click || point.action == .double else { return false }
            let label = point.target.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
                .replacingOccurrences(of: #" (button|icon|link)$"#, with: "", options: .regularExpression)
            return !dismissals.contains(label)
        case .press(let keys, _):
            return keys.key == "enter"
        case .type(_, _, let enter):
            return enter
        case .tick:
            return mentions(point, ["tick", "check", "häkchen", "haken", "switch", "toggle"])
        case .slide:
            return mentions(point, ["slide", "slider", "schieber", "regler"])
        default:
            return false
        }
    }

    private nonisolated static func mentions(_ text: String, _ words: [String]) -> Bool {
        let lower = text.lowercased()
        return words.contains { lower.contains($0) }
    }

    /// A sending action of the chain that itself changed the screen.
    private nonisolated static func provesSending(_ actions: [AgentDo], point: String, kinds: [Int: String], names: [Int: String], changes: [Bool]) -> Bool {
        // A copy to the owner's Mac has a receipt from the helper and no page to change.
        let toMac = speaksSubmit(point) && point.range(of: #"(?i)\b(?:to|onto|on|auf|an)\s+(?:(?:the|my|your|den|meinen)\s+)?mac(?:book)?\b"#,
                                options: .regularExpression) != nil && !AgentOwnWish.intents(in: point).contains(.send)
        for (i, action) in actions.enumerated() {
            let changed = i < changes.count ? changes[i] : true
            guard changed else { continue }
            if toMac {
                if case .sendToMac = action { return true }
                continue
            }
            if canSend(action, point: point, kinds: kinds, names: names) { return true }
        }
        return false
    }

    private nonisolated static func trivial(_ action: AgentDo) -> Bool {
        switch action {
        case .wait: return true
        case .press(let keys, _):
            if keys.modifiers.isEmpty, keys.key == "win" || keys.key == "escape" { return true }
            if keys.modifiers == ["win"], keys.key == "r" { return true }
            return false
        default: return false
        }
    }

    /// A claim that something is gone, checked against the newest picture's mark names.
    private func checkGone(_ todo: [AgentJob.Point], checks: [String]) -> String? {
        if goneWarnings >= 2 { return nil }
        guard let latest, !latest.list.isEmpty else { return nil }
        let marks = Self.marks(in: latest.list)
        guard !marks.isEmpty else { return nil }
        for (index, point) in todo.enumerated() {
            let check = index < checks.count ? checks[index] : ""
            guard Self.speaksGone(point.text) || Self.speaksGone(check) else { continue }
            let deleted = latest.directFileProof?.point == index ? latest.directFileProof?.name : nil
            var candidates: [String] = []
            var seen = Set<String>()
            for text in [point.text, check] {
                for candidate in Self.nameCandidates(from: text) where seen.insert(candidate.lowercased()).inserted {
                    candidates.append(candidate)
                }
            }
            for candidate in candidates {
                let key = candidate.lowercased()
                if warnedGoneNames.contains(key) { continue }
                if let mark = marks.first(where: { deleted != $0.name.lowercased() && Self.markName($0.name, matches: candidate) }) {
                    warnedGoneNames.insert(key)
                    goneWarnings += 1
                    if let dot = candidate.firstIndex(of: "."), dot > candidate.startIndex {
                        warnedGoneNames.insert(String(candidate[..<dot]).lowercased())
                    }
                    return "Not finished: \"\(candidate)\" is still on the screen as number \(mark.number). Look again."
                }
            }
        }
        return nil
    }

    private nonisolated static func speaksGone(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty else { return false }
        if !goneWords.isDisjoint(with: Set(words)) { return true }
        let padded = " " + words.joined(separator: " ") + " "
        return gonePhrases.contains { padded.contains(" " + $0 + " ") }
    }

    /// Whole name phrases in the text that could be the thing that should be gone.
    private nonisolated static func nameCandidates(from text: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:!?()[]{}\"'„“”«»…/\\"))
        func clean(_ raw: String) -> String {
            var part = raw
            while let first = part.first, ".-_*•–—".contains(first) { part.removeFirst() }
            while let last = part.last, ".-_*•–—".contains(last) { part.removeLast() }
            return part
        }
        func folded(_ part: String) -> String {
            part.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        }
        func isStop(_ part: String) -> Bool {
            let key = folded(part)
            return commonWords.contains(key) || goneWords.contains(key) || nameStopWords.contains(key)
        }
        var out: [String] = []
        var seen = Set<String>()
        for raw in text.components(separatedBy: separators) {
            var phrase: [String] = []
            func flush() {
                guard !phrase.isEmpty else { return }
                let part = phrase.joined(separator: " ")
                phrase = []
                let letters = part.filter(\.isLetter).count
                let file = part.contains(".") && letters >= 1
                guard file || letters >= 4 else { return }
                let key = folded(part)
                guard seen.insert(key).inserted else { return }
                out.append(part)
            }
            for token in raw.split(whereSeparator: \.isWhitespace) {
                let part = clean(String(token))
                guard !part.isEmpty else { continue }
                if isStop(part) {
                    flush()
                    continue
                }
                let letters = part.filter(\.isLetter).count
                let digit = part.allSatisfy(\.isNumber)
                if digit || letters < 2 {
                    flush()
                    continue
                }
                if letters < 4 {
                    // Short words such as "Inc" belong to a name with longer words, not alone.
                    if !phrase.isEmpty { phrase.append(part) }
                } else {
                    phrase.append(part)
                }
            }
            flush()
        }
        return out
    }

    /// The whole name phrase and the whole mark name must be the same words.
    private nonisolated static func markName(_ name: String, matches candidate: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
        }
        let markWords = words(name)
        let candWords = words(candidate)
        guard !markWords.isEmpty, !candWords.isEmpty else { return false }
        return markWords == candWords
    }

    private struct ListMark {
        let number: Int
        let kind: String
        var name: String
        var center: CGPoint?

        var mark: AgentMark {
            let point = center ?? CGPoint(x: -1, y: -1)
            let half: CGFloat = center == nil ? 0 : 0.001
            return AgentMark(number: number, kind: kind, name: name,
                             box: CGRect(x: point.x - half, y: point.y - half, width: half * 2, height: half * 2))
        }
    }

    /// The numbered marks on a list, with their places when the list gives them.
    private nonisolated static func listMarks(in list: String) -> [ListMark] {
        var entries: [ListMark] = []
        for rawLine in list.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            func entryStart(_ part: String) -> Bool {
                let fields = part.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                guard fields.count >= 2, fields[0].allSatisfy(\.isNumber), Int(fields[0]) != nil else { return false }
                return markKinds.contains(fields[1].lowercased())
            }
            guard entryStart(line) else { continue }
            let parts = line.components(separatedBy: ", ")
            for (offset, part) in parts.enumerated() {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                let fields = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                if fields.count >= 2, fields[0].allSatisfy(\.isNumber), let number = Int(fields[0]),
                   markKinds.contains(fields[1].lowercased()) {
                    var name = fields.count >= 3 ? String(fields[2]) : ""
                    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    while let first = name.first, "•·-–—:".contains(first) {
                        name.removeFirst()
                        name = name.trimmingCharacters(in: .whitespaces)
                    }
                    if name.hasPrefix("without a name") { name = "\(fields[1].lowercased()) \(name)" }
                    entries.append(ListMark(number: number, kind: fields[1].lowercased(), name: name, center: nil))
                } else if offset > 0, !entries.isEmpty {
                    entries[entries.count - 1].name += ", " + trimmed
                }
            }
        }
        // The place at the end and the state words around it are no part of the name.
        for i in entries.indices {
            var name = entries[i].name
            if let at = name.range(of: #"\s@\d{1,4},\d{1,4}$"#, options: .regularExpression) {
                let suffix = name[at].trimmingCharacters(in: .whitespaces)
                let parts = suffix.dropFirst().split(separator: ",")
                if parts.count == 2, let x = Int(parts[0]), let y = Int(parts[1]) {
                    entries[i].center = CGPoint(x: CGFloat(x) / 1000, y: CGFloat(y) / 1000)
                }
                name.removeSubrange(at)
            }
            var stripped = true
            while stripped {
                stripped = false
                for suffix in [" (taskbar)", " (empty)", " (on)", " (off)"] where name.hasSuffix(suffix) {
                    name = String(name.dropLast(suffix.count))
                    stripped = true
                }
            }
            entries[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return entries
    }

    /// The numbered marks on the newest picture's list.
    nonisolated static func marks(in list: String) -> [(number: Int, kind: String, name: String)] {
        listMarks(in: list).map { (number: $0.number, kind: $0.kind, name: $0.name) }
    }

    private nonisolated static let markKinds: Set<String> = [
        "button", "link", "field", "checkbox", "switch", "tab", "menu", "list", "slider", "radio", "text", "image", "icon", "cell",
    ]

    /// Not closing: the app checks that itself, and a closed program's icon stays on the screen.
    private nonisolated static let goneWords: Set<String> = [
        "delete", "deletes", "deleted", "deleting", "remove", "removes", "removed", "removing",
        "gone", "missing", "disappear", "disappears", "disappeared", "disappearing",
        "gelöscht", "löschen", "lösche", "löscht", "entfernt", "entfernen", "entferne",
        "weg", "verschwunden", "verschwinden", "verschwindet",
    ]

    private nonisolated static let gonePhrases: [String] = [
        "not visible", "no longer", "not there", "is not there", "isn't there", "not shown", "not on the screen",
        "nicht mehr", "nicht sichtbar", "nicht da",
    ]

    /// Generic words and verbs that name no thing by themselves.
    private nonisolated static let nameStopWords: Set<String> = [
        "system", "tray", "browser", "browsers", "notification", "notifications", "area", "panel", "zone", "toolbar",
        "sidebar", "header", "footer", "popup", "dialog", "banner", "badge", "section", "row", "line", "entry",
        "entries", "web", "site", "program", "programs", "document", "documents", "field", "fields", "box", "label",
        "shows", "show", "showed", "showing", "shown", "displays", "display", "displayed", "displaying", "contains",
        "containing", "contained", "appears", "appear", "appeared", "appearing", "remains", "remain", "remained",
        "remaining", "stays", "stay", "stayed", "staying", "sits", "sit", "sitting", "sat", "exists", "exist",
        "existing", "existed", "keeps", "keep", "kept", "holds", "hold", "holding", "held", "seems", "seem",
        "seemed", "looks", "look", "looked", "looking", "says", "say", "said", "saying", "reads", "read", "reading",
        "lists", "list", "listed", "listing", "names", "named", "called", "visible", "present", "there",
        "check", "checks", "checking", "verify", "find", "finding", "see", "seeing", "open", "opened", "opens",
        "opening", "close", "closed", "closes", "closing", "click", "clicks", "clicking", "press", "presses",
        "pressing", "type", "typed", "typing", "scroll", "scrolls", "scrolling", "watch", "watching", "wait",
        "waiting", "tell", "telling", "select", "selecting", "choose", "choosing", "use", "using", "move", "moving",
        "drag", "dragging", "search", "searching", "browse", "browsing", "visit", "visiting", "navigate",
        "make", "making", "ensure", "confirm", "confirming", "gone", "removed", "deleted", "open", "active",
        "wurde", "wurden", "wird", "werden", "hat", "haben", "hatte", "hatten", "zeigen", "zeigt", "zeigte",
        "angezeigt", "erscheint", "erscheinen", "verschwindet", "verschwinden", "sichtbar", "vorhanden", "bleibt",
        "bleiben", "steht", "stehen", "lässt", "lassen", "gerade", "immer", "leider", "bitte", "noch", "mehr",
    ]

    private nonisolated static let commonWords: Set<String> = [
        "a", "about", "above", "across", "after", "again", "against", "all", "almost", "along", "already", "also", "although",
        "always", "am", "among", "an", "and", "another", "any", "anybody", "anymore", "anyone", "anything", "anywhere",
        "app", "apps", "application", "applications", "are", "around", "as", "at", "away", "back", "bar", "be", "because",
        "been", "before", "behind", "being", "below", "beside", "between", "beyond", "bin", "both", "bottom", "box", "but",
        "button", "buttons", "by", "called", "can", "cannot", "checkbox", "clear", "cleared", "clears", "close", "closed",
        "closes", "closing", "completely", "computer", "control", "controls", "could", "datei", "dateien", "desktop", "did",
        "die", "disappear", "disappeared", "disappears", "do", "does", "doing", "done", "down", "download", "downloads",
        "during", "each", "either", "empty", "emptied", "empties", "emptying", "entferne", "entfernen", "entfernt", "entire",
        "es", "every", "everybody", "everyone", "everything", "everywhere", "exactly", "field", "fields", "file", "files",
        "first", "folder", "folders", "following", "for", "four", "from", "front", "full", "gelöscht", "geschlossen", "go",
        "gone", "good", "have", "having", "he", "her", "here", "hers", "him", "his", "how", "however", "i", "icon", "icons",
        "if", "image", "in", "inside", "into", "is", "ist", "it", "item", "items", "its", "just", "kein", "keine", "keinen",
        "keiner", "keines", "kann", "können", "last", "leer", "leere", "leeren", "geleert", "left", "less", "like", "link",
        "links", "list", "listed", "löschen", "lösche", "löscht", "longer", "made", "make", "makes", "many", "may", "me",
        "menu", "menus", "might", "mine", "missing", "more", "most", "much", "must", "my", "name", "named", "near", "need",
        "needed", "needs", "neither", "new", "next", "no", "nobody", "none", "nor", "not", "nothing", "now", "of", "off",
        "on", "once", "one", "only", "onto", "open", "opened", "opens", "opening", "or", "other", "others", "our", "ours",
        "out", "outside", "over", "page", "pages", "papierkorb", "part", "parts", "pc", "photo", "photos", "picture", "pictures",
        "please", "point", "points", "previous", "program", "programs", "quite", "radio", "really", "recycle", "removed",
        "removes", "removing", "right", "same", "screen", "second", "see", "seem", "seen", "seit", "shall", "she", "should",
        "show", "showed", "showing", "shown", "side", "since", "sind", "slider", "so", "some", "somebody", "someone",
        "something", "somewhere", "still", "step", "steps", "stuff", "such", "switch", "sich", "sie", "tab", "tabs", "taskbar",
        "text", "than", "thank", "thanks", "that", "the", "their", "theirs", "them", "then", "there", "these", "they", "thing",
        "things", "this", "those", "though", "three", "through", "title", "to", "top", "toward", "towards", "too", "tun", "tut",
        "two", "under", "unless", "until", "up", "upon", "us", "use", "used", "very", "video", "videos", "view", "visible",
        "wann", "war", "waren", "was", "way", "we", "website", "websites", "weg", "welcome", "well", "were", "what", "when",
        "where", "whether", "which", "while", "who", "whole", "why", "will", "window", "windows", "with", "within", "without",
        "word", "words", "would", "yes", "yet", "you", "your", "yours", "zu", "zum", "zur", "über", "unter", "für", "gegen",
        "ohne", "um", "als", "wie", "wo", "wer", "warum", "dass", "weil", "wenn", "dann", "da", "dort", "hier", "alle", "alles",
        "viel", "viele", "sehr", "noch", "nicht", "mehr", "schon", "jetzt", "bitte", "danke", "und", "oder", "aber", "auch",
        "nur", "muss", "müssen", "soll", "sollen", "will", "wollen", "darf", "dürfen", "mag", "mögen", "möchte", "würde",
        "würden", "habe", "hast", "habt", "bin", "bist", "seid", "sei", "seien", "wäre", "wären", "hätte", "hätten", "getan",
        "mache", "machen", "gemacht", "änder", "ändern", "geändert", "öffnen", "geöffnet", "öffne", "schließen", "schließe",
        "schliessen", "verschwunden", "verschwinden", "verschwindet", "entfernt", "geschlossen", "geleert", "sichtbar",
        "datei", "ordner", "fenster", "bildschirm", "rechner", "titel", "liste", "punkt", "punkte", "schritt", "schritte",
    ]

    private func complete(_ call: Call, _ request: AgentCall, _ reply: AgentReply) {
        call.finished = true
        if case .plan = request, let current = job {
            if current.todo.allSatisfy({ $0.state == .open }) { toggles.reset() }
        }
        // Earlier mark lists would point into the wrong picture on a replay.
        let split = reply.text.range(of: AgentEyes.notice)?.lowerBound ?? reply.text.endIndex
        let rawOutcome = reply.text[..<split].trimmingCharacters(in: .whitespacesAndNewlines)
        var outcome = AgentOwner.adviceIfNeeded(rawOutcome)
        let tail = String(reply.text[split...])
        if case .act = request,
           let fixed = AgentPopup.rewriteSaveQuestion(outcome, marks: Self.marks(in: tail).map { (number: $0.number, name: $0.name) }, ownerWords: ownerWords()) {
            outcome = fixed
        }
        let advisedText = outcome == rawOutcome ? reply.text : (tail.isEmpty ? outcome : outcome + " " + tail)
        var closeUpOf = "the front window"
        if case .act = request { closeUpOf = "the place you just used" }
        latest = reply.jpeg.map {
            Picture(id: call.id, jpeg: $0, closeUp: reply.closeUp, closeUpOf: closeUpOf, list: tail, outcome: outcome)
        }
        let title = AgentRescue.frontTitle(in: latest?.list ?? "")
        if !title.isEmpty { frontTitle = title }
        if case .plan = request { startThings = AgentScreenList.things(in: latest?.list ?? "") }

        var extra = pendingNote
        pendingNote = ""
        if let hint = call.planHint {
            call.planHint = nil
            extra += "\n" + hint
        }
        var worked: [AgentDo]?
        var flush = reply.over
        if case .act(let step) = request, !reply.over {
            let actions = [step.act] + step.then
            // Only the app's answer counts. A mark on the screen could say the same words.
            let declined = call.stage == .asking && outcome.localizedCaseInsensitiveContains("the owner said no")
            let ownerRefused = declined || outcome.lowercased().hasPrefix("the owner said no")
            let refused = declined || (reply.stuck && reply.text.hasSuffix("Do not try this another way. Tell the owner."))
            let otherWay = outcome.hasPrefix(SpokenApproval.otherWayPrefix)
            let saidNotSeen = outcome.uppercased().contains("NOT SEEN")
            // Words that arrived wrong count as a step that did not work, whatever she says about it.
            let saidNotRight = outcome.contains("NOT RIGHT: the line break")
            // A harmless small window stopped the step. It is not a failed try.
            let harmlessStop = !refused && (AgentPopup.isHarmlessStop(outcome) || otherWay)
            // A refusal that only says the step was not tried is no failure and no work.
            let noTry = Self.notTriedOutcome(outcome)
            let stuck = !noTry && !refused && !harmlessStop && (reply.stuck || saidNotSeen || saidNotRight)
            let blockedNow: Blocked? = refused || harmlessStop || noTry ? nil : saidNotSeen ? .notSeen : saidNotRight ? .notRight : (stuck ? .nothingChanged : nil)
            let todoNow = job?.todo ?? []
            let index = pointIndex(step, todo: todoNow)
            let pointText = index < todoNow.count ? todoNow[index].text : ""
            let hasType = actions.contains { action in
                if case .type = action { return true }
                return false
            }
            if hasType {
                if typingAdds.isEmpty { typingAdds.append(0) }
                let added = !noTry && !refused && !ownerRefused && !harmlessStop
                    ? actions.reduce(0) { total, action in
                        if case .type(let text, _, _) = action { return total + Self.wordCount(text) }
                        return total
                    } : 0
                typingAdds[typingAdds.count - 1] = added
                typedWords += added
            }
            // A try that found nothing still leaves the point open: finish asks for the work.
            if !refused, !ownerRefused { triedPoints.insert(index) }
            if !noTry, !refused, !ownerRefused { actedPoints.insert(index) }
            if harmlessStop {
                lastWorked = false
                worked = nil
                lastTyped = nil
                lastStuck = nil
                stuckCount = 0
                lastStepPoint = nil
                lastEndedBlocked = nil
                lastActions = nil
                streakActions = nil
                streakPoint = nil
                streakCount = 0
            } else {
                lastWorked = !noTry && !refused && !stuck
                worked = lastWorked ? actions : nil
                if let worked {
                    for line in Notes.lines(for: worked, marks: call.markNames) where line != workedLines.last {
                        workedLines.append(line)
                    }
                }
                if refused { jobClean = false }
                for line in Notes.lines(for: actions, marks: call.markNames) {
                    deadSteps.removeAll { $0 == line }
                    if stuck { deadSteps = (deadSteps + [line]).suffix(6) }
                }
                let typed = actions.contains { action in
                    if case .type = action { return true }
                    return false
                }
                lastTyped = typed ? worked : nil
                stuckCount = stuck ? (actions == lastStuck ? stuckCount + 1 : 1) : 0
                lastStuck = stuck ? actions : nil
                // A step the owner refused is not done, whatever comes next.
                if refused, let i = job?.todo.firstIndex(where: { $0.state == .working }) { job?.todo[i].state = .left }
                if refused {
                    lastStepPoint = nil
                    lastActions = nil
                }
                if !noTry {
                    lastEndedBlocked = blockedNow
                    if let blockedNow { blockedPoints[index] = blockedNow } else { blockedPoints[index] = nil }
                }
                if noTry {
                    // A step that was not tried changes no failure and no work of the point.
                } else if !ownerRefused, refused || stuck || outcome.hasPrefix("Not clicked yet:") {
                    noteFailure(index, answer: outcome, kind: blockedNow, actions: actions)
                    lastRealActWorked[index] = false
                } else if lastWorked {
                    if actions.allSatisfy(Self.isPlainLook) {
                        for key in pointFailures.keys where pointFailures[key]?.onlyLook != true {
                            pointFailures[key]?.lookedAfter = true
                        }
                        if index < todoNow.count, pointFailures[index] == nil, !workedPoints.contains(index),
                           todoNow[index].state != .left, !Self.needsNoAct(pointText),
                           !AgentLookWork.isLookPoint(pointText), !Self.isQuestion(pointText) {
                            noteFailure(index, answer: "Only looked: waiting, hovering, scrolling and looking are not work.",
                                        kind: .workedNo, onlyLook: true)
                        }
                    } else {
                        pointFailures[index] = nil
                        workedPoints.insert(index)
                        noWorkRefusals[index] = nil
                        lastRealActWorked[index] = true
                    }
                } else if refused || ownerRefused {
                    lastRealActWorked[index] = false
                }
                if lastWorked, blockedNow == nil,
                   Self.provesSending(actions, point: pointText, kinds: call.markKinds, names: call.markNames, changes: reply.actionChanges) {
                    pageChangedPoints.insert(index)
                }
                lastStepCountedStuck = stuck
                if stuck {
                    if streakActions == actions, streakPoint == index { streakCount += 1 }
                    else { streakActions = actions; streakPoint = index; streakCount = 1 }
                } else {
                    streakActions = nil; streakPoint = nil; streakCount = 0
                }
                // Explorer may still show the deleted file in the picture taken right after that command.
                if lastWorked, step.then.isEmpty, case .deleteFile(let name, _) = step.act {
                    let file = name.lowercased(), said = outcome.lowercased()
                    if said.hasPrefix("\(file) is in the recycle bin") || said.hasPrefix("moved \(file) to the recycle bin") {
                        latest?.directFileProof = (index, file)
                    }
                }
                if stuck {
                    let count = (pointStuck[index] ?? 0) + 1
                    pointStuck[index] = count
                    if count >= 3, count < 6 {
                        extra += "\n" + Self.threeTries
                        startHelp(point: index, todo: job?.todo ?? [])
                    }
                    if count >= 6 {
                        lockedPoints.insert(index)
                        extra += "\n" + Self.stopTrying
                    }
                } else if !refused {
                    if actions.allSatisfy({ Self.trivial($0) }) {
                        pointStuck[index] = (pointStuck[index] ?? 0) / 2
                    } else {
                        pointStuck[index] = 0
                    }
                }
                if refused { extra += "\nThis step is left out. Go on with the rest of the list. Do not try it another way." }
                flush = stuck || refused
            }
            toggles.afterAct(actions: actions, names: call.markNames, kinds: call.markKinds, worked: lastWorked,
                             outcome: outcome, ownerSpokeAt: lastWords)
            let list = Self.listLine(job?.todo ?? [])
            if !list.isEmpty { extra += "\n" + list }
            newsStepAt = .now
            liveStepAt = .now
        }

        let text = advisedText + extra
        let result = ResultLine(text: outcome + extra, worked: worked)
        latest?.outcome = outcome + extra
        if call.stage == .asking {
            let held = queue + call.joined
            queue = []
            var lead: [String: String] = [:]
            for one in held where one.beforeStep { lead[one.id] = Self.earlyFinishLine }
            answer(held, text, result: result, approval: true, lead: lead)
        } else {
            answer([call] + call.joined, text, result: result)
            let early = queue.filter(\.beforeStep)
            if !early.isEmpty {
                queue.removeAll(where: \.beforeStep)
                var lead: [String: String] = [:]
                for one in early { lead[one.id] = Self.earlyFinishLine }
                answer(early, text, lead: lead, appendList: false)
            }
            if flush {
                let waiting = queue
                queue = []
                answer(waiting, Self.prevFailed)
            }
        }
        if reply.over { endJob() }
    }

    /// A held call receives the outcome in place of running another step.
    private func answer(_ calls: [Call], _ text: String, picture: Bool = true, when: String = "WHEN_IDLE",
                        result: ResultLine? = nil, approval: Bool = false, lead: [String: String] = [:], appendList: Bool = true) {
        let open = calls.filter(\.open)
        guard !open.isEmpty else {
            if approval, let remind {
                // The outcome is known even though a text report carries no numbered picture.
                latest?.told = true
                remind("[From the app, not the owner] " + (result?.text ?? text))
            } else if let result {
                results.append(result)
                // The step ran, but nobody waits for its picture any more: the voice must not go on with the old screen.
                if picture { lostPicture?() }
            }
            return
        }
        let ids = Set(open.map(\.id))
        var lines = missedResults(for: ids)
        if var result {
            result.sentTo = ids
            results.append(result)
        }
        let show = picture || !lines.isEmpty
        if show, let screen = latest {
            if appendList, result == nil, !screen.list.isEmpty, screen.sentTo.isEmpty || open.contains(where: { $0.pictureID != screen.id }) {
                lines.append(screen.list)
            }
            latest?.sentTo.formUnion(open.filter { !$0.beforeReconnect }.map(\.id))
            if appendList || result != nil { lastGiven = Self.listMarks(in: screen.list) }
        }
        if !text.isEmpty { lines.append(text) }
        if job != nil, let help = rescue.take() { lines.append(help) }
        if show, let screen = latest, screen.closeUp != nil { lines.append(Self.closeUpLine(screen.closeUpOf)) }
        let message = lines.joined(separator: "\n")
        if show { changedSince = false }
        for call in open {
            call.open = false
            let parts = [lead[call.id], message].compactMap { $0 }.filter { !$0.isEmpty }
            send(call.id, call.name, parts.joined(separator: "\n"), when, show ? latest?.jpeg : nil, show ? latest?.closeUp : nil)
        }
    }

    private static func closeUpLine(_ what: String) -> String {
        "Picture 1 is the whole screen. Picture 2 is a close-up of \(what): read small text, fields and ticks there."
    }

    private func missedResults(for ids: Set<String>) -> [String] {
        var lines: [String] = []
        for i in results.indices where results[i].sentTo.isEmpty {
            if lines.isEmpty { lines.append(Self.cutLine) }
            lines.append(results[i].text)
            results[i].sentTo = ids
        }
        return lines
    }

    private func endJob() {
        endOwnerTurn()
        idleTask?.cancel()
        remindTask?.cancel()
        newsTask?.cancel()
        newsTask = nil
        newsToldTitles = []
        newsToldAt = nil
        newsStepAt = nil
        liveStepAt = nil
        nudgesSinceStep = 0
        changedSince = false
        job = nil
        active = nil
        queue = []
        results = []
        latest = nil
        lastGiven = nil
        actsSinceWords = 0
        lastStuck = nil
        lastTyped = nil
        lastWorked = false
        stuckCount = 0
        warnedChecks = false
        warnedGoneNames = []
        goneWarnings = 0
        pointStuck = [:]
        lockedPoints = []
        blockedPoints = [:]
        pointFailures = [:]
        lastRealActWorked = [:]
        typedWords = 0
        typingAdds = []
        longTextRefusals = 0
        actedPoints = []
        triedPoints = []
        workedPoints = []
        noWorkRefusals = [:]
        warnedNoAct = false
        checkedDone = false
        doneChecks = 0
        deadSteps = []
        pageChangedPoints = []
        lastStepPoint = nil
        lastStepCountedStuck = false
        lastEndedBlocked = nil
        lastActions = nil
        streakActions = nil
        streakPoint = nil
        streakCount = 0
        pendingNote = ""
        reminders = 0
        spoken = ""
        waitingForOwner = false
        workedLines = []
        jobClean = true
        frontTitle = ""
        ownConsent = nil
        fieldFocused = false
        allSelected = false
        rescue.endJob()
    }

    private func startHelp(point: Int, todo: [AgentJob.Point]) {
        guard point >= 0, point < todo.count else { return }
        let front = frontTitle.isEmpty ? "" : "In front: \(frontTitle)."
        rescue.ask(point: point, text: todo[point].text, front: front)
    }

    private func planHint(for wish: String) -> String? {
        guard keepsNotes() else { return nil }
        return AgentRescue.hint(for: wish, notes: notesStore())
    }

    private func keepNote(_ job: AgentJob) {
        // A job whose last step did nothing may have ended without its goal.
        guard jobClean, lastStuck == nil, keepsNotes() else { return }
        rescue.keep(task: job.wish, steps: workedLines, notes: notesStore())
    }

    private nonisolated static func markNames(in list: String) -> [Int: String] {
        var names: [Int: String] = [:]
        for mark in marks(in: list) where names[mark.number] == nil { names[mark.number] = mark.name }
        return names
    }

    private nonisolated static func markKindsByNumber(in list: String) -> [Int: String] {
        var kinds: [Int: String] = [:]
        for mark in marks(in: list) where kinds[mark.number] == nil { kinds[mark.number] = mark.kind }
        return kinds
    }

    private func withNote(_ text: String) -> String {
        let note = pendingNote
        pendingNote = ""
        return note.isEmpty ? text : text + "\n" + note
    }

    private static func mayRepeat(_ act: AgentDo) -> Bool {
        switch act {
        case .wait, .scroll, .press: true
        default: false
        }
    }

    private func lockedLine() -> String {
        let note = pendingNote
        pendingNote = ""
        if note.isEmpty || note == Self.stopTrying { return Self.stopTrying }
        return Self.stopTrying + "\n" + note
    }

    private static func anotherWay(_ actions: [AgentDo]) -> String {
        guard let first = actions.first else { return "click the field first, or open the menu" }
        switch first {
        case .type:
            return "click into the field first, then type again"
        case .scroll:
            return "drag the scroll bar, or open the menu"
        case .click, .hover, .slide, .drag, .press:
            return "click the field first, or open the menu"
        default:
            return "click the field first, or open the menu"
        }
    }

    private static func sameStepAgain(_ actions: [AgentDo], told: Bool) -> String {
        let way = anotherWay(actions)
        if told { return "You said it did not work, and this is the same step again. Do it another way: \(way)." }
        return "Not done: this did not work twice. This is the same step again. Do it another way: \(way)."
    }

    private func restartIdle() {
        idleTask?.cancel()
        guard job != nil else { return }
        let onOwner = ownerTurn
        let wait: Duration
        if onOwner {
            guard let ends = ownerEndsAt else { return }
            let left = ContinuousClock.now.duration(to: ends)
            wait = left > .zero ? left : .zero
        } else {
            wait = idle
        }
        idleTask = Task { @MainActor [weak self, wait, onOwner] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, !Task.isCancelled, let current = self.job, self.active == nil else { return }
            if onOwner {
                guard self.ownerTurn else { return }
                self.endOwnerTurn()
                self.endJob()
                await self.app.finish(AgentOwner.timeUpSay, false, current)
            } else {
                guard !self.ownerTurn else { return }
                self.endJob()
                await self.app.finish(Self.idleSay, false, current)
            }
        }
    }

    // MARK: The screen changes by itself

    /// A step is running or she waits for a tool answer: no live picture goes out now.
    public var liveBusy: Bool { active != nil || !queue.isEmpty || !pendingPlans.isEmpty }

    /// An act "wait" is running: a change on the screen answers it at once.
    public var waitActive: Bool {
        guard let active, active.stage == .acting, active.open else { return false }
        // Waking cancels the whole call, including anything after the wait.
        if case .success(.act(let step)) = active.request, case .wait = step.act, step.then.isEmpty { return true }
        return false
    }

    /// An approval or a question waits for the owner.
    public var isAsking: Bool { active?.stage == .asking }

    /// How long ago her own step ran or its answer went out. nil before her first step of this job.
    public var sinceLastStep: Duration? {
        liveStepAt.map { ContinuousClock.now - $0 }
    }

    /// The live look came while her own step runs or its answer is waited for.
    public func noteLiveChanged() {
        changedSince = true
    }

    /// A live look of a changed screen is the newest view now, like the picture of an answer, so old numbers are void.
    /// It counts as sent only with `liveLookSent`.
    @discardableResult
    public func adoptLiveLook(_ look: LiveLook) -> Bool {
        guard job != nil, !halted, !look.secret else { return false }
        liveLooks += 1
        let id = Self.livePrefix + "\(liveLooks)"
        latest = Picture(id: id, jpeg: look.jpeg, closeUp: nil, closeUpOf: "the whole screen", list: look.list, outcome: Self.liveOutcome)
        changedSince = false
        return true
    }

    /// The adopted live look really went to her silently: its numbers are the ones in use now.
    public func liveLookSent() {
        guard let latest, latest.id.hasPrefix(Self.livePrefix), latest.sentTo.isEmpty else { return }
        self.latest?.sentTo.insert(latest.id)
        lastGiven = Self.listMarks(in: latest.list)
    }

    /// A word to her when the screen changed by itself during a job. At most three without a step of hers in between.
    public func liveNudge(for look: LiveLook) -> String? {
        guard job != nil, !halted, !liveBusy, !expectsOwnerHand, !waitingForOwner else { return nil }
        guard nudgesSinceStep < Self.liveNudgesMost else { return nil }
        nudgesSinceStep += 1
        if look.dialog {
            let title = Self.newsClip(look.window, 80)
            let name = title.isEmpty ? "" : ": \"\(title)\""
            return "A window opened on the PC that you did not open\(name). The newest picture and list show the screen now. Look at it and go on with the list."
        }
        return "The screen changed by itself. The newest picture and list show the screen now. Look at it and go on with the list."
    }

    private static let livePrefix = "live-"
    private static let liveOutcome = "The screen changed by itself."
    private static let liveNudgesMost = 3

    // MARK: News of windows that open

    /// One task for the whole job: it listens for windows that open on the PC.
    private func startNews() {
        guard newsTask == nil, let helper, job != nil else { return }
        newsToldTitles = []
        newsToldAt = nil
        newsStepAt = nil
        newsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var since: Int?
            var failures = 0
            while !Task.isCancelled {
                guard self.job != nil, !self.halted else { return }
                let news: WindowNews
                do {
                    news = try await helper.windowNews(since: since)
                } catch {
                    if Task.isCancelled || error is CancellationError { return }
                    if Self.newsUnsupported(error) { return }
                    failures += 1
                    if failures >= self.newsTries { return }
                    do { try await Task.sleep(for: self.newsWait) } catch { return }
                    continue
                }
                guard !Task.isCancelled, self.job != nil, !self.halted else { return }
                since = news.mark
                failures = 0
                self.windowOpened(news.opened)
                // The PC waits by itself. If it ever answers at once, this must not run in circles.
                do { try await Task.sleep(for: self.newsPause) } catch { return }
            }
        }
    }

    /// The helper can't do this: stop quietly for this job. Everything else is tried again later.
    private nonisolated static func newsUnsupported(_ error: any Error) -> Bool {
        guard let pilot = error as? PilotError, case .cant(let why) = pilot else { return false }
        let low = why.lowercased()
        return low.contains("does not tell") || low.contains("cannot") || low.contains("can't")
            || low.contains("not support") || low.contains("unknown")
    }

    private func windowOpened(_ opened: [NewWindow]) {
        guard job != nil, !halted else { return }
        // No step running, no queue, and the owner is not being asked or taking their turn.
        guard !stepIsActive(), queue.isEmpty, !ownerTurn, !waitingForOwner else { return }
        if let lastWords, .now - lastWords < ownerQuiet { return }
        if let told = newsToldAt, .now - told < newsTellEvery { return }
        if let step = newsStepAt, .now - step < newsOwnStep { return }
        for window in opened {
            guard window.dialog || window.front else { continue }
            let title = Self.newsClip(window.title, 80)
            guard !title.isEmpty else { continue }
            let program = Self.newsClip(window.program, 40)
            let key = title.lowercased()
            guard !newsToldTitles.contains(key) else { continue }
            newsToldTitles.insert(key)
            newsToldAt = .now
            let place = program.isEmpty ? "" : " (\(program))"
            remind?("[From the app, not the owner] A window just opened on the PC: \"\(title)\"\(place). Look with act do=wait before you go on.")
            return
        }
    }

    /// One line, no line breaks, at most `most` characters, and never starting like an app message.
    private nonisolated static func newsClip(_ raw: String, _ most: Int) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while true {
            let trimmed = text.drop(while: { $0 == " " || $0 == "\t" })
            guard let first = trimmed.first else { return "" }
            if first == "[" {
                text = String(trimmed.dropFirst())
            } else {
                text = String(trimmed)
                break
            }
        }
        if text.count > most, most > 1 {
            return String(text.prefix(most - 1)) + "…"
        }
        return text
    }

    // MARK: The owner's turn

    /// The owner used the mouse or keyboard on the PC while it was their turn.
    func ownerHand() {
        if expectsOwnerHand { app.ownerInput() }
        guard ownerTurn else { return }
        ownerLastHand = ContinuousClock.now
    }

    private func startOwnerTurn() {
        app.ownerInput()
        ownerTurn = true
        ownerTold = 0
        ownerToldAt = nil
        ownerLastHand = nil
        ownerBaseline = nil
        ownerEndsAt = ContinuousClock.now + ownerWait
        ownerLookTask?.cancel()
        let every = ownerLookEvery
        ownerLookTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let first = await self.app.look() {
                guard !Task.isCancelled, self.ownerTurn else { return }
                self.ownerBaseline = first
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: every) } catch { return }
                guard !Task.isCancelled, self.ownerTurn, self.job != nil else { return }
                await self.ownerLook()
            }
        }
        restartIdle()
    }

    private func endOwnerTurn() {
        guard ownerTurn else { return }
        ownerTurn = false
        ownerEndedAt = .now
        ownerLookTask?.cancel()
        ownerLookTask = nil
        ownerEndsAt = nil
        ownerLastHand = nil
        ownerBaseline = nil
        ownerTold = 0
        ownerToldAt = nil
        idleTask?.cancel()
    }

    /// One quiet look: when the front changed and the owner's hands rested, tell the voice once.
    private func ownerLook() async {
        guard ownerTurn, let view = await app.look() else { return }
        guard ownerTurn, ownerTold < 5, active == nil, ownerToldAt.map({ .now - $0 >= ownerTellAgain }) ?? true else { return }
        guard let baseline = ownerBaseline else {
            ownerBaseline = view
            return
        }
        guard AgentOwner.changed(baseline, view) else { return }
        if let last = ownerLastHand, ContinuousClock.now - last < ownerStill { return }
        ownerTold += 1
        ownerToldAt = .now
        ownerBaseline = view
        remind?(AgentOwner.changedLine)
    }

    // MARK: List

    private func updated(_ texts: [String], from old: [AgentJob.Point]) -> [AgentJob.Point] {
        func words(_ text: String) -> [Substring] {
            let all = text.lowercased().split { !$0.isLetter && !$0.isNumber }
            let key = all.filter { !["a", "an", "the", "please"].contains($0) }
            return key.isEmpty ? all : key
        }
        let prior = old.map { words($0.text) }
        let current = texts.map(words)
        var points = texts.map { AgentJob.Point($0) }
        var available = Array(old.indices)
        var matched = Set<Int>()
        var tries: [Int: Int] = [:]
        var blocked: [Int: Blocked] = [:]
        var proven: Set<Int> = []
        var failures: [Int: PointFailure] = [:]
        var lastWorked: [Int: Bool] = [:]
        var acted: Set<Int> = []
        var tried: Set<Int> = []
        var worked: Set<Int> = []
        var refusals: [Int: Int] = [:]

        // Save the closest matches first, and use each old point at most once.
        func match(_ same: (Int, Int) -> Bool) {
            for i in texts.indices where !matched.contains(i) {
                guard let j = available.firstIndex(where: { same(i, $0) }) else { continue }
                let index = available.remove(at: j)
                points[i].state = old[index].state
                tries[i] = pointStuck[index]
                if let reason = blockedPoints[index] { blocked[i] = reason }
                if pageChangedPoints.contains(index) { proven.insert(i) }
                if let failure = pointFailures[index] { failures[i] = failure }
                if let result = lastRealActWorked[index] { lastWorked[i] = result }
                if actedPoints.contains(index) { acted.insert(i) }
                if triedPoints.contains(index) { tried.insert(i) }
                if workedPoints.contains(index) { worked.insert(i) }
                refusals[i] = noWorkRefusals[index]
                matched.insert(i)
            }
        }
        match { texts[$0] == old[$1].text }
        match { current[$0] == prior[$1] }
        match { i, j in
            let a = current[i], b = prior[j]
            guard a.count >= 2, b.count >= 2, a.first == b.first else { return false }
            let difference = Set(a).symmetricDifference(b)
            guard difference.count == 1, let extra = difference.first else { return false }
            return !extra.contains(where: \.isNumber) && !["not", "never", "without", "again", "another"].contains(extra)
        }
        pointStuck = tries
        blockedPoints = blocked
        pageChangedPoints = proven
        pointFailures = failures
        lastRealActWorked = lastWorked
        actedPoints = acted
        triedPoints = tried
        workedPoints = worked
        noWorkRefusals = refusals
        lockedPoints = Set(tries.keys.filter { tries[$0, default: 0] >= 6 })
        return points
    }

    private static func listLine(_ todo: [AgentJob.Point]) -> String {
        guard !todo.isEmpty else { return "" }
        let parts = todo.enumerated().map { index, point -> String in
            switch point.state {
            case .done: return "\(index + 1) done"
            case .working: return "\(index + 1) working now: \(point.text)"
            case .open: return "\(index + 1) open: \(point.text)"
            case .left: return "\(index + 1) left out"
            }
        }
        return "List: " + parts.joined(separator: ", ")
    }

    private static let earlyFinishLine = "Not finished: you called finish before the step had run. This is what it really did:"
    private static let howToConfirm = "Do it another way. Only if the picture shows it is done anyway: act wait once, then finish with the words you read there in quotes in checks."
    private static let doNotTellDone = "Do not tell the owner it is done."
    private static let onceMore = "Not closed yet: this is the newest picture. Check every point of the list against it once more. If one is missing, do it. If all is there, call finish again."
    private static let oldPictureLine = "Not finished: you called finish from an older picture than the newest one. This is what happened:"
    private static let threeTries = "Three tries for this point came to nothing. Do it in a completely different way: open the program or folder by name, use the direct command for files, look closer at the place, or use the keyboard as the very last way."
    private static let stopTrying = "Stop trying. Tell the owner in one short sentence what does not work and ask how to go on."
    private static let noNewWords = "Not done: the owner has not asked for anything new."
    static let notYet = "Nothing was done yet: the job is only open now. Look at this newest picture and list and call act again now. Say that it is done only after an act worked. If the wish has several parts, call plan with all of them."
    private static let callPlanFirst = "For a new wish, call plan first. It gives you the picture and the list."
    private static let prevFailed = "Not done: the step before it did not work. Look at the newest picture."
    private static let triedTwice = "Not done: this did not work twice. Look at the picture and do it another way."
    private static let tooManySteps = "Not done: that is a lot of steps. Finish, and tell the owner how far you got."
    private static let typedAlready = "Not typed again: exactly this was typed in the step before, and it went through. Look at the picture. Call it once more only if it must be there twice."
    private static let lastDidNothing = "The last step changed nothing on the screen."
    private static let closed = "The job is closed. For a new wish, call plan first."
    private static let closedTell = "The job is closed. Tell the owner in one short sentence. For a new wish, call plan first."
    private static let stoppedLine = "The owner stopped it. Wait for them."
    private static let cutLine = "While the owner spoke, this is what happened. Do not repeat what already worked."
    private static let alreadyDone = "I did not repeat that step. It already worked."
    private static let newNumbers = "Those numbers may have changed. Check the new picture and list. If needed, call act for that step again with the new numbers."
    private static let idleSay = "I stopped, since nothing more happened."
}
