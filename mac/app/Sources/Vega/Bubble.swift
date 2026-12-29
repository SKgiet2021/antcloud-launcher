import AppKit
import Observation
import SwiftUI
import VegaKit

/// Whether the bar or the icon is at full size or folding away; SwiftUI draws the scale and fade.
@MainActor @Observable final class Flip {
    var shown: Bool

    init(shown: Bool) { self.shown = shown }
}

/// Gives its content a short scale and fade when `flip` changes. Reduce Motion swaps it at once.
struct FlipBox<Content: View>: View {
    var flip: Flip
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        content
            .scaleEffect(still ? 1 : (flip.shown ? 1 : 0.65))
            .opacity(still ? 1 : (flip.shown ? 1 : 0))
            .animation(still ? nil : .easeInOut(duration: 0.25), value: flip.shown)
    }
}

/// The round face of the small icon: Vega's eyes in the bar's dark glass, a ring for work or listening, and a dot
/// when a question or an approval waits.
struct BubbleFace: View {
    var model: Model
    var flip: Flip
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var pulse = false

    private static let ink = Color(red: 0.03, green: 0.10, blue: 0.12)
    private static let mint = Color(red: 0x3D / 255, green: 0xD6 / 255, blue: 0xC4 / 255)
    private static let alert = Color(red: 1, green: 0.68, blue: 0.3)

    private var speaking: Bool { model.talkLine != nil }
    private var voice: Bool { model.listening || model.writing || speaking }
    private var ringed: Bool { model.busy || voice }
    private var pulsing: Bool { voice && flip.shown && !still }
    private var isApproval: Bool { if case .approve = model.phase { true } else { false } }

    var body: some View {
        ZStack {
            if ringed {
                // A soft steady glow while a job runs; it pulses while the microphone is in use.
                Circle()
                    .strokeBorder(Self.mint.opacity(pulsing ? (pulse ? 1 : 0.35) : 0.85), lineWidth: 2)
                    .shadow(color: Self.mint.opacity(pulsing ? (pulse ? 0.85 : 0.35) : 0.55), radius: pulsing ? (pulse ? 7 : 3) : 5)
                    .scaleEffect(pulsing && pulse ? 1.05 : 1)
                    .padding(1)
            }
            EyesView(gaze: model.gaze, thinking: model.busy, worried: isApproval, visible: flip.shown)
            if model.waits {
                Circle().fill(Self.alert)
                    .overlay(Circle().strokeBorder(Self.ink, lineWidth: 1.5))
                    .frame(width: 11, height: 11)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(3)
                    .shadow(color: Self.alert.opacity(0.7), radius: 3)
            }
        }
        .frame(width: 52, height: 52)
        .glassEffect(.regular.tint(Self.ink.opacity(0.72)), in: .circle)
        .contentShape(Circle())
        .task(id: pulsing) {
            pulse = false
            guard pulsing else { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.85)) { pulse = true }
                try? await Task.sleep(for: .milliseconds(850))
                withAnimation(.easeInOut(duration: 0.85)) { pulse = false }
                try? await Task.sleep(for: .milliseconds(850))
            }
        }
        .accessibilityHidden(true)
    }
}

/// What the icon's window holds: it takes the mouse for a drag or a click, and is the one VoiceOver sees.
final class BubbleView: NSView {
    var onOpen: () -> Void = {}
    var onMoved: () -> Void = {}
    var onDropped: () -> Void = {}
    private var downAt: NSPoint?
    private var downOrigin: NSPoint?
    private var dragged = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Open Vega")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The face is only a picture; every press lands here, also when it is over the SwiftUI view.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        downAt = NSEvent.mouseLocation
        downOrigin = window?.frame.origin
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downAt, let downOrigin, let window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - downAt.x, dy = now.y - downAt.y
        if !dragged, hypot(dx, dy) < 4 { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: downOrigin.x + dx, y: downOrigin.y + dy))
        onMoved()
    }

    override func mouseUp(with event: NSEvent) {
        let wasDrag = dragged
        downAt = nil
        downOrigin = nil
        dragged = false
        if wasDrag { onDropped() } else { onOpen() }
    }

    /// VoiceOver's press, which also reaches here from the keyboard.
    override func accessibilityPerformPress() -> Bool {
        onOpen()
        return true
    }
}

/// The small round icon: a nonactivating panel that floats over the stream and takes no keyboard.
@MainActor final class BubblePanel: NSPanel {
    let flip = Flip(shown: false)
    var onOpen: (() -> Void)?
    var onMoved: (() -> Void)?
    var onDropped: (() -> Void)?
    private let face = BubbleView(frame: NSRect(x: 0, y: 0, width: 52, height: 52))

    init(model: Model) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 52, height: 52), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        face.onOpen = { [weak self] in self?.onOpen?() }
        face.onMoved = { [weak self] in self?.onMoved?() }
        face.onDropped = { [weak self] in self?.onDropped?() }
        let host = NSHostingView(rootView: FlipBox(flip: flip) { BubbleFace(model: model, flip: flip) })
        host.sizingOptions = []
        host.frame = face.bounds
        host.autoresizingMask = [.width, .height]
        face.addSubview(host)
        contentView = face
        appearance = NSAppearance(named: .darkAqua)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
