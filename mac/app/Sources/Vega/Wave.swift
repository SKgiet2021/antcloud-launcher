import Foundation
import os

/// 16 kHz, 16-bit, one-channel sound as a WAV file, and a place to collect it from the audio thread.
enum Wave {
    static let sampleRate = 16_000
    /// Bytes before the samples: the RIFF, format and data parts of the header.
    static let headerBytes = 44
    /// Nothing longer than this is kept.
    static let limitSeconds = 120
    /// Two minutes of 16 kHz, 16-bit, one-channel sound.
    static let limitBytes = sampleRate * 2 * limitSeconds
    /// Less than three tenths of a second is a knock, not words.
    static let leastBytes = Int(Double(sampleRate) * 2 * 0.3)

    /// Wraps raw 16-bit mono samples in a 44-byte WAV header. The samples are at `sampleRate` hertz.
    static func wav(_ pcm: Data, sampleRate: Int = Wave.sampleRate) -> Data {
        var wav = Data(capacity: headerBytes + pcm.count)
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
        word(16)                                       // length of the format part
        half(1)                                        // uncompressed PCM
        half(1)                                        // one channel
        word(UInt32(sampleRate))                       // samples a second
        word(UInt32(sampleRate * 2))                   // bytes a second
        half(2)                                        // bytes for one sample
        half(16)                                       // bits for one sample
        wav.append(contentsOf: Array("data".utf8))
        word(size)
        wav.append(pcm)
        return wav
    }
}

/// Holds sound from the audio thread until it is handed over or dropped. Never more than two minutes.
final class WaveBuffer: @unchecked Sendable {
    private struct State {
        var data = Data()
        var open = true
        var full = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    /// Adds samples. True once, when they fill the buffer to the two-minute limit.
    /// After the buffer is full or closed, nothing more is kept.
    @discardableResult
    func add(_ samples: Data) -> Bool {
        lock.withLock { state in
            guard state.open, !state.full, !samples.isEmpty else { return false }
            let room = Wave.limitBytes - state.data.count
            if samples.count >= room {
                // Keep whole samples only, so the WAV ends cleanly.
                let even = room - room % 2
                if even > 0 { state.data.append(contentsOf: samples.prefix(even)) }
                state.full = true
                return true
            }
            state.data.append(samples)
            return false
        }
    }

    /// Stops taking sound. A tap still running on the audio thread cannot add afterwards.
    func close() {
        lock.withLock { $0.open = false }
    }

    /// Gives back everything collected and lets it go.
    func take() -> Data {
        lock.withLock { state in
            state.open = false
            let data = state.data
            state.data = Data()
            return data
        }
    }

    /// Bytes held right now, for tests.
    var count: Int { lock.withLock { $0.data.count } }
}
