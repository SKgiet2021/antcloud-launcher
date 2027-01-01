import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let rowScreen = CGSize(width: 1280, height: 720)

private func pr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func norm(_ b: CGRect) -> CGRect {
    CGRect(x: b.minX / rowScreen.width, y: b.minY / rowScreen.height,
           width: b.width / rowScreen.width, height: b.height / rowScreen.height)
}

private func c(_ id: Int, _ kind: String, _ name: String, _ pixelBox: CGRect, on: Bool? = nil, enabled: Bool = true) -> Control {
    Control(id: id, kind: kind, name: name, box: norm(pixelBox), on: on, enabled: enabled)
}

private func wid(_ id: Int, _ text: String, _ pixelBox: CGRect) -> Word {
    Word(id: id, text: text, box: pixelBox)
}

private func seen(_ words: [Word] = [], _ controls: [Control]? = nil, window: String = "App") -> Sight {
    var s = Sight(jpeg: Data(), size: rowScreen, words: words, thumb: [UInt8](repeating: 128, count: 64 * 36))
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
    var s = Sight(jpeg: Data(), size: rowScreen, words: words, thumb: [UInt8](repeating: 128, count: 64 * 36))
    if let controls { s.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(), marks: marks, window: window, sight: s)
}

private func m(_ number: Int, _ kind: String, _ name: String, _ box: CGRect, on: Bool? = nil) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box, on: on)
}

private let explorerRowBox = pr(387, 357, 400, 14)
private let nameCell = pr(400, 357, 156, 14)
private let dateCell = pr(558, 357, 94, 14)
private let typeCell = pr(654, 357, 80, 14)
private let sizeCell = pr(736, 357, 48, 14)

private func explorerControls() -> [Control] {
    [
        c(1, "listitem", "test", explorerRowBox),
        c(2, "edit", "Name", nameCell),
        c(3, "edit", "Date modified", dateCell),
        c(4, "edit", "Type", typeCell),
        c(5, "edit", "Size", sizeCell),
    ]
}

private func explorerSight() -> Sight {
    let words = [
        wid(1, "test", pr(404, 358, 30, 12)),
        wid(2, "12/30/2026 11:08 PM", pr(560, 358, 90, 12)),
        wid(3, "File folder", pr(656, 358, 60, 12)),
    ]
    return seen(words, explorerControls())
}

struct RowsClickableTests {
    @Test func explorerRowIsOneMarkAndClicksItsNameCell() throws {
        let s = explorerSight()
        let all = built(s)
        #expect(all.count == 1)
        let row = try #require(all.first)
        #expect(row.kind == "list" && row.name == "test")
        let v = viewOf(s, all)
        #expect(AgentHand.sameMark(row, in: v)?.number == row.number)
        let point = AgentHand.clickPoint(for: row, in: v)
        #expect(norm(nameCell).contains(point))
        #expect(point.x < norm(nameCell).midX)
        #expect(AgentHand.clear(point, for: row, in: v))
        #expect(AgentHand.clear(row.middle, for: row, in: v))
        let text = AgentEyes.list(v)
        #expect(text.contains("1 list test ("))
        #expect(text.contains("File folder") && text.contains("12/30/2026 11:08 PM"))
        #expect(!text.contains("Name") && !text.contains("Date modified") && !text.contains("Type"))
    }

    @Test func explorerRowDetailsStayAtMost60Characters() throws {
        let cells = [
            c(1, "listitem", "test", explorerRowBox),
            c(2, "edit", "Name", nameCell),
            c(3, "edit", "Date modified", dateCell),
            c(4, "edit", "Type", typeCell),
            c(5, "edit", "Size", sizeCell),
        ]
        let words = [
            wid(1, "test", pr(404, 358, 30, 12)),
            wid(2, "long detail value one", pr(560, 358, 90, 12)),
            wid(3, "long detail value two", pr(656, 358, 60, 12)),
            wid(4, "long detail value three", pr(738, 358, 44, 12)),
        ]
        let s = seen(words, cells)
        let all = built(s)
        let v = viewOf(s, all)
        let text = AgentEyes.list(v)
        let line = try #require(text.split(separator: "\n").first { $0.contains("list test") })
        let open = try #require(line.firstIndex(of: "("))
        let close = try #require(line.lastIndex(of: ")"))
        let details = String(line[line.index(after: open)..<close])
        #expect(details.count <= 60)
        #expect(all.count == 1 && all[0].name == "test")
    }

