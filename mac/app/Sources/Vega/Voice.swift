import AVFoundation
import os
import VegaKit

/// Microphone and loudspeaker for a live conversation. Both share one engine so voice processing can keep the loudspeaker out of what the microphone hears.
@MainActor final class Voice {
    private(set) var speaking = false
    var onSpeaking: ((Bool) -> Void)?
    /// The microphone could not be repaired after a device change, so the talk must end with this sentence.
    var onTrouble: ((String) -> Void)?

    private let playback = Playback()
    private let playerFormat: AVAudioFormat?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var pieces: Pieces?
    private var heard: (@Sendable (Data) -> Void)?
    private var listener: NSObjectProtocol?
    private var turn = 0
    private var repair: Task<Void, Never>?
    private var repairs = Repairs(3)
    private var repairTurn = 0
    private var tapOn = false
    private var odd: UInt8?
    private var quiet = false
    /// Her live voice cut into 50 ms slices along the player's own timeline: the bar shows the slice heard now.
    private var levels = VoiceLevels()

    init() {
        playerFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)
        // The bar reads her live voice at the player's own position; the Mac's reading voice (Speaker) still uses the meter.
        SoundLevel.voice.source = { [weak self] in self?.heardLevel() }
    }

    /// True sends silence in place of the microphone; the pieces keep coming.
    var muted: Bool {
        get { quiet }
        set {
            quiet = newValue
            pieces?.setMuted(newValue)
            // A muted microphone shows nothing on the bar at once.
            if newValue { SoundLevel.microphone.quiet() }
        }
    }

    /// 16-bit mono 16 kHz, 3200 bytes at a time, from the audio thread, also in silence.
    func start(_ heard: @escaping @Sendable (Data) -> Void) async throws {
        guard engine == nil else { return }
        turn += 1
        let mine = turn
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Ears.Trouble.noMicrophone }
        guard mine == turn else { return }
        SoundLevel.microphone.quiet()
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        let pieces = try install(engine, player, heard, reconnect: false)
        self.engine = engine
        self.player = player
        self.pieces = pieces
        self.heard = heard
        player.play()
        listener = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main, using: Self.notice(self))
    }

    /// 16-bit mono 24 kHz, any length, in order. A leftover odd byte waits for the next call.
    /// Returns whether the sound was handed to the loudspeaker.
    @discardableResult
    func play(_ sound: Data) -> Bool {
        guard engine?.isRunning == true, let player, player.engine != nil, let format = playerFormat else { return false }
        var bytes = Data()
        if let odd { bytes.append(odd) }
        bytes.append(sound)
        if bytes.count % 2 == 1 {
            odd = bytes.removeLast()
        } else {
            odd = nil
        }
        guard bytes.count >= 2 else { return false }
        let frames = AVAudioFrameCount(bytes.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return false }
        buffer.frameLength = frames
        guard let channel = buffer.floatChannelData?[0] else { return false }
        bytes.withUnsafeBytes { raw in
            for i in 0..<Int(frames) {
                let sample = raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                channel[i] = Float(Int16(littleEndian: sample)) / 32768
            }
        }
        // The bar's level comes from what is heard, not from what is handed over: the service sends speech several
        // times faster than it plays. Each piece is laid along the player's timeline in slices of about 50 ms.
        let position = playedFrames()
        levels.forget(before: position ?? 0)
        levels.schedule(pcm: bytes, at: position)
        let (generation, started) = playback.schedule()
        let finish = playback.finish(generation, then: Self.done(self))
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack, completionHandler: finish)
        if !player.isPlaying { player.play() }
        SoundLevel.voice.active = true
        if started { setSpeaking(true) }
        return true
    }

    /// The person interrupts: drop everything not yet played, and be ready for the next sound at once.
    func hush() {
        // Reset first so the completions let go by stop() are already stale.
        playback.reset()
        odd = nil
        levels.flush()
        player?.stop()
        syncSpeaking()
    }

    /// Close the microphone and return everything. Safe to call twice, or while start is still waiting.
    func stop() {
        turn += 1
        repair?.cancel()
        repair = nil
        repairTurn += 1
        playback.reset()
        levels.flush()
        if let listener {
            NotificationCenter.default.removeObserver(listener)
            self.listener = nil
        }
        if tapOn, let engine {
            engine.inputNode.removeTap(onBus: 0)
            tapOn = false
        }
        SoundLevel.microphone.meter.silence()
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        pieces = nil
        heard = nil
        odd = nil
        syncSpeaking()
        SoundLevel.voice.meter.silence()
        SoundLevel.voice.active = false
    }

    private func install(_ engine: AVAudioEngine, _ player: AVAudioPlayerNode, _ heard: @escaping @Sendable (Data) -> Void, reconnect: Bool) throws -> Pieces {
        guard let format = playerFormat else { throw Ears.Trouble.noInput }
        let input = engine.inputNode
        if !input.isVoiceProcessingEnabled { _ = try? input.setVoiceProcessingEnabled(true) }
        // Keep the rest of the Mac's sound at full level; only the echo canceller is wanted.
        input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        let raw = input.outputFormat(forBus: 0)
        guard raw.sampleRate > 0, let pieces = Pieces(input: raw, heard: heard, meter: SoundLevel.microphone.meter) else { throw Ears.Trouble.noInput }
        pieces.setMuted(quiet)
        if reconnect { engine.disconnectNodeOutput(player) }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        // Voice processing starts only when both sides run at one rate; left alone, the loudspeaker side may keep another.
        guard let out = AVAudioFormat(standardFormatWithSampleRate: raw.sampleRate, channels: 2) else { throw Ears.Trouble.noInput }
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: out)
        let frames = AVAudioFrameCount(max(1, (raw.sampleRate / 10).rounded()))
        input.installTap(onBus: 0, bufferSize: frames, format: raw, block: pieces.tap)
        tapOn = true
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            tapOn = false
            throw Ears.cannotStart(error)
        }
        return pieces
    }

    private func hardwareChanged() {
        guard engine != nil else { return }
        repairs = Repairs(3)
        repairSoon()
    }

    private func repairSoon() {
        // Let a storm of route changes settle, then rebuild once; the token drops superseded waits.
        repair?.cancel()
        repairTurn += 1
        let mine = repairTurn
        repair = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, mine == self.repairTurn, self.engine != nil else { return }
            if self.rebuild() { return }
            // onSpeaking may have stopped us or started a new session; do not end one we no longer own.
            guard self.engine != nil else { return }
            if self.repairs.failed() {
                self.repairSoon()
            } else {
                self.stop()
                self.onTrouble?("I stopped listening because the microphone changed and I could not use it again.")
            }
        }
    }

    private func rebuild() -> Bool {
        guard let engine, let player, let heard else { return false }
        playback.reset()
        if tapOn {
            engine.inputNode.removeTap(onBus: 0)
            tapOn = false
        }
        engine.stop()
        player.stop()
        levels.flush()
        syncSpeaking()
        // onSpeaking may have stopped us or started a new session; do not revive an engine we no longer own.
        guard let live = self.engine, live === engine, let livePlayer = self.player, livePlayer === player else { return false }
        do {
            let pieces = try install(engine, player, heard, reconnect: true)
            self.pieces = pieces
            player.play()
            return true
        } catch {
            pieces = nil
            return false
        }
    }

    private func setSpeaking(_ on: Bool) {
        guard speaking != on else { return }
        speaking = on
        if !on {
            // Nothing of hers is heard any more: let go of every scheduled slice, put the player's clock back to
            // zero, and fall silent, so a later answer starts cleanly whether it follows a pause or the last word.
            levels.flush()
            player?.stop()
            SoundLevel.voice.meter.silence()
            SoundLevel.voice.active = false
        }
        onSpeaking?(on)
    }

    private func syncSpeaking() {
        setSpeaking(playback.isSpeaking)
    }

    /// The level of what is heard right now: the slice under the player's own playback frame.
    /// Nil while none of her live voice is being heard, so the Mac's reading voice keeps the shared meter.
    private func heardLevel() -> Double? {
        guard playback.isSpeaking else { return nil }
        guard let position = playedFrames() else { return 0 }
        return levels.level(at: position)
    }

    /// Frames of her voice the player has rendered so far, in the frames of `levels.rate` the slices are cut in.
    /// Nil while it is not playing: `stop()` returns the player's timeline to sample time 0.
    private func playedFrames() -> Int? {
        guard let player, let nodeTime = player.lastRenderTime, let time = player.playerTime(forNodeTime: nodeTime), time.sampleRate > 0 else { return nil }
        let frames = Double(time.sampleTime) * Double(levels.rate) / time.sampleRate
        guard frames.isFinite else { return nil }
        return max(0, Int(frames))
    }

    private nonisolated static func notice(_ voice: Voice) -> @Sendable (Notification) -> Void {
        { [weak voice] _ in
            Task { @MainActor in voice?.hardwareChanged() }
        }
    }

    private nonisolated static func done(_ voice: Voice) -> @Sendable () -> Void {
        { [weak voice] in
            Task { @MainActor in voice?.syncSpeaking() }
        }
    }
}

