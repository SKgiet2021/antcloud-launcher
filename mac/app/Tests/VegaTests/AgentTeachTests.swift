import CoreGraphics
import Foundation
import Testing
@testable import Vega
@testable import VegaKit

// MARK: - Reading the call

private func brainError(_ arguments: [String: String]) -> String {
    do {
        _ = try AgentTeachCall.read(arguments)
        return ""
    } catch let PilotError.brain(why) {
        return why
    } catch {
        return "\(error)"
    }
}

@Suite struct AgentTeachCallTests {
    @Test func notesComeAsJsonTextFencesOrJsonInsideAString() throws {
        let plain = ["notes": #"[{"mark": 12, "words": " Click File "}, {"mark": 7, "words": "Open\nSave"}]"#]
        guard case .teach(let notes) = try AgentTeachCall.read(plain) else {
            Issue.record("not teach"); return
        }
        #expect(notes == [AgentNote(mark: 12, words: "Click File"), AgentNote(mark: 7, words: "Open Save")])

        let fenced = ["notes": "```json\n[{\"mark\": 2, \"words\": \"Next\"}]\n```"]
        guard case .teach(let fromFence) = try AgentTeachCall.read(fenced) else {
            Issue.record("not teach"); return
        }
        #expect(fromFence == [AgentNote(mark: 2, words: "Next")])

        let quoted = ["notes": #""[{\"mark\": 3, \"words\": \"Open menu\"}]""#]
        guard case .teach(let fromString) = try AgentTeachCall.read(quoted) else {
            Issue.record("not teach"); return
        }
        #expect(fromString == [AgentNote(mark: 3, words: "Open menu")])

        // Through the act call as the voice sends it.
        let call = try AgentTalk.read("act", ["see": "the desktop", "point": "1", "do": "teach", "notes": #"[{"mark": 4, "words": "Click Save"}]"#])
        guard case .act(let step) = call, case .teach(let throughAct) = step.act else {
            Issue.record("not teach act"); return
        }
        #expect(throughAct == [AgentNote(mark: 4, words: "Click Save")])
    }

    @Test func wordsAreTrimmedToOneLineAndClippedToSixty() throws {
        let long = String(repeating: "a", count: 80)
        let arguments = ["notes": "[{\"mark\": 1, \"words\": \"  \(long)\"}]"]
        guard case .teach(let notes) = try AgentTeachCall.read(arguments) else {
            Issue.record("not teach"); return
        }
        #expect(notes.count == 1)
        #expect(notes[0].words.count == 60)
    }

    @Test func twoNotesOnTheSameMarkAreAllowed() throws {
        let arguments = ["notes": #"[{"mark": 5, "words": "Click it"}, {"mark": 5, "words": "Click again"}]"#]
        guard case .teach(let notes) = try AgentTeachCall.read(arguments) else {
            Issue.record("not teach"); return
        }
        #expect(notes == [AgentNote(mark: 5, words: "Click it"), AgentNote(mark: 5, words: "Click again")])
    }

    @Test func badNotesSayWhatIsMissingAndShowAnExample() {
        for arguments in [
            [:],
            ["notes": "  "],
            ["notes": "not json"],
            ["notes": "{}"],
            ["notes": "[]"],
            ["notes": #"[{"mark": 1, "words": "a"},{"mark": 1, "words": "a"},{"mark": 1, "words": "a"},{"mark": 1, "words": "a"},{"mark": 1, "words": "a"},{"mark": 1, "words": "a"},{"mark": 1, "words": "a"}]"#],
            ["notes": #"["Click File"]"#],
            ["notes": #"[{"words": "Click File"}]"#],
            ["notes": #"[{"mark": 0, "words": "Click File"}]"#],
            ["notes": #"[{"mark": 1.5, "words": "Click File"}]"#],
            ["notes": #"[{"mark": true, "words": "Click File"}]"#],
            ["notes": #"[{"mark": "x", "words": "Click File"}]"#],
            ["notes": #"[{"mark": 1}]"#],
            ["notes": #"[{"mark": 1, "words": "   "}]"#],
            ["notes": #"[{"mark": 1, "words": 12}]"#],
        ] {
            let why = brainError(arguments)
            #expect(!why.isEmpty, "\(arguments)")
            #expect(why.contains("Click File"), "\(arguments) -> \(why)")
        }
    }
}

// MARK: - The answers for each OwnerDid

private let teachScreen = CGSize(width: 1280, height: 720)

private func teachMark(_ number: Int, _ kind: String = "button", _ name: String = "", x: CGFloat = 0.2, y: CGFloat = 0.4, w: CGFloat = 0.1, h: CGFloat = 0.1) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h))
}

private func teachView(_ marks: [AgentMark] = [], words: [String] = [], window: String? = nil, controls: [Control] = [], jpeg: String = "a") -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    var seen = Sight(jpeg: Data(jpeg.utf8), size: teachScreen, words: list, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class TeachPC: PC, @unchecked Sendable {
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {}
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class TeachSource: @unchecked Sendable {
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

private final class FakeTeacher: AgentTeacher, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [([PlacedNote], Double)] = []
    private let outcome: Result<OwnerDid, any Error>

    init(_ outcome: Result<OwnerDid, any Error>) { self.outcome = outcome }

    var calls: [([PlacedNote], Double)] { lock.withLock { _calls } }

    func teach(_ notes: [PlacedNote], seconds: Double) async throws -> OwnerDid {
        lock.withLock { _calls.append((notes, seconds)) }
        return try outcome.get()
    }
}

private func teachTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.open = 0.08; t.openPoll = 0.01; t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func teachHand(_ source: TeachSource, teacher: (any AgentTeacher)? = nil) -> AgentHand {
    AgentHand(pc: TeachPC(), helper: nil, on: { _ in }, approve: { _, _ in true },
              lookAt: { _, _ in source.next() },
              changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
              now: { Date(timeIntervalSinceReferenceDate: 1000) },
              timings: teachTimings(), teacher: teacher)
}

private func teachStep(_ notes: [AgentNote]) -> AgentStep { AgentStep(see: "", point: 1, act: .teach(notes)) }

@Suite struct AgentTeachHandTests {
    private func threeNotes() -> [AgentNote] {
        [AgentNote(mark: 1, words: "Click File"), AgentNote(mark: 2, words: "Click Save"), AgentNote(mark: 3, words: "Click Done")]
    }

    private func views() -> (AgentView, AgentView) {
        let marks = [teachMark(1, "button", "File", x: 0.1, y: 0.1), teachMark(2, "menu", "Save", x: 0.2, y: 0.2), teachMark(3, "button", "Done", x: 0.3, y: 0.3)]
        return (teachView(marks, jpeg: "a"), teachView(marks, words: ["Saved"], jpeg: "b"))
    }

    @Test func allNotesClickedSaysSoAndAsksForTheNextFromTheNewPicture() async throws {
        let (before, after) = views()
        let teacher = FakeTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep(threeNotes()))
        #expect(result.end == .did)
        #expect(result.say.hasPrefix("The owner clicked all 1 note. Show the next notes from the new picture."))
        #expect(result.say.contains("The other 2 notes were left out because they belong to later screens."))
        #expect(result.changed)
        let calls = teacher.calls
        #expect(calls.count == 1)
        #expect(calls.first?.1 == 45)
        let placed = try #require(calls.first?.0)
        #expect(placed.map(\.number) == [1])
        #expect(placed.map(\.words) == ["Click File"])
        #expect(placed[0].box == CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1))
    }

    @Test func someNotesClickedNamesThemAndTheMissingOnes() async throws {
        let (before, after) = views()
        let teacher = FakeTeacher(.success(.some([1])))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep(threeNotes()))
        #expect(result.end == .did)
        #expect(result.say.hasPrefix("The owner clicked all 1 note. Show the next notes from the new picture."))
        #expect(teacher.calls.count == 1)
    }

    @Test func nothingClickedAsksHerToAskIfTheOwnerNeedsHelp() async throws {
        let (before, after) = views()
        let teacher = FakeTeacher(.success(.nothing))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep(threeNotes()))
        #expect(result.end == .did)
        #expect(result.say.hasPrefix("The owner has not clicked yet. Ask in one short sentence if they need help."))
        #expect(result.say.contains("The other 2 notes were left out because they belong to later screens."))
        #expect(teacher.calls.count == 1)
    }

    @Test func aHiddenStreamAndAMissingTeacherSayTheOwnerCannotSee() async throws {
        let (before, after) = views()
        let hiddenTeacher = FakeTeacher(.success(.hidden))
        let hand = teachHand(TeachSource([before, before, after]), teacher: hiddenTeacher)
        _ = try await hand.look()
        let hidden = try await hand.perform(teachStep(threeNotes()))
        #expect(hidden.end == .cant)
        #expect(hidden.say == "The owner can't see the stream window now. Tell them in words.")
        #expect(hiddenTeacher.calls.count == 1)

        let noTeacher = teachHand(TeachSource([before, before, after]))
        _ = try await noTeacher.look()
        let none = try await noTeacher.perform(teachStep(threeNotes()))
        #expect(none.end == .cant)
        #expect(none.say == "The owner can't see the stream window now. Tell them in words.")
    }

    @Test func passwordCodeAndCardFieldsMayBePointedAt() async throws {
        let fields = [
            teachMark(1, "field", "Password", x: 0.1, y: 0.1, w: 0.3, h: 0.08),
            teachMark(2, "field", "Verification code", x: 0.1, y: 0.3, w: 0.3, h: 0.08),
            teachMark(3, "field", "Card number", x: 0.1, y: 0.5, w: 0.3, h: 0.08),
        ]
        let before = teachView(fields, window: "Login", controls: [
            Control(id: 1, kind: "edit", name: "Password", box: fields[0].box),
            Control(id: 2, kind: "edit", name: "Verification code", box: fields[1].box),
            Control(id: 3, kind: "edit", name: "Card number", box: fields[2].box),
        ], jpeg: "a")
        let after = teachView(fields, window: "Login", jpeg: "b")
        let teacher = FakeTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([
            AgentNote(mark: 1, words: "Type your password"),
            AgentNote(mark: 2, words: "Type the code"),
            AgentNote(mark: 3, words: "Type the card number"),
        ]))
        #expect(result.end == .did, "\(result.say)")
        #expect(teacher.calls.first?.0.count == 1)
        #expect(teacher.calls.first?.0.first?.words == "Type your password")
    }

    @Test func twoNotesOnTheSameMarkShowOnlyTheFirst() async throws {
        let (before, after) = views()
        let teacher = FakeTeacher(.success(.all))
        let hand = teachHand(TeachSource([before, before, after]), teacher: teacher)
        _ = try await hand.look()
        let result = try await hand.perform(teachStep([AgentNote(mark: 1, words: "Click it"), AgentNote(mark: 1, words: "Click again")]))
        #expect(result.end == .did)
        let placed = try #require(teacher.calls.first?.0)
        #expect(placed.map(\.number) == [1])
        #expect(placed.first?.words == "Click it")
    }

    @Test func cancellationAndALostStreamPassThrough() async throws {
        let (before, after) = views()
        let cancelled = FakeTeacher(.failure(CancellationError()))
        let hand = teachHand(TeachSource([before, before, after]), teacher: cancelled)
        _ = try await hand.look()
        await #expect(throws: CancellationError.self) {
            _ = try await hand.perform(teachStep(threeNotes()))
        }

        let lost = FakeTeacher(.failure(PilotError.noStream))
        let hand2 = teachHand(TeachSource([before, before, after]), teacher: lost)
        _ = try await hand2.look()
        await #expect(throws: PilotError.self) {
            _ = try await hand2.perform(teachStep(threeNotes()))
        }
    }
}

// MARK: - Placing the notes

private func placedNote(_ number: Int, _ box: CGRect, _ words: String = "Click File") -> PlacedNote {
    PlacedNote(number: number, words: words, box: box)
}

private func targetBox(_ note: PlacedNote, in size: CGSize) -> CGRect {
    CGRect(x: note.box.minX * size.width, y: note.box.minY * size.height,
           width: note.box.width * size.width, height: note.box.height * size.height)
}

private func distanceToRect(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
    let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
    let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
    return hypot(dx, dy)
}

private func checkPlaced(_ notes: [PlacedNote], size: CGSize, offThings: Bool = true, offEachOther: Bool = true) {
    let board = CGRect(origin: .zero, size: size)
    let placements = TeachNotes.place(notes: notes, in: size)
    #expect(placements.count == notes.count)
    let targets = notes.map { targetBox($0, in: size) }
    for (index, placed) in placements.enumerated() {
        #expect(board.contains(placed.card), "card \(index + 1) outside the picture: \(placed.card)")
        if offThings {
            for (other, target) in targets.enumerated() {
                #expect(TeachLayout.overlap(placed.card, target) == 0, "card \(index + 1) covers thing \(other + 1)")
            }
        }
        if offEachOther {
            for (other, second) in placements.enumerated() where other != index {
                #expect(TeachLayout.overlap(placed.card, second.card) == 0, "card \(index + 1) covers card \(other + 1)")
            }
        }
        // The arrow starts on the card and ends just outside the thing.
        let card = placed.card
        #expect(placed.arrow.from.x >= card.minX - 0.5 && placed.arrow.from.x <= card.maxX + 0.5)
        #expect(placed.arrow.from.y >= card.minY - 0.5 && placed.arrow.from.y <= card.maxY + 0.5)
        let edge = min(placed.arrow.from.x - card.minX, card.maxX - placed.arrow.from.x,
                       placed.arrow.from.y - card.minY, card.maxY - placed.arrow.from.y)
        #expect(edge >= -0.5 && edge <= 1.5, "arrow starts not on the card edge: \(edge)")
        #expect(distanceToRect(placed.arrow.to, targets[index]) <= 7, "arrow ends not just outside the box")
        #expect(!targets[index].contains(placed.arrow.to))
    }
}

@Suite struct TeachPlaceTests {
    @Test func thingsAtTheCornersGetCardsInsideAndOffThem() {
        let notes = [
            placedNote(1, CGRect(x: 0.01, y: 0.02, width: 0.05, height: 0.06), "Top left"),
            placedNote(2, CGRect(x: 0.94, y: 0.02, width: 0.05, height: 0.06), "Top right"),
            placedNote(3, CGRect(x: 0.01, y: 0.92, width: 0.05, height: 0.06), "Bottom left"),
            placedNote(4, CGRect(x: 0.94, y: 0.92, width: 0.05, height: 0.06), "Bottom right"),
        ]
        checkPlaced(notes, size: CGSize(width: 1280, height: 720))
    }

    @Test func sixCloseButtonsInARowEachGetTheirOwnCard() {
        var notes: [PlacedNote] = []
        for i in 0..<6 {
            let x = 0.25 + CGFloat(i) * 0.055
            notes.append(placedNote(i + 1, CGRect(x: x, y: 0.55, width: 0.045, height: 0.06), "Close"))
        }
        checkPlaced(notes, size: CGSize(width: 1280, height: 720))
        let placements = TeachNotes.place(notes: notes, in: CGSize(width: 1280, height: 720))
        let targets = notes.map { targetBox($0, in: CGSize(width: 1280, height: 720)) }
        // Arrows keep clear of the other things and the other cards when they can.
        for (index, placed) in placements.enumerated() {
            for (other, target) in targets.enumerated() where other != index {
                #expect(!TeachLayout.segment(placed.arrow.from, placed.arrow.to, hits: target))
            }
            for (other, second) in placements.enumerated() where other != index {
                #expect(!TeachLayout.segment(placed.arrow.from, placed.arrow.to, hits: second.card))
            }
        }
    }

    @Test func aTinyWindowKeepsTheCardsInside() {
        let notes = [
            placedNote(1, CGRect(x: 0.05, y: 0.1, width: 0.12, height: 0.1), "Click File"),
            placedNote(2, CGRect(x: 0.5, y: 0.45, width: 0.12, height: 0.1), "Open Settings"),
            placedNote(3, CGRect(x: 0.8, y: 0.8, width: 0.12, height: 0.1), "Press Done"),
        ]
        checkPlaced(notes, size: CGSize(width: 640, height: 360))
    }

    @Test func aThingAsLargeAsThePageStillGivesACardInsideIt() {
        let size = CGSize(width: 1280, height: 720)
        let notes = [placedNote(1, CGRect(x: 0, y: 0, width: 1, height: 1), "The whole page")]
        let placements = TeachNotes.place(notes: notes, in: size)
        #expect(placements.count == 1)
        let placed = placements[0]
        #expect(CGRect(origin: .zero, size: size).contains(placed.card))
        #expect(placed.card.width > 0 && placed.card.height > 0)
        #expect(placed.arrow.from.x.isFinite && placed.arrow.from.y.isFinite)
        #expect(placed.arrow.to.x.isFinite && placed.arrow.to.y.isFinite)
    }

    @Test func theRightSideIsTriedFirstWhenThereIsRoom() {
        let size = CGSize(width: 1280, height: 720)
        let notes = [placedNote(1, CGRect(x: 0.1, y: 0.4, width: 0.1, height: 0.1), "Click Save")]
        let placed = TeachNotes.place(notes: notes, in: size)[0]
        let target = targetBox(notes[0], in: size)
        #expect(placed.card.midX > target.midX)
        #expect(placed.card.minX >= target.maxX)
    }
}

// MARK: - The order of the clicks, without a window

@Suite struct TeachOrderTests {
    private let area = CGRect(x: 100, y: 50, width: 800, height: 450)
    private let notes = [
        placedNote(1, CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1), "One"),
        placedNote(2, CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1), "Two"),
        placedNote(3, CGRect(x: 0.7, y: 0.7, width: 0.1, height: 0.1), "Three"),
    ]

    private func middle(_ note: PlacedNote) -> CGPoint {
        let box = TeachOrder.screenBox(note.box, in: area)
        return CGPoint(x: box.midX, y: box.midY)
    }

    @Test func clicksInOrderCountAll() {
        var order = TeachOrder(numbers: [1, 2, 3])
        #expect(order.current == 1)
        #expect(order.click(at: middle(notes[0]), area: area, notes: notes) == 1)
        #expect(order.current == 2)
        #expect(order.result == .some([1]))
        #expect(order.click(at: middle(notes[1]), area: area, notes: notes) == 2)
        #expect(order.current == 3)
        #expect(order.click(at: middle(notes[2]), area: area, notes: notes) == 3)
        #expect(order.isDone)
        #expect(order.result == .all)
    }

    @Test func aClickOnALaterNoteSkipsTheEarlierOnes() {
        var order = TeachOrder(numbers: [1, 2, 3])
        #expect(order.click(at: middle(notes[1]), area: area, notes: notes) == 2)
        #expect(order.current == 3)
        #expect(order.clicked == [2])
        #expect(order.result == .some([2]))
        #expect(order.click(at: middle(notes[2]), area: area, notes: notes) == 3)
        #expect(order.isDone)
        #expect(order.result == .some([2, 3]))

        var jump = TeachOrder(numbers: [1, 2, 3])
        #expect(jump.click(at: middle(notes[2]), area: area, notes: notes) == 3)
        #expect(jump.isDone)
        #expect(jump.result == .some([3]))
    }

    @Test func clicksElsewhereAndOnPassedNotesAreIgnored() {
        var order = TeachOrder(numbers: [1, 2, 3])
        #expect(order.click(at: CGPoint(x: 150, y: 80), area: area, notes: notes) == nil)
        #expect(order.current == 1 && order.clicked.isEmpty && order.result == .nothing)
        #expect(order.click(on: 1) == 1)
        #expect(order.click(on: 1) == nil)
        #expect(order.current == 2)
        // Clicking the first note's box again hits nothing: it is gone, and the others are elsewhere.
        #expect(order.click(at: middle(notes[0]), area: area, notes: notes) == nil)
    }

    @Test func theMarginIsTwelvePointsOnTheMacScreen() {
        let box = TeachOrder.screenBox(notes[0].box, in: area)
        let inside = CGPoint(x: box.minX - 11, y: box.midY)
        let outside = CGPoint(x: box.minX - 13, y: box.midY)
        var first = TeachOrder(numbers: [1, 2, 3])
        #expect(first.click(at: inside, area: area, notes: notes) == 1)
        var second = TeachOrder(numbers: [1, 2, 3])
        #expect(second.click(at: outside, area: area, notes: notes) == nil)
        // Bottom and top edges have the same margin.
        var third = TeachOrder(numbers: [1, 2, 3])
        #expect(third.click(at: CGPoint(x: box.midX, y: box.maxY + 11), area: area, notes: notes) == 1)
    }

    @Test func aDoubleClickCountsAHitTwiceForTwoNotesOnTheSameMark() {
        let same = [
            placedNote(1, CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1), "Click it"),
            placedNote(2, CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1), "Click again"),
        ]
        let point = CGPoint(x: TeachOrder.screenBox(same[0].box, in: area).midX,
                            y: TeachOrder.screenBox(same[0].box, in: area).midY)
        var order = TeachOrder(numbers: [1, 2])
        #expect(order.click(at: point, area: area, notes: same) == 1)
        #expect(order.click(at: point, area: area, notes: same) == 2)
        #expect(order.isDone)
        #expect(order.result == .all)
    }

    @Test func noClicksIsNothingAndPartialClicksAreSome() {
        #expect(TeachOrder(numbers: [1, 2, 3]).result == .nothing)
        var order = TeachOrder(numbers: [1, 2, 3])
        _ = order.click(on: 1)
        #expect(order.isDone == false)
        #expect(order.result == .some([1]))
        _ = order.click(on: 2)
        #expect(order.result == .some([1, 2]))
    }
}
