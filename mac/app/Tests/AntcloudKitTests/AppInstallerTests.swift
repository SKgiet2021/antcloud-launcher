@testable import AntcloudKit
import Foundation
import Testing

@Suite struct AppInstallerTests {
    private let files = FileManager.default

    /// A folder with an app in it that has what a real one has: a program, a link, a folder in a folder.
    private func room(_ identifier: String = "com.antcloud-clone.app") throws -> (URL, URL, URL) {
        let root = files.temporaryDirectory.appendingPathComponent("installer-\(UUID().uuidString)")
        let target = root.appendingPathComponent("Applications")
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        return (root, try app(in: root.appendingPathComponent("disk"), identifier, body: "new"), target)
    }

    private func app(in folder: URL, _ identifier: String, body: String) throws -> URL {
        let app = folder.appendingPathComponent("Antcloud.app")
        try files.createDirectory(at: app.appendingPathComponent("Contents/MacOS/deep"), withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let program = app.appendingPathComponent("Contents/MacOS/Antcloud")
        try Data(body.utf8).write(to: program)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try files.createSymbolicLink(atPath: app.appendingPathComponent("Contents/MacOS/deep/link").path, withDestinationPath: "../Antcloud")
        let mark = Array("0083;0;Safari;".utf8)
        setxattr(program.path, "com.apple.quarantine", mark, mark.count, 0, 0)
        return app
    }

    private func body(_ app: URL) -> String? { try? String(contentsOf: app.appendingPathComponent("Contents/MacOS/Antcloud"), encoding: .utf8) }
    private func leftovers(_ folder: URL) throws -> [String] { try files.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".") } }

    @Test func installsOnlyFromPlacesThatDoNotLast() {
        let home = "/Users/zoë o'brien"
        for path in ["/Volumes/Antcloud/Antcloud.app", "/private/var/folders/a/b/d/AppTranslocation/1/d/Antcloud.app", home + "/Downloads/Antcloud.app", home + "/Desktop/x/Antcloud.app"] {
            #expect(InstallPlace.shouldInstall(bundlePath: path, home: home))
        }
        for path in ["/Applications/Antcloud.app", home + "/Applications/Antcloud.app", home + "/Documents/Antcloud/mac/build/app.noindex/Antcloud.app"] {
            #expect(!InstallPlace.shouldInstall(bundlePath: path, home: home))
        }
    }

    @Test func copiesEverythingAndMacOSNeedNotAskAgain() throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        let steps = Steps()
        let place = try AppInstaller(source: source, folders: [target], verify: { _ in true }).run { steps.add($0) }
        #expect(place.lastPathComponent == "Antcloud.app")
        #expect(body(place) == "new")
        let program = place.appendingPathComponent("Contents/MacOS/Antcloud").path
        #expect(files.isExecutableFile(atPath: program))
        #expect(getxattr(program, "com.apple.quarantine", nil, 0, 0, 0) == -1)
        #expect(try files.destinationOfSymbolicLink(atPath: place.appendingPathComponent("Contents/MacOS/deep/link").path) == "../Antcloud")
        #expect(steps.all.last == 1)
        #expect(steps.all == steps.all.sorted())
        #expect(try leftovers(target).isEmpty)
    }

    @Test func replacesAnOlderOne() throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        _ = try app(in: target, "com.antcloud-clone.app", body: "old")
        let place = try AppInstaller(source: source, folders: [target], verify: { _ in true }).run { _ in }
        #expect(body(place) == "new")
        #expect(try files.contentsOfDirectory(atPath: target.path) == ["Antcloud.app"])
    }

    @Test func leavesAnotherAppWithThatNameAlone() throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        let other = try app(in: target, "co.antcloud.mac", body: "someone else's")
        let place = try AppInstaller(source: source, folders: [target], verify: { _ in true }).run { _ in }
        #expect(place.lastPathComponent == "Antcloud Launcher.app")
        #expect(body(other) == "someone else's")
    }

    @Test func neverReplacesWhatItCannotRead() throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        let strange = target.appendingPathComponent("Antcloud.app")
        try Data("a file of somebody".utf8).write(to: strange)
        let second = try app(in: root.appendingPathComponent("other"), "co.antcloud.mac", body: "someone else's")
        try files.moveItem(at: second, to: target.appendingPathComponent("Antcloud Launcher.app"))
        let place = try AppInstaller(source: source, folders: [target], verify: { _ in true }).run { _ in }
        #expect(place.lastPathComponent == "Antcloud Launcher 2.app")
        #expect(try String(contentsOf: strange, encoding: .utf8) == "a file of somebody")
        #expect(body(target.appendingPathComponent("Antcloud Launcher.app")) == "someone else's")
    }

    @Test func clearsWhatAForcedQuitLeft() throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        for name in [".Antcloud-0A1B2C3D.app", ".Antcloud-old-0A1B2C3D.app", ".Antcloud-notes.app"] {
            try files.createDirectory(at: target.appendingPathComponent(name + "/Contents"), withIntermediateDirectories: true)
        }
        _ = try AppInstaller(source: source, folders: [target], verify: { _ in true }).run { _ in }
        #expect(try leftovers(target) == [".Antcloud-notes.app"])
    }

    @Test func quittingDuringTheLastCheckKeepsTheOldOne() async throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        let old = try app(in: target, "com.antcloud-clone.app", body: "old")
        let installer = AppInstaller(source: source, folders: [target], verify: { _ in withUnsafeCurrentTask { $0?.cancel() }; return true })
        let work = Task.detached { try installer.run { _ in } }
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(body(old) == "old")
        #expect(try leftovers(target).isEmpty)
    }

    @Test func aBadCopyNeverReplacesAGoodOne() throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        let old = try app(in: target, "com.antcloud-clone.app", body: "old")
        #expect(throws: InstallError.damaged) { try AppInstaller(source: source, folders: [target], verify: { _ in false }).run { _ in } }
        #expect(body(old) == "old")
        #expect(try leftovers(target).isEmpty)
    }

    @Test func usesTheNextFolderWhenTheFirstIsLocked() throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        let place = try AppInstaller(source: source, folders: [URL(fileURLWithPath: "/System"), target], verify: { _ in true }).run { _ in }
        #expect(place.deletingLastPathComponent().path == target.path)
        #expect(throws: InstallError.notAllowed) { try AppInstaller(source: source, folders: [URL(fileURLWithPath: "/System")], verify: { _ in true }).run { _ in } }
    }

    @Test func stoppingHalfwayLeavesNothingBehind() async throws {
        let (root, source, target) = try room()
        defer { try? files.removeItem(at: root) }
        let installer = AppInstaller(source: source, folders: [target], verify: { _ in true })
        let work = Task.detached { withUnsafeCurrentTask { $0?.cancel() }; return try installer.run { _ in } }
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(try files.contentsOfDirectory(atPath: target.path).isEmpty)
    }
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Double] = []
    var all: [Double] { lock.withLock { seen } }
    func add(_ step: Double) { lock.withLock { seen.append(step) } }
}
