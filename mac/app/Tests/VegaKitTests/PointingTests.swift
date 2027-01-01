import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import VegaKit

private let pointScreen = CGSize(width: 1280, height: 720)

private func makePicture(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    draw(ctx)
    return ctx.makeImage()!
}

private func jpegOf(_ image: CGImage, quality: Double = 0.9) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return data as Data
}

private func pictureWith(_ color: CGColor) -> CGImage {
    makePicture(width: 1280, height: 720) { ctx in
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    }
}

private let pointPlainImage = makePicture(width: 1280, height: 720) { ctx in
    ctx.setFillColor(CGColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
}
private let pointPlainJPEG = jpegOf(pointPlainImage)

private func decodedPicture(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

private func norm(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x / pointScreen.width, y: y / pointScreen.height, width: w / pointScreen.width, height: h / pointScreen.height)
}

private func pointMark(_ number: Int, _ kind: String = "button", _ name: String = "", _ box: CGRect, on: Bool? = nil) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box, on: on)
}

private func pointControl(_ id: Int, _ kind: String, _ name: String, _ box: CGRect, enabled: Bool = true) -> Control {
    Control(id: id, kind: kind, name: name, box: box, enabled: enabled)
}

private func pointWord(_ id: Int, _ text: String, _ box: CGRect) -> Word {
    Word(id: id, text: text, box: box)
}

private func makePointView(_ marks: [AgentMark] = [], words: [Word] = [], controls: [Control] = [], taskbar: [Control] = [],
                           window: String? = nil, jpeg: Data? = nil, source: CGImage? = nil) -> AgentView {
    let data = jpeg ?? pointPlainJPEG
    var seen = Sight(jpeg: data, size: pointScreen, words: words, thumb: [])
    if window != nil || !controls.isEmpty || !taskbar.isEmpty {
        seen.controls = ControlList(window: window ?? "", all: controls, taskbar: taskbar)
    }
    return AgentView(jpeg: data, marks: marks, window: window, sight: seen, windows: [], closeUp: nil, source: source)
}

private final class PointPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _clicks: [(point: CGPoint, button: MouseButton, count: Int)] = []
    private var _hovers: [CGPoint] = []
    var clicks: [(point: CGPoint, button: MouseButton, count: Int)] { lock.withLock { _clicks } }
    var hovers: [CGPoint] { lock.withLock { _hovers } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        lock.withLock { _clicks.append((point, button, count)) }
    }
    func hover(_ point: CGPoint) async throws { lock.withLock { _hovers.append(point) } }
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class PointHelper: Helper, @unchecked Sendable {
    private let lock = NSLock()
    private var _lists: HelperLists
    private let _controls: ControlList?
    init(lists: HelperLists = HelperLists(), controls: ControlList? = nil) { _lists = lists; _controls = controls }
    func lists() async throws -> HelperLists { lock.withLock { _lists } }
    func controls() async throws -> ControlList? { _controls }
    func run(_ command: Command) async throws -> String { "Done." }
}

private final class PointSource: @unchecked Sendable {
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

private final class PointLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _bars: [String] = []
    private var _asked: [(step: Step, why: String)] = []
    var bars: [String] { lock.withLock { _bars } }
    var asked: [(step: Step, why: String)] { lock.withLock { _asked } }
    func bar(_ text: String) { lock.withLock { _bars.append(text) } }
    func ask(_ step: Step, _ why: String) { lock.withLock { _asked.append((step, why)) } }
}

private func fastPointTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.open = 0.08; t.openPoll = 0.01
    t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func makePointHand(pc: PointPC, helper: PointHelper? = nil, source: PointSource, log: PointLog = PointLog(), yes: Bool = true) -> AgentHand {
    AgentHand(
        pc: pc, helper: helper,
        on: { log.bar($0) },
        approve: { step, why in log.ask(step, why); return yes },
        lookAt: { _, _ in source.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date(timeIntervalSinceReferenceDate: 1000) },
        timings: fastPointTimings()
    )
}

private func pointStep(_ act: AgentDo, target: String? = nil) -> AgentStep {
    AgentStep(see: "", point: 1, act: act, target: target)
}

private func near(_ a: CGPoint, _ b: CGPoint, slack: CGFloat = 0.0005) -> Bool {
    abs(a.x - b.x) <= slack && abs(a.y - b.y) <= slack
}

// MARK: - Pointing

@Test func pointClicksAtThePlaceFromPictureOne() async throws {
    let pc = PointPC(), log = PointLog()
    let box = norm(320, 288, 320, 144) // middle at 0.375, 0.5
    let before = makePointView(controls: [pointControl(1, "button", "Save", box)])
    let after = makePointView(words: [pointWord(1, "Saved", CGRect(x: 80, y: 60, width: 60, height: 16))], controls: [pointControl(1, "button", "Save", box)], jpeg: jpegOf(pictureWith(CGColor(red: 0.8, green: 0.85, blue: 0.9, alpha: 1))))
    let hand = makePointHand(pc: pc, source: PointSource([before, before, after, after]), log: log)
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 375, y: 500, picture: 1, action: .click, target: "Save")), target: "Save"))
    #expect(result.end == .did)
    #expect(result.say.hasPrefix("Clicked at \"Save\"."))
    #expect(result.changed)
    #expect(result.view?.closeUp != nil)
    #expect(pc.clicks.count == 1)
    #expect(pc.clicks.first?.button == .left && pc.clicks.first?.count == 1)
    #expect(near(try #require(pc.clicks.first?.point), CGPoint(x: 0.375, y: 0.5)))
    #expect(log.bars == ["Click \"Save\""])
}

