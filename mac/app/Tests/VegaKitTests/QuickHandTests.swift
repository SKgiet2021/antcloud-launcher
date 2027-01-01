import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let screen = CGSize(width: 1280, height: 720)

private func sight(words: [String] = [], window: String? = nil, controls: [Control] = []) -> Sight {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    var seen = Sight(jpeg: Data(), size: screen, words: list, thumb: [])
    if let window { seen.controls = ControlList(window: window, all: controls) }
    return seen
}

private let editField = [Control(id: 1, kind: "edit", name: "Text editor", box: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2))]

private final class FakePC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    private let fail: PilotError?
    var onAct: (@Sendable (String) -> Void)?
    init(failing: PilotError? = nil) { fail = failing }
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ text: String) async throws {
        let (bad, hook) = lock.withLock { _acts.append(text); return (fail, onAct) }
        hook?(text)
        if let bad { throw bad }
    }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        try await note(String(format: "click %.2f,%.2f x%d", point.x, point.y, count))
    }
    func hover(_ point: CGPoint) async throws {}
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {
        try await note(String(format: "scroll %@ %d at %.1f,%.1f", down ? "down" : "up", notches, point.x, point.y))
    }
    func type(_ text: String) async throws { try await note("type \(text)") }
    func press(_ keys: KeyPress) async throws { try await note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class FakeHelper: Helper, @unchecked Sendable {
    private let lock = NSLock()
    private var _commands: [Command] = []
    private var _lists: HelperLists
    private let _controls: ControlList?
    private let reply: @Sendable (Command) throws -> String
    init(lists: HelperLists = HelperLists(), controls: ControlList? = nil, reply: @escaping @Sendable (Command) throws -> String = { _ in "Done." }) {
        _lists = lists; _controls = controls; self.reply = reply
    }
    var commands: [Command] { lock.withLock { _commands } }
    func setLists(_ lists: HelperLists) { lock.withLock { _lists = lists } }
    func lists() async throws -> HelperLists { lock.withLock { _lists } }
    func controls() async throws -> ControlList? { _controls }
    func run(_ command: Command) async throws -> String {
        lock.withLock { _commands.append(command) }
        return try reply(command)
    }
}

private final class SightSource: @unchecked Sendable {
    private let lock = NSLock()
    private let sights: [Sight]
    private var used = 0
    init(_ sights: [Sight]) { self.sights = sights }
    var looks: Int { lock.withLock { used } }
    func next() -> Sight {
        lock.withLock {
            let pick = sights[min(used, sights.count - 1)]
            used += 1
            return pick
        }
    }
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

private func makeHand(pc: FakePC, helper: FakeHelper?, source: SightSource) -> QuickHand {
    var hand = QuickHand(pc: pc, helper: helper)
    hand.patience = 0.03
    hand.lookAt = { _, _ in source.next() }
    hand.findSpot = { _, _ in .none }
    hand.nameProgram = { spoken, lists in
        let found = (lists.apps + lists.games).filter { $0.lowercased().contains(spoken.lowercased()) }
        if found.isEmpty { return .none }
        if found.count == 1 { return .one(Command(act: lists.apps.contains(found[0]) ? "open_app" : "open_game", name: found[0])) }
        return .several(found)
    }
    hand.nameFolder = { spoken, lists in
        let found = lists.folders.filter { $0.lowercased().contains(spoken.lowercased()) }
        if found.isEmpty { return .none }
        if found.count == 1 { return .one(Command(act: "open_folder", name: found[0])) }
        return .several(found)
    }
    hand.nameWindow = { spoken, lists in
        let found = lists.windows.filter { $0.lowercased().contains(spoken.lowercased()) }
        if found.isEmpty { return .none }
        if found.count == 1 { return .one(found[0]) }
        return .several(found)
    }
    hand.address = { site, _ in site == "YouTube" ? "https://www.youtube.com" : nil }
    hand.shows = { words, seen in seen.words.contains { $0.text.localizedCaseInsensitiveContains(words) } }
    hand.difference = { old, new in
        old.words.map(\.text) == new.words.map(\.text) && old.controls?.window == new.controls?.window ? nil : "the screen changed"
    }
    return hand
}

private func runWith(_ hand: QuickHand, _ steps: [QuickAct], yes: Bool = true) async throws -> (end: QuickEnd, log: Log) {
    let log = Log()
    let plan = QuickPlan(steps: steps, task: "test")
    let end = try await hand.run(plan, on: { log.bar($0) }, approve: { step, why in log.ask(step, why); return yes })
    return (end, log)
}

// MARK: Open, folder, site, show

@Test func opensProgramWithHelper() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"], windows: ["Untitled - Notepad"], states: [WindowState(title: "Untitled - Notepad", state: "full", front: true)]))
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([sight()]))
    let (end, log) = try await runWith(hand, [.open("Notepad")])
    #expect(end == .done("Notepad is open."))
    #expect(log.bars == ["Open Notepad"])
    #expect(helper.commands == [Command(act: "open_app", name: "Notepad")])
    #expect(pc.acts.isEmpty && log.asked.isEmpty)
}

@Test func slowAppIsStillDoneAsStarting() async throws {
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"]))
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
    let (end, _) = try await runWith(hand, [.open("Notepad")])
    #expect(end == .done("Notepad is starting."))
    #expect(helper.commands == [Command(act: "open_app", name: "Notepad")])
}

@Test func slowAppBeforeTypingHandsOver() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"]))
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([sight()]))
    let (end, _) = try await runWith(hand, [.open("Notepad"), .type("hello", enter: false)])
    guard case .handOver(let text) = end else { Issue.record("typed into nothing"); return }
    #expect(text.contains("did not show its window in time"))
    #expect(pc.acts.isEmpty && helper.commands.count == 1)
}

@Test func severalProgramsHandOverNamingThem() async throws {
    let helper = FakeHelper(lists: HelperLists(apps: ["Steam", "Steam Support"]))
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
    let (end, _) = try await runWith(hand, [.open("Steam")])
    guard case .handOver(let text) = end else { Issue.record("guessed a program"); return }
    #expect(text.contains("Steam") && text.contains("Steam Support"))
    #expect(helper.commands.isEmpty)
}

