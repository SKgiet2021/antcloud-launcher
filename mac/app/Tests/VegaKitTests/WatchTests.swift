import Foundation
import Testing
@testable import VegaKit

@MainActor private final class TestClock {
    private(set) var now: Date
    private var nextID = 0
    private var sleepers: [(id: Int, deadline: Date, continuation: CheckedContinuation<Void, Error>)] = []
    private(set) var asked: [TimeInterval] = []

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) { now = start }

    var pending: Int { sleepers.count }

    func sleep(_ seconds: TimeInterval) async throws {
        asked.append(seconds)
        let id = nextID
        nextID += 1
        let deadline = now.addingTimeInterval(seconds)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    sleepers.append((id, deadline, continuation))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    private func cancel(_ id: Int) {
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return }
        let sleeper = sleepers.remove(at: index)
        sleeper.continuation.resume(throwing: CancellationError())
    }

    func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    func advance(_ seconds: TimeInterval) async {
        await settle()
        now = now.addingTimeInterval(seconds)
        await resumeDue()
        await settle()
    }

    private func resumeDue() async {
        while true {
            let due = sleepers.enumerated()
                .filter { $0.element.deadline <= now }
                .sorted { $0.element.deadline < $1.element.deadline }
            guard let first = due.first else { return }
            let sleeper = sleepers.remove(at: first.offset)
            sleeper.continuation.resume()
            await settle()
        }
    }
}

@MainActor private final class Box {
    var looks: [[String]?] = []
    var told: [(WatchWish, Watcher.End)] = []
    var looksMade = 0

    func look() -> [String]? {
        looksMade += 1
        guard !looks.isEmpty else { return [] }
        return looks.removeFirst()
    }
}

@MainActor private final class Gate {
    var started = false
    private var waiting: CheckedContinuation<[String]?, Never>?

    func look() async -> [String]? {
        started = true
        return await withCheckedContinuation { self.waiting = $0 }
    }

    func release(_ lines: [String]?) {
        waiting?.resume(returning: lines)
        waiting = nil
    }
}

private func found(_ phrase: String, in lines: [String]) -> Bool {
    Watcher.contains(Watcher.tokens(phrase), in: lines)
}

@MainActor private func makeWatcher(_ clock: TestClock, _ box: Box) -> Watcher {
    Watcher(
        look: { box.look() },
        tell: { wish, end in box.told.append((wish, end)) },
        now: { clock.now },
        sleep: { try await clock.sleep($0) }
    )
}

// MARK: Start and stop

@Test @MainActor func startRefusesEmptyWordsOrASingleLetter() async {
    let clock = TestClock()
    let box = Box()
    let watcher = makeWatcher(clock, box)
    for words in ["", "   ", "a", "A", "7", "...", "é"] {
        let sentence = watcher.start(WatchWish(what: "the download is finished", words: words))
        #expect(!sentence.isEmpty)
        #expect(sentence.hasSuffix("."))
        #expect(watcher.wish == nil)
    }
    let noTime = watcher.start(WatchWish(what: "the download is finished", words: "Done", minutes: 0))
    #expect(!noTime.isEmpty)
    #expect(watcher.wish == nil)
    await clock.settle()
    #expect(clock.asked.isEmpty)
    #expect(box.looksMade == 0)
    #expect(watcher.stop() == "I am not watching anything.")
}

@Test @MainActor func startSaysWhatIsWatchedAndForHowLong() async {
    let clock = TestClock()
    let box = Box()
    let watcher = makeWatcher(clock, box)
    let appear = WatchWish(what: "the download is finished", words: "Download complete", minutes: 30)
    let said = watcher.start(appear)
    #expect(said.contains("the download is finished"))
    #expect(said.contains("30 minutes"))
    #expect(said.contains("to appear"))
    #expect(said.hasSuffix("."))
    #expect(watcher.wish == appear)

    let gone = WatchWish(what: "the upload is done", words: "Uploading", gone: true, minutes: 1)
    let saidGone = watcher.start(gone)
    #expect(saidGone.contains("the upload is done"))
    #expect(saidGone.contains("to go away"))
    #expect(saidGone.contains("1 minute"))
    #expect(saidGone.hasSuffix("."))
    #expect(watcher.wish == gone)

    #expect(watcher.stop() == "Stopped watching the screen.")
    #expect(watcher.wish == nil)
    #expect(watcher.stop() == "I am not watching anything.")
    await clock.advance(100)
    #expect(box.told.isEmpty)
}

