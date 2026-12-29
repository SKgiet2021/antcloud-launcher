import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import VegaKit

// These run the whole Pilot, which reads the screen with Vision. They need a real screen reader.

private final class PilotStoryPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private let images: [CGImage]
    private var _did: [String] = []
    init(_ images: [CGImage]) { self.images = images }
    var did: [String] { lock.withLock { _did } }
    func look() async throws -> CGImage { lock.withLock { images[min(_did.count, images.count - 1)] } }
    private func act(_ text: String) { lock.withLock { _did.append(text) } }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { act("click") }
    func hover(_ p: CGPoint) async throws {}
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { act("drag") }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { act("scroll") }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { act("hold " + keys.text) }
}

private final class PilotStoryBrain: Brain, @unchecked Sendable {
    struct Call {
        let system: String
        let turns: [Turn]
        let effort: Effort
        let maxTokens: Int
    }

    private let lock = NSLock()
    private var lines: [String]
    private var _calls: [Call] = []
    init(_ lines: [String]) { self.lines = lines }
    var calls: [Call] { lock.withLock { _calls } }

    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        try await think(system: system, turns: [Turn(role: .user, text: text, pictures: jpeg.map { [$0] } ?? [])], effort: careful ? .normal : .quick, maxTokens: (careful ? Effort.normal : Effort.quick).maxTokens)
    }

    func think(system: String, turns: [Turn], effort: Effort, maxTokens: Int) async throws -> Thought {
        if system == Aim.rules { return Thought(text: #"{"missing": true}"#, tokens: 0) }
        return lock.withLock {
            _calls.append(Call(system: system, turns: turns, effort: effort, maxTokens: maxTokens))
            let line = lines.count > 1 ? lines.removeFirst() : lines[0]
            return Thought(text: line, tokens: 10)
        }
    }
}

private final class PilotTally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { let now = count; count += 1; return now } }
    var value: Int { lock.withLock { count } }
}

private func pilotPage(_ lines: [String]) -> CGImage {
    let w = 1280, h = 720
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let font = CTFontCreateWithName("Helvetica" as CFString, 52, nil)
    let color = CGColor(gray: 0, alpha: 1)
    for (i, line) in lines.enumerated() {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): color,
        ]
        let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes) as CFAttributedString)
        c.textPosition = CGPoint(x: 60, y: CGFloat(h - 120 - i * 90))
        CTLineDraw(ctLine, c)
    }
    return c.makeImage()!
}

private func shade(_ value: CGFloat) -> CGImage {
    let c = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: value, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
    return c.makeImage()!
}

private func pilotLimits(_ steps: Int = 8, effort: Effort = .normal) -> Pilot.Limits {
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = steps
    limits.effort = effort
    return limits
}

