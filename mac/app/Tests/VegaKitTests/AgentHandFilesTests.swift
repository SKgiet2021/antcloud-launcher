import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let screen = CGSize(width: 1280, height: 720)

private func makeView(_ marks: [AgentMark] = [], words: [String] = [], window: String? = nil, controls: [Control] = [], jpeg: String = "a") -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    var seen = Sight(jpeg: Data(jpeg.utf8), size: screen, words: list, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class FakePC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ text: String) { lock.withLock { _acts.append(text) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        note(String(format: "click %.2f,%.2f %@ x%d", point.x, point.y, button.rawValue, count))
    }
    func hover(_ point: CGPoint) async throws {
        note(String(format: "hover %.2f,%.2f", point.x, point.y))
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

private final class FakeHelper: Helper, @unchecked Sendable {
    private let lock = NSLock()
    private var _lists: HelperLists
    private var _commands: [Command] = []
    private var _fileCommands: [Command] = []
    private let answer: @Sendable (Command) throws -> FileAnswer

    init(lists: HelperLists = HelperLists(can: ["files"]), answer: @escaping @Sendable (Command) throws -> FileAnswer = { _ in FileAnswer(say: "Done.", done: true) }) {
        _lists = lists; self.answer = answer
    }
    var commands: [Command] { lock.withLock { _commands } }
    var fileCommands: [Command] { lock.withLock { _fileCommands } }
    func setLists(_ lists: HelperLists) { lock.withLock { _lists = lists } }
    func lists() async throws -> HelperLists { lock.withLock { _lists } }
    func controls() async throws -> ControlList? { nil }
    func run(_ command: Command) async throws -> String {
        lock.withLock { _commands.append(command) }
        return "Done."
    }
    func fileCommand(_ command: Command) async throws -> FileAnswer {
        lock.withLock { _fileCommands.append(command) }
        return try answer(command)
    }
}

private final class SightSource: @unchecked Sendable {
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

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSinceReferenceDate: 1000)
    func now() -> Date { lock.withLock { time } }
    func advance(_ seconds: Double) { lock.withLock { time = time.addingTimeInterval(seconds) } }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var _bars: [String] = []
    private var _asked: [(step: Step, why: String)] = []
    var bars: [String] { lock.withLock { _bars } }
    var asked: [(step: Step, why: String)] { lock.withLock { _asked } }
    func bar(_ text: String) { lock.withLock { _bars.append(text) } }
    func ask(_ step: Step, _ why: String) { lock.withLock { _asked.append((step, why)) } }
}

private func fastTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.open = 0.08; t.openPoll = 0.01
    t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func makeHand(
    pc: FakePC = FakePC(), helper: FakeHelper?,
    source: SightSource, clock: TestClock = TestClock(), log: Log = Log(), yes: Bool = true, words: String = ""
) -> AgentHand {
    AgentHand(
        pc: pc, helper: helper,
        on: { log.bar($0) },
        approve: { step, why in log.ask(step, why); return yes },
        lookAt: { _, _ in source.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { clock.now() },
        timings: fastTimings(), ownerWords: { words }
    )
}

@Test func aFileNobodySpokeOfIsAskedAboutFirst() async throws {
    let move = AgentDo.moveFile(name: "ChromeSetup.exe", folder: "Downloads", to: "Documents")
    for (words, asks) in [("Open the downloads folder and sort it by date.", true), ("Move that one to documents", false),
                          ("Put the chrome setup away", false), ("Was ist mit chromesetup?", false), ("", false)] {
        let log = Log()
        let helper = FakeHelper(answer: { command in
            command.act == "find_file" ? FileAnswer(say: "Found.", files: [downloadsFile]) : FileAnswer(say: "Moved.", done: true)
        })
        let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log, yes: false, words: words)
        _ = try await hand.perform(step(move))
        #expect(log.asked.isEmpty == !asks, "\(words)")
        #expect(helper.fileCommands.contains { $0.act == "move_file" } == !asks, "\(words)")
    }
}

private func step(_ act: AgentDo) -> AgentStep { AgentStep(see: "", point: 1, act: act) }

private let downloadsFile = HelperFile(folder: "Downloads", name: "ChromeSetup.exe")
private let fuzzyFile = HelperFile(folder: "Downloads", name: "ChromeSetup (1).exe")

private func found(_ files: [HelperFile], say: String = "Found them.") -> @Sendable (Command) throws -> FileAnswer {
    { command in
        switch command.act {
        case "find_file": return FileAnswer(say: say, files: files)
        case "delete_file", "rename_file", "move_file": return FileAnswer(say: "Moved ChromeSetup.exe.", done: true)
        case "open_bin": return FileAnswer(say: "Opened the Recycle Bin.")
        default: return FileAnswer(say: "Done.", done: true)
        }
    }
}

// MARK: Helper checks

@Test func oldHelperCantsWithPlainWords() async throws {
    let helper = FakeHelper(lists: HelperLists())
    let hand = makeHand(helper: helper, source: SightSource([makeView()]))
    for act in [AgentDo.deleteFile(name: "ChromeSetup.exe", folder: "Downloads"), .emptyBin, .openBin] {
        let result = try await hand.perform(step(act))
        #expect(result.end == .cant)
        #expect(result.say == "The helper on this PC is too old for that. Do it with the mouse.")
    }
    #expect(helper.fileCommands.isEmpty)
    #expect(helper.commands.isEmpty)
}

@Test func missingHelperCantsPlainly() async throws {
    let hand = makeHand(helper: nil, source: SightSource([makeView()]))
    let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup.exe", folder: "Downloads")))
    #expect(result.end == .cant)
    #expect(result.say.contains("mouse"))
}

// MARK: Find and choose

@Test func astraReviewExplicitFolderBeatsFrontWhenNamesMatch() async throws {
    let helper = FakeHelper(answer: found([downloadsFile, HelperFile(folder: "Desktop", name: downloadsFile.name)]))
    let hand = makeHand(helper: helper, source: SightSource([makeView(window: "Downloads - File Explorer")]))
    _ = try await hand.perform(step(.moveFile(name: downloadsFile.name, folder: "Desktop", to: "Documents")))
    #expect(helper.fileCommands.last?.folder == "Desktop")
}

@Test func astraReviewFallbackToAnotherFolderCannotSilentlyRename() async throws {
    let log = Log(), helper = FakeHelper(answer: found([downloadsFile]))
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log, yes: false)
    let result = try await hand.perform(step(.renameFile(name: downloadsFile.name, folder: "Documents", to: "Old.exe")))
    #expect(result.end == .refused)
    #expect(log.asked.first?.step.say.contains("Downloads") == true)
    #expect(helper.fileCommands.map(\.act) == ["find_file"])
}

