import Foundation
import Testing
@testable import VegaKit

@Suite("Mouse only words")
struct AgentMouseOnlyWordsTests {
    @Test(arguments: [
        "Only by using your mouse. Don't use any keyboard shortcuts or commands.",
        "Use only the mouse.",
        "I want everything with the mouse.",
        "Use only mouse. No commands.",
        "Got it? I want pure mouse clicks, only mouse.",
        "Only mouse, please.",
        "Mouse only.",
        "Only clicks.",
        "Just clicks, no keyboard.",
        "No commands.",
        "No shortcuts.",
        "No keyboard.",
        "Do not use any keyboard shortcuts or commands.",
        "Without the keyboard.",
        "Only by clicking, no keys.",
        "Don't use the keyboard.",
        "Only the mouse from now on.",
        "Do everything with the mouse.",
        "Use the mouse for everything.",
        "Nur die Maus.",
        "Nur mit der Maus benutzen.",
        "Keine Tastatur.",
        "Benutze nur die Maus, keine Tastenkürzel.",
        "Nur klicken.",
        "Ohne Tastatur.",
        "Nur die Maus, bitte.",
        "Sirf mouse.",
        "Sirf mouse use karo.",
        "Keyboard use mat karo.",
        "Koi shortcut nahi.",
        "Bina keyboard ke sirf click karo.",
        "Sirf click karo.",
        "सिर्फ माउस।",
        "कीबोर्ड मत इस्तेमाल करो।",
        "कोई शॉर्टकट नहीं।",
        "सिर्फ क्लिक करो।",
        "केवल माउस।",
        "Solo el ratón.",
        "Solo con el ratón, sin teclado.",
        "No uses el teclado.",
        "Solo clics.",
        "Ningún comando.",
        "Seulement la souris.",
        "Sans clavier.",
        "Pas de raccourcis.",
        "Seulement des clics.",
        "Uniquement la souris.",
    ])
    func turnsOn(words: String) {
        #expect(AgentMouseOnly.read(words) == .on, "\(words)")
    }

    @Test(arguments: [
        "Only mouse settings.",
        "Only mouse settings, please.",
        "Buy only a mouse.",
        "Don't type that.",
        "Stop typing.",
        "Don't delete the shortcut.",
        "Don't open the command prompt.",
        "No, the other file.",
        "Please buy only a mouse.",
        "Delete only the mouse file.",
        "Move only the mouse file.",
        "The keyboard is broken.",
        "My keyboard doesn't work.",
        "The keyboard is not working.",
        "Open mouse settings.",
        "Please open Mouse Settings.",
        "Open the mouse settings.",
        "Set the mouse speed.",
        "The mouse is not working.",
        "The mouse is broken.",
        "The mouse only works with a cable.",
        "The mouse works only with a cable.",
        "Only the mouse works.",
        "Only the mouse is broken.",
        "Only mouse pointer settings.",
        "Not only the mouse.",
        "Use the mouse.",
        "Click the save button.",
        "Open Settings.",
        "Sin el ratón.",
        "Die Tastatur ist kaputt.",
        "Die Tastatur funktioniert nicht.",
        "Die Maus hat kein Kabel.",
        "Nur die Maus Einstellungen öffnen.",
        "Seulement les paramètres de la souris.",
        "Solo los ajustes del ratón.",
        "Kauf nur eine Maus.",
        "Nur die Maus ist kaputt.",
        "Solo quiero comprar un ratón.",
        "Le clavier est cassé.",
        "Kannst du die Maus reparieren?",
    ])
    func leavesItUnchanged(words: String) {
        #expect(AgentMouseOnly.read(words) == .noChange, "\(words)")
    }

    @Test(arguments: [
        "You can use commands again.",
        "Use shortcuts if you want.",
        "Use shortcuts again.",
        "Use the keyboard too.",
        "Do it any way you like.",
        "Do it however you want.",
        "Use whatever you need.",
        "You can use the keyboard again.",
        "You may use shortcuts.",
        "Keyboard is fine now.",
        "Commands are allowed again.",
        "Mouse only off.",
        "Turn off mouse only.",
        "Forget the mouse only rule.",
        "Mouse only is not allowed.",
        "Du kannst wieder Befehle benutzen.",
        "Du darfst die Tastatur wieder benutzen.",
        "Die Tastatur ist wieder okay.",
        "Vergiss die Maus-Regel.",
        "Mach es wie du willst.",
        "Tu peux utiliser le clavier.",
        "Fais comme tu veux.",
        "Puedes usar el teclado.",
        "Hazlo como quieras.",
        "Ya puedes usar el teclado.",
        "Ab keyboard use kar sakte ho.",
        "Jo chahiye wo use karo.",
        "Ab mouse only nahi.",
        "अब कीबोर्ड इस्तेमाल कर सकते हो।",
        "जो चाहो करो।",
    ])
    func turnsOff(words: String) {
        #expect(AgentMouseOnly.read(words) == .off, "\(words)")
    }

    @Test(arguments: [
        ("Only mouse. You can use commands again.", AgentMouseOnly.Change.off),
        ("You can use commands again. Only mouse.", .on),
        ("Only by using your mouse", .on),
        ("Only mouse. You can use", .on),
        ("", .noChange),
        ("Hello, how are you?", .noChange),
    ])
    func theLastInstructionCounts(words: String, expected: AgentMouseOnly.Change) {
        #expect(AgentMouseOnly.read(words) == expected, "\(words)")
    }

