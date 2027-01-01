import AppKit
import AVFoundation
import Observation
import os
import SwiftUI

// MARK: - Motion constants

/// Timings shared by the bar, so every moving part feels like one thing.
enum BarMotion {
    /// The one spring for height and layout changes, and for a pill sliding to its word.
    static let layout = Animation.spring(duration: 0.38, bounce: 0.14)
    /// A small spring for eyes, ticks and icons that change shape or place.
    static let small = Animation.spring(duration: 0.42, bounce: 0.2)
    /// 20 level steps a second: smooth to the eye and cheap next to a decoding stream.
    static let levelStep = Duration.milliseconds(50)
    static let stepsPerSecond = 20.0
}

extension Duration {
    /// Seconds, for timings and level steps.
    var inSeconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }
}

// MARK: - Colours and contrast

/// An sRGB colour with the arithmetic the bar's readability is built on. Pure values, checked in tests.
struct Ink: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hex: UInt32) {
        self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }

    func opacity(_ alpha: Double) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: min(1, max(0, alpha)))
    }

    /// WCAG relative luminance: 0 for black, 1 for white.
    var luminance: Double {
        func lin(_ c: Double) -> Double {
            let v = min(1, max(0, c))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(red) + 0.7152 * lin(green) + 0.0722 * lin(blue)
    }

    /// This colour laid at `alpha` over `back`, mixed as the screen mixes light.
    func over(_ back: Ink, alpha: Double) -> Ink {
        let a = min(1, max(0, alpha))
        return Ink(a * red + (1 - a) * back.red, a * green + (1 - a) * back.green, a * blue + (1 - a) * back.blue)
    }

    /// WCAG contrast ratio, 1...21. Words need at least 4.5.
    func contrast(against other: Ink) -> Double {
        let one = luminance, two = other.luminance
        return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }
}

/// Every colour the bar shows, and the dark backing that keeps the words readable over a bright or a dark picture.
enum BarPalette {
    /// The existing dark backing.
    static let ink = Ink(0.03, 0.10, 0.12)
    /// The dark backing is laid at this strength under the glass. Even over a pure white picture behind the glass
    /// every word colour below stays above 4.5:1 (checked in MotionTests).
    static let backingAlpha = 0.86

    static let primaryInk = Ink(1, 1, 1)
    static let secondaryInk = Ink(0.78, 0.82, 0.84)
    static let mintInk = Ink(hex: 0x3D_D6C4)
    /// Mint for words, a little lighter so it stays comfortably readable on the dark backing.
    static let mintTextInk = Ink(0.50, 0.93, 0.86)
    static let warmInk = Ink(1.0, 0.78, 0.62)
    static let amberInk = Ink(1.0, 0.80, 0.42)
    static let voiceBlueInk = Ink(0.56, 0.58, 1.0)
    static let voiceBlueTextInk = Ink(0.70, 0.72, 1.0)
    static let violetInk = Ink(0.74, 0.55, 1.0)
    static let greenInk = Ink(0.40, 0.90, 0.56)
    static let redInk = Ink(1.0, 0.42, 0.40)
    static let redTextInk = Ink(1.0, 0.62, 0.58)
    static let blueInk = Ink(0.38, 0.64, 1.0)

    static let mint = mintInk.color
    static let primary = primaryInk.color
    static let secondaryText = secondaryInk.color
    static let mintText = mintTextInk.color
    static let warmText = warmInk.color
    static let amber = amberInk.color
    static let voiceBlue = voiceBlueInk.color
    static let violet = violetInk.color
    static let green = greenInk.color
    static let softRed = redInk.color

    /// Every colour the bar writes words in.
    static let wordInks: [Ink] = [primaryInk, secondaryInk, mintTextInk, warmInk, amberInk, voiceBlueTextInk, greenInk, redTextInk]

    /// The dark backing as it looks over a picture of the given colour, e.g. pure white or pure black.
    static func backing(over picture: Ink) -> Ink { ink.over(picture, alpha: backingAlpha) }
}

// MARK: - Sound levels

/// How a raw sound reading becomes the number the bar draws. Pure functions, no state.
enum LevelMath {
    /// A quiet room sits at the floor; loud speech reaches the ceiling.
    static let floorDB = -50.0
    static let ceilingDB = -6.0
    /// Time constants of the follower in seconds: quick to rise with a voice, slow to fall after it.
    static let attack = 0.05
    static let release = 0.24

    static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    /// Root mean square of channel-0 float samples (full scale 1).
    nonisolated static func rms(_ samples: UnsafePointer<Float>, count: Int) -> Double {
        guard count > 0 else { return 0 }
        var sum = 0.0
        for i in 0..<count {
            let s = Double(samples[i])
            sum += s * s
        }
        return (sum / Double(count)).squareRoot()
    }

    /// Decibels below full scale to a level 0...1.
    nonisolated static func level(decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        return clamp((decibels - floorDB) / (ceilingDB - floorDB))
    }

    /// Root mean square (full scale 1) to a level 0...1.
    nonisolated static func level(rms: Double) -> Double {
        guard rms.isFinite, rms > 0 else { return 0 }
        return level(decibels: 20 * log10(rms))
    }

    /// Raw 16-bit little-endian PCM as speech services send it (mel and Speaker's service voice).
    nonisolated static func level(pcm: Data) -> Double {
        guard !pcm.isEmpty else { return 0 }
        return pcm.withUnsafeBytes { raw -> Double in
            let count = raw.count / 2
            guard count > 0 else { return 0 }
            var sum = 0.0
            for i in 0..<count {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                let s = Double(sample) / 32768
                sum += s * s
            }
            return level(rms: (sum / Double(count)).squareRoot())
        }
    }