@Test func pointOnANamedMarkRunsTheNumberedClick() async throws {
    let pc = PointPC()
    let box = CGRect(x: 0.2, y: 0.4, width: 0.1, height: 0.1)
    let before = makePointView([pointMark(7, "button", "Save", box)])
    let after = makePointView([pointMark(7, "button", "Save", box)], words: [pointWord(1, "Saved", CGRect(x: 80, y: 60, width: 60, height: 16))], jpeg: jpegOf(pictureWith(CGColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1))))
    let hand = makePointHand(pc: pc, source: PointSource([before, before, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 250, y: 450, target: "Save")), target: "Save"))
    #expect(result.end == .did)
    #expect(result.say.hasPrefix("Clicked 7, Save."))
    #expect(pc.clicks.count == 1)
    #expect(near(try #require(pc.clicks.first?.point), CGPoint(x: 0.25, y: 0.45)))
}

@Test func pointFromTheCloseUpUsesItsAreaEvenAtTheMovedEdge() async throws {
    let sourceImage = makePicture(width: 1920, height: 1080) { ctx in
        ctx.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
    }
    // (look_close x, y, point x, y, expected whole-screen point)
    let cases: [(Int, Int, Int, Int, CGPoint)] = [
        (500, 500, 250, 750, CGPoint(x: 1.0 / 3 + 0.25 / 3, y: 1.0 / 3 + 0.75 / 3)),
        (1000, 1000, 0, 0, CGPoint(x: 2.0 / 3, y: 2.0 / 3)),
    ]
    for (lx, ly, px, py, expected) in cases {
        let pc = PointPC()
        let view = makePointView(source: sourceImage)
        let hand = makePointHand(pc: pc, source: PointSource([view]))
        _ = try await hand.look()
        let looked = try await hand.perform(pointStep(.lookClose(x: lx, y: ly, mark: nil)))
        #expect(looked.end == .did)
        let closeData = try #require(looked.view?.closeUp)
        let closeImage = try #require(decodedPicture(closeData))
        #expect(closeImage.width == 640 && closeImage.height == 360)
        let result = try await hand.perform(pointStep(.point(AgentPoint(x: px, y: py, picture: 2, target: "Corner")), target: "Corner"))
        #expect(result.end == .did)
        #expect(result.say.hasPrefix("Clicked at \"Corner\"."))
        #expect(pc.clicks.count == 1)
        #expect(near(try #require(pc.clicks.first?.point), expected))
    }
}

@Test func pointFromPictureTwoWithoutACloseUpSaysSo() async throws {
    let pc = PointPC()
    let view = makePointView()
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 100, y: 100, picture: 2, target: "Save")), target: "Save"))
    #expect(result.end == .cant)
    #expect(result.say.contains("no close-up"))
    #expect(pc.clicks.isEmpty)
}

@Test func changedPlaceRefusesAndDistantChangeDoesNot() async throws {
    let blue = CGColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1)
    let red = CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)
    let imageA = makePicture(width: 1280, height: 720) { ctx in
        ctx.setFillColor(CGColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(blue)
        ctx.fill(CGRect(x: 560, y: 320, width: 160, height: 80))
    }
    let imageChanged = makePicture(width: 1280, height: 720) { ctx in
        ctx.setFillColor(CGColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(red)
        ctx.fill(CGRect(x: 560, y: 320, width: 160, height: 80))
    }
    let imageDistant = makePicture(width: 1280, height: 720) { ctx in
        ctx.setFillColor(CGColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(blue)
        ctx.fill(CGRect(x: 560, y: 320, width: 160, height: 80))
        ctx.setFillColor(red)
        ctx.fill(CGRect(x: 1180, y: 660, width: 80, height: 40))
    }
    let jpegA = jpegOf(imageA), jpegChanged = jpegOf(imageChanged), jpegDistant = jpegOf(imageDistant)
    let viewA = makePointView(jpeg: jpegA)
    let viewChanged = makePointView(jpeg: jpegChanged)
    let hand = makePointHand(pc: PointPC(), source: PointSource([viewA, viewChanged]))
    _ = try await hand.look()
    let refused = try await hand.perform(pointStep(.point(AgentPoint(x: 500, y: 500, target: "Square")), target: "Square"))
    #expect(refused.end == .cant)
    #expect(refused.say == "The screen changed at that place. Look at the new picture and point again.")

    let pc2 = PointPC()
    let box = norm(560, 320, 160, 80)
    let control = pointControl(1, "button", "Square", box)
    let before = makePointView(controls: [control], jpeg: jpegA)
    let fresh = makePointView(controls: [control], jpeg: jpegDistant)
    let hand2 = makePointHand(pc: pc2, source: PointSource([before, fresh]))
    _ = try await hand2.look()
    let went = try await hand2.perform(pointStep(.point(AgentPoint(x: 500, y: 500, target: "Square")), target: "Square"))
    #expect(went.end == .did)
    #expect(pc2.clicks.count == 1)
    #expect(near(try #require(pc2.clicks.first?.point), CGPoint(x: 0.5, y: 0.5)))
}

@Test func otherNameRefusesAndGivesTheNumber() async throws {
    let pc = PointPC()
    let saveBox = norm(256, 288, 128, 72)
    let deleteBox = norm(800, 200, 128, 64)
    let view = makePointView([pointMark(7, "button", "Save", saveBox), pointMark(53, "button", "Delete", deleteBox)])
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 250, y: 450, target: "Delete")), target: "Delete"))
    #expect(result.end == .cant)
    #expect(result.say == "That place is \"Save\", not \"Delete\". \"Delete\" is number 53.")
    #expect(pc.clicks.isEmpty)
}

