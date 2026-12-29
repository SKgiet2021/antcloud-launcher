import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

/// Tiny copies in which one box has this shade.
private func tiny(_ xs: Range<Int>, _ ys: Range<Int>, _ shade: UInt8) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 64 * 36)
    for y in ys { for x in xs { bytes[y * 64 + x] = shade } }
    return bytes
}

@Test func aVideoDoesNotHoldEverythingUp() {
    var rest = Rest(), looks = 0
    while !rest.reached(tiny(10..<30, 5..<20, looks % 2 == 0 ? 0 : 200), tiny(10..<30, 5..<20, looks % 2 == 0 ? 200 : 0)), looks < 30 { looks += 1 }
    #expect(looks == Rest.enough)
}

@Test func aPageThatStillLoadsIsWaitedFor() {
    var rest = Rest()
    for n in 0..<8 {
        let early = rest.reached(tiny(0..<8 * n, 0..<36, 200), tiny(0..<8 * (n + 1), 0..<36, 200))
        #expect(!early)
    }
    let still = rest.reached(tiny(0..<64, 0..<36, 200), tiny(0..<64, 0..<36, 200))
    #expect(still)
}

/// A PC on which nothing shows, or a video runs, or a click shows after a while.
private actor SlowPC: PC {
    let late: Duration?, video: Bool
    private var clicked: ContinuousClock.Instant?, frame = 0
    private(set) var looks = 0
    init(late: Duration? = nil, video: Bool = false) { self.late = late; self.video = video }
    func look() async throws -> CGImage {
        looks += 1
        frame += 1
        let c = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let shown = clicked.flatMap { at in late.map { ContinuousClock.now - at > $0 } } ?? false
        c.setFillColor(gray: shown ? 1 : 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        if video { c.setFillColor(gray: frame % 2 == 0 ? 0.3 : 0.7, alpha: 1); c.fill(CGRect(x: 100, y: 100, width: 200, height: 120)) }
        return c.makeImage()!
    }
    func click(_: CGPoint, button _: MouseButton, count _: Int, hold _: Double) async throws { clicked = .now }
    func hover(_: CGPoint) async throws {}
    func drag(from _: CGPoint, to _: CGPoint, hold _: Double) async throws {}
    func scroll(at _: CGPoint, down _: Bool, notches _: Int) async throws {}
    func type(_: String) async throws {}
    func press(_: KeyPress) async throws { clicked = .now }
    func hold(_: KeyPress, seconds _: Double) async throws {}
}
private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Double] = []
    var times: [Double] { lock.withLock { all } }
    func add(_ event: PilotEvent) { if case .took(.wait, let s) = event { lock.withLock { all.append(s) } } }
}
private func waits(_ pc: SlowPC) async throws -> [Double] {
    let brain = Script([#"{"do":"press","keys":"tab"}"#, #"{"do":"done","say":"Ready"}"#]), waits = Waits()
    _ = try await Pilot(pc: pc, brain: brain).run("test", on: { waits.add($0) }, approve: { _, _ in true }, answer: { _ in nil })
    return waits.times
}

@Test func waitsNoLongerThanItHelps() async throws {
    let nothing = try await waits(SlowPC()), video = try await waits(SlowPC(video: true)), late = SlowPC(late: .milliseconds(600)), slow = try await waits(late)
    print("waits: nothing changes \(nothing), a video runs \(video), shows after 0.6 s \(slow)")
    // The full second for a slow PC stays, only the look after it goes.
    #expect(nothing.count == 2 && nothing[1] >= 1 && nothing[1] < 1.5)
    #expect(video.count == 2 && video.allSatisfy { $0 < 2 })
    #expect(slow.count == 2 && slow[1] >= 0.6)
}
