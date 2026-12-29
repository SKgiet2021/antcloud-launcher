import Foundation

/// Decides when the model's voice is held back after the owner said yes to a spoken question.
///
/// The window opens with the owner's yes and closes when the asked step's result has gone out,
/// when the question ends for another reason, or after 12 seconds. A sentence that was held when the
/// window closes stays held to its end (turn complete, interruption, or a 1 second pause in the sound).
/// Time is passed in, so every rule can be tried without real timers.
struct HeldVoice: Sendable {
    /// The longest one answer may hold the voice back.
    static let longest = Duration.seconds(12)
    /// A gap this long in the voice means a new sentence.
    static let pause = Duration.seconds(1)
    /// This long with nothing from her after the result gets one short tell.
    static let silence = Duration.milliseconds(2500)

    /// The window is open: anything the model says now is held back.
    private(set) var isHolding = false
    /// The owner answered and the asked step's result has not gone out yet.
    private(set) var isAwaitingResult = false

    /// An answer was given and not ended by no, unclear, a stop or the end of the talk.
    private var active = false
    private var startedAt: Duration?
    private var resultAt: Duration?
    /// The current sentence has had held output: it stays held to its end.
    private var heldSentence = false
    private var sentenceOpen = false
    private var lastVoice: Duration?
    /// A new tool call came: the job goes on by itself, so no tell is needed.
    private var newCall = false
    /// She spoke freely after the result: she is already telling the owner.
    private var saidAfterResult = false
    private var told = false

    /// The owner said yes to an open spoken question. True when a new hold starts.
    @discardableResult
    mutating func ownerAnswered(now: Duration) -> Bool {
        advance(now)
        guard !isHolding, !isAwaitingResult else { return false }
        active = true
        isAwaitingResult = true
        isHolding = true
        startedAt = now
        resultAt = nil
        newCall = false
        saidAfterResult = false
        told = false
        return true
    }

    /// The model is making sound. True when this sound must be held back.
    mutating func sound(now: Duration) -> Bool { output(now: now) }

    /// The model's words. True when these words must be held back.
    mutating func words(now: Duration) -> Bool { output(now: now) }

    private mutating func output(now: Duration) -> Bool {
        advance(now)
        if !sentenceOpen {
            sentenceOpen = true
            heldSentence = false
        }
        lastVoice = now
        if isHolding {
            heldSentence = true
            return true
        }
        if heldSentence { return true }
        if resultAt != nil { saidAfterResult = true }
        return false
    }

    /// The model finished its turn or was interrupted: the sentence is over.
    mutating func sentenceEnded(now: Duration) {
        advance(now)
        end()
    }

    /// The asked step's result has gone out to the model. True when it belonged to this answer.
    @discardableResult
    mutating func resultSent(now: Duration) -> Bool {
        advance(now)
        guard isAwaitingResult else { return false }
        isAwaitingResult = false
        isHolding = false
        resultAt = now
        return true
    }

    /// The question is over without a result: no, no answer, unclear, a click, a stop, the end of the job or talk.
    mutating func ended(now: Duration) {
        advance(now)
        active = false
        isAwaitingResult = false
        isHolding = false
        resultAt = nil
        newCall = false
        saidAfterResult = false
        told = false
    }

    /// A tool call came: the job goes on with a step of its own.
    mutating func toolCall(now: Duration) {
        advance(now)
        // What she says after the call's answer is new, even within the same turn.
        end()
        guard active else { return }
        newCall = true
    }

    /// True once, when she was held, the result went out, and she has said nothing for 2.5 seconds.
    mutating func tellDue(now: Duration) -> Bool {
        advance(now)
        guard active, let at = resultAt, !told, !newCall, !saidAfterResult else { return false }
        guard now >= at + Self.silence else { return false }
        told = true
        return true
    }

    /// How long until the next moment that needs a look: the 12 second limit or the tell after silence.
    mutating func nextWake(now: Duration) -> Duration? {
        advance(now)
        var next: Duration?
        if isHolding, let start = startedAt {
            next = max(.zero, start + Self.longest - now)
        }
        if active, let at = resultAt, !told, !newCall, !saidAfterResult {
            let wait = max(.zero, at + Self.silence - now)
            next = next.map { min($0, wait) } ?? wait
        }
        return next
    }

    private mutating func advance(_ now: Duration) {
        if sentenceOpen, let last = lastVoice, now >= last + Self.pause {
            end()
        }
        if isHolding, let start = startedAt, now >= start + Self.longest {
            isHolding = false
        }
    }

    private mutating func end() {
        sentenceOpen = false
        heldSentence = false
        lastVoice = nil
    }
}