@Test func astraReviewNoStreamAfterFileCommandEndsTheStep() async throws {
    let helper = FakeHelper(answer: found([downloadsFile]))
    let hand = AgentHand(pc: FakePC(), helper: helper, on: { _ in }, approve: { _, _ in true },
                         lookAt: { _, _ in
                             if helper.fileCommands.last?.act == "open_bin" { throw PilotError.noStream }
                             return makeView(window: "Desktop")
                         }, changed: { _, _ in false }, now: { Date() }, timings: fastTimings())
    do {
        _ = try await hand.perform(step(.openBin))
        Issue.record("The old picture was returned after the PC went away.")
    } catch PilotError.noStream {}
}

@Test func astraReviewExactNameBeatsASimilarFileInFront() async throws {
    let original = HelperFile(folder: "Desktop", name: downloadsFile.name)
    let helper = FakeHelper(answer: found([fuzzyFile, original]))
    let hand = makeHand(helper: helper, source: SightSource([makeView(window: "Downloads - File Explorer")]))
    _ = try await hand.perform(step(.renameFile(name: original.name, folder: nil, to: "Old.exe")))
    #expect(helper.fileCommands.last == Command(act: "rename_file", name: original.name, folder: "Desktop", to: "Old.exe"))
}

@Test func astraReviewMovingALooseMatchOrAFolderNeedsConsent() async throws {
    for file in [fuzzyFile, HelperFile(folder: "Downloads", name: "Work", dir: true)] {
        let helper = FakeHelper(answer: found([file])), log = Log()
        let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log, yes: false)
        let result = try await hand.perform(step(.moveFile(name: file.dir ? file.name : downloadsFile.name, folder: nil, to: "Documents")))
        #expect(result.end == .refused)
        #expect(log.asked.first?.step.say.contains(file.dir ? "with everything in it" : file.name) == true)
        #expect(helper.fileCommands.map(\.act) == ["find_file"])
    }
}

