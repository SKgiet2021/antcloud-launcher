import Foundation
import Testing
@testable import VegaKit

// MARK: The rules on their own, with time passed in

@Suite("Held voice")
struct HeldVoiceTests {
    @Test func earlyLieIsHeldAndTheSentenceAfterTheResultIsFree() {
        var voice = HeldVoice()
        let r1 = voice.ownerAnswered(now: .seconds(0))
        #expect(r1)
        #expect(voice.isHolding && voice.isAwaitingResult)

        // The model answers the owner's yes at once: held.
        let r2 = voice.sound(now: .milliseconds(200))
        #expect(r2)
        let r3 = voice.words(now: .milliseconds(250))
        #expect(r3)

        let r4 = voice.resultSent(now: .milliseconds(300))
        #expect(r4)
        #expect(!voice.isHolding && !voice.isAwaitingResult)

        // The sentence that began while held stays held to its end.
        let r5 = voice.sound(now: .milliseconds(400))
        #expect(r5)
        let r6 = voice.words(now: .milliseconds(450))
        #expect(r6)
        voice.sentenceEnded(now: .milliseconds(500))

        // The sentence after the result is heard.
        let r7 = !voice.sound(now: .milliseconds(700))
        #expect(r7)
        let r8 = !voice.words(now: .milliseconds(750))
        #expect(r8)
        let r9 = !voice.tellDue(now: .seconds(5))
        #expect(r9)
    }

    @Test func questionAndTalkOutsideTheWindowAreHeard() {
        var voice = HeldVoice()
        let r10 = !voice.sound(now: .seconds(1))
        #expect(r10)
        let r11 = !voice.words(now: .seconds(1) + .milliseconds(100))
        #expect(r11)
        voice.sentenceEnded(now: .seconds(1) + .milliseconds(200))

        let r12 = voice.ownerAnswered(now: .seconds(2))
        #expect(r12)
        let r13 = voice.sound(now: .seconds(2) + .milliseconds(100))
        #expect(r13)
        voice.sentenceEnded(now: .seconds(2) + .milliseconds(200))
        voice.ended(now: .seconds(2) + .milliseconds(300))

        // No answer at all: free at once for the next sentence.
        let r14 = !voice.sound(now: .seconds(2) + .milliseconds(400))
        #expect(r14)
        let r15 = !voice.words(now: .seconds(2) + .milliseconds(500))
        #expect(r15)
        let r16 = !voice.tellDue(now: .seconds(10))
        #expect(r16)
    }

    @Test func theSecondAskingAfterAnUnclearAnswerIsHeard() {
        var voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        let r17 = voice.sound(now: .seconds(0) + .milliseconds(500))
        #expect(r17)
        voice.sentenceEnded(now: .seconds(2))
        // Unclear words end the wait for a result at once.
        voice.ended(now: .seconds(2))
        let r18 = !voice.sound(now: .seconds(3))
        #expect(r18)
        let r19 = !voice.words(now: .seconds(3) + .milliseconds(100))
        #expect(r19)
    }

    @Test func endWithoutResultFreesTheVoiceAtOnce() {
        for _ in 0..<5 {
            var voice = HeldVoice()
            let r20 = voice.ownerAnswered(now: .seconds(0))
            #expect(r20)
            voice.ended(now: .seconds(1) + .milliseconds(100))
            let r21 = !voice.sound(now: .seconds(1) + .milliseconds(200))
            #expect(r21)
        }
    }

