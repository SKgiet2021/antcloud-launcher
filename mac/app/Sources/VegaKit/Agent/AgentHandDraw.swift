import CoreFoundation
import CoreGraphics
import Foundation

/// Drawing a picture on the canvas of a drawing program.
extension AgentHand {
    func drawPicture(_ parts: String, mark: AgentMark?, number: Int?, view initial: AgentView) async throws -> AgentResult {
        guard AgentDrawCall.isDrawingProgram(initial) else {
            return cant("Open a drawing program like Paint first, then draw.", view: initial)
        }
        let again = mark == nil ? lastDrawn.flatMap { $0.still(in: initial) ? $0.area : nil } : nil
        guard let area = again ?? AgentDrawCall.canvas(in: initial, mark: mark) else {
            return cant("I can't find an empty canvas in this window.", view: initial)
        }
        let size = initial.sight.size
        guard size.width > 0, size.height > 0,
              let data = parts.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let items = root as? [[String: Any]], !items.isEmpty else {
            throw PilotError.brain("draw parts must be a JSON list of shapes like [{\"line\":[0,0,1000,1000]}].")
        }
        let pixels = CGRect(x: area.minX * size.width, y: area.minY * size.height,
                            width: area.width * size.width, height: area.height * size.height)
        let placed = AgentDrawCall.inPixels(items, canvas: pixels)
        let areaJSON: [Double] = [pixels.minX, pixels.minY, pixels.width, pixels.height].map(Double.init)
        let drawing = try Drawing.read(area: areaJSON, parts: placed, in: size)
        guard drawing.estimate <= DrawPace.maxSeconds else {
            throw PilotError.brain("This drawing would take about \(Int(ceil(drawing.estimate))) seconds, more than the \(Int(DrawPace.maxSeconds)) seconds one draw may take; split it into smaller draws.")
        }
        let step = Step(say: "Draw the picture", move: .draw(drawing), risk: nil, note: nil)
        let pass = try await guardStep(step, view: initial)
        if let end = pass.end { return end }
        if let fresh = pass.fresh {
            guard Self.sameWork(initial, fresh) else { return unexpected(fresh) }
            if let prompt = Self.newQuestion(in: fresh, after: initial) { return cant(prompt, view: fresh) }
            // The window may have been moved while the owner was asked.
            let now = again != nil ? (lastDrawn?.still(in: fresh) == true ? area : nil) : AgentDrawCall.canvas(in: fresh, mark: mark.flatMap { Self.sameMark($0, in: fresh, from: initial) })
            guard let now, Self.sameBox(now, area) else { return cant("The canvas moved. Draw again.", view: fresh) }
        }
        let before = pass.fresh ?? initial
        try Task.checkCancellation()
        try await pc.draw(drawing)
        let settled = try await settle(before: before)
        lastDrawn = settled.source.map { AgentDrawCall.Drawn(program: AgentDrawCall.programName(initial), area: area, picture: $0) }
        let count = items.count
        let answer = did("Drew \(count) \(count == 1 ? "shape" : "shapes").", before: before, view: settled,
                         unchanged: "Drew it, but the canvas looks the same. Is a pencil or brush chosen?")
        if let prompt = Self.newQuestion(in: settled, after: before) {
            return AgentResult(end: .cant, say: answer.say + " " + prompt, view: settled, changed: answer.changed)
        }
        if !Self.sameWork(before, settled) {
            return AgentResult(end: .cant, say: answer.say + " " + Self.frontWarning(settled), view: settled, changed: answer.changed)
        }
        return answer
    }
}

enum AgentDrawCall {
    /// A canvas that was drawn on is no longer empty, so it is known again by its edge.
    struct Drawn {
        let program: String
        let area: CGRect
        let picture: CGImage