    /// Level of the first channel of an audio buffer, for taps that run on the audio thread. No allocation.
    nonisolated static func level(of buffer: AVAudioPCMBuffer) -> Double? {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return nil }
        let format = buffer.format
        let stride = format.isInterleaved ? Int(format.channelCount) : 1
        var sum = 0.0
        switch format.commonFormat {
        case .pcmFormatFloat32:
            guard let p = buffer.floatChannelData?[0] else { return nil }
            for i in 0..<count {
                let s = Double(p[i * stride])
                sum += s * s
            }
        case .pcmFormatInt16:
            guard let p = buffer.int16ChannelData?[0] else { return nil }
            for i in 0..<count {
                let s = Double(p[i * stride]) / 32768
                sum += s * s
            }
        case .pcmFormatInt32:
            guard let p = buffer.int32ChannelData?[0] else { return nil }
            for i in 0..<count {
                let s = Double(p[i * stride]) / 2_147_483_648
                sum += s * s
            }
        default:
            return nil
        }
        return level(rms: (sum / Double(count)).squareRoot())
    }

    /// One step of the follower: fast up, slow down, the same at any update rate.
    nonisolated static func follow(_ current: Double, toward target: Double, dt: Double) -> Double {
        let c = clamp(current)
        let t = clamp(target)
        guard dt.isFinite, dt > 0 else { return c }
        let tau = t > c ? attack : release
        let next = c + (t - c) * (1 - exp(-dt / tau))
        // Settle exactly on the target: a silent or muted microphone shows a clean zero, never a speck.
        return abs(next - t) < 0.0005 ? t : clamp(next)
    }

    /// A stand-in level for the Mac's own reading voice, which gives no sound levels: each spoken range
    /// lifts it by how much it says, and the slow fall between ranges lets the bars move with the words.
    nonisolated static func speechPulse(characters: Int) -> Double {
        let n = Double(max(0, characters))
        return min(0.8, 0.38 + 0.30 * (n / (n + 4)))
    }
}

/// Carries the newest raw level from an audio thread to the main actor. One tiny unfair lock, never held while waiting;
/// the audio thread writes once per buffer and the main actor reads at most 20 times a second.
final class LevelMeter: @unchecked Sendable {
    private let newest = OSAllocatedUnfairLock(initialState: 0.0)

    /// Called on the audio thread when a buffer is done. No allocation, no hop.
    nonisolated func push(_ level: Double) {
        let clean = LevelMath.clamp(level)
        newest.withLock { $0 = clean }
    }

    nonisolated func silence() { newest.withLock { $0 = 0 } }

    nonisolated func read() -> Double { newest.withLock { $0 } }
}

/// A smoothed sound level 0...1 for the bar: one for the microphone, one for Vega's own voice.
/// Nothing is kept: the newest raw reading goes into `meter`, and the bar advances the smoothing only while it shows the level.
@MainActor @Observable
final class SoundLevel {
    /// The microphone in dictation (Ears) and in a live talk (Voice).
    static let microphone = SoundLevel()
    /// Vega's own voice: the live talk's player (Voice) and the reading aloud on this Mac (Speaker).
    static let voice = SoundLevel()

    /// Smoothed level, 0 when quiet or muted.
    private(set) var level = 0.0
    /// Recent smoothed levels, newest first, one per step: the waveform is drawn from these.
    private(set) var history: [Double]
    /// True while a player is producing sound, even between two buffers.
    var active = false
    @ObservationIgnored let meter = LevelMeter()
    /// When set, a tick first asks here for the newest raw level: Vega's live voice answers with the slice of sound
    /// under the player's own playback frame. Nil leaves the reading to the meter, as for the microphone.
    @ObservationIgnored var source: (@MainActor () -> Double?)?
    @ObservationIgnored private var last: ContinuousClock.Instant?

    init() { history = Array(repeating: 0, count: WaveMath.half) }

    /// Moves the display one step toward the newest raw reading.
    func tick(at now: ContinuousClock.Instant = .now) {
        let dt = last.map { min(0.25, max(0.001, $0.duration(to: now).inSeconds)) } ?? (1 / BarMotion.stepsPerSecond)
        last = now
        let raw = source?() ?? meter.read()
        let next = LevelMath.follow(level, toward: raw, dt: dt)
        // Nothing changes while the room is silent and the bars already rest: no redraw for that step.
        guard next != 0 || level != 0 || history.contains(where: { $0 != 0 }) else { return }
        level = next
        history.removeLast()
        history.insert(level, at: 0)
    }

    /// Back to silence at once: the microphone closed, the person muted it, or the bar stopped watching.
    func quiet() {
        meter.silence()
        last = nil
        level = 0
        history = Array(repeating: 0, count: history.count)
    }
}

/// The loudness of Vega's live voice as it is actually heard. Every piece of sound is cut into slices of about 50 ms
/// when it is handed to the player; the level shown is the slice under the player's own playback frame. A service
/// that sends speech several times faster than it is played therefore never runs the wave ahead of her voice.
/// Pure value type: all positions are frames of the voice's own timeline, and nothing is kept beyond the answer.
struct VoiceLevels: Equatable, Sendable {
    struct Slice: Equatable, Sendable {
        /// Frames this slice covers in the player's timeline, and the raw level 0...1 of the sound inside it.
        var start: Int
        var end: Int
        var level: Double
    }

    /// Frames of sound a second (24 000 for the live service) and frames in one slice (50 ms = 1 200).
    let rate: Int
    let sliceFrames: Int
    /// Slices laid along the player's timeline, oldest first. A gap between two pieces is simply no slice.
    private(set) var slices: [Slice] = []
    /// Where the next scheduled piece begins: the end of the last slice, or 0 after `flush()`.
    private(set) var end = 0

    init(rate: Int = 24_000, sliceFrames: Int = 1_200) {
        self.rate = max(1, rate)
        self.sliceFrames = max(1, sliceFrames)
    }

    /// Where a piece begins: right after everything still queued, or at the player's own frame when the queue is dry.
    /// `position` is the player's frame now; nil while it is not playing, which is frame 0 after a stop.
    private func first(at position: Int?) -> Int {
        max(end, max(0, position ?? 0))
    }

    /// Schedules 16-bit little-endian mono PCM at `rate`, cut into slices, and returns the frames it will occupy.
    @discardableResult
    mutating func schedule(pcm: Data, at position: Int?) -> Range<Int> {
        // Zero-based, so the slices below can be cut by plain offsets even from a Data slice.
        let whole = pcm.startIndex == 0 ? pcm : Data(pcm)
        let total = (whole.count / 2) * 2
        guard total > 0 else { return end..<end }
        let start = first(at: position)
        let bytesPerSlice = sliceFrames * 2
        var frame = start
        var offset = 0
        while offset < total {
            let size = min(bytesPerSlice, total - offset)
            let count = size / 2
            let level = LevelMath.level(pcm: whole.subdata(in: offset..<(offset + size)))
            slices.append(Slice(start: frame, end: frame + count, level: level))
            frame += count
            offset += size
        }
        end = frame
        return start..<frame
    }

