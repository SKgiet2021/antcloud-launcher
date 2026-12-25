import Foundation

public enum WebPathResolution: Equatable, Sendable {
    case file(URL)
    /// The request tried to escape the web root or used an unsafe encoding.
    case rejected
    /// No candidate exists inside the web root.
    case notFound
}

/// Maps `antcloud://app/...` URL paths to files inside a static web folder.
public struct WebPathResolver: Sendable {
    public let webRoot: URL

    public init(webRoot: URL) {
        self.webRoot = webRoot.standardizedFileURL
    }

    /// Resolves a URL path such as `/`, `/settings`, `/settings/`,
    /// `/assets/app.js`, or `/missing`.
    ///
    /// Resolution order for a non-root path `x` is: `x`, `x.html`,
    /// `x/index.html`, then the root `index.html` fallback. Root maps to
    /// `index.html`. Path traversal, percent-encoded dots, encoded path
    /// separators, backslashes, and symlinks that leave the web root are
    /// rejected rather than falling back.
    public func resolve(_ rawPath: String) -> WebPathResolution {
        guard let relative = Self.safeRelativePath(from: rawPath) else {
            return .rejected
        }

        let candidates = Self.candidates(for: relative)
        let resolvedRoot = webRoot.resolvingSymlinksInPath()

        for candidate in candidates {
            let candidateURL = webRoot.appendingPathComponent(candidate).standardizedFileURL
            guard Self.isContained(candidateURL, in: webRoot) else {
                return .rejected
            }

            // Follow symlinks (including any existing parent directory) and
            // make sure the real target stays inside the root.
            let resolved = candidateURL.resolvingSymlinksInPath()
            guard Self.isContained(resolved, in: resolvedRoot) else {
                return .rejected
            }

            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: candidateURL.path, isDirectory: &isDirectory)
            guard exists else { continue }
            if !isDirectory.boolValue {
                return .file(resolved)
            }
        }

        return .notFound
    }

    private static func safeRelativePath(from rawPath: String) -> String? {
        guard rawPath.hasPrefix("/") else { return nil }
        let lowered = rawPath.lowercased()
        // Reject percent-encoded dots and separators outright, in any form.
        if lowered.contains("%2e") || lowered.contains("%2f") || lowered.contains("%5c") {
            return nil
        }
        // Reject raw backslashes and NUL bytes.
        if rawPath.contains("\\") || rawPath.contains("\0") {
            return nil
        }
        guard let decoded = rawPath.removingPercentEncoding else {
            return nil
        }
        if decoded.contains("\\") || decoded.contains("\0") {
            return nil
        }
        let segments = decoded.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments {
            if segment == "." || segment == ".." {
                return nil
            }
        }
        var relative = decoded
        while relative.hasPrefix("/") { relative.removeFirst() }
        while relative.hasSuffix("/") { relative.removeLast() }
        return relative
    }

    private static func candidates(for relative: String) -> [String] {
        let rootIndex = "index.html"
        if relative.isEmpty {
            return [rootIndex]
        }
        let proposed = [relative, relative + ".html", relative + "/index.html", rootIndex]
        var result: [String] = []
        var seen = Set<String>()
        for item in proposed where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private static func isContained(_ url: URL, in root: URL) -> Bool {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let path = url.path
        return path == root.path || path.hasPrefix(rootPath)
    }
}
