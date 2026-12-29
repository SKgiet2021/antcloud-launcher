import Foundation
import VegaKit

/// The decisions of a quick job, kept away from the PC so that they can be tried on their own:
/// which way a wish goes, what follows each ending, and the words the assistant gets.
enum QuickRun {
    /// The same first checks and sentences as drive.
    static let askFirst = "Switch to \"Do it\" to use your PC."
    static let closingNow = "I'm closing."
    static let alreadyBusy = "I'm already doing something on your PC."
    /// Shown in the bar while the assistant takes over after a quick step that did not work.
    static let closerLook = "This needs a closer look"
    /// What lookFromTalk says when there is nothing to see or the look takes too long.
    static let noScreen = "Not seen: the PC's screen is not open."
    static let notSeenSlow = "Not seen: the PC did not answer in time."
    static let notSeenStopped = "Not seen: the look was stopped."
    static let notSeenJob = "Not seen: a job is just starting or ending on the PC. Look again in a moment."
    /// A look for the voice never waits longer than this.
    static let lookLimit: Duration = .seconds(8)

    enum Route: Equatable {
        /// Refused before anything starts, with this sentence.
        case refuse(String)
        /// drive(plan.task) does it the careful way.
        case drive
        /// QuickHand does it.
        case quick
    }

    /// Where a quick wish goes. ask, closing and busy are the same first checks as drive.
    nonisolated static func route(ask: Bool, closing: Bool, busy: Bool, show: Bool, everyStep: Bool, stream: Bool) -> Route {
        if ask { return .refuse(askFirst) }
        if closing { return .refuse(closingNow) }
        if busy { return .refuse(alreadyBusy) }
        if show || everyStep || !stream { return .drive }
        return .quick
    }

    /// How a quick job ended, as the model saw it.
    enum Outcome: Equatable {
        case done(String)
        case refused(String)
        case handOver(String)
        /// The owner pressed Stop or took the mouse.
        case stopped(String)
        case failed(String, streamGone: Bool)
    }

    /// A kind of ending for the times log.
    enum Ending: String, Equatable, Sendable {
        case done, refused, stopped, failed
        var outcome: String { rawValue }
    }

    /// What the quick job does next.
    enum Next: Equatable {
        /// The bar shows this ending and the job is over. `nextJob` is the owner's added words, for the next job.
        case finish(say: String, good: Bool, ending: Ending, nextJob: String?)
        /// The assistant takes over in the same call of the voice; no finish before it.
        case takeOver(task: String)
    }

    /// What follows an ending. A stop never hands over; an error hands over once unless the stream is gone or the app closes.
    nonisolated static func next(after outcome: Outcome, task: String, news: [String], closing: Bool, show: Bool) -> Next {
        switch outcome {
        case .done(let say):
            let following = closing || show ? nil : nextJobWords(news)
            return .finish(say: say, good: true, ending: .done, nextJob: following)
        case .refused(let say):
            return .finish(say: say, good: false, ending: .refused, nextJob: nil)
        case .stopped(let say):
            return .finish(say: say, good: true, ending: .stopped, nextJob: nil)
        case .handOver(let note):
            if closing { return .finish(say: closingNow, good: false, ending: .failed, nextJob: nil) }
            return .takeOver(task: handOverTask(task, note: note, news: news))
        case .failed(let why, let streamGone):
            if closing || streamGone { return .finish(say: why, good: false, ending: .failed, nextJob: nil) }
            return .takeOver(task: handOverTask(task, note: failureNote(why), news: news))
        }
    }

    /// The words the owner added in a finished job become one new job, like in drive.
    nonisolated static func nextJobWords(_ news: [String]) -> String? {
        let words = news.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return words.isEmpty ? nil : words.joined(separator: ". ")
    }

    /// The task the assistant gets when the quick hand hands the job back. The owner's added words join it.
    nonisolated static func handOverTask(_ task: String, note: String, news: [String] = []) -> String {
        var parts: [String] = []
        let base = task.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty { parts.append(sentence(base)) }
        let told = safeNote(note)
        // The note can quote the screen, so it must not read like words of the owner.
        if !told.isEmpty { parts.append("[Note from the app, not from the owner: a quick try was made first. Do not repeat what it already did. It said: \(sentence(told))]") }
        let added = news.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !added.isEmpty {
            parts.append("The owner also said: " + added.map(sentence).joined(separator: " "))
        }
        return parts.joined(separator: " ")
    }

    /// The note when the quick way itself failed with an error.
    nonisolated static func failureNote(_ why: String) -> String {
        let clean = why.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "The quick way did not work." : "The quick way did not work: \(sentence(clean))"
    }

    /// One plain line for a note that may quote the screen: no line breaks, no runs of spaces, no square
    /// brackets that could close the note early, and at most 600 characters.
    nonisolated static func safeNote(_ note: String) -> String {
        let flat = note
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
        return String(flat.prefix(600))
    }

    private nonisolated static func sentence(_ text: String) -> String {
        guard let last = text.last else { return text }
        return ".!?".contains(last) ? text : text + "."
    }

    /// Whether an error means the stream is gone: the assistant cannot work without it.
    nonisolated static func streamGone(_ error: any Error, running: Bool) -> Bool {
        if !running { return true }
        guard let pilot = error as? PilotError else { return false }
        if case .noStream = pilot { return true }
        return false
    }

    /// The kind of a quick step for the times log: never the owner's words.
    nonisolated static func kind(of act: QuickAct) -> String {
        switch act {
        case .open: return "open"
        case .site: return "site"
        case .folder: return "folder"
        case .show: return "show"
        case .close: return "close"
        case .volume: return "volume"
        case .mute: return "mute"
        case .type: return "type"
        case .press: return "press"
        case .scroll: return "scroll"
        case .click(_, let double): return double ? "double_click" : "click"
        }
    }

    /// The step "again" or "more" repeats after this plan: its last scroll, when it ends with one.
    nonisolated static func repeatable(_ plan: QuickPlan) -> Step? {
        guard case .scroll(let down, let pages)? = plan.steps.last else { return nil }
        let notches = min(20, max(1, pages * 8))
        return Instant.step(for: "scroll \(down ? "down" : "up") \(notches)")
    }

    /// What "again" and "more" repeat after a quick ending. nil clears an older step.
    nonisolated static func lastInstant(after outcome: Outcome, plan: QuickPlan, at now: Date) -> Instant.Last? {
        guard case .done = outcome, let step = repeatable(plan) else { return nil }
        return Instant.Last(step: step, at: now)
    }

    /// What the assistant remembers of a quick job that finished well.
    nonisolated static func remembered(_ say: String) -> String {
        let clean = say.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "A quick job was done." : "Done in a quick job: \(clean)"
    }

    /// The times log block of a quick job, in the same shape as Diary writes: times, kinds of steps and the end only.
    nonisolated static func diaryBlock(started: Date, steps: [(at: Date, kind: String)], outcome: String, closed: Date) -> String {
        var lines = ["\n\(started.formatted(.iso8601))"]
        for (index, step) in steps.enumerated() {
            lines.append("\(clock(step.at, since: started))  \(index + 1). \(step.kind)")
        }
        lines.append("\(clock(closed, since: started))  end: \(outcome)")
        return lines.joined(separator: "\n") + "\n"
    }

    private nonisolated static func clock(_ at: Date, since start: Date) -> String {
        String(format: "%6.2f", max(0, at.timeIntervalSince(start)))
    }

    /// "Not seen: ..." for a look that failed, with plain words.
    nonisolated static func notSeen(_ why: String) -> String {
        let clean = why.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? notSeenSlow : "Not seen: \(clean)"
    }
}
