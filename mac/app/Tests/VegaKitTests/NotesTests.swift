import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import VegaKit

private func folder() -> URL {
    let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("notes-\(UUID().uuidString)", isDirectory: true)
}

private func permissions(_ path: String) throws -> Int? {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue
}

// MARK: Notes

@Test func keepsAndFindsANote() throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    #expect(notes.find("Turn on night light") == nil)
    notes.keep(task: "Turn on night light", steps: ["open_setting \"nightlight\"", "click \"Turn on now\""])
    #expect(FileManager.default.fileExists(atPath: file.path))

    let found = try #require(notes.find("Turn on the night light"))
    #expect(found.contains("Turn on night light"))
    #expect(found.contains("open_setting \"nightlight\""))
    #expect(found.contains("click \"Turn on now\""))
    #expect(found.count <= 500)

    // A second Notes on the same file reads it, and forget removes it.
    let again = Notes(file: file)
    #expect(again.find("turn on night light") != nil)
    try notes.forget()
    #expect(notes.find("Turn on night light") == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func findsOnlyTasksWithTheSameMeaning() {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    notes.keep(task: "Set the sound volume to 30", steps: ["click \"Volume\""])
    // A different number is still the same task.
    #expect(notes.find("Set the sound volume to 50") != nil)
    #expect(notes.find("Change the screen resolution") == nil)
    #expect(notes.find("Bake a chocolate cake") == nil)
}

@Test func aLongerWayDoesNotReplaceAShorterOne() {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    notes.keep(task: "Turn on night light", steps: ["click \"Turn on now\"", "press enter"])
    notes.keep(task: "Turn on night light", steps: ["click \"Turn on now\"", "press enter", "wait 2"])
    #expect(notes.find("Turn on night light")?.contains("press enter") == true)
    #expect(notes.find("Turn on night light")?.contains("wait") == false)
    notes.keep(task: "Turn on night light", steps: ["click \"Turn on now\""])
    #expect(notes.find("Turn on night light")?.contains("press enter") == false)
}

@Test func keepsAtMost200NotesAndDropsTheOldestUnused() throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    func name(_ i: Int) -> String {
        let a = String(Character(UnicodeScalar(UInt8(97 + i / 26)))), b = String(Character(UnicodeScalar(UInt8(97 + i % 26))))
        return "Task word\(a)\(b)x"
    }
    for i in 0..<200 { notes.keep(task: name(i), steps: ["click \"Go\""]) }
    // Using the first note protects it: the ones unused for longest leave first.
    #expect(notes.find(name(0)) != nil)
    for i in 200..<205 { notes.keep(task: name(i), steps: ["click \"Go\""]) }
    #expect(notes.find(name(0)) != nil)
    #expect(notes.find(name(1)) == nil)
    #expect(notes.find(name(199)) != nil)
    #expect(notes.find(name(204)) != nil)
    let data = try Data(contentsOf: file)
    let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    #expect((raw?["notes"] as? [[String: Any]])?.count == 200)
}

@Test func aDamagedFileCountsAsEmpty() throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    let manager = FileManager.default
    try manager.createDirectory(at: place, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: place) }
    try Data("{not json".utf8).write(to: file)
    let notes = Notes(file: file)
    #expect(notes.find("Turn on night light") == nil)
    // It can be written again after the damage.
    notes.keep(task: "Turn on night light", steps: ["click \"Turn on now\""])
    #expect(Notes(file: file).find("Turn on night light") != nil)
    try Data("[]".utf8).write(to: file)
    #expect(Notes(file: file).find("Turn on night light") == nil)
}

@Test func fileAndFolderBelongOnlyToTheOwner() throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    notes.keep(task: "Turn on night light", steps: ["click \"Turn on now\""])
    let fileMode = try permissions(file.path), folderMode = try permissions(place.path)
    #expect(fileMode == 0o600)
    #expect(folderMode == 0o700)
}

