import Foundation
import Testing
import VegaKit
@testable import Vega

@Suite("Routines in the model")
struct RoutinesModelTests {
    private static func tempFolder() -> URL {
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let folder = base.appending(path: "antcloud-routines-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @MainActor private static func makeModel(_ settings: VegaSettings = VegaSettings(), folder: URL) -> Model {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        let supply = Supply(settings: settings, keys: keys, routinesFile: folder.appending(path: "vega-routines.json"))
        return Model(supply: supply, notesFile: folder.appending(path: "vega-notes.json"))
    }

    @Test func routinesFileSitsNextToVegasOtherFiles() {
        #expect(Supply.routinesFile.lastPathComponent == "vega-routines.json")
        #expect(Supply.routinesFile.deletingLastPathComponent().lastPathComponent == "Antcloud")
        #expect(Supply.routinesFile.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Application Support")
        #expect(Model.notesFile.deletingLastPathComponent() == Supply.routinesFile.deletingLastPathComponent())
    }

    @Test @MainActor func rememberIsRefusedWithAPlainSentenceWhenRememberingIsOff() {
        var settings = VegaSettings()
        settings.remembers = false
        let folder = Self.tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = Self.makeModel(settings, folder: folder)
        let sentence = model.rememberFromTalk(Routine(name: "Morning", steps: ["Open Notepad", "Type the list"]))
        let lower = sentence.lowercased()
        #expect(lower.contains("remembering"))
        #expect(lower.contains("switched off"))
        #expect(lower.contains("settings"))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "vega-routines.json").path))
    }

    @Test @MainActor func forgetClearsTheRoutinesFileAndTheNotesFile() throws {
        let folder = Self.tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let routines = folder.appending(path: "vega-routines.json")
        let notes = folder.appending(path: "vega-notes.json")
        try Data("{\"routines\":[]}".utf8).write(to: routines)
        try Data("{}".utf8).write(to: notes)
        let model = Self.makeModel(folder: folder)
        try model.forget()
        #expect(!FileManager.default.fileExists(atPath: routines.path))
        #expect(!FileManager.default.fileExists(atPath: notes.path))
    }
}
