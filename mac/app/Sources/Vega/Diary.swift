import Foundation
import VegaKit

/// Where the seconds of the last tasks went. Stays on this Mac: ~/Library/Logs/Antcloud/vega-times.log
/// It keeps only times, counts and kinds of steps: never the person's words, what they typed or what is on the screen.
@MainActor
final class Diary {
    static let file = URL.libraryDirectory.appending(path: "Logs/Antcloud/vega-times.log")
    /// The old app's log held the person's words.
    private static let old = URL.libraryDirectory.appending(path: "Logs/Vega Pilot/times.log")
    private var start = Date.now
    private var lines: [String] = []
    private var sums: [PilotEvent.Part: [Double]] = [:]

    init() {
        try? FileManager.default.removeItem(at: Self.old)
    }

    /// task is the person's words and is not written.
    func open(_ task: String) {
        start = .now
        sums = [:]
        lines = ["\n\(start.formatted(.iso8601))"]
    }

    func note(_ event: PilotEvent) {
        let at = String(format: "%6.2f", Date.now.timeIntervalSince(start))
        switch event {
        case .took(let part, let seconds):
            sums[part, default: []].append(seconds)
            lines.append(at + String(format: "  %@ %.2f", part.rawValue, seconds))
        case .step(let number, let step):
            // Only the kind of step: the first word of the deed, such as click or type.
            let kind = step.deed.split(separator: " ").first.map(String.init) ?? ""
            lines.append("\(at)  \(number). \(kind)")
        case .refused:
            lines.append("\(at)  refused")
        case .helper(let on):
            lines.append("\(at)  helper on the PC: \(on ? "yes" : "no")")
        case .unclear:
            lines.append("\(at)  unclear")
        default: break
        }
    }

    /// end is Vega's answer and may hold what is on the screen; only the outcome (a kind of ending) is written.
    func close(_ end: String, outcome: String) {
        guard !lines.isEmpty else { return }
        lines.append(String(format: "%6.2f  end: %@", Date.now.timeIntervalSince(start), outcome))
        for part in PilotEvent.Part.allCases {
            guard let all = sums[part]?.sorted(), let longest = all.last else { continue }
            lines.append(String(format: "        %@: %d times, usually %.2f s, longest %.2f s, together %.1f s", part.rawValue, all.count, all[all.count / 2], longest, all.reduce(0, +)))
        }
        let text = Data((lines.joined(separator: "\n") + "\n").utf8)
        lines = []
        let manager = FileManager.default
        try? manager.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only the newest tasks are worth keeping.
        let kept = ((try? Data(contentsOf: Self.file)) ?? Data()).suffix(200_000)
        try? (kept + text).write(to: Self.file, options: .atomic)
        // The diary belongs to the owner alone.
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
    }
}