@Test func astraReviewApprovalCannotGrowToAFolderOrMoreBinItems() async throws {
    for action in [AgentDo.deleteFile(name: "Work", folder: "Downloads"), .emptyBin] {
        let log = Log()
        let helper = FakeHelper { command in
            let asked = !log.asked.isEmpty
            if command.act == "bin_info" { return FileAnswer(count: asked ? 2 : 1) }
            if command.act == "find_file" {
                return FileAnswer(files: [HelperFile(folder: "Downloads", name: "Work", dir: asked)])
            }
            return FileAnswer(done: true)
        }
        let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
        let result = try await hand.perform(step(action))
        #expect(log.asked.count == 1)
        #expect(result.end == .cant)
        #expect(!helper.fileCommands.contains { ["delete_file", "empty_bin"].contains($0.act) })
    }
}

@Test func noMatchCantsWithTheHelpersWords() async throws {
    let helper = FakeHelper(answer: { command in
        if command.act == "find_file" { return FileAnswer(say: "I could not find that file.", files: []) }
        return FileAnswer(say: "Done.", done: true)
    })
    let hand = makeHand(helper: helper, source: SightSource([makeView()]))
    let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup", folder: "Downloads")))
    #expect(result.end == .cant)
    #expect(result.say == "I could not find that file.")
    #expect(helper.fileCommands == [Command(act: "find_file", name: "ChromeSetup", folder: "Downloads")])
}

@Test func severalMatchesAreListedForTheOwner() async throws {
    let helper = FakeHelper(answer: found([downloadsFile, fuzzyFile]))
    let hand = makeHand(helper: helper, source: SightSource([makeView()]))
    let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup", folder: "Downloads")))
    #expect(result.end == .cant)
    #expect(result.say == "I found ChromeSetup.exe and ChromeSetup (1).exe in Downloads. Ask the owner which one.")
    #expect(helper.fileCommands.map(\.act) == ["find_file"])
}

@Test func anExactNameWinsAlone() async throws {
    let desktopFile = HelperFile(folder: "Desktop", name: "ChromeSetup.exe")
    let helper = FakeHelper(answer: found([fuzzyFile, desktopFile]))
    let hand = makeHand(helper: helper, source: SightSource([makeView()]))
    let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup.exe", folder: nil)))
    #expect(result.end == .did)
    #expect(helper.fileCommands.last == Command(act: "delete_file", name: "ChromeSetup.exe", folder: "Desktop"))
    #expect(helper.commands.isEmpty)
}

@Test func theFrontExplorerFolderWins() async throws {
    let desktopFile = HelperFile(folder: "Desktop", name: "ChromeSetup.exe")
    let helper = FakeHelper(answer: found([downloadsFile, desktopFile]))
    let hand = makeHand(helper: helper, source: SightSource([makeView(window: "Downloads - File Explorer")]))
    let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup.exe", folder: nil)))
    #expect(result.end == .did)
    #expect(helper.fileCommands.last == Command(act: "delete_file", name: "ChromeSetup.exe", folder: "Downloads"))

    let otherHelper = FakeHelper(answer: found([downloadsFile, desktopFile]))
    let otherHand = makeHand(helper: otherHelper, source: SightSource([makeView(window: "Desktop")]))
    let other = try await otherHand.perform(step(.deleteFile(name: "ChromeSetup.exe", folder: nil)))
    #expect(other.end == .did)
    #expect(otherHelper.fileCommands.last == Command(act: "delete_file", name: "ChromeSetup.exe", folder: "Desktop"))
}

