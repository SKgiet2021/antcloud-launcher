import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func control(_ id: Int, _ kind: String, _ name: String, _ box: CGRect, on: Bool? = nil, enabled: Bool = true) -> Control {
    Control(id: id, kind: kind, name: name, box: box, on: on, enabled: enabled)
}

private func list(_ controls: [Control]) -> ControlList {
    ControlList(window: "Settings", all: controls)
}

private struct SilentHelper: Helper {
    func lists() async throws -> HelperLists { throw PilotError.cant("No lists.") }
    func run(_ command: Command) async throws -> String { "Done." }
}

@Test func readsControlListTolerantly() throws {
    let json = """
    {"window":"Settings","screen":{"width":1920,"height":1080},"controls":[
      {"id":1,"kind":"button","name":"Save","x":0.41,"y":0.2,"w":0.05,"h":0.03,"on":true,"enabled":true},
      "broken",
      {"id":2,"kind":"checkbox","name":"","x":0.1,"y":0.1,"w":0.05,"h":0.05},
      {"id":3,"kind":"button","name":"Off screen","x":1.2,"y":0.1,"w":0.1,"h":0.1},
      {"id":4,"kind":"button","name":"Empty","x":0.1,"y":0.1,"w":0,"h":0.1},
      {"id":5,"kind":"text","name":"Hello\\nworld","x":0.1,"y":0.1,"w":0.2,"h":0.1,"enabled":false},
      {"id":6,"x":0.1,"y":0.1,"w":0.2,"h":0.1},
      {"id":7,"kind":"button","name":"Bad","x":"nope","y":0.1,"w":0.2,"h":0.1}
    ],"taskbar":[
      {"id":10,"kind":"button","name":"Speakers: Muted","x":0.85,"y":0.97,"w":0.03,"h":0.04},
      "bad",
      {"id":11,"kind":"button","name":"","x":1.3,"y":0.97,"w":0.03,"h":0.04},
      {"id":12,"kind":"button","name":"Notepad - 1 running window","x":0.2,"y":0.97,"w":0.04,"h":0.04,"enabled":false}
    ]}
    """
    let got = try ControlList.read(Data(json.utf8))
    #expect(got.window == "Settings")
    #expect(got.all.map(\.id) == [1, 2, 5])
    #expect(got.all[0].kind == "button" && got.all[0].name == "Save")
    #expect(abs(got.all[0].middle.x - 0.41) < 1e-9 && abs(got.all[0].middle.y - 0.2) < 1e-9)
    #expect(abs(got.all[0].box.width - 0.05) < 1e-9 && abs(got.all[0].box.height - 0.03) < 1e-9)
    #expect(got.all[0].on == true && got.all[0].enabled)
    #expect(got.all[1].on == nil && got.all[1].enabled && got.all[1].name == "")
    #expect(got.all[2].name == "Hello world" && !got.all[2].enabled && got.all[2].on == nil)
    #expect(got.taskbar.map(\.id) == [10, 12])
    #expect(got.taskbar[0].name == "Speakers: Muted" && abs(got.taskbar[0].middle.x - 0.85) < 1e-9)
    #expect(!got.taskbar[1].enabled)
    let onlyBad = try ControlList.read(Data(#"{"window":"W","controls":[42,{"id":1}]}"#.utf8))
    #expect(onlyBad.all.isEmpty && onlyBad.taskbar.isEmpty)
    let manyBar: [[String: Any]] = (0..<80).map { ["id": $0 + 1, "kind": "button", "name": "T\($0)", "x": 0.5, "y": 0.97, "w": 0.02, "h": 0.04] }
    let capped = try ControlList.read(JSONSerialization.data(withJSONObject: ["window": "W", "controls": [], "taskbar": manyBar]))
    #expect(capped.taskbar.count == 60 && capped.taskbar.last?.id == 60)
    // An old helper sends no taskbar field at all.
    let old = try ControlList.read(Data(#"{"window":"W","controls":[]}"#.utf8))
    #expect(old.taskbar.isEmpty)
}

@Test func readerCutsNamesToOneLineAndEightyAndAtMostThreeHundred() throws {
    let long = String(repeating: "x", count: 200)
    let entries: [[String: Any]] = [
        ["id": 1, "kind": "text", "name": long, "x": 0.1, "y": 0.1, "w": 0.1, "h": 0.1],
        ["id": 2, "kind": "text", "name": "  A\r\nB\u{2028}C  ", "x": 0.2, "y": 0.1, "w": 0.1, "h": 0.1],
    ]
    let got = try ControlList.read(JSONSerialization.data(withJSONObject: ["window": "W", "controls": entries]))
    #expect(got.all[0].name == String(repeating: "x", count: 80))
    #expect(got.all[1].name == "A B C")
    let many: [[String: Any]] = (0..<350).map { ["id": $0 + 1, "kind": "button", "name": "B\($0)", "x": 0.1, "y": 0.1, "w": 0.1, "h": 0.1] }
    let capped = try ControlList.read(JSONSerialization.data(withJSONObject: ["window": "W", "controls": many]))
    #expect(capped.all.count == 300 && capped.all.last?.id == 300)
}

@Test(arguments: ["", "not json", "[]", #"{"window":"W"}"#, #"{"window":"W","controls":"no"}"#])
func unreadableAnswerThrows(_ text: String) {
    #expect(throws: PilotError.self) { try ControlList.read(Data(text.utf8)) }
}

@Test func promptListsUsefulControlsInScreenOrder() {
    let controls = list([
        control(1, "checkbox", "Night light", box(0.4, 0.2, 0.1, 0.06), on: false),
        control(2, "button", "Save", box(0.2, 0.5, 0.1, 0.04), enabled: false),
        control(3, "button", "Say \"hi\"", box(0, 0, 0.1, 0.1), on: true),
        control(4, "text", "", box(0.3, 0.3, 0.2, 0.02)),
        control(5, "button", "", box(0.8, 0.8, 0.02, 0.02)),
        control(6, "listitem", "", box(0.6, 0.6, 0.2, 0.05)),
    ])
    let text = Controls.prompt(controls, size: CGSize(width: 1000, height: 500))
    #expect(text == """
    1001: "checkbox Night light, is off" at 450,115
    1002: "button Save, disabled" at 250,260
    1003: "button Say 'hi', is on" at 50,25
    1005: "button" at 810,405
    """)
}

@Test func promptPrefersButtonsOverListAndTreeItems() {
    let controls = list([
        control(1, "listitem", "One", box(0.1, 0.1, 0.1, 0.03)),
        control(2, "button", "Two", box(0.1, 0.2, 0.1, 0.03)),
        control(3, "treeitem", "Three", box(0.1, 0.3, 0.1, 0.03)),
        control(4, "button", "Four", box(0.1, 0.4, 0.1, 0.03)),
    ])
    let size = CGSize(width: 1000, height: 1000)
    let two = Controls.prompt(controls, size: size, most: 2)
    #expect(two.split(separator: "\n").map { String($0.prefix(4)) } == ["1002", "1004"])
    let three = Controls.prompt(controls, size: size, most: 3)
    #expect(three.split(separator: "\n").map { String($0.prefix(4)) } == ["1001", "1002", "1004"])
    let all = Controls.prompt(controls, size: size, most: 4)
    #expect(all.split(separator: "\n").map { String($0.prefix(4)) } == ["1001", "1002", "1003", "1004"])
}

@Test func underPicksTheSmallestEnabledControl() {
    let big = control(1, "button", "Row", box(0.1, 0.1, 0.5, 0.2))
    let small = control(2, "checkbox", "Night light", box(0.2, 0.15, 0.05, 0.05))
    let disabled = control(3, "button", "Disabled", box(0.21, 0.16, 0.02, 0.02), enabled: false)
    let controls = list([big, small, disabled])
    #expect(Controls.under(CGPoint(x: 0.22, y: 0.17), in: controls) == small)
    #expect(Controls.under(CGPoint(x: 0.5, y: 0.2), in: controls) == big)
    #expect(Controls.under(CGPoint(x: 0.9, y: 0.9), in: controls) == nil)
    #expect(Controls.under(CGPoint(x: 0.22, y: 0.17), in: list([disabled])) == nil)
}

@Test func nearestInsideAControlUsesItsName() {
    let size = CGSize(width: 1000, height: 500)
    let toggle = control(1, "checkbox", "Night light", box(0.3, 0.3, 0.1, 0.05), on: false)
    let controls = list([toggle])
    let spot = CGPoint(x: 0.35, y: 0.32)
    #expect(Controls.nearest(spot, named: nil, in: controls, reach: 0.05, size: size) == toggle)
    #expect(Controls.nearest(spot, named: "the Night-light switch", in: controls, reach: 0.05, size: size) == toggle)
    #expect(Controls.nearest(spot, named: "HDR", in: controls, reach: 0.05, size: size) == nil)
}

@Test func nearestMatchesANameSplitAcrossWordsAndNeverTheNeighbour() {
    let size = CGSize(width: 1000, height: 500)
    let wrong = control(1, "checkbox", "Nina week 37", box(0.6, 0.5, 0.02, 0.03), on: false)
    let right = control(2, "checkbox", "Nina week 36", box(0.68, 0.5, 0.02, 0.03), on: false)
    let controls = list([wrong, right])
    #expect(Controls.nearest(CGPoint(x: 0.675, y: 0.515), named: "the box of Nina for week 36", in: controls, reach: 0.05, size: size) == right)
    #expect(Controls.nearest(CGPoint(x: 0.61, y: 0.515), named: "the box of Nina for week 36", in: controls, reach: 0.05, size: size) == nil)
}

@Test func nearestFindsOneNamedControlWithinPixelReach() {
    let size = CGSize(width: 1000, height: 500)
    let save = control(1, "button", "Save", box(0.4, 0.4, 0.1, 0.1))
    let controls = list([save])
    // Box is x 400...500, y 200...250 in pixels; reach 0.02 is 10 pixels of height.
    #expect(Controls.nearest(CGPoint(x: 0.391, y: 0.45), named: " the SAVE button ", in: controls, reach: 0.02, size: size) == save)
    #expect(Controls.nearest(CGPoint(x: 0.375, y: 0.45), named: "save", in: controls, reach: 0.02, size: size) == nil)
    #expect(Controls.nearest(CGPoint(x: 0.45, y: 0.51), named: "save", in: controls, reach: 0.02, size: size) == save)
    #expect(Controls.nearest(CGPoint(x: 0.45, y: 0.53), named: "save", in: controls, reach: 0.02, size: size) == nil)
    let off = list([control(2, "button", "Save", box(0.4, 0.4, 0.1, 0.1), enabled: false)])
    #expect(Controls.nearest(CGPoint(x: 0.391, y: 0.45), named: "save", in: off, reach: 0.02, size: size) == nil)
    let one = control(3, "button", "Save", box(0.4, 0.4, 0.05, 0.1))
    let two = control(4, "button", "Save", box(0.55, 0.4, 0.05, 0.1))
    #expect(Controls.nearest(CGPoint(x: 0.5, y: 0.45), named: "save", in: list([one, two]), reach: 0.2, size: size) == nil)
}

@Test func nearestFallsBackToASingleSmallControlNearby() {
    let size = CGSize(width: 1000, height: 500)
    let small = control(1, "button", "", box(0.5, 0.5, 0.03, 0.03))
    let controls = list([small])
    // Box is x 500...530, y 250...265 in pixels; point is 10 pixels to the left.
    #expect(Controls.nearest(CGPoint(x: 0.49, y: 0.52), named: nil, in: controls, reach: 0.12, size: size) == small)
    #expect(Controls.nearest(CGPoint(x: 0.49, y: 0.52), named: "", in: controls, reach: 0.06, size: size) == small)
    #expect(Controls.nearest(CGPoint(x: 0.489, y: 0.52), named: nil, in: controls, reach: 0.06, size: size) == nil)
    let second = control(2, "button", "", box(0.54, 0.5, 0.03, 0.03))
    #expect(Controls.nearest(CGPoint(x: 0.535, y: 0.52), named: nil, in: list([small, second]), reach: 0.12, size: size) == nil)
    let cover = control(3, "text", "Label", box(0.45, 0.45, 0.1, 0.1), enabled: false)
    #expect(Controls.nearest(CGPoint(x: 0.49, y: 0.52), named: nil, in: list([small, cover]), reach: 0.12, size: size) == nil)
    let big = control(4, "button", "", box(0.5, 0.5, 0.1, 0.03))
    #expect(Controls.nearest(CGPoint(x: 0.49, y: 0.52), named: nil, in: list([big]), reach: 0.12, size: size) == nil)
}

@Test func rowFindsTheToggleInTheSameRowOrNamed() {
    let label = control(1, "text", "Night light", box(0.1, 0.2, 0.2, 0.03))
    let toggle = control(2, "checkbox", "", box(0.7, 0.2, 0.05, 0.03), on: false)
    let other = control(3, "checkbox", "HDR", box(0.7, 0.3, 0.05, 0.03), on: true)
    #expect(Controls.row(for: "Night light", in: list([label, toggle, other])) == toggle)
    #expect(Controls.row(for: "night-light", in: list([label, toggle])) == toggle)
    #expect(Controls.row(for: "Night light", in: list([label, toggle, other, control(4, "checkbox", "Also", box(0.8, 0.2, 0.05, 0.03))])) == nil)
    let mute = control(5, "button", "Mute", box(0.7, 0.4, 0.05, 0.05), on: true)
    #expect(Controls.row(for: "Mute", in: list([mute])) == mute)
    #expect(Controls.row(for: "Mute", in: list([control(6, "button", "Mute", box(0.7, 0.4, 0.05, 0.05))])) == nil)
    let volume = control(7, "slider", "Volume", box(0.7, 0.5, 0.2, 0.03))
    #expect(Controls.row(for: "Volume", in: list([volume])) == volume)
    #expect(Controls.row(for: "", in: list([label, toggle])) == nil)
}

@Test func sameAndFindFollowAControlAcrossLists() {
    let before = control(1, "checkbox", "Night light", box(0.4, 0.2, 0.05, 0.03), on: false)
    let moved = control(9, "checkbox", "Night light", box(0.402, 0.202, 0.05, 0.03), on: true)
    let far = control(10, "checkbox", "Night light", box(0.41, 0.2, 0.05, 0.03), on: false)
    let otherKind = control(11, "button", "Night light", box(0.4, 0.2, 0.05, 0.03))
    #expect(Controls.same(before, moved))
    #expect(!Controls.same(before, far))
    #expect(!Controls.same(before, otherKind))
    #expect(Controls.find(before, in: ControlList(window: "W", all: [control(2, "button", "Other", box(0.1, 0.1, 0.1, 0.03)), moved])) == moved)
    #expect(Controls.find(before, in: ControlList(window: "W", all: [moved, control(12, "checkbox", "Night light", box(0.4, 0.2, 0.05, 0.03))])) == nil)
    #expect(Controls.find(before, in: ControlList(window: "W", all: [control(2, "button", "Other", box(0.1, 0.1, 0.1, 0.03))])) == nil)
}

@Test func outcomeSaysWhatAClickDid() {
    let wasOff = control(1, "checkbox", "Night light", box(0.4, 0.2, 0.05, 0.03), on: false)
    let wasOn = control(1, "checkbox", "Night light", box(0.4, 0.2, 0.05, 0.03), on: true)
    let nowOn = list([control(7, "checkbox", "Night light", box(0.4, 0.2, 0.05, 0.03), on: true)])
    let nowOff = list([control(7, "checkbox", "Night light", box(0.4, 0.2, 0.05, 0.03), on: false)])
    let gone = list([control(7, "button", "Other", box(0.1, 0.1, 0.1, 0.05))])
    let button = control(2, "button", "Save", box(0.1, 0.1, 0.05, 0.03))
    #expect(Controls.outcome(before: wasOff, after: nowOn) == "is now on")
    #expect(Controls.outcome(before: wasOn, after: nowOff) == "is now off")
    #expect(Controls.outcome(before: wasOff, after: nowOff) == "is still off")
    #expect(Controls.outcome(before: wasOn, after: nowOn) == "is still on")
    #expect(Controls.outcome(before: wasOff, after: gone) == "is gone")
    #expect(Controls.outcome(before: button, after: list([button])) == nil)
}

@Test func helperDefaultsToNoControls() async throws {
    #expect(try await SilentHelper().controls() == nil)
}

@Test func aControlIsPickedByItsNumberLikeAText() throws {
    var sight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [Word(id: 1, text: "Night light", box: CGRect(x: 100, y: 100, width: 80, height: 20))], thumb: [])
    sight.controls = list([control(3, "button", "Night light", box(0.8, 0.2, 0.04, 0.04), on: false), control(4, "button", "Settings", box(0.1, 0.9, 0.02, 0.04))])
    let step = try Step.read(#"{"do":"click","text":1003}"#, sight: sight)
    guard case .click(let p, .left, 1, "Night light") = step.move else { Issue.record("not that click"); return }
    #expect(abs(p.x - 0.82) < 1e-9 && abs(p.y - 0.22) < 1e-9 && step.target == nil)
    // An icon has no words on the picture, only its name from the PC.
    let later = Later(["do": "click", "on": "Settings", "say": "Open"])
    #expect(later?.step(on: sight) != nil)
    sight.controls = nil
    #expect(later?.step(on: sight) == nil)
    #expect(throws: (any Error).self) { try Step.read(#"{"do":"click","text":1003}"#, sight: sight) }
}

@Test func aCaptionBesideTheNamedButtonMeansTheButton() {
    let size = CGSize(width: 1280, height: 720)
    let folder = control(1, "button", "New folder", box(0.45, 0.30, 0.03, 0.06))
    let all = list([folder, control(2, "button", "Rename", box(0.40, 0.33, 0.03, 0.02))])
    let caption = CGPoint(x: 0.465, y: 0.375)
    #expect(Controls.meant(by: "New", at: caption, saying: "Create the new folder", in: all, size: size) == folder)
    // Not named in full, too far away, or a button itself: the text stays the target.
    #expect(Controls.meant(by: "New", at: caption, saying: "Click New", in: all, size: size) == nil)
    #expect(Controls.meant(by: "New", at: CGPoint(x: 0.465, y: 0.6), saying: "Create the new folder", in: all, size: size) == nil)
    let own = list(all.all + [control(3, "button", "New", box(0.45, 0.365, 0.03, 0.02))])
    #expect(Controls.meant(by: "New", at: caption, saying: "Create the new folder", in: own, size: size) == nil)
    let twice = list(all.all + [control(4, "button", "New folder", box(0.47, 0.39, 0.03, 0.03))])
    #expect(Controls.meant(by: "New", at: caption, saying: "Create the new folder", in: twice, size: size) == nil)
}

@Test func whatMovesByItselfIsLeftOutOfAChange() {
    var a = [UInt8](repeating: 10, count: 64 * 36), b = a, c = a
    for i in 100..<120 { b[i] = 90 }
    for i in 101..<121 { c[i] = 90 }
    let moving = Eyes.places(a, b)
    #expect(Eyes.change(a, c) > 0.002 && Eyes.change(a, c, outside: moving) == 0)
    c[1500] = 90; a[1500] = 10
    #expect(Eyes.change(a, c, outside: moving) > 0)
}

/// Numbers from the real PC: Edge's close button, 46 by 40 pixels in the corner of a 1920 by 1080 screen, and Notepad's File menu.
@Test func theHelperSendsTheMiddleOfAControlAndItsOwnNamesForKinds() throws {
    let json = """
    {"window":"W","controls":[
      {"id":1,"kind":"button","name":"Close","x":0.988,"y":0.0185,"w":0.024,"h":0.037},
      {"id":2,"kind":"menu item","name":"File","x":0.0792,"y":0.2731,"w":0.0182,"h":0.0176},
      {"id":3,"kind":"tab","name":"T","x":0.5,"y":0.5,"w":0.1,"h":0.03},
      {"id":4,"kind":"link","name":"L","x":0.5,"y":0.6,"w":0.1,"h":0.03},
      {"id":5,"kind":"combo box","name":"C","x":0.5,"y":0.7,"w":0.1,"h":0.03},
      {"id":6,"kind":"split button","name":"S","x":0.5,"y":0.8,"w":0.1,"h":0.03},
      {"id":7,"kind":"list item","name":"I","x":0.5,"y":0.9,"w":0.1,"h":0.03}
    ]}
    """
    let got = try ControlList.read(Data(json.utf8)).all
    #expect(abs(got[0].middle.x - 0.988) < 1e-9 && abs(got[0].middle.y - 0.0185) < 1e-9)
    #expect(abs(got[0].box.minY) < 1e-9 && abs(got[0].box.maxX - 1) < 1e-9)
    #expect(abs(got[1].middle.y * 1080 - 294.948) < 0.01)
    #expect(got.map(\.kind) == ["button", "menuitem", "tabitem", "hyperlink", "combobox", "splitbutton", "listitem"])
    #expect(got.dropLast().allSatisfy { Controls.smallKinds.contains($0.kind) } && Controls.listKinds.contains(got[6].kind))
}
