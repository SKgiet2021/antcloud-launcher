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
        let closing = keys.key == "f4" && keys.modifiers == ["alt"]
        let protected = AgentOwner.secretField(in: initial) != nil
        if closing || protected, let front = Self.front(initial), let lists = try? await helper?.lists() {
            game = Self.isGame(front, lists.games)
            if closing {
                noGame = !game && times == 1 && Self.question(in: initial) == nil
            }
        }
        if !game, let refusal = AgentOwner.keyRefusal(keys, in: initial, clicked: lastClicked) {
            return refused(refusal, view: initial)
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
            if keys.key == "enter" { (typed, fieldText) = ("", "") }
            try Task.checkCancellation()
        }
        let slow = keys.modifiers.isEmpty && keys.key == "enter"
        let settled = try await settle(before: before, slow: slow, quick: !slow)
        return did("Pressed \(what).", before: before, view: settled)
    }

    func hover(mark: AgentMark, number: Int, view: AgentView) async throws -> AgentResult {
        let label = mark.name.isEmpty ? "\(number)" : "\(number), \(mark.name)"
        var point = Self.clickPoint(for: mark, in: view)
        let step = Step(say: "Point at \(label)", move: .hover(point, on: AgentEyes.onWords(mark.name)), risk: nil, note: nil)
        let pass = try await guardStep(step, view: view)
        if let end = pass.end { return end }
        let before = pass.fresh ?? view
        if pass.fresh != nil, Self.sameMark(mark, in: before)?.box != mark.box { return missing(mark, in: before) }
        if pass.fresh != nil { point = Self.clickPoint(for: mark, in: before) }
        try Task.checkCancellation()
        try await pc.hover(point)
        let after: AgentView
        if before.source != nil, let peeked = try await settleByPeeks(before: before, slow: false, quick: true) {
            after = peeked
        } else {
            try await rest(timings.hover)
            after = try await takeLook()
        }
        return did("Pointed at \(label).", before: before, view: after)
    }

    static let seekForVolume = "That is the video's timeline, not the volume. Use the volume slider or the volume keys."

    /// `mark` is nil when no number was given: the slider is found by `point`, by `target`, or on a volume button.
    func slide(mark markIn: AgentMark?, number: Int, percent: Double, view: AgentView,
               target: String? = nil, point: AgentPoint? = nil, jobWords: String = "") async throws -> AgentResult {
        guard (0...100).contains(percent) else { return cant("Use a number from 0 to 100.", view: view) }
        let spoken = [target, jobWords, markIn?.name].compactMap { $0 }.joined(separator: " ")
        let volumeWanted = Self.speaksVolume(spoken)
        var start = markIn
        if start == nil, let point {
            let at = CGPoint(x: CGFloat(point.x) / 1000, y: CGFloat(point.y) / 1000)
            start = view.marks.filter { $0.box.contains(at) }
                .sorted { $0.box.width * $0.box.height < $1.box.width * $1.box.height }.first
        }
        if start == nil, let target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let sliders = Self.sliderMarks(in: view)
            var named = sliders.filter { Self.namesSlider(target, $0) }
            if named.count > 1, volumeWanted {
                let sound = named.filter { Self.speaksVolume($0.name) }
                if sound.count == 1 { named = sound }
            }
            if named.count == 1 { start = named[0] }
            else if named.count > 1 {
                return cant("Several sliders match \"\(Self.clip(target, 40))\". Give the number of the one you mean.", view: view)
            } else if sliders.count == 1, Self.sliderWords(target).allSatisfy({ Self.sliderFiller.contains($0) }) {
                start = sliders[0]
            }
        }
        if let mark = start {
            let video = ["video", "player"].contains(mark.kind)
            if video || Self.canSlide(mark, in: view) {
                if volumeWanted, Self.isSeekBar(mark, in: view) { return cant(Self.seekForVolume, view: view) }
                return try await slideSlider(mark, percent: percent, view: view, video: video)
            }
            if volumeWanted, Self.isSeekBar(mark, in: view) { return cant(Self.seekForVolume, view: view) }
            if ["slider", "timeline", "seekbar"].contains(mark.kind) {
                return cant("Number \(mark.number) is not a slider.", view: view)
            }
            if let bar = Self.sliderBeside(mark, in: view) {
                if volumeWanted, Self.isSeekBar(bar, in: view) { return cant(Self.seekForVolume, view: view) }
                return try await slideSlider(bar, percent: percent, view: view, video: false)
            }
            let mayReveal = mark.kind.lowercased().contains("button") || volumeWanted || Self.speaksVolume(mark.name)
            if mayReveal {
                let hovered = try await hover(mark: mark, number: mark.number, view: view)
                guard hovered.end == .did, let shown = hovered.view else { return hovered }
                guard Self.sameFront(view, shown) else { return unexpected(shown) }
                if let prompt = Self.newQuestion(in: shown, after: view) { return cant(prompt, view: shown) }
                let asksVolume = volumeWanted || Self.speaksVolume(mark.name)
                if let bar = Self.sliderRevealed(afterHovering: mark, in: shown, from: view, volume: asksVolume) {
                    if volumeWanted, Self.isSeekBar(bar, in: shown) { return cant(Self.seekForVolume, view: shown) }
                    return try await slideBar(bar, percent: percent, revealed: shown, video: false)
                }
                if asksVolume { return cant("I couldn't find a volume slider.", view: shown) }
            }
            return cant("Number \(mark.number) is not a slider.", view: view)
        }
        // Nothing named a slider: a volume button may show one while the mouse rests on it.
        if volumeWanted, let button = Self.volumeButton(in: view) {
            let hovered = try await hover(mark: button, number: button.number, view: view)
            guard hovered.end == .did, let shown = hovered.view else { return hovered }
            guard Self.sameFront(view, shown) else { return unexpected(shown) }
            if let prompt = Self.newQuestion(in: shown, after: view) { return cant(prompt, view: shown) }
            if let bar = Self.sliderRevealed(afterHovering: button, in: shown, from: view, volume: true) {
                return try await slideBar(bar, percent: percent, revealed: shown, video: false)
            }
            return cant("I couldn't find a volume slider.", view: shown)
        }
        if volumeWanted {
            if Self.sliderMarks(in: view).contains(where: { Self.isSeekBar($0, in: view) }) { return cant(Self.seekForVolume, view: view) }
            return cant("I couldn't find a volume slider.", view: view)
        }
        return cant("I can't tell which slider you mean. Give its number from the list, or its name.", view: view)
    }

    private func slideSlider(_ mark: AgentMark, percent: Double, view: AgentView, video: Bool) async throws -> AgentResult {
        let pointed = try await hover(mark: mark, number: mark.number, view: view)
        guard pointed.end == .did, let revealed = pointed.view else { return pointed }
        guard Self.sameFront(view, revealed) else { return unexpected(revealed) }
        if let prompt = Self.newQuestion(in: revealed, after: view) { return cant(prompt, view: revealed) }
        if video, Self.sameMark(mark, in: revealed, from: view) == nil { return missing(mark, in: revealed) }
        guard let bar = Self.barAfterHover(mark, video: video, in: revealed) else {
            return video ? cant("I couldn't find a timeline for this video.", view: revealed) : missing(mark, in: revealed)
        }
        return try await slideBar(bar, percent: percent, revealed: revealed, video: video, mark: video ? mark : nil)
    }

    private func slideBar(_ bar: AgentMark, percent: Double, revealed: AgentView, video: Bool, mark: AgentMark? = nil) async throws -> AgentResult {
        let point = Self.sliderPoint(bar.box, percent: percent, size: revealed.sight.size)
        guard Self.clearPoint(point, for: bar, in: revealed) else { return cant("Something covers the slider.", view: revealed) }
        // The slider may have been found by name only now: a puzzle's slider stays the owner's.
        if let refusal = AgentOwner.captchaRefusal(for: .slide(mark: bar.number, percent: percent), marks: [bar.number: bar], in: revealed) {
            return refused(refusal, view: revealed)
        }
        let value = Self.number(percent) + "%"
        let step = Step(say: "Set \(bar.name) to \(value)", move: .click(point, .left, count: 1, on: AgentEyes.onWords(bar.name)), risk: nil, note: nil)
        let pass = try await guardStep(step, view: revealed)
        if let end = pass.end { return end }
        let before = pass.fresh ?? revealed
        if pass.fresh != nil {
            if video, let mark, Self.sameMark(mark, in: before, from: revealed) == nil { return missing(mark, in: before) }
            guard let now = Self.barAfterHover(bar, video: false, in: before), now.box == bar.box,
                  now.name == bar.name, Self.clearPoint(point, for: now, in: before) else { return missing(bar, in: before) }
        }
        try Task.checkCancellation()
        try await pc.click(point, button: .left, count: 1, hold: 0)
        let after = try await settle(before: before)
        let done = did("Clicked the slider at \(value).", before: before, view: after)
        // A thumb that moves a few pixels is a change, even when the pictures hardly differ.
        guard !done.changed else { return done }
        return AgentResult(end: .did, say: "Clicked the slider at \(value). Look in the picture whether it stands there.", view: after, changed: true)
    }

    // MARK: Finding the slider

    static func speaksVolume(_ text: String) -> Bool {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let volume: Set<String> = [
            "volume", "volumes", "sound", "sounds", "audio", "loud", "louder", "loudness", "quiet", "quieter", "softer",
            "mute", "muted", "unmute", "unmuted", "speaker", "speakers", "lautstarke", "laut", "leise", "ton", "stumm",
        ]
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { volume.contains(String($0)) }
    }

    static func isSeekBar(_ mark: AgentMark, in view: AgentView) -> Bool {
        let kind = mark.kind.lowercased()
        if kind == "timeline" || kind == "seekbar" || kind == "video" || kind == "player" { return true }
        let name = mark.name.lowercased()
        return name.range(of: #"(?i)\b(seek|seeking|timeline|playback|progress|scrub|scrubber|zeit|fortschritt)\b"#,
                          options: .regularExpression) != nil
    }

    static func sliderMarks(in view: AgentView) -> [AgentMark] {
        view.marks.filter { m in
            let k = m.kind.lowercased()
            if ["slider", "timeline", "seekbar"].contains(k) || isBar(m, in: view) { return true }
            let nameless = m.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if (m.kind == "text" || nameless) && isWideBar(m.box, in: view) { return canSlide(m, in: view) }
            return false
        }
    }

    private static let sliderFiller: Set<String> = ["slider", "slide", "bar", "control", "the", "a", "an", "of", "to", "for", "in", "on", "at"]

    private static func sliderWords(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func namesSlider(_ target: String, _ mark: AgentMark) -> Bool {
        let name = AgentEyes.cleanName(AgentEyes.plain(mark.name))
        guard !name.isEmpty else { return false }
        if AgentHand.same(target, name) || AgentHand.alike(target, name) { return true }
        let specific = sliderWords(target).filter { !sliderFiller.contains($0) }
        guard !specific.isEmpty else { return AgentHand.fits(target, name) || AgentTarget.fits(target, name) }
        let wanted = specific.joined(separator: " ")
        return AgentHand.fits(wanted, name) || AgentHand.fits(name, wanted)
    }

    /// A slider right beside the thing that was named instead of the slider itself.
    static func sliderBeside(_ mark: AgentMark, in view: AgentView) -> AgentMark? {
        let candidates = sliderMarks(in: view).filter { m in
            guard m.number != mark.number, !Self.sameBox(m.box, mark.box) else { return false }
            if m.box.contains(mark.middle) || mark.box.contains(m.middle) || m.box.intersects(mark.box) { return true }
            let overlap = min(m.box.maxY, mark.box.maxY) - max(m.box.minY, mark.box.minY)
            let shorter = min(m.box.height, mark.box.height)
            guard shorter > 0, overlap >= 0.3 * shorter else { return false }
            let gap = max(mark.box.minX - m.box.maxX, m.box.minX - mark.box.maxX, 0)
            return gap <= max(0.05, 4 * shorter)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// A mute, unmute or volume button when there is just one such button.
    static func volumeButton(in view: AgentView) -> AgentMark? {
        let buttons = view.marks.filter { m in
            let k = m.kind.lowercased()
            guard !["slider", "timeline", "seekbar", "video", "player"].contains(k) else { return false }
            return speaksVolume(m.name)
        }
        let controlLike = buttons.filter {
            let k = $0.kind.lowercased()
            return k.contains("button") || k == "switch" || k == "icon" || k == "toggle"
        }
        return controlLike.count == 1 ? controlLike[0] : nil
    }

    /// The slider that appeared under the mouse on a button, or nil when none or several did.
    static func sliderRevealed(afterHovering button: AgentMark, in shown: AgentView, from before: AgentView, volume: Bool) -> AgentMark? {
        func existed(_ m: AgentMark) -> Bool {
            before.marks.contains { o in
                o.kind == m.kind && AgentHand.same(o.name, m.name) && (sameBox(o.box, m.box) || AgentSamePlace.samePlace(o.box, m.box))
            }
        }
        func near(_ box: CGRect) -> Bool {
            box.contains(button.middle) || button.box.contains(CGPoint(x: box.midX, y: box.midY))
                || box.insetBy(dx: -0.02, dy: -0.02).intersects(button.box)
        }
        var found: [AgentMark] = []
        for m in sliderMarks(in: shown) {
            if m.number == button.number, sameBox(m.box, button.box) { continue }
            if !existed(m) || near(m.box) { found.append(m) }
        }
        if let controls = shown.sight.controls?.all {
            for c in controls where c.enabled && c.kind.lowercased() == "slider" {
                let oldControl = before.sight.controls?.all.contains { o in
                    o.kind.lowercased() == "slider" && (sameBox(o.box, c.box) || AgentSamePlace.samePlace(o.box, c.box))
                } ?? false
                let oldMark = before.marks.contains { $0.kind.lowercased() == "slider" && (sameBox($0.box, c.box) || AgentSamePlace.samePlace($0.box, c.box)) }
                let covered = found.contains { sameBox($0.box, c.box) || AgentSamePlace.samePlace($0.box, c.box) }
                guard !covered else { continue }
                let name = AgentEyes.cleanName(c.name)
                var box = c.box
                let probe = AgentMark(number: -abs(c.id) - 1, kind: "slider", name: name, box: box)
                if !isBar(probe, in: shown), let full = pixelBar(for: probe, in: shown) { box = full }
                guard !oldControl || !oldMark || near(box) else { continue }
                let number = shown.marks.first { $0.kind.lowercased() == "slider" && (sameBox($0.box, c.box) || AgentSamePlace.samePlace($0.box, c.box)) }?.number ?? button.number
                found.append(AgentMark(number: number, kind: "slider", name: name, box: box))
            }
        }
        var unique: [AgentMark] = []
        for m in found where !unique.contains(where: { sameBox($0.box, m.box) && AgentHand.same($0.name, m.name) }) {
            unique.append(m)
        }
        if volume {
            let notSeek = unique.filter { !isSeekBar($0, in: shown) }
            let named = notSeek.filter { speaksVolume($0.name) }
            if named.count == 1 { return named[0] }
            if named.count > 1 { return nil }
            return notSeek.count == 1 ? notSeek[0] : nil
        }
        return unique.count == 1 ? unique[0] : nil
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
