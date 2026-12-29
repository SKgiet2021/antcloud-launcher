import Foundation

/// Files dropped on the launcher window. Only local file URLs count; web
/// addresses, text and other drags are left for the page.
public enum DroppedFiles {
    public static func filePaths(from urls: [URL]) -> [String] {
        urls.filter { url in
            let host = url.host?.lowercased() ?? ""
            return url.isFileURL && (host.isEmpty || host == "localhost") && url.path.hasPrefix("/")
        }.map(\.path)
    }
}
