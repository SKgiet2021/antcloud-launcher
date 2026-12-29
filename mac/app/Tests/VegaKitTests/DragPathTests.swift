import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)) }

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(DragPath.Event, CGPoint)] = []
    private var pauses: [Double] = []
    func add(_ event: DragPath.Event, _ at: CGPoint) { lock.withLock { list.append((event, at)) } }
    func pause(_ seconds: Double) { lock.withLock { pauses.append(seconds) } }
    var all: [(DragPath.Event, CGPoint)] { lock.withLock { list } }
    var slept: [Double] { lock.withLock { pauses } }
    var moves: Int { lock.withLock { list.filter { $0.0 == .move }.count } }
    var count: Int { lock.withLock { list.count } }
}

@Test func dragPathIsHandLike() {
    let a = CGPoint(x: 100, y: 100), b = CGPoint(x: 500, y: 300)
    let points = DragPath.points(from: a, to: b)
    #expect((24...40).contains(points.count))
    #expect(distance(a, points[0]) < 5)
    #expect(distance(points.last!, b) < 0.0001)
    let middle = distance(points[points.count / 2 - 1], points[points.count / 2])
    #expect(distance(points[0], points[1]) < middle)
    #expect(distance(points[points.count - 2], points.last!) < middle)
}

@Test func dragWaitsAndLetsGoAtTheEnd() async throws {
    let events = Events(), a = CGPoint(x: 10, y: 20), b = CGPoint(x: 210, y: 120)
    try await DragPath(from: a, to: b).run(hold: 0.5, sleep: { events.pause($0) }, post: { events.add($0, $1) })
    let all = events.all
    #expect(all.first?.0 == .down && all.first?.1 == a)
    #expect(all.last?.0 == .up && all.last?.1 == b)
    #expect((24...40).contains(events.moves))
    let slept = events.slept
    #expect(slept.first == 0.5 && slept.contains(DragPath.pressWait) && slept.last == DragPath.endWait)
}

@Test func stoppingDuringHoldLetsGoAtTheStart() async throws {
    let events = Events(), a = CGPoint(x: 10, y: 20), b = CGPoint(x: 210, y: 120)
    let task = Task {
        try await DragPath(from: a, to: b).run(hold: 5, sleep: { _ in try await Task.sleep(for: .milliseconds(10)) }, post: { events.add($0, $1) })
    }
    while events.count == 0 { try await Task.sleep(for: .milliseconds(1)) }
    task.cancel()
    do { try await task.value } catch {}
    let all = events.all
    #expect(all.map(\.0) == [.down, .move, .up])
    #expect(all.last?.1 == a)
}

@Test func cancellationGoesBackBeforeLettingGo() async throws {
    let events = Events(), a = CGPoint(x: 0, y: 0), b = CGPoint(x: 400, y: 0)
    let task = Task {
        try await DragPath(from: a, to: b).run(hold: 0, sleep: { _ in try await Task.sleep(for: .milliseconds(4)) }, post: { events.add($0, $1) })
    }
    while events.moves < 3 { try await Task.sleep(for: .milliseconds(1)) }
    task.cancel()
    do { try await task.value } catch {}
    let all = events.all
    guard let last = all.last, last.0 == .up else { Issue.record("nothing was let go"); return }
    #expect(all.filter { $0.0 == .up }.count == 1 && all.firstIndex { $0.0 == .up } == all.count - 1)
    #expect(last.1 == a && all[all.count - 2].1 == a)
    #expect(!all.contains { $0.1 == b })
}

@Test func aChainMayHoverAndHold() {
    #expect(Later(["do": "hover", "on": "More"]) != nil)
    #expect(Later(["do": "long_press", "on": "Tile", "seconds": 1]) != nil)
    #expect(Later(["do": "drag", "x": 1, "y": 1, "to_x": 5, "to_y": 5]) == nil)
}