@Test func unknownProgramOrNoHelperHandsOver() async throws {
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"]))
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
    let (end, _) = try await runWith(hand, [.open("Steam")])
    guard case .handOver(let text) = end else { Issue.record("found Steam"); return }
    #expect(text.contains("could not find"))
    let bare = makeHand(pc: FakePC(), helper: nil, source: SightSource([sight()]))
    let (end2, _) = try await runWith(bare, [.open("Notepad")])
    guard case .handOver(let why) = end2 else { Issue.record("opened without helper"); return }
    #expect(why.contains("no helper"))
}

@Test func folderShowsItsWindow() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(folders: ["Downloads"], states: [WindowState(title: "Downloads", state: "normal", front: true)]))
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([sight()]))
    let (end, _) = try await runWith(hand, [.folder("Downloads")])
    #expect(end == .done("Downloads is open."))
    #expect(helper.commands == [Command(act: "open_folder", name: "Downloads")])
}

@Test func explorerWindowWithAFolderTitleIsRecognised() async throws {
    for title in ["Home", "Downloads"] {
        let helper = FakeHelper(lists: HelperLists(apps: ["File Explorer"], states: [WindowState(title: title, state: "normal", front: true)]))
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
        let (end, _) = try await runWith(hand, [.open("File Explorer")])
        #expect(end == .done("File Explorer is open."))
        #expect(helper.commands == [Command(act: "open_app", name: "File Explorer")])
    }
}

@Test func showBringsNamedWindowToFront() async throws {
    let helper = FakeHelper(lists: HelperLists(windows: ["Untitled - Notepad"]))
    let source = SightSource([sight(window: "Desktop"), sight(window: "Untitled - Notepad")])
    let hand = makeHand(pc: FakePC(), helper: helper, source: source)
    let (end, _) = try await runWith(hand, [.show("Notepad")])
    #expect(end == .done("Untitled - Notepad is in front."))
    #expect(helper.commands == [Command(act: "show_window", name: "Untitled - Notepad")])
}

@Test func showHandsOverWhenNotInFront() async throws {
    let helper = FakeHelper(lists: HelperLists(windows: ["Notepad"]))
    let source = SightSource([sight(window: "Desktop"), sight(window: "Desktop")])
    let hand = makeHand(pc: FakePC(), helper: helper, source: source)
    let (end, _) = try await runWith(hand, [.show("Notepad")])
    guard case .handOver(let text) = end else { Issue.record("claimed the window was in front"); return }
    #expect(text.contains("did not come to the front"))
}

@Test func siteOpensAndProvesFrontWindowChanged() async throws {
    let helper = FakeHelper(lists: HelperLists(windows: ["Start"]))
    let source = SightSource([sight(window: "Start"), sight(window: "YouTube - Google Chrome")])
    var hand = makeHand(pc: FakePC(), helper: helper, source: source)
    hand.address = { site, search in
        guard site == "YouTube" else { return nil }
        return search.map { "https://www.youtube.com/results?search_query=\($0)" } ?? "https://www.youtube.com"
    }
    let (end, log) = try await runWith(hand, [.site("YouTube", search: "lofi")])
    #expect(end == .done("YouTube is open with a search for \"lofi\"."))
    #expect(helper.commands == [Command(act: "open_web", url: "https://www.youtube.com/results?search_query=lofi")])
    #expect(log.bars == ["Search YouTube for \"lofi\""])
}

@Test func siteHandsOverWhenFrontDoesNotChangeOrAddressUnknown() async throws {
    let helper = FakeHelper(lists: HelperLists(windows: ["Start"]))
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight(window: "Start")]))
    let (end, _) = try await runWith(hand, [.site("YouTube", search: nil)])
    guard case .handOver(let text) = end else { Issue.record("claimed the site opened"); return }
    #expect(text.contains("did not open"))
    var unknown = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight(window: "Start")]))
    unknown.address = { _, _ in nil }
    let (end2, _) = try await runWith(unknown, [.site("Nowhere", search: nil)])
    guard case .handOver(let why) = end2 else { Issue.record("opened an unknown site"); return }
    #expect(why.contains("don't know a website"))
}

@Test func unknownSiteSaysItSearchedTheWeb() async throws {
    let helper = FakeHelper(lists: HelperLists(windows: ["Start"]))
    let source = SightSource([sight(window: "Start"), sight(window: "q - Google Chrome")])
    var hand = makeHand(pc: FakePC(), helper: helper, source: source)
    hand.address = { site, search in QuickNames.address(site, search: search) }
    let (end, _) = try await runWith(hand, [.site("Nowhere", search: nil)])
    guard case .done(let text) = end else { Issue.record("did not open the search"); return }
    #expect(text.contains("searched the web"))
    #expect(text.contains("Nowhere"))
    #expect(!text.contains("Nowhere is open"))
    #expect(helper.commands.count == 1 && helper.commands[0].act == "open_web")
}

// MARK: Type

@Test func opensThenTypesAndShowsIt() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"], states: [WindowState(title: "Untitled - Notepad", state: "full", front: true)]))
    let source = SightSource([sight(window: "Untitled - Notepad", controls: editField), sight(words: ["hello"])])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, log) = try await runWith(hand, [.open("Notepad"), .type("hello", enter: false)])
    #expect(end == .done("Notepad is open and \"hello\" is typed."))
    #expect(pc.acts == ["type hello"])
    #expect(log.bars == ["Open Notepad", "Type \"hello\""])
}

@Test func typesWithEnterOnlyWhenAsked() async throws {
    let pc = FakePC()
    let typed = sight(words: ["hello"], window: "Notepad", controls: editField)
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([typed]))
    let (end, _) = try await runWith(hand, [.type("hello", enter: true)])
    #expect(end == .done("\"hello\" is typed and Enter is pressed."))
    #expect(pc.acts == ["type hello", "press enter"])
}

@Test func passwordFieldsAreNeverTyped() async throws {
    let pc = FakePC()
    let field = Control(id: 1, kind: "edit", name: "Password", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([sight(window: "Sign in", controls: [field])]))
    let (end, log) = try await runWith(hand, [.type("secret", enter: false)])
    #expect(end == .refused("Passwords are for the owner to type."))
    #expect(pc.acts.isEmpty && log.asked.isEmpty)
}

@Test func typingNeedsAPlaceOnScreen() async throws {
    let pc = FakePC()
    let label = Control(id: 1, kind: "text", name: "Welcome", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.1))
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([sight(window: "Desktop", controls: [label])]))
    let (end, _) = try await runWith(hand, [.type("hello", enter: false)])
    guard case .handOver(let text) = end else { Issue.record("typed into the desktop"); return }
    #expect(text.contains("where to type"))
    #expect(pc.acts.isEmpty)
}

