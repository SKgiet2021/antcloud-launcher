import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import Testing
import VegaKit
@testable import Vega

// MARK: Sound level maths

@Test func aLevelMapsQuietToZeroAndLoudToFull() {
    #expect(LevelMath.floorDB == -50)
    #expect(LevelMath.ceilingDB == -6)
    #expect(LevelMath.level(decibels: -50) == 0)
    #expect(LevelMath.level(decibels: -6) == 1)
    #expect(LevelMath.level(decibels: -28) == 0.5)
    #expect(LevelMath.level(decibels: -80) == 0)
    #expect(LevelMath.level(decibels: 0) == 1)
    #expect(LevelMath.level(decibels: .nan) == 0)
    #expect(LevelMath.level(rms: 0) == 0)
    #expect(LevelMath.level(rms: -1) == 0)
    #expect(LevelMath.level(rms: 1) == 1)
    // Half of full scale is -6 dB, the ceiling.
    #expect(LevelMath.level(rms: 0.5) > 0.99)
    // A tiny signal under the floor is silence.
    #expect(LevelMath.level(rms: 0.001) == 0)
}

@Test func rmsAndPcmAreReadWithoutLosingFullScale() {
    let wave: [Float] = [1, -1, 1, -1]
    #expect(wave.withUnsafeBufferPointer { LevelMath.rms($0.baseAddress!, count: $0.count) } == 1)
    let quiet: [Float] = [0.25, -0.25, 0.25, -0.25]
    #expect(abs(quiet.withUnsafeBufferPointer { LevelMath.rms($0.baseAddress!, count: $0.count) } - 0.25) < 1e-9)
    #expect(quiet.withUnsafeBufferPointer { LevelMath.rms($0.baseAddress!, count: 0) } == 0)

    // 16-bit PCM: full swing is full scale, zeros are silent, and an odd trailing byte is ignored.
    var loud = Data()
    for _ in 0..<8 {
        withUnsafeBytes(of: Int16(32767).littleEndian) { loud.append(contentsOf: $0) }
        withUnsafeBytes(of: Int16(-32768).littleEndian) { loud.append(contentsOf: $0) }
    }
    #expect(LevelMath.level(pcm: loud) == 1)
    #expect(LevelMath.level(pcm: Data(repeating: 0, count: 16)) == 0)
    #expect(LevelMath.level(pcm: Data()) == 0)
    #expect(LevelMath.level(pcm: Data([0x01])) == 0)

    var half = Data()
    for _ in 0..<8 { withUnsafeBytes(of: Int16(16384).littleEndian) { half.append(contentsOf: $0) } }
    #expect(abs(LevelMath.level(pcm: half) - LevelMath.level(rms: 0.5)) < 1e-6)
}

@Test func anAudioBufferGivesItsLevelInAnyFormatTheTapsUse() throws {
    let floatFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let float = try #require(AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: 1000))
    float.frameLength = 1000
    for i in 0..<1000 { float.floatChannelData![0][i] = i % 2 == 0 ? 0.5 : -0.5 }
    let fromFloat = try #require(LevelMath.level(of: float))
    #expect(abs(fromFloat - LevelMath.level(rms: 0.5)) < 1e-6)

    let shortFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
    let short = try #require(AVAudioPCMBuffer(pcmFormat: shortFormat, frameCapacity: 1000))
    short.frameLength = 1000
    for i in 0..<1000 { short.int16ChannelData![0][i] = i % 2 == 0 ? 16384 : -16384 }
    let fromShort = try #require(LevelMath.level(of: short))
    #expect(abs(fromShort - fromFloat) < 1e-6)

    let empty = try #require(AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: 10))
    empty.frameLength = 0
    #expect(LevelMath.level(of: empty) == nil)
}

@Test func theFollowerRisesFastAndFallsSlow() {
    // After one attack time the gap is closed by about 63%.
    let up = LevelMath.follow(0, toward: 1, dt: LevelMath.attack)
    #expect(abs(up - (1 - exp(-1))) < 1e-9)
    // Falling is slower than rising.
    let down = LevelMath.follow(1, toward: 0, dt: LevelMath.attack)
    #expect(down > 1 - up)
    #expect(up > 1 - down)
    // Closer to the target as a longer step passes.
    #expect(LevelMath.follow(0.2, toward: 0.9, dt: 0.1) > LevelMath.follow(0.2, toward: 0.9, dt: 0.05))
    // Never leaves 0...1, whatever the reading; a long step settles on the target exactly.
    #expect(LevelMath.follow(0.5, toward: 5, dt: 1) == 1)
    #expect(LevelMath.follow(0.5, toward: -3, dt: 60) == 0)
    #expect(LevelMath.follow(0.5, toward: -3, dt: 1) < 0.02)
    #expect(LevelMath.follow(0.5, toward: 1, dt: 0) == 0.5)
    #expect(LevelMath.follow(0.5, toward: 1, dt: .nan) == 0.5)
    // A silent target settles to an exact zero.
    #expect(LevelMath.follow(0.0004, toward: 0, dt: 0.05) == 0)
    #expect(LevelMath.clamp(.nan) == 0)
}

