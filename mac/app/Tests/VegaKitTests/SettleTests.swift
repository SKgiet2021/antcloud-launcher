import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let settleScreen = CGSize(width: 1280, height: 720)

private func settleImage(_ draw: (CGContext) -> Void = { _ in }) -> CGImage {
    let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: 0.93, green: 0.93, blue: 0.93, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    draw(context)
    return context.makeImage()!
}

private func page() -> CGImage {
    settleImage { context in
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 128, y: 518, width: 512, height: 58))
        context.setStrokeColor(red: 0.55, green: 0.55, blue: 0.55, alpha: 1)
        context.setLineWidth(1)
        context.stroke(CGRect(x: 128, y: 518, width: 512, height: 58))
        context.setFillColor(red: 0.25, green: 0.25, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 80, y: 600, width: 260, height: 22))
    }
}

private func withRect(_ base: CGImage, _ rect: CGRect, gray: CGFloat) -> CGImage {
    settleImage { context in
        context.draw(base, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(rect)
    }
}

private func settleView(_ image: CGImage, _ label: String, words: [String] = [], marks: [AgentMark] = []) -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    let seen = Sight(jpeg: Data(label.utf8), size: settleScreen, words: list, thumb: [])
    return AgentView(jpeg: Data(label.utf8), marks: marks, window: nil, sight: seen, windows: [], closeUp: nil, source: image)
}

private func settleMark(_ number: Int, _ kind: String, _ name: String, x: CGFloat = 0.2, y: CGFloat = 0.4,
                        w: CGFloat = 0.1, h: CGFloat = 0.1) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h))
}

private func clickStep(_ number: Int) -> AgentStep {
    AgentStep(see: "", point: 1, act: .click(mark: number, double: false, right: false))
}

private final class Toggle: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func next() -> Bool { lock.withLock { on.toggle(); return on } }
}

private final class SettlePC: PC, @unchecked Sendable {
    var onClick: (@Sendable () -> Void)?
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { onClick?() }
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

/// What the fake screen shows, by the time since the click, and what the hand asked for.
private final class SettleStage: @unchecked Sendable {
    private let lock = NSLock()
    private var current: (CGImage, AgentView)
    private var timed: (@Sendable (Double) -> (CGImage, AgentView))?
    private var started: ContinuousClock.Instant?
    private var views: [ObjectIdentifier: AgentView] = [:]
    private var _looks = 0, _peeks = 0, _reads = 0
    private var _readImages: [CGImage] = []
    private var _peekTimes: [Double] = []
    let fallback: @Sendable (CGImage) -> AgentView
    var readDelay: Double = 0
    var readError: Error?
    var onReadStart: (@Sendable (Int) -> Void)?

    init(_ image: CGImage, _ view: AgentView, fallback: @escaping @Sendable (CGImage) -> AgentView) {
        self.current = (image, view)
        self.fallback = fallback
        views[ObjectIdentifier(image)] = view
    }

    func register(_ image: CGImage, _ view: AgentView) {
        lock.withLock { views[ObjectIdentifier(image)] = view }
    }

    func show(_ image: CGImage, _ view: AgentView) {
        lock.withLock {
            current = (image, view)
            views[ObjectIdentifier(image)] = view
            timed = nil
            started = nil
        }
    }

    func click(_ provider: (@Sendable (Double) -> (CGImage, AgentView))? = nil) {
        lock.withLock {
            if started == nil { started = .now }
            if let provider { timed = provider }
        }
    }

    private func frame(_ elapsed: Double?) -> (CGImage, AgentView) {
        if let timed, let elapsed { return timed(elapsed) }
        return current
    }

    func look() -> AgentView {
        lock.withLock {
            _looks += 1
            return frame(started.map { AgentHand.elapsed($0) }).1
        }
    }

    func peek() -> CGImage {
        lock.withLock {
            _peeks += 1
            let elapsed = started.map { AgentHand.elapsed($0) }
            if let elapsed { _peekTimes.append(elapsed) }
            return frame(elapsed).0
        }
    }

    func read(_ image: CGImage) async throws -> AgentView {
        let (count, callback, delay, failure) = lock.withLock { () -> (Int, (@Sendable (Int) -> Void)?, Double, Error?) in
            _reads += 1
            _readImages.append(image)
            return (_reads, onReadStart, readDelay, readError)
        }
        callback?(count)
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        if let failure { throw failure }
        let known: AgentView? = lock.withLock { views[ObjectIdentifier(image)] }
        return known ?? fallback(image)
    }