// MARK: Delete, rename, move

@Test func theAskedSentenceHoldsTheRealNameAndFolder() async throws {
    let log = Log()
    let helper = FakeHelper(answer: found([downloadsFile]))
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
    let result = try await hand.perform(step(.deleteFile(name: "chrome setup", folder: nil)))
    #expect(result.end == .did)
    #expect(log.asked.count == 1)
    #expect(log.asked[0].step.say == "Move ChromeSetup.exe from Downloads to the Recycle Bin")
    #expect(log.asked[0].why == "This can delete something.")
    #expect(helper.fileCommands.last == Command(act: "delete_file", name: "ChromeSetup.exe", folder: "Downloads"))
}

@Test func ownerSayingNoRunsNothing() async throws {
    let log = Log()
    let helper = FakeHelper(answer: found([downloadsFile]))
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log, yes: false)
    let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup.exe", folder: "Downloads")))
    #expect(result.end == .refused)
    #expect(result.say == "The owner said no.")
    #expect(log.asked.count == 1)
    #expect(log.asked[0].why == "This can delete something.")
    #expect(helper.fileCommands.map(\.act) == ["find_file"])
    #expect(helper.commands.isEmpty)
}

@Test func doneFalseOrMissingIsNotBelieved() async throws {
    for done in [false, nil] as [Bool?] {
        let helper = FakeHelper(answer: { command in
            if command.act == "find_file" { return FileAnswer(say: "Found.", files: [downloadsFile]) }
            return FileAnswer(say: "Maybe moved.", done: done)
        })
        let hand = makeHand(helper: helper, source: SightSource([makeView()]))
        let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup.exe", folder: "Downloads")))
        #expect(result.end == .cant)
        #expect(result.say == "I can't confirm that it worked.")
        #expect(!result.changed)
        #expect(helper.fileCommands.map(\.act) == ["find_file", "find_file", "delete_file"])
    }
}

@Test func confirmedDeleteReportsTheHelpersWordsAndCountsAsChanged() async throws {
    let view = makeView(jpeg: "same")
    let helper = FakeHelper(answer: { command in
        if command.act == "find_file" { return FileAnswer(say: "Found.", files: [downloadsFile]) }
        return FileAnswer(say: "Moved ChromeSetup.exe to the Recycle Bin.", done: true)
    })
    let hand = makeHand(helper: helper, source: SightSource([view]))
    let result = try await hand.perform(step(.deleteFile(name: "ChromeSetup.exe", folder: "Downloads")))
    #expect(result.end == .did)
    #expect(result.say == "Moved ChromeSetup.exe to the Recycle Bin.")
    #expect(result.changed)
    #expect(result.view != nil)
    #expect(helper.fileCommands.map(\.act) == ["find_file", "find_file", "delete_file"])
}

@Test func renameAndMoveAskNothingAndUseTheRealFile() async throws {
    let log = Log()
    let helper = FakeHelper(answer: { command in
        if command.act == "find_file" { return FileAnswer(say: "Found.", files: [downloadsFile]) }
        if command.act == "rename_file" { return FileAnswer(say: "Renamed ChromeSetup.exe.", done: true) }
        return FileAnswer(say: "Moved ChromeSetup.exe to Documents.", done: true)
    })
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
    let renamed = try await hand.perform(step(.renameFile(name: "ChromeSetup.exe", folder: "Downloads", to: "ChromeSetupOld.exe")))
    #expect(renamed.end == .did && renamed.changed)
    #expect(renamed.say == "Renamed ChromeSetup.exe.")
    let moved = try await hand.perform(step(.moveFile(name: "ChromeSetup.exe", folder: "Downloads", to: "Documents")))
    #expect(moved.end == .did && moved.changed)
    #expect(moved.say == "Moved ChromeSetup.exe to Documents.")
    #expect(log.asked.isEmpty)
    #expect(helper.fileCommands.map(\.act) == ["find_file", "rename_file", "find_file", "move_file"])
    #expect(helper.fileCommands[1] == Command(act: "rename_file", name: "ChromeSetup.exe", folder: "Downloads", to: "ChromeSetupOld.exe"))
    #expect(helper.fileCommands[3] == Command(act: "move_file", name: "ChromeSetup.exe", folder: "Downloads", to: "Documents"))
}

