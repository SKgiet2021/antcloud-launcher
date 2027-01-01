import CoreGraphics
import Foundation

/// Does a quick job on the PC step by step, checks every step, and gives up early instead of guessing.
public struct QuickHand: Sendable {
    let pc: any PC
    let helper: (any Helper)?
    /// Seconds to wait for a change after a step.
    var patience = 6.0

    // The real eyes and names, unless a test puts its own in.
    var lookAt: @Sendable (any PC, (any Helper)?) async throws -> Sight = QuickEyes.look
    var findSpot: @Sendable (String, Sight) -> QuickMatch<QuickSpot> = QuickEyes.find
    var nameProgram: @Sendable (String, HelperLists) -> QuickMatch<Command> = QuickNames.program
    var nameFolder: @Sendable (String, HelperLists) -> QuickMatch<Command> = QuickNames.folder
    var nameWindow: @Sendable (String, HelperLists) -> QuickMatch<String> = QuickNames.window
    var address: @Sendable (String, String?) -> String? = QuickNames.address
    var shows: @Sendable (String, Sight) -> Bool = QuickEyes.shows
    var difference: @Sendable (Sight, Sight) -> String? = QuickEyes.difference

    public init(pc: any PC, helper: (any Helper)?) { self.pc = pc; self.helper = helper }

    /// `on`: a short line for the bar before each step. `approve`: the owner's click on Go ahead.
    public func run(_ plan: QuickPlan, on: @escaping @Sendable (String) async -> Void, approve: @escaping @Sendable (Step, String) async -> Bool,
                    reply: (@Sendable (Step, String) async -> ApprovalReply)? = nil,
                    carriedOut: (@Sendable () async -> Void)? = nil) async throws -> QuickEnd {
        let runner = Runner(hand: self, on: on, approve: approve, reply: reply, carriedOut: carriedOut)
        return try await runner.run(plan)
    }

    /// What is on the screen now, for the voice.
    public func look() async throws -> String { QuickEyes.summary(try await lookAt(pc, helper)) }
}

private final class Runner {
    let hand: QuickHand
    let pc: any PC
    let helper: (any Helper)?
    let on: @Sendable (String) async -> Void
    let approve: @Sendable (Step, String) async -> Bool
    let reply: (@Sendable (Step, String) async -> ApprovalReply)?
    let carriedOut: (@Sendable () async -> Void)?
    var trap = Trap()
    var typed = ""
    var fieldText = ""
    var facts: [String] = []
    var sawScreen = false
    var canType = false
    var choseInPage = false
    /// Where the last click went, for knowing where the keyboard focus is.
    var lastClicked: CGPoint?
    var lastClickedName: String?
    var lastClickedWindow: String?
    /// The front window title when the controls list hid it, such as for Antcloud's own programs.
    var frontHint: String?

    init(hand: QuickHand, on: @escaping @Sendable (String) async -> Void, approve: @escaping @Sendable (Step, String) async -> Bool,
         reply: (@Sendable (Step, String) async -> ApprovalReply)? = nil, carriedOut: (@Sendable () async -> Void)? = nil) {
        self.hand = hand; self.pc = hand.pc; self.helper = hand.helper; self.on = on; self.approve = approve
        self.reply = reply; self.carriedOut = carriedOut
    }

    private func ask(_ step: Step, _ why: String) async -> ApprovalReply {
        if let reply { return await reply(step, why) }
        return await approve(step, why) ? .yes : .no
    }

    func run(_ plan: QuickPlan) async throws -> QuickEnd {
        guard !plan.steps.isEmpty else { return .handOver("Nothing was done: there were no steps.") }
        for (index, act) in plan.steps.enumerated() {
            try Task.checkCancellation()
            await on(Self.bar(act))
            let next = index + 1 < plan.steps.count ? plan.steps[index + 1] : nil
            do {
                if let end = try await perform(act, next: next) {
                    if case .refused = end { return end }
                    await carriedOut?()
                    return end
                }
                await carriedOut?()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if let pilot = error as? PilotError, case .noStream = pilot { throw error }
                return handed(Self.reason(error))
            }
        }
        return .done(Self.sentence(facts))
    }

    private func perform(_ act: QuickAct, next: QuickAct?) async throws -> QuickEnd? {
        switch act {
        case .open(let name): return try await openProgram(name, next: next)
        case .site(let name, let search): return try await openSite(name, search: search)
        case .folder(let name): return try await openFolder(name, next: next)
        case .show(let name): return try await showWindow(name)
        case .close(let name): return try await closeWindow(name)
        case .volume(let percent): return try await setVolume(percent)
        case .mute(let muting): return try await setMute(muting)
        case .type(let words, let enter): return try await typeText(words, enter: enter)
        case .press(let keys): return try await pressKeys(keys)
        case .scroll(let down, let pages): return try await scrollPage(down: down, pages: pages)
        case .click(let words, let double): return try await clickOn(words, double: double)
        }
    }

    // MARK: Looking and the rules

