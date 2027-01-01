import AppKit
import ImageIO
import os
import VegaKit

/// Where a picture shows the conversation, with no connection and no microphone.
struct TalkPretend {
    var state: Conversation.State = .listening
    var heard = ""
    var said = ""
    var muted = false
    var speaking = false
}

@MainActor @Observable
final class Model {
    enum Mode: String, CaseIterable { case pc = "Do it", show = "Show me", ask = "Ask" }
    /// Who holds the keyboard: this bar, the PC with a bar that can still be clicked,
    /// or whoever has it now with a bar that takes it when it is clicked.
    enum Seat { case bar, shared, free }
    enum Phase: Equatable {
        case idle
        case working(String)
        case approve(String, why: String)
        case question(String)
        case answer(String, good: Bool)
        case quick(QuickAnswer)
        case missing(String)
    }
    struct Line: Identifiable { let id = UUID(); let text: String; var refused = false }

    private static let notReady = "Add a service and its key first. Then I can use your PC."
    private static let stopped = "Stopped. Your PC is yours again."

    private(set) var phase = Phase.idle
    private(set) var steps: [Line] = []
    private(set) var tokens = 0
    /// Where the eyes look, -1 to 1 both ways.
    private(set) var gaze = CGPoint.zero
    var mode = Mode.pc { didSet { if mode == .ask { talkOffer = false } } }
    /// The mode the current run started in, so switching the picker mid-run changes nothing.
    private(set) var runMode = Mode.pc
    var text = "" {
        didSet {
            guard !pretending, text != oldValue else { return }
            // The person is typing: whatever Vega was reading aloud stops at once.
            hush()
            if oldValue.isEmpty, !text.isEmpty { warm() }
        }
    }
    var showSteps = false