@Test func lookBackByStepByWordsAndItsLimitThroughThePilot() async throws {
    let pc = PilotStoryPC([
        pilotPage(["Invoice 42", "Total 99"]),
        pilotPage(["Settings", "Night light"]),
        pilotPage(["Invoice 43", "Send"]),
    ])
    let brain = PilotStoryBrain([
        #"{"say":"Open invoice","do":"click","text":1}"#,
        #"{"say":"Look back","do":"look_back","step":1}"#,
        #"{"say":"Open settings","do":"click","text":1}"#,
        #"{"say":"Look back for invoice","do":"look_back","words":"invoice"}"#,
        #"{"say":"Look back 1","do":"look_back","step":1}"#,
        #"{"say":"Look back 2","do":"look_back","step":2}"#,
        #"{"say":"Look back 4","do":"look_back","step":1}"#,
        #"{"do":"done","say":"Ready"}"#,
    ])
    let end = try await Pilot(pc: pc, brain: brain, limits: pilotLimits()).run("Find the invoice", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    // look_back is no step on the PC.
    #expect(pc.did == ["click", "click"])
    let calls = brain.calls
    // The answer after the second question, which was look_back step 1: old words, old picture, what was done there.
    let backStep = try #require(calls[2].turns.last)
    #expect(backStep.role == .user)
    #expect(backStep.text.contains("step 1") && backStep.text.contains("Invoice") && backStep.text.contains("Total") && backStep.text.contains("99"))
    #expect(backStep.text.contains("Open invoice"))
    #expect(backStep.pictures.count == 1)
    // Look back by words: best matches, newest first (only step 1 had the word invoice then).
    let backWords = try #require(calls[4].turns.last)
    #expect(backWords.text.contains("best 1 matches") && backWords.text.contains("step 1") && backWords.text.contains("Invoice"))
    #expect(backWords.pictures.count == 1)
    // Step 2 can also be looked back at (the next question carried its answer).
    let backTwo = try #require(calls[6].turns.last)
    #expect(backTwo.text.contains("step 2") && backTwo.text.contains("Settings"))
    // The fourth look_back in one step is refused with a complaint, not acted on.
    #expect(calls.contains { $0.turns.last?.text.contains("already looked back three times") == true })
}

@Test func twoJobsInOneStoryShareTheSystemTextAndKeepEarlierJobsAsBackground() async throws {
    let story = Story()
    let pc = PilotStoryPC([shade(0.2), shade(0.8)])
    let brain = PilotStoryBrain([
        #"{"do":"press","keys":"tab"}"#,
        #"{"do":"done","say":"One done"}"#,
        #"{"do":"press","keys":"escape"}"#,
        #"{"do":"done","say":"Two done"}"#,
    ])
    var limits = pilotLimits()
    limits.story = story
    let first = try await Pilot(pc: pc, brain: brain, limits: limits).run("Open the first thing", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(first == .done("One done"))
    let idAfterFirst = await story.conversationID
    let second = try await Pilot(pc: pc, brain: brain, limits: limits).run("Open the second thing", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(second == .done("Two done"))
    let calls = brain.calls
    #expect(calls.count == 4)
    // The system text is the same over all jobs; the job's wish goes in its first user message.
    #expect(calls[0].system == calls[2].system)
    #expect(calls[0].turns.first?.text.contains("New job from the owner: Open the first thing") == true)
    let jobTwoFirst = try #require(calls[2].turns.last)
    #expect(jobTwoFirst.text.contains("New job from the owner: Open the second thing"))
    #expect(!jobTwoFirst.text.contains("New job from the owner: Open the first thing"))
    // The earlier job stays in the conversation as finished background.
    #expect(calls[2].turns.count > 2)
    #expect(calls[2].turns[0].text.contains("New job from the owner: Open the first thing"))
    #expect(calls[2].turns[1].role == .assistant)
    let idAfterSecond = await story.conversationID
    #expect(idAfterSecond == idAfterFirst)
    let jobs = await story.jobs
    #expect(jobs.map(\.wish) == ["Open the first thing", "Open the second thing"])
    let archived = await story.archive.map(\.job)
    #expect(Set(archived) == [1, 2])
}

@Test func aYesFromAnEarlierStepOrJobIsNotTreatedAsNew() async throws {
    let story = Story()
    let pc = PilotStoryPC([shade(0.3)])
    let delete = #"{"say":"Delete it","do":"press","keys":"delete","risk":"delete"}"#
    let brain = PilotStoryBrain([delete, delete, #"{"do":"done","say":"One done"}"#, delete, #"{"do":"done","say":"Two done"}"#])
    let approvals = PilotTally()
    var limits = pilotLimits(10)
    limits.story = story
    let approve: Pilot.Approve = { _, _ in _ = approvals.next(); return true }
    let first = try await Pilot(pc: pc, brain: brain, limits: limits).run("Delete the first thing", on: { _ in }, approve: approve, answer: { _ in nil })
    #expect(first == .done("One done"))
    let second = try await Pilot(pc: pc, brain: brain, limits: limits).run("Delete the second thing", on: { _ in }, approve: approve, answer: { _ in nil })
    #expect(second == .done("Two done"))
    // Every risky step asks again, also the same one in the next job.
    #expect(approvals.value == 3)
    let calls = brain.calls
    #expect(calls.count == 5)
    #expect(calls[0].system.contains("A yes the owner gave in an earlier step or job never counts for a new one"))
    let jobTwoFirst = try #require(calls[3].turns.last)
    #expect(jobTwoFirst.text.contains("New job from the owner: Delete the second thing"))
    #expect(!jobTwoFirst.text.contains("the owner allowed exactly this one"))
}

@Test func deepJobAsksForAPlanFirstAndComparesEveryTenthStep() async throws {
    let pc = PilotStoryPC((0..<12).map { shade($0 % 2 == 0 ? 0 : 1) })
    // The done at step 10 is checked once more on the whole screen, so the last line repeats.
    let brain = PilotStoryBrain(Array(repeating: #"{"do":"press","keys":"tab"}"#, count: 9) + [#"{"do":"done","say":"Ready"}"#, #"{"do":"done","say":"Ready"}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: pilotLimits(10, effort: .deep)).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    let calls = brain.calls
    #expect(calls.count == 11)
    #expect(calls.allSatisfy { $0.effort == .deep && $0.maxTokens == 16000 })
    let first = try #require(calls[0].turns.last?.text)
    #expect(first.contains("For this hard job") && first.contains("\"plan\"") && first.contains("3 to 8"))
    let ninth = try #require(calls[8].turns.last?.text)
    #expect(!ninth.contains("compare what you have done with your plan"))
    let tenth = try #require(calls[9].turns.last?.text)
    #expect(tenth.contains("This is step 10") && tenth.contains("compare what you have done with your plan") && tenth.contains("\"plan\""))
}