    func reset() {
        lock.withLock { _looks = 0; _peeks = 0; _reads = 0; _readImages = []; _peekTimes = [] }
    }

    var looks: Int { lock.withLock { _looks } }
    var peeks: Int { lock.withLock { _peeks } }
    var reads: Int { lock.withLock { _reads } }
    var readImages: [CGImage] { lock.withLock { _readImages } }
    var peekTimes: [Double] { lock.withLock { _peekTimes } }
}

private func settleHand(stage: SettleStage, pc: SettlePC, timings: AgentHand.Timings) -> AgentHand {
    AgentHand(
        pc: pc, helper: nil,
        on: { _ in },
        approve: { _, _ in true },
        lookAt: { _, _ in stage.look() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date() },
        timings: timings,
        peek: { _ in stage.peek() },
        readImage: { image in try await stage.read(image) }
    )
}

private func settleTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settlePoll = 0.01
    t.settleAll = 0.3; t.settleQuick = 0.5; t.settleLocal = 1.0; t.settleEnter = 0.7
    t.settleSlow = 0.8
    t.peekPoll = 0.01; t.peekCalm = 0.02; t.peekStill = 0.04
    t.peekLoad = 0.05; t.peekChange = 0.6
    t.peekConfirm = 0.3; t.peekRereads = 2
    return t
}

private func sameImage(_ a: CGImage, _ b: CGImage) -> Bool {
    ObjectIdentifier(a) == ObjectIdentifier(b)
}

private func elapsed(_ since: ContinuousClock.Instant) -> Double {
    AgentHand.elapsed(since)
}

// MARK: Settling

@Test func instantChangeIsSeenAtOnceAndReadFromTheCalmPicture() async throws {
    let before = page()
    let after = withRect(before, CGRect(x: 700, y: 120, width: 320, height: 300), gray: 0.2)
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let afterView = settleView(after, "after", words: ["Saved"], marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    stage.register(after, afterView)
    let pc = SettlePC()
    pc.onClick = { stage.click { _ in (after, afterView) } }
    var t = settleTimings()
    t.settleFirst = 5.0
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("after".utf8))
    #expect(stage.looks == 0, "the calm picture is read, no new full look")
    #expect(stage.reads == 1)
    #expect(stage.readImages.count == 1 && sameImage(stage.readImages[0], after))
    #expect(try #require(stage.peekTimes.first) < 1.0, "no blind rest before the first compare")
    #expect(took < 2.0)
}

@Test func pressedColourThenPageAfterHalfASecond() async throws {
    let before = page()
    let button = CGRect(x: 0.2, y: 0.4, width: 0.12, height: 0.08)
    let cgButton = CGRect(x: button.minX * 1280, y: (1 - button.minY - button.height) * 720,
                          width: button.width * 1280, height: button.height * 720)
    let pressed = withRect(before, cgButton, gray: 0.35)
    let opened = withRect(pressed, CGRect(x: 760, y: 130, width: 340, height: 340), gray: 0.2)
    let m = settleMark(1, "button", "Open", x: button.minX, y: button.minY, w: button.width, h: button.height)
    let beforeView = settleView(before, "before", marks: [m])
    let pressedView = settleView(pressed, "pressed", marks: [m])
    let openedView = settleView(opened, "opened", words: ["Dialog"], marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    stage.register(pressed, pressedView)
    stage.register(opened, openedView)
    let pc = SettlePC()
    pc.onClick = {
        stage.click { t in t < 0.5 ? (pressed, pressedView) : (opened, openedView) }
    }
    var t = settleTimings()
    t.settleAll = 1.0; t.settleSlow = 1.2; t.settleLocal = 1.0
    t.peekCalm = 0.02; t.peekStill = 0.04; t.peekPoll = 0.01; t.peekLoad = 0.1
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("opened".utf8))
    #expect(stage.reads == 1)
    #expect(stage.readImages.count == 1 && sameImage(stage.readImages[0], opened), "never read the pressed button alone")
    #expect(took >= 0.45, "waited for the page that comes later")
    #expect(took < 2.0)
}

