import Foundation

/// Hearing and speaking through the person's own speech service: OpenAI's format, or Google's own route for Gemini.
public struct ServiceVoice: Sendable {
    /// The Mac's microphone gives 16 kHz, 16-bit, one channel: 32,000 bytes a second.
    static let sampleRate = 16_000
    /// What sound(of:) always gives back: 24 kHz, 16-bit, one channel, with no header.
    static let spokenRate = 24_000
    /// Less than three tenths of a second is a knock on the table, not words.
    static let leastSeconds = 0.3
    static let leastBytes = Int(Double(sampleRate) * 2 * leastSeconds)

    struct WaveFile {
        let format: Int
        let channels: Int
        let rate: Int
        let blockAlign: Int
        let bits: Int
        /// Whole samples of all channels in the data chunk.
        let frames: Int
        let samples: ArraySlice<UInt8>
    }

    private let client: ServiceClient
    private let hearingModel: String
    private let speakingModel: String
    private let speaker: String
    private let google: Bool
    private let speechFormat: String

    /// Whether this service has a model it can hear with.
    public var canHear: Bool { !hearingModel.isEmpty }
    /// Whether this service has a model it can speak with.
    public var canSpeak: Bool { !speakingModel.isEmpty }

    /// nil when the address is not allowed, the key is missing for a service far away, or neither model has a name.
    public init?(choice: VoiceChoice, key: String) {
        self.init(choice: choice, key: key, pause: ServiceRetry.pause, protocols: [])
    }

    init?(choice: VoiceChoice, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) {
        guard let base = ServiceAddress(choice.address) else { return nil }
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServiceClient.emptyKeyAllowed(cleanKey, base: base) else { return nil }
        let hearing = choice.hearingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let speaking = choice.speakingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hearing.isEmpty || !speaking.isEmpty else { return nil }
        hearingModel = hearing
        speakingModel = speaking
        let chosen = choice.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = (base.base.host() ?? "").lowercased()
        google = ServiceHost.isGoogle(base)
        let usualPort = base.base.port == nil || base.base.port == 443
        // Groq's speech route has no raw PCM; it answers with a WAV, which sound(of:) converts.
        speechFormat = host == "api.groq.com" ? "wav" : "pcm"
        if !chosen.isEmpty {
            speaker = chosen
        } else if google {
            speaker = "Kore"
        } else if (host == "api.openai.com" && usualPort) || base.isLocal {
            speaker = "alloy"
        } else {
            // Other services' voices differ by model; none is made up, so the person can choose one.
            speaker = ""
        }
        client = ServiceClient(base: base, format: .openai, key: cleanKey, pause: pause, protocols: protocols)
    }

    /// Hears the words in a recording: a finished WAV file, or raw 16 kHz, 16-bit, one-channel sound.
    public func text(of sound: Data, language: String?) async throws -> String {
        let wav: Data
        if Self.isWAV(sound) {
            guard let file = Self.readWAV(sound) else {
                throw PilotError.brain("The recording isn't right.")
            }
            // The length comes from the sound in the data chunk, not from the file's other chunks.
            guard file.frames * 10 >= file.rate * 3 else { return "" }
            wav = sound
        } else {
            guard sound.count >= Self.leastBytes else { return "" }
            wav = Self.wav(sound)
        }
        let request = try transcriptionRequest(wav: wav, language: language)
        let answer = try await client.send(request, subject: "request")
        if google {
            return try Self.googleWords(answer.data, name: client.name)
        }
        guard let root = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
              let text = root["text"] as? String else {
            throw PilotError.brain(ServiceText.unreadable(client.name))
        }
        return Self.cleanWords(text)
    }

