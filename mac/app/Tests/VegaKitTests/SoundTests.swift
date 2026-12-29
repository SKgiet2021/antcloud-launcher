import Foundation
import Testing
@testable import VegaKit

// MARK: Sound room

@Test func soundRoomKeepsTheTail() {
    #expect(Sound.room(frames: 4800, from: 48000, to: 16000) == 1600 + 1024)
    #expect(Sound.room(frames: 4410, from: 44100, to: 16000) == 1600 + 1024)
    #expect(Sound.room(frames: 1, from: 48000, to: 48000, spare: 0) == 1)
}

@Test func soundRoomRefusesNumbersThatCannotBeUsed() {
    #expect(Sound.room(frames: 0, from: 48000, to: 16000) == nil)
    #expect(Sound.room(frames: -1, from: 48000, to: 16000) == nil)
    #expect(Sound.room(frames: 4800, from: 0, to: 16000) == nil)
    #expect(Sound.room(frames: 4800, from: -48000, to: 16000) == nil)
    #expect(Sound.room(frames: 4800, from: .nan, to: 16000) == nil)
    #expect(Sound.room(frames: 4800, from: .infinity, to: 16000) == nil)
    #expect(Sound.room(frames: 4800, from: 48000, to: 0) == nil)
    #expect(Sound.room(frames: 4800, from: 48000, to: .nan) == nil)
    #expect(Sound.room(frames: 4800, from: 48000, to: .infinity) == nil)
    #expect(Sound.room(frames: 4800, from: 48000, to: 16000, spare: -1) == nil)
    #expect(Sound.room(frames: Int.max, from: 1, to: 48000) == nil)
}

// MARK: Microphone repairs

/// What each failed try in a row is told: true means try again.
private func answers(_ tries: Int, failures: Int) -> [Bool] {
    var repairs = Repairs(tries)
    return (0..<failures).map { _ in repairs.failed() }
}

@Test func repairsTryAgainUntilTheyAreUsedUp() {
    #expect(answers(2, failures: 4) == [true, true, false, false])
}

@Test func repairsWithNothingLeftGiveUpAtOnce() {
    #expect(answers(0, failures: 1) == [false])
    #expect(answers(-3, failures: 1) == [false])
}