    /// Schedules one piece whose slice levels are already known (one slice each), by the same rule as PCM pieces.
    @discardableResult
    mutating func schedule(levels: [Double], at position: Int?) -> Range<Int> {
        guard !levels.isEmpty else { return end..<end }
        let start = first(at: position)
        var frame = start
        for level in levels {
            slices.append(Slice(start: frame, end: frame + sliceFrames, level: LevelMath.clamp(level)))
            frame += sliceFrames
        }
        end = frame
        return start..<frame
    }

    /// The level heard at the player's frame `position`: 0 before the first slice, in a gap between pieces,
    /// and once the pieces have run out.
    func level(at position: Int) -> Double {
        guard position >= 0, position < end else { return 0 }
        for slice in slices where slice.start <= position {
            if position < slice.end { return slice.level }
        }
        return 0
    }

    /// Drops everything scheduled: an interruption, a stop, a reconnect, or a voice heard to its end.
    /// The next piece starts a new timeline from the player's frame at that moment (frame 0 after a stop).
    mutating func flush() {
        slices.removeAll(keepingCapacity: true)
        end = 0
    }

    /// Lets go of the slices already played, so a long answer does not keep its whole level table.
    mutating func forget(before position: Int) {
        guard position > 0 else { return }
        guard let keep = slices.firstIndex(where: { $0.end > position }) else {
            slices.removeAll(keepingCapacity: true)
            return
        }
        if keep > 0 { slices.removeFirst(keep) }
    }
}

// MARK: - Waveform

/// The shape of the live waveform: bars mirrored around the middle, driven by the newest levels.
enum WaveMath {
    /// 24 bars: 12 levels, each drawn twice. An even count keeps the mirror exact.
    static let bars = 24
    static let half = bars / 2
    /// Shortest and tallest bar in points. In silence every bar rests at the shortest, a calm thin line.
    static let least = 2.5
    static let most = 23.0
    static let width = 2.5
    static let gap = 2.0
    static let shortBars = 10
    static var shortWidth: CGFloat { CGFloat(shortBars) * width + CGFloat(shortBars - 1) * gap }
    /// Whole waveform width in points.
    static var totalWidth: CGFloat { CGFloat(bars) * width + CGFloat(bars - 1) * gap }

    /// Heights (0...1) of the left half: oldest at the outer edge, newest next to the middle.
    static func halfHeights(_ history: [Double]) -> [Double] {
        (0..<half).map { i in
            let index = half - 1 - i
            let value = index < history.count ? history[index] : 0
            return LevelMath.clamp(value)
        }
    }

    /// All bars, mirrored around the middle.
    static func heights(_ history: [Double]) -> [Double] {
        let left = halfHeights(history)
        return left + left.reversed()
    }

    /// Point height of a bar for a level 0...1. A gentle curve keeps quiet speech visible without a jump.
    static func pointHeight(_ value: Double) -> Double {
        least + (most - least) * pow(LevelMath.clamp(value), 0.72)
    }
}

/// A live waveform next to the words: the person's voice in white and mint, Vega's in blue and violet.
struct WaveformView: View {
    var level: SoundLevel
    /// True for Vega's voice, false for the person's.
    var voice = false
    /// A muted microphone shows the calm line, whatever the meter says.
    var muted = false
    /// Only the middle of the wave, where the newest sound is: the step beside it needs the room.
    var short = false

    var body: some View {
        let all = WaveMath.heights(muted ? [] : level.history)
        let cut = short ? (all.count - WaveMath.shortBars) / 2 : 0
        let heights = Array(all[cut..<(all.count - cut)])
        HStack(alignment: .center, spacing: WaveMath.gap) {
            ForEach(heights.indices, id: \.self) { i in
                Capsule()
                    .fill(fill)
                    .frame(width: WaveMath.width, height: WaveMath.pointHeight(heights[i]))
            }
        }
        .frame(width: short ? WaveMath.shortWidth : WaveMath.totalWidth, height: 26)
        .accessibilityHidden(true)
    }

    private var fill: LinearGradient {
        if voice {
            LinearGradient(colors: [BarPalette.violet, BarPalette.voiceBlue], startPoint: .top, endPoint: .bottom)
        } else {
            LinearGradient(colors: [.white, BarPalette.mint], startPoint: .top, endPoint: .bottom)
        }
    }
}

// MARK: - State light

/// What one look at the bar should say.
enum BarState: String, CaseIterable, Sendable {
    case idle, listening, thinking, speaking, working, asking, done, failed
}

/// How the light along the bar's edge behaves in one state.
struct LightSpec: Equatable, Sendable {
    /// One colour for a breathing or steady edge, two for a gradient that travels.
    var colors: [Ink]
    /// Full turns around the edge each second. Zero stands still.
    var speed: Double
    /// Depth of the slow breath: opacity swings by this share. Zero is steady.
    var breathe: Double
    /// Opacity of the thin line on the edge, and of its soft halo.
    var base: Double
    var glow: Double
    /// How much the live level of the voice adds (microphone while listening, Vega's voice while speaking).
    var gain: Double
    /// Redraws a second while the light moves. Zero is drawn once.
    var fps: Double
}

extension BarState {
    /// The edge light for each state. Low opacities on purpose: the bar sits over a game stream and must never flash.
    var light: LightSpec {
        switch self {
        case .idle:
            LightSpec(colors: [], speed: 0, breathe: 0, base: 0, glow: 0, gain: 0, fps: 0)
        case .listening:
            LightSpec(colors: [BarPalette.mintInk], speed: 0, breathe: 0.35, base: 0.14, glow: 0.20, gain: 0.42, fps: 20)
        case .thinking:
            LightSpec(colors: [BarPalette.voiceBlueInk, BarPalette.violetInk], speed: 0.16, breathe: 0.04, base: 0.22, glow: 0.26, gain: 0, fps: 30)
        case .speaking:
            LightSpec(colors: [BarPalette.voiceBlueInk, BarPalette.violetInk], speed: 0.22, breathe: 0.06, base: 0.20, glow: 0.26, gain: 0.42, fps: 30)
        case .working:
            LightSpec(colors: [BarPalette.mintInk, BarPalette.blueInk], speed: 0.40, breathe: 0, base: 0.24, glow: 0.28, gain: 0, fps: 30)
        case .asking:
            LightSpec(colors: [BarPalette.amberInk], speed: 0, breathe: 0.40, base: 0.22, glow: 0.28, gain: 0, fps: 15)
        case .done:
            LightSpec(colors: [BarPalette.greenInk], speed: 0, breathe: 0, base: 0.14, glow: 0.18, gain: 0, fps: 0)
        case .failed:
            LightSpec(colors: [BarPalette.redInk], speed: 0, breathe: 0.16, base: 0.22, glow: 0.26, gain: 0, fps: 15)
        }
    }
}

