import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

/// The Windows pixel a Mac position ends on, as the stream window works it out (mouse.cpp, InputStream.c): whole points,
/// measured from the picture, sent with the picture's size minus one. Rounded down, so the last pixel has to be reached for real.
private func pixel(_ at: CGPoint, in area: CGRect) -> (x: Int, y: Int) {
    let w = Int(area.width), h = Int(area.height)
    var dst = (x: 0, y: 0, w: w, h: h)
    let dstH = Int((Double(w) * 1080 / 1920).rounded(.up)), dstW = Int((Double(h) * 1920 / 1080).rounded(.up))
    if dstH > h { dst.x = (w - dstW) / 2; dst.w = dstW } else { dst.y = (h - dstH) / 2; dst.h = dstH }
    let x = min(max(Int(at.x - area.minX) - dst.x, 0), dst.w), y = min(max(Int(at.y - area.minY) - dst.y, 0), dst.h)
    return (min(1919, x * 1919 / (dst.w - 1)), min(1079, y * 1079 / (dst.h - 1)))
}

private let views = [
    CGRect(x: 0, y: 0, width: 2056, height: 1329),      // full screen, bars above and below
    CGRect(x: 0, y: 0, width: 2560, height: 1440),      // full screen without bars
    CGRect(x: 2056, y: -120, width: 1920, height: 1080), // full screen on a second display
    CGRect(x: 40, y: 60, width: 1800, height: 800),     // bars left and right
    CGRect(x: 137, y: 88, width: 900, height: 506),     // a small window
    CGRect(x: 300, y: 200, width: 641, height: 420),
]

@Test func theOldPlaceNeverReachedTheEdge() {
    let area = views[0]
    #expect(pixel(Spot.inside(CGPoint(x: 1, y: 0.5), of: area), in: area).x == 1917)
    #expect(pixel(Spot.inside(CGPoint(x: 0, y: 0.5), of: area), in: area).x == 1)
}

@Test func aDragToTheEdgeReachesTheLastPixel() {
    for area in views {
        for x in [0.9985, 0.999, 1919.0 / 1920, 1] {
            let end = Spot.end(CGPoint(x: x, y: 0.5), of: area)
            #expect(end.edge && pixel(end.at, in: area).x == 1919, "\(area) \(x)")
            #expect(area.contains(end.at))
        }
        for x in [0, 0.0005, 0.001, 0.0015] {
            let end = Spot.end(CGPoint(x: x, y: 0.5), of: area)
            #expect(end.edge && pixel(end.at, in: area).x == 0, "\(area) \(x)")
            #expect(area.contains(end.at))
        }
    }
}

@Test func theEdgeOfThePictureCountsNextToBlackBars() {
    let area = views[3], picture = Spot.picture(in: area)
    #expect(picture == CGRect(x: 40 + 188, y: 60, width: 1423, height: 800))
    let right = (picture.maxX - 1 - area.minX) / area.width, left = (picture.minX + 1 - area.minX) / area.width
    #expect(pixel(Spot.end(CGPoint(x: right, y: 0.5), of: area).at, in: area).x == 1919)
    #expect(pixel(Spot.end(CGPoint(x: left, y: 0.5), of: area).at, in: area).x == 0)
}

@Test func otherDragsEndWhereTheyDid() {
    for area in views {
        // The last one is the middle of a scroll bar at the right edge of a full window.
        for x in [0.2, 0.5, 0.75] + (area.width / area.height < 1.8 ? [0.01, 0.99, 1910.0 / 1920] : []) {
            let point = CGPoint(x: x, y: 0.4), end = Spot.end(point, of: area)
            #expect(!end.edge && end.at == Spot.inside(point, of: area), "\(area) \(x)")
        }
    }
}

@Test func aDragKeepsAwayFromTheMenuBarAndTheDock() {
    for area in views {
        for x in [0, 0.5, 1.0] {
            #expect(Spot.end(CGPoint(x: x, y: 0), of: area).at.y >= area.minY + area.height * 0.001)
            #expect(Spot.end(CGPoint(x: x, y: 1), of: area).at.y <= area.minY + area.height * 0.999)
        }
        #expect(Spot.end(CGPoint(x: 1, y: 1), of: area).at.y <= area.maxY - 8)
    }
}

@Test func thePointerLeavesTheEdgeAfterADrag() {
    for area in views {
        for x in [0, 1.0] {
            let end = Spot.end(CGPoint(x: x, y: 0.5), of: area).at, away = Spot.away(from: end, of: area)
            #expect(away.y == end.y && away.x > area.minX + area.width * 0.14 && away.x < area.maxX - area.width * 0.14)
            #expect(abs(away.x - end.x) < area.width * 0.2)
        }
    }
}

@Test func clicksStayWhereTheyWere() {
    for area in views {
        for x in stride(from: -0.1, through: 1.1, by: 0.05) {
            for y in stride(from: -0.1, through: 1.1, by: 0.05) {
                let old = CGPoint(x: area.minX + min(0.999, max(0.001, x)) * area.width, y: area.minY + min(0.999, max(0.001, y)) * area.height)
                #expect(Spot.inside(CGPoint(x: x, y: y), of: area) == old)
            }
        }
    }
}

@Test func aDragRestsAtTheEdge() async throws {
    #expect(DragPath.edgeWait >= 1)
    let slept = Slept()
    try await DragPath(from: .zero, to: CGPoint(x: 900, y: 0), rest: DragPath.edgeWait).run(sleep: { slept.add($0) }, post: { _, _ in })
    #expect(abs(slept.last(3).reduce(0, +) - DragPath.edgeWait) < 0.001)
}

