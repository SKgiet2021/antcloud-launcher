import AppKit
import SwiftUI

/// Shows where to click on the PC's picture, without touching anything: a ring and a label on the same overlay
/// that draws Vega's hands, so the person never sees two pointers at once.
@MainActor final class Pointer {
    @Observable final class Mark {
        var at = CGPoint.zero
        var size = CGSize.zero
        var label = ""
        var shown = false
    }

    /// area: the picture on the screen, measured from the top left of the main display. point: 0 to 1 across it.
    /// The ring is drawn in the one overlay panel, which follows StreamPlace's picture.
    func show(area: CGRect, point: CGPoint, label: String) {
        Hands.shared.showGuide(point: point, label: label)
        // VoiceOver cannot see the overlay, so the step is spoken instead.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: label])
    }

    func hide() {
        Hands.shared.hideGuide()
    }
}

struct MarkView: View {
    let mark: Pointer.Mark
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var wave = false
    private static let mint = Color(red: 0.45, green: 0.95, blue: 0.78)

    var body: some View {
        let left = mark.at.x > mark.size.width - 200
        ZStack {
            Circle().stroke(.black.opacity(0.45), lineWidth: 6)
            Circle().stroke(Self.mint, lineWidth: 3)
            if !still {
                Circle().stroke(Self.mint, lineWidth: 2).scaleEffect(wave ? 1.8 : 1).opacity(wave ? 0 : 0.9)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: wave)
                    .onAppear { wave = true }
            }
        }
        .frame(width: 54, height: 54)
        .overlay(alignment: left ? .trailing : .leading) {
            Text(mark.label).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.78), in: Capsule())
                .fixedSize().offset(x: left ? -66 : 66)
        }
        .position(x: mark.at.x, y: min(max(mark.at.y, 20), max(20, mark.size.height - 20)))
        .animation(still ? nil : .spring(duration: 0.35, bounce: 0.2), value: mark.at)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
