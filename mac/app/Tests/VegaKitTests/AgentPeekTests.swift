import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let peekScreen = CGSize(width: 1280, height: 720)
private let fieldBox = CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.08)

private func cg(_ box: CGRect) -> CGRect {
    CGRect(x: box.minX * 1280, y: (1 - box.minY - box.height) * 720, width: box.width * 1280, height: box.height * 720)
}

private func makeImage(_ draw: (CGContext) -> Void = { _ in }) -> CGImage {
    let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: 0.93, green: 0.93, blue: 0.93, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    draw(context)
    return context.makeImage()!
}

private func drawField(_ context: CGContext, border: CGFloat = 1) {
    let r = cg(fieldBox)
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(r)
    context.setStrokeColor(red: 0.55, green: 0.55, blue: 0.55, alpha: 1)
    context.setLineWidth(border)
    context.stroke(r)
}

private func drawPage(_ context: CGContext) {
    drawField(context)
    // Some page content outside the field.
    context.setFillColor(red: 0.25, green: 0.25, blue: 0.3, alpha: 1)
    context.fill(CGRect(x: 80, y: 520, width: 260, height: 22))
}

private func baseImage(focusRing: Bool = false, interior: Bool = false) -> CGImage {
    makeImage { context in
        drawPage(context)
        if focusRing {
            context.setStrokeColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)
            context.setLineWidth(3)
            context.stroke(cg(fieldBox).insetBy(dx: 1.5, dy: 1.5))
        }
        if interior {
            context.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
            context.fill(cg(fieldBox.insetBy(dx: 0.05, dy: 0.02)))
        }
    }
}

private func changedImage(rect: CGRect) -> CGImage {
    makeImage { context in
        drawPage(context)
        context.setFillColor(red: 0.15, green: 0.45, blue: 0.75, alpha: 1)
        context.fill(rect)
    }
}

private func makeView(_ image: CGImage, jpeg: String, marks: [AgentMark] = [], words: [String] = [], window: String? = nil,
                      controls: [Control] = []) -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    var seen = Sight(jpeg: Data(jpeg.utf8), size: peekScreen, words: list, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen, windows: [], closeUp: nil, source: image)
}

private func mark(_ number: Int, _ kind: String = "button", _ name: String = "", x: CGFloat = 0.2, y: CGFloat = 0.4,
                  w: CGFloat = 0.1, h: CGFloat = 0.1) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h))
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _n = 0
    func bump() { lock.withLock { _n += 1 } }
    var n: Int { lock.withLock { _n } }
    func reset() { lock.withLock { _n = 0 } }
}

private final class LookSequence: @unchecked Sendable {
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

private final class FrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var image: CGImage
    private var view: AgentView
    init(_ image: CGImage, _ view: AgentView) { self.image = image; self.view = view }
    func set(_ image: CGImage, _ view: AgentView) { lock.withLock { self.image = image; self.view = view } }
    func get() -> (CGImage, AgentView) { lock.withLock { (image, view) } }
}

private final class StartTime: @unchecked Sendable {
    private let lock = NSLock()
    private var start: Date?
    func begin() { lock.withLock { start = Date() } }
    var elapsed: Double { lock.withLock { start.map { Date().timeIntervalSince($0) } ?? -1 } }
}

private final class PeekWorld: @unchecked Sendable {
    let looks = Counter()
    let peeks = Counter()
    private let frame: @Sendable () -> (CGImage, AgentView)
    private let lock = NSLock()
    private var _lookTimes: [TimeInterval] = []
    var lookTimes: [TimeInterval] { lock.withLock { _lookTimes } }
    init(_ box: FrameBox) { frame = { box.get() } }
    init(_ frame: @escaping @Sendable () -> (CGImage, AgentView)) { self.frame = frame }
    func look() -> AgentView {
        let now = Date().timeIntervalSinceReferenceDate
        lock.withLock { _lookTimes.append(now) }
        looks.bump()
        return frame().1
    }
    func peek() -> CGImage {
        peeks.bump()
        return frame().0
    }
    func reset() {
        looks.reset(); peeks.reset()
        lock.withLock { _lookTimes.removeAll() }
    }
}

