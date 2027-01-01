import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let helperSight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [], thumb: [])

private func command(_ json: [String: Any]) throws -> Command {
    guard let found = try Command.read(json) else { throw PilotError.brain("Not a command") }
    return found
}

private struct OldHelper: Helper {
    func lists() async throws -> HelperLists { HelperLists() }
    func run(_ command: Command) async throws -> String { "Done." }
}

@Test func fileCommandsCarryFolderAndToInJsonAndText() throws {
    let delete = Command(act: "delete_file", name: "ChromeSetup.exe", folder: "Downloads")
    let deleteBody = try #require(JSONSerialization.jsonObject(with: delete.body) as? [String: Any])
    #expect(deleteBody["act"] as? String == "delete_file")
    #expect(deleteBody["name"] as? String == "ChromeSetup.exe")
    #expect(deleteBody["folder"] as? String == "Downloads")
    #expect(deleteBody["to"] == nil && deleteBody.count == 3)
    #expect(delete.text == #"delete_file "ChromeSetup.exe" in "Downloads""#)

    let rename = Command(act: "rename_file", name: "ChromeSetup.exe", folder: "Downloads", to: "ChromeSetupOld.exe")
    let renameBody = try #require(JSONSerialization.jsonObject(with: rename.body) as? [String: Any])
    #expect(renameBody["to"] as? String == "ChromeSetupOld.exe")
    #expect(rename.text == #"rename_file "ChromeSetup.exe" in "Downloads" to "ChromeSetupOld.exe""#)

    let move = Command(act: "move_file", name: "ChromeSetup.exe", folder: "Downloads", to: "Documents")
    #expect(move.text == #"move_file "ChromeSetup.exe" in "Downloads" to "Documents""#)
    #expect(Command(act: "empty_bin").text == "empty_bin")
    #expect(Command(act: "open_bin").json["act"] as? String == "open_bin")
}

