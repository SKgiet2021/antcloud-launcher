import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let steadySize = CGSize(width: 1000, height: 500)

private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

/// A word given in shares of the picture, changed to the pixels of a sight.
private func w(_ id: Int, _ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Word {
    Word(id: id, text: text, box: CGRect(x: x * steadySize.width, y: y * steadySize.height,
                                          width: width * steadySize.width, height: height * steadySize.height))
}

private func c(_ id: Int, _ kind: String, _ name: String, _ box: CGRect, on: Bool? = nil, enabled: Bool = true) -> Control {
    Control(id: id, kind: kind, name: name, box: box, on: on, enabled: enabled)
}

private func seen(_ words: [Word] = [], _ controls: [Control]? = nil, window: String = "App") -> Sight {
    var s = Sight(jpeg: Data(), size: steadySize, words: words, thumb: [UInt8](repeating: 128, count: 64 * 36))
    if let controls { s.controls = ControlList(window: window, all: controls) }
    return s
}

private func built(_ s: Sight) -> [AgentMark] {
    AgentEyes.marks(for: s, controls: s.controls)
}

private func viewOf(_ s: Sight, _ marks: [AgentMark], window: String? = nil) -> AgentView {
    AgentView(jpeg: Data(), marks: marks, window: window ?? s.controls?.window, sight: s)
}

private func viewWith(_ marks: [AgentMark], controls: [Control]? = nil, words: [Word] = [], window: String? = nil) -> AgentView {
    var s = Sight(jpeg: Data(), size: steadySize, words: words, thumb: [UInt8](repeating: 128, count: 64 * 36))
    if let controls { s.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(), marks: marks, window: window, sight: s)
}

private func m(_ number: Int, _ kind: String, _ name: String, _ box: CGRect, on: Bool? = nil) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box, on: on)
}

private struct NoPC: PC {
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {}
    func hover(_ point: CGPoint) async throws {}
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private func missingSay(_ old: AgentMark, _ view: AgentView) async -> String {
    let hand = AgentHand(pc: NoPC(), helper: nil, on: { _ in }, approve: { _, _ in false })
    return await hand.missing(old, in: view).say
}

struct SteadyNumbersTests {
    @Test func runBoxLabelNamesTheFieldAndControlsKeepTheirNumbers() throws {
        let fieldBox = r(0.30, 0.30, 0.50, 0.07)
        let buttonBox = r(0.82, 0.42, 0.10, 0.07)
        let controls = [c(1, "edit", "", fieldBox), c(2, "button", "Open", buttonBox)]
        let labelBox = r(0.22, 0.315, 0.07, 0.04)

        let first = seen([w(1, "resource", 0.30, 0.16, 0.12, 0.04), w(2, "Qpen:", 0.22, 0.315, 0.07, 0.04)], controls)
        let firstMarks = built(first)
        #expect(firstMarks.prefix(2).map(\.kind) == ["field", "button"])
        #expect(firstMarks.prefix(2).map(\.name) == ["Qpen:", "Open"])
        #expect(firstMarks.map(\.number) == [1, 2, 3])
        #expect(!firstMarks.contains { $0.kind == "text" && $0.name == "Qpen:" })
        let field = try #require(firstMarks.first { $0.kind == "field" })
        #expect(field.number == 1)

        // The label reads differently and an extra word appears above the field.
        let second = seen([w(1, "extra", 0.10, 0.20, 0.08, 0.04), w(2, "resource", 0.30, 0.16, 0.12, 0.04),
                           w(3, "Open:", 0.22, 0.315, 0.07, 0.04)], controls)
        let secondMarks = built(second)
        #expect(secondMarks.prefix(2).map(\.kind) == ["field", "button"])
        #expect(secondMarks.prefix(2).map(\.name) == ["Open:", "Open"])
        #expect(secondMarks.first { $0.kind == "field" }?.number == 1)
        #expect(secondMarks.first { $0.kind == "button" }?.number == 2)
        #expect(!secondMarks.contains { $0.kind == "text" && $0.name == "Open:" })
        let secondView = viewOf(second, secondMarks)
        let found = try #require(AgentHand.sameMark(field, in: secondView))
        #expect(found.number == 1 && found.kind == "field" && found.name == "Open:")
        let labelMark = m(18, "text", "Qpen:", labelBox)
        let fromLabel = try #require(AgentHand.sameMark(labelMark, in: secondView))
        #expect(fromLabel.number == 1 && fromLabel.kind == "field" && fromLabel.name == "Open:")

        // "Opën" without the colon is the same label.
        let third = seen([w(1, "resource", 0.30, 0.16, 0.12, 0.04), w(2, "Opën", 0.22, 0.315, 0.07, 0.04)], controls)
        let thirdMarks = built(third)
        let thirdView = viewOf(third, thirdMarks)
        let thirdField = try #require(thirdMarks.first { $0.kind == "field" })
        #expect(thirdField.name == "Opën" && thirdField.number == 1)
        let again = try #require(AgentHand.sameMark(field, in: thirdView))
        #expect(again.number == 1 && again.name == "Opën")
        let labelAgain = try #require(AgentHand.sameMark(labelMark, in: thirdView))
        #expect(labelAgain.kind == "field" && labelAgain.number == 1)
    }

