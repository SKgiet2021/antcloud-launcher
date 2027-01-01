import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import VegaKit

private let screen = CGSize(width: 1280, height: 720)

private func makePicture(_ shade: CGFloat, label: String? = nil) -> CGImage {
    let ctx = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    if let label {
        let attrs: [NSAttributedString.Key: Any] = [.font: CTFontCreateWithName("Helvetica" as CFString, 28, nil),
                                                    .foregroundColor: CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attrs))
        ctx.textPosition = CGPoint(x: 100, y: 360)
        CTLineDraw(line, ctx)
    }
    return ctx.makeImage()!
}

private func jpegOf(_ image: CGImage) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return data as Data
}

private func norm(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x / screen.width, y: y / screen.height, width: w / screen.width, height: h / screen.height)
}

private func control(_ id: Int, _ kind: String, _ name: String, _ box: CGRect, on: Bool? = nil, enabled: Bool = true) -> Control {
    Control(id: id, kind: kind, name: name, box: box, on: on, enabled: enabled)
}

private func mark(_ number: Int, _ kind: String, _ name: String, _ box: CGRect, on: Bool? = nil) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box, on: on)
}

private func word(_ id: Int, _ text: String, _ pixel: CGRect) -> Word {
    Word(id: id, text: text, box: pixel)
}

private func makeView(_ marks: [AgentMark], controls: [Control], jpeg: Data, words: [Word] = [], window: String = "Settings") -> AgentView {
    var seen = Sight(jpeg: jpeg, size: screen, words: words, thumb: [])
    seen.controls = ControlList(window: window, all: controls)
    return AgentView(jpeg: jpeg, marks: marks, window: window, sight: seen)
}

private final class StillPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _clicks: [CGPoint] = []
    private var _hovers: [CGPoint] = []
    var clicks: [CGPoint] { lock.withLock { _clicks } }
    var hovers: [CGPoint] { lock.withLock { _hovers } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        lock.withLock { _clicks.append(point) }
    }
    func hover(_ point: CGPoint) async throws { lock.withLock { _hovers.append(point) } }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class StillSource: @unchecked Sendable {
    private let lock = NSLock()
    private let views: [AgentView]
    private var used = 0
    init(_ views: [AgentView]) { self.views = views }
    func next() -> AgentView {
        lock.withLock {
            let pick = views[min(used, views.count - 1)]
            used += 1
            return pick
        }
    }
}

private func stillTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.005; t.settleAgain = 0.005; t.settleAll = 0.03; t.settlePoll = 0.005
    t.open = 0.05; t.openPoll = 0.005
    t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.03; t.closeGone = 0.03; t.closePoll = 0.005
    return t
}

private func stillHand(_ pc: StillPC, _ source: StillSource) -> AgentHand {
    AgentHand(
        pc: pc, helper: nil,
        on: { _ in },
        approve: { _, _ in true },
        lookAt: { _, _ in source.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date(timeIntervalSinceReferenceDate: 1000) },
        timings: stillTimings()
    )
}

private func step(_ act: AgentDo) -> AgentStep {
    AgentStep(see: "", point: 1, act: act)
}

private func near(_ a: CGPoint, _ b: CGPoint, slack: CGFloat = 0.002) -> Bool {
    abs(a.x - b.x) <= slack && abs(a.y - b.y) <= slack
}

private let pictureA = jpegOf(makePicture(0.93))
private let pictureB = jpegOf(makePicture(0.97, label: "Dialog"))
private let pictureC = jpegOf(makePicture(0.88, label: "List"))