@Test func theMacVoicePulseStaysGentleAndGrowsWithTheWords() {
    #expect(LevelMath.speechPulse(characters: 0) == 0.38)
    #expect(LevelMath.speechPulse(characters: -5) == 0.38)
    #expect(LevelMath.speechPulse(characters: 3) < LevelMath.speechPulse(characters: 10))
    #expect(LevelMath.speechPulse(characters: 10) < 0.8)
    #expect(LevelMath.speechPulse(characters: 1_000_000) <= 0.8)
    #expect(LevelMath.speechPulse(characters: 4) > 0.38)
}

// MARK: SoundLevel

@Test @MainActor func aSoundLevelFollowsItsMeterUpQuicklyAndDownSlowly() {
    let sound = SoundLevel()
    #expect(sound.level == 0)
    #expect(sound.history.count == WaveMath.half)
    #expect(sound.history.allSatisfy { $0 == 0 })

    let start = ContinuousClock.now
    sound.meter.push(1)
    sound.tick(at: start)
    let first = sound.level
    #expect(first > 0.5 && first < 0.7)
    #expect(sound.history.first == first)

    sound.tick(at: start + .milliseconds(50))
    #expect(sound.level > first)

    // Now the room goes quiet: one step falls far less than the first step rose.
    let peak = sound.level
    sound.meter.push(0)
    sound.tick(at: start + .milliseconds(100))
    let fallen = peak - sound.level
    #expect(sound.level > 0.4 * peak)
    #expect(fallen < first)

    // Back to silence at once.
    sound.quiet()
    #expect(sound.level == 0)
    #expect(sound.history.allSatisfy { $0 == 0 })
    #expect(sound.meter.read() == 0)
}

@Test @MainActor func aMutedMicrophoneShowsZero() throws {
    let input = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let meter = LevelMeter()
    let heard: @Sendable (Data) -> Void = { _ in }
    let made = Pieces(input: input, heard: heard, meter: meter)
    let pieces = try #require(made)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4800))
    buffer.frameLength = 4800
    for i in 0..<4800 { buffer.floatChannelData![0][i] = i % 2 == 0 ? 0.5 : -0.5 }

    pieces.push(buffer)
    #expect(meter.read() > 0.9)

    // Muting clears the reading at once and every later buffer reads 0.
    pieces.setMuted(true)
    #expect(meter.read() == 0)
    pieces.push(buffer)
    #expect(meter.read() == 0)

    pieces.setMuted(false)
    pieces.push(buffer)
    #expect(meter.read() > 0.9)

    // The same through Voice: muting the live talk silences the bar's microphone level.
    SoundLevel.microphone.quiet()
    SoundLevel.microphone.meter.push(0.9)
    SoundLevel.microphone.tick()
    #expect(SoundLevel.microphone.level > 0)
    let voice = Voice()
    voice.muted = true
    #expect(SoundLevel.microphone.level == 0)
    #expect(SoundLevel.microphone.meter.read() == 0)
    voice.muted = false
    SoundLevel.microphone.quiet()
}

@Test @MainActor func aMeteredVoiceBufferFeedsVegasLevel() {
    let sound = SoundLevel()
    sound.meter.push(LevelMath.level(pcm: Data(repeating: 0, count: 64)))
    sound.tick()
    #expect(sound.level == 0)
    var loud = Data()
    for _ in 0..<32 { withUnsafeBytes(of: Int16(20000).littleEndian) { loud.append(contentsOf: $0) } }
    sound.meter.push(LevelMath.level(pcm: loud))
    let start = ContinuousClock.now
    for i in 1...10 { sound.tick(at: start + .milliseconds(50 * i)) }
    #expect(sound.level > 0.8)
    sound.quiet()
    #expect(sound.level == 0)
}

@MainActor private final class Reading {
    var value: Double?
}

@Test @MainActor func herLiveVoiceLevelComesFromItsSourceAndOthersFromTheMeter() {
    let sound = SoundLevel()
    sound.meter.push(0.2)
    sound.tick()
    #expect(sound.level > 0)
    sound.quiet()

    // A source with a reading takes over from the meter: her live voice reports the slice under the player's frame.
    let reading = Reading()
    reading.value = 0.8
    sound.source = { reading.value }
    let start = ContinuousClock.now
    for i in 1...6 { sound.tick(at: start + .milliseconds(50 * i)) }
    #expect(sound.level > 0.6)

    // A gap between pieces: the source shows nothing, even though the meter still holds an older loud reading.
    sound.meter.push(1)
    reading.value = 0
    for i in 7...44 { sound.tick(at: start + .milliseconds(50 * i)) }
    #expect(sound.level == 0)

    // No opinion from the source: the shared meter speaks again, as for the Mac's reading voice (Speaker).
    reading.value = nil
    for i in 45...50 { sound.tick(at: start + .milliseconds(50 * i)) }
    #expect(sound.level > 0.5)
    sound.source = nil
    sound.quiet()
}

