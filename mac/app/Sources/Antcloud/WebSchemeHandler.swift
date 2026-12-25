import AntcloudKit
import Foundation
import WebKit

/// Serves the static web app over the custom `antcloud://app/` scheme.
@MainActor
final class WebSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "antcloud"
    static let host = "app"
    static let origin = "antcloud://app"

    /// The pages load everything from the app itself; nothing may come from, or
    /// go to, the network. Next.js needs its small inline scripts and styles.
    static let contentSecurityPolicy = [
        "default-src 'none'",
        "script-src 'self' 'unsafe-inline'",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data: blob:",
        "font-src 'self'",
        "connect-src 'self'",
        "base-uri 'none'",
        "form-action 'none'",
        "frame-src 'none'",
        "object-src 'none'",
    ].joined(separator: "; ")

    private let resolver: WebPathResolver

    init(webRoot: URL) {
        resolver = WebPathResolver(webRoot: webRoot)
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(Self.error(code: NSURLErrorBadURL))
            return
        }
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.host else {
            urlSchemeTask.didFailWithError(Self.error(code: NSURLErrorNoPermissionsToReadFile))
            return
        }

        switch resolver.resolve(url.path(percentEncoded: true)) {
        case .file(let fileURL):
            do {
                let data = try Data(contentsOf: fileURL)
                // A real HTTP answer: WebKit reads the charset from the header,
                // and the page's own fetches see a normal 200.
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": MIMETypes.type(for: fileURL),
                        "Content-Length": String(data.count),
                        "Cache-Control": "no-cache",
                        "Content-Security-Policy": Self.contentSecurityPolicy,
                        "X-Content-Type-Options": "nosniff",
                    ]
                )!
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } catch {
                urlSchemeTask.didFailWithError(Self.error(code: NSURLErrorFileDoesNotExist))
            }
        case .rejected:
            urlSchemeTask.didFailWithError(Self.error(code: NSURLErrorNoPermissionsToReadFile))
        case .notFound:
            urlSchemeTask.didFailWithError(Self.error(code: NSURLErrorFileDoesNotExist))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Reads complete synchronously, so there is nothing to cancel.
    }

    private static func error(code: Int) -> NSError {
        NSError(domain: NSURLErrorDomain, code: code, userInfo: nil)
    }
}
