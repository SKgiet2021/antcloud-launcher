import Foundation
import Network
import Testing
@testable import VegaKit

// MARK: - Helpers

/// A grey picture the size of a peek, with boxes painted straight in its pixels.
private struct Screen {
    static let w = LiveWatchCore.width
    static let h = LiveWatchCore.height
    var grey: [UInt8]
    init(_ fill: UInt8 = 200) { grey = [UInt8](repeating: fill, count: Screen.w * Screen.h) }
    mutating func box(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ value: UInt8) {
        let x0 = max(0, min(Screen.w, x)), x1 = max(0, min(Screen.w, x + width))
        let y0 = max(0, min(Screen.h, y)), y1 = max(0, min(Screen.h, y + height))
        guard x0 < x1, y0 < y1 else { return }
        for yy in y0..<y1 {
            let row = yy * Screen.w
            for xx in x0..<x1 { grey[row + xx] = value }
        }
    }
    func sample(age: Duration = .zero) -> LiveWatchCore.Sample { .init(grey: grey, age: age) }
}


/// A box around the pure core so tests can feed peeks inside `#expect`.
private final class CoreBox {
    var core = LiveWatchCore()
    func see(_ screen: Screen, at time: ContinuousClock.Instant) -> LiveWatchCore.Decision {
        core.see(screen.sample(), at: time)
    }
    func see(_ sample: LiveWatchCore.Sample, at time: ContinuousClock.Instant) -> LiveWatchCore.Decision {
        core.see(sample, at: time)
    }
}

private final class BudgetBox {
    var budget = LiveWatchBudget()
    @discardableResult func allow(at time: ContinuousClock.Instant) -> Bool { budget.allowLive(at: time) }
    @discardableResult func tokens(at time: ContinuousClock.Instant) -> Int { budget.tokens(at: time) }
    @discardableResult func audio(at time: ContinuousClock.Instant) -> Int { budget.audioTokens(at: time) }
    func record(at time: ContinuousClock.Instant, tokens: Int, picture: Bool, live: Bool = false) {
        budget.record(at: time, tokens: tokens, picture: picture, live: live)
    }
    func talkOpened(at time: ContinuousClock.Instant) { budget.talkOpened(at: time) }
}

private func dialogScreen(_ value: UInt8 = 60) -> Screen {
    var s = Screen(200)
    s.box(150, 60, 150, 105, value)
    return s
}

// MARK: - Pure core

@Suite("Live watch core")
struct LiveWatchCoreTests {
    @Test func aDialogAppearsAndStandsStill() {
        let t = ContinuousClock.now
        let core = CoreBox()
        let a = Screen(200), b = dialogScreen()
        #expect(core.see(a, at: t) == .none)
        #expect(core.see(a, at: t + .milliseconds(250)) == .none)
        #expect(core.see(b, at: t + .milliseconds(500)) == .none)
        #expect(core.see(b, at: t + .milliseconds(750)) == .none)
        #expect(core.see(b, at: t + .milliseconds(1000)) == .none)
        let decided = core.see(b, at: t + .milliseconds(1250))
        guard case .matters(let change) = decided else {
            Issue.record("a dialog that stood still 0.6 s must matter, got \(decided)")
            return
        }
        #expect(change.kind == .window)
        #expect(change.area.minX >= 0.29 && change.area.maxX <= 0.66)
        #expect(change.area.minY >= 0.2 && change.area.maxY <= 0.63)
        // The same still screen does not matter twice.
        #expect(core.see(b, at: t + .milliseconds(1500)) == .none)
    }

    @Test func aPageThatFinishedLoadingMattersAfterItStandsStill() {
        let t = ContinuousClock.now
        let core = CoreBox()
        #expect(core.see(Screen(200), at: t) == .none)
        let frames: [UInt8] = [40, 160, 40, 160, 40]
        for (i, value) in frames.enumerated() {
            let decided = core.see(Screen(value), at: t + .milliseconds(250 * (i + 1)))
            #expect(decided == .none || decided == .rest, "moving screen must not matter yet at frame \(i)")
        }
        // The whole screen moved for a second, so it became lively and watching rests.
        #expect(core.core.resting)
        #expect(core.see(Screen(40), at: t + .milliseconds(1500)) == .rest)
        for ms in stride(from: 1750, through: 4250, by: 250) {
            #expect(core.see(Screen(40), at: t + .milliseconds(ms)) == .rest, "still lively at \(ms) ms")
        }
        let decided = core.see(Screen(40), at: t + .milliseconds(4500))
        guard case .matters(let change) = decided else {
            Issue.record("a loaded page must matter once the lively area was still 3 s, got \(decided)")
            return
        }
        #expect(change.kind == .loaded)
        #expect(core.see(Screen(40), at: t + .milliseconds(4750)) == .none)
    }

    @Test func aPlayingVideoNeverMattersUntilItHasBeenStillForThreeSeconds() {
        let t = ContinuousClock.now
        let core = CoreBox()
        #expect(core.see(Screen(200), at: t) == .none)
        var frame = Screen(40)
        var rested = false
        for (i, ms) in stride(from: 250, through: 3000, by: 250).enumerated() {
            frame = Screen(i % 2 == 0 ? 40 : 160)
            let decided = core.see(frame, at: t + .milliseconds(ms))
            if case .matters = decided { Issue.record("a playing video must not matter at \(ms) ms") }
            if decided == .rest { rested = true }
        }
        #expect(rested)
        #expect(core.core.resting)
        // Paused: lively for 3 s more, and then the paused frame matters.
        for ms in stride(from: 3250, through: 6000, by: 250) {
            #expect(core.see(frame, at: t + .milliseconds(ms)) == .rest, "still lively at \(ms) ms")
        }
        let decided = core.see(frame, at: t + .milliseconds(6250))
        guard case .matters = decided else {
            Issue.record("a video still for 3 s must matter, got \(decided)")
            return
        }
    }

    @Test func caretPointerAndClockNeverMatter() {
        let t = ContinuousClock.now
        let core = CoreBox()
        #expect(core.see(Screen(200), at: t) == .none)
        for (i, ms) in stride(from: 250, through: 3000, by: 250).enumerated() {
            var s = Screen(200)
            if i % 2 == 0 { s.box(100, 100, 2, 8, 30) }
            s.box(i % 2 == 0 ? 300 : 312, 150, 5, 7, 30)
            s.box(420, 256, 40, 10, i % 2 == 0 ? 230 : 170)
            #expect(core.see(s, at: t + .milliseconds(ms)) == .none, "noise mattered at \(ms) ms")
        }
        #expect(!core.core.resting)
        // None of it counts as the screen moving: peeks stay calm.
        #expect(core.core.peekInterval == LiveWatchCore.calmPeek)
    }

    @Test func aSmallSpinnerNeverMatters() {
        let t = ContinuousClock.now
        let core = CoreBox()
        #expect(core.see(Screen(200), at: t) == .none)
        for (i, ms) in stride(from: 250, through: 3000, by: 250).enumerated() {
            var s = Screen(200)
            let shift = (i % 3) * 4
            s.box(200 + shift, 100 + shift, 10, 10, 40)
            let decided = core.see(s, at: t + .milliseconds(ms))
            if case .matters = decided { Issue.record("a spinner must not matter at \(ms) ms") }
        }
        #expect(!core.core.resting)
    }

    @Test func scrollThenStillMatters() {
        let t = ContinuousClock.now
        let core = CoreBox()
        #expect(core.see(Screen(200), at: t) == .none)
        var first = Screen(200)
        first.box(0, 60, 480, 150, 120)
        var second = Screen(200)
        second.box(0, 60, 480, 150, 180)
        #expect(core.see(first, at: t + .milliseconds(250)) == .none)
        #expect(core.see(second, at: t + .milliseconds(500)) == .none)
        #expect(core.see(first, at: t + .milliseconds(750)) == .none)
        #expect(core.see(first, at: t + .milliseconds(1000)) == .none)
        #expect(core.see(first, at: t + .milliseconds(1250)) == .none)
        let decided = core.see(first, at: t + .milliseconds(1500))
        guard case .matters(let change) = decided else {
            Issue.record("scrolling that stopped must matter, got \(decided)")
            return
        }
        #expect(change.area.minY >= 0.2 && change.area.maxY <= 0.8)
    }