@Test func helperErrorsBecomePlainCants() async throws {
    let helper = FakeHelper(answer: { command in
        if command.act == "find_file" { return FileAnswer(say: "Found.", files: [downloadsFile]) }
        throw PilotError.cant("A file with that name is already there.")
    })
    let hand = makeHand(helper: helper, source: SightSource([makeView()]))
    let result = try await hand.perform(step(.renameFile(name: "ChromeSetup.exe", folder: "Downloads", to: "ChromeSetup (1).exe")))
    #expect(result.end == .cant)
    #expect(result.say == "A file with that name is already there.")
}

// MARK: Recycle Bin

@Test func emptyBinAsksWithTheCountAndForGood() async throws {
    let log = Log()
    let helper = FakeHelper(answer: { command in
        switch command.act {
        case "bin_info": return FileAnswer(say: "The Recycle Bin has 12 items.", count: 12)
        case "empty_bin": return FileAnswer(say: "The Recycle Bin is empty.", done: true, count: 12)
        default: return FileAnswer(say: "Found.", files: [])
        }
    })
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
    let result = try await hand.perform(step(.emptyBin))
    #expect(result.end == .did)
    #expect(result.say == "The Recycle Bin is empty.")
    #expect(result.changed)
    #expect(log.asked.count == 1)
    #expect(log.asked[0].step.say == "Empty the Recycle Bin with 12 items for good")
    #expect(log.asked[0].why == "This can delete something.")
    #expect(helper.fileCommands.map(\.act) == ["bin_info", "bin_info", "empty_bin"])
}

@Test func emptyBinWithoutDoneTrueIsNotBelieved() async throws {
    let helper = FakeHelper(answer: { command in
        switch command.act {
        case "bin_info": return FileAnswer(say: "The Recycle Bin has 3 items.", count: 3)
        case "empty_bin": return FileAnswer(say: "Some stayed.", done: false, count: 1)
        default: return FileAnswer(say: "Found.", files: [])
        }
    })
    let hand = makeHand(helper: helper, source: SightSource([makeView()]))
    let result = try await hand.perform(step(.emptyBin))
    #expect(result.end == .cant)
    #expect(result.say == "I can't confirm that it worked.")
}

@Test func openBinRunsAndReportsTheHelpersWords() async throws {
    let log = Log()
    let helper = FakeHelper(answer: { command in
        if command.act == "open_bin" { return FileAnswer(say: "Opened the Recycle Bin.") }
        return FileAnswer(say: "Done.", done: true)
    })
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
    let result = try await hand.perform(step(.openBin))
    #expect(result.end == .did)
    #expect(result.say == "Opened the Recycle Bin.")
    #expect(result.changed)
    #expect(log.asked.isEmpty)
    #expect(helper.fileCommands == [Command(act: "open_bin")])
}

// MARK: Vendor

@Test func vendorFilesAreRefusedWithoutAsking() async throws {
    let log = Log()
    let vendorFile = HelperFile(folder: "Downloads", name: "Antcloud.exe")
    let helper = FakeHelper(answer: found([vendorFile]))
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
    let result = try await hand.perform(step(.deleteFile(name: "Antcloud.exe", folder: "Downloads")))
    #expect(result.end == .refused)
    #expect(result.say.contains("Antcloud's own programs"))
    #expect(log.asked.isEmpty)
    #expect(helper.fileCommands.map(\.act) == ["find_file"])
}

