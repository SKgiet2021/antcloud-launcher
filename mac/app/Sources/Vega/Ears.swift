import AVFoundation
import os
import VegaKit
import Speech

/// Speech to text on this Mac, and recording for the person's speech service. No sound leaves it, and nothing is kept.
@MainActor final class Ears {
    enum Trouble: LocalizedError {
        case noMicrophone, noInput, deviceChanged, cannotStart
        var errorDescription: String? {
            switch self {
            case .noMicrophone: "I may not use the microphone. Switch on Antcloud in System Settings, Privacy & Security, Microphone."
            case .noInput: "I can't find a microphone on this Mac."
            case .deviceChanged: "I stopped listening because the microphone changed."
            case .cannotStart: "I couldn't start the microphone. Close other apps that use it, then try again."
            }
        }
    }

    /// The Mac's own words for this are only a number, so they go to the log and the person gets a sentence.
    static func cannotStart(_ error: Error) -> Trouble {
        let known = error as NSError
        Logger(subsystem: "com.antcloud-clone.app", category: "microphone").error("The microphone did not start: \(known.domain, privacy: .public) \(known.code, privacy: .public)")
        return .cannotStart
    }

    /// What the open microphone is for.
    private enum Use {
        case dictation
        case recording(WaveBuffer, @MainActor () -> Void)
    }

    /// What closing the microphone gives back: the dictation's words, or a recording's WAV file (nil when too short).
    private enum Closing {
        case words(String)
        case sound(Data?)
    }

    private struct Ear {
        let engine: AVAudioEngine
        let feed: Feed
        let use: Use
        let line: AsyncStream<AnalyzerInput>.Continuation?
        let analyzer: SpeechAnalyzer?
        let results: Task<Void, Never>?
    }

    private var ear: Ear?
    /// The one ending two stops share, so the microphone closes only once.
    private var ending: Task<Closing, Never>?
    /// Changes with every start and stop, so a start that was still getting ready notices it is no longer wanted.
    private var turn = 0
    /// A start waits for the last one to close the microphone. It has heard nothing yet.
    private var waiting = false
    private var listener: NSObjectProtocol?
    private var lost: (@MainActor (String) -> Void)?
    private var sure = "", guess = ""

