import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

@Test func thinksLongOnlyWhereItPays() {
    for task in ["Solve the puzzle", "Sort the files by size", "What is the sum of column B?", "How many mails are unread?", "Put the names in alphabetical order", "What is the date of the deadline?"] { #expect(Care.pays(task)) }
    for task in ["Open Settings", "Resort to Notepad", "Write to my accountant", "Turn on Night light", "Update the notes", "Order a pizza"] { #expect(!Care.pays(task)) }
}

@Test func theFinalCheckStaysCarefulForOrderAndCompleteness() async throws {
    let actions = ["enter", "tab", "enter", "tab", "enter", "tab"].map { #"{"do":"press","keys":"\#($0)"}"# }
    let done = #"{"do":"done","say":"Ready"}"#
    func carefuls(_ task: String) async throws -> Int {
        let brain = Script(actions + [done])
        var limits = Pilot.Limits(); limits.settle = 0.05; limits.steps = 10
        _ = try await Pilot(pc: PaperPC(), brain: brain, limits: limits).run(task, on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
        return brain.careful
    }
    #expect(try await carefuls("Put the files in alphabetical order") == 8)
    #expect(try await carefuls("Check that all the files are there") == 1)
}

@Test func aCopyIsNoFailedStep() async throws {    let copy = Script([#"{"do":"press","keys":"ctrl+c"}"#, #"{"do":"done","say":"Ready"}"#]), tab = Script([#"{"do":"press","keys":"tab"}"#, #"{"do":"done","say":"Ready"}"#])
    for brain in [copy, tab] {
        var limits = Pilot.Limits(); limits.settle = 0.3
        _ = try await Pilot(pc: PaperPC(frozen: true), brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    }
    #expect(copy.careful == 0 && tab.careful == 1)
    #expect(Care.showsNothing(.press(KeyPress("ctrl+c")!)))
    #expect(!Care.showsNothing(.press(KeyPress("ctrl+v")!)))
}

@Test func onlyTheFirstDoneAfterAnActionIsCheckedAgain() {
    #expect(Care.rechecks("Put the list in alphabetical order", acted: true, checked: false))
    #expect(!Care.rechecks("Put the list in alphabetical order", acted: false, checked: false))
    #expect(!Care.rechecks("Put the list in alphabetical order", acted: true, checked: true))
    #expect(!Care.rechecks("Open Settings", acted: true, checked: false))
    #expect(Care.recheckNote.contains("Before you finish"))
}

@Test func theAddedNoteNamesTheFirstTaskAndEveryAddition() {
    let note = Care.addedNote(task: "Open Notepad", added: ["also put the date on top", "and open the calculator afterwards"])
    #expect(note.hasPrefix("Before you finish: besides the first task (\"Open Notepad\") the owner added while you worked: 1. \""))
    #expect(note.contains("The owner now says: also put the date on top"))
    #expect(note.contains("2. \"The owner now says: and open the calculator afterwards\""))
    #expect(note.contains("Look at the screenshot") && note.contains("If the owner took something back, leave it"))
    #expect(note.contains("answer done and say what became of each"))
}

@Test func aSortingDoneIsCheckedOnceMore() async throws {
    let drag = #"{"do":"drag","x":100,"y":100,"to_x":100,"to_y":180}"#
    let done = #"{"do":"done","say":"Sorted"}"#
    let pc = PaperPC(), brain = Script([drag, done, done])
    let end = try await runPilot("Put the list in alphabetical order", pc, brain)
    #expect(end == .done("Sorted"))
    #expect(pc.did == ["drag"])
    #expect(brain.asked.count == 3)
    #expect(brain.asked[2].contains(Care.recheckNote))
}

@Test func theExtraLookCanCorrectAndThenFinish() async throws {
    let drag = #"{"do":"drag","x":100,"y":100,"to_x":100,"to_y":180}"#
    let back = #"{"do":"drag","x":100,"y":180,"to_x":100,"to_y":100}"#
    let done = #"{"do":"done","say":"Sorted"}"#
    let pc = PaperPC(), brain = Script([drag, done, back, done])
    let end = try await runPilot("Put the names in alphabetical order", pc, brain)
    #expect(end == .done("Sorted"))
    #expect(pc.did == ["drag", "drag"])
    #expect(brain.asked.count == 4)
    #expect(brain.asked[2].contains(Care.recheckNote))
    #expect(!brain.asked[3].contains(Care.recheckNote))
}

@Test func anOrdinaryTaskEndsAtItsFirstDone() async throws {
    let click = #"{"do":"click","x":100,"y":100}"#, done = #"{"do":"done","say":"Ready"}"#
    let pc = PaperPC(), brain = Script([click, done, done])
    let end = try await runPilot("Open Settings", pc, brain)
    #expect(end == .done("Ready"))
    #expect(pc.did == ["click"])
    #expect(brain.asked.count == 2)
    #expect(!brain.asked[1].contains(Care.recheckNote))
}

@Test func aSortingDoneWithoutAnyActionEndsAtOnce() async throws {
    let done = #"{"do":"done","say":"Already sorted"}"#
    let pc = PaperPC(), brain = Script([done])
    let end = try await runPilot("Put the list in alphabetical order", pc, brain)
    #expect(end == .done("Already sorted"))
    #expect(pc.did.isEmpty)
    #expect(brain.asked.count == 1)
    #expect(!brain.asked[0].contains(Care.recheckNote))
}

@Test func aWrongOrderInAnAlphabeticalAnswerIsFound() {
    let task = "Put the names in alphabetical order"
    #expect(Care.misplaced(in: "The names are now in alphabetical order: Alpha, Bravo, Charlie.", task: task) == nil)
    let wrong = Care.misplaced(in: "The names are now in alphabetical order: Bravo, Alpha, Charlie.", task: task)
    #expect(wrong?.first == "Bravo" && wrong?.second == "Alpha")
    let reading = Care.misplaced(in: "The reading list is now in alphabetical order: Baking bread, Ocean life, Quiet cities, Space travel, Young engineers, Winter cooking.", task: "Put the reading list in alphabetical order")
    #expect(reading?.first == "Young engineers" && reading?.second == "Winter cooking")
    let noColon = Care.misplaced(in: "Bravo, Alpha, Charlie", task: task)
    #expect(noColon?.first == "Bravo" && noColon?.second == "Alpha")
    let lines = Care.misplaced(in: "The order is:\nBravo\nAlpha\nCharlie", task: task)
    #expect(lines?.first == "Bravo" && lines?.second == "Alpha")
}

@Test func quotesAndAndInAListAreReadRight() {
    let task = "Put the names in alphabetical order"
    let quoted = Care.misplaced(in: #"The order is: "Alpha", "Charlie", "Bravo"."#, task: task)
    #expect(quoted?.first == "Charlie" && quoted?.second == "Bravo")
    #expect(Care.misplaced(in: #"The order is: “Alpha”, “Bravo”, “Charlie”."#, task: task) == nil)
    #expect(Care.misplaced(in: "The order is: Alpha, Bravo and Charlie.", task: task) == nil)
    let and = Care.misplaced(in: "The order is: Bravo, Alpha and Charlie.", task: task)
    #expect(and?.first == "Bravo" && and?.second == "Alpha")
    let oxford = Care.misplaced(in: "The order is: Bravo, Alpha, and Charlie.", task: task)
    #expect(oxford?.first == "Bravo" && oxford?.second == "Alpha")
}

@Test func numberedListsAreReadWithOrWithoutLineBreaks() {
    let task = "Put the names in alphabetical order"
    #expect(Care.misplaced(in: "The order is:\n1. Alpha\n2. Bravo\n3. Charlie.", task: task) == nil)
    let numbered = Care.misplaced(in: "The order is:\n1. Bravo\n2. Alpha\n3. Charlie.", task: task)
    #expect(numbered?.first == "Bravo" && numbered?.second == "Alpha")
    let inline = Care.misplaced(in: "The order is: 1. Alpha 2. Charlie 3. Bravo.", task: task)
    #expect(inline?.first == "Charlie" && inline?.second == "Bravo")
}

@Test func bracketsAndALaterSentenceAreNoPartOfTheLastItem() {
    let task = "Put the names in alphabetical order"
    #expect(Care.misplaced(in: "The order is: Alpha, Bravo, Charlie (3 items).", task: task) == nil)
    let bracketed = Care.misplaced(in: "The order is: Alpha, Charlie, Bravo (3 items).", task: task)
    #expect(bracketed?.first == "Charlie" && bracketed?.second == "Bravo")
    #expect(Care.misplaced(in: "The order is: Alpha, Bravo, Charlie. I sorted them carefully.", task: task) == nil)
    #expect(Care.misplaced(in: "The order is: Alpha, Bravo, Charlie. I checked each name, top to bottom.", task: task) == nil)
    let after = Care.misplaced(in: "The order is: Bravo, Alpha, Charlie. I sorted them carefully.", task: task)
    #expect(after?.first == "Bravo" && after?.second == "Alpha")
    #expect(Care.misplaced(in: "The list is:\nZulu went first.\nAlpha came next.\nBravo was last.", task: task) == nil)
}

@Test func reverseAlphabeticalOrderChecksTheOtherWayRound() {
    let reverse = "Put the names in reverse alphabetical order"
    #expect(Care.misplaced(in: "The order is: Zulu, Yankee, Xray.", task: reverse) == nil)
    let wrong = Care.misplaced(in: "The order is: Alpha, Bravo, Charlie.", task: reverse)
    #expect(wrong?.first == "Alpha" && wrong?.second == "Bravo")
    let za = "Sort the names Z to A"
    #expect(Care.misplaced(in: "The order is: Zulu, Yankee, Xray.", task: za) == nil)
    let az = "Sort the names A to Z"
    #expect(Care.misplaced(in: "The order is: Alpha, Bravo, Charlie.", task: az) == nil)
}

@Test func itemsWithCommasOrNumbersKeepTheirNames() {
    let task = "Put the names in alphabetical order"
    let commas = Care.misplaced(in: #"The order is: "Eggs, large", "Bread, white", "Milk, whole"."#, task: task)
    #expect(commas?.first == "Eggs, large" && commas?.second == "Bread, white")
    #expect(Care.misplaced(in: #"The order is: "Bread, white", "Eggs, large", "Milk, whole"."#, task: task) == nil)
    #expect(Care.misplaced(in: "The order is: Room 1, Room 2, Room 10.", task: task) == nil)
    let numeric = Care.misplaced(in: "The order is: Room 1, Room 10, Room 2.", task: task)
    #expect(numeric?.first == "Room 10" && numeric?.second == "Room 2")
    #expect(Care.misplaced(in: "The order is: 1,000 Apples, 2,000 Donuts, 3,000 Eggs.", task: task) == nil)
    let thousands = Care.misplaced(in: "The order is: 2,000 Donuts, 1,000 Apples, 3,000 Eggs.", task: task)
    #expect(thousands?.first == "2,000 Donuts" && thousands?.second == "1,000 Apples")
}

@Test func tooLittleOrTheWrongTaskGivesNoAlarm() {
    let task = "Put the names in alphabetical order"
    #expect(Care.misplaced(in: "The order is: Bravo, Alpha.", task: task) == nil)
    #expect(Care.misplaced(in: "The order is: Bravo, Alpha, Charlie.", task: "Sort the files by size") == nil)
    #expect(Care.misplaced(in: "The list is sorted.", task: task) == nil)
    #expect(Care.misplaced(in: "The order is: Bravo, Alpha, Charlie.", task: "Open Settings") == nil)
}

@Test func theStandInModelIsSentBackForAWrongListAndThenCorrectsIt() async throws {
    let drag = #"{"do":"drag","x":100,"y":100,"to_x":100,"to_y":180}"#
    let wrong = #"{"do":"done","say":"The list is now in alphabetical order: Alpha, Charlie, Bravo."}"#
    let right = #"{"do":"done","say":"The list is now in alphabetical order: Alpha, Bravo, Charlie."}"#
    let pc = PaperPC(), brain = Script([drag, wrong, right])
    let end = try await runPilot("Put the names in alphabetical order", pc, brain)
    #expect(end == .done("The list is now in alphabetical order: Alpha, Bravo, Charlie."))
    #expect(pc.did == ["drag"])
    #expect(brain.asked.count == 3)
    #expect(brain.asked[2].contains(#"You listed "Charlie" before "Bravo"."#))
    #expect(brain.asked[2].contains("In alphabetical order \"Bravo\" comes first."))
    #expect(brain.asked[2].contains(Care.recheckNote))
}

@Test func afterTwoWrongListsTheNextDoneIsAccepted() async throws {
    let drag = #"{"do":"drag","x":100,"y":100,"to_x":100,"to_y":180}"#
    let first = #"{"do":"done","say":"The list is now in alphabetical order: Alpha, Charlie, Bravo."}"#
    let second = #"{"do":"done","say":"The list is now in alphabetical order: Bravo, Alpha, Charlie."}"#
    let third = #"{"do":"done","say":"The list is now in alphabetical order: Charlie, Bravo, Alpha."}"#
    let pc = PaperPC(), brain = Script([drag, first, second, third])
    let end = try await runPilot("Put the names in alphabetical order", pc, brain)
    #expect(end == .done("The list is now in alphabetical order: Charlie, Bravo, Alpha."))
    #expect(pc.did == ["drag"])
    #expect(brain.asked.count == 4)
    #expect(brain.asked[2].contains(#"You listed "Charlie" before "Bravo"."#))
    #expect(brain.asked[3].contains(#"You listed "Bravo" before "Alpha"."#))
}

@Test func aRightListIsNotSentBackForItsOrder() async throws {
    let drag = #"{"do":"drag","x":100,"y":100,"to_x":100,"to_y":180}"#
    let right = #"{"do":"done","say":"The list is now in alphabetical order: Alpha, Bravo, Charlie."}"#
    let pc = PaperPC(), brain = Script([drag, right, right])
    let end = try await runPilot("Put the names in alphabetical order", pc, brain)
    #expect(end == .done("The list is now in alphabetical order: Alpha, Bravo, Charlie."))
    #expect(pc.did == ["drag"])
    #expect(brain.asked.count == 3)
    #expect(brain.asked[2].contains(Care.recheckNote) && !brain.asked[2].contains("You listed"))
}

@Test func theOrderGoesInItsOwnFieldAndTheAnswerStaysShort() async throws {
    let drag = #"{"do":"drag","x":100,"y":100,"to_x":100,"to_y":180}"#
    let wrong = #"{"do":"done","answer":"Sorted","order":"Bravo, Alpha, Charlie"}"#
    let right = #"{"do":"done","answer":"Sorted","order":"Alpha, Bravo, Charlie"}"#
    let pc = PaperPC(), brain = Script([drag, wrong, right])
    let end = try await runPilot("Put the names in alphabetical order", pc, brain)
    #expect(end == .done("Sorted"))
    #expect(pc.did == ["drag"])
    #expect(brain.asked[2].contains(Care.recheckNote))
    #expect(brain.asked[2].contains(#"You listed "Bravo" before "Alpha"."#))
    #expect(brain.asked[2].contains("\"order\""))
}

@Test func aSortingAnswerSaysOnlyWhatWasAskedAndTheOrderIsStillChecked() async throws {
    let click = #"{"do":"click","x":500,"y":200}"#
    let done = #"{"do":"done","answer":"Grey plate","order":"Grey plate, Blue vase, Yellow tray"}"#
    let task = "Sort the table by Stock with the highest at the top, and tell me the name in the top row"
    let pc = PaperPC(), brain = Script([click, done, done])
    let end = try await runPilot(task, pc, brain)
    #expect(end == .done("Grey plate"))
    #expect(brain.asked[2].contains("\"order\"") && !brain.asked[2].contains("in your done text"))
    let note = Care.recheckNote(task)
    #expect(note.contains("\"order\"") && !note.contains("done text"))
    #expect(!Care.recheckNote("Open Settings").contains("\"order\""))
}

@Test func theOrderFieldIsReadFromAStringOrAList() throws {
    let sight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [], thumb: [])
    let text = try Step.read(#"{"do":"done","answer":"Grey plate","order":"Grey plate, Blue vase, Yellow tray"}"#, sight: sight)
    #expect(text.move == .done("Grey plate") && text.order == "Grey plate, Blue vase, Yellow tray")
    let list = try Step.read(#"{"do":"done","answer":"Sorted","order":["Alpha","Bravo","Charlie"]}"#, sight: sight)
    #expect(list.order == "Alpha, Bravo, Charlie")
    #expect(try Step.read(#"{"do":"done","answer":"Sorted"}"#, sight: sight).order == nil)
}

private func runPilot(_ task: String, _ pc: PaperPC, _ brain: Script) async throws -> Ending {
    var limits = Pilot.Limits(); limits.settle = 0.05; limits.steps = 10
    return try await Pilot(pc: pc, brain: brain, limits: limits).run(task, on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
}

@Test func careNoticesAnAnswerThatSaysSomethingIsMissing() {
    for words in ["There is no contact named Blake Barker in the list.", "I could not find the file.", "The page isn't there.", "No printer named Office was shown.", "That file does not exist here.", "The Desktop folder only shows Anker Launcher and vega-note, no Vega Test folder. Let me check the Public Desktop too."] { #expect(Care.saysMissing(words), "\(words)") }
    for words in ["The box next to Blake Barker is ticked.", "Dark mode is on.", "The volume is 30 and nothing else changed.", "The file is now in Photos."] { #expect(!Care.saysMissing(words), "\(words)") }
}

@Test func careSendsAnUnsearchedNotThereBackOnce() async throws {
    let gone = #"{"do":"done","answer":"There is no Blake Barker in the list."}"#
    let brain = MissingBrain([gone])
    let ending = try await Pilot(pc: StillPC(), brain: brain).run("Tick the box next to Blake Barker", on: { _ in }, approve: { _, _ in true }, answer: { _ in "" })
    #expect(ending == .done("There is no Blake Barker in the list."))
    let asked = await brain.asked
    #expect(asked.count == 2 && asked[1].contains(Care.searchNote))
}

@Test func careKnowsThatWhatItDeletedIsGoneBecauseOfIt() async throws {
    let brain = MissingBrain([#"{"say":"Delete the folder","do":"press","keys":"delete","risk":"delete"}"#, #"{"do":"done","answer":"The folder was deleted. It is not there any more."}"#])
    _ = try await Pilot(pc: StillPC(), brain: brain).run("Delete the folder Vega Test", on: { _ in }, approve: { _, _ in true }, answer: { _ in "" })
    let asked = await brain.asked
    #expect(!asked[0].contains(Care.ownDoingNote))
    #expect(asked.count > 1 && asked[1].contains(Care.ownDoingNote))
}

private actor MissingBrain: Brain {
    private let lines: [String]
    private(set) var asked: [String] = []
    init(_ lines: [String]) { self.lines = lines }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        asked.append(text)
        return Thought(text: lines[min(asked.count, lines.count) - 1], tokens: 1)
    }
}

private struct StillPC: PC {
    func look() async throws -> CGImage {
        let c = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return c.makeImage()!
    }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {}
    func hover(_ point: CGPoint) async throws {}
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

@Test func careEndsAnEndlessSearch() async throws {
    let looks = (0..<14).map { #"{"say":"\#($0 == 1 ? "The Desktop shows no Vega Test folder. Let me look elsewhere" : "Look in place \($0)")","do":"scroll","x":300,"y":200,"direction":"down","amount":3}"# }
    let brain = MissingBrain(looks)
    _ = try? await Pilot(pc: StillPC(), brain: brain).run("Rename the folder Vega Test", on: { _ in }, approve: { _, _ in true }, answer: { _ in "" })
    let asked = await brain.asked
    #expect(!asked.prefix(5).contains { $0.contains("steps ago that what the task names") })
    #expect(asked.contains { $0.contains("steps ago that what the task names is not there") })
}

/// A small box whose tick stays under the pointer until the pointer moves away.
private actor TickPC: PC {
    private var ticked = false, pointer = CGPoint(x: 0.9, y: 0.9)
    private(set) var clicks = 0
    func look() async throws -> CGImage {
        let c = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func fill(_ x: Double, _ y: Double, _ size: Double, _ gray: Double) {
            c.setFillColor(gray: gray, alpha: 1)
            c.fill(CGRect(x: x * 1920 - size / 2, y: (1 - y) * 1080 - size / 2, width: size, height: size))
        }
        fill(0.38, 0.12, 16, 0.4)
        if ticked { fill(0.38, 0.12, 14, 1) }
        if abs(pointer.x - 0.38) < 0.01, abs(pointer.y - 0.12) < 0.02 { fill(0.38, 0.12, 16, 0.4) }
        return c.makeImage()!
    }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { ticked.toggle(); clicks += 1; pointer = point }
    func hover(_ point: CGPoint) async throws { pointer = point }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

@Test func careSeesATickThatThePointerCovers() async throws {
    let pc = TickPC()
    let brain = MissingBrain([#"{"say":"Tick the box","do":"click","x":\#(Int(0.38 * 1280)),"y":\#(Int(0.12 * 720))}"#, #"{"do":"done","answer":"The box is ticked."}"#])
    var limits = Pilot.Limits(); limits.settle = 0.3
    _ = try await Pilot(pc: pc, brain: brain, limits: limits).run("Tick the box", on: { _ in }, approve: { _, _ in true }, answer: { _ in "" })
    let asked = await brain.asked, clicks = await pc.clicks
    #expect(clicks == 1)
    #expect(asked.last?.contains("something small changed right where you clicked") == true, "\(asked.last ?? "")")
}

/// Thinks itself empty whenever it may think for long, and answers when it has to be quick.
private actor LongThinker: Brain {
    private(set) var ways: [Bool] = []
    private var quick = 0
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        ways.append(careful)
        if careful { return Thought(text: "", tokens: 2500) }
        quick += 1
        return Thought(text: quick < 3 ? "no idea" : #"{"do":"done","say":"The box is ticked."}"#, tokens: 1)
    }
}

@Test func anAnswerLostToLongThinkingIsNoStrikeAndTheRestStaysQuick() async throws {
    let brain = LongThinker()
    let end = try await Pilot(pc: StillPC(), brain: brain).run("Tick the box", on: { _ in }, approve: { _, _ in true }, answer: { _ in "" })
    #expect(end == .done("The box is ticked."))
    let ways = await brain.ways
    // Two useless answers after the empty one, each with a complaint, and still no third strike.
    #expect(ways == [false, true, false, false], "\(ways)")
}
