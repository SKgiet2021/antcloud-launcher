import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func mark(_ number: Int, _ kind: String, _ name: String, _ box: CGRect = box(0.1, 0.1, 0.1, 0.04)) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box)
}

private func view(_ marks: [AgentMark], controls: ControlList? = nil) -> AgentView {
    var sight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [], thumb: [])
    sight.controls = controls
    return AgentView(jpeg: Data(), marks: marks, window: controls?.window, sight: sight)
}

private func click(_ number: Int) -> AgentDo { .click(mark: number, double: false, right: false) }

private func targetView(_ name: String, kind: String = "button", number: Int = 1) -> AgentView {
    view([mark(number, kind, name)])
}

@Test func theRealWrongClicksAreStopped() {
    let speakers = mark(13, "button", "Speakers: Muted", box(0.82, 0.94, 0.03, 0.04))
    let search = mark(54, "button", "Search")
    let utf8 = mark(56, "text", "UTF-8")
    let v = view([speakers, search, utf8])
    #expect(AgentTarget.mismatch("Speakers", act: click(54), in: v)
        == "Not done: number 54 is \"Search\", not \"Speakers\". \"Speakers: Muted\" is number 13.")
    let noSpeaker = view([search, utf8])
    #expect(AgentTarget.mismatch("speaker icon", act: click(56), in: noSpeaker)
        == "Not done: number 56 is \"UTF-8\", not \"speaker icon\". Nothing with that name has a number now: do not take a neighbour. Try hover, scrolling or a fresh look, or look in the taskbar.")
}

@Test(arguments: [
    ("speaker icon", "button", "Speakers: Muted"),
    ("Last name field", "field", "Register"),
    ("the Submit button", "button", "Submit"),
    ("Email", "field", "Email address*"),
    ("x", "button", "Close"),
    ("Lautsprecher", "button", "Speakers: Muted"),
    ("Suche", "button", "Search"),
    ("Schließen", "button", "Close"),
    ("Einstellungen", "button", "Settings"),
    ("Zurück", "button", "Back"),
    ("three dots", "button", "More"),
    ("gear", "button", "Settings"),
    ("Settings", "button", "Gear"),
    ("sound", "button", "Speakers: Muted"),
    ("volume", "button", "Lautsprecher"),
    ("minimize", "button", "Minimize"),
    ("maximize", "button", "Maximize"),
    ("play", "button", "Pause"),
    ("pause", "button", "Play"),
    ("abspielen", "button", "Play"),
    ("send", "button", "Senden"),
    ("save", "button", "Speichern"),
    ("cancel", "button", "Abbrechen"),
    ("next", "button", "Weiter"),
    ("yes", "button", "Ja"),
    ("no", "button", "Nein"),
    ("Settngs", "button", "Settings"),
    ("Trash icon", "button", "Recycle Bin"),
    ("network icon", "button", "Wi-Fi: connected"),
    ("arrow", "button", "Show hidden icons"),
    ("clock", "button", "Date and time"),
])
func generousNamesFit(_ target: String, _ kind: String, _ name: String) {
    let v = targetView(name, kind: kind)
    #expect(AgentTarget.mismatch(target, act: click(1), in: v) == nil, "\(target) vs \(name)")
}

@Test func aGuessedFieldCheckBoxOrListDoesNotAlarmWhenNoOtherMarkFits() {
    #expect(AgentTarget.mismatch("Last name", act: click(1), in: targetView("Register", kind: "field")) == nil)
    #expect(AgentTarget.mismatch("Keep me updated", act: click(1), in: targetView("Subscribe to news", kind: "checkbox")) == nil)
    #expect(AgentTarget.mismatch("Other thing", act: click(1), in: targetView("Option A", kind: "list")) == nil)
    // Another mark that fits the target is still worth pointing out.
    let v = view([mark(1, "field", "Register"), mark(2, "field", "Last name")])
    #expect(AgentTarget.mismatch("Last name", act: click(1), in: v)?.contains("is number 2") == true)
}

@Test func severalMarksWithTheSameNameStillPointToTheRightOne() {
    let v = view([mark(5, "button", "Delete"), mark(9, "button", "Delete"), mark(54, "button", "Search")])
    #expect(AgentTarget.mismatch("Delete", act: click(54), in: v)
        == "Not done: number 54 is \"Search\", not \"Delete\". \"Delete\" is number 5.")
}