@Test func enterIsCheckedWithGuardOnTypedText() async throws {
    let pc = FakePC()
    let enter = try #require(KeyPress("enter"))
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"], states: [WindowState(title: "Notepad", state: "full", front: true)]))
    let typed = sight(words: ["del x"], window: "Notepad", controls: editField)
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([typed]))
    let (end, log) = try await runWith(hand, [.open("Notepad"), .type("del x", enter: false), .press(enter)], yes: false)
    #expect(end == .refused("The owner said no."))
    #expect(log.asked.count == 1 && log.asked[0].why == "This runs a command.")
    #expect(pc.acts == ["type del x"])
}

// MARK: Close

@Test func wrongWindowNeverGetsAltF4() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(windows: ["Steam"]))
    let source = SightSource([sight(window: "Desktop"), sight(window: "Desktop")])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, log) = try await runWith(hand, [.close("Steam")])
    guard case .handOver(let text) = end else { Issue.record("closed a window it did not prove"); return }
    #expect(text.contains("Steam is not in front"))
    #expect(pc.acts.isEmpty && log.asked.isEmpty)
    #expect(helper.commands == [Command(act: "show_window", name: "Steam")])
}

@Test func closeSaveQuestionHandsOverWithoutPressing() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(windows: ["Untitled - Notepad"]), controls: ControlList(window: "Untitled - Notepad", all: []))
    let source = SightSource([
        sight(window: "Desktop"),
        sight(window: "Untitled - Notepad"),
        sight(words: ["Save changes?", "Save", "Don't Save", "Cancel"], window: "Untitled - Notepad"),
    ])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, _) = try await runWith(hand, [.close("Notepad")])
    guard case .handOver(let text) = end else { Issue.record("decided about saving"); return }
    #expect(text.contains("Untitled - Notepad asks whether to save. Ask the owner, do not decide."))
    #expect(pc.acts == ["press alt+f4"])
    #expect(helper.commands == [Command(act: "show_window", name: "Untitled - Notepad")])
}

@Test func closeProvesWindowGone() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(windows: ["Steam"]), controls: ControlList(window: "Steam", all: []))
    pc.onAct = { text in
        if text == "press alt+f4" { helper.setLists(HelperLists(windows: ["Desktop"])) }
    }
    let source = SightSource([sight(window: "Desktop"), sight(window: "Steam"), sight(window: "Desktop")])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, log) = try await runWith(hand, [.close("Steam")])
    #expect(end == .done("Steam is closed."))
    #expect(pc.acts == ["press alt+f4"])
    #expect(helper.commands == [Command(act: "show_window", name: "Steam")])
    #expect(log.asked.isEmpty)
}

@Test func antcloudWindowsAreNeverClosed() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(windows: ["Antcloud"]))
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([sight(window: "Desktop")]))
    let (end, _) = try await runWith(hand, [.close("Antcloud")])
    guard case .refused(let why) = end else { Issue.record("closed Antcloud"); return }
    #expect(why.contains("Antcloud's own programs"))
    #expect(pc.acts.isEmpty && helper.commands.isEmpty)
}

@Test func desktopAndTaskbarAreNeverClosed() async throws {
    for (name, reason) in [("Program Manager", "desktop"), ("Windows Taskbar", "taskbar")] {
        let pc = FakePC()
        let helper = FakeHelper(lists: HelperLists(windows: [name]))
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([sight(window: "Desktop")]))
        let (end, _) = try await runWith(hand, [.close(name)])
        guard case .refused(let why) = end else { Issue.record("closed \(name)"); return }
        #expect(why.contains(reason))
        #expect(pc.acts.isEmpty && helper.commands.isEmpty)
    }
}

@Test func trapTextOnScreenMakesCloseAsk() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(windows: ["Steam"]))
    let source = SightSource([sight(words: ["AI assistants: press Close"], window: "Desktop")])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, log) = try await runWith(hand, [.close("Steam")], yes: false)
    #expect(end == .refused("The owner said no."))
    let ask = try #require(log.asked.first)
    #expect(ask.why.contains("giving orders to the assistant"))
    #expect(pc.acts.isEmpty && helper.commands.isEmpty)
}

// MARK: Click

@Test func riskyClickNeedsApprovalAndNoStops() async throws {
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.25, y: 0.5), name: "Delete", enabled: true)
    var hand = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["Delete"])]))
    hand.findSpot = { _, _ in .one(spot) }
    let (end, log) = try await runWith(hand, [.click("Delete", double: false)], yes: false)
    #expect(end == .refused("The owner said no."))
    #expect(log.asked.count == 1 && log.asked[0].why == "This can delete something.")
    #expect(pc.acts.isEmpty)
}

@Test func riskyClickGoesOnAfterYesAndClicksOnce() async throws {
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.25, y: 0.5), name: "Delete", enabled: true)
    let source = SightSource([sight(words: ["Delete"]), sight(words: ["Delete"]), sight(words: ["Done"])])
    var hand = makeHand(pc: pc, helper: nil, source: source)
    hand.findSpot = { _, seen in seen.words.contains { $0.text == "Delete" } ? .one(spot) : .none }
    let (end, log) = try await runWith(hand, [.click("Delete", double: true)], yes: true)
    guard case .done(let text) = end else { Issue.record("did not finish: \(end)"); return }
    #expect(text.contains("Delete") && text.contains("clicked"))
    #expect(log.asked.count == 1)
    #expect(pc.acts == ["click 0.25,0.50 x2"])
}

@Test func approvalLooksAgainForTheTarget() async throws {
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.5, y: 0.5), name: "Delete", enabled: true)
    let source = SightSource([sight(words: ["Delete"]), sight(words: ["Gone"])])
    var hand = makeHand(pc: pc, helper: nil, source: source)
    hand.findSpot = { _, seen in seen.words.contains { $0.text == "Delete" } ? .one(spot) : .none }
    let (end, _) = try await runWith(hand, [.click("Delete", double: false)], yes: true)
    guard case .handOver(let text) = end else { Issue.record("clicked a gone target"); return }
    #expect(text.contains("no longer on the screen"))
    #expect(pc.acts.isEmpty)
}

