import AppKit
import WebKit

/// The pages are an app, not a website, so the browser's own right-click items
/// are left out. Copy, paste, look up and spelling stay.
final class PageWebView: WKWebView {
    /// As tall as the title bar that the page draws.
    private static let titleBarHeight: CGFloat = 52

    var onBack: (@MainActor () -> Void)?

    private static let browserItems: Set<String> = [
        "WKMenuItemIdentifierReload",
        "WKMenuItemIdentifierGoBack",
        "WKMenuItemIdentifierGoForward",
        "WKMenuItemIdentifierOpenLink",
        "WKMenuItemIdentifierOpenLinkInNewWindow",
        "WKMenuItemIdentifierDownloadLinkedFile",
        "WKMenuItemIdentifierCopyLink",
        "WKMenuItemIdentifierOpenImageInNewWindow",
        "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierCopyImage",
        "WKMenuItemIdentifierOpenFrameInNewWindow",
        "WKMenuItemIdentifierShareMenu",
        "WKMenuItemIdentifierSearchWeb",
    ]

    /// In other Mac windows the title bar works at once while the window is in the
    /// background. Without this, the first click would only bring it forward.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if let event, convert(event.locationInWindow, from: nil).y < Self.titleBarHeight {
            return true
        }
        return super.acceptsFirstMouse(for: event)
    }

    /// The thumb button that goes back in every browser.
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 3 {
            onBack?()
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where Self.browserItems.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
        while let first = menu.items.first, first.isSeparatorItem { menu.removeItem(first) }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }
}