@Test func secretsByNameArePrivate() {
    #expect(Notes.privateWords("Enter the PIN"))
    #expect(Notes.privateWords("my password"))
    #expect(Notes.privateWords("card number"))
    #expect(Notes.privateWords("a login code"))
    #expect(Notes.privateWords("anna@example.com"))
    #expect(Notes.privateWords("Enter OTP 4821"))
    #expect(Notes.privateWords("Enter the TOTP"))
    #expect(Notes.privateWords("2FA 4821"))
    #expect(Notes.privateWords("MFA 4821"))
    #expect(Notes.privateWords("one-time 4821"))
    #expect(Notes.privateWords("CVV 123"))
    #expect(Notes.privateWords("CVC 123"))
    #expect(Notes.privateWords("passcode 4821"))
    #expect(!Notes.privateWords("Turn on night light"))
    #expect(!Notes.privateWords("spin the wheel"))
    #expect(!Notes.privateWords("open VS Code"))
    #expect(!Notes.privateWords("Pin the folder"))
    #expect(!Notes.privateWords("graphics card"))
    #expect(!Notes.privateWords("open Explorer, then pin the folder"))
    #expect(Notes.privateWords("My PIN"))
    #expect(Notes.privateWords("open VS Code and type the code"))
}

@Test func notesTellOppositesAndNegationApart() throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    notes.keep(task: "Turn on night light", steps: ["click \"Turn on now\""])
    #expect(notes.find("Turn off night light") == nil)
    #expect(notes.find("Do not turn on night light") == nil)
    #expect(notes.find("Never turn on night light") == nil)
    #expect(notes.find("Turn on night light without delay") == nil)
    #expect(notes.find("Don’t turn on night light") == nil)
    #expect(notes.find("Turn on night light") != nil)
    notes.keep(task: "Turn off night light", steps: ["click \"Turn off\""])
    #expect(notes.find("Turn on night light")?.contains("Turn on now") == true)
    #expect(notes.find("Turn off night light")?.contains("Turn off") == true)
    notes.keep(task: "Open the mail and close the browser", steps: ["click \"Mail\""])
    #expect(notes.find("Open the mail and close the browser")?.contains("Mail") == true)

    let pairs = [("Open the folder", "Close the folder"), ("Install Steam", "Uninstall Steam"),
                 ("Start the music", "Stop the music"), ("Mute the sound", "Unmute the sound"),
                 ("Show hidden files", "Hide hidden files"), ("Connect to Wi-Fi", "Disconnect from Wi-Fi"),
                 ("Add a printer", "Remove a printer"), ("Lock the PC", "Unlock the PC"),
                 ("Make the text bigger", "Make the text smaller"), ("Make the sound louder", "Make the sound quieter")]
    for (left, right) in pairs {
        let one = folder()
        defer { try? FileManager.default.removeItem(at: one) }
        let store = Notes(file: one.appendingPathComponent("notes.json"))
        store.keep(task: left, steps: ["click \"Go\""])
        #expect(store.find(right) == nil, "\(left) vs \(right)")
    }

    // Notes saved before today still load and follow the same rule.
    let oldPlace = folder(), oldFile = oldPlace.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: oldPlace) }
    try FileManager.default.createDirectory(at: oldPlace, withIntermediateDirectories: true)
    let json = #"{"notes":[{"task":"Turn on night light","steps":["click \"Turn on now\""],"used":1}]}"#
    try Data(json.utf8).write(to: oldFile)
    let old = Notes(file: oldFile)
    #expect(old.find("Turn on night light") != nil)
    #expect(old.find("Turn off night light") == nil)
}

@Test func forgetAndKeepDoNotBringForgottenNotesBack() throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    let templatePlace = folder(), template = templatePlace.appendingPathComponent("notes.json")
    defer {
        try? FileManager.default.removeItem(at: place)
        try? FileManager.default.removeItem(at: templatePlace)
    }
    let filler = Notes(file: template)
    for i in 0..<80 {
        let task = "Task word\(i)x " + String(repeating: "a", count: 400)
        filler.keep(task: task, steps: (1...8).map { "click \"Step \(i)-\($0)\" " + String(repeating: "b", count: 80) })
    }
    let manager = FileManager.default
    try manager.createDirectory(at: place, withIntermediateDirectories: true)
    for round in 0..<60 {
        try? manager.removeItem(at: file)
        try manager.copyItem(at: template, to: file)
        let notes = Notes(file: file)
        let target = "Turn on lamp round\(round)x"
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            notes.keep(task: target, steps: ["click \"On\""])
            group.leave()
        }
        if round % 3 == 1 { usleep(20) }
        group.enter()
        DispatchQueue.global().async {
            _ = try? notes.forget()
            group.leave()
        }
        group.wait()
        let inMemory = notes.find(target) != nil
        let onDisk = Notes(file: file).find(target) != nil
        #expect(inMemory == onDisk, "round \(round)")
        if inMemory != onDisk { break }
    }
}