@Test func aControlWithoutANameIsClickedAtOnceAfterTheMouseRestedThere() async throws {
    let pc = PointPC()
    let icon = norm(492, 340, 40, 40)
    let view = makePointView(controls: [pointControl(1, "button", "", icon)], source: pointPlainImage)
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 400, y: 500, target: "the gear icon")), target: "the gear icon"))
    #expect(result.end == .did)
    #expect(result.say.hasPrefix("Clicked at \"the gear icon\"."), "\(result.say)")
    #expect(pc.hovers.count == 1)
    #expect(pc.clicks.count == 1)
}

@Test func aGuessedNameNeverStopsTheClick() async throws {
    let pc = PointPC()
    let icon = norm(492, 340, 40, 40)
    let view = makePointView(controls: [pointControl(1, "button", "maybe: radix trigger", icon)], source: pointPlainImage)
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 400, y: 500, target: "the gear icon")), target: "the gear icon"))
    #expect(result.say.hasPrefix("Clicked at"), "\(result.say)")
    #expect(pc.clicks.count == 1)
}

@Test func aNameThatPopsUpAndSaysSomethingElseStopsTheClick() async throws {
    let pc = PointPC()
    let icon = norm(492, 340, 40, 40)
    let controls = [pointControl(1, "button", "", icon)]
    let before = makePointView(controls: controls, source: pointPlainImage)
    let tip = makePointView(words: [pointWord(1, "Headphones", CGRect(x: 490, y: 390, width: 90, height: 16))], controls: controls, source: pointPlainImage)
    let hand = makePointHand(pc: pc, source: PointSource([before, before, tip]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 400, y: 500, target: "the microphone")), target: "the microphone"))
    #expect(result.say.hasPrefix("Not clicked yet"), "\(result.say)")
    #expect(pc.clicks.isEmpty)
}

@Test func aWindowOrQuestionAppearingDuringHoverGetsNoClick() async throws {
    let before = makePointView(window: "Mail", source: pointPlainImage)
    let dialog = makePointView([pointMark(1, "button", "Cancel", norm(640, 460, 80, 40))],
                               words: [pointWord(1, "Continue?", CGRect(x: 100, y: 120, width: 90, height: 16))],
                               window: "Mail", source: pointPlainImage)
    for after in [makePointView(window: "Calendar", source: pointPlainImage), dialog] {
        let pc = PointPC()
        let hand = makePointHand(pc: pc, source: PointSource([before, before, after]))
        _ = try await hand.look()
        let result = try await hand.perform(pointStep(.point(AgentPoint(x: 400, y: 500, target: "the gear icon"))))
        #expect(result.end == .cant)
        #expect(pc.hovers.count == 1 && pc.clicks.isEmpty)
    }
}

@Test func aPlaceOutsideTheListIsClickedAtOnceAfterTheMouseRestedThere() async throws {
    let pc = PointPC()
    let view = makePointView(source: pointPlainImage)
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 400, y: 500, target: "the gear icon")), target: "the gear icon"))
    #expect(result.end == .did)
    #expect(result.say.hasPrefix("Clicked at \"the gear icon\"."), "\(result.say)")
    #expect(pc.hovers.count == 1)
    #expect(near(try #require(pc.clicks.first?.point), CGPoint(x: 0.4, y: 0.5)))
}

@Test func afterTheQuestionTheSamePlaceInTheCloseUpIsClicked() async throws {
    let pc = PointPC()
    let before = makePointView(source: pointPlainImage)
    let tip = makePointView(words: [pointWord(1, "Headphones", CGRect(x: 490, y: 390, width: 90, height: 16))], source: pointPlainImage)
    let hand = makePointHand(pc: pc, source: PointSource([before, before, tip]))
    _ = try await hand.look()
    let first = try await hand.perform(pointStep(.point(AgentPoint(x: 400, y: 500, target: "the gear icon")), target: "the gear icon"))
    #expect(first.say.hasPrefix("Not clicked yet"), "\(first.say)")
    #expect(first.view?.closeUp != nil)
    #expect(await hand.lastCloseUpArea == AgentCloseUp.fixedArea(around: CGPoint(x: 0.4, y: 0.5)))
    let second = try await hand.perform(pointStep(.point(AgentPoint(x: 500, y: 500, picture: 2, target: "the gear icon")), target: "the gear icon"))
    #expect(second.say.hasPrefix("Clicked at \"the gear icon\"."), "\(second.say)")
    #expect(near(try #require(pc.clicks.first?.point), CGPoint(x: 0.4, y: 0.5)))
}

