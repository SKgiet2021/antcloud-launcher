import Foundation
import Testing
@testable import AntcloudKit

struct WebPathResolverTests {
    let base: URL
    let resolver: WebPathResolver

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("antcloud-web-\(UUID().uuidString)")
        let root = base.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a"), withIntermediateDirectories: true)
        for name in ["index.html", "settings.html", "a/index.html", "a/app.js"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        try Data("secret".utf8).write(to: base.appendingPathComponent("secret.txt"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link.txt"), withDestinationURL: base.appendingPathComponent("secret.txt"))
        resolver = WebPathResolver(webRoot: root)
    }

    private func content(_ path: String) -> String? {
        guard case .file(let url) = resolver.resolve(path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    @Test func findsPages() {
        #expect(content("/") == "index.html")
        #expect(content("/settings") == "settings.html")
        #expect(content("/settings/") == "settings.html")
        #expect(content("/a/") == "a/index.html")
        #expect(content("/a/app.js") == "a/app.js")
        #expect(content("/no/such/page") == "index.html")
    }

    @Test(arguments: ["/../secret.txt", "/a/../../secret.txt", "/%2e%2e/secret.txt", "/..%2fsecret.txt", "/..\\secret.txt", "/link.txt", "secret.txt"])
    func staysInsideTheFolder(_ path: String) {
        #expect(resolver.resolve(path) == .rejected)
        try? FileManager.default.removeItem(at: base)
    }
}