@Test func vendorNamesInToOrFolderAreRefusedByGuard() {
    for command in [
        Command(act: "rename_file", name: "a.txt", folder: "Downloads", to: "Apollo.txt"),
        Command(act: "move_file", name: "a.txt", folder: "Sunshine", to: "Documents"),
        Command(act: "move_file", name: "a.txt", folder: "Downloads", to: "vmauth"),
        Command(act: "delete_file", name: "Antcloud.txt", folder: "Downloads"),
    ] {
        let step = Step(say: command.text, move: .command(command), risk: nil, note: nil)
        guard case .never = Guard.check(step) else {
            Issue.record("Allowed: \(command.text)")
            continue
        }
    }
}

// MARK: Voice parsing

private func act(_ extra: [String: String]) throws -> AgentDo {
    var arguments = ["see": "the desktop", "point": "1"]
    arguments.merge(extra) { _, new in new }
    guard case .act(let step) = try AgentTalk.read("act", arguments) else { throw PilotError.brain("not an act") }
    return step.act
}

private func why(_ extra: [String: String]) -> String {
    do {
        _ = try act(extra)
        return ""
    } catch let PilotError.brain(text) {
        return text
    } catch {
        return "\(error)"
    }
}

@Test func parsesEveryFileActionAndLooseSpelling() throws {
    try #expect(act(["do": "delete_file", "name": "ChromeSetup.exe"]) == .deleteFile(name: "ChromeSetup.exe", folder: nil))
    try #expect(act(["do": "delete_file", "name": "ChromeSetup.exe", "folder": "Downloads"]) == .deleteFile(name: "ChromeSetup.exe", folder: "Downloads"))
    try #expect(act(["do": "delete", "name": "ChromeSetup.exe"]) == .deleteFile(name: "ChromeSetup.exe", folder: nil))
    try #expect(act(["do": "trash", "name": "ChromeSetup.exe", "folder": "Downloads"]) == .deleteFile(name: "ChromeSetup.exe", folder: "Downloads"))
    try #expect(act(["do": "Delete File", "name": "ChromeSetup.exe"]) == .deleteFile(name: "ChromeSetup.exe", folder: nil))
    try #expect(act(["do": "remove_file", "name": "ChromeSetup.exe"]) == .deleteFile(name: "ChromeSetup.exe", folder: nil))

    try #expect(act(["do": "rename_file", "name": "a.txt", "to": "b.txt"]) == .renameFile(name: "a.txt", folder: nil, to: "b.txt"))
    try #expect(act(["do": "rename", "name": "a.txt", "folder": "Documents", "to": "b.txt"]) == .renameFile(name: "a.txt", folder: "Documents", to: "b.txt"))
    try #expect(act(["do": "move_file", "name": "a.txt", "folder": "Downloads", "to": "Documents"]) == .moveFile(name: "a.txt", folder: "Downloads", to: "Documents"))
    try #expect(act(["do": "move file", "name": "a.txt", "to": "Documents"]) == .moveFile(name: "a.txt", folder: nil, to: "Documents"))

    try #expect(act(["do": "empty_bin"]) == .emptyBin)
    try #expect(act(["do": "empty bin"]) == .emptyBin)
    try #expect(act(["do": "empty recycle bin"]) == .emptyBin)
    try #expect(act(["do": "empty trash"]) == .emptyBin)
    try #expect(act(["do": "open_bin"]) == .openBin)
    try #expect(act(["do": "open bin"]) == .openBin)
    try #expect(act(["do": "open recycle bin"]) == .openBin)
    try #expect(act(["do": "open trash"]) == .openBin)
    try #expect(act(["do": "open", "name": "Recycle Bin"]) == .openBin)
    try #expect(act(["do": "folder", "name": "Trash"]) == .openBin)

    // Existing actions keep their meaning.
    try #expect(act(["do": "move", "mark": "4"]) == .hover(mark: 4))
    try #expect(act(["do": "open", "name": "Notepad"]) == .open("Notepad"))
    try #expect(act(["do": "folder", "name": "Downloads"]) == .folder("Downloads"))
}