// MARK: Voice heard in its own time

/// PCM for tests: `framesPerSlice` frames per slice, alternating +a and -a at the slice's amplitude, 16-bit little-endian.
private func pcm(amplitudes: [Int16], framesPerSlice: Int) -> Data {
    var data = Data()
    for amplitude in amplitudes {
        for i in 0..<framesPerSlice {
            let sample = i % 2 == 0 ? amplitude : -amplitude
            withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) }
        }
    }
    return data
}

/// The raw level a slice of alternating samples at `amplitude` gives.
private func heard(_ amplitude: Int16) -> Double {
    LevelMath.level(rms: Double(amplitude) / 32768)
}

@Test func voiceSlicesAreFiftyMillisecondsAtTheVoicesOwnRate() {
    let levels = VoiceLevels()
    #expect(levels.rate == 24_000)
    #expect(levels.sliceFrames == 1_200)
    #expect(abs(Double(levels.sliceFrames) / Double(levels.rate) - 0.05) < 1e-9)
    #expect(levels.slices.isEmpty && levels.end == 0)
    #expect(levels.level(at: 0) == 0)
    #expect(levels.level(at: -5) == 0)

    // A piece that does not end on a slice boundary gets a shorter last slice.
    var odd = VoiceLevels(rate: 10, sliceFrames: 4)
    let piece = pcm(amplitudes: [Int16(1000)], framesPerSlice: 10)
    #expect(odd.schedule(pcm: piece, at: nil) == 0..<10)
    #expect(odd.slices.map(\.start) == [0, 4, 8])
    #expect(odd.slices.map(\.end) == [4, 8, 10])
    #expect(odd.slices.allSatisfy { abs($0.level - heard(1000)) < 1e-9 })
    #expect(odd.level(at: 9) == odd.level(at: 0))
    #expect(odd.level(at: 10) == 0)
    // An empty piece changes nothing.
    #expect(odd.schedule(pcm: Data(), at: nil) == 10..<10)
    #expect(odd.schedule(levels: [], at: nil) == 10..<10)
}

@Test func fiveSecondsDeliveredAtOnceIsHeardInItsOwnTime() {
    // Five seconds at 24 kHz: 100 slices of 50 ms, all handed over in one call.
    let pattern: [Int16] = [400, 1200, 3600, 10800, 30000]
    let whole = pcm(amplitudes: (0..<100).map { pattern[$0 % pattern.count] }, framesPerSlice: 1200)
    #expect(whole.count == 240_000)
    var levels = VoiceLevels()
    #expect(levels.schedule(pcm: whole, at: nil) == 0..<120_000)
    #expect(levels.slices.count == 100)
    #expect(levels.end == 120_000)

    // At frame zero only the first 50 ms is heard, not what was delivered last.
    #expect(abs(levels.level(at: 0) - heard(pattern[0])) < 1e-9)
    #expect(abs(levels.level(at: 2_400) - heard(pattern[2])) < 1e-9)
    #expect(abs(levels.level(at: 60_000) - heard(pattern[50 % pattern.count])) < 1e-9)
    // Every slice is heard in turn across its 50 ms, and the wave never runs ahead of the player.
    for k in 0..<100 {
        let want = heard(pattern[k % pattern.count])
        #expect(levels.slices[k].start == k * 1_200 && levels.slices[k].end == (k + 1) * 1_200)
        #expect(abs(levels.level(at: k * 1_200) - want) < 1e-9)
        #expect(abs(levels.level(at: k * 1_200 + 600) - want) < 1e-9)
        #expect(abs(levels.level(at: k * 1_200 + 1_199) - want) < 1e-9)
    }
    // Past the end of the sound there is nothing to show.
    #expect(levels.level(at: 120_000) == 0)
    #expect(levels.level(at: 300_000) == 0)
    // Letting go of what was played keeps the future slices in step.
    levels.forget(before: 60_000)
    #expect(levels.slices.first?.start == 60_000)
    #expect(levels.level(at: 30_000) == 0)
    #expect(abs(levels.level(at: 60_000) - heard(pattern[50 % pattern.count])) < 1e-9)
    #expect(abs(levels.level(at: 119_999) - heard(pattern[99 % pattern.count])) < 1e-9)
}