    @Test func aChangeBackToWhatSheKnowsDoesNotMatter() {
        let t = ContinuousClock.now
        let core = CoreBox()
        let a = Screen(200), b = dialogScreen(), c = dialogScreen()
        core.core.knows(a.grey)
        #expect(core.see(a, at: t) == .none)
        #expect(core.see(b, at: t + .milliseconds(250)) == .none)
        // Back to the screen she already has, before it ever stood still.
        #expect(core.see(a, at: t + .milliseconds(500)) == .none)
        #expect(core.see(a, at: t + .milliseconds(750)) == .none)
        #expect(core.see(a, at: t + .milliseconds(1000)) == .none)
        // A dialog that stays does matter.
        #expect(core.see(c, at: t + .milliseconds(1250)) == .none)
        #expect(core.see(c, at: t + .milliseconds(1500)) == .none)
        #expect(core.see(c, at: t + .milliseconds(1750)) == .none)
        let decided = core.see(c, at: t + .milliseconds(2000))
        guard case .matters = decided else {
            Issue.record("a new dialog must matter, got \(decided)")
            return
        }
    }

    @Test func staleOrBrokenSamplesAreIgnored() {
        let t = ContinuousClock.now
        let core = CoreBox()
        let a = Screen(200)
        #expect(core.see(a, at: t) == .none)
        #expect(core.see(Screen(40).sample(age: .seconds(3)), at: t + .milliseconds(250)) == .none)
        #expect(core.see(.init(grey: [1, 2, 3]), at: t + .milliseconds(500)) == .none)
        // Nothing moved state: the next real change is the first one.
        #expect(core.see(Screen(40), at: t + .milliseconds(750)) == .none)
        #expect(core.see(Screen(40), at: t + .milliseconds(1250)) == .none)
        let decided = core.see(Screen(40), at: t + .milliseconds(1500))
        guard case .matters = decided else {
            Issue.record("the real change must still matter, got \(decided)")
            return
        }
    }

    @Test func peeksAreFastWhileTheScreenMovedInTheLastTenSeconds() {
        let t = ContinuousClock.now
        let core = CoreBox()
        let a = Screen(200), b = dialogScreen()
        #expect(core.see(a, at: t) == .none)
        #expect(core.core.peekInterval == .seconds(1))
        #expect(core.see(b, at: t + .milliseconds(250)) == .none)
        #expect(core.core.peekInterval == .milliseconds(250))
        _ = core.see(b, at: t + .milliseconds(250 + 9999))
        #expect(core.core.peekInterval == .milliseconds(250))
        _ = core.see(b, at: t + .milliseconds(250 + 10001))
        #expect(core.core.peekInterval == .seconds(1))
    }

    @Test func aLivelyAreaIsLeftOutWhileADialogElsewhereStillMatters() {
        let t = ContinuousClock.now
        let core = CoreBox()
        func video(_ i: Int) -> Screen {
            var s = Screen(200)
            s.box(0, 0, 180, 270, i % 2 == 0 ? 60 : 160)
            return s
        }
        #expect(core.see(Screen(200), at: t) == .none)
        for (i, ms) in stride(from: 250, through: 1000, by: 250).enumerated() {
            #expect(core.see(video(i), at: t + .milliseconds(ms)) == .none)
        }
        var withDialog = video(4)
        withDialog.box(270, 75, 150, 105, 60)
        // At 1250 the moving area turns lively (1 s of movement) and the dialog appears.
        #expect(core.see(withDialog, at: t + .milliseconds(1250)) == .none)
        #expect(!core.core.resting)
        for (i, ms) in [(5, 1500), (6, 1750)] {
            var frame = video(i)
            frame.box(270, 75, 150, 105, 60)
            #expect(core.see(frame, at: t + .milliseconds(ms)) == .none)
        }
        var frame = video(7)
        frame.box(270, 75, 150, 105, 60)
        let decided = core.see(frame, at: t + .milliseconds(2000))
        guard case .matters(let change) = decided else {
            Issue.record("a still dialog beside a moving video must matter, got \(decided)")
            return
        }
        #expect(change.area.minX >= 0.55 && change.area.maxX <= 0.88)
        #expect(change.area.minY >= 0.27 && change.area.maxY <= 0.68)
    }

    @Test func aLivelyAreaCountsAgainAfterItWasStillForThreeSeconds() {
        let t = ContinuousClock.now
        let core = CoreBox()
        #expect(core.see(Screen(200), at: t) == .none)
        var last = Screen(200)
        for (i, ms) in stride(from: 250, through: 2000, by: 250).enumerated() {
            var s = Screen(200)
            s.box(0, 0, 180, 270, i % 2 == 0 ? 60 : 160)
            last = s
            let decided = core.see(s, at: t + .milliseconds(ms))
            if case .matters = decided { Issue.record("a moving area must not matter at \(ms) ms") }
        }
        for ms in stride(from: 2250, through: 5000, by: 250) {
            #expect(core.see(last, at: t + .milliseconds(ms)) == .none, "still lively at \(ms) ms")
        }
        let decided = core.see(last, at: t + .milliseconds(5250))
        guard case .matters(let change) = decided else {
            Issue.record("a lively area still for 3 s must count again, got \(decided)")
            return
        }
        #expect(change.area.maxX <= 0.4)
    }
}

// MARK: - Budget

@Suite("Live watch budget")
struct LiveWatchBudgetTests {
    @Test func livePicturesWaitTwoSeconds() {
        let t = ContinuousClock.now
        let budget = BudgetBox()
        #expect(budget.allow(at: t))
        budget.record(at: t, tokens: LiveWatchBudget.pictureTokens, picture: true, live: true)
        #expect(!budget.allow(at: t + .milliseconds(1999)))
        #expect(budget.allow(at: t + .seconds(2)))
    }

    @Test func atMostTwelvePicturesAMinuteTogetherWithSpeech() {
        let t = ContinuousClock.now
        let budget = BudgetBox()
        for i in 0..<11 {
            budget.record(at: t + .seconds(Double(i) / 10), tokens: LiveWatchBudget.pictureTokens, picture: true)
        }
        #expect(budget.allow(at: t + .seconds(5)))
        budget.record(at: t + .seconds(5), tokens: LiveWatchBudget.pictureTokens, picture: true, live: true)
        #expect(!budget.allow(at: t + .seconds(10)))
        // The oldest speech picture leaves the window after a minute.
        #expect(budget.allow(at: t + .seconds(60)))
    }

    @Test func audioCountsThirtyTwoTokensASecond() {
        let t = ContinuousClock.now
        let budget = BudgetBox()
        #expect(budget.audio(at: t) == 0)
        budget.talkOpened(at: t)
        #expect(budget.audio(at: t + .seconds(10)) == 320)
        #expect(budget.audio(at: t + .seconds(60)) == 1920)
        #expect(budget.audio(at: t + .seconds(120)) == 1920)
        #expect(budget.tokens(at: t + .seconds(60)) == 1920)
    }

    @Test func livePicturesPauseAboveFortyFiveThousandTokens() {
        let t = ContinuousClock.now
        let budget = BudgetBox()
        budget.talkOpened(at: t)
        budget.record(at: t + .seconds(30), tokens: 43_080, picture: true)
        let now = t + .seconds(60)
        #expect(budget.tokens(at: now) == 45_000)
        #expect(budget.allow(at: now))
        budget.record(at: now, tokens: 1, picture: false)
        #expect(budget.tokens(at: now) == 45_001)
        #expect(!budget.allow(at: now + .seconds(2)))
        // A minute after the big spend it leaves the window and live pictures go on.
        #expect(budget.allow(at: t + .seconds(91)))
    }
}

// MARK: - Gates, sending and words

