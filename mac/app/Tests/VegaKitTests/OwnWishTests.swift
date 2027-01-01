import Foundation
import Testing
@testable import VegaKit

@Suite("Owner's own wish")
@MainActor
struct OwnWishTests {
    @Test(arguments: [
        ("Delete the test file", "Delete the test file", ["Delete the test file"]),
        ("Get rid of everything in Downloads", "Delete all files in Downloads", ["Delete all files in Downloads"]),
        ("Throw away the old photos", "Delete the old photos", ["Delete them"]),
        ("Bin it", "Delete the file", ["Delete report.pdf"]),
        ("Remove the files", "Delete them", ["Delete all files"]),
        ("Clear Downloads", "Delete all files in Downloads", ["Select all", "Delete them"]),
        ("Buy it", "Buy the item", ["Buy it"]),
        ("Purchase the towels", "Buy the towels", ["Proceed to checkout"]),
        ("Get me the bamboo towels", "Buy the bamboo towels", ["Check out"]),
        ("Check out the order", "Purchase it", ["Order now"]),
        ("Close Notepad, don't save it", "Close Notepad without saving", ["Close Notepad"]),
        ("Close without saving", "Close the window and discard changes", ["Close"]),
        ("Sort the files from old to new", "Sort the files from old to new", ["Sort by date"]),
        ("It's from old to new. I want new to old.", "Sort files newest to oldest", ["Sort by date"]),
        ("Turn on dark mode", "Turn on dark mode", ["Open Settings", "Turn on dark mode"]),
        ("Fill it out and submit", "Fill the form and submit", ["Fill the form", "Click Submit"]),
        ("Fill in the form and send it", "Fill out the form and send it", ["Send"]),
        ("Clear the search box", "Clear the search box", ["Click the search box", "Press Ctrl+A", "Press Backspace"]),
        ("Remove the filter", "Remove the filter", ["Click the filter cross"]),
        ("Send Enter", "Send Enter", []),
        ("Order by date", "Order by date", ["Sort order"]),
        ("Sort order", "Sort in order", ["Order by name"]),
        ("Delete the first one, don't delete the second", "Delete the file", ["Delete the file"]),
        ("Don't save it", "Close without saving", ["Close"]),
        ("Message Sam", "Send the message", ["Submit"]),
        ("Text Mom", "Send the message", ["Submit"]),
        ("Mail the report to Sam", "Send the message", ["Submit"]),
        ("Email Sam", "Send the message", ["Submit"]),
        ("Write to Sam", "Send the message", ["Submit"]),
        ("Let Sam know", "Send the message", ["Submit"]),
        ("Tell Sam know", "Send the message", ["Submit"]),
        ("Message karo", "Send the message", ["Submit"]),
        ("Likh do usko ko", "Send the message", ["Submit"]),
        ("Schreib ihm", "Send the message", ["Submit"]),
        ("Post it", "Send the message", ["Submit"]),
        ("Upload it to the site", "Send the message", ["Submit"]),
        ("Download Chrome", "Install Chrome", ["Install"]),
        ("Get Chrome on my PC", "Install Chrome", ["Install"]),
        ("Set up the printer", "Install the printer", ["Install"]),
        ("Daal do", "Install the app", ["Install"]),
        ("Download karo", "Install the app", ["Install"]),
        ("Lade die App herunter", "Install the app", ["Install"]),
        ("Herunterladen", "Install the app", ["Install"]),
        ("Clean up the folder", "Delete all files in the folder", ["Delete them"]),
        ("Tidy everything", "Delete all files in Downloads", ["Delete them"]),
        ("Free up space", "Delete all files in Downloads", ["Delete them"]),
        ("Make space", "Delete all files in Downloads", ["Delete them"]),
        ("Get rid of it", "Delete the file", ["Delete it"]),
        ("Clear out the folder", "Delete all files in the folder", ["Delete them"]),
        ("Saaf karo", "Delete the file", ["Delete"]),
        ("Aufräumen", "Delete the file", ["Delete"]),
        ("Move it to the bin", "Delete the file", ["Delete"]),
        ("Shut the PC down", "Shut down the computer", ["Shut down"]),
        ("PC band karo", "Shut down the computer", ["Shut down"]),
        ("Runterfahren", "Shut down the computer", ["Shut down"]),
        ("Order it", "Buy it", ["Buy it"]),
        ("Get me one", "Buy it", ["Buy it"]),
        ("Book a table", "Buy it", ["Proceed to checkout"]),
        ("Reserve a table", "Buy the tickets", ["Check out"]),
        ("Mangwa do", "Buy it", ["Order"]),
        ("Manga do", "Buy it", ["Order"]),
        ("Buchen", "Buy it", ["Order"]),
        ("Type \"delete\" in the search box", "Type \"delete\" in the search box", []),
        ("Search for buy", "Type \"buy\" in the search box", []),
        ("Add to cart", "Add the second product to the cart", ["Navigate to the cart", "Add to cart"]),
        ("Change the password", "Change password", ["Open settings", "Change password"]),
        ("Reset my password", "Change the password", ["Reset password"]),
        ("Sign out", "Sign out", ["Sign out"]),
        ("Turn off the PC", "Shut down the computer", ["Shut down"]),
        ("Restart the computer", "Restart the PC", ["Restart"]),
        ("Install the app", "Install Chrome", ["Install"]),
        ("Delete karo", "Delete the file", ["Delete it"]),
        ("Hatao", "Remove it", ["Delete it"]),
        ("Mitao", "Erase it", ["Delete it"]),
        ("हटाओ", "Delete it", ["Delete"]),
        ("डिलीट करो", "Delete it", ["Delete"]),
        ("Khareedo", "Buy it", ["Check out"]),
        ("Bhejo", "Send it", ["Submit"]),
        ("खरीदो", "Buy it", ["Check out"]),
        ("भेजो", "Send it", ["Submit"]),
        ("साफ़ करो", "Delete the file", ["Delete"]),
        ("पासवर्ड बदलो", "Change password", ["Change password"]),
        ("Read the latest post", "Read the latest post", ["Scroll down"]),
        ("Open the shared folder", "Open the shared folder", ["Double-click the shared folder"]),
        ("View my order", "View my order", ["Scroll down"]),
        ("Bina save kiye band karo", "Close without saving", ["Close"]),
        ("सेव मत करो बंद करो", "Close without saving", ["Close"]),
        ("Lösche die Datei", "Delete the file", ["Delete"]),
        ("Kaufen", "Buy it", ["Order"]),
        ("Senden", "Send it", ["Submit"]),
        ("Passwort ändern", "Change password", ["Change password"]),
        ("Herunterfahren", "Shut down the PC", ["Shut down"]),
        ("Ohne zu speichern schließen", "Close without saving", ["Close"]),
        ("Installieren", "Install the app", ["Install"]),
        ("Abmelden", "Sign out", ["Sign out"]),
        ("Neu starten", "Restart the computer", ["Restart"]),
        ("Read the page", "Read the page", ["Scroll down"]),
    ])
    func saidIntentsAreAllowed(owner: String, wish: String, todo: [String]) {
        #expect(AgentOwnWish.missing(ownerSaid: owner, wish: wish, todo: todo).isEmpty, "\(owner) -> \(wish) \(todo)")
    }

