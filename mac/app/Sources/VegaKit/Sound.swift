import Foundation

/// Numbers for sound on its way from one sample rate to another.
public enum Sound {
    /// Frames to reserve when `frames` at `from` become sound at `to`, plus spare room for the tail.
    /// nil for numbers that cannot be used, so no caller divides by zero or asks for too many frames.
    public static func room(frames: Int, from: Double, to: Double, spare: Int = 1024) -> Int? {
        guard frames > 0, from.isFinite, from > 0, to.isFinite, to > 0, spare >= 0 else { return nil }
        let wanted = Double(frames) * to / from
        guard wanted.isFinite, wanted >= 0 else { return nil }
        let room = wanted.rounded(.down) + Double(spare)
        guard room.isFinite, room <= Double(UInt32.max) else { return nil }
        return Int(room)
    }
}

/// How many more times a broken microphone is rebuilt before the talk ends.
public struct Repairs: Sendable, Equatable {
    private var left: Int

    public init(_ tries: Int) { left = max(0, tries) }

    /// Counts one failed try. True if another try is allowed.
    public mutating func failed() -> Bool {
        guard left > 0 else { return false }
        left -= 1
        return true
    }
}