@MainActor private final class WatchBox {
    var now = ContinuousClock.now
    var gates = LiveWatchGates()
    var deskState = LiveDeskState()
    var sample: LiveWatchCore.Sample?
    var peekCalls = 0
    var lookResult: LiveLook? = LiveLook(jpeg: Data([1, 2, 3]), list: "In front: Notes.\n1 button OK @10,20", window: "Notes", words: ["Saved", "notes"])
    var lookCalls = 0
    var duringLook: (() -> Void)?
    var sent: [(jpeg: Data, list: String)] = []
    var nudges: [String] = []
    var watched: [[String]] = []
    var watchMet = false
    var wakeWaits = 0
    var changedSinceCalls = 0
    var nudgeText: String? = "The screen changed by itself."

    lazy var watch = LiveWatch(
        clock: { [unowned self] in self.now },
        sleep: { _ in },
        gates: { [unowned self] in self.gates },
        peek: { [unowned self] in self.peekCalls += 1; return self.sample },
        look: { [unowned self] in
            self.lookCalls += 1
            self.duringLook?()
            return self.lookResult
        },
        send: { [unowned self] jpeg, list in self.sent.append((jpeg, list)) },
        nudge: { [unowned self] text in self.nudges.append(text) },
        watchNow: { [unowned self] words in self.watched.append(words); return self.watchMet },
        desk: { [unowned self] in self.deskState },
        wakeWait: { [unowned self] in self.wakeWaits += 1; return true },
        deskNudge: { [unowned self] _ in self.nudgeText },
        changedSince: { [unowned self] in self.changedSinceCalls += 1 }
    )

    func advance(_ ms: Int) { now = now + .milliseconds(ms) }

    func tick(with screen: Screen) async {
        sample = screen.sample()
        await watch.tick()
    }

    /// A changed screen that then stands still 0.6 s, in three ticks of the fake clock.
    func driveMatters() async {
        let a = Screen(200), b = dialogScreen()
        await tick(with: a)
        advance(250)
        await tick(with: b)
        advance(750)
        await tick(with: b)
    }
}

@Suite("Live watch gates and sending")
@MainActor
struct LiveWatchGatesTests {
    @Test func reconnectDiscardsALookAlreadyInFlight() async throws {
        let box = WatchBox(), gate = DeskGate()
        let watch = LiveWatch(clock: { box.now }, gates: { box.gates }, peek: { box.sample }, look: {
            await gate.wait()
            return box.lookResult
        }, send: { box.sent.append(($0, $1)) }, nudge: { box.nudges.append($0) })
        box.sample = Screen(200).sample()
        await watch.tick()
        box.advance(250)
        box.sample = dialogScreen().sample()
        await watch.tick()
        box.advance(750)
        let reading = Task { await watch.tick() }
        try await until { gate.waiting }
        watch.reset()
        gate.open()
        await reading.value
        #expect(box.sent.isEmpty)
        #expect(watch.pendingLook == nil)
    }

    @Test func oneFullLookGoesOutSilently() async {
        let box = WatchBox()
        box.nudgeText = nil
        await box.driveMatters()
        #expect(box.peekCalls == 3)
        #expect(box.lookCalls == 1)
        #expect(box.sent.count == 1)
        #expect(box.sent.first?.jpeg == box.lookResult?.jpeg)
        #expect(box.sent.first?.list == box.lookResult?.list)
        #expect(box.nudges.isEmpty)
        #expect(box.watch.sentLive == 1)
        // Still the same screen: nothing more goes out.
        box.advance(250)
        await box.tick(with: dialogScreen())
        #expect(box.lookCalls == 1 && box.sent.count == 1)
    }

    @Test func aReconnectOrAnAnswerDuringALookDropsTheOldPicture() async {
        for reconnect in [true, false] {
            let box = WatchBox()
            box.duringLook = { [unowned box] in
                if reconnect { box.watch.reset() } else { box.watch.pictureSent() }
            }
            await box.driveMatters()
            #expect(box.lookCalls == 1)
            #expect(box.sent.isEmpty && box.nudges.isEmpty && box.watched.isEmpty)
            #expect(box.watch.pendingLook == nil)
        }
    }

    @Test func aLookInterruptedBySpeechIsRecheckedBeforeItGoesOut() async {
        let box = WatchBox()
        box.duringLook = { [unowned box] in box.gates.quiet = false }
        await box.driveMatters()
        #expect(box.sent.isEmpty)
        box.duringLook = nil
        box.gates.quiet = true
        box.lookResult = LiveLook(jpeg: Data([4]), list: "New window")
        box.advance(3000)
        await box.tick(with: Screen(100))
        #expect(box.sent.map(\.list) == ["New window"])
    }

    @Test func quietFalseKeepsTheNewestLookAndSendsWhenQuiet() async {
        let box = WatchBox()
        box.nudgeText = nil
        box.gates.quiet = false
        await box.driveMatters()
        #expect(box.lookCalls == 0 && box.sent.isEmpty)
        #expect(box.watch.pending != nil)
        // While nobody may be sent to, the screen changes again.
        var c = Screen(200)
        c.box(60, 60, 150, 105, 60)
        box.advance(250)
        await box.tick(with: c)
        box.advance(750)
        await box.tick(with: c)
        #expect(box.sent.isEmpty)
        box.gates.quiet = true
        await box.tick(with: c)
        #expect(box.lookCalls == 1)
        #expect(box.sent.count == 1)
        #expect(box.watch.pending == nil)
    }

    @Test func mutedOwnerTurnApprovalAnswerAndHerStepHoldTheSend() async {
        for gate in ["muted", "ownerTurn", "approvalOpen", "answerOpen", "sinceStep"] {
            let box = WatchBox()
            box.nudgeText = nil
            switch gate {
            case "muted": box.gates.muted = true
            case "ownerTurn": box.gates.ownerTurn = true
            case "approvalOpen": box.gates.approvalOpen = true
            case "answerOpen": box.gates.answerOpen = true
            default: box.gates.sinceStep = .milliseconds(900)
            }
            await box.driveMatters()
            #expect(box.lookCalls == 0, "\(gate) must hold the look")
            #expect(box.sent.isEmpty, "\(gate) must hold the send")
            #expect(box.watch.pending != nil, "\(gate) must keep the change")
            switch gate {
            case "muted": box.gates.muted = false
            case "ownerTurn": box.gates.ownerTurn = false
            case "approvalOpen": box.gates.approvalOpen = false
            case "answerOpen": box.gates.answerOpen = false
            default: box.gates.sinceStep = .seconds(2)
            }
            box.advance(250)
            await box.tick(with: dialogScreen())
            #expect(box.sent.count == 1, "\(gate) lifted must send")
        }
    }

    @Test func noPeekWhenTheTalkIsClosedOrThePictureIsOld() async {
        let box = WatchBox()
        box.gates.talkOpen = false
        await box.tick(with: Screen(200))
        #expect(box.peekCalls == 0)
        box.gates.talkOpen = true
        box.advance(250)
        box.sample = Screen(40).sample(age: .seconds(3))
        await box.watch.tick()
        #expect(box.sent.isEmpty)
        #expect(box.watch.core.peekInterval == .seconds(1))
    }

    @Test func aWatchWishReadsTheWordsTheLookFound() {
        let wish = WatchWish(what: "the download is finished", words: "Download complete")
        #expect(WatchWords.meets(wish, words: ["Progress 40%", "Download", "complete"]))
        #expect(WatchWords.meets(wish, words: ["download complete!"]))
        #expect(!WatchWords.meets(wish, words: ["Downloading"]))
        #expect(!WatchWords.meets(WatchWish(what: "gone", words: "Download complete", gone: true), words: ["Nothing here"]))
    }

    @Test func aSecretLookIsNeverSent() async {
        let box = WatchBox()
        box.nudgeText = nil
        box.lookResult = LiveLook(jpeg: Data([1]), list: "1 field Password", secret: true)
        await box.driveMatters()
        #expect(box.lookCalls == 1)
        #expect(box.sent.isEmpty)
        #expect(box.watch.pendingLook == nil)
    }