@Test @MainActor func startReplacesTheOneBeforeAndStopEndsSilently() async {
    let clock = TestClock()
    let box = Box()
    box.looks = [["Idle"], ["Idle"], ["Done"], ["Done"]]
    let watcher = makeWatcher(clock, box)
    let first = WatchWish(what: "first", words: "Done", minutes: 10)
    let second = WatchWish(what: "second", words: "Done", minutes: 20)
    _ = watcher.start(first)
    await clock.advance(5)
    #expect(box.looksMade == 1)
    let replaced = watcher.start(second)
    #expect(replaced.contains("second"))
    #expect(watcher.wish == second)
    await clock.settle()
    await clock.advance(5)
    #expect(box.looksMade == 2)
    #expect(box.told.isEmpty)
    #expect(watcher.stop() == "Stopped watching the screen.")
    #expect(watcher.wish == nil)
    await clock.advance(100)
    #expect(box.looksMade == 2)
    #expect(box.told.isEmpty)
    #expect(clock.pending == 0)
}

@Test @MainActor func astraReviewLatePictureCannotTriggerAnExpiredWatch() async {
    let clock = TestClock(), gate = Gate()
    var first = true
    var ends: [Watcher.End] = []
    let watcher = Watcher(
        look: {
            if first { first = false; return ["Working"] }
            return await gate.look()
        },
        tell: { _, end in ends.append(end) },
        now: { clock.now },
        sleep: { try await clock.sleep($0) }
    )
    _ = watcher.start(WatchWish(what: "done", words: "Done", minutes: 1))
    await clock.advance(5)
    await clock.advance(15)
    #expect(gate.started)
    await clock.advance(41)
    gate.release(["Done"])
    await clock.settle()
    #expect(ends == [.timeUp])
}

@Test @MainActor func stopDuringALookNeverTellsAfterwards() async {
    let clock = TestClock()
    let gate = Gate()
    var told = 0
    let watcher = Watcher(
        look: { await gate.look() },
        tell: { _, _ in told += 1 },
        now: { clock.now },
        sleep: { try await clock.sleep($0) }
    )
    _ = watcher.start(WatchWish(what: "it is done", words: "Done", minutes: 10))
    await clock.advance(5)
    #expect(gate.started)
    #expect(watcher.stop() == "Stopped watching the screen.")
    gate.release(["Done"])
    await clock.settle()
    #expect(told == 0)
    #expect(watcher.wish == nil)
    #expect(clock.pending == 0)
}

@Test @MainActor func deinitCancelsTheWatch() async {
    let clock = TestClock()
    let box = Box()
    weak var weakWatcher: Watcher?
    do {
        let watcher = makeWatcher(clock, box)
        weakWatcher = watcher
        _ = watcher.start(WatchWish(what: "it is done", words: "Done", minutes: 10))
        await clock.advance(5)
        #expect(box.looksMade == 1)
        #expect(clock.pending == 1)
    }
    await clock.settle()
    #expect(weakWatcher == nil)
    #expect(clock.pending == 0)
    await clock.advance(60)
    #expect(box.looksMade == 1)
    #expect(box.told.isEmpty)
}

// MARK: Looking and telling

