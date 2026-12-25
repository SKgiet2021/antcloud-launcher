import AppKit

/// A thin transparent strip along the top edge that lets the user drag the
/// window without covering the page's own controls.
@MainActor
final class TopDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // Intentionally transparent.
    }
}
