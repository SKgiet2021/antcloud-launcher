import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import VegaKit

private func frame(_ shade: CGFloat, blocks: [CGRect] = []) -> CGImage {
    let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let gray = CGColor(red: shade, green: shade, blue: shade, alpha: 1)
    c.setFillColor(gray)
    c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    let ink = shade > 0.5 ? CGColor(red: 0, green: 0, blue: 0, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    c.setFillColor(ink)
    for block in blocks { c.fill(block) }
    return c.makeImage()!
}

private func decode(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

/// Gray of one pixel, counted from the top left of the picture.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> Int {
    guard let one = image.cropping(to: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1)) else { return -1 }
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buffer in
        let c = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        c?.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return Int(bytes[0])
}

/// A white bar from the left over a black screen: fraction p of the picture differs from black, 1 - p from white.
private func bar(_ p: CGFloat) -> CGImage {
    frame(0, blocks: [CGRect(x: 0, y: 0, width: p * 1280, height: 720)])
}

@Test func stripPicksTheMomentsFarthestFromBothEndsInTimeOrder() async throws {
    let film = Film()
    for p in [CGFloat(0.35), 0.6, 0.75, 0.5, 0.2] { await film.add(bar(p)) }
    let data = try #require(await film.strip(before: frame(0), after: frame(1)))
    let grid = try #require(decode(data))
    #expect(grid.width == 960 && grid.height == 540)
    // 0.2 was closest to an end and is left out. Each cell is read at three spots across its bar:
    // 0.35 is dark at all, 0.6 has the first two white, 0.75 all three, 0.5 only the first. Order of time, not score.
    let cells = [(0, 0), (480, 0), (0, 270), (480, 270)], spots = [210, 263, 323]
    let want = [[0, 0, 0], [1, 1, 0], [1, 1, 1], [1, 0, 0]]
    for (i, cell) in cells.enumerated() {
        let lit = spots.map { pixel(grid, cell.0 + $0, cell.1 + 135) > 128 ? 1 : 0 }
        #expect(lit == want[i], "cell \(i + 1): \(lit)")
    }
}

@Test func stripIsNilWhenNothingInBetweenDifferedFromBoth() async throws {
    let film = Film()
    #expect(await film.strip(before: frame(0), after: frame(1)) == nil)
    await film.add(frame(0))
    await film.add(frame(1))
    #expect(await film.strip(before: frame(0), after: frame(1)) == nil)
}

@Test func filmKeepsSmallCopiesAndSkipsTinyChanges() async throws {
    let film = Film()
    await film.add(frame(0))
    await film.add(frame(0))
    await film.add(frame(0, blocks: [CGRect(x: 100, y: 100, width: 8, height: 8)]))
    #expect(await film.shots.count == 1)
    #expect(await film.shots.first?.image.width == 480)
    #expect(await film.shots.first?.image.height == 270)
    await film.add(frame(0, blocks: [CGRect(x: 100, y: 100, width: 400, height: 300)]))
    #expect(await film.shots.count == 2)
}

@Test func filmKeepsTwelveAndDropsTheLeastDifferentInteriorMoment() async throws {
    let film = Film()
    let a = CGRect(x: 100, y: 100, width: 400, height: 300)
    let b = CGRect(x: 600, y: 500, width: 100, height: 90)
    let places = (0..<9).map { CGRect(x: 450 + CGFloat($0 % 3) * 180, y: 250 + CGFloat($0 / 3) * 140, width: 120, height: 100) }
    let all = [frame(0), frame(0, blocks: [a]), frame(0, blocks: [a, b]), frame(0, blocks: [a])] + places.map { frame(0, blocks: [$0]) }
    for image in all { await film.add(image) }
    #expect(await film.shots.count == 12)
    let kept = await film.shots.map(\.thumb)
    #expect(kept.first == Eyes.thumb(all.first!))
    #expect(kept.last == Eyes.thumb(all.last!))
    #expect(!kept.contains(Eyes.thumb(all[2])))
}

// MARK: In the loop

private let dragStep = #"{"say":"Move it","do":"drag","x":100,"y":100,"to_x":500,"to_y":500}"#
private let clickStep = #"{"say":"Click it","do":"click","x":200,"y":200}"#
private let doneStep = #"{"do":"done","say":"Ready"}"#
private let filmLine = "The second picture shows moments between the last step and now, 1 is the earliest. They are over: click only by the first picture."

private final class Hits: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func hit() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private actor FilmBrain: Brain {
    private var answers: [String]
    private var calls: [(text: String, jpeg: Data?, film: Data?)] = []
    init(_ answers: [String]) { self.answers = answers }
    var seen: [(text: String, jpeg: Data?, film: Data?)] { calls }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        try await think(system: system, text: text, jpeg: jpeg, film: nil, careful: careful)
    }
    func think(system: String, text: String, jpeg: Data?, film: Data?, careful: Bool) async throws -> Thought {
        calls.append((text, jpeg, film))
        let line = answers.count > 1 ? answers.removeFirst() : answers[0]
        return Thought(text: line, tokens: 5)
    }
}