    @Test func aRunningStepKeepsOnlyChangedSince() async {
        let box = WatchBox()
        box.deskState = LiveDeskState(busy: true, waitActive: false)
        await box.driveMatters()
        #expect(box.lookCalls == 0 && box.sent.isEmpty)
        #expect(box.changedSinceCalls >= 1)
        // Noted until her answer went out with a picture of its own.
        #expect(box.watch.pending != nil)
        box.watch.pictureSent()
        #expect(box.watch.pending == nil)
    }

    @Test func aLookThatGaveNothingIsTriedAgainLaterButNotForEver() async {
        let box = WatchBox()
        box.nudgeText = nil
        box.lookResult = nil
        await box.driveMatters()
        #expect(box.lookCalls == 1 && box.watch.pending != nil)
        await box.watch.tick()
        #expect(box.lookCalls == 1, "not at once")
        for _ in 0..<6 {
            box.now = box.now + .seconds(7)
            await box.watch.tick()
        }
        #expect(box.lookCalls == LiveWatch.emptyLooksMost)
        #expect(box.watch.pending == nil)
        #expect(box.sent.isEmpty)
    }

    @Test func aDialogShownBetweenPeeksStillCountsWhenItCloses() async {
        let box = WatchBox()
        let plain = Screen(200)
        await box.tick(with: plain)
        box.watch.pictureSent(dialogScreen().grey)
        box.advance(250)
        await box.tick(with: plain)
        box.advance(750)
        await box.tick(with: plain)
        #expect(box.sent.count == 1)
    }

    @Test func aChangeAfterTheAnswersPictureStaysNoted() async {
        let box = WatchBox()
        box.deskState = LiveDeskState(busy: true, waitActive: false)
        await box.driveMatters()
        #expect(box.watch.pending != nil)
        // The answer carried the screen from before the change: she still needs the new one.
        box.watch.pictureSent(Screen(200).sample().grey)
        #expect(box.watch.pending != nil)
        // The answer carried the screen as it is now.
        box.watch.pictureSent(dialogScreen().sample().grey)
        #expect(box.watch.pending == nil)
    }

    @Test func anActWaitIsWokenInsteadOfASilentSend() async {
        let box = WatchBox()
        box.deskState = LiveDeskState(busy: true, waitActive: true)
        await box.driveMatters()
        #expect(box.wakeWaits == 1)
        #expect(box.lookCalls == 0 && box.sent.isEmpty)
        #expect(box.watch.pending == nil)
    }

    @Test func aWatchWishIsCheckedAtOnceWithoutAWordToHer() async {
        let box = WatchBox()
        box.watchMet = true
        await box.driveMatters()
        #expect(box.watched == [box.lookResult?.words ?? []])
        #expect(box.sent.count == 1)
        #expect(box.nudges.isEmpty)
    }

    @Test func aJobGetsAWordAndNoJobStaysQuiet() async {
        let box = WatchBox()
        box.nudgeText = "The screen changed by itself."
        await box.driveMatters()
        #expect(box.nudges == ["The screen changed by itself."])
        #expect(box.watch.nudges == 1)

        let quiet = WatchBox()
        quiet.nudgeText = nil
        await quiet.driveMatters()
        #expect(quiet.nudges.isEmpty)
        #expect(quiet.sent.count == 1)
    }

    @Test func twoLivePicturesWaitAtLeastTwoSeconds() async {
        let box = WatchBox()
        box.nudgeText = nil
        await box.driveMatters()
        #expect(box.sent.count == 1)
        let sentAt = box.now
        // A second change one second later is decided but cannot go out yet.
        var c = Screen(200)
        c.box(60, 60, 150, 105, 60)
        box.advance(250)
        await box.tick(with: c)
        box.advance(750)
        await box.tick(with: c)
        #expect(box.sent.count == 1)
        #expect(box.watch.pending != nil || box.now - sentAt < .seconds(2))
        box.advance(1000)
        await box.tick(with: c)
        #expect(box.sent.count == 2)
    }

    @Test func theMinuteBudgetCountsPicturesAlreadySentToHer() async {
        let box = WatchBox()
        box.nudgeText = nil
        // Eleven speech pictures just went out: one more live picture fits, the next does not.
        for _ in 0..<11 {
            box.now = box.now + .milliseconds(1)
            box.watch.noteTokens(LiveWatchBudget.pictureTokens, picture: true)
        }
        await box.driveMatters()
        #expect(box.sent.count == 1)
        var c = Screen(200)
        c.box(60, 60, 150, 105, 60)
        box.advance(2250)
        await box.tick(with: c)
        box.advance(750)
        await box.tick(with: c)
        #expect(box.sent.count == 1)
        #expect(box.watch.pending != nil)
    }
}

// MARK: - Live looks in the desk

@Suite("Live looks in the desk")
@MainActor
struct LiveDeskTests {
    private let liveLook = LiveLook(jpeg: Data([9, 9]), list: "In front: Notes.\n1 button Save @10,20", window: "Notes")

    @Test func anAdoptedLookIsHerNewestViewForFinish() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notes", todo: ["Open Notes"]))
        try await until { box.sent.count == 1 }
        #expect(desk.adoptLiveLook(liveLook))
        // Not sent to her yet: a finish from an older picture is refused and told what the newest look is.
        deskSend(desk, box, "f", .finish(done: true, proof: "x", say: "Done.", checks: ["ok"]))
        try await until { box.sent.count == 2 }
        #expect(box.finishes.isEmpty)
        #expect(box.sent[1].result.contains("older picture"))
        #expect(box.sent[1].result.contains("The screen changed by itself."))
        #expect(box.sent[1].picture == Data([9, 9]))
    }

    @Test func numbersFromAnAdoptedLookAreRefusedUntilItIsSentThenMatch() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notes", todo: ["Open Notes"]))
        try await until { box.sent.count == 1 }
        #expect(desk.adoptLiveLook(liveLook))
        // The new look is not sent to her yet: a number from the old list is refused, with the new list and picture.
        deskSend(desk, box, "a", step(1, .hover(mark: 1)))
        try await until { box.sent.count == 2 }
        #expect(box.acts.isEmpty)
        #expect(box.sent[1].result.contains("Those numbers may have changed"))
        #expect(box.sent[1].result.contains("In front: Notes."))
        #expect(box.sent[1].picture == Data([9, 9]))
        // That answer carried the new picture and list, so the next number is judged against it.
        deskSend(desk, box, "a2", step(1, .hover(mark: 1)))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1)
    }

    @Test func numbersFromASentLiveLookWorkAtOnce() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notes", todo: ["Open Notes"]))
        try await until { box.sent.count == 1 }
        #expect(desk.adoptLiveLook(liveLook))
        desk.liveLookSent()
        deskSend(desk, box, "a", step(1, .hover(mark: 1)))
        try await until { box.sent.count == 2 }
        #expect(box.acts.count == 1)
    }

    @Test func aLiveLookIsNoNewestViewWithoutAJob() {
        let box = DeskBox(), desk = makeDesk(box)
        #expect(!desk.adoptLiveLook(liveLook))
        #expect(desk.liveNudge(for: liveLook) == nil)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notes", todo: ["Open Notes"]))
        #expect(!desk.adoptLiveLook(LiveLook(jpeg: Data([1]), list: "1 field Password", secret: true)))
    }


    @Test func atMostThreeWordsToHerPerJobWithoutAStepBetween() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notes", todo: ["Open Notes"]))
        try await until { box.sent.count == 1 }
        let dialog = LiveLook(jpeg: Data([9]), list: "In front: Save?\n1 button Yes @10,20", dialog: true, window: "Save?")
        #expect(desk.liveNudge(for: liveLook) != nil)
        #expect(desk.liveNudge(for: liveLook) != nil)
        let dialogText = desk.liveNudge(for: dialog)
        #expect(dialogText?.contains("window opened") == true)
        #expect(dialogText?.contains("Save?") == true)
        #expect(dialogText?.contains("you did not open") == true)
        #expect(desk.liveNudge(for: liveLook) == nil)
        // A step of hers starts a new count.
        deskSend(desk, box, "a", step(1, .hover(mark: 1)))
        try await until { box.sent.count == 2 }
        #expect(desk.liveNudge(for: liveLook) != nil)
    }

    @Test func aScreenChangeCannotFinishAWaitWithMoreActions() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let gate = DeskGate()
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Typed.", jpeg: Data([4]))
        }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Type hello", todo: ["Type hello"]))
        try await until { box.sent.count == 1 }
        let chain = AgentStep(see: "Editor", point: 1, act: .wait(2), then: [.type("hello", mark: nil, enter: false)])
        deskSend(desk, box, "w", .act(chain))
        try await until { gate.waiting }
        #expect(desk.liveBusy && !desk.waitActive)
        gate.open()
        try await until { box.sent.count == 2 }
    }

    @Test func theWaitFlagIsOnOnlyWhileAnActWaitRuns() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let gate = DeskGate()
        box.onAct = { _, _ in
            await gate.wait()
            return AgentReply(text: "Waited.", jpeg: Data([4]))
        }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Notes", todo: ["Open Notes"]))
        try await until { box.sent.count == 1 }
        #expect(!desk.waitActive && !desk.liveBusy)
        deskSend(desk, box, "w", step(1, .wait(5)))
        try await until { box.acts.count == 1 }
        #expect(desk.waitActive)
        #expect(desk.liveBusy)
        gate.open()
        try await until { box.sent.count == 2 }
        #expect(!desk.waitActive && !desk.liveBusy)
    }
}