@Test func stepLinesHaveNoTypedTextOrCoordinates() {
    let insert = Step(say: "Open it", move: .click(CGPoint(x: 0.5, y: 0.5), .left, count: 1, on: "Insert"), risk: nil, note: nil)
    #expect(Notes.line(for: insert) == "click \"Insert\"")
    let blank = Step(say: "Click the switch on the right", move: .click(CGPoint(x: 0.25, y: 0.25), .left, count: 1, on: ""), risk: nil, note: nil)
    #expect(Notes.line(for: blank) == "click \"Click the switch on the right\"")
    let long = Step(say: String(repeating: "word ", count: 30), move: .click(CGPoint(x: 0, y: 0), .left, count: 1, on: ""), risk: nil, note: nil)
    #expect(Notes.line(for: long).count <= 60 + 8)
    let typing = Step(say: "", move: .type("hunter2", enter: true), risk: nil, note: nil)
    #expect(Notes.line(for: typing) == "type the text and press enter")
    let drag = Step(say: "Drag report.pdf to Archive", move: .drag(CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.9), hold: 0), risk: nil, note: nil)
    #expect(Notes.line(for: drag) == "drag \"report.pdf\" to \"Archive\"")
    let setting = Step(say: "", move: .command(Command(act: "open_setting", page: "nightlight")), risk: nil, note: nil)
    #expect(Notes.line(for: setting) == "open_setting \"nightlight\"")
    let keys = Step(say: "", move: .press(KeyPress("ctrl+s")!), risk: nil, note: nil)
    #expect(Notes.line(for: keys) == "press ctrl+s")
    // A hover and a repeat: the repeated step is written once.
    let hover = Step(say: "", move: .hover(CGPoint(x: 0.2, y: 0.2), on: "Shape"), risk: nil, note: nil)
    #expect(Notes.lines(for: [insert, insert, hover]) == ["click \"Insert\"", "hover \"Shape\""])
}

@Test func aNoteOfAJobWithPressStepsGivesNoPressLines() throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let actions: [AgentDo] = [
        .press(KeyPress("ctrl+s")!, times: 1),
        .click(mark: 3, double: false, right: false),
        .press(KeyPress("enter")!, times: 1),
        .type("hi", mark: nil, enter: true),
    ]
    #expect(Notes.lines(for: actions, marks: [3: "Save"]) == ["click \"Save\"", "press enter", "type the text and press enter"])
    #expect(Notes.lines(for: [.press(KeyPress("ctrl+s")!, times: 1)]) == [])
    #expect(Notes.lines(for: [.press(KeyPress("space")!, times: 2)]) == [])

    // Older stored notes are cleaned when read back into a hint.
    let notes = Notes(file: file)
    notes.keep(task: "Turn on night light", steps: ["press ctrl+s", "click \"Turn on now\"", "press enter"])
    let found = try #require(notes.find("Turn on night light"))
    #expect(!found.contains("press ctrl+s"))
    #expect(found.contains("click \"Turn on now\""))
    #expect(found.contains("press enter"))
    notes.keep(task: "Open calculator", steps: ["press ctrl+s"])
    #expect(notes.find("Open calculator") == nil)
}

// MARK: Pilot with notes

private let doneLine = #"{"do":"done","say":"Ready"}"#
private let savePress = #"{"say":"Save","do":"press","keys":"ctrl+s"}"#
private let spacePress = #"{"say":"Press space","do":"press","keys":"space"}"#

private final class TestBrain: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private var _systems: [String] = []
    private var _asked: [String] = []

    init(_ lines: [String]) { self.lines = lines }
    var systems: [String] { lock.withLock { _systems } }
    var asked: [String] { lock.withLock { _asked } }

    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        // The aim helper asks a different question; it gets no target here.
        if system == Aim.rules { return Thought(text: #"{"missing": true}"#, tokens: 0) }
        return lock.withLock {
            _systems.append(system)
            _asked.append(text)
            return Thought(text: lines.count > 1 ? lines.removeFirst() : lines[0], tokens: 1)
        }
    }
}

/// Every action leads to the next page, so a step changes the screen.
private final class TestPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private let images: [CGImage]
    private var _did: [String] = []

    init(_ images: [CGImage]) { self.images = images }
    var did: [String] { lock.withLock { _did } }
    func look() async throws -> CGImage { lock.withLock { images[min(_did.count, images.count - 1)] } }
    private func act(_ text: String) { lock.withLock { _did.append(text) } }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { act("click") }
    func hover(_ p: CGPoint) async throws { act("hover") }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { act("drag") }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { act("scroll") }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { act("hold " + keys.text) }
}

