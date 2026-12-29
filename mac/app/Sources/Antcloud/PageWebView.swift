import AppKit
import AntcloudKit
import WebKit

/// The pages are an app, not a website, so the browser's own right-click items
/// are left out. Copy, paste, look up and spelling stay.
final class PageWebView: WKWebView {
    /// As tall as the title bar that the page draws.
    private static let titleBarHeight: CGFloat = 52

    var onBack: (@MainActor () -> Void)?
    var onFilesDragged: (@MainActor (Bool) -> Void)?
    var onFilesDropped: (@MainActor ([String]) -> Void)?
    private var fileDragActive = false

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

    // MARK: Files dropped on the page

    private func hasFileURLs(_ sender: any NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard hasFileURLs(sender) else { return super.draggingEntered(sender) }
        if !fileDragActive {
            fileDragActive = true
            onFilesDragged?(true)
        }
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        hasFileURLs(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if fileDragActive {
            fileDragActive = false
            onFilesDragged?(false)
        }
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        hasFileURLs(sender) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard hasFileURLs(sender) else { return super.performDragOperation(sender) }
        let objects = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) ?? []
        let urls = objects.compactMap { $0 as? URL }
        let paths = DroppedFiles.filePaths(from: urls)
        if fileDragActive {
            fileDragActive = false
            onFilesDragged?(false)
        }
        guard !paths.isEmpty else { return false }
        onFilesDropped?(paths)
        return true
    }
}