@Test func slidingMenuIsNotSettledUntilItStops() async throws {
    let before = page()
    let m = settleMark(1, "menu", "File", x: 0.05, y: 0.08, w: 0.08, h: 0.05)
    let full = settleImage { context in
        context.draw(before, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        context.setFillColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1)
        context.fill(CGRect(x: 100, y: 200, width: 260, height: 260))
    }
    let marks = [settleMark(10, "menu", "One"), settleMark(11, "menu", "Two"), settleMark(12, "menu", "Three")]
    let beforeView = settleView(before, "before", marks: [m])
    let fullView = settleView(full, "menu", marks: marks)
    let stage = SettleStage(before, beforeView) { settleView($0, "partial", words: ["Partial"]) }
    stage.register(full, fullView)
    let pc = SettlePC()
    pc.onClick = {
        stage.click { t in
            if t >= 0.25 { return (full, fullView) }
            let height = 40 + 220 * (t / 0.25)
            let image = settleImage { context in
                context.draw(before, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
                context.setFillColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1)
                context.fill(CGRect(x: 100, y: 460 - height, width: 260, height: height))
            }
            return (image, stage.fallback(image))
        }
    }
    var t = settleTimings()
    t.settleAll = 0.8; t.settleLocal = 1.0; t.peekCalm = 0.02; t.peekStill = 0.04
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.marks.map(\.name) == ["One", "Two", "Three"])
    #expect(stage.reads == 1 && sameImage(stage.readImages[0], full), "the complete menu was read")
    #expect(took >= 0.2, "did not settle on a picture mid-slide")
    #expect(took < 2.0)
}

@Test func nothingHappensIsNoSlowerThanBefore() async throws {
    let before = page()
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    let pc = SettlePC()
    pc.onClick = { stage.click() }
    var t = settleTimings()
    t.settleFirst = 5.0
    t.settleAll = 0.25; t.peekPoll = 0.01; t.peekCalm = 0.02; t.peekStill = 0.04
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("before".utf8))
    #expect(stage.looks == 1, "one full look at the end as before")
    #expect(stage.reads == 0)
    #expect(took >= 0.15, "still waits the settle time")
    #expect(took < 1.0, "no slower than the old settle limit")
    #expect(try #require(stage.peekTimes.first) < 0.5, "no blind rest")
    #expect(stage.peekTimes.count <= 40, "no faster polling than needed")
}

@Test func loadingSpinnerThenPageIsNotTakenForDone() async throws {
    let before = page()
    let dark = withRect(before, CGRect(x: 400, y: 300, width: 400, height: 100), gray: 0.55)
    let loaded = withRect(before, CGRect(x: 400, y: 280, width: 400, height: 180), gray: 0.2)
    let m = settleMark(1, "menu", "Play")
    let beforeView = settleView(before, "before", marks: [m])
    let loadingView = settleView(dark, "loading", words: ["Loading"], marks: [m])
    let loadedView = settleView(loaded, "loaded", words: ["Loaded"], marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    stage.register(dark, loadingView)
    stage.register(loaded, loadedView)
    let pc = SettlePC()
    pc.onClick = {
        stage.click { t in t < 0.12 ? (dark, loadingView) : (loaded, loadedView) }
    }
    var t = settleTimings()
    t.settleAll = 0.4; t.peekStill = 0.04; t.peekCalm = 0.02; t.peekPoll = 0.01; t.peekLoad = 0.05
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.sight.words.map(\.text) == ["Loaded"])
    #expect(result.view.map { !AgentHand.loading($0) } == true)
    #expect(stage.reads >= 1)
    #expect(took >= 0.1)
    #expect(took < 1.5)
}

