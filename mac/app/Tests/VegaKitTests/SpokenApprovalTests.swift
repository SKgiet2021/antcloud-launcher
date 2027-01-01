import Foundation
import Testing
@testable import VegaKit

// Time stands still until a test moves it, and the reader is a simple stand-in for SpokenAnswer.read,
// so these tests do not depend on how the real reader understands words. Only its type must exist.

/// Any no wins, then any word it does not know makes the words unclear, then a yes counts.
private func standInRead(_ heard: String) -> SpokenAnswer {
    let words = heard.lowercased().split { !$0.isLetter }.map(String.init)
    if words.contains(where: ["no", "not", "stop", "wait"].contains) { return .no }
    return !words.isEmpty && words.allSatisfy(["yes", "please", "do", "it"].contains) ? .yes : .unclear
}

@MainActor private final class TestClock {
    private(set) var now = Duration.zero
    private var sleepers: [(due: Duration, wake: AsyncStream<Void>.Continuation)] = []

    func sleep(_ time: Duration) async {
        let (stream, wake) = AsyncStream<Void>.makeStream()
        sleepers.append((now + time, wake))
        for await _ in stream {}    // ends when woken, or when the task is cancelled
    }

    /// Goes to each waking time in turn, so timers run in the order they would in real life.
    func advance(_ seconds: Double) async {
        let end = now + .seconds(seconds)
        await settle()
        while let next = sleepers.map(\.due).min(), next <= end {
            now = max(now, next)
            sleepers.filter { $0.due <= now }.forEach { $0.wake.finish() }
            sleepers.removeAll { $0.due <= now }
            await settle()
        }
        now = end
    }

    /// Time passes, but the app is busy and no timer gets its turn.
    func passWithoutTimers(_ seconds: Double) { now += .seconds(seconds) }

    private func settle() async { for _ in 0..<12 { await Task.yield() } }
}

@MainActor private final class Bench {
    let clock = TestClock()
    var asks: [(words: String, at: Duration)] = []
    var ends: [SpokenApproval.End] = []
    var endedAt: [Duration] = []
    var reads: [(heard: String, asked: String, money: Bool)] = []
    var whenEnded: (@MainActor (SpokenApproval.End) -> Void)?
    var whenAsked: (@MainActor () -> Void)?

    private(set) lazy var approval = SpokenApproval(
        now: { [clock] in clock.now },
        sleep: { [clock] in await clock.sleep($0) },
        read: { [unowned self] heard, asked, money, _ in
            reads.append((heard, asked, money))
            return standInRead(heard)
        },
        ask: { [unowned self] in asks.append(($0, clock.now)); whenAsked?() },
        ended: { [unowned self] in ends.append($0); endedAt.append(clock.now); whenEnded?($0) })

    static let question = "Delete the report?"

    func start(_ question: String = question, money: Bool = false) { approval.start(question: question, money: money) }

    /// The question is asked aloud and finished; words heard from now on can be a yes.
    func startAndAsk() async {
        start()
        await clock.advance(1)
        approval.voiceSpeaks()
        await clock.advance(2)
        approval.voiceDone()
    }

    func voice(for seconds: Int) async {
        for _ in 0..<(seconds * 2) { approval.voiceSpeaks(); await clock.advance(0.5) }
    }
}

@MainActor @Suite struct SpokenApprovalTests {
    private let b = Bench()
    private var a: SpokenApproval { b.approval }

    @Test func aLostLoudspeakerNeverLeavesTheQuestionHanging() async {
        b.start()
        await b.clock.advance(1)
        a.voiceSpeaks()
        a.voiceSound()
        a.voiceDone()
        // voicePlayed never comes.
        await b.clock.advance(300)
        #expect(b.ends == [.noAnswer])
    }

    // MARK: Rule 1: yes and no

    private func withClock(_ conv: Conversation) {
        conv.makeApproval = { [clock = b.clock] ask, ended in
            SpokenApproval(now: { clock.now }, sleep: { await clock.sleep($0) },
                           read: { SpokenAnswer.read($0, asked: $1, money: $2, names: $3) }, ask: ask, ended: ended)
        }
    }