    @Test func actionsAreSortedInByHand() {
        let allowed: [AgentDo] = [
            .click(mark: 1, double: false, right: false),
            .type("hello", mark: nil, enter: true),
            .fill("hello", mark: 2),
            .pick("one", mark: 3),
            .tick(mark: 4, on: true),
            .hover(mark: 5),
            .point(AgentPoint(x: 10, y: 20, target: "Play")),
            .lookClose(x: 10, y: 20, mark: nil),
            .scroll(down: true, pages: 1, mark: nil),
            .drag(from: 1, to: 2),
            .wait(1),
            .draw("[]", mark: nil),
            .owner("type your password"),
            .slide(mark: 1, percent: 50),
            .teach([AgentNote(mark: 1, words: "Click here")]),
        ]
        for act in allowed {
            #expect(AgentMouseOnly.allows(act), "\(act)")
        }
        let refused: [AgentDo] = [
            .open("Settings"),
            .site("example.com", search: nil),
            .folder("Downloads"),
            .show("Notepad"),
            .close("Notepad"),
            .press(KeyPress("enter")!, times: 1),
            .place("Notepad", "left"),
            .volume(50),
            .mute(true),
            .deleteFile(name: "notes.txt", folder: nil),
            .renameFile(name: "notes.txt", folder: nil, to: "old.txt"),
            .moveFile(name: "notes.txt", folder: nil, to: "Documents"),
            .sendToMac(name: "notes.txt", folder: nil),
            .emptyBin,
            .openBin,
        ]
        for act in refused {
            #expect(!AgentMouseOnly.allows(act), "\(act)")
        }
    }
}

@MainActor final class MouseWordsBox {
    var text = ""
}

@Suite("Mouse only at the desk")
@MainActor
struct AgentMouseOnlyDeskTests {
    @Test func openIsRefusedWhileOnAndClickIsAllowed() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let words = MouseWordsBox()
        words.text = "Only by using your mouse. Don't use any keyboard shortcuts or commands."
        desk.ownerWords = { words.text }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Settings and click OK", todo: ["Open Settings", "Click OK"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .open("Settings")))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result == AgentMouseOnly.refusal)
        #expect(box.acts.isEmpty)
        #expect(desk.job != nil)

        deskSend(desk, box, "a2", step(1, .click(mark: 1, double: false, right: false)))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1)
        #expect(box.sent[2].result.contains("Acted."))
        #expect(desk.job != nil)
    }

    @Test func aThenListWithAShortcutIsRefusedAsAWhole() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let words = MouseWordsBox()
        words.text = "Mouse only."
        desk.ownerWords = { words.text }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Click and open a tab", todo: ["Click and open a tab"]))
        try await until { box.sent.count == 1 }
        let chain = AgentStep(see: "the screen", point: 1, act: .click(mark: 2, double: false, right: false),
                              then: [.press(KeyPress("ctrl+t")!, times: 1)])
        deskSend(desk, box, "a", .act(chain))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result == AgentMouseOnly.refusal)
        #expect(box.acts.isEmpty)
        #expect(desk.job != nil)
    }

    @Test func afterOffCommandsWorkAgain() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let words = MouseWordsBox()
        words.text = "Mouse only."
        desk.ownerWords = { words.text }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Settings", todo: ["Open Settings"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .open("Settings")))
        try await until { box.sent.count == 2 }
        #expect(box.acts.isEmpty)

        words.text = "Mouse only. You can use commands again."
        desk.ownerSpoke()
        deskSend(desk, box, "a2", step(1, .open("Settings")))
        try await until { box.sent.count == 3 }
        #expect(box.acts.count == 1)
        #expect(box.sent[2].result.contains("Acted."))
    }

    @Test func staysOnAcrossJobsAndAfterStop() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let words = MouseWordsBox()
        words.text = "Use only the mouse."
        desk.ownerWords = { words.text }
        desk.ownerSpoke()
        deskSend(desk, box, "p1", .plan(wish: "Open Settings", todo: ["Open Settings"]))
        try await until { box.sent.count == 1 }
        deskSend(desk, box, "a1", step(1, .open("Settings")))
        try await until { box.sent.count == 2 }
        #expect(box.acts.isEmpty)
        deskSend(desk, box, "f1", .finish(done: false, proof: "not done", say: "Stopped."))
        try await until { desk.job == nil && box.sent.count == 3 }

        words.text = "Open Notepad"
        desk.ownerSpoke()
        deskSend(desk, box, "p2", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 4 }
        deskSend(desk, box, "a2", step(1, .open("Notepad")))
        try await until { box.sent.count == 5 }
        #expect(box.sent[4].result == AgentMouseOnly.refusal)
        #expect(box.acts.isEmpty)

        // Stop ends the job, not the owner's wish.
        desk.stopped()
        desk.ownerSpoke()
        deskSend(desk, box, "p3", .plan(wish: "Open Notepad", todo: ["Open Notepad"]))
        try await until { box.sent.count == 6 }
        deskSend(desk, box, "a3", step(1, .open("Notepad")))
        try await until { box.sent.count == 7 }
        #expect(box.acts.isEmpty)
    }

    @Test func aSentenceArrivingInPiecesTurnsOnOnceComplete() async throws {
        let box = DeskBox(), desk = makeDesk(box)
        let words = MouseWordsBox()
        words.text = "Only by using your"
        desk.ownerWords = { words.text }
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Open Settings", todo: ["Open Settings"]))
        try await until { box.sent.count == 1 }

        words.text = "Only by using your mouse. Don't use any"
        desk.ownerSpoke()
        words.text = "Only by using your mouse. Don't use any keyboard shortcuts or commands."
        desk.ownerSpoke()
        deskSend(desk, box, "a", step(1, .open("Settings")))
        try await until { box.sent.count == 2 }
        #expect(box.sent[1].result == AgentMouseOnly.refusal)
        #expect(box.acts.isEmpty)
    }
}