    @Test func explorerDeleteTextIsNotASeparateMarkAndMapsToTheButton() throws {
        let buttonBox = r(0.30, 0.20, 0.06, 0.05)
        let textBox = r(0.248, 0.20, 0.10, 0.055)
        let s = seen([w(1, "X Delete -", 0.248, 0.20, 0.10, 0.055)], [c(1, "button", "Delete", buttonBox)])
        let all = built(s)
        #expect(all.count == 1)
        #expect(all[0].number == 1 && all[0].kind == "button" && all[0].name == "Delete")
        #expect(!all.contains { $0.kind == "text" && $0.name.contains("Delete") })
        let v = viewOf(s, all)
        let hit = try #require(AgentHand.sameMark(m(18, "text", "X Delete -", textBox), in: v))
        #expect(hit.number == 1 && hit.kind == "button" && hit.name == "Delete")

        // Words with the same name far from the button stay a text mark.
        let away = seen([w(1, "Delete", 0.10, 0.60, 0.06, 0.04)], [c(1, "button", "Delete", buttonBox)])
        #expect(built(away).contains { $0.kind == "text" && $0.name == "Delete" })
        // Different words on the button stay a text mark.
        let other = seen([w(1, "Keep", 0.248, 0.20, 0.10, 0.055)], [c(1, "button", "Delete", buttonBox)])
        #expect(built(other).contains { $0.kind == "text" && $0.name == "Keep" })
    }