    private func freshLook() async throws -> Sight {
        let sight = try await hand.lookAt(pc, helper)
        sawScreen = true
        trap.look(at: sight.words)
        if let last = lastClickedWindow, last != (sight.controls?.window ?? "") {
            fieldText = ""
            lastClicked = nil
            lastClickedName = nil
            lastClickedWindow = nil
        }
        return sight
    }

    private func scene(_ sight: Sight) -> Guard.Scene {
        let known = sight.controls?.window ?? ""
        let field = lastClicked.flatMap { _ in lastClickedName.flatMap { $0.isEmpty ? nil : $0 } }
        let made = Guard.Scene(words: sight.words, size: sight.size, typed: typed, fieldText: fieldText, trap: trap, controls: sight.controls, front: known.isEmpty ? frontHint : known, field: field)
        trap = made.trap
        return made
    }

    private func emptyScene() -> Guard.Scene {
        let made = Guard.Scene(words: [], size: .zero, typed: typed, trap: trap)
        trap = made.trap
        return made
    }

    private func sightForHelper() async throws -> Sight? {
        sawScreen ? try await freshLook() : nil
    }

    private struct Pass {
        let end: QuickEnd?
        let fresh: Sight?
    }

    /// Checks a step with Guard. On a yes from the owner, looks again before anyone acts.
    private func guardStep(_ step: Step, sight: Sight?) async throws -> Pass {
        let first = sight.map { scene($0) } ?? emptyScene()
        switch Guard.check(step, on: first) {
        case .go:
            return Pass(end: nil, fresh: nil)
        case .never(let why):
            return Pass(end: .refused(why), fresh: nil)
        case .ask(let why):
            try Task.checkCancellation()
            let answered = await ask(step, why)
            try Task.checkCancellation()
            if case .otherWay(let words) = answered {
                return Pass(end: .handOver(SpokenApproval.otherWayMessage(words)), fresh: nil)
            }
            guard answered.isYes else { return Pass(end: .refused("The owner said no."), fresh: nil) }
            // The screen may have moved while the owner decided.
            let fresh = try await freshLook()
            switch Guard.check(step, on: scene(fresh)) {
            case .go:
                return Pass(end: nil, fresh: fresh)
            case .never(let now):
                return Pass(end: .refused(now), fresh: nil)
            case .ask(let again):
                guard again != why else { return Pass(end: nil, fresh: fresh) }
                try Task.checkCancellation()
                let answeredAgain = await ask(step, again)
                try Task.checkCancellation()
                if case .otherWay(let words) = answeredAgain {
                    return Pass(end: .handOver(SpokenApproval.otherWayMessage(words)), fresh: nil)
                }
                guard answeredAgain.isYes else { return Pass(end: .refused("The owner said no."), fresh: nil) }
                let last = try await freshLook()
                switch Guard.check(step, on: scene(last)) {
                case .never(let now):
                    return Pass(end: .refused(now), fresh: nil)
                case .ask(let now):
                    guard now == why || now == again else {
                        return Pass(end: handed("The screen keeps asking something new, so I stopped."), fresh: nil)
                    }
                case .go:
                    break
                }
                return Pass(end: nil, fresh: last)
            }
        }
    }

    private func handed(_ problem: String) -> QuickEnd {
        let text = Self.sentence([problem])
        guard !facts.isEmpty else { return .handOver(text) }
        return .handOver(Self.sentence(facts) + " " + text)
    }

    // MARK: Open, folder, site, show

    private enum Found: Sendable { case front, there, none }

    private func openProgram(_ spoken: String, next: QuickAct?) async throws -> QuickEnd? {
        guard let helper else { return handed("There is no helper on the PC to open programs with.") }
        let lists = try await helper.lists()
        let command: Command
        switch hand.nameProgram(spoken, lists) {
        case .several(let names):
            return handed("There are several programs like \"\(spoken)\": \(names.joined(separator: ", ")).")
        case .none:
            return handed("I could not find an app or game called \"\(spoken)\" on the PC.")
        case .one(let found):
            command = found
        }
        let name = command.name ?? spoken
        let step = Step(say: "Open \(name)", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, sight: try await sightForHelper())
        if let end = pass.end { return end }
        if pass.fresh != nil {
            let again = try await helper.lists()
            guard case .one(let now) = hand.nameProgram(spoken, again), now == command else {
                return handed("\(name) is no longer in the PC's list.")
            }
        }
        _ = try await helper.run(command)
        try Task.checkCancellation()
        let wantFront = next.map(Self.needsFront) ?? false
        switch try await waitForWindow(name, exact: false, requireFront: wantFront) {
        case .front:
            facts.append("\(name) is open")
        case .there:
            if wantFront { return handed("\(name) opened, but its window did not come to the front in time.") }
            facts.append("\(name) is open")
        case .none:
            if wantFront { return handed("\(name) did not show its window in time.") }
            facts.append("\(name) is starting")
        }
        canType = true
        return nil
    }