/// The arithmetic of the edge light as pure functions.
enum LightMath {
    /// One slow breath about every three seconds: calm, never a flash.
    static let breathRate = 0.32
    /// Seconds of the short green sweep when a job is done.
    static let sweepSeconds = 1.25
    /// Width of the travelling highlight band, in points.
    static let sweepBand = 170.0

    static func angle(spec: LightSpec, time: Double) -> Double {
        guard time.isFinite else { return 0 }
        return (time * spec.speed * 360).truncatingRemainder(dividingBy: 360)
    }

    static func opacity(spec: LightSpec, time: Double, level: Double) -> Double {
        let swell = 1 + spec.breathe * sin(2 * .pi * breathRate * (time.isFinite ? time : 0))
        return LevelMath.clamp((spec.base + spec.gain * LevelMath.clamp(level)) * swell)
    }

    static func glowOpacity(spec: LightSpec, time: Double, level: Double) -> Double {
        let swell = 1 + spec.breathe * sin(2 * .pi * breathRate * (time.isFinite ? time : 0))
        return LevelMath.clamp((spec.glow + spec.gain * 0.7 * LevelMath.clamp(level)) * swell)
    }

    /// Progress 0...1 of the green sweep, `elapsed` seconds after the job finished.
    static func sweep(elapsed: Double) -> Double {
        guard elapsed.isFinite else { return 0 }
        return LevelMath.clamp(elapsed / sweepSeconds)
    }
}

/// The soft moving glow along the bar's edge. Drawn only when the state has something to say.
/// The clock runs at the state's own low rate, only while the bar is on screen and the user allows motion.
struct StateLight: View {
    var state: BarState
    var level: Double
    var celebrating = false
    var sweepStart: Date?
    var visible = true
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        Group {
            if celebrating, sweepStart != nil {
                sweep
            } else if state != .idle {
                glow(shape: shape)
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Reduce Motion: no breath or travel, only a plain fade as the level changes.
        .animation(still ? .easeOut(duration: 0.25) : nil, value: level)
    }

    /// The short green sweep when a job is done. Reduce Motion: the green edge simply fades out.
    @ViewBuilder private var sweep: some View {
        if visible, let sweepStart {
            if still {
                TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: false)) { context in
                    let left = 1 - LightMath.sweep(elapsed: context.date.timeIntervalSince(sweepStart))
                    EdgeGlow(colors: [BarPalette.green], thin: 0.55 * left, halo: 0.5 * left)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
                    SweepBand(progress: LightMath.sweep(elapsed: context.date.timeIntervalSince(sweepStart)))
                }
            }
        } else {
            EdgeGlow(colors: [BarPalette.green], thin: 0.4, halo: 0.35)
        }
    }

    @ViewBuilder private func glow(shape: RoundedRectangle) -> some View {
        let spec = state.light
        // The clock runs only for a state that moves, while the bar is on screen and motion is wanted.
        let clocked = visible && !still && (spec.speed > 0 || spec.breathe > 0)
        if clocked {
            TimelineView(.animation(minimumInterval: 1.0 / max(1, spec.fps), paused: false)) { context in
                GlowLayer(spec: spec, time: context.date.timeIntervalSinceReferenceDate, level: level, travel: true)
            }
        } else {
            GlowLayer(spec: spec, time: 0, level: level, travel: false)
        }
    }
}

/// The edge light that follows the bar's rounded outline: a soft halo and a thin bright line.
private struct GlowLayer: View {
    let spec: LightSpec
    let time: Double
    let level: Double
    let travel: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        let thin = LightMath.opacity(spec: spec, time: time, level: level)
        let halo = LightMath.glowOpacity(spec: spec, time: time, level: level)
        ZStack {
            if spec.speed > 0, travel, spec.colors.count > 1 {
                let angle = LightMath.angle(spec: spec, time: time)
                let comet = AngularGradient(colors: cometColors, center: .center, startAngle: .degrees(angle), endAngle: .degrees(angle + 360))
                shape.strokeBorder(comet, lineWidth: 5).blur(radius: 4).opacity(halo)
                shape.strokeBorder(comet, lineWidth: 1.5).opacity(thin)
            } else {
                EdgeGlow(colors: spec.colors.map(\.color), thin: thin, halo: halo)
            }
        }
    }

    /// A comet around the edge: clear, then the colours, then clear again.
    private var cometColors: [Color] {
        let first = spec.colors[0].color
        let last = spec.colors[spec.colors.count - 1].color
        return [first.opacity(0), first.opacity(0.85), last, first.opacity(0.85), first.opacity(0)]
    }
}

/// A steady glow along the outline in the given colours.
private struct EdgeGlow: View {
    let colors: [Color]
    let thin: Double
    let halo: Double

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        let stops = colors.isEmpty ? [Color.clear, .clear] : colors.count > 1 ? colors : [colors[0], colors[0]]
        let line = LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)
        ZStack {
            shape.strokeBorder(line, lineWidth: 5).blur(radius: 4).opacity(halo)
            shape.strokeBorder(line, lineWidth: 1.5).opacity(thin)
        }
    }
}

/// One green band running along the edge from left to right, for a finished job.
private struct SweepBand: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            let band = LightMath.sweepBand
            let x = -band + (geo.size.width + band) * progress
            let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
            let fade = min(1, progress / 0.12) * min(1, (1 - progress) / 0.25)
            ZStack(alignment: .leading) {
                LinearGradient(colors: [.clear, BarPalette.green.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band, height: geo.size.height)
                    .offset(x: x)
                    .blur(radius: 4)
                    .opacity(0.5)
                    .mask(shape.strokeBorder(.white, lineWidth: 5))
                LinearGradient(colors: [.clear, BarPalette.green, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band, height: geo.size.height)
                    .offset(x: x)
                    .opacity(0.8)
                    .mask(shape.strokeBorder(.white, lineWidth: 1.6))
            }
            .opacity(fade)
        }
    }
}

// MARK: - Eyes

/// What the eyes are doing, which sets their shape and where they look.
enum EyeMood: Equatable, Sendable {
    case idle, listening, thinking, speaking, working, typing, happy, worried, failed
}