@Test func passwordAndCaptchaRefuseAtThePoint() async throws {
    let box = norm(400, 300, 300, 60)
    let pc = PointPC()
    let passwordView = makePointView(controls: [pointControl(1, "edit", "Password", box)])
    let passwordHand = makePointHand(pc: pc, source: PointSource([passwordView]))
    _ = try await passwordHand.look()
    let password = try await passwordHand.perform(pointStep(.point(AgentPoint(x: 430, y: 458, target: "Password")), target: "Password"))
    #expect(password.end == .refused)
    #expect(password.say.contains("Passwords are for the owner to type."))
    #expect(pc.clicks.isEmpty)

    let captchaView = makePointView(controls: [pointControl(1, "button", "I'm not a robot", box)])
    let captchaHand = makePointHand(pc: pc, source: PointSource([captchaView]))
    _ = try await captchaHand.look()
    let captcha = try await captchaHand.perform(pointStep(.point(AgentPoint(x: 430, y: 458, target: "I'm not a robot")), target: "I'm not a robot"))
    #expect(captcha.end == .refused)
    #expect(captcha.say.contains("A captcha is for the owner to solve."))
    #expect(pc.clicks.isEmpty)
}

@Test func guardAsksForDeleteOrSendUnderThePointEvenWithAHarmlessTarget() async throws {
    let box = norm(512, 324, 256, 72)
    let place = CGPoint(x: 0.5, y: 0.5)
    let wordBox = CGRect(x: 600, y: 350, width: 80, height: 20)
    for (read, target, expected) in [
        ("Delete", "the blue thing", "This can delete something."),
        ("Send", "the arrow button", "This sends something in your name."),
        ("Save", "Delete", "This can delete something."),
    ] {
        let pc = PointPC(), log = PointLog()
        let view = makePointView(words: [pointWord(1, read, wordBox)], controls: [pointControl(1, "button", "", box)])
        let hand = makePointHand(pc: pc, source: PointSource([view]), log: log, yes: false)
        _ = try await hand.look()
        let result = try await hand.perform(pointStep(.point(AgentPoint(x: 500, y: 500, target: target)), target: target))
        #expect(result.end == .refused, "\(read) / \(target)")
        #expect(log.asked.count == 1, "\(read) / \(target)")
        #expect(log.asked.first?.why == expected, "\(read) / \(target): \(log.asked.first?.why ?? "")")
        #expect(pc.clicks.isEmpty)
    }
}

@Test func approvalThenAChangedPlaceStillClicksNothing() async throws {
    let blue = CGColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1)
    let red = CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)
    let imageA = makePicture(width: 1280, height: 720) { ctx in
        ctx.setFillColor(CGColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(blue)
        ctx.fill(CGRect(x: 560, y: 320, width: 160, height: 80))
    }
    let imageB = makePicture(width: 1280, height: 720) { ctx in
        ctx.setFillColor(CGColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(red)
        ctx.fill(CGRect(x: 560, y: 320, width: 160, height: 80))
    }
    let jpegA = jpegOf(imageA), jpegB = jpegOf(imageB)
    let box = norm(512, 324, 256, 72)
    let wordBox = CGRect(x: 600, y: 350, width: 80, height: 20)
    let view = makePointView(words: [pointWord(1, "Delete", wordBox)], controls: [pointControl(1, "button", "", box)], jpeg: jpegA)
    let changed = makePointView(words: [pointWord(1, "Delete", wordBox)], controls: [pointControl(1, "button", "", box)], jpeg: jpegB)
    let pc = PointPC(), log = PointLog()
    let hand = makePointHand(pc: pc, source: PointSource([view, view, changed]), log: log, yes: true)
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.point(AgentPoint(x: 500, y: 500, target: "the blue thing")), target: "the blue thing"))
    #expect(result.end == .cant)
    #expect(result.say == "The screen changed at that place. Look at the new picture and point again.")
    #expect(log.asked.count == 1)
    #expect(pc.clicks.isEmpty)
}

@Test func openWithANameOnTheScreenSuggestsDoubleClick() async throws {
    for kind in ["list", "cell", "text"] {
        let pc = PointPC()
        let view = makePointView([pointMark(53, kind, "test", norm(380, 350, 400, 16))])
        let helper = PointHelper()
        let hand = makePointHand(pc: pc, helper: helper, source: PointSource([view]))
        _ = try await hand.look()
        let result = try await hand.perform(pointStep(.open("test", fresh: false)))
        #expect(result.end == .cant)
        #expect(result.say == "I could not find an app or game called \"test\" on the PC. \"test\" is on the screen as number 53: double_click it.")
    }
}

// MARK: - List and parsers

