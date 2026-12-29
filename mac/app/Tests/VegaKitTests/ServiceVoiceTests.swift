import Foundation
import Testing
@testable import VegaKit

/// The voice suite has its own script, so it never mixes answers with the brain suite.
final class VoiceStub: ServiceStub, @unchecked Sendable {
    override class var storeName: String { "voice" }
}

private func makeVoice(_ choice: VoiceChoice, key: String = testKey, pauses: Pauses? = nil) -> ServiceVoice {
    ServiceVoice(choice: choice, key: key, pause: pauses?.pause ?? noPause, protocols: [VoiceStub.self])!
}

private let hearingChoice = VoiceChoice(address: "https://api.openai.com/v1", hearingModel: "whisper-1")

private let speakingChoice = VoiceChoice(
    address: "https://api.openai.com/v1", speakingModel: "gpt-4o-mini-tts", speaker: "nova"
)

private func pcm(_ seconds: Double) -> Data {
    Data(repeating: 0, count: Int(Double(ServiceVoice.sampleRate) * 2 * seconds))
}

private let googleAddress = "https://generativelanguage.googleapis.com/v1beta/openai"
private let googleHearing = VoiceChoice(address: googleAddress, hearingModel: "gemini-2.5-flash")
private let googleSpeaking = VoiceChoice(address: googleAddress, speakingModel: "gemini-2.5-flash-preview-tts")
private let openRouterAddress = "https://openrouter.ai/api/v1"

private func little16(_ value: UInt16) -> Data {
    var v = value.littleEndian
    return withUnsafeBytes(of: &v) { Data($0) }
}

private func little32(_ value: UInt32) -> Data {
    var v = value.littleEndian
    return withUnsafeBytes(of: &v) { Data($0) }
}

private func pcm16(_ values: [Int16]) -> Data {
    var data = Data(capacity: values.count * 2)
    for value in values {
        var sample = value.littleEndian
        withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
    }
    return data
}

private func int16s(_ data: Data) -> [Int16] {
    let bytes = [UInt8](data)
    guard bytes.count >= 2 else { return [] }
    return stride(from: 0, to: bytes.count - 1, by: 2).map { index in
        Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)
    }
}

private func wavChunk(_ tag: String, _ payload: Data) -> Data {
    var data = Data(tag.utf8)
    data.append(little32(UInt32(payload.count)))
    data.append(payload)
    if payload.count % 2 == 1 { data.append(0) }
    return data
}

/// Builds a WAV file with as many extra chunks, before the format, before the sound or after it, as a test needs.
private func makeWAV(samples: Data, rate: UInt32 = 24_000, channels: UInt16 = 1, bits: UInt16 = 16, format: UInt16 = 1,
                     beforeFormat: [(String, Data)] = [], beforeData: [(String, Data)] = [], afterData: [(String, Data)] = []) -> Data {
    let block = UInt32(channels) * UInt32(max(bits / 8, 1))
    var fmt = Data()
    fmt.append(little16(format))
    fmt.append(little16(channels))
    fmt.append(little32(rate))
    fmt.append(little32(rate * block))
    fmt.append(little16(UInt16(clamping: block)))
    fmt.append(little16(bits))
    var body = Data("WAVE".utf8)
    for (tag, payload) in beforeFormat { body.append(wavChunk(tag, payload)) }
    body.append(wavChunk("fmt ", fmt))
    for (tag, payload) in beforeData { body.append(wavChunk(tag, payload)) }
    body.append(wavChunk("data", samples))
    for (tag, payload) in afterData { body.append(wavChunk(tag, payload)) }
    var file = Data("RIFF".utf8)
    file.append(little32(UInt32(body.count)))
    file.append(body)
    return file
}

/// 48 kHz stereo sound whose two channels average to one value, so the plain conversion is easy to check.
private func stereo48k(frames: Int = 480, left: Int16 = 1000, right: Int16 = 3000) -> Data {
    var samples = Data()
    for _ in 0..<frames {
        samples.append(little16(UInt16(bitPattern: left)))
        samples.append(little16(UInt16(bitPattern: right)))
    }
    return samples
}

private func googleAudio(_ audio: Data, mime: String) -> Data {
    jsonData(["candidates": [["content": ["parts": [["inlineData": ["mimeType": mime, "data": audio.base64EncodedString()]]]]]]])
}

private func googleText(_ text: String) -> Data {
    jsonData(["candidates": [["content": ["parts": [["text": text]]]]]])
}

@Suite(.serialized) struct ServiceVoiceTests {
    // MARK: Address, key and models

