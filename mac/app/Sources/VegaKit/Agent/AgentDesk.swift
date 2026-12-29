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

    /// Leave room for the last few words of the owner to arrive.
    var ownerQuiet: Duration = .seconds(2)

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

    /// A call can already have its answer while the app is still waiting for the owner.
    private final class Call {
        let id: String
        let name: String
        let request: Result<AgentCall, Error>
        let pictureID: String?
        var beforeReconnect = false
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
    private var actsSinceWords = 0
    private var lastTyped: [AgentDo]?
    private var lastStuck: [AgentDo]?
    private var stuckCount = 0
    private var lastWorked = false
    private var warnedStuck = false
    private var warnedChecks = false
    private var warnedGoneNames: Set<String> = []
    private var goneWarnings = 0
    private var pointStuck: [Int: Int] = [:]
    private var lockedPoints: Set<Int> = []

    private enum Blocked { case notSeen, nothingChanged, workedNo }
    private var blockedPoints: [Int: Blocked] = [:]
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
    }

    /// The older answer without a close-up.
    public convenience init(app: AgentApp, send withoutCloseUp: @escaping @MainActor (String, String, String, String, Data?) -> Void) {
        self.init(app: app) { id, name, result, when, picture, _ in
            withoutCloseUp(id, name, result, when, picture)
        }
    }

    /// The owner said something with letters in it.
    public func ownerSpoke() {
        halted = false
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
        if job == nil {
            words = true
            queue += pendingPlans
            pendingPlans = []
            drain()
        } else if active?.stage == .finishing {
            words = true
        }
    }

    func voiceSpoke(_ text: String = "") {
        active?.spoke = true
        remindTask?.cancel()
        spoken += text
    }

    func turnDone() {
        remindTask?.cancel()
        if !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            waitingForOwner = Self.asksOwner(spoken)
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
        let request = Result { try read(name, arguments) }
        let call = Call(id, name, request, pictureID: latest?.sentTo.isEmpty == false ? latest?.id : nil)
        if case .success(.finish(let done, _, _, _)) = request, done {
            call.beforeStep = stepIsActive()
        }
        if halted {
            answer([call], Self.stoppedLine)
            return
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
        pendingPlans.removeAll { cancelled.contains($0.id) }
        queue.removeAll { cancelled.contains($0.id) }
        if let active, cancelled.contains(active.id) { active.open = false }
        active?.joined.removeAll { cancelled.contains($0.id) }
        for i in results.indices { results[i].sentTo.subtract(cancelled) }
        latest?.sentTo.subtract(cancelled)
    }

    public func stopped(_ why: String? = nil) {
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
            let request: AgentCall
            do {
                request = try call.request.get()
            } catch {
                answer([call], (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, picture: false)
                continue
            }
            let starting = job == nil
            if starting {
                guard case .plan(let wish, let todo) = request, words else {
                    if case .finish = request { answer([call], Self.closed) }
                    else { answer([call], Self.callPlanFirst) }
                    continue
                }
                job = AgentJob(wish: wish, todo: todo.map { AgentJob.Point($0) })
            }
            idleTask?.cancel()
            active = call
            Task { @MainActor [weak self] in
                guard let self, self.active === call else { return }
                // Cancellation before the task got a turn must leave even the list untouched.
                if call.open {
                    await self.run(call, request, starting: starting)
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

    private func run(_ call: Call, _ request: AgentCall, starting: Bool) async {
        guard var current = job else { return }
        let reply: AgentReply
        switch request {
        case .plan(let wish, let todo):
            if starting {
                words = false
                reply = await app.begin(current)
            } else {
                current.wish = wish
                current.todo = updated(todo, from: current.todo)
                job = current
                lastStepPoint = nil
                lastActions = nil
                lastEndedBlocked = nil
                streakActions = nil
                streakPoint = nil
                streakCount = 0
                pendingNote = ""
                reply = await app.change(current)
            }
        case .act(let step):
            let actions = [step.act] + step.then
            let index = pointIndex(step, todo: current.todo)
            if case .owner = step.act {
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
                answer([call], lockedLine())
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
                if !lastStepCountedStuck {
                    let count = (pointStuck[last] ?? 0) + 1
                    pointStuck[last] = count
                    if count >= 3, count < 6 { pendingNote = Self.threeTries }
                    if count >= 6 {
                        lockedPoints.insert(last)
                        pendingNote = Self.stopTrying
                    }
                    lastStepCountedStuck = true
                }
            }
            if lockedPoints.contains(index) {
                answer([call], lockedLine())
                return
            }
            if step.worked == .no, !goesOn, let last = lastActions, actions == last {
                answer([call], withNote(Self.sameStepAgain(actions, told: true)))
                return
            }
            if streakActions == actions, streakPoint == index, streakCount >= 2 {
                answer([call], withNote(Self.sameStepAgain(actions, told: false)))
                return
            }
            if let refusal = refuse(actions, pictureID: call.pictureID, limit: stepLimit(for: index, todo: current.todo)) {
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
            lastStepPoint = index
            lastStepCountedStuck = false
            lastActions = actions
            reply = await app.act(step, current)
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
            }
            call.stage = .finishing
            await app.finish(say, done, current)
            guard active === call else { return }
            answer([call], call.spoke ? Self.closed : Self.closedTell, picture: false, when: call.spoke ? "SILENT" : "WHEN_IDLE")
            answer(queue, Self.closed, picture: false)
            endJob()
            return
        }
        guard active === call else { return }
        complete(call, request, reply)
    }

    private func refuse(_ actions: [AgentDo], pictureID: String?, limit: Int) -> String? {
        let repeated = results.contains { $0.sentTo.isEmpty && $0.worked == actions }
        if repeated { lastTyped = nil }
        if actions.contains(where: Self.usesNumber) {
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
        case .fill, .pick, .tick: true
        case .type(_, let mark, _), .scroll(_, _, let mark): mark != nil
        default: false
        }
    }

    private func checkFinish(_ todo: [AgentJob.Point], checks: [String]) -> String? {
        if !warnedChecks, let i = todo.indices.first(where: { $0 >= checks.count || checks[$0].allSatisfy(\.isWhitespace) }) {
            warnedChecks = true
            return "Not finished. Point \(i + 1) (\(todo[i].text)) has no check. Say what the newest picture shows for each point and call finish again."
        }
        if let reason = missingPageChange(todo) { return reason }
        if !warnedStuck {
            if let blocked = lastEndedBlocked {
                warnedStuck = true
                return blocked == .notSeen ? Self.lastNotSeen : Self.lastDidNothing
            }
            if let (index, blocked) = blockedPoints.sorted(by: { $0.key < $1.key }).first {
                warnedStuck = true
                let name = index < todo.count ? " (\(todo[index].text))" : ""
                let what = blocked == .notSeen ? "did not show the typed text on the screen" : "did not work"
                return "Not finished: point \(index + 1)\(name) is still working; its last step \(what). Look at the picture: is all of it really done? Go on, or finish again if it is."
            }
            if lastStuck != nil {
                warnedStuck = true
                return Self.lastDidNothing
            }
        }
        return nil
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

    /// An action whose proof of a change is a real change of the page, not a wait or a sound change.
    private nonisolated static func changesPage(_ action: AgentDo) -> Bool {
        if trivial(action) { return false }
        switch action {
        case .hover, .scroll, .slide, .drag, .volume, .mute, .place: return false
        default: return true
        }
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
            for candidate in Self.nameCandidates(from: point.text + " " + check) {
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

    private nonisolated static func nameCandidates(from text: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:!?()[]{}\"'„“”«»…/\\"))
        func clean(_ raw: String) -> String {
            var part = raw
            while let first = part.first, ".-_*•–—".contains(first) { part.removeFirst() }
            while let last = part.last, ".-_*•–—".contains(last) { part.removeLast() }
            return part
        }
        var out: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            let part = clean(raw)
            guard !part.isEmpty else { return }
            let letters = part.filter(\.isLetter).count
            let file = part.contains(".") && letters >= 1
            guard file || letters >= 4 else { return }
            let key = part.lowercased()
            guard !commonWords.contains(key), !goneWords.contains(key) else { return }
            guard seen.insert(key).inserted else { return }
            out.append(part)
        }
        for raw in text.components(separatedBy: separators) {
            let part = clean(raw)
            add(part)
            if let dot = part.lastIndex(of: "."), dot > part.startIndex, part.index(after: dot) < part.endIndex {
                add(String(part[..<dot]))
            }
        }
        return out
    }

    private nonisolated static func markName(_ name: String, matches candidate: String) -> Bool {
        let mark = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mark.isEmpty else { return false }
        let candidate = candidate.lowercased()
        if mark == candidate { return true }
        func words(_ text: String) -> [String] {
            text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let markWords = words(mark)
        let candWords = words(candidate)
        guard !candWords.isEmpty else { return false }
        if candWords.count == 1 { return markWords.contains(candWords[0]) }
        guard markWords.count >= candWords.count else { return false }
        for start in 0...(markWords.count - candWords.count) {
            if Array(markWords[start..<(start + candWords.count)]) == candWords { return true }
        }
        return false
    }

    /// The numbered marks on the newest picture's list.
    private nonisolated static func marks(in list: String) -> [(number: Int, name: String)] {
        var entries: [(number: Int, name: String)] = []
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
                    for suffix in [" (empty)", " (on)", " (off)"] where name.hasSuffix(suffix) {
                        name = String(name.dropLast(suffix.count))
                    }
                    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    while let first = name.first, "•·-–—:".contains(first) {
                        name.removeFirst()
                        name = name.trimmingCharacters(in: .whitespaces)
                    }
                    entries.append((number, name))
                } else if offset > 0, !entries.isEmpty {
                    entries[entries.count - 1].name += ", " + trimmed
                }
            }
        }
        return entries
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
        // Earlier mark lists would point into the wrong picture on a replay.
        let split = reply.text.range(of: AgentEyes.notice)?.lowerBound ?? reply.text.endIndex
        let rawOutcome = reply.text[..<split].trimmingCharacters(in: .whitespacesAndNewlines)
        let outcome = AgentOwner.adviceIfNeeded(rawOutcome)
        let tail = String(reply.text[split...])
        let advisedText = outcome == rawOutcome ? reply.text : (tail.isEmpty ? outcome : outcome + " " + tail)
        var closeUpOf = "the front window"
        if case .act = request { closeUpOf = "the place you just used" }
        latest = reply.jpeg.map {
            Picture(id: call.id, jpeg: $0, closeUp: reply.closeUp, closeUpOf: closeUpOf, list: String(reply.text[split...]), outcome: outcome)
        }

        var extra = pendingNote
        pendingNote = ""
        var worked: [AgentDo]?
        var flush = reply.over
        if case .act(let step) = request, !reply.over {
            let actions = [step.act] + step.then
            // Only the app's answer counts. A mark on the screen could say the same words.
            let declined = call.stage == .asking && outcome.localizedCaseInsensitiveContains("the owner said no")
            let refused = declined || (reply.stuck && reply.text.hasSuffix("Do not try this another way. Tell the owner."))
            let saidNotSeen = outcome.uppercased().contains("NOT SEEN")
            let stuck = !refused && (reply.stuck || saidNotSeen)
            let blockedNow: Blocked? = refused ? nil : saidNotSeen ? .notSeen : (stuck ? .nothingChanged : nil)
            lastWorked = !refused && !stuck
            worked = lastWorked ? actions : nil
            let typed = actions.contains { action in
                if case .type = action { return true }
                return false
            }
            lastTyped = typed ? worked : nil
            stuckCount = stuck ? (actions == lastStuck ? stuckCount + 1 : 1) : 0
            lastStuck = stuck ? actions : nil
            // A step the owner refused is not done, whatever comes next.
            if refused, let i = job?.todo.firstIndex(where: { $0.state == .working }) { job?.todo[i].state = .left }
            let index = pointIndex(step, todo: job?.todo ?? [])
            if refused {
                lastStepPoint = nil
                lastActions = nil
            }
            lastEndedBlocked = blockedNow
            if let blockedNow { blockedPoints[index] = blockedNow } else { blockedPoints[index] = nil }
            if lastWorked, blockedNow == nil, actions.contains(where: Self.changesPage) {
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
                if count >= 3, count < 6 { extra += "\n" + Self.threeTries }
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
            let list = Self.listLine(job?.todo ?? [])
            if !list.isEmpty { extra += "\n" + list }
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
        }
        if !text.isEmpty { lines.append(text) }
        if show, let screen = latest, screen.closeUp != nil { lines.append(Self.closeUpLine(screen.closeUpOf)) }
        let message = lines.joined(separator: "\n")
        for call in open {
            call.open = false
            let parts = [lead[call.id], message].compactMap { $0 }.filter { !$0.isEmpty }
            send(call.id, call.name, parts.joined(separator: "\n"), when, show ? latest?.jpeg : nil, show ? latest?.closeUp : nil)
        }
    }

    private static func closeUpLine(_ what: String) -> String {
        "Picture 1 is the whole screen with numbers. Picture 2 is a close-up of \(what), without numbers: read small text, fields and ticks there."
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
        job = nil
        active = nil
        queue = []
        results = []
        latest = nil
        actsSinceWords = 0
        lastStuck = nil
        lastTyped = nil
        lastWorked = false
        stuckCount = 0
        warnedStuck = false
        warnedChecks = false
        warnedGoneNames = []
        goneWarnings = 0
        pointStuck = [:]
        lockedPoints = []
        blockedPoints = [:]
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
        guard let first = actions.first else { return "click the field first, use the keyboard, or open the menu" }
        switch first {
        case .type:
            return "click into the field first, then type again"
        case .scroll:
            return "use the keyboard, drag the scroll bar, or open the menu"
        case .click, .hover, .slide, .drag, .press:
            return "click the field first, use the keyboard, or open the menu"
        default:
            return "click the field first, use the keyboard, or open the menu"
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

    // MARK: The owner's turn

    /// The owner used the mouse or keyboard on the PC while it was their turn.
    func ownerHand() {
        guard ownerTurn else { return }
        ownerLastHand = ContinuousClock.now
    }

    private func startOwnerTurn() {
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

        // Save the closest matches first, and use each old point at most once.
        func match(_ same: (Int, Int) -> Bool) {
            for i in texts.indices where !matched.contains(i) {
                guard let j = available.firstIndex(where: { same(i, $0) }) else { continue }
                let index = available.remove(at: j)
                points[i].state = old[index].state
                tries[i] = pointStuck[index]
                if let reason = blockedPoints[index] { blocked[i] = reason }
                if pageChangedPoints.contains(index) { proven.insert(i) }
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
    private static let oldPictureLine = "Not finished: you called finish from an older picture than the newest one. This is what happened:"
    private static let threeTries = "Three tries for this point came to nothing. Do it in a completely different way: open the program or folder by name, use the direct command for files, or use the keyboard."
    private static let stopTrying = "Stop trying. Tell the owner in one short sentence what does not work and ask how to go on."
    private static let noNewWords = "Not done: the owner has not asked for anything new."
    private static let callPlanFirst = "For a new wish, call plan first. It gives you the picture and the list."
    private static let prevFailed = "Not done: the step before it did not work. Look at the newest picture."
    private static let triedTwice = "Not done: this did not work twice. Look at the picture and do it another way."
    private static let tooManySteps = "Not done: that is a lot of steps. Finish, and tell the owner how far you got."
    private static let typedAlready = "Not typed again: exactly this was typed in the step before, and it went through. Look at the picture. Call it once more only if it must be there twice."
    private static let lastDidNothing = "Not finished: the last step changed nothing on the screen. Look at the picture: is all of it really done? Go on, or finish again if it is."
    private static let lastNotSeen = "Not finished: the last step did not show the typed text on the screen. Look at the picture: is all of it really done? Go on, or finish again if it is."
    private static let closed = "The job is closed. For a new wish, call plan first."
    private static let closedTell = "The job is closed. Tell the owner in one short sentence. For a new wish, call plan first."
    private static let stoppedLine = "The owner stopped it. Wait for them."
    private static let cutLine = "While the owner spoke, this is what happened. Do not repeat what already worked."
    private static let alreadyDone = "I did not repeat that step. It already worked."
    private static let newNumbers = "Those numbers may have changed. Check the new picture and list. If needed, call act for that step again with the new numbers."
    private static let idleSay = "I stopped, since nothing more happened."
}