struct StillThereTests {
    @Test func openDropdownWithFullWindowInvisibleButtonClicksAndPicks() async throws {
        let comboBox = norm(400, 120, 260, 30)
        let lightBox = norm(400, 152, 260, 26)
        let darkBox = norm(400, 180, 260, 26)
        let homeBox = norm(30, 50, 80, 24)
        let closeBox = norm(620, 10, 120, 26)
        let baseControls = [
            control(1, "combobox", "Theme", comboBox),
            control(2, "listitem", "Light", lightBox),
            control(3, "listitem", "Dark", darkBox),
            control(4, "button", "Home", homeBox),
            control(5, "button", "Close Settings", closeBox),
        ]
        let baseMarks = [
            mark(1, "field", "Theme", comboBox),
            mark(2, "list", "Light", lightBox),
            mark(3, "list", "Dark", darkBox),
            mark(4, "button", "Home", homeBox),
            mark(5, "button", "Close Settings", closeBox),
        ]
        let afterControls = baseControls + [control(99, "button", "", norm(0, 0, 1280, 720))]
        let before = makeView(baseMarks, controls: baseControls, jpeg: pictureA,
                              words: [word(1, "Dark", CGRect(x: 420, y: 124, width: 60, height: 20))])
        let after = makeView(baseMarks, controls: afterControls, jpeg: pictureA,
                             words: [word(1, "Dark", CGRect(x: 420, y: 124, width: 60, height: 20))])

        // Click the entry of the open list.
        let pc1 = StillPC()
        let hand1 = stillHand(pc1, StillSource([before, after]))
        _ = try await hand1.look()
        let entryClick = try await hand1.perform(step(.click(mark: 3, double: false, right: false)))
        #expect(entryClick.end == .did, "\(entryClick.say)")
        #expect(entryClick.say.contains("Clicked 3, Dark."))
        #expect(pc1.clicks.count == 1)
        #expect(near(try #require(pc1.clicks.first), CGPoint(x: darkBox.midX, y: darkBox.midY)))

        // Click another button of the window.
        let pc2 = StillPC()
        let hand2 = stillHand(pc2, StillSource([before, after]))
        _ = try await hand2.look()
        let buttonClick = try await hand2.perform(step(.click(mark: 4, double: false, right: false)))
        #expect(buttonClick.end == .did, "\(buttonClick.say)")
        #expect(pc2.clicks.count == 1)
        #expect(near(try #require(pc2.clicks.first), CGPoint(x: homeBox.midX, y: homeBox.midY)))

        // Pick an entry from the open list.
        let pc3 = StillPC()
        let settled = makeView(baseMarks, controls: afterControls, jpeg: pictureA,
                               words: [word(1, "Dark", CGRect(x: 420, y: 124, width: 60, height: 20))])
        let hand3 = stillHand(pc3, StillSource([before, after, settled, settled]))
        _ = try await hand3.look()
        let picked = try await hand3.perform(step(.pick("Dark", mark: 1)))
        #expect(picked.end == .did, "\(picked.say)")
        #expect(picked.say.contains("Chose \"Dark\""))
        #expect(pc3.clicks.count == 1)
        #expect(near(try #require(pc3.clicks.first), CGPoint(x: darkBox.midX, y: darkBox.midY)))

        // Hovering the button also works.
        let pc4 = StillPC()
        let hand4 = stillHand(pc4, StillSource([before, after]))
        _ = try await hand4.look()
        let hovered = try await hand4.perform(step(.hover(mark: 4)))
        #expect(hovered.end == .did, "\(hovered.say)")
        #expect(pc4.clicks.isEmpty)
        #expect(near(try #require(pc4.hovers.first), CGPoint(x: homeBox.midX, y: homeBox.midY)))
    }

    @Test func comboboxWithChosenEntryOverItClicksAndPicks() async throws {
        let comboBox = norm(400, 120, 260, 30)
        let lightBox = norm(400, 152, 260, 26)
        let midBox = norm(400, 180, 260, 26)
        let oldControls = [control(1, "combobox", "Dark", comboBox)]
        let oldMarks = [mark(1, "field", "Dark", comboBox)]
        let freshControls = [
            control(1, "combobox", "Dark", comboBox),
            control(2, "listitem", "Dark", comboBox),
        ]
        let freshMarks = [mark(1, "list", "Dark", comboBox)]
        let old = makeView(oldMarks, controls: oldControls, jpeg: pictureA)
        let fresh = makeView(freshMarks, controls: freshControls, jpeg: pictureA)

        // Click the combobox when Windows reports its chosen entry as a list item over it.
        let pc1 = StillPC()
        let hand1 = stillHand(pc1, StillSource([old, fresh]))
        _ = try await hand1.look()
        let clicked = try await hand1.perform(step(.click(mark: 1, double: false, right: false)))
        #expect(clicked.end == .did, "\(clicked.say)")
        #expect(clicked.say.contains("Clicked 1, Dark."))
        #expect(pc1.clicks.count == 1)
        #expect(near(try #require(pc1.clicks.first), CGPoint(x: comboBox.midX, y: comboBox.midY)))

        // Pick from that closed combobox: the mark is found again, the list opens and the entry is clicked.
        let openedControls = freshControls + [
            control(3, "listitem", "Light", lightBox),
            control(4, "listitem", "Mid", midBox),
        ]
        let openedMarks = [
            mark(1, "list", "Dark", comboBox),
            mark(2, "list", "Light", lightBox),
            mark(3, "list", "Mid", midBox),
        ]
        let opened = makeView(openedMarks, controls: openedControls, jpeg: pictureC)
        let settled = makeView(openedMarks, controls: openedControls, jpeg: pictureC,
                               words: [word(1, "Light", CGRect(x: 420, y: 124, width: 60, height: 20))])
        let pc2 = StillPC()
        let hand2 = stillHand(pc2, StillSource([old, fresh, opened, settled]))
        _ = try await hand2.look()
        let picked = try await hand2.perform(step(.pick("Light", mark: 1)))
        #expect(picked.end == .did, "\(picked.say)")
        #expect(picked.say.contains("Chose \"Light\""))
        #expect(pc2.clicks.count == 2)
        #expect(near(pc2.clicks[0], CGPoint(x: comboBox.midX, y: comboBox.midY)))
        #expect(near(pc2.clicks[1], CGPoint(x: lightBox.midX, y: lightBox.midY)))
    }