    @Test func voiceNeedsAnAllowedAddressAKeyAndItsModels() {
        #expect(ServiceVoice(choice: hearingChoice, key: "") == nil)
        #expect(ServiceVoice(choice: hearingChoice, key: testKey) != nil)
        #expect(ServiceVoice(choice: speakingChoice, key: testKey) != nil)
        // A model on this Mac may have no key.
        let local = VoiceChoice(address: "http://127.0.0.1:1234/v1", hearingModel: "whisper")
        #expect(ServiceVoice(choice: local, key: "") != nil)
        // Plain http is only for this Mac.
        let httpFar = VoiceChoice(address: "http://api.openai.com/v1", hearingModel: "whisper")
        #expect(ServiceVoice(choice: httpFar, key: testKey) == nil)
        let wrongScheme = VoiceChoice(address: "ftp://example.com", hearingModel: "whisper")
        #expect(ServiceVoice(choice: wrongScheme, key: testKey) == nil)
        // With no model name the service can neither hear nor speak.
        let noHearingModel = VoiceChoice(address: "https://api.openai.com/v1", hearingModel: " ")
        #expect(ServiceVoice(choice: noHearingModel, key: testKey) == nil)
        let noSpeakingModel = VoiceChoice(address: "https://api.openai.com/v1", speakingModel: "")
        #expect(ServiceVoice(choice: noSpeakingModel, key: testKey) == nil)
        // One model is enough: a service with only hearing or only speaking is fine.
        let hearsOnly = VoiceChoice(address: "https://api.openai.com/v1", hearingModel: "whisper-1")
        let speaksOnly = VoiceChoice(address: "https://api.openai.com/v1", speakingModel: "tts-1")
        #expect(ServiceVoice(choice: hearsOnly, key: testKey)?.canHear == true)
        #expect(ServiceVoice(choice: hearsOnly, key: testKey)?.canSpeak == false)
        #expect(ServiceVoice(choice: speaksOnly, key: testKey)?.canSpeak == true)
        #expect(ServiceVoice(choice: speaksOnly, key: testKey)?.canHear == false)
    }

    // MARK: Sound format

