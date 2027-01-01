import CoreGraphics
import Foundation
import ImageIO
import VegaKit

/// How a job of the live voice's own box ended. The first ending wins.
enum AgentEnd: Equatable, Sendable {
    /// The voice called finish. It tells the owner itself.
    case finished(say: String, done: Bool)
    /// The owner pressed Stop or took the hand, or the app is closing. `say` shows in the bar, `told` goes to the voice.
    case stopped(say: String, told: String)
    /// Opening the PC or a step failed, or the stream is gone.
    case failed(say: String)
}

/// One answer for one caller: the work's result, or nil when the job ended first.
/// The first of the two wins; a late offer is dropped and the waiter is resumed once.
@MainActor
final class AgentOnce<Value: Sendable> {
    private var waiting: CheckedContinuation<Value?, Never>?
    private var offered: Value?
    private var closed = false

    var isClosed: Bool { closed }

    func offer(_ value: Value) {
        guard !closed, offered == nil else { return }
        offered = value
        let waiter = waiting
        waiting = nil
        waiter?.resume(returning: value)
    }

    func close() {
        guard !closed else { return }
        closed = true
        let waiter = waiting
        waiting = nil
        waiter?.resume(returning: nil)
    }

    /// Returns at once when the job is already over or the answer already came.
    func wait() async -> Value? {
        if let offered { return offered }
        if closed { return nil }
        return await withCheckedContinuation { waiting = $0 }
    }
}

/// The ending of one job of the live voice's own box, and every call that waits for it.
/// The first ending wins; each waiting call is resumed once, at once, and later ones return at once.
@MainActor
final class AgentGate {
    private(set) var end: AgentEnd?
    private var closers: [() -> Void] = []
    private var waiters: [CheckedContinuation<AgentEnd, Never>] = []

    var isOver: Bool { end != nil }

    /// A one-shot wait for one call of the voice. Already closed when the job is over.
    func once<Value: Sendable>(of type: Value.Type = Value.self) -> AgentOnce<Value> {
        let once = AgentOnce<Value>()
        if end != nil { once.close() } else { closers.append { once.close() } }
        return once
    }

    @discardableResult
    func close(_ end: AgentEnd) -> AgentEnd {
        if let already = self.end { return already }
        self.end = end
        let closing = closers
        closers = []
        for close in closing { close() }
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(returning: end) }
        return end
    }

    /// Waits until the job ends; at once when it already has.
    func waitEnd() async -> AgentEnd {
        if let end { return end }
        return await withCheckedContinuation { waiters.append($0) }
    }
}

/// What the run task hands to begin while the PC is being opened.
enum AgentOpening {
    case hand(AgentHand)
    case failed(any Error)
}

/// The decisions of the live voice's own job, kept away from the PC so that they can be tried on their own.
enum AgentRun {
    static let stoppedByOwner = "The owner stopped it."
    static let finishedOver = "The job is over."
    static let askFirst = "Not done: " + QuickRun.askFirst
    static let closingNow = "Not done: " + QuickRun.closingNow
    static let alreadyBusy = "Not done: " + QuickRun.alreadyBusy
    static let wrongMode = "Not done: this mode shows or asks for each step; use do_on_pc."
    static let switchToDoIt = "Not done: this mode shows or asks for each step. Switch to Do it to let me work on your PC."
    static let noScreen = "Not done: the PC's screen is not open."
    static let doNotRetry = "Do not try this another way. Tell the owner."
    static let screenNow = "This is the screen now."
    /// The live voice asked the assistant to take a wish in a talk that does not hand over (the owner chose "live").
    static let noHandOver = "Not done: this talk doesn't hand anything to the assistant."

    /// The same first checks as quickFromTalk, and the two modes that are the assistant's work.
    nonisolated static func refusal(ask: Bool, closing: Bool, busy: Bool, show: Bool, everyStep: Bool, stream: Bool, handOver: Bool) -> String? {
        if ask { return askFirst }
        if closing { return closingNow }
        if busy { return alreadyBusy }
        if show || everyStep { return handOver ? wrongMode : switchToDoIt }
        if !stream { return noScreen }
        return nil
    }

    nonisolated static func notDone(_ why: String) -> String {
        let clean = why.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Not done." : "Not done: \(sentence(clean))"
    }