    /// Speaks the words as raw 24 kHz, 16-bit, one-channel sound (PCM) with no file header.
    public func sound(of text: String) async throws -> Data {
        guard !speakingModel.isEmpty else {
            throw PilotError.brain("The speech model name is missing.")
        }
        let request: URLRequest
        if google {
            request = try googleSpeechRequest(text: text)
        } else {
            var body: [String: Any] = [
                "model": speakingModel, "input": String(text.prefix(4000)), "response_format": speechFormat,
            ]
            // A service with no usual voice gets none when the person left it empty.
            if !speaker.isEmpty { body["voice"] = speaker }
            var plain = URLRequest(url: client.base.endpoint("audio/speech"))
            plain.httpMethod = "POST"
            plain.timeoutInterval = 60
            client.authorize(&plain)
            plain.setValue("application/json", forHTTPHeaderField: "Content-Type")
            plain.httpBody = try JSONSerialization.data(withJSONObject: body)
            request = plain
        }
        let answer = try await client.send(request, subject: "request", allowOptions: !google && speaker.isEmpty)
        if !google, speaker.isEmpty, (answer.status == 400 || answer.status == 422) {
            let sentence = ServiceText.refused(client.name, answer.status, detail: answer.message, key: client.key, subject: "request")
            throw PilotError.brain(sentence + " A voice name may be needed.")
        }
        if google {
            return try Self.googleSound(answer.data, name: client.name)
        }
        return try Self.spokenSound(answer.data, name: client.name)
    }