@Test func anInterruptionDropsEverythingAtOnce() {
    let pattern: [Int16] = [600, 2400, 9600, 24000]
    let whole = pcm(amplitudes: (0..<20).map { pattern[$0 % pattern.count] }, framesPerSlice: 1200)
    var levels = VoiceLevels()
    #expect(levels.schedule(pcm: whole, at: nil) == 0..<24_000)
    #expect(abs(levels.level(at: 6_000) - heard(pattern[5 % pattern.count])) < 1e-9)

    // The person interrupts in the middle: what was scheduled is gone and shows nothing at once.
    levels.flush()
    #expect(levels.slices.isEmpty)
    #expect(levels.end == 0)
    #expect(levels.level(at: 0) == 0)
    #expect(levels.level(at: 6_000) == 0)
    #expect(levels.level(at: 23_999) == 0)

    // The next answer starts a new timeline at zero and is heard in its own time.
    let next = pcm(amplitudes: [Int16(1000), Int16(9000), Int16(27000)], framesPerSlice: 1200)
    #expect(levels.schedule(pcm: next, at: nil) == 0..<3_600)
    #expect(abs(levels.level(at: 0) - heard(1000)) < 1e-9)
    #expect(abs(levels.level(at: 1_199) - heard(1000)) < 1e-9)
    #expect(abs(levels.level(at: 1_200) - heard(9000)) < 1e-9)
    #expect(abs(levels.level(at: 2_400) - heard(27000)) < 1e-9)
    #expect(levels.level(at: 3_600) == 0)
    #expect(levels.level(at: 4_800) == 0)
}

@Test func aGapBetweenPiecesIsSilenceAndTheWaveStaysInStep() {
    var levels = VoiceLevels()
    // Piece one: 0.5 s (10 slices) from frame 0.
    let one = pcm(amplitudes: Array(repeating: Int16(8000), count: 10), framesPerSlice: 1200)
    #expect(levels.schedule(pcm: one, at: nil) == 0..<12_000)

    // Piece two arrives while piece one is still queued (the player is at frame 6 000): it follows on directly.
    let two = pcm(amplitudes: [Int16(2000), Int16(16000)], framesPerSlice: 1200)
    #expect(levels.schedule(pcm: two, at: 6_000) == 12_000..<14_400)
    #expect(abs(levels.level(at: 11_999) - heard(8000)) < 1e-9)
    #expect(abs(levels.level(at: 12_000) - heard(2000)) < 1e-9)
    #expect(abs(levels.level(at: 13_200) - heard(16000)) < 1e-9)
    #expect(levels.level(at: 14_400) == 0)

    // Piece three arrives after the queue ran dry: the player has played on to frame 30 000 in silence.
    let three = pcm(amplitudes: [Int16(500), Int16(5000)], framesPerSlice: 1200)
    #expect(levels.schedule(pcm: three, at: 30_000) == 30_000..<32_400)
    #expect(levels.level(at: 14_400) == 0)
    #expect(levels.level(at: 20_000) == 0)
    #expect(levels.level(at: 29_999) == 0)
    #expect(abs(levels.level(at: 30_000) - heard(500)) < 1e-9)
    #expect(abs(levels.level(at: 31_200) - heard(5000)) < 1e-9)
    #expect(levels.level(at: 32_400) == 0)

    // The same with slices given directly: a queued piece is placed after the queue, a dry one at the player's frame.
    var direct = VoiceLevels(rate: 8, sliceFrames: 4)
    #expect(direct.schedule(levels: [0.4, 0.5], at: nil) == 0..<8)
    #expect(direct.schedule(levels: [0.6], at: 6) == 8..<12)
    #expect(direct.schedule(levels: [0.7], at: 20) == 20..<24)
    #expect(direct.level(at: 0) == 0.4)
    #expect(direct.level(at: 4) == 0.5)
    #expect(direct.level(at: 8) == 0.6)
    #expect(direct.level(at: 12) == 0)
    #expect(direct.level(at: 19) == 0)
    #expect(direct.level(at: 20) == 0.7)
    #expect(direct.level(at: 23) == 0.7)
    #expect(direct.level(at: 24) == 0)
}