private final class HandPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    var onClick: (@Sendable () -> Void)?
    var onHover: (@Sendable () -> Void)?
    private func note(_ text: String) { lock.withLock { _acts.append(text) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        note(String(format: "click %.2f,%.2f %@ x%d", point.x, point.y, button.rawValue, count))
        onClick?()
    }
    func hover(_ point: CGPoint) async throws {
        note(String(format: "hover %.2f,%.2f", point.x, point.y))
        onHover?()
    }
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {
        note(String(format: "drag %.2f,%.2f -> %.2f,%.2f", a.x, a.y, b.x, b.y))
    }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {
        note(String(format: "scroll %@ %d at %.2f,%.2f", down ? "down" : "up", notches, point.x, point.y))
    }
    func type(_ text: String) async throws { note("type \(text)") }
    func press(_ keys: KeyPress) async throws { note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private func peekTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.5; t.settlePoll = 0.01
    t.peekPoll = 0.01; t.peekCalm = 0.02; t.peekStill = 0.03; t.peekLoad = 0.05; t.peekChange = 0.1
    t.settleQuick = 0.15
    t.hover = 0.001; t.repeatKey = 0.001
    return t
}

private func makeHand(world: PeekWorld, pc: HandPC = HandPC(), timings: AgentHand.Timings = peekTimings(),
                      peek: (@Sendable (any PC) async throws -> CGImage?)? = nil) -> AgentHand {
    AgentHand(
        pc: pc, helper: nil,
        on: { _ in },
        approve: { _, _ in true },
        lookAt: { _, _ in world.look() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date() },
        timings: timings,
        peek: peek ?? { _ in world.peek() }
    )
}

private func step(_ act: AgentDo) -> AgentStep { AgentStep(see: "", point: 1, act: act) }

private func seconds(_ d: Duration) -> Double {
    Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

// MARK: AgentPeek itself

@Test func AgentPeekSameIgnoresCaretClockAndNoise() {
    let plain = baseImage()
    let caret = makeImage { context in
        drawPage(context)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 380, y: 360, width: 2, height: 18))
    }
    let clock = makeImage { context in
        drawPage(context)
        context.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 1110, y: 8, width: 90, height: 26))
    }
    let noisy = makeImage { context in
        drawPage(context)
        context.setFillColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 0.08)
        for i in 0..<2500 {
            let x = CGFloat((i * 7919) % 1280), y = CGFloat((i * 104729) % 720)
            context.fill(CGRect(x: x, y: y, width: 2, height: 2))
        }
    }
    #expect(AgentPeek.same(plain, plain))
    #expect(AgentPeek.same(plain, caret))
    #expect(AgentPeek.same(plain, clock))
    #expect(AgentPeek.same(plain, noisy))
    #expect(AgentPeek.calm(plain, noisy))
    #expect(!AgentPeek.same(plain, changedImage(rect: CGRect(x: 500, y: 300, width: 120, height: 80))))
    #expect(!AgentPeek.calm(plain, changedImage(rect: CGRect(x: 500, y: 300, width: 120, height: 80))))
}

@Test func AgentPeekSamePlaceChecksTheBoxWithAMargin() {
    let plain = baseImage()
    let inside = makeImage { context in
        drawPage(context)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        let r = cg(fieldBox)
        context.fill(CGRect(x: r.midX - 4, y: r.midY - 4, width: 8, height: 8))
    }
    let outside = makeImage { context in
        drawPage(context)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 900, y: 500, width: 30, height: 30))
    }
    #expect(AgentPeek.samePlace(plain, plain, box: fieldBox))
    #expect(!AgentPeek.samePlace(plain, inside, box: fieldBox))
    #expect(AgentPeek.samePlace(plain, outside, box: fieldBox))
}