@Test func emptyAndNamelessMarksAreNotCompared() {
    #expect(AgentTarget.mismatch("Speakers", act: click(1), in: view([mark(1, "button", "")])) == nil)
    #expect(AgentTarget.mismatch("Speakers", act: click(1), in: view([mark(1, "button", "button without a name")])) == nil)
    #expect(AgentTarget.mismatch("", act: click(1), in: targetView("Search")) == nil)
    #expect(AgentTarget.mismatch("   ", act: click(1), in: targetView("Search")) == nil)
}

@Test func missingNumbersAndActsWithoutAMarkAreLeftAlone() {
    let v = view([mark(1, "button", "Search")])
    #expect(AgentTarget.mismatch("Speakers", act: click(99), in: v) == nil)
    #expect(AgentTarget.mismatch("Speakers", act: .open("Notepad"), in: v) == nil)
    #expect(AgentTarget.mismatch("Speakers", act: .type("hello", mark: nil, enter: false), in: v) == nil)
    #expect(AgentTarget.mismatch("Speakers", act: .scroll(down: true, pages: 1, mark: nil), in: v) == nil)
    #expect(AgentTarget.mismatch(nil, act: click(1), in: v) == nil)
}

@Test func dragComparesOnlyTheFirstNumberAndTeachAndDrawNeverCompare() {
    let v = view([mark(1, "button", "Search"), mark(2, "button", "Speakers", box(0.8, 0.9, 0.05, 0.04))])
    #expect(AgentTarget.mismatch("Speakers", act: .drag(from: 1, to: 2), in: v) != nil)
    #expect(AgentTarget.mismatch("Speakers", act: .drag(from: 2, to: 1), in: v) == nil)
    #expect(AgentTarget.mismatch("Speakers", act: .draw("{}", mark: 1), in: v) == nil)
    let note = AgentNote(mark: 1, words: "Here")
    #expect(AgentTarget.mismatch("Speakers", act: .teach([note]), in: v) == nil)
}

@Test func aLeadingMarkNumberInTheTargetIsIgnored() {
    let v = view([mark(54, "text", "UTF-8")])
    #expect(AgentTarget.mismatch("54 UTF-8", act: click(54), in: v) == nil)
    #expect(AgentTarget.mismatch("number 54 UTF-8", act: click(54), in: v) == nil)
    let wrong = AgentTarget.mismatch("54 speaker icon", act: click(54), in: v)
    #expect(wrong == "Not done: number 54 is \"UTF-8\", not \"speaker icon\". Nothing with that name has a number now: do not take a neighbour. Try hover, scrolling or a fresh look, or look in the taskbar.")
    let two = view([mark(13, "button", "Speakers: Muted"), mark(54, "button", "Search")])
    #expect(AgentTarget.mismatch("54 Speakers", act: click(54), in: two)
        == "Not done: number 54 is \"Search\", not \"Speakers\". \"Speakers: Muted\" is number 13.")
}

@Test func aTaskbarItemOrLooseTextNamedAsAControlIsAStoppedMistake() {
    let barBox = box(0.02, 0.94, 0.10, 0.04)
    let controls = ControlList(window: "Notepad", all: [
        Control(id: 1, kind: "button", name: "Search", box: box(0.1, 0.1, 0.1, 0.04)),
    ], taskbar: [
        Control(id: 2, kind: "button", name: "Weather: Sunny", box: barBox),
    ])
    let v = view([mark(1, "button", "Weather: Sunny", barBox)], controls: controls)
    let wrong = AgentTarget.mismatch("speaker icon", act: click(1), in: v)
    #expect(wrong == "Not done: number 1 is \"Weather: Sunny\", not \"speaker icon\". Nothing with that name has a number now: do not take a neighbour. Try hover, scrolling or a fresh look, or look in the taskbar.")
    let text = view([mark(1, "text", "Hello")])
    #expect(AgentTarget.mismatch("speaker icon", act: click(1), in: text) != nil)
    // A page in another language: she may name the thing in the owner's words.
    #expect(AgentTarget.mismatch("Checkout button", act: click(1), in: view([mark(1, "text", "Weiter zur Kasse")])) == nil)
    #expect(AgentTarget.mismatch("Send icon", act: click(1), in: view([mark(1, "text", "भेजें")])) == nil)
    // One shared word is no proof that another number is the right one.
    let form = view([mark(1, "button", "Vorname"), mark(2, "field", "Last name")])
    // Naming a field on a button whose name has nothing in common with it is now refused.
    #expect(AgentTarget.mismatch("First name field", act: click(1), in: form) != nil)
    // A loose word asked for by its own name or by words with no control in them goes on.
    #expect(AgentTarget.mismatch("Greeting", act: click(1), in: text) == nil)
}

