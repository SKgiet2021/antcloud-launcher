import Foundation

/// Tells when a picture has come to rest. A video or a game never does: then it is enough that for about a second
/// nothing moved outside the place where it moves all the time. A page that still loads moves in new places.
struct Rest {
    private var area: (left: Int, top: Int, right: Int, bottom: Int)?
    private var steady = 0
    static let enough = 4

    /// Takes two tiny copies, one after the other. true = go on with this picture.
    mutating func reached(_ a: [UInt8], _ b: [UInt8], across w: Int = 64) -> Bool {
        if Eyes.change(a, b) < 0.004 { return true }
        guard a.count == b.count else { return false }
        let cells = a.indices.filter { abs(Int(a[$0]) - Int(b[$0])) > 6 }
        let xs = cells.map { $0 % w }, ys = cells.map { $0 / w }
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return true }
        guard let old = area else { area = (left, top, right, bottom); return false }
        if left >= old.left - 1, right <= old.right + 1, top >= old.top - 1, bottom <= old.bottom + 1 {
            steady += 1
        } else {
            steady = 0
            area = (min(left, old.left), min(top, old.top), max(right, old.right), max(bottom, old.bottom))
        }
        return steady >= Self.enough
    }
}
