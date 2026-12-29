import AVFoundation
import NaturalLanguage
import VegaKit

/// Reads Vega's answers aloud: with a voice of this Mac, or with the person's own speech service.
@MainActor final class Speaker {
    /// Why Vega stayed quiet. One plain sentence.
    var onTrouble: ((String) -> Void)?

    /// Fetches the service's sound: raw 24 kHz, 16-bit, one-channel PCM, as ServiceVoice.sound gives it.
    typealias Fetch = @Sendable (ServiceVoice, String) async throws -> Data
    /// Starts playing some sound. False when it cannot.
    typealias Play = @MainActor (Data) -> Bool
    /// Reads text on this Mac.
    typealias Speak = @MainActor (String) -> Void

    /// The speech service sends raw 24 kHz, 16-bit, one-channel PCM without a header.
    nonisolated static let serviceRate = 24_000
    /// Vega reads at most about this many characters, and stops at the end of a sentence.
    nonisolated static let limit = 600

    private let fetch: Fetch
    private let playService: Play
    private let stopService: @MainActor () -> Void
    private let speakMac: Speak
    private let stopMac: @MainActor () -> Void

    private var generation = 0
    private var task: Task<Void, Never>?

    init() {
        let device = VoiceDevice()
        self.fetch = { voice, text in try await voice.sound(of: text) }
        self.playService = { device.play($0) }
        self.stopService = { device.stopPlaying() }
        self.speakMac = { device.speak($0) }
        self.stopMac = { device.stopSpeaking() }
    }

    /// For tests: sound is fetched and played by the given closures, never the network or a loudspeaker.
    init(
        fetch: @escaping Fetch,
        play: @escaping Play,
        stopService: @escaping @MainActor () -> Void = {},
        speak: @escaping Speak = { _ in },
        stopMac: @escaping @MainActor () -> Void = {}
    ) {
        self.fetch = fetch
        self.playService = play
        self.stopService = stopService
        self.speakMac = speak
        self.stopMac = stopMac
    }

    /// Reads `text` aloud. Anything it was saying before stops first.
    func say(_ text: String, with speaking: Supply.Speaking) {
        stop()
        let words = Self.speakable(text)
        guard !words.isEmpty else { return }
        switch speaking {
        case .off:
            return
        case .mac:
            speakMac(words)
        case .service(let voice):
            let mine = generation
            task = Task { [weak self] in
                guard let self else { return }
                do {
                    let sound = try await self.fetch(voice, words)
                    // A newer say() or stop() came meanwhile: this answer is stale.
                    guard !Task.isCancelled, mine == self.generation else { return }
                    guard !sound.isEmpty else { return }
                    if !self.playService(sound) {
                        self.onTrouble?("I couldn't read the answer aloud.")
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, mine == self.generation else { return }
                    self.onTrouble?("I couldn't read the answer aloud.")
                }
            }
        }
    }

    /// Stops at once, also while the service's sound is still on its way.
    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        stopService()
        stopMac()
    }

    // MARK: What is read aloud