/// Eye sizes, looks and timings as pure functions, so the shapes stay small and testable.
enum EyeMath {
    static let eyeWidth: CGFloat = 19
    static let pupil: CGFloat = 10
    static let gap: CGFloat = 5
    static let frame = CGSize(width: 44, height: 32)

    private static func bounded(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    /// Height of the white of one eye for each mood: widened a little to listen, narrowed to think, squinted when happy.
    static func height(_ mood: EyeMood) -> CGFloat {
        switch mood {
        case .idle: 28
        case .listening: 30.5
        case .thinking: 21
        case .speaking: 29
        case .working: 27.5
        case .typing: 28
        case .happy: 13
        case .worried: 20
        case .failed: 17
        }
    }

    static func width(_ mood: EyeMood) -> CGFloat {
        mood == .listening ? 20 : eyeWidth
    }

    /// Tilt of one eye in degrees: worried eyes lift their inner corners like raised brows.
    static func tilt(_ mood: EyeMood, left: Bool) -> Double {
        let lean: Double = switch mood {
        case .worried: 5
        case .failed: 9
        default: 0
        }
        return left ? -lean : lean
    }

    /// Where the pupils look, in -1...1 both ways, before the pointer's own gaze is added. Negative y is up.
    static func look(_ mood: EyeMood, wander: CGPoint = .zero, sway: Double = 0) -> CGPoint {
        switch mood {
        case .idle: wander
        case .listening: CGPoint(x: 0, y: -0.12)
        case .thinking: CGPoint(x: 0.28, y: -0.78)
        case .speaking: CGPoint(x: 0, y: 0.02)
        case .working: CGPoint(x: sway * 0.62, y: 0.08)
        case .typing: CGPoint(x: 0.82, y: 0.12)
        case .happy: CGPoint(x: 0, y: -0.1)
        case .worried: CGPoint(x: 0, y: 0.18)
        case .failed: CGPoint(x: 0.06, y: 0.42)
        }
    }

    /// The pointer's gaze and the eyes' own look added and held in -1...1.
    static func add(_ gaze: CGPoint, _ own: CGPoint) -> CGPoint {
        func sum(_ a: Double, _ b: Double) -> Double {
            min(1, max(-1, (a.isFinite ? a : 0) + (b.isFinite ? b : 0)))
        }
        return CGPoint(x: sum(gaze.x, own.x), y: sum(gaze.y, own.y))
    }

    /// Offset of the pupil inside an eye of the given size: the wanted look clamped so it never leaves the white.
    static func pupilOffset(look: CGPoint, eye: CGSize, pupil: CGFloat = EyeMath.pupil) -> CGSize {
        let maxX = max(0, (eye.width - pupil) / 2 - 0.5)
        let maxY = max(0, (eye.height - pupil) / 2 - 0.5)
        let x = min(1, max(-1, look.x.isFinite ? look.x : 0))
        let y = min(1, max(-1, look.y.isFinite ? look.y : 0))
        return CGSize(width: x * maxX, height: y * maxY)
    }

    /// Seconds until the next blink. Irregular on purpose: quicker while she is busy, easy while idle.
    static func blinkDelay(random: Double, thinking: Bool) -> Double {
        let r = bounded(random)
        let low = thinking ? 1.7 : 2.6, high = thinking ? 3.8 : 6.4
        return low + (high - low) * r
    }

    static func isDoubleBlink(random: Double) -> Bool { bounded(random) < 0.16 }

    static func wanderDelay(random: Double) -> Double { 2.4 + 3.2 * bounded(random) }

    /// A small idle glance, within -0.55...0.55 across and -0.32...0.32 up and down.
    static func wander(randomX: Double, randomY: Double) -> CGPoint {
        CGPoint(x: -0.55 + 1.1 * bounded(randomX), y: -0.32 + 0.64 * bounded(randomY))
    }

    static func sway(random: Double) -> Double { -0.75 + 1.5 * bounded(random) }

    static func swayDelay(random: Double) -> Double { 0.65 + 0.55 * bounded(random) }
}

/// Two eyes that tell how Vega feels: they blink at natural irregular times, look around slowly when idle,
/// look at the text field while the person types, widen a little while listening, narrow and look up while thinking,
/// follow the work left and right, squint happily for about a second when a job is done, and worry on failure.
struct EyesView: View {
    var gaze: CGPoint
    var thinking: Bool
    var worried = false
    // Added for the live states. All have defaults, so the old EyesView(gaze:thinking:worried:) keeps working.
    var listening = false
    var working = false
    var typing = false
    var happy = false
    var failed = false
    var speaking = false
    /// False while the bar is off screen: blinking, looking around and following stop until it is back.
    var visible = true

    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shut = false
    @State private var wander = CGPoint.zero
    @State private var sway: Double = 0

    private var mood: EyeMood {
        if happy { return .happy }
        if failed { return .failed }
        if worried { return .worried }
        if listening { return .listening }
        if typing { return .typing }
        if speaking { return .speaking }
        if working { return .working }
        if thinking { return .thinking }
        return .idle
    }

    var body: some View {
        HStack(spacing: EyeMath.gap) {
            eye(left: true)
            eye(left: false)
        }
        .frame(width: EyeMath.frame.width, height: EyeMath.frame.height)
        .animation(move, value: gaze)
        .animation(change, value: mood)
        .animation(move, value: wander)
        .animation(move, value: sway)
        .task(id: "\(visible)-\(still)-\(mood)") { await blinkLoop() }
        .task(id: "\(visible)-\(still)-\(mood == .idle)") { await lookAroundLoop() }
        .task(id: "\(visible)-\(still)-\(mood == .working)") { await followWorkLoop() }
        .accessibilityHidden(true)
    }

    private var move: Animation? { still ? nil : BarMotion.small }
    private var change: Animation? { still ? .easeInOut(duration: 0.2) : .spring(duration: 0.38, bounce: 0.24) }

    @ViewBuilder private func eye(left: Bool) -> some View {
        let size = CGSize(width: EyeMath.width(mood), height: EyeMath.height(mood))
        Group {
            if mood == .happy {
                HappyEye()
                    .stroke(.white, style: StrokeStyle(lineWidth: 7.5, lineCap: .round))
                    .frame(width: size.width, height: size.height)
            } else {
                let look = EyeMath.add(gaze, EyeMath.look(mood, wander: wander, sway: sway))
                let offset = EyeMath.pupilOffset(look: look, eye: size)
                Capsule().fill(.white)
                    .overlay {
                        Circle().fill(Ink(0.03, 0.12, 0.13).color).frame(width: EyeMath.pupil, height: EyeMath.pupil)
                            .overlay(alignment: .topTrailing) { Circle().fill(.white).frame(width: 3.5, height: 3.5).offset(x: -1.5, y: 1.5) }
                            .scaleEffect(mood == .listening ? 1.08 : 1)
                            .offset(x: offset.width, y: offset.height)
                    }
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(y: shut ? 0.08 : 1)

            }
        }
        .rotationEffect(.degrees(EyeMath.tilt(mood, left: left)))
        .shadow(color: glow, radius: glowRadius)
    }