    /// `heard` gets the whole text so far each time it changes. `lost` hears why when a device change ends it.
    func start(heard: @escaping @MainActor (String) -> Void, lost: @escaping @MainActor (String) -> Void) async throws {
        // A dictation that is already on stays on. A recording ends first: one microphone, one use.
        if let ear, case .dictation = ear.use, ending == nil { return }
        turn += 1
        let mine = turn
        // Without waiting it would look like listening and hear nothing.
        if let ear {
            if ending == nil { ending = beginClosing(ear, keepingSound: false) }
            if let ending {
                waiting = true
                _ = await ending.value
                guard mine == turn else { return }
                waiting = false
            }
        }
        ending = nil
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Trouble.noMicrophone }
        guard mine == turn else { return }
        let writer = try await Self.writer()
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [writer])
        guard mine == turn else { return }
        let engine = AVAudioEngine(), input = engine.inputNode, raw = input.outputFormat(forBus: 0)
        guard raw.sampleRate.isFinite, raw.sampleRate > 0, let format,
              format.sampleRate.isFinite, format.sampleRate > 0,
              let converter = AVAudioConverter(from: raw, to: format) else { throw Trouble.noInput }
        let (sounds, line) = AsyncStream<AnalyzerInput>.makeStream()
        let feed = Feed(converter: converter, source: raw, format: format, meter: SoundLevel.microphone.meter) { line.yield(AnalyzerInput(buffer: $0)) }
        let analyzer = SpeechAnalyzer(modules: [writer])
        input.installTap(onBus: 0, bufferSize: 4096, format: raw, block: feed.tap)
        engine.prepare()
        do {
            do { try engine.start() } catch { throw Self.cannotStart(error) }
            try await analyzer.start(inputSequence: sounds)
        } catch {
            line.finish()
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
        // Stopped or started anew meanwhile: only this microphone closes, never the newer one's.
        guard mine == turn else {
            line.finish()
            input.removeTap(onBus: 0)
            engine.stop()
            await analyzer.cancelAndFinishNow()
            return
        }
        sure = ""
        guess = ""
        self.lost = lost
        ear = Ear(engine: engine, feed: feed, use: .dictation, line: line, analyzer: analyzer, results: Task { [weak self] in
            do {
                for try await result in writer.results {
                    guard let self, mine == turn || ear != nil else { return }
                    if result.isFinal { sure += String(result.text.characters); guess = "" } else { guess = String(result.text.characters) }
                    heard(sure + guess)
                }
            } catch {}
        })
        listener = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main, using: Self.notice(self))
    }

    /// Records the microphone as 16 kHz, 16-bit, one-channel sound, in memory only.
    /// `full` is called once after two minutes; nothing more is recorded then, and the caller calls `stopRecording()`.
    /// `lost` hears why when a device change ends it.
    func record(full: @escaping @MainActor () -> Void, lost: @escaping @MainActor (String) -> Void) async throws {
        // A recording that is already on stays on. A dictation ends first: one microphone, one use.
        if let ear, case .recording = ear.use, ending == nil { return }
        turn += 1
        let mine = turn
        if let ear {
            if ending == nil { ending = beginClosing(ear, keepingSound: false) }
            if let ending {
                waiting = true
                _ = await ending.value
                guard mine == turn else { return }
                waiting = false
            }
        }
        ending = nil
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Trouble.noMicrophone }
        guard mine == turn else { return }
        let engine = AVAudioEngine(), input = engine.inputNode, raw = input.outputFormat(forBus: 0)
        guard raw.sampleRate.isFinite, raw.sampleRate > 0, raw.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Wave.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: raw, to: target) else { throw Trouble.noInput }
        let buffer = WaveBuffer()
        let feed = Feed(converter: converter, source: raw, format: target, meter: SoundLevel.microphone.meter) { [weak self] out in
            guard out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return }
            let bytes = Int(out.frameLength) * MemoryLayout<Int16>.size
            if buffer.add(Data(bytes: samples, count: bytes)) {
                Task { @MainActor [weak self] in self?.recordingFull(buffer) }
            }
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: raw, block: feed.tap)
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw Self.cannotStart(error)
        }
        self.lost = lost
        ear = Ear(engine: engine, feed: feed, use: .recording(buffer, full), line: nil, analyzer: nil, results: nil)
        listener = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main, using: Self.notice(self))
    }

    /// The two minutes are full. Called once, and only for the recording that is still running.
    private func recordingFull(_ buffer: WaveBuffer) {
        guard ending == nil, let ear, case .recording(let current, let full) = ear.use, current === buffer else { return }
        full()
    }

    /// Closes the microphone, waits a moment for the last words and returns everything.
    func stop() async -> String {
        turn += 1
        // The words of the last one are not the words of this one.
        if waiting { waiting = false; _ = await ending?.value; return "" }
        if let ending {
            if case .words(let words) = await ending.value { return words }
            return ""
        }
        guard let ear else { return "" }
        let finish = beginClosing(ear, keepingSound: false)
        ending = finish
        if case .words(let words) = await finish.value { return words }
        return ""
    }

    /// Closes the microphone and returns the recording as a WAV file. Nil when nothing, or less than 0.3 s, was recorded.
    func stopRecording() async -> Data? {
        // A start that is still getting ready is no longer wanted either.
        if waiting { waiting = false; turn += 1; _ = await ending?.value; return nil }
        guard let ear else {
            // A start may still be waiting for macOS: it must not open the microphone any more.
            turn += 1
            return nil
        }
        guard case .recording = ear.use else { return nil }
        turn += 1
        if let ending {
            if case .sound(let sound) = await ending.value { return sound }
            return nil
        }
        let finish = beginClosing(ear, keepingSound: true)
        ending = finish
        if case .sound(let sound) = await finish.value { return sound }
        return nil
    }

    /// The one way the microphone closes. `keepingSound` decides whether a recording is handed over or dropped.
    private func beginClosing(_ ear: Ear, keepingSound: Bool) -> Task<Closing, Never> {
        removeListener()
        lost = nil
        ear.engine.inputNode.removeTap(onBus: 0)
        ear.engine.stop()
        SoundLevel.microphone.meter.silence()
        switch ear.use {
        case .dictation:
            ear.line?.finish()
            let analyzer = ear.analyzer, results = ear.results
            return Task { @MainActor [weak self] in
                if let analyzer, let results {
                    var finished = false
                    Task { try? await analyzer.finalizeAndFinishThroughEndOfInput(); await results.value; finished = true }
                    for _ in 0..<40 where !finished { try? await Task.sleep(for: .milliseconds(50)) }
                    results.cancel()
                }
                guard let self else { return .words("") }
                self.ear = nil
                self.ending = nil
                return .words(self.sure + self.guess)
            }
        case .recording(let buffer, _):
            buffer.close()
            let taken = buffer.take()
            let sound: Data? = keepingSound && taken.count >= Wave.leastBytes ? Wave.wav(taken) : nil
            return Task { @MainActor [weak self] in
                self?.ear = nil
                // Let the sound go as soon as it is handed over; nothing waits in a finished ending.
                self?.ending = nil
                return .sound(sound)
            }
        }
    }

    private func removeListener() {
        if let listener {
            NotificationCenter.default.removeObserver(listener)
            self.listener = nil
        }
    }

    /// The audio route changed under a running microphone. Its tap and converter belong to the old device, so it ends plainly.
    private func hardwareChanged() {
        guard let ear, let lost else { return }
        self.lost = nil
        turn += 1
        waiting = false
        // A recording is given up with the device, so its sound is dropped.
        ending = beginClosing(ear, keepingSound: false)
        lost(lostReason)
    }

    private var lostReason: String { Trouble.deviceChanged.errorDescription ?? "I stopped listening because the microphone changed." }

    private nonisolated static func notice(_ ears: Ears) -> @Sendable (Notification) -> Void {
        { [weak ears] _ in
            Task { @MainActor in ears?.hardwareChanged() }
        }
    }

    /// The same for a sound file, to test it without a microphone.
    static func read(_ file: URL) async throws -> String {
        let writer = try await writer(), analyzer = SpeechAnalyzer(modules: [writer])
        async let words = writer.results.reduce(into: "") { if $1.isFinal { $0 += String($1.text.characters) } }
        if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: file)) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
        return try await words
    }

    private static func writer() async throws -> SpeechTranscriber {
        var locale = Locale(identifier: "en-US")
        for wish in Locale.preferredLanguages.map(Locale.init(identifier:)) + [Locale.current] {
            if let known = await SpeechTranscriber.supportedLocale(equivalentTo: wish) { locale = known; break }
        }
        let writer = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let missing = try await AssetInventory.assetInstallationRequest(supporting: [writer]) { try await missing.downloadAndInstall() }
        return writer
    }
}