@Test func missingFileArgumentsTellTheVoiceHow() {
    #expect(why(["do": "delete_file"]).contains("name"))
    #expect(why(["do": "delete", "folder": "Downloads"]).contains("name"))
    #expect(why(["do": "rename_file", "name": "a.txt"]).contains("to"))
    #expect(why(["do": "move_file", "name": "a.txt"]).contains("to"))
}

@Test func actToolTellsTheVoiceToUseFileActions() throws {
    let tools = AgentTalk.tools(web: false, handOver: false)
    let tool = try #require(tools.first { $0.name == "act" })
    let words = ([tool.description] + tool.parameters.map(\.description)).joined(separator: " ")
    #expect(words.contains("delete_file") && words.contains("rename_file") && words.contains("move_file"))
    #expect(words.contains("empty_bin") && words.contains("open_bin"))
    #expect(words.contains("never clicks") && words.contains("Run box"))
    #expect(words.contains("screen"))
    #expect(tool.optional.contains("folder") && tool.optional.contains("to"))
}

// MARK: Contract: file identity and Recycle Bin snapshot

@Test func fileIdentityIsSentWithTheAct() async throws {
    let file = HelperFile(folder: "Downloads", name: "Report.docx", id: "vol:1,id:7,size:10,mtime:20")
    let helper = FakeHelper(answer: { command in
        if command.act == "find_file" { return FileAnswer(say: "Found.", files: [file]) }
        return FileAnswer(say: "Done.", done: true)
    })
    let hand = makeHand(helper: helper, source: SightSource([makeView()]))
    let deleted = try await hand.perform(step(.deleteFile(name: "Report.docx", folder: "Downloads")))
    #expect(deleted.end == .did)
    #expect(helper.fileCommands.last == Command(act: "delete_file", name: "Report.docx", folder: "Downloads", id: file.id))

    let renamed = try await hand.perform(step(.renameFile(name: "Report.docx", folder: "Downloads", to: "Final.docx")))
    #expect(renamed.end == .did)
    #expect(helper.fileCommands.last == Command(act: "rename_file", name: "Report.docx", folder: "Downloads", to: "Final.docx", id: file.id))

    let moved = try await hand.perform(step(.moveFile(name: "Report.docx", folder: "Downloads", to: "Documents")))
    #expect(moved.end == .did)
    #expect(helper.fileCommands.last == Command(act: "move_file", name: "Report.docx", folder: "Downloads", to: "Documents", id: file.id))
}

@Test func changedFileIdentityAfterTheYesStopsTheAct() async throws {
    let original = HelperFile(folder: "Downloads", name: "Report.docx", id: "vol:1,id:7,size:10,mtime:20")
    let replacement = HelperFile(folder: "Downloads", name: "Report.docx", id: "vol:1,id:8,size:10,mtime:21")
    let log = Log()
    let helper = FakeHelper { command in
        if command.act == "find_file" {
            return FileAnswer(say: "Found.", files: [log.asked.isEmpty ? original : replacement])
        }
        return FileAnswer(say: "Done.", done: true)
    }
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
    let result = try await hand.perform(step(.deleteFile(name: "Report.docx", folder: "Downloads")))
    #expect(log.asked.count == 1)
    #expect(result.end == .cant)
    #expect(!helper.fileCommands.contains { $0.act == "delete_file" })
    #expect(helper.fileCommands.map(\.act) == ["find_file", "find_file"])
}

