import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let start = Date(timeIntervalSince1970: 1_000)
private func click(_ on: String) -> Step { Step(say: "", move: .click(.zero, .left, count: 1, on: on), risk: nil, note: nil) }
private func press(_ keys: String) -> Step { Step(say: "", move: .press(KeyPress(keys)!), risk: nil, note: nil) }
/// #expect cannot change a struct, so the tests hold it in a class.
private final class Trust {
    var it = SpokenTrust()
    func covers(_ step: Step, why: String, now: Date = Date()) -> Bool { it.covers(step, why: why, now: now) }
    func agreed(_ step: Step, why: String, now: Date = Date()) { it.agreed(step, why: why, now: now) }
}
private let deleting = "This can delete something."
private let installs = "This installs something."

@Test func astraReviewOneConfirmationCannotDeleteMore() {
    let trust = Trust()
    for next in [click("Yes, delete all"), Step(say: "", move: .click(.zero, .left, count: 2, on: "Yes"), risk: nil, note: nil),
                 Step(say: "Press Enter 3 times", move: .press(KeyPress("enter")!), risk: nil, note: nil)] {
        trust.agreed(click("Delete"), why: deleting, now: start)
        #expect(!trust.covers(next, why: deleting, now: start + 1))
    }
}

@Test func astraReviewInstallIsNotPermissionForAnotherProgram() {
    let trust = Trust()
    trust.agreed(click("Install Notes"), why: installs, now: start)
    #expect(!trust.covers(click("Install Games"), why: installs, now: start + 1))
    trust.agreed(click("Install Notes"), why: installs, now: start)
    #expect(!trust.covers(click("Install"), why: installs, now: start + 600))
}

@Test func astraReviewPaymentOutranksGenericConfirmation() {
    let words = ["Are you sure?", "Buy now", "Cancel"].enumerated().map { Word(id: $0.offset, text: $0.element, box: .zero) }
    let scene = Guard.Scene(words: words, size: CGSize(width: 1000, height: 500))
    for next in [press("enter"), click("Yes, install")] {
        #expect(Guard.check(next, on: scene) == .ask("This can cost money."))
    }
}

@Test func astraReviewEnterCannotReuseDeletionToSendOrPay() {
    for (labels, reason) in [(["Are you sure?", "Send", "Cancel"], "This sends something in your name."),
                             (["Delete", "Pay now", "Cancel"], "This can cost money."),
                             (["Send", "Buy now", "Cancel"], "This can cost money.")] {
        let words = labels.enumerated().map { Word(id: $0.offset, text: $0.element, box: .zero) }
        #expect(Guard.check(press("enter"), on: Guard.Scene(words: words)) == .ask(reason))
    }
}

@Test func astraReviewAgreeingToTheConfirmationDoesNotStartAnotherDeletion() {
    let trust = Trust()
    for first in [press("enter"), click("Yes"), click("OK")] {
        trust.agreed(first, why: deleting, now: start)
        #expect(!trust.covers(click("Yes"), why: deleting, now: start + 1))
    }
}

@Test func jarvisClosesWithoutAskingButNotAGame() {
    let trust = Trust()
    #expect(trust.covers(press("alt+f4"), why: SpokenTrust.plainClose))
    #expect(!trust.covers(press("alt+f4"), why: "This closes a window."))
    #expect(!trust.covers(press("alt+f4"), why: "The game may not have saved your progress."))
    #expect(!trust.covers(press("alt+f4"), why: "This closes a window. A page on the screen gave orders."))
}

@Test func aYesToDeletingCoversOneConfirmationOnly() {
    let trust = Trust()
    #expect(!trust.covers(press("enter"), why: deleting, now: start))
    trust.agreed(click("Delete"), why: deleting, now: start)
    #expect(trust.covers(press("enter"), why: deleting, now: start + 5))
    #expect(!trust.covers(press("enter"), why: deleting, now: start + 6))
}