@Test func AgentPeekFocusOnlyAllowsRingButNotInteriorOrElsewhere() {
    let plain = baseImage()
    #expect(AgentPeek.focusOnly(plain, baseImage(focusRing: true), box: fieldBox))
    #expect(!AgentPeek.focusOnly(plain, baseImage(interior: true), box: fieldBox))
    #expect(!AgentPeek.focusOnly(plain, changedImage(rect: CGRect(x: 700, y: 400, width: 100, height: 60)), box: fieldBox))
    #expect(AgentPeek.sameOutside(plain, baseImage(focusRing: true), box: fieldBox))
    #expect(!AgentPeek.sameOutside(plain, changedImage(rect: CGRect(x: 700, y: 400, width: 100, height: 60)), box: fieldBox))
}

// MARK: AgentHand with peeks

@Test func clickWithPeeksHasNoLookBeforeAndOneAfter() async throws {
    let imageA = baseImage()
    let imageB = changedImage(rect: CGRect(x: 700, y: 450, width: 200, height: 90))
    let m = mark(7, "menu", "Open")
    let before = makeView(imageA, jpeg: "a", marks: [m], window: "Notes")
    let after = makeView(imageB, jpeg: "b", marks: [m], words: ["Saved"], window: "Notes")
    let box = FrameBox(imageA, before)
    let world = PeekWorld(box)
    let pc = HandPC()
    pc.onClick = { box.set(imageB, after) }
    let hand = makeHand(world: world, pc: pc)
    _ = try await hand.look()
    world.reset()
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .did)
    #expect(world.looks.n == 1)
    #expect(world.peeks.n > 0)
    #expect(pc.acts.count == 1 && pc.acts[0].hasPrefix("click"))
}

@Test func changedScreenBeforeStepTakesAFullLookStart() async throws {
    let imageA = baseImage()
    let imageB = changedImage(rect: CGRect(x: 100, y: 100, width: 300, height: 200))
    let imageC = changedImage(rect: CGRect(x: 700, y: 450, width: 200, height: 90))
    let old = mark(7, "menu", "Open", x: 0.2, y: 0.4, w: 0.1, h: 0.1)
    let moved = mark(7, "menu", "Open", x: 0.3, y: 0.4, w: 0.1, h: 0.1)
    let before = makeView(imageA, jpeg: "a", marks: [old], window: "Notes")
    let fresh = makeView(imageB, jpeg: "b", marks: [moved], window: "Notes")
    let after = makeView(imageC, jpeg: "c", marks: [moved], words: ["Saved"], window: "Notes")
    let box = FrameBox(imageA, before)
    let world = PeekWorld(box)
    let pc = HandPC()
    pc.onClick = { box.set(imageC, after) }
    let hand = makeHand(world: world, pc: pc)
    _ = try await hand.look()
    world.reset()
    box.set(imageB, fresh)
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .did)
    #expect(world.looks.n == 2)
    #expect(pc.acts.count == 1 && pc.acts[0].contains("0.35,0.45"))
}

@Test func newDialogBetweenLookAndStepIsCaught() async throws {
    let imageA = baseImage()
    let imageB = changedImage(rect: CGRect(x: 100, y: 100, width: 400, height: 300))
    let m = mark(7, "menu", "Open")
    let before = makeView(imageA, jpeg: "a", marks: [m], window: "Mail")
    let fresh = makeView(imageB, jpeg: "b", marks: [m], window: "Bank")
    let box = FrameBox(imageA, before)
    let world = PeekWorld(box)
    let pc = HandPC()
    let hand = makeHand(world: world, pc: pc)
    _ = try await hand.look()
    world.reset()
    box.set(imageB, fresh)
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .cant)
    #expect(pc.acts.isEmpty)
    #expect(world.looks.n == 1)
}