@Test func helperListsReadsWhatTheHelperCanDo() throws {
    let fresh = try JSONDecoder().decode(HelperLists.self, from: Data(#"{"apps":[],"games":[],"windows":[],"folders":[],"can":["files"]}"#.utf8))
    #expect(fresh.can == ["files"])
    let old = try JSONDecoder().decode(HelperLists.self, from: Data(#"{"apps":[],"games":[],"windows":[],"folders":[]}"#.utf8))
    #expect(old.can == nil)
    let round = try JSONDecoder().decode(HelperLists.self, from: JSONEncoder().encode(fresh))
    #expect(round.can == ["files"])
}

@Test func fileAnswerReadsSayFilesDoneAndCount() throws {
    let found = FileAnswer(json: [
        "say": "Found 1 file.",
        "files": [["folder": "Downloads", "name": "ChromeSetup.exe", "dir": false]],
    ])
    #expect(found?.say == "Found 1 file.")
    #expect(found?.files == [HelperFile(folder: "Downloads", name: "ChromeSetup.exe", dir: false)])
    #expect(found?.done == nil && found?.count == nil)

    let changed = FileAnswer(json: ["say": "Deleted.", "done": true])
    #expect(changed?.done == true)
    let counted = FileAnswer(json: ["say": "The bin has 12 items.", "count": 12])
    #expect(counted?.count == 12)
    let snapped = FileAnswer(json: ["say": "The bin has 2 items.", "count": 2, "bytes": 40, "snapshot": "snap-1"])
    #expect(snapped?.snapshot == "snap-1")
    #expect(counted?.snapshot == nil)
    #expect(FileAnswer(json: nil) == nil)
}

@Test func theOtherAssistantNeverGetsTheNewFileActs() throws {
    for act in ["delete_file", "rename_file", "move_file", "empty_bin", "open_bin", "find_file", "bin_info"] {
        #expect(!Command.acts.contains(act))
        #expect(try Command.read(["do": act, "name": "ChromeSetup.exe", "folder": "Downloads"]) == nil)
    }
    #expect(throws: PilotError.self) {
        _ = try Step.read(#"{"do":"delete_file","name":"ChromeSetup.exe","folder":"Downloads"}"#, sight: helperSight)
    }
    // The old helper acts still read as before.
    #expect(try command(["do": "open_app", "name": "Steam"]) == Command(act: "open_app", name: "Steam"))
}

@Test func guardAsksDeletingExactlyAndLetsRenameAndMoveGo() {
    let deleting = "This can delete something."
    let delete = Step(say: "Move ChromeSetup.exe from Downloads to the Recycle Bin",
                      move: .command(Command(act: "delete_file", name: "ChromeSetup.exe", folder: "Downloads")), risk: nil, note: nil)
    #expect(Guard.check(delete) == .ask(deleting))
    let risky = Step(say: delete.say, move: delete.move, risk: "Something else", note: nil)
    #expect(Guard.check(risky) == .ask(deleting))

    let empty = Step(say: "Empty the Recycle Bin with 12 items for good", move: .command(Command(act: "empty_bin")), risk: nil, note: nil)
    #expect(Guard.check(empty) == .ask(deleting))

    let rename = Step(say: "Rename ChromeSetup.exe in Downloads to ChromeSetupOld.exe",
                      move: .command(Command(act: "rename_file", name: "ChromeSetup.exe", folder: "Downloads", to: "ChromeSetupOld.exe")), risk: nil, note: nil)
    #expect(Guard.check(rename) == .go)
    let move = Step(say: "Move ChromeSetup.exe from Downloads to Documents",
                    move: .command(Command(act: "move_file", name: "ChromeSetup.exe", folder: "Downloads", to: "Documents")), risk: nil, note: nil)
    #expect(Guard.check(move) == .go)
}

@Test func guardNeverTouchesVendorFilesInAnyField() {
    let steps = [
        Step(say: "Move Antcloud.exe", move: .command(Command(act: "delete_file", name: "Antcloud.exe", folder: "Downloads")), risk: nil, note: nil),
        Step(say: "Move a file", move: .command(Command(act: "delete_file", name: "notes.txt", folder: "Apollo")), risk: nil, note: nil),
        Step(say: "Move a file", move: .command(Command(act: "move_file", name: "notes.txt", folder: "Downloads", to: "Sunshine")), risk: nil, note: nil),
        Step(say: "Rename a file", move: .command(Command(act: "rename_file", name: "notes.txt", folder: "Downloads", to: "vmauth.txt")), risk: nil, note: nil),
        Step(say: "Rename a file", move: .command(Command(act: "rename_file", name: "notes.txt", folder: "vmauth", to: "other.txt")), risk: nil, note: nil),
    ]
    for step in steps {
        guard case .never = Guard.check(step) else {
            Issue.record("Allowed vendor file step: \(step.say)")
            continue
        }
    }
}

private final class Trust {
    var it = SpokenTrust()
    func covers(_ step: Step, why: String, now: Date) -> Bool { it.covers(step, why: why, now: now) }
    func agreed(_ step: Step, why: String, now: Date) { it.agreed(step, why: why, now: now) }
}

@Test func anEarlierYesNeverCoversAFileCommand() throws {
    let start = Date(timeIntervalSince1970: 1_000)
    let trust = Trust()
    let delete = Step(say: "Move ChromeSetup.exe from Downloads to the Recycle Bin",
                      move: .command(Command(act: "delete_file", name: "ChromeSetup.exe", folder: "Downloads")), risk: nil, note: nil)
    let empty = Step(say: "Empty the Recycle Bin with 12 items for good", move: .command(Command(act: "empty_bin")), risk: nil, note: nil)
    trust.agreed(delete, why: "This can delete something.", now: start)
    #expect(!trust.covers(delete, why: "This can delete something.", now: start + 2))
    #expect(!trust.covers(empty, why: "This can delete something.", now: start + 2))

    // Nor does its yes cover the next Enter: no "Are you sure?" follows a direct command.
    let plain = Step(say: "Press Enter", move: .press(try #require(KeyPress("enter"))), risk: nil, note: nil)
    let direct = Trust()
    direct.agreed(delete, why: "This can delete something.", now: start)
    #expect(!direct.covers(plain, why: "This can delete something.", now: start + 2))

    // The one plain Enter after a yes still counts, as before.
    let clickDelete = Step(say: "Click Delete", move: .click(.zero, .left, count: 1, on: "Delete"), risk: nil, note: nil)
    let afterClick = Trust()
    afterClick.agreed(clickDelete, why: "This can delete something.", now: start)
    #expect(afterClick.covers(delete, why: "This can delete something.", now: start + 2) == false)
    let afterEnter = Trust()
    afterEnter.agreed(clickDelete, why: "This can delete something.", now: start)
    let enter = Step(say: "Press Enter", move: .press(try #require(KeyPress("enter"))), risk: nil, note: nil)
    #expect(afterEnter.covers(enter, why: "This can delete something.", now: start + 2))
}

@Test func oldHelpersKeepWorkingWithTheDefaultFileCommand() async throws {
    let helper = OldHelper()
    #expect(try await helper.lists().can == nil)
    await #expect(throws: PilotError.self) {
        _ = try await helper.fileCommand(Command(act: "find_file", name: "ChromeSetup.exe"))
    }
}