    /// Text as it should be heard: markdown signs and web addresses are left out.
    nonisolated static func clean(_ text: String) -> String {
        var s = text
        // Links and pictures keep only the words a person can read.
        s = replacing(s, #"!?\[([^\]]*)\]\([^)]*\)"#, "$1")
        // Code fences and inline backticks are signs, not words.
        s = replacing(s, #"```[A-Za-z0-9_+.-]*"#, " ")
        s = replacing(s, #"`([^`]*)`"#, "$1")
        // Web addresses are not read out; bare addresses only when they are long like a real link.
        s = replacing(s, #"(?i)\bhttps?://\S+"#, " ")
        s = replacing(s, #"(?i)\bwww\.\S+"#, " ")
        s = replacing(s, #"\b[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?:/\S*)?"#, " ", keep: { $0.count > 24 })
        // Lines that are only signs (rules, table separators) say nothing.
        s = replacing(s, #"(?m)^[ \t]*[|:=*_-]+[ \t]*$"#, " ")
        s = s.replacingOccurrences(of: "|", with: " ")
        // Markdown signs at the start of lines and around words.
        s = replacing(s, #"(?m)^[ \t]{0,3}#{1,6}[ \t]*"#, "")
        s = replacing(s, #"(?m)^[ \t]{0,3}(?:[-*+]|\d+[.)])[ \t]+"#, "")
        s = replacing(s, #"(?m)^[ \t]{0,3}>[ \t]?"#, "")
        for sign in ["**", "__", "~~", "`", "*", "_", "~", "#"] {
            s = s.replacingOccurrences(of: sign, with: "")
        }
        // New lines and runs of spaces become one space.
        s = replacing(s, #"\s+"#, " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// At most about `limit` characters. Longer text stops at the end of a sentence inside that length.
    nonisolated static func cut(_ text: String, limit: Int = Speaker.limit) -> String {
        guard limit > 0 else { return "" }
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        let all = Array(flat)
        let head = Array(all.prefix(limit))
        let endings: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]
        let closers: Set<Character> = ["\"", "'", "”", "’", ")"]
        var end: Int?
        for i in head.indices where endings.contains(head[i]) {
            let next = i + 1 < all.count ? all[i + 1] : " "
            if next.isWhitespace || closers.contains(next) || i == all.count - 1 { end = i }
        }
        if let end {
            let sentence = String(head[0...end]).trimmingCharacters(in: .whitespaces)
            if !sentence.isEmpty { return sentence }
        }
        // No sentence ended in time: stop at a word, never in the middle of one.
        let clipped = String(head).trimmingCharacters(in: .whitespaces)
        if let space = clipped.lastIndex(of: " ") {
            let words = String(clipped[..<space]).trimmingCharacters(in: .whitespaces)
            if !words.isEmpty { return words }
        }
        return clipped
    }

    /// Cleaned and cut, ready to be read aloud.
    nonisolated static func speakable(_ text: String) -> String {
        cut(clean(text))
    }

    private nonisolated static func replacing(_ text: String, _ pattern: String, _ replacement: String, keep: (String) -> Bool = { _ in true }) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        var result = ""
        var at = 0
        for match in matches {
            let range = match.range
            guard keep(source.substring(with: range)) else { continue }
            result += source.substring(with: NSRange(location: at, length: range.location - at))
            // "$1" keeps the first group (the words of a link); any other replacement is put as it is.
            if replacement == "$1", match.numberOfRanges > 1 {
                result += source.substring(with: match.range(at: 1))
            } else {
                result += replacement
            }
            at = range.location + range.length
        }
        result += source.substring(from: at)
        return result
    }
}

/// The Mac's own loudspeakers: the system voice for text, AVAudioPlayer for the service's sound. Nothing touches the disk.
@MainActor private final class VoiceDevice: NSObject, @preconcurrency AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    /// Reads the player's meter at 20 steps a second while Vega's voice plays; nil when she is quiet.
    private var meterTask: Task<Void, Never>?

    override init() {
        super.init()
        synth.delegate = self
    }

    func speak(_ text: String) {
        _ = synth.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(for: text)
        SoundLevel.voice.active = true
        synth.speak(utterance)
    }

    func stopSpeaking() {
        _ = synth.stopSpeaking(at: .immediate)
        if player == nil { endVoice() }
    }

    /// Plays raw 24 kHz, 16-bit, one-channel PCM from the service, wrapped in memory only.
    func play(_ sound: Data) -> Bool {
        stopPlaying()
        guard !sound.isEmpty, let player = try? AVAudioPlayer(data: Wave.wav(sound, sampleRate: Speaker.serviceRate)) else { return false }
        self.player = player
        player.isMeteringEnabled = true
        player.prepareToPlay()
        guard player.play() else {
            self.player = nil
            return false
        }
        // Vega's own level for the waveform and the edge light, read from the player's own meter.
        SoundLevel.voice.quiet()
        SoundLevel.voice.active = true
        meterTask = Task { @MainActor [weak self, weak player] in
            while !Task.isCancelled {
                guard let self, let player, self.player === player, player.isPlaying else { break }
                player.updateMeters()
                SoundLevel.voice.meter.push(LevelMath.level(decibels: Double(player.averagePower(forChannel: 0))))
                try? await Task.sleep(for: BarMotion.levelStep)
            }
            // Only the playback that is still the current one may end the voice.
            guard !Task.isCancelled, let self, let player, self.player === player else { return }
            self.endVoice()
        }
        return true
    }

    func stopPlaying() {
        meterTask?.cancel()
        meterTask = nil
        player?.stop()
        player = nil
        endVoice()
    }

    /// Vega's voice is over: the bar's level falls back to silence.
    private func endVoice() {
        SoundLevel.voice.active = false
        SoundLevel.voice.meter.silence()
    }

    // The Mac's reading voice gives no sound levels: its progress through the words stands in for them.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        SoundLevel.voice.active = true
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        // Each spoken range lifts the level by how much it says; the bar's slow fall lets it drop between words.
        SoundLevel.voice.meter.push(LevelMath.speechPulse(characters: characterRange.length))
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if !synth.isSpeaking { endVoice() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        if !synth.isSpeaking { endVoice() }
    }

    /// The Mac's usual voice for the language of the text, or a better one the person installed for it.
    static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        guard let wanted = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue else { return nil }
        // The person's own region first: "en-IN" for English on a Mac set to India.
        let mine = Locale.preferredLanguages.first { same($0, wanted) } ?? wanted
        let usual = AVSpeechSynthesisVoice(language: mine) ?? AVSpeechSynthesisVoice(language: wanted)
        let better = AVSpeechSynthesisVoice.speechVoices().filter {
            // Not the joke voices, and not a copy of somebody's own voice.
            rank($0.quality) > rank(usual?.quality ?? .default) && $0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice]) && same($0.language, wanted)
        }
        return better.max { a, b in
            (rank(a.quality), a.language == mine ? 1 : 0) < (rank(b.quality), b.language == mine ? 1 : 0)
        } ?? usual
    }

    private static func same(_ one: String, _ other: String) -> Bool {
        one.split(separator: "-").first?.lowercased() == other.split(separator: "-").first?.lowercased()
    }

    private static func rank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: 3
        case .enhanced: 2
        case .default: 1
        @unknown default: 0
        }
    }
}
