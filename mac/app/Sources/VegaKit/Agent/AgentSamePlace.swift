import CoreGraphics
import Foundation
import ImageIO

/// Whether the place under a mark still shows the same thing: first by its pixels, then by its shape.
public enum AgentSamePlace {
    // MARK: Pixels

    /// Whether the raw pictures show the same thing in `box` (plus a small margin).
    /// False when a picture cannot be read, so the older name rules decide.
    public static func unchanged(old: AgentView, new: AgentView, box: CGRect) -> Bool {
        guard let a = decode(old.sight.jpeg), let b = decode(new.sight.jpeg) else { return false }
        let size = old.sight.size.width > 0 && old.sight.size.height > 0 ? old.sight.size : CGSize(width: 1280, height: 720)
        let mx = 12 / size.width, my = 12 / size.height
        let region = box.insetBy(dx: -mx, dy: -my).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !region.isNull, !region.isEmpty, region.width > 0, region.height > 0 else { return false }
        var w = max(1, Int((region.width * 1280).rounded()))
        var h = max(1, Int((region.height * 1280 * size.height / size.width).rounded()))
        let cap = 40_000.0
        let area = Double(w) * Double(h)
        if area > cap {
            let f = (cap / area).squareRoot()
            w = max(1, Int((Double(w) * f).rounded()))
            h = max(1, Int((Double(h) * f).rounded()))
        }
        let scale = CGFloat(w) / (region.width * 1280)
        guard let ca = gray(a, region: region, width: w, height: h),
              let cb = gray(b, region: region, width: w, height: h) else { return false }
        return same(ca, cb, width: w, height: h, scale: scale)
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func gray(_ image: CGImage, region: CGRect, width: Int, height: Int) -> [UInt8]? {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let full = CGRect(x: 0, y: 0, width: iw, height: ih)
        let rect = CGRect(x: region.minX * iw, y: region.minY * ih, width: region.width * iw, height: region.height * ih).integral.intersection(full)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1, let cut = image.cropping(to: rect) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = cut.width == width && cut.height == height ? .none : .medium
            context.draw(cut, in: CGRect(x: 0, y: 0, width: width, height: height))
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

    private static func same(_ a: [UInt8], _ b: [UInt8], width w: Int, height h: Int, scale s: CGFloat) -> Bool {
        let n = w * h
        guard n > 0, a.count == n, b.count == n else { return false }
        return a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                guard let a0 = pa.baseAddress, let b0 = pb.baseAddress else { return false }
                let ba = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                let bb = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                let tmp = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                let mask = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                let seen = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
                defer {
                    ba.deallocate(); bb.deallocate(); tmp.deallocate(); mask.deallocate(); seen.deallocate()
                }
                blur(a0, ba, tmp, w, h)
                blur(b0, bb, tmp, w, h)
                var sum = 0
                var agreeUp = 0, agreeDown = 0
                let threshold = 22
                for i in 0..<n {
                    let d = Int(bb[i]) - Int(ba[i])
                    sum += d
                    if d >= 3 { agreeUp += 1 } else if d <= -3 { agreeDown += 1 }
                    mask[i] = abs(d) > threshold ? 1 : 0
                    seen[i] = 0
                }
                // A tint over the whole crop (a hovered row) shifts the average shade, not the edges.
                let mean = Double(sum) / Double(n)
                if abs(mean) >= 3 {
                    let agree = mean > 0 ? agreeUp : agreeDown
                    if Double(agree) >= 0.6 * Double(n) { return false }
                }
                var stack: [Int32] = []
                stack.reserveCapacity(512)
                let maxCaretWidth = max(2, Int((7 * s).rounded()))
                let minCaretHeight = max(3, Int((6 * s).rounded()))
                let caretCap = 180.0 * s * s
                var carets = 0
                var caretArea = 0.0
                for start in 0..<n where mask[start] != 0 && seen[start] == 0 {
                    seen[start] = 1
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
                                            if mask[ni] != 0, seen[ni] == 0 {
                                                seen[ni] = 1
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
                    // A blinking text cursor: one thin, tall bar.
                    if cw <= maxCaretWidth, ch >= minCaretHeight, ch * 2 >= cw * 3 {
                        carets += 1
                        caretArea += Double(count) / Double(max(1e-6, s * s))
                        if carets > 1 || caretArea > caretCap { return false }
                        continue
                    }
                    return false
                }
                return true
            }
        }
    }

    // MARK: Fields and names

    /// Kinds that mean a place where text goes: marks say "field", the helper says "edit" or "combobox".
    static func isFieldKind(_ kind: String) -> Bool {
        let k = kind.lowercased()
        if ["field", "edit", "combobox", "combo box", "textbox", "text field", "textfield", "document",
            "documentarea", "document area", "richtext", "textinput", "password", "cell"].contains(k) { return true }
        return k.contains("field") || k.contains("edit") || k.contains("combobox") || k.contains("combo box")
            || k.contains("textbox") || k.contains("password") || k.contains("document") || k.contains("cell")
    }

    /// A helper control where text goes: an edit box, a combobox or their close kin.
    static func isFieldControl(_ kind: String) -> Bool {
        let k = kind.lowercased()
        if ["edit", "combobox", "combo box", "textbox", "text field", "textfield", "textinput"].contains(k) { return true }
        return k.contains("edit") || k.contains("combobox") || k.contains("combo box") || k.contains("textbox")
    }

    /// Two field boxes at one place: one inside the other, or nearly the same.
    static func fieldsOverlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let o = a.intersection(b)
        guard !o.isNull, !o.isEmpty, a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        let small = min(a.width * a.height, b.width * b.height)
        return o.width * o.height >= 0.5 * small
    }