    @Test func wavHeaderIs16kMono16BitPCM() {
        let sound = Data((0..<160).map { UInt8(truncatingIfNeeded: $0) })
        let wav = ServiceVoice.wav(sound)
        let bytes = [UInt8](wav)
        func u16(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        func tag(_ at: Int) -> String { String(decoding: bytes[at..<at + 4], as: UTF8.self) }

        #expect(wav.count == 44 + sound.count)
        #expect(tag(0) == "RIFF")
        #expect(u32(4) == UInt32(36 + sound.count))
        #expect(tag(8) == "WAVE")
        #expect(tag(12) == "fmt ")
        #expect(u32(16) == 16)
        #expect(u16(20) == 1)       // PCM
        #expect(u16(22) == 1)       // one channel
        #expect(u32(24) == 16000)   // samples a second
        #expect(u32(28) == 32000)   // bytes a second
        #expect(u16(32) == 2)       // bytes a sample
        #expect(u16(34) == 16)      // bits a sample
        #expect(tag(36) == "data")
        #expect(u32(40) == UInt32(sound.count))
        #expect(Array(bytes[44...]) == [UInt8](sound))
    }

    @Test func oneSecondToneIsAQuietSecondOfSound() {
        let tone = ServiceVoice.tone(seconds: 1)
        #expect(tone.count == 32000)
        let samples = stride(from: 0, to: tone.count, by: 2).map { index -> Int16 in
            Int16(bitPattern: UInt16(tone[tone.startIndex + index]) | UInt16(tone[tone.startIndex + index + 1]) << 8)
        }
        let loudest = samples.map { abs(Int($0)) }.max() ?? 0
        #expect(loudest > 1000)
        #expect(loudest <= 2001)
    }

    // MARK: Hearing

    @Test func textSendsMultipartWavAndReturnsTrimmedWords() async throws {
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": "  hello there \n"]))])
        let voice = makeVoice(hearingChoice)
        let sound = pcm(0.5)
        let words = try await voice.text(of: sound, language: "en")
        #expect(words == "hello there")

        let record = try #require(VoiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")
        #expect(record.header("Authorization") == "Bearer " + testKey)
        let type = try #require(record.header("Content-Type"))
        #expect(type.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(type.dropFirst("multipart/form-data; boundary=".count))
        #expect(record.body.contains(Data("--\(boundary)\r\n".utf8)))
        #expect(record.body.contains(Data("name=\"file\"; filename=\"sound.wav\"".utf8)))
        #expect(record.body.contains(Data("Content-Type: audio/wav".utf8)))
        #expect(record.body.contains(ServiceVoice.wav(sound)))
        #expect(record.body.contains(Data("name=\"model\"\r\n\r\nwhisper-1\r\n".utf8)))
        #expect(record.body.contains(Data("name=\"language\"\r\n\r\nen\r\n".utf8)))
        #expect(record.body.contains(Data("name=\"response_format\"\r\n\r\njson\r\n".utf8)))
        let ending = Data("--\(boundary)--\r\n".utf8)
        #expect(record.body.suffix(ending.count) == ending)
    }

    @Test func shortSoundIsNeverSentAndLanguageIsOptional() async throws {
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": "yes"]))])
        let voice = makeVoice(hearingChoice)
        // A little less than 0.3 s: nothing to ask.
        let short = Data(repeating: 0, count: ServiceVoice.leastBytes - 1)
        #expect(try await voice.text(of: short, language: nil) == "")
        #expect(VoiceStub.records.isEmpty)

        // Exactly 0.3 s is sent, and no language field when none was asked for.
        let words = try await voice.text(of: pcm(0.3), language: nil)
        #expect(words == "yes")
        let record = try #require(VoiceStub.records.first)
        #expect(!record.body.contains(Data("name=\"language\"".utf8)))
        #expect(record.body.contains(Data("name=\"response_format\"\r\n\r\njson\r\n".utf8)))

        // An empty language is the same as none.
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": ""]))])
        _ = try await voice.text(of: pcm(0.3), language: "  ")
        let second = try #require(VoiceStub.records.first)
        #expect(!second.body.contains(Data("name=\"language\"".utf8)))
    }

    @Test func localVoiceSendsNoAuthHeader() async throws {
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": "hi"]))])
        let choice = VoiceChoice(address: "http://localhost:1234/v1", hearingModel: "whisper")
        let voice = makeVoice(choice, key: "")
        #expect(try await voice.text(of: pcm(0.5), language: nil) == "hi")
        let record = try #require(VoiceStub.records.first)
        #expect(record.url?.host() == "localhost")
        #expect(record.header("Authorization") == nil)
    }

    @Test func hearingErrorsUseThePlainSentences() async throws {
        let voice = makeVoice(hearingChoice)
        let cases: [(Int, String)] = [
            (401, "OpenAI doesn't accept the saved key."),
            (403, "OpenAI doesn't accept the saved key."),
            (402, "Your OpenAI plan has no credit left."),
            (404, "OpenAI has no model with that name."),
        ]
        for (status, expected) in cases {
            VoiceStub.queue([.response(status: status)])
            let why = await failureReason { try await voice.text(of: pcm(0.5), language: nil) }
            #expect(why == expected)
        }

        VoiceStub.queue([.response(status: 200, body: textData("nope"))])
        var why = await failureReason { try await voice.text(of: pcm(0.5), language: nil) }
        #expect(why == "OpenAI sent an answer I can't read.")

        VoiceStub.queue([.response(status: 400, body: jsonData(["error": ["message": "bad form \(testKey)"]]))])
        why = await failureReason { try await voice.text(of: pcm(0.5), language: nil) }
        #expect(why == "OpenAI refused the request (400): bad form ***.")
        #expect(why?.contains(testKey) == false)
    }

    @Test func voiceRetriesABusyServiceWithInjectedDelays() async throws {
        let pauses = Pauses()
        VoiceStub.queue([.response(status: 429), .response(status: 500), .response(status: 200, body: jsonData(["text": "ok"]))])
        let voice = makeVoice(hearingChoice, pauses: pauses)
        let words = try await voice.text(of: pcm(0.5), language: nil)
        #expect(words == "ok")
        #expect(VoiceStub.records.count == 3)
        #expect(pauses.values == [2, 4])
    }

    @Test func voiceNeverFollowsARedirect() async throws {
        let server = TinyHTTPServer()
        server.reply(status: 302, headers: ["Location": "/stolen"])
        let port = try await server.start()
        defer { server.stop() }
        let choice = VoiceChoice(address: "http://127.0.0.1:\(port)/v1", hearingModel: "whisper-1")
        let voice = ServiceVoice(choice: choice, key: testKey, pause: noPause)!
        let why = await failureReason { try await voice.text(of: pcm(0.5), language: nil) }
        #expect(why == "the model on this Mac refused the request (302).")
        #expect(server.paths == ["/v1/audio/transcriptions"])
        let first = try #require(server.requests.first)
        #expect(first.contains("Authorization: Bearer \(testKey)"))
        #expect(!first.contains("stolen"))
    }

    // MARK: Speaking

    @Test func soundSendsTextCutsItAtFourThousandAndReturnsPcm() async throws {
        let sound = Data([0, 1, 2, 3, 4])
        VoiceStub.queue([.response(status: 200, body: sound)])
        let voice = makeVoice(speakingChoice)
        let longWords = String(repeating: "a", count: 4500)
        let got = try await voice.sound(of: longWords)
        #expect(got == sound)

        let record = try #require(VoiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://api.openai.com/v1/audio/speech")
        #expect(record.header("Authorization") == "Bearer " + testKey)
        #expect(record.header("Content-Type") == "application/json")
        let body = try #require(record.json)
        #expect(body["model"] as? String == "gpt-4o-mini-tts")
        #expect(body["voice"] as? String == "nova")
        #expect(body["response_format"] as? String == "pcm")
        #expect(body["input"] as? String == String(repeating: "a", count: 4000))
    }

    @Test func emptySoundBackIsAnUnreadableAnswer() async throws {
        VoiceStub.queue([.response(status: 200, body: Data())])
        let voice = makeVoice(speakingChoice)
        let why = await failureReason { try await voice.sound(of: "Hello") }
        #expect(why == "OpenAI sent an answer I can't read.")
    }

    @Test func speakerDefaultsWhenLeftEmpty() async throws {
        VoiceStub.queue([.response(status: 200, body: Data([1]))])
        var choice = speakingChoice
        choice.speaker = " "
        let voice = makeVoice(choice)
        _ = try await voice.sound(of: "Hi")
        let body = try #require(VoiceStub.records.first?.json)
        #expect(body["voice"] as? String == "alloy")

        // A service on this Mac also gets alloy when no voice was chosen.
        VoiceStub.queue([.response(status: 200, body: Data([1]))])
        let local = VoiceChoice(address: "http://127.0.0.1:1234/v1", speakingModel: "local-tts", speaker: " ")
        _ = try await makeVoice(local, key: "").sound(of: "Hi")
        let localBody = try #require(VoiceStub.records.first?.json)
        #expect(localBody["voice"] as? String == "alloy")
    }

    @Test func otherServicesGetNoVoiceUnlessChosenAndSayWhenOneIsNeeded() async throws {
        let groq = VoiceChoice(address: "https://api.groq.com/openai/v1", speakingModel: "canopylabs/orpheus-v1-english")
        VoiceStub.queue([.response(status: 200, body: Data([1]))])
        _ = try await makeVoice(groq).sound(of: "Hi")
        let body = try #require(VoiceStub.records.first?.json)
        #expect(body["voice"] == nil)

        voiceRefusals: for status in [400, 422] {
            VoiceStub.queue([.response(status: status, body: jsonData(["error": ["message": "voice is required"]]))])
            let why = await failureReason { try await makeVoice(groq).sound(of: "Hi") }
            #expect(why == "Groq refused the request (\(status)): voice is required. A voice name may be needed.")
            #expect(VoiceStub.records.count == 1)
        }

        // A voice the person chose is sent and needs no hint.
        VoiceStub.queue([.response(status: 200, body: Data([1]))])
        var picked = groq
        picked.speaker = "troy"
        _ = try await makeVoice(picked).sound(of: "Hi")
        let pickedBody = try #require(VoiceStub.records.first?.json)
        #expect(pickedBody["voice"] as? String == "troy")
    }

    @Test func googleVoiceNeedsItsUsualPort() async throws {
        let otherPort = VoiceChoice(address: "https://generativelanguage.googleapis.com:8443/v1beta/openai",
                                    speakingModel: "gemini-2.5-flash-preview-tts", speaker: "")
        let raw = Data([1, 2, 3, 4])
        VoiceStub.queue([.response(status: 200, body: raw)])
        #expect(try await makeVoice(otherPort).sound(of: "Hi") == raw)
        let record = try #require(VoiceStub.records.first)
        #expect(record.url?.absoluteString == "https://generativelanguage.googleapis.com:8443/v1beta/openai/audio/speech")
        #expect(record.json?["voice"] == nil)

        let usualPort = VoiceChoice(address: "https://generativelanguage.googleapis.com:443/v1beta/openai",
                                    speakingModel: "gemini-2.5-flash-preview-tts")
        VoiceStub.queue([.response(status: 200, body: googleAudio(pcm16([9]), mime: "audio/L16;codec=pcm;rate=24000"))])
        #expect(try await makeVoice(usualPort).sound(of: "Hi") == pcm16([9]))
        let native = try #require(VoiceStub.records.first)
        #expect(native.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-preview-tts:generateContent")
    }

    @Test func googleInvalidKeyOn400UsesTheKeySentence() async throws {
        let body = jsonData(["error": [
            "code": 400,
            "message": "API key not valid. Please pass a valid API key.",
            "status": "INVALID_ARGUMENT",
            "details": [["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "API_KEY_INVALID"]],
        ]])
        VoiceStub.queue([.response(status: 400, body: body)])
        let why = await failureReason { try await makeVoice(googleHearing).text(of: pcm(0.5), language: nil) }
        #expect(why == "Google doesn't accept the saved key.")
    }

    @Test func timedOutVoicePostIsNeverSentAgain() async throws {
        let pauses = Pauses()
        VoiceStub.queue([.failure(URLError(.timedOut)), .response(status: 200, body: Data([1]))])
        let voice = makeVoice(speakingChoice, pauses: pauses)
        let why = await failureReason { try await voice.sound(of: "Hi") }
        #expect(why == "OpenAI took too long to answer. Try again.")
        #expect(VoiceStub.records.count == 1)
        #expect(pauses.values.isEmpty)
    }

    // MARK: Checks

    @Test func hearingTestSendsOneSecondQuietToneAndNeedsAReadableAnswer() async throws {
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": ""]))])
        let result = try await ServiceVoice.testHearing(choice: hearingChoice, key: "sk-hear", pause: { _ in }, protocols: [VoiceStub.self])
        #expect(result == "Works.")
        let record = try #require(VoiceStub.records.first)
        #expect(record.url?.path.hasSuffix("/audio/transcriptions") == true)
        #expect(record.header("Authorization") == "Bearer sk-hear")
        let wav = ServiceVoice.wav(ServiceVoice.tone(seconds: 1))
        #expect(wav.count == 44 + 32000)
        #expect(record.body.contains(wav))
        #expect(record.body.contains(Data("name=\"model\"\r\n\r\nwhisper-1\r\n".utf8)))
    }

    @Test func hearingTestReportsRefusal() async throws {
        VoiceStub.queue([.response(status: 401)])
        let why = await failureReason {
            try await ServiceVoice.testHearing(choice: hearingChoice, key: "sk-bad", pause: { _ in }, protocols: [VoiceStub.self])
        }
        #expect(why == "OpenAI doesn't accept the saved key.")
    }

    @Test func speakingTestAsksForHelloAndNeedsSoundBack() async throws {
        VoiceStub.queue([.response(status: 200, body: Data([7, 8, 9]))])
        let result = try await ServiceVoice.testSpeaking(choice: speakingChoice, key: "sk-speak", pause: { _ in }, protocols: [VoiceStub.self])
        #expect(result == "Works.")
        let record = try #require(VoiceStub.records.first)
        #expect(record.url?.path.hasSuffix("/audio/speech") == true)
        let body = try #require(record.json)
        #expect(body["input"] as? String == "Hello")
        #expect(body["model"] as? String == "gpt-4o-mini-tts")

        VoiceStub.queue([.response(status: 200, body: Data())])
        let why = await failureReason {
            try await ServiceVoice.testSpeaking(choice: speakingChoice, key: "sk-speak", pause: { _ in }, protocols: [VoiceStub.self])
        }
        #expect(why == "OpenAI sent an answer I can't read.")
    }

    @Test func combinedVoiceTestChecksOnlyTheChosenParts() async throws {
        let both = VoiceChoice(
            address: "https://api.openai.com/v1", hearingModel: "whisper-1", speakingModel: "tts-1", speaker: "alloy"
        )
        VoiceStub.queue([
            .response(status: 200, body: jsonData(["text": ""])),
            .response(status: 200, body: Data([1, 2])),
        ])
        let result = try await ServiceVoice.test(choice: both, key: "k", pause: { _ in }, protocols: [VoiceStub.self])
        #expect(result == "Works.")
        let records = VoiceStub.records
        #expect(records.count == 2)
        #expect(records[0].url?.path.hasSuffix("/audio/transcriptions") == true)
        #expect(records[1].url?.path.hasSuffix("/audio/speech") == true)

        // Hearing only: no speaking model, so only one request is made.
        let hearingOnly = VoiceChoice(address: "https://api.openai.com/v1", hearingModel: "whisper-1")
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": ""]))])
        let one = try await ServiceVoice.test(choice: hearingOnly, key: "k", pause: { _ in }, protocols: [VoiceStub.self])
        #expect(one == "Works.")
        #expect(VoiceStub.records.count == 1)

        let none = VoiceChoice(address: "https://api.openai.com/v1")
        let why = await failureReason {
            try await ServiceVoice.test(choice: none, key: "k", pause: { _ in }, protocols: [VoiceStub.self])
        }
        #expect(why == "Choose a service voice first.")
    }

    // MARK: Hearing a finished WAV

    @Test func finishedWavIsSentAsItIsAndNotWrappedAgain() async throws {
        let sound = pcm(0.5)
        let wav = makeWAV(samples: sound, rate: 16_000, channels: 1, bits: 16,
                          beforeFormat: [("JUNK", Data("odd".utf8))],
                          beforeData: [("LIST", Data("INFOtitle".utf8))])
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": "hello"]))])
        let voice = makeVoice(hearingChoice)
        #expect(try await voice.text(of: wav, language: nil) == "hello")
        let record = try #require(VoiceStub.records.first)
        #expect(record.body.contains(wav))
        #expect(!record.body.contains(ServiceVoice.wav(wav)))
    }

    @Test func wavLengthIsTakenFromItsDataChunk() async throws {
        // Nothing may be sent, so what an earlier test sent is cleared first.
        VoiceStub.queue([])
        let voice = makeVoice(hearingChoice)
        // A large extra chunk does not turn a short sound into words.
        let tiny = Data(repeating: 0, count: ServiceVoice.leastBytes / 2)
        let padded = makeWAV(samples: tiny, rate: 16_000, beforeData: [("LIST", Data(repeating: 7, count: 20_000))])
        #expect(padded.count > ServiceVoice.leastBytes)
        #expect(try await voice.text(of: padded, language: nil) == "")
        // 0.2 s of 48 kHz stereo is many bytes, yet still less than three tenths of a second.
        let shortLoud = makeWAV(samples: stereo48k(frames: 9600), rate: 48_000, channels: 2)
        #expect(shortLoud.count > ServiceVoice.leastBytes)
        #expect(try await voice.text(of: shortLoud, language: nil) == "")
        #expect(VoiceStub.records.isEmpty)

        // Exactly three tenths of a second in the data chunk is sent as it is.
        let enough = makeWAV(samples: pcm(0.3), rate: 16_000)
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": "yes"]))])
        #expect(try await voice.text(of: enough, language: nil) == "yes")
        let record = try #require(VoiceStub.records.first)
        #expect(record.body.contains(enough))
        #expect(!record.body.contains(ServiceVoice.wav(enough)))
    }

    @Test func aBrokenWavRecordingIsAPlainError() async throws {
        // Nothing may be sent, so what an earlier test sent is cleared first.
        VoiceStub.queue([])
        let voice = makeVoice(hearingChoice)
        var broken = Data("RIFF".utf8)
        broken.append(little32(4))
        broken.append(Data("WAVE".utf8))
        let why = await failureReason { try await voice.text(of: broken, language: nil) }
        #expect(why == "The recording isn't right.")
        #expect(VoiceStub.records.isEmpty)
    }

    // MARK: Google's own route

    @Test func googleHearingUsesGenerateContentWithTheKeyInAHeader() async throws {
        let answer = jsonData(["candidates": [["content": ["parts": [["text": "open my "], ["text": "downloads folder"]]]]]])
        VoiceStub.queue([.response(status: 200, body: answer)])
        let voice = makeVoice(googleHearing)
        let sound = pcm(0.5)
        #expect(try await voice.text(of: sound, language: "en") == "open my downloads folder")

        let record = try #require(VoiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        #expect(record.url?.query == nil)
        #expect(record.url?.absoluteString.contains(testKey) == false)
        #expect(record.header("x-goog-api-key") == testKey)
        #expect(record.header("Authorization") == nil)
        #expect(record.header("Content-Type") == "application/json")
        let body = try #require(record.json)
        let contents = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(contents.first?["parts"] as? [[String: Any]])
        let sentence = try #require(parts.first?["text"] as? String)
        #expect(sentence == "Write down exactly what is said in English. Only the words. If nobody speaks, answer [silence].")
        let inline = try #require(parts.last?["inlineData"] as? [String: Any])
        #expect(inline["mimeType"] as? String == "audio/wav")
        let encoded = try #require(inline["data"] as? String)
        #expect(Data(base64Encoded: encoded) == ServiceVoice.wav(sound))
    }

    @Test func googleHearingReadsThePlainTextAnswerAndStaysQuietWhenNothingWasSaid() async throws {
        let transcribe = VoiceChoice(address: googleAddress, hearingModel: "gemini-3.5-transcribe")
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": "  Open my downloads folder.  "]))])
        let voice = makeVoice(transcribe)
        #expect(try await voice.text(of: pcm(0.5), language: nil) == "Open my downloads folder.")
        let record = try #require(VoiceStub.records.first)
        #expect(record.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-transcribe:generateContent")
        let body = try #require(record.json)
        let parts = try #require((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == "Write down exactly what is said. Only the words. If nobody speaks, answer [silence].")

        let note: [String: Any] = ["candidates": [["content": ["parts": [["text": "There is no speech in the audio."]]]]]]
        let marker: [String: Any] = ["candidates": [["content": ["parts": [["text": "[BLANK_AUDIO]"]]]]]]
        let thought: [String: Any] = ["candidates": [["content": ["parts": [
            ["text": "thinking about the request", "thought": true] as [String: Any],
            ["text": ""] as [String: Any],
        ]]]]]
        for answer in [note, marker, thought] {
            VoiceStub.queue([.response(status: 200, body: jsonData(answer))])
            #expect(try await voice.text(of: pcm(0.5), language: nil) == "")
        }

        // What a person may well say to Vega is never taken for a note about silence.
        for words in ["I can't hear any sound on my PC.", "None", "Nothing"] {
            VoiceStub.queue([.response(status: 200, body: jsonData(["text": words]))])
            #expect(try await voice.text(of: pcm(0.5), language: nil) == words)
        }

        // A 200 that is not Google's answer shape is still unreadable.
        VoiceStub.queue([.response(status: 200, body: jsonData(["nothing": "here"]))])
        let why = await failureReason { try await voice.text(of: pcm(0.5), language: nil) }
        #expect(why == "Google sent an answer I can't read.")
    }

    @Test func googleSpeakingUsesItsOwnRouteAndDefaultsToKore() async throws {
        let raw = pcm16([100, -100, 200, -200])
        VoiceStub.queue([.response(status: 200, body: googleAudio(raw, mime: "audio/L16;codec=pcm;rate=24000"))])
        let voice = makeVoice(googleSpeaking)
        #expect(try await voice.sound(of: "Hello") == raw)

        let record = try #require(VoiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-preview-tts:generateContent")
        #expect(record.url?.query == nil)
        #expect(record.url?.absoluteString.contains(testKey) == false)
        #expect(record.header("x-goog-api-key") == testKey)
        #expect(record.header("Authorization") == nil)
        #expect(record.header("Content-Type") == "application/json")
        let body = try #require(record.json)
        let contents = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(contents.first?["parts"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == "Hello")
        let config = try #require(body["generationConfig"] as? [String: Any])
        #expect(config["responseModalities"] as? [String] == ["AUDIO"])
        let speech = try #require(config["speechConfig"] as? [String: Any])
        let voiceConfig = try #require(speech["voiceConfig"] as? [String: Any])
        let prebuilt = try #require(voiceConfig["prebuiltVoiceConfig"] as? [String: Any])
        #expect(prebuilt["voiceName"] as? String == "Kore")

        // A chosen voice is used as it is.
        VoiceStub.queue([.response(status: 200, body: googleAudio(raw, mime: "audio/L16;codec=pcm;rate=24000"))])
        var picked = googleSpeaking
        picked.speaker = "Puck"
        _ = try await makeVoice(picked).sound(of: "Hi")
        let second = try #require(VoiceStub.records.first?.json)
        let secondConfig = try #require(second["generationConfig"] as? [String: Any])
        let secondSpeech = try #require(secondConfig["speechConfig"] as? [String: Any])
        let secondVoice = try #require(secondSpeech["voiceConfig"] as? [String: Any])
        let secondPrebuilt = try #require(secondVoice["prebuiltVoiceConfig"] as? [String: Any])
        #expect(secondPrebuilt["voiceName"] as? String == "Puck")
    }

    @Test func wavAnswerIsReadByItsChunksAndConvertedTo24kMono() async throws {
        // 24 kHz mono inside extra chunks comes back as the data chunk alone.
        let content = pcm16([11, 22, 33, 44])
        let plain = makeWAV(samples: content, rate: 24_000, channels: 1,
                            beforeFormat: [("JUNK", Data("odd".utf8))],
                            beforeData: [("LIST", Data("INFOtitle".utf8))],
                            afterData: [("tail", Data("x".utf8))])
        VoiceStub.queue([.response(status: 200, body: googleAudio(plain, mime: "audio/wav"))])
        #expect(try await makeVoice(googleSpeaking).sound(of: "Hello") == content)

        // 48 kHz stereo becomes 24 kHz mono, averaging the channels and halving the samples.
        let stereo = makeWAV(samples: stereo48k(), rate: 48_000, channels: 2, beforeData: [("LIST", Data("INFOjunk".utf8))])
        VoiceStub.queue([.response(status: 200, body: googleAudio(stereo, mime: "audio/wav"))])
        var gemini38 = googleSpeaking
        gemini38.speakingModel = "gemini-3.8-flash-tts"
        let converted = try await makeVoice(gemini38).sound(of: "Hello")
        let samples = int16s(converted)
        #expect(samples.count == 240)
        #expect(samples.allSatisfy { $0 == 2000 })
        let record = try #require(VoiceStub.records.first)
        #expect(record.url?.absoluteString.hasSuffix("/models/gemini-3.8-flash-tts:generateContent") == true)
    }

    @Test func wavFromAnyOtherServiceIsConvertedToo() async throws {
        let wav = makeWAV(samples: stereo48k(), rate: 48_000, channels: 2, beforeData: [("LIST", Data("INFO".utf8))])
        VoiceStub.queue([.response(status: 200, body: wav)])
        let voice = makeVoice(speakingChoice)
        let samples = int16s(try await voice.sound(of: "Hello"))
        #expect(samples.count == 240)
        #expect(samples.allSatisfy { $0 == 2000 })
    }

    @Test func compressedOrBrokenSoundIsAPlainError() async throws {
        let voice = makeVoice(speakingChoice)
        let answers: [Data] = [
            Data("ID3".utf8) + Data(repeating: 0, count: 32),
            makeWAV(samples: stereo48k(frames: 4), rate: 48_000, channels: 2, format: 3),
            Data("{\"error\":\"nope\"}".utf8),
            Data("<html>no</html>".utf8),
        ]
        for body in answers {
            VoiceStub.queue([.response(status: 200, body: body)])
            let why = await failureReason { try await voice.sound(of: "Hello") }
            #expect(why == "OpenAI sent an answer I can't read.")
        }
        VoiceStub.queue([.response(status: 200, body: googleAudio(Data([0, 1, 2, 3]), mime: "audio/mpeg"))])
        let google = makeVoice(googleSpeaking)
        let why = await failureReason { try await google.sound(of: "Hello") }
        #expect(why == "Google sent an answer I can't read.")
    }

    // MARK: OpenRouter and Groq

    @Test func openRouterSpeakingLeavesTheVoiceOutWhenNoneWasChosen() async throws {
        let choice = VoiceChoice(address: openRouterAddress, speakingModel: "google/gemini-3.8-flash-tts")
        let raw = pcm16([5, -5, 6, -6])
        VoiceStub.queue([.response(status: 200, body: raw)])
        let voice = makeVoice(choice)
        #expect(try await voice.sound(of: "Hello") == raw)
        let record = try #require(VoiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://openrouter.ai/api/v1/audio/speech")
        #expect(record.url?.absoluteString.contains(testKey) == false)
        #expect(record.header("Authorization") == "Bearer " + testKey)
        #expect(record.header("Content-Type") == "application/json")
        let body = try #require(record.json)
        #expect(body["model"] as? String == "google/gemini-3.8-flash-tts")
        #expect(body["input"] as? String == "Hello")
        #expect(body["response_format"] as? String == "pcm")
        #expect(body["voice"] == nil)

        // A voice the person chose for that model is sent as it is.
        VoiceStub.queue([.response(status: 200, body: raw)])
        var picked = choice
        picked.speaker = "Puck"
        _ = try await makeVoice(picked).sound(of: "Hello")
        let withVoice = try #require(VoiceStub.records.first?.json)
        #expect(withVoice["voice"] as? String == "Puck")
        #expect(withVoice["response_format"] as? String == "pcm")
    }

    @Test func openRouterHearingSendsOpenAIsMultipartForm() async throws {
        let choice = VoiceChoice(address: openRouterAddress, hearingModel: "openai/whisper-1")
        let answer = jsonData(["text": "  hello there ", "usage": ["seconds": 0.5]])
        VoiceStub.queue([.response(status: 200, body: answer)])
        let voice = makeVoice(choice)
        let sound = pcm(0.5)
        #expect(try await voice.text(of: sound, language: "en") == "hello there")
        let record = try #require(VoiceStub.records.first)
        #expect(record.method == "POST")
        #expect(record.url?.absoluteString == "https://openrouter.ai/api/v1/audio/transcriptions")
        #expect(record.url?.absoluteString.contains(testKey) == false)
        #expect(record.header("Authorization") == "Bearer " + testKey)
        let type = try #require(record.header("Content-Type"))
        #expect(type.hasPrefix("multipart/form-data; boundary="))
        #expect(record.body.contains(Data("name=\"file\"; filename=\"sound.wav\"".utf8)))
        #expect(record.body.contains(ServiceVoice.wav(sound)))
        #expect(record.body.contains(Data("name=\"model\"\r\n\r\nopenai/whisper-1\r\n".utf8)))
        #expect(record.body.contains(Data("name=\"language\"\r\n\r\nen\r\n".utf8)))
        #expect(record.body.contains(Data("name=\"response_format\"\r\n\r\njson\r\n".utf8)))
    }

    @Test func groqHearingUsesOpenAIsFormAndGroqSpeechAsksForWav() async throws {
        let hearing = VoiceChoice(address: "https://api.groq.com/openai/v1", hearingModel: "whisper-large-v3-turbo")
        VoiceStub.queue([.response(status: 200, body: jsonData(["text": "hello"]))])
        let hearer = makeVoice(hearing)
        #expect(try await hearer.text(of: pcm(0.5), language: nil) == "hello")
        let heard = try #require(VoiceStub.records.first)
        #expect(heard.url?.absoluteString == "https://api.groq.com/openai/v1/audio/transcriptions")
        #expect(heard.header("Authorization") == "Bearer " + testKey)
        #expect(heard.body.contains(Data("name=\"model\"\r\n\r\nwhisper-large-v3-turbo\r\n".utf8)))
        #expect(heard.body.contains(Data("name=\"response_format\"\r\n\r\njson\r\n".utf8)))

        let speaking = VoiceChoice(address: "https://api.groq.com/openai/v1",
                                   speakingModel: "canopylabs/orpheus-v1-english", speaker: "troy")
        let content = pcm16([7, 8, 9, 10])
        let wav = makeWAV(samples: content, rate: 24_000)
        VoiceStub.queue([.response(status: 200, body: wav)])
        let speaker = makeVoice(speaking)
        #expect(try await speaker.sound(of: "Hello") == content)
        let spoke = try #require(VoiceStub.records.first)
        #expect(spoke.url?.absoluteString == "https://api.groq.com/openai/v1/audio/speech")
        let body = try #require(spoke.json)
        #expect(body["response_format"] as? String == "wav")
        #expect(body["voice"] as? String == "troy")
    }

    // MARK: Honest checks and addresses

    @Test func checksDoNotSayWorksForAnUnreadableAnswer() async throws {
        // Hearing: a 200 without the answer's shape is not success.
        for body in [Data(), textData("nope"), jsonData(["unexpected": true])] {
            VoiceStub.queue([.response(status: 200, body: body)])
            let why = await failureReason {
                try await ServiceVoice.testHearing(choice: hearingChoice, key: "sk-hear", pause: { _ in }, protocols: [VoiceStub.self])
            }
            #expect(why == "OpenAI sent an answer I can't read.")
        }
        // Speaking: a 200 that is not sound is not success.
        for body in [Data(), Data("ID3".utf8) + Data(repeating: 0, count: 16), Data("<html>no</html>".utf8)] {
            VoiceStub.queue([.response(status: 200, body: body)])
            let why = await failureReason {
                try await ServiceVoice.testSpeaking(choice: speakingChoice, key: "sk-speak", pause: { _ in }, protocols: [VoiceStub.self])
            }
            #expect(why == "OpenAI sent an answer I can't read.")
        }

        // Google's check takes Google's route and reads Google's answer.
        VoiceStub.queue([.response(status: 200, body: googleText(""))])
        let heard = try await ServiceVoice.testHearing(choice: googleHearing, key: "sk-hear", pause: { _ in }, protocols: [VoiceStub.self])
        #expect(heard == "Works.")
        let googleRecord = try #require(VoiceStub.records.first)
        #expect(googleRecord.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        #expect(googleRecord.header("x-goog-api-key") == "sk-hear")
        #expect(googleRecord.header("Authorization") == nil)

        VoiceStub.queue([.response(status: 200, body: jsonData(["candidates": []]))])
        let why = await failureReason {
            try await ServiceVoice.testSpeaking(choice: googleSpeaking, key: "sk-speak", pause: { _ in }, protocols: [VoiceStub.self])
        }
        #expect(why == "Google sent an answer I can't read.")
        VoiceStub.queue([.response(status: 200, body: googleAudio(pcm16([1, 2, 3, 4]), mime: "audio/L16;codec=pcm;rate=24000"))])
        let spoke = try await ServiceVoice.testSpeaking(choice: googleSpeaking, key: "sk-speak", pause: { _ in }, protocols: [VoiceStub.self])
        #expect(spoke == "Works.")
    }

    @Test func theKeyIsNeverInAnAddress() async throws {
        var seen: [ServiceStub.Record] = []
        VoiceStub.queue([.response(status: 200, body: googleText("hi"))])
        _ = try await makeVoice(googleHearing).text(of: pcm(0.5), language: nil)
        seen += VoiceStub.records
        VoiceStub.queue([.response(status: 200, body: googleAudio(pcm16([1, 2]), mime: "audio/L16;codec=pcm;rate=24000"))])
        _ = try await makeVoice(googleSpeaking).sound(of: "Hi")
        seen += VoiceStub.records
        VoiceStub.queue([.response(status: 200, body: Data([1, 2]))])
        let openRouter = VoiceChoice(address: openRouterAddress, speakingModel: "google/gemini-2.5-flash-tts", speaker: "Kore")
        _ = try await makeVoice(openRouter).sound(of: "Hi")
        seen += VoiceStub.records
        #expect(seen.count == 3)
        for record in seen {
            let address = record.url?.absoluteString ?? ""
            #expect(!address.contains(testKey))
            #expect(record.url?.query == nil)
            #expect(record.url?.user == nil)
        }
        #expect(seen[0].header("x-goog-api-key") == testKey)
        #expect(seen[1].header("x-goog-api-key") == testKey)
        #expect(seen[2].header("Authorization") == "Bearer " + testKey)
    }
}