    @Test func dropdownRowWithItsOwnLinkIsClickable() throws {
        let rowBox = pr(485, 504, 93, 14)
        let linkBox = pr(515, 504, 32, 14)
        let controls = [
            c(1, "listitem", "English", rowBox),
            c(2, "hyperlink", "English", linkBox),
        ]
        let s = seen([], controls)
        let all = built(s)
        #expect(all.count == 1)
        let row = try #require(all.first)
        #expect(row.kind == "list" && row.name == "English")
        let v = viewOf(s, all)
        #expect(AgentHand.sameMark(row, in: v) != nil)
        #expect(AgentHand.clickPoint(for: row, in: v) == row.middle)
        #expect(AgentHand.clear(row.middle, for: row, in: v))

        // A link with another name in the middle is avoided.
        let otherControls = [
            c(1, "listitem", "English", rowBox),
            c(2, "hyperlink", "Details", linkBox),
        ]
        let other = seen([], otherControls)
        let otherAll = built(other)
        let otherRow = try #require(otherAll.first { $0.kind == "list" })
        let otherView = viewOf(other, otherAll)
        let point = AgentHand.clickPoint(for: otherRow, in: otherView)
        #expect(norm(rowBox).contains(point))
        #expect(!norm(linkBox).contains(point))
        #expect(AgentHand.clear(point, for: otherRow, in: otherView))
    }

    @Test func rowAvoidsAnActionFillingTheFirstCell() {
        let row = m(1, "list", "Invoice", norm(pr(100, 200, 400, 30)))
        let cell = m(2, "cell", "Name", norm(pr(100, 200, 100, 30)))
        let button = m(3, "button", "Archive", cell.box)
        let view = viewWith([row, cell, button])
        let point = AgentHand.clickPoint(for: row, in: view)
        #expect(row.box.contains(point) && !button.box.contains(point))
        #expect(AgentHand.clear(point, for: row, in: view))

        let rest = m(4, "button", "Delete", norm(pr(200, 200, 300, 30)))
        let covered = viewWith([row, cell, button, rest])
        #expect(AgentHand.sameMark(row, in: covered) == nil)
    }

    @Test func buttonInTheMiddleOfARowIsClickedBesideIt() throws {
        let rowBox = pr(400, 300, 200, 20)
        let playBox = pr(490, 303, 40, 14)
        let controls = [
            c(1, "listitem", "Song", rowBox),
            c(2, "button", "Play", playBox),
        ]
        let marks = [m(1, "list", "Song", norm(rowBox)), m(2, "button", "Play", norm(playBox))]
        let v = viewWith(marks, controls: controls)
        let point = AgentHand.clickPoint(for: marks[0], in: v)
        #expect(norm(rowBox).contains(point))
        #expect(!norm(playBox).contains(point))
        #expect(point != marks[0].middle)
        #expect(AgentHand.clear(point, for: marks[0], in: v))
        #expect(AgentHand.sameMark(marks[0], in: v)?.number == 1)
    }

    @Test func dialogOverARowStillRefuses() throws {
        let s = explorerSight()
        let all = built(s)
        let row = try #require(all.first)
        let dialog = pr(450, 345, 300, 40)
        var hidden = seen(s.words, explorerControls())
        hidden.controls = ControlList(window: "App", all: explorerControls() + [c(9, "button", "OK", dialog)])
        let v = AgentView(jpeg: Data(), marks: all + [m(2, "button", "OK", norm(dialog))], window: "App", sight: hidden)
        #expect(AgentHand.sameMark(row, in: v) == nil)
        #expect(!AgentHand.clear(AgentHand.clickPoint(for: row, in: v), for: row, in: v))
        #expect(!AgentHand.clear(row.middle, for: row, in: v))
    }

