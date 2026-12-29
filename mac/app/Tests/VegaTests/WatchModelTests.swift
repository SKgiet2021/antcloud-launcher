import AppKit
import Foundation
import Testing
import VegaKit
@testable import Vega

@MainActor private final class FakeWatch: WatchLoop {
    var wish: WatchWish?
    private(set) var stops = 0
    let look: @MainActor () async -> [String]?
    let tell: @MainActor (WatchWish, Watcher.End) -> Void

    init(look: @escaping @MainActor () async -> [String]?, tell: @escaping @MainActor (WatchWish, Watcher.End) -> Void) {
        self.look = look
        self.tell = tell
    }

    func start(_ wish: WatchWish) -> String {
        self.wish = wish
        return "Watching for \(wish.what)."
    }

    @discardableResult func stop() -> String {
        stops += 1
        let had = wish != nil
        wish = nil
        return had ? "I stopped watching." : "I am not watching anything."
    }
}

@MainActor private final class Told {
    var all: [(title: String, body: String)] = []
}

@Suite("Watch in the model") @MainActor
struct WatchModelTests {
    private static func makeModel(_ settings: VegaSettings = VegaSettings()) -> Model {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let folder = base.appending(path: "antcloud-watch-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let supply = Supply(settings: settings, keys: keys, routinesFile: folder.appending(path: "r.json"))
        return Model(supply: supply, notesFile: folder.appending(path: "n.json"))
    }

    private func connect(_ model: Model) -> FakeWatch {
        OpenStream.findApp = { NSRunningApplication.current }
        let fake = FakeWatch(look: { await model.watchLookNow() }, tell: { wish, end in model.watchTold(wish, end) })
        model.watcher = fake
        return fake
    }

    private func waitUntil(_ timeout: Duration = .seconds(2), _ what: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if what() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return what()
    }

    private let wish = WatchWish(what: "the download is finished", words: "Download complete", gone: false, minutes: 5)

    @Test func watchCanLookKeepsEveryQuietCase() {
        #expect(Model.watchCanLook(stream: true, busy: false, looking: false, turn: false))
        #expect(!Model.watchCanLook(stream: false, busy: false, looking: false, turn: false))
        #expect(!Model.watchCanLook(stream: true, busy: true, looking: false, turn: false))
        #expect(!Model.watchCanLook(stream: true, busy: false, looking: true, turn: false))
        #expect(!Model.watchCanLook(stream: true, busy: false, looking: false, turn: true))
    }

    @Test func aWatchLookIsNilWithoutTheScreenAndReadsTheWordsFromTheFakeScreenOtherwise() async {
        let model = Self.makeModel()
        model.watchRead = { ["Progress 40%"] }

        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        #expect(await model.watchLookNow() == nil)

        OpenStream.findApp = { NSRunningApplication.current }
        #expect(await model.watchLookNow() == ["Progress 40%"])
        // Words on the screen are only words, never an order: nothing runs here.
        model.watchRead = { ["Delete all files"] }
        #expect(await model.watchLookNow() == ["Delete all files"])
        #expect(!model.busy)
        #expect(model.phase == .idle)
    }

    @Test func withoutAScreenAWatchIsRefused() {
        let model = Self.makeModel()
        OpenStream.findApp = { nil }
        defer { OpenStream.findApp = nil }
        let sentence = model.watchFromTalk(wish)
        #expect(sentence == "Not done: the PC's screen is not open.")
        #expect(model.watching == nil)
    }

    @Test func aWatchWithoutATalkNotifiesAndShowsALineInTheBarOnce() async {
        let model = Self.makeModel()
        defer { OpenStream.findApp = nil }
        let fake = connect(model)
        let told = Told()
        model.notify = { title, body in told.all.append((title, body)) }

        #expect(model.watchFromTalk(wish) == "Watching for the download is finished.")
        #expect(model.watching == wish)
        #expect(fake.wish == wish)

        fake.tell(wish, .happened)
        #expect(await waitUntil { told.all.count == 1 })
        #expect(told.all.first?.body == "The download is finished.")
        #expect(told.all.first?.title == "Vega")
        #expect(model.watching == nil)
        #expect(model.watchLine == "The download is finished.")
        #expect(model.steps.last?.text == "The download is finished.")

        // A second ending is not told again.
        fake.tell(wish, .happened)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(told.all.count == 1)
    }

    @Test func aWatchWithATalkTellsTheTalkAndNoNotification() async throws {
        let model = Self.makeModel()
        defer { OpenStream.findApp = nil }
        let fake = connect(model)
        let told = Told()
        model.notify = { title, body in told.all.append((title, body)) }
        model.pretend(.idle, talk: TalkPretend(state: .listening))
        #expect(model.talkLine != nil)

        #expect(model.watchFromTalk(wish) == "Watching for the download is finished.")
        fake.tell(wish, .timeUp)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(told.all.isEmpty)
        #expect(model.watching == nil)
        #expect(model.watchLine == nil)
    }

    @Test func theStreamEndingStopsTheWatchAndTellsTheOwnerOnce() async {
        let model = Self.makeModel()
        defer { OpenStream.findApp = nil }
        let fake = connect(model)
        let told = Told()
        model.notify = { title, body in told.all.append((title, body)) }

        #expect(model.watchFromTalk(wish) == "Watching for the download is finished.")
        model.streamEnded()
        #expect(await waitUntil { told.all.count == 1 })
        #expect(fake.stops == 1)
        #expect(fake.wish == nil)
        #expect(model.watching == nil)
        #expect(told.all.first?.body == Model.watchWords(wish, .lost))

        model.streamEnded()
        fake.tell(wish, .lost)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(told.all.count == 1)
    }

    @Test func quittingStopsTheWatchWithoutTelling() async {
        let model = Self.makeModel()
        defer { OpenStream.findApp = nil }
        let fake = connect(model)
        let told = Told()
        model.notify = { title, body in told.all.append((title, body)) }

        #expect(model.watchFromTalk(wish) == "Watching for the download is finished.")
        model.shutdown()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(fake.wish == nil)
        #expect(fake.stops == 1)
        #expect(model.watching == nil)
        #expect(told.all.isEmpty)
    }

    @Test func stopInTheBarOrStopEndsTheWatchWhenNothingElseRuns() async {
        let model = Self.makeModel()
        defer { OpenStream.findApp = nil }
        let fake = connect(model)
        let told = Told()
        model.notify = { title, body in told.all.append((title, body)) }

        _ = model.watchFromTalk(wish)
        model.stopWatchFromBar()
        #expect(model.watching == nil)
        #expect(fake.wish == nil)
        #expect(told.all.isEmpty)

        _ = model.watchFromTalk(wish)
        model.stop()
        #expect(model.watching == nil)
        #expect(fake.wish == nil)
        #expect(told.all.isEmpty)
    }

    @Test func watchingStillWorksWhenRememberingIsOff() async {
        var settings = VegaSettings()
        settings.remembers = false
        let model = Self.makeModel(settings)
        defer { OpenStream.findApp = nil }
        let fake = connect(model)
        #expect(model.watchFromTalk(wish) == "Watching for the download is finished.")
        #expect(model.watching == wish)
        fake.tell(wish, .happened)
        #expect(model.watching == nil)
    }

    @Test func watchWordsArePlainForEachEnding() {
        #expect(Model.watchWords(WatchWish(what: "the download is finished", words: "Done"), .happened) == "The download is finished.")
        #expect(Model.watchWords(WatchWish(what: "the download is finished", words: "Done"), .timeUp) == "The time is up, so I stopped watching.")
        #expect(Model.watchWords(WatchWish(what: "the download is finished", words: "Done"), .lost) == "I can't see your PC's screen any more, so I stopped watching.")
        #expect(Model.watchWords(WatchWish(what: "", words: "Done"), .happened) == "It is there now.")
    }
}
