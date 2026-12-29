import CoreGraphics
import Foundation
import ImageIO

/// Keys, pointing, sliders and placing windows.
extension AgentHand {
    func pressKeys(_ keys: KeyPress, times: Int, view initial: AgentView) async throws -> AgentResult {
        guard (1...30).contains(times) else { return cant("Press a key 1 to 30 times.", view: initial) }
        let what = Self.pretty(keys) + (times == 1 ? " once" : " \(times) times")
        let step = Step(say: "Press \(what)", move: .press(keys), risk: nil, note: nil)
        // Alt+F4 closes the window in front, so it is asked like closing it by name.
        var game = false, noGame = false
        if keys.key == "f4", keys.modifiers == ["alt"], let front = Self.front(initial), let lists = try? await helper?.lists() {
            game = Self.isGame(front, lists.games)
            noGame = !game && times == 1
        }
        let pass = try await guardStep(step, view: initial, closingGame: game, noGame: noGame)
        if let end = pass.end { return end }
        let before = pass.fresh ?? initial
        let orders = trap.orders.count
        for i in 0..<times {
            if i > 0 {
                try await rest(timings.repeatKey)
                let latest = try await takeLook()
                let warning: String?
                if !Self.sameWork(before, latest) { warning = Self.frontWarning(latest) }
                else if trap.orders.count != orders { warning = "The page is giving new instructions. I stopped." }
                else if ["enter", "space", "n"].contains(keys.key) || keys.modifiers.contains("alt") {
                    warning = Self.question(in: latest, after: before) ??
                        (latest.sight.words != before.sight.words ? "The choices on the screen changed. I stopped." : nil)
                } else { warning = Self.newQuestion(in: latest, after: before) }
                if let warning {
                    return did("Pressed \(Self.pretty(keys)) \(i) of \(times) times. " + warning, before: before, view: latest, end: .cant)
                }
            }
            try Task.checkCancellation()
            try await pc.press(keys)
            if keys.key == "enter" { typed = "" }
            try Task.checkCancellation()
        }
        let settled = try await settle(before: before, slow: keys.modifiers.isEmpty && keys.key == "enter")
        return did("Pressed \(what).", before: before, view: settled)
    }