private final class Slept: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Double] = []
    func add(_ seconds: Double) { lock.withLock { all.append(seconds) } }
    func last(_ count: Int) -> ArraySlice<Double> { lock.withLock { all.suffix(count) } }
}

@Test func onlyTheDisplayTheStreamIsOnMakesItFullScreen() {
    let mac = CGRect(x: 0, y: 0, width: 2056, height: 1329), second = CGRect(x: 2056, y: 0, width: 1920, height: 1080)
    // As wide as the second display, but in a window on the first one.
    #expect(!Spot.fills(CGRect(x: 60, y: 80, width: 1920, height: 1108), mac, menuBar: true))
    #expect(Spot.fills(second, second, menuBar: true))
    #expect(Spot.fills(CGRect(x: 0, y: 39, width: 2056, height: 1290), mac, menuBar: false))
    #expect(!Spot.fills(CGRect(x: 0, y: 39, width: 2056, height: 1290), mac, menuBar: true))
}

// MARK: The owner's hand

/// Moves of the same size, one every `every` seconds. Says after how many the hand was noticed.
private func grab(_ hand: inout Hand, from: CGPoint = .zero, step: Double, every: Double = 0.008, at start: Double, count: Int, own: (Double) -> [CGPoint] = { _ in [] }) -> Int? {
    for i in 1...count {
        let now = start + Double(i) * every
        if hand.moves(to: CGPoint(x: from.x + step * Double(i), y: from.y), by: step, own: own(now), now: now) { return i }
    }
    return nil
}

@Test func aRealGrabIsNoticedAtOnce() {
    var hand = Hand(start: 100)
    let after1 = grab(&hand, step: 10, at: 105, count: 20)
    #expect(after1 == 7)
    // Also right after Vega moved the pointer, and against the edge of the screen later on.
    var after = Hand(start: 100)
    let after2 = grab(&after, from: CGPoint(x: 500, y: 0), step: 10, at: 105, count: 20, own: { _ in [CGPoint(x: 500, y: 0)] })
    #expect(after2 == 7)
    var pinned = Hand(start: 100)
    let noticed = (1...7).filter { pinned.moves(to: CGPoint(x: 1919, y: 5), by: 10, own: [], now: 105 + Double($0) * 0.008) }
    #expect(noticed == [7])
}

@Test func aGrabWhileVegaMovesIsNoticed() {
    // Vega puts the pointer on its way every 12 ms, the hand pulls it down by 12 points each time.
    var hand = Hand(start: 100), own: [CGPoint] = [], noticed: Int?
    for i in 1...20 where noticed == nil {
        own.append(CGPoint(x: Double(i) * 100, y: 0))
        if hand.moves(to: CGPoint(x: Double(i) * 100, y: 12), by: 12, own: own, now: 105 + Double(i) * 0.012) { noticed = i }
    }
    #expect(noticed == 6)
}

@Test func aTouchDuringVegasOwnMoveIsNoHand() {
    // One point of the hand, rolled into one event with Vega's jump of 300.
    var hand = Hand(start: 100)
    for i in 1...8 {
        let at = CGPoint(x: Double(i) * 300, y: 400)
        let took = hand.moves(to: CGPoint(x: at.x + 1, y: 400), by: 301, own: [at], now: 105 + Double(i) * 0.012)
        #expect(!took)
    }
}

@Test func theHandThatPressedGoMayComeToRest() {
    var hand = Hand(start: 100)
    let after3 = grab(&hand, step: 10, at: 100.1, count: 200)     // on its way until 101.7
    #expect(after3 == nil)
    let after4 = grab(&hand, step: 10, at: 102.2, count: 20)         // a rest, then a real grab
    #expect(after4 == 7)
    var on = Hand(start: 100)
    let after5 = grab(&on, step: 10, at: 100.1, count: 900)        // never rests: after three seconds it is a hand
    #expect(after5 != nil)
    var needed = Hand(start: 100)
    let after6 = grab(&needed, step: 10, at: 100.1, count: 200, own: { $0 > 101.2 ? [CGPoint(x: -900, y: 0)] : [] })   // Vega needs the mouse
    #expect(after6 != nil)
}

@Test func aNudgedTableIsNoHand() {
    var hand = Hand(start: 100)
    let after7 = grab(&hand, step: 5, at: 105, count: 10)
    #expect(after7 == nil)
    let after8 = grab(&hand, step: 1, every: 0.05, at: 107, count: 400)
    #expect(after8 == nil)
}

@Test func fingersThatOnlyRestDoNotScroll() {
    var hand = Hand(start: 100)
    let rest = hand.scrolls(by: 0, notch: false, rolling: false, now: 105)
    let touch = hand.scrolls(by: 3, notch: false, rolling: false, now: 105.1)
    let rolling = hand.scrolls(by: 80, notch: false, rolling: true, now: 105.2)
    let nothing = hand.scrolls(by: 0, notch: true, rolling: false, now: 105.3)
    #expect(!rest && !touch && !rolling && !nothing)
}

@Test func aRealScrollIsNoticed() {
    var pad = Hand(start: 100), wheel = Hand(start: 100)
    let first = pad.scrolls(by: 6, notch: false, rolling: false, now: 100.2)
    let second = pad.scrolls(by: 6, notch: false, rolling: false, now: 100.21)
    let notch = wheel.scrolls(by: 1, notch: true, rolling: false, now: 100.2)
    #expect(!first && second && notch)
}

@Test func theTrailForgets() {
    let trail = Trail()
    trail.add(CGPoint(x: 1, y: 1), now: 10)
    trail.add(CGPoint(x: 2, y: 2), now: 10.4)
    #expect(trail.around(10.2).count == 2)
    #expect(trail.around(10.8) == [CGPoint(x: 2, y: 2)])
    #expect(trail.around(12).isEmpty)
}