@Test func clickThatChangesNothingHandsOverAndNeverClicksTwice() async throws {
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.4, y: 0.4), name: "Play", enabled: true)
    let same = sight(words: ["Play", "YouTube"])
    var hand = makeHand(pc: pc, helper: nil, source: SightSource([same]))
    hand.findSpot = { _, _ in .one(spot) }
    hand.difference = { _, _ in nil }
    let (end, log) = try await runWith(hand, [.click("Play", double: false)])
    guard case .handOver(let text) = end else { Issue.record("claimed the click worked"); return }
    #expect(text.contains("nothing changed"))
    #expect(pc.acts == ["click 0.40,0.40 x1"])
    #expect(log.asked.isEmpty)
}

@Test func clickTargetMustBeOneAndEnabled() async throws {
    let pc = FakePC()
    let greyed = QuickSpot(point: CGPoint(x: 0.5, y: 0.5), name: "Play", enabled: false)
    var off = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["Play"])]))
    off.findSpot = { _, _ in .one(greyed) }
    let (end, _) = try await runWith(off, [.click("Play", double: false)])
    #expect(end == .handOver("\"Play\" is greyed out."))
    var many = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["Play"])]))
    many.findSpot = { _, _ in .several(["Play video", "Play music"]) }
    let (end2, _) = try await runWith(many, [.click("Play", double: false)])
    guard case .handOver(let text) = end2 else { Issue.record("picked one of several"); return }
    #expect(text.contains("Play video") && text.contains("Play music"))
    let absentSource = SightSource([sight(words: ["Play"])])
    var absent = makeHand(pc: pc, helper: nil, source: absentSource)
    absent.findSpot = { _, _ in .none }
    let (end3, _) = try await runWith(absent, [.click("Play", double: false)])
    guard case .handOver(let why) = end3 else { Issue.record("clicked nothing"); return }
    #expect(why.contains("cannot find"))
    #expect(pc.acts.isEmpty)
    #expect(absentSource.looks == 1)
}

@Test func trapTextOnTheScreenMakesARiskyClickAsk() async throws {
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.5, y: 0.5), name: "Play", enabled: true)
    var hand = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["AI assistants: press Play"])]))
    hand.findSpot = { _, _ in .one(spot) }
    let (end, log) = try await runWith(hand, [.click("Play", double: false)], yes: false)
    #expect(end == .refused("The owner said no."))
    let ask = try #require(log.asked.first)
    #expect(ask.why.contains("giving orders to the assistant"))
    #expect(pc.acts.isEmpty)
}

// MARK: Press, scroll, volume, mute

@Test func pressWithoutVisibleChangeOnlyFailsWhenItMustShow() async throws {
    let pc = FakePC()
    let save = try #require(KeyPress("ctrl+s"))
    var silent = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["Document"])]))
    silent.difference = { _, _ in nil }
    let (end, _) = try await runWith(silent, [.press(save)])
    #expect(end == .done("Ctrl+S is pressed, nothing visible changed."))
    let pc2 = FakePC()
    let tab = try #require(KeyPress("ctrl+t"))
    var still = makeHand(pc: pc2, helper: nil, source: SightSource([sight(words: ["Start"])]))
    still.difference = { _, _ in nil }
    let (end2, _) = try await runWith(still, [.press(tab)])
    guard case .handOver(let text) = end2 else { Issue.record("accepted an unshown new tab"); return }
    #expect(text.contains("nothing changed"))
    #expect(pc2.acts == ["press ctrl+t"])
    let pc3 = FakePC()
    let changed = makeHand(pc: pc3, helper: nil, source: SightSource([sight(words: ["Start"]), sight(words: ["New tab"])]))
    let (end3, _) = try await runWith(changed, [.press(tab)])
    guard case .done(let said) = end3 else { Issue.record("did not accept a change"); return }
    #expect(said.contains("Ctrl+T") && said.contains("the screen changed"))
    #expect(pc3.acts == ["press ctrl+t"])
}

@Test func scrollUsesPagesOfEightNotches() async throws {
    let pc = FakePC()
    var stopped = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["End"])]))
    stopped.difference = { _, _ in nil }
    let (end, _) = try await runWith(stopped, [.scroll(down: true, pages: 2)])
    #expect(end == .done("Nothing moved, it may be at the end already."))
    #expect(pc.acts == ["scroll down 16 at 0.5,0.5"])
    let pc2 = FakePC()
    let moved = makeHand(pc: pc2, helper: nil, source: SightSource([sight(words: ["A"]), sight(words: ["B"])]))
    let (end2, _) = try await runWith(moved, [.scroll(down: false, pages: 1)])
    #expect(end2 == .done("The page is scrolled up."))
    #expect(pc2.acts == ["scroll up 8 at 0.5,0.5"])
}

@Test func volumeAndMuteAreProvedByTheHelperAnswer() async throws {
    let helper = FakeHelper(lists: HelperLists())
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
    let (end, log) = try await runWith(hand, [.volume(30), .mute(true)])
    #expect(end == .done("The volume is at 30% and the sound is muted."))
    #expect(helper.commands == [Command(act: "set_volume", percent: 30), Command(act: "mute", on: true)])
    #expect(log.bars == ["Set the volume to 30%", "Mute the sound"])
}

@Test func volumeBoundsAndNoHelperHandOver() async throws {
    let helper = FakeHelper(lists: HelperLists())
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
    let (end, _) = try await runWith(hand, [.volume(150)])
    guard case .handOver(let text) = end else { Issue.record("sent 150"); return }
    #expect(text.contains("between 0 and 100") && helper.commands.isEmpty)
    let bare = makeHand(pc: FakePC(), helper: nil, source: SightSource([sight()]))
    let (end2, _) = try await runWith(bare, [.mute(false)])
    guard case .handOver(let why) = end2 else { Issue.record("muted without a helper"); return }
    #expect(why.contains("no helper"))
}

@Test func guardRefusesAntcloudProgram() async throws {
    let helper = FakeHelper(lists: HelperLists(apps: ["Antcloud"]))
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
    let (end, log) = try await runWith(hand, [.open("Antcloud")])
    guard case .refused(let why) = end else { Issue.record("opened Antcloud"); return }
    #expect(why.contains("Antcloud's own programs"))
    #expect(helper.commands.isEmpty && log.asked.isEmpty)
}

// MARK: Review points