    /// True when a real, non-empty control name names a clearly different thing than the mark's name.
    static func namesClearlyDiffer(_ real: String, _ name: String) -> Bool {
        let a = AgentEyes.cleanName(real), b = AgentEyes.cleanName(name)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if AgentHand.alike(a, b) || AgentEyes.sameReading(a, b) { return false }
        let x = AgentEyes.readingKey(a), y = AgentEyes.readingKey(b)
        if x == y { return false }
        if min(x.count, y.count) >= 6, withinOneEdit(x, y) { return false }
        return true
    }

    private static func withinOneEdit(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        if x == y { return true }
        if abs(x.count - y.count) > 1 { return false }
        if x.count == y.count { return zip(x, y).count { $0 != $1 } <= 1 }
        let short = x.count < y.count ? x : y, long = x.count < y.count ? y : x
        var i = 0, j = 0, skipped = false
        while i < short.count, j < long.count {
            if short[i] == long[j] { i += 1; j += 1 }
            else if skipped { return false }
            else { skipped = true; j += 1 }
        }
        return true
    }

    /// Boxes at nearly the same place, with a few pixels of slack for the helper's jitter.
    static func boxesNearly(_ a: CGRect, _ b: CGRect, size: CGSize) -> Bool {
        let o = a.intersection(b)
        guard !o.isNull, !o.isEmpty, a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        let area = o.width * o.height
        let big = max(a.width * a.height, b.width * b.height)
        if area >= 0.8 * big { return true }
        let w = size.width > 0 ? size.width : 1280, h = size.height > 0 ? size.height : 720
        let sx = 4 / w, sy = 4 / h
        return abs(a.minX - b.minX) <= sx && abs(a.maxX - b.maxX) <= sx
            && abs(a.minY - b.minY) <= sy && abs(a.maxY - b.maxY) <= sy && area >= 0.5 * big
    }

    /// After a click the mark found in the newer picture must still be the same thing.
    static func sameAfterClick(old: AgentMark, new: AgentMark, oldView: AgentView, newView: AgentView) -> Bool {
        let fields = isFieldKind(old.kind) && isFieldKind(new.kind)
        let place = boxesNearly(old.box, new.box, size: newView.sight.size) || (fields && fieldsOverlap(old.box, new.box))
        guard place else { return false }
        if unchanged(old: oldView, new: newView, box: old.box) { return true }
        if AgentHand.alike(old.name, new.name) || AgentEyes.sameReading(old.name, new.name) { return true }
        if fields, !namesClearlyDiffer(new.name, old.name) { return true }
        return false
    }

    /// The mark in the newer picture at the old mark's place, or the old mark when there is none.
    static func markAtPlace(of old: AgentMark, in view: AgentView) -> AgentMark {
        let near = view.marks.filter { samePlace(old.box, $0.box) }
        let sameKind = near.filter { $0.kind == old.kind && $0.on == old.on }
        let pool = sameKind.isEmpty ? near.filter { $0.kind == old.kind } : sameKind
        func distance(_ m: AgentMark) -> CGFloat {
            let dx = m.box.midX - old.box.midX, dy = m.box.midY - old.box.midY
            return dx * dx + dy * dy
        }
        return pool.min { distance($0) < distance($1) } ?? old
    }

    /// Whether a field mark at the old field's place belongs to a clearly different field.
    static func fieldClearlyDiffers(_ m: AgentMark, old: AgentMark, in view: AgentView) -> Bool {
        if !m.name.isEmpty, namesClearlyDiffer(m.name, old.name) { return true }
        let reference = old.name.isEmpty ? m.name : old.name
        guard let list = view.sight.controls else { return false }
        for control in list.all where isFieldControl(control.kind) && fieldsOverlap(control.box, m.box) {
            let real = AgentEyes.cleanName(control.name)
            if !real.isEmpty, namesClearlyDiffer(real, reference) { return true }
        }
        return false
    }

    /// One field when several nested field marks cover the old mark's place; nil when they disagree.
    static func pickField(_ fields: [AgentMark], old: AgentMark) -> AgentMark? {
        guard !fields.isEmpty else { return nil }
        if fields.count == 1 { return fields[0] }
        for a in fields {
            for b in fields where a != b && !fieldsOverlap(a.box, b.box) { return nil }
        }
        func distance(_ m: AgentMark) -> CGFloat {
            let dx = m.box.midX - old.box.midX, dy = m.box.midY - old.box.midY
            return dx * dx + dy * dy
        }
        return fields.min { distance($0) < distance($1) }
    }

    static func samePlace(_ a: CGRect, _ b: CGRect) -> Bool {
        let o = a.intersection(b)
        guard !o.isNull, !o.isEmpty, a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        let small = min(a.width * a.height, b.width * b.height)
        if o.width * o.height >= 0.5 * small { return true }
        return a.contains(CGPoint(x: b.midX, y: b.midY)) && b.contains(CGPoint(x: a.midX, y: a.midY))
    }
}