@Test func passwordFieldAfterClickIsRefused() async throws {
    let imageA = baseImage()
    let imageB = baseImage(interior: true)
    let field = mark(5, "field", "Name", x: fieldBox.minX, y: fieldBox.minY, w: fieldBox.width, h: fieldBox.height)
    let secret = AgentMark(number: 5, kind: "password", name: "Password", box: fieldBox)
    let before = makeView(imageA, jpeg: "a", marks: [field], window: "Form")
    let focused = makeView(imageB, jpeg: "b", marks: [secret], window: "Form")
    let box = FrameBox(imageA, before)
    let world = PeekWorld(box)
    let pc = HandPC()
    pc.onClick = { box.set(imageB, focused) }
    let hand = makeHand(world: world, pc: pc)
    _ = try await hand.look()
    world.reset()
    let result = try await hand.perform(step(.type("hello", mark: 5, enter: false)))
    #expect(result.end == .refused)
    #expect(result.say.contains("Passwords are for the owner to type"))
    #expect(pc.acts.count == 1 && pc.acts[0].hasPrefix("click"))
    #expect(world.looks.n == 1)
}

@Test func focusRingAfterClickUsesTheEarlierView() async throws {
    let imageA = baseImage()
    let imageB = baseImage(focusRing: true)
    let field = mark(5, "field", "Name", x: fieldBox.minX, y: fieldBox.minY, w: fieldBox.width, h: fieldBox.height)
    let before = makeView(imageA, jpeg: "a", marks: [field], window: "Form")
    let focused = makeView(imageB, jpeg: "b", marks: [field], window: "Form")
    let box = FrameBox(imageA, before)
    let world = PeekWorld(box)
    let pc = HandPC()
    pc.onClick = { box.set(imageB, focused) }
    let hand = makeHand(world: world, pc: pc)
    _ = try await hand.look()
    world.reset()
    let result = try await hand.perform(step(.type("hi", mark: 5, enter: false)))
    #expect(result.end == .did)
    #expect(pc.acts.contains { $0 == "type hi" })
    // No full look before the step and none after the click: only the settling look.
    #expect(world.looks.n == 1)
}

@Test func fillWithMouseReusesTheEarlierViewAfterFocusRing() async throws {
    let imageA = baseImage()
    let imageB = baseImage(focusRing: true)
    let field = mark(5, "field", "Name", x: fieldBox.minX, y: fieldBox.minY, w: fieldBox.width, h: fieldBox.height)
    let before = makeView(imageA, jpeg: "a", marks: [field], window: "Form")
    let focused = makeView(imageB, jpeg: "b", marks: [field], window: "Form")
    let box = FrameBox(imageA, before)
    let world = PeekWorld(box)
    let pc = HandPC()
    pc.onClick = { box.set(imageB, focused) }
    let hand = makeHand(world: world, pc: pc)
    _ = try await hand.look()
    world.reset()
    let result = try await hand.perform(step(.fill("hello", mark: 5)))
    #expect(result.end == .did)
    #expect(pc.acts == ["click 0.30,0.24 left x1", "press ctrl+a", "type hello"])
    #expect(world.looks.n == 1)
}

@Test func menuAnimationIsCompleteInTheFinalView() async throws {
    let plain = baseImage()
    let before = makeView(plain, jpeg: "a", marks: [mark(3, "menu", "Open")], window: "App")
    let fullImage = makeImage { context in
        drawField(context)
        context.setFillColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1)
        context.fill(CGRect(x: 100, y: 200, width: 260, height: 260))
    }
    let fullView = makeView(fullImage, jpeg: "full", marks: [
        mark(10, "menu", "One"), mark(11, "menu", "Two"), mark(12, "menu", "Three"),
    ], window: "App")
    let start = StartTime()
    let world = PeekWorld {
        let t = start.elapsed
        if t < 0 { return (plain, before) }
        if t < 0.22 {
            let height = 40 + 220 * (t / 0.22)
            let image = makeImage { context in
                drawField(context)
                context.setFillColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1)
                context.fill(CGRect(x: 100, y: 460 - height, width: 260, height: height))
            }
            return (image, makeView(image, jpeg: "part", marks: [mark(10, "menu", "One")], window: "App"))
        }
        return (fullImage, fullView)
    }
    let pc = HandPC()
    pc.onClick = { start.begin() }
    var t = peekTimings()
    t.settleAll = 1.0
    t.peekCalm = 0.04
    t.peekStill = 0.12
    t.peekChange = 0.6
    let hand = makeHand(world: world, pc: pc, timings: t)
    _ = try await hand.look()
    world.reset()
    let result = try await hand.perform(step(.click(mark: 3, double: false, right: false)))
    #expect(result.end == .did)
    #expect(world.looks.n == 1)
    #expect(result.view?.marks.map(\.name) == ["One", "Two", "Three"])
}