@Test func videoPlayingBesideTheChangeDoesNotKeepHerWaiting() async throws {
    let before = page()
    let video = CGRect(x: 60, y: 380, width: 480, height: 280)
    let panel = CGRect(x: 800, y: 150, width: 360, height: 360)
    let frameA = withRect(before, video, gray: 0.1)
    let frameB = withRect(before, video, gray: 0.9)
    let panelA = withRect(frameA, panel, gray: 0.25)
    let panelB = withRect(frameB, panel, gray: 0.25)
    let m = settleMark(1, "menu", "Open")
    let viewA = settleView(frameA, "frameA", marks: [m])
    let viewB = settleView(frameB, "frameB", marks: [m])
    let panelViewA = settleView(panelA, "panelA", words: ["Panel"], marks: [m])
    let panelViewB = settleView(panelB, "panelB", words: ["Panel"], marks: [m])
    let stage = SettleStage(frameA, viewA) { settleView($0, "other") }
    stage.register(frameB, viewB)
    stage.register(panelA, panelViewA)
    stage.register(panelB, panelViewB)
    let pc = SettlePC()
    pc.onClick = {
        let flip = Toggle()
        stage.click { _ in flip.next() ? (panelA, panelViewA) : (panelB, panelViewB) }
    }
    var t = settleTimings()
    t.settleAll = 0.9; t.settleLocal = 1.0; t.peekCalm = 0.02; t.peekStill = 0.04; t.peekPoll = 0.01
    t.peekConfirm = 0.3
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.show(frameB, viewB)
    _ = try await hand.look()
    let motion = AgentPeek.motion(frameA, frameB)
    #expect(motion != nil)
    let peekA = try #require(AgentPeek(frameA)), peekB = try #require(AgentPeek(frameB))
    #expect(!AgentPeek.same(peekA, peekB))
    #expect(AgentPeek.same(peekA, peekB, ignoring: motion))
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("panelA".utf8) || result.view?.jpeg == Data("panelB".utf8))
    #expect(stage.reads == 1, "read the calm panel picture once, not again and again")
    #expect(stage.readImages.count == 1)
    #expect(stage.looks == 0, "the video elsewhere was no reason for a fallback look")
    #expect(took >= 0.25, "the mask is believed only after the confirmation time")
    #expect(took < 1.2, "read soon after the mask is confirmed")
}

@Test func changeDuringReadingIsReadAgain() async throws {
    let before = page()
    let calm = withRect(before, CGRect(x: 760, y: 150, width: 320, height: 320), gray: 0.3)
    let newer = withRect(before, CGRect(x: 760, y: 150, width: 320, height: 320), gray: 0.15)
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let calmView = settleView(calm, "calm", marks: [m])
    let newerView = settleView(newer, "newer", words: ["Newer"], marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    stage.register(calm, calmView)
    stage.register(newer, newerView)
    stage.readDelay = 0.03
    stage.onReadStart = { count in
        if count == 1 { stage.show(newer, newerView) }
    }
    let pc = SettlePC()
    // After the click the screen shows `calm` until the first reading changes it.
    pc.onClick = { stage.click { _ in (calm, calmView) } }
    var t = settleTimings()
    t.settleAll = 0.6; t.peekCalm = 0.02; t.peekStill = 0.04; t.peekPoll = 0.01
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let result = try await hand.perform(clickStep(1))
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("newer".utf8))
    #expect(stage.reads == 2, "one more read after the change during reading")
    #expect(stage.readImages.count == 2 && sameImage(stage.readImages[0], calm) && sameImage(stage.readImages[1], newer))
}

@Test func changeTwiceDuringReadingIsReadAtMostTwiceMore() async throws {
    let before = page()
    let calm = withRect(before, CGRect(x: 760, y: 150, width: 320, height: 320), gray: 0.3)
    let newer = withRect(before, CGRect(x: 760, y: 150, width: 320, height: 320), gray: 0.15)
    let newest = withRect(before, CGRect(x: 760, y: 150, width: 320, height: 320), gray: 0.05)
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let calmView = settleView(calm, "calm", marks: [m])
    let newerView = settleView(newer, "newer", marks: [m])
    let newestView = settleView(newest, "newest", words: ["Newest"], marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    stage.register(calm, calmView)
    stage.register(newer, newerView)
    stage.register(newest, newestView)
    stage.readDelay = 0.02
    stage.onReadStart = { count in
        if count == 1 { stage.show(newer, newerView) }
        if count == 2 { stage.show(newest, newestView) }
    }
    let pc = SettlePC()
    pc.onClick = { stage.click { _ in (calm, calmView) } }
    var t = settleTimings()
    t.settleAll = 0.6; t.peekCalm = 0.02; t.peekStill = 0.04; t.peekPoll = 0.01
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let result = try await hand.perform(clickStep(1))
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("newest".utf8))
    #expect(stage.reads == 3, "the first read and at most two more")
}