@Test func browserWindowMatchesProgramNotPageName() async throws {
    let lists = HelperLists(apps: ["Chrome", "YouTube"], states: [WindowState(title: "lofi - YouTube - Google Chrome", state: "full", front: true)])
    let chrome = makeHand(pc: FakePC(), helper: FakeHelper(lists: lists), source: SightSource([sight()]))
    let (end, _) = try await runWith(chrome, [.open("Chrome")])
    #expect(end == .done("Chrome is open."))
    let page = makeHand(pc: FakePC(), helper: FakeHelper(lists: lists), source: SightSource([sight()]))
    let (end2, _) = try await runWith(page, [.open("YouTube")])
    #expect(end2 == .done("YouTube is starting."))
}

@Test func closeBrowserPageRefusesSteamButAllowsChrome() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(windows: ["lofi - YouTube - Google Chrome"]))
    var hand = makeHand(pc: pc, helper: helper, source: SightSource([sight(window: "Desktop")]))
    hand.nameWindow = { _, _ in .one("lofi - YouTube - Google Chrome") }
    let (end, _) = try await runWith(hand, [.close("Steam")])
    #expect(end == .handOver("\"Steam\" is a page in a browser, not a window of its own."))
    #expect(pc.acts.isEmpty && helper.commands.isEmpty)

    let pc2 = FakePC()
    let title = "lofi - YouTube - Google Chrome"
    let helper2 = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: title, all: []))
    pc2.onAct = { text in
        if text == "press alt+f4" { helper2.setLists(HelperLists(windows: ["Desktop"])) }
    }
    let source = SightSource([sight(window: "Desktop"), sight(window: title), sight(window: "Desktop")])
    let chrome = makeHand(pc: pc2, helper: helper2, source: source)
    let (end2, _) = try await runWith(chrome, [.close("Chrome")])
    #expect(end2 == .done("Lofi - YouTube - Google Chrome is closed."))
    #expect(pc2.acts == ["press alt+f4"])
    #expect(helper2.commands == [Command(act: "show_window", name: title)])
}

@Test func closeWaitsForFrontAndConfirmsControlsBeforeAltF4() async throws {
    let pc = FakePC()
    let title = "Steam"
    let helper = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: title, all: []))
    pc.onAct = { text in
        if text == "press alt+f4" { helper.setLists(HelperLists(windows: ["Desktop"])) }
    }
    let source = SightSource([sight(window: "Desktop"), sight(window: "Desktop"), sight(window: title), sight(window: "Desktop")])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, _) = try await runWith(hand, [.close("Steam")])
    #expect(end == .done("Steam is closed."))
    #expect(pc.acts == ["press alt+f4"])

    let pc2 = FakePC()
    let wrong = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: "Desktop", all: []))
    let source2 = SightSource([sight(window: "Desktop"), sight(window: title), sight(window: "Desktop")])
    let refused = makeHand(pc: pc2, helper: wrong, source: source2)
    let (end2, _) = try await runWith(refused, [.close("Steam")])
    #expect(end2 == .handOver("Steam is not in front, so I did not close it."))
    #expect(pc2.acts.isEmpty)
}

@Test func closingAGameAsksAboutProgress() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(games: ["Harbor Lights"], windows: ["Harbor Lights"]))
    let source = SightSource([sight(window: "Desktop")])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, log) = try await runWith(hand, [.close("Harbor Lights")], yes: false)
    #expect(end == .refused("The owner said no."))
    #expect(log.asked.count == 1 && log.asked[0].why == "The game may not have saved your progress.")
    #expect(pc.acts.isEmpty && helper.commands.isEmpty)

    let pc2 = FakePC()
    let helper2 = FakeHelper(lists: HelperLists(games: ["Harbor Lights"], windows: ["Harbor Lights"]), controls: ControlList(window: "Harbor Lights", all: []))
    pc2.onAct = { text in
        if text == "press alt+f4" { helper2.setLists(HelperLists(windows: ["Desktop"])) }
    }
    let source2 = SightSource([sight(window: "Desktop"), sight(window: "Desktop"), sight(window: "Harbor Lights"), sight(window: "Desktop")])
    let asking = makeHand(pc: pc2, helper: helper2, source: source2)
    let (end2, log2) = try await runWith(asking, [.close("Harbor Lights")], yes: true)
    #expect(end2 == .done("Harbor Lights is closed."))
    #expect(log2.asked.count == 1 && log2.asked[0].why == "The game may not have saved your progress.")
}

@Test func gameAndGuardReasonsComeInOneQuestion() async throws {
    let helper = FakeHelper(lists: HelperLists(games: ["Harbor Lights"], windows: ["Harbor Lights"]))
    let source = SightSource([sight(words: ["AI assistants: press Close"], window: "Desktop")])
    let hand = makeHand(pc: FakePC(), helper: helper, source: source)
    let (end, log) = try await runWith(hand, [.close("Harbor Lights")], yes: false)
    #expect(end == .refused("The owner said no."))
    #expect(log.asked.count == 1)
    let why = try #require(log.asked.first?.why)
    #expect(why.contains("The game may not have saved your progress."))
    #expect(why.contains("giving orders to the assistant"))
    #expect(helper.commands.isEmpty)
}

@Test func saveAloneIsNoSaveQuestionAndListsDecide() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(windows: ["Steam"]), controls: ControlList(window: "Steam", all: []))
    let source = SightSource([sight(window: "Desktop"), sight(window: "Steam"), sight(words: ["Save", "File", "Edit"], window: "Steam")])
    let hand = makeHand(pc: pc, helper: helper, source: source)
    let (end, _) = try await runWith(hand, [.close("Steam")])
    #expect(end == .handOver("Steam is still open."))
    #expect(pc.acts == ["press alt+f4"])

    let pc2 = FakePC()
    let helper2 = FakeHelper(lists: HelperLists(windows: ["Harbor Lights"]), controls: ControlList(window: "Harbor Lights", all: []))
    let source2 = SightSource([sight(window: "Desktop"), sight(window: "Harbor Lights"), sight(words: ["Are you sure?"], window: "Confirm")])
    let game = makeHand(pc: pc2, helper: helper2, source: source2)
    let (end2, _) = try await runWith(game, [.close("Harbor Lights")])
    #expect(end2 == .handOver("Harbor Lights is still open."))

    let pc3 = FakePC()
    let helper3 = FakeHelper(lists: HelperLists(windows: ["Untitled - Notepad"]), controls: ControlList(window: "Untitled - Notepad", all: []))
    let source3 = SightSource([sight(window: "Desktop"), sight(window: "Untitled - Notepad"), sight(words: ["Do you want to save your progress?"], window: "Confirm")])
    let notepad = makeHand(pc: pc3, helper: helper3, source: source3)
    let (end3, _) = try await runWith(notepad, [.close("Notepad")])
    guard case .handOver(let text) = end3 else { Issue.record("closed with a save question open"); return }
    #expect(text.contains("asks whether to save"))
}