    @Test func provisionalYesWaitsForItsOwnTranscript() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        withClock(conv)
        var ends: [SpokenApproval.End] = []
        conv.asksAloud("Press Shift+Delete", why: "", money: false) { ends.append($0) }
        try await until { line.told.count == 1 }
        line.push(.said("Delete the report?"))
        line.push(.turnDone)
        line.push(.call(id: "s", name: "task_status", arguments: [:]))
        try await until { line.answers.count == 1 }
        await b.clock.advance(2.5)
        try await microphoneSpeech(conv, line)
        line.push(.transcript(itemId: "a", piece: "yes", final: nil))
        line.push(.transcript(itemId: "b", piece: " yes", final: "yes"))
        try await until { conv.heard == "yes yes" }
        await b.clock.advance(1.2)
        #expect(ends.isEmpty)
        line.push(.transcript(itemId: "a", piece: " no", final: "no"))
        try await until { ends == [.no] }
        conv.end()
        await task.value
    }

    @Test func unchangedFinalConfirmsOnlyATimelyYes() async {
        b.start()
        a.voiceSpeaks()
        a.voiceDone()
        a.microphoneSpeech()
        a.transcript(itemId: "early", piece: "yes", final: nil)
        await b.clock.advance(3)
        a.transcript(itemId: "early", piece: "", final: "yes")
        await b.clock.advance(1)
        #expect(b.ends.isEmpty)
        a.microphoneSpeech()
        a.transcript(itemId: "a", piece: "yes", final: nil)
        await b.clock.advance(1.2)
        #expect(b.ends.isEmpty)
        a.transcript(itemId: "a", piece: "", final: "yes")
        #expect(b.ends == [.yes])
    }

    @Test func aCorrectionAfterQuietCannotTurnEarlyWordsIntoAYes() async {
        b.start()
        a.voiceSpeaks()
        a.voiceDone()
        await b.clock.advance(0.2)
        a.microphoneSpeech()
        a.transcript(itemId: "early", piece: "yeah", final: nil)
        await b.clock.advance(2.3)
        a.transcript(itemId: "early", piece: " yes", final: "yes")
        #expect(!a.soundsAgreed)
        await b.clock.advance(1)
        #expect(b.ends.isEmpty)

        a.microphoneSpeech()
        a.transcript(itemId: "new", piece: "yes", final: nil)
        await b.clock.advance(0.8)
        a.transcript(itemId: "new", piece: "", final: "yes")
        #expect(b.ends.isEmpty)
        await b.clock.advance(0.15)
        #expect(b.ends == [.yes])
    }

    @Test func completingAnEarlyItemAcrossTheCutoffDoesNotCount() async {
        b.start()
        a.voiceSpeaks()
        a.voiceDone()
        await b.clock.advance(1.3)
        a.microphoneSpeech()
        a.transcript(itemId: "a", piece: "yes", final: nil)
        await b.clock.advance(0.4)
        a.transcript(itemId: "a", piece: " please", final: "yes please")
        await b.clock.advance(1)
        #expect(b.ends.isEmpty)
    }

    @Test func aLateCorrectionToNoStillStopsTheStep() async {
        b.start()
        a.voiceSpeaks()
        a.voiceDone()
        a.microphoneSpeech()
        a.transcript(itemId: "early", piece: "yes", final: nil)
        await b.clock.advance(2.5)
        a.transcript(itemId: "early", piece: " no", final: "no")
        #expect(b.ends == [.no])
    }

    @Test func provisionalNoStopsImmediately() async {
        await b.startAndAsk()
        a.transcript(itemId: "a", piece: "no", final: nil)
        #expect(b.ends == [.no])
    }

    @Test func astraReviewLateVoiceTranscriptCannotAgree() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        withClock(conv)
        var ends: [SpokenApproval.End] = []
        conv.asksAloud("Delete report", why: "", money: false) { ends.append($0) }
        try await until { line.told.count == 1 }
        line.push(.said("Shall I delete the report?"))
        try await until { conv.said.hasPrefix("Shall") }
        await b.clock.advance(2)
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes, go ahead"))
        line.push(.said("Yes, go ahead."))
        line.push(.turnDone)
        line.push(.call(id: "s", name: "task_status", arguments: [:]))
        try await until { line.answers.count == 1 }
        await b.clock.advance(2)
        #expect(ends.isEmpty)
        conv.end()
        await task.value
    }

    @Test func delayedSoundStillPlayingKeepsTheVoicesWordsFromAgreeing() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        withClock(conv)
        var ends: [SpokenApproval.End] = []
        conv.asksAloud("Delete report", why: "", money: false) { ends.append($0) }
        try await until { line.told.count == 1 }
        line.push(.said("Shall I delete the report?"))
        try await until { conv.said.hasPrefix("Shall") }
        line.push(.sound(Data([1, 2])))
        line.push(.said("Yes, go ahead."))
        line.push(.turnDone)
        line.push(.call(id: "s", name: "task_status", arguments: [:]))
        try await until { line.answers.count == 1 }
        await b.clock.advance(2.5)
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes, go ahead"))
        line.push(.call(id: "s2", name: "task_status", arguments: [:]))
        try await until { line.answers.count == 2 }
        await b.clock.advance(2)
        #expect(ends.isEmpty)
        // The loudspeaker really ends; two seconds after that the window is over.
        conv.voicePlayed()
        await b.clock.advance(2.5)
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes, go ahead"))
        line.push(.call(id: "s3", name: "task_status", arguments: [:]))
        try await until { line.answers.count == 3 }
        await b.clock.advance(1)
        #expect(ends == [.yes])
        conv.end()
        await task.value
    }

    @Test func astraReviewDisconnectIsNotTheEndOfAnAnswer() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        withClock(conv)
        var ends: [SpokenApproval.End] = []
        conv.asksAloud("Delete report", why: "", money: false) { ends.append($0) }
        try await until { line.told.count == 1 }
        line.push(.said("Delete the report?"))
        line.push(.turnDone)
        try await until { conv.said.hasPrefix("Delete") }
        await b.clock.advance(2)
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes"))
        line.push(.reconnecting)
        try await until { conv.state == .reconnecting }
        await b.clock.advance(2)
        #expect(ends.isEmpty)
        line.push(.ready)
        try await until { conv.state == .listening }
        await b.clock.advance(5)
        try await until { line.told.count == 2 }
        #expect(line.told.last?.contains("Ask once more") == true)
        conv.end()
        await task.value
    }

    @Test func astraReviewAssistantQuestionAfterYesIsAudible() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        withClock(conv)
        var ends: [SpokenApproval.End] = []
        conv.asksAloud("Delete report", why: "", money: false) { ends.append($0) }
        try await until { line.told.count == 1 }
        line.push(.said("Shall I delete the report?"))
        line.push(.turnDone)
        try await until { conv.said.hasPrefix("Shall") }
        await b.clock.advance(2)
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes"))
        try await until { conv.heard == "yes" }
        await b.clock.advance(2)
        try await until { ends == [.yes] }
        line.push(.sound(Data([1])))
        line.push(.turnDone)
        line.push(.call(id: "s", name: "task_status", arguments: [:]))
        try await until { line.answers.count == 1 }
        conv.asks("Which folder next?")
        try await until { line.told.contains { $0.contains("Which folder") } }
        line.push(.sound(Data([2])))
        line.push(.said("Which folder next?"))
        line.push(.heard("Desktop"))
        try await until { conv.heard == "Desktop" }
        #expect(stub.played == [Data([2])])
        #expect(conv.said == "Which folder next?")
        conv.end()
        await task.value
    }

    @Test(arguments: [["Yes", "please"], ["Ye", "s", "please"]])
    func astraReviewEchoAcrossTranscriptPieces(_ pieces: [String]) async {
        await b.startAndAsk()
        a.voiceSpeaks()
        for piece in pieces { a.voiceSays(piece) }
        a.microphoneSpeech()
        a.heard("Yes please")
        a.voiceDone()
        await b.clock.advance(2)
        #expect(b.ends.isEmpty)
    }

    @Test func startAsksTheQuestionOnce() {
        b.start()
        #expect(a.isOpen)
        #expect(b.asks.map(\.words) == [Bench.question])
        #expect(b.ends.isEmpty)
    }

    @Test func aTranscriptAloneIsUnclearAndGetsAnotherQuestion() async {
        await b.startAndAsk()
        a.heard("yes")
        #expect(!a.soundsAgreed)
        await b.clock.advance(5.1)
        #expect(b.ends.isEmpty)
        #expect(b.asks.count == 2)
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.ends == [.yes])
    }

    @Test func onlySpeechDuringThisAnswerCounts() async {
        b.start()
        a.microphoneSpeech()
        a.voiceSpeaks()
        a.voiceDone()
        await b.clock.advance(1.5)
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.ends.isEmpty)
        a.microphoneSpeech()
        await b.clock.advance(1.6)
        a.heard("yes")
        a.microphoneSpeech()
        a.heard(" please")
        await b.clock.advance(1)
        #expect(b.ends.isEmpty)
        a.microphoneSpeech(age: .seconds(2))
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.ends.isEmpty)
        a.heard("stop")
        #expect(b.ends == [.no])
    }

    @Test func aLeakedYesWithoutMicrophoneSpeechNeverApproves() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        defer { conv.end() }
        withClock(conv)
        var ends: [SpokenApproval.End] = []
        try await microphoneSpeech(conv, line)
        conv.asksAloud("Delete report", why: "", money: false) { ends.append($0) }
        try await until { line.told.count == 1 }
        line.push(.said("Delete the report?"))
        line.push(.turnDone)
        try await until { conv.said == "Delete the report?" }
        await b.clock.advance(2)
        conv.hears(Data(count: 6400))
        try await until { line.sent.count == 3 }
        line.push(.heard("yes"))
        try await until { conv.heard == "yes" }
        await b.clock.advance(1.1)
        #expect(ends.isEmpty)
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes"))
        try await until { conv.heard == "yesyes" }
        await b.clock.advance(1)
        #expect(ends == [.yes])
        conv.end()
        await task.value
    }

    @Test func yesCountsOnlyAfterTheOwnerIsQuiet() async {
        await b.startAndAsk()
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(0.85)
        #expect(b.ends.isEmpty)
        await b.clock.advance(0.1)
        #expect(b.ends == [.yes])
        #expect(!a.isOpen)
    }

    @Test func yesThenNoWaitIsNo() async {
        await b.startAndAsk()
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(0.8)
        a.heard("no wait")
        #expect(b.ends == [.no])
        await b.clock.advance(60)
        #expect(b.ends == [.no])
    }

    @Test func yesInThreePiecesWithNoAsTheFourthIsNo() async {
        await b.startAndAsk()
        for piece in ["yes", " please", " do it"] {
            a.microphoneSpeech()
            a.heard(piece)
            await b.clock.advance(0.1)
        }
        #expect(b.ends.isEmpty)
        a.heard(" no")
        #expect(b.ends == [.no])
    }

    @Test func yesInThreePiecesIsOneYes() async {
        await b.startAndAsk()
        for piece in ["yes", " please", " do it"] {
            a.microphoneSpeech()
            a.heard(piece)
            await b.clock.advance(0.5)
        }
        #expect(b.ends.isEmpty)
        await b.clock.advance(0.4)
        #expect(b.ends == [.yes])
    }

    @Test func noCountsAtOnceEvenBeforeTheVoiceAsks() {
        b.start()
        a.heard("no")
        #expect(b.ends == [.no])
    }

    @Test func noCountsAtOnceWhileTheVoiceSpeaks() async {
        b.start()
        a.voiceSpeaks()
        await b.clock.advance(0.2)
        a.heard("stop")
        #expect(b.ends == [.no])
    }

    @Test func noCutInsideTheWordIsStillNo() async {
        await b.startAndAsk()
        a.heard("do n")
        a.heard("ot do it")
        #expect(b.ends == [.no])
    }

    // MARK: Rule 2: before or after the question

    @Test func yesBeforeTheVoiceBeginsNeverCounts() async {
        b.start()
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        a.voiceSpeaks()
        await b.clock.advance(1)
        a.voiceDone()
        await b.clock.advance(100)
        #expect(b.ends == [.noAnswer])
    }

    @Test func lateYesFromBeforeTheQuestionIsNotTakenButTheOwnerIsAskedAgain() async {
        b.start()
        await b.clock.advance(1)
        a.voiceSpeaks()
        await b.clock.advance(1.4)
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        a.voiceDone()
        await b.clock.advance(4.5)
        #expect(b.asks.count == 1)
        await b.clock.advance(0.2)      // 8 s after the first asking, not 12 s of silence
        #expect(b.asks.count == 2)
        #expect(b.ends.isEmpty)
    }

    @Test func interruptingWithYesYesCounts() async {
        b.start()
        a.voiceSpeaks()
        await b.clock.advance(1.6)
        a.microphoneSpeech()
        a.heard("yes, yes")
        a.voiceDone()
        await b.clock.advance(1)
        #expect(b.ends == [.yes])
    }

    @Test func aSentenceBegunBeforeTheQuestionCannotEndAsAYes() async {
        b.start()
        a.voiceSpeaks()
        await b.clock.advance(1.2)
        a.heard("tomorrow we")          // still from before the question, perhaps
        await b.clock.advance(0.5)
        a.microphoneSpeech()
        a.heard("do it")
        a.voiceDone()
        await b.clock.advance(3)
        #expect(b.ends.isEmpty)
    }

    @Test func theRestOfAnOlderSentenceOfTheVoiceIsNotTheQuestion() async {
        a.voiceSpeaks()
        await b.clock.advance(0.5)
        b.start()
        a.voiceSpeaks()                 // no pause: the same old sentence
        await b.clock.advance(0.5)
        a.voiceDone()
        await b.clock.advance(1.5)
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(2)
        #expect(b.ends.isEmpty)
        a.voiceSpeaks()                 // now it asks
        await b.clock.advance(2)
        a.voiceDone()
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.ends == [.yes])
    }

    @Test func afterAPauseTheVoiceIsAskingEvenWithoutVoiceDone() async {
        a.voiceSpeaks()
        b.start()
        await b.clock.advance(1.2)
        a.voiceSpeaks()
        await b.clock.advance(2)
        a.voiceDone()
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.ends == [.yes])
    }

    // MARK: Rule 3: the voice in the microphone

    @Test func questionAndMoneyArePassedToTheReader() async {
        b.start("Pay 20 euros?", money: true)
        a.voiceSpeaks()
        await b.clock.advance(2)
        a.microphoneSpeech()
        a.heard("yes")
        #expect(!b.reads.isEmpty)
        #expect(b.reads.allSatisfy { $0.asked == "Pay 20 euros?" && $0.money })
    }

    @Test func aYesWhileTheVoiceSpeaksIsKeptUntilItIsDone() async {
        b.start()
        await b.voice(for: 2)
        a.microphoneSpeech()
        a.heard("yes")
        await b.voice(for: 5)
        #expect(b.ends.isEmpty)
        a.voiceDone()
        await b.clock.advance(1)
        #expect(b.ends == [.yes])
    }

    @Test func aKeptYesFallsToANoRightAfterTheQuestion() async {
        b.start()
        await b.voice(for: 2)
        a.microphoneSpeech()
        a.heard("yes")
        await b.voice(for: 2)
        a.voiceDone()
        await b.clock.advance(0.5)
        a.heard("no")
        #expect(b.ends == [.no])
    }

    @Test func aVoiceWithoutAnEndIsOverAfterFourSecondsOfSilence() async {
        b.start()
        await b.voice(for: 2)           // last sound at 1.5 s
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(3.4)
        #expect(b.ends.isEmpty)
        await b.clock.advance(0.2)
        #expect(b.ends == [.yes])
    }

    @Test func theEchoOfTheQuestionIsNoAnswer() async {
        b.start()
        a.voiceSpeaks()
        await b.clock.advance(2)
        a.heard("delete the")
        a.heard("report")
        a.voiceDone()
        await b.clock.advance(11.9)     // would be asked again at 8 s if it were an unclear answer
        #expect(b.asks.count == 1)
        await b.clock.advance(0.2)
        #expect(b.asks.count == 2)
    }

    @Test func theEchoWindowRunsFromRealPlaybackNotTurnEnd() async {
        b.start()
        await b.clock.advance(1)
        a.voiceSpeaks()
        a.voiceSays("Yes, please.")
        a.voiceSound()
        await b.clock.advance(2)
        a.voiceDone()                       // the service ends its turn at 3 s; the sound plays on
        await b.clock.advance(2.5)          // 5.5 s: past the old two seconds after turn end
        a.microphoneSpeech()
        a.heard("yes please")
        await b.clock.advance(3)
        #expect(b.ends.isEmpty)
        a.voicePlayed()                     // the loudspeaker really ends at 8.5 s
        await b.clock.advance(1.5)
        a.microphoneSpeech()
        a.heard("yes please")               // 10 s: still within two seconds after the real end
        await b.clock.advance(3)
        #expect(b.ends.isEmpty)
    }

    @Test func loudSpeechWhileSoundPlaysCannotProveAYesEvenInOtherWords() async {
        b.start()
        await b.clock.advance(1)
        a.voiceSpeaks()
        a.voiceSays("Sure, go ahead.")
        a.voiceSound()
        await b.clock.advance(2)
        a.voiceDone()                       // turn ends at 3 s, buffered sound still plays
        await b.clock.advance(1)
        a.microphoneSpeech()
        a.heard("yes please")               // not a match for what Vega said
        await b.clock.advance(1)
        #expect(b.ends.isEmpty)
        a.voicePlayed()
        a.microphoneSpeech()
        a.heard("yes please")
        await b.clock.advance(1)
        #expect(b.ends == [.yes])
    }

    // MARK: Rule 4: asking again

    @Test func silenceIsAskedAgainTwiceShorterAndThenEnds() async {
        await b.startAndAsk()
        await b.clock.advance(11.9)
        #expect(b.asks.count == 1)
        await b.clock.advance(0.2)
        #expect(b.asks.count == 2)
        await b.clock.advance(12)
        #expect(b.asks.count == 3)
        #expect(b.asks.dropFirst().allSatisfy { $0.words.count < Bench.question.count })
        await b.clock.advance(11.7)
        #expect(b.ends.isEmpty)
        await b.clock.advance(0.3)
        #expect(b.ends == [.noAnswer])
        #expect(b.asks.count == 3)
    }

    @Test func unclearWordsAreAskedAgainSooner() async {
        await b.startAndAsk()           // done at 3 s
        a.heard("hmm what")
        await b.clock.advance(4.9)
        #expect(b.asks.count == 1)
        await b.clock.advance(0.2)
        #expect(b.asks.count == 2)
    }

    @Test func aYesAfterTheSecondAskingCounts() async {
        await b.startAndAsk()
        await b.clock.advance(12.1)
        a.voiceSpeaks()
        await b.clock.advance(1)
        a.voiceDone()
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.ends == [.yes])
        #expect(b.reads.allSatisfy { $0.asked.hasPrefix(Bench.question) })
        #expect(b.reads.contains { $0.asked.hasSuffix(b.asks[1].words) })
    }

    @Test(arguments: [0.3, 1.0]) func talkInTheRoomUsesUpATryAtMostEveryEightSeconds(gap: Double) async {
        await b.startAndAsk()
        while a.isOpen, b.clock.now < .seconds(200) {
            a.heard("and then she said")
            await b.clock.advance(gap)
        }
        #expect(b.ends == [.noAnswer])
        #expect(b.asks.count == 3)
        let moments = b.asks.map(\.at) + b.endedAt
        for (earlier, later) in zip(moments, moments.dropFirst()) { #expect(later - earlier >= .seconds(8)) }
    }

    @Test func itNeverAsksWhileTheVoiceSpeaks() async {
        b.start()
        await b.voice(for: 30)
        #expect(b.asks.count == 1)
        #expect(a.isOpen)
    }

    @Test func aYesInTheLastMomentIsNotTalkedOver() async {
        await b.startAndAsk()
        await b.clock.advance(11.8)
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.asks.count == 1)
        #expect(b.ends == [.yes])
    }

    // MARK: Rule 5: the voice does not ask

    @Test func aSilentVoiceGetsTheWholeQuestionOnceMore() async {
        b.start()
        await b.clock.advance(4.9)
        #expect(b.asks.count == 1)
        await b.clock.advance(0.2)
        #expect(b.asks.map(\.words) == [Bench.question, Bench.question])
        await b.clock.advance(11.8)
        #expect(b.asks.count == 2)
        await b.clock.advance(100)
        #expect(b.asks.map(\.at) == [0, 5, 17, 29].map { Duration.seconds($0) })
        #expect(b.asks.allSatisfy { $0.words == Bench.question })   // it was never heard, so never shortened
        #expect(b.ends == [.noAnswer])
        #expect(b.endedAt == [.seconds(41)])
    }

    @Test func aYesToAQuestionThatWasNeverAskedDoesNotCount() async {
        b.start()
        await b.clock.advance(4)
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(3)
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(100)
        #expect(b.ends == [.noAnswer])
    }

    // MARK: Rule 6: one end, nothing after it

    @Test func startWhileOpenClosesTheOldOneFirst() {
        var order: [String] = []
        b.whenAsked = { order.append("ask") }
        b.whenEnded = { _ in order.append("end") }
        b.start("First?")
        b.start("Second?")
        #expect(order == ["ask", "end", "ask"])
        #expect(b.ends == [.no])
        #expect(a.isOpen)
    }

    @Test func lateWordsOfTheFirstQuestionDoNotAnswerTheSecond() async {
        await b.startAndAsk()
        a.microphoneSpeech()
        a.heard("yes")                  // cut off by the second question
        b.start("Send the mail?")
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(0.5)
        a.voiceSpeaks()
        await b.clock.advance(0.9)
        a.microphoneSpeech()
        a.heard("yes")                  // 1.4 s late
        a.voiceDone()
        await b.clock.advance(2)
        #expect(b.ends == [.no])
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(1)
        #expect(b.ends == [.no, .yes])
    }

    @Test func theNextQuestionMayStartInsideEnded() async {
        b.whenEnded = { [b] _ in if b.ends.count == 1 { b.start("Second?") } }
        await b.startAndAsk()
        a.heard("no")
        #expect(b.ends == [.no])
        #expect(b.asks.last?.words == "Second?")
        #expect(a.isOpen)
        await b.clock.advance(200)
        #expect(b.ends == [.no, .noAnswer])
    }

    @Test func cancelInsideAskEndsItOnce() async {
        b.whenAsked = { [b] in b.approval.cancel() }
        b.start()
        await b.clock.advance(60)
        #expect(b.ends == [.no])
        #expect(b.asks.count == 1)
    }

    @Test func nothingHappensAfterTheEnd() async {
        await b.startAndAsk()
        a.heard("no")
        a.microphoneSpeech()
        a.heard("yes")
        a.clicked(true)
        a.cancel()
        a.voiceSpeaks()
        a.voiceDone()
        await b.clock.advance(100)
        #expect(b.ends == [.no])
        #expect(b.asks.count == 1)
    }

    @Test func nothingHappensWithoutAStart() async {
        a.cancel()
        a.clicked(true)
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(60)
        #expect(b.ends.isEmpty && b.asks.isEmpty && !a.isOpen)
    }

    @Test func cancelWhileAPieceWaits() async {
        await b.startAndAsk()
        a.microphoneSpeech()
        a.heard("yes")
        await b.clock.advance(0.5)
        a.cancel()
        await b.clock.advance(60)
        #expect(b.ends == [.no])
    }

    @Test(arguments: [true, false]) func clickAndWordAtTheSameMoment(clickFirst: Bool) async {
        await b.startAndAsk()
        if clickFirst { a.clicked(true) }
        a.heard("no")
        if !clickFirst { a.clicked(true) }
        await b.clock.advance(60)
        #expect(b.ends == [clickFirst ? .yes : .no])
    }

    @Test func aClickDecidesAtOnceEvenWhileTheVoiceSpeaks() {
        b.start()
        a.voiceSpeaks()
        a.clicked(true)
        #expect(b.ends == [.yes])
    }

    @Test func aNoBeatsATimerThatIsLate() async {
        await b.startAndAsk()
        a.microphoneSpeech()
        a.heard("yes")
        b.clock.passWithoutTimers(1.2)
        a.heard("no wait")
        await b.clock.advance(5)
        #expect(b.ends == [.no])
    }

    @Test func itIsFreedWhileATimerRuns() async {
        let clock = TestClock()
        var approval: SpokenApproval? = SpokenApproval(
            now: { clock.now }, sleep: { await clock.sleep($0) }, read: { heard, _, _, _ in standInRead(heard) },
            ask: { _ in }, ended: { _ in })
        weak var gone = approval
        approval?.start(question: "Delete?", money: false)
        await clock.advance(1)
        approval = nil
        #expect(gone == nil)
        await clock.advance(60)
    }

    @Test func theRealClockWorksToo() async throws {
        var ends: [SpokenApproval.End] = []
        let approval = SpokenApproval(ask: { _ in }, ended: { ends.append($0) })
        approval.start(question: "Delete?", money: false)
        try await Task.sleep(for: .milliseconds(20))
        #expect(approval.isOpen)
        approval.clicked(true)
        #expect(ends == [.yes])
    }

    // MARK: Any order

    @Test(arguments: 1...300) func anyOrderEndsOnceAndNeverSaysYesByItself(seed: UInt64) async {
        var random = SeededRandom(state: seed)
        var starts = 0, clickedYes = false, voiceSpoke = false, yesHeard = false, noHeard = false
        func forget() { (clickedYes, voiceSpoke, yesHeard, noHeard) = (false, false, false, false) }
        b.whenEnded = { [b] end in
            #expect(b.ends.count == starts)
            if end == .yes { #expect(clickedYes || (voiceSpoke && yesHeard && !noHeard)) }
        }
        for _ in 0..<120 {
            switch Int.random(in: 0..<20, using: &random) {
            case 0, 1:
                a.cancel()      // so that the old end is judged by the old facts
                forget()
                starts += 1
                b.start("Question \(starts)?")
            case 2: a.cancel()
            case 3: clickedYes = a.isOpen; a.clicked(true)
            case 4: a.clicked(false)
            case 5...8: yesHeard = true; a.microphoneSpeech(); a.heard(["yes", " please", " do it"].randomElement(using: &random)!)
            case 9: noHeard = true; a.heard("no")
            case 10: a.heard("hmm")
            case 11...13: voiceSpoke = true; a.voiceSpeaks()
            case 14, 15: a.voiceDone()
            case 16: b.clock.passWithoutTimers(1)
            default: await b.clock.advance(Double.random(in: 0.05...4, using: &random))
            }
            #expect(b.ends.count == starts - (a.isOpen ? 1 : 0))
        }
        await b.clock.advance(100)
        #expect(!a.isOpen)
        #expect(b.ends.count == starts)
    }
}

