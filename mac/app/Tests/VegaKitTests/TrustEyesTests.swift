import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import Testing
@testable import VegaKit

private let trustScreen = CGSize(width: 1280, height: 720)

private func px(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func norm(_ r: CGRect) -> CGRect {
    CGRect(x: r.minX / trustScreen.width, y: r.minY / trustScreen.height,
           width: r.width / trustScreen.width, height: r.height / trustScreen.height)
}

/// Pixel rect counted from the top left, turned into the bottom left drawing space of CGContext.
private func top(_ r: CGRect) -> CGRect {
    CGRect(x: r.minX, y: trustScreen.height - r.maxY, width: r.width, height: r.height)
}

private func drawPicture(_ body: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: 0.94, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    body(c)
    return c.makeImage()!
}

/// Writes a line with its left end and its base line counted from the top.
private func put(_ c: CGContext, _ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 14, gray: CGFloat = 0.1) {
    let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
    let color = CGColor(gray: gray, alpha: 1)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
        NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): color,
    ]) as CFAttributedString)
    c.textPosition = CGPoint(x: x, y: trustScreen.height - y)
    CTLineDraw(line, c)
}

private func jpeg(_ image: CGImage, quality: CGFloat = 0.82) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    _ = CGImageDestinationFinalize(dest)
    return data as Data
}

private func blurred(_ image: CGImage, radius: Double) -> CGImage {
    guard let filter = CIFilter(name: "CIGaussianBlur") else { return image }
    filter.setValue(CIImage(cgImage: image).clampedToExtent(), forKey: kCIInputImageKey)
    filter.setValue(radius, forKey: kCIInputRadiusKey)
    guard let out = filter.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720)) else { return image }
    let context = CIContext()
    return context.createCGImage(out, from: out.extent) ?? image
}

private func trustView(_ image: CGImage, marks: [AgentMark], controls: [Control] = [], window: String? = "Save As",
                       words: [Word] = [], quality: CGFloat = 0.82) -> AgentView {
    let data = jpeg(image, quality: quality)
    var sight = Sight(jpeg: data, size: trustScreen, words: words, thumb: [])
    if !controls.isEmpty || window != nil { sight.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: data, marks: marks, window: window, sight: sight)
}

private func trustMark(_ number: Int, _ kind: String, _ name: String, _ pixelBox: CGRect, on: Bool? = nil) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: norm(pixelBox), on: on)
}

private func trustControl(_ id: Int, _ kind: String, _ name: String, _ pixelBox: CGRect, on: Bool? = nil, enabled: Bool = true) -> Control {
    Control(id: id, kind: kind, name: name, box: norm(pixelBox), on: on, enabled: enabled)
}

private let comboPx = px(179, 487, 543, 15)
private let editPx = px(181, 488, 495, 13)
private let dropPx = px(710, 488, 12, 13)

private func saveAsPicture(label: String = "File name:", value: String = "poem.txt", caretX: CGFloat? = nil,
                           selection: Bool = false) -> CGImage {
    drawPicture { c in
        c.setFillColor(gray: 0.97, alpha: 1)
        c.fill(top(px(70, 110, 1140, 540)))
        put(c, "Save As", 110, 150, 20)
        put(c, label, 88, 499, 13)
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(top(comboPx))
        c.setStrokeColor(gray: 0.35, alpha: 1)
        c.setLineWidth(1)
        c.stroke(top(comboPx).insetBy(dx: 0.5, dy: 0.5))
        if selection {
            c.setFillColor(red: 0.2, green: 0.45, blue: 0.9, alpha: 0.45)
            c.fill(top(px(184, 489, 76, 12)))
        }
        put(c, value, 188, 498.5, 12)
        c.setFillColor(gray: 0.85, alpha: 1)
        c.fill(top(dropPx))
        c.setStrokeColor(gray: 0.4, alpha: 1)
        c.stroke(top(dropPx).insetBy(dx: 0.5, dy: 0.5))
        c.setFillColor(gray: 0.2, alpha: 1)
        c.move(to: CGPoint(x: 712, y: trustScreen.height - 493))
        c.addLine(to: CGPoint(x: 720, y: trustScreen.height - 493))
        c.addLine(to: CGPoint(x: 716, y: trustScreen.height - 498))
        c.closePath()
        c.fillPath()
        if let caretX {
            c.setFillColor(gray: 0.05, alpha: 1)
            c.fill(top(px(caretX, 489, 2, 11)))
        }
    }
}

