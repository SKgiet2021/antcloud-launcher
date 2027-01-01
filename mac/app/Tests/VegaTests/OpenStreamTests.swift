import CoreGraphics
import Foundation
import Testing
import VegaKit
@testable import Vega

// MARK: - Where the PC's picture is on the screen

@Suite(.serialized) @MainActor
struct OpenStreamAreaTests {
    private let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    private let bar: CGFloat = 28

    @Test func aNormalWindowLosesItsTitleBar() {
        let window = CGRect(x: 300, y: 200, width: 1280, height: 748)
        #expect(OpenStream.picture(of: window, displays: [display], menuBar: true, bar: bar) == CGRect(x: 300, y: 228, width: 1280, height: 720))
    }

    @Test func aFullScreenWindowKeepsTheWholeDisplay() {
        let window = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        #expect(OpenStream.picture(of: window, displays: [display], menuBar: true, bar: bar) == window)
    }

    @Test func aFullScreenWindowOnANotchedMacKeepsItsStrip() {
        let mac = CGRect(x: 0, y: 0, width: 2056, height: 1329)
        let window = CGRect(x: 0, y: 39, width: 2056, height: 1290)
        #expect(OpenStream.picture(of: window, displays: [mac], menuBar: false, bar: bar) == CGRect(x: 0, y: 105, width: 2056, height: 1157))
    }

    @Test func aZoomedWindowWithAMenuBarStillLosesItsTitleBarAndGetsBars() {
        let mac = CGRect(x: 0, y: 0, width: 2056, height: 1329)
        let window = CGRect(x: 0, y: 39, width: 2056, height: 1290)
        // A menu bar is there, so this window is not full screen even though it is as wide as the display.
        #expect(OpenStream.picture(of: window, displays: [mac], menuBar: true, bar: bar) == CGRect(x: 0, y: 119, width: 2056, height: 1157))
    }

    @Test func aWideWindowGetsBlackBarsOnTheSides() {
        let window = CGRect(x: 40, y: 60, width: 1800, height: 828)
        #expect(OpenStream.picture(of: window, displays: [display], menuBar: true, bar: bar) == CGRect(x: 228, y: 88, width: 1423, height: 800))
    }

    @Test func aTallWindowGetsBlackBarsAboveAndBelow() {
        // 900 by 800 below the 28 point title bar.
        let window = CGRect(x: 500, y: 100, width: 900, height: 828)
        #expect(OpenStream.picture(of: window, displays: [display], menuBar: true, bar: bar) == CGRect(x: 500, y: 274, width: 900, height: 507))
    }

    @Test func aFullScreenStreamOnAnotherDisplayIsFound() {
        let first = CGRect(x: 0, y: 0, width: 2056, height: 1329), second = CGRect(x: 2056, y: 0, width: 1920, height: 1080)
        let window = CGRect(x: 2056, y: 0, width: 1920, height: 1080)
        #expect(OpenStream.picture(of: window, displays: [first, second], menuBar: true, bar: bar) == window)
        // A second display that sits a little lower has another origin.
        let low = CGRect(x: 2056, y: 249, width: 1920, height: 1080)
        #expect(OpenStream.picture(of: low, displays: [first, low], menuBar: true, bar: bar) == low)
    }

    @Test func aWindowMostlyOffTheScreenIsNotAPlaceToPoint() {
        let window = CGRect(x: 100, y: 1350, width: 1280, height: 748)
        #expect(OpenStream.picture(of: window, displays: [display], menuBar: true, bar: bar) == nil)
        // Not touching any display at all.
        #expect(OpenStream.picture(of: CGRect(x: 9000, y: 0, width: 1280, height: 748), displays: [display], menuBar: true, bar: bar) == nil)
    }

    @Test func theLargestOnScreenWindowOfTheStreamAtLayerZeroCounts() {
        let windows = [
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 0, y: 0, width: 400, height: 300)),
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 100, y: 100, width: 1280, height: 748)),
            LayeredWindow(owner: 8, layer: 0, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            LayeredWindow(owner: 7, layer: 3, bounds: CGRect(x: 0, y: 0, width: 3000, height: 2000)),
            LayeredWindow(owner: 7, layer: 0, alpha: 0, bounds: CGRect(x: 0, y: 0, width: 2000, height: 1500)),
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 0, y: 0, width: 200, height: 150)),
        ]
        #expect(OpenStream.window(of: 7, in: windows) == CGRect(x: 100, y: 100, width: 1280, height: 748))
        #expect(OpenStream.window(of: 9, in: windows) == nil)
    }

    @Test func withoutARunningStreamThereIsNoArea() {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        #expect(!OpenStream.running)
        #expect(OpenStream.area() == nil)
    }
}

// MARK: - One use of the PC

@MainActor
private final class Counts {
    var begins = 0
    var releases = 0
    var closes = 0
    var hands = 0
}

/// Holds the release of the PC until the line is closed, like a stream that does not answer in time.
@MainActor
private final class Gate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func open() {
        opened = true
        waiting?.resume()
        waiting = nil
    }
}

@MainActor
private func until(timeout: Duration = .seconds(3), _ what: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if what() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return what()
}