@Test func aSecondAnswerAfterTheFirstStartsCleanly() {
    var levels = VoiceLevels(rate: 8, sliceFrames: 4)
    #expect(levels.schedule(levels: [0.8, 0.6], at: nil) == 0..<8)
    #expect(levels.level(at: 2) == 0.8)
    #expect(levels.level(at: 6) == 0.6)
    #expect(levels.level(at: 8) == 0)

    // The first answer was heard to its end: the played slices are let go and never show again.
    levels.forget(before: 8)
    #expect(levels.slices.isEmpty)
    #expect(levels.level(at: 6) == 0)
    #expect(levels.level(at: 8) == 0)

    // A second answer after a pause starts where the player is now, not on top of the first.
    #expect(levels.schedule(levels: [0.3, 0.9], at: 16) == 16..<24)
    #expect(levels.level(at: 12) == 0)
    #expect(levels.level(at: 16) == 0.3)
    #expect(levels.level(at: 20) == 0.9)
    #expect(levels.level(at: 24) == 0)
    #expect(levels.level(at: 4) == 0)

    // If the player was stopped in between (its clock back at zero), the same answer starts at frame zero.
    levels.flush()
    #expect(levels.end == 0)
    #expect(levels.schedule(levels: [0.3, 0.9], at: nil) == 0..<8)
    #expect(levels.level(at: 0) == 0.3)
    #expect(levels.level(at: 4) == 0.9)
    #expect(levels.level(at: 16) == 0)

    // Forgetting keeps slices that are still ahead.
    var kept = VoiceLevels(rate: 8, sliceFrames: 4)
    kept.schedule(levels: [0.1, 0.2, 0.3, 0.4], at: nil)
    kept.forget(before: 8)
    #expect(kept.slices.map(\.start) == [8, 12])
    #expect(kept.level(at: 8) == 0.3)
    #expect(kept.level(at: 12) == 0.4)
    kept.forget(before: 0)
    #expect(kept.slices.count == 2)
    kept.forget(before: 100)
    #expect(kept.slices.isEmpty)
}

// MARK: Waveform

@Test func theWaveformHasAnEvenCountOfMirroredBars() {
    #expect((24...32).contains(WaveMath.bars))
    #expect(WaveMath.bars % 2 == 0)
    #expect(WaveMath.half * 2 == WaveMath.bars)
    #expect(WaveMath.totalWidth > 60 && WaveMath.totalWidth < 130)

    let history: [Double] = [0.9, 0.2, 0.7, 0.1, 0.5, 0.3, 0.8, 0.4, 0.6, 0.15, 0.75, 0.25]
    let heights = WaveMath.heights(history)
    #expect(heights.count == WaveMath.bars)
    for i in 0..<WaveMath.bars {
        #expect(heights[i] == heights[WaveMath.bars - 1 - i])
    }
    // The newest reading sits beside the middle, the oldest at the edge.
    #expect(heights[WaveMath.half - 1] == 0.9)
    #expect(heights[WaveMath.half] == 0.9)
    #expect(heights[0] == 0.25)
    #expect(heights[WaveMath.bars - 1] == 0.25)
}

@Test func aSilentWaveformIsACalmThinLine() {
    let silent = WaveMath.heights(Array(repeating: 0, count: WaveMath.half))
    #expect(silent.allSatisfy { WaveMath.pointHeight($0) == WaveMath.least })
    #expect(WaveMath.pointHeight(0) == WaveMath.least)
    #expect(WaveMath.pointHeight(1) == WaveMath.most)
    #expect(WaveMath.pointHeight(0.5) > WaveMath.least && WaveMath.pointHeight(0.5) < WaveMath.most)
    #expect(WaveMath.pointHeight(2) == WaveMath.most)
    #expect(WaveMath.pointHeight(-1) == WaveMath.least)
    #expect(WaveMath.pointHeight(.nan) == WaveMath.least)
    #expect(WaveMath.least > 0 && WaveMath.least < 4)
    // A missing history or wild values still draw a safe shape.
    #expect(WaveMath.heights([]).allSatisfy { $0 == 0 })
    #expect(WaveMath.halfHeights([5, -2, .nan]).allSatisfy { $0 >= 0 && $0 <= 1 })
    #expect(WaveMath.halfHeights([1, 0, 0]).last == 1)
}

// MARK: Eyes

@Test func eyesBlinkAtIrregularNaturalTimes() {
    // Blinks are seconds apart and vary with the random draw.
    let idleEarly = EyeMath.blinkDelay(random: 0, thinking: false)
    let idleLate = EyeMath.blinkDelay(random: 1, thinking: false)
    #expect(idleEarly >= 2 && idleEarly < 3)
    #expect(idleLate > 5 && idleLate <= 7)
    #expect(EyeMath.blinkDelay(random: 0.37, thinking: false) != EyeMath.blinkDelay(random: 0.62, thinking: false))
    #expect(EyeMath.blinkDelay(random: 0.5, thinking: true) < EyeMath.blinkDelay(random: 0.5, thinking: false))
    #expect(EyeMath.blinkDelay(random: 9, thinking: false) == idleLate)
    #expect(EyeMath.blinkDelay(random: -4, thinking: true) > 1)
    #expect(EyeMath.isDoubleBlink(random: 0.05))
    #expect(!EyeMath.isDoubleBlink(random: 0.5))
    #expect(EyeMath.wanderDelay(random: 0) >= 2 && EyeMath.wanderDelay(random: 1) <= 6)
    #expect(EyeMath.swayDelay(random: 0) > 0.5 && EyeMath.swayDelay(random: 1) < 1.3)
}