    @Test func aHeldSentenceStaysHeldAfterTheResultUntilItEnds() {
        // Turn complete.
        var voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        let r22 = voice.sound(now: .seconds(1))
        #expect(r22)
        voice.resultSent(now: .seconds(1) + .milliseconds(200))
        let r23 = voice.sound(now: .seconds(1) + .milliseconds(500))
        #expect(r23)
        let r24 = voice.words(now: .seconds(1) + .milliseconds(600))
        #expect(r24)
        voice.sentenceEnded(now: .seconds(1) + .milliseconds(700))
        let r25 = !voice.sound(now: .seconds(1) + .milliseconds(800))
        #expect(r25)

        // Interruption.
        voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        let r26 = voice.sound(now: .seconds(1))
        #expect(r26)
        voice.resultSent(now: .seconds(1) + .milliseconds(100))
        voice.sentenceEnded(now: .seconds(1) + .milliseconds(200))
        let r27 = !voice.sound(now: .seconds(1) + .milliseconds(300))
        #expect(r27)

        // A pause of one second in the sound.
        voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        let r28 = voice.sound(now: .seconds(1))
        #expect(r28)
        voice.resultSent(now: .seconds(1) + .milliseconds(100))
        let r29 = voice.sound(now: .seconds(1) + .milliseconds(600))
        #expect(r29)
        let r30 = !voice.sound(now: .seconds(2) + .milliseconds(700))
        #expect(r30)
    }

    @Test func neverHeldLongerThanTwelveSeconds() {
        var voice = HeldVoice()
        let r31 = voice.nextWake(now: .seconds(2)) == nil
        #expect(r31)
        let r32 = voice.ownerAnswered(now: .seconds(2))
        #expect(r32)
        let r33 = voice.nextWake(now: .seconds(2)) == .seconds(12)
        #expect(r33)
        let r34 = voice.nextWake(now: .seconds(11)) == .seconds(3)
        #expect(r34)

        let r35 = voice.sound(now: .seconds(3))
        #expect(r35)
        voice.sentenceEnded(now: .seconds(3) + .milliseconds(100))
        let r36 = voice.sound(now: .seconds(13) + .milliseconds(900))
        #expect(r36)
        voice.sentenceEnded(now: .seconds(14))
        let r37 = !voice.sound(now: .seconds(14))
        #expect(r37)
        let r38 = voice.nextWake(now: .seconds(14)) == nil
        #expect(r38)
    }

    @Test func theTwelveSecondsCountFromTheFirstAnswer() {
        var voice = HeldVoice()
        let r39 = voice.ownerAnswered(now: .seconds(0))
        #expect(r39)
        let r40 = !voice.ownerAnswered(now: .seconds(5))
        #expect(r40)
        let r41 = voice.sound(now: .seconds(11) + .milliseconds(800))
        #expect(r41)
        voice.sentenceEnded(now: .seconds(11) + .milliseconds(900))
        let r42 = !voice.sound(now: .seconds(12))
        #expect(r42)
    }

    @Test func oneTellAfterSilenceWhenTheResultWentOut() {
        var voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        voice.resultSent(now: .seconds(2))
        let r43 = voice.nextWake(now: .seconds(2)) == .milliseconds(2500)
        #expect(r43)
        let r44 = voice.nextWake(now: .seconds(4)) == .milliseconds(500)
        #expect(r44)
        let r45 = !voice.tellDue(now: .milliseconds(4499))
        #expect(r45)
        let r46 = voice.tellDue(now: .milliseconds(4500))
        #expect(r46)
        let r47 = !voice.tellDue(now: .milliseconds(5000))
        #expect(r47)
        let r48 = voice.nextWake(now: .milliseconds(4500)) == nil
        #expect(r48)
    }

    @Test func noTellWhenSheSpeaksOrCallsSomethingAfterTheResult() {
        // She speaks the truth herself.
        var voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        voice.resultSent(now: .seconds(2))
        let r49 = !voice.sound(now: .seconds(3))
        #expect(r49)
        let r50 = !voice.tellDue(now: .seconds(6))
        #expect(r50)

        // A tool call came after the result: the job goes on.
        voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        voice.resultSent(now: .seconds(2))
        voice.toolCall(now: .seconds(3))
        let r51 = !voice.tellDue(now: .seconds(6))
        #expect(r51)

        // A tool call came while the voice was still held.
        voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        voice.toolCall(now: .seconds(1))
        voice.resultSent(now: .seconds(2))
        let r52 = !voice.tellDue(now: .seconds(6))
        #expect(r52)

        // The question ended after the result.
        voice = HeldVoice()
        voice.ownerAnswered(now: .seconds(0))
        voice.resultSent(now: .seconds(2))
        voice.ended(now: .seconds(2) + .milliseconds(500))
        let r53 = !voice.tellDue(now: .seconds(6))
        #expect(r53)
    }