    private func openFolder(_ spoken: String, next: QuickAct?) async throws -> QuickEnd? {
        guard let helper else { return handed("There is no helper on the PC to open folders with.") }
        let lists = try await helper.lists()
        let command: Command
        switch hand.nameFolder(spoken, lists) {
        case .several(let names):
            return handed("There are several folders like \"\(spoken)\": \(names.joined(separator: ", ")).")
        case .none:
            return handed("I could not find a folder called \"\(spoken)\".")
        case .one(let found):
            command = found
        }
        let name = command.name ?? spoken
        let step = Step(say: "Open \(name)", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, sight: try await sightForHelper())
        if let end = pass.end { return end }
        if pass.fresh != nil {
            let again = try await helper.lists()
            guard case .one(let now) = hand.nameFolder(spoken, again), now == command else {
                return handed("\(name) is no longer in the PC's list.")
            }
        }
        _ = try await helper.run(command)
        try Task.checkCancellation()
        let wantFront = next.map(Self.needsFront) ?? false
        switch try await waitForWindow(name, exact: false, requireFront: wantFront) {
        case .front:
            facts.append("\(name) is open")
        case .there:
            if wantFront { return handed("\(name) opened, but its window did not come to the front in time.") }
            facts.append("\(name) is open")
        case .none:
            return handed("\(name) did not open in time.")
        }
        return nil
    }

    private func openSite(_ spoken: String, search: String?) async throws -> QuickEnd? {
        guard let helper else { return handed("There is no helper on the PC to open websites with.") }
        guard let url = hand.address(spoken, search) else {
            return handed("I don't know a website called \"\(spoken)\".")
        }
        let command = Command(act: "open_web", url: url)
        let searchOnly: Bool
        if let found = QuickNames.site(spoken, search: search), case .search = found { searchOnly = true } else { searchOnly = false }
        let step = Step(say: Self.siteSay(spoken, search), move: .command(command), risk: nil, note: nil)
        let sight = try await sightForHelper()
        let pass = try await guardStep(step, sight: sight)
        if let end = pass.end { return end }
        let base = pass.fresh ?? sight
        var before = try await frontTitle(base)
        if base == nil, before == nil { before = try await frontTitle(try await freshLook()) }
        if pass.fresh != nil {
            guard let again = hand.address(spoken, search), again == url else {
                return handed("I could not find the address of \"\(spoken)\" again.")
            }
        }
        _ = try await helper.run(command)
        try Task.checkCancellation()
        guard try await waitFrontChange(from: before) else {
            return handed("The browser did not open \"\(spoken)\" in time.")
        }
        if searchOnly {
            if let search, !search.isEmpty {
                facts.append("Searched the web for \"\(Self.clip(search, 60))\" on \(spoken)")
            } else {
                facts.append("I don't know the address of \(spoken), so I searched the web for it")
            }
        } else if let search, !search.isEmpty {
            facts.append("\(spoken) is open with a search for \"\(Self.clip(search, 60))\"")
        } else {
            facts.append("\(spoken) is open")
        }
        canType = true
        return nil
    }

    private func showWindow(_ spoken: String) async throws -> QuickEnd? {
        guard let helper else { return handed("There is no helper on the PC to bring windows to the front.") }
        let lists = try await helper.lists()
        let title: String
        switch hand.nameWindow(spoken, lists) {
        case .several(let names):
            return handed("There are several windows like \"\(spoken)\": \(names.joined(separator: ", ")).")
        case .none:
            return handed("I could not find a window called \"\(spoken)\".")
        case .one(let found):
            title = found
        }
        let command = Command(act: "show_window", name: title)
        let step = Step(say: "Show \(title)", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, sight: try await freshLook())
        if let end = pass.end { return end }
        if pass.fresh != nil {
            let again = try await helper.lists()
            guard case .one(let now) = hand.nameWindow(spoken, again), Self.same(now, title) else {
                return handed("\(title) is no longer open.")
            }
        }
        _ = try await helper.run(command)
        try Task.checkCancellation()
        switch try await waitForWindow(title, exact: true, requireFront: true) {
        case .front:
            facts.append("\(title) is in front")
            canType = true
        case .there, .none:
            return handed("\(title) did not come to the front in time.")
        }
        return nil
    }

    private func waitForWindow(_ name: String, exact: Bool, requireFront: Bool) async throws -> Found {
        let start = ContinuousClock.now
        func fits(_ title: String) -> Bool { exact ? Self.same(title, name) : Self.titleFits(title, name) }
        while true {
            var exists = false
            var listsSay = false
            var frontKnown = false
            var frontMatches = false
            if let helper, let lists = try? await helper.lists() {
                if let states = lists.states, !states.isEmpty {
                    listsSay = true
                    if states.contains(where: { fits($0.title) }) { exists = true }
                    let flagged = states.filter { $0.front != nil }
                    if !flagged.isEmpty {
                        frontKnown = true
                        if flagged.contains(where: { $0.front == true && fits($0.title) }) { frontMatches = true }
                    }
                } else if !lists.windows.isEmpty {
                    listsSay = true
                    if lists.windows.contains(where: fits) { exists = true }
                }
            }
            if frontMatches { return .front }
            // The screen speaks only when the lists say nothing, or do not say who is in front.
            if !listsSay || (requireFront && !frontKnown) {
                let sight = try await freshLook()
                if let front = sight.controls?.window, !front.isEmpty {
                    if fits(front) { return .front }
                    if !listsSay { exists = false }
                } else if !listsSay && Self.titleFits(sight.words.map(\.text).joined(separator: " "), name) {
                    exists = true
                }
            }
            if exists && !requireFront { return .there }
            if Self.expired(start, hand.patience) { return exists ? .there : .none }
            try await pause()
        }
    }

