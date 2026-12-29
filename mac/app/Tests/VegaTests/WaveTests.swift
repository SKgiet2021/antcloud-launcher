import Foundation
import Testing
import VegaKit
@testable import Vega

// MARK: WAV and the recording buffer

private func word(_ data: Data, at offset: Int) -> UInt32 {
    let bytes = [UInt8](data[offset..<offset + 4])
    return UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
}

private func half(_ data: Data, at offset: Int) -> UInt16 {
    let bytes = [UInt8](data[offset..<offset + 2])
    return UInt16(bytes[0]) | UInt16(bytes[1]) << 8
}

@Test func aWavFileHasA44ByteHeader() {
    let pcm = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
    let file = Wave.wav(pcm)
    #expect(Wave.headerBytes == 44)
    #expect(file.count == 44 + pcm.count)
    #expect(Array(file[0..<4]) == Array("RIFF".utf8))
    #expect(word(file, at: 4) == UInt32(36 + pcm.count))
    #expect(Array(file[8..<12]) == Array("WAVE".utf8))
    #expect(Array(file[12..<16]) == Array("fmt ".utf8))
    #expect(word(file, at: 16) == 16)
    #expect(half(file, at: 20) == 1)
    #expect(half(file, at: 22) == 1)
    #expect(word(file, at: 24) == 16_000)
    #expect(word(file, at: 28) == 32_000)
    #expect(half(file, at: 32) == 2)
    #expect(half(file, at: 34) == 16)
    #expect(Array(file[36..<40]) == Array("data".utf8))
    #expect(word(file, at: 40) == UInt32(pcm.count))
    #expect(Array(file[44...]) == Array(pcm))
}

@Test func aServiceWavHeaderUsesItsOwnRate() {
    let file = Wave.wav(Data(repeating: 0, count: 480), sampleRate: 24_000)
    #expect(word(file, at: 24) == 24_000)
    #expect(word(file, at: 28) == 48_000)
    #expect(word(file, at: 40) == 480)
    #expect(file.count == 44 + 480)
}

@Test func aWaveBufferStopsAtTwoMinutes() {
    #expect(Wave.limitBytes == 120 * 16_000 * 2)
    let buffer = WaveBuffer()
    let chunk = Data(repeating: 0x2A, count: 64_000)
    var fullCalls = 0
    for _ in 0..<59 { if buffer.add(chunk) { fullCalls += 1 } }
    #expect(buffer.count == 59 * 64_000)
    #expect(fullCalls == 0)
    // The sixtieth piece fills two minutes exactly and reports it once.
    #expect(buffer.add(chunk))
    #expect(buffer.count == Wave.limitBytes)
    #expect(buffer.add(chunk) == false)
    #expect(buffer.count == Wave.limitBytes)
    let taken = buffer.take()
    #expect(taken.count == Wave.limitBytes)
    #expect(buffer.count == 0)
    #expect(buffer.add(chunk) == false)

    // A piece that runs past the limit is cut at the limit, not kept whole.
    let big = WaveBuffer()
    #expect(big.add(Data(repeating: 0x11, count: Wave.limitBytes + 500)))
    #expect(big.count == Wave.limitBytes)
    #expect(big.add(chunk) == false)

    // A closed buffer takes nothing, even from a tap still running on the audio thread.
    let closed = WaveBuffer()
    closed.close()
    #expect(closed.add(chunk) == false)
    #expect(closed.count == 0)
}

@Test func samplesFromTwoThreadsAreKeptWhole() async {
    let buffer = WaveBuffer()
    let pieces = 100, size = 1024
    await withTaskGroup(of: Void.self) { group in
        for byte in [UInt8(0x11), UInt8(0x22)] {
            group.addTask {
                let chunk = Data(repeating: byte, count: size)
                for _ in 0..<pieces { buffer.add(chunk) }
            }
        }
    }
    let bytes = [UInt8](buffer.take())
    #expect(bytes.count == 2 * pieces * size)
    var whole = true
    var at = 0
    while at + size <= bytes.count {
        let first = bytes[at]
        if first != 0x11, first != 0x22 { whole = false; break }
        for i in at..<at + size where bytes[i] != first { whole = false; break }
        if !whole { break }
        at += size
    }
    #expect(whole)
    #expect(buffer.count == 0)
}

// MARK: What Speaker reads aloud

@Test func markdownSignsAreNotReadAloud() {
    #expect(Speaker.clean("**Hello** _world_") == "Hello world")
    #expect(Speaker.clean("## Title\n- one\n- two") == "Title one two")
    #expect(Speaker.clean("Read [the guide](https://example.com/a/b) now.") == "Read the guide now.")
    #expect(Speaker.clean("Use `Swift` here.") == "Use Swift here.")
    #expect(Speaker.clean("> Quoted words") == "Quoted words")
    #expect(Speaker.clean("| a | b |\n|---|---|\n| 1 | 2 |") == "a b 1 2")
}