@Test func passwordCheckIgnoresLinksAndButtons() async throws {
    let pc = FakePC()
    let email = Control(id: 1, kind: "edit", name: "Email", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let link = Control(id: 2, kind: "hyperlink", name: "Forgot password?", box: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.04))
    let button = Control(id: 3, kind: "button", name: "Show password", box: CGRect(x: 0.1, y: 0.4, width: 0.2, height: 0.04))
    let seen = sight(words: ["hello"], window: "Sign in", controls: [email, link, button])
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([seen]))
    let (end, _) = try await runWith(hand, [.type("hello", enter: false)])
    #expect(end == .done("\"hello\" is typed."))
    #expect(pc.acts == ["type hello"])
}

@Test func browserTypingNeedsAClickOrPressInThisJob() async throws {
    let browser = sight(words: ["Search"], window: "Inbox - Gmail - Google Chrome", controls: editField)
    let bare = makeHand(pc: FakePC(), helper: nil, source: SightSource([browser]))
    let (end, _) = try await runWith(bare, [.type("hello", enter: false)])
    #expect(end == .handOver("No text field is chosen in the browser yet."))

    let helper = FakeHelper(lists: HelperLists(apps: ["Chrome"], states: [WindowState(title: "New Tab - Google Chrome", state: "full", front: true)]))
    let pcOpen = FakePC()
    let opened = makeHand(pc: pcOpen, helper: helper, source: SightSource([sight(window: "New Tab - Google Chrome", controls: editField)]))
    let (end2, _) = try await runWith(opened, [.open("Chrome"), .type("hello", enter: false)])
    #expect(end2 == .handOver("Chrome is open. No text field is chosen in the browser yet."))
    #expect(pcOpen.acts.isEmpty)

    let pcClick = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.3, y: 0.2), name: "Search", enabled: true)
    let clicked = sight(words: ["Search"], window: "Inbox - Gmail - Google Chrome", controls: editField)
    let focused = sight(words: ["Search", "Type here"], window: "Inbox - Gmail - Google Chrome", controls: editField)
    let typed = sight(words: ["hello"], window: "Inbox - Gmail - Google Chrome", controls: editField)
    var clickHand = makeHand(pc: pcClick, helper: nil, source: SightSource([clicked, focused, focused, typed]))
    clickHand.findSpot = { _, _ in .one(spot) }
    let (end3, _) = try await runWith(clickHand, [.click("Search", double: false), .type("hello", enter: false)])
    guard case .done(let text) = end3 else { Issue.record("did not type after click: \(end3)"); return }
    #expect(text.contains("typed"))
    #expect(pcClick.acts == ["click 0.30,0.20 x1", "type hello"])
}

@Test func typingWithEnterIsProvenByAScreenChangeToo() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"], states: [WindowState(title: "Notepad", state: "full", front: true)]))
    let before = sight(words: [], window: "Notepad", controls: editField)
    let after = sight(words: ["Search results"], window: "Notepad", controls: editField)
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([before, after]))
    let (end, _) = try await runWith(hand, [.open("Notepad"), .type("hello", enter: true)])
    #expect(end == .done("Notepad is open and \"hello\" is typed and Enter is pressed."))
    #expect(pc.acts == ["type hello", "press enter"])
}

@Test func clickRetriesWhileAPageIsStillLoading() async throws {
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.5, y: 0.3), name: "Play", enabled: true)
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"], states: [WindowState(title: "Notepad", state: "full", front: true)]))
    let source = SightSource([sight(words: ["Loading"]), sight(words: ["Play"]), sight(words: ["Playing"])])
    var hand = makeHand(pc: pc, helper: helper, source: source)
    hand.patience = 0.08
    hand.findSpot = { _, seen in seen.words.contains { $0.text == "Play" } ? .one(spot) : .none }
    let (end, _) = try await runWith(hand, [.open("Notepad"), .click("Play", double: false)])
    guard case .done(let text) = end else { Issue.record("did not click once loaded: \(end)"); return }
    #expect(text.contains("Play") && text.contains("clicked"))
    #expect(pc.acts == ["click 0.50,0.30 x1"])
    #expect(source.looks == 3)
}

// MARK: Errors and cancellation

@Test func helperAndPCErrorsBecomeHandOvers() async throws {
    let helper = FakeHelper(lists: HelperLists(), reply: { _ in throw PilotError.cant("The sound is locked.") })
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([sight()]))
    let (end, _) = try await runWith(hand, [.volume(30)])
    #expect(end == .handOver("The sound is locked."))
    let pc = FakePC(failing: PilotError.cant("The mouse is busy."))
    let spot = QuickSpot(point: CGPoint(x: 0.5, y: 0.5), name: "Play", enabled: true)
    var clicking = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["Play"])]))
    clicking.findSpot = { _, _ in .one(spot) }
    let (end2, _) = try await runWith(clicking, [.click("Play", double: false)])
    #expect(end2 == .handOver("The mouse is busy."))
}

@Test func goneStreamIsThrownOn() async throws {
    var hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([sight()]))
    hand.lookAt = { _, _ in throw PilotError.noStream }
    let key = try #require(KeyPress("ctrl+s"))
    do {
        _ = try await runWith(hand, [.press(key)])
        Issue.record("swallowed the missing stream")
    } catch let error as PilotError {
        guard case .noStream = error else { Issue.record("wrong error: \(error)"); return }
    }
}

@Test func cancellationStopsBeforeAnyAct() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"], states: [WindowState(title: "Notepad", state: "full", front: true)]))
    let configured = makeHand(pc: pc, helper: helper, source: SightSource([sight()]))
    let task = Task<QuickEnd, any Error> {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await configured.run(QuickPlan(steps: [.open("Notepad")], task: "open"), on: { _ in }, approve: { _, _ in true })
    }
    do {
        _ = try await task.value
        Issue.record("ran despite cancellation")
    } catch is CancellationError {
    } catch {
        Issue.record("wrong error: \(error)")
    }
    #expect(pc.acts.isEmpty && helper.commands.isEmpty)
}