    private func waitFrontChange(from before: String?) async throws -> Bool {
        let start = ContinuousClock.now
        while true {
            var now: String?
            var fromLists = false
            if let helper, let lists = try? await helper.lists(), let states = lists.states, !states.isEmpty {
                let flagged = states.filter { $0.front != nil }
                if let front = flagged.first(where: { $0.front == true })?.title, !front.isEmpty {
                    now = front
                    fromLists = true
                }
            }
            if !fromLists {
                let sight = try await freshLook()
                if let front = sight.controls?.window, !front.isEmpty { now = front }
            }
            if let now, (before.map { $0.isEmpty } ?? true) || !Self.same(now, before ?? "") { return true }
            if Self.expired(start, hand.patience) { return false }
            try await pause()
        }
    }

    private func frontTitle(_ sight: Sight?) async throws -> String? {
        if let window = sight?.controls?.window, !window.isEmpty { return window }
        if let helper, let lists = try? await helper.lists(), let states = lists.states,
           let front = states.first(where: { $0.front == true })?.title, !front.isEmpty {
            return front
        }
        return nil
    }

    // MARK: Close

    private enum CloseResult: Sendable { case closed, saving, open }

    private func closeWindow(_ spoken: String) async throws -> QuickEnd? {
        guard let helper else { return handed("There is no helper on the PC to find windows with.") }
        let lists = try await helper.lists()
        let title: String
        switch hand.nameWindow(spoken, lists) {
        case .several(let names):
            return handed("There are several windows like \"\(spoken)\": \(names.joined(separator: ", ")).")
        case .none:
            return handed("I could not find a window called \"\(spoken)\".")
        case .one(let found):
            title = found
        }
        let flat = Self.clean(title)
        if flat == "program manager" { return .refused("Program Manager is Windows' desktop, so I won't close it.") }
        if flat.contains("taskbar") { return .refused("The taskbar belongs to Windows, so I won't close it.") }
        if AgentHand.isBrowser(title), !Self.titleFits(title, spoken), !QuickNames.isProgram(spoken, window: title) {
            return handed("\"\(spoken)\" is a page in a browser, not a window of its own.")
        }
        let isGame = AgentHand.isGame(title, lists.games)
        guard let altF4 = KeyPress("alt+f4") else { return handed("I cannot press Alt+F4 here.") }
        let showCommand = Command(act: "show_window", name: title)
        let showStep = Step(say: "Show \(title)", move: .command(showCommand), risk: nil, note: nil)
        let closeStep = Step(say: "Close \(title)", move: .press(altF4), risk: nil, note: nil)
        let sight = try await freshLook()
        func verdicts(_ scene: Guard.Scene) -> (never: String?, asks: [(Step, String)]) {
            var asks: [(Step, String)] = []
            for step in [showStep, closeStep] {
                switch Guard.check(step, on: scene) {
                case .go: break
                case .never(let why): return (why, [])
                case .ask(let why):
                    // The owner asked for this window to close.
                    if why == "This closes a window." { continue }
                    asks.append((step, why))
                }
            }
            return (nil, asks)
        }
        let first = verdicts(scene(sight))
        if let why = first.never { return .refused(why) }
        let gameWhy = "The game may not have saved your progress."
        var askedWhys = first.asks.map(\.1)
        if isGame { askedWhys.insert(gameWhy, at: 0) }
        if !askedWhys.isEmpty {
            try Task.checkCancellation()
            let answered = await ask(closeStep, askedWhys.joined(separator: " "))
            try Task.checkCancellation()
            if case .otherWay(let words) = answered {
                return .handOver(SpokenApproval.otherWayMessage(words))
            }
            guard answered.isYes else { return .refused("The owner said no.") }
            let fresh = try await freshLook()
            let again = verdicts(scene(fresh))
            if let why = again.never { return .refused(why) }
            if let other = again.asks.first(where: { !askedWhys.contains($0.1) }) {
                try Task.checkCancellation()
                let ok = await ask(closeStep, other.1)
                try Task.checkCancellation()
                if case .otherWay(let words) = ok {
                    return .handOver(SpokenApproval.otherWayMessage(words))
                }
                guard ok.isYes else { return .refused("The owner said no.") }
                let last = try await freshLook()
                let final = verdicts(scene(last))
                if let why = final.never { return .refused(why) }
                if final.asks.contains(where: { $0.1 != other.1 && !askedWhys.contains($0.1) }) {
                    return handed("The screen keeps asking something new, so I did not close anything.")
                }
            }
            let now = try await helper.lists()
            guard case .one(let still) = hand.nameWindow(spoken, now), Self.same(still, title) else {
                return handed("\(title) is no longer open.")
            }
        }
        _ = try await helper.run(showCommand)
        try Task.checkCancellation()
        let waitLimit = min(2.5, hand.patience)
        let waitStart = ContinuousClock.now
        var shown = false
        while true {
            let front = try await freshLook()
            if let window = front.controls?.window, Self.same(window, title) {
                shown = true
                break
            }
            if Self.expired(waitStart, waitLimit) { break }
            try await Task.sleep(for: .seconds(min(0.3, max(0.01, waitLimit))))
        }
        guard shown else { return handed("\(title) is not in front, so I did not close it.") }
        let confirmed = (try? await helper.controls()) ?? nil
        guard let window = confirmed?.window, Self.same(window, title) else {
            return handed("\(title) is not in front, so I did not close it.")
        }
        try Task.checkCancellation()
        try await pc.press(altF4)
        switch try await waitClosed(title, helper: helper) {
        case .closed:
            facts.append("\(title) is closed")
        case .saving:
            return handed("\(title) asks whether to save. Ask the owner, do not decide.")
        case .open:
            return handed("\(title) is still open.")
        }
        return nil
    }