    @Test func windowBehindComesAfterFrontControls() throws {
        let fieldBox = r(0.30, 0.30, 0.50, 0.07)
        let buttonBox = r(0.82, 0.42, 0.10, 0.07)
        let controls = [c(1, "edit", "", fieldBox), c(2, "button", "Open", buttonBox)]
        func bg(_ id: Int, _ text: String, _ row: Int) -> Word {
            w(id, text, 0.02, 0.03 + CGFloat(row) * 0.025, 0.16, 0.02)
        }
        let beforeWords = [bg(1, "PowerShell", 0), bg(2, "PS C:\\Users\\Vega>", 1), bg(3, "Windows PowerShell", 2),
                           bg(4, "Get-ChildItem", 3), bg(5, "Directory: C:\\Users\\Vega", 4), bg(6, "Mode", 5),
                           bg(7, "LastWriteTime", 6), bg(8, "Length", 7), bg(9, "Name", 8), bg(10, "d----", 9),
                           bg(11, "Desktop", 10), bg(12, "Documents", 11),
                           w(13, "Qpen:", 0.22, 0.315, 0.07, 0.04), w(14, "Type a program name", 0.35, 0.05, 0.25, 0.03)]
        let afterWords = [bg(1, "PowerShe1l", 0), bg(2, "PS", 1), bg(3, "C:\\Users\\Vega>", 1),
                          bg(4, "Windows", 2), bg(5, "PowerShe11", 2), bg(6, "Get-ChildItem", 3),
                          bg(7, "Directory:", 4), bg(8, "C:\\Users\\Vega", 4), bg(9, "Mode", 5),
                          bg(10, "LastWriteTime", 6), bg(11, "Length", 7), bg(12, "Name", 8),
                          bg(13, "d----", 9), bg(14, "Desktop", 10), bg(15, "Documents", 11), bg(16, "Extra", 12),
                          w(17, "Opën", 0.22, 0.315, 0.07, 0.04)]

        let before = seen(beforeWords, controls)
        let beforeMarks = built(before)
        let after = seen(afterWords, controls)
        let afterMarks = built(after)
        #expect(beforeMarks.count >= 12 && afterMarks.count >= 12)
        #expect(beforeMarks.prefix(2).map(\.kind) == ["field", "button"])
        #expect(beforeMarks.prefix(2).map(\.name) == ["Qpen:", "Open"])
        #expect(afterMarks.prefix(2).map(\.kind) == ["field", "button"])
        #expect(afterMarks.prefix(2).map(\.name) == ["Opën", "Open"])
        #expect(beforeMarks.dropFirst(2).allSatisfy { $0.kind == "text" })
        #expect(afterMarks.dropFirst(2).allSatisfy { $0.kind == "text" })

        let afterView = viewOf(after, afterMarks)
        let oldField = try #require(beforeMarks.first { $0.kind == "field" })
        let oldButton = try #require(beforeMarks.first { $0.kind == "button" })
        let newField = try #require(AgentHand.sameMark(oldField, in: afterView))
        let newButton = try #require(AgentHand.sameMark(oldButton, in: afterView))
        #expect(newField.number == oldField.number && newField.kind == "field")
        #expect(newButton.number == oldButton.number && newButton.name == "Open")
    }

    @Test func fileRowsMatchAcrossIconReadingAndExplainAMovedRow() async throws {
        let rowBox = r(0.05, 0.40, 0.08, 0.03)
        let old = m(31, "text", "• Vega", rowBox)
        let newSeen = seen([w(1, "E Vega", 0.052, 0.40, 0.08, 0.03)])
        let newView = viewOf(newSeen, built(newSeen))
        let hit = try #require(AgentHand.sameMark(old, in: newView))
        #expect(hit.name == "E Vega" && hit.kind == "text")

        let vegasSeen = seen([w(1, "Vegas", 0.05, 0.40, 0.08, 0.03)])
        let vegasView = viewOf(vegasSeen, built(vegasSeen))
        #expect(AgentHand.sameMark(m(31, "text", "• Vega", rowBox), in: vegasView) == nil)

        let dateBox = r(0.05, 0.40, 0.14, 0.03)
        let movedBox = r(0.05, 0.34, 0.10, 0.03)
        let shared = m(57, "text", "ChromeSetup", rowBox)
        let shifted = viewWith([m(55, "text", "ChromeSetup", movedBox), m(57, "text", "12/25/2026 8:39 AM", dateBox)])
        #expect(AgentHand.sameMark(shared, in: shifted) == nil)
        let movedSay = await missingSay(shared, shifted)
        #expect(movedSay == "Number 57 moved: ChromeSetup is now 55.")

        let gone = viewWith([m(57, "text", "12/25/2026 8:39 AM", dateBox)])
        let sayThere = await missingSay(shared, gone)
        #expect(sayThere.contains("I can't find number 57 again.") && sayThere.contains("12/25/2026 8:39 AM"))

        let twice = viewWith([m(54, "text", "ChromeSetup", r(0.05, 0.33, 0.10, 0.03)),
                              m(55, "text", "ChromeSetup", movedBox), m(57, "text", "12/25/2026 8:39 AM", dateBox)])
        let twiceSay = await missingSay(shared, twice)
        #expect(!twiceSay.contains("moved"))
    }