private func page(_ lines: [String]) -> CGImage {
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

private func pages() -> [CGImage] {
    [page(["Night light", "Settings"]), page(["Night light", "On"]), page(["On", "Done"]), page(["On", "Done", "End"]), page(["On", "Done", "End", "Last"])]
}

private func run(_ task: String, lines: [String], notes: Notes? = nil, images: [CGImage]? = nil) async throws -> Ending {
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = 8
    limits.notes = notes
    let brain = TestBrain(lines + [doneLine])
    return try await Pilot(pc: TestPC(images ?? pages()), brain: brain, limits: limits)
        .run(task, on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
}

@Test func pilotShowsTheNoteNextTimeAndOnlyWithNotes() async throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = 8
    limits.notes = notes
    let task = "Turn on night light"
    let click = #"{"say":"Click the switch here","do":"click","x":1200,"y":680}"#
    let lines = [click, savePress, spacePress, doneLine]

    let first = TestBrain(lines)
    let end = try await Pilot(pc: TestPC(pages()), brain: first, limits: limits)
        .run(task, on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(first.asked.allSatisfy { !$0.contains("You did a similar task before") })
    #expect(notes.find(task) != nil)

    // The next time the hint is in the rules the model gets.
    let second = TestBrain(lines)
    let again = try await Pilot(pc: TestPC(pages()), brain: second, limits: limits)
        .run(task, on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(again == .done("Ready"))
    #expect(second.asked.first?.contains("You did a similar task before and it worked like this") == true)
    #expect(second.asked.first?.contains("Click the switch here") == true)
    #expect(second.asked.first?.contains("press ctrl+s") == false)
    #expect(second.asked.first?.contains("press space") == false)

    // Without notes nothing is shown.
    let plain = TestBrain(lines)
    var bare = Pilot.Limits()
    bare.settle = 0
    bare.steps = 8
    let third = try await Pilot(pc: TestPC(pages()), brain: plain, limits: bare)
        .run(task, on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(third == .done("Ready"))
    #expect(plain.asked.allSatisfy { !$0.contains("You did a similar task before") })
}

@Test func pilotKeepsNoTypedTextAndNoCoordinates() async throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    let click = #"{"say":"Click the switch here","do":"click","x":1200,"y":680}"#
    let typing = #"{"say":"Type the secret","do":"type","words":"hunter2 open sesame","enter":false}"#
    let end = try await run("Turn on night light", lines: [click, typing], notes: notes)
    #expect(end == .done("Ready"))
    let text = try String(contentsOf: file, encoding: .utf8)
    #expect(text.contains("type the text"))
    #expect(text.contains("Click the switch here"))
    #expect(!text.contains("hunter2"))
    #expect(!text.contains("sesame"))
    #expect(!text.contains("1200"))
    #expect(!text.contains("680"))
}

@Test func pilotKeepsNoPrivateWords() async throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    let first = try await run("Send a note to anna@example.com", lines: [savePress, spacePress], notes: notes)
    #expect(first == .done("Ready"))
    // The task has an address, so nothing is kept.
    #expect(notes.find("Send a note to anna@example.com") == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))

    let passwordClick = #"{"say":"Click it","do":"click","text":"Password"}"#
    let images = [page(["Password", "Night light"]), page(["Night light", "On"]), page(["On", "Done"]), page(["On", "Done", "End"])]
    let second = try await run("Turn on night light", lines: [passwordClick, spacePress], notes: notes, images: images)
    #expect(second == .done("Ready"))
    // A step line names a password, so nothing is kept.
    #expect(notes.find("Turn on night light") == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func pilotKeepsOnlyCleanRuns() async throws {
    let place = folder(), file = place.appendingPathComponent("notes.json")
    defer { try? FileManager.default.removeItem(at: place) }
    let notes = Notes(file: file)
    // Two steps where the first changed nothing: the screen stayed the same.
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = 8
    limits.notes = notes
    let still = [page(["Night light", "Settings"])]
    let end = try await Pilot(pc: TestPC(still), brain: TestBrain([spacePress, spacePress, doneLine]), limits: limits)
        .run("Turn on night light", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    // Both presses changed nothing, so the note has no steps to keep.
    #expect(notes.find("Turn on night light") == nil)
}