    private func waitClosed(_ title: String, helper: any Helper) async throws -> CloseResult {
        let start = ContinuousClock.now
        while true {
            let sight = try await freshLook()
            let saving = Self.asksToSave(sight.words)
            if let lists = try? await helper.lists(), Self.listsSay(lists) {
                if !Self.openWindows(lists).contains(where: { Self.same($0, title) }) { return .closed }
                if saving { return .saving }
            } else if let front = sight.controls?.window {
                if Self.same(front, title) {
                    if saving { return .saving }
                } else if saving {
                    return .saving
                } else {
                    return .closed
                }
            } else if saving {
                return .saving
            } else if !Self.wordsMention(sight.words, title) {
                return .closed
            }
            if Self.expired(start, hand.patience) { return .open }
            try await pause()
        }
    }

    // MARK: Volume, mute

    private func setVolume(_ percent: Int) async throws -> QuickEnd? {
        guard let helper else { return handed("There is no helper on the PC to change the sound.") }
        guard (0...100).contains(percent) else { return handed("The volume must be between 0 and 100.") }
        let command = Command(act: "set_volume", percent: percent)
        let step = Step(say: "Set the volume to \(percent)%", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, sight: try await sightForHelper())
        if let end = pass.end { return end }
        _ = try await helper.run(command)
        try Task.checkCancellation()
        facts.append("the volume is at \(percent)%")
        return nil
    }

    private func setMute(_ muted: Bool) async throws -> QuickEnd? {
        guard let helper else { return handed("There is no helper on the PC to change the sound.") }
        let command = Command(act: "mute", on: muted)
        let step = Step(say: muted ? "Mute the sound" : "Turn the sound on", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, sight: try await sightForHelper())
        if let end = pass.end { return end }
        _ = try await helper.run(command)
        try Task.checkCancellation()
        facts.append(muted ? "the sound is muted" : "the sound is on")
        return nil
    }

    // MARK: Type

    private func typeText(_ words: String, enter: Bool) async throws -> QuickEnd? {
        let sight = try await freshLook()
        if let refusal = await captchaKeysRefusal(sight) { return refusal }
        if let refusal = passwordRefusal(sight) { return refusal }
        if let title = sight.controls?.window, AgentHand.isBrowser(title), !choseInPage {
            return handed("No text field is chosen in the browser yet.")
        }
        guard canType || Self.hasTextPlace(sight.controls) else {
            return handed("I cannot see where to type the text.")
        }
        let short = Self.clip(words, 40)
        let say = "Type \"\(short)\"" + (enter ? " and press Enter" : "")
        let enterKey = enter ? KeyPress("enter") : nil
        if enter, enterKey == nil { return handed("I cannot press Enter here.") }
        let step = Step(say: say, move: .type(words, enter: enter), risk: nil, note: nil)
        let pass = try await guardStep(step, sight: sight)
        if let end = pass.end { return end }
        var before = sight
        if let fresh = pass.fresh {
            before = fresh
            if let refusal = await captchaKeysRefusal(fresh) { return refusal }
            if let refusal = passwordRefusal(fresh) { return refusal }
            if let title = fresh.controls?.window, AgentHand.isBrowser(title), !choseInPage {
                return handed("No text field is chosen in the browser yet.")
            }
            guard canType || Self.hasTextPlace(fresh.controls) else {
                return handed("I cannot see where to type the text anymore.")
            }
        }
        try Task.checkCancellation()
        try await pc.type(words)
        if enter, let enterKey {
            try Task.checkCancellation()
            try await pc.press(enterKey)
            typed = ""
            fieldText = ""
            lastClicked = nil
            lastClickedName = nil
            lastClickedWindow = nil
        } else {
            typed += words
            fieldText += words
        }
        guard try await waitShown(words, before: before, enter: enter) else {
            return handed("I typed the text, but it is not on the screen.")
        }
        if enter {
            facts.append("\"\(short)\" is typed and Enter is pressed")
        } else {
            facts.append("\"\(short)\" is typed")
        }
        return nil
    }