@Test func loadingPageIsReadAfterCalmAndNotTooOften() async throws {
    let imageA = baseImage()
    let loadingImage = changedImage(rect: CGRect(x: 400, y: 300, width: 400, height: 100))
    let loadedImage = changedImage(rect: CGRect(x: 400, y: 300, width: 400, height: 140))
    let m = mark(1, "button", "Buy", x: 0.2, y: 0.4, w: 0.1, h: 0.06)
    let before = makeView(imageA, jpeg: "a", marks: [m], window: "Shop")
    let loading = makeView(loadingImage, jpeg: "loading", marks: [m], words: ["Loading"], window: "Shop")
    let loaded = makeView(loadedImage, jpeg: "loaded", marks: [m], words: ["Done"], window: "Shop")
    let start = StartTime()
    let world = PeekWorld {
        let t = start.elapsed
        if t < 0 { return (imageA, before) }
        if t < 0.35 { return (loadingImage, loading) }
        return (loadedImage, loaded)
    }
    let pc = HandPC()
    pc.onClick = { start.begin() }
    var t = peekTimings()
    t.settleAll = 0.2
    t.settleSlow = 1.2
    t.peekStill = 0.03
    t.peekLoad = 0.05
    t.peekChange = 0.3
    let hand = makeHand(world: world, pc: pc, timings: t)
    _ = try await hand.look()
    world.reset()
    let result = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
    #expect(result.end == .did)
    #expect(result.view?.sight.words.map(\.text) == ["Done"])
    let times = world.lookTimes
    if times.count > 1 {
        for i in 1..<times.count {
            #expect(times[i] - times[i - 1] >= 0.04)
        }
    }
}

@Test func playingFilmDoesNotHang() async throws {
    let imageA = baseImage()
    let m = mark(2, "menu", "Play")
    let before = makeView(imageA, jpeg: "a", marks: [m], window: "Video")
    let start = StartTime()
    let world = PeekWorld {
        let t = start.elapsed
        if t < 0 { return (imageA, before) }
        let on = Int(t * 200) % 2 == 0
        let image = makeImage { context in
            context.setFillColor(gray: on ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        }
        let view = makeView(image, jpeg: on ? "f0" : "f1", marks: [m], window: "Video")
        return (image, view)
    }
    let pc = HandPC()
    pc.onClick = { start.begin() }
    var t = peekTimings()
    t.settleAll = 0.3
    t.peekChange = 0.1
    let hand = makeHand(world: world, pc: pc, timings: t)
    _ = try await hand.look()
    world.reset()
    let clock = ContinuousClock()
    let started = clock.now
    let result = try await hand.perform(step(.click(mark: 2, double: false, right: false)))
    let elapsed = seconds(clock.now - started)
    #expect(result.end == .did)
    #expect(world.looks.n == 1)
    #expect(elapsed < 6.0)
}

@Test func nothingChangesUsesTheTimeLimits() async throws {
    let image = baseImage()
    let m = mark(2, "menu", "Open")
    let view = makeView(image, jpeg: "a", marks: [m], window: "App")
    let box = FrameBox(image, view)
    let world = PeekWorld(box)
    let pc = HandPC()
    var t = peekTimings()
    t.settleAll = 0.5
    t.settleQuick = 0.15
    t.peekStill = 0.03
    let hand = makeHand(world: world, pc: pc, timings: t)
    _ = try await hand.look()
    world.reset()
    let clock = ContinuousClock()
    var started = clock.now
    let click = try await hand.perform(step(.click(mark: 2, double: false, right: false)))
    let clickTime = seconds(clock.now - started)
    #expect(click.end == .did)
    #expect(world.looks.n == 1)
    #expect(clickTime >= 0.45)

    world.reset()
    started = clock.now
    let key = try await hand.perform(step(.press(KeyPress("a")!, times: 1)))
    let keyTime = seconds(clock.now - started)
    #expect(key.end == .did)
    #expect(world.looks.n == 1)
    #expect(keyTime >= 0.035)
    #expect(keyTime < clickTime)

    world.reset()
    started = clock.now
    let hover = try await hand.perform(step(.hover(mark: 2)))
    let hoverTime = seconds(clock.now - started)
    #expect(hover.end == .did)
    #expect(world.looks.n == 1)
    #expect(hoverTime < clickTime)
}

@Test func fallbackWithoutPeekingTakesTheSameLooksAsBefore() async throws {
    let imageA = baseImage()
    let imageB = changedImage(rect: CGRect(x: 700, y: 450, width: 200, height: 90))
    let old = mark(7, "menu", "Open")
    let before = makeView(imageA, jpeg: "a", marks: [old], window: "Notes")
    let after = makeView(imageB, jpeg: "b", marks: [old], words: ["Saved"], window: "Notes")
    let sequence = LookSequence([before, before, after, after])
    let counter = Counter()
    let hand = AgentHand(
        pc: HandPC(), helper: nil,
        on: { _ in }, approve: { _, _ in true },
        lookAt: { _, _ in
            counter.bump()
            return sequence.next()
        },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date() },
        timings: peekTimings(),
        peek: { _ in throw PilotError.pc("no peek") }
    )
    _ = try await hand.look()
    counter.reset()
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .did)
    #expect(counter.n == 3)
}