    @Test func aTalkWithoutQuestionsNeverChanges() {
        var voice = HeldVoice()
        let r54 = !voice.sound(now: .seconds(0))
        #expect(r54)
        let r55 = !voice.words(now: .seconds(1))
        #expect(r55)
        voice.sentenceEnded(now: .seconds(2))
        voice.toolCall(now: .seconds(2))
        voice.ended(now: .seconds(2))
        let r56 = !voice.sound(now: .seconds(3))
        #expect(r56)
        let r57 = !voice.resultSent(now: .seconds(3))
        #expect(r57)
        let r58 = !voice.tellDue(now: .seconds(100))
        #expect(r58)
        let r59 = voice.nextWake(now: .seconds(0)) == nil
        #expect(r59)
    }
}

// MARK: Through the conversation

@Suite("Voice waits for the answer")
@MainActor
struct VoiceWaitsTests {
    private func asked(_ line: FakeLine, _ conv: Conversation, ends: @escaping @MainActor (SpokenApproval.End) -> Void) async throws {
        conv.asksAloud("Delete notes.txt", why: "This can delete something.", money: false, ended: ends)
        try await until { line.told.count == 1 }
        line.push(.said("Shall I delete notes.txt?"))
        try await until { conv.said.contains("Shall I") }
        line.push(.turnDone)
        try await Task.sleep(for: .milliseconds(1700))
    }

    @Test func earlyLieIsNeverHeardAndTheSentenceAfterTheResultIs() async throws {
        let line = DeskLine(), stub = Stub(), box = ConvDeskBox(), gate = DeskGate()
        let (conv, task) = try await connectedWithDesk(line, stub, box)
        var ends: [SpokenApproval.End] = []
        box.onAct = { [weak conv] _ in
            conv?.asksAloud("Delete notes.txt", why: "This can delete something.", money: false) { ends.append($0) }
            await gate.wait()
            return AgentReply(text: "Deleted notes.txt.", jpeg: Data([9]))
        }
        line.push(.heard("Delete notes.txt"))
        try await until { conv.heard == "Delete notes.txt" }
        deskCall(line, box, "p", .plan(wish: "Delete notes.txt", todo: ["Delete notes.txt"]))
        try await until { line.answers.count == 1 }
        deskCall(line, box, "a", .act(AgentStep(see: "the screen", point: 1, act: .wait(0.1))))
        try await until { line.answers.count == 2 }
        #expect(line.answers[1].id == "a" && line.answers[1].result.contains("aloud in one short question"))

        line.push(.said("Shall I delete notes.txt?"))
        try await until { conv.said.contains("Shall I") }
        line.push(.turnDone)
        try await Task.sleep(for: .milliseconds(1700))
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes"))
        try await until { ends == [.yes] }

        // The model hears the yes and says it deleted the file while the step is only starting.
        line.push(.sound(Data([4, 4])))
        line.push(.said("I have deleted notes.txt."))
        try await Task.sleep(for: .milliseconds(150))
        #expect(stub.played.isEmpty)
        #expect(conv.said == "Shall I delete notes.txt?")

        gate.open()
        try await until { line.told.contains { $0.contains("Deleted notes.txt.") } }
        // The held sentence still finishes unheard after the result.
        line.push(.sound(Data([5, 5])))
        try await Task.sleep(for: .milliseconds(100))
        #expect(stub.played.isEmpty)

        line.push(.turnDone)
        line.push(.sound(Data([6, 6])))
        line.push(.said("The file is gone."))
        try await until { stub.played == [Data([6, 6])] && conv.said == "The file is gone." }
        #expect(!line.told.contains { $0.contains("Tell the owner") })
        conv.end()
        await task.value
    }