    private func waitShown(_ words: String, before: Sight, enter: Bool) async throws -> Bool {
        let start = ContinuousClock.now
        let limit = min(2.0, hand.patience)
        while true {
            let sight = try await freshLook()
            if hand.shows(words, sight) { return true }
            if enter, hand.difference(before, sight) != nil { return true }
            if Self.expired(start, limit) { return false }
            try await Task.sleep(for: .seconds(min(0.3, max(0.01, limit))))
        }
    }

    private func passwordRefusal(_ sight: Sight) -> QuickEnd? {
        guard let list = sight.controls else { return nil }
        for control in list.all where AgentHand.typableKind(control.kind) {
            if let secret = AgentOwner.secret(control.kind, control.name) {
                return .refused(AgentOwner.message(for: secret))
            }
        }
        return nil
    }

    /// Typing or Enter on a captcha page is left to the owner, except in a game.
    private func captchaKeysRefusal(_ sight: Sight) async -> QuickEnd? {
        guard AgentOwner.hasCaptcha(in: sight) else { return nil }
        guard await !isGame(sight) else { return nil }
        return .refused(AgentOwner.captchaKeysMessage)
    }

    /// A click on a captcha part is left to the owner, except in a game.
    private func captchaClickRefusal(_ spot: QuickSpot, in sight: Sight) async -> QuickEnd? {
        guard let why = AgentOwner.captchaClickRefusal(at: spot.point, name: spot.name, in: sight) else { return nil }
        guard await !isGame(sight) else { return nil }
        return .refused(why)
    }

    // MARK: Press, scroll, click

    private func keyRefusal(_ keys: KeyPress, in sight: Sight) async -> QuickEnd? {
        let captchaKeys = (keys.key == "enter" || keys.key == "space") && AgentOwner.hasCaptcha(in: sight)
        let secretKeys = AgentOwner.secretField(in: sight) != nil
        if captchaKeys || secretKeys, await !isGame(sight) {
            if captchaKeys { return .refused(AgentOwner.captchaKeysMessage) }
            if let why = AgentOwner.keyRefusalPlain(keys, in: sight, clicked: lastClicked) {
                return .refused(why)
            }
        }
        return nil
    }

    private func pressKeys(_ keys: KeyPress) async throws -> QuickEnd? {
        let sight = try await freshLook()
        if sight.controls?.window.isEmpty ?? true {
            frontHint = try? await frontTitle(sight)
        }
        let pretty = Self.pretty(keys)
        if let refusal = await keyRefusal(keys, in: sight) { return refusal }
        let step = Step(say: "Press \(pretty)", move: .press(keys), risk: nil, note: nil)
        let pass = try await guardStep(step, sight: sight)
        if let end = pass.end { return end }
        if let fresh = pass.fresh, let refusal = await keyRefusal(keys, in: fresh) { return refusal }
        let before = pass.fresh ?? sight
        try Task.checkCancellation()
        try await pc.press(keys)
        if AgentOwner.clearsFocus(keys) { fieldText = ""; lastClicked = nil; lastClickedName = nil; lastClickedWindow = nil }
        canType = true
        choseInPage = true
        if keys.key == "enter" { typed = "" }
        if let change = try await waitDifference(from: before, limit: min(2.0, hand.patience)) {
            facts.append("\(pretty) is pressed and changed the screen: \(Self.clip(change, 80))")
        } else if Self.mustShow(keys) {
            return handed("\(pretty) was pressed, but nothing changed on the screen.")
        } else {
            facts.append("\(pretty) is pressed, nothing visible changed")
        }
        return nil
    }

    private func scrollPage(down: Bool, pages: Int) async throws -> QuickEnd? {
        let sight = try await freshLook()
        let point = CGPoint(x: 0.5, y: 0.5)
        let notches = max(1, pages) * 8
        let move = Move.scroll(point, down: down, notches: notches)
        let step = Step(say: down ? "Scroll down" : "Scroll up", move: move, risk: nil, note: nil)
        let pass = try await guardStep(step, sight: sight)
        if let end = pass.end { return end }
        let before = pass.fresh ?? sight
        try Task.checkCancellation()
        try await pc.scroll(at: point, down: down, notches: notches)
        if try await waitDifference(from: before, limit: min(2.0, hand.patience)) != nil {
            facts.append("the page is scrolled \(down ? "down" : "up")")
        } else {
            facts.append("nothing moved, it may be at the end already")
        }
        return nil
    }