    @Test func readingDifferencesAreAllowedOnlyForOCRTextsAndNeverForDigits() {
        let box = r(0.2, 0.2, 0.12, 0.04)
        func ok(_ a: String, _ b: String) -> Bool {
            AgentHand.sameMark(m(1, "text", a, box), in: viewWith([m(2, "text", b, box)])) != nil
        }
        #expect(ok("Qpen:", "Open:"))
        #expect(ok("Open:", "Opën"))
        #expect(ok("PowerShell", "PowerShe1l"))
        #expect(ok("PowerShell", "PowerShe11"))
        #expect(ok("• Vega", "E Vega"))
        #expect(ok("• Vega", "Vega"))
        #expect(ok("Settings", "Settngs"))
        #expect(ok("Settings", "Sattungs"))
        #expect(ok("Delete", "Delate"))
        #expect(!ok("Delete", "Dalate"))
        #expect(!ok("Vega", "Vegas"))
        #expect(!ok("Save", "Don't save"))
        #expect(!ok("Buy", "Buy now"))
        #expect(!ok("Yes", "No"))
        #expect(!ok("file1", "file2"))
        // One letter or two apart, and the opposite.
        #expect(!ok("Subscribe", "Unsubscribe"))
        #expect(!ok("Installed", "Uninstalled"))
        #expect(!ok("Increase", "Decrease"))
        #expect(!ok("Bluetooth on", "Bluetooth off"))
        #expect(!ok("Volume up", "Volume on"))
        #expect(ok("Bluetooth on", "Bluetoolh on"))
        #expect(!ok("12/25/2026 8:39 AM", "12/25/2026 8:38 AM"))
        #expect(!ok("12/25/2026", "12/25/2027"))
        #expect(!ok("1,204 views", "1,205 views"))
        #expect(!ok("50%", "51%"))
        #expect(ok("12/25/2026 8:39 AM", "12/25/2026 8:39 AM"))
    }

    @Test func oldTextMapsToControlOrFieldOnlyWhenItIsTheSameThing() throws {
        let buttonBox = r(0.30, 0.20, 0.08, 0.05)
        let textBox = r(0.20, 0.20, 0.08, 0.05)
        let old = m(18, "text", "Delete", textBox)
        let fresh = m(1, "button", "Delete", buttonBox)
        let v = viewWith([fresh], controls: [c(1, "button", "Delete", buttonBox)])
        let hit = try #require(AgentHand.sameMark(old, in: v))
        #expect(hit.number == 1 && hit.kind == "button" && hit.name == "Delete")
        #expect(AgentHand.clear(hit.middle, for: hit, in: v))
        // Even without a control list, a button mark beside the old text is the target.
        let bare = viewWith([fresh])
        let bareHit = try #require(AgentHand.sameMark(old, in: bare))
        #expect(bareHit.number == 1 && bareHit.kind == "button")

        // A different real name under the point is never the same thing.
        let renameV = viewWith([m(1, "button", "Rename", buttonBox)], controls: [c(1, "button", "Rename", buttonBox)])
        #expect(AgentHand.sameMark(m(1, "button", "Delete", buttonBox), in: renameV) == nil)
        #expect(AgentHand.sameMark(old, in: renameV) == nil)

        // Two controls beside the old text fit as well: refuse.
        let belowBox = r(0.20, 0.255, 0.08, 0.05)
        let twoV = viewWith([m(1, "button", "Delete", buttonBox), m(2, "button", "Delete", belowBox)],
                            controls: [c(1, "button", "Delete", buttonBox), c(2, "button", "Delete", belowBox)])
        #expect(AgentHand.sameMark(old, in: twoV) == nil)

        // A disabled control is not a target.
        let offV = viewWith([], controls: [c(1, "button", "Delete", buttonBox, enabled: false)])
        #expect(AgentHand.sameMark(old, in: offV) == nil)

        // An old text label points at its field now.
        let fieldBox = r(0.30, 0.30, 0.50, 0.07)
        let labelBox = r(0.22, 0.315, 0.07, 0.04)
        let oldLabel = m(18, "text", "Open:", labelBox)
        let fieldView = viewWith([m(4, "field", "Open:", fieldBox)], controls: [c(1, "edit", "", fieldBox)])
        let mapped = try #require(AgentHand.sameMark(oldLabel, in: fieldView))
        #expect(mapped.number == 4 && mapped.kind == "field")
        let otherField = viewWith([m(4, "field", "Open:", fieldBox)], controls: [c(1, "edit", "Cancel", fieldBox)])
        #expect(AgentHand.sameMark(oldLabel, in: otherField) == nil)
    }