@Test @MainActor func looksAtFiveThenEveryFifteenSecondsAndTellsOnce() async {
    let clock = TestClock()
    let box = Box()
    box.looks = [["Downloading"], ["Downloading"], ["Download complete"]]
    let watcher = makeWatcher(clock, box)
    let wish = WatchWish(what: "the download is finished", words: "Download complete", minutes: 60)
    _ = watcher.start(wish)
    await clock.advance(5)
    #expect(box.looksMade == 1)
    #expect(clock.asked == [5, 15])
    #expect(box.told.isEmpty)
    await clock.advance(15)
    #expect(box.looksMade == 2)
    #expect(clock.asked == [5, 15, 15])
    #expect(box.told.isEmpty)
    await clock.advance(15)
    #expect(box.looksMade == 3)
    #expect(box.told.count == 1)
    #expect(box.told.first?.0 == wish)
    #expect(box.told.first?.1 == .happened)
    #expect(watcher.wish == nil)
    await clock.advance(90)
    #expect(box.looksMade == 3)
    #expect(box.told.count == 1)
    #expect(clock.pending == 0)
}

@Test @MainActor func wordsAtTheFirstLookCountOnlyWhenStillThereAtTheSecond() async {
    // There at the first look, gone at the second, back at the third: told at the third.
    let clock = TestClock()
    let box = Box()
    box.looks = [["Done"], ["Nothing"], ["Done"]]
    let watcher = makeWatcher(clock, box)
    let wish = WatchWish(what: "it finished", words: "Done", minutes: 10)
    _ = watcher.start(wish)
    await clock.advance(5)
    #expect(box.told.isEmpty)
    await clock.advance(15)
    #expect(box.told.isEmpty)
    await clock.advance(15)
    #expect(box.told.count == 1)
    #expect(box.told.first?.1 == .happened)
    _ = watcher.stop()

    // There at the first and still there at the second: told at the second.
    let clock2 = TestClock()
    let box2 = Box()
    box2.looks = [["Done"], ["Done"]]
    let watcher2 = makeWatcher(clock2, box2)
    _ = watcher2.start(wish)
    await clock2.advance(5)
    #expect(box2.told.isEmpty)
    await clock2.advance(15)
    #expect(box2.told.count == 1)
    #expect(box2.told.first?.1 == .happened)

    // nil counts for nothing: there, nil, there still confirms at the third look.
    let clock3 = TestClock()
    let box3 = Box()
    box3.looks = [["Done"], nil, ["Done"]]
    let watcher3 = makeWatcher(clock3, box3)
    _ = watcher3.start(wish)
    await clock3.advance(5)
    #expect(box3.told.isEmpty)
    await clock3.advance(15)
    #expect(box3.told.isEmpty)
    await clock3.advance(15)
    #expect(box3.told.count == 1)
    #expect(box3.told.first?.1 == .happened)
}

@Test @MainActor func timeUpAfterTheMinutes() async {
    let clock = TestClock()
    let box = Box()
    box.looks = [["Idle"], ["Idle"], ["Idle"], ["Idle"], ["Done"]]
    let watcher = makeWatcher(clock, box)
    let wish = WatchWish(what: "it is done", words: "Done", minutes: 1)
    _ = watcher.start(wish)
    await clock.advance(5)
    for _ in 0..<3 { await clock.advance(15) }
    #expect(box.looksMade == 4)
    #expect(box.told.isEmpty)
    await clock.advance(15) // 65 seconds: time is up before the next look
    #expect(box.looksMade == 4)
    #expect(box.told.count == 1)
    #expect(box.told.first?.0 == wish)
    #expect(box.told.first?.1 == .timeUp)
    #expect(watcher.wish == nil)
    await clock.advance(100)
    #expect(box.looksMade == 4)
    #expect(box.told.count == 1)
}

@Test @MainActor func looksBecomeRarerAfterTenMinutes() async {
    let clock = TestClock()
    let box = Box()
    let watcher = makeWatcher(clock, box)
    _ = watcher.start(WatchWish(what: "it is done", words: "Done", minutes: 30))
    await clock.advance(5)
    #expect(clock.asked == [5, 15])
    for _ in 0..<40 { await clock.advance(15) } // last look at 605 seconds
    #expect(clock.now.timeIntervalSince1970 - 1_700_000_000 == 605)
    #expect(clock.asked.last == 30)
    #expect(clock.asked.dropLast().allSatisfy { $0 == 15 || $0 == 5 })
    let looksBefore = box.looksMade
    await clock.advance(29)
    #expect(box.looksMade == looksBefore)
    await clock.advance(1)
    #expect(box.looksMade == looksBefore + 1)
    await clock.advance(29)
    #expect(box.looksMade == looksBefore + 1)
    await clock.advance(1)
    #expect(box.looksMade == looksBefore + 2)
    _ = watcher.stop()
}