/// Generations keep completions of thrown-away buffers from changing the current speaking state.
private final class Playback: @unchecked Sendable {
    private struct State { var generation = 0, pending = 0, speaking = false }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    func schedule() -> (Int, Bool) {
        lock.withLock { state in
            let started = !state.speaking
            state.speaking = true
            state.pending += 1
            return (state.generation, started)
        }
    }

    func finish(_ generation: Int, then done: @escaping @Sendable () -> Void) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { [weak self] type in
            guard type == .dataPlayedBack, let self else { return }
            let last = self.lock.withLock { state -> Bool in
                guard state.generation == generation else { return false }
                state.pending = max(0, state.pending - 1)
                guard state.pending == 0, state.speaking else { return false }
                state.speaking = false
                return true
            }
            if last { done() }
        }
    }

    var isSpeaking: Bool { lock.withLock { $0.speaking } }

    func reset() {
        lock.withLock { state in
            state.generation += 1
            state.pending = 0
            state.speaking = false
        }
    }
}

/// Turns any input format into 16 kHz mono Int16, using channel 0 only, and cuts it into 3200-byte pieces. Runs on the audio thread, one buffer at a time.
final class Pieces: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let source: AVAudioFormat
    private let target: AVAudioFormat
    private let heard: @Sendable (Data) -> Void
    private let meter: LevelMeter
    private let mute = OSAllocatedUnfairLock(initialState: false)
    private var scratch: AVAudioPCMBuffer?
    private var line: AVAudioPCMBuffer?
    private var at = 0, total = 0
    private var carry: [UInt8] = []

    init?(input: AVAudioFormat, heard: @escaping @Sendable (Data) -> Void, meter: LevelMeter) {
        guard input.sampleRate > 0,
              let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target) else { return nil }
        self.source = source
        self.target = target
        self.converter = converter
        self.heard = heard
        self.meter = meter
        carry.reserveCapacity(6400)
    }

    var tap: AVAudioNodeTapBlock { { [self] buffer, _ in push(buffer) } }

    func setMuted(_ on: Bool) {
        mute.withLock { $0 = on }
        if on { meter.push(0) }
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        if Int(scratch?.frameCapacity ?? 0) < count {
            scratch = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(count))
        }
        guard let mono = scratch, let dst = mono.floatChannelData?[0] else { return }
        mono.frameLength = AVAudioFrameCount(count)
        guard copyChannel0(buffer, into: dst, count) else { return }
        let room = AVAudioFrameCount(Double(count) * 16000 / source.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { return }
        at = 0
        total = count
        var trouble: NSError?
        // A pull can ask for less than a long tap; give it slices so the tail is not dropped.
        converter.convert(to: out, error: &trouble) { [self] asked, status in
            let left = total - at
            guard left > 0, asked > 0, let mono = scratch, let from = mono.floatChannelData?[0] else {
                status.pointee = .noDataNow
                return nil
            }
            let take = min(left, Int(asked))
            if at == 0, take == total {
                at += take
                status.pointee = .haveData
                return mono
            }
            if Int(line?.frameCapacity ?? 0) < take {
                line = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(take))
            }
            guard let slice = line, let to = slice.floatChannelData?[0] else {
                status.pointee = .noDataNow
                return nil
            }
            slice.frameLength = AVAudioFrameCount(take)
            to.update(from: from + at, count: take)
            at += take
            status.pointee = .haveData
            return slice
        }
        guard trouble == nil, out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return }
        let bytes = Int(out.frameLength) * MemoryLayout<Int16>.size
        // Ask the mute afresh right before anything leaves, never from a reading taken before the conversion:
        // nothing said at the moment of muting goes out, and a muted microphone shows 0.
        let quiet = mute.withLock { $0 }
        if quiet {
            carry.append(contentsOf: repeatElement(0 as UInt8, count: bytes))
        } else {
            samples.withMemoryRebound(to: UInt8.self, capacity: bytes) { p in
                carry.append(contentsOf: UnsafeBufferPointer(start: p, count: bytes))
            }
        }
        // The person's level for the bar: a plain sum over the mono samples, no allocation, nothing kept.
        meter.push(quiet ? 0 : LevelMath.level(rms: LevelMath.rms(dst, count: count)))
        while carry.count >= 3200 {
            heard(Data(carry[0..<3200]))
            carry.removeFirst(3200)
        }
    }

    private func copyChannel0(_ buffer: AVAudioPCMBuffer, into dst: UnsafeMutablePointer<Float>, _ count: Int) -> Bool {
        let format = buffer.format
        let stride = format.isInterleaved ? Int(format.channelCount) : 1
        switch format.commonFormat {
        case .pcmFormatFloat32:
            guard let p = buffer.floatChannelData?[0] else { return false }
            for i in 0..<count { dst[i] = p[i * stride] }
        case .pcmFormatInt16:
            guard let p = buffer.int16ChannelData?[0] else { return false }
            for i in 0..<count { dst[i] = Float(p[i * stride]) / 32768 }
        case .pcmFormatInt32:
            guard let p = buffer.int32ChannelData?[0] else { return false }
            for i in 0..<count { dst[i] = Float(p[i * stride]) / 2147483648 }
        default:
            return false
        }
        return true
    }
}
