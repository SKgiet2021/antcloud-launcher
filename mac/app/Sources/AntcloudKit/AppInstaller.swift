import Foundation

/// Decides whether the app was opened straight from a disk image or the
/// Downloads folder, where it should install itself first.
public enum InstallPlace {
    public static func shouldInstall(bundlePath: String, home: String) -> Bool {
        let temporary = ["/Volumes/", home + "/Downloads/", home + "/Desktop/"]
        // macOS runs a downloaded app from such a folder until it has been moved.
        return bundlePath.contains("/AppTranslocation/") || temporary.contains { bundlePath.hasPrefix($0) }
    }
}

public enum InstallError: Error, Equatable {
    case noSpace(neededMB: Int)
    case notAllowed
    case oldCopyStays
    case damaged
    case failed(String)
}

/// Copies an app into a folder, file by file so that the progress is real.
/// Nothing is replaced before the new copy is complete and checked.
public struct AppInstaller: Sendable {
    public let source: URL
    /// The first one that can be written to is used.
    public let folders: [URL]
    public let verify: @Sendable (URL) -> Bool

    public init(source: URL, folders: [URL], verify: @escaping @Sendable (URL) -> Bool) {
        self.source = source
        self.folders = folders
        self.verify = verify
    }

    /// "Antcloud.app", or the next name that is free. Only this very app is ever replaced:
    /// what can't be read counts as someone else's.
    public func destination(in folder: URL) -> URL {
        let names = ["Antcloud", "Antcloud Launcher"] + (2...99).map { "Antcloud Launcher \($0)" }
        let places = names.map { folder.appendingPathComponent($0 + ".app") }
        let mine = Self.identifier(of: source)
        return places.first { place in
            !FileManager.default.fileExists(atPath: place.path) || (mine != nil && Self.identifier(of: place) == mine)
        } ?? folder.appendingPathComponent("Antcloud \(UUID().uuidString.prefix(8)).app")
    }

    public func run(progress: @escaping @Sendable (Double) -> Void) throws -> URL {
        let files = FileManager.default
        guard let folder = try folders.first(where: { folder in
            if folder.path.hasPrefix(NSHomeDirectory()) {
                try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            return files.isWritableFile(atPath: folder.path)
        }) else { throw InstallError.notAllowed }

        sweep(folder, #"^\.Antcloud-[0-9A-F]{8}\.app$"#)
        let entries = try contents()
        let total = max(1, entries.reduce(0) { $0 + $1.size })
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < Int64(total) + 50_000_000 {
            throw InstallError.noSpace(neededMB: total / 1_000_000 + 50)
        }

        let fresh = folder.appendingPathComponent(".Antcloud-\(UUID().uuidString.prefix(8)).app")
        do {
            try copy(entries, total: total, to: fresh, progress: progress)
            guard verify(fresh) else { throw InstallError.damaged }
            // The last moment to say no: from here on the old copy is being replaced.
            try Task.checkCancellation()
            let place = destination(in: folder)
            try swap(fresh, into: place)
            sweep(folder, #"^\.Antcloud-old-[0-9A-F]{8}\.app$"#)
            progress(1)
            return place
        } catch {
            try? files.removeItem(at: fresh)
            if error is CancellationError || error is InstallError { throw error }
            let cause = error as NSError
            if cause.code == NSFileWriteOutOfSpaceError { throw InstallError.noSpace(neededMB: total / 1_000_000 + 50) }
            if cause.code == NSFileWriteNoPermissionError { throw InstallError.notAllowed }
            throw InstallError.failed(cause.localizedDescription)
        }
    }

    /// Copies of our own that a power cut or a forced quit left behind, unseen.
    private func sweep(_ folder: URL, _ pattern: String) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.range(of: pattern, options: .regularExpression) != nil {
            let left = folder.appendingPathComponent(name)
            if (try? files.removeItem(at: left)) == nil { try? files.trashItem(at: left, resultingItemURL: nil) }
        }
    }

    private struct Entry {
        let path: String
        let kind: FileAttributeType
        let size: Int
    }

    private func contents() throws -> [Entry] {
        let files = FileManager.default
        guard let walk = files.enumerator(atPath: source.path) else { throw InstallError.damaged }
        var entries: [Entry] = []
        while let path = walk.nextObject() as? String {
            let kind = walk.fileAttributes?[.type] as? FileAttributeType ?? .typeRegular
            entries.append(Entry(path: path, kind: kind, size: kind == .typeRegular ? (walk.fileAttributes?[.size] as? Int ?? 0) : 0))
        }
        guard !entries.isEmpty else { throw InstallError.damaged }
        return entries
    }

    private func copy(_ entries: [Entry], total: Int, to target: URL, progress: (Double) -> Void) throws {
        let files = FileManager.default
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        var done = 0
        for entry in entries {
            try Task.checkCancellation()
            let from = source.appendingPathComponent(entry.path)
            let to = target.appendingPathComponent(entry.path)
            switch entry.kind {
            case .typeDirectory:
                try files.createDirectory(at: to, withIntermediateDirectories: true)
            default:
                try files.copyItem(at: from, to: to)
                // The person allowed this app when macOS asked. Without this,
                // macOS would ask once more for the very same app.
                removexattr(to.path, "com.apple.quarantine", XATTR_NOFOLLOW)
            }
            done += entry.size
            progress(Double(done) / Double(total) * 0.97)
        }
    }

    private func swap(_ fresh: URL, into place: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: place.path) else {
            try files.moveItem(at: fresh, to: place)
            return
        }
        let old = place.deletingLastPathComponent().appendingPathComponent(".Antcloud-old-\(UUID().uuidString.prefix(8)).app")
        do {
            try files.moveItem(at: place, to: old)
        } catch {
            // macOS may not let one app replace another.
            throw InstallError.oldCopyStays
        }
        do {
            try files.moveItem(at: fresh, to: place)
        } catch {
            try? files.moveItem(at: old, to: place)
            throw error
        }
    }

    private static func identifier(of app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["CFBundleIdentifier"] as? String
    }
}