/// Turns from black to white on a click or drag; a drag takes a while and shows gray in between.
private actor StagePC: PC {
    private var screen = 0
    private var dragging = false
    let dragTime: Duration
    let failLookDuringDrag: Bool
    private(set) var looksDuringDrag = 0
    private(set) var totalLooks = 0
    private(set) var drags = 0

    init(dragTime: Duration = .milliseconds(800), failLookDuringDrag: Bool = false) {
        self.dragTime = dragTime
        self.failLookDuringDrag = failLookDuringDrag
    }

    private static func gray(_ shade: CGFloat) -> CGImage {
        let c = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: shade, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        return c.makeImage()!
    }

    func look() async throws -> CGImage {
        totalLooks += 1
        if dragging {
            looksDuringDrag += 1
            if failLookDuringDrag { throw PilotError.pc("No picture while dragging.") }
            return Self.gray(0.5)
        }
        return Self.gray(screen == 0 ? 0 : 1)
    }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { screen = 1 }
    func hover(_ point: CGPoint) async throws {}
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {
        drags += 1
        dragging = true
        defer { dragging = false }
        try await Task.sleep(for: dragTime)
        screen = 1
    }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private func runFilm(_ pc: StagePC, _ brain: FilmBrain, film: Bool, hits: Hits = Hits()) async throws -> Ending {
    var limits = Pilot.Limits()
    limits.film = film
    limits.settle = 0
    limits.steps = 4
    return try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { if case .film = $0 { hits.hit() } }, approve: { _, _ in true }, answer: { _ in "yes" })
}

@Test func aDragWithAFlashInBetweenGivesTheModelAStrip() async throws {
    let pc = StagePC(), brain = FilmBrain([dragStep, doneStep]), hits = Hits()
    #expect(try await runFilm(pc, brain, film: true, hits: hits) == .done("Ready"))
    let seen = await brain.seen
    #expect(seen.count == 2)
    #expect(seen[0].film == nil && !seen[0].text.contains("second picture"))
    #expect(seen[1].film != nil && seen[1].text.contains(filmLine))
    #expect(hits.value == 1)
    #expect(await pc.drags == 1)
    #expect(await pc.looksDuringDrag > 0)
}

@Test func aNormalClickSendsNoStrip() async throws {
    let pc = StagePC(), brain = FilmBrain([clickStep, doneStep]), hits = Hits()
    #expect(try await runFilm(pc, brain, film: true, hits: hits) == .done("Ready"))
    let seen = await brain.seen
    // The question, the closer look at the target, and the question after the click.
    #expect(seen.count == 3)
    #expect(seen.allSatisfy { $0.film == nil && !$0.text.contains("second picture") })
    #expect(hits.value == 0)
    #expect(await pc.looksDuringDrag == 0)
}

@Test func withoutTheSettingNothingIsTakenOrSent() async throws {
    let pc = StagePC(), brain = FilmBrain([dragStep, doneStep]), hits = Hits()
    #expect(try await runFilm(pc, brain, film: false, hits: hits) == .done("Ready"))
    let seen = await brain.seen
    #expect(seen.count == 2)
    #expect(seen.allSatisfy { $0.film == nil && !$0.text.contains("second picture") })
    #expect(hits.value == 0)
    #expect(await pc.looksDuringDrag == 0)
}

@Test func aFailingLookDuringTheDragDoesNotBreakTheDrag() async throws {
    let pc = StagePC(failLookDuringDrag: true), brain = FilmBrain([dragStep, doneStep]), hits = Hits()
    #expect(try await runFilm(pc, brain, film: true, hits: hits) == .done("Ready"))
    let seen = await brain.seen
    #expect(await pc.drags == 1)
    #expect(await pc.looksDuringDrag > 0)
    #expect(seen.count == 2 && seen[1].film == nil && hits.value == 0)
}

@Test func cancellingEndsTheSideLooks() async throws {
    let pc = StagePC(dragTime: .seconds(60)), brain = FilmBrain([dragStep, doneStep])
    var limits = Pilot.Limits()
    limits.film = true
    limits.settle = 0
    limits.steps = 4
    let task = Task { try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in "yes" }) }
    let end = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < end {
        if await pc.looksDuringDrag > 0 { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(await pc.looksDuringDrag > 0)
    task.cancel()
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    let looks = await pc.looksDuringDrag
    try await Task.sleep(for: .milliseconds(400))
    #expect(await pc.looksDuringDrag == looks)
}
