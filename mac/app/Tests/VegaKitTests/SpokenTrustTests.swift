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
    func covers(_ step: Step, why: String, now: Date = Date(), front: String? = nil) -> Bool { it.covers(step, why: why, now: now, front: front) }
    func agreed(_ step: Step, why: String, now: Date = Date(), front: String? = nil) { it.agreed(step, why: why, now: now, front: front) }
    func carriedOut() { it.carriedOut() }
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
    trust.agreed(click("Download and install"), why: installs, front: "Setup - Notes")
    #expect(trust.covers(click("Install"), why: installs, front: "Setup - Notes"))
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


@Test func oneInstallerYesCoversNoOtherInstaller() {
    let trust = Trust()
    trust.agreed(click("Install"), why: installs, now: start, front: "Setup - Notes 2.0 - Step 1 of 4")
    #expect(trust.covers(click("Next"), why: installs, now: start + 10, front: "Setup - Notes 2.0 - Step 2 of 4"))
    #expect(trust.covers(click("Continue"), why: installs, now: start + 20, front: "Installing Notes 2.0 - 45%"))
    #expect(trust.covers(click("Next"), why: installs, now: start + 30, front: "Setup - Notes 2.0 - Page 2 of 4 (50%)"))
    #expect(!trust.covers(click("Next"), why: installs, now: start + 10, front: "Setup - Notes 3.0 - Step 2 of 4"))
    #expect(!trust.covers(click("Next"), why: installs, now: start + 10, front: "Setup - Games - Step 2 of 4"))
    #expect(!trust.covers(click("Install"), why: installs, now: start + 10, front: "Setup - Notes - Install Games"))
    #expect(!trust.covers(click("Next"), why: installs, now: start + 10))
    #expect(!trust.covers(click("Next"), why: installs, now: start + 301, front: "Setup - Notes 2.0 - Step 3 of 4"))
}

@Test func anInstallerWithNoKnownWindowIsAskedAgain() {
    let trust = Trust()
    trust.agreed(click("Install Notes"), why: installs, now: start, front: "")
    #expect(!trust.covers(click("Install"), why: installs, now: start + 1, front: ""))
    #expect(!trust.covers(click("Install"), why: installs, now: start + 1, front: "Setup"))
}

@Test func shiftDeleteIsItsOwnQuestionAndNeverCovered() {
    let permanent = "This deletes it for good, without the Recycle Bin."
    let trust = Trust()
    #expect(!trust.covers(press("shift+delete"), why: permanent, now: start))
    trust.agreed(click("Delete"), why: deleting, now: start)
    #expect(!trust.covers(press("shift+delete"), why: permanent, now: start + 1))
    trust.agreed(press("shift+delete"), why: permanent, now: start)
    #expect(!trust.covers(click("Yes"), why: "This can't be undone.", now: start + 1))
    // Even under the ordinary deletion sentence it is not remembered.
    trust.agreed(press("shift+delete"), why: deleting, now: start)
    #expect(!trust.covers(click("Yes"), why: "This can't be undone.", now: start + 1))
}

@Test func shiftDeleteAndVendorKeysHaveTheirOwnRules() {
    let permanent = "This deletes it for good, without the Recycle Bin."
    let hands = "That touches Antcloud's own programs, which keep the PC reachable."
    let size = CGSize(width: 1000, height: 500)
    func front(_ title: String) -> Guard.Scene {
        Guard.Scene(size: size, controls: ControlList(window: title, all: []))
    }
    func hold(_ keys: String) -> Step {
        Step(say: "", move: .holdKey(KeyPress(keys)!, seconds: 1), risk: nil, note: nil)
    }
    #expect(Guard.check(Step(say: "", move: .press(KeyPress("shift+delete")!), risk: nil, note: nil), on: Guard.Scene(size: size)) == .ask(permanent))
    #expect(Guard.check(hold("shift+delete"), on: Guard.Scene(size: size)) == .ask(permanent))
    #expect(Guard.check(press("delete"), on: Guard.Scene(size: size)) == .ask(deleting))
    for title in ["Antcloud", "Apollo", "Sunshine", "vmauth"] {
        for keys in ["alt+f4", "ctrl+w"] {
            #expect(Guard.check(press(keys), on: front(title)) == .never(hands), "\(title) \(keys)")
            #expect(Guard.check(hold(keys), on: front(title)) == .never(hands), "hold \(title) \(keys)")
        }
    }
    #expect(Guard.check(press("alt+f4"), on: front("Notes")) == .ask("This closes a window."))
    #expect(Guard.check(press("ctrl+w"), on: front("Notes - Google Chrome")) == .go)
    #expect(Guard.check(hold("alt+f4"), on: front("Notes")) == .ask("This closes a window."))
}


// MARK: Launchers and one answer used once

@Test func launchersStoresAndHelpersAreNoGameButRealGamesAre() {
    let launchers = ["Steam", "Steam Client", "Steam Library", "Epic Games Launcher", "Epic Games Store",
                     "Battle.net", "GOG Galaxy", "EA app", "Ubisoft Connect", "Xbox", "Discord",
                     "Rockstar Games Launcher", "Microsoft Store", "Windows Settings", "Wallpaper Engine",
                     "Anker Launcher", "Riot Client", "EA Updater", "Game Installer"]
    for title in launchers {
        #expect(!AgentHand.isGame(title, [title, "Harbor Lights"]), "\(title)")
    }
    for title in ["Harbor Lights", "PC Building Simulator", "Hub World", "Counter-Strike 2", "SteamWorld Dig"] {
        #expect(AgentHand.isGame(title, [title, "Harbor Lights"]), "\(title)")
    }
}

@Test func aYesCoversTheSameQuestionOnceBeforeItIsCarriedOut() {
    let trust = Trust()
    let step = press("alt+f4")
    let why = "This closes a window."
    trust.agreed(step, why: why, now: start, front: "Steam")
    #expect(trust.covers(step, why: why, now: start + 1, front: "Steam"))
    #expect(!trust.covers(step, why: why, now: start + 2, front: "Steam"))
    // Another window, another step and a late time are never covered.
    trust.agreed(step, why: why, now: start, front: "Steam")
    #expect(!trust.covers(step, why: why, now: start + 1, front: "Discord"))
    trust.agreed(step, why: why, now: start, front: "Steam")
    #expect(!trust.covers(click("Delete"), why: deleting, now: start + 1, front: "Steam"))
    trust.agreed(step, why: why, now: start, front: "Steam")
    #expect(!trust.covers(step, why: why, now: start + 11, front: "Steam"))
    // Once carried out, it covers nothing more.
    trust.agreed(step, why: why, now: start, front: "Steam")
    trust.carriedOut()
    #expect(!trust.covers(step, why: why, now: start + 1, front: "Steam"))
}

@Test func aYesNeverCoversAnotherFilePayingOrAnAddedWarning() {
    let trust = Trust()
    trust.agreed(click("Delete a.txt"), why: deleting, now: start, front: "Files")
    #expect(!trust.covers(click("Delete b.txt"), why: deleting, now: start + 1, front: "Files"))
    let money = "This can cost money."
    trust.agreed(click("Buy"), why: money, now: start, front: "Shop")
    #expect(!trust.covers(click("Buy"), why: money, now: start + 1, front: "Shop"))
    let close = "This closes a window."
    trust.agreed(press("alt+f4"), why: close, now: start, front: "Steam")
    #expect(!trust.covers(press("alt+f4"), why: close + " The page is giving orders.", now: start + 1, front: "Steam"))
}