@Test func emptyBinCarriesAndRechecksItemsAndBytes() async throws {
    let log = Log()
    let changed = FakeHelper { command in
        let asked = !log.asked.isEmpty
        switch command.act {
        case "bin_info": return FileAnswer(say: "The Recycle Bin has 12 items.", count: 12, bytes: asked ? 800 : 500)
        case "empty_bin": return FileAnswer(say: "The Recycle Bin is empty.", done: true)
        default: return FileAnswer(say: "Done.", done: true)
        }
    }
    let hand = makeHand(helper: changed, source: SightSource([makeView()]), log: log)
    let stopped = try await hand.perform(step(.emptyBin))
    #expect(log.asked.count == 1)
    #expect(stopped.end == .cant)
    #expect(!changed.fileCommands.contains { $0.act == "empty_bin" })

    let helper = FakeHelper { command in
        switch command.act {
        case "bin_info": return FileAnswer(say: "The Recycle Bin has 12 items.", count: 12, bytes: 500)
        case "empty_bin": return FileAnswer(say: "The Recycle Bin is empty.", done: true)
        default: return FileAnswer(say: "Done.", done: true)
        }
    }
    let other = makeHand(helper: helper, source: SightSource([makeView()]))
    let result = try await other.perform(step(.emptyBin))
    #expect(result.end == .did)
    let empty = try #require(helper.fileCommands.last)
    #expect(empty == Command(act: "empty_bin", items: 12, bytes: 500))
}

@Test func emptyBinStopsBeforeAskingWhenWindowsCouldNotListTheItems() async throws {
    let log = Log()
    let why = "Windows could not show what is in the Recycle Bin, so nothing was emptied."
    let helper = FakeHelper { command in
        if command.act != "bin_info" { return FileAnswer(done: true) }
        if log.asked.isEmpty { return FileAnswer(say: why, done: false, count: 1, bytes: 100) }
        return FileAnswer(count: 1, bytes: 100, snapshot: "replacement")
    }
    let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
    let result = try await hand.perform(step(.emptyBin))
    #expect(result.end == .cant)
    #expect(result.say == why)
    #expect(log.asked.isEmpty)
    #expect(helper.fileCommands.map(\.act) == ["bin_info"])
}

@Test func emptyBinStopsIfOnlyOneReadHasASnapshot() async throws {
    for first in [true, false] {
        let log = Log()
        let helper = FakeHelper { command in
            if command.act != "bin_info" { return FileAnswer(done: true) }
            return FileAnswer(count: 1, bytes: 100, snapshot: log.asked.isEmpty == first ? "snap" : nil)
        }
        let hand = makeHand(helper: helper, source: SightSource([makeView()]), log: log)
        let result = try await hand.perform(step(.emptyBin))
        #expect(result.end == .cant)
        #expect(result.say == "Windows could not show what is in the Recycle Bin, so nothing was emptied.")
        #expect(helper.fileCommands.map(\.act) == ["bin_info", "bin_info"])
    }
}

@Test func emptyBinRechecksTheSnapshotAndCarriesItBack() async throws {
    let log = Log()
    let changed = FakeHelper { command in
        let asked = !log.asked.isEmpty
        switch command.act {
        case "bin_info": return FileAnswer(say: "The Recycle Bin has 12 items.", count: 12, bytes: 500, snapshot: asked ? "snap-2" : "snap-1")
        case "empty_bin": return FileAnswer(say: "The Recycle Bin is empty.", done: true)
        default: return FileAnswer(say: "Done.", done: true)
        }
    }
    let hand = makeHand(helper: changed, source: SightSource([makeView()]), log: log)
    let stopped = try await hand.perform(step(.emptyBin))
    #expect(log.asked.count == 1)
    #expect(stopped.end == .cant)
    #expect(!changed.fileCommands.contains { $0.act == "empty_bin" })

    let helper = FakeHelper { command in
        switch command.act {
        case "bin_info": return FileAnswer(say: "The Recycle Bin has 12 items.", count: 12, bytes: 500, snapshot: "snap-1")
        case "empty_bin": return FileAnswer(say: "The Recycle Bin is empty.", done: true)
        default: return FileAnswer(say: "Done.", done: true)
        }
    }
    let other = makeHand(helper: helper, source: SightSource([makeView()]))
    let result = try await other.perform(step(.emptyBin))
    #expect(result.end == .did)
    let empty = try #require(helper.fileCommands.last)
    #expect(empty == Command(act: "empty_bin", items: 12, bytes: 500, snapshot: "snap-1"))
    let body = try #require(JSONSerialization.jsonObject(with: empty.body) as? [String: Any])
    #expect(body["snapshot"] as? String == "snap-1")
}