    private var glow: Color {
        switch mood {
        case .thinking: BarPalette.mint.opacity(0.9)
        case .happy: BarPalette.mint.opacity(0.85)
        case .listening: BarPalette.mint.opacity(0.6)
        case .speaking: BarPalette.violet.opacity(0.6)
        case .failed: BarPalette.softRed.opacity(0.4)
        case .worried: BarPalette.amber.opacity(0.45)
        default: BarPalette.mint.opacity(0.35)
        }
    }

    private var glowRadius: CGFloat {
        switch mood {
        case .thinking: 7
        case .happy, .listening, .speaking: 6
        default: 3.5
        }
    }

    /// Blinks at irregular times, sometimes twice; quicker while she is busy.
    private func blinkLoop() async {
        guard visible, !still, mood != .happy else { return }
        shut = false
        while !Task.isCancelled {
            let wait = EyeMath.blinkDelay(random: .random(in: 0...1), thinking: thinking || working)
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await blink()
            guard EyeMath.isDoubleBlink(random: .random(in: 0...1)) else { continue }
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            await blink()
        }
    }

    private func blink() async {
        withAnimation(.easeIn(duration: 0.07)) { shut = true }
        try? await Task.sleep(for: .milliseconds(110))
        // Reopen even when a state change cancels this task halfway through a blink.
        withAnimation(.easeOut(duration: 0.12)) { shut = false }
    }

    /// Slow, small glances while idle. Reduce Motion: none.
    private func lookAroundLoop() async {
        guard mood == .idle, visible, !still else {
            if wander != .zero { withAnimation(move) { wander = .zero } }
            return
        }
        while !Task.isCancelled {
            let wait = EyeMath.wanderDelay(random: .random(in: 0...1))
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            let next = EyeMath.wander(randomX: .random(in: 0...1), randomY: .random(in: 0...1))
            withAnimation(move) { wander = next }
        }
    }

    /// Left and right across the work while a step runs, on top of the pointer's own gaze. Reduce Motion: still.
    private func followWorkLoop() async {
        guard mood == .working, visible, !still else {
            if sway != 0 { withAnimation(move) { sway = 0 } }
            return
        }
        while !Task.isCancelled {
            let wait = EyeMath.swayDelay(random: .random(in: 0...1))
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            let next = EyeMath.sway(random: .random(in: 0...1))
            withAnimation(move) { sway = next }
        }
    }
}

/// A happy squint: the white of the eye narrowed to a soft arch, like a smiling ^.
private struct HappyEye: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.1, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - rect.width * 0.1, y: rect.maxY),
            control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.8)
        )
        return path
    }
}

// MARK: - Steps

/// What kind of thing a step does, for its small icon. Guessed from the step's own words, which is all the bar has.
enum StepKind: String, CaseIterable, Sendable {
    case pointer, keyboard, window, folder, sound, web, look

    var symbol: String {
        switch self {
        case .pointer: "cursorarrow.click"
        case .keyboard: "keyboard"
        case .window: "macwindow"
        case .folder: "folder"
        case .sound: "speaker.wave.2"
        case .web: "globe"
        case .look: "eye"
        }
    }

    var name: String {
        switch self {
        case .pointer: "Pointer"
        case .keyboard: "Keyboard"
        case .window: "Window"
        case .folder: "Folder"
        case .sound: "Sound"
        case .web: "Web"
        case .look: "Look"
        }
    }

    /// The words that point at each kind. Checked in order; the first kind with a word in the step wins.
    private static let clues: [(StepKind, Set<String>)] = [
        (.keyboard, ["type", "typing", "typed", "keyboard", "key", "keys", "press", "enter", "escape", "shortcut", "hotkey", "paste"]),
        (.pointer, ["click", "double", "right", "triple", "drag", "drop", "hover", "scroll", "mouse", "pointer", "select", "tap"]),
        (.sound, ["sound", "volume", "mute", "unmute", "audio", "music", "song", "track", "speaker", "microphone", "mic", "play", "pause", "loud", "louder", "quieter"]),
        (.web, ["web", "website", "browser", "url", "online", "google", "youtube", "internet", "link", "search"]),
        (.folder, ["folder", "folders", "file", "files", "save", "desktop", "download", "downloads", "directory", "rename", "copy", "move"]),
        (.window, ["window", "windows", "open", "close", "minimize", "maximize", "restore", "full", "screen", "app", "application", "menu", "dialog", "page", "settings", "switch", "tab", "title"]),
        (.look, ["look", "read", "check", "find", "see", "watch", "inspect", "closer", "examine", "notice", "wait"]),
    ]

    static func of(_ text: String) -> StepKind {
        let words = Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        for (kind, clues) in clues where !words.isDisjoint(with: clues) { return kind }
        return .look
    }
}