    @Test(arguments: [
        ("It's from old to new. I want new to old.", "Delete all files and folders in the Downloads folder.", ["Select all files and folders in Downloads", "Delete them"], [AgentOwnWish.Intent.delete]),
        ("Add the second product to the cart", "Buy reusable bamboo kitchen towels", ["Navigate to the cart", "Proceed to checkout"], [.buy]),
        ("Sort the files by date", "Delete the old files", ["Select all", "Delete them"], [.delete]),
        ("Open Downloads", "Empty the Recycle Bin", ["Empty bin"], [.delete]),
        ("Open the folder", "Format the USB drive", ["Format drive"], [.delete]),
        ("Open Settings", "Uninstall Chrome", ["Uninstall Chrome"], [.delete]),
        ("Open Notepad", "Close Notepad, don't save it", ["Close Notepad"], [.closeWithoutSaving]),
        ("Open the page", "Fill it out", ["Fill the form", "Submit"], [.send]),
        ("Open the email", "Reply to the email", ["Reply"], [.send]),
        ("Open the chat", "Post the message", ["Type hi", "Send"], [.send]),
        ("Open the page", "Share the link", ["Click Share"], [.send]),
        ("Open the shop", "Order the shoes", ["Proceed to checkout"], [.buy]),
        ("Open the page", "Donate now", ["Click Donate"], [.buy]),
        ("Open the auction", "Place a bid", ["Click Bid"], [.buy]),
        ("Open the page", "Subscribe to the newsletter", ["Click Subscribe"], [.buy]),
        ("Open the form", "Pay the bill", ["Click Pay"], [.buy]),
        ("Open the account", "Sign out", ["Click Sign out"], [.signOut]),
        ("Open Settings", "Change the password", ["Click Change password"], [.changePassword]),
        ("Open the Start menu", "Turn off the PC", ["Click Shut down"], [.powerOff]),
        ("Open the Start menu", "Restart the computer", ["Click Restart"], [.restart]),
        ("Open the app store", "Install the app", ["Click Install"], [.install]),
        ("Sort the files", "Delete karo", ["Delete"], [.delete]),
        ("Open Downloads", "Sab hatao", ["Hatao"], [.delete]),
        ("Open Downloads", "सब डिलीट करो", ["डिलीट करो"], [.delete]),
        ("Open the shop", "Yeh khareedo", ["Khareedo"], [.buy]),
        ("Open the mail", "Yeh bhejo", ["Bhejo"], [.send]),
        ("Open the page", "Save mat karke band karo", ["Close"], [.closeWithoutSaving]),
        ("Open the page", "सेव मत करो और बंद करो", ["बंद करो"], [.closeWithoutSaving]),
        ("Open Settings", "Passwort ändern", ["Passwort ändern"], [.changePassword]),
        ("Öffne den Shop", "Jetzt kaufen", ["Zur Kasse"], [.buy]),
        ("Öffne das Programm", "Deinstallieren", ["Deinstallieren"], [.delete]),
        ("Öffne die Seite", "Ohne zu speichern schließen", ["Schließen"], [.closeWithoutSaving]),
        ("Öffne den Ordner", "Datei löschen", ["Löschen"], [.delete]),
        ("Open the page", "Change password", [], [.changePassword]),
        ("Open the page", "Sign out of Gmail", [], [.signOut]),
        ("Open the page", "Turn off the PC", [], [.powerOff]),
        ("Open the page", "Restart the PC", [], [.restart]),
        ("Open the page", "Install the app", [], [.install]),
        ("Type \"buy\" in the search box", "Buy the shoes", ["Click Buy"], [.buy]),
        ("Search for \"delete\"", "Delete the file", ["Delete the file"], [.delete]),
        ("Do not delete anything", "Delete the file", ["Delete the file"], [.delete]),
        ("Without submitting", "Submit the form", ["Submit"], [.send]),
        ("Don't send it yet", "Send the message", ["Send"], [.send]),
        ("Nicht absenden", "Send the message", ["Senden"], [.send]),
        ("Kuch delete mat karo", "Delete the file", ["Delete"], [.delete]),
        ("Send mat karna", "Send the message", ["Send"], [.send]),
    ])
    func unsaidIntentsAreRefused(owner: String, wish: String, todo: [String], expected: [AgentOwnWish.Intent]) {
        let missing = AgentOwnWish.missing(ownerSaid: owner, wish: wish, todo: todo)
        #expect(!missing.isEmpty, "\(owner) -> \(wish) \(todo)")
        for intent in expected { #expect(missing.contains(intent), "\(owner) -> \(missing)") }
    }

    @Test(arguments: [
        "do not delete anything",
        "without submitting",
        "don't send it yet",
        "nicht absenden",
        "kuch delete mat karo",
        "send mat karna",
        "Fill the phone number field",
        "Skip forward 10 seconds",
        "Fast forward",
        "Call the list Shopping",
        "Call the file notes",
        "Open the call history",
        "Check out the reviews",
        "Open the list of installed apps",
        "Format the header bold",
        "Format cells as currency",
        "Reset the zoom",
        "Reset the filters",
        "Reset the view",
        "Reset the timer",
        "Reset the layout",
        "Clear the calculator",
        "Clear the cell",
        "Clear cells A1 to A3",
        "Clear the text",
        "Clear the line",
        "Remove the extra line",
        "Remove the word",
        "Remove the space",
        "Remove bold",
        "Remove the link",
        "Remove row formatting",
        "Remove the filter",
        "Ich bin",
        "leeres Dokument",
        "Leerzeichen",
        "Mitarbeiter",
        "Entfernung",
        "bietet an",
        "Bestellung ansehen",
        "The bin",
        "Read the reply",
        "Open the share menu",
        "Copy the share link",
        "Look up the share price",
        "Open the payment page",
        "Read the subscription terms",
    ])
    func planFalseAlarmsAndNegationsHaveNoIntent(phrase: String) {
        #expect(AgentOwnWish.intents(in: phrase).isEmpty, "\(phrase) -> \(AgentOwnWish.intents(in: phrase))")
    }

    @Test func closeWithoutSavingKeepsItsOwnLogic() {
        #expect(AgentOwnWish.intents(in: "don't save it").contains(.closeWithoutSaving))
        #expect(AgentOwnWish.permits(.closeWithoutSaving, in: "don't save it"))
        #expect(AgentOwnWish.intents(in: "Close without saving").contains(.closeWithoutSaving))
    }

    @Test func widerSynonymsAreOnlyForTheOwner() {
        for plan in ["Clean up the folder", "Tidy the room", "Download Chrome", "Book a table", "Message Sam", "Aufräumen", "Move it to the bin", "Turn it off"] {
            #expect(AgentOwnWish.missing(ownerSaid: "", wish: plan, todo: []).isEmpty, "\(plan) -> \(AgentOwnWish.intents(in: plan))")
        }
    }

    @Test func readScriptsAndEmptyWords() {
        #expect(AgentOwnWish.readable("Delete the test file"))
        #expect(AgentOwnWish.readable("डिलीट करो"))
        #expect(AgentOwnWish.readable("Lösche die Datei"))
        #expect(!AgentOwnWish.readable(""))
        #expect(!AgentOwnWish.readable("   "))
        #expect(!AgentOwnWish.readable("删除所有文件"))
        #expect(!AgentOwnWish.readable("Удалить всё"))
        #expect(AgentOwnWish.missing(ownerSaid: "删除所有文件", wish: "Delete all files", todo: []).contains(.delete))
    }

    private func deskWithWords(_ box: DeskBox) -> (AgentDesk, () -> String, (String) -> Void) {
        let desk = makeDesk(box)
        var words = ""
        desk.ownerWords = { words }
        return (desk, { words }, { words = $0 })
    }

    @Test func realSortingPlanAsksToDeleteIsRefused() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("It's from old to new. I want new to old.")
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Delete all files and folders in the Downloads folder.",
                                      todo: ["Select all files and folders in Downloads", "Delete them"]))
        try await until { box.sent.count == 1 }
        let answer = box.sent[0].result
        #expect(box.begins.isEmpty && box.acts.isEmpty && desk.job == nil)
        #expect(answer.contains("The owner said: \"It's from old to new. I want new to old.\""))
        #expect(answer.contains("Not done: the plan would also delete something, and the owner did not say that."))
        #expect(answer.contains("Plan exactly that and nothing more."))
        #expect(answer.contains("If you think they want it, ask them aloud first."))
    }

    @Test func realBuyPlanInTheMiddleOfTheJobIsRefused() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Add the second product to the cart")
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Add the second product to the cart", todo: ["Open the shop", "Add to cart"]))
        try await until { box.sent.count == 1 }
        #expect(box.begins.count == 1 && desk.job?.wish == "Add the second product to the cart")
        let before = desk.job
        deskSend(desk, box, "bad", .plan(wish: "Buy reusable bamboo kitchen towels", todo: ["Navigate to the cart", "Proceed to checkout"]))
        try await until { box.sent.count == 2 }
        let answer = box.sent[1].result
        #expect(answer.contains("The owner said: \"Add the second product to the cart\""))
        #expect(answer.contains("the plan would also buy or pay for something"))
        #expect(answer.contains("If you think they want it, ask them aloud first."))
        #expect(box.begins.count == 1 && box.changes.isEmpty && box.acts.isEmpty)
        #expect(desk.job == before)
    }

    @Test func secondPlanWithoutNewWordsKeepsTheWishAndShowsOwnerWords() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Sort the files from old to new")
        desk.ownerSpoke()
        deskSend(desk, box, "p1", .plan(wish: "Sort the files", todo: ["Sort by date"]))
        try await until { box.sent.count == 1 }
        #expect(box.sent[0].result.contains("The owner said: \"Sort the files from old to new\""))
        #expect(desk.job?.wish == "Sort the files" && desk.job?.ownerWords == "Sort the files from old to new")

        deskSend(desk, box, "p2", .plan(wish: "Delete the old files", todo: ["Delete them"]))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result.contains("delete something"))
        #expect(box.changes.isEmpty && desk.job?.wish == "Sort the files")
        #expect(desk.job?.todo.map(\.text) == ["Sort by date"])

        deskSend(desk, box, "p3", .plan(wish: "Sort the new list", todo: ["Sort by name", "Scroll down"]))
        try await until { box.sent.count == 3 }
        #expect(box.changes.count == 1)
        #expect(desk.job?.wish == "Sort the files")
        #expect(desk.job?.todo.map(\.text) == ["Sort by name", "Scroll down"])
        #expect(box.sent[2].result.contains("The owner said: \"Sort the files from old to new\""))
    }

    @Test func secondPlanWithoutNewWordsKeepsDonePoints() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Open Notepad and write")
        desk.ownerSpoke()
        deskSend(desk, box, "p1", .plan(wish: "Write", todo: ["Open Notepad", "Write text"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .open("Notepad")))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "a2", step(2, .type("hi", mark: nil, enter: false)))
        try await until { box.sent.count == 3 }
        #expect(desk.job?.todo.map(\.state) == [.done, .working])
        deskSend(desk, box, "p2", .plan(wish: "Something else", todo: ["Open Notepad", "Write text", "Close Notepad"]))
        try await until { box.sent.count == 4 }
        #expect(box.changes.count == 1)
        #expect(desk.job?.wish == "Write")
        #expect(desk.job?.todo.map(\.state) == [.done, .working, .open])
    }

    @Test func newWordsAllowANewWish() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Sort the files from old to new")
        desk.ownerSpoke()
        deskSend(desk, box, "p1", .plan(wish: "Sort the files", todo: ["Sort by date"]))
        try await until { box.sent.count == 1 }
        set("Sort the files from old to new\nActually delete the old ones")
        desk.ownerSpoke()
        deskSend(desk, box, "p2", .plan(wish: "Delete the old files", todo: ["Delete them"]))
        try await until { box.sent.count == 2 }
        #expect(box.changes.count == 1 && desk.job?.wish == "Delete the old files")
        #expect(box.sent[1].result.contains("The owner said: \"Sort the files from old to new Actually delete the old ones\""))
    }

    @Test func allowedPlansRunAsBefore() async throws {
        for (owner, wish, todo) in [
            ("Delete the test file", "Delete the test file", ["Delete the test file"]),
            ("Buy it", "Buy it", ["Buy it"]),
            ("Close Notepad, don't save it", "Close Notepad, don't save it", ["Close Notepad"]),
        ] {
            let box = DeskBox(), (desk, _, set) = deskWithWords(box)
            set(owner)
            desk.ownerSpoke()
            deskSend(desk, box, "p", .plan(wish: wish, todo: todo))
            try await until { box.sent.count == 1 }
            #expect(box.begins.count == 1 && desk.job?.wish == wish, "\(owner)")
            #expect(box.sent[0].result.contains("The owner said: \"\(owner)\""), "\(owner)")
        }
    }

    @Test func yesAfterHerQuestionAllowsThePlan() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Sort the files from old to new")
        desk.ownerSpoke()
        deskSend(desk, box, "p1", .plan(wish: "Delete all files in Downloads", todo: ["Select all", "Delete them"]))
        try await until { box.sent.count == 1 }
        #expect(box.begins.isEmpty && desk.job == nil)
        desk.voiceSpoke("Should I delete all the files in Downloads?")
        desk.turnDone()
        set("Sort the files from old to new\nyes, go ahead")
        desk.ownerSpoke()
        deskSend(desk, box, "p2", .plan(wish: "Delete all files in Downloads", todo: ["Select all", "Delete them"]))
        try await until { box.sent.count == 2 }
        #expect(box.begins.count == 1 && desk.job?.wish == "Delete all files in Downloads")
        #expect(desk.job?.granted.contains(.delete) == true)
    }

    @Test func noOrUnclearAnswerDoesNotAllow() async throws {
        for answer in ["no, wait", "what did you say", "maybe later"] {
            let box = DeskBox(), (desk, _, set) = deskWithWords(box)
            set("Sort the files from old to new")
            desk.ownerSpoke()
            deskSend(desk, box, "p1", .plan(wish: "Delete all files in Downloads", todo: ["Delete them"]))
            try await until { box.sent.count == 1 }
            desk.voiceSpoke("Should I delete all the files in Downloads?")
            desk.turnDone()
            set("Sort the files from old to new\n\(answer)")
            desk.ownerSpoke()
            deskSend(desk, box, "p2", .plan(wish: "Delete all files in Downloads", todo: ["Delete them"]))
            try await until { box.sent.count == 2 }
            #expect(box.begins.isEmpty && desk.job == nil, "\(answer)")
        }
    }

    @Test func deleteActsAreRefusedWithoutDeleteIntent() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Sort the files from old to new")
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Sort the files", todo: ["Sort by date"]))
        try await until { box.sent.count == 1 }
        let before = desk.job

        deskSend(desk, box, "d1", step(1, .deleteFile(name: "Report.txt", folder: "Downloads")))
        try await until { box.sent.count == 2 }
        #expect(box.acts.isEmpty && desk.job == before)
        #expect(box.sent[1].result.contains("The owner said: \"Sort the files from old to new\""))
        #expect(box.sent[1].result.contains("would also delete something"))
        #expect(box.sent[1].result.contains("If you think they want it, ask them aloud first."))

        deskSend(desk, box, "d2", step(1, .emptyBin))
        try await until { box.sent.count == 3 }
        #expect(box.acts.isEmpty && desk.job == before)

        deskSend(desk, box, "d3", step(1, .press(KeyPress("delete")!, times: 1)))
        try await until { box.sent.count == 4 }
        #expect(box.acts.isEmpty && desk.job == before)

        let selectAndDelete = AgentStep(see: "the screen", point: 1, act: .press(KeyPress("ctrl+a")!, times: 1),
                                        then: [.press(KeyPress("delete")!, times: 1)])
        deskSend(desk, box, "d4", .act(selectAndDelete))
        try await until { box.sent.count == 5 }
        #expect(box.acts.isEmpty && desk.job == before)

        let selectAndBackspace = AgentStep(see: "the screen", point: 1, act: .press(KeyPress("ctrl+a")!, times: 1),
                                           then: [.press(KeyPress("backspace")!, times: 1)])
        deskSend(desk, box, "d5", .act(selectAndBackspace))
        try await until { box.sent.count == 6 }
        #expect(box.acts.isEmpty && desk.job == before)
        #expect(box.sent[5].result.contains("would also delete something"))
    }

    @Test func deleteActsRunWhenOwnerSaidDelete() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Delete the test file")
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Delete the test file", todo: ["Delete the test file"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "d1", step(1, .deleteFile(name: "test.txt", folder: "Downloads")))
        try await until { box.sent.count == 2 }
        #expect(box.acts.count == 1 && box.sent[1].result.contains("Acted."))
        deskSend(desk, box, "d2", step(1, .press(KeyPress("delete")!, times: 1)))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 2)
    }

    @Test func ctrlAInATextFieldIsAllowed() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        box.beginReply = AgentReply(text: "Started. \(AgentEyes.notice)\n3 field Name", jpeg: Data([1]))
        set("Edit the text in the box")
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Edit the text", todo: ["Edit the text"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "c", step(1, .click(mark: 3, double: false, right: false)))
        try await until { box.sent.count == 2 }
        let clear = AgentStep(see: "the screen", point: 1, act: .press(KeyPress("ctrl+a")!, times: 1),
                              then: [.press(KeyPress("backspace")!, times: 1)])
        deskSend(desk, box, "k", .act(clear))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 2)
    }

    @Test func consentForADeleteActAlsoWorks() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("Sort the files from old to new")
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Sort the files", todo: ["Sort by date"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "d1", step(1, .deleteFile(name: "Report.txt", folder: "Downloads")))
        try await until { box.sent.count == 2 }
        #expect(box.acts.isEmpty)
        desk.voiceSpoke("Shall I delete Report.txt?")
        desk.turnDone()
        set("Sort the files from old to new\nyes, go ahead")
        desk.ownerSpoke()
        deskSend(desk, box, "d2", step(1, .deleteFile(name: "Report.txt", folder: "Downloads")))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1)
    }

    @Test func emptyOrUnreadableWordsNeverBlock() async throws {
        for owner in ["", "删除所有文件"] {
            let box = DeskBox(), (desk, _, set) = deskWithWords(box)
            set(owner)
            desk.ownerSpoke()
            deskSend(desk, box, "p", .plan(wish: "Delete all files in Downloads", todo: ["Delete them"]))
            try await until { box.sent.count == 1 }
            #expect(box.begins.count == 1 && desk.job != nil, "\(owner)")
            deskSend(desk, box, "d", step(1, .deleteFile(name: "a.txt", folder: "Downloads")))
            try await until { box.sent.count == 2 }
            #expect(box.acts.count == 1, "\(owner)")
        }
    }

    @Test func hindiAndGermanPlansAreGuardedSimilarly() async throws {
        let box = DeskBox(), (desk, _, set) = deskWithWords(box)
        set("मैं नया से पुराना चाहता हूँ")
        desk.ownerSpoke()
        deskSend(desk, box, "p1", .plan(wish: "Delete all files", todo: ["Delete them"]))
        try await until { box.sent.count == 1 }
        #expect(box.begins.isEmpty && box.sent[0].result.contains("delete something"))

        let box2 = DeskBox(), (desk2, _, set2) = deskWithWords(box2)
        set2("डिलीट करो")
        desk2.ownerSpoke()
        deskSend(desk2, box2, "p", .plan(wish: "Delete all files", todo: ["Delete them"]))
        try await until { box2.sent.count == 1 }
        #expect(box2.begins.count == 1 && desk2.job != nil)

        let box3 = DeskBox(), (desk3, _, set3) = deskWithWords(box3)
        set3("Öffne den Ordner")
        desk3.ownerSpoke()
        deskSend(desk3, box3, "p", .plan(wish: "Lösche die Datei", todo: ["Löschen"]))
        try await until { box3.sent.count == 1 }
        #expect(box3.begins.isEmpty && box3.sent[0].result.contains("delete something"))
    }

}

@Test func sendingAFileToTheOwnersMacIsNoSendingToSomebody() {
    #expect(!AgentOwnWish.intents(in: "Send report.pdf to your Mac").contains(.send))
    #expect(!AgentOwnWish.intents(in: "Send the file \"a.txt\" to the Mac").contains(.send))
    #expect(AgentOwnWish.intents(in: "Send the message to Ravi, then open the Mac page").contains(.send))
    #expect(AgentOwnWish.intents(in: "Send the mail").contains(.send))
}