/// Turns the microphone's sound into the kind wanted next. Runs on the audio thread, one buffer at a time.
private final class Feed: @unchecked Sendable {
    let converter: AVAudioConverter, format: AVAudioFormat
    private let source: AVAudioFormat
    /// Receives each converted piece on the audio thread; it must be quick and thread-safe.
    private let deliver: @Sendable (AVAudioPCMBuffer) -> Void
    /// The person's level for the bar, written once per buffer with no allocation and no hop.
    private let meter: LevelMeter
    private var next: AVAudioPCMBuffer?

    init(converter: AVAudioConverter, source: AVAudioFormat, format: AVAudioFormat, meter: LevelMeter, deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.converter = converter
        self.source = source
        self.format = format
        self.meter = meter
        self.deliver = deliver
    }

    var tap: AVAudioNodeTapBlock { { [self] buffer, _ in push(buffer) } }

    private func push(_ buffer: AVAudioPCMBuffer) {
        let input = buffer.format
        guard buffer.frameLength > 0,
              input.sampleRate == source.sampleRate,
              input.channelCount == source.channelCount,
              input.commonFormat == source.commonFormat,
              input.isInterleaved == source.isInterleaved,
              let room = Sound.room(frames: Int(buffer.frameLength), from: input.sampleRate, to: format.sampleRate),
              let capacity = AVAudioFrameCount(exactly: room),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        next = buffer
        var trouble: NSError?
        converter.convert(to: out, error: &trouble) { [self] _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        if trouble == nil, out.frameLength > 0 {
            if let level = LevelMath.level(of: out) { meter.push(level) }
            deliver(out)
        }
    }
}