// MARK: Words gone

@Test @MainActor func goneNeedsTheWordsSeenOnceThenMissingAtTwoLooks() async {
    let clock = TestClock()
    let box = Box()
    box.looks = [["Rendering"], nil, [], nil, ["Rendering"], [], []]
    let watcher = makeWatcher(clock, box)
    let wish = WatchWish(what: "the render is done", words: "Rendering", gone: true, minutes: 10)
    _ = watcher.start(wish)
    await clock.advance(5) // seen
    #expect(box.told.isEmpty)
    await clock.advance(15) // nil
    #expect(box.told.isEmpty)
    await clock.advance(15) // missing once
    #expect(box.told.isEmpty)
    await clock.advance(15) // nil
    #expect(box.told.isEmpty)
    await clock.advance(15) // seen again: the missing streak starts over
    #expect(box.told.isEmpty)
    await clock.advance(15) // missing once
    #expect(box.told.isEmpty)
    await clock.advance(15) // missing twice: gone
    #expect(box.told.count == 1)
    #expect(box.told.first?.0 == wish)
    #expect(box.told.first?.1 == .happened)
    #expect(watcher.wish == nil)
    await clock.advance(60)
    #expect(box.told.count == 1)
}

@Test @MainActor func goneNeverSeenWithinTwoMinutesIsLost() async {
    let clock = TestClock()
    let box = Box()
    box.looks = []
    let watcher = makeWatcher(clock, box)
    let wish = WatchWish(what: "the render is done", words: "Rendering", gone: true, minutes: 10)
    _ = watcher.start(wish)
    await clock.advance(5)
    for _ in 0..<7 { await clock.advance(15) } // 110 seconds, 8 looks
    #expect(box.looksMade == 8)
    #expect(box.told.isEmpty)
    await clock.advance(15) // 125 seconds: never seen in the first two minutes
    #expect(box.looksMade == 9)
    #expect(box.told.count == 1)
    #expect(box.told.first?.0 == wish)
    #expect(box.told.first?.1 == .lost)
    #expect(watcher.wish == nil)
}

// MARK: No look and lost

@Test @MainActor func twentyNilsInARowLoseTheWatch() async {
    let clock = TestClock()
    let box = Box()
    box.looks = Array(repeating: nil, count: 25)
    let watcher = makeWatcher(clock, box)
    _ = watcher.start(WatchWish(what: "it is done", words: "Done", minutes: 10))
    await clock.advance(5) // nil 1
    for _ in 0..<18 { await clock.advance(15) } // nils 2 to 19
    #expect(box.looksMade == 19)
    #expect(box.told.isEmpty)
    await clock.advance(15) // nil 20
    #expect(box.looksMade == 20)
    #expect(box.told.count == 1)
    #expect(box.told.first?.1 == .lost)
    #expect(watcher.wish == nil)
    await clock.advance(60)
    #expect(box.looksMade == 20)
    #expect(box.told.count == 1)
}

@Test @MainActor func aRealLookClearsTheNilStreak() async {
    let clock = TestClock()
    let box = Box()
    var looks: [[String]?] = Array(repeating: nil, count: 19)
    looks.append(["Idle"]) // 20th look is real
    looks.append(contentsOf: Array(repeating: nil, count: 20))
    box.looks = looks
    let watcher = makeWatcher(clock, box)
    _ = watcher.start(WatchWish(what: "it is done", words: "Done", minutes: 10))
    await clock.advance(5)
    for _ in 0..<19 { await clock.advance(15) }
    #expect(box.looksMade == 20)
    #expect(box.told.isEmpty)
    for _ in 0..<18 { await clock.advance(15) }
    #expect(box.looksMade == 38)
    #expect(box.told.isEmpty)
    await clock.advance(15) // 19th nil in a row
    #expect(box.looksMade == 39)
    #expect(box.told.isEmpty)
    await clock.advance(15) // 20th nil in a row
    #expect(box.looksMade == 40)
    #expect(box.told.count == 1)
    #expect(box.told.first?.1 == .lost)
}