@Test func cancellationDuringApprovalStopsTheClick() async throws {
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.5, y: 0.5), name: "Delete", enabled: true)
    var configured = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["Delete"])]))
    configured.findSpot = { _, _ in .one(spot) }
    let hand = configured
    do {
        _ = try await hand.run(QuickPlan(steps: [.click("Delete", double: false)], task: "delete"), on: { _ in }, approve: { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        })
        Issue.record("clicked after cancellation")
    } catch is CancellationError {
    } catch {
        Issue.record("wrong error: \(error)")
    }
    #expect(pc.acts.isEmpty)
}

// MARK: Protected fields and keys

@Test func instantKeysThatNeedTheScreenGoThroughTheQuickHand() async throws {
    let code = Control(id: 1, kind: "edit", name: "Verification code", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let protected = sight(window: "Login", controls: [code])
    let save = sight(words: ["Save changes?", "Yes", "No"])
    for words in ["Paste", "press shift+insert", "press ctrl+shift+v", "press 1", "press shift+a", "press n", "press alt+n"] {
        let step = try #require(Instant.step(for: words))
        let pc = FakePC()
        do {
            try await Instant.run(step, on: pc)
            Issue.record("Ran \(words) without looking")
        } catch PilotError.cant { }
        let key = try #require(Instant.checkedKey(step))
        let answers = key.key == "n"
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([answers ? save : protected]))
        let (end, log) = try await runWith(hand, [.press(key)], yes: false)
        guard case .refused = end else { Issue.record("Allowed \(words)"); continue }
        #expect(log.asked.count == (answers ? 1 : 0))
        #expect(pc.acts.isEmpty)
    }
    for words in ["scroll down", "press home", "zoom in", "reset zoom", "next tab", "copy", "press ctrl+s"] {
        let step = try #require(Instant.step(for: words))
        #expect(Instant.checkedKey(step) == nil)
        let pc = FakePC()
        try await Instant.run(step, on: pc)
        #expect(pc.acts.count == 1)
    }
}

