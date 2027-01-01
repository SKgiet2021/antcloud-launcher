import CoreGraphics
import Foundation

/// File commands of the helper on the PC: find a file, then delete, rename or move it, or work with the Recycle Bin.
extension AgentHand {
    static let oldForFiles = "The helper on this PC is too old for that. Do it with the mouse."
    static let oldForSend = "Your PC's helper is too old to send files to the Mac. Run the update once."
    static let notConfirmed = "I can't confirm that it worked."

    private enum FilePick {
        case found(HelperFile)
        case failed(AgentResult)
    }

    /// nil when the helper can work with files (and `act`, when given); otherwise what to tell the voice.
    func filesReady(_ view: AgentView, act: String? = nil, old: String = AgentHand.oldForFiles) async throws -> AgentResult? {
        guard let helper else { return cant("There is no helper on this PC. Do it with the mouse.", view: view) }
        let lists: HelperLists
        do {
            lists = try await helper.lists()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return cant(Self.reason(error), view: view)
        }
        guard lists.can?.contains("files") == true else { return cant(Self.oldForFiles, view: view) }
        if let act, lists.can?.contains(act) != true { return cant(old, view: view) }
        return nil
    }

    func deleteFile(name: String, folder: String?, view: AgentView) async throws -> AgentResult {
        if let failure = try await filesReady(view) { return failure }
        guard let helper else { return cant(Self.oldForFiles, view: view) }
        switch try await findFile(name: name, folder: folder, helper: helper, view: view) {
        case .failed(let failed):
            return failed
        case .found(let file):
            let command = Command(act: "delete_file", name: file.name, folder: file.folder, id: file.id)
            let say = "Move \(Self.called(file)) from \(file.folder) to the Recycle Bin"
            return try await fileChange(command, say: say, fallback: "Moved \(file.name) to the Recycle Bin.", helper: helper, view: view, file: file)
        }
    }

    func renameFile(name: String, folder: String?, to: String, view: AgentView) async throws -> AgentResult {
        if let failure = try await filesReady(view) { return failure }
        guard let helper else { return cant(Self.oldForFiles, view: view) }
        switch try await findFile(name: name, folder: folder, helper: helper, view: view) {
        case .failed(let failed):
            return failed
        case .found(let file):
            let newName = to.trimmingCharacters(in: .whitespacesAndNewlines)
            let command = Command(act: "rename_file", name: file.name, folder: file.folder, to: newName, id: file.id)
            let say = "Rename \(Self.called(file)) in \(file.folder) to \(newName)"
            return try await fileChange(command, say: say, fallback: "Renamed \(file.name) to \(newName).", helper: helper, view: view, file: file, requested: (name, folder))
        }
    }

    func moveFile(name: String, folder: String?, to: String, view: AgentView) async throws -> AgentResult {
        if let failure = try await filesReady(view) { return failure }
        guard let helper else { return cant(Self.oldForFiles, view: view) }
        switch try await findFile(name: name, folder: folder, helper: helper, view: view) {
        case .failed(let failed):
            return failed
        case .found(let file):
            let target = to.trimmingCharacters(in: .whitespacesAndNewlines)
            let command = Command(act: "move_file", name: file.name, folder: file.folder, to: target, id: file.id)
            let say = "Move \(Self.called(file)) from \(file.folder) to \(target)"
            return try await fileChange(command, say: say, fallback: "Moved \(file.name) to \(target).", helper: helper, view: view, file: file, requested: (name, folder))
        }
    }

    func sendToMac(name: String, folder: String?, view: AgentView) async throws -> AgentResult {
        if let failure = try await filesReady(view, act: "send_to_mac", old: Self.oldForSend) { return failure }
        guard let helper else { return cant(Self.oldForFiles, view: view) }
        switch try await findFile(name: name, folder: folder, helper: helper, view: view) {
        case .failed(let failed):
            return failed
        case .found(let file):
            guard !file.dir else { return cant("I can send one file at a time. Zip the folder first.", view: view) }
            let command = Command(act: "send_to_mac", name: file.name, folder: file.folder, id: file.id)
            let say = "Send \(file.name) to your Mac"
            let answer = "Your PC put \(file.name) in the folder for the Mac. This Mac fetches it now into Downloads, From PC, if the switch in Settings, Files is on."
            let done = try await fileChange(command, say: say, fallback: answer, helper: helper, view: view, file: file, requested: (name, folder))
            guard done.end == .did else { return done }
            return AgentResult(end: .did, say: answer, view: done.view, changed: done.changed, changes: done.changes)
        }
    }