    /// How a task works comes from the supply's settings, never from switches of its own.
    var everyStep: Bool { _ = settingsRevision; return supply.settings.everyStep }
    /// Short notes in words of how a task went, on this Mac only: a hint for the next time.
    var remembers: Bool { _ = settingsRevision; return supply.settings.remembers }
    /// Where the notes on this Mac are kept.
    nonisolated static let notesFile = URL.applicationSupportDirectory.appending(path: "Antcloud/vega-notes.json")
    @ObservationIgnored private let notes: Notes
    /// Forgets the notes and the routines the owner taught. Throws when a file cannot be removed.
    func forget() throws {
        var failure: (any Error)?
        do { try notes.forget() } catch { failure = error }
        do { try supply.routines.forget() } catch { failure = failure ?? error }
        // The routines file belongs to the routines; a blank copy left behind goes too.
        if FileManager.default.fileExists(atPath: supply.routinesFile.path) {
            do { try FileManager.default.removeItem(at: supply.routinesFile) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
    /// What happened in this session, kept in memory for every job while the app runs.
    @ObservationIgnored private let story = Story()
    /// Lets go of what Vega remembers of this session. Not while a job runs on it.
    func forgetSession() {
        guard !busy else { return }
        lastResult = nil
        talk = []
        Task { await story.clear() }
    }

    @ObservationIgnored private let supply: Supply
    /// Bumped by settingsChanged, so the bar notices new names and the talk button.
    private(set) var settingsRevision = 0
    var brainName: String { _ = settingsRevision; return supply.brainName }
    var hasLive: Bool { _ = settingsRevision; return supply.hasLive }
    var liveCompany: String { _ = settingsRevision; return supply.liveCompany }
    /// What the first-time card says before the microphone may open for a live conversation.
    var talkCardText: String {
        let company = liveCompany
        let hears = company == "OpenAI"
            ? "While we talk, OpenAI hears what your microphone hears."
            : "While we talk, Google hears what your microphone hears, and on its free plan it may use it to improve its products."
        let works: String
        if company == "OpenAI", !brainName.isEmpty {
            // OpenAI's voice has no hands of its own: it always hands the work on the PC over.
            works = "\(brainName) does the work on your PC."
        } else if supply.settings.agent == .both, !brainName.isEmpty {
            works = "I do the quick things on your PC myself, and \(brainName) does the long, hard jobs."
        } else if company == "OpenAI" {
            works = "Nothing can be done on your PC yet. Choose a main model in Antcloud, Settings, Vega."
        } else {
            works = "I do the work on your PC myself."
        }
        return hears + " " + works
    }

    @ObservationIgnored var openSettings: () -> Void = {}
    /// The app's own knowledge, answered without a model. nil: not something it knows.
    @ObservationIgnored var quickAnswer: (String) async -> QuickAnswer? = { _ in nil }
    /// A button of the newest quick answer, by its place in the list.
    @ObservationIgnored var pressQuick: (Int) -> Void = { _ in }

    private var run: Task<Void, Never>?
    private var approval: CheckedContinuation<Bool, Never>?
    /// The job came from the live voice: only then may a spoken yes replace the click.
    @ObservationIgnored private var byVoice = false
    /// The question is being asked aloud too.
    private(set) var aloud = false
    /// What this job's spoken yes still covers.
    @ObservationIgnored private var trust = SpokenTrust()
    /// The last no was said, not clicked.
    @ObservationIgnored private var noIsSpoken = false
    /// What the last spoken question came to, when the owner refused only the way.
    @ObservationIgnored private var lastSpokenReply: ApprovalReply = .no
    private var reply: CheckedContinuation<String?, Never>?
    var talk: [(asked: String, said: String)] = []
    /// The one use of the PC of the running task, from its first look to letting go.
    @ObservationIgnored private var turn: StreamTurn?
    /// A look the live voice asked for on a turn of its own, until it has let go of the PC.
    @ObservationIgnored private var lookTask: Task<String, Never>?
    /// A look of the watcher that has the PC for a moment.
    @ObservationIgnored private var watchTask: Task<[String]?, Never>?
    @ObservationIgnored private var watchTry = 0
    /// The one watcher on the PC's screen, made at its first use.
    @ObservationIgnored var watcher: (any WatchLoop)?
    /// For tests: the words the watcher reads, instead of a turn on the stream.
    @ObservationIgnored var watchRead: (@MainActor () async -> [String]?)?
    /// Something on the PC's screen the owner wants to be told about, while it is watched.
    private(set) var watching: WatchWish?
    /// The last words of a watch that ended, shown quietly in the bar when no talk is open.
    private(set) var watchLine: String?
    /// Tells the owner with a notification of the app, when no talk is open.
    @ObservationIgnored var notify: @MainActor (String, String) async -> Void = { _, _ in }
    @ObservationIgnored private var streamObserver: NSObjectProtocol?
    /// The live voice's own box, while Agent.on and the live service is Gemini.
    @ObservationIgnored private var agentApp: AgentApp?
    @ObservationIgnored private var agentGate: AgentGate?
    @ObservationIgnored private var agentHand: AgentHand?
    /// The newest view of the live voice's box, to keep pictures back while a password field is open.
    @ObservationIgnored private var lastAgentView: AgentView?
    /// A small grey copy of the newest picture the voice got, to skip a clean one when nothing changed.
    @ObservationIgnored private var lastShown: (grey: [UInt8], jpeg: Data)?
    /// A short look for a clean picture while no job runs. A job waits for its end: the stream takes one at a time.
    @ObservationIgnored private var cleanLook: Task<CGImage?, Never>?
    /// The held connection for small grey peeks of the live watcher while no job has a turn open.
    @ObservationIgnored private var peeker: PeekLine?
    @ObservationIgnored private var peekerClosing: Task<Void, Never>?
    /// A full live look on a short turn of its own, while no job has a turn open.
    @ObservationIgnored private var liveWatchLookTask: Task<LiveLook?, Never>?
    /// Wakes the act "wait" that runs now, when the screen changed and stood still.
    @ObservationIgnored private var agentWaitWaker: AgentOnce<Void>?
    /// Web results with orders for an assistant, so each live job's Guard knows them as Pilot's does.
    @ObservationIgnored private var webOrderTexts: [String] = []
    @ObservationIgnored private var agentNotes: [(at: Date, kind: String)] = []
    @ObservationIgnored private var agentStartedAt = Date.now
    /// The to-do list of the live voice's job: shown while it runs and with its answer after.
    private(set) var todo: [AgentJob.Point] = []
    /// The live voice's own job is running.
    private(set) var agentRunning = false
    /// The to-do list shows now.
    var todoShown: Bool { !todo.isEmpty && (agentRunning || showSteps) }
    @ObservationIgnored private let pointer = Pointer()
    /// Her animated pointer and keyboard over the stream, shown only while a job works.
    @ObservationIgnored private let hands = Hands.shared
    @ObservationIgnored private let ears = Ears()
    @ObservationIgnored private let diary = Diary()
    @ObservationIgnored private let voice = Voice()
    @ObservationIgnored private let speaker: Speaker
    /// The live conversation, while one is on. Ended it is nil again.
    private(set) var talkLine: Conversation?
    /// The microphone sends silence while muted; the pieces still go out.
    private(set) var muted = false
    /// The mute shortcut is registered right now; the button's help names the key only then.
    var muteShortcut = false
    /// Vega's own voice in a live conversation is playing.
    private(set) var speaking = false
    /// The first-time card: nothing opens until the person has said yes here.
    private(set) var talkOffer = false
    @ObservationIgnored private var talkRun: Task<Void, Never>?
    @ObservationIgnored private var talkGate: TalkGate?
    @ObservationIgnored private(set) var pretendLine: PretendLine?
    private(set) var listening = false
    /// A speech service is turning the recording into words.
    private(set) var writing = false
    /// One id per dictation, so an ended one cannot submit after Escape or a new one.
    private var listenID = 0
    /// A start that was still getting ready must not open the microphone after Done or Escape.
    private var listenStopped = false
    /// The last dictation was recorded for a speech service, not by this Mac.
    @ObservationIgnored private var serviceEars = false
    @ObservationIgnored private var dictationVoice: ServiceVoice?
    /// What has been understood so far.
    private(set) var heardWords = ""
    /// The person says a step of "Show me" is done.
    @ObservationIgnored private let nudge = Nudge()
    /// Said while a task runs. The next step takes it into account.
    @ObservationIgnored private var news: [String] = []
    /// When the running job started, its task text and what the owner added meanwhile, for task_status.
    @ObservationIgnored private var jobStarted = ContinuousClock.now
    @ObservationIgnored private var jobTask = ""
    @ObservationIgnored private var additions: [String] = []
    /// How the last job ended in this session, for task_status when nothing runs.
    @ObservationIgnored private var lastResult: String?
    /// The bar has the keyboard (bar) or only stays clickable (shared).
    @ObservationIgnored var onSeat: (Seat) -> Void = { _ in }
    /// The person wants the bar out of the way.
    @ObservationIgnored var onHide: () -> Void = {}

    /// When the question before a risky step appeared.
    @ObservationIgnored private var asked = ContinuousClock.now

    var busy: Bool { run != nil }
    /// The running task waits for the person's yes or answer.
    var waits: Bool { approval != nil || reply != nil }
    /// The run's task, for quitting to wait for its end.
    var runTask: Task<Void, Never>? { run }

    @ObservationIgnored private var pretending = false

    init(supply: Supply, notesFile: URL = Model.notesFile, speaker: Speaker = Speaker()) {
        self.supply = supply
        self.notes = Notes(file: notesFile)
        self.speaker = speaker
        speaker.onTrouble = { [weak self] why in
            guard let self else { return }
            // A voice that fails never stops the work; the steps say what happened.
            self.steps.append(Line(text: why, refused: true))
        }
        voice.onSpeaking = { [weak self] on in
            guard let self else { return }
            self.speaking = on
            if !on { self.talkLine?.voicePlayed() }
        }
        voice.onTrouble = { [weak self] why in self?.voiceLost(why) }
        // The stream window closed: a watch can no longer see the PC. The second display has the
        // same bundle id; only the main stream ending ends a watch.
        streamObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let gone = app?.bundleIdentifier
            let pid = app?.processIdentifier ?? 0
            Task { @MainActor [weak self] in
                guard gone == OpenStream.bundle else { return }
                if let main = StreamProcess.mainStream() {
                    // Another stream process still runs: the one that ended was the second display.
                    guard main.processIdentifier == pid else { return }
                } else if StreamProcess.wasSecondDisplay(pid: pid) {
                    return
                }
                self?.streamEnded()
            }
        }
    }

    isolated deinit {
        if let streamObserver { NSWorkspace.shared.notificationCenter.removeObserver(streamObserver) }
    }

    // MARK: The live voice's own box

    /// The four calls the live voice's box makes. Only built when Agent.on and the live service is Gemini.
    private func makeAgentApp() -> AgentApp {
        AgentApp(
            begin: { [weak self] job in
                guard let self else { return AgentReply(text: "Not done: I can't do that right now.", over: true) }
                return await self.agentBegin(job)
            },
            change: { [weak self] job in
                guard let self else { return AgentReply(text: "Not done: I can't do that right now.", over: true) }
                return await self.agentChange(job)
            },
            act: { [weak self] step, job in
                guard let self else { return AgentReply(text: "Not done: I can't do that right now.", over: true) }
                return await self.agentAct(step, job: job)
            },
            finish: { [weak self] say, done, job in
                await self?.agentFinish(say: say, done: done, job: job)
            },
            ownerInput: { [weak self] in self?.agentHand?.ownerInput() },
            look: { [weak self] in
                guard let self else { return nil }
                return await self.agentQuietLook()
            },
            clean: { [weak self] reason in
                guard let self else { return nil }
                return await self.cleanPicture(reason)
            },
            web: { [weak self] in await self?.supply.web() },
            notes: notes,
            remembers: { [weak self] in self?.remembers ?? false },
            checksDone: true
        )
    }

    /// One quiet look while it is the owner's turn: no input, and no picture for the voice.
    private func agentQuietLook() async -> AgentView? {
        guard let gate = agentGate, !gate.isOver, let hand = agentHand else { return nil }
        do {
            // A look to check stale numbers is the newest view for the hand too.
            if talkLine?.desk?.ownerTurn == true { return try await hand.quietLook() }
            return try await hand.look()
        } catch {
            if let pilot = error as? PilotError, case .noStream = pilot {
                gate.close(.failed(say: PilotError.noStream.localizedDescription))
                talkLine?.deskStopped(PilotError.noStream.localizedDescription)
            }
            return nil
        }
    }

    /// A clean picture of the PC's screen now for the live voice: the stream's picture, without numbers,
    /// no OCR and no helper. nil when none may go out (not shown, muted, a secret field, nothing changed).
    private func cleanPicture(_ reason: AgentCleanReason) async -> Data? {
        guard talkLine?.state == .listening, !muted, OpenStream.running, OpenStream.area() != nil else { return nil }
        guard talkLine?.ownerTurn != true else { return nil }
        if let view = lastAgentView, view.hasSecretField { return nil }
        if reason != .speech { lastShown = nil }
        let image: CGImage?
        if let turn {
            image = try? await turn.pc.look()
        } else {
            // The live watcher's short looks use the stream too: let them finish and let go first.
            while true {
                if let live = liveWatchLookTask { _ = await live.value; continue }
                if peeker != nil { await closePeeker(); continue }
                break
            }
            guard !busy, lookTask == nil, watchTask == nil, cleanLook == nil else { return nil }
            let look = Task { @MainActor in
                guard let made = try? await StreamTurn.begin(hand: {}) else { return nil as CGImage? }
                let seen = try? await made.pc.look()
                await made.end()
                return seen
            }
            cleanLook = look
            image = await look.value
            cleanLook = nil
        }
        guard let image, !Task.isCancelled else { return nil }
        let shown = AgentClean.fingerprint(image)
        if let lastShown, talkLine?.lastReceivedPicture == lastShown.jpeg, AgentClean.same(lastShown.grey, shown) { return nil }
        guard let jpeg = AgentClean.picture(image) else { return nil }
        lastShown = (shown, jpeg)
        return jpeg
    }

    /// The voice gets this view as a numbered picture.
    private func gotView(_ view: AgentView) {
        lastAgentView = view
        lastShown = view.fingerprint.map { ($0, view.jpeg) }
    }

    // MARK: Live watching of the stream

    /// Small grey peeks and full looks for the live watcher.
    private func makeLiveSources() -> LiveSources {
        return LiveSources(
            peek: { [weak self] in await self?.liveWatchPeek() },
            look: { [weak self] in await self?.liveWatchLook() },
            visible: { OpenStream.running && OpenStream.area() != nil },
            wakeWait: { [weak self] in self?.wakeAgentWait() },
            shown: { [weak self] in self?.lastAgentView?.liveGrey }
        )
    }

    /// One small grey peek of the newest stream picture, without reading any text.
    private func liveWatchPeek() async -> LiveWatchCore.Sample? {
        guard talkLine?.state == .listening, !muted, OpenStream.running, OpenStream.area() != nil else { return nil }
        guard talkLine?.ownerTurn != true else { return nil }
        // A job has a turn open on the stream: its picture is the newest.
        if let turn {
            guard let image = try? await turn.pc.look(), let grey = LiveWatchCore.grey(of: image) else { return nil }
            return LiveWatchCore.Sample(grey: grey)
        }
        guard !busy, agentGate == nil, lookTask == nil, watchTask == nil, cleanLook == nil, liveWatchLookTask == nil,
              let app = OpenStream.app else { return nil }
        let line = peeker ?? PeekLine()
        peeker = line
        return await line.peek(pid: app.processIdentifier)
    }

    /// One full look of the screen for the live watcher: the numbered picture and its list.
    private func liveWatchLook() async -> LiveLook? {
        guard talkLine?.state == .listening, !muted, OpenStream.running, OpenStream.area() != nil else { return nil }
        guard talkLine?.ownerTurn != true else { return nil }
        // A job of the live voice runs: look through its hand, so the numbers she uses stay those of the newest view.
        if let hand = agentHand, let gate = agentGate, !gate.isOver {
            guard talkLine?.desk?.liveBusy != true else { return nil }
            guard let view = try? await hand.look() else { return nil }
            gotView(view)
            return view.hasSecretField ? nil : Self.liveLook(of: view)
        }
        guard !busy, agentGate == nil, lookTask == nil, watchTask == nil, cleanLook == nil, liveWatchLookTask == nil else { return nil }
        let talk = talkLine
        let task = Task { @MainActor [weak self] in
            guard let self else { return nil as LiveLook? }
            // Cleared here and not by the caller: whoever waits for this look must find it gone when it is over.
            defer { self.liveWatchLookTask = nil }
            await self.closePeeker()
            guard !Task.isCancelled, let made = try? await StreamTurn.begin(hand: {}) else { return nil }
            let view = try? await AgentEyes.look(made.pc, self.helper, ownerWords: self.guardOwnerWords())
            await made.end()
            // A look of a talk that is over tells the next one nothing.
            guard !Task.isCancelled, self.talkLine === talk, let view else { return nil }
            self.gotView(view)
            return view.hasSecretField ? nil : Self.liveLook(of: view)
        }
        liveWatchLookTask = task
        return await task.value
    }

    private nonisolated static func liveLook(of view: AgentView) -> LiveLook {
        LiveLook(
            jpeg: view.jpeg,
            list: AgentEyes.list(view),
            dialog: AgentPopup.sort(view) != nil,
            window: view.window ?? "",
            words: view.sight.words.map(\.text),
            secret: view.hasSecretField
        )
    }

    /// Lets the held stream connection of the live watcher go, so a turn of its own can begin.
    private func closePeeker() async {
        if let old = peeker {
            peeker = nil
            let before = peekerClosing
            peekerClosing = Task { await before?.value; await old.finish() }
        }
        // Everyone waits until the stream is really free, also when someone else began to close it.
        await peekerClosing?.value
    }

    /// A watch wish may be met by the words a live look just read: tell the owner at once instead of at the next turn.
    func watchFromLive(_ words: [String]) -> Bool {
        guard let wish = watching, let watcher, WatchWords.meets(wish, words: words) else { return false }
        _ = watcher.stop()
        watchTold(wish, .happened)
        return true
    }

    /// Something changed on the screen during an act "wait": answer that wait now instead of after its seconds.
    private func wakeAgentWait() {
        agentWaitWaker?.offer(())
    }

    /// What the owner said for this job, as their microphone gave it. Never the voice model's text.
    private func guardOwnerWords() -> String {
        talkLine?.requestWords ?? ""
    }

    /// Takes the PC for a new job of the live voice and looks at it.
    func agentBegin(_ job: AgentJob) async -> AgentReply {
        // The job before may still be letting go of the PC.
        if let gate = agentGate, gate.isOver, let last = run {
            await last.value
            guard talkLine != nil else { return AgentReply(text: AgentRun.stoppedByOwner, over: true) }
        }
        if let refuse = AgentRun.refusal(ask: mode == .ask, closing: closing, busy: busy, show: mode == .show, everyStep: everyStep, stream: OpenStream.running, handOver: handsOverNow) {
            return AgentReply(text: refuse, over: true)
        }
        runMode = mode
        text = ""
        steps = []
        todo = job.todo
        tokens = 0
        why = nil
        silent = false
        news = []
        lookOnly = false
        jobStarted = .now
        byVoice = true
        quickActs = []
        trust = SpokenTrust()
        jobTask = job.wish
        additions = []
        phase = .working("Working on your PC")
        hands.beginJob()
        agentNotes = []
        agentStartedAt = .now
        agentRunning = true
        TalkLog.note("LIST   ", AgentRun.listNote(job))
        let gate = AgentGate()
        agentGate = gate
        let ready: AgentOnce<AgentOpening> = gate.once(of: AgentOpening.self)
        run = Task { [weak self] in
            guard let self else { return }
            self.onSeat(.shared)
            var turn: StreamTurn?
            do {
                let made = try await self.beginTurn { [weak self] in self?.tookHand() }
                turn = made
                self.turn = made
                self.hands.follow(made.pc.handSigns)
                try Task.checkCancellation()
                // Asked again for every job: the PC may have started, or been paired, since the last one.
                let helper = await self.readyHelper()
                try Task.checkCancellation()
                self.talkLine?.setHelper(helper)
                let hand = AgentHand(pc: made.pc, helper: helper, on: { [weak self] line in
                    await self?.agentLine(line)
                }, approve: { [weak self] step, why in
                    await self?.approve(step, why) ?? false
                }, ownerWords: { [weak self] in
                    await self?.guardOwnerWords() ?? ""
                }, teacher: TeachNotes(onTeaching: { [weak self] teaching in
                    self?.turn?.heedsHand = !teaching
                }), answer: { [weak self] step, why in
                    await self?.approveAnswer(step, why) ?? .no
                })
                self.agentHand = hand
                for text in self.webOrderTexts { await hand.rememberWebOrders(text) }
                ready.offer(.hand(hand))
            } catch {
                if error is CancellationError {
                    let say = self.why ?? Self.stopped
                    gate.close(.stopped(say: say, told: AgentRun.stopTold(because: self.why, closing: self.closing)))
                } else {
                    let why = error.localizedDescription
                    gate.close(.failed(say: QuickRun.streamGone(error, running: OpenStream.running) ? why : AgentRun.notDone(why)))
                }
                ready.offer(.failed(error))
            }
            let end = await gate.waitEnd()
            // Let go of the PC before the run counts as over: quitting waits for this.
            self.turn = nil
            await turn?.end()
            await self.endAgent(end)
            self.agentHand = nil
            self.lastAgentView = nil
            self.agentGate = nil
            self.agentRunning = false
            self.run = nil
            self.endChain()
        }
        let opening = await ready.wait()
        guard case .hand(let hand) = opening else { return AgentRun.overReply(for: gate.end) }
        return await agentLook(hand: hand, gate: gate)
    }

    /// Shows a changed to-do list and looks again.
    func agentChange(_ job: AgentJob) async -> AgentReply {
        guard let gate = agentGate, !gate.isOver else { return AgentRun.overReply(for: agentGate?.end) }
        todo = job.todo
        TalkLog.note("LIST   ", AgentRun.listNote(job))
        guard let hand = agentHand else { return AgentRun.overReply(for: gate.end) }
        return await agentLook(hand: hand, gate: gate)
    }

    /// One look for the voice, answered over when the job ends meanwhile.
    private func agentLook(hand: AgentHand, gate: AgentGate) async -> AgentReply {
        let call: AgentOnce<AgentReply> = gate.once(of: AgentReply.self)
        let work = Task { @MainActor [weak self] in
            do {
                let view = try await hand.look()
                self?.gotView(view)
                let reply = AgentRun.screenReply(jpeg: view.jpeg, list: AgentEyes.list(view), closeUp: view.closeUp)
                call.offer(reply)
            } catch {
                if let pilot = error as? PilotError, case .noStream = pilot {
                    call.offer(AgentRun.noStreamReply())
                    gate.close(.failed(say: PilotError.noStream.localizedDescription))
                } else if !Task.isCancelled, !gate.isOver {
                    call.offer(AgentRun.lookFailed(error.localizedDescription))
                }
            }
        }
        guard let reply = await call.wait() else {
            work.cancel()
            return AgentRun.overReply(for: gate.end)
        }
        return reply
    }

    /// Waking a wait cancels the whole step, including anything that follows it.
    nonisolated static func canWakeWait(_ step: AgentStep) -> Bool {
        if case .wait = step.act { return step.then.isEmpty }
        return false
    }

    /// One step of the live voice's job, answered with the screen after it.
    func agentAct(_ step: AgentStep, job: AgentJob) async -> AgentReply {
        guard let gate = agentGate, !gate.isOver else { return AgentRun.overReply(for: agentGate?.end) }
        todo = job.todo
        guard let hand = agentHand else { return AgentRun.overReply(for: gate.end) }
        agentNotes.append((at: .now, kind: AgentRun.kind(of: step.act)))
        let call: AgentOnce<AgentReply> = gate.once(of: AgentReply.self)
        let wait = Self.canWakeWait(step)
        let race = WaitRace()
        let signal = AgentOnce<Void>()
        if wait { agentWaitWaker = signal }
        let work = Task { @MainActor [weak self] in
            defer {
                signal.close()
                if self?.agentWaitWaker === signal { self?.agentWaitWaker = nil }
            }
            do {
                let result = try await hand.perform(step)
                if result.end == .did || result.changed { self?.trust.carriedOut() }
                guard race.claimStep() else { return }
                if let view = result.view {
                    self?.gotView(view)
                }
                let list = result.view.map { AgentEyes.list($0) } ?? ""
                let reply = AgentRun.actReply(say: result.say, list: list, jpeg: result.view?.jpeg, end: result.end, changed: result.changed, act: step.act, then: step.then, closeUp: result.view?.closeUp, actionChanges: result.changes)
                if TalkLog.on, let view = result.view, let image = AgentRun.image(of: view.jpeg) {
                    TalkLog.picture(image, AgentRun.stepWords(step), closeUp: view.closeUp)
                }
                call.offer(reply)
            } catch {
                if error is CancellationError || Task.isCancelled { return }
                guard race.claimStep() else { return }
                if let pilot = error as? PilotError, case .noStream = pilot {
                    call.offer(AgentRun.noStreamReply())
                    gate.close(.failed(say: PilotError.noStream.localizedDescription))
                } else if !gate.isOver {
                    let fresh = try? await hand.look()
                    if let fresh {
                        self?.gotView(fresh)
                    }
                    let list = fresh.map { AgentEyes.list($0) } ?? ""
                    let reply = AgentRun.errorReply(why: error.localizedDescription, list: list, jpeg: fresh?.jpeg, closeUp: fresh?.closeUp)
                    if TalkLog.on, let view = fresh, let image = AgentRun.image(of: view.jpeg) {
                        TalkLog.picture(image, AgentRun.stepWords(step), closeUp: view.closeUp)
                    }
                    call.offer(reply)
                }
            }
        }
        if wait {
            // Something changed and stood still while she waits: the wait is answered now, with a fresh look.
            Task { @MainActor [weak self] in
                guard await signal.wait() != nil, race.claimEarly() else { return }
                work.cancel()
                await work.value
                guard let self, self.agentGate === gate, !gate.isOver else { return }
                let fresh = try? await hand.look()
                if let fresh {
                    self.gotView(fresh)
                    let reply = AgentRun.actReply(say: Self.liveWaitSay, list: AgentEyes.list(fresh), jpeg: fresh.jpeg, end: .did, changed: true, act: step.act, then: step.then, closeUp: fresh.closeUp)
                    if TalkLog.on, let image = AgentRun.image(of: fresh.jpeg) {
                        TalkLog.picture(image, AgentRun.stepWords(step), closeUp: fresh.closeUp)
                    }
                    call.offer(reply)
                } else {
                    call.offer(AgentRun.actReply(say: Self.liveWaitSay, list: "", jpeg: nil, end: .did, changed: false, act: step.act, then: step.then))
                }
            }
        }
        guard let reply = await call.wait() else {
            work.cancel()
            return AgentRun.overReply(for: gate.end)
        }
        return reply
    }

    private static let liveWaitSay = "Something changed on the screen."

    /// The voice finished the job. It tells the owner itself, so nothing goes back to it.
    func agentFinish(say: String, done: Bool, job: AgentJob) async {
        todo = job.todo
        guard let gate = agentGate, !gate.isOver, let task = run else { return }
        gate.close(.finished(say: AgentRun.finishSay(say, done: done), done: done))
        await task.value
    }

    /// One line for the bar before each step. Kept short, also when a step has more than one act.
    private func agentLine(_ line: String) async {
        guard busy, agentGate?.isOver == false else { return }
        let clean = AgentRun.shortLine(line)
        guard !clean.isEmpty else { return }
        steps.append(Line(text: clean))
        if case .working = phase { phase = .working(clean) }
    }

    /// What the bar and the diary show once the job's turn is let go.
    private func endAgent(_ end: AgentEnd) async {
        switch end {
        case .finished(let say, let done):
            if Task.isCancelled || silent || closing {
                writeAgentDiary(outcome: "stopped")
                finish(why ?? Self.stopped, good: true, outcome: "stopped", own: true)
            } else {
                writeAgentDiary(outcome: done ? "done" : "failed")
                finish(say, good: done, outcome: done ? "done" : "failed", own: true)
                if done { await story.happened(AgentRun.remembered(wish: jobTask, say: say)) }
            }
        case .stopped(let say, _):
            writeAgentDiary(outcome: "stopped")
            finish(say, good: true, outcome: "stopped", own: true)
        case .failed(let say):
            writeAgentDiary(outcome: "failed")
            finish(say, good: false, outcome: "failed", own: true)
        }
    }

    /// The times log of a job of the live voice: kinds of steps and the end only, never the words.
    private func writeAgentDiary(outcome: String) {
        let block = Data(QuickRun.diaryBlock(started: agentStartedAt, steps: agentNotes, outcome: outcome, closed: .now).utf8)
        agentNotes = []
        let file = Diary.file, manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let kept = ((try? Data(contentsOf: file)) ?? Data()).suffix(200_000)
        try? (kept + block).write(to: file, options: .atomic)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: The helper on the PC

    enum Link { case none, offered, asking }
    /// Whether to offer the helper. It is optional: without it everything goes by mouse and keyboard.
    private(set) var link = Link.none
    @ObservationIgnored private var helper: PCHelper?
    @ObservationIgnored private var declined = false
    /// Changes with every look and every pairing, so a late answer never undoes a newer one.
    @ObservationIgnored private var helperTry = 0

    /// Looks for the helper only while the stream runs, so an unused Vega never makes or reads a key.
    func findHelper() {
        guard !busy, link != .asking, OpenStream.running else { return }
        helperTry += 1
        let mine = helperTry
        Task { [weak self] in
            guard let self, let found = (try? PCHelper.savedKey()).map({ PCHelper(key: $0) }) else { return }
            let state = await found.state()
            guard mine == self.helperTry, self.link != .asking else { return }
            self.helper = state == .ready ? found : nil
            self.link = state == .unpaired && !self.declined ? .offered : .none
        }
    }

    private func readyHelper() async -> PCHelper? {
        guard let key = try? PCHelper.savedKey() else { return nil }
        let found = PCHelper(key: key)
        helper = await found.state() == .ready ? found : nil
        if helper != nil { link = .none }
        return helper
    }

    func connectHelper() {
        guard link == .offered, let key = try? PCHelper.savedKey() else { return }
        link = .asking
        helperTry += 1
        Task { [weak self] in
            let found = PCHelper(key: key)
            do {
                try await found.pair(name: "Antcloud")
                guard let self else { return }
                self.helper = found
                // It reads its list of apps while the person thinks of a task.
                _ = await found.state()
            } catch {
                guard let self else { return }
                self.fail(error.localizedDescription)
                self.declined = true
            }
            self?.link = .none
        }
    }

    func skipHelper() { declined = true; link = .none }

    // MARK: Asking for something

    func submit() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        if let reply, case .question = phase {
            self.reply = nil
            text = ""
            hush()
            phase = .working("Carrying on")
            resumeAfterAnswer()
            reply.resume(returning: words)
            return
        }
        guard !busy, !closing else { return }
        lookOnly = false
        hush()
        watchLine = nil
        // "Mute" and "go back" are for the PC while its picture is open, not a question for the app.
        let instantly = mode == .pc && !everyStep && OpenStream.running && (Instant.sound(for: words) != nil || Instant.step(for: words, after: instant) != nil)
        if mode == .show || instantly {
            quickID += 1
            _ = drive(words)
            return
        }
        if OpenStream.running, Instant.asksAboutScreen(words) {
            quickID += 1
            _ = give(words, as: mode == .ask ? .ask : .pc)
            return
        }
        // What the app itself knows is answered without the AI, when it replies at once.
        quickID += 1
        let asked = mode
        let id = quickID
        Task { [weak self] in
            guard let self else { return }
            let answer = await self.quickWithin250(words)
            guard id == self.quickID, !self.busy, !self.closing else { return }
            if let answer {
                if self.text.trimmingCharacters(in: .whitespacesAndNewlines) == words { self.text = "" }
                self.steps = []
                self.todo = []
                self.gaze = .zero
                self.phase = .quick(answer)
            } else if self.mode != asked {
                // Another mode was chosen in that moment. The words stay in the field for the next Return.
                return
            } else if asked == .ask {
                self.ask(words)
            } else {
                _ = self.drive(words)
            }
        }
    }

    /// A button of the shown quick answer: the app does its thing and the bar is free again.
    func quickButton(_ index: Int) {
        guard case .quick(let answer) = phase, answer.buttons.indices.contains(index) else { return }
        hush()
        pressQuick(index)
        phase = .idle
    }

    /// The quick answer if it comes within 250 ms; a later one is dropped.
    private func quickWithin250(_ words: String) async -> QuickAnswer? {
        await withCheckedContinuation { wait in
            let gate = QuickWait(wait)
            let lookup = Task { @MainActor [weak self] in
                guard let self else { gate.finish(nil); return }
                let answer = await self.quickAnswer(words)
                gate.finish(answer)
            }
            gate.hold(lookup)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                gate.finish(nil)
            }
        }
    }

    /// From the app's window: .pc runs like "Do it", .ask like "Ask", for this one only.
    /// nil when taken; otherwise the sentence why not.
    func give(_ words: String, as ask: VegaAsk) -> String? {
        guard !closing else { return "I'm closing." }
        guard !busy else { return "I'm already doing something on your PC." }
        let clean = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        hush()
        // The person's own choice in the picker comes back when this one is over.
        let own = mode
        switch ask {
        case .pc:
            mode = .pc
            lookOnly = false
            _ = drive(clean)
        case .ask where OpenStream.running && Instant.asksAboutScreen(clean):
            // Only the PC can tell. A question never changes anything there.
            mode = .pc
            lookOnly = true
            _ = drive(clean + Self.lookOnlyNote)
        case .ask:
            mode = .ask
            lookOnly = false
            self.ask(clean)
        }
        if busy {
            if ownMode == nil { ownMode = own }
        } else {
            mode = own
            lookOnly = false
        }
        return nil
    }

    // MARK: Using the PC

    /// The simple command that was just done, for "again" and "more".
    @ObservationIgnored private var instant: Instant.Last?
    @ObservationIgnored private var warmed = ContinuousClock.now - .seconds(60)
    /// The person's own picker choice, while give() runs one task in another mode.
    @ObservationIgnored private var ownMode: Mode?
    /// This job answers a question and only looks: the words added while it runs keep that rule too.
    @ObservationIgnored private var lookOnly = false
    /// The note added to a task that only looks and answers.
    nonisolated static let lookOnlyNote = " (Only look and answer. Click and type nothing.)"
    /// Bumped to drop the reading aloud that was still on its way to the voice.
    @ObservationIgnored private var speakID = 0
    /// Set when the person stopped the run: the ending is shown, not read aloud.
    @ObservationIgnored private var silent = false
    /// Bumped by every submit, so a quick answer that arrives too late changes nothing.
    @ObservationIgnored private var quickID = 0
    private var why: String?
    /// The app is quitting: nothing new may start.
    private var closing = false

    /// Prepares the brain the person picked, so the first answer comes sooner.
    private func warm() {
        guard warmed.duration(to: .now) > .seconds(20) else { return }
        warmed = .now
        Task { [weak self] in
            guard let self, let brain = try? await self.supply.brain() else { return }
            await brain.prepare(system: "")
        }
    }

    private func restoreMode() {
        guard let own = ownMode else { return }
        ownMode = nil
        mode = own
    }

    /// The whole chain of jobs is over: the person's own mode comes back.
    private func endChain() {
        lookOnly = false
        restoreMode()
    }

    private func showMissing(_ reason: String) {
        gaze = .zero
        pointer.hide()
        hands.endJob()
        hands.hideNotes()
        steps = []
        todo = []
        phase = .missing(reason)
        // The bar waits for the person again: it may hold the keyboard, unless a conversation does.
        onSeat(talkLine == nil ? .bar : .shared)
        endChain()
    }

    /// "Scroll down", "next tab": done at once, without a look at the screen and without a model.
    private func quick(_ step: Step) {
        text = ""
        tokens = 0
        why = nil
        silent = false
        jobStarted = .now
        jobTask = step.say
        additions = []
        news = []
        steps = [Line(text: step.say)]
        todo = []
        phase = .working(step.say)
        hands.beginJob()
        run = Task { [weak self] in
            guard let self else { return }
            self.onSeat(.shared)
            var turn: StreamTurn?
            var outcome: Outcome?
            do {
                let made = try await self.beginTurn { [weak self] in self?.tookHand() }
                turn = made
                self.turn = made
                self.hands.follow(made.pc.handSigns)
                try Task.checkCancellation()
                try await Instant.run(step, on: made.pc)
                self.instant = Instant.Last(step: step, at: .now)
                await self.story.happened("Done at once, because the owner said so: \(step.say)")
                outcome = .say(step.say + ".", good: true, outcome: "done")
            } catch is CancellationError {
                outcome = .say(self.why ?? Self.stopped, good: true, outcome: "stopped")
            } catch {
                let stopped = Task.isCancelled
                outcome = .say(stopped ? (self.why ?? Self.stopped) : error.localizedDescription, good: stopped, outcome: stopped ? "stopped" : "failed")
            }
            self.turn = nil
            await turn?.end()
            let halted = Task.isCancelled || self.silent || self.closing
            var ending = JobEnd.stopped
            if case .say(let say, let good, let kind) = outcome {
                if halted {
                    self.finish(self.why ?? Self.stopped, good: true, outcome: "stopped")
                    ending = .stopped
                } else {
                    self.finish(say, good: good, outcome: kind)
                    ending = kind == "done" ? .done : kind == "stopped" ? .stopped : .failed
                }
            }
            self.run = nil
            let added = self.news
            self.news = []
            // Words the owner added while the job ended well become the next job; a stop always drops them.
            if let next = Self.followUp(after: ending, news: added, mode: self.runMode, lookOnly: self.lookOnly, stopped: halted, closing: self.closing).task {
                self.mode = self.runMode
                let reason = self.drive(next, withModel: true)
                if let reason {
                    if let talk = self.talkLine { talk.finished(reason, good: false) } else { self.fail(reason) }
                    self.endChain()
                } else {
                    return
                }
            } else {
                self.endChain()
            }
        }
    }

    /// The helper sets the PC's sound. Without one, or when it cannot, it is a job like any other.
    private func quickSound(_ command: Command, say: String, task: String, alone: Bool = false) {
        text = ""
        tokens = 0
        why = nil
        silent = false
        jobStarted = .now
        jobTask = task
        additions = []
        news = []
        steps = [Line(text: say)]
        todo = []
        phase = .working("Setting the sound")
        hands.beginJob()
        run = Task { [weak self] in
            guard let self else { return }
            var done = false
            if let helper = await self.readyHelper() { done = (try? await helper.run(command)) != nil }
            self.run = nil
            let added = self.news
            self.news = []
            if Task.isCancelled {
                self.finish(self.why ?? Self.stopped, good: true, outcome: "stopped")
                self.endChain()
            } else if done {
                self.finish(say + ".", good: true, outcome: "done")
                if let next = Self.followUp(after: .done, news: added, mode: self.runMode, lookOnly: self.lookOnly, stopped: false, closing: self.closing).task {
                    self.mode = self.runMode
                    let reason = self.drive(next, withModel: true)
                    if let reason {
                        if let talk = self.talkLine { talk.finished(reason, good: false) } else { self.fail(reason) }
                        self.endChain()
                    } else {
                        return
                    }
                } else {
                    self.endChain()
                }
            } else {
                self.phase = .idle
                if let reason = self.drive(task, withModel: true, alone: alone) {
                    self.finish(reason, good: false, outcome: "failed")
                    self.endChain()
                } else if self.busy {
                    // The fall-through job carries on with what was said while the helper was tried.
                    self.news = added + self.news
                    return
                } else {
                    self.endChain()
                }
            }
        }
    }

    // MARK: Quick jobs from the live voice

    /// The steps of the running quick job, for the times log: kinds of steps only, never the words.
    @ObservationIgnored private var quickActs: [QuickAct] = []
    @ObservationIgnored private var quickNext = 0
    @ObservationIgnored private var quickNotes: [(at: Date, kind: String)] = []
    @ObservationIgnored private var quickStartedAt = Date.now

    /// A small job the live voice does itself. nil: it started; otherwise the sentence why not.
    /// `alone`: this talk does not hand wishes to the assistant (the owner chose "live").
    func quickFromTalk(_ plan: QuickPlan, alone: Bool = false) -> String? {
        switch QuickRun.route(ask: mode == .ask, closing: closing, busy: busy, show: mode == .show, everyStep: everyStep, stream: OpenStream.running) {
        case .refuse(let why): return why
        case .drive: return alone ? AgentRun.noHandOver : drive(plan.task, alone: alone)
        case .quick: break
        }
        runMode = mode
        text = ""
        steps = []
        todo = []
        tokens = 0
        why = nil
        silent = false
        news = []
        lookOnly = false
        jobStarted = .now
        jobTask = plan.task
        additions = []
        phase = .working("Working on your PC")
        hands.beginJob()
        quickActs = plan.steps
        trust = SpokenTrust()
        quickNext = 0
        quickNotes = []
        quickStartedAt = .now
        run = Task { [weak self] in
            guard let self else { return }
            self.onSeat(.shared)
            var turn: StreamTurn?
            var raw: QuickRun.Outcome?
            do {
                let made = try await self.beginTurn { [weak self] in self?.tookHand() }
                turn = made
                self.turn = made
                self.hands.follow(made.pc.handSigns)
                try Task.checkCancellation()
                // Asked again for every job: the PC may have started, or been paired, since the last one.
                let helper = await self.readyHelper()
                try Task.checkCancellation()
                let end = try await QuickHand(pc: made.pc, helper: helper).run(plan, on: { line in
                    await self.quickLine(line)
                }, approve: { step, why in
                    await self.approve(step, why)
                }, reply: { step, why in
                    await self.approveAnswer(step, why)
                }, carriedOut: { [weak self] in
                    await MainActor.run { self?.trust.carriedOut() }
                })
                switch end {
                case .done(let say): raw = .done(say)
                case .refused(let say): raw = .refused(say)
                case .handOver(let note): raw = .handOver(note)
                }
            } catch is CancellationError {
                raw = .stopped(self.why ?? Self.stopped)
            } catch {
                if Task.isCancelled {
                    raw = .stopped(self.why ?? Self.stopped)
                } else {
                    raw = .failed(error.localizedDescription, streamGone: QuickRun.streamGone(error, running: OpenStream.running))
                }
            }
            if TalkLog.on, let pc = turn?.pc {
                TalkLog.note("END    ", raw.map { "\($0)" } ?? "none")
                if let picture = try? await pc.look() { TalkLog.picture(picture, "after the job") }
            }
            // Let go of the PC before the run counts as over: quitting waits for this.
            self.turn = nil
            await turn?.end()
            let added = self.news
            self.news = []
            // The owner's Stop or hand always wins: no hand-over and no new job.
            let stopped = Task.isCancelled || self.silent || self.closing
            let outcome = stopped ? .stopped(self.why ?? Self.stopped) : (raw ?? .stopped(self.why ?? Self.stopped))
            await self.endQuick(outcome, plan: plan, news: added, alone: alone)
        }
        return nil
    }

    /// One step of a quick job: its line in the bar and its kind in the times log.
    private func quickLine(_ line: String) async {
        guard busy else { return }
        if quickNext < quickActs.count {
            quickNotes.append((at: .now, kind: QuickRun.kind(of: quickActs[quickNext])))
            quickNext += 1
        }
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        TalkLog.note("STEP   ", clean)
        steps.append(Line(text: clean))
        if case .working = phase { phase = .working(clean) }
    }

    /// Ends a quick job: finishes it, or lets the assistant take over in the same call of the voice.
    func endQuick(_ outcome: QuickRun.Outcome, plan: QuickPlan, news: [String], alone: Bool = false) async {
        instant = QuickRun.lastInstant(after: outcome, plan: plan, at: .now)
        switch QuickRun.next(after: outcome, task: plan.task, news: news, closing: closing, show: runMode == .show) {
        case .finish(let say, let good, let ending, let nextJob):
            if ending == .done { await story.happened(QuickRun.remembered(say)) }
            // A Stop pressed while the session was written still wins over the ending.
            let halted = Task.isCancelled || silent || closing
            let finalSay = halted ? (why ?? Self.stopped) : say
            let finalGood = halted ? true : good
            let finalEnding: QuickRun.Ending = halted ? .stopped : ending
            writeQuickDiary(outcome: finalEnding.outcome)
            finish(finalSay, good: finalGood, outcome: finalEnding.outcome)
            run = nil
            // Words the owner added while the job ended well become a new job, in the mode it ran in.
            // When this talk does not hand over, there is no assistant for them to become a job for.
            if !alone, let nextJob, !halted {
                let next = lookOnly ? nextJob + Self.lookOnlyNote : nextJob
                mode = runMode
                let reason = drive(next, withModel: true)
                if let reason {
                    if let talk = talkLine { talk.finished(reason, good: false) } else { fail(reason) }
                    endChain()
                } else {
                    return
                }
            } else {
                endChain()
            }
            if let brain = try? await supply.brain() { await story.tidy(brain: brain) }
        case .takeOver(let task):
            writeQuickDiary(outcome: "handed over")
            run = nil
            if alone {
                let note: String
                switch outcome {
                case .handOver(let said): note = said
                case .failed(let why, _): note = QuickRun.failureNote(why)
                default: note = ""
                }
                finish(AgentRun.notDone(note), good: false, outcome: QuickRun.Ending.refused.outcome)
                endChain()
            } else {
                mode = runMode
                if let reason = drive(task, withModel: true) {
                    finish(reason, good: false, outcome: QuickRun.Ending.failed.outcome)
                    endChain()
                } else {
                    // Drive cleared the bar for its start; this tells the owner why the job changed hands.
                    steps.append(Line(text: QuickRun.closerLook))
                    phase = .working(QuickRun.closerLook)
                }
            }
        }
    }

    /// Quick steps do not arrive as Pilot events, so their kinds are written in the same shape as Diary writes.
    private func writeQuickDiary(outcome: String) {
        let block = Data(QuickRun.diaryBlock(started: quickStartedAt, steps: quickNotes, outcome: outcome, closed: .now).utf8)
        quickNotes = []
        let file = Diary.file, manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let kept = ((try? Data(contentsOf: file)) ?? Data()).suffix(200_000)
        try? (kept + block).write(to: file, options: .atomic)
        // The times log belongs to the owner alone.
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// What is on the PC's screen now, for the live voice. A job's open turn is used as it is.
    func lookFromTalk() async -> String {
        guard OpenStream.running else { return QuickRun.noScreen }
        // A job has its turn open: look through it, without taking the mouse or stopping the job.
        if let open = turn {
            return await lookBounded { await self.lookText(on: open.pc) }
        }
        // A job is just starting or ending: no second turn may open for a look.
        if busy { return QuickRun.notSeenJob }
        while let live = liveWatchLookTask { _ = await live.value }
        await closePeeker()
        // The watcher's look has the PC for a moment: wait for it to let go, then look as usual.
        while let watch = watchTask { _ = await watch.value }
        while let look = cleanLook { _ = await look.value; await Task.yield() }
        guard !busy, turn == nil else { return QuickRun.notSeenJob }
        guard let task = lookTask else {
            let fresh = Task { @MainActor [weak self] in
                guard let self else { return QuickRun.noScreen }
                defer { self.lookTask = nil }
                return await self.lookNewTurn()
            }
            lookTask = fresh
            return await lookBounded({ await fresh.value }, givingUp: { fresh.cancel() })
        }
        // A look already has the PC: wait for its answer, with its own turn let go at the end.
        return await lookBounded({ await task.value }, givingUp: { task.cancel() })
    }

    /// At most lookLimit for the work; the first answer wins and a late one is dropped.
    /// `givingUp` stops the work behind it when the answer did not come in time or the look was stopped.
    private func lookBounded(_ work: @escaping @Sendable @MainActor () async -> String, givingUp: @escaping @MainActor () -> Void = {}) async -> String {
        let gate = LookGate()
        let doing = Task { @MainActor in gate.offer(await work()) }
        let timer = Task { @MainActor in
            do { try await Task.sleep(for: QuickRun.lookLimit) } catch { return }
            givingUp()
            gate.offer(QuickRun.notSeenSlow)
        }
        let line = await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: {
            Task { @MainActor in
                givingUp()
                gate.offer(QuickRun.notSeenStopped)
            }
        }
        doing.cancel()
        timer.cancel()
        return line
    }

    private func lookText(on pc: any PC) async -> String {
        let helper = await readyHelper()
        if Task.isCancelled { return QuickRun.notSeenStopped }
        do {
            return try await QuickHand(pc: pc, helper: helper).look()
        } catch is CancellationError {
            return QuickRun.notSeenStopped
        } catch {
            return QuickRun.notSeen(error.localizedDescription)
        }
    }

    /// A short turn just for a look: no hand is listened to, so nobody's hand stops a job.
    private func lookNewTurn() async -> String {
        if Task.isCancelled { return QuickRun.notSeenStopped }
        do {
            while let live = liveWatchLookTask { _ = await live.value }
            await closePeeker()
            let made = try await StreamTurn.begin { }
            let line = await lookText(on: made.pc)
            await made.end()
            return line
        } catch {
            if error is CancellationError || Task.isCancelled { return QuickRun.notSeenStopped }
            return QuickRun.notSeen(error.localizedDescription)
        }
    }

    // MARK: Watching the PC's screen

    /// Whether a look for the watcher may run now: not while a job runs, the PC's screen is not open, or another look has the PC.
    nonisolated static func watchCanLook(stream: Bool, busy: Bool, looking: Bool, turn: Bool) -> Bool {
        stream && !busy && !looking && !turn
    }

    /// The words on the PC's screen now for the watcher, nil when there is no look now.
    func watchLookNow() async -> [String]? {
        guard Self.watchCanLook(stream: OpenStream.running, busy: busy, looking: lookTask != nil || watchTask != nil || cleanLook != nil, turn: turn != nil) else { return nil }
        while let live = liveWatchLookTask { _ = await live.value }
        if let watchRead { return await watchRead() }
        watchTry += 1
        let mine = watchTry
        let task = Task { @MainActor [weak self] in
            guard let self else { return nil as [String]? }
            let words = await self.watchOwnTurn()
            if self.watchTry == mine { self.watchTask = nil }
            return words
        }
        watchTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// A short own turn for the watcher: begin, one picture, end. Only the words read off the picture; what the
    /// helper says is never taken as an order.
    private func watchOwnTurn() async -> [String]? {
        if Task.isCancelled { return nil }
        do {
            while let live = liveWatchLookTask { _ = await live.value }
            await closePeeker()
            let made = try await StreamTurn.begin { }
            var words: [String]?
            if !Task.isCancelled, let image = try? await made.pc.look(), !Task.isCancelled,
               let sight = try? await Eyes.see(image, picture: false), !Task.isCancelled {
                words = sight.words.map(\.text)
            }
            await made.end()
            return words
        } catch {
            return nil
        }
    }

    /// Starts watching the PC's screen for something, for the live voice. One plain sentence for the voice.
    func watchFromTalk(_ wish: WatchWish) -> String {
        guard OpenStream.running else { return "Not done: the PC's screen is not open." }
        let loop = watchLoop()
        let sentence = loop.start(wish)
        watching = loop.wish
        if watching != nil { watchLine = nil }
        return sentence
    }

    /// Stops watching, for the live voice. One plain sentence for the voice.
    @discardableResult
    func unwatchFromTalk() -> String {
        guard let watcher, watcher.wish != nil || watching != nil else { return "I am not watching anything." }
        let sentence = watcher.stop()
        watching = nil
        watchLine = nil
        return sentence
    }

    /// Stops watching from the bar. Nothing else is touched.
    func stopWatchFromBar() {
        _ = unwatchFromTalk()
    }

    /// The one watcher, made at its first use.
    private func watchLoop() -> any WatchLoop {
        if let watcher { return watcher }
        let look: @MainActor () async -> [String]? = { [weak self] in
            guard let self else { return nil }
            return await self.watchLookNow()
        }
        let tell: @MainActor (WatchWish, Watcher.End) -> Void = { [weak self] wish, end in
            self?.watchTold(wish, end)
        }
        let made = Watcher(look: look, tell: tell)
        // A long job on the PC is no reason to give a watch up.
        made.paused = { [weak self] in self?.busy ?? false }
        watcher = made
        return made
    }

    /// What the watcher tells when it ends: found, time up or the screen is gone. Once per watch.
    func watchTold(_ wish: WatchWish, _ end: Watcher.End) {
        guard watching == wish else { return }
        watching = nil
        // Lost with the stream still open: the words were never there, or nothing could be read.
        tellWatch(end == .lost && OpenStream.running ? Self.watchNotFound : Self.watchWords(wish, end))
    }

    private static let watchNotFound = "I couldn't find that on your PC's screen, so I stopped watching."

    /// The stream closed: a watch cannot see the PC any more, and the owner is told once.
    func streamEnded() {
        Task { [weak self] in await self?.closePeeker() }
        guard let wish = watching else { return }
        watching = nil
        watchLine = nil
        _ = watcher?.stop()
        tellWatch(Self.watchWords(wish, .lost))
    }

    /// The words of a watch that ended, in plain words for the owner.
    nonisolated static func watchWords(_ wish: WatchWish, _ end: Watcher.End) -> String {
        let what = flat(wish.what, most: 200).trimmingCharacters(in: .punctuationCharacters)
        let said = what.isEmpty ? "" : String(what.prefix(1)).uppercased() + what.dropFirst()
        switch end {
        case .happened:
            return said.isEmpty ? "It is there now." : "\(said)."
        case .timeUp:
            return "The time is up, so I stopped watching."
        case .lost:
            return "I can't see your PC's screen any more, so I stopped watching."
        }
    }

    /// Tells the owner of a watch: in the open talk, or with a notification and a line in the bar.
    private func tellWatch(_ text: String) {
        if talkLine != nil {
            tellTalk(text)
            return
        }
        steps.append(Line(text: text))
        watchLine = text
        Task { [weak self] in await self?.notify("Vega", text) }
    }

    /// Tells the owner in the open talk.
    private func tellTalk(_ text: String) {
        talkLine?.tells(text)
    }

    /// Stops the watch without telling anyone: the app is quitting or Vega is switched off.
    private func endWatchQuietly() {
        _ = watcher?.stop()
        watching = nil
        watchLine = nil
    }

    /// Opens the one turn on the PC for a job. A look that still has it is stopped and waited for until its end().
    private func beginTurn(hand: @escaping @MainActor () -> Void) async throws -> StreamTurn {
        while let look = lookTask {
            look.cancel()
            _ = await look.value
        }
        while let watch = watchTask {
            watch.cancel()
            _ = await watch.value
        }
        while let look = cleanLook {
            _ = await look.value
            await Task.yield()
        }
        while let live = liveWatchLookTask {
            live.cancel()
            _ = await live.value
        }
        await closePeeker()
        try Task.checkCancellation()
        return try await StreamTurn.begin(hand: hand)
    }

    /// The person used the mouse or keyboard on the PC while Vega was working there.
    private func tookHand() {
        // In "Show me" the person's own hand is the whole point.
        guard runMode == .pc else { return }
        // While the owner works on the PC themselves, their hand is expected.
        if talkLine?.ownerTurn == true {
            talkLine?.ownerHand()
            return
        }
        stop("You took the mouse, so I stopped.")
    }

    private enum Outcome {
        case say(String, good: Bool, outcome: String)
        case missing(String)
    }

    /// How a run on the PC ended, for carrying the owner's added words on.
    enum JobEnd: Equatable {
        case done, gaveUp, stopped, failed
    }

    /// The words the owner added during a run become one new job only when the run ended by itself.
    nonisolated static func nextJob(after ending: JobEnd, news: [String]) -> String? {
        switch ending {
        case .done, .gaveUp: QuickRun.nextJobWords(news)
        case .stopped, .failed: nil
        }
    }

    /// What follows a job that ended: the added words as the next task, in the mode the job ran in.
    struct FollowUp: Equatable {
        let task: String?
        let mode: Mode
        let restoreOwn: Bool
    }

    /// The added words start the next job in the mode of the job that just ran, not the person's picker,
    /// which comes back only when the whole chain is over. A question that only looks keeps its note.
    nonisolated static func followUp(after ending: JobEnd, news: [String], mode: Mode, lookOnly: Bool, stopped: Bool, closing: Bool) -> FollowUp {
        let next = !stopped && !closing && mode != .show ? nextJob(after: ending, news: news) : nil
        let task = next.map { lookOnly ? $0 + lookOnlyNote : $0 }
        return FollowUp(task: task, mode: mode, restoreOwn: task == nil)
    }

    /// nil when the task started; otherwise the sentence to give back, also shown in the bar.
    /// `effort` comes from the live voice; typed and other tasks get their guess from the words.
    func drive(_ task: String, effort: Effort? = nil, withModel: Bool = false, alone: Bool = false) -> String? {
        guard mode != .ask else { return QuickRun.askFirst }
        guard !closing else { return QuickRun.closingNow }
        guard !busy else { return QuickRun.alreadyBusy }
        let runMode = mode
        self.runMode = runMode
        if runMode == .pc, !everyStep, !withModel, let sound = Instant.sound(for: task) {
            quickSound(sound.command, say: sound.say, task: task, alone: alone)
            return nil
        }
        if runMode == .pc, !everyStep, let step = Instant.step(for: task, after: instant) {
            if let keys = Instant.checkedKey(step) {
                if OpenStream.running { return quickFromTalk(QuickPlan(steps: [.press(keys)], task: task), alone: alone) }
            } else if Guard.check(step) == .go {
                quick(step)
                return nil
            }
        }
        if alone { return AgentRun.noHandOver }
        guard supply.isReady else {
            let reason = Self.notReady
            showMissing(reason)
            return reason
        }
        text = ""
        steps = []
        todo = []
        news = []
        jobStarted = .now
        quickActs = []
        trust = SpokenTrust()
        jobTask = task
        additions = []
        tokens = 0
        why = nil
        silent = false
        phase = .working("Looking at your PC")
        hands.beginJob()
        let showing = runMode == .show
        var limits = Pilot.Limits()
        limits.everyStep = everyStep && !showing
        limits.film = !showing
        limits.effort = effort ?? Effort.guess(task)
        if remembers, !showing { limits.notes = notes }
        if !showing { limits.story = story }
        if showing { limits.extra = GuidePC.rules }
        let plan = limits
        run = Task { [weak self] in
            guard let self else { return }
            self.onSeat(.shared)
            var turn: StreamTurn?
            var outcome: Outcome?
            var ending = JobEnd.failed
            do {
                // Without a service and its key nothing touches the PC; the bar says what is missing.
                let brain = try await self.supply.brain()
                try Task.checkCancellation()
                let web = await self.supply.web()
                try Task.checkCancellation()
                let made = try await self.beginTurn { [weak self] in self?.tookHand() }
                turn = made
                self.turn = made
                self.hands.follow(made.pc.handSigns)
                try Task.checkCancellation()
                self.diary.open(task)
                // Asked again for every task: the PC may have started, or been paired, since the last one.
                let helper = showing ? nil : await self.readyHelper()
                try Task.checkCancellation()
                let pc: any PC = showing
                    ? GuidePC(stream: made.pc, pointer: self.pointer, nudge: self.nudge) { [weak self] in self?.tell($0) }
                    : made.pc
                let pilot = Pilot(pc: pc, brain: brain, limits: plan, helper: helper, web: web, reply: { step, why in
                    await self.approveAnswer(step, why)
                }, carriedOut: { [weak self] in
                    await MainActor.run { self?.trust.carriedOut() }
                })
                let end = try await pilot.run(task, on: { event in Task { @MainActor in self.heard(event) } }, approve: { step, why in await self.approve(step, why) }, answer: { question in await self.question(question) }, news: { await self.heardNews() }, noGoesOn: { await self.noIsSpoken })
                switch end {
                case .done(let say): ending = .done; outcome = .say(say, good: true, outcome: "done")
                case .gaveUp(let say): ending = .gaveUp; outcome = .say(say, good: false, outcome: "gave up")
                case .stopped: ending = .stopped; outcome = .say(Self.stopped, good: true, outcome: "stopped")
                }
            } catch is CancellationError {
                ending = .stopped
                outcome = .say(self.why ?? Self.stopped, good: true, outcome: "stopped")
            } catch PilotError.noKey where turn == nil && !Task.isCancelled {
                ending = .failed
                outcome = .missing(PilotError.noKey.localizedDescription)
            } catch {
                let stopped = Task.isCancelled
                ending = stopped ? .stopped : .failed
                outcome = .say(stopped ? (self.why ?? Self.stopped) : error.localizedDescription, good: stopped, outcome: stopped ? "stopped" : "failed")
            }
            // Let go of the PC before the run counts as over: quitting waits for this.
            self.turn = nil
            await turn?.end()
            // A Stop pressed while the PC let go still wins over the ending.
            let halted = Task.isCancelled || self.silent || self.closing
            switch outcome {
            case .say(let say, let good, let kind):
                if halted {
                    self.finish(self.why ?? Self.stopped, good: true, outcome: "stopped")
                } else {
                    self.finish(say, good: good, outcome: kind)
                }
            case .missing(let reason):
                if halted {
                    self.finish(self.why ?? Self.stopped, good: true, outcome: "stopped")
                } else {
                    self.showMissing(reason)
                    self.talkLine?.finished(reason, good: false)
                }
            case .none: break
            }
            self.run = nil
            // Words the owner added while the job ended well become a new job in the mode it ran in;
            // a stop always drops them. The person's own mode comes back when the chain is over.
            let added = self.news
            self.news = []
            let stopped = Task.isCancelled || self.silent
            let follow = Self.followUp(after: ending, news: added, mode: self.runMode, lookOnly: self.lookOnly, stopped: stopped, closing: self.closing)
            if let next = follow.task {
                self.mode = follow.mode
                let reason = self.drive(next, withModel: true)
                if let reason {
                    if let talk = self.talkLine { talk.finished(reason, good: false) } else { self.fail(reason) }
                    self.endChain()
                } else {
                    return
                }
            } else {
                self.endChain()
            }
            // A long session is made shorter now, while nobody waits for it. A new job goes first.
            if !showing, let brain = try? await self.supply.brain() { await self.story.tidy(brain: brain) }
        }
        return nil
    }

    private func heard(_ event: PilotEvent) {
        guard busy else { return }
        diary.note(event)
        switch event {
        case .looking: gaze = .zero
        case .thinking, .unclear, .took, .helper, .film: break
        case .tokens(let n): tokens += n
        case .refused(let why): steps.append(Line(text: why, refused: true))
        case .step(_, let step):
            let say = step.say.isEmpty ? "Working" : step.say
            steps.append(Line(text: say))
            if case .working = phase { phase = .working(say) }
            switch step.move {
            case .click(let p, _, _, _), .longPress(let p, _, _), .hover(let p, _): gaze = CGPoint(x: p.x * 2 - 1, y: p.y * 2 - 1)
            default: break
            }
        }
    }

    private func tell(_ words: String) {
        steps.append(Line(text: words))
        if case .working = phase { phase = .working(words) }
    }

    private func heardNews() -> [String] { defer { news = [] }; return news }

    /// Marks the job this starts as one of the live voice. A running job keeps its own mark.
    private func fromVoice(_ start: () -> String?) -> String? {
        guard !busy else { return start() }
        byVoice = true
        let why = start()
        if why != nil { byVoice = false }
        return why
    }

    /// Asks the owner, in the talk or here in the bar, and waits for the click on Go ahead.
    func approve(_ step: Step, _ why: String) async -> Bool {
        await approveAnswer(step, why) == .yes
    }

    /// Like `approve`, and says when the owner refused the way and asked for the step another way.
    func approveAnswer(_ step: Step, _ why: String) async -> ApprovalReply {
        // Only showing skips the ask: GuidePC does nothing, the person does it.
        guard runMode != .show else { tell("\(step.say). \(why)"); return .yes }
        // Stopped just before this step: nothing is asked and nothing is read aloud.
        guard !Task.isCancelled else { return .no }
        let jarvis = talkLine != nil && byVoice && !muted && supply.settings.confirm == .voice, rule = why
        if jarvis, !everyStep, trust.covers(step, why: rule, front: Guard.frontTitle) { return .yes }
        var say = step.say.isEmpty ? "Do the next step" : step.say, why = why
        if let real = step.pressing {
            if !step.say.isEmpty { why = "\(why) My reason: \(step.say)" }
            say = real
        }
        lastSpokenReply = .no
        if let talkLine, jarvis {
            let names = Self.spokenNames(in: step)
            // A file called "Buy milk.txt" costs nothing.
            var files: [String] = []
            if case .command = step.move { files = names }
            talkLine.asksAloud(say, why: why, money: Self.costsMoney(say, why, files: files), goesOn: quickActs.isEmpty, names: names) { [weak self] end in
                guard let self, self.approval != nil else { return }
                self.noIsSpoken = end != .yes
                switch end {
                case .yes: self.lastSpokenReply = .yes
                case .no, .noAnswer: self.lastSpokenReply = .no
                case .otherWay(let said): self.lastSpokenReply = .otherWay(said)
                }
                self.decide(end == .yes)
            }
            aloud = true
        } else if let talkLine {
            talkLine.needsYes(say, why: why)
        } else {
            let ending = say.hasSuffix(".") || say.hasSuffix("!") || say.hasSuffix("?") ? " " : ". "
            sayAloud(why.isEmpty ? say : say + ending + why)
        }
        noIsSpoken = false
        turn?.heedsHand = false
        let yes = await wait { self.approval = $0; self.asked = .now; self.phase = .approve(say, why: why) } ?? false
        settleAloud()
        let reply: ApprovalReply = yes ? .yes : (noIsSpoken ? lastSpokenReply : .no)
        guard yes else {
            trust = SpokenTrust()
            // A spoken no leaves out this one step: the job goes on.
            if noIsSpoken, !Task.isCancelled {
                turn?.heedsHand = true
                if case .otherWay = reply { phase = .working("Not this way") }
                else { phase = .working("Left out: \(say)") }
                onSeat(.shared)
            }
            return reply
        }
        trust.agreed(step, why: rule, front: Guard.frontTitle)
        turn?.heedsHand = true
        phase = .working(step.say)
        onSeat(.shared)
        return .yes
    }

    /// The file and folder names a step names, so the spoken answer does not take them for actions.
    static func spokenNames(in step: Step) -> [String] {
        var names: [String] = []
        func add(_ text: String?) {
            let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !clean.isEmpty && !names.contains(clean) { names.append(clean) }
        }
        if case .command(let command) = step.move,
           ["delete_file", "rename_file", "move_file", "send_to_mac", "open_folder", "list_folder"].contains(command.act) {
            add(command.name); add(command.folder); add(command.to)
        }
        // The words on the thing a click hits stay: "Delete" there is the action, no name.
        var label: String?
        if case .click(_, _, _, let on) = step.move { label = on.lowercased() }
        func isLabel(_ text: String) -> Bool {
            guard let label else { return false }
            let word = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return label.isEmpty || word.isEmpty || label.contains(word) || word.contains(label)
        }
        let quoted = #""([^"]{1,120})"|“([^”]{1,120})”|„([^“”]{1,120})[“”]|«([^»]{1,120})»"#
        let text = step.say as NSString
        if let re = try? NSRegularExpression(pattern: quoted) {
            for match in re.matches(in: step.say, range: NSRange(location: 0, length: text.length)) {
                for group in 1...4 {
                    if match.range(at: group).location != NSNotFound {
                        let name = text.substring(with: match.range(at: group))
                        if !isLabel(name) { add(name) }
                        break
                    }
                }
            }
        }
        return names
    }

    private func settleAloud() {
        aloud = false
        talkLine?.settledByClick()
    }

    /// Paying needs more than a yes.
    nonisolated static func costsMoney(_ say: String, _ why: String, files: [String] = []) -> Bool {
        why.contains("cost money") || Guard.costsMoney(SpokenAnswer.withoutNames(files, in: say))
    }

    private func wait(_ show: (CheckedContinuation<Bool, Never>) -> Void) async -> Bool? {
        guard !Task.isCancelled else { return false }
        onSeat(.bar)
        return await withCheckedContinuation { show($0) }
    }

    private func question(_ text: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        onSeat(.bar)
        turn?.heedsHand = false
        if let talkLine {
            talkLine.asks(text)
        } else {
            sayAloud(text)
        }
        let words = await withCheckedContinuation { reply = $0; phase = .question(text) }
        if words != nil {
            turn?.heedsHand = true
            onSeat(.shared)
        }
        return words
    }

    /// The person or the live voice answered the task's question: back to work.
    private func resumeAfterAnswer() {
        turn?.heedsHand = true
        onSeat(.shared)
    }

    /// The button "Go ahead". It appears where "Stop" was a moment ago, so a click that was meant for that one does nothing.
    func goAhead() {
        guard asked.duration(to: .now) > .milliseconds(700) else { return }
        decide(true)
    }

    /// The button "Stop here": the whole job ends, not only this step.
    func stopHere() {
        if let gate = agentGate, !gate.isOver { stop() } else { decide(false) }
    }

    func decide(_ yes: Bool) {
        let waiting = approval
        approval = nil
        guard let waiting else { return }
        settleAloud()
        hush()
        waiting.resume(returning: yes)
    }

    /// The live voice's own job cannot go on without the voice.
    private func stopAgent() {
        if let gate = agentGate, !gate.isOver { stop() }
    }

    func stop(_ because: String? = nil) {
        guard busy else {
            if watching != nil || watcher?.wish != nil { endWatchQuietly() }
            return
        }
        why = because
        silent = true
        hands.dismiss()
        hands.hideNotes()
        hush()
        if let gate = agentGate, !gate.isOver {
            let told = AgentRun.stopTold(because: because, closing: closing)
            // First the voice's desk, so that a new wish right after this counts as new.
            talkLine?.deskStopped(told)
            gate.close(.stopped(say: because ?? Self.stopped, told: told))
        }
        run?.cancel()
        decide(false)
        reply?.resume(returning: nil)
        reply = nil
    }

    private func finish(_ say: String, good: Bool, outcome: String, own: Bool = false) {
        byVoice = false
        lastResult = say
        gaze = .zero
        pointer.hide()
        hands.endJob()
        hands.hideNotes()
        phase = .answer(say, good: good)
        diary.close(say, outcome: outcome)
        // `own`: a job of the live voice itself, which already knows how it ended.
        if !own { talkLine?.finished(say, good: good, stopped: outcome == "stopped") }
        // With a conversation on, the stream keeps the keyboard between tasks. So it does for a person who just took over:
        // what they type is meant for the PC.
        onSeat(talkLine != nil ? .shared : why != nil ? .free : .bar)
        if talkLine == nil, !silent { sayAloud(say) }
        why = nil
    }

    /// For the voice's task_status: what the PC is doing now, in one plain line of at most 900 characters.
    func jobStatus() -> String {
        guard busy else {
            let base = "Nothing is running on the PC."
            guard let last = lastResult, !last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return base }
            return Self.flat("\(base) The last job ended with: \(last)", most: 900)
        }
        let seconds = max(0, (ContinuousClock.now - jobStarted).components.seconds)
        var parts = ["Running for \(seconds) seconds."]
        let task = Self.flat(jobTask, most: 300)
        if !task.isEmpty { parts.append("Task: \(task)") }
        let recent = steps.suffix(5).map { Self.flat($0.text, most: 60) }.filter { !$0.isEmpty }
        if !recent.isEmpty { parts.append("Last steps: " + recent.joined(separator: " | ")) }
        if !additions.isEmpty {
            let added = additions.map { Self.flat($0, most: 100) }.joined(separator: " | ")
            parts.append("Added meanwhile: " + String(added.prefix(120)))
        }
        if reply != nil {
            parts.append("Waiting for the owner's answer.")
        } else if approval != nil {
            parts.append(aloud ? "Waiting for the owner's spoken answer." : "Waiting for the owner to press Go ahead or Stop here in the bar.")
        }
        return Self.flat(parts.joined(separator: " "), most: 900)
    }

    /// One line of plain text, with the spacing closed up, at most `most` characters.
    private nonisolated static func flat(_ text: String, most: Int) -> String {
        let one = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(one.prefix(most))
    }

    /// "Show me": on to the next step, whether or not the PC's picture changed.
    func next() { nudge.count += 1 }

    // MARK: Reading answers aloud

    /// Reads an answer or a question aloud, unless a live conversation or an open microphone has the voice.
    private func sayAloud(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, talkLine == nil, !listening, !writing, !closing else { return }
        speakID += 1
        let id = speakID
        Task { [weak self] in
            guard let self else { return }
            do {
                let speaking = try await self.supply.speaking()
                guard id == self.speakID, self.talkLine == nil, !self.listening, !self.writing, !self.closing else { return }
                if case .off = speaking { return }
                self.speaker.say(clean, with: speaking)
            } catch {
                guard id == self.speakID else { return }
                // Trouble with the voice is only a line in the steps.
                let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.steps.append(Line(text: why, refused: true))
            }
        }
    }

    /// Stops reading aloud now and drops anything still on its way to the voice.
    private func hush() {
        speakID += 1
        speaker.stop()
    }

    // MARK: Listening

    /// Hears the person until `endListening`. During a task it is a wish for the task that runs, which goes on meanwhile.
    func listen() {
        guard !listening, !writing, approval == nil else { return }
        quickID += 1
        cancelTalkingStart()
        hush()
        // One microphone: starting dictation ends a conversation, as starting one ends dictation.
        if talkLine != nil { endTalking() }
        listenID += 1
        let mine = listenID
        listening = true
        listenStopped = false
        heardWords = ""
        warm()
        Task { [weak self] in
            guard let self else { return }
            do {
                let voice = try await self.supply.hearing()
                guard self.listening, mine == self.listenID, !self.listenStopped else { return }
                if let voice {
                    self.serviceEars = true
                    self.dictationVoice = voice
                    try await self.ears.record(full: { [weak self] in
                        guard let self, mine == self.listenID, self.listening, !self.listenStopped else { return }
                        self.endListening()
                    }, lost: { [weak self] why in
                        guard let self, self.listening, mine == self.listenID, !self.listenStopped else { return }
                        self.dropListening()
                        self.fail(why)
                    })
                } else {
                    self.serviceEars = false
                    try await self.ears.start(heard: { [weak self] in
                        guard let self, mine == self.listenID else { return }
                        self.heardWords = $0
                    }, lost: { [weak self] why in
                        guard let self, self.listening, mine == self.listenID, !self.listenStopped else { return }
                        self.dropListening()
                        self.fail(why)
                    })
                }
            } catch {
                guard mine == self.listenID else { return }
                self.listening = false
                // Done came first: the writing task closes the microphone and the bar.
                if self.listenStopped { return }
                self.writing = false
                self.serviceEars = false
                if self.busy { self.steps.append(Line(text: error.localizedDescription, refused: true)) } else { self.phase = .answer(error.localizedDescription, good: false) }
            }
        }
    }

    /// Closes the microphone and forgets what it heard.
    func dropListening() {
        listenID += 1
        let service = serviceEars || writing
        serviceEars = false
        listening = false
        writing = false
        listenStopped = true
        heardWords = ""
        hush()
        Task { [weak self] in
            guard let self else { return }
            if service { _ = await self.ears.stopRecording() } else { _ = await self.ears.stop() }
        }
    }

    /// The two letters of the first preferred language, for the speech service.
    private static var language: String? {
        guard let first = Locale.preferredLanguages.first else { return nil }
        return Locale(identifier: first).language.languageCode?.identifier
    }

    func endListening() {
        guard listening else { return }
        let id = listenID
        let during = busy
        listenStopped = true
        if serviceEars {
            // The bar says "Writing it down" while the speech service turns the recording into words.
            listening = false
            writing = true
            let voice = dictationVoice
            Task { [weak self] in
                guard let self else { return }
                let sound = await self.ears.stopRecording()
                guard id == self.listenID else { return }
                guard let sound, !sound.isEmpty, let voice else {
                    self.writing = false
                    self.serviceEars = false
                    return
                }
                do {
                    let said = try await voice.text(of: sound, language: Self.language)
                    // Escape or a new dictation came first: a late answer is dropped.
                    guard id == self.listenID else { return }
                    self.listenID += 1
                    self.usedDictated(said, during: during)
                } catch {
                    guard id == self.listenID else { return }
                    self.writing = false
                    self.serviceEars = false
                    if self.busy { self.steps.append(Line(text: error.localizedDescription, refused: true)) } else { self.phase = .answer(error.localizedDescription, good: false) }
                }
            }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let words = await self.ears.stop().trimmingCharacters(in: .whitespacesAndNewlines)
            guard id == self.listenID else { return }
            self.listenID += 1
            self.listening = false
            self.usedDictated(words, during: during)
        }
    }

    /// The words of a dictation, used the same way whether this Mac or a service heard them.
    private func usedDictated(_ raw: String, during: Bool) {
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        writing = false
        serviceEars = false
        guard !words.isEmpty else { return }
        // A question to Ask takes nothing in while it is answered: the words wait in the field.
        if busy, runMode != .ask, reply == nil { news.append(words); additions.append(words); tell("You said: \(words)"); return }
        text = words
        // Meant for a task that has just ended: the person decides whether it is a new one.
        if busy || !during { submit() }
    }

    // MARK: Talking with Vega

    /// What the running conversation, an offered card or a waiting start was set up with.
    @ObservationIgnored private var talkChoice: LiveChoice?
    @ObservationIgnored private var offerChoice: LiveChoice?
    @ObservationIgnored private var pendingChoice: LiveChoice?
    @ObservationIgnored private var talkWaiting = false
    @ObservationIgnored private var talkTry = 0
    /// Whether this talk hands wishes to the assistant, fixed when the talk began. A change of the setting counts
    /// from the next talk on, as the live choice does.
    @ObservationIgnored private var talkHandsOver = false
    private var talkAlone: Bool { !talkHandsOver }
    /// Whether the live voice's own box may hand over now: this talk's choice when one is open.
    private var handsOverNow: Bool {
        if talkLine != nil { return talkHandsOver }
        return supply.settings.agent == .both && supply.isReady
    }

    /// The button next to the microphone. Its first use per company shows the card.
    func startTalking() {
        guard mode != .ask, talkLine == nil, !talkWaiting, !closing else { return }
        hush()
        quickID += 1
        guard supply.hasLive else { return }
        guard UserDefaults.standard.bool(forKey: "vegaTalkAgreed.\(supply.liveCompany)") else {
            offerChoice = supply.settings.live
            talkOffer = true
            return
        }
        talkOffer = false
        offerChoice = nil
        beginTalking()
    }

    /// "Start talking" on the first-time card. This is the yes that lets the microphone open.
    func agreeTalking() {
        guard mode != .ask, supply.hasLive, talkLine == nil, !talkWaiting else { return }
        UserDefaults.standard.set(true, forKey: "vegaTalkAgreed.\(supply.liveCompany)")
        talkOffer = false
        offerChoice = nil
        hush()
        quickID += 1
        beginTalking()
    }

    /// "Not now": no yes is stored, so the microphone stays shut.
    func skipTalk() {
        talkOffer = false
        offerChoice = nil
        cancelTalkingStart()
    }

    /// Silence goes out in place of the microphone, so the pieces keep coming while Google hears nothing.
    func toggleMute() {
        guard talkLine != nil else { return }
        muted.toggle()
        voice.muted = muted
    }

    /// Ends a start that is still waiting for its line, so it cannot open later.
    private func cancelTalkingStart() {
        guard talkWaiting else { return }
        talkWaiting = false
        pendingChoice = nil
        talkTry += 1
    }

    private func beginTalking() {
        guard talkLine == nil else { return }
        talkWaiting = true
        talkTry += 1
        let mine = talkTry
        let choice = supply.settings.live
        let agentChoice = supply.settings.agent
        pendingChoice = choice
        Task { [weak self] in
            guard let self else { return }
            let web: (any WebLook)?
            let line: any LiveLine
            let handOver: Bool
            do {
                web = await self.supply.web()
                // Ended or changed while the web look-up was being made: don't make the line at all.
                guard mine == self.talkTry, !self.closing else { return }
                let names = await self.namesOnPC()
                guard mine == self.talkTry, !self.closing else { return }
                handOver = await self.supply.handsOver(agentChoice)
                guard mine == self.talkTry, !self.closing else { return }
                line = try await self.supply.live(on: names, web: web != nil, handOver: handOver)
            } catch {
                guard mine == self.talkTry else { return }
                self.talkWaiting = false
                self.pendingChoice = nil
                guard !self.closing else { return }
                self.fail(error.localizedDescription)
                return
            }
            // The person may have ended it or changed something while the line was being made.
            guard mine == self.talkTry else {
                await line.close()
                return
            }
            self.talkWaiting = false
            self.pendingChoice = nil
            guard !self.closing, self.talkLine == nil, self.supply.hasLive, self.supply.settings.live == choice else {
                await line.close()
                return
            }
            self.beginTalking(line, web: web, choice: choice, alone: !handOver)
        }
    }

    /// The games and apps on the PC, so that a live talk hears their names right. The talk does not wait long for them.
    private func namesOnPC() async -> HelperLists? {
        guard let helper else { return nil }
        return await withTaskGroup(of: HelperLists?.self) { group in
            group.addTask { try? await helper.lists() }
            group.addTask { try? await Task.sleep(for: .seconds(1.5)); return nil }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    func beginTalking(_ line: any LiveLine, web lookup: (any WebLook)?, choice: LiveChoice, alone: Bool) {
        // An answer still on its way to the voice would speak over the new talk.
        hush()
        if listening || writing { dropListening() }
        let gate = TalkGate()
        let web = Lookup(web: lookup)
        talkHandsOver = !alone
        let app = Conversation.App(
            start: { [weak self] task, effort in
                guard let self else { return "I can't do that right now." }
                return self.fromVoice { self.drive(task, effort: effort, alone: self.talkAlone) }
            },
            wish: { [weak self] words in guard let self else { return nil }; return self.wishFromTalk(words) },
            busy: { [weak self] in self?.busy ?? false },
            answer: { [weak self] words in self?.answerFromTalk(words) ?? false },
            stop: { [weak self] in self?.stop() },
            play: { [weak self] sound in
                guard let self else { return }
                if !self.voice.play(sound), !self.voice.speaking { self.talkLine?.voicePlayed() }
            },
            hush: { [weak self] in self?.voice.hush() },
            search: { words, news in await web.search(words, news: news) },
            open: { number in await web.open(number) },
            status: { [weak self] in self?.jobStatus() ?? "Nothing is running on the PC." },
            quick: { [weak self] plan in
                guard let self else { return "I can't do that right now." }
                return self.fromVoice { self.quickFromTalk(plan, alone: self.talkAlone) }
            },
            look: { [weak self] in
                guard let self else { return QuickRun.noScreen }
                return await self.lookFromTalk()
            },
            remember: { [weak self] routine in
                guard let self else { return "I can't keep that right now." }
                return self.rememberFromTalk(routine)
            },
            forget: { [weak self] name in
                guard let self else { return "I can't forget that right now." }
                return self.supply.routines.remove(name)
            },
            watch: { [weak self] wish in
                guard let self else { return "I can't watch the screen right now." }
                return self.watchFromTalk(wish)
            },
            unwatch: { [weak self] in
                guard let self else { return "I am not watching anything." }
                return self.unwatchFromTalk()
            },
            watching: { [weak self] in self?.watching != nil },
            rememberOrders: { [weak self] text in
                guard let self else { return }
                self.webOrderTexts.append(text)
                if let hand = self.agentHand { await hand.rememberWebOrders(text) }
            },
            muted: { [weak self] in self?.muted ?? false },
            secretOnScreen: { [weak self] in self?.lastAgentView?.hasSecretField ?? false },
            asking: { [weak self] in self?.waits ?? false },
            watchNow: { [weak self] words in self?.watchFromLive(words) ?? false }
        )
        // The live voice's own box, only with Agent.on and Gemini; otherwise nothing changes.
        let agent: AgentApp? = Agent.on && supply.liveGemini ? makeAgentApp() : nil
        agentApp = agent
        let talk = Conversation(line: line, app: app, agent: agentApp, alone: alone, live: makeLiveSources())
        talk.setLiveWatching(supply.settings.watchesLive)
        talkLine = talk
        lastAgentView = nil
        lastShown = nil
        talkChoice = choice
        talkGate = gate
        muted = false
        voice.muted = false
        speaking = false
        if !busy { onSeat(.shared) }
        Task { [weak self, weak talk] in
            while let self, let talk, self.talkLine === talk { self.warm(); try? await Task.sleep(for: .seconds(30)) }
        }
        talkRun = Task { [weak self, weak talk] in
            guard let self, let talk else { return }
            // A dictation that was just closed may still hold the microphone for a moment.
            _ = await self.ears.stop()
            _ = await self.ears.stopRecording()
            guard !Task.isCancelled, self.talkLine === talk else { return }
            do {
                try await self.voice.start { [gate] sound in gate.feed(sound, to: talk) }
            } catch {
                guard !Task.isCancelled, self.talkLine === talk else { return }
                if self.busy {
                    self.steps.append(Line(text: error.localizedDescription, refused: true))
                } else {
                    self.phase = .answer(error.localizedDescription, good: false)
                }
                self.endTalking()
                return
            }
            // The owner may have ended it while the microphone was starting.
            guard !Task.isCancelled, self.talkLine === talk else {
                if self.talkLine == nil || self.talkLine === talk { self.voice.stop() }
                return
            }
            await talk.run()
            self.talkEnded(talk)
        }
    }

    private func talkEnded(_ talk: Conversation) {
        guard talkLine === talk else { return }
        stopAgent()
        liveWatchLookTask?.cancel()
        Task { [weak self] in await self?.closePeeker() }
        webOrderTexts = []
        talkLine = nil
        talkChoice = nil
        talkHandsOver = false
        aloud = false
        talkRun = nil
        talkGate?.close()
        talkGate = nil
        voice.stop()
        speaking = false
        muted = false
        voice.muted = false
        // Only an ending nobody asked for has a reason worth showing.
        if case .ended(let why) = talk.state, let why, !why.isEmpty {
            fail(why)
        }
        if !busy { onSeat(.bar) }
    }

    /// Shows why something the person asked for did not happen, without stopping a running task.
    private func fail(_ why: String) {
        guard !why.isEmpty else { return }
        if busy {
            steps.append(Line(text: why, refused: true))
            if case .working = phase { phase = .working(why) }
        } else {
            phase = .answer(why, good: false)
        }
    }

    /// The microphone could not be repaired after a device change: end the talk plainly, leaving any task alone.
    private func voiceLost(_ why: String) {
        guard talkLine != nil else { return }
        endTalking()
        fail(why)
    }

    /// The person ended it. A task on the PC goes on as if it had been typed; only the voice stops.
    func endTalking() {
        cancelTalkingStart()
        hush()
        guard let talk = talkLine else { return }
        stopAgent()
        liveWatchLookTask?.cancel()
        Task { [weak self] in await self?.closePeeker() }
        webOrderTexts = []
        talkLine = nil
        lastAgentView = nil
        lastShown = nil
        talkChoice = nil
        talkHandsOver = false
        aloud = false
        talkRun?.cancel()
        talkRun = nil
        // Shut the gate before anything else, so no microphone piece can leave after this returns.
        talkGate?.close()
        talkGate = nil
        voice.stop()
        talk.end()
        speaking = false
        muted = false
        voice.muted = false
        if !busy { onSeat(.bar) }
    }

    /// nil when the running task took the wish; otherwise the sentence why it could not, like while it waits.
    private func wishFromTalk(_ words: String) -> String? {
        let clean = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busy else { return "Not done: there is no task to change." }
        if reply != nil { return "Not done: the question comes first." }
        if approval != nil { return aloud ? "Not done: the owner has to answer the question first." : "Not done: the owner must press Go ahead or Stop here in the bar first." }
        switch phase {
        case .question: return "Not done: the question comes first."
        case .approve: return aloud ? "Not done: the owner has to answer the question first." : "Not done: the owner must press Go ahead or Stop here in the bar first."
        default: break
        }
        guard !clean.isEmpty else { return "Not done: say what to change." }
        news.append(clean)
        additions.append(clean)
        tell("You said: \(clean)")
        return nil
    }

    private func answerFromTalk(_ words: String) -> Bool {
        if let waiting = reply, case .question = phase {
            reply = nil
            text = ""
            phase = .working("Carrying on")
            resumeAfterAnswer()
            waiting.resume(returning: words)
            return true
        }
        return false
    }

    /// Keeps a routine the live voice taught, when remembering is on in the settings.
    /// A routine kept in this talk is known to this talk already: the voice kept it itself, so no rules change.
    func rememberFromTalk(_ routine: Routine) -> String {
        guard remembers else { return "Not done: remembering is switched off in the settings." }
        return supply.routines.keep(routine)
    }

    /// Quitting closes the microphone, the voice and any running task.
    func shutdown() {
        closing = true
        stopEverything()
    }

    /// Also what is only about to start: a conversation that still connects, an answer that is still looked up.
    func stopEverything() {
        hush()
        quickID += 1
        cancelTalkingStart()
        dropListening()
        endTalking()
        endWatchQuietly()
        stop()
    }

    // MARK: Asking

    private func ask(_ words: String) {
        runMode = .ask
        guard supply.isReady else {
            showMissing(Self.notReady)
            return
        }
        text = ""
        steps = []
        todo = []
        tokens = 0
        why = nil
        phase = .working("Thinking")
        run = Task { [weak self] in
            guard let self else { return }
            let said: String
            do {
                said = try await Knowledge.answer(words, before: self.talk, supply: self.supply)
                try Task.checkCancellation()
            } catch is CancellationError {
                self.run = nil
                self.why = nil
                self.phase = .idle
                self.endChain()
                return
            } catch PilotError.noKey where !Task.isCancelled {
                self.run = nil
                self.why = nil
                self.showMissing(PilotError.noKey.localizedDescription)
                return
            } catch {
                self.run = nil
                self.why = nil
                self.phase = Task.isCancelled ? .idle : .answer(error.localizedDescription, good: false)
                self.endChain()
                return
            }
            self.run = nil
            self.talk.append((words, said))
            let answer = said.isEmpty ? "I have no answer to that." : said
            self.phase = .answer(answer, good: !said.isEmpty)
            self.sayAloud(answer)
            self.endChain()
        }
    }

    /// After supply.update: a running task goes on with what it had; a conversation cannot change company.
    func settingsChanged() {
        settingsRevision += 1
        if talkOffer, !supply.hasLive || offerChoice != supply.settings.live {
            talkOffer = false
            offerChoice = nil
        }
        if talkLine != nil, !supply.hasLive || talkChoice != supply.settings.live {
            endTalking()
        }
        if let talkLine {
            talkLine.setLiveWatching(supply.settings.watchesLive)
            if !supply.settings.watchesLive {
                liveWatchLookTask?.cancel()
                Task { [weak self] in await self?.closePeeker() }
            }
        }
        if talkWaiting, !supply.hasLive || pendingChoice != supply.settings.live {
            cancelTalkingStart()
        }
    }

    func clear() {
        guard !busy else { return }
        hush()
        quickID += 1
        cancelTalkingStart()
        phase = .idle
        steps = []
        todo = []
        agentGate = nil
        agentHand = nil
        lastAgentView = nil
        lastShown = nil
        agentRunning = false
        talk = []
        talkOffer = false
        offerChoice = nil
        watchLine = nil
    }

    /// Not while something waits for the person or the microphone is in use.
    var mayHide: Bool {
        if listening || writing { return false }
        switch phase {
        case .approve, .question: return false
        default: return true
        }
    }

    /// Hides the bar and stops reading aloud.
    func hide() {
        guard mayHide else { return }
        hush()
        quickID += 1
        onHide()
    }

    /// For pictures of every state without a PC, a connection or a microphone.
    func pretend(_ phase: Phase, steps: [String] = [], gaze: CGPoint = .zero, mode: Mode = .pc, text: String = "", tokens: Int = 0, open: Bool = false, heard: String? = nil, writing: Bool = false, link: Link = .none, offerTalk: Bool = false, talk: TalkPretend? = nil) {
        pretending = true
        defer { pretending = false }
        self.link = link
        listening = heard != nil
        self.writing = writing
        heardWords = heard ?? ""
        self.phase = phase; self.steps = steps.map { Line(text: $0) }; self.todo = []; self.agentRunning = false; self.gaze = gaze; self.mode = mode; self.runMode = mode; self.text = text; self.tokens = tokens; showSteps = open
        endTalking()
        pretendLine?.finish()
        pretendLine = nil
        talkRun = nil
        talkOffer = offerTalk
        guard let talk else { return }
        let line = PretendLine()
        if talk.state != .connecting {
            line.push(.ready)
            if !talk.heard.isEmpty { line.push(.heard(talk.heard)) }
            if !talk.said.isEmpty { line.push(.said(talk.said)) }
        }
        let conversation = Conversation(line: line, app: Conversation.App(busy: { false }))
        talkLine = conversation
        pretendLine = line
        speaking = talk.speaking
        muted = talk.muted
        voice.muted = talk.muted
        Task { await conversation.run() }
    }
}

/// What the model needs of the watcher on the PC's screen. The real one is `Watcher`; tests put their own in.
@MainActor protocol WatchLoop: AnyObject {
    var wish: WatchWish? { get }
    func start(_ wish: WatchWish) -> String
    @discardableResult func stop() -> String
}

extension Watcher: WatchLoop {}

/// The first of two answers wins; a late one is dropped.
@MainActor
private final class LookGate {
    private var waiting: CheckedContinuation<String, Never>?
    private var result: String?

    func offer(_ line: String) {
        guard result == nil else { return }
        result = line
        let wait = waiting
        waiting = nil
        wait?.resume(returning: line)
    }

    func wait() async -> String {
        if let result { return result }
        return await withCheckedContinuation { waiting = $0 }
    }
}

/// Lets the quick answer come at most once: the answer or the 250 ms, whichever is first.
@MainActor
private final class QuickWait {
    private var wait: CheckedContinuation<QuickAnswer?, Never>?
    private var lookup: Task<Void, Never>?

    init(_ wait: CheckedContinuation<QuickAnswer?, Never>) { self.wait = wait }

    func hold(_ task: Task<Void, Never>) { lookup = task }

    func finish(_ answer: QuickAnswer?) {
        guard let wait else { return }
        self.wait = nil
        // The answer came too late; stop waiting for it in the background too.
        if answer == nil { lookup?.cancel() }
        lookup = nil
        wait.resume(returning: answer)
    }
}

/// One held stream connection for the live watcher's small grey peeks while no job has a turn open.
/// It sends no input, asks for a small picture each time, and lets go when a turn of its own begins.
private actor PeekLine {
    private var line: StreamLine?
    private var pid: Int32 = 0
    private var finished = false
    private var peeking = false

    func peek(pid: Int32) async -> LiveWatchCore.Sample? {
        guard !finished, !peeking else { return nil }
        peeking = true
        defer { peeking = false }
        if line == nil || self.pid != pid {
            await close()
            guard let made = try? StreamLine(pid: pid) else { return nil }
            do {
                _ = try await made.begin()
            } catch {
                await made.close()
                return nil
            }
            line = made
            self.pid = pid
        }
        guard !finished, let line else { return nil }
        do {
            let picture = try await line.look(maxWidth: LiveWatchCore.width, quality: 0.6)
            guard picture.age >= 0, picture.age <= 2000,
                  let source = CGImageSourceCreateWithData(picture.jpeg as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let grey = LiveWatchCore.grey(of: image) else { return nil }
            return LiveWatchCore.Sample(grey: grey, age: .milliseconds(picture.age))
        } catch {
            await close()
            return nil
        }
    }

    /// Lets the stream go for good. A peek on its way ends first, so it cannot leave a connection behind.
    func finish() async {
        finished = true
        for _ in 0..<150 where peeking { try? await Task.sleep(for: .milliseconds(20)) }
        await close()
    }

    private func close() async {
        guard let old = line else { return }
        line = nil
        pid = 0
        try? await old.end()
        await old.close()
    }
}

/// Which of two came first: the step's own result, or the screen changing while she waited.
@MainActor private final class WaitRace {
    private var state = 0
    func claimStep() -> Bool {
        guard state == 0 else { return false }
        state = 1
        return true
    }
    func claimEarly() -> Bool {
        guard state == 0 else { return false }
        state = 2
        return true
    }
}

/// Shuts the microphone's door as soon as a conversation ends. The audio thread may be between two pieces.
private final class TalkGate: @unchecked Sendable {
    private let open = OSAllocatedUnfairLock(initialState: true)

    func feed(_ sound: Data, to talk: Conversation) {
        open.withLock { isOpen in
            if isOpen { talk.hears(sound) }
        }
    }

    func close() { open.withLock { $0 = false } }
}

/// A wire that only plays back what a picture needs. No socket, no key.
final class PretendLine: LiveLine, @unchecked Sendable {
    private let stream: AsyncThrowingStream<LiveEvent, any Error>
    private let continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation

    init() {
        let (stream, continuation) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
        self.stream = stream
        self.continuation = continuation
    }

    func start() async -> AsyncThrowingStream<LiveEvent, any Error> { stream }
    func send(sound: Data) async {}
    func tell(_ text: String) async {}
    func answer(id: String, name: String, result: String, when: String) async {}
    func close() async { finish() }
    func push(_ event: LiveEvent) { continuation.yield(event) }
    func finish() { continuation.finish() }
}