    @Test func questionAndReAskingAreHeard() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        var ends: [SpokenApproval.End] = []
        conv.asksAloud("Delete notes.txt", why: "", money: false) { ends.append($0) }
        try await until { line.told.count == 1 }
        line.push(.sound(Data([1, 1])))
        line.push(.said("Shall I delete notes.txt?"))
        try await until { stub.played == [Data([1, 1])] && conv.said == "Shall I delete notes.txt?" }
        conv.voicePlayed()
        line.push(.turnDone)

        // Words that are no yes never mute her: they may be noise or her own echo.
        try await Task.sleep(for: .milliseconds(1700))
        line.push(.heard("banana"))
        try await until { conv.heard.contains("banana") }
        line.push(.sound(Data([2, 2])))
        line.push(.said("Sorry?"))
        try await until { stub.played == [Data([1, 1]), Data([2, 2])] }
        conv.voicePlayed()
        line.push(.turnDone)

        try await until({ line.told.count >= 2 }, timeout: .seconds(12))
        #expect(line.told[1].contains("no clear answer yet"))
        line.push(.sound(Data([3, 3])))
        line.push(.said("Shall I?"))
        try await until { stub.played == [Data([1, 1]), Data([2, 2]), Data([3, 3])] && conv.said == "Shall I?" }
        #expect(ends.isEmpty)
        conv.end()
        await task.value
    }

    @Test func noClickStopAndEndOfJobFreeTheVoice() async throws {
        // No.
        do {
            let line = FakeLine(), stub = Stub()
            let (conv, task) = try await connected(line, stub)
            var ends: [SpokenApproval.End] = []
            try await asked(line, conv) { ends.append($0) }
            line.push(.heard("no"))
            try await until { ends == [.no] }
            line.push(.sound(Data([1, 1])))
            line.push(.said("Okay, I won't."))
            try await until { stub.played == [Data([1, 1])] && conv.said == "Okay, I won't." }
            conv.end()
            await task.value
        }
        // A click in the bar.
        do {
            let line = FakeLine(), stub = Stub()
            let (conv, task) = try await connected(line, stub)
            try await asked(line, conv) { _ in }
            conv.settledByClick()
            line.push(.sound(Data([2, 2])))
            line.push(.said("Left alone."))
            try await until { stub.played == [Data([2, 2])] && conv.said == "Left alone." }
            conv.end()
            await task.value
        }
        // A stop.
        do {
            let line = FakeLine(), stub = Stub()
            let (conv, task) = try await connected(line, stub)
            var ends: [SpokenApproval.End] = []
            try await asked(line, conv) { ends.append($0) }
            try await microphoneSpeech(conv, line)
            line.push(.heard("yes"))
            try await until { ends == [.yes] }
            conv.deskStopped("You stopped it.")
            line.push(.sound(Data([3, 3])))
            try await until { stub.played == [Data([3, 3])] }
            conv.end()
            await task.value
        }
        // The end of the job.
        do {
            let line = FakeLine(), stub = Stub()
            let (conv, task) = try await connected(line, stub)
            var ends: [SpokenApproval.End] = []
            try await asked(line, conv) { ends.append($0) }
            try await microphoneSpeech(conv, line)
            line.push(.heard("yes"))
            try await until { ends == [.yes] }
            conv.finished("Deleted notes.txt.", good: true)
            line.push(.said("Deleted notes.txt."))
            try await until { conv.said == "Deleted notes.txt." }
            conv.end()
            await task.value
        }
    }

    @Test func oneShortTellWhenSheStaysSilentAfterTheResult() async throws {
        let line = DeskLine(), stub = Stub(), box = ConvDeskBox(), gate = DeskGate()
        let (conv, task) = try await connectedWithDesk(line, stub, box)
        var ends: [SpokenApproval.End] = []
        box.onAct = { [weak conv] _ in
            conv?.asksAloud("Delete notes.txt", why: "This can delete something.", money: false) { ends.append($0) }
            await gate.wait()
            return AgentReply(text: "Deleted notes.txt.", jpeg: Data([9]))
        }
        line.push(.heard("Delete notes.txt"))
        try await until { conv.heard == "Delete notes.txt" }
        deskCall(line, box, "p", .plan(wish: "Delete notes.txt", todo: ["Delete notes.txt"]))
        try await until { line.answers.count == 1 }
        deskCall(line, box, "a", .act(AgentStep(see: "the screen", point: 1, act: .wait(0.1))))
        try await until { line.answers.count == 2 }
        line.push(.said("Shall I delete notes.txt?"))
        try await until { conv.said.contains("Shall I") }
        line.push(.turnDone)
        try await Task.sleep(for: .milliseconds(1700))
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes"))
        try await until { ends == [.yes] }
        // The voice does not speak after the result.
        line.push(.turnDone)
        gate.open()
        try await until { line.told.contains { $0.contains("Deleted notes.txt.") } }
        try await until({ line.told.filter { $0.contains("Tell the owner in one short sentence") }.count == 1 }, timeout: .seconds(5))
        let tells = line.told.filter { $0.contains("Tell the owner in one short sentence") }
        #expect(tells.count == 1 && tells[0].contains("Deleted notes.txt."))
        try await Task.sleep(for: .milliseconds(300))
        #expect(line.told.filter { $0.contains("Tell the owner in one short sentence") }.count == 1)
        conv.end()
        await task.value
    }

    @Test func noTellWhenTheJobCallsTheNextStep() async throws {
        let line = DeskLine(), stub = Stub(), box = ConvDeskBox(), gate = DeskGate()
        let (conv, task) = try await connectedWithDesk(line, stub, box)
        var ends: [SpokenApproval.End] = []
        box.onAct = { [weak conv] _ in
            conv?.asksAloud("Delete notes.txt", why: "This can delete something.", money: false) { ends.append($0) }
            await gate.wait()
            return AgentReply(text: "Deleted notes.txt.", jpeg: Data([9]))
        }
        line.push(.heard("Delete notes.txt"))
        try await until { conv.heard == "Delete notes.txt" }
        deskCall(line, box, "p", .plan(wish: "Delete notes.txt", todo: ["Delete notes.txt"]))
        try await until { line.answers.count == 1 }
        deskCall(line, box, "a", .act(AgentStep(see: "the screen", point: 1, act: .wait(0.1))))
        try await until { line.answers.count == 2 }
        line.push(.said("Shall I delete notes.txt?"))
        try await until { conv.said.contains("Shall I") }
        line.push(.turnDone)
        try await Task.sleep(for: .milliseconds(1700))
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes"))
        try await until { ends == [.yes] }
        line.push(.turnDone)
        gate.open()
        try await until { line.told.contains { $0.contains("Deleted notes.txt.") } }
        // A new tool call comes instead of her words: the job goes on.
        line.push(.call(id: "s1", name: "task_status", arguments: [:]))
        try await until { line.answers.contains { $0.id == "s1" } }
        try await Task.sleep(for: .milliseconds(2800))
        #expect(!line.told.contains { $0.contains("Tell the owner") })
        conv.end()
        await task.value
    }

    @Test func neverHeldLongerThanTwelveSecondsInTheTalk() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        var ends: [SpokenApproval.End] = []
        try await asked(line, conv) { ends.append($0) }
        try await microphoneSpeech(conv, line)
        line.push(.heard("yes"))
        try await until { ends == [.yes] }
        line.push(.sound(Data([1, 1])))
        try await Task.sleep(for: .milliseconds(100))
        #expect(stub.played.isEmpty)
        line.push(.turnDone)
        try await Task.sleep(for: .milliseconds(11_500))
        line.push(.sound(Data([9, 9])))
        try await until { stub.played == [Data([9, 9])] }
        conv.end()
        await task.value
    }

    @Test func aTalkWithoutQuestionsIsUnchanged() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        line.push(.sound(Data([1, 2, 3])))
        line.push(.said("Hello."))
        try await until { stub.played == [Data([1, 2, 3])] && conv.said == "Hello." }
        line.push(.turnDone)
        line.push(.heard("hi"))
        try await until { conv.heard == "hi" }
        line.push(.sound(Data([4, 5])))
        try await until { stub.played.count == 2 }
        line.push(.interrupted)
        line.push(.said("Again."))
        try await until { conv.said == "Again." }
        conv.end()
        await task.value
    }
}