    private func transcriptionRequest(wav: Data, language: String?) throws -> URLRequest {
        guard !hearingModel.isEmpty else {
            throw PilotError.brain("The speech-to-text model name is missing.")
        }
        if google { return try googleTranscriptionRequest(wav: wav, language: language) }
        let boundary = "VegaVoice-" + UUID().uuidString
        let body = Self.multipart(boundary: boundary, wav: wav, model: hearingModel, language: language)
        var request = URLRequest(url: client.base.endpoint("audio/transcriptions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        client.authorize(&request)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    // MARK: Google's own route

    /// Google's OpenAI-style address has no sound; its own models route does. The key only ever goes to Google's host.
    private func googleURL(model: String) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "generativelanguage.googleapis.com"
        parts.path = "/v1beta/models/\(model):generateContent"
        guard let url = parts.url else { throw PilotError.brain("The service address isn't right.") }
        return url
    }

    private func googleRequest(model: String, body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: try googleURL(model: model))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        // The key rides in a header, never in the address, so it cannot leak into a URL.
        if !client.key.isEmpty { request.setValue(client.key, forHTTPHeaderField: "x-goog-api-key") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func googleTranscriptionRequest(wav: Data, language: String?) throws -> URLRequest {
        let silent = "If nobody speaks, answer [silence]."
        var sentence = "Write down exactly what is said. Only the words. \(silent)"
        let clean = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !clean.isEmpty { sentence = "Write down exactly what is said in \(Self.english(clean)). Only the words. \(silent)" }
        let parts: [[String: Any]] = [
            ["text": sentence],
            ["inlineData": ["mimeType": "audio/wav", "data": wav.base64EncodedString()]],
        ]
        return try googleRequest(model: hearingModel, body: ["contents": [["parts": parts]]])
    }

    /// "English" for "en": a model follows the name better than the code.
    private static func english(_ language: String) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
    }

    private func googleSpeechRequest(text: String) throws -> URLRequest {
        let body: [String: Any] = [
            "contents": [["parts": [["text": String(text.prefix(4000))]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": speaker]]],
            ],
        ]
        return try googleRequest(model: speakingModel, body: body)
    }

    // MARK: Reading the answers

    /// Google's hearing answer: the text parts of the first candidate, or {"text": "..."} from the transcribe models.
    private static func googleWords(_ data: Data, name: String) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PilotError.brain(ServiceText.unreadable(name))
        }
        if let text = root["text"] as? String { return cleanWords(text) }
        guard let candidates = root["candidates"] as? [[String: Any]] else {
            // A prompt the service held back has no candidate to read, which is the same as no words.
            if root["promptFeedback"] != nil { return "" }
            throw PilotError.brain(ServiceText.unreadable(name))
        }
        guard let parts = (candidates.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else {
            return ""
        }
        var said = ""
        for part in parts {
            // A thought part is the model's own reasoning, not words someone said.
            if (part["thought"] as? Bool) == true { continue }
            if let text = part["text"] as? String { said += text }
        }
        return cleanWords(said)
    }

    /// Google's speaking answer: inline sound in one or more parts, raw or as a WAV file.
    private static func googleSound(_ data: Data, name: String) throws -> Data {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw PilotError.brain(ServiceText.unreadable(name))
        }
        var sound = Data()
        var found = false
        for part in parts {
            guard let inline = part["inlineData"] as? [String: Any] else { continue }
            found = true
            guard let encoded = inline["data"] as? String, let audio = Data(base64Encoded: encoded) else {
                throw PilotError.brain(ServiceText.unreadable(name))
            }
            let mime = ((inline["mimeType"] as? String) ?? "").lowercased()
            sound.append(try googlePiece(audio, mime: mime, name: name))
        }
        guard found, !sound.isEmpty else { throw PilotError.brain(ServiceText.unreadable(name)) }
        return sound
    }

    private static func googlePiece(_ audio: Data, mime: String, name: String) throws -> Data {
        guard !audio.isEmpty else { throw PilotError.brain(ServiceText.unreadable(name)) }
        if isWAV(audio) || mime.contains("wav") {
            guard let file = readWAV(audio), file.format == 1, file.bits == 16 else {
                throw PilotError.brain(ServiceText.unreadable(name))
            }
            return convert(file.samples, rate: file.rate, channels: file.channels)
        }
        // Raw sound is 16-bit PCM; the type may name its rate, as in "audio/L16;codec=pcm;rate=24000".
        if mime.isEmpty || mime.contains("pcm") || mime.contains("l16") || mime.contains("raw") {
            let rate = mimeNumber("rate", in: mime) ?? spokenRate
            let channels = mimeNumber("channels", in: mime) ?? 1
            guard rate > 0, channels > 0 else { throw PilotError.brain(ServiceText.unreadable(name)) }
            let bytes = [UInt8](audio)
            return convert(bytes[...], rate: rate, channels: channels)
        }
        throw PilotError.brain(ServiceText.unreadable(name))
    }

    /// A number from a media type, such as 24000 from "audio/l16;rate=24000".
    private static func mimeNumber(_ key: String, in mime: String) -> Int? {
        for piece in mime.split(separator: ";") {
            let pair = piece.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            if pair[0].trimmingCharacters(in: .whitespaces).lowercased() == key {
                return Int(pair[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// Any other service's speech answer: raw 24 kHz sound, or a WAV to convert. Compressed or odd sound is refused.
    private static func spokenSound(_ data: Data, name: String) throws -> Data {
        guard !data.isEmpty else { throw PilotError.brain(ServiceText.unreadable(name)) }
        if isWAV(data) {
            guard let file = readWAV(data), file.format == 1, file.bits == 16 else {
                throw PilotError.brain(ServiceText.unreadable(name))
            }
            let pcm = convert(file.samples, rate: file.rate, channels: file.channels)
            guard !pcm.isEmpty else { throw PilotError.brain(ServiceText.unreadable(name)) }
            return pcm
        }
        if isCompressed(data) || isTextAnswer(data) {
            throw PilotError.brain(ServiceText.unreadable(name))
        }
        return data
    }

    private static func isCompressed(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(12))
        func starts(_ tag: String, at offset: Int = 0) -> Bool {
            let bytes = Array(tag.utf8)
            guard head.count >= offset + bytes.count else { return false }
            return Array(head[offset..<offset + bytes.count]) == bytes
        }
        if starts("ID3") || starts("OggS") || starts("fLaC") || starts("FORM") { return true }
        if starts("ftyp", at: 4) { return true }
        // An MP3 or AAC frame starts with eleven 1 s.
        if head.count >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0 { return true }
        // Matroska and WebM files start with the same four bytes.
        if head.count >= 4 && head[0] == 0x1A && head[1] == 0x45 && head[2] == 0xDF && head[3] == 0xA3 { return true }
        return false
    }

    private static func isTextAnswer(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if head.hasPrefix("<!doctype") || head.hasPrefix("<html") || head.hasPrefix("<?xml") { return true }
        let first = data.first { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) }
        if first == 0x7B, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) != nil { return true }
        return false
    }

    /// The words someone said, without the service's own notes about silence. Only marks no person says are dropped:
    /// "I can't hear any sound" is something people ask Vega.
    private static func cleanWords(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        let bare: Set<String> = [
            "silence", "silence.", "no speech", "no speech.", "...", "…", "-",
        ]
        if bare.contains(lower) { return "" }
        // Markers such as "[BLANK_AUDIO]" or "(silence)" are notes, not words.
        if let first = trimmed.first, let last = trimmed.last, "[(*".contains(first), closing(first) == last {
            let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let quiet = ["silence", "no speech", "no audio", "no words", "blank", "inaudible", "unintelligible", "nothing",
                         "empty", "music", "applause", "laughter", "noise"]
            if inner.isEmpty || quiet.contains(where: { inner.contains($0) }) { return "" }
        }
        // What a talking model says about a quiet recording.
        if ["there is no speech", "there's no speech", "the audio is silent", "the audio contains no"].contains(where: lower.hasPrefix) { return "" }
        return trimmed
    }

    private static func closing(_ first: Character) -> Character {
        switch first {
        case "[": "]"
        case "(": ")"
        default: first
        }
    }

    // MARK: WAV and conversion

    static func isWAV(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let head = [UInt8](data.prefix(12))
        return tag(head, 0) == "RIFF" && tag(head, 8) == "WAVE"
    }

    /// Reads a WAV's chunks: the format and the sound in its data chunk, wherever in the file they sit.
    static func readWAV(_ data: Data) -> WaveFile? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, tag(bytes, 0) == "RIFF", tag(bytes, 8) == "WAVE" else { return nil }
        var format = 0, channels = 0, rate = 0, byteRate = 0, blockAlign = 0, bits = 0
        var hasFormat = false
        var samples: ArraySlice<UInt8>?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = tag(bytes, offset)
            let declared = Int(u32(bytes, offset + 4))
            let start = offset + 8
            let size = min(declared, bytes.count - start)
            if id == "fmt " {
                guard size >= 16 else { return nil }
                format = Int(u16(bytes, start))
                channels = Int(u16(bytes, start + 2))
                rate = Int(u32(bytes, start + 4))
                byteRate = Int(u32(bytes, start + 8))
                blockAlign = Int(u16(bytes, start + 12))
                bits = Int(u16(bytes, start + 14))
                hasFormat = true
            } else if id == "data" && samples == nil {
                samples = bytes[start..<(start + size)]
            }
            // Chunks are padded to an even length.
            offset = start + declared + (declared & 1)
        }
        guard hasFormat, let samples, channels > 0, rate > 0, bits > 0 else { return nil }
        if blockAlign <= 0 { blockAlign = channels * ((bits + 7) / 8) }
        if byteRate <= 0 { byteRate = rate * blockAlign }
        guard blockAlign > 0, byteRate > 0 else { return nil }
        let frames = samples.count / blockAlign
        return WaveFile(format: format, channels: channels, rate: rate, blockAlign: blockAlign, bits: bits,
                        frames: frames, samples: samples)
    }

    private static func tag(_ bytes: [UInt8], _ at: Int) -> String {
        String(decoding: bytes[at..<at + 4], as: UTF8.self)
    }

    private static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
        UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }

    /// 16-bit PCM from any rate and channel count to raw 24 kHz mono 16-bit PCM, with plain linear resampling.
    static func convert(_ bytes: ArraySlice<UInt8>, rate: Int, channels: Int) -> Data {
        guard rate > 0, channels > 0 else { return Data() }
        let samples = [UInt8](bytes)
        let frameBytes = channels * 2
        let frames = samples.count / frameBytes
        guard frames > 0 else { return Data() }
        if rate == spokenRate && channels == 1 { return Data(samples) }
        var mono = [Int32](repeating: 0, count: frames)
        if channels == 1 {
            for index in 0..<frames {
                let at = index * 2
                mono[index] = Int32(Int16(bitPattern: UInt16(samples[at]) | UInt16(samples[at + 1]) << 8))
            }
        } else {
            for index in 0..<frames {
                let base = index * frameBytes
                var sum = 0
                for channel in 0..<channels {
                    let at = base + channel * 2
                    sum += Int(Int16(bitPattern: UInt16(samples[at]) | UInt16(samples[at + 1]) << 8))
                }
                mono[index] = Int32(sum / channels)
            }
        }
        if rate == spokenRate { return pack(mono) }
        let count = max(1, Int((Double(frames) * Double(spokenRate) / Double(rate)).rounded()))
        let step = Double(rate) / Double(spokenRate)
        var resampled = [Int32](repeating: 0, count: count)
        for index in 0..<count {
            let position = Double(index) * step
            let low = min(Int(position), frames - 1)
            let fraction = position - Double(low)
            let first = Double(mono[low])
            let second = Double(mono[min(low + 1, frames - 1)])
            resampled[index] = Int32((first + (second - first) * fraction).rounded())
        }
        return pack(resampled)
    }

    private static func pack(_ values: [Int32]) -> Data {
        var data = Data(capacity: values.count * 2)
        for value in values {
            var sample = Int16(clamping: value).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        return data
    }

    // MARK: Checks

    /// Tries whichever of hearing and speaking this service has a model for.
    public static func test(choice: VoiceChoice, key: String) async throws -> String {
        try await test(choice: choice, key: key, pause: ServiceRetry.pause, protocols: [])
    }

    static func test(choice: VoiceChoice, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) async throws -> String {
        let hears = !choice.hearingModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let speaks = !choice.speakingModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hears || speaks else {
            throw PilotError.brain("Choose a service voice first.")
        }
        if hears {
            _ = try await testHearing(choice: choice, key: key, pause: pause, protocols: protocols)
        }
        if speaks {
            _ = try await testSpeaking(choice: choice, key: key, pause: pause, protocols: protocols)
        }
        return "Works."
    }

    /// Sends one second of a quiet tone through the hearing code. Only an answer that can be read means the service heard us.
    public static func testHearing(choice: VoiceChoice, key: String) async throws -> String {
        try await testHearing(choice: choice, key: key, pause: ServiceRetry.pause, protocols: [])
    }

    static func testHearing(choice: VoiceChoice, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) async throws -> String {
        let model = choice.hearingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let voice = ServiceVoice(choice: choice, key: key, pause: pause, protocols: protocols) else {
            throw PilotError.brain("The voice service address or model name is missing.")
        }
        _ = try await voice.text(of: Self.tone(seconds: 1), language: nil)
        return "Works."
    }

    /// Asks for "Hello" through the speaking code and is happy only when real sound comes back.
    public static func testSpeaking(choice: VoiceChoice, key: String) async throws -> String {
        try await testSpeaking(choice: choice, key: key, pause: ServiceRetry.pause, protocols: [])
    }

    static func testSpeaking(choice: VoiceChoice, key: String, pause: @escaping ServicePause, protocols: [AnyClass] = []) async throws -> String {
        let model = choice.speakingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let voice = ServiceVoice(choice: choice, key: key, pause: pause, protocols: protocols) else {
            throw PilotError.brain("The voice service address or model name is missing.")
        }
        _ = try await voice.sound(of: "Hello")
        return "Works."
    }

    // MARK: Sound and form

    /// Wraps raw 16 kHz, 16-bit, one-channel PCM in a WAV header, so every speech service can read it.
    static func wav(_ pcm: Data) -> Data {
        var wav = Data(capacity: 44 + pcm.count)
        func word(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        func half(_ value: UInt16) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        let size = UInt32(clamping: pcm.count)
        wav.append(contentsOf: Array("RIFF".utf8))
        word(36 &+ size)
        wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8))
        word(16)
        half(1)                          // uncompressed PCM
        half(1)                          // one channel
        word(UInt32(sampleRate))         // samples a second
        word(UInt32(sampleRate * 2))     // bytes a second
        half(2)                          // bytes for one sample of all channels
        half(16)                         // bits a sample
        wav.append(contentsOf: Array("data".utf8))
        word(size)
        wav.append(pcm)
        return wav
    }

    /// The multipart form OpenAI-shaped speech services expect.
    static func multipart(boundary: String, wav: Data, model: String, language: String?) -> Data {
        var body = Data()
        func add(_ text: String) { body.append(contentsOf: Array(text.utf8)) }
        add("--\(boundary)\r\n")
        add("Content-Disposition: form-data; name=\"file\"; filename=\"sound.wav\"\r\n")
        add("Content-Type: audio/wav\r\n\r\n")
        body.append(wav)
        add("\r\n")
        var fields = [("model", model)]
        if let language {
            let clean = language.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { fields.append(("language", clean)) }
        }
        fields.append(("response_format", "json"))
        for (name, value) in fields {
            add("--\(boundary)\r\n")
            add("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            add(value)
            add("\r\n")
        }
        add("--\(boundary)--\r\n")
        return body
    }

    /// A quiet low tone, used only to see whether the service answers.
    static func tone(seconds: Double) -> Data {
        let count = Int(Double(sampleRate) * seconds)
        var data = Data(capacity: count * 2)
        for index in 0..<count {
            let value = sin(2 * Double.pi * 440 * Double(index) / Double(sampleRate)) * 2000
            var sample = Int16(value.rounded()).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        return data
    }
}
