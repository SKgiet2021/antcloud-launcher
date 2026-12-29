import Foundation
import Testing
@testable import VegaKit

private let india = Tongue(languages: ["en-US"], region: "IN")

@Test func expectedWritingsAreNotStrange() {
    #expect(india.strange(in: "open Notepad, please 123").isEmpty)
    #expect(india.strange(in: "वॉल्यूम तीस कर दो").isEmpty)
    #expect(india.strange(in: "").isEmpty)
    #expect(india.strange(in: "… 42 ?").isEmpty)
    #expect(india.strange(in: "open the game called 별").isEmpty)
    #expect(Tongue(languages: ["ko-KR"], region: "KR").strange(in: "메모장 열어 줘").isEmpty)
    #expect(Tongue(languages: ["ja-JP"], region: "JP").strange(in: "メモ帳を開いて").isEmpty)
    #expect(Tongue(languages: ["en-US", "ru-RU"], region: "US").strange(in: "открой блокнот").isEmpty)
}

@Test func unexpectedWritingsAreNamed() {
    #expect(india.strange(in: "PC에서 작업이") == ["HANGUL"])
    #expect(india.strange(in: "открой") == ["CYRILLIC"])
    #expect(!Tongue(languages: [], region: nil).strange(in: "वॉल्यूम").isEmpty)
}

@Test @MainActor func theVoiceHearsWhichLanguagesToExpect() {
    #expect(india.hint.contains("set to English, in India"))
    #expect(Conversation.instructions(for: india, web: true).hasSuffix(india.hint))
}

@MainActor private func talk(_ line: FakeLine, _ stub: Stub) async throws -> (Conversation, Task<Void, Never>) {
    let conversation = Conversation(line: line, app: stub.app, tongue: india)
    let task = Task { await conversation.run() }
    line.push(.ready)
    try await until { conversation.state == .listening }
    return (conversation, task)
}

@Test @MainActor func noiseInAnUnexpectedLanguageStartsNothing() async throws {
    let line = FakeLine(), stub = Stub()
    let (conversation, task) = try await talk(line, stub)
    line.push(.heard("PC에서 작업이"))
    call(line, "1", "do_on_pc", ["task": "Open Windows Update"])
    try await until { line.answers.count == 1 }
    #expect(stub.starts.isEmpty)
    #expect(line.answers[0].result.hasPrefix("Not done: the words were unclear"))
    line.push(.turnDone)
    line.push(.heard("no, open Notepad"))
    call(line, "2", "do_on_pc", ["task": "Open Notepad"])
    try await until { !stub.starts.isEmpty }
    #expect(stub.starts == ["Open Notepad"])
    conversation.end()
    await task.value
}

@Test @MainActor func aCallBeforeItsWordsIsWeighedToo() async throws {
    let line = FakeLine(), stub = Stub()
    let (conversation, task) = try await talk(line, stub)
    call(line, "1", "do_on_pc", ["task": "Open Windows Update"])
    line.push(.heard("작업이"))
    try await until { line.answers.count == 1 }
    #expect(stub.starts.isEmpty)
    conversation.end()
    await task.value
}

@Test @MainActor func sayingItAgainInThatLanguageCounts() async throws {
    let line = FakeLine(), stub = Stub()
    let (conversation, task) = try await talk(line, stub)
    line.push(.heard("메모장 열어 줘"))
    call(line, "1", "do_on_pc", ["task": "Open Notepad"])
    try await until { line.answers.count == 1 }
    line.push(.turnDone)
    line.push(.heard("네, 메모장"))
    call(line, "2", "do_on_pc", ["task": "Open Notepad"])
    try await until { !stub.starts.isEmpty }
    #expect(stub.starts == ["Open Notepad"])
    conversation.end()
    await task.value
}

@Test @MainActor func aJobTheVoiceIsNotSureOfWaitsForAnAnswer() async throws {
    let line = FakeLine(), stub = Stub()
    let (conversation, task) = try await talk(line, stub)
    line.push(.heard("Khana ready hai kya? Tell them we are coming."))
    call(line, "1", "do_on_pc", ["task": "Send a message that we are coming", "sure": "no"])
    try await until { line.answers.count == 1 }
    #expect(stub.starts.isEmpty)
    line.push(.turnDone)
    line.push(.heard("open Notepad"))
    call(line, "2", "do_on_pc", ["task": "Open Notepad", "sure": "yes"])
    try await until { !stub.starts.isEmpty }
    #expect(stub.starts == ["Open Notepad"])
    conversation.end()
    await task.value
}