@Test func taskbarTargetRefusesAMiddleOfThePageCheckboxEvenWithNoOtherMark() {
    let barBox = box(0.02, 0.94, 0.10, 0.04)
    let controls = ControlList(window: "Game", all: [], taskbar: [
        Control(id: 1, kind: "button", name: "Start", box: barBox),
    ])
    let wrong = mark(83, "checkbox", "Controller support 378", box(0.4, 0.5, 0.2, 0.04))
    let start = mark(4, "button", "Start", barBox)
    // The real taskbar mark is offered when it is in the list.
    let withStart = view([wrong, start], controls: controls)
    #expect(AgentTarget.mismatch("Start (taskbar)", act: click(83), in: withStart)
        == "Not done: number 83 is \"Controller support 378\", not \"Start (taskbar)\". \"Start\" is number 4.")
    // Suffixes on the mark name do not hide it either.
    let suffixed = view([wrong, mark(7, "button", "Start (off)", barBox)], controls: controls)
    #expect(AgentTarget.mismatch("Start (taskbar)", act: click(83), in: suffixed)?.contains("is number 7") == true)
    #expect(AgentTarget.mismatch("Start (taskbar)", act: click(83), in: withStart) != nil)
    // With no fitting mark in the list it still refuses.
    let alone = view([wrong], controls: controls)
    #expect(AgentTarget.mismatch("Start (taskbar)", act: click(83), in: alone)?.contains("Nothing with that name has a number now") == true)
    // A mark that really is on the taskbar is not refused by the taskbar rule alone.
    let onBar = mark(83, "checkbox", "Controller support 378", barBox)
    #expect(AgentTarget.mismatch("Start (taskbar)", act: click(83), in: view([onBar], controls: controls)) == nil)
}

@Test func contradictingKindWordsRefuseOnlyWhenNamesShareNothing() {
    #expect(AgentTarget.mismatch("Download button", act: click(1), in: targetView("Remember me", kind: "checkbox")) != nil)
    #expect(AgentTarget.mismatch("Download link", act: click(1), in: targetView("Email", kind: "field")) != nil)
    #expect(AgentTarget.mismatch("Remember me checkbox", act: click(1), in: targetView("Sign in", kind: "button")) != nil)
    #expect(AgentTarget.mismatch("Dark mode switch", act: click(1), in: targetView("Play", kind: "link")) != nil)
    #expect(AgentTarget.mismatch("Password field", act: click(1), in: targetView("Help", kind: "button")) != nil)
    #expect(AgentTarget.mismatch("Choose plan radio button", act: click(1), in: targetView("View prices", kind: "button")) != nil)
    // Names that fit, matching kinds, synonyms and another alphabet still pass.
    #expect(AgentTarget.mismatch("Download button", act: click(1), in: targetView("Download", kind: "checkbox")) == nil)
    #expect(AgentTarget.mismatch("Remember me checkbox", act: click(1), in: targetView("Remember me", kind: "button")) == nil)
    #expect(AgentTarget.mismatch("Dark mode switch", act: click(1), in: targetView("Dark mode", kind: "switch")) == nil)
    #expect(AgentTarget.mismatch("Settings button", act: click(1), in: targetView("Einstellungen", kind: "checkbox")) == nil)
    #expect(AgentTarget.mismatch("Download button", act: click(1), in: targetView("डाउनलोड", kind: "checkbox")) == nil)
}

@Test func everyActionWithAMarkUsesThatMark() {
    let v = view([mark(1, "button", "Search"), mark(2, "button", "Speakers", box(0.8, 0.9, 0.05, 0.04))])
    let wrong: [AgentDo] = [
        .click(mark: 1, double: true, right: false),
        .hover(mark: 1),
        .slide(mark: 1, percent: 50),
        .fill("x", mark: 1),
        .pick("x", mark: 1),
        .tick(mark: 1, on: true),
        .type("x", mark: 1, enter: false),
        .scroll(down: true, pages: 1, mark: 1),
    ]
    for act in wrong {
        #expect(AgentTarget.mismatch("Speakers", act: act, in: v)?.contains("number 1") == true)
    }
    #expect(AgentTarget.mismatch("Search", act: .hover(mark: 1), in: v) == nil)
    #expect(AgentTarget.mismatch("Speakers", act: .hover(mark: 2), in: v) == nil)
}