/// The small badge beside the running step's words.
struct StepIcon: View {
    let kind: StepKind

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(BarPalette.mintText)
            .frame(width: 24, height: 24)
            .background(BarPalette.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(BarPalette.mint.opacity(0.30), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// The current step's words: when they change, the old ones blur and slide up, the new ones come in from below.
struct StepLabel: View {
    var text: String
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack(alignment: .leading) {
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(BarPalette.primary)
                .lineLimit(1)
                .id(text)
                .transition(transition)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(still ? .easeOut(duration: 0.18) : .spring(duration: 0.34, bounce: 0.16), value: text)
    }

    private var transition: AnyTransition {
        if still { return .opacity }
        let blur = AnyTransition.modifier(active: Blurred(radius: 6), identity: Blurred(radius: 0))
        return .asymmetric(
            insertion: .offset(y: 7).combined(with: .opacity).combined(with: blur),
            removal: .offset(y: -7).combined(with: .opacity).combined(with: blur)
        )
    }
}

private struct Blurred: ViewModifier {
    let radius: Double
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

/// A line's mark in the opened steps list.
enum StepMark: Equatable, Sendable {
    case done, current, refused
}

enum StepMarks {
    /// Refused lines are crossed; the step still running is marked as such; every finished step ticks,
    /// and once the task waits or is over, all steps tick.
    static func mark(index: Int, count: Int, refused: Bool, running: Bool) -> StepMark {
        if refused { return .refused }
        if running, index == count - 1 { return .current }
        return .done
    }
}

/// The tick, cross or dot before a line of the opened steps list.
struct StepMarkView: View {
    let mark: StepMark

    var body: some View {
        Group {
            switch mark {
            case .done: Image(systemName: "checkmark").foregroundStyle(BarPalette.mintText)
            case .current: Image(systemName: "ellipsis").foregroundStyle(BarPalette.secondaryText)
            case .refused: Image(systemName: "xmark").foregroundStyle(BarPalette.warmText)
            }
        }
        .font(.system(size: 10, weight: .bold))
        .frame(width: 14, height: 14)
        .accessibilityLabel(mark == .done ? "Done" : mark == .refused ? "Not done" : "Doing")
        .transition(.opacity.combined(with: .scale(scale: 0.6)))
    }
}

// MARK: - Controls

/// The mint button: the one main action of a row. Hover lifts it slightly, a press sinks it.
struct MainButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            let pressed = configuration.isPressed
            let up = hover && !pressed
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Ink(0.02, 0.12, 0.12).color)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(BarPalette.mint.opacity(pressed ? 0.74 : 1), in: Capsule())
                .overlay(Capsule().fill(Color.white.opacity(up ? 0.14 : 0)).allowsHitTesting(false))
                .overlay(Capsule().strokeBorder(Color.white.opacity(up ? 0.5 : 0.0), lineWidth: 1))
                .shadow(color: BarPalette.mint.opacity(up ? 0.32 : 0), radius: 6)
                .scaleEffect(pressed ? 0.96 : up && !still ? 1.03 : 1)
                .contentShape(Capsule())
                .onHover { hover = $0 }
                .animation(still ? .easeOut(duration: 0.08) : .spring(duration: 0.22, bounce: 0.25), value: pressed)
                .animation(.easeOut(duration: 0.14), value: hover)
        }
    }
}

/// The quieter button beside a main one: dark glass with a thin rim that lights on hover.
struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            let pressed = configuration.isPressed
            let up = hover && !pressed
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(pressed ? 0.82 : 1))
                .padding(.horizontal, 13)
                .frame(height: 28)
                .background(Color.white.opacity(pressed ? 0.20 : up ? 0.15 : 0.09), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(up ? 0.40 : 0.22), lineWidth: 1))
                .scaleEffect(pressed ? 0.96 : up && !still ? 1.02 : 1)
                .contentShape(Capsule())
                .onHover { hover = $0 }
                .animation(still ? .easeOut(duration: 0.08) : .spring(duration: 0.22, bounce: 0.22), value: pressed)
                .animation(.easeOut(duration: 0.14), value: hover)
        }
    }
}

/// A round icon-only button (Talk, Hide, Mute, noise): a faint disc that lights on hover and sinks on press.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 15
    /// True when the control is switched on (a microphone in Voice Isolation), drawn in mint.
    var lit = false
    var tint = BarPalette.mint

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, size: size, lit: lit, tint: tint) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let lit: Bool
        let tint: Color
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            let pressed = configuration.isPressed
            let up = hover && !pressed
            configuration.label
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(lit ? AnyShapeStyle(tint) : AnyShapeStyle(Color.white.opacity(up ? 1 : 0.84)))
                .frame(width: 30, height: 30)
                .background(fill(pressed: pressed, up: up), in: Circle())
                .overlay(Circle().strokeBorder(lit ? tint.opacity(0.85) : Color.white.opacity(up ? 0.44 : 0.22), lineWidth: 1))
                .scaleEffect(pressed ? 0.92 : up && !still ? 1.06 : 1)
                .contentShape(Circle())
                .onHover { hover = $0 }
                .animation(still ? .easeOut(duration: 0.08) : .spring(duration: 0.22, bounce: 0.28), value: pressed)
                .animation(.easeOut(duration: 0.14), value: hover)
        }

        private func fill(pressed: Bool, up: Bool) -> Color {
            if lit { return tint.opacity(pressed ? 0.34 : up ? 0.28 : 0.20) }
            return Color.white.opacity(pressed ? 0.24 : up ? 0.17 : 0.10)
        }
    }
}

/// Do it / Show me / Ask: the picked word sits on a pill that slides to it.
struct ModePicker: View {
    @Binding var mode: Model.Mode
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var hovered: Model.Mode?
    private let segment: CGFloat = 60
    private let height: CGFloat = 28

    var body: some View {
        let picked = Model.Mode.allCases.firstIndex(of: mode) ?? 0
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.32), Color.white.opacity(0.20)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.36), lineWidth: 0.8))
                .frame(width: segment - 4, height: height - 4)
                .offset(x: 2 + CGFloat(picked) * segment)
                .animation(still ? .easeOut(duration: 0.15) : BarMotion.layout, value: picked)
            HStack(spacing: 0) {
                ForEach(Model.Mode.allCases, id: \.self) { item in
                    Button { mode = item } label: {
                        Text(item.rawValue)
                            .font(.system(size: 12, weight: mode == item ? .semibold : .medium))
                            .foregroundStyle(mode == item ? BarPalette.primary : Color.white.opacity(0.82))
                            .frame(width: segment, height: height)
                            .background(Color.white.opacity(hovered == item && mode != item ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SegmentButton())
                    .onHover { inside in
                        if inside { hovered = item } else if hovered == item { hovered = nil }
                    }
                    .accessibilityLabel(item.rawValue)
                    .accessibilityAddTraits(mode == item ? [.isSelected] : [])
                }
            }
        }
        .frame(width: segment * CGFloat(Model.Mode.allCases.count), height: height)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What to do with it")
    }
}

/// Presses in a segment of the mode picker.
private struct SegmentButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Microphone mode

/// Tracks whether the Mac's microphone is set to Voice Isolation. The mode is a key-value observable class property,
/// so it is watched on the class object itself and only while the bar shows a live talk.
@MainActor @Observable
final class MicMode {
    private(set) var isolated = MicMode.current
    @ObservationIgnored private var watcher: ModeWatcher?

    static var current: Bool { AVCaptureDevice.activeMicrophoneMode == .voiceIsolation }