@Suite(.serialized) @MainActor
struct StreamTurnTests {
    @Test func handEventsAreHeededOnlyWhileHeedsHandIsTrue() async throws {
        let (hands, more) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let counts = Counts()
        let engine = StreamEngine(hands: hands, begin: {}, release: {}, close: {}, hand: { counts.hands += 1 })
        try await engine.begin()
        #expect(engine.heedsHand)

        // While Vega waits for the person's answer, their hand is not taking over.
        engine.heedsHand = false
        more.yield(())
        try await Task.sleep(for: .milliseconds(120))
        #expect(counts.hands == 0)

        engine.heedsHand = true
        more.yield(())
        #expect(await until { counts.hands == 1 })
        try await Task.sleep(for: .milliseconds(80))
        #expect(counts.hands == 1)

        // Once the turn is over, the person's hand is their own again.
        await engine.end()
        more.yield(())
        try await Task.sleep(for: .milliseconds(80))
        #expect(counts.hands == 1)
    }

    @Test func endStillLetsGoWhenTheCallerWasCancelled() async throws {
        let (hands, _) = AsyncStream<Void>.makeStream()
        let counts = Counts()
        let engine = StreamEngine(hands: hands, begin: {}, release: {
            try? await Task.sleep(for: .milliseconds(120))
            counts.releases += 1
        }, close: { counts.closes += 1 }, hand: {})
        try await engine.begin()

        let clock = ContinuousClock(), start = clock.now
        let caller = Task { () -> Void in
            // Cancelled while it waits, as the task of a stopped run is.
            try? await Task.sleep(for: .seconds(30))
            await engine.end()
        }
        caller.cancel()
        await caller.value
        #expect(counts.releases == 1)
        #expect(counts.closes == 1)
        #expect(start.duration(to: clock.now) < .seconds(2))
    }

    @Test func aCallerCancelledWhileEndWaitsStillGetsTheEnd() async throws {
        let (hands, _) = AsyncStream<Void>.makeStream()
        let counts = Counts()
        let engine = StreamEngine(hands: hands, begin: {}, release: {
            try? await Task.sleep(for: .milliseconds(120))
            counts.releases += 1
        }, close: { counts.closes += 1 }, hand: {})
        try await engine.begin()

        let caller = Task { await engine.end() }
        try await Task.sleep(for: .milliseconds(20))
        caller.cancel()
        await caller.value
        #expect(counts.releases == 1)
        #expect(counts.closes == 1)
    }

    @Test func endTwiceLetsGoOnceAndTheSecondCallWaitsForTheFirst() async throws {
        let (hands, _) = AsyncStream<Void>.makeStream()
        let counts = Counts()
        let engine = StreamEngine(hands: hands, begin: {}, release: {
            try? await Task.sleep(for: .milliseconds(150))
            counts.releases += 1
        }, close: { counts.closes += 1 }, hand: {})
        try await engine.begin()

        let first = Task { await engine.end() }
        try await Task.sleep(for: .milliseconds(30))
        let second = Task { await engine.end() }
        await second.value
        // The second call came back only after the first had let go.
        #expect(counts.releases == 1)
        await first.value
        #expect(counts.releases == 1)
        #expect(counts.closes == 1)

        // After the end, one more call returns at once and lets go no again.
        await engine.end()
        #expect(counts.releases == 1)
        #expect(counts.closes == 1)
    }

    @Test func endFinishesEvenWhenTheStreamDoesNotAnswer() async throws {
        let (hands, _) = AsyncStream<Void>.makeStream()
        let gate = Gate()
        let counts = Counts()
        let engine = StreamEngine(hands: hands, begin: {}, release: {
            // A stream that never answers vega.end on its own.
            await gate.wait()
            counts.releases += 1
        }, close: {
            counts.closes += 1
            gate.open()
        }, hand: {})
        try await engine.begin()

        let clock = ContinuousClock(), start = clock.now
        await engine.end()
        #expect(start.duration(to: clock.now) < .seconds(4))
        #expect(await until(timeout: .seconds(20)) { counts.releases == 1 })
        #expect(counts.closes >= 1)
    }

    @Test func aFailedBeginClosesWhatWasOpened() async throws {
        let (hands, more) = AsyncStream<Void>.makeStream()
        let counts = Counts()
        let engine = StreamEngine(hands: hands, begin: {
            counts.begins += 1
            throw PilotError.pc("The stream is not running.")
        }, release: { counts.releases += 1 }, close: { counts.closes += 1 }, hand: { counts.hands += 1 })
        do {
            try await engine.begin()
            Issue.record("begin did not fail")
        } catch let error as PilotError {
            guard case .pc(let why) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(why == "The stream is not running.")
        }
        await engine.abandon()
        #expect(counts.begins == 1)
        #expect(counts.releases == 0)
        #expect(counts.closes == 1)
        // No listener was left behind.
        more.yield(())
        try await Task.sleep(for: .milliseconds(80))
        #expect(counts.hands == 0)
    }

    @Test func beginWithoutARunningStreamGivesNoStream() async {
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        do {
            _ = try await StreamTurn.begin(hand: {})
            Issue.record("begin worked without a stream")
        } catch let error as PilotError {
            guard case .noStream = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }
}