    func hover(mark: AgentMark, number: Int, view: AgentView) async throws -> AgentResult {
        let label = mark.name.isEmpty ? "\(number)" : "\(number), \(mark.name)"
        let step = Step(say: "Point at \(label)", move: .hover(mark.middle, on: AgentEyes.onWords(mark.name)), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        let before = pass.fresh ?? view
        if pass.fresh != nil, Self.sameMark(mark, in: before)?.box != mark.box { return missing(mark, in: before) }
        try Task.checkCancellation()
        try await pc.hover(mark.middle)
        try await rest(timings.hover)
        let after = try await takeLook()
        return did("Pointed at \(label).", before: before, view: after)
    }

    func slide(mark: AgentMark, number: Int, percent: Double, view: AgentView) async throws -> AgentResult {
        guard (0...100).contains(percent) else { return cant("Use a number from 0 to 100.", view: view) }
        let video = ["video", "player"].contains(mark.kind)
        guard video || Self.canSlide(mark, in: view) else { return cant("Number \(number) is not a slider.", view: view) }

        let pointed = try await hover(mark: mark, number: number, view: view)
        guard pointed.end == .did, let revealed = pointed.view else { return pointed }
        guard Self.sameFront(view, revealed) else { return unexpected(revealed) }
        if let prompt = Self.newQuestion(in: revealed, after: view) { return cant(prompt, view: revealed) }
        if video, Self.sameMark(mark, in: revealed, from: view) == nil { return missing(mark, in: revealed) }
        guard let bar = Self.barAfterHover(mark, video: video, in: revealed) else {
            return video ? cant("I couldn't find a timeline for this video.", view: revealed) : missing(mark, in: revealed)
        }
        let point = Self.sliderPoint(bar.box, percent: percent, size: revealed.sight.size)
        guard Self.clearPoint(point, for: bar, in: revealed) else { return cant("Something covers the slider.", view: revealed) }
        let value = Self.number(percent) + "%"
        let step = Step(say: "Set \(bar.name) to \(value)", move: .click(point, .left, count: 1, on: AgentEyes.onWords(bar.name)), risk: nil, note: nil)
        let pass = try await guardStep(step, view: revealed)
        if let end = pass.end { return end }
        let before = pass.fresh ?? revealed
        if pass.fresh != nil {
            if video, Self.sameMark(mark, in: before, from: revealed) == nil { return missing(mark, in: before) }
            guard let now = Self.barAfterHover(bar, video: false, in: before), now.box == bar.box,
                  now.name == bar.name, Self.clearPoint(point, for: now, in: before) else { return missing(bar, in: before) }
        }
        try Task.checkCancellation()
        try await pc.click(point, button: .left, count: 1, hold: 0)
        let after = try await settle(before: before)
        let done = did("Clicked the slider at \(value).", before: view, view: after)
        // A thumb that moves a few pixels is a change, even when the pictures hardly differ.
        guard !done.changed else { return done }
        return AgentResult(end: .did, say: "Clicked the slider at \(value). Look in the picture whether it stands there.", view: after, changed: true)
    }

    static func canReveal(_ old: AgentMark, in view: AgentView) -> Bool {
        guard !view.marks.contains(where: { $0.box.contains(old.middle) && !["video", "player"].contains($0.kind) }) else { return false }
        guard let list = view.sight.controls else { return true }
        if list.all.contains(where: { !$0.enabled && $0.box.contains(old.middle) }) { return false }
        guard let under = Controls.under(old.middle, in: list) else { return true }
        return under.kind == "slider" && alike(under.name, old.name) || ["video", "player"].contains(under.kind)
    }

    static func isBar(_ mark: AgentMark, in view: AgentView) -> Bool {
        guard ["slider", "timeline", "seekbar"].contains(mark.kind) else { return false }
        let w = mark.box.width * view.sight.size.width, h = mark.box.height * view.sight.size.height
        return min(w, h) > 0 && max(w, h) >= max(12, 2 * min(w, h))
    }

    /// A nameless wide box that a page draws as a slider.
    private static func isWideBar(_ box: CGRect, in view: AgentView) -> Bool {
        let w = box.width * view.sight.size.width, h = box.height * view.sight.size.height
        return min(w, h) > 0 && max(w, h) >= max(12, 2 * min(w, h))
    }

    /// A slider mark, a page-drawn text mark or nameless wide bar over a bar in the picture,
    /// or a helper slider whose box is only the thumb with a bar in the picture around it.
    static func canSlide(_ mark: AgentMark, in view: AgentView) -> Bool {
        if isBar(mark, in: view) { return true }
        if ["slider", "timeline", "seekbar"].contains(mark.kind) {
            return pixelBar(for: mark, in: view) != nil
        }
        let nameless = mark.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let pageDrawn = mark.kind == "text" || (nameless && isWideBar(mark.box, in: view))
        return pageDrawn && pixelBar(for: mark, in: view) != nil
    }

    static func barAfterHover(_ old: AgentMark, video: Bool, in view: AgentView) -> AgentMark? {
        func fits(_ bar: AgentMark) -> Bool {
            guard isBar(bar, in: view) else { return false }
            if video {
                return old.box.contains(bar.box) && bar.box.width >= old.box.width * 0.5 && bar.box.midY >= old.box.midY
                    && (bar.kind == "timeline" || bar.kind == "seekbar"
                        || bar.name.range(of: #"(?i)seek|timeline|playback|progress|position|zeit|fortschritt"#, options: .regularExpression) != nil)
            }
            return bar.box.contains(old.middle) && old.box.contains(bar.middle)
                && (alike(bar.name, old.name) || sameCounter(bar.name, old.name, slider: true))
        }
        let sliders = view.sight.controls?.all.filter { $0.kind.lowercased() == "slider" } ?? []
        if !sliders.isEmpty {
            var controls: [AgentMark] = []
            for c in sliders where c.enabled {
                let mark = view.marks.first { $0.kind == "slider" && $0.box == c.box }
                let name = c.name.isEmpty ? (mark?.name ?? "") : AgentEyes.cleanName(c.name)
                let bar = AgentMark(number: mark?.number ?? old.number, kind: "slider", name: name, box: c.box)
                if isBar(bar, in: view) {
                    if fits(bar) { controls.append(bar) }
                } else if c.box.intersects(old.box) || c.box.contains(old.middle) || old.box.contains(c.box),
                          let found = pixelBar(for: bar, in: view) {
                    // The helper's box is only the thumb: the bar around it is the slider.
                    let full = AgentMark(number: bar.number, kind: "slider", name: name.isEmpty ? old.name : name, box: found)
                    controls.append(full)
                }
            }
            if !controls.isEmpty { return controls.count == 1 ? controls[0] : nil }
        }
        if sliders.contains(where: { $0.box.contains(old.middle) }) { return nil }
        let bars = view.marks.filter(fits)
        if bars.count == 1 { return bars[0] }
        if bars.count > 1 { return nil }
        if let found = pixelBar(for: old, in: view) {
            return AgentMark(number: old.number, kind: old.kind, name: old.name, box: found)
        }
        return nil
    }

    /// A spot on a pixel bar is free when every other thing under it belongs to the slider itself.
    static func clearPoint(_ point: CGPoint, for bar: AgentMark, in view: AgentView) -> Bool {
        if clear(point, for: bar, in: view) { return true }
        guard bar.box.contains(point), CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) else { return false }
        let sliderKinds: Set<String> = ["slider", "timeline", "seekbar"]
        for other in view.marks where other.box.contains(point) {
            if other.box == bar.box, other.kind == bar.kind || sliderKinds.contains(other.kind) { continue }
            if other.number == bar.number, other.kind == bar.kind || sliderKinds.contains(other.kind) { continue }
            if bar.box.contains(other.box), sliderKinds.contains(other.kind) || other.kind == bar.kind || other.kind == "text" { continue }
            if other.kind == "text", other.box.intersects(bar.box) { continue }
            return false
        }
        if let list = view.sight.controls {
            for c in list.all where c.box.contains(point) {
                if c.kind.lowercased() == "slider" {
                    guard c.enabled else { return false }
                    continue
                }
                return false
            }
        }
        return true
    }

    // MARK: Bars in the picture

    private struct Gray {
        let w: Int, h: Int, pixels: [UInt8]
    }

    private static func gray(_ data: Data) -> Gray? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? Gray(w: w, h: h, pixels: bytes) : nil
    }

    /// A horizontal or vertical bar at least 4:1 long in the pixels around a mark, in shares of the picture.
    static func pixelBar(for mark: AgentMark, in view: AgentView) -> CGRect? {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let markBox = mark.box.standardized.intersection(unit)
        guard !markBox.isNull, !markBox.isEmpty, let g = gray(view.sight.jpeg) else { return nil }
        let w = g.w, h = g.h, px = g.pixels
        let mx = max(0.12, markBox.width * 1.5), my = max(0.12, markBox.height * 2.5)
        let roi = markBox.insetBy(dx: -mx, dy: -my).intersection(unit)
        let rx0 = max(0, Int(roi.minX * CGFloat(w))), rx1 = min(w, Int((roi.maxX * CGFloat(w)).rounded(.up)))
        let ry0 = max(0, Int(roi.minY * CGFloat(h))), ry1 = min(h, Int((roi.maxY * CGFloat(h)).rounded(.up)))
        let rw = rx1 - rx0, rh = ry1 - ry0
        guard rw >= 8, rh >= 4 else { return nil }
        var hist = [Int](repeating: 0, count: 256)
        for y in 0..<rh {
            let base = (ry0 + y) * w + rx0
            for x in 0..<rw { hist[Int(px[base + x])] += 1 }
        }
        var bestBin = 0, bestCount = -1
        for b in 0..<16 {
            var count = 0
            for v in (b * 16)..<(b * 16 + 16) { count += hist[v] }
            if count > bestCount { bestCount = count; bestBin = b }
        }
        var sum = 0, count = 0
        for v in (bestBin * 16)..<(bestBin * 16 + 16) { sum += v * hist[v]; count += hist[v] }
        let bg = count > 0 ? Double(sum) / Double(count) : 128
        func ink(_ value: UInt8) -> Bool { abs(Double(value) - bg) > 14 }

        var mask = [UInt8](repeating: 0, count: rw * rh)
        for y in 0..<rh {
            let base = (ry0 + y) * w + rx0
            let row = y * rw
            for x in 0..<rw where ink(px[base + x]) { mask[row + x] = 1 }
        }
        var labels = [Int32](repeating: -1, count: rw * rh)
        var comps: [(x0: Int, y0: Int, x1: Int, y1: Int)] = []
        var stack: [Int] = []
        for y in 0..<rh {
            for x in 0..<rw {
                let start = y * rw + x
                guard mask[start] != 0, labels[start] < 0 else { continue }
                let id = Int32(comps.count)
                labels[start] = id
                stack.removeAll(keepingCapacity: true)
                stack.append(start)
                var x0 = x, x1 = x, y0 = y, y1 = y
                while let cur = stack.popLast() {
                    let cx = cur % rw, cy = cur / rw
                    if cx < x0 { x0 = cx }
                    if cx > x1 { x1 = cx }
                    if cy < y0 { y0 = cy }
                    if cy > y1 { y1 = cy }
                    if cx > 0 { let ni = cur - 1; if mask[ni] != 0, labels[ni] < 0 { labels[ni] = id; stack.append(ni) } }
                    if cx + 1 < rw { let ni = cur + 1; if mask[ni] != 0, labels[ni] < 0 { labels[ni] = id; stack.append(ni) } }
                    if cy > 0 { let ni = cur - rw; if mask[ni] != 0, labels[ni] < 0 { labels[ni] = id; stack.append(ni) } }
                    if cy + 1 < rh { let ni = cur + rw; if mask[ni] != 0, labels[ni] < 0 { labels[ni] = id; stack.append(ni) } }
                }
                comps.append((x0, y0, x1, y1))
            }
        }
        func gap(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let dx = max(a.minX - b.maxX, b.minX - a.maxX, 0), dy = max(a.minY - b.maxY, b.minY - a.maxY, 0)
            return hypot(dx, dy)
        }
        var best: (box: CGRect, score: CGFloat, length: Int)?
        for (id, c) in comps.enumerated() {
            let bw = c.x1 - c.x0 + 1, bh = c.y1 - c.y0 + 1
            guard max(bw, bh) >= 12 else { continue }
            let cid = Int32(id)
            var rowCount = [Int](repeating: 0, count: bh), colCount = [Int](repeating: 0, count: bw)
            var rowsInk = 0, colsInk = 0
            for yy in 0..<bh {
                var rowHas = false
                for xx in 0..<bw where labels[(c.y0 + yy) * rw + (c.x0 + xx)] == cid {
                    rowCount[yy] += 1; colCount[xx] += 1; rowHas = true
                }
                if rowHas { rowsInk += 1 }
            }
            for xx in 0..<bw where colCount[xx] > 0 { colsInk += 1 }
            let maxRow = rowCount.max() ?? 0, maxCol = colCount.max() ?? 0
            // Horizontal bar: a solid long row, many columns with ink, thin compared to its length.
            if maxRow > 0, maxRow * 4 >= bw * 3, colsInk * 4 >= bw * 3 {
                var y0 = bh, y1 = -1
                for yy in 0..<bh where Double(rowCount[yy]) >= 0.65 * Double(maxRow) { y0 = min(y0, yy); y1 = max(y1, yy) }
                let thickness = y1 - y0 + 1
                if thickness >= 1, bw >= 4 * thickness, bw >= 12 {
                    let bandY0 = ry0 + c.y0 + y0, bandY1 = ry0 + c.y0 + y1
                    func colInk(_ x: Int) -> Bool {
                        var n = 0
                        for yy in bandY0...bandY1 where ink(px[yy * w + x]) { n += 1 }
                        return n * 2 >= thickness
                    }
                    let bridge = max(6, thickness * 4)
                    func reach(_ from: Int, _ step: Int) -> Int {
                        var x = from, last = from, miss = 0
                        while x >= 0, x < w {
                            if colInk(x) { last = x; miss = 0 } else { miss += 1; if miss > bridge { break } }
                            x += step
                        }
                        return last
                    }
                    let left = reach(rx0 + c.x0, -1), right = reach(rx0 + c.x1, 1)
                    let length = right - left + 1
                    if length >= 4 * thickness, length >= 12 {
                        let box = CGRect(x: CGFloat(left) / CGFloat(w), y: CGFloat(bandY0) / CGFloat(h),
                                         width: CGFloat(length) / CGFloat(w), height: CGFloat(thickness) / CGFloat(h))
                        let score = gap(box, markBox)
                        if score <= 0.12, best == nil || score < best!.score || score == best!.score && length > best!.length {
                            best = (box, score, length)
                        }
                    }
                }
            }
            // Vertical bar: a solid long column, many rows with ink, thin compared to its height.
            if maxCol > 0, maxCol * 4 >= bh * 3, rowsInk * 4 >= bh * 3 {
                var x0 = bw, x1 = -1
                for xx in 0..<bw where Double(colCount[xx]) >= 0.65 * Double(maxCol) { x0 = min(x0, xx); x1 = max(x1, xx) }
                let thickness = x1 - x0 + 1
                if thickness >= 1, bh >= 4 * thickness, bh >= 12 {
                    let bandX0 = rx0 + c.x0 + x0, bandX1 = rx0 + c.x0 + x1
                    func rowInk(_ y: Int) -> Bool {
                        var n = 0
                        for xx in bandX0...bandX1 where ink(px[y * w + xx]) { n += 1 }
                        return n * 2 >= thickness
                    }
                    let bridge = max(6, thickness * 4)
                    func reach(_ from: Int, _ step: Int) -> Int {
                        var y = from, last = from, miss = 0
                        while y >= 0, y < h {
                            if rowInk(y) { last = y; miss = 0 } else { miss += 1; if miss > bridge { break } }
                            y += step
                        }
                        return last
                    }
                    let top = reach(ry0 + c.y0, -1), bottom = reach(ry0 + c.y1, 1)
                    let length = bottom - top + 1
                    if length >= 4 * thickness, length >= 12 {
                        let box = CGRect(x: CGFloat(bandX0) / CGFloat(w), y: CGFloat(top) / CGFloat(h),
                                         width: CGFloat(thickness) / CGFloat(w), height: CGFloat(length) / CGFloat(h))
                        let score = gap(box, markBox)
                        if score <= 0.12, best == nil || score < best!.score || score == best!.score && length > best!.length {
                            best = (box, score, length)
                        }
                    }
                }
            }
        }
        return best?.box
    }

    static func sliderPoint(_ box: CGRect, percent: Double, size: CGSize) -> CGPoint {
        // Keep the end points one pixel inside the control.
        let share = percent / 100
        if box.width * size.width >= box.height * size.height {
            let inset = min(box.width / 2, 1 / max(1, size.width))
            return CGPoint(x: min(box.maxX - inset, max(box.minX + inset, box.minX + box.width * share)), y: box.midY)
        }
        let inset = min(box.height / 2, 1 / max(1, size.height))
        return CGPoint(x: box.midX, y: min(box.maxY - inset, max(box.minY + inset, box.maxY - box.height * share)))
    }

    func placeWindow(_ name: String?, _ place: String, view: AgentView) async throws -> AgentResult {
        guard Command.places.contains(place) else { return cant("That isn't a window position.", view: view) }
        guard let helper else { return cant("There is no helper on the PC. Try win+down or win+up.", view: view) }
        if let name, Self.clean(name).isEmpty { return cant("The window name is empty.", view: view) }
        let command = Command(act: "place_window", name: name, place: place)
        let target = name ?? "the front window"
        let position = place.replacingOccurrences(of: "_", with: " ")
        let guarded = Command(act: "place_window", name: name ?? Self.front(view), place: place)
        let step = Step(say: "Move \(target) to \(position)", move: .command(guarded), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        try Task.checkCancellation()
        _ = try await helper.run(command)
        let before = pass.fresh ?? view
        let after = try await settle(before: before)
        let said: String = switch place {
        case "minimize": "Minimized \(target)."
        case "full": "Maximized \(target)."
        case "normal": "Restored \(target)."
        default: "Moved \(target) to the \(position)."
        }
        return did(said, before: before, view: after)
    }
}