// MARK: - Live watching in the conversation

private final class WatchLine: LiveLine, @unchecked Sendable {
    struct Answer: Equatable, Sendable {
        let id: String, name: String, result: String, picture: Data?
    }

    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    let stream: AsyncThrowingStream<LiveEvent, any Error>
    private var _answers: [Answer] = []
    private var _screens: [(jpeg: Data, list: String)] = []
    private var _told: [String] = []
    private var _shows: [Data] = []

    init() { (stream, continuation) = AsyncThrowingStream<LiveEvent, any Error>.makeStream() }

    func start() async -> AsyncThrowingStream<LiveEvent, any Error> { stream }
    private var _order: [String] = []
    var order: [String] { lock.withLock { _order } }
    func send(sound: Data) async { lock.withLock { _order.append("sound") } }
    func tell(_ text: String) async { lock.withLock { _told.append(text) } }
    func answer(id: String, name: String, result: String, when: String) async {}
    func answer(id: String, name: String, result: String, when: String, picture: Data?) async {
        lock.withLock { _answers.append(Answer(id: id, name: name, result: result, picture: picture)) }
    }
    func answer(id: String, name: String, result: String, when: String, picture: Data?, closeUp: Data?) async {
        lock.withLock { _answers.append(Answer(id: id, name: name, result: result, picture: picture)) }
    }
    func show(_ jpeg: Data) async { lock.withLock { _shows.append(jpeg) } }
    func showScreen(picture: Data, list: String) async {
        lock.withLock {
            _screens.append((picture, list))
            _order.append("screen")
        }
    }
    func close() async {}
    func push(_ event: LiveEvent) { continuation.yield(event) }

    var answers: [Answer] { lock.withLock { _answers } }
    var screens: [(jpeg: Data, list: String)] { lock.withLock { _screens } }
    var told: [String] { lock.withLock { _told } }
    var shows: [Data] { lock.withLock { _shows } }
}

@MainActor private final class WatchClock {
    var now = ContinuousClock.now
}

@MainActor private final class WatchValue<T> {
    var value: T?
}

@MainActor private final class WaitBox {
    private var continuation: CheckedContinuation<AgentReply, Never>?
    private(set) var woken = false

    func wait() async -> AgentReply {
        await withCheckedContinuation { continuation = $0 }
    }

    func wake() {
        woken = true
        let waiting = continuation
        continuation = nil
        waiting?.resume(returning: AgentReply(text: "Something changed on the screen.", jpeg: Data([4])))
    }
}

@Suite("Live watching in the conversation")
@MainActor
struct LiveWatchConversationTests {
    private func connect(_ line: WatchLine, app: Conversation.App = Conversation.App(), box: ConvDeskBox? = nil,
                         sources: LiveSources, clock: WatchClock) async throws -> (Conversation, Task<Void, Never>) {
        let conversation = Conversation(line: line, app: app, quiet: .seconds(300), patience: .milliseconds(150), agent: box?.app, live: sources)
        conversation.liveAuto = false
        conversation.liveClock = { clock.now }
        if let box, let desk = conversation.desk {
            desk.read = { _, arguments in
                guard let key = arguments["key"], let call = box.parsed[key] else {
                    throw PilotError.brain("Not done: bad test call.")
                }
                return call
            }
            desk.wordWait = .milliseconds(50)
        }
        let task = Task { await conversation.run() }
        line.push(.ready)
        try await until { conversation.state == .listening && conversation.liveWatch != nil }
        return (conversation, task)
    }

    private func call(_ line: WatchLine, _ id: String, _ name: String, _ arguments: [String: String]) {
        line.push(.call(id: id, name: name, arguments: arguments))
    }

    @Test func readyAndReconnectShowOneNumberedScreenBeforeMicrophoneAudio() async throws {
        let line = WatchLine(), clock = WatchClock(), gate = DeskGate()
        var looks = 0
        let sources = LiveSources(peek: { nil }, look: {
            looks += 1
            await gate.wait()
            return LiveLook(jpeg: Data([UInt8(looks)]), list: "1 Save")
        }, visible: { true })
        let (conv, task) = try await connect(line, box: ConvDeskBox(), sources: sources, clock: clock)
        defer { gate.open(); conv.end() }
        try await until { gate.waiting }
        conv.hears(Data(repeating: 16, count: 6400))
        gate.open()
        try await until { line.order.count == 2 }
        #expect(line.order == ["screen", "sound"])
        #expect(line.screens.first?.list == "1 Save")
        line.push(.reconnecting)
        line.push(.ready)
        try await until { line.screens.count == 2 }
        #expect(line.screens.map(\.jpeg) == [Data([1]), Data([2])])
        #expect(line.shows.isEmpty && line.told.isEmpty)
        conv.end()
        await task.value
    }

    @Test(arguments: ["muted", "hidden", "secret", "asking", "field", "lateMute"])
    func openingScreenRespectsPrivacy(_ reason: String) async throws {
        let line = WatchLine(), clock = WatchClock()
        var muted = reason == "muted"
        let app = Conversation.App(muted: { muted }, secretOnScreen: { reason == "secret" }, asking: { reason == "asking" })
        let sources = LiveSources(peek: { nil }, look: {
            if reason == "lateMute" { muted = true }
            return LiveLook(jpeg: Data([1]), list: "1 Save", secret: reason == "field")
        }, visible: { reason != "hidden" })
        let (conv, task) = try await connect(line, app: app, box: ConvDeskBox(), sources: sources, clock: clock)
        defer { conv.end() }
        conv.hears(Data(count: 3200))
        try await until { line.order.contains("sound") }
        #expect(line.screens.isEmpty)
        conv.end()
        await task.value
    }