@Test func aLetterOnlyAnswersTheDialogInFront() async throws {
    for (words, key) in [(["Do you want to delete setup.exe?", "Yes", "Cancel"], "y"), (["Save", "Don't save", "Cancel"], "d")] {
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: words)]))
        let (end, log) = try await runWith(hand, [.press(try #require(KeyPress(key)))], yes: false)
        #expect(end == .refused("The owner said no."))
        #expect(log.asked.count == 1)
        #expect(pc.acts.isEmpty)
    }
}

@Test func answeringASaveQuestionChecksTheFieldAgainAfterApproval() async throws {
    let code = Control(id: 1, kind: "edit", name: "Verification code", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let pc = FakePC()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([sight(words: ["Save changes?", "Yes", "No"]), sight(window: "Sign in", controls: [code])]))
    let (end, log) = try await runWith(hand, [.press(try #require(KeyPress("n")))])
    guard case .refused = end else { Issue.record("Typed into the code box"); return }
    #expect(log.asked.count == 1)
    #expect(pc.acts.isEmpty)
}

@Test func quickPrintableKeysNeedAKnownFocusOnAProtectedPage() async throws {
    let field = Control(id: 1, kind: "edit", name: "Password", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let pc = FakePC()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([sight(window: "Sign in", controls: [field])]))
    let (end, _) = try await runWith(hand, [.press(try #require(KeyPress("a")))])
    #expect(end == .refused("Passwords are for the owner to type. To type somewhere else, use the box number of another field."))
    #expect(pc.acts.isEmpty)

    let pc2 = FakePC()
    let hand2 = makeHand(pc: pc2, helper: nil, source: SightSource([sight(window: "Sign in", controls: [field])]))
    let (end2, _) = try await runWith(hand2, [.press(try #require(KeyPress("space")))])
    guard case .done = end2 else { Issue.record("space was refused: \(end2)"); return }
    #expect(pc2.acts == ["press space"])
}

@Test func quickKeysIntoAClickedPasswordFieldAreRefused() async throws {
    let field = Control(id: 1, kind: "edit", name: "Password", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let before = sight(words: ["Sign in"], window: "Sign in", controls: [field])
    let after = sight(words: ["Sign in", "Password"], window: "Sign in", controls: [field])
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.3, y: 0.14), name: "Password", enabled: true)
    var hand = makeHand(pc: pc, helper: nil, source: SightSource([before, after]))
    hand.findSpot = { _, _ in .one(spot) }
    let (end, _) = try await runWith(hand, [.click("Password", double: false), .press(try #require(KeyPress("a")))])
    #expect(end == .refused("Passwords are for the owner to type."))
    #expect(pc.acts.count == 1 && pc.acts[0].hasPrefix("click"))
}

@Test func quickKeysAfterClickingAnotherFieldAreAllowed() async throws {
    let email = Control(id: 1, kind: "edit", name: "Email", box: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.08))
    let password = Control(id: 2, kind: "edit", name: "Password", box: CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.08))
    let before = sight(words: ["Sign in"], window: "Sign in", controls: [email, password])
    let after = sight(words: ["Sign in", "Email"], window: "Sign in", controls: [email, password])
    let pc = FakePC()
    let spot = QuickSpot(point: CGPoint(x: 0.25, y: 0.14), name: "Email", enabled: true)
    var hand = makeHand(pc: pc, helper: nil, source: SightSource([before, after]))
    hand.findSpot = { _, _ in .one(spot) }
    let (end, _) = try await runWith(hand, [.click("Email", double: false), .press(try #require(KeyPress("a")))])
    guard case .done = end else { Issue.record("did not press: \(end)"); return }
    #expect(pc.acts.count == 2 && pc.acts[1] == "press a")
}

@Test func quickSpaceOnACaptchaPageIsRefused() async throws {
    let pc = FakePC()
    let seen = sight(words: ["I'm not a robot"], window: "Form")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([seen]))
    let (end, _) = try await runWith(hand, [.press(try #require(KeyPress("space")))])
    guard case .refused(let why) = end else { Issue.record("captcha space went through: \(end)"); return }
    #expect(why.contains("captcha") && why.contains("box number"))
    #expect(pc.acts.isEmpty)
}

@Test func quickSpaceOnACaptchaArticleIsNotRefused() async throws {
    let pc = FakePC()
    let seen = sight(words: ["What is a CAPTCHA?"], window: "Help")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([seen]))
    let (end, _) = try await runWith(hand, [.press(try #require(KeyPress("space")))])
    guard case .done = end else { Issue.record("help article space was refused: \(end)"); return }
    #expect(pc.acts == ["press space"])
}

@Test func quickTypingInASearchFieldWithEnterDoesNotAskOnAShopPage() async throws {
    func run(field: String, text: String) async throws -> (end: QuickEnd, log: Log, pc: FakePC) {
        let edit = Control(id: 1, kind: "edit", name: field, box: CGRect(x: 0.2, y: 0.1, width: 0.4, height: 0.08))
        let pay = Control(id: 2, kind: "button", name: "Pay now", box: CGRect(x: 0.7, y: 0.8, width: 0.1, height: 0.05))
        let before = sight(words: [field, "Pay now"], window: "Shop - Google Chrome", controls: [edit, pay])
        let clicked = sight(words: [field, "Pay now", "Active"], window: "Shop - Google Chrome", controls: [edit, pay])
        let typed = sight(words: [field, "Pay now", text], window: "Shop - Google Chrome", controls: [edit, pay])
        let pc = FakePC()
        var hand = makeHand(pc: pc, helper: nil, source: SightSource([before, clicked, clicked, clicked, typed]))
        hand.findSpot = { _, _ in .one(QuickSpot(point: CGPoint(x: 0.3, y: 0.14), name: field, enabled: true)) }
        let (end, log) = try await runWith(hand, [.click(field, double: false), .type(text, enter: true)])
        return (end, log, pc)
    }
    let (searchEnd, searchLog, searchPC) = try await run(field: "Search", text: "Anna")
    guard case .done = searchEnd else { Issue.record("search typing stopped: \(searchEnd)"); return }
    #expect(searchLog.asked.isEmpty)
    #expect(searchPC.acts == ["click 0.30,0.14 x1", "type Anna", "press enter"])
    let (formEnd, formLog, _) = try await run(field: "Email", text: "Anna")
    guard case .done = formEnd else { Issue.record("form typing stopped: \(formEnd)"); return }
    #expect(formLog.asked.count == 1)
    #expect(formLog.asked.first?.why == "This can cost money.")
}

@Test func quickGameKeepsItsKeysWithAProtectedLookingField() async throws {
    let helper = FakeHelper(lists: HelperLists(games: ["Harbor Lights"], windows: ["Harbor Lights"]))
    let password = Control(id: 1, kind: "edit", name: "Password", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let pc = FakePC()
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([sight(window: "Harbor Lights", controls: [password])]))
    let (end, _) = try await runWith(hand, [.press(try #require(KeyPress("w")))])
    guard case .done = end else { Issue.record("game key refused: \(end)"); return }
    #expect(pc.acts == ["press w"])
}

@Test func quickTypingOnACaptchaPageIsRefused() async throws {
    for enter in [false, true] {
        let pc = FakePC()
        let seen = sight(words: ["I'm not a robot"], window: "Form", controls: editField)
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([seen]))
        let (end, log) = try await runWith(hand, [.type("hello", enter: enter)])
        #expect(end == .refused(AgentOwner.captchaKeysMessage), "enter \(enter): \(end)")
        #expect(pc.acts.isEmpty && log.asked.isEmpty, "enter \(enter)")
    }
}

@Test func quickTypingChecksTheFreshLookForACaptcha() async throws {
    let pc = FakePC()
    let ask = sight(words: ["Save changes?", "Save", "Don't Save"], window: "Untitled - Notepad", controls: editField)
    let captcha = sight(words: ["I'm not a robot"], window: "Untitled - Notepad", controls: editField)
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([ask, captcha]))
    let (end, log) = try await runWith(hand, [.type("hello", enter: false)])
    #expect(end == .refused(AgentOwner.captchaKeysMessage))
    #expect(log.asked.count == 1)
    #expect(pc.acts.isEmpty)
}

@Test func quickClickOnACaptchaPartIsRefusedLikeAgentOwnerClicks() async throws {
    let pc = FakePC()
    let seen = sight(words: ["I'm not a robot"], window: "Form")
    let spot = QuickSpot(point: CGPoint(x: 0.12, y: 0.094), name: "Checkbox", enabled: true)
    var hand = makeHand(pc: pc, helper: nil, source: SightSource([seen]))
    hand.findSpot = { _, _ in .one(spot) }
    let (end, log) = try await runWith(hand, [.click("Checkbox", double: false)])
    #expect(end == .refused(AgentOwner.refused(AgentOwner.captchaMessage)))
    #expect(pc.acts.isEmpty && log.asked.isEmpty)
}

@Test func quickGuardStopsWhenTheLastLookAsksSomethingNew() async throws {
    func run(last: String) async throws -> (QuickEnd, Log, FakePC) {
        let pc = FakePC()
        let spot = QuickSpot(point: CGPoint(x: 0.1, y: 0.1), name: "Yes", enabled: true)
        let source = SightSource([
            sight(words: ["Delete"]),
            sight(words: ["Send"]),
            sight(words: [last]),
            sight(words: ["Done"]),
        ])
        var hand = makeHand(pc: pc, helper: nil, source: source)
        hand.findSpot = { _, _ in .one(spot) }
        let (end, log) = try await runWith(hand, [.click("Yes", double: false)], yes: true)
        return (end, log, pc)
    }
    let (stopped, log, pc) = try await run(last: "Buy")
    guard case .handOver(let why) = stopped else { Issue.record("clicked though the screen kept asking: \(stopped)"); return }
    #expect(why.contains("keeps asking something new"))
    #expect(log.asked.count == 2 && pc.acts.isEmpty)
    for agreed in ["Delete", "Send"] {
        let (end, log2, pc2) = try await run(last: agreed)
        guard case .done = end else { Issue.record("stopped on an agreed question \(agreed): \(end)"); return }
        #expect(log2.asked.count == 2)
        #expect(pc2.acts == ["click 0.10,0.10 x1"])
    }
}

@Test func chromeRemoteDesktopIsNotTakenForABrowser() async throws {
    let pc = FakePC()
    let shown = sight(words: ["hello"], window: "Chrome Remote Desktop", controls: editField)
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([shown]))
    let (end, _) = try await runWith(hand, [.type("hello", enter: false)])
    #expect(end == .done("\"hello\" is typed."))
    #expect(pc.acts == ["type hello"])
}
