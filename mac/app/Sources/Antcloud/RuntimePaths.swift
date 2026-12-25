import Foundation

enum RuntimePaths {
    /// `Contents/Resources/web`, or `ANTCLOUD_WEB_DIR` in DEBUG builds only.
    static func webRoot() -> URL {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["ANTCLOUD_WEB_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        if let resources = Bundle.main.resourceURL {
            return resources.appendingPathComponent("web", isDirectory: true)
        }
        return URL(fileURLWithPath: "/nonexistent/Antcloud/web", isDirectory: true)
    }

    /// `Contents/Helpers/engine/antcloud-engine`, or `ANTCLOUD_ENGINE` in
    /// DEBUG builds only.
    static func engineExecutable() -> URL? {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["ANTCLOUD_ENGINE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        #endif
        let candidate = Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("engine", isDirectory: true)
            .appendingPathComponent("antcloud-engine")
        if FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }
}