    @Test func openListEntriesComeFirstAndHideWhatLiesUnderThem() throws {
        var controls: [Control] = []
        var id = 1
        let entryCount = 8
        for i in 0..<entryCount {
            controls.append(c(id, "listitem", "Choice \(i)", pr(400, 100 + CGFloat(i) * 26, 220, 22)))
            id += 1
        }
        for i in 0..<entryCount {
            controls.append(c(id, "button", "Behind \(i)", pr(410, 102 + CGFloat(i) * 26, 180, 18)))
            id += 1
        }
        for i in 0..<80 {
            let col = CGFloat(i % 10), row = CGFloat(i / 10)
            controls.append(c(id, "button", "Page \(i)", pr(40 + col * 100, 420 + row * 28, 80, 20)))
            id += 1
        }
        var words: [Word] = [
            wid(100, "Hidden under list", pr(420, 150, 120, 14)),
        ]
        for i in 0..<6 {
            words.append(wid(200 + i, "Visible \(i)", pr(50, 140 + CGFloat(i) * 30, 100, 16)))
        }
        let s = seen(words, controls)
        let all = built(s)
        #expect(all.count == 94)
        let names = all.map(\.name)
        #expect(all.prefix(entryCount).map(\.name) == (0..<entryCount).map { "Choice \($0)" })
        for i in 0..<entryCount {
            #expect(names.contains("Choice \(i)"))
            #expect(!names.contains("Behind \(i)"))
        }
        #expect(!names.contains("Hidden under list"))
        #expect(names.contains("Visible 0"))
    }

    @Test func shortOcrRubbishOnlyGetsLeftoverPlaces() throws {
        var words: [Word] = []
        for i in 0..<120 {
            let col = CGFloat(i % 10), row = CGFloat(i / 10)
            words.append(wid(i + 1, "Word \(i)", pr(40 + col * 120, 30 + row * 34, 90, 18)))
        }
        words.append(wid(500, "›", pr(900, 560, 10, 14)))
        words.append(wid(501, "v", pr(880, 560, 8, 14)))
        words.append(wid(502, "oTe", pr(860, 560, 16, 14)))
        let full = built(seen(words))
        #expect(full.count == AgentEyes.mostMarks)
        #expect(!full.contains { $0.name == "v" || $0.name == "oTe" })

        let few = built(seen([wid(1, "Hello", pr(100, 100, 50, 16)), wid(500, "›", pr(900, 560, 10, 14)),
                              wid(501, "v", pr(880, 560, 8, 14)), wid(502, "oTe", pr(860, 560, 16, 14))]))
        #expect(few.contains { $0.name == "v" })
        #expect(few.contains { $0.name == "oTe" })
    }

    @Test func checkboxesTakeTheirOwnLineLabelsAndDropBoxGlyphs() throws {
        let controls = [
            c(1, "checkbox", "", pr(517, 343, 8, 8), on: false),
            c(2, "checkbox", "", pr(517, 356, 8, 8), on: false),
            c(3, "checkbox", "", pr(517, 369, 8, 8), on: false),
        ]
        let words = [
            wid(1, "• Cricket", pr(518, 341, 55, 13)),
            wid(2, "O Movies", pr(518, 354, 50, 13)),
            wid(3, "•Hockey", pr(518, 367, 48, 13)),
        ]
        let all = built(seen(words, controls))
        let checks = all.filter { $0.kind == "checkbox" }.sorted { $0.box.minY < $1.box.minY }
        #expect(checks.map(\.name) == ["Cricket", "Movies", "Hockey"])
        #expect(!all.contains { $0.kind == "text" })
    }
}