private func saveAsControls() -> [Control] {
    [trustControl(1, "combobox", "", comboPx), trustControl(2, "edit", "", editPx), trustControl(3, "button", "", dropPx)]
}

private final class TrustPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ text: String) { lock.withLock { _acts.append(text) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        note(String(format: "click %.3f,%.3f", point.x, point.y))
    }
    func hover(_ point: CGPoint) async throws { note("hover") }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { note("drag") }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws { note("scroll") }
    func type(_ text: String) async throws { note("type \(text)") }
    func press(_ keys: KeyPress) async throws { note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class TrustSource: @unchecked Sendable {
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

private func trustTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.001; t.settleAgain = 0.001; t.settleAll = 0.004; t.settlePoll = 0.001
    t.open = 0.03; t.openPoll = 0.001
    t.closeFront = 0.03; t.closeGone = 0.03; t.closePoll = 0.001
    return t
}

private func trustHand(_ pc: TrustPC, _ source: TrustSource, yes: Bool = true) -> AgentHand {
    AgentHand(pc: pc, helper: nil, on: { _ in }, approve: { _, _ in yes },
              lookAt: { _, _ in source.next() },
              changed: { old, new in old.jpeg != new.jpeg || old.window != new.window },
              now: { Date(timeIntervalSinceReferenceDate: 1000) }, timings: trustTimings())
}

private func missingSay(_ old: AgentMark, _ view: AgentView) async -> String {
    let hand = AgentHand(pc: TrustPC(), helper: nil, on: { _ in }, approve: { _, _ in false })
    return await hand.missing(old, in: view).say
}

struct TrustEyesTests {
    // MARK: Save As combobox and inner edit

    @Test func comboboxAndInnerEditAreTheSameFieldInBothOrders() throws {
        let image = saveAsPicture()
        let controls = saveAsControls()
        for oldIsOuter in [true, false] {
            for (oldName, newName) in [("", ""), ("File name:", "File name:"), ("Hile name", "File name:")] {
                for shift in [0, 1, 3] {
                    let oldPx = oldIsOuter ? comboPx : editPx
                    let newBase = oldIsOuter ? editPx : comboPx
                    let newPx = px(newBase.minX + CGFloat(shift), newBase.minY + CGFloat(shift == 0 ? 0 : 1),
                                   newBase.width - CGFloat(shift), newBase.height - CGFloat(shift == 0 ? 0 : 1))
                    let oldMark = trustMark(47, "field", oldName, oldPx)
                    let newMark = trustMark(12, "field", newName, newPx)
                    let oldView = trustView(image, marks: [oldMark], controls: controls)
                    let newView = trustView(image, marks: [newMark], controls: controls)
                    #expect(AgentHand.clear(newMark.middle, for: newMark, in: newView), "clear \(oldIsOuter) \(oldName) \(newName) \(shift)")
                    let found = try #require(AgentHand.sameMark(oldMark, in: newView, from: oldView),
                                             "from \(oldIsOuter) \(oldName) -> \(newName) \(shift)")
                    #expect(found.kind == "field")
                    #expect(comboPx.contains(CGPoint(x: found.box.midX * 1280, y: found.box.midY * 720)))
                    if oldName == newName || oldName.isEmpty || newName.isEmpty {
                        #expect(AgentHand.sameMark(oldMark, in: newView) != nil, "names \(oldName) -> \(newName)")
                    }
                }
            }
        }
    }

    @Test func realFailureChoosingMark47InSaveAsSucceeds() async throws {
        let oldImage = saveAsPicture(label: "File name:", value: "poem.txt")
        let newImage = blurred(saveAsPicture(label: "File name:", value: "poem.txt"), radius: 0.4)
        let oldMark = trustMark(47, "field", "File name:", comboPx)
        let newMark = trustMark(4, "field", "Hile name", px(editPx.minX + 1, editPx.minY + 1, editPx.width - 1, editPx.height - 1))
        let oldView = trustView(oldImage, marks: [oldMark], controls: saveAsControls())
        let newView = trustView(newImage, marks: [newMark], controls: saveAsControls(), quality: 0.75)
        let pc = TrustPC()
        let hand = trustHand(pc, TrustSource([oldView, newView]))
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .click(mark: 47, double: false, right: false)))
        #expect(result.end == .did)
        #expect(!result.say.contains("can't find"))
        #expect(result.say.contains("47"))
        #expect(pc.acts.count == 1 && pc.acts[0].hasPrefix("click "))
        #expect(abs(newMark.box.midX - comboPx.midX / 1280) < 0.02)
    }

    @Test func listScrolledByOneRowNeverClicksTheWrongRow() async throws {
        func listPicture(_ rows: [String]) -> CGImage {
            drawPicture { c in
                for (i, row) in rows.enumerated() {
                    put(c, row, 120, 221 + CGFloat(i) * 30, 18)
                    c.setFillColor(gray: 0.85, alpha: 1)
                    c.fill(top(px(110, 204 + CGFloat(i) * 30, 420, 28)))
                    put(c, row, 120, 225 + CGFloat(i) * 30, 18)
                }
            }
        }
        let oldRows = ["Alpha", "Beta", "Gamma", "Delta"]
        let newRows = ["Beta", "Gamma", "Delta", "Epsilon"]
        func rowMark(_ number: Int, _ name: String, _ row: Int) -> AgentMark {
            trustMark(number, "text", name, px(112, 206 + CGFloat(row) * 30, 200, 24))
        }
        let oldBeta = rowMark(5, "Beta", 1)
        let oldView = trustView(listPicture(oldRows), marks: [rowMark(4, "Alpha", 0), oldBeta, rowMark(6, "Gamma", 2), rowMark(7, "Delta", 3)])
        let newGamma = rowMark(3, "Gamma", 1)
        let newBeta = rowMark(2, "Beta", 0)
        let newView = trustView(listPicture(newRows), marks: [newBeta, newGamma, rowMark(4, "Delta", 2), rowMark(8, "Epsilon", 3)])

        let found = AgentHand.sameMark(oldBeta, in: newView, from: oldView)
        if let found {
            #expect(found.name == "Beta" && found.number == 2, "followed the name, not the row that moved in")
        }
        let say = await missingSay(oldBeta, newView)
        #expect(say.contains("I can't find number 5 again") || say.contains("Beta is now 2"))

        let pc = TrustPC()
        let hand = trustHand(pc, TrustSource([oldView, newView]))
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .click(mark: 5, double: false, right: false)))
        #expect(result.end == .cant)
        #expect(pc.acts.isEmpty)
    }

    @Test func dialogOpenedOverTheMarkRefuses() async throws {
        let oldImage = drawPicture { c in
            c.setFillColor(gray: 0.9, alpha: 1)
            c.fill(top(px(440, 290, 110, 40)))
            put(c, "Save", 472, 316, 16)
        }
        let newImage = drawPicture { c in
            c.setFillColor(gray: 0.98, alpha: 1)
            c.fill(top(px(380, 240, 480, 240)))
            c.setStrokeColor(gray: 0.3, alpha: 1)
            c.setLineWidth(2)
            c.stroke(top(px(380, 240, 480, 240)))
            put(c, "Delete this file?", 430, 290, 20)
            c.setFillColor(gray: 0.85, alpha: 1)
            c.fill(top(px(470, 300, 90, 30)))
            put(c, "Cancel", 490, 320, 16)
        }
        let oldMark = trustMark(7, "button", "Save", px(440, 290, 110, 40))
        let newMark = trustMark(1, "button", "Cancel", px(470, 300, 90, 30))
        let oldView = trustView(oldImage, marks: [oldMark])
        let newView = trustView(newImage, marks: [newMark])
        #expect(AgentHand.sameMark(oldMark, in: newView, from: oldView) == nil)

        let pc = TrustPC()
        let hand = trustHand(pc, TrustSource([oldView, newView]))
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .click(mark: 7, double: false, right: false)))
        #expect(result.end == .cant)
        #expect(pc.acts.isEmpty)
    }

    @Test func subscribeTurnedIntoUnsubscribeAtTheSamePlaceRefuses() throws {
        func button(_ word: String) -> CGImage {
            drawPicture { c in
                c.setFillColor(gray: 0.9, alpha: 1)
                c.fill(top(px(500, 300, 200, 40)))
                c.setStrokeColor(gray: 0.3, alpha: 1)
                c.stroke(top(px(500, 300, 200, 40)))
                put(c, word, 520, 327, 17)
            }
        }
        let oldMark = trustMark(3, "button", "Subscribe", px(500, 300, 200, 40))
        let newMark = trustMark(9, "button", "Unsubscribe", px(500, 300, 200, 40))
        let oldView = trustView(button("Subscribe"), marks: [oldMark], window: "Video")
        let newView = trustView(button("Unsubscribe"), marks: [newMark], window: "Video")
        #expect(AgentHand.sameMark(oldMark, in: newView, from: oldView) == nil)
        #expect(AgentHand.sameMark(oldMark, in: newView) == nil)
    }

    @Test func checkboxThatBecameTickedRefuses() throws {
        func checkbox(ticked: Bool) -> CGImage {
            drawPicture { c in
                c.setFillColor(gray: 1, alpha: 1)
                c.fill(top(px(300, 300, 18, 18)))
                c.setStrokeColor(gray: 0.2, alpha: 1)
                c.setLineWidth(1.5)
                c.stroke(top(px(300, 300, 18, 18)))
                if ticked {
                    c.setStrokeColor(gray: 0.05, alpha: 1)
                    c.setLineWidth(2.5)
                    c.move(to: CGPoint(x: 304, y: trustScreen.height - 309))
                    c.addLine(to: CGPoint(x: 308, y: trustScreen.height - 314))
                    c.addLine(to: CGPoint(x: 315, y: trustScreen.height - 304))
                    c.strokePath()
                }
                put(c, "Word wrap", 330, 314, 14)
            }
        }
        let box = px(300, 300, 18, 18)
        let oldMark = trustMark(2, "checkbox", "Word wrap", box, on: false)
        let newMark = trustMark(2, "checkbox", "Word wrap", box, on: true)
        let oldView = trustView(checkbox(ticked: false), marks: [oldMark], controls: [trustControl(1, "checkbox", "Word wrap", box, on: false)], window: "Notes")
        let newView = trustView(checkbox(ticked: true), marks: [newMark], controls: [trustControl(1, "checkbox", "Word wrap", box, on: true)], window: "Notes")
        #expect(AgentHand.sameMark(oldMark, in: newView, from: oldView) == nil)
    }

    @Test func twoIdenticalOpenButtonsOneVanishedRefuses() throws {
        func openButtons(rows: [CGFloat]) -> CGImage {
            drawPicture { c in
                for y in rows {
                    c.setFillColor(gray: 0.88, alpha: 1)
                    c.fill(top(px(600, y, 90, 28)))
                    c.setStrokeColor(gray: 0.3, alpha: 1)
                    c.stroke(top(px(600, y, 90, 28)))
                    put(c, "Open", 628, y + 20, 15)
                }
            }
        }
        let a = px(600, 300, 90, 28), b = px(600, 360, 90, 28)
        let oldView = trustView(openButtons(rows: [300, 360]),
                                marks: [trustMark(1, "button", "Open", a), trustMark(2, "button", "Open", b)], window: "Files")
        let newView = trustView(openButtons(rows: [360]), marks: [trustMark(1, "button", "Open", b)], window: "Files")
        #expect(AgentHand.sameMark(oldView.marks[0], in: newView, from: oldView) == nil)
    }

    @Test func disabledFieldStillRefuses() throws {
        let image = saveAsPicture()
        let oldMark = trustMark(47, "field", "File name:", comboPx)
        let newMark = trustMark(47, "field", "File name:", comboPx)
        let enabled = [trustControl(1, "combobox", "", comboPx), trustControl(2, "edit", "", editPx)]
        let disabled = [trustControl(1, "combobox", "", comboPx, enabled: false), trustControl(2, "edit", "", editPx)]
        let oldView = trustView(image, marks: [oldMark], controls: enabled)
        let newView = trustView(image, marks: [newMark], controls: disabled)
        #expect(!AgentHand.clear(newMark.middle, for: newMark, in: newView))
        #expect(AgentHand.sameMark(oldMark, in: newView, from: oldView) == nil)
        let innerDisabled = [trustControl(1, "combobox", "", comboPx), trustControl(2, "edit", "", editPx, enabled: false)]
        let innerView = trustView(image, marks: [newMark], controls: innerDisabled)
        #expect(AgentHand.sameMark(oldMark, in: innerView, from: oldView) == nil)
    }

    @Test func missingStillExplainsRealCases() async {
        let oldMark = trustMark(47, "field", "File name:", comboPx)
        let other = trustView(saveAsPicture(), marks: [trustMark(1, "button", "Cancel", px(700, 560, 80, 28))])
        let say = await missingSay(oldMark, other)
        #expect(say.hasPrefix("I can't find number 47 again."))
        let word = Word(id: 1, text: "Deleted", box: CGRect(x: 300, y: 488, width: 300, height: 14))
        let withWord = AgentView(jpeg: other.jpeg, marks: other.marks, window: other.window,
                                 sight: Sight(jpeg: other.sight.jpeg, size: trustScreen, words: [word], thumb: [], controls: other.sight.controls))
        let say2 = await missingSay(oldMark, withWord)
        #expect(say2.hasPrefix("I can't find number 47 again."))
        #expect(say2.contains("Deleted"))
    }

    // MARK: Pixels first

    @Test func pixelCheckToleratesCaretAndJPEGNoiseAndBlurKeepsTheField() {
        let plain = saveAsPicture(value: "poem.txt")
        let withCaret = saveAsPicture(value: "poem.txt", caretX: 245)
        let old = trustView(plain, marks: [trustMark(47, "field", "File name:", comboPx)], controls: saveAsControls())
        let caretNew = trustView(withCaret, marks: [trustMark(4, "field", "Hile name:", comboPx)], controls: saveAsControls())
        #expect(AgentSamePlace.unchanged(old: old, new: caretNew, box: norm(comboPx)))
        #expect(AgentHand.sameMark(old.marks[0], in: caretNew, from: old) != nil)

        let caretOld = trustView(withCaret, marks: [trustMark(47, "field", "File name:", comboPx)], controls: saveAsControls())
        let caretGone = trustView(plain, marks: [trustMark(4, "field", "File name", comboPx)], controls: saveAsControls())
        #expect(AgentSamePlace.unchanged(old: caretOld, new: caretGone, box: norm(comboPx)))

        for radius in [0.4, 0.8, 1.0] {
            let soft = trustView(blurred(plain, radius: radius), marks: [trustMark(4, "field", "File name:", comboPx)], controls: saveAsControls())
            // Softer letters may count as changed pixels; the box must still be found by its place and name.
            #expect(AgentHand.sameMark(old.marks[0], in: soft, from: old) != nil, "blur \(radius)")
        }
        for quality in [0.5, 0.65, 0.95] {
            let noisy = trustView(plain, marks: [trustMark(4, "field", "File name:", comboPx)], controls: saveAsControls(), quality: quality)
            #expect(AgentSamePlace.unchanged(old: old, new: noisy, box: norm(comboPx)), "quality \(quality)")
        }
    }

    @Test func pixelCheckNoticesChangedWordTickScrollOverlayAndHover() {
        let plain = saveAsPicture(value: "poem.txt")
        let oldField = trustMark(47, "field", "File name:", comboPx)
        let old = trustView(plain, marks: [oldField], controls: saveAsControls())

        let typed = trustView(saveAsPicture(value: "notes.txt"), marks: [trustMark(4, "field", "File name:", comboPx)], controls: saveAsControls())
        #expect(!AgentSamePlace.unchanged(old: old, new: typed, box: norm(comboPx)))
        let softTyped = trustView(blurred(saveAsPicture(value: "notes.txt"), radius: 0.8),
                                  marks: [trustMark(4, "field", "File name:", comboPx)], controls: saveAsControls())
        #expect(!AgentSamePlace.unchanged(old: old, new: softTyped, box: norm(comboPx)))
        let oneLetter = trustView(saveAsPicture(value: "poem.tx7"), marks: [trustMark(4, "field", "File name:", comboPx)], controls: saveAsControls())
        #expect(!AgentSamePlace.unchanged(old: old, new: oneLetter, box: norm(comboPx)))

        // Changed tick.
        let tickBox = px(300, 300, 18, 18)
        func checkboxImage(_ ticked: Bool) -> CGImage {
            drawPicture { c in
                c.setFillColor(gray: 1, alpha: 1)
                c.fill(top(tickBox))
                c.setStrokeColor(gray: 0.2, alpha: 1)
                c.setLineWidth(1.5)
                c.stroke(top(tickBox))
                if ticked {
                    c.setStrokeColor(gray: 0.05, alpha: 1)
                    c.setLineWidth(2.5)
                    c.move(to: CGPoint(x: 304, y: trustScreen.height - 309))
                    c.addLine(to: CGPoint(x: 308, y: trustScreen.height - 314))
                    c.addLine(to: CGPoint(x: 315, y: trustScreen.height - 304))
                    c.strokePath()
                }
            }
        }
        let unticked = trustView(checkboxImage(false), marks: [trustMark(2, "checkbox", "Word wrap", tickBox, on: false)])
        let ticked = trustView(checkboxImage(true), marks: [trustMark(2, "checkbox", "Word wrap", tickBox, on: true)])
        #expect(!AgentSamePlace.unchanged(old: unticked, new: ticked, box: norm(tickBox)))

        // Scrolled list.
        func rowImage(_ rows: [String]) -> CGImage {
            drawPicture { c in
                for (i, row) in rows.enumerated() {
                    c.setFillColor(gray: 0.9, alpha: 1)
                    c.fill(top(px(110, 204 + CGFloat(i) * 30, 420, 28)))
                    put(c, row, 120, 225 + CGFloat(i) * 30, 18)
                }
            }
        }
        let listOld = trustView(rowImage(["Alpha", "Beta", "Gamma"]), marks: [trustMark(5, "text", "Beta", px(112, 206, 200, 24))])
        let listNew = trustView(rowImage(["Beta", "Gamma", "Delta"]), marks: [trustMark(5, "text", "Beta", px(112, 206, 200, 24))])
        #expect(!AgentSamePlace.unchanged(old: listOld, new: listNew, box: norm(px(112, 206, 200, 24))))

        // Menu over the mark.
        let covered = drawPicture { c in
            c.setFillColor(gray: 0.98, alpha: 1)
            c.fill(top(px(120, 150, 500, 400)))
            c.setStrokeColor(gray: 0.2, alpha: 1)
            c.setLineWidth(2)
            c.stroke(top(px(120, 150, 500, 400)))
            put(c, "File", 140, 190, 18)
        }
        let menu = trustView(covered, marks: [trustMark(1, "menu", "File", px(140, 170, 60, 24))])
        #expect(!AgentSamePlace.unchanged(old: listOld, new: menu, box: norm(px(112, 206, 200, 24))))

        // Hover colour over the whole row, alone and with other content.
        func hoverImage(highlight: Bool, word: String) -> CGImage {
            drawPicture { c in
                if highlight {
                    c.setFillColor(gray: 0.86, alpha: 1)
                    c.fill(top(px(50, 198, 780, 42)))
                } else {
                    c.setFillColor(gray: 0.9, alpha: 1)
                    c.fill(top(px(112, 206, 200, 24)))
                }
                put(c, word, 120, 225, 17)
            }
        }
        let rowBox = norm(px(112, 206, 200, 24))
        let noHover = trustView(hoverImage(highlight: false, word: "Beta"), marks: [trustMark(5, "text", "Beta", px(112, 206, 200, 24))])
        let hover = trustView(hoverImage(highlight: true, word: "Beta"), marks: [trustMark(5, "text", "Beta", px(112, 206, 200, 24))])
        #expect(!AgentSamePlace.unchanged(old: noHover, new: hover, box: rowBox))
        let hoverMoved = trustView(hoverImage(highlight: true, word: "Gamma"), marks: [trustMark(5, "text", "Gamma", px(112, 206, 200, 24))])
        #expect(!AgentSamePlace.unchanged(old: noHover, new: hoverMoved, box: rowBox))
    }

    @Test func pixelCheckFailsSafelyWhenPicturesAreBroken() {
        let field = trustMark(47, "field", "File name:", comboPx)
        let good = trustView(saveAsPicture(), marks: [field], controls: saveAsControls())
        let broken = AgentView(jpeg: Data("a".utf8), marks: [field], window: "Save As",
                               sight: Sight(jpeg: Data("a".utf8), size: trustScreen, words: [], thumb: [], controls: good.sight.controls))
        #expect(!AgentSamePlace.unchanged(old: good, new: broken, box: norm(comboPx)))
        #expect(!AgentSamePlace.unchanged(old: broken, new: good, box: norm(comboPx)))
    }

    @Test func strictCheckAfterClickAllowsFocusCaretAndTypedText() {
        let plain = saveAsPicture(value: "poem.txt")
        let field = trustMark(47, "field", "File name:", comboPx)
        let oldView = trustView(plain, marks: [field], controls: saveAsControls())

        let caretView = trustView(saveAsPicture(value: "poem.txt", caretX: 245),
                                  marks: [trustMark(4, "field", "File name", px(181, 489, 495, 13))], controls: saveAsControls())
        #expect(AgentSamePlace.sameAfterClick(old: field, new: caretView.marks[0], oldView: oldView, newView: caretView))

        let selectedView = trustView(saveAsPicture(value: "poem.txt", selection: true),
                                     marks: [trustMark(4, "field", "File name:", px(181, 489, 495, 13))], controls: saveAsControls())
        #expect(AgentSamePlace.sameAfterClick(old: field, new: selectedView.marks[0], oldView: oldView, newView: selectedView))

        let typedView = trustView(saveAsPicture(value: "poem.txt more"),
                                  marks: [trustMark(4, "field", "Hile name", px(181, 489, 495, 13))], controls: saveAsControls())
        #expect(AgentSamePlace.sameAfterClick(old: field, new: typedView.marks[0], oldView: oldView, newView: typedView))

        let otherView = trustView(saveAsPicture(value: "poem.txt more"),
                                  marks: [trustMark(4, "field", "Password", comboPx)], controls: saveAsControls())
        #expect(!AgentSamePlace.sameAfterClick(old: field, new: otherView.marks[0], oldView: oldView, newView: otherView))

        let farView = trustView(plain, marks: [trustMark(4, "field", "File name:", px(400, 200, 500, 15))], controls: saveAsControls())
        #expect(!AgentSamePlace.sameAfterClick(old: field, new: farView.marks[0], oldView: oldView, newView: farView))
    }

    @Test func fieldThatGetsFocusAndTypedTextStaysTheSameField() async throws {
        let plain = saveAsPicture(value: "poem.txt")
        let oldMark = trustMark(47, "field", "File name:", comboPx)
        let focusedMark = trustMark(4, "field", "Sile name", px(181, 488, 495, 13))
        let typedMark = trustMark(4, "field", "File name:", px(181, 488, 495, 13))
        let oldView = trustView(plain, marks: [oldMark], controls: saveAsControls())
        let focusedView = trustView(saveAsPicture(value: "poem.txt", caretX: 245, selection: true), marks: [focusedMark], controls: saveAsControls())
        let typedView = trustView(saveAsPicture(value: "poem.txt2", caretX: 250), marks: [typedMark], controls: saveAsControls())
        let pc = TrustPC()
        let hand = trustHand(pc, TrustSource([oldView, focusedView, typedView, typedView, typedView]))
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .type("poem.txt", mark: 47, enter: false)))
        #expect(result.end == .did)
        #expect(pc.acts.count == 2)
        #expect(pc.acts.first?.hasPrefix("click ") == true)
        #expect(pc.acts.last == "type poem.txt")
    }

    @Test func passwordCheckStillRunsOnTheNewView() async throws {
        let oldMark = trustMark(47, "field", "File name:", comboPx)
        let oldView = trustView(saveAsPicture(), marks: [oldMark],
                                controls: [trustControl(1, "combobox", "", comboPx), trustControl(2, "edit", "", editPx)])
        let newMark = trustMark(4, "field", "File name:", comboPx)
        let newControls = [trustControl(1, "combobox", "", comboPx), trustControl(2, "edit", "Password", editPx)]
        let newView = trustView(saveAsPicture(), marks: [newMark], controls: newControls)
        let pc = TrustPC()
        let hand = trustHand(pc, TrustSource([oldView, newView]))
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .type("secret", mark: 47, enter: false)))
        #expect(result.end == .refused)
        #expect(result.say == "Passwords are for the owner to type. Use act with do owner (do=owner) and tell the owner what to do.")
        #expect(pc.acts.isEmpty)
    }

    @Test func aBiggerBoxAroundWithAnotherNameIsNoObstacle() {
        let outer = CGRect(x: 100, y: 100, width: 800, height: 400), inner = CGRect(x: 300, y: 200, width: 200, height: 30)
        let around = trustMark(1, "field", "Letter", outer), mark = trustMark(2, "field", "Town", inner)
        let view = trustView(saveAsPicture(), marks: [around, mark],
                             controls: [trustControl(1, "edit", "Letter", outer), trustControl(2, "edit", "Town", inner)])
        #expect(AgentHand.clear(mark.middle, for: mark, in: view))
        // A smaller box of another name on top of this one still is.
        let big = CGRect(x: 290, y: 195, width: 240, height: 42)
        let below = trustMark(3, "field", "Street", big)
        let covered = trustView(saveAsPicture(), marks: [below, mark], controls: [trustControl(2, "edit", "Town", inner)])
        #expect(!AgentHand.clear(mark.middle, for: below, in: covered))
    }
}
