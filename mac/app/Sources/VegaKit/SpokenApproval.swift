import Foundation

/// What a risky step's question came to. `otherWay` carries the owner's own words.
public enum ApprovalReply: Sendable, Equatable {
    case yes, no
    case otherWay(String)

    public var isYes: Bool {
        if case .yes = self { return true }
        return false
    }
}

/// Runs one spoken question before a risky step. Only the owner's own words or click decide.
///
/// Every event writes down what happened and when; `check()` alone draws the conclusions. There is
/// one timer, and it only calls `check()`, so a timer that comes late or for nothing does no harm.
@MainActor public final class SpokenApproval {
    public enum End: Sendable, Equatable { case yes, no, noAnswer, otherWay(String) }

    /// What the model is told when the owner refuses the way and asks for the same step another way.
    nonisolated public static let otherWayPrefix = "The owner does not want it this way. They said: \""

    nonisolated public static func otherWayMessage(_ said: String) -> String {
        let clean = said.replacingOccurrences(of: "\"", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "\(otherWayPrefix)\(clean)\". Do it the way they said."
    }

    typealias Now = @MainActor () -> Duration
    typealias Sleep = @MainActor (Duration) async -> Void
    typealias Read = @MainActor (_ heard: String, _ asked: String, _ money: Bool, _ names: [String]) -> SpokenAnswer

    static let quiet = Duration.seconds(0.9)          // this long without words: the sentence is over
    static let wordsLate = Duration.seconds(1.5)      // recognised words may arrive this late
    static let echoLate = Duration.seconds(2)         // the voice's own words may come back through the microphone this late
    static let voiceGone = Duration.seconds(4)        // speaking, but no sound for this long: it is done
    static let newSentence = Duration.seconds(1)      // a gap this long in the voice: it says something new
    static let voiceMustStart = Duration.seconds(5)
    static let patience = Duration.seconds(12)        // no answer for this long: ask again
    static let betweenTries = Duration.seconds(8)     // unclear words use up a try at most this often
    static let mostRepeats = 2
    /// Holds no "yes", "no" or "go ahead": the microphone may hear it, in any language it is said in.
    static let shortQuestion = "Shall I?"

    /// One question, from start to end.
    private final class Round {
        let question: String
        let money: Bool
        let names: [String]             // file and folder names in the question
        var asked: String               // all that the voice was given to say, for telling its echo
        var askedAt: Duration
        var voiceBegan: Duration?       // when the voice began to ask
        var askedOnceMore = false       // because the voice had not begun at all
        var repeats = 0
        var unclear = false             // the owner said something, but neither yes nor no
        var sentence: [String] = []     // all pieces since the last quiet
        var sure: [String] = []         // those of them surely spoken after the voice began
        var pending: Set<String> = []   // words the service can still correct
        var firstPiece: [String: Duration] = [:]  // kept through quiet until the item is final
        var unclearFinal = false
        var lastPiece = Duration.zero
        var speechAt: Duration?
        var heardSpeech = false
        var voiceWords: [String] = []   // transcript pieces since the last question

        init(question: String, money: Bool, names: [String], at now: Duration) {
            (self.question, self.money, self.names, asked, askedAt) = (question, money, names, question, now)
        }

        func clearSentence() {
            (sentence, sure, pending, unclearFinal) = ([], [], [], false)
            speechAt = nil
            heardSpeech = false
        }
    }

    private let now: Now
    private let sleep: Sleep
    private let read: Read
    private let ask: @MainActor (String) -> Void
    private let ended: @MainActor (End) -> Void
    private var round: Round?
    private var timer: Task<Void, Never>?
    // The voice is followed between questions too: it may still be in an older sentence at start().
    private var speaking = false
    private var lastSound = Duration.zero
    private var voiceEnded = Duration.zero
    /// Sound handed to the loudspeaker that has not finished playing yet.
    private var playing = false
    /// When the loudspeaker really finished the sound of this voice turn.
    private var playedEnd = Duration.zero
    private var soundInTurn = false
    private var soundAt = Duration.zero
    /// Without news from the loudspeaker for this long the sound counts as over, so that a question never hangs.
    static let soundLost = Duration.seconds(30)

    /// `ask`: has the voice say something to the owner. `ended`: called exactly once for each start.
    public convenience init(ask: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (End) -> Void) {
        let born = ContinuousClock.now
        self.init(
            now: { ContinuousClock.now - born },
            sleep: { try? await Task.sleep(for: $0) },
            read: { SpokenAnswer.read($0, asked: $1, money: $2, names: $3) },
            ask: ask, ended: ended)
    }

    /// For tests: time and the reader come from outside.
    init(
        now: @escaping Now, sleep: @escaping Sleep, read: @escaping Read,
        ask: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (End) -> Void
    ) {
        (self.now, self.sleep, self.read, self.ask, self.ended) = (now, sleep, read, ask, ended)
    }

    deinit { timer?.cancel() }

    public var isOpen: Bool { round != nil }
    var questionBegan: Bool { round?.voiceBegan != nil }

    /// The owner's words so far read as a yes. Noise, early words and the voice's own echo do not.
    var soundsAgreed: Bool { round.map { $0.pending.isEmpty && isYes($0) } ?? false }

    public func start(question: String, money: Bool, names: [String] = []) {
        while isOpen { finish(.no) }    // while: `ended` may itself have started another one
        let round = Round(question: question, money: money, names: names, at: now())
        self.round = round
        say(question, round)
    }

    func transcript(itemId: String, piece: String, final: String?) {
        guard let round else { return }
        let hasWords = piece.contains { !$0.isWhitespace }
        let time = now()
        let first = round.firstPiece[itemId]
        if let final {
            round.firstPiece[itemId] = nil
            let pending = round.pending.remove(itemId) != nil
            let answer = read(final, round.asked, round.money, round.names)
            if answer == .otherWay { return finish(.otherWay(Self.spokenWords(final))) }
            if answer == .no { return finish(.no) }
            guard pending || hasWords else { return }
            if answer != .yes { round.unclearFinal = true }
            // A correction cannot bring back a discarded sentence or turn an echo into an answer.
            if answer == .yes, first != nil, !pending || isEcho(round) { return check() }
            if !hasWords { return check() }
        } else if hasWords {
            round.firstPiece[itemId] = first ?? time
            round.pending.insert(itemId)
        }
        heard(piece, at: time, started: first ?? time)
    }

    /// A transcript can be Vega's own words, even when the microphone heard nothing.
    func microphoneSpeech(age: Duration = .zero) {
        guard let round, let began = round.voiceBegan, !playing else { return }
        let speech = now() - age
        guard speech >= began, speech >= round.askedAt else { return }
        round.speechAt = speech
    }

    /// A piece of the owner's words. Pieces of one sentence come one after the other, some only 100 ms apart.
    public func heard(_ piece: String) {
        let time = now()
        heard(piece, at: time, started: time)
    }

    private func heard(_ piece: String, at time: Duration, started: Duration) {
        guard let round, piece.contains(where: { !$0.isWhitespace }) else { return }
        // No check() before the piece is written down: if the timer is late, "no wait" must still win.
        round.lastPiece = time
        round.sentence.append(piece)
        // Words come up to 1.5 s late and carry no time of their own. One that arrives within 1.5 s
        // after the voice began may have been spoken before the question, so it can never make a yes.
        // The price: a real yes in that first moment is not taken either, and the owner is asked again.
        if let began = round.voiceBegan, started >= began + Self.wordsLate {
            // Later sound cannot vouch for words that already arrived.
            if piece.contains(where: { $0.isLetter || $0.isNumber }) {
                let recent = round.speechAt.map { $0 <= time && time - $0 <= Self.wordsLate } ?? false
                round.heardSpeech = recent && (round.sure.isEmpty || round.heardSpeech)
            }
            round.sure.append(piece)
        }
        // Also read without spaces between: a piece may end in the middle of a word ("do n" + "ot").
        let whole = answer(round.sentence, round)
        let joinedText = round.sentence.joined()
        let joined = read(joinedText, round.asked, round.money, round.names)
        if whole == .otherWay || joined == .otherWay {
            finish(.otherWay(Self.spokenWords(round.sentence.joined(separator: " "))))
        } else if whole == .no || joined == .no {
            // A refusal of the way may still be followed by the other way in the next piece.
            if SpokenAnswer.mayStillBeOtherWay(round.sentence.joined(separator: " ")) {
                setTimer()
            } else {
                finish(.no)
            }
        } else {
            setTimer()
        }
    }

    /// The voice is making sound.
    public func voiceSpeaks() {
        let time = now()
        let isNew = !speaking || time >= lastSound + Self.newSentence
        if !speaking { soundInTurn = false }
        (speaking, lastSound) = (true, time)
        // The rest of a sentence from before start() is not the question.
        if let round, round.voiceBegan == nil, isNew { round.voiceBegan = time }
        setTimer()
    }

    /// Sound was handed to the loudspeaker. It may still play after the service ends its turn.
    public func voiceSound() {
        (soundInTurn, playing, soundAt) = (true, true, now())
        setTimer()
    }

    /// The loudspeaker really finished playing the voice's sound.
    public func voicePlayed() {
        guard playing else { return }
        (playing, playedEnd) = (false, now())
        check()
    }

    /// What the voice really says. The same words right after it are most likely its own, from the loudspeaker.
    public func voiceSays(_ text: String) { round?.voiceWords.append(text) }

    /// The voice has finished its turn.
    public func voiceDone() {
        guard speaking else { return }
        (speaking, voiceEnded) = (false, now())
        check()
    }

    /// A broken connection can cut off the rest of a "yes, but wait".
    func reconnecting() {
        guard let round else { return }
        let time = now()
        (speaking, voiceEnded) = (false, time)
        if playing { (playing, playedEnd) = (false, time) }
        round.clearSentence()
        round.voiceBegan = nil
        round.askedOnceMore = false
        setTimer()
    }

    /// The owner clicked after all: that decides at once.
    public func clicked(_ yes: Bool) { finish(yes ? .yes : .no) }

    /// Stop, end of the talk, the step is gone: closes with .no, or does nothing if it is not open.
    public func cancel() { finish(.no) }

    // MARK: - Deciding

    private func check() {
        guard let round else { return }
        let time = now()
        // Counted from here: a moment that passes while the words are read must not be missed.
        defer { setTimer(after: time) }
        if speaking, time >= lastSound + Self.voiceGone { (speaking, voiceEnded) = (false, lastSound) }

        if playing, time >= soundAt + Self.soundLost { (playing, playedEnd) = (false, time) }

        let isYes = isYes(round)
        if !round.sentence.isEmpty, time >= round.lastPiece + Self.quiet, !isYes {
            let said = answer(round.sentence, round)
            if said == .otherWay { finish(.otherWay(Self.spokenWords(round.sentence.joined(separator: " ")))); return }
            if said == .no { finish(.no); return }
            if isUnclearAnswer(round) { round.unclear = true }
            round.clearSentence()
        }
        if speaking { return }
        if isYes && round.pending.isEmpty {
            // Quiet also counts from the voice's end: the last words of the question may change the owner's mind.
            if time >= max(round.lastPiece, voiceEnded) + Self.quiet { finish(.yes) }
            return
        }
        // Her buffered sound is still in the room: wait before asking again, but a real yes above counted.
        if playing { return }
        // The echo window after her real playback ends is not a time to ask her again.
        if time < echoEnd + Self.echoLate { return }

        let waitingSince = max(round.askedAt, voiceEnded)
        if round.voiceBegan == nil, !round.askedOnceMore {
            guard time >= waitingSince + Self.voiceMustStart else { return }
            round.askedOnceMore = true
            say(round.question, round)
        } else if time >= waitingSince + Self.patience
            || (round.unclear && round.sentence.isEmpty && time >= round.askedAt + Self.betweenTries) {
            askAgain(round)
        }
    }

    private func askAgain(_ round: Round) {
        guard round.repeats < Self.mostRepeats else { return finish(.noAnswer) }
        if !round.pending.isEmpty { round.clearSentence() }
        round.repeats += 1
        // Short only if the voice has begun: a yes to a bare "Shall I?" would be a yes to nothing.
        guard round.voiceBegan != nil else { return say(round.question, round) }
        round.asked = round.question + " " + Self.shortQuestion
        say(Self.shortQuestion, round)
    }

    private func say(_ words: String, _ round: Round) {
        round.speechAt = nil
        (round.askedAt, round.unclear, round.voiceWords) = (now(), false, [])
        setTimer()
        ask(words)      // last: it may call back into here
    }

    private static func spokenWords(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func finish(_ end: End) {
        guard round != nil else { return }
        round = nil
        timer?.cancel()
        timer = nil
        ended(end)      // last: it may start the next question
    }

    // MARK: - Reading

    private func answer(_ pieces: [String], _ round: Round) -> SpokenAnswer {
        read(pieces.joined(separator: " "), round.asked, round.money, round.names)
    }

    /// The whole sentence must be a yes, and the surely new part of it alone as well.
    private func isYes(_ round: Round) -> Bool {
        round.heardSpeech && !round.unclearFinal && !round.sure.isEmpty && !isEcho(round)
            && answer(round.sure, round) == .yes && answer(round.sentence, round) == .yes
    }

    /// When the voice's sound really ended: the loudspeaker's end for sound, else the service's turn end.
    private var echoEnd: Duration { soundInTurn ? playedEnd : voiceEnded }

    private func isEcho(_ round: Round) -> Bool {
        // The echo window runs from the end of what is really played, not from the service's end of the turn.
        guard speaking || playing || round.lastPiece <= echoEnd + Self.echoLate else { return false }
        func parts(_ pieces: [String]) -> [String] {
            pieces.joined(separator: " ").lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        // The two transcripts can split words in different places. Match whole pieces at both ends.
        let heard = parts(round.sentence).joined(), voice = parts(round.voiceWords)
        for start in voice.indices {
            var rest = heard[...]
            for word in voice[start...] {
                guard rest.hasPrefix(word) else { break }
                rest = rest.dropFirst(word.count)
                if rest.isEmpty { return true }
            }
        }
        return false
    }

    /// Talk from before the question, and the voice's own words in the microphone, are no answer at all.
    private func isUnclearAnswer(_ round: Round) -> Bool {
        guard let began = round.voiceBegan, round.lastPiece >= began else { return false }
        return !Self.words(round.sentence.joined(separator: " ")).isSubset(of: Self.words(round.asked))
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)).subtracting([""])
    }

    // MARK: - Time

    /// Wakes check() at the next moment at which anything could change.
    private func setTimer(after checked: Duration? = nil) {
        timer?.cancel()
        timer = nil
        guard let round else { return }
        let time = checked ?? now(), waitingSince = max(round.askedAt, voiceEnded)
        let moments = [
            round.lastPiece + Self.quiet, voiceEnded + Self.quiet, lastSound + Self.voiceGone,
            echoEnd + Self.echoLate, soundAt + Self.soundLost, waitingSince + Self.voiceMustStart, waitingSince + Self.patience,
            round.askedAt + Self.betweenTries,
        ]
        guard let next = moments.filter({ $0 > time }).min() else { return }
        let wait = max(.zero, next - now())
        timer = Task { [weak self, sleep] in
            await sleep(wait)
            if !Task.isCancelled { self?.check() }
        }
    }
}
