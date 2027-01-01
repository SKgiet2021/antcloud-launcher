import CoreGraphics
import Foundation
import Testing
import VegaKit
@testable import Vega

@Suite("AgentRun")
struct AgentRunTests {
    private func job(_ points: [String], wish: String = "Open Notepad and write a note") -> AgentJob {
        AgentJob(wish: wish, todo: points.map { AgentJob.Point($0) })
    }

    @Test func refusalsComeInTheOrderOfQuickFromTalk() {
        #expect(AgentRun.refusal(ask: true, closing: true, busy: true, show: true, everyStep: true, stream: false, handOver: true) == "Not done: Switch to \"Do it\" to use your PC.")
        #expect(AgentRun.refusal(ask: false, closing: true, busy: true, show: true, everyStep: true, stream: false, handOver: true) == "Not done: I'm closing.")
        #expect(AgentRun.refusal(ask: false, closing: false, busy: true, show: true, everyStep: true, stream: false, handOver: true) == "Not done: I'm already doing something on your PC.")
        #expect(AgentRun.refusal(ask: false, closing: false, busy: false, show: false, everyStep: false, stream: false, handOver: true) == "Not done: the PC's screen is not open.")
        #expect(AgentRun.refusal(ask: false, closing: false, busy: false, show: false, everyStep: false, stream: true, handOver: true) == nil)
    }

    @Test func showAndEveryStepAskForTheAssistantWhenItIsThereAndForDoItWhenAlone() {
        #expect(AgentRun.refusal(ask: false, closing: false, busy: false, show: true, everyStep: false, stream: true, handOver: true) == "Not done: this mode shows or asks for each step; use do_on_pc.")
        #expect(AgentRun.refusal(ask: false, closing: false, busy: false, show: false, everyStep: true, stream: true, handOver: true) == "Not done: this mode shows or asks for each step; use do_on_pc.")
        #expect(AgentRun.refusal(ask: false, closing: false, busy: false, show: true, everyStep: false, stream: true, handOver: false) == AgentRun.switchToDoIt)
        #expect(AgentRun.refusal(ask: false, closing: false, busy: false, show: false, everyStep: true, stream: true, handOver: false) == AgentRun.switchToDoIt)
        #expect(AgentRun.switchToDoIt.contains("Do it"))
        #expect(AgentRun.switchToDoIt.hasPrefix("Not done: "))
    }

    @Test func aStepThatWorkedAndChangedTheScreenIsNotStuck() {
        let reply = AgentRun.actReply(say: "The text is typed.", list: "1. field: Search", jpeg: Data([1]), end: .did, changed: true, act: .type("hello", mark: nil, enter: false))
        #expect(reply.text == "The text is typed. 1. field: Search")
        #expect(reply.jpeg == Data([1]))
        #expect(!reply.stuck)
        #expect(!reply.over)
    }

    @Test func aStepReplyCarriesEachActionsChange() {
        let reply = AgentRun.actReply(say: "Filled and tabbed.", list: "", jpeg: nil, end: .did, changed: true,
                                      act: .fill("hello", mark: 3), then: [.press(KeyPress("tab")!)], actionChanges: [true, false])
        #expect(reply.actionChanges == [true, false])
    }

    @Test func aStepThatDidNotCarryOutOrChangedNothingIsStuck() {
        let cant = AgentRun.actReply(say: "There is no such button.", list: "", jpeg: nil, end: .cant, changed: true, act: .click(mark: 3, double: false, right: false))
        #expect(cant.stuck)
        #expect(cant.text == "There is no such button.")
        let same = AgentRun.actReply(say: "Clicked it.", list: "1. button: Play", jpeg: Data(), end: .did, changed: false, act: .click(mark: 1, double: false, right: false))
        #expect(same.stuck)
        #expect(same.text == "Clicked it. 1. button: Play")
    }

