import AVFoundation

/// Short game sounds, made of square waves like an old console's.
@MainActor
final class Chip {
    enum Sound {
        case pickUp, insert, jump, coin, clear, start, pause

        /// Pitch in hertz and length in seconds. A pitch of 0 is silence.
        var notes: [(Double, Double)] {
            switch self {
            case .pickUp: [(440, 0.05), (587, 0.07)]
            case .insert: [(98, 0.07), (65, 0.10), (0, 0.12), (262, 0.07), (392, 0.07), (523, 0.07), (784, 0.22)]
            case .jump: [(330, 0.03), (415, 0.03), (523, 0.03), (659, 0.05)]
            case .coin: [(988, 0.05), (1319, 0.16)]
            case .clear: [(523, 0.10), (659, 0.10), (784, 0.10), (1047, 0.16), (784, 0.09), (1047, 0.34)]
            case .start: [(784, 0.06), (1047, 0.06), (1568, 0.26)]
            case .pause: [(330, 0.12), (247, 0.22)]
            }
        }
    }

    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    private var next = 0
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!

    init() {
        for _ in 0..<4 {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            players.append(player)
        }
        engine.mainMixerNode.outputVolume = 0.10
    }

    func play(_ sound: Sound) {
        // Without a speaker the show goes on in silence.
        if !engine.isRunning { try? engine.start() }
        guard engine.isRunning, let buffer = buffer(sound.notes) else { return }
        let player = players[next]
        next = (next + 1) % players.count
        player.stop()
        player.scheduleBuffer(buffer)
        player.play()
    }

    func stop() {
        engine.stop()
    }

    private func buffer(_ notes: [(Double, Double)]) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let frames = notes.reduce(0) { $0 + Int($1.1 * rate) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let out = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        var at = 0
        for (pitch, length) in notes {
            let count = Int(length * rate)
            for index in 0..<count {
                let time = Double(index) / rate
                let wave: Double = pitch == 0 ? 0 : ((time * pitch).truncatingRemainder(dividingBy: 1) < 0.25 ? 1 : -0.35)
                let edge = min(1, Double(index) / 60, Double(count - index) / 400)
                out[at + index] = Float(wave * edge * (1 - 0.6 * Double(index) / Double(count)))
            }
            at += count
        }
        return buffer
    }
}