    @Test(arguments: [false, true])
    func speechRefreshesOnlyAChangedNumberedScreenAtTheFirstPause(changedAgain: Bool) async throws {
        let line = WatchLine(), clock = WatchClock()
        let current = WatchValue<Screen>()
        current.value = Screen()
        var looks = 0
        var peeks = 0
        let sources = LiveSources(peek: { peeks += 1; return current.value?.sample() }, look: {
            looks += 1
            return LiveLook(jpeg: Data([UInt8(looks)]), list: "1 Save")
        }, visible: { true }, shown: { current.value?.grey })
        let agent = AgentApp(clean: { _ in Data([3]) })
        let conv = Conversation(line: line, app: .init(), agent: agent, live: sources)
        conv.liveAuto = false
        conv.liveClock = { clock.now }
        let task = Task { await conv.run() }
        defer { conv.end() }
        line.push(.ready)
        try await until { line.screens.count == 1 }
        current.value = dialogScreen()
        conv.hears(Data(repeating: 16, count: 6400))
        line.push(.heard("Which button?"))
        try await until { line.shows.count == 1 && conv.heard == "Which button?" && looks == 2 }
        #expect(line.screens.count == 1)
        if changedAgain { current.value = dialogScreen(120) }
        conv.hears(Data(count: 9600))
        try await until { line.screens.count == 2 }
        let expected = changedAgain ? 3 : 2
        #expect(line.screens.last?.jpeg == Data([UInt8(expected)]))
        conv.hears(Data(repeating: 16, count: 6400))
        conv.hears(Data(count: 9600))
        try await until { peeks >= 3 }
        #expect(looks == expected)
        conv.end()
        await task.value
    }

    @Test func theMinuteCountsCloseUpsAndAnswersWithoutPictures() async throws {
        let line = WatchLine(), box = ConvDeskBox(), clock = WatchClock()
        box.beginReply = AgentReply(text: "Here.", jpeg: Data([1]), closeUp: Data([2]))
        box.parsed["p"] = .plan(wish: "Open Notes", todo: ["Open Notes"])
        let sources = LiveSources(peek: { nil }, look: { nil }, visible: { true })
        let app = Conversation.App(status: { String(repeating: "a", count: 400) })
        let (conv, task) = try await connect(line, app: app, box: box, sources: sources, clock: clock)
        defer { conv.end() }
        line.push(.heard("Open Notes"))
        call(line, "p", "plan", ["key": "p"])
        try await until { line.answers.count == 1 }
        let watch = try #require(conv.liveWatch)
        var before = watch.budget
        let pictures = before.pictures(at: clock.now)
        #expect(pictures == 2)
        let total = before.tokens(at: clock.now)
        #expect(total == 2_200 + line.answers[0].result.count / 4)
        call(line, "status", "task_status", [:])
        try await until { line.answers.count == 2 }
        var after = watch.budget
        let spent = after.tokens(at: clock.now) - before.tokens(at: clock.now)
        #expect(spent == 100)
        for _ in 0..<10 { watch.noteTokens(LiveWatchBudget.pictureTokens, picture: true) }
        #expect(!watch.maySendPicture())
        clock.now += .seconds(60)
        #expect(watch.maySendPicture())
        conv.end()
        await task.value
    }