/// SplitMix64: the same order for the same seed on every machine.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}


// MARK: Refusing the way

@MainActor @Test func refusingTheWayEndsWithTheOwnersWordsAndNeverApproves() async {
    let clock = TestClock()
    var ends: [SpokenApproval.End] = []
    let approval = SpokenApproval(
        now: { clock.now }, sleep: { await clock.sleep($0) },
        read: { SpokenAnswer.read($0, asked: $1, money: $2, names: $3) },
        ask: { _ in }, ended: { ends.append($0) })
    approval.start(question: "Press Alt+F4 once. This closes a window.", money: false)
    await clock.advance(1)
    approval.voiceSpeaks()
    await clock.advance(2)
    approval.voiceDone()
    approval.microphoneSpeech()
    let words = "Don't close it with Alt+F4, close it with the mouse"
    approval.heard(words)
    #expect(ends == [.otherWay(words)])
    #expect(!approval.isOpen)
}

@MainActor @Test func aWayRefusalAloneOrAPlainNoStaysNo() async {
    let asked = "Press Alt+F4 once. This closes a window."
    func fresh() -> (SpokenApproval, TestClock, () -> [SpokenApproval.End]) {
        let clock = TestClock()
        var ends: [SpokenApproval.End] = []
        let approval = SpokenApproval(
            now: { clock.now }, sleep: { await clock.sleep($0) },
            read: { SpokenAnswer.read($0, asked: $1, money: $2, names: $3) },
            ask: { _ in }, ended: { ends.append($0) })
        return (approval, clock, { ends })
    }
    // A whole final sentence that only refuses the way is a plain no.
    do {
        let (approval, clock, ends) = fresh()
        approval.start(question: asked, money: false)
        await clock.advance(1); approval.voiceSpeaks(); await clock.advance(2); approval.voiceDone()
        approval.transcript(itemId: "a", piece: "", final: "Don't close it with Alt+F4")
        #expect(ends() == [.no])
    }
    // Streamed pieces: the way refusal waits for a possible other way, then stays a no.
    do {
        let (approval, clock, ends) = fresh()
        approval.start(question: asked, money: false)
        await clock.advance(1); approval.voiceSpeaks(); await clock.advance(2); approval.voiceDone()
        approval.microphoneSpeech()
        approval.transcript(itemId: "a", piece: "Don't close it with Alt+F4", final: nil)
        #expect(ends().isEmpty)
        await clock.advance(1)
        #expect(ends() == [.no])
    }
    // "No, don't close it" is a plain no at once.
    do {
        let (approval, clock, ends) = fresh()
        approval.start(question: asked, money: false)
        await clock.advance(1); approval.voiceSpeaks(); await clock.advance(2); approval.voiceDone()
        approval.microphoneSpeech()
        approval.heard("no, don't close it")
        #expect(ends() == [.no])
    }
    // Streamed pieces of a whole refusal of the way then the other way.
    do {
        let (approval, clock, ends) = fresh()
        approval.start(question: asked, money: false)
        await clock.advance(1); approval.voiceSpeaks(); await clock.advance(2); approval.voiceDone()
        approval.microphoneSpeech()
        approval.transcript(itemId: "a", piece: "Don't ", final: nil)
        #expect(ends().isEmpty)
        approval.transcript(itemId: "a", piece: "close it with Alt+F4, ", final: nil)
        #expect(ends().isEmpty)
        approval.transcript(itemId: "a", piece: "close it with the mouse", final: nil)
        #expect(ends() == [.otherWay("Don't close it with Alt+F4, close it with the mouse")])
    }
}