        /// The same program, and nothing changed in the band around the drawing: not moved, not scrolled, not zoomed.
        func still(in view: AgentView) -> Bool {
            guard !program.isEmpty, AgentDrawCall.programName(view) == program, let now = view.source else { return false }
            let near: CGFloat = 0.015, far: CGFloat = 0.035
            let outer = area.insetBy(dx: -far, dy: -far), inner = area.insetBy(dx: -near, dy: -near)
            let bands = [
                CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: far - near),
                CGRect(x: outer.minX, y: inner.maxY, width: outer.width, height: far - near),
                CGRect(x: outer.minX, y: outer.minY, width: far - near, height: outer.height),
                CGRect(x: inner.maxX, y: outer.minY, width: far - near, height: outer.height),
            ]
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            return bands.allSatisfy { !$0.intersects(unit) || AgentPeek.samePlace(picture, now, box: $0) }
        }
    }

    static func programName(_ view: AgentView) -> String {
        frontTitle(view).map { folded(AgentHand.program(of: $0)) } ?? ""
    }

    static let mostAmount = 1000.0
    /// Five percent of the canvas on either side is pulled in; more is an error.
    static let slack = 0.05 * mostAmount
    static let margin: CGFloat = 0.02
    static let example = "{\"line\":[0,0,1000,1000]}"
    static let kinds = ["line", "path", "rect", "ellipse", "grid", "dots", "cells"]

    // MARK: Reading the call

    static func read(_ arguments: [String: String]) throws -> AgentDo {
        guard let rawParts = value(arguments, "parts"), let raw = trimmed(rawParts), !raw.isEmpty else {
            throw PilotError.brain("draw needs parts: a JSON list of shapes like [\(example)].")
        }
        var text = stripFences(raw)
        for _ in 0..<3 {
            guard text.hasPrefix("\""), let data = text.data(using: .utf8),
                  let inner = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? String,
                  inner != text else { break }
            text = stripFences(inner.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard text.hasPrefix("["), let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let array = root as? [Any] else {
            throw PilotError.brain("draw parts must be a JSON list of shapes like [\(example)].")
        }
        guard !array.isEmpty else {
            throw PilotError.brain("draw parts needs at least one shape, like [\(example)].")
        }
        guard array.count <= Drawing.mostParts else {
            throw PilotError.brain("draw parts has \(array.count) shapes; use at most \(Drawing.mostParts) in one draw, split it into smaller draws like [\(example)].")
        }
        var clean: [[String: Any]] = []
        clean.reserveCapacity(array.count)
        var totalPoints = 0
        for (index, item) in array.enumerated() {
            let name = "Part \(index + 1)"
            guard let part = item as? [String: Any] else {
                throw PilotError.brain("\(name) must be an object like \(example).")
            }
            let found = kinds.filter { part[$0] != nil }
            guard !found.isEmpty else {
                throw PilotError.brain("\(name) is not a known shape; use line, path, rect, ellipse, grid, dots or cells, like \(example).")
            }
            guard found.count == 1 else {
                throw PilotError.brain("\(name) has more than one shape; give it only one of line, path, rect, ellipse, grid, dots or cells, like \(example).")
            }
            let kind = found[0]
            let label = "\(name) (\(kind))"
            let shapeExample = example(for: kind)

            switch kind {
            case "line":
                let n = try numbers(part["line"], count: 4, shape: "[x1, y1, x2, y2]", example: shapeExample, label: label)
                try ensureRoom(2, total: totalPoints, label: label, example: shapeExample)
                totalPoints += 2
                clean.append(["line": encoded(n)])

            case "path":
                let points = try pointList(part["path"], minimum: 2, example: shapeExample, label: label)
                var smooth = false
                var smoothGiven: Bool?
                if let rawSmooth = part["smooth"], !(rawSmooth is NSNull) {
                    guard let flag = boolean(rawSmooth) else {
                        throw PilotError.brain("\(label): \"smooth\" must be true or false, like \(shapeExample).")
                    }
                    smooth = flag
                    smoothGiven = flag
                }
                let expected = smooth && points.count > 2 ? (points.count - 1) * Drawing.smoothSamples + 1 : points.count
                try ensureRoom(expected, total: totalPoints, label: label, example: shapeExample)
                totalPoints += expected
                var object: [String: Any] = ["path": encodedPoints(points)]
                if let smoothGiven { object["smooth"] = smoothGiven }
                clean.append(object)

            case "rect":
                let n = try numbers(part["rect"], count: 4, shape: "[x, y, w, h]", example: shapeExample, label: label)
                guard n[2] > 0, n[3] > 0 else {
                    throw PilotError.brain("\(label) needs a width and height above 0, like \(shapeExample).")
                }
                try ensureRoom(5, total: totalPoints, label: label, example: shapeExample)
                totalPoints += 5
                clean.append(["rect": encoded(n)])

            case "ellipse":
                let n = try numbers(part["ellipse"], count: 4, shape: "[cx, cy, rx, ry]", example: shapeExample, label: label)
                guard n[2] > 0, n[3] > 0 else {
                    throw PilotError.brain("\(label) needs radii above 0, like \(shapeExample).")
                }
                try ensureRoom(Drawing.ellipseSegments + 1, total: totalPoints, label: label, example: shapeExample)
                totalPoints += Drawing.ellipseSegments + 1
                clean.append(["ellipse": encoded(n)])

            case "grid":
                let (n, columns, rows) = try boxAndGrid(part["grid"], example: shapeExample, label: label)
                try ensureRoom((columns + rows + 2) * 2, total: totalPoints, label: label, example: shapeExample)
                totalPoints += (columns + rows + 2) * 2
                clean.append(["grid": encoded(n) + [columns, rows]])

            case "dots":
                let points = try pointList(part["dots"], minimum: 1, example: shapeExample, label: label)
                try ensureRoom(points.count, total: totalPoints, label: label, example: shapeExample)
                totalPoints += points.count
                clean.append(["dots": encodedPoints(points)])

            case "cells":
                let (n, columns, rows) = try boxAndGrid(part["cells"], example: shapeExample, label: label)
                guard let rawWhich = part["which"] as? String, ["odd", "even", "all"].contains(rawWhich.lowercased()) else {
                    throw PilotError.brain("\(label) needs \"which\": \"odd\", \"even\" or \"all\", like \(shapeExample).")
                }
                let which = rawWhich.lowercased()
                let cells = columns * rows
                let even = (cells + 1) / 2
                let expected = which == "all" ? cells : which == "even" ? even : cells - even
                try ensureRoom(expected, total: totalPoints, label: label, example: shapeExample)
                totalPoints += expected
                clean.append(["cells": encoded(n) + [columns, rows], "which": which])

            default:
                throw PilotError.brain("\(name) is not a known shape, like \(example).")
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            throw PilotError.brain("draw parts could not be read, like [\(example)].")
        }
        let mark: Int?
        if let rawMark = value(arguments, "mark") {
            guard let number = integer(rawMark), number >= 1 else {
                throw PilotError.brain("mark must be a number in the newest list from 1.")
            }
            mark = number
        } else {
            mark = nil
        }
        return .draw(json, mark: mark)
    }

    // MARK: The canvas

    /// Where on the picture (0 to 1) to draw, or nil when no drawing program or canvas is in front.
    static func canvas(in view: AgentView, mark: AgentMark?) -> CGRect? {
        guard isDrawingProgram(view) else { return nil }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        if let mark {
            let box = mark.box.standardized.intersection(unit)
            if box.width >= 0.15, box.height >= 0.15 {
                let inset = box.insetBy(dx: margin, dy: margin).intersection(unit)
                return inset.width > 0 && inset.height > 0 ? inset : nil
            }
        }
        guard let image = view.source else { return nil }
        return area(of: image, controls: view.sight.controls?.all ?? [])
    }

    static func isDrawingProgram(_ view: AgentView) -> Bool {
        guard let title = frontTitle(view) else { return false }
        let text = folded(title)
        if text.contains("snipping tool") { return false }
        let program = folded(AgentHand.program(of: title))
        func names(_ list: String, _ text: String) -> Bool {
            text.range(of: "(?<![a-z0-9])(\(list))(?![a-z0-9])", options: .regularExpression) != nil
        }
        // In a browser only the drawing sites count: "How to paint" is an ordinary page.
        if AgentHand.isBrowser(title) { return names("canva|excalidraw|figma|miro|whiteboard", text) }
        return names("paint|krita|gimp|photoshop|canva|excalidraw|whiteboard|clip studio|figma|miro", program)
    }

    private static func frontTitle(_ view: AgentView) -> String? {
        let names = [view.windows.first { $0.front == true }?.title, view.window, view.sight.controls?.window]
        return names.compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func folded(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// The largest even (one shade) rectangle at least a fifth of the picture in both ways, clear of controls.
    static func area(of image: CGImage, controls: [Control]) -> CGRect? {
        guard let small = grey(image), small.w >= 8, small.h >= 8 else { return nil }
        let w = small.w, h = small.h
        let bytes = small.bytes
        var blocked = [Bool](repeating: false, count: w * h)
        for control in controls {
            guard control.enabled else { continue }
            let box = control.box.standardized
            // A window, pane or document is the whole window, not something on top of the canvas.
            if box.width >= 0.15, box.height >= 0.15 { continue }
            let kind = control.kind.lowercased()
            if ["pane", "document", "window", "group", "text", "static"].contains(where: { kind.contains($0) }) { continue }
            let x0 = max(0, Int(floor(box.minX * CGFloat(w))) - 1), x1 = min(w - 1, Int(ceil(box.maxX * CGFloat(w))) + 1)
            let y0 = max(0, Int(floor(box.minY * CGFloat(h))) - 1), y1 = min(h - 1, Int(ceil(box.maxY * CGFloat(h))) + 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 { blocked[y * w + x] = true }
            }
        }
        let minW = max(1, Int(ceil(0.2 * Double(w)))), minH = max(1, Int(ceil(0.2 * Double(h))))
        let least = minW * minH / 2
        // Shade counts in 32 coarse bins, each split by exact shade.
        var counts = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 32)
        for i in 0..<(w * h) where !blocked[i] {
            counts[Int(bytes[i]) >> 3][Int(bytes[i])] += 1
        }
        var shades: [Int] = []
        for bin in 0..<32 {
            let total = counts[bin].reduce(0, +)
            guard total >= least else { continue }
            var seen = 0, median = bin * 8
            for value in (bin * 8)..<(bin * 8 + 8) {
                seen += counts[bin][value]
                if seen * 2 >= total { median = value; break }
            }
            if !shades.contains(where: { abs($0 - median) <= 4 }) { shades.append(median) }
        }
        var best: (area: Int, x: Int, y: Int, w: Int, h: Int)?
        var bestIsPaper = false
        var heights = [Int](repeating: 0, count: w)
        var stack: [(height: Int, start: Int)] = []
        stack.reserveCapacity(w)
        // Paper is white: a white sheet wins over a larger grey workspace around it.
        for shade in shades.sorted(by: >) {
            if best != nil, bestIsPaper { break }
            for x in 0..<w { heights[x] = 0 }
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    let i = row + x
                    if !blocked[i], abs(Int(bytes[i]) - shade) <= 8 { heights[x] += 1 } else { heights[x] = 0 }
                }
                stack.removeAll(keepingCapacity: true)
                for x in 0...w {
                    let level = x < w ? heights[x] : 0
                    var start = x
                    while let top = stack.last, top.height >= level {
                        stack.removeLast()
                        let width = x - top.start
                        if top.height >= minH, width >= minW {
                            let size = top.height * width
                            if size > best?.area ?? 0 {
                                best = (size, top.start, y - top.height + 1, width, top.height)
                            }
                        }
                        start = top.start
                    }
                    if level > 0 { stack.append((level, start)) }
                }
            }
            if best != nil, shade >= 250 { bestIsPaper = true }
        }
        guard let best else { return nil }
        let rect = CGRect(x: CGFloat(best.x) / CGFloat(w), y: CGFloat(best.y) / CGFloat(h),
                          width: CGFloat(best.w) / CGFloat(w), height: CGFloat(best.h) / CGFloat(h))
        let inset = rect.insetBy(dx: margin, dy: margin)
        return inset.width > 0 && inset.height > 0 ? inset : nil
    }

    /// A small grey copy, 480 pixels wide, so looking for a shade takes a few milliseconds.
    private static func grey(_ image: CGImage) -> (bytes: [UInt8], w: Int, h: Int)? {
        guard image.width > 0, image.height > 0 else { return nil }
        let w = min(480, image.width), h = max(1, Int((Double(w) * Double(image.height) / Double(image.width)).rounded()))
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (bytes, w, h) : nil
    }

    // MARK: Fitting the parts into the canvas

    /// A point from 0 to 1000 across the canvas, in pixels of the picture.
    /// One scale on both axes fits the 0...1000 square into the middle of the canvas, so circles stay round.
    static func fit(_ point: CGPoint, in canvas: CGRect) -> CGPoint {
        let side = min(canvas.width, canvas.height)
        let left = canvas.midX - side / 2, top = canvas.midY - side / 2
        return CGPoint(x: left + point.x / 1000 * side, y: top + point.y / 1000 * side)
    }

    static func inPixels(_ parts: [[String: Any]], canvas: CGRect) -> [[String: Any]] {
        let side = min(canvas.width, canvas.height)
        let scale = Double(side) / 1000
        func point(_ x: Double, _ y: Double) -> [Double] {
            let p = fit(CGPoint(x: x, y: y), in: canvas)
            return [Double(p.x), Double(p.y)]
        }
        func values(_ raw: Any?) -> [Double] {
            (raw as? [Any] ?? []).compactMap(double)
        }
        func numbers(_ values: [Double]) -> [NSNumber] { values.map { NSNumber(value: $0) } }
        func points(_ raw: Any?) -> [[NSNumber]] {
            (raw as? [Any] ?? []).compactMap { item in
                guard let pair = item as? [Any], pair.count == 2, let x = double(pair[0]), let y = double(pair[1]) else { return nil }
                return numbers(point(x, y))
            }
        }
        var out: [[String: Any]] = []
        out.reserveCapacity(parts.count)
        for part in parts {
            if let raw = part["line"] as? [Any], raw.count == 4 {
                let n = values(raw)
                if n.count == 4 {
                    out.append(["line": numbers(point(n[0], n[1]) + point(n[2], n[3]))])
                    continue
                }
            }
            if part["path"] is [Any] {
                var object: [String: Any] = ["path": points(part["path"])]
                if let smooth = part["smooth"] as? Bool, smooth { object["smooth"] = NSNumber(value: true) }
                out.append(object)
                continue
            }
            if let raw = part["rect"] as? [Any], raw.count == 4 {
                let n = values(raw)
                if n.count == 4 {
                    let origin = point(n[0], n[1])
                    out.append(["rect": numbers([origin[0], origin[1], n[2] * scale, n[3] * scale])])
                    continue
                }
            }
            if let raw = part["ellipse"] as? [Any], raw.count == 4 {
                let n = values(raw)
                if n.count == 4 {
                    let center = point(n[0], n[1])
                    out.append(["ellipse": numbers([center[0], center[1], n[2] * scale, n[3] * scale])])
                    continue
                }
            }
            if let raw = part["grid"] as? [Any], raw.count == 6 {
                let n = values(Array(raw.prefix(4)))
                if n.count == 4 {
                    let origin = point(n[0], n[1])
                    out.append(["grid": numbers([origin[0], origin[1], n[2] * scale, n[3] * scale]) + [raw[4], raw[5]]])
                    continue
                }
            }
            if part["dots"] is [Any] {
                out.append(["dots": points(part["dots"])])
                continue
            }
            if let raw = part["cells"] as? [Any], raw.count == 6 {
                let n = values(Array(raw.prefix(4)))
                if n.count == 4 {
                    let origin = point(n[0], n[1])
                    var object: [String: Any] = ["cells": numbers([origin[0], origin[1], n[2] * scale, n[3] * scale]) + [raw[4], raw[5]]]
                    if let which = part["which"] as? String { object["which"] = which }
                    out.append(object)
                    continue
                }
            }
            out.append(part)
        }
        return out
    }

    private static func example(for kind: String) -> String {
        switch kind {
        case "path": return "{\"path\":[[0,0],[1000,1000]]}"
        case "rect": return "{\"rect\":[0,0,500,500]}"
        case "ellipse": return "{\"ellipse\":[500,500,200,200]}"
        case "grid": return "{\"grid\":[0,0,1000,1000,4,4]}"
        case "dots": return "{\"dots\":[[100,100],[900,900]]}"
        case "cells": return "{\"cells\":[0,0,1000,1000,4,4],\"which\":\"all\"}"
        default: return "{\"line\":[0,0,1000,1000]}"
        }
    }

    // MARK: Reading helpers

    private static func value(_ arguments: [String: String], _ key: String) -> String? {
        if let raw = arguments[key], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return raw }
        let lowered = key.lowercased()
        for (name, raw) in arguments where name.lowercased() == lowered {
            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return raw }
        }
        return nil
    }

    private static func trimmed(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func stripFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text.removeFirst(3)
            if text.lowercased().hasPrefix("json") { text.removeFirst(4) }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.hasSuffix("```") {
            text.removeLast(3)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func numbers(_ raw: Any?, count: Int, shape: String, example: String, label: String) throws -> [Double] {
        guard let list = raw as? [Any], list.count == count else {
            throw PilotError.brain("\(label) needs \(shape), like \(example).")
        }
        var result: [Double] = []
        result.reserveCapacity(count)
        for item in list {
            guard let number = finite(item) else {
                throw PilotError.brain("\(label) needs \(shape) with numbers only, like \(example).")
            }
            result.append(try placed(number, label: label, example: example))
        }
        return result
    }

    private static func boxAndGrid(_ raw: Any?, example: String, label: String) throws -> ([Double], Int, Int) {
        guard let list = raw as? [Any], list.count == 6 else {
            throw PilotError.brain("\(label) needs [x, y, w, h, columns, rows], like \(example).")
        }
        var first: [Double] = []
        for item in list.prefix(4) {
            guard let number = finite(item) else {
                throw PilotError.brain("\(label) needs [x, y, w, h, columns, rows] with numbers only, like \(example).")
            }
            first.append(try placed(number, label: label, example: example))
        }
        guard first[2] > 0, first[3] > 0 else {
            throw PilotError.brain("\(label) needs a width and height above 0, like \(example).")
        }
        guard let c = finite(list[4]), let r = finite(list[5]), let cols = whole(c), let rows = whole(r),
              (1...64).contains(cols), (1...64).contains(rows) else {
            throw PilotError.brain("\(label): columns and rows must be whole numbers from 1 to 64, like \(example).")
        }
        return (first, cols, rows)
    }

    private static func pointList(_ raw: Any?, minimum: Int, example: String, label: String) throws -> [[Double]] {
        guard let list = raw as? [Any], list.count >= minimum else {
            throw PilotError.brain("\(label) needs a list of at least \(minimum) points [x, y], like \(example).")
        }
        guard list.count <= Drawing.mostPoints else {
            throw PilotError.brain("\(label) has more than \(Drawing.mostPoints) points; split it into smaller draws, like \(example).")
        }
        var points: [[Double]] = []
        points.reserveCapacity(list.count)
        for item in list {
            guard let pair = item as? [Any], pair.count == 2, let x = finite(pair[0]), let y = finite(pair[1]) else {
                throw PilotError.brain("\(label) needs points as [x, y] with numbers only, like \(example).")
            }
            points.append([try placed(x, label: label, example: example), try placed(y, label: label, example: example)])
        }
        return points
    }

    private static func placed(_ value: Double, label: String, example: String) throws -> Double {
        guard value >= -slack, value <= mostAmount + slack else {
            throw PilotError.brain("\(label): \(show(value)) is outside the canvas; keep places from 0 to 1000, like \(example).")
        }
        return min(mostAmount, max(0, value))
    }

    private static func ensureRoom(_ count: Int, total: Int, label: String, example: String) throws {
        guard total + count <= Drawing.mostPoints else {
            throw PilotError.brain("\(label) takes the drawing past \(Drawing.mostPoints) points; split it into smaller draws, like \(example).")
        }
    }

    private static func finite(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
            let d = number.doubleValue
            return d.isFinite ? d : nil
        }
        if let text = value as? String, let d = Double(text), d.isFinite { return d }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func whole(_ value: Double) -> Int? {
        guard value.isFinite, value == value.rounded(), abs(value) <= 1e9 else { return nil }
        return Int(value)
    }

    private static func integer(_ raw: String?) -> Int? {
        guard let raw, let text = trimmed(raw), !text.isEmpty else { return nil }
        if let whole = Int(text) { return whole }
        guard let decimal = Double(text), decimal.isFinite else { return nil }
        return Int(exactly: decimal)
    }

    private static func encoded(_ values: [Double]) -> [Any] { values.map { number($0) } }

    private static func encodedPoints(_ points: [[Double]]) -> [[Any]] {
        points.map { [$0[0], $0[1]].map { number($0) } }
    }

    private static func number(_ value: Double) -> Any {
        if value == value.rounded(), abs(value) < 1e12 { return Int(value) }
        return value
    }

    private static func show(_ value: Double) -> String {
        guard value.isFinite else { return value > 0 ? "huge" : value < 0 ? "-huge" : "0" }
        if value == value.rounded(), abs(value) < 1e12 { return String(Int(value)) }
        return String(format: "%.2f", value)
    }
}