@Test func listHasPlacesAndParsersKeepPlainNames() async throws {
    let barBox = CGRect(x: 0.82, y: 0.94, width: 0.03, height: 0.04)
    let view = makePointView([
        pointMark(1, "button", "Save", CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.04)),
        pointMark(2, "switch", "Dark mode", CGRect(x: 0.1, y: 0.2, width: 0.1, height: 0.04), on: false),
        pointMark(3, "text", "Hello", CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.04)),
        pointMark(4, "button", "Speakers", barBox),
    ], controls: [pointControl(9, "button", "Speakers", barBox)], taskbar: [pointControl(9, "button", "Speakers", barBox)], window: "Explorer")
    let text = AgentEyes.list(view)
    #expect(text.contains("1 button Save @150,120"))
    #expect(text.contains("2 switch Dark mode (off) @150,220"))
    #expect(text.contains("3 text Hello @400,320"))
    #expect(text.contains("4 button Speakers (taskbar) @835,960"))
    #expect(text.contains("In front: Explorer."))
    let parsed = AgentDesk.marks(in: text)
    #expect(parsed.map(\.number) == [1, 2, 3, 4])
    #expect(parsed.map(\.kind) == ["button", "switch", "text", "button"])
    #expect(parsed.map(\.name) == ["Save", "Dark mode", "Hello", "Speakers"])
    #expect(parsed.allSatisfy { !$0.name.contains("@") })
    let names = Dictionary(uniqueKeysWithValues: parsed.map { ($0.number, $0.name) })
    #expect(Notes.line(for: .click(mark: 1, double: false, right: false), marks: names) == "click \"Save\"")
    #expect(await AgentRescue.frontTitle(in: text) == "Explorer")

    // A row with details that contain a comma still parses without the place.
    let controls = [
        pointControl(1, "listitem", "test", norm(387, 357, 400, 14)),
        pointControl(2, "edit", "Name", norm(400, 357, 156, 14)),
        pointControl(3, "edit", "Date modified", norm(558, 357, 94, 14)),
        pointControl(4, "edit", "Type", norm(654, 357, 80, 14)),
    ]
    let words = [
        pointWord(1, "test", CGRect(x: 404, y: 358, width: 30, height: 12)),
        pointWord(2, "12/30/2026 11:08 PM", CGRect(x: 560, y: 358, width: 90, height: 12)),
        pointWord(3, "File folder", CGRect(x: 656, y: 358, width: 60, height: 12)),
    ]
    var seen = Sight(jpeg: pointPlainJPEG, size: pointScreen, words: words, thumb: [])
    seen.controls = ControlList(window: "Explorer", all: controls)
    let rowMarks = AgentEyes.marks(for: seen, controls: seen.controls)
    let rowView = AgentView(jpeg: pointPlainJPEG, marks: rowMarks, window: "Explorer", sight: seen)
    let rowList = AgentEyes.list(rowView)
    #expect(rowList.contains("1 list test (12/30/2026 11:08 PM, File folder) @"))
    let rowParsed = AgentDesk.marks(in: rowList)
    #expect(rowParsed.count == 1 && rowParsed[0].kind == "list")
    #expect(rowParsed[0].name.contains("test") && rowParsed[0].name.contains("File folder"))
    #expect(!rowParsed[0].name.contains("@") && !rowParsed[0].name.contains("2026 11:08 PM) @"))
    #expect(rowParsed[0].name.hasSuffix(")"))

    // AgentPopup gets plain names from the same parser.
    let saveList = "3 button Don't Save @300,400"
    let saveMarks = AgentDesk.marks(in: saveList).map { (number: $0.number, name: $0.name) }
    let question = "The PC asks whether to save \"Report\". Ask the owner in one short question, naming the choices."
    let rewritten = AgentPopup.rewriteSaveQuestion(question, marks: saveMarks, ownerWords: "don't save")
    #expect(rewritten?.contains("click number 3, \"Don't Save\"") == true)
    #expect(rewritten?.contains("@") == false)
    #expect(AgentTarget.fits("Send icon", "भेजें"))
}

// MARK: - Look closer