    @Test func screenChangesDoNotKeepAnIdleMicrophoneOpen() async throws {
        let line = WatchLine(), box = ConvDeskBox(), clock = WatchClock()
        let current = WatchValue<LiveWatchCore.Sample>()
        let sources = LiveSources(peek: { current.value }, look: { LiveLook(jpeg: Data([1]), list: "") }, visible: { current.value != nil })
        let conv = Conversation(line: line, app: .init(), quiet: .milliseconds(600), agent: box.app, live: sources)
        conv.liveAuto = false
        conv.liveClock = { clock.now }
        let task = Task { await conv.run() }
        defer { conv.end() }
        line.push(.ready)
        try await until { conv.state == .listening }
        for i in 0..<9 {
            current.value = i.isMultiple(of: 2) ? Screen(200).sample() : dialogScreen().sample()
            clock.now += .seconds(2)
            await conv.liveWatch?.tick()
            clock.now += .seconds(1)
            await conv.liveWatch?.tick()
            if conv.state != .listening { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!line.screens.isEmpty)
        #expect(conv.state == .ended("I stopped listening because we hadn't talked for a while."))
        conv.end()
        await task.value
    }

    @Test func aChangeWithNoJobIsSentSilentlyAndSheStaysQuiet() async throws {
        let line = WatchLine(), box = ConvDeskBox(), clock = WatchClock()
        let look = LiveLook(jpeg: Data([5, 6, 7]), list: "In front: Notes.\n1 button Save @10,20", window: "Notes", words: ["Saved"])
        let current = WatchValue<LiveWatchCore.Sample>()
        let sources = LiveSources(peek: { current.value }, look: { look }, visible: { current.value != nil })
        let (conv, task) = try await connect(line, box: box, sources: sources, clock: clock)
        let a = Screen(200), b = dialogScreen()

        current.value = a.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(250)
        current.value = b.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(750)
        current.value = b.sample()
        await conv.liveWatch?.tick()

        try await until { line.screens.count == 1 }
        #expect(line.screens.first?.jpeg == look.jpeg)
        #expect(line.screens.first?.list == look.list)
        #expect(line.told.isEmpty)
        #expect(conv.liveWatch?.nudges == 0)
        #expect(conv.desk?.job == nil)
        conv.end()
        await task.value
    }

    @Test func aSilentScreenCannotForgetARoutineOrStopAWatch() async throws {
        let line = WatchLine(), clock = WatchClock(), stub = Stub()
        let current = WatchValue<LiveWatchCore.Sample>()
        let sources = LiveSources(peek: { current.value }, look: { LiveLook(jpeg: Data([1]), list: "Work") }, visible: { current.value != nil })
        let (conv, task) = try await connect(line, app: stub.app, box: ConvDeskBox(), sources: sources, clock: clock)
        defer { conv.end() }
        current.value = Screen().sample()
        await conv.liveWatch?.tick()
        clock.now += .milliseconds(250)
        current.value = dialogScreen().sample()
        await conv.liveWatch?.tick()
        clock.now += .milliseconds(750)
        await conv.liveWatch?.tick()
        try await until { line.screens.count == 1 }
        call(line, "f", "forget_routine", ["name": "Work"])
        call(line, "s", "stop_watching", [:])
        try await until { line.answers.count == 2 }
        #expect(stub.forgotten.isEmpty && stub.unwatches == 0)
        line.push(.heard("Forget Work"))
        call(line, "new", "forget_routine", ["name": "Work"])
        try await until { line.answers.count == 3 }
        #expect(stub.forgotten == ["Work"])
        conv.end()
        await task.value
    }

    @Test func aWatchWishIsCheckedAtOnceAndNoWordIsSentToHer() async throws {
        let line = WatchLine(), clock = WatchClock()
        let look = LiveLook(jpeg: Data([5, 6]), list: "In front: Browser.\nDownload complete", window: "Browser", words: ["Download", "complete"])
        let current = WatchValue<LiveWatchCore.Sample>()
        let seen = WatchValue<[String]>()
        let app = Conversation.App(watching: { true }, watchNow: { words in seen.value = words; return true })
        let sources = LiveSources(peek: { current.value }, look: { look }, visible: { current.value != nil })
        let (conv, task) = try await connect(line, app: app, box: ConvDeskBox(), sources: sources, clock: clock)
        let a = Screen(200), b = dialogScreen()

        current.value = a.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(250)
        current.value = b.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(750)
        current.value = b.sample()
        await conv.liveWatch?.tick()

        #expect(seen.value == ["Download", "complete"])
        try await until { line.screens.count == 1 }
        #expect(line.told.isEmpty)
        #expect(conv.liveWatch?.nudges == 0)
        conv.end()
        await task.value
    }

    @Test func anActWaitIsAnsweredAsSoonAsTheChangeSettled() async throws {
        let line = WatchLine(), box = ConvDeskBox(), clock = WatchClock()
        let waitBox = WaitBox()
        let look = LiveLook(jpeg: Data([8]), list: "In front: Done.\n1 button OK @10,20", window: "Done")
        let current = WatchValue<LiveWatchCore.Sample>()
        box.onAct = { step in
            if case .wait = step.act { return await waitBox.wait() }
            return AgentReply(text: "Stepped.", jpeg: Data([9]))
        }
        let sources = LiveSources(peek: { current.value }, look: { look }, visible: { current.value != nil }, wakeWait: { waitBox.wake() })
        let (conv, task) = try await connect(line, box: box, sources: sources, clock: clock)

        line.push(.heard("Open Notepad"))
        box.parsed["p"] = .plan(wish: "Open Notepad", todo: ["Open Notepad"])
        call(line, "p", "plan", ["key": "p"])
        try await until { line.answers.count == 1 }

        // An act wait for five seconds: it hangs until the screen changes.
        box.parsed["w"] = step(1, .wait(5))
        call(line, "w", "act", ["key": "w"])
        try await until { box.acts.count == 1 && conv.desk?.waitActive == true }

        let a = Screen(200), b = dialogScreen()
        current.value = a.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(250)
        current.value = b.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(750)
        current.value = b.sample()
        await conv.liveWatch?.tick()

        #expect(waitBox.woken)
        try await until { line.answers.contains { $0.id == "w" } }
        let answered = line.answers.first { $0.id == "w" }
        #expect(answered?.picture == Data([4]))
        // The wait's own answer brought the picture: no live picture went out beside it.
        #expect(line.screens.isEmpty)
        #expect(conv.liveWatch?.sentLive == 0)
        conv.end()
        await task.value
    }

    @Test func aSilentPictureWaitsForSpeechBeforeTheFirstTranscript() async throws {
        let line = WatchLine(), clock = WatchClock()
        let current = WatchValue<LiveWatchCore.Sample>()
        let sources = LiveSources(peek: { current.value }, look: { LiveLook(jpeg: Data([5]), list: "") }, visible: { current.value != nil })
        let heard = WatchValue<Bool>()
        let agent = AgentApp(clean: { _ in heard.value = true; return nil })
        let conv = Conversation(line: line, app: .init(), agent: agent, live: sources)
        conv.liveAuto = false
        conv.liveClock = { clock.now }
        let task = Task { await conv.run() }
        defer { conv.end() }
        line.push(.ready)
        try await until { conv.state == .listening }
        current.value = Screen().sample()
        await conv.liveWatch?.tick()
        clock.now += .milliseconds(250)
        current.value = dialogScreen().sample()
        await conv.liveWatch?.tick()
        clock.now += .milliseconds(750)
        conv.hears(Data(repeating: 12, count: 6400))
        try await until { heard.value == true }
        await conv.liveWatch?.tick()
        #expect(conv.liveWatch?.pending != nil)
        #expect(conv.liveWatch?.sentLive == 0)
        // Noise without a transcript must not hold the picture forever.
        clock.now += .seconds(5)
        await conv.liveWatch?.tick()
        try await until { line.screens.count == 1 }
        conv.end()
        await task.value
    }

    @Test func aSilentPictureWaitsWhileSheSpeaksOrThinksAndGoesAfterTurnDone() async throws {
        let line = WatchLine(), box = ConvDeskBox(), clock = WatchClock()
        let look = LiveLook(jpeg: Data([5]), list: "In front: Notes.", window: "Notes")
        let current = WatchValue<LiveWatchCore.Sample>()
        let sources = LiveSources(peek: { current.value }, look: { look }, visible: { current.value != nil })
        let (conv, task) = try await connect(line, box: box, sources: sources, clock: clock)
        let a = Screen(200), b = dialogScreen()

        current.value = a.sample()
        await conv.liveWatch?.tick()
        // The owner speaks: the change is decided but held, and not even looked at.
        line.push(.heard("What changed?"))
        try await until { conv.requestWords.contains("What changed") }
        clock.now = clock.now + .milliseconds(250)
        current.value = b.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(750)
        current.value = b.sample()
        await conv.liveWatch?.tick()
        #expect(conv.liveWatch?.pending != nil)
        #expect(conv.liveWatch?.pendingLook == nil)
        // Vega answers: still held while she speaks.
        line.push(.said("Let me see."))
        try await Task.sleep(for: .milliseconds(60))
        await conv.liveWatch?.tick()
        #expect(line.screens.isEmpty)
        // Her turn ends: the picture goes out, silently, with its list.
        line.push(.turnDone)
        try await Task.sleep(for: .milliseconds(40))
        await conv.liveWatch?.tick()
        try await until { line.screens.count == 1 }
        #expect(line.screens.first?.jpeg == look.jpeg)
        #expect(line.screens.first?.list == look.list)
        #expect(line.told.isEmpty)
        conv.end()
        await task.value
    }

    @Test func aSilentPictureWaitsWhileAToolAnswerIsOpenAndAfterIt() async throws {
        let line = WatchLine(), box = ConvDeskBox(), clock = WatchClock()
        let gate = DeskGate()
        box.onBegin = { _ in
            await gate.wait()
            return AgentReply(text: "Look at this.", jpeg: Data([1, 2]))
        }
        let look = LiveLook(jpeg: Data([5]), list: "In front: Notes.", window: "Notes")
        let current = WatchValue<LiveWatchCore.Sample>()
        let sources = LiveSources(peek: { current.value }, look: { look }, visible: { current.value != nil })
        let (conv, task) = try await connect(line, box: box, sources: sources, clock: clock)
        let a = Screen(200), b = dialogScreen()

        current.value = a.sample()
        await conv.liveWatch?.tick()
        // A plan call is open while the screen changes and stands still: nothing is looked at or sent.
        box.parsed["p"] = .plan(wish: "Open Notes", todo: ["Open Notes"])
        line.push(.heard("Open Notes"))
        call(line, "p", "plan", ["key": "p"])
        try await until { box.begins.count == 1 }
        clock.now = clock.now + .milliseconds(250)
        current.value = b.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(750)
        current.value = b.sample()
        await conv.liveWatch?.tick()
        #expect(conv.liveWatch?.pending != nil)
        #expect(conv.liveWatch?.pendingLook == nil)
        gate.open()
        try await until { line.answers.count == 1 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(line.screens.isEmpty)
        // The plan answer carried its own picture: she has the screen now, nothing is pending.
        #expect(conv.liveWatch?.pending == nil)

        // A tool answer without a picture starts her thinking: the next change waits until her turn ends.
        call(line, "s", "task_status", [:])
        try await until { line.answers.count == 2 }
        var c = Screen(200)
        c.box(60, 60, 150, 105, 60)
        clock.now = clock.now + .milliseconds(250)
        current.value = c.sample()
        await conv.liveWatch?.tick()
        clock.now = clock.now + .milliseconds(750)
        current.value = c.sample()
        await conv.liveWatch?.tick()
        #expect(conv.liveWatch?.pending != nil)
        #expect(conv.liveWatch?.pendingLook == nil)
        try await Task.sleep(for: .milliseconds(60))
        #expect(line.screens.isEmpty)
        line.push(.turnDone)
        try await Task.sleep(for: .milliseconds(40))
        await conv.liveWatch?.tick()
        try await until { line.screens.count == 1 }
        #expect(line.screens.first?.jpeg == look.jpeg)
        #expect(line.screens.first?.list == look.list)
        conv.end()
        await task.value
    }

    @Test func switchingLiveWatchingOffAndOnKeepsTheTalkAndItsBudget() async throws {
        let line = WatchLine(), clock = WatchClock(), gate = DeskGate()
        var peeks = 0
        let screen = WatchValue<Screen>()
        let sources = LiveSources(peek: { peeks += 1; return screen.value?.sample() }, look: {
            await gate.wait()
            return LiveLook(jpeg: Data([1]), list: "Old")
        }, visible: { screen.value != nil })
        let (conv, task) = try await connect(line, box: ConvDeskBox(), sources: sources, clock: clock)
        screen.value = Screen()
        defer { gate.open(); conv.end() }
        let watch = try #require(conv.liveWatch)
        watch.noteTokens(1100, picture: true)
        await watch.tick()
        screen.value = dialogScreen()
        clock.now += .milliseconds(250)
        await watch.tick()
        clock.now += .milliseconds(750)
        let reading = Task { await watch.tick() }
        try await until { gate.waiting }
        conv.setLiveWatching(false)
        await watch.tick()
        #expect(peeks == 3)
        conv.setLiveWatching(true)
        gate.open()
        await reading.value
        await watch.tick()
        #expect(peeks == 4 && watch.sentLive == 0)
        var budget = watch.budget
        let pictures = budget.pictures(at: clock.now)
        #expect(pictures == 1)
        #expect(conv.state == .listening)
        conv.end()
        await task.value
    }

    @Test func withoutLiveSourcesThereIsNoWatcher() async throws {
        let line = WatchLine(), clock = WatchClock()
        let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300), agent: ConvDeskBox().app, live: nil)
        conversation.liveAuto = false
        conversation.liveClock = { clock.now }
        let task = Task { await conversation.run() }
        line.push(.ready)
        try await until { conversation.state == .listening }
        #expect(conversation.liveWatch == nil)
        conversation.end()
        await task.value
    }

