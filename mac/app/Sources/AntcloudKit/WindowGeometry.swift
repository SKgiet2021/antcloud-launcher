import CoreGraphics

/// Keeps a restored window frame on a visible screen.
public enum WindowGeometry {
    public static let defaultSize = CGSize(width: 1240, height: 766)
    public static let minimumSize = CGSize(width: 1060, height: 680)
    public static let defaultFrame = CGRect(origin: .zero, size: defaultSize)

    /// Returns `frame` unchanged when it is already comfortably on one of
    /// `visibleFrames`; otherwise clamps its size and position into the
    /// visible frame with the largest intersection (or the first one).
    public static func constrained(_ frame: CGRect, toVisibleFrames visibleFrames: [CGRect]) -> CGRect {
        guard !visibleFrames.isEmpty else { return frame }

        var best: CGRect?
        var bestArea: CGFloat = -1
        for visible in visibleFrames where !visible.isEmpty {
            let intersection = frame.intersection(visible)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                best = visible
            }
        }
        guard let visible = best else { return frame }

        let width = min(max(frame.width, minimumSize.width), visible.width)
        let height = min(max(frame.height, minimumSize.height), visible.height)
        let minX = visible.minX
        let maxX = max(minX, visible.maxX - width)
        let minY = visible.minY
        let maxY = max(minY, visible.maxY - height)
        let x = min(max(frame.minX, minX), maxX)
        let y = min(max(frame.minY, minY), maxY)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