/// What the fake PC shows, by the time since the click.
private final class ClickClock: @unchecked Sendable {
    private let lock = NSLock()
    private var at: ContinuousClock.Instant?
    func click() { lock.withLock { if at == nil { at = .now } } }
    var since: Double { lock.withLock { at.map { AgentHand.elapsed($0) } ?? -1 } }
}

@Test func pressedButtonAloneIsNotYetTheEffect() async throws {
    let button = CGRect(x: 0.2, y: 0.4, width: 0.1, height: 0.1)
    func picture(pressed: Bool, dialog: Bool) -> CGImage {
        makeImage { context in
            drawPage(context)
            context.setFillColor(gray: pressed ? 0.45 : 0.8, alpha: 1)
            context.fill(cg(button))
            if dialog {
                context.setFillColor(gray: 0.15, alpha: 1)
                context.fill(CGRect(x: 700, y: 200, width: 400, height: 260))
            }
        }
    }
    let marks = [mark(1, "button", "Open")]
    let start = makeView(picture(pressed: false, dialog: false), jpeg: "start", marks: marks, words: ["Open"])
    let pressed = makeView(picture(pressed: true, dialog: false), jpeg: "pressed", marks: marks, words: ["Open"])
    let opened = makeView(picture(pressed: false, dialog: true), jpeg: "opened", marks: marks, words: ["Open", "The window"])
    let clock = ClickClock()
    let shown: @Sendable () -> AgentView = { clock.since < 0 ? start : (clock.since < 0.6 ? pressed : opened) }
    let pc = HandPC()
    pc.onClick = { clock.click() }
    let hand = makeHand(world: PeekWorld { (shown().source!, shown()) }, pc: pc, timings: AgentHand.Timings())
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
    #expect(result.view?.jpeg == opened.jpeg)
}

@Test func faintHighlightIsSeen() throws {
    let plain = try #require(AgentPeek(makeImage { $0.setFillColor(gray: 1, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 1280, height: 720)) }))
    let lit = try #require(AgentPeek(makeImage {
        $0.setFillColor(gray: 1, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        $0.setFillColor(red: 0.8, green: 0.91, blue: 1, alpha: 1); $0.fill(CGRect(x: 100, y: 300, width: 300, height: 24))
    }))
    #expect(AgentPeek.faintlyDiffers(plain, lit))
    #expect(!AgentPeek.faintlyDiffers(plain, plain))
}