@Test func longWebAddressesAreNotReadAloud() {
    #expect(Speaker.clean("Open https://example.com/some/long/path?q=1 and look.") == "Open and look.")
    #expect(Speaker.clean("Visit www.example.com/somewhere/deep today.") == "Visit today.")
    #expect(Speaker.clean("Go to admin.example.com/settings/profile now.") == "Go to now.")
    // A short number with a dot is still read.
    #expect(Speaker.clean("Version 3.5 is here.") == "Version 3.5 is here.")
}

@Test func longAnswersStopAtTheEndOfASentence() {
    let short = "One short answer."
    #expect(Speaker.cut(short) == short)

    let first = String(repeating: "a", count: 250) + "."
    let second = String(repeating: "b", count: 250) + "."
    let third = String(repeating: "c", count: 250) + "."
    let cut = Speaker.cut(first + " " + second + " " + third)
    #expect(cut == first + " " + second)
    #expect(cut.count <= Speaker.limit)

    // Without a sentence end it stops at a word, not in the middle of one.
    let words = Array(repeating: "word", count: 200).joined(separator: " ")
    let clipped = Speaker.cut(words)
    #expect(clipped.count <= Speaker.limit)
    #expect(clipped.hasSuffix("word"))
}

@Test func speakableCleansAndCutsTogether() {
    #expect(Speaker.speakable("**Hi.** " + String(repeating: "y", count: 700)) == "Hi.")
}

// MARK: Speaker talking with fake voices

private actor Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func openGate() {
        opened = true
        let list = waiting
        waiting.removeAll()
        for continuation in list { continuation.resume() }
    }
}

private func aVoice() throws -> ServiceVoice {
    try #require(ServiceVoice(choice: VoiceChoice(address: "http://127.0.0.1:9", speakingModel: "speak"), key: ""))
}

@Test @MainActor func aLateAnswerOfAnOldSayIsNeverPlayed() async throws {
    let voice = try aVoice()
    let gate = Gate()
    var played: [Data] = []
    let speaker = Speaker(fetch: { _, text in
        if text == "first" {
            // Ignores cancellation and comes back only after the newer answer played.
            await gate.wait()
            return Data([1, 1])
        }
        return Data([2, 2])
    }, play: { sound in
        played.append(sound)
        return true
    })
    speaker.say("first", with: .service(voice))
    speaker.say("second", with: .service(voice))
    for _ in 0..<50 where played.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(played == [Data([2, 2])])
    await gate.openGate()
    try await Task.sleep(for: .milliseconds(50))
    #expect(played == [Data([2, 2])])
}

@Test @MainActor func stopDropsAnAnswerStillOnItsWay() async throws {
    let voice = try aVoice()
    let gate = Gate()
    var played: [Data] = []
    var trouble: [String] = []
    let speaker = Speaker(fetch: { _, _ in
        await gate.wait()
        return Data([9, 9])
    }, play: { sound in
        played.append(sound)
        return true
    })
    speaker.onTrouble = { trouble.append($0) }
    speaker.say("hello", with: .service(voice))
    speaker.stop()
    await gate.openGate()
    try await Task.sleep(for: .milliseconds(50))
    #expect(played.isEmpty)
    #expect(trouble.isEmpty)
}

@Test @MainActor func aFailedServiceAnswerSaysSoOnce() async throws {
    let voice = try aVoice()
    var trouble: [String] = []
    let speaker = Speaker(fetch: { _, _ in throw URLError(.notConnectedToInternet) }, play: { _ in true })
    speaker.onTrouble = { trouble.append($0) }
    speaker.say("hello", with: .service(voice))
    for _ in 0..<50 where trouble.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(trouble == ["I couldn't read the answer aloud."])
}

@Test @MainActor func macVoiceReadsCleanedWordsAndStopsTheOldOnes() {
    var spoken: [String] = []
    var stops = 0
    let speaker = Speaker(fetch: { _, _ in Data([0]) }, play: { _ in true }, speak: { spoken.append($0) }, stopMac: { stops += 1 })
    speaker.say("**Hello** [there](https://example.com/a/very/long/address)", with: .mac)
    #expect(stops == 1)
    #expect(spoken == ["Hello there"])
    speaker.say("Second.", with: .mac)
    #expect(stops == 2)
    #expect(spoken == ["Hello there", "Second."])
}

@Test @MainActor func offSaysNothing() {
    var spoken: [String] = []
    var played = false
    let speaker = Speaker(fetch: { _, _ in Data([1]) }, play: { _ in played = true; return true }, speak: { spoken.append($0) })
    speaker.say("Hello.", with: .off)
    #expect(spoken.isEmpty)
    #expect(!played)
}
