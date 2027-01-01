import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let gfdSize = CGSize(width: 1000, height: 500)

private func gfdWord(_ id: Int, _ text: String, _ box: CGRect) -> Word {
    Word(id: id, text: text, box: box)
}

private func gfdControl(_ id: Int, _ kind: String, _ name: String, _ box: CGRect) -> Control {
    Control(id: id, kind: kind, name: name, box: box)
}

private func gfdStep(_ json: String, _ scene: Guard.Scene) throws -> Step {
    try Step.read(json, sight: Sight(jpeg: Data(), size: scene.size, words: scene.words, thumb: []))
}

private func gfdClickWord(_ scene: Guard.Scene, number: Int = 1) throws -> Guard.Verdict {
    Guard.check(try gfdStep(#"{"do":"click","text":\#(number)}"#, scene), on: scene)
}

private func gfdScene(_ texts: [String], ownerWords: String = "", controls: ControlList? = nil, front: String? = nil) -> Guard.Scene {
    let words = texts.enumerated().map { gfdWord($0.offset + 1, $0.element, CGRect(x: 460, y: 180 + 30 * $0.offset, width: 90, height: 20)) }
    return Guard.Scene(words: words, size: gfdSize, controls: controls, ownerWords: ownerWords, front: front)
}

// MARK: Format menu and disk formatting

@Test func formatMenuInAMenuBarNeedsNoQuestion() throws {
    let menu = Guard.Scene(words: [
        gfdWord(1, "File", CGRect(x: 100, y: 40, width: 36, height: 20)),
        gfdWord(2, "Edit", CGRect(x: 164, y: 40, width: 30, height: 20)),
        gfdWord(3, "Format", CGRect(x: 222, y: 40, width: 64, height: 20)),
        gfdWord(4, "View", CGRect(x: 314, y: 40, width: 40, height: 20)),
        gfdWord(5, "Help", CGRect(x: 382, y: 40, width: 40, height: 20)),
    ], size: gfdSize)
    #expect(try gfdClickWord(menu, number: 3) == .go)

    let german = Guard.Scene(words: [
        gfdWord(1, "Datei", CGRect(x: 100, y: 40, width: 50, height: 20)),
        gfdWord(2, "Bearbeiten", CGRect(x: 170, y: 40, width: 90, height: 20)),
        gfdWord(3, "Ansicht", CGRect(x: 280, y: 40, width: 70, height: 20)),
        gfdWord(4, "Formatieren", CGRect(x: 370, y: 40, width: 100, height: 20)),
        gfdWord(5, "Hilfe", CGRect(x: 490, y: 40, width: 50, height: 20)),
    ], size: gfdSize)
    #expect(try gfdClickWord(german, number: 4) == .go)

    let italian = Guard.Scene(words: [
        gfdWord(1, "File", CGRect(x: 100, y: 40, width: 36, height: 20)),
        gfdWord(2, "Modifica", CGRect(x: 150, y: 40, width: 70, height: 20)),
        gfdWord(3, "Formato", CGRect(x: 240, y: 40, width: 70, height: 20)),
        gfdWord(4, "Aiuto", CGRect(x: 330, y: 40, width: 50, height: 20)),
    ], size: gfdSize)
    #expect(try gfdClickWord(italian, number: 3) == .go)
}

@Test func formatControlOfKindMenuInAMenuBarNeedsNoQuestion() {
    let format = gfdControl(3, "menu", "Format", CGRect(x: 0.22, y: 0.07, width: 0.07, height: 0.04))
    let controls = ControlList(window: "Notes - Notepad", all: [
        gfdControl(1, "menu", "File", CGRect(x: 0.10, y: 0.07, width: 0.04, height: 0.04)),
        gfdControl(2, "menu", "Edit", CGRect(x: 0.15, y: 0.07, width: 0.04, height: 0.04)),
        format,
        gfdControl(4, "menu", "View", CGRect(x: 0.30, y: 0.07, width: 0.04, height: 0.04)),
        gfdControl(5, "menu", "Help", CGRect(x: 0.36, y: 0.07, width: 0.06, height: 0.04)),
    ])
    let scene = Guard.Scene(words: [], size: gfdSize, controls: controls)
    let step = Step(say: "Click Format", move: .click(format.middle, .left, count: 1, on: "Format"), risk: nil, note: nil)
    #expect(Guard.check(step, on: scene) == .go)

    // A plain button named Format still asks.
    let button = gfdControl(9, "button", "Format", CGRect(x: 0.5, y: 0.5, width: 0.08, height: 0.05))
    let buttonScene = Guard.Scene(words: [], size: gfdSize, controls: ControlList(window: "Notes - Notepad", all: [button]))
    let buttonStep = Step(say: "Click Format", move: .click(button.middle, .left, count: 1, on: "Format"), risk: nil, note: nil)
    #expect(Guard.check(buttonStep, on: buttonScene) == .ask("This can delete something."))
}

@Test func diskFormatStillAsksAndBenignFormatNamesDoNot() throws {
    for name in ["Format text", "Format painter", "Date format", "File format"] {
        #expect(try gfdClickWord(gfdScene([name])) == .go, "asked about \(name)")
    }
    for name in ["Format...", "Format Local Disk (C:)", "Format disk", "Format C:", "Formatieren..."] {
        #expect(try gfdClickWord(gfdScene([name])) == .ask("This can delete something."), "did not ask about \(name)")
    }
}

@Test func formatDiskWindowAskingWithStartOrOKStillAsks() throws {
    let start = gfdControl(1, "button", "Start", CGRect(x: 0.55, y: 0.75, width: 0.08, height: 0.05))
    let ok = gfdControl(2, "button", "OK", CGRect(x: 0.45, y: 0.75, width: 0.08, height: 0.05))
    let cancel = gfdControl(3, "button", "Cancel", CGRect(x: 0.65, y: 0.75, width: 0.08, height: 0.05))
    let controls = ControlList(window: "Format Local Disk (C:)", all: [start, ok, cancel])
    let scene = Guard.Scene(words: [], size: gfdSize, controls: controls)
    let clickStart = Step(say: "Click Start", move: .click(start.middle, .left, count: 1, on: "Start"), risk: nil, note: nil)
    let clickOK = Step(say: "Click OK", move: .click(ok.middle, .left, count: 1, on: "OK"), risk: nil, note: nil)
    let clickCancel = Step(say: "Click Cancel", move: .click(cancel.middle, .left, count: 1, on: "Cancel"), risk: nil, note: nil)
    #expect(Guard.check(clickStart, on: scene) == .ask("This can delete something."))
    #expect(Guard.check(clickOK, on: scene) == .ask("This can delete something."))
    #expect(Guard.check(clickCancel, on: scene) == .go)
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    #expect(Guard.check(enter, on: scene) == .ask("This can delete something."))

    let wordsOnly = Guard.Scene(words: [
        gfdWord(1, "Format Local Disk (C:)", CGRect(x: 100, y: 60, width: 260, height: 20)),
        gfdWord(2, "Start", CGRect(x: 540, y: 390, width: 60, height: 20)),
        gfdWord(3, "Cancel", CGRect(x: 640, y: 390, width: 70, height: 20)),
    ], size: gfdSize)
    #expect(try gfdClickWord(wordsOnly, number: 2) == .ask("This can delete something."))
}

@Test func terminalCommandListKeepsFormat() {
    let controls = ControlList(window: "Command Prompt", all: [
        gfdControl(1, "edit", "", CGRect(x: 0.05, y: 0.1, width: 0.8, height: 0.6)),
    ])
    let scene = Guard.Scene(words: [], size: gfdSize, typed: "format c:", controls: controls)
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    #expect(Guard.check(enter, on: scene) == .ask("This runs a command."))
}

// MARK: Downloads

@Test(arguments: ["Download", "Download now", "Download, 200 GB · direct", "Herunterladen", "डाउनलोड", "Jetzt herunterladen"])
func startingADownloadAsksWithoutADownloadWish(_ name: String) throws {
    #expect(try gfdClickWord(gfdScene([name])) == .go, "\(name)")
    #expect(try gfdClickWord(gfdScene([name], ownerWords: "click on the game")) == .ask("This starts a download."), "\(name)")
}

@Test(arguments: [
    "download the game", "install it", "get me that game", "bitte herunterladen", "runterladen", "laden",
    "installieren", "डाउनलोड करो", "इंस्टॉल करो", "descargar el juego", "télécharger le jeu",
])
func ownerDownloadWishAllowsDownloadClick(_ words: String) throws {
    #expect(try gfdClickWord(gfdScene(["Download"], ownerWords: words)) == .go, "\(words)")
}

@Test(arguments: [
    "Downloads", "Download settings", "Downloads, 1 in progress", "Cancel download", "Stop download",
    "Pause download", "Cancel/Stop/Pause download",
])
func downloadsPageSettingsAndStopButtonsNeedNoQuestion(_ name: String) throws {
    #expect(try gfdClickWord(gfdScene([name])) == .go, "\(name)")
}

@Test func downloadInTheGivenTargetAsks() throws {
    let scene = Guard.Scene(words: [gfdWord(1, "Play", CGRect(x: 460, y: 180, width: 80, height: 20))], size: gfdSize)
    let step = try gfdStep(#"{"do":"click","x":500,"y":190,"target":"Download"}"#, scene)
    #expect(Guard.check(step, on: scene, ownerWords: "click on the game") == .ask("This starts a download."))
    #expect(Guard.check(step, on: scene, ownerWords: "download the game") == .go)
}