    @Test func theWatcherSettingIsOnByDefaultAndOffWhenChosen() throws {
        let old = try JSONDecoder().decode(VegaSettings.self, from: Data(#"{"enabled":true,"remembers":false}"#.utf8))
        #expect(old.watchesLive)
        let off = try JSONDecoder().decode(VegaSettings.self, from: Data(#"{"enabled":true,"watchesLive":false}"#.utf8))
        #expect(!off.watchesLive)
        let saved = try JSONEncoder().encode(off)
        #expect(String(decoding: saved, as: UTF8.self).contains("\"watchesLive\":false"))
        let back = try JSONDecoder().decode(VegaSettings.self, from: saved)
        #expect(!back.watchesLive)
        #expect(VegaSettings().watchesLive)
    }
}

// MARK: - Wire: one silent transport

private final class WatchServer: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-livewatch-test-server")
    private var listener: NWListener?
    private var connection: NWConnection?
    private var port: UInt16?
    private var failure: String?
    private var _messages: [String] = []

    func start() async throws -> UInt16 {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(queue) { _, _ in NWProtocolWebSocket.Response(status: .accept, subprotocol: nil) }
        let params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        params.allowLocalEndpointReuse = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let listener = try NWListener(using: params, on: .any)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let value = listener.port?.rawValue { lock.withLock { port = value } }
            case .failed(let error):
                lock.withLock { failure = String(describing: error) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            lock.withLock { self.connection = connection }
            connection.start(queue: self.queue)
            self.receive(connection)
        }
        listener.start(queue: queue)
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(5) {
            if let value = lock.withLock({ port }) { return value }
            if let why = lock.withLock({ failure }) { throw PilotError.cant("Test server failed: \(why)") }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PilotError.cant("The test server did not start.")
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if meta?.opcode == .text || meta?.opcode == .binary {
                    let text = String(decoding: data, as: UTF8.self)
                    self.lock.withLock { self._messages.append(text) }
                }
            }
            if error == nil { self.receive(connection) }
        }
    }

    func send(_ text: String) {
        guard let socket = lock.withLock({ connection }) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "live-message", metadata: [meta])
        socket.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    var messages: [String] { lock.withLock { _messages } }

    func stop() {
        lock.withLock {
            listener?.cancel()
            listener = nil
            connection?.cancel()
            connection = nil
        }
    }
}

private func watchServerPoll(_ check: @Sendable () -> Bool, timeout: Duration = .seconds(5)) async throws {
    let began = ContinuousClock.now
    while !check() {
        if began.duration(to: .now) > timeout { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@Test func wireScreenBuildsExactShape() throws {
    let picture = Data([1, 2, 3, 4])
    let list = "In front: Notes.\n1 button Save @10,20"
    let words = "[From the app, not the owner] The screen changed. This is the screen now, older numbers are void. Say nothing and do nothing because of this."
    let data = LiveWire.screen(picture: picture, list: list)
    let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(root.keys) == ["clientContent"])
    #expect(!String(decoding: data, as: UTF8.self).contains("realtimeInput"))
    let content = try #require(root["clientContent"] as? [String: Any])
    #expect(Set(content.keys) == ["turns", "turnComplete"])
    #expect(content["turnComplete"] as? Bool == false)
    let turns = try #require(content["turns"] as? [[String: Any]])
    #expect(turns.count == 1)
    let turn = try #require(turns.first)
    #expect(turn["role"] as? String == "user")
    let parts = try #require(turn["parts"] as? [[String: Any]])
    #expect(parts.count == 2)
    #expect(parts[0]["text"] as? String == words + "\n" + list)
    #expect(Set(parts[0].keys) == ["text"])
    let inline = try #require(parts[1]["inlineData"] as? [String: Any])
    #expect(Set(parts[1].keys) == ["inlineData"])
    #expect(inline["mimeType"] as? String == "image/jpeg")
    #expect(inline["data"] as? String == picture.base64EncodedString())
    // Without a list the words stand alone.
    let bare = try #require(try JSONSerialization.jsonObject(with: LiveWire.screen(picture: picture, list: "  \n ")) as? [String: Any])
    let bareTurn = try #require(((bare["clientContent"] as? [String: Any])?["turns"] as? [[String: Any]])?.first)
    let bareParts = try #require(bareTurn["parts"] as? [[String: Any]])
    #expect(bareParts.first?["text"] as? String == words)
}

@Test func theSilentPictureIsOneClientContentMessageWithItsList() async throws {
    let server = WatchServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let collect = Task { for try await _ in stream {} }
    defer { collect.cancel() }

    // A silent picture sent before the session is ready waits and goes out once it is.
    try await watchServerPoll { server.messages.count == 1 }
    let list = "In front: Notes.\n1 button Save @10,20"
    await talk.showScreen(picture: Data([1, 2, 3]), list: list)
    try await Task.sleep(for: .milliseconds(100))
    #expect(server.messages.count == 1)
    server.send(#"{"setupComplete":{}}"#)
    try await watchServerPoll { server.messages.count == 2 }

    let message = try #require(try JSONSerialization.jsonObject(with: Data(server.messages[1].utf8)) as? [String: Any])
    #expect(message["realtimeInput"] == nil)
    let content = try #require(message["clientContent"] as? [String: Any])
    #expect(content["turnComplete"] as? Bool == false)
    let turn = try #require((content["turns"] as? [[String: Any]])?.first)
    #expect(turn["role"] as? String == "user")
    let parts = try #require(turn["parts"] as? [[String: Any]])
    #expect(parts.count == 2)
    let text = try #require(parts.first?["text"] as? String)
    #expect(text.hasSuffix("\n" + list))
    #expect(text.contains("The screen changed. This is the screen now, older numbers are void."))
    let inline = try #require(parts.dropFirst().first?["inlineData"] as? [String: Any])
    #expect(inline["mimeType"] as? String == "image/jpeg")
    #expect((inline["data"] as? String).flatMap { Data(base64Encoded: $0) } == Data([1, 2, 3]))
    // One message only: it starts no answer and nothing follows it by itself.
    try await Task.sleep(for: .milliseconds(150))
    #expect(server.messages.count == 2)

    // A nudge to her stays a realtimeInput.text and comes after the picture, without the list.
    await talk.tell("[From the app, not the owner] The screen changed by itself.")
    try await watchServerPoll { server.messages.count == 3 }
    let nudge = try #require(try JSONSerialization.jsonObject(with: Data(server.messages[2].utf8)) as? [String: Any])
    let nudgeText = try #require((nudge["realtimeInput"] as? [String: Any])?["text"] as? String)
    #expect(nudgeText == "[From the app, not the owner] The screen changed by itself.")
    #expect(!nudgeText.contains(list))

    // A tool answer is still one toolResponse and carries no list either.
    await talk.answer(id: "a", name: "act", result: "Stepped.", when: "WHEN_IDLE", picture: nil)
    try await watchServerPoll { server.messages.count == 4 }
    let answer = try #require(try JSONSerialization.jsonObject(with: Data(server.messages[3].utf8)) as? [String: Any])
    let responses = try #require((answer["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])
    let result = try #require((responses.first?["response"] as? [String: Any])?["result"] as? String)
    #expect(result == "Stepped.")
    await talk.close()
}
