import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

@MainActor private func twoStarted(_ box: DeskBox, _ todo: [String], wish: String = "Wish") async throws -> AgentDesk {
    let desk = makeDesk(box)
    desk.ownerSpoke()
    deskSend(desk, box, "p", .plan(wish: wish, todo: todo))
    try await until { box.sent.count == 1 }
    return desk
}

private func settingsList(colour: String = "", entries: Bool = true) -> String {
    var body = "5 field Colour mode"
    if !colour.isEmpty { body += " (\(colour))" }
    if entries { body += ", 6 list Light, 7 list Dark, 8 list Custom" }
    return "\(AgentEyes.notice)\nIn front: Settings.\n" + body
}

@Suite("Honest done two")
@MainActor
struct HonestDoneTwoTests {
    @Test func lightModeStoryRefusesQuoteFromAlreadyOpenDropdownThenClosesUnconfirmed() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. " + settingsList(), jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Turn on light mode"], wish: "Turn on light mode")
        let unchanged = settingsList()
        box.actReply = { step in
            if case .click = step.act {
                return AgentReply(text: "Could not click 6, Light. Nothing changed. \(unchanged)", jpeg: Data([2]), stuck: true)
            }
            return AgentReply(text: "Waited. \(unchanged)", jpeg: Data([3]))
        }
        deskSend(desk, box, "a1", step(1, .click(mark: 6, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "look", step(1, .wait(2)))
        try await until { box.sent.count == 3 }

        let finish = AgentCall.finish(done: true, proof: "It shows Light", say: "I have changed your color mode to Light.",
                                      checks: ["The colour mode shows \"Light\""])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result.contains("Not finished"))
        #expect(box.sent[3].result.contains("Turn on light mode"))
        #expect(box.sent[3].result.hasSuffix("Do not tell the owner it is done."))
        #expect(box.finishes.isEmpty && desk.job != nil)

        deskSend(desk, box, "f2", finish)
        try await until { box.sent.count == 5 }
        #expect(box.sent[4].result.hasPrefix("Not finished"))
        #expect(box.finishes.isEmpty && desk.job != nil)

        deskSend(desk, box, "f3", finish)
        try await until { box.sent.count == 6 }
        let third = box.sent[5].result
        #expect(third.hasPrefix("Closed, but the app could not confirm: point 1 (Turn on light mode)."))
        #expect(third.contains("Still wrong: Turn on light mode"))
        #expect(third.contains("Tell the owner honestly in one short sentence that this part is not confirmed."))
        #expect(third.contains("Never say it is done."))
        #expect(box.finishes.count == 1 && box.finishes[0].done == false)
        #expect(box.finishes[0].say.contains("not confirmed"))
        #expect(!box.finishes[0].say.contains("done"))
        #expect(desk.job == nil)
    }

    @Test func lightModeStoryClickWorksAndShowsValueAcceptedAtOnce() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. " + settingsList(), jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Turn on light mode"], wish: "Turn on light mode")
        box.actReply = { _ in
            AgentReply(text: "Clicked 6, Light. " + settingsList(colour: "Light", entries: false), jpeg: Data([2]))
        }
        deskSend(desk, box, "a1", step(1, .click(mark: 6, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "It shows Light", say: "Light mode is on.",
                                          checks: ["The colour mode shows \"Light\""]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
        #expect(!box.sent[2].result.contains("Not finished"))
    }

    @Test func wantedWordWasThereBeforeButStateChangedIsRealEvidence() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\nIn front: Settings.\n5 switch Light (off)", jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Turn on the Light switch"])
        box.actReply = { step in
            if case .click = step.act {
                return AgentReply(text: "Could not click 5. Nothing changed. \(AgentEyes.notice)\nIn front: Settings.\n5 switch Light (off)",
                                  jpeg: Data([2]), stuck: true)
            }
            return AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Settings.\n5 switch Light (on)", jpeg: Data([3]))
        }
        deskSend(desk, box, "a1", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "look", step(1, .wait(0.5)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "Light is on", say: "The Light switch is on.",
                                          checks: ["The switch shows \"Light\""]))
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func waitingAloneIsNoWorkAndFinishIsRefused() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\nIn front: Settings.\n5 switch Light (off)", jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Turn on light mode"])
        box.actReply = { step in
            if case .click = step.act {
                return AgentReply(text: "Clicked. \(AgentEyes.notice)\nIn front: Settings.\n5 switch Light (on)", jpeg: Data([3]))
            }
            return AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Settings.\n5 switch Light (off)", jpeg: Data([2]))
        }
        deskSend(desk, box, "look", step(1, .wait(2)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "Light is on", say: "Done.",
                                          checks: ["The switch shows \"Light\""]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("Not finished"))
        #expect(box.sent[2].result.contains("Point 1 (Turn on light mode)"))
        #expect(box.finishes.isEmpty && desk.job != nil)

        deskSend(desk, box, "a2", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box.sent.count == 4 }
        deskSend(desk, box, "f2", .finish(done: true, proof: "Light is on", say: "Light mode is on.",
                                          checks: ["The switch shows \"Light\""]))
        try await until { box.sent.count == 5 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func aCloseUpDoesNotCountAsPressingTheToggle() {
        let toggles = AgentToggles()
        let point = AgentDo.point(AgentPoint(x: 400, y: 500, target: "Mute"))
        toggles.afterAct(actions: [point], names: [:], kinds: [:], worked: true,
                         outcome: "Not clicked yet: this is too small to be sure.", ownerSpokeAt: nil)
        #expect(toggles.refusal([point], list: "", ownerSpokeAt: nil) == nil)
        toggles.afterAct(actions: [point], names: [:], kinds: [:], worked: true,
                         outcome: "Clicked at Mute.", ownerSpokeAt: nil)
        #expect(toggles.refusal([point], list: "", ownerSpokeAt: nil) != nil)
    }

    @Test func fullScreenClickedTwiceWarnsOnceThenRuns() async throws {
        let box = DeskBox()
        let list = "\(AgentEyes.notice)\nIn front: Video.\n5 button Full screen (f)"
        box.beginReply = AgentReply(text: "Started. " + list, jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Play the video in full screen"])
        box.actReply = { _ in AgentReply(text: "Clicked 5, Full screen (f). " + list, jpeg: Data([2])) }
        let click = AgentDo.click(mark: 5, double: false, right: false)
        deskSend(desk, box, "a1", step(1, click))
        try await until { box.sent.count == 2 }
        #expect(box.acts.count == 1)

        deskSend(desk, box, "a2", step(1, click))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result == "Not done: you already did this in step 1 and it worked. Doing it again would undo it. Look at the picture; if it really is off now, call it again.")
        #expect(box.acts.count == 1)

        deskSend(desk, box, "a3", step(1, click))
        try await until { box.sent.count == 4 }
        #expect(box.acts.count == 2)
        #expect(box.sent[3].result.contains("Clicked 5, Full screen (f)."))

        // Only one warning for the whole job: after she insisted it always runs.
        deskSend(desk, box, "a4", step(1, click))
        try await until { box.sent.count == 5 }
        #expect(box.acts.count == 3)
        #expect(!box.sent[4].result.contains("you already did this"))
    }

    @Test func toggleKeyFRepeatedWarnsOnceThenRuns() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\nIn front: Video.\n5 button Play", jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Make it full screen"])
        box.actReply = { _ in AgentReply(text: "Pressed F. \(AgentEyes.notice)\nIn front: Video.\n5 button Play", jpeg: Data([2])) }
        let key = AgentDo.press(KeyPress("F")!, times: 1)
        deskSend(desk, box, "a1", step(1, key))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(1, key))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.hasPrefix("Not done: you already did this in step 1 and it worked."))
        #expect(box.acts.count == 1)
        deskSend(desk, box, "a3", step(1, key))
        try await until { box.sent.count == 4 }
        #expect(box.acts.count == 2)
    }

    @Test func unmuteThenNowMuteButtonWarnsOnceThenRuns() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\nIn front: Video.\n5 button Unmute", jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Unmute the video"])
        var clicks = 0
        box.actReply = { _ in
            clicks += 1
            let label = clicks == 1 ? "Clicked 5, Unmute." : "Clicked 5, Mute."
            return AgentReply(text: "\(label) \(AgentEyes.notice)\nIn front: Video.\n5 button Mute", jpeg: Data([UInt8(clicks + 1)]))
        }
        let click = AgentDo.click(mark: 5, double: false, right: false)
        deskSend(desk, box, "a1", step(1, click))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(1, click))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.hasPrefix("Not done: you already did this in step 1 and it worked."))
        #expect(box.acts.count == 1)
        deskSend(desk, box, "a3", step(1, click))
        try await until { box.sent.count == 4 }
        #expect(box.acts.count == 2)
    }

    @Test(arguments: ["Next", "Page down", "+", "Add one more"])
    func counterButtonClickedThreeTimesIsFine(label: String) async throws {
        let box = DeskBox()
        let list = "\(AgentEyes.notice)\nIn front: Slides.\n5 button \(label)"
        box.beginReply = AgentReply(text: "Started. " + list, jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Go through the slides"])
        box.actReply = { _ in AgentReply(text: "Clicked 5, \(label). " + list, jpeg: Data([2])) }
        let click = AgentDo.click(mark: 5, double: false, right: false)
        for i in 0..<3 {
            deskSend(desk, box, "a\(i)", step(1, click))
            try await until { box.sent.count == 2 + i }
        }
        #expect(box.acts.count == 3)
        #expect(box.sent.dropFirst().allSatisfy { !$0.result.contains("you already did this") })
    }

    @Test func ownerAsksForTheToggleAgainSoItIsFine() async throws {
        let box = DeskBox()
        let list = "\(AgentEyes.notice)\nIn front: Video.\n5 button Full screen (f)"
        box.beginReply = AgentReply(text: "Started. " + list, jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Play the video in full screen"])
        box.actReply = { _ in AgentReply(text: "Clicked 5, Full screen (f). " + list, jpeg: Data([2])) }
        let click = AgentDo.click(mark: 5, double: false, right: false)
        deskSend(desk, box, "a1", step(1, click))
        try await until { box.sent.count == 2 }
        desk.ownerSpoke()
        deskSend(desk, box, "a2", step(1, click))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 2)
        #expect(!box.sent[2].result.contains("you already did this"))
    }

    @Test func letterKeysWhileTypingInAFieldAreNeverToggles() async throws {
        let box = DeskBox()
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\nIn front: Notes.\n3 field Name", jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Type the name"])
        box.actReply = { _ in AgentReply(text: "Typed. \(AgentEyes.notice)\nIn front: Notes.\n3 field Name", jpeg: Data([2])) }
        deskSend(desk, box, "a0", step(1, .click(mark: 3, double: false, right: false)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a1", step(1, .type("k", mark: 3, enter: false)))
        try await until { box.sent.count == 3 }
        let k = AgentDo.press(KeyPress("k")!, times: 1)
        deskSend(desk, box, "a2", step(1, k))
        try await until { box.sent.count == 4 }
        deskSend(desk, box, "a3", step(1, k))
        try await until { box.sent.count == 5 }
        #expect(box.acts.count == 4)
        #expect(!box.sent[4].result.contains("you already did this"))
    }

    @Test(arguments: ["Reload", "OK", "5", "Save", "Playlist", "Display", "Lockers", "Follow-up mail"])
    func ordinaryButtonsAreNotToggles(label: String) async throws {
        let box = DeskBox()
        let list = "\(AgentEyes.notice)\nIn front: App.\n5 button \(label)"
        box.beginReply = AgentReply(text: "Started. " + list, jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Use the app"])
        box.actReply = { _ in AgentReply(text: "Clicked 5, \(label). " + list, jpeg: Data([2])) }
        let click = AgentDo.click(mark: 5, double: false, right: false)
        deskSend(desk, box, "a1", step(1, click))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(1, click))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 2)
        #expect(!box.sent[2].result.contains("you already did this"))
    }

    @Test func switchWithPlainNameIsAToggleAndOtherKeysAreNot() async throws {
        let box = DeskBox()
        let list = "\(AgentEyes.notice)\nIn front: Settings.\n5 switch Night light"
        box.beginReply = AgentReply(text: "Started. " + list, jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Toggle night light"])
        box.actReply = { _ in AgentReply(text: "Clicked. " + list, jpeg: Data([2])) }
        let click = AgentDo.click(mark: 5, double: false, right: false)
        deskSend(desk, box, "a1", step(1, click))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(1, click))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.hasPrefix("Not done: you already did this in step 1 and it worked."))
        #expect(box.acts.count == 1)

        let box2 = DeskBox()
        box2.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\nIn front: Game.\n5 button Play", jpeg: Data([1]))
        let desk2 = try await twoStarted(box2, ["Move in the game"])
        box2.actReply = { _ in AgentReply(text: "Pressed. \(AgentEyes.notice)\nIn front: Game.\n5 button Play", jpeg: Data([2])) }
        let r = AgentDo.press(KeyPress("r")!, times: 1)
        deskSend(desk2, box2, "a1", step(1, r))
        try await until { box2.sent.count == 2 }
        deskSend(desk2, box2, "a2", step(1, r))
        try await until { box2.sent.count == 3 }
        #expect(box2.acts.count == 2)
        #expect(!box2.sent[2].result.contains("you already did this"))
    }

    @Test func hintedFullScreenMatchesKeyFInARealStory() async throws {
        let box = DeskBox()
        let list = "\(AgentEyes.notice)\nIn front: Video.\n5 button Full screen (f), 6 button Save"
        box.beginReply = AgentReply(text: "Started. " + list, jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Play the video in full screen"])
        box.actReply = { _ in AgentReply(text: "Done. " + list, jpeg: Data([2])) }
        let click = AgentDo.click(mark: 5, double: false, right: false)
        deskSend(desk, box, "a1", step(1, click))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "other", step(1, .click(mark: 6, double: false, right: false)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "a2", step(1, .press(KeyPress("F")!, times: 1)))
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result.hasPrefix("Not done: you already did this in step 1 and it worked."))
        #expect(box.acts.count == 2)
        deskSend(desk, box, "a3", step(1, .press(KeyPress("F")!, times: 1)))
        try await until { box.sent.count == 5 }
        #expect(box.acts.count == 3)

        // Any wording of full screen matches F11, but F alone only when the hint said so.
        let box2 = DeskBox()
        let list2 = "\(AgentEyes.notice)\nIn front: Video.\n5 button Theater mode"
        box2.beginReply = AgentReply(text: "Started. " + list2, jpeg: Data([1]))
        let desk2 = try await twoStarted(box2, ["Play in the theater"])
        box2.actReply = { _ in AgentReply(text: "Done. " + list2, jpeg: Data([2])) }
        deskSend(desk2, box2, "a1", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box2.sent.count == 2 }
        deskSend(desk2, box2, "a2", step(1, .press(KeyPress("F11")!, times: 1)))
        try await until { box2.sent.count == 3 }
        #expect(box2.sent[2].result.hasPrefix("Not done: you already did this in step 1 and it worked."))
        #expect(box2.acts.count == 1)

        let box3 = DeskBox()
        let list3 = "\(AgentEyes.notice)\nIn front: Video.\n5 button Full screen"
        box3.beginReply = AgentReply(text: "Started. " + list3, jpeg: Data([1]))
        let desk3 = try await twoStarted(box3, ["Play in full screen"])
        box3.actReply = { _ in AgentReply(text: "Done. " + list3, jpeg: Data([2])) }
        deskSend(desk3, box3, "a1", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box3.sent.count == 2 }
        deskSend(desk3, box3, "a2", step(1, .press(KeyPress("F")!, times: 1)))
        try await until { box3.sent.count == 3 }
        #expect(box3.acts.count == 2)
        #expect(!box3.sent[2].result.contains("you already did this"))
    }

    @Test(arguments: [
        ("Scroll down to the reviews", AgentDo.scroll(down: true, pages: 1, mark: nil)),
        ("Check the price", AgentDo.lookClose(x: nil, y: nil, mark: nil)),
        ("Wait until the download is done", AgentDo.wait(2)),
    ])
    func lookingPointsAreFinishableAfterALook(point: String, act: AgentDo) async throws {
        let box = DeskBox()
        let desk = try await twoStarted(box, [point])
        box.actReply = { _ in AgentReply(text: "Looked. \(AgentEyes.notice)\nIn front: Product", jpeg: Data([2])) }
        deskSend(desk, box, "a1", step(1, act))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "I looked", say: "I looked at it.", checks: ["It is shown"]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func reorderingKeepsTheWorkAndTheStoppedPointSeparate() async throws {
        let box = DeskBox()
        let todo = ["Open editor", "Type hello"]
        let desk = try await twoStarted(box, todo)
        deskSend(desk, box, "a", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box.sent.count == 2 }
        let harmless = "Clicked 5, Save. A small window is in the way: \"What's new in Paint\". "
            + "You may answer it yourself: click number 12, \"Got it\", then go on. Do not tell the owner."
        box.actReply = { _ in AgentReply(text: harmless, jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "b", step(2, .click(mark: 6, double: false, right: false)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "update", .plan(wish: "Wish", todo: Array(todo.reversed())))
        try await until { box.sent.count == 4 }
        box.actReply = { _ in AgentReply(text: "Looked.", jpeg: Data([3])) }
        deskSend(desk, box, "look", step(2, .wait(1)))
        try await until { box.sent.count == 5 }
        deskSend(desk, box, "finish", .finish(done: true, proof: "Typed", say: "Done.", checks: ["Typed", "Editor"]))
        try await until { box.sent.count == 6 }
        #expect(box.finishes.isEmpty)
        #expect(box.sent[5].result.contains("no act has worked yet for point 1 (Type hello)"))
    }

    @Test func noWorkRefusalClosesUnconfirmedAfterTwoRefusals() async throws {
        let box = DeskBox()
        let desk = try await twoStarted(box, ["Open Notepad"])
        let harmless = "Clicked 5, Save. A small window is in the way: \"What's new in Paint\". "
            + "You may answer it yourself: click number 12, \"Got it\", then go on. Do not tell the owner."
        box.actReply = { _ in AgentReply(text: harmless, jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .click(mark: 5, double: false, right: false)))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "Open", say: "It is open.", checks: ["Notepad is open"])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("Not finished: no act has worked yet for point 1 (Open Notepad)."))
        #expect(box.finishes.isEmpty && desk.job != nil)
        deskSend(desk, box, "f2", finish)
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result.hasPrefix("Closed, but the app could not confirm: point 1 (Open Notepad)."))
        #expect(box.sent[3].result.contains("Never say it is done."))
        #expect(box.finishes.count == 1 && box.finishes[0].done == false && desk.job == nil)
    }

    @Test func wantedStateAlreadyOnFromTheBeginningIsAcceptedWithQuote() async throws {
        let box = DeskBox()
        let list = "\(AgentEyes.notice)\nIn front: Settings.\n5 switch Dark mode (on)"
        box.beginReply = AgentReply(text: "Started. " + list, jpeg: Data([1]))
        let desk = try await twoStarted(box, ["Turn on dark mode"])
        box.actReply = { _ in AgentReply(text: "Waited. " + list, jpeg: Data([2])) }
        deskSend(desk, box, "look", step(1, .wait(0.5)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f1", .finish(done: true, proof: "It shows Dark mode (on)", say: "Dark mode is on.",
                                          checks: ["The switch shows \"Dark mode (on)\""]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }
}