@Test func lookCloseShowsAThirdOfTheScreenAtFullResolutionAndIsNotCounted() async throws {
    let source = makePicture(width: 1920, height: 1080) { ctx in
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
    }
    let view = makePointView(source: source)
    let pc = PointPC()
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(pointStep(.lookClose(x: 500, y: 500, mark: nil)))
    #expect(result.end == .did)
    #expect(!result.changed)
    #expect(result.say == "Looked closer at that place.")
    let closeData = try #require(result.view?.closeUp)
    let closeImage = try #require(decodedPicture(closeData))
    #expect(closeImage.width == 640 && closeImage.height == 360)
    #expect(pc.clicks.isEmpty && pc.hovers.isEmpty)
    #expect(await hand.lastCloseUpArea == AgentCloseUp.fixedArea(around: CGPoint(x: 0.5, y: 0.5)))
    #expect(!AgentOwner.counts(.lookClose(x: nil, y: nil, mark: nil)))
    #expect(AgentOwner.counts(.point(AgentPoint(x: 0, y: 0, target: "x"))))

    // A wider stream keeps a third of the screen, at most 1280 px wide.
    let wide = makePicture(width: 4000, height: 1000) { ctx in
        ctx.setFillColor(CGColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4000, height: 1000))
    }
    let wideView = makePointView(source: wide)
    let wideHand = makePointHand(pc: PointPC(), source: PointSource([wideView]))
    _ = try await wideHand.look()
    let wideResult = try await wideHand.perform(pointStep(.lookClose(x: 500, y: 500, mark: nil)))
    let wideData = try #require(wideResult.view?.closeUp)
    let wideImage = try #require(decodedPicture(wideData))
    #expect(wideImage.width == 1280)
    #expect(wideImage.height < 400)

    // A small picture is never enlarged.
    let small = jpegOf(makePicture(width: 640, height: 360) { ctx in
        ctx.setFillColor(CGColor(red: 0.7, green: 0.7, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
    })
    let smallView = makePointView(jpeg: small)
    let smallHand = makePointHand(pc: PointPC(), source: PointSource([smallView]))
    _ = try await smallHand.look()
    let smallResult = try await smallHand.perform(pointStep(.lookClose(x: 500, y: 500, mark: nil)))
    let smallData = try #require(smallResult.view?.closeUp)
    let smallImage = try #require(decodedPicture(smallData))
    #expect(smallImage.width < 640)
    #expect(smallImage.width <= 300)
}

// MARK: - Reading the act call

@Test func actReadsPointAndLookClose() throws {
    let pointCall = try AgentTalk.read("act", ["see": "desktop", "do": "click", "x": "500", "y": "250", "target": "Save"])
    guard case .act(let clicked) = pointCall else { Issue.record("not an act"); return }
    #expect(clicked.act == .point(AgentPoint(x: 500, y: 250, picture: 1, action: .click, target: "Save")))
    #expect(clicked.target == "Save")
    for (kind, action) in [("double_click", AgentPoint.Action.double), ("right_click", .right), ("hover", .hover)] {
        let call = try AgentTalk.read("act", ["see": "desktop", "do": kind, "x": "100", "y": "200", "picture": "2", "target": "Thing"])
        guard case .act(let step) = call else { Issue.record("not an act"); return }
        #expect(step.act == .point(AgentPoint(x: 100, y: 200, picture: 2, action: action, target: "Thing")))
    }
    // A mark wins when both are given.
    let both = try AgentTalk.read("act", ["see": "desktop", "do": "click", "mark": "7", "x": "100", "y": "200", "target": "Thing"])
    guard case .act(let markStep) = both else { Issue.record("not an act"); return }
    #expect(markStep.act == .click(mark: 7, double: false, right: false))
    // target is needed with x and y.
    #expect(throws: PilotError.self) {
        _ = try AgentTalk.read("act", ["see": "desktop", "do": "click", "x": "100", "y": "200"])
    }
    #expect(throws: PilotError.self) {
        _ = try AgentTalk.read("act", ["see": "desktop", "do": "click", "x": "1001", "y": "200", "target": "Thing"])
    }
    // look_close with x and y, or with a mark; mark wins.
    let look = try AgentTalk.read("act", ["see": "desktop", "do": "look_close", "x": "250", "y": "750"])
    guard case .act(let lookStep) = look else { Issue.record("not an act"); return }
    #expect(lookStep.act == .lookClose(x: 250, y: 750, mark: nil))
    let lookMark = try AgentTalk.read("act", ["see": "desktop", "do": "look_close", "mark": "4", "x": "1", "y": "2"])
    guard case .act(let markLook) = lookMark else { Issue.record("not an act"); return }
    #expect(markLook.act == .lookClose(x: nil, y: nil, mark: 4))
}

@Test func aPointWaitingForACloseUpSkipsTheFollowingKeys() async throws {
    let row = pointMark(4, "list", "Invoice May", norm(100, 300, 700, 40))
    let view = makePointView([row], window: "Mail", source: pointPlainImage)
    let pc = PointPC(), log = PointLog()
    let hand = makePointHand(pc: pc, source: PointSource([view]), log: log)
    _ = try await hand.look()
    let point = AgentPoint(x: 609, y: 444, target: "the bin at the end of the mail Invoice May")
    let enter = try #require(KeyPress("enter"))
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .point(point), then: [.press(enter)]))
    #expect(result.end == .cant)
    #expect(result.say.contains("Not clicked yet") && result.say.contains("2. Skipped."))
    #expect(result.view?.closeUp != nil)
    #expect(pc.clicks.isEmpty && log.bars.count == 1)
}

@Test func aPointOpeningAnotherWindowStopsBeforeTyping() async throws {
    let mark = pointMark(7, "button", "Details", norm(256, 288, 128, 72))
    let before = makePointView([mark], window: "Mail")
    let after = makePointView(window: "Calendar")
    let pc = PointPC(), log = PointLog()
    let hand = makePointHand(pc: pc, source: PointSource([before, before, after]), log: log)
    _ = try await hand.look()
    let point = AgentPoint(x: 250, y: 450, target: "Details")
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .point(point),
                                                  then: [.type("hello", mark: nil, enter: false)]))
    #expect(result.end == .cant)
    #expect(result.say.contains("2. Skipped."))
    #expect(pc.clicks.count == 1 && log.bars.count == 1)
}

@Test func aPartOfARowIsClickedAtItsOwnPlaceNotAtTheRow() async throws {
    let row = pointMark(4, "list", "Invoice May", norm(100, 300, 700, 40))
    let view = makePointView([row], window: "Mail", source: pointPlainImage)
    let pc = PointPC()
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    let bin = AgentPoint(x: Int(780.0 / 1.28), y: Int(320.0 / 0.72), target: "the bin at the end of the mail Invoice May")
    let first = try await hand.perform(pointStep(.point(bin)))
    #expect(first.say.hasPrefix("Not clicked yet: this is too small to be sure."), "\(first.say)")
    #expect(pc.clicks.isEmpty)
    let area = AgentCloseUp.fixedArea(around: CGPoint(x: Double(bin.x) / 1000, y: Double(bin.y) / 1000))
    let near = AgentPoint(x: Int(((780.0 / 1280 - area.minX) / area.width * 1000).rounded()),
                          y: Int(((320.0 / 720 - area.minY) / area.height * 1000).rounded()), picture: 2, target: bin.target)
    let second = try await hand.perform(pointStep(.point(near)))
    #expect(second.end == .did, "\(second.say)")
    let click = try #require(pc.clicks.first)
    #expect(abs(click.point.x * 1280 - 780) < 1.5 && abs(click.point.y * 720 - 320) < 1.5, "\(click)")
}