    @Test func realDialogOverTheThingStillRefuses() async throws {
        let closeBox = norm(620, 10, 120, 26)
        let dialogBox = norm(560, 0, 260, 70)
        let old = makeView([mark(1, "button", "Close Settings", closeBox)],
                           controls: [control(1, "button", "Close Settings", closeBox)], jpeg: pictureA)
        let dialog = makeView([mark(1, "button", "OK", dialogBox)],
                              controls: [control(1, "button", "OK", dialogBox)], jpeg: pictureB)
        #expect(AgentHand.sameMark(old.marks[0], in: dialog, from: old) == nil)
        let pc = StillPC()
        let hand = stillHand(pc, StillSource([old, dialog]))
        _ = try await hand.look()
        let result = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        #expect(result.end == .cant)
        #expect(pc.clicks.isEmpty)
        #expect(result.say.contains("I can't find number 1 again."))
    }

    @Test func anotherNameAtThePlaceStillRefuses() async throws {
        let closeBox = norm(620, 10, 120, 26)
        let old = makeView([mark(1, "button", "Close Settings", closeBox)],
                           controls: [control(1, "button", "Close Settings", closeBox)], jpeg: pictureA)
        let renamed = makeView([mark(1, "button", "Delete", closeBox)],
                               controls: [control(1, "button", "Delete", closeBox)], jpeg: pictureA)
        #expect(AgentHand.sameMark(old.marks[0], in: renamed, from: old) == nil)
        let pc = StillPC()
        let hand = stillHand(pc, StillSource([old, renamed]))
        _ = try await hand.look()
        let result = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        #expect(result.end == .cant)
        #expect(pc.clicks.isEmpty)
        #expect(result.say.contains("Delete"))
    }

    @Test func hiddenOverlaysAreNeverAnObstacle() throws {
        let homeBox = norm(30, 50, 80, 24)
        let baseControls = [control(1, "button", "Home", homeBox)]
        let home = mark(1, "button", "Home", homeBox)
        let base = makeView([home], controls: baseControls, jpeg: pictureA)
        let overlays: [(kind: String, name: String)] = [
            ("button", ""), ("button", "Close"), ("button", "Light Dismiss"),
            ("window", ""), ("window", "Close"),
            ("pane", ""), ("pane", "Close"),
            ("custom", ""), ("custom", "Close"),
        ]
        for overlay in overlays {
            let full = norm(0, 0, 1280, 720)
            let view = makeView([home], controls: baseControls + [control(99, overlay.kind, overlay.name, full)], jpeg: pictureA)
            #expect(AgentHand.clear(home.middle, for: home, in: view), "\(overlay.kind) \(overlay.name)")
            let found = AgentHand.sameMark(home, in: view, from: base)
            #expect(found?.number == 1 && found?.name == "Home", "\(overlay.kind) \(overlay.name)")
            #expect(AgentHand.sameMark(home, in: view)?.number == 1, "no old view \(overlay.kind) \(overlay.name)")
        }
    }

    @Test func missingNamesWhatCoversTheSameThing() async {
        let closeBox = norm(600, 20, 120, 20)
        let coverBox = norm(620, 10, 200, 40)
        let oldMark = mark(4, "button", "Close Settings", closeBox)
        let stillThere = mark(4, "button", "Close Settings", closeBox)
        let cover = mark(9, "button", "Dialog", coverBox)
        let view = makeView([stillThere, cover],
                            controls: [control(1, "button", "Close Settings", closeBox)], jpeg: pictureA)
        #expect(AgentHand.sameMark(oldMark, in: view, from: makeView([oldMark], controls: [control(1, "button", "Close Settings", closeBox)], jpeg: pictureA)) == nil)

        let pc = StillPC()
        let hand = stillHand(pc, StillSource([view]))
        let said = await hand.missing(oldMark, in: view).say
        #expect(!said.contains("I see \"Close Settings\" there now"), "\(said)")
        #expect(said.contains("\"Dialog\""), "\(said)")

        // Same name there but blocked with nothing else to name: never "I see X there now".
        let disabled = makeView([stillThere],
                                controls: [control(1, "button", "Close Settings", closeBox, enabled: false)], jpeg: pictureA)
        let saidBlocked = await hand.missing(oldMark, in: disabled).say
        #expect(!saidBlocked.contains("I see \"Close Settings\" there now"), "\(saidBlocked)")
        #expect(saidBlocked.contains("I can't find number 4 again."), "\(saidBlocked)")
    }
}