@Test func aYesToDeletingNeverCoversAnotherDeleteOrALateOne() {
    let trust = Trust()
    trust.agreed(click("Delete"), why: deleting, now: start)
    #expect(!trust.covers(click("Delete"), why: deleting, now: start + 2))
    trust.agreed(click("Delete"), why: deleting, now: start)
    #expect(!trust.covers(press("delete"), why: deleting, now: start + 2))
    trust.agreed(click("Delete"), why: deleting, now: start)
    #expect(!trust.covers(click("Yes"), why: deleting, now: start + 21))
    trust.agreed(click("Delete"), why: deleting, now: start)
    #expect(trust.covers(click("Yes"), why: "This can't be undone.", now: start + 2))
}

@Test func moneyAndMessagesAreAlwaysAsked() {
    let trust = Trust()
    for why in ["This can cost money.", "This sends something in your name.", "This changes an account or a permission.",
                "This turns the PC off, and your session with it.", "This runs a command.", "This throws away changes that are not saved.", "You asked me to check every step."] {
        trust.agreed(click("OK"), why: why, now: start)
        #expect(!trust.covers(press("enter"), why: why, now: start + 1))
    }
}

@Test func oneYesCoversTheRestOfAnInstall() {
    let trust = Trust()
    #expect(!trust.covers(click("Install"), why: installs))
    trust.agreed(click("Download and install"), why: installs)
    #expect(trust.covers(click("Install"), why: installs))
    let size = CGSize(width: 1000, height: 500)
    #expect(Guard.check(click("Run anyway"), on: Guard.Scene(size: size)) == .ask("Windows warns about this program."))
    #expect(Guard.check(click("Update and restart"), on: Guard.Scene(size: size)) == .ask("This turns the PC off, and your session with it."))
    #expect(Guard.check(click("Install"), on: Guard.Scene(size: size)) == .ask(installs))
}

@Test func aBrowserIsNoGameButAGameNamedEdgeIs() {
    #expect(!AgentHand.isGame("battle.net - Profile 1 - Microsoft Edge", ["Battle.net"]))
    #expect(AgentHand.isGame("Edge of Eternity", ["Edge of Eternity"]))
}

@Test func talkInTheRoomIsNoYes() {
    #expect(SpokenAnswer.read("Sure, I can do that.", asked: "Delete the file", money: false) != .yes)
    #expect(SpokenAnswer.read("Yes, delete it.", asked: "Delete the file", money: false) == .yes)
}

@Test func enterInAnInstallerIsNotSending() {
    let words = [Word(id: 1, text: "Send", box: CGRect(x: 10, y: 10, width: 40, height: 20))]
    func verdict(_ window: String) -> Guard.Verdict {
        let buttons = ["Next", "Cancel"].enumerated().map { Control(id: $0.offset, kind: "button", name: $0.element, box: .zero) }
        return Guard.check(press("enter"), on: Guard.Scene(words: words, size: CGSize(width: 1000, height: 500), controls: ControlList(window: window, all: buttons)))
    }
    #expect(verdict("Setup - Microsoft Visual Studio Code (User)") == .go)
    #expect(verdict("Exit Setup") == .go)
    #expect(verdict("Setup - Chat - Brave") == .ask("This sends something in your name."))
    #expect(verdict("Discord") == .ask("This sends something in your name."))
}

@Test func anAddressIsNoQuestion() {
    #expect(!AgentHand.asks("google.com/search?q=Brave%20GPT%20Astra"))
    #expect(AgentHand.asks("Do you want to save changes?"))
    #expect(AgentHand.asks("Save \"notes?\" now"))
}

@Test func aYesMayNameWhatIsClosed() {
    #expect(SpokenAnswer.read("Yes, all the tabs.", asked: "Press Alt+F4 once", money: false) == .yes)
    #expect(SpokenAnswer.read("Yes, but not the tabs.", asked: "Press Alt+F4 once", money: false) != .yes)
}
