import AntcloudKit
import Foundation
import WebKit

/// Receives `window.nova.invoke` calls from the page and delivers engine
/// responses/events back through `window.__novaReceive`.
@MainActor
final class BridgeController: NSObject, WKScriptMessageHandler {
    private weak var webView: WKWebView?
    var onPageCall: (@MainActor (NovaCall) -> Void)?

    /// Registers the injection script and message handler before the web
    /// view is created.
    func configure(_ configuration: WKWebViewConfiguration) {
        let controller = configuration.userContentController
        controller.addUserScript(
            WKUserScript(
                source: BridgeScript.injection,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        controller.add(self, name: BridgeScript.messageHandlerName)
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    func detach() {
        webView?.configuration.userContentController.removeScriptMessageHandler(
            forName: BridgeScript.messageHandlerName
        )
        webView = nil
    }

    func deliver(_ envelope: BridgeEnvelope) {
        guard let webView else { return }
        switch envelope {
        case .response, .event: break
        case .call, .hostCall, .hostResponse: return
        }
        guard let json = try? BridgeCodec.encodeString(envelope) else { return }
        webView.evaluateJavaScript(BridgeScript.receiveJavaScript(json: json), completionHandler: nil)
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == BridgeScript.messageHandlerName else { return }
        guard let webView, let sender = message.webView, sender === webView else { return }
        guard message.frameInfo.isMainFrame else { return }
        guard let url = message.frameInfo.request.url,
              url.scheme?.lowercased() == WebSchemeHandler.scheme,
              url.host?.lowercased() == WebSchemeHandler.host
        else { return }
        guard let call = BridgeCodec.decodePageCall(message.body) else { return }
        onPageCall?(call)
    }
}
