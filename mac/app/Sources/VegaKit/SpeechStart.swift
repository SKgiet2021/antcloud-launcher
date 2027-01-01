import Foundation

/// Finds the start of speech in the microphone sound: 16 kHz, mono, 16-bit little-endian PCM.
/// Speech begins when the level stays clearly above the running noise floor for about 120 ms.
/// A click is too short, the voice's own echo must be clearly louder, and the work is one add per sample.
public struct SpeechStart: Sendable {
    /// Mean absolute sample value of a 10 ms frame that counts as sound at all, even in silence.
    private static let leastLevel: Double = 200
    /// How far above the running noise floor speech must be.
    private static let floorFactor: Double = 2.2
    /// While the voice itself speaks, its echo must be this much louder than speech.
    private static let voiceLeastLevel: Double = 2500
    private static let voiceFloorFactor: Double = 4
    private static let frameSamples = 160
    private static let onsetFrames = 12
    private static let quietFrames = 25

    /// True from a speech start until the sound has been quiet for about 250 ms.
    public private(set) var isSpeaking = false

    private var floor: Double = 0
    private var run = 0
    private var quietRun = 0
    private var pending: UInt8?
    private var frameSum: Double = 0
    private var frameCount = 0

    public init() {}

    public mutating func reset() {
        self = SpeechStart()
    }

    /// Feeds the next piece of sound. Returns true once, in the piece where speech begins.
    public mutating func feed(_ pcm: Data, whileVoiceSpeaks: Bool = false) -> Bool {
        var started = false
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for byte in bytes {
                guard let low = pending else {
                    pending = byte
                    continue
                }
                pending = nil
                let sample = Int16(bitPattern: UInt16(low) | (UInt16(byte) << 8))
                frameSum += Double(abs(Int(sample)))
                frameCount += 1
                if frameCount == Self.frameSamples {
                    finishFrame(whileVoiceSpeaks: whileVoiceSpeaks, started: &started)
                }
            }
        }
        return started
    }

    private mutating func finishFrame(whileVoiceSpeaks: Bool, started: inout Bool) {
        let level = frameSum / Double(Self.frameSamples)
        frameSum = 0
        frameCount = 0
        let least = whileVoiceSpeaks ? Self.voiceLeastLevel : Self.leastLevel
        let factor = whileVoiceSpeaks ? Self.voiceFloorFactor : Self.floorFactor
        let above = level > max(least, floor * factor)
        if above {
            // A fan or music that goes on becomes the floor within a second or two. Speech has gaps that bring it down again.
            floor += (level - floor) * 0.005
            quietRun = 0
            if !isSpeaking {
                run += 1
                if run >= Self.onsetFrames {
                    isSpeaking = true
                    run = 0
                    started = true
                }
            }
        } else {
            run = 0
            if isSpeaking {
                quietRun += 1
                if quietRun >= Self.quietFrames {
                    isSpeaking = false
                    quietRun = 0
                }
            }
            if whileVoiceSpeaks {
                floor = floor == 0 ? level : floor + (min(level, floor) - floor) * 0.05
            } else {
                floor += (level - floor) * (level < floor ? 0.25 : 0.04)
            }
        }
    }
}