@Test func frozenStreamEndsAtTheLimit() async throws {
    let before = page()
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    let pc = SettlePC()
    pc.onClick = { stage.click { _ in (before, beforeView) } }
    var t = settleTimings()
    t.settleAll = 0.2; t.peekPoll = 0.01
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("before".utf8))
    #expect(stage.looks == 1, "one full look when the wait ends")
    #expect(stage.reads == 0, "no calm picture was found")
    #expect(took >= 0.15 && took < 1.5)
    #expect(stage.peekTimes.count <= 40, "does not spin on a frozen picture")
}

@Test func popupBetweenLooksChangingOnlyInsideIsSeenFast() async throws {
    let before = page()
    let popupBox = CGRect(x: 700, y: 150, width: 300, height: 260)
    let popup = withRect(before, popupBox, gray: 0.75)
    let changed = settleImage { context in
        context.draw(popup, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        context.setFillColor(gray: 0.25, alpha: 1)
        context.fill(CGRect(x: 750, y: 200, width: 200, height: 120))
    }
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let popupView = settleView(popup, "popup", marks: [m])
    let changedView = settleView(changed, "changed", marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    stage.register(popup, popupView)
    stage.register(changed, changedView)
    let pc = SettlePC()
    pc.onClick = { stage.click { _ in (changed, changedView) } }
    var t = settleTimings()
    t.settleAll = 1.2; t.settleLocal = 1.0; t.peekCalm = 0.02; t.peekStill = 0.04; t.peekPoll = 0.01
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.show(popup, popupView)
    _ = try await hand.look()
    // The popup appeared between the two looks, so the mask covers it.
    let motion = AgentPeek.motion(before, popup)
    #expect(motion != nil)
    let beforePeek = try #require(AgentPeek(before)), popupPeek = try #require(AgentPeek(popup))
    #expect(AgentPeek.same(beforePeek, popupPeek, ignoring: motion))
    #expect(!AgentPeek.same(beforePeek, popupPeek))
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("changed".utf8))
    #expect(stage.reads == 1 && sameImage(stage.readImages[0], changed))
    #expect(stage.looks == 0, "read from the calm picture")
    #expect(took < 0.6, "a change only inside the old mask is seen fast, not at the limit")
}

@Test func aDelayedHighlightInsideTheMaskStartsTheStillTimer() async throws {
    let before = page()
    let box = CGRect(x: 700, y: 150, width: 300, height: 260)
    let popup = withRect(before, box, gray: 0.55)
    let highlight = withRect(before, box, gray: 0.65)
    let a = try #require(AgentPeek(popup)), b = try #require(AgentPeek(highlight))
    try #require(AgentPeek.calm(a, b) && AgentPeek.faintlyDiffers(a, b))
    let source = settleView(popup, "popup")
    let changed = settleView(highlight, "highlight")
    let stage = SettleStage(before, settleView(before, "before")) { settleView($0, "other") }
    stage.register(highlight, changed)
    var t = settleTimings()
    t.settleAll = 1.0
    t.settleLocal = 0.2
    let hand = settleHand(stage: stage, pc: SettlePC(), timings: t)
    _ = try await hand.look()
    stage.show(popup, source)
    _ = try await hand.look()
    stage.click { time in time < 0.08 ? (popup, source) : (highlight, changed) }
    let result = try await hand.settle(before: source)
    #expect(result.jpeg == changed.jpeg)
    #expect(stage.reads == 1, "the stable highlight should be read before the fallback at the limit")
}

@Test func motionElsewhereDoesNotHideAPopupChangeDuringReading() async throws {
    let before = page()
    let box = CGRect(x: 700, y: 150, width: 300, height: 260)
    let popup = withRect(before, box, gray: 0.45)
    let panel = CGRect(x: 100, y: 200, width: 240, height: 200)
    let opening = withRect(popup, panel, gray: 0.1)
    let open = withRect(popup, panel, gray: 0.6)
    let final = withRect(open, box, gray: 0.1)
    let source = settleView(popup, "popup")
    let stage = SettleStage(before, settleView(before, "before")) { settleView($0, "old") }
    stage.register(open, settleView(open, "open"))
    let pc = SettlePC()
    var t = settleTimings()
    t.settleAll = 1.5
    t.peekConfirm = 0.15
    t.peekStill = 0.18
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.show(popup, source)
    _ = try await hand.look()
    stage.click { time in
        let image = time < 0.08 ? opening : open
        return (image, settleView(image, "old"))
    }
    stage.onReadStart = { _ in stage.show(final, settleView(final, "final")) }
    let result = try await hand.settle(before: source)
    #expect(result.jpeg == Data("final".utf8))
    #expect(stage.reads == 2)
}

@Test func slidingPopupPlusOutsideChangeReadsTheFinalPicture() async throws {
    let before = page()
    let startBox = CGRect(x: 420, y: 160, width: 240, height: 220)
    let endBox = CGRect(x: 620, y: 240, width: 240, height: 220)
    let panel = CGRect(x: 960, y: 420, width: 220, height: 160)
    let source = withRect(before, startBox, gray: 0.7)
    let final = settleImage { context in
        context.draw(withRect(source, panel, gray: 0.25), in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        context.setFillColor(gray: 0.7, alpha: 1)
        context.fill(startBox)
        context.setFillColor(gray: 0.45, alpha: 1)
        context.fill(endBox)
    }
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let sourceView = settleView(source, "source", marks: [m])
    let finalView = settleView(final, "final", words: ["Final"], marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "partial", words: ["Partial"]) }
    stage.register(source, sourceView)
    stage.register(final, finalView)
    let pc = SettlePC()
    pc.onClick = {
        stage.click { t in
            if t >= 0.25 { return (final, finalView) }
            let f = CGFloat(t / 0.25)
            let box = CGRect(x: startBox.minX + (endBox.minX - startBox.minX) * f,
                             y: startBox.minY + (endBox.minY - startBox.minY) * f,
                             width: startBox.width, height: startBox.height)
            let image = settleImage { context in
                context.draw(before, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
                context.setFillColor(gray: 0.25, alpha: 1)
                context.fill(panel)
                context.setFillColor(gray: 0.45, alpha: 1)
                context.fill(box)
            }
            return (image, stage.fallback(image))
        }
    }
    var t = settleTimings()
    t.settleAll = 0.9; t.settleLocal = 1.0; t.peekCalm = 0.02; t.peekStill = 0.04; t.peekPoll = 0.01
    t.peekConfirm = 0.3
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.show(source, sourceView)
    _ = try await hand.look()
    #expect(AgentPeek.motion(before, source) != nil)
    stage.reset()
    let started = ContinuousClock.now
    let result = try await hand.perform(clickStep(1))
    let took = elapsed(started)
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("final".utf8))
    #expect(stage.reads == 1 && sameImage(stage.readImages[0], final), "the final picture was read, never a middle one")
    #expect(took >= 0.2, "waited for the popup to stop sliding")
}

@Test func motionMaskOverThirtyFivePercentIsIgnored() throws {
    let base = page()
    let big = withRect(base, CGRect(x: 0, y: 0, width: 800, height: 500), gray: 0.4)
    #expect(AgentPeek.motion(base, big) == nil)
    let small = withRect(base, CGRect(x: 100, y: 100, width: 300, height: 200), gray: 0.4)
    #expect(AgentPeek.motion(base, small) != nil)
}

@Test func readImageFailureFallsBackToAFullLook() async throws {
    let before = page()
    let after = withRect(before, CGRect(x: 700, y: 120, width: 320, height: 300), gray: 0.2)
    let m = settleMark(1, "menu", "Open")
    let beforeView = settleView(before, "before", marks: [m])
    let afterView = settleView(after, "after", words: ["Saved"], marks: [m])
    let stage = SettleStage(before, beforeView) { settleView($0, "other") }
    stage.register(after, afterView)
    stage.readError = PilotError.pc("cannot read this picture")
    let pc = SettlePC()
    pc.onClick = { stage.click { _ in (after, afterView) } }
    var t = settleTimings()
    t.settleAll = 0.5; t.peekCalm = 0.02; t.peekStill = 0.04; t.peekPoll = 0.01
    let hand = settleHand(stage: stage, pc: pc, timings: t)
    _ = try await hand.look()
    stage.reset()
    let result = try await hand.perform(clickStep(1))
    #expect(result.end == .did)
    #expect(result.view?.jpeg == Data("after".utf8))
    #expect(stage.reads == 1, "tried the handed-over read once")
    #expect(stage.looks == 1, "fell back to the normal full look")
}