@Test func idleGlancesAndWorkSwayStaySmall() {
    for r in [0.0, 0.25, 0.5, 0.75, 1.0] {
        let w = EyeMath.wander(randomX: r, randomY: 1 - r)
        #expect(abs(w.x) <= 0.55 + 1e-9)
        #expect(abs(w.y) <= 0.32 + 1e-9)
        #expect(abs(EyeMath.sway(random: r)) <= 0.75 + 1e-9)
    }
    #expect(EyeMath.wander(randomX: 0.5, randomY: 0.5) == .zero)
    #expect(EyeMath.sway(random: 0.5) == 0)
    #expect(EyeMath.wander(randomX: .nan, randomY: .infinity) == CGPoint(x: -0.55, y: -0.32))
}

@Test func lookingUpWideningNarrowingAndSquintingEachHaveTheirOwnLook() {
    let idle = EyeMath.height(.idle)
    #expect(EyeMath.height(.listening) > idle)
    #expect(EyeMath.height(.thinking) < idle)
    #expect(EyeMath.height(.happy) < idle * 0.6)
    #expect(EyeMath.height(.failed) < EyeMath.height(.worried))
    #expect(EyeMath.height(.worried) < idle)

    // Thinking narrows the eyes and looks up, with the negative y for up.
    #expect(EyeMath.look(.thinking).y < -0.5)
    // Listening looks gently up and straight ahead.
    #expect(abs(EyeMath.look(.listening).x) < 0.1)
    // Typing looks right, toward the text field beside the eyes.
    #expect(EyeMath.look(.typing).x > 0.6)
    // Working follows left and right with the sway.
    #expect(EyeMath.look(.working, sway: 1).x > 0.4)
    #expect(EyeMath.look(.working, sway: -1).x < -0.4)
    // Failure looks down; worry leans the inner corners up.
    #expect(EyeMath.look(.failed).y > 0.2)
    #expect(EyeMath.tilt(.worried, left: true) < 0)
    #expect(EyeMath.tilt(.worried, left: false) > 0)
    #expect(EyeMath.tilt(.failed, left: true) < EyeMath.tilt(.worried, left: true))
    #expect(EyeMath.tilt(.idle, left: true) == 0)
    #expect(EyeMath.tilt(.happy, left: false) == 0)
}

@Test func pupilsNeverLeaveTheWhiteOfAnEye() {
    // A wild look is held at the edge of the eye.
    let wide = EyeMath.pupilOffset(look: CGPoint(x: 9, y: -9), eye: CGSize(width: 19, height: 28))
    #expect(wide.width <= 4.0 + 1e-9)
    #expect(wide.height >= -8.5 - 1e-9)
    #expect(wide.width > 3.5 && wide.height < -8)
    #expect(EyeMath.pupilOffset(look: .zero, eye: CGSize(width: 19, height: 28)) == .zero)

    for mood in [EyeMood.idle, .listening, .thinking, .speaking, .working, .typing, .happy, .worried, .failed] {
        let eye = CGSize(width: EyeMath.width(mood), height: EyeMath.height(mood))
        for look in [CGPoint(x: 1, y: 1), CGPoint(x: -1, y: -1), CGPoint(x: 3, y: -2), .zero, CGPoint(x: CGFloat.nan, y: CGFloat.infinity)] {
            let offset = EyeMath.pupilOffset(look: look, eye: eye)
            #expect(abs(offset.width) <= max(0, (eye.width - EyeMath.pupil) / 2))
            #expect(abs(offset.height) <= max(0, (eye.height - EyeMath.pupil) / 2))
        }
    }
}

@Test func thePointersGazeAndTheEyesOwnLookAddUpAndStayInRange() {
    let sum = EyeMath.add(CGPoint(x: 0.8, y: -0.7), CGPoint(x: 0.6, y: -0.75))
    #expect(sum.x == 1)
    #expect(sum.y == -1)
    #expect(EyeMath.add(CGPoint(x: -0.5, y: 0.25), CGPoint(x: 0, y: 0.1)) == CGPoint(x: -0.5, y: 0.35))
    #expect(EyeMath.add(CGPoint(x: .nan, y: 0.2), CGPoint(x: 0.3, y: .infinity)) == CGPoint(x: 0.3, y: 0.2))
}

// MARK: Edge light