    /// What the owner reads and the voice is told when the owner stopped the job.
    nonisolated static func stopTold(because: String?, closing: Bool) -> String {
        if let because, !because.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return because }
        return closing ? QuickRun.closingNow : stoppedByOwner
    }

    /// What a call still waiting when the job ended gets back.
    nonisolated static func overReply(for end: AgentEnd?) -> AgentReply {
        let text: String
        switch end {
        case .finished: text = finishedOver
        case .stopped(_, let told): text = told
        case .failed(let say): text = say
        case .none: text = stoppedByOwner
        }
        return AgentReply(text: text, over: true)
    }

    /// The screen now, as the voice gets it.
    nonisolated static func screenReply(jpeg: Data, list: String, closeUp: Data? = nil) -> AgentReply {
        AgentReply(text: joined(screenNow, list), jpeg: jpeg, closeUp: closeUp)
    }

    /// What one step came to: the result, the screen after it, and whether it got anywhere.
    nonisolated static func actReply(say: String, list: String, jpeg: Data?, end: AgentResult.End, changed: Bool, act: AgentDo, then: [AgentDo] = [], closeUp: Data? = nil, actionChanges: [Bool] = []) -> AgentReply {
        var text = joined(say, list)
        if end == .refused { text = joined(sentence(text), doNotRetry) }
        return AgentReply(text: text, jpeg: jpeg, closeUp: closeUp, stuck: stuck(end: end, changed: changed, act: act, then: then, say: say), actionChanges: actionChanges)
    }

    /// A step that failed with words, with a fresh picture when one could be had.
    nonisolated static func errorReply(why: String, list: String = "", jpeg: Data? = nil, closeUp: Data? = nil) -> AgentReply {
        AgentReply(text: joined(why, list), jpeg: jpeg, closeUp: closeUp, stuck: true)
    }

    /// A look that failed without the stream being gone.
    nonisolated static func lookFailed(_ why: String) -> AgentReply {
        AgentReply(text: QuickRun.notSeen(why), stuck: true)
    }

    /// The stream is gone: the job ends with the sentence quickFromTalk's failure uses.
    nonisolated static func noStreamReply() -> AgentReply {
        AgentReply(text: PilotError.noStream.localizedDescription, over: true)
    }

    /// A step that did not carry out or left the screen as it was. A wait, volume, mute or a placed window is never
    /// stuck for an unchanged picture (a placed window was carried out when the helper said yes). A hover or slide
    /// that changes nothing is stuck. With `then`, every act of the step counts: the picture only judges the step
    /// when one of them is judged by it.
    nonisolated static func stuck(end: AgentResult.End, changed: Bool, act: AgentDo, then: [AgentDo] = [], say: String = "") -> Bool {
        if end != .did { return true }
        // Asking for a close-up worked even though it changed nothing.
        if say.hasPrefix("Not clicked yet:") { return false }
        let acts = [act] + then
        if acts.allSatisfy(notJudgedByPicture) { return false }
        return !changed
    }

    private nonisolated static func notJudgedByPicture(_ act: AgentDo) -> Bool {
        switch act {
        case .wait, .volume, .mute, .place, .owner, .lookClose, .sendToMac: return true
        default: return false
        }
    }

    /// What the bar shows and the diary notes as the end of a job the voice finished.
    nonisolated static func finishSay(_ say: String, done: Bool) -> String {
        let clean = say.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { return clean }
        return done ? "Done." : "Not done."
    }

    /// What the assistant remembers of a finished job: "wish: say".
    nonisolated static func remembered(wish: String, say: String) -> String {
        let a = flat(wish), b = flat(say)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return "\(a): \(b)"
    }

    /// The running to-do list in one line for the talk log.
    nonisolated static func listNote(_ job: AgentJob) -> String {
        let notes = job.todo.enumerated().map { n, point in
            "\(n + 1). [\(point.state.rawValue)] \(flat(point.text))"
        }.joined(separator: " | ")
        let wish = flat(job.wish)
        if wish.isEmpty { return notes }
        if notes.isEmpty { return wish }
        return wish + " | " + notes
    }

    /// One short line for the bar, at word where it can, so a step with `then` stays a short line.
    nonisolated static func shortLine(_ text: String, most: Int = 72) -> String {
        let one = flat(text)
        guard one.count > most, most > 1 else { return one }
        let cut = one.prefix(most - 1)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > most / 2 {
            return String(cut[..<space]) + "…"
        }
        return String(cut) + "…"
    }

    /// The words VoiceOver reads for a to-do point.
    nonisolated static func stateWords(_ state: AgentJob.State) -> String {
        switch state {
        case .done: "done"
        case .working: "working on it"
        case .open: "to do"
        case .left: "left out"
        }
    }

    /// The kind of a step for the times log: never the owner's words.
    nonisolated static func kind(of act: AgentDo) -> String {
        switch act {
        case .open: "open"
        case .site: "site"
        case .folder: "folder"
        case .show: "show"
        case .close: "close"
        case .click(_, let double, let right): double ? "double_click" : right ? "right_click" : "click"
        case .type: "type"
        case .fill: "fill"
        case .pick: "pick"
        case .tick: "tick"
        case .press: "press"
        case .scroll: "scroll"
        case .drag: "drag"
        case .hover: "hover"
        case .point(let p): p.action.rawValue == "double" ? "double_click" : p.action.rawValue == "right" ? "right_click" : p.action.rawValue
        case .lookClose: "look_close"
        case .slide: "slide"
        case .place: "place"
        case .volume: "volume"
        case .mute: "mute"
        case .wait: "wait"
        case .deleteFile: "delete_file"
        case .renameFile: "rename_file"
        case .moveFile: "move_file"
        case .sendToMac: "send_to_mac"
        case .emptyBin: "empty_bin"
        case .openBin: "open_bin"
        case .owner: "owner"
        case .teach: "teach"
        case .draw: "draw"
        }
    }

    /// The words of a step for its picture in the talk log.
    nonisolated static func stepWords(_ step: AgentStep) -> String {
        let see = flat(step.see)
        return see.isEmpty ? kind(of: step.act) : see
    }

    /// The picture the voice got, as an image for the talk log.
    nonisolated static func image(of jpeg: Data) -> CGImage? {
        guard !jpeg.isEmpty, let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private nonisolated static func joined(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }

    private nonisolated static func flat(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private nonisolated static func sentence(_ text: String) -> String {
        guard let last = text.last else { return text }
        return ".!?".contains(last) ? text : text + "."
    }
}