    func emptyBin(view: AgentView) async throws -> AgentResult {
        if let failure = try await filesReady(view) { return failure }
        guard let helper else { return cant(Self.oldForFiles, view: view) }
        let info: FileAnswer
        do {
            info = try await helper.fileCommand(Command(act: "bin_info"))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return cant(Self.reason(error), view: view)
        }
        if info.done == false { return cant(info.say, view: view) }
        let say: String
        if let count = info.count {
            say = "Empty the Recycle Bin with \(count) \(count == 1 ? "item" : "items") for good"
        } else {
            say = "Empty the Recycle Bin for good"
        }
        let command = Command(act: "empty_bin", items: info.count, bytes: info.bytes, snapshot: info.snapshot)
        return try await fileChange(command, say: say, fallback: "Emptied the Recycle Bin.", helper: helper, view: view, binCount: info.count, binBytes: info.bytes, binSnapshot: info.snapshot)
    }

    func openBin(view: AgentView) async throws -> AgentResult {
        if let failure = try await filesReady(view) { return failure }
        guard let helper else { return cant(Self.oldForFiles, view: view) }
        let command = Command(act: "open_bin")
        let step = Step(say: "Open the Recycle Bin", move: .command(command), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        let before = pass.fresh ?? view
        try Task.checkCancellation()
        let answer: FileAnswer
        do {
            answer = try await helper.fileCommand(command)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return cant(Self.reason(error), view: before)
        }
        let after = try await refreshAfterFile(before)
        let said = answer.say.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentResult(end: .did, say: said.isEmpty ? "Opened the Recycle Bin." : said, view: after, changed: true)
    }

    /// Finds one file for the voice, or the sentence that says why it can't choose.
    private func findFile(name: String, folder: String?, helper: any Helper, view: AgentView) async throws -> FilePick {
        let asked = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else {
            return .failed(cant("Tell me the name of the file as you see it on the screen.", view: view))
        }
        let answer: FileAnswer
        do {
            answer = try await helper.fileCommand(Command(act: "find_file", name: asked, folder: folder))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return .failed(cant(Self.reason(error), view: view))
        }
        guard !answer.files.isEmpty else {
            let said = answer.say.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(cant(said.isEmpty ? "I could not find a file called \"\(Self.clip(asked, 80))\"." : said, view: view))
        }
        var candidates = answer.files
        let exact = candidates.filter { $0.name.caseInsensitiveCompare(asked) == .orderedSame }
        if !exact.isEmpty { candidates = exact }
        if let folder {
            let there = candidates.filter { $0.folder.caseInsensitiveCompare(folder) == .orderedSame }
            if !there.isEmpty { candidates = there }
        }
        // When Explorer shows one of the folders, the files there win over the same name elsewhere.
        if let front = Self.front(view) {
            let here = candidates.filter { Self.showsFolder(front, $0.folder) }
            if !here.isEmpty { candidates = here }
        }
        if candidates.count == 1 { return .found(candidates[0]) }
        return .failed(cant(Self.severalFiles(candidates), view: view))
    }

    /// Whether this Explorer window shows exactly this folder: "Pictures 2025" is not "Pictures".
    static func showsFolder(_ title: String, _ folder: String) -> Bool {
        guard !folder.isEmpty else { return false }
        if AgentHand.same(title, folder) { return true }
        guard AgentHand.belongs(title, to: "File Explorer") else { return false }
        var page = AgentHand.page(of: title).trimmingCharacters(in: CharacterSet(charactersIn: " -–—|"))
        // Windows 11 counts the other tabs behind the folder's name.
        page = page.replacingOccurrences(of: #"\s+\S+ \d+ \S+( \S+)?$"#, with: "", options: page.range(of: #"\b(tabs?|registerkarten?)$"#, options: [.regularExpression, .caseInsensitive]) == nil ? [] : .regularExpression)
        return AgentHand.same(page, folder) || AgentHand.clean(page).hasSuffix("\\" + AgentHand.clean(folder))
    }

    /// A whole folder is much more than a file, so the question says so.
    private static func called(_ file: HelperFile) -> String { file.dir ? "the folder \(file.name) with everything in it" : file.name }

    static func severalFiles(_ files: [HelperFile]) -> String {
        func joined(_ parts: [String]) -> String {
            if parts.count <= 1 { return parts.first ?? "" }
            if parts.count == 2 { return parts[0] + " and " + parts[1] }
            return parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        }
        let folders = Set(files.map { $0.folder.lowercased() })
        let whereTheyAre: String
        if folders.count == 1, let folder = files.first?.folder, !folder.isEmpty {
            whereTheyAre = "\(joined(files.map(\.name))) in \(folder)"
        } else {
            whereTheyAre = joined(files.map { $0.folder.isEmpty ? $0.name : "\($0.name) in \($0.folder)" })
        }
        return "I found \(whereTheyAre). Ask the owner which one."
    }

    /// Asks the Guard, runs the change and believes only "done": true.
    /// Whether the owner's words hold the act, a part of the file's name or the place it goes to. No words: cannot tell.
    static func spokeOf(_ command: Command, in spoken: String) -> Bool {
        func parts(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let said = parts(spoken)
        guard !said.isEmpty else { return true }
        let acts: [String]
        switch command.act {
        case "rename_file": acts = ["renam", "name", "call", "umbenenn", "nenn"]
        case "send_to_mac": acts = ["send", "mac", "copy", "transfer", "download", "schick", "kopier"]
        default: acts = ["move", "put", "drag", "verschieb", "leg"]
        }
        if said.contains(where: { word in acts.contains { word.hasPrefix($0) } }) { return true }
        // The ending alone, like "txt", names no file.
        let name = command.name.map { ($0 as NSString).deletingPathExtension } ?? ""
        let wanted = Set(parts(name) + parts(command.to ?? "")).filter { $0.count >= 3 || $0.contains(where: \.isNumber) || !$0.allSatisfy(\.isASCII) }
        return said.contains { word in wanted.contains { $0 == word || (min($0.count, word.count) >= 4 && ($0.hasPrefix(word) || word.hasPrefix($0))) } }
    }

    private func fileChange(_ command: Command, say: String, fallback: String, helper: any Helper, view: AgentView,
                            file: HelperFile? = nil, requested: (name: String, folder: String?)? = nil, binCount: Int? = nil, binBytes: Int? = nil,
                            binSnapshot: String? = nil) async throws -> AgentResult {
        var risk: String?
        if file?.dir == true { risk = "This changes a whole folder." }
        else if let folder = requested?.folder, file?.folder.caseInsensitiveCompare(folder) != .orderedSame {
            risk = "The file is in a different folder."
        } else if let requested, file?.name.caseInsensitiveCompare(requested.name) != .orderedSame {
            risk = "The file name is different."
        }
        if risk == nil, ["move_file", "rename_file", "send_to_mac"].contains(command.act) {
            // A voice that lost its way sometimes invents a step. What nobody spoke of is asked first.
            let spoken = await ownerWords()
            if !Self.spokeOf(command, in: spoken) { risk = "You did not name this file." }
        }
        let step = Step(say: say, move: .command(command), risk: risk, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        let before = pass.fresh ?? view
        try Task.checkCancellation()
        let answer: FileAnswer
        do {
            // A screen check cannot tell if a file became a folder or another file of the same name while the owner was deciding.
            if let file, pass.fresh != nil {
                let current = try await helper.fileCommand(Command(act: "find_file", name: file.name, folder: file.folder))
                guard current.files.contains(file) else { return cant("The file changed while I was asking.", view: before) }
            } else if command.act == "empty_bin" {
                let current = try await helper.fileCommand(Command(act: "bin_info"))
                if current.done == false { return cant(current.say, view: before) }
                // Older helpers leave the snapshot out both times.
                if (binSnapshot == nil) != (current.snapshot == nil) {
                    return cant("Windows could not show what is in the Recycle Bin, so nothing was emptied.", view: before)
                }
                guard current.count == binCount, binBytes == nil || current.bytes == binBytes, current.snapshot == binSnapshot else {
                    return cant("The Recycle Bin changed while I was asking.", view: before)
                }
            }
            try Task.checkCancellation()
            answer = try await helper.fileCommand(command)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return cant(Self.reason(error), view: before)
        }
        guard answer.done == true else {
            return cant(Self.notConfirmed, view: before)
        }
        let after = try await refreshAfterFile(before)
        let said = answer.say.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentResult(end: .did, say: said.isEmpty ? fallback : said, view: after, changed: true)
    }

    private func refreshAfterFile(_ before: AgentView) async throws -> AgentView {
        do {
            return try await takeLook()
        } catch PilotError.noStream {
            throw PilotError.noStream
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return before
        }
    }
}