    private enum SpotResult { case spot(QuickSpot); case end(QuickEnd) }

    private func resolve(_ match: QuickMatch<QuickSpot>, words: String) -> SpotResult {
        switch match {
        case .none:
            return .end(handed("I cannot find \"\(words)\" on the screen."))
        case .several(let names):
            let listed = names.isEmpty ? words : names.joined(separator: ", ")
            return .end(handed("There are several things that say \"\(listed)\". Say which one."))
        case .one(let spot):
            let name = spot.name.isEmpty ? words : spot.name
            return spot.enabled ? .spot(spot) : .end(handed("\"\(name)\" is greyed out."))
        }
    }

    private func findSpot(_ words: String, in sight: Sight) -> SpotResult {
        resolve(hand.findSpot(words, sight), words: words)
    }

    private func clickStep(_ words: String, double: Bool, spot: QuickSpot) -> Step {
        let name = spot.name.isEmpty ? words : spot.name
        let say = (double ? "Double-click" : "Click") + " \"\(name)\""
        return Step(say: say, move: .click(spot.point, .left, count: double ? 2 : 1, on: name), risk: nil, note: nil)
    }

    private func clickOn(_ words: String, double: Bool) async throws -> QuickEnd? {
        var sight = try await freshLook()
        var match = hand.findSpot(words, sight)
        if case .none = match, !facts.isEmpty {
            let start = ContinuousClock.now
            let limit = min(3.0, hand.patience)
            while !Self.expired(start, limit) {
                try await Task.sleep(for: .seconds(min(0.4, max(0.01, limit))))
                try Task.checkCancellation()
                let next = try await freshLook()
                sight = next
                match = hand.findSpot(words, next)
                if case .none = match { continue }
                break
            }
        }
        let spot: QuickSpot
        switch resolve(match, words: words) {
        case .end(let end): return end
        case .spot(let found): spot = found
        }
        if let refusal = await captchaClickRefusal(spot, in: sight) { return refusal }
        let pass = try await guardStep(clickStep(words, double: double, spot: spot), sight: sight)
        if let end = pass.end { return end }
        var before = sight
        var target = spot
        if let fresh = pass.fresh {
            before = fresh
            switch findSpot(words, in: fresh) {
            case .end: return handed("\"\(words)\" is no longer on the screen.")
            case .spot(let found): target = found
            }
            if let refusal = await captchaClickRefusal(target, in: fresh) { return refusal }
        }
        try Task.checkCancellation()
        try await pc.click(target.point, button: .left, count: double ? 2 : 1, hold: 0)
        lastClicked = target.point
        fieldText = ""
        lastClickedName = target.name
        lastClickedWindow = before.controls?.window ?? ""
        canType = true
        choseInPage = true
        guard let change = try await waitDifference(from: before, limit: min(2.0, hand.patience)) else {
            return handed("I clicked \"\(target.name)\", but nothing changed on the screen.")
        }
        facts.append("\"\(target.name)\" was clicked and \(Self.clip(change, 80))")
        return nil
    }

    private func isGame(_ sight: Sight) async -> Bool {
        guard let helper, let title = sight.controls?.window, !title.isEmpty, !AgentHand.isBrowser(title),
              let lists = try? await helper.lists(), !lists.games.isEmpty else { return false }
        return AgentHand.isGame(title, lists.games)
    }

    private func waitDifference(from before: Sight, limit: Double) async throws -> String? {
        let start = ContinuousClock.now
        while true {
            let sight = try await freshLook()
            if let change = hand.difference(before, sight) { return change }
            if Self.expired(start, limit) { return nil }
            try await Task.sleep(for: .seconds(min(0.3, max(0.01, limit))))
        }
    }

    // MARK: Waiting

    private func pause() async throws {
        try await Task.sleep(for: .seconds(min(0.5, max(0.01, hand.patience))))
    }

    private static func expired(_ start: ContinuousClock.Instant, _ limit: Double) -> Bool {
        ContinuousClock.now - start >= .seconds(max(0, limit))
    }

    // MARK: Words from the PC

    private static func reason(_ error: any Error) -> String {
        if let pilot = error as? PilotError, let text = pilot.errorDescription, !text.isEmpty { return clip(text, 160) }
        let text = error.localizedDescription
        return text.isEmpty ? "Something went wrong on the PC." : clip(text, 160)
    }

    private static func needsFront(_ act: QuickAct) -> Bool {
        switch act {
        case .type, .press, .scroll, .click: true
        default: false
        }
    }

    private static func siteSay(_ name: String, _ search: String?) -> String {
        if let search, !search.isEmpty { return "Search \(name) for \"\(clip(search, 40))\"" }
        return "Open \(name)"
    }

