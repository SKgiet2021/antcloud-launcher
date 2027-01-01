import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

@MainActor private func honestStarted(_ box: DeskBox, _ todo: [String], wish: String = "Wish") async throws -> AgentDesk {
    let desk = makeDesk(box)
    desk.ownerSpoke()
    deskSend(desk, box, "p", .plan(wish: wish, todo: todo))
    try await until { box.sent.count == 1 }
    return desk
}

private func guardScene(_ texts: [String], window: String = "Untitled - Notepad", controls: [Control] = []) -> Guard.Scene {
    let words = texts.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 300, y: 200 + 40 * CGFloat($0.offset), width: 400, height: 24))
    }
    let list = controls.isEmpty ? nil : ControlList(window: window, all: controls)
    return Guard.Scene(words: words, size: CGSize(width: 1280, height: 720), controls: list, front: window)
}

private func guardClick(_ label: String, at point: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> Step {
    Step(say: "Click \"\(label)\"", move: .click(point, .left, count: 1, on: label), risk: nil, note: nil)
}

@Suite("Honest done")
@MainActor
struct HonestDoneTests {
    @Test func failedPointIsRefusedTwiceThenClosedUnconfirmedAndNotKeptAsNote() async throws {
        let tmp = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
        let dir = tmp.appendingPathComponent("vega-honest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = Notes(file: dir.appendingPathComponent("notes.json"))
        let box = DeskBox()
        box.notes = notes
        let todo = ["Open Notepad", "Open Mail", "Select English in the language dropdown"]
        let desk = try await honestStarted(box, todo, wish: "Set the language")
        box.actReply = { step in
            if step.point == 1 { return AgentReply(text: "Opened Notepad.", jpeg: Data([2])) }
            if step.point == 2 { return AgentReply(text: "Opened Mail.", jpeg: Data([3])) }
            return AgentReply(text: "Could not click 57. Nothing changed on the screen. I see \"Arabic\" there now.", jpeg: Data([4]), stuck: true)
        }
        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(2, .open("Mail")))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "a3", step(3, .click(mark: 57, double: false, right: false)))
        try await until { box.sent.count == 4 }

        let finish = AgentCall.finish(done: true, proof: "All done", say: "All done.", checks: ["Notepad open", "Mail open", "English selected"])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 5 }
        let first = box.sent[4].result
        #expect(first.contains("Select English in the language dropdown"))
        #expect(first.contains("Could not click 57."))
        #expect(first.hasSuffix("Do not tell the owner it is done."))
        #expect(box.finishes.isEmpty && desk.job != nil)

        deskSend(desk, box, "f2", finish)
        try await until { box.sent.count == 6 }
        let second = box.sent[5].result
        #expect(second.contains("Select English in the language dropdown"))
        #expect(second.hasSuffix("Do not tell the owner it is done."))
        #expect(box.finishes.isEmpty && desk.job != nil)

        deskSend(desk, box, "f3", finish)
        try await until { box.sent.count == 7 }
        let third = box.sent[6].result
        #expect(third.hasPrefix("Closed, but the app could not confirm: point 3 (Select English in the language dropdown)."))
        #expect(third.contains("Tell the owner honestly in one short sentence that this part is not confirmed."))
        #expect(third.contains("Never say it is done."))
        #expect(box.finishes.count == 1)
        #expect(box.finishes[0].done == false)
        #expect(box.finishes[0].say.contains("not confirmed"))
        #expect(!box.finishes[0].say.contains("done"))
        #expect(desk.job == nil)
        #expect(notes.find("Set the language") == nil)
    }

    @Test func firstSentenceOfTheAnswerIsClippedTo140Characters() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Write"])
        let long = "Could not do that because " + String(repeating: "x", count: 200) + ". More words after."
        box.actReply = { _ in AgentReply(text: long, jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "x", say: "Done.", checks: ["Written"]))
        try await until { box.sent.count == 3 }
        let result = box.sent[2].result
        #expect(result.hasSuffix("Do not tell the owner it is done."))
        #expect(!result.contains("More words after."))
        guard let start = result.range(of: "answered \""), let end = result.range(of: "\". Do it another way") else {
            Issue.record("no answer quoted in \(result)")
            return
        }
        let quoted = String(result[start.upperBound..<end.lowerBound])
        #expect(quoted.count <= 140)
        #expect(!quoted.contains("More words after."))
    }

    @Test func notFoundFileAnswerBlocksFinish() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Delete the Test folder"])
        box.actReply = { _ in AgentReply(text: "I could not find \"Test\" in Desktop.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a", step(1, .deleteFile(name: "Test", folder: "Desktop")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Gone", say: "Done.", checks: ["Test is gone"]))
        try await until { box.sent.count == 3 }
        let result = box.sent[2].result
        #expect(result.contains("Delete the Test folder"))
        #expect(result.contains("I could not find \"Test\" in Desktop."))
        #expect(result.hasSuffix("Do not tell the owner it is done."))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func appRefusalBlocksFinish() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Close Notepad"])
        box.actReply = { _ in
            AgentReply(text: "This throws away changes that are not saved. Do not try this another way. Tell the owner.", jpeg: Data([2]), stuck: true)
        }
        deskSend(desk, box, "a", step(1, .close("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Closed", say: "Done.", checks: ["Notepad closed"]))
        try await until { box.sent.count == 3 }
        let result = box.sent[2].result
        #expect(result.contains("Close Notepad"))
        #expect(result.contains("This throws away changes that are not saved."))
        #expect(result.hasSuffix("Do not tell the owner it is done."))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }

    @Test func finishDoneFalseStaysAlwaysPossible() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Write"])
        box.actReply = { _ in AgentReply(text: "Nothing changed.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: false, proof: "", say: "I could not write it."))
        try await until { box.finishes.count == 1 }
        #expect(box.finishes[0].done == false)
        #expect(box.finishes[0].say == "I could not write it.")
        #expect(desk.job == nil)
    }

    @Test func laterWorkOnThePointLiftsTheBlock() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Open Notepad"])
        box.actReply = { _ in AgentReply(text: "I can't find number 57 again.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .click(mark: 57, double: false, right: false)))
        try await until { box.sent.count == 2 }
        box.actReply = { _ in AgentReply(text: "Opened Notepad.", jpeg: Data([3])) }
        deskSend(desk, box, "a2", step(1, .open("Notepad")))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Open", say: "Opened.", checks: ["Notepad open"]))
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func plainLookAndQuotedWordsInNewestListLiftTheBlock() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Select English"])
        box.actReply = { _ in AgentReply(text: "I can't find number 57 again. I see \"Arabic\" there now.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .click(mark: 57, double: false, right: false)))
        try await until { box.sent.count == 2 }
        box.actReply = { _ in
            AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Settings.\n5 text English", jpeg: Data([3]))
        }
        deskSend(desk, box, "look", step(1, .wait(0.1)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Shows English", say: "English is on.", checks: ["The list shows \"English\" is selected"]))
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && box.finishes[0].done == true && desk.job == nil)
    }

    @Test func plainLookWithoutQuotedWordsInTheListStillBlocks() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Select English"])
        box.actReply = { _ in AgentReply(text: "I can't find number 57 again.", jpeg: Data([2]), stuck: true) }
        deskSend(desk, box, "a1", step(1, .click(mark: 57, double: false, right: false)))
        try await until { box.sent.count == 2 }
        box.actReply = { _ in
            AgentReply(text: "Waited. \(AgentEyes.notice)\nIn front: Settings.\n5 text Arabic", jpeg: Data([3]))
        }
        deskSend(desk, box, "look", step(1, .wait(0.1)))
        try await until { box.sent.count == 3 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Shows English", say: "English is on.", checks: ["The list shows \"English\" is selected"]))
        try await until { box.sent.count == 4 }
        #expect(box.sent[3].result.contains("Select English"))
        #expect(box.sent[3].result.hasSuffix("Do not tell the owner it is done."))
        #expect(box.finishes.isEmpty && desk.job != nil)

        // A quoted word already in the failed step's own picture is no look after it.
        let box2 = DeskBox(), desk2 = try await honestStarted(box2, ["Select English"])
        box2.actReply = { _ in
            AgentReply(text: "I can't find number 57 again. \(AgentEyes.notice)\nIn front: Settings.\n5 text English", jpeg: Data([2]), stuck: true)
        }
        deskSend(desk2, box2, "a1", step(1, .click(mark: 57, double: false, right: false)))
        try await until { box2.sent.count == 2 }
        deskSend(desk2, box2, "f", .finish(done: true, proof: "Shows English", say: "English is on.", checks: ["The list shows \"English\" is selected"]))
        try await until { box2.sent.count == 3 }
        #expect(box2.finishes.isEmpty && desk2.job != nil)
    }

    @Test func pointWithNoActAtAllIsRefusedOnceWhileOthersWereActed() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Open Notepad", "Write text"])
        box.actReply = { _ in AgentReply(text: "Opened.", jpeg: Data([2])) }
        deskSend(desk, box, "a", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        let finish = AgentCall.finish(done: true, proof: "Done", say: "Done.", checks: ["Notepad open", "Text written"])
        deskSend(desk, box, "f1", finish)
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.contains("point 2 (Write text)"))
        #expect(box.finishes.isEmpty && desk.job != nil)
        deskSend(desk, box, "f2", finish)
        try await until { box.sent.count == 4 }
        #expect(box.finishes.count == 1 && desk.job == nil)
    }

    @Test(arguments: ["Leave the subject empty", "Leave it blank", "Do not submit the form", "Do not fill in the password"])
    func leaveEmptyPointsNeedNoAct(point: String) async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Open Notepad", point])
        box.actReply = { _ in AgentReply(text: "Opened.", jpeg: Data([2])) }
        deskSend(desk, box, "a", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", .finish(done: true, proof: "Done", say: "Done.", checks: ["Notepad open", "Nothing to do"]))
        try await until { box.sent.count == 3 }
        #expect(box.finishes.count == 1 && desk.job == nil)
    }

    // MARK: The owner already said not to save

    @Test func plainDontSaveClickGoesOnWhenOwnerAlreadySaidNotToSave() {
        let scene = guardScene(["Do you want to save changes to Untitled?", "Save", "Don't Save", "Cancel"])
        let click = guardClick("Don't Save")
        let owner = "Close Notepad, don't save it."
        #expect(Guard.check(click, on: scene, everyStep: false, ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) == .go)
        #expect(Guard.check(click, on: scene, everyStep: true, ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) == .go)
        #expect(Guard.check(click, on: scene) == .ask("This throws away changes that are not saved."))
        let titled = guardScene(["Save changes", "Don't Save", "Cancel"])
        #expect(Guard.check(click, on: titled, ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) == .go)
    }

    @Test func dontSaveClickUsesTheButtonNameFromControls() {
        let button = Control(id: 3, kind: "button", name: "Don't Save", box: CGRect(x: 0.4, y: 0.5, width: 0.1, height: 0.05))
        let scene = guardScene(["Do you want to save changes to Untitled?", "Save", "Cancel"], controls: [button])
        let click = Step(say: "Click Save", move: .click(button.middle, .left, count: 1, on: ""), risk: nil, note: nil)
        #expect(Guard.check(click, on: scene, ownerSaidNotToSave: AgentPopup.saveChoice("Close Notepad, don't save it.") == .doNotSave) == .go)
        #expect(Guard.check(click, on: scene) != .go)
    }

    @Test func dontSaveDoesNotApproveADifferentButtonAtThePoint() {
        for (shown, named) in [("Don't Save", "Delete"), ("Send", "Don't Save")] {
            let button = Control(id: 3, kind: "button", name: named, box: CGRect(x: 0.4, y: 0.5, width: 0.1, height: 0.05))
            let scene = guardScene(["Save changes?", "Save", "Don't Save", "Cancel"], controls: [button])
            #expect(Guard.check(guardClick(shown, at: button.middle), on: scene, ownerSaidNotToSave: true) != .go)
        }
        let scene = guardScene(["Save changes?", "Delete", "Cancel"])
        let click = guardClick("Don't Save", at: CGPoint(x: 0.4, y: 0.35))
        #expect(Guard.check(click, on: scene, ownerSaidNotToSave: true) != .go)
    }

    @Test func dontSaveClickStaysAskedWithoutTheOwnersClearWords() {
        let scene = guardScene(["Do you want to save changes to Untitled?", "Save", "Don't Save", "Cancel"])
        let click = guardClick("Don't Save")
        for words in ["", "close it", "save it", "save it then don't save it", "don't save my password but save the file"] {
            #expect(Guard.check(click, on: scene, ownerSaidNotToSave: AgentPopup.saveChoice(words) == .doNotSave) != .go, "\(words)")
        }
        // A window that merely has the button, without asking about saving, keeps asking.
        let plain = guardScene(["Something happened", "Don't Save", "OK"], window: "Editor")
        #expect(Guard.check(click, on: plain, ownerSaidNotToSave: AgentPopup.saveChoice("Close Notepad, don't save it.") == .doNotSave) != .go)
    }

    @Test func otherRiskyStepsKeepAskingEvenWhenOwnerSaidNotToSave() {
        let owner = "Close Notepad, don't save it."
        let saveWords = ["Do you want to save changes to Untitled?", "Save", "Don't Save", "Cancel"]
        // Closing another program's window or a key stays asked.
        let closeKey = Step(say: "Close it", move: .press(KeyPress("alt+f4")!), risk: nil, note: nil)
        #expect(Guard.check(closeKey, on: guardScene(saveWords), ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) != .go)
        let nKey = Step(say: "Press n", move: .press(KeyPress("n")!), risk: nil, note: nil)
        #expect(Guard.check(nKey, on: guardScene(saveWords), ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) != .go)
        // Delete and Discard draft keep asking.
        #expect(Guard.check(guardClick("Delete"), on: guardScene(["Delete this?", "Delete", "Cancel"]), ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) != .go)
        let mail = guardScene(["Discard draft?", "Save draft", "Discard draft"], window: "Mail")
        #expect(Guard.check(guardClick("Discard draft"), on: mail, ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) != .go)
    }

    @Test(arguments: [
        ("Don't Save", "Close Notepad, don't save it.", "Do you want to save changes to Untitled?"),
        ("Nicht speichern", "ohne zu speichern schließen", "Möchten Sie die Änderungen speichern?"),
        ("Ne pas enregistrer", "ferme sans enregistrer", "Voulez-vous enregistrer les modifications ?"),
        ("No guardar", "cierra sin guardar", "¿Desea guardar los cambios?"),
        ("Não salvar", "fechar sem salvar", "Deseja salvar as alterações?"),
        ("Non salvare", "chiudi senza salvare", "Vuoi salvare le modifiche?"),
    ])
    func dontSaveClickGoesOnInEveryLanguageOfTheSaveQuestion(label: String, owner: String, question: String) {
        let scene = guardScene([question, label, "Cancel"])
        #expect(Guard.check(guardClick(label), on: scene, ownerSaidNotToSave: AgentPopup.saveChoice(owner) == .doNotSave) == .go)
        #expect(Guard.check(guardClick(label), on: scene) != .go)
    }

    @Test func deskPassesTheOwnersNotSavingWordsToTheStep() async throws {
        let box = DeskBox(), desk = try await honestStarted(box, ["Close Notepad"])
        desk.ownerWords = { "Close Notepad, don't save it." }
        box.actReply = { _ in AgentReply(text: "Clicked.", jpeg: Data([2])) }
        deskSend(desk, box, "a", step(1, .close("Notepad")))
        try await until { box.sent.count == 2 }
        #expect(box.acts.last?.ownerSaidNotToSave == true)
        desk.ownerWords = { "close it" }
        deskSend(desk, box, "b", step(1, .wait(0.1)))
        try await until { box.sent.count == 3 }
        #expect(box.acts.last?.ownerSaidNotToSave == false)
    }

    @Test func saveChoiceAndRewriteUseTheSameWords() {
        #expect(AgentPopup.saveChoice("Close Notepad, don't save it.") == .doNotSave)
        #expect(AgentPopup.saveChoice("close it and save it") == .save)
        #expect(AgentPopup.saveChoice("save it then don't save it") == nil)
        #expect(AgentPopup.saveChoice("close it") == nil)
    }
}