    @Test func fieldNamedByItsLabelFollowsSmallReadingChanges() throws {
        let fieldBox = r(0.30, 0.30, 0.50, 0.07)
        let controls = [c(1, "edit", "", fieldBox)]
        let old = m(1, "field", "Qpen:", fieldBox)
        let next = m(1, "field", "Opën", fieldBox)
        let v = viewWith([next], controls: controls)
        let hit = try #require(AgentHand.sameMark(old, in: v))
        #expect(hit.number == 1 && hit.kind == "field" && hit.name == "Opën")
        let unnamed = viewWith([m(1, "field", "", fieldBox)], controls: controls)
        #expect(AgentHand.sameMark(old, in: unnamed)?.number == 1)
        let named = viewWith([m(1, "field", "Rename", fieldBox)], controls: [c(1, "edit", "Rename", fieldBox)])
        #expect(AgentHand.sameMark(old, in: named) == nil)
    }

    @Test func safetyKeepsRefusingChangedStatePasswordAndRows() {
        let box = r(0.2, 0.2, 0.12, 0.04)
        let off = m(3, "switch", "Mute", box, on: false)
        let onView = viewWith([m(3, "switch", "Mute", box, on: true)], controls: [c(1, "button", "Mute", box, on: true)])
        #expect(AgentHand.sameMark(off, in: onView) == nil)

        let passBox = r(0.2, 0.2, 0.3, 0.06)
        let passView = viewWith([m(1, "field", "Password", passBox)], controls: [c(1, "edit", "Password", passBox)])
        #expect(AgentHand.sameMark(m(5, "field", "Search", passBox), in: passView) == nil)
        let passMark = m(1, "field", "Password", passBox)
        if let found = AgentHand.sameMark(passMark, in: passView) {
            #expect(AgentHand.passwordRefusal(in: passView, mark: found) != nil)
        } else {
            Issue.record("the password field itself was not found")
        }

        let row = r(0.05, 0.40, 0.12, 0.03)
        let rowControl = r(0.04, 0.395, 0.3, 0.04)
        let rowView = viewWith([m(31, "text", "Notes", row)], controls: [c(1, "listitem", "Notes", rowControl)])
        #expect(AgentHand.sameMark(m(31, "text", "ChromeSetup", row), in: rowView) == nil)
        let badRow = viewWith([m(31, "text", "Notes", row)], controls: [c(1, "listitem", "Other", rowControl)])
        #expect(!AgentHand.clear(CGPoint(x: row.midX, y: row.midY), for: m(31, "text", "Notes", row), in: badRow))

        // A button inside a row keeps working: the row's name says nothing about it.
        let play = r(0.06, 0.40, 0.02, 0.03)
        let song = viewWith([m(31, "list", "Song", rowControl), m(32, "button", "Play", play)],
                            controls: [c(1, "listitem", "Song", rowControl), c(2, "button", "Play", play)])
        #expect(AgentHand.sameMark(m(30, "button", "Play", play), in: song)?.number == 32)

        // Of two "Open" buttons one is gone: the one left may be the other file's.
        let twins = viewWith([m(1, "button", "Open (next to Report)", r(0.5, 0.40, 0.05, 0.03)),
                              m(2, "button", "Open (next to Notes)", r(0.5, 0.45, 0.05, 0.03))])
        let alone = viewWith([m(1, "button", "Open", r(0.5, 0.45, 0.05, 0.03))])
        #expect(AgentHand.sameMark(twins.marks[0], in: alone, from: twins) == nil)

        // Two marks nearby that both fit: refuse.
        let b1 = r(0.2, 0.2, 0.1, 0.04)
        let b2 = r(0.205, 0.2, 0.1, 0.04)
        let twoText = viewWith([m(2, "text", "Vega", b1), m(3, "text", "Vega", b2)])
        #expect(AgentHand.sameMark(m(1, "text", "Vega", b1), in: twoText) == nil)
        let twoRead = viewWith([m(2, "text", "PowerShe1l", b1), m(3, "text", "PowerShell", b2)])
        #expect(AgentHand.sameMark(m(1, "text", "PowerShell", b1), in: twoRead) == nil)
    }