    private static func bar(_ act: QuickAct) -> String {
        switch act {
        case .open(let name): return "Open \(name)"
        case .site(let name, let search): return siteSay(name, search)
        case .folder(let name): return "Open \(name)"
        case .show(let name): return "Show \(name)"
        case .close(let name): return "Close \(name)"
        case .volume(let percent): return "Set the volume to \(percent)%"
        case .mute(let on): return on ? "Mute the sound" : "Turn the sound on"
        case .type(let words, let enter): return "Type \"\(clip(words, 40))\"" + (enter ? " and press Enter" : "")
        case .press(let keys): return "Press \(pretty(keys))"
        case .scroll(let down, _): return down ? "Scroll down" : "Scroll up"
        case .click(let words, let double): return (double ? "Double-click" : "Click") + " \"\(clip(words, 40))\""
        }
    }

    private static func pretty(_ keys: KeyPress) -> String {
        (keys.modifiers + [keys.key]).map { part in
            switch part {
            case "ctrl": "Ctrl"
            case "shift": "Shift"
            case "alt": "Alt"
            case "win": "Win"
            case "enter": "Enter"
            case "escape": "Escape"
            case "tab": "Tab"
            case "space": "Space"
            case "backspace": "Backspace"
            case "delete": "Delete"
            case "up": "Up"
            case "down": "Down"
            case "left": "Left"
            case "right": "Right"
            case "home": "Home"
            case "end": "End"
            case "pageup": "Page Up"
            case "pagedown": "Page Down"
            default: part.count == 1 ? part.uppercased() : part.prefix(1).uppercased() + String(part.dropFirst())
            }
        }.joined(separator: "+")
    }

    private static func mustShow(_ keys: KeyPress) -> Bool {
        if keys.modifiers.contains("win") { return true }
        return ["alt+tab", "alt+escape", "alt+f4", "ctrl+t", "ctrl+n", "ctrl+shift+n", "ctrl+shift+t", "ctrl+w", "ctrl+shift+w", "ctrl+f4", "f5", "enter", "escape"].contains(keys.text)
    }

    private static func clip(_ text: String, _ most: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        guard flat.count > most, most > 1 else { return flat }
        return String(flat.prefix(most - 1)) + "…"
    }

    private static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        let left = clean(a), right = clean(b)
        return !left.isEmpty && left == right
    }

    private static func fits(_ title: String, _ name: String) -> Bool {
        let t = clean(title), n = clean(name)
        guard !t.isEmpty, !n.isEmpty else { return false }
        if t == n { return true }
        let pattern = "(^|[^\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: n) + "([^\\p{L}\\p{N}]|$)"
        return t.range(of: pattern, options: .regularExpression) != nil
    }

    private static func wordsMention(_ words: [Word], _ name: String) -> Bool {
        fits(words.map(\.text).joined(separator: " "), name)
    }

    /// The part after the last " - ", " – " or " — ", such as "Google Chrome" in "lofi - YouTube - Google Chrome".
    private static func program(of title: String) -> String {
        var cut: String.Index?
        for dash in [" - ", " – ", " — "] {
            guard let found = title.range(of: dash, options: .backwards) else { continue }
            if let now = cut {
                if found.upperBound > now { cut = found.upperBound }
            } else {
                cut = found.upperBound
            }
        }
        guard let cut else { return title }
        return String(title[cut...]).trimmingCharacters(in: .whitespaces)
    }

    private static func titleFits(_ title: String, _ name: String) -> Bool {
        if AgentHand.belongs(title, to: name) { return true }
        // Some Windows versions title Explorer's window with the folder alone.
        if AgentHand.same(name, "File Explorer"), AgentHand.explorerTitles.contains(AgentHand.clean(title)) { return true }
        return fits(AgentHand.isBrowser(title) ? program(of: title) : title, name)
    }

    private static func asksToSave(_ words: [Word]) -> Bool {
        let pattern = #"(?i)(^|[^\p{L}])(don['’]?t save|do you want to save|want to save|save changes|save your|nicht speichern|änderungen speichern)([^\p{L}]|$)"#
        return words.contains { $0.text.range(of: pattern, options: .regularExpression) != nil }
    }

    private static func listsSay(_ lists: HelperLists) -> Bool {
        if let states = lists.states, !states.isEmpty { return true }
        return !lists.windows.isEmpty
    }

    private static func openWindows(_ lists: HelperLists) -> [String] {
        if let states = lists.states, !states.isEmpty { return states.map(\.title) }
        return lists.windows
    }

    private static func hasTextPlace(_ list: ControlList?) -> Bool {
        guard let list else { return false }
        return list.all.contains { control in
            guard control.enabled else { return false }
            let kind = control.kind.lowercased()
            return ["edit", "document", "textbox", "textfield", "editcontrol"].contains(kind)
                || kind.contains("edit") || kind.contains("document")
        }
    }

    private static func sentence(_ facts: [String]) -> String {
        guard let first = facts.first else { return "Done." }
        var text = first
        for (index, fact) in facts.dropFirst().enumerated() {
            text += index == facts.count - 2 ? " and " + fact : ", " + fact
        }
        if let head = text.first, head.isLowercase { text = head.uppercased() + text.dropFirst() }
        return text.hasSuffix(".") ? text : text + "."
    }
}