    init() {
        let watcher = ModeWatcher { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        watcher.start()
        self.watcher = watcher
    }

    func refresh() { isolated = Self.current }

    /// Opens the Mac's Mic Mode menu, where Voice Isolation is picked.
    func openMenu() { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }

    func stop() {
        watcher?.stop()
        watcher = nil
    }

    isolated deinit { watcher?.stop() }
}

/// The key-value observation of `AVCaptureDevice.activeMicrophoneMode`, which is a class property.
private final class ModeWatcher: NSObject {
    private let changed: @Sendable () -> Void
    private var watching = false

    init(changed: @escaping @Sendable () -> Void) {
        self.changed = changed
        super.init()
    }

    func start() {
        guard !watching else { return }
        (AVCaptureDevice.self as AnyObject).addObserver(self, forKeyPath: "activeMicrophoneMode", options: [.new], context: nil)
        watching = true
    }

    func stop() {
        guard watching else { return }
        watching = false
        (AVCaptureDevice.self as AnyObject).removeObserver(self, forKeyPath: "activeMicrophoneMode")
    }

    deinit {
        if watching { (AVCaptureDevice.self as AnyObject).removeObserver(self, forKeyPath: "activeMicrophoneMode") }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard keyPath == "activeMicrophoneMode" else { return }
        changed()
    }
}

/// "Reduce background noise": opens the Mac's Mic Mode menu, and shows as on while Voice Isolation is active.
struct NoiseButton: View {
    // Made when the button appears, not in every body evaluation: the watcher lives exactly as long as the live talk shows it.
    @State private var mode: MicMode?

    var body: some View {
        let isolated = mode?.isolated ?? false
        Button("Reduce background noise", systemImage: "waveform.badge.mic") { mode?.openMenu() }
            .labelStyle(.iconOnly)
            .buttonStyle(IconButtonStyle(size: 13, lit: isolated))
            .help("Opens the Mac's Mic Mode menu. Pick Voice Isolation.")
            .accessibilityLabel("Reduce background noise")
            .accessibilityValue(isolated ? "On" : "Off")
            .accessibilityAddTraits(isolated ? [.isSelected] : [])
            .task {
                if mode == nil { mode = MicMode() }
            }
            .onDisappear {
                mode?.stop()
                mode = nil
            }
    }
}

/// The live talk's mute control: an icon and a word, dark glass while the microphone is open and a warm filled pill while muted.
struct MuteButton: View {
    var muted: Bool
    /// The shortcut is registered right now, so the help may name it.
    var shortcut: Bool
    /// Vega waits for an answer while muted: the button draws attention once.
    var attention = false
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var drawn = false

    var body: some View {
        Button(MuteWords.title(muted: muted), systemImage: MuteWords.symbol(muted: muted), action: action)
            .labelStyle(.titleAndIcon)
            .buttonStyle(MuteButtonStyle(muted: muted, attention: attention && drawn))
            .help(MuteWords.help(muted: muted, shortcut: shortcut))
            .accessibilityLabel(MuteWords.label(muted: muted))
            .task(id: attention) { await drawOnce() }
    }

    /// One draw of attention when the situation starts; Reduce Motion shows a still ring for a moment instead of a pulse.
    private func drawOnce() async {
        drawn = false
        guard attention else { return }
        drawn = true
        try? await Task.sleep(for: .milliseconds(still ? 900 : 1100))
        guard !Task.isCancelled else { return }
        drawn = false
    }
}

/// The mute button's face: a fixed-width pill so the word never shifts the row, at least 32 pt high to hit.
struct MuteButtonStyle: ButtonStyle {
    static let width: CGFloat = 88
    static let height: CGFloat = 32
    var muted: Bool
    var attention: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, muted: muted, attention: attention)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let muted: Bool
        let attention: Bool
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            let pressed = configuration.isPressed
            let up = hover && !pressed
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(muted ? AnyShapeStyle(Ink(0.02, 0.12, 0.12).color) : AnyShapeStyle(Color.white.opacity(pressed ? 0.82 : 1)))
                .frame(width: MuteButtonStyle.width, height: MuteButtonStyle.height)
                .background(fill(pressed: pressed, up: up), in: Capsule())
                .overlay(Capsule().strokeBorder(rim(pressed: pressed, up: up), lineWidth: 1))
                .overlay {
                    if attention {
                        Capsule().strokeBorder(BarPalette.amber.opacity(0.95), lineWidth: 2)
                            .padding(1.5)
                            .shadow(color: BarPalette.amber.opacity(0.75), radius: 5)
                    }
                }
                .scaleEffect(pressed ? 0.96 : attention && !still ? 1.06 : up && !still ? 1.02 : 1)
                .contentShape(Capsule())
                .onHover { hover = $0 }
                .animation(still ? .easeOut(duration: 0.08) : .spring(duration: 0.22, bounce: 0.22), value: pressed)
                .animation(still ? nil : .spring(duration: 0.28, bounce: 0.3), value: attention)
                .animation(.easeOut(duration: 0.14), value: hover)
        }

        private func fill(pressed: Bool, up: Bool) -> Color {
            if muted { return BarPalette.amber.opacity(pressed ? 0.82 : 1) }
            return Color.white.opacity(pressed ? 0.22 : up ? 0.16 : 0.09)
        }

        private func rim(pressed: Bool, up: Bool) -> Color {
            if muted { return Color.white.opacity(pressed ? 0.55 : up ? 0.5 : 0.32) }
            return Color.white.opacity(up ? 0.4 : 0.22)
        }
    }
}

// MARK: - Window visibility

/// Tells the bar whether its panel is really on screen. Motion pauses while the bar is hidden, minimised or covered.
struct WindowProbe: NSViewRepresentable {
    var onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
    }

    final class ProbeView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private var watch: [NSObjectProtocol] = []
        private var last: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            clear()
            guard let window else {
                report(false)
                return
            }
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification,
            ]
            for name in names {
                watch.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.report() }
                })
            }
            report()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { clear() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidHide() {
            super.viewDidHide()
            report()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            report()
        }

        private func clear() {
            watch.forEach(NotificationCenter.default.removeObserver)
            watch = []
        }

        private func report(_ forced: Bool? = nil) {
            let on = forced ?? (window?.isVisible == true && window?.occlusionState.contains(.visible) == true)
            guard on != last else { return }
            last = on
            let tell = onChange
            // A hop, so the first report during makeNSView never changes state in the middle of a view update.
            Task { @MainActor in tell?(on) }
        }
    }
}