    @Test func aRefusedStepSaysNotToTryItAnotherWay() {
        let reply = AgentRun.actReply(say: "The owner said no.", list: "1. button: Delete", jpeg: nil, end: .refused, changed: false, act: .click(mark: 2, double: false, right: false))
        #expect(reply.text == "The owner said no. 1. button: Delete. Do not try this another way. Tell the owner.")
        #expect(reply.stuck)
        #expect(!reply.over)
    }

    @Test func waitVolumeAndMuteAreNeverStuckForAnUnchangedPicture() {
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .wait(1)))
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .volume(30)))
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .mute(true)))
        #expect(AgentRun.stuck(end: .did, changed: false, act: .press(KeyPress("ctrl+t")!)))
        #expect(AgentRun.stuck(end: .cant, changed: true, act: .wait(1)))
    }

    @Test func theScreenNowAndAFailedLookArePlainWords() {
        let now = AgentRun.screenReply(jpeg: Data([7]), list: "1. button: Save")
        #expect(now.text == "This is the screen now. 1. button: Save")
        #expect(now.jpeg == Data([7]))
        #expect(!now.stuck && !now.over)
        let failed = AgentRun.lookFailed("The stream sent no picture.")
        #expect(failed.text == "Not seen: The stream sent no picture.")
        #expect(failed.stuck)
        #expect(!failed.over)
    }

    @Test func aLostStreamEndsWithTheSameSentenceAsAQuickFailure() {
        let gone = AgentRun.noStreamReply()
        #expect(gone.text == PilotError.noStream.localizedDescription)
        #expect(gone.text == "Start your PC in Antcloud first, then ask me again.")
        #expect(gone.over)
        let ended = AgentRun.overReply(for: .failed(say: gone.text))
        #expect(ended.text == gone.text)
        #expect(ended.over)
    }

    @Test func everyCallWaitingWhenTheJobEndsGetsTheReasonOver() {
        let stopped = AgentRun.overReply(for: .stopped(say: "Stopped. Your PC is yours again.", told: "The owner stopped it."))
        #expect(stopped.text == "The owner stopped it.")
        #expect(stopped.over)
        let hand = AgentRun.overReply(for: .stopped(say: "You took the mouse, so I stopped.", told: "You took the mouse, so I stopped."))
        #expect(hand.text == "You took the mouse, so I stopped.")
        #expect(hand.over)
        let finished = AgentRun.overReply(for: .finished(say: "Done.", done: true))
        #expect(finished.text == "The job is over.")
        #expect(finished.over)
        let failed = AgentRun.overReply(for: .failed(say: "No stream."))
        #expect(failed.text == "No stream.")
        #expect(failed.over)
        #expect(AgentRun.overReply(for: nil).over)
    }

    @Test func stoppedTellsTheOwnerOrUsesTheReasonItWasGiven() {
        #expect(AgentRun.stopTold(because: nil, closing: false) == "The owner stopped it.")
        #expect(AgentRun.stopTold(because: "  ", closing: false) == "The owner stopped it.")
        #expect(AgentRun.stopTold(because: nil, closing: true) == "I'm closing.")
        #expect(AgentRun.stopTold(because: "You took the mouse, so I stopped.", closing: false) == "You took the mouse, so I stopped.")
    }

    @Test func finishSayAndMemoryAreShortPlainWords() {
        #expect(AgentRun.finishSay("The note is written.", done: true) == "The note is written.")
        #expect(AgentRun.finishSay("  ", done: true) == "Done.")
        #expect(AgentRun.finishSay("", done: false) == "Not done.")
        #expect(AgentRun.remembered(wish: "Open Notepad", say: "Notepad is open.") == "Open Notepad: Notepad is open.")
        #expect(AgentRun.remembered(wish: "Open Notepad", say: "") == "Open Notepad")
        #expect(AgentRun.remembered(wish: "", say: "Done.") == "Done.")
    }

    @Test func theListNoteAndStateWordsArePlain() {
        var list = job(["Open Notepad", "Write the note", "Save it"], wish: "  Write\n a note ")
        list.todo[0].state = .done
        list.todo[1].state = .working
        #expect(AgentRun.listNote(list) == "Write a note | 1. [done] Open Notepad | 2. [working] Write the note | 3. [open] Save it")
        #expect(AgentRun.stateWords(.done) == "done")
        #expect(AgentRun.stateWords(.working) == "working on it")
        #expect(AgentRun.stateWords(.open) == "to do")
    }

    @Test func kindsOfStepsNeverHoldTheOwnersWords() throws {
        let keys = try #require(KeyPress("ctrl+t"))
        let cases: [(AgentDo, String)] = [
            (.open("Notepad"), "open"), (.site("YouTube", search: "lofi"), "site"), (.folder("Downloads"), "folder"),
            (.show("Notepad"), "show"), (.close("Steam"), "close"),
            (.click(mark: 1, double: false, right: false), "click"),
            (.click(mark: 1, double: true, right: false), "double_click"),
            (.click(mark: 1, double: false, right: true), "right_click"),
            (.type("my secret hello", mark: 2, enter: true), "type"), (.press(keys), "press"),
            (.scroll(down: true, pages: 2, mark: nil), "scroll"), (.drag(from: 1, to: 2), "drag"),
            (.volume(30), "volume"), (.mute(true), "mute"), (.wait(1), "wait"),
        ]
        for (act, kind) in cases {
            #expect(AgentRun.kind(of: act) == kind)
            #expect(!AgentRun.kind(of: act).contains("secret"))
        }
        #expect(AgentRun.stepWords(AgentStep(see: " Notepad is open. ", point: 1, act: .open("Notepad"))) == "Notepad is open.")
        #expect(AgentRun.stepWords(AgentStep(see: "", point: 1, act: .click(mark: 1, double: false, right: false))) == "click")
        #expect(AgentRun.notDone("No such window.") == "Not done: No such window.")
        #expect(AgentRun.notDone("No such window!") == "Not done: No such window!")
        #expect(AgentRun.notDone("  ") == "Not done.")
    }

    @Test @MainActor func gateEndsOnceAndWakesEveryCallThatWaits() async {
        let gate = AgentGate()
        #expect(!gate.isOver)
        let a: AgentOnce<Int> = gate.once(of: Int.self)
        let b: AgentOnce<Int> = gate.once(of: Int.self)
        let waitA = Task { await a.wait() }
        let waitB = Task { await b.wait() }
        let ending = Task { await gate.waitEnd() }
        await Task.yield()
        let stop = AgentEnd.stopped(say: "Stopped. Your PC is yours again.", told: "The owner stopped it.")
        #expect(gate.close(stop) == stop)
        #expect(gate.isOver)
        // A second ending never replaces the first.
        #expect(gate.close(.finished(say: "Done.", done: true)) == stop)
        #expect(await waitA.value == nil)
        #expect(await waitB.value == nil)
        #expect(await ending.value == stop)
        #expect(await gate.waitEnd() == stop)
        // A call made after the job is over returns at once.
        let late: AgentOnce<Int> = gate.once(of: Int.self)
        late.offer(5)
        #expect(await late.wait() == nil)
    }

    @Test @MainActor func onceKeepsTheFirstAnswerAndNeverResumesTwice() async {
        let once = AgentOnce<String>()
        once.offer("first")
        once.offer("second")
        #expect(await once.wait() == "first")
        #expect(await once.wait() == "first")
        once.close()
        #expect(await once.wait() == "first")
        #expect(once.isClosed)

        // Closed before the work answered: the late answer is dropped.
        let closed = AgentOnce<String>()
        closed.close()
        closed.offer("late")
        #expect(await closed.wait() == nil)
    }

    @Test @MainActor func onceClosedWhileWaitingReturnsNilAndAnAnswerFirstWins() async {
        let closed = AgentOnce<String>()
        let waiting = Task { await closed.wait() }
        await Task.yield()
        closed.close()
        #expect(await waiting.value == nil)
        closed.offer("late")
        #expect(await closed.wait() == nil)

        let answered = AgentOnce<String>()
        let waiting2 = Task { await answered.wait() }
        await Task.yield()
        answered.offer("answer")
        answered.close()
        #expect(await waiting2.value == "answer")
    }

    @Test func aHoverThatChangesNothingIsStuckAndOneThatShowsSomethingIsNot() {
        #expect(AgentRun.stuck(end: .did, changed: false, act: .hover(mark: 3)))
        #expect(!AgentRun.stuck(end: .did, changed: true, act: .hover(mark: 3)))
        let stuck = AgentRun.actReply(say: "Pointed at Play.", list: "", jpeg: nil, end: .did, changed: false, act: .hover(mark: 3))
        #expect(stuck.stuck)
        let showed = AgentRun.actReply(say: "Pointed at Play.", list: "", jpeg: nil, end: .did, changed: true, act: .hover(mark: 3))
        #expect(!showed.stuck)
        #expect(AgentRun.stuck(end: .cant, changed: true, act: .hover(mark: 3)))
    }

    @Test func aSlideThatChangesNothingIsStuck() {
        #expect(AgentRun.stuck(end: .did, changed: false, act: .slide(mark: 4, percent: 50)))
        #expect(!AgentRun.stuck(end: .did, changed: true, act: .slide(mark: 4, percent: 50)))
    }

    @Test func aPlacedWindowIsNotJudgedByThePictureWhenTheHelperSaidYes() {
        // The helper carried it out: the picture may look the same and it is still not stuck.
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .place("Notepad", "left")))
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .place(nil, "minimize")))
        let reply = AgentRun.actReply(say: "Moved Notepad left.", list: "", jpeg: nil, end: .did, changed: false, act: .place("Notepad", "left"))
        #expect(!reply.stuck)
        // The helper did not say yes: stuck.
        #expect(AgentRun.stuck(end: .cant, changed: true, act: .place("Notepad", "left")))
        #expect(AgentRun.stuck(end: .refused, changed: true, act: .place("Notepad", "left")))
    }

    @Test func stepsWithThenCountEveryActForStuck() {
        // A wait followed by a hover that changed nothing is stuck.
        #expect(AgentRun.stuck(end: .did, changed: false, act: .wait(1), then: [.hover(mark: 2)]))
        // A hover that changed nothing followed by a place the helper did is still stuck for the hover.
        #expect(AgentRun.stuck(end: .did, changed: false, act: .hover(mark: 2), then: [.place("Notepad", "left")]))
        // Only acts not judged by the picture: never stuck for an unchanged picture.
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .place("Notepad", "left"), then: [.wait(1)]))
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .volume(40), then: [.mute(true), .wait(0.5)]))
        let reply = AgentRun.actReply(say: "Placed it and waited.", list: "", jpeg: nil, end: .did, changed: false, act: .place("Notepad", "right"), then: [.wait(1)])
        #expect(!reply.stuck)
        let failed = AgentRun.actReply(say: "Typed it.", list: "", jpeg: nil, end: .did, changed: false, act: .type("hi", mark: nil, enter: false), then: [.press(KeyPress("enter")!)])
        #expect(failed.stuck)
    }

    @Test func kindsOfTheNewActionsNeverHoldTheOwnersWords() {
        #expect(AgentRun.kind(of: .hover(mark: 1)) == "hover")
        #expect(AgentRun.kind(of: .slide(mark: 2, percent: 30)) == "slide")
        #expect(AgentRun.kind(of: .place("Secret Window", "left")) == "place")
    }

    @Test func aBarLineStaysShort() {
        #expect(AgentRun.shortLine("Click \"Save\"") == "Click \"Save\"")
        let long = "Click \"Save\" then wait 1 second then press Enter then scroll down then click \"Next\" then type the whole text then press Enter"
        let short = AgentRun.shortLine(long)
        #expect(short.count <= 72)
        #expect(short.hasSuffix("…"))
        #expect(!short.contains("\n"))
        #expect(AgentRun.shortLine("one\n two   three") == "one two three")
    }
}
