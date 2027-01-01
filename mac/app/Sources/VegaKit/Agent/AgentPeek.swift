import CoreGraphics
import Foundation

/// Small grey fingerprints of a picture, for spotting changes without a full look.
struct AgentPeek: Sendable {
    static let width = 480
    static let height = 270
    private static let noise = 22
    /// A light blue highlight on white differs by no more than this.
    private static let faintNoise = 13
    private static let calmNoise = 36
    private static let fineNoise = 22
    private static let movingShare = 0.6
    /// A mask covering more of the picture than this is a new page or window, not a playing video.
    private static let motionShare = 0.35

    let grey: [UInt8]
    let image: CGImage

    /// Places that already changed between the last two pictures before a step, like a playing video.
    struct Motion: Sendable {
        let cells: [UInt8]
    }

    init?(_ image: CGImage) {
        guard image.width > 0, image.height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: Self.width * Self.height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: Self.width, height: Self.height,
                                          bitsPerComponent: 8, bytesPerRow: Self.width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            return true
        }
        guard drawn else { return nil }
        self.grey = pixels
        self.image = image
    }

    // MARK: Comparing

    /// Whether nothing changed apart from tiny noise, a blinking caret, the pointer or the taskbar clock.
    static func same(_ a: CGImage, _ b: CGImage) -> Bool {
        guard let pa = AgentPeek(a), let pb = AgentPeek(b) else { return false }
        return same(pa, pb)
    }

    static func same(_ a: AgentPeek, _ b: AgentPeek) -> Bool {
        unchanged(a, b, noise: noise, ignoring: nil, motion: nil)
    }

    static func same(_ a: AgentPeek, _ b: AgentPeek, ignoring motion: Motion?) -> Bool {
        unchanged(a, b, noise: noise, ignoring: nil, motion: motion)
    }

    /// Whether anything changed at all, also a faint highlight.
    static func faintlyDiffers(_ a: AgentPeek, _ b: AgentPeek) -> Bool {
        !unchanged(a, b, noise: faintNoise, ignoring: nil, motion: nil)
    }

    static func faintlyDiffers(_ a: AgentPeek, _ b: AgentPeek, ignoring motion: Motion?) -> Bool {
        !unchanged(a, b, noise: faintNoise, ignoring: nil, motion: motion)
    }

    /// Whether this place lies in the taskbar's corner that `same` does not look at.
    static func isUnwatched(_ box: CGRect) -> Bool { box.intersects(clock) }

    /// Two peeks one after the other: the same picture, with a little video noise allowed.
    static func calm(_ a: CGImage, _ b: CGImage) -> Bool {
        guard let pa = AgentPeek(a), let pb = AgentPeek(b) else { return false }
        return calm(pa, pb)
    }

    static func calm(_ a: AgentPeek, _ b: AgentPeek) -> Bool {
        unchanged(a, b, noise: calmNoise, ignoring: nil, motion: nil)
    }

    static func calm(_ a: AgentPeek, _ b: AgentPeek, ignoring motion: Motion?) -> Bool {
        unchanged(a, b, noise: calmNoise, ignoring: nil, motion: motion)
    }

    /// Whether nothing changed outside this box and a small margin around it.
    static func sameOutside(_ a: CGImage, _ b: CGImage, box: CGRect) -> Bool {
        guard let pa = AgentPeek(a), let pb = AgentPeek(b) else { return false }
        return sameOutside(pa, pb, box: box)
    }

    static func sameOutside(_ pa: AgentPeek, _ pb: AgentPeek, box: CGRect) -> Bool {
        sameOutside(pa, pb, box: box, ignoring: nil)
    }

    static func sameOutside(_ pa: AgentPeek, _ pb: AgentPeek, box: CGRect, ignoring motion: Motion?) -> Bool {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let rect = box.standardized.intersection(unit)
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        let m = margin(of: pa.image)
        return unchanged(pa, pb, noise: noise, ignoring: rect.insetBy(dx: -m.x, dy: -m.y), motion: motion)
    }

    /// After a click: nothing outside the box changed, and inside only a focus ring, caret or pointer.
    static func focusOnly(_ a: CGImage, _ b: CGImage, box: CGRect) -> Bool {
        guard let pa = AgentPeek(a), let pb = AgentPeek(b) else { return false }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let rect = box.standardized.intersection(unit)
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        let m = margin(of: pa.image)
        let allow = rect.insetBy(dx: -m.x, dy: -m.y)
        let ring = margin(of: pa.image, pixels: 5)
        let inner = rect.insetBy(dx: ring.x, dy: ring.y)
        let w = width, h = height, n = w * h
        var result = mask(pa, pb, noise: noise, w: w, h: h)
        if result.changed == 0 { return true }
        if Double(result.changed) / Double(n) >= movingShare { return false }
        clearClock(&result.cells, w: w, h: h)
        denoise(&result.cells, w: w, h: h)
        let hasInner = !inner.isNull && inner.width > 0 && inner.height > 0
        return insideOnly(result.cells, w: w, h: h, allow: allow, inner: hasInner ? inner : nil)
    }

    /// Whether this box with a margin did not change at fine size.
    static func samePlace(_ a: CGImage, _ b: CGImage, box: CGRect) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let normalized = box.standardized.intersection(unit)
        guard !normalized.isNull, normalized.width > 0, normalized.height > 0 else { return false }
        let m = margin(of: a)
        let region = normalized.insetBy(dx: -m.x, dy: -m.y).intersection(unit)
        guard !region.isNull, region.width > 0, region.height > 0 else { return false }
        let iw = CGFloat(a.width), ih = CGFloat(a.height)
        let full = CGRect(x: 0, y: 0, width: iw, height: ih)
        let rect = CGRect(x: region.minX * iw, y: region.minY * ih, width: region.width * iw, height: region.height * ih)
            .integral.intersection(full)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1,
              let cutA = a.cropping(to: rect), let cutB = b.cropping(to: rect) else { return false }
        let base = CGFloat(min(960, a.width))
        var w = max(1, Int((region.width * base).rounded()))
        var h = max(1, Int((region.height * base * ih / iw).rounded()))
        let cap = 40_000.0
        let area = Double(w) * Double(h)
        if area > cap {
            let f = (cap / area).squareRoot()
            w = max(1, Int((Double(w) * f).rounded()))
            h = max(1, Int((Double(h) * f).rounded()))
        }
        guard let ga = gray(cutA, width: w, height: h), let gb = gray(cutB, width: w, height: h) else { return false }
        let scale = CGFloat(w) / (region.width * base)
        return fineSame(ga, gb, w: w, h: h, scale: scale)
    }

    /// Whether two peeks changed widely, as a film or a game does.
    static func moving(_ a: CGImage, _ b: CGImage) -> Bool {
        guard let pa = AgentPeek(a), let pb = AgentPeek(b) else { return false }
        return moving(pa, pb)
    }

    static func moving(_ a: AgentPeek, _ b: AgentPeek) -> Bool {
        moving(a, b, ignoring: nil)
    }

    static func moving(_ a: AgentPeek, _ b: AgentPeek, ignoring motion: Motion?) -> Bool {
        let w = width, h = height, n = w * h
        guard a.grey.count == n, b.grey.count == n else { return false }
        let motionCells = motion.map(\.cells)
        var changed = 0
        var seen = 0
        a.grey.withUnsafeBufferPointer { p in
            b.grey.withUnsafeBufferPointer { q in
                let ap = p.baseAddress!, bp = q.baseAddress!
                var i = 0
                while i < n {
                    if let motionCells, motionCells.count == n, motionCells[i] != 0 {
                        i += 1
                        continue
                    }
                    seen += 1
                    let d = Int(ap[i]) - Int(bp[i])
                    if d > noise || d < -noise { changed += 1 }
                    i += 1
                }
            }
        }
        return seen > 0 && Double(changed) / Double(seen) >= movingShare
    }

    /// The cells that changed between two pictures from before a step. Changes there are not new.
    static func motion(_ older: CGImage?, _ newer: CGImage?) -> Motion? {
        guard let older, let newer, let a = AgentPeek(older), let b = AgentPeek(newer) else { return nil }
        return motion(a, b)
    }

    static func motion(_ a: AgentPeek, _ b: AgentPeek) -> Motion? {
        let w = width, h = height, n = w * h
        guard a.grey.count == n, b.grey.count == n else { return nil }
        var cells = [UInt8](repeating: 0, count: n)
        var any = false
        a.grey.withUnsafeBufferPointer { pa in
            b.grey.withUnsafeBufferPointer { pb in
                cells.withUnsafeMutableBufferPointer { pm in
                    let p = pa.baseAddress!, q = pb.baseAddress!, m = pm.baseAddress!
                    var i = 0
                    while i < n {
                        let d = Int(p[i]) - Int(q[i])
                        if d > faintNoise || d < -faintNoise { m[i] = 1; any = true }
                        i += 1
                    }
                }
            }
        }
        guard any else { return nil }
        clearClock(&cells, w: w, h: h)
        // A moving area moves on its rim too, because of scaling and compression.
        let covered = grown(cells, w: w, h: h, radius: 2)
        let count = covered.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }
        guard count <= Int(Double(n) * motionShare) else { return nil }
        return Motion(cells: covered)
    }

    private static func grown(_ cells: [UInt8], w: Int, h: Int, radius: Int) -> [UInt8] {
        guard radius > 0, w > 0, h > 0 else { return cells }
        var rows = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = y * w
            var last = -radius - 1
            for x in 0..<w where cells[row + x] != 0 {
                let from = max(0, last + 1, x - radius), to = min(w - 1, x + radius)
                if from <= to {
                    for i in from...to { rows[row + i] = 1 }
                }
                last = x
            }
        }
        var out = [UInt8](repeating: 0, count: w * h)
        for x in 0..<w {
            var last = -radius - 1
            for y in 0..<h where rows[y * w + x] != 0 {
                let from = max(0, last + 1, y - radius), to = min(h - 1, y + radius)
                if from <= to {
                    for i in from...to { out[i * w + x] = 1 }
                }
                last = y
            }
        }
        return out
    }

    // MARK: Helpers

    private static func margin(of image: CGImage, pixels: CGFloat = 12) -> (x: CGFloat, y: CGFloat) {
        let x = pixels / 1280
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        return (x, x * aspect)
    }

    private struct Mask {
        var cells: [UInt8]
        var changed: Int
    }

    private static func mask(_ a: AgentPeek, _ b: AgentPeek, noise: Int, w: Int, h: Int) -> Mask {
        let n = w * h
        guard a.grey.count == n, b.grey.count == n else { return Mask(cells: [], changed: 0) }
        var cells = [UInt8](repeating: 0, count: n)
        var changed = 0
        a.grey.withUnsafeBufferPointer { pa in
            b.grey.withUnsafeBufferPointer { pb in
                cells.withUnsafeMutableBufferPointer { pm in
                    let p = pa.baseAddress!, q = pb.baseAddress!, m = pm.baseAddress!
                    var i = 0
                    while i < n {
                        let d = Int(p[i]) - Int(q[i])
                        if d > noise || d < -noise { m[i] = 1; changed += 1 }
                        i += 1
                    }
                }
            }
        }
        return Mask(cells: cells, changed: changed)
    }

    private static func unchanged(_ a: AgentPeek, _ b: AgentPeek, noise: Int, ignoring allow: CGRect?, motion: Motion?) -> Bool {
        let w = width, h = height, n = w * h
        guard a.grey.count == n, b.grey.count == n else { return false }
        var result = mask(a, b, noise: noise, w: w, h: h)
        if let motion, motion.cells.count == n {
            let moving = motion.cells
            for i in 0..<n where moving[i] != 0 && result.cells[i] != 0 {
                result.cells[i] = 0
                result.changed -= 1
            }
        }
        if result.changed == 0 { return true }
        if Double(result.changed) / Double(n) >= movingShare { return false }
        clearClock(&result.cells, w: w, h: h)
        if let allow { clear(&result.cells, w: w, h: h, rect: allow) }
        return denoise(&result.cells, w: w, h: h) == 0
    }

    private static let clock = CGRect(x: 0.85, y: 0.94, width: 0.15, height: 0.06)

    private static func clearClock(_ cells: inout [UInt8], w: Int, h: Int) {
        clear(&cells, w: w, h: h, rect: clock)
    }

    private static func clear(_ cells: inout [UInt8], w: Int, h: Int, rect: CGRect) {
        let r = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !r.isNull, r.width > 0, r.height > 0 else { return }
        let x0 = max(0, Int(r.minX * CGFloat(w)))
        let x1 = min(w, Int((r.maxX * CGFloat(w)).rounded(.up)))
        let y0 = max(0, Int(r.minY * CGFloat(h)))
        let y1 = min(h, Int((r.maxY * CGFloat(h)).rounded(.up)))
        guard x0 < x1, y0 < y1 else { return }
        cells.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            var y = y0
            while y < y1 {
                let row = y * w
                var x = x0
                while x < x1 { base[row + x] = 0; x += 1 }
                y += 1
            }
        }
    }

    private struct Blob {
        let x0: Int, y0: Int, x1: Int, y1: Int, area: Int
        var w: Int { x1 - x0 + 1 }
        var h: Int { y1 - y0 + 1 }
    }

    /// Clears tiny compression noise, carets and the pointer. Real changed cells stay marked 3.
    @discardableResult
    private static func denoise(_ cells: inout [UInt8], w: Int, h: Int) -> Int {
        let n = w * h
        guard cells.count == n else { return 0 }
        let scale = Double(w) / 400.0
        let caretMaxW = max(2, Int((2 * scale).rounded()))
        let caretMinH = max(2, Int((2 * scale).rounded()))
        let caretMaxH = max(caretMinH, Int((8 * scale).rounded()))
        let caretMaxArea = max(4, Int((10 * scale * scale).rounded()))
        let pointerMaxW = max(3, Int((5 * scale).rounded()))
        let pointerMaxH = max(3, Int((7 * scale).rounded()))
        let pointerMaxArea = max(8, Int((28 * scale * scale).rounded()))
        var stack: [Int32] = []
        stack.reserveCapacity(512)
        var group: [Int32] = []
        group.reserveCapacity(512)
        var carets = 0, pointers = 0
        var real = 0
        cells.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            var start = 0
            while start < n {
                if base[start] == 1 {
                    base[start] = 2
                    group.removeAll(keepingCapacity: true)
                    group.append(Int32(start))
                    stack.removeAll(keepingCapacity: true)
                    stack.append(Int32(start))
                    var minX = w, maxX = -1, minY = h, maxY = -1
                    while let raw = stack.popLast() {
                        let i = Int(raw)
                        let y = i / w, x = i - y * w
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                        group.append(Int32(i))
                        var ny = y - 1
                        while ny <= y + 1 {
                            if ny >= 0, ny < h {
                                let row = ny * w
                                var nx = x - 1
                                while nx <= x + 1 {
                                    if nx >= 0, nx < w, (nx != x || ny != y) {
                                        let next = row + nx
                                        if base[next] == 1 {
                                            base[next] = 2
                                            stack.append(Int32(next))
                                        }
                                    }
                                    nx += 1
                                }
                            }
                            ny += 1
                        }
                    }
                    let blob = Blob(x0: minX, y0: minY, x1: maxX, y1: maxY, area: group.count)
                    let tiny = blob.area <= 2
                    let caret = blob.w <= caretMaxW && blob.h >= caretMinH && blob.h <= caretMaxH
                        && blob.area <= caretMaxArea && blob.h >= blob.w
                    let pointer = blob.w >= 2 && blob.h >= 2 && blob.w <= pointerMaxW && blob.h <= pointerMaxH
                        && blob.area <= pointerMaxArea && blob.h * 3 >= blob.w * 4
                    var drop = tiny
                    if caret {
                        carets += 1
                        drop = carets <= 2
                    } else if pointer {
                        pointers += 1
                        drop = pointers <= 2
                    }
                    if drop {
                        for i in group { base[Int(i)] = 0 }
                    } else {
                        real += group.count
                        for i in group { base[Int(i)] = 3 }
                    }
                }
                start += 1
            }
        }
        return real
    }

    private static func insideOnly(_ cells: [UInt8], w: Int, h: Int, allow: CGRect, inner: CGRect?) -> Bool {
        var ok = true
        cells.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            var y = 0
            while y < h, ok {
                let py = (CGFloat(y) + 0.5) / CGFloat(h)
                var x = 0
                while x < w {
                    if base[y * w + x] != 0 {
                        let p = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(w), y: py)
                        if !allow.contains(p) { ok = false; break }
                        if let inner, inner.contains(p) { ok = false; break }
                    }
                    x += 1
                }
                y += 1
            }
        }
        return ok
    }

    private static func gray(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = image.width == width && image.height == height ? .none : .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? bytes : nil
    }

    private static func blur(_ src: UnsafePointer<UInt8>, _ dst: UnsafeMutablePointer<UInt8>, _ tmp: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int) {
        guard w > 0, h > 0 else { return }
        for y in 0..<h {
            let row = y * w
            if w == 1 { tmp[row] = src[row]; continue }
            let first = Int(src[row]), second = Int(src[row + 1])
            tmp[row] = UInt8((first * 2 + second + 1) / 3)
            if w > 2 {
                var x = 1
                while x < w - 1 {
                    tmp[row + x] = UInt8((Int(src[row + x - 1]) + Int(src[row + x]) + Int(src[row + x + 1]) + 1) / 3)
                    x += 1
                }
            }
            let last = Int(src[row + w - 1]), prev = Int(src[row + w - 2])
            tmp[row + w - 1] = UInt8((prev + last * 2 + 1) / 3)
        }
        if h == 1 {
            for x in 0..<w { dst[x] = tmp[x] }
            return
        }
        for y in 0..<h {
            let row = y * w
            let up = max(0, y - 1) * w, down = min(h - 1, y + 1) * w
            var x = 0
            while x < w {
                dst[row + x] = UInt8((Int(tmp[up + x]) + Int(tmp[row + x]) + Int(tmp[down + x]) + 1) / 3)
                x += 1
            }
        }
    }

    private static func fineSame(_ a: [UInt8], _ b: [UInt8], w: Int, h: Int, scale s: CGFloat) -> Bool {
        let n = w * h
        guard n > 0, a.count == n, b.count == n else { return false }
        return a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                guard let a0 = pa.baseAddress, let b0 = pb.baseAddress else { return false }
                let ba = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                let bb = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                let tmp = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                let mask = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                defer { ba.deallocate(); bb.deallocate(); tmp.deallocate(); mask.deallocate() }
                blur(a0, ba, tmp, w, h)
                blur(b0, bb, tmp, w, h)
                var sum = 0, agreeUp = 0, agreeDown = 0
                for i in 0..<n {
                    let d = Int(bb[i]) - Int(ba[i])
                    sum += d
                    if d >= 3 { agreeUp += 1 } else if d <= -3 { agreeDown += 1 }
                    mask[i] = abs(d) > fineNoise ? 1 : 0
                }
                let mean = Double(sum) / Double(n)
                if abs(mean) >= 3 {
                    let agree = mean > 0 ? agreeUp : agreeDown
                    if Double(agree) >= 0.6 * Double(n) { return false }
                }
                let maxCaretW = max(2, Int((7 * s).rounded()))
                let minCaretH = max(3, Int((6 * s).rounded()))
                let cap = 180.0 * s * s
                let maxPointerW = max(3, Int((8 * s).rounded()))
                let maxPointerH = max(3, Int((10 * s).rounded()))
                var carets = 0, pointers = 0
                var caretArea = 0.0, pointerArea = 0.0
                var stack: [Int32] = []
                stack.reserveCapacity(512)
                for start in 0..<n where mask[start] == 1 {
                    mask[start] = 2
                    stack.removeAll(keepingCapacity: true)
                    stack.append(Int32(start))
                    var minX = w, maxX = 0, minY = h, maxY = 0, count = 0
                    while let raw = stack.popLast() {
                        let i = Int(raw)
                        let x = i % w, y = i / w
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                        count += 1
                        var dy = -1
                        while dy <= 1 {
                            let ny = y + dy
                            if ny >= 0, ny < h {
                                let base = ny * w
                                var dx = -1
                                while dx <= 1 {
                                    if dx != 0 || dy != 0 {
                                        let nx = x + dx
                                        if nx >= 0, nx < w {
                                            let ni = base + nx
                                            if mask[ni] == 1 {
                                                mask[ni] = 2
                                                stack.append(Int32(ni))
                                            }
                                        }
                                    }
                                    dx += 1
                                }
                            }
                            dy += 1
                        }
                    }
                    if count <= 2 { continue }
                    let cw = maxX - minX + 1, ch = maxY - minY + 1
                    if cw <= maxCaretW, ch >= minCaretH, ch * 2 >= cw * 3 {
                        carets += 1
                        caretArea += Double(count) / Double(max(1e-6, s * s))
                        if carets > 1 || caretArea > cap { return false }
                        continue
                    }
                    if cw >= 2, ch >= 2, cw <= maxPointerW, ch <= maxPointerH, ch * 3 >= cw * 4 {
                        pointers += 1
                        pointerArea += Double(count) / Double(max(1e-6, s * s))
                        if pointers > 1 || pointerArea > cap { return false }
                        continue
                    }
                    return false
                }
                return true
            }
        }
    }
}