    @Test func controlsAreNumberedFirstAndFewControlsNeverDropTexts() throws {
        // No controls: the texts are all she has, up to 90 marks.
        let manyWords = (0..<120).map { i in
            w(i + 1, "Word \(i)", 0.02 + CGFloat(i % 10) * 0.09, 0.04 + CGFloat(i / 10) * 0.07, 0.08, 0.03)
        }
        let gameMarks = built(seen(manyWords))
        #expect(gameMarks.count == 90)
        #expect(gameMarks.map(\.number) == Array(1...90))

        // Few controls: the controls come first, then texts up to 90 marks.
        let controls = [c(1, "button", "One", r(0.02, 0.02, 0.05, 0.03)),
                        c(2, "button", "Two", r(0.10, 0.02, 0.05, 0.03))]
        let words = (0..<90).map { i in
            w(i + 1, "Item \(i)", 0.02 + CGFloat(i % 10) * 0.09, 0.20 + CGFloat(i / 10) * 0.05, 0.08, 0.025)
        }
        let fewMarks = built(seen(words, controls))
        #expect(fewMarks.count == 90)
        #expect(fewMarks.prefix(2).map(\.name) == ["One", "Two"])
        #expect(fewMarks.dropFirst(2).allSatisfy { $0.kind == "text" })

        // Many controls: at most 90 marks, the controls first, whatever the texts behind read.
        var eight: [Control] = []
        for i in 1...8 {
            let col = CGFloat((i - 1) % 4)
            let row = CGFloat((i - 1) / 4)
            let x = 0.02 + col * 0.12
            let y = 0.60 + row * 0.08
            eight.append(c(i, "button", "B\(i)", r(x, y, 0.10, 0.04)))
        }
        var head: [Word] = []
        var back: [Word] = []
        for i in 0..<20 {
            let x = 0.02 + CGFloat(i % 5) * 0.18
            let y = 0.02 + CGFloat(i / 5) * 0.05
            head.append(w(i + 1, "Head \(i)", x, y, 0.15, 0.025))
        }
        for i in 0..<80 {
            let x = 0.02 + CGFloat(i % 8) * 0.12
            let y = 0.10 + CGFloat(i / 8) * 0.04
            back.append(w(100 + i, "Back \(i)", x, y, 0.10, 0.02))
        }
        let many = seen(head + back, eight)
        let manyMarks = built(many)
        let names = (1...8).map { "B\($0)" }
        #expect(manyMarks.count == 90)
        #expect(manyMarks.prefix(8).map(\.name) == names)
        #expect(manyMarks.prefix(8).allSatisfy { $0.kind == "button" })

        var extra: [Word] = []
        for i in 0..<10 {
            extra.append(w(500 + i, "New \(i)", 0.02 + CGFloat(i) * 0.09, 0.005, 0.08, 0.015))
        }
        let later = seen(head + extra + back, eight)
        let laterMarks = built(later)
        #expect(laterMarks.prefix(8).map(\.name) == names)
        let laterView = viewOf(later, laterMarks)
        let firstControl = try #require(manyMarks.first)
        let found = try #require(AgentHand.sameMark(firstControl, in: laterView))
        #expect(found.number == 1 && found.name == firstControl.name)
    }
}