@Test func theStateLightSaysOneThingPerStateAndNeverFlashes() {
    for state in BarState.allCases {
        let spec = state.light
        #expect(spec.fps >= 0 && spec.fps <= 30)
        if state == .idle {
            #expect(spec.base == 0 && spec.glow == 0 && spec.speed == 0 && spec.breathe == 0)
            #expect(spec.colors.isEmpty)
        } else {
            #expect(spec.base > 0 && spec.glow > 0)
            #expect(!spec.colors.isEmpty)
        }
    }
    // Listening breathes in mint and grows with the microphone level; speaking grows with Vega's voice.
    let listening = BarState.listening.light
    #expect(listening.speed == 0 && listening.breathe > 0 && listening.gain > 0)
    #expect(listening.colors == [BarPalette.mintInk])
    let speaking = BarState.speaking.light
    #expect(speaking.gain > 0 && speaking.speed > 0)
    // Thinking and working travel; working runs from mint toward blue.
    let thinking = BarState.thinking.light
    #expect(thinking.speed > 0 && thinking.colors.count == 2)
    #expect(thinking.colors[0] != thinking.colors[1])
    let working = BarState.working.light
    #expect(working.speed > thinking.speed && working.colors.count == 2)
    #expect(working.colors.first == BarPalette.mintInk)
    #expect(working.colors.last == BarPalette.blueInk)
    // Asking is amber, done is green, failure is red.
    #expect(BarState.asking.light.colors == [BarPalette.amberInk])
    #expect(BarState.done.light.colors == [BarPalette.greenInk])
    #expect(BarState.failed.light.colors == [BarPalette.redInk])
    #expect(BarState.asking.light.breathe > 0)
    #expect(BarState.done.light.speed == 0 && BarState.done.light.breathe == 0)
}

@Test func lightOpacityBreathesSlowlyAndGrowsWithTheVoice() {
    let listening = BarState.listening.light
    for time in [0.0, 0.3, 1.1, 2.7, 100.0] {
        for level in [0.0, 0.4, 1.0, 3.0] {
            let opacity = LightMath.opacity(spec: listening, time: time, level: level)
            let glow = LightMath.glowOpacity(spec: listening, time: time, level: level)
            #expect(opacity >= 0 && opacity <= 1)
            #expect(glow >= 0 && glow <= 1)
        }
    }
    // More voice, more light.
    #expect(LightMath.opacity(spec: listening, time: 0.4, level: 0.9) > LightMath.opacity(spec: listening, time: 0.4, level: 0.1))
    // The breath is slow: less than half a turn in a second, so it can never read as flashing.
    let period = 1 / LightMath.breathRate
    #expect(period > 2.5 && period < 4)
    #expect(LightMath.opacity(spec: listening, time: period / 4, level: 0) > LightMath.opacity(spec: listening, time: 0, level: 0))
    #expect(abs(LightMath.opacity(spec: listening, time: period, level: 0.3) - LightMath.opacity(spec: listening, time: 0, level: 0.3)) < 1e-9)
    // The amplitude of the breath is the share the spec names.
    let base = LightMath.opacity(spec: listening, time: 0, level: 0)
    let peak = LightMath.opacity(spec: listening, time: period / 4, level: 0)
    #expect(abs(peak / base - (1 + listening.breathe)) < 1e-9)
}

@Test func theCometTravelsAndTheDoneSweepLastsAboutASecond() {
    let working = BarState.working.light
    #expect(LightMath.angle(spec: working, time: 0) == 0)
    #expect(abs(LightMath.angle(spec: working, time: 0.5) - working.speed * 180) < 1e-9)
    // Slower than a turn a second: a calm travel across the edge.
    #expect(working.speed > 0 && working.speed < 1)
    #expect(BarState.thinking.light.speed > 0 && BarState.thinking.light.speed < working.speed)
    #expect(LightMath.angle(spec: working, time: .nan) == 0)
    for step in 0...20 {
        let angle = LightMath.angle(spec: working, time: Double(step) * 38.9)
        #expect(angle >= -360 && angle <= 360)
    }

    // The green sweep runs once and is over in about a second.
    #expect(LightMath.sweepSeconds >= 0.8 && LightMath.sweepSeconds <= 1.6)
    #expect(LightMath.sweep(elapsed: 0) == 0)
    #expect(LightMath.sweep(elapsed: -1) == 0)
    #expect(abs(LightMath.sweep(elapsed: LightMath.sweepSeconds / 2) - 0.5) < 1e-9)
    #expect(LightMath.sweep(elapsed: LightMath.sweepSeconds) == 1)
    #expect(LightMath.sweep(elapsed: 30) == 1)
    #expect(LightMath.sweep(elapsed: .nan) == 0)
}

// MARK: Steps