@Test func aPlaceThatAlwaysMovesCanBeClickedTheSecondTime() async throws {
    let views = [0.1, 0.4, 0.7, 0.2, 0.9].map { shade in
        let image = pictureWith(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
        return makePointView([], window: "Player", jpeg: jpegOf(image), source: image)
    }
    let pc = PointPC()
    let hand = makePointHand(pc: pc, source: PointSource(views))
    _ = try await hand.look()
    let first = try await hand.perform(pointStep(.point(AgentPoint(x: 500, y: 500, target: "the video"))))
    #expect(first.end == .cant && first.say == AgentHand.changedPointSays)
    let second = try await hand.perform(pointStep(.point(AgentPoint(x: 505, y: 500, target: "the video"))))
    #expect(second.say != AgentHand.changedPointSays, "\(second.say)")
}

// MARK: - Number and place together

@Test func aNumberAndAPlaceMustMeanTheSameThing() async throws {
    let view = makePointView([pointMark(1, "button", "Share", norm(100, 100, 60, 30)), pointMark(2, "button", "Rename", norm(200, 100, 60, 30)),
                              pointMark(3, "button", "button without a name", norm(300, 100, 24, 24)),
                              pointMark(4, "button", "button without a name", norm(340, 100, 24, 24))])
    let hand = makePointHand(pc: PointPC(), source: PointSource([view]))
    func place(_ x: Int, _ target: String) -> AgentPoint { AgentPoint(x: x, y: 158, target: target) }
    let one = AgentDo.click(mark: 1, double: false, right: false)
    #expect(await hand.checkPlace(place(100, "Share"), for: one, in: view) == .fits)
    #expect(await hand.checkPlace(place(180, "Share"), for: one, in: view) == .fits)
    guard case .clash(let why) = await hand.checkPlace(place(180, "Rename"), for: one, in: view) else { Issue.record("clicked"); return }
    #expect(why.contains("number 1, \"Share\"") && why.contains("number 2, \"Rename\""))
    guard case .clash = await hand.checkPlace(place(180, "Rename"), for: one, in: view) else { Issue.record("clicked"); return }
    // Without a name, repeating the same number still confirms it.
    #expect(await hand.checkPlace(place(180, ""), for: one, in: view) == .fits)
    let similar = makePointView([pointMark(1, "button", "Save", norm(100, 100, 60, 30)),
                                 pointMark(2, "button", "Save As", norm(200, 100, 60, 30))])
    guard case .clash = await hand.checkPlace(place(180, "Save As"), for: one, in: similar) else { Issue.record("clicked Save"); return }
    // Without a name only the picture tells which one it is.
    let three = AgentDo.click(mark: 3, double: false, right: false)
    #expect(await hand.checkPlace(place(244, "bin icon"), for: three, in: view) == .use(.point(place(244, "bin icon"))))
    guard case .clash = await hand.checkPlace(place(244, "button without a name"), for: three, in: view) else { Issue.record("clicked"); return }
}

@Test func aBrokenPlaceBesideANumberIsLeftOut() throws {
    func step(_ more: [String: String]) throws -> AgentStep? {
        guard case .act(let step) = try AgentTalk.read("act", ["see": "x", "do": "click", "mark": "7", "target": "Save"].merging(more) { $1 }) else { return nil }
        return step
    }
    #expect(try step(["x": "100", "y": "200"])?.place == AgentPoint(x: 100, y: 200, target: "Save"))
    #expect(try step([:])?.place == nil)
    #expect(try step(["x": "100"])?.place == nil)
    #expect(try step(["x": "5000", "y": "2"])?.place == nil)
}

@Test func theLabelUnderTheMouseCountsForTheSafetyQuestion() async throws {
    let icon = norm(492, 340, 40, 40), place = CGPoint(x: 0.4, y: 0.5)
    let plain = makePointView(controls: [pointControl(1, "button", "", icon)], source: pointPlainImage)
    let label = makePointView(words: [pointWord(1, "Delete", CGRect(x: 500, y: 390, width: 50, height: 14))],
                              controls: [pointControl(1, "button", "", icon)], source: pointPlainImage)
    #expect(AgentHand.poppedUp(at: place, before: plain, after: label) == "Delete")
    // The same place again, once as before and once as the whole screen's numbers with picture 2.
    for picture in [1, 2] {
        let pc = PointPC(), log = PointLog()
        let hand = makePointHand(pc: pc, source: PointSource([plain, plain, label]), log: log)
        _ = try await hand.look()
        let aim = pointStep(.point(AgentPoint(x: 400, y: 500, target: "the round icon")), target: "the round icon")
        #expect(try await hand.perform(aim).end == .did)
        #expect(pc.clicks.isEmpty)
        if picture == 2 {
            // The same numbers for the close-up could mean its neighbour: nothing is clicked before that is clear.
            let unclear = try await hand.perform(pointStep(.point(AgentPoint(x: 400, y: 500, picture: 2, target: "the round icon")), target: "the round icon"))
            #expect(unclear.say.hasPrefix("Not clicked yet: these are the numbers of the whole screen."))
            #expect(pc.clicks.isEmpty)
        }
        _ = try await hand.perform(aim)
        #expect(log.asked.contains { $0.why == "This can delete something." })
        #expect(pc.clicks.count == 1)
        #expect(near(try #require(pc.clicks.first?.point), place))
    }
}

@Test func aNamelessIconAsksForTheWordsAroundIt() async throws {
    // Too big for a close-up, without a name, "Delete" written beside it.
    let icon = norm(610, 330, 60, 60)
    let view = makePointView([pointMark(4, "button", "button without a name", icon)],
                             words: [pointWord(1, "Delete", CGRect(x: 676, y: 352, width: 50, height: 16))],
                             controls: [pointControl(1, "button", "", icon)], source: pointPlainImage)
    let pc = PointPC(), log = PointLog()
    let hand = makePointHand(pc: pc, source: PointSource([view]), log: log, yes: false)
    _ = try await hand.look()
    _ = try await hand.perform(pointStep(.point(AgentPoint(x: 500, y: 500, target: "the red icon")), target: "the red icon"))
    #expect(log.asked.map(\.why) == ["This can delete something."])
    #expect(pc.clicks.isEmpty)
}

@Test func anOldClashDoesNotCountForAnotherThing() async throws {
    func view(_ name: String) -> AgentView {
        makePointView([pointMark(7, "button", name, norm(100, 100, 60, 30)), pointMark(8, "button", "Cancel", norm(900, 345, 80, 30))])
    }
    let hand = makePointHand(pc: PointPC(), source: PointSource([view("Share")]))
    let seven = AgentDo.click(mark: 7, double: false, right: false), far = AgentPoint(x: 734, y: 500, target: "the button")
    guard case .clash = await hand.checkPlace(far, for: seven, in: view("Share")) else { Issue.record("clicked"); return }
    guard case .clash = await hand.checkPlace(far, for: seven, in: view("Save")) else { Issue.record("clicked Save"); return }
}

@Test func aHairBesideTheNamedButtonStillMeansIt() async throws {
    let pc = PointPC(), save = norm(870, 565, 60, 22)
    let view = makePointView([pointMark(9, "button", "Save", save), pointMark(10, "button", "Cancel", norm(936, 565, 60, 22))], source: pointPlainImage)
    let hand = makePointHand(pc: pc, source: PointSource([view]))
    _ = try await hand.look()
    #expect(try await hand.perform(pointStep(.point(AgentPoint(x: 700, y: 778, target: "Save button")), target: "Save button")).end == .did)
    #expect(near(try #require(pc.clicks.first?.point), CGPoint(x: save.midX, y: save.midY), slack: 0.003))
}

/// "Don't save it" goes without a question for one window; the next one in the same job is asked about.
@Test func dontSaveCountsForOneWindowOnly() async throws {
    func dialog(_ file: String) -> AgentView {
        makePointView([pointMark(1, "button", "Save", norm(400, 400, 80, 30)), pointMark(2, "button", "Don't Save", norm(500, 400, 110, 30)),
                       pointMark(3, "button", "Cancel", norm(630, 400, 80, 30))],
                      words: [pointWord(1, "Do you want to save changes to \(file)?", CGRect(x: 400, y: 340, width: 330, height: 18)),
                              pointWord(2, "Save", CGRect(x: 420, y: 407, width: 40, height: 16)),
                              pointWord(3, "Don't Save", CGRect(x: 515, y: 407, width: 80, height: 16)),
                              pointWord(4, "Cancel", CGRect(x: 645, y: 407, width: 50, height: 16))], source: pointPlainImage)
    }
    let pc = PointPC(), log = PointLog()
    let hand = makePointHand(pc: pc, source: PointSource([dialog("Untitled")]), log: log, yes: false)
    _ = try await hand.look()
    let step = AgentStep(see: "", point: 1, act: .click(mark: 2, double: false, right: false), target: "Don't Save", ownerSaidNotToSave: true)
    _ = try await hand.perform(step)
    #expect(log.asked.isEmpty)
    #expect(pc.clicks.count == 1)
    // Another file's window later in the same job.
    let click = Step(say: "Click \"Don't Save\"", move: .click(CGPoint(x: 0.434, y: 0.576), .left, count: 1, on: "Don't Save"), risk: nil, note: nil)
    let pass = try await hand.guardStep(click, view: dialog("report.docx"))
    #expect(pass.end?.end == .refused)
    #expect(log.asked.map(\.why) == [Guard.discardAsk])
    #expect(pc.clicks.count == 1)
}

@Test func movementAtTheVeryEdgeOfTheScreenIsReadWithoutACrash() throws {
    func corners(_ shade: CGFloat) -> CGImage {
        makePicture(width: 1280, height: 720) { ctx in
            ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
            ctx.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
            for (x, y) in [(0, 0), (1240, 0), (0, 680), (1240, 680)] { ctx.fill(CGRect(x: x, y: y, width: 40, height: 40)) }
        }
    }
    #expect(AgentPeek.motion(corners(0.1), corners(0.9)) != nil)
}