@Test @MainActor func tenMinutesWithoutALookLosesTheWatch() async {
    let clock = TestClock()
    let box = Box()
    box.looks = [["Idle"], ["Done"]]
    let watcher = makeWatcher(clock, box)
    _ = watcher.start(WatchWish(what: "it is done", words: "Done", minutes: 30))
    await clock.advance(5)
    #expect(box.looksMade == 1)
    await clock.advance(600) // the clock moves on without a look
    #expect(box.looksMade == 1)
    #expect(box.told.count == 1)
    #expect(box.told.first?.1 == .lost)
    #expect(watcher.wish == nil)
}

// MARK: Finding words

@Test func findingIgnoresCaseAccentsPunctuationAndLineBreaks() {
    #expect(found("download complete", in: ["Download", "complete"]))
    #expect(found("download complete", in: ["System Download", "complete — 100%"]))
    #expect(found("download complete", in: ["The download is complete"]) == false)
    #expect(found("café listo", in: ["CAFE LISTO"]))
    #expect(found("sesión", in: ["Sesion terminada"]))
    #expect(found("100%", in: ["Battery 100 %"]))
    #expect(found("100%", in: ["Battery 100%"]))
    #expect(found("don't save", in: ["Don’t save"]))
}

@Test func findingNeedsWholeWordsAndExactNumbers() {
    #expect(found("done", in: ["abandoned"]) == false)
    #expect(found("done", in: ["All done!"]))
    #expect(found("100%", in: ["10%"]) == false)
    #expect(found("100%", in: ["1000%"]) == false)
    #expect(found("100%", in: ["100.5%"]) == false)
    #expect(found("2.0", in: ["version 2.0"]) )
    #expect(found("2.0", in: ["version 2.1"]) == false)
    #expect(found("level 5", in: ["level 6"]) == false)
    #expect(found("12345", in: ["12346"]) == false)
    #expect(found("version 2.0", in: ["version 2.1"]) == false)
    #expect(found("mp3", in: ["mp4"]) == false)
}

@Test func findingAllowsOneWrongLetterFromFiveLettersOn() {
    #expect(found("download", in: ["downloid"]))
    #expect(found("complete", in: ["completa"]))
    #expect(found("start", in: ["starr"]))
    #expect(found("done", in: ["dune"]) == false)
    #expect(found("download", in: ["downlaod"]) == false) // two letters out of place
    #expect(found("complete", in: ["cmplte"]) == false)
}

@Test @MainActor func aSpokenPhraseFoundAcrossNeighbouringWordsTellsOnce() async {
    let clock = TestClock()
    let box = Box()
    box.looks = [["System Update", "complete — restart now"], ["System Update", "complete — restart now"]]
    let watcher = makeWatcher(clock, box)
    let wish = WatchWish(what: "the update is ready", words: "Update complete", minutes: 5)
    _ = watcher.start(wish)
    await clock.advance(5)
    #expect(box.told.isEmpty)
    await clock.advance(15)
    #expect(box.told.count == 1)
    #expect(box.told.first?.1 == .happened)
    #expect(box.told.first?.0 == wish)
}

@Test @MainActor func aLongJobDoesNotEndTheWatch() async {
    let clock = TestClock()
    let box = Box()
    let watcher = makeWatcher(clock, box)
    var busy = true
    watcher.paused = { busy }
    let wish = WatchWish(what: "the download is finished", words: "Done", minutes: 60)
    _ = watcher.start(wish)
    for _ in 0..<130 { await clock.advance(5) }
    #expect(box.looksMade == 0)
    #expect(box.told.isEmpty && watcher.wish == wish)
    busy = false
    for _ in 0..<7 { await clock.advance(5) }
    #expect(box.looksMade >= 1)
    #expect(watcher.wish == wish || !box.told.isEmpty)
}