@Test func theStepIconFollowsTheKindOfStepInTheWords() {
    // Pointer.
    for text in ["Click the search box", "Double-click the Steam icon", "Right-click the file", "Scroll down", "Drag the window to the left", "Hover over the button"] {
        #expect(StepKind.of(text) == .pointer, "\(text)")
    }
    // Keyboard.
    for text in ["Type the address in the browser", "Press Enter", "Press win", "Type the code"] {
        #expect(StepKind.of(text) == .keyboard, "\(text)")
    }
    // Window.
    for text in ["Open Settings", "Open the Display page", "Switch on Night light", "Close Settings", "Minimize the window", "Open Steam"] {
        #expect(StepKind.of(text) == .window, "\(text)")
    }
    // Folder.
    for text in ["Save the file to the Downloads folder", "Open the Documents folder", "Rename the folder", "Copy the file"] {
        #expect(StepKind.of(text) == .folder, "\(text)")
    }
    // Sound.
    for text in ["Turn the volume down", "Mute the sound", "Pause the song", "Set the volume to 30"] {
        #expect(StepKind.of(text) == .sound, "\(text)")
    }
    // Web.
    for text in ["Search the web for train times", "Open youtube.com in the browser", "Open the website"] {
        #expect(StepKind.of(text) == .web, "\(text)")
    }
    // Look, and anything unknown.
    for text in ["Look closer at the code", "Find Anna Berg", "Read the result", "Wait 2 seconds", "Looking at your PC", "Carrying on", "Thinking", ""] {
        #expect(StepKind.of(text) == .look, "\(text)")
    }
    // Case does not matter.
    #expect(StepKind.of("CLICK THE BUTTON") == .pointer)
    // Every kind has its own symbol.
    #expect(Set(StepKind.allCases.map(\.symbol)).count == StepKind.allCases.count)
    #expect(StepKind.allCases.allSatisfy { !$0.name.isEmpty })
}

@Test @MainActor func everySymbolTheBarAsksForExists() {
    let names = StepKind.allCases.map(\.symbol) + ["waveform.badge.mic", "mic", "mic.slash", "waveform", "chevron.down", "checkmark", "xmark", "ellipsis"]
    for name in names {
        #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
    }
}

@Test func finishedStepsTickAndTheRunningStepDoesNot() {
    let steps = ["Open Settings", "Open the Display page", "Switch on Night light"]
    // Once the task is over, every step has its tick.
    for i in steps.indices {
        #expect(StepMarks.mark(index: i, count: steps.count, refused: false, running: false) == .done)
    }
    // While it runs, only the last step is still current; the ones before tick.
    #expect(StepMarks.mark(index: 0, count: 3, refused: false, running: true) == .done)
    #expect(StepMarks.mark(index: 1, count: 3, refused: false, running: true) == .done)
    #expect(StepMarks.mark(index: 2, count: 3, refused: false, running: true) == .current)
    // A refused line is always crossed, even when it is the last one.
    #expect(StepMarks.mark(index: 2, count: 3, refused: true, running: true) == .refused)
    #expect(StepMarks.mark(index: 0, count: 3, refused: true, running: false) == .refused)
    #expect(StepMarks.mark(index: 0, count: 1, refused: false, running: true) == .current)
}

// MARK: Colours and contrast

@Test func everyWordColourStaysReadableOverABrightAndADarkPicture() {
    // WCAG reference points.
    #expect(abs(Ink(1, 1, 1).contrast(against: Ink(0, 0, 0)) - 21) < 1e-9)
    #expect(abs(Ink(0.5, 0.5, 0.5).contrast(against: Ink(0.5, 0.5, 0.5)) - 1) < 1e-9)
    #expect(Ink(1, 1, 1).luminance == 1)
    #expect(Ink(0, 0, 0).luminance == 0)

    let white = Ink(1, 1, 1), black = Ink(0, 0, 0)
    // The backing really is dark, and mixing honours the alpha.
    #expect(BarPalette.backingAlpha >= 0.8 && BarPalette.backingAlpha <= 1)
    #expect(BarPalette.ink.over(white, alpha: 1) == BarPalette.ink)
    #expect(BarPalette.ink.over(white, alpha: 0) == white)

    for word in BarPalette.wordInks {
        for picture in [white, black] {
            let overPicture = BarPalette.backing(over: picture)
            let ratio = word.contrast(against: overPicture)
            #expect(ratio >= 4.5, "contrast \(ratio) over \(picture == white ? "white" : "black")")
            // With Reduce Transparency the backing is solid ink, which is darker still.
            #expect(word.contrast(against: BarPalette.ink) >= 4.5)
        }
    }
    // The mint word on the dark backing has room to spare, not just scrapes past.
    #expect(BarPalette.mintTextInk.contrast(against: BarPalette.backing(over: white)) >= 5.5)
    // The main button's dark words on mint.
    #expect(Ink(0.02, 0.12, 0.12).contrast(against: BarPalette.mintInk) >= 4.5)
}

// MARK: Microphone mode

@Test @MainActor func theMicrophoneModeReadsTheMacsSettingAndStopsCleanly() {
    let mode = MicMode()
    #expect(mode.isolated == (AVCaptureDevice.activeMicrophoneMode == .voiceIsolation))
    #expect(MicMode.current == mode.isolated)
    mode.refresh()
    #expect(mode.isolated == (AVCaptureDevice.activeMicrophoneMode == .voiceIsolation))
    // Stopping twice is safe, and a fresh watch after stopping still works.
    mode.stop()
    mode.stop()
    let again = MicMode()
    #expect(again.isolated == mode.isolated)
    again.stop()
}
