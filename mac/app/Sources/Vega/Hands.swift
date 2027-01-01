import AppKit
import Observation
import QuartzCore
import VegaKit

/// Vega's hands drawn on the Mac over the PC's picture: her pointer and a small keyboard.
/// One panel serves everything, the "Show me" ring too, so the person never sees two pointers.
/// Everything is Core Animation layers: nothing here runs per frame, and at rest only the float loops.
@MainActor final class Hands {
    static let shared = Hands()

    private struct GuideMark {
        let point: CGPoint
        let label: String
    }

    private let mint = CGColor(srgbRed: 0.45, green: 0.95, blue: 0.78, alpha: 1)

    private var panel: HandPanel?
    private var stage: StageView?

    private var working = false
    private var guide: GuideMark?
    private var signTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var placeArmed = false

    /// Where she aims, 0 to 1 across the picture, and the glide on its way.
    private var aim = CGPoint(x: 0.5, y: 0.5)
    private var moving: (target: CGPoint, start: CFTimeInterval, duration: Double)?

    private var hand: CALayer?
    private var arrow: CAShapeLayer?
    private var guideLayer: CALayer?
    /// Numbered notes over the picture while the owner is shown where to click.
    var notes: TeachNotesView?

    /// Ripples, trails and chevrons that remove themselves; all go at once when the panel leaves.
    private var transient: [CALayer] = []
    private var lastChevrons: CFTimeInterval = 0
    private var keyLayers: [CALayer] = []
    private var keyPlan: Task<Void, Never>?
    private var typingRow: CALayer?
    private var typingEnd: CFTimeInterval = 0
    private var typingTask: Task<Void, Never>?

    /// Reduce Motion: her pointer jumps with a fade, no trail or ripple, caps simply appear.
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var scale: CGFloat { panel?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    // MARK: The job

    /// A job on the PC starts: her hands appear over the picture, when there is one.
    func beginJob() {
        hideTask?.cancel()
        hideTask = nil
        working = true
        // A job that starts while the last one fades out must not inherit its caps, typing row or marks.
        clearKeys()
        clearTyping()
        clearTransient()
        watchPlace()
        sync()
    }

    /// The job is over: everything fades and the panel leaves within 0.2 s.
    func endJob() {
        working = false
        guide = nil
        signTask?.cancel()
        signTask = nil
        fadeOutAndHide()
    }

    /// The person took over, or Stop: gone at once.
    func dismiss() {
        guard working || guide != nil || panel?.isVisible == true else { return }
        working = false
        guide = nil
        signTask?.cancel()
        signTask = nil
        fadeOutAndHide()
    }

    /// Follows the signs of the run that is working now. Signs arrive fire and forget.
    func follow(_ signs: AsyncStream<HandSign>) {
        signTask?.cancel()
        signTask = Task { @MainActor [weak self] in
            for await sign in signs {
                guard let self, !Task.isCancelled else { return }
                self.handle(sign)
            }
        }
    }

    /// "Show me": a ring and a label at a point of the picture, in the same panel as her pointer.
    func showGuide(point: CGPoint, label: String) {
        silent { guideLayer?.removeFromSuperlayer() }
        guideLayer = nil
        guide = GuideMark(point: point, label: label)
        watchPlace()
        sync()
    }

    func hideGuide() {
        guard guide != nil else { return }
        guide = nil
        sync()
    }

    /// Shows the numbered notes in the one overlay panel, following the picture.
    func presentNotes(_ view: TeachNotesView) {
        notes?.layersGone()
        notes = view
        watchPlace()
        sync()
        if let stage, let root = stage.layer {
            view.stageChanged(root: root, size: stage.bounds.size, scale: scale, still: still)
        }
    }

    /// Takes the numbered notes away at once.
    func hideNotes() {
        guard let old = notes else { return }
        old.layersGone()
        notes = nil
        sync()
    }

    // MARK: Following the stream window

    /// StreamPlace is observable: every change of the picture or the window places the panel anew.
    private func watchPlace() {
        guard !placeArmed else { return }
        placeArmed = true
        armPlace()
    }

    private func armPlace() {
        let place = StreamPlace.shared
        withObservationTracking {
            _ = place.frame
            _ = place.picture
        } onChange: { [weak self] in
            Task { @MainActor in self?.placeChanged() }
        }
    }

    private func placeChanged() {
        armPlace()
        sync()
    }

    /// Puts the panel exactly over the picture, or takes it away when there is nothing to show.
    private func sync() {
        // Shown only while a job works and the picture is on screen; gone otherwise.
        guard working, let picture = StreamPlace.shared.picture, picture.width > 1, picture.height > 1 else {
            hideNow()
            return
        }
        show(over: picture, guide: guide != nil)
    }

    private func show(over rect: CGRect, guide showingGuide: Bool) {
        let wakening = hideTask != nil || (stage?.layer?.opacity ?? 1) < 1
        hideTask?.cancel()
        hideTask = nil
        let panel = panel ?? makePanel()
        let fresh = stage == nil
        let oldSize = stage?.bounds.size
        if panel.frame != rect { panel.setFrame(rect, display: true) }
        if fresh {
            let view = StageView(frame: CGRect(origin: .zero, size: rect.size))
            // Layer-backed, so her hands are Core Animation layers only and never redraw the view.
            view.wantsLayer = true
            view.setAccessibilityElement(false)
            view.setAccessibilityChildren([])
            panel.contentView = view
            stage = view
            buildStage(size: rect.size)
        } else if oldSize != rect.size {
            stage?.frame = CGRect(origin: .zero, size: rect.size)
            buildStage(size: rect.size)
        }
        if showingGuide, guideLayer == nil { buildGuide(scale: scale) }
        if !showingGuide, let old = guideLayer {
            // Its wave repeats forever: take the layer out while no ring is shown.
            silent { old.removeFromSuperlayer() }
            guideLayer = nil
        }
        // While the owner clicks, her own pointer would only be in the way.
        hand?.isHidden = showingGuide || notes != nil
        guideLayer?.isHidden = !showingGuide
        if wakening || panel.isVisible != true {
            if let root = stage?.layer {
                silent {
                    root.removeAllAnimations()
                    root.opacity = 1
                }
            }
            placePointerAtAim(fade: true)
            if panel.isVisible != true { panel.orderFrontRegardless() }
        }
        if !showingGuide { startFloatIfNeeded() }
    }

    /// Fades everything out, then takes the panel down well inside 0.2 s.
    private func fadeOutAndHide() {
        guard panel?.isVisible == true, let root = stage?.layer else {
            hideNow()
            return
        }
        // A fade already runs: it takes the panel down on its own, still inside 0.2 s of the first call.
        guard hideTask == nil else { return }
        hideTask?.cancel()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        silent { root.opacity = 0 }
        root.add(fade, forKey: "leaving")
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard let self, !Task.isCancelled, !self.working, self.guide == nil else { return }
            self.hideNow()
        }
    }

    /// Takes the panel off the screen at once and stops everything that was still moving.
    private func hideNow() {
        hideTask?.cancel()
        hideTask = nil
        clearKeys()
        clearTyping()
        clearTransient()
        moving = nil
        lastChevrons = 0
        if let hand {
            let at = point(aim)
            silent {
                hand.removeAnimation(forKey: "path")
                hand.removeAnimation(forKey: "float")
                hand.position = at
            }
            arrow?.removeAllAnimations()
        }
        if let root = stage?.layer {
            silent {
                root.removeAllAnimations()
                root.opacity = 1
            }
        }
        notes?.layersGone()
        panel?.orderOut(nil)
        // macOS ties a panel to the Space it was first shown in, so a reused one can stay away from another
        // display's full-screen stream. The next show makes a fresh panel, as the old pointer did.
        panel = nil
        stage = nil
        hand = nil
        arrow = nil
        guideLayer = nil
    }

    private func clearTransient() {
        for layer in transient { layer.removeFromSuperlayer() }
        transient = []
    }

    // MARK: The panel and its layers

    private func makePanel() -> HandPanel {
        let panel = HandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.acceptsMouseMovedEvents = false
        // One level below BarPanel, which sits at .statusBar.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        // The same as BarPanel, so it shows over the other process's full-screen Space too.
        panel.collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setAccessibilityElement(false)
        self.panel = panel
        return panel
    }

    /// No implicit animations: every layer property is set as it is, and only explicit animations move.
    /// The body stays on the main actor: layers are not Sendable, so it must not cross to another isolation.
    private func silent(_ body: @MainActor () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func buildStage(size: CGSize) {
        guard let root = stage?.layer else { return }
        clearKeys()
        clearTyping()
        transient = []
        moving = nil
        silent { root.sublayers?.forEach { $0.removeFromSuperlayer() } }
        guideLayer = nil
        hand = nil
        arrow = nil
        let scale = self.scale
        silent {
            // Ordinary AppKit geometry, y up from the bottom left: paths, text and eyes all draw upright.
            root.isGeometryFlipped = false
            root.masksToBounds = true
            root.contentsScale = scale
            root.opacity = 1
        }
        guard size.width > 1, size.height > 1 else { return }
        buildPointer(scale: scale)
        if guide != nil { buildGuide(scale: scale) }
        notes?.stageChanged(root: root, size: size, scale: scale, still: still)
    }

    private func buildPointer(scale: CGFloat) {
        guard let root = stage?.layer else { return }
        let hand = CALayer()
        hand.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        hand.anchorPoint = .zero
        hand.position = point(aim)
        hand.masksToBounds = false
        hand.contentsScale = scale

        let arrow = CAShapeLayer()
        arrow.bounds = CGRect(x: 0, y: 0, width: 30, height: 40)
        arrow.anchorPoint = .zero
        arrow.position = .zero
        arrow.path = Self.arrowPath
        arrow.fillColor = mint
        // A soft dark outline and a mint glow, so it reads over any picture and never looks like Windows' own pointer.
        arrow.strokeColor = CGColor(srgbRed: 0.02, green: 0.09, blue: 0.11, alpha: 0.95)
        arrow.lineWidth = 2.4
        arrow.lineJoin = .round
        arrow.lineCap = .round
        arrow.shadowColor = mint
        arrow.shadowRadius = 6
        arrow.shadowOpacity = 0.85
        arrow.shadowOffset = .zero
        arrow.contentsScale = scale
        hand.addSublayer(arrow)
        hand.addSublayer(makeEyes(scale: scale))
        silent { root.addSublayer(hand) }
        self.hand = hand
        self.arrow = arrow
    }

    /// A tiny pair of Vega's own eyes beside the arrow, as on the bar.
    private func makeEyes(scale: CGFloat) -> CALayer {
        let badge = CALayer()
        badge.bounds = CGRect(x: 0, y: 0, width: 36, height: 20)
        badge.anchorPoint = .zero
        badge.position = CGPoint(x: 17, y: -2)
        badge.cornerRadius = 10
        badge.backgroundColor = CGColor(srgbRed: 0.03, green: 0.11, blue: 0.13, alpha: 0.92)
        badge.borderColor = mint.copy(alpha: 0.55) ?? mint
        badge.borderWidth = 1
        badge.shadowColor = mint
        badge.shadowRadius = 4
        badge.shadowOpacity = 0.6
        badge.shadowOffset = .zero
        badge.contentsScale = scale
        for index in 0..<2 {
            let eye = CALayer()
            eye.bounds = CGRect(x: 0, y: 0, width: 9, height: 13)
            eye.position = CGPoint(x: 10.5 + CGFloat(index) * 12.5, y: 10)
            eye.cornerRadius = 4.5
            eye.backgroundColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.97)
            let pupil = CALayer()
            pupil.bounds = CGRect(x: 0, y: 0, width: 4.5, height: 5.5)
            pupil.position = CGPoint(x: 4.9, y: 6.3)
            pupil.cornerRadius = 2.25
            pupil.backgroundColor = CGColor(srgbRed: 0.03, green: 0.12, blue: 0.13, alpha: 1)
            eye.addSublayer(pupil)
            let shine = CALayer()
            shine.bounds = CGRect(x: 0, y: 0, width: 1.8, height: 1.8)
            shine.position = CGPoint(x: 6.5, y: 8.3)
            shine.cornerRadius = 0.9
            shine.backgroundColor = CGColor(gray: 1, alpha: 0.95)
            eye.addSublayer(shine)
            badge.addSublayer(eye)
        }
        return badge
    }

    /// A friendly arrow, tip at the layer's origin, pointing down and to the right (y is up, so down is negative).
    private static let arrowPath: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: -26))
        path.addLine(to: CGPoint(x: 6.7, y: -20.1))
        path.addLine(to: CGPoint(x: 11.7, y: -30.7))
        path.addLine(to: CGPoint(x: 16.7, y: -28.5))
        path.addLine(to: CGPoint(x: 11.7, y: -18.3))
        path.addLine(to: CGPoint(x: 20.3, y: -18.3))
        path.closeSubpath()
        return path
    }()

    private func startFloatIfNeeded() {
        guard let hand, !still, hand.animation(forKey: "float") == nil else { return }
        let bob = CABasicAnimation(keyPath: "transform.translation.y")
        bob.fromValue = -2.0
        bob.toValue = 2.0
        bob.duration = 1.6
        bob.autoreverses = true
        bob.repeatCount = .infinity
        bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bob.isAdditive = true
        hand.add(bob, forKey: "float")
    }

    // MARK: Signs

    private func handle(_ sign: HandSign) {
        guard working, guide == nil, let stage, panel?.isVisible == true,
              stage.bounds.width > 1, stage.bounds.height > 1 else { return }
        if still { hand?.removeAnimation(forKey: "float") }
        switch sign {
        case .move(let p):
            aim = p
            glide(to: point(p))
        case .press(let p):
            let target = point(p)
            aim = p
            hurry(to: target)
            squeeze()
            ripple(at: target, double: false)
        case .doublePress(let p):
            let target = point(p)
            aim = p
            hurry(to: target)
            squeeze()
            ripple(at: target, double: true)
        case .release:
            break
        case .scroll(let p, let direction):
            aim = p
            hurry(to: point(p))
            chevrons(at: point(p), direction: direction)
        case .shortcut(let name):
            showKeys(HandSign.caps(of: name))
        case .typing(let count):
            showTyping(count: count)
        case .rest:
            rest()
        }
    }

    private func rest() {
        moving = nil
        clearKeys()
        clearTyping()
        guard let hand else { return }
        let at = current()
        silent {
            hand.removeAnimation(forKey: "path")
            hand.position = at
        }
    }

    // MARK: Her pointer

    /// A sign's point (0 to 1 from the top left) as a place in the stage (AppKit: y up from the bottom left).
    private func point(_ fraction: CGPoint) -> CGPoint {
        let size = stage?.bounds.size ?? .zero
        return CGPoint(x: min(1, max(0, fraction.x)) * size.width, y: (1 - min(1, max(0, fraction.y))) * size.height)
    }

    private func fraction(_ at: CGPoint) -> CGPoint {
        let size = stage?.bounds.size ?? .zero
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: at.x / size.width, y: 1 - at.y / size.height)
    }

    /// Where her pointer is drawn right now, halfway through a glide too.
    private func current() -> CGPoint {
        guard let hand else { return .zero }
        return hand.presentation()?.position ?? hand.position
    }

    private func placePointerAtAim(fade: Bool) {
        guard let hand else { return }
        moving = nil
        let at = point(aim)
        silent {
            hand.removeAnimation(forKey: "path")
            hand.position = at
        }
        if fade, !still { appearFade(hand) }
    }

    /// Glides her pointer to a point, along a slightly bowed path, eased in and out.
    private func glide(to target: CGPoint, over span: Double? = nil, trail: Bool = true) {
        guard let hand, let stage, stage.bounds.width > 1 else { return }
        let from = current()
        if still {
            moving = nil
            silent {
                hand.removeAnimation(forKey: "path")
                hand.position = target
            }
            appearFade(hand)
            return
        }
        let seconds = span ?? HandMotion.glideTime(from: fraction(from), to: fraction(target))
        guard hypot(target.x - from.x, target.y - from.y) > 0.75, seconds > 0.001 else {
            moving = nil
            silent {
                hand.removeAnimation(forKey: "path")
                hand.position = target
            }
            return
        }
        let path = curvedPath(from: from, to: target)
        let go = CAKeyframeAnimation(keyPath: "position")
        go.path = path
        go.duration = seconds
        go.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        silent {
            hand.removeAnimation(forKey: "path")
            hand.position = target
        }
        hand.add(go, forKey: "path")
        moving = (target: target, start: CACurrentMediaTime(), duration: seconds)
        if trail { layTrail(path: path, seconds: seconds) }
    }

    /// The real pointer has arrived and the command is about to happen: if she is still on her way, she hurries.
    private func hurry(to target: CGPoint) {
        guard let hand else { return }
        if still {
            moving = nil
            silent {
                hand.removeAnimation(forKey: "path")
                hand.position = target
            }
            appearFade(hand)
            return
        }
        if let moving {
            let left = moving.start + moving.duration - CACurrentMediaTime()
            if left > 0.015 {
                glide(to: target, over: HandMotion.hurry(left), trail: false)
                return
            }
        }
        let from = current()
        if hypot(target.x - from.x, target.y - from.y) > 2 {
            glide(to: target, over: HandMotion.shortestGlide, trail: false)
        }
    }

    private func curvedPath(from: CGPoint, to: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: from)
        path.addQuadCurve(to: to, control: HandMotion.control(from: from, to: to))
        return path
    }

    /// Reduce Motion: she shows at the new place with a soft fade instead of flying there.
    private func appearFade(_ layer: CALayer) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.1
        fade.toValue = 1.0
        fade.duration = 0.16
        layer.opacity = 1
        layer.add(fade, forKey: "appear")
    }

    /// A short trail that draws itself behind the pointer and fades out as she arrives.
    private func layTrail(path: CGPath, seconds: Double) {
        guard !still, let root = stage?.layer, let hand else { return }
        let trail = CAShapeLayer()
        trail.path = path
        trail.fillColor = nil
        trail.strokeColor = mint
        trail.lineWidth = 4
        trail.lineCap = .round
        trail.lineJoin = .round
        trail.shadowColor = mint
        trail.shadowRadius = 5
        trail.shadowOpacity = 0.75
        trail.shadowOffset = .zero
        trail.opacity = 0
        trail.strokeEnd = 1
        silent { root.insertSublayer(trail, below: hand) }
        transient.append(trail)
        Task { @MainActor [weak self, weak trail] in
            guard let trail else { return }
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0.0
            draw.toValue = 1.0
            draw.duration = seconds
            draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.0, 0.65, 0.0]
            fade.keyTimes = [0.0, 0.35, 1.0]
            fade.duration = seconds + 0.08
            trail.add(draw, forKey: "draw")
            trail.add(fade, forKey: "fade")
            try? await Task.sleep(for: .seconds(seconds + 0.14))
            trail.removeFromSuperlayer()
            self?.forget(trail)
        }
    }

    /// The arrow squashes a little under a press.
    private func squeeze() {
        guard !still, let arrow else { return }
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1.0, 0.82, 1.0]
        press.keyTimes = [0.0, 0.35, 1.0]
        press.duration = 0.22
        press.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        arrow.add(press, forKey: "squeeze")
    }

    /// A ring spreading from a press; two rings, one after the other, for a double press.
    private func ripple(at point: CGPoint, double: Bool) {
        guard !still, let root = stage?.layer, let hand else { return }
        let size: CGFloat = 46
        for delay in double ? [0.0, 0.13] : [0.0] {
            let ring = CAShapeLayer()
            ring.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            ring.position = point
            ring.path = CGPath(ellipseIn: CGRect(x: 3, y: 3, width: size - 6, height: size - 6), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = mint
            ring.lineWidth = 2.6
            ring.shadowColor = mint
            ring.shadowRadius = 4
            ring.shadowOpacity = 0.7
            ring.shadowOffset = .zero
            ring.opacity = 0
            silent { root.insertSublayer(ring, below: hand) }
            transient.append(ring)
            Task { @MainActor [weak self, weak ring] in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, let ring, ring.superlayer != nil else { return }
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 0.3
                grow.toValue = 2.3
                grow.duration = 0.45
                grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1.0
                fade.toValue = 0.0
                fade.duration = 0.45
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ring.add(grow, forKey: "grow")
                ring.add(fade, forKey: "fade")
                try? await Task.sleep(for: .seconds(0.48))
                ring.removeFromSuperlayer()
                self?.forget(ring)
            }
        }
    }

    private func forget(_ layer: CALayer) {
        transient.removeAll { $0 === layer }
    }

    /// Small chevrons drifting the way the wheel turns. Reduce Motion: they show still and fade.
    private func chevrons(at point: CGPoint, direction: HandSign.Direction) {
        guard let root = stage?.layer, let hand else { return }
        // One scroll sends a sign per notch; a wave every moment is enough to read as one scroll.
        let now = CACurrentMediaTime()
        guard now - lastChevrons > 0.16 else { return }
        lastChevrons = now
        let down = direction == .down
        let base = CGPoint(x: point.x + 26, y: point.y + 10)
        let quiet = still
        for index in 0..<3 {
            let chevron = CAShapeLayer()
            let width: CGFloat = 16, height: CGFloat = 9
            chevron.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            chevron.position = base
            let path = CGMutablePath()
            if down {
                path.move(to: CGPoint(x: 0, y: height))
                path.addLine(to: CGPoint(x: width / 2, y: 0))
                path.addLine(to: CGPoint(x: width, y: height))
            } else {
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: width / 2, y: height))
                path.addLine(to: CGPoint(x: width, y: 0))
            }
            chevron.path = path
            chevron.fillColor = nil
            chevron.strokeColor = mint
            chevron.lineWidth = 3
            chevron.lineCap = .round
            chevron.lineJoin = .round
            chevron.shadowColor = mint
            chevron.shadowRadius = 4
            chevron.shadowOpacity = 0.8
            chevron.shadowOffset = .zero
            chevron.opacity = 0
            silent { root.insertSublayer(chevron, below: hand) }
            transient.append(chevron)
            let delay = quiet ? 0 : Double(index) * 0.075
            // y is up: down on screen is negative.
            let travel = down ? -1.0 : 1.0
            Task { @MainActor [weak self, weak chevron] in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, let chevron, chevron.superlayer != nil else { return }
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0.0, 0.95, 0.0]
                fade.keyTimes = [0.0, 0.3, 1.0]
                fade.duration = quiet ? 0.5 : 0.42
                chevron.add(fade, forKey: "fade")
                if !quiet {
                    let drift = CABasicAnimation(keyPath: "transform.translation.y")
                    drift.fromValue = -9.0 * travel
                    drift.toValue = 13.0 * travel
                    drift.duration = 0.42
                    drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    chevron.add(drift, forKey: "drift")
                }
                try? await Task.sleep(for: .seconds(quiet ? 0.54 : 0.48))
                chevron.removeFromSuperlayer()
                self?.forget(chevron)
            }
        }
    }

    // MARK: Her keyboard

    /// Near the bottom of the picture, with the quiet foot below it left to the bar. nil when the picture is too small.
    private func keyGeometry(_ size: CGSize) -> (height: CGFloat, bottom: CGFloat, font: NSFont)? {
        guard size.height > 120, size.width > 160 else { return nil }
        let height = min(38, max(24, size.height * 0.055))
        let foot = HandMotion.freeHeight(size.height)
        let bottom = min(foot, max(height + 6, foot - 16))
        let font = NSFont.systemFont(ofSize: (height * 0.38).rounded(), weight: .semibold)
        return (height, bottom, font)
    }

    /// Key caps that pop up and go down for a shortcut or a special key: "Ctrl", "S".
    private func showKeys(_ caps: [String]) {
        guard let stage, let root = stage.layer, !caps.isEmpty, let geo = keyGeometry(stage.bounds.size) else { return }
        clearKeys()
        clearTyping()
        let size = stage.bounds.size
        let widths: [CGFloat] = caps.map { cap in
            let text = (cap as NSString).size(withAttributes: [.font: geo.font]).width
            return max(geo.height, ceil(text) + 24)
        }
        let gap: CGFloat = 8
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, caps.count - 1))
        var x = ((size.width - total) / 2).rounded()
        let top = geo.bottom - geo.height
        var plan: [(label: String, center: CGPoint, width: CGFloat)] = []
        for (index, cap) in caps.enumerated() {
            // top is measured from the top of the picture; the stage counts y up from the bottom.
            let center = CGPoint(x: x + widths[index] / 2, y: size.height - (top + geo.height / 2))
            plan.append((cap, center, widths[index]))
            x += widths[index] + gap
        }
        let font = geo.font, height = geo.height
        keyPlan = Task { @MainActor [weak self, weak root] in
            // One after the other they go down, a moment apart, and then they stand together: "Ctrl" and "S".
            for (index, item) in plan.enumerated() {
                if index > 0 { try? await Task.sleep(for: .milliseconds(70)) }
                guard let self, let root, !Task.isCancelled, self.stage?.layer === root else { return }
                let cap = self.makeCap(item.label, font: font, width: item.width, height: height, center: item.center)
                self.keyLayers.append(cap)
                self.placeCap(cap, in: root, hidden: !self.still)
                if self.still { continue }
                // Those that came first stay a little longer, so that all leave at the same time.
                let span = 0.86 + 0.07 * Double(plan.count - 1 - index)
                let pop = CAKeyframeAnimation(keyPath: "transform.scale")
                pop.values = [0.55, 1.06, 1.0, 1.0, 0.86]
                pop.keyTimes = [0.0, 0.18, 0.3, 0.72, 1.0]
                let rise = CAKeyframeAnimation(keyPath: "transform.translation.y")
                // y is up: the cap pops up from below, settles, and goes down again.
                rise.values = [-14.0, 2.0, 0.0, 0.0, -12.0]
                rise.keyTimes = [0.0, 0.18, 0.3, 0.72, 1.0]
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0.0, 1.0, 1.0, 0.0]
                fade.keyTimes = [0.0, 0.14, 0.74, 1.0]
                for (key, anim) in [("pop", pop), ("rise", rise), ("fade", fade)] {
                    anim.duration = span
                    cap.add(anim, forKey: key)
                }
            }
            guard let still = self?.still else { return }
            try? await Task.sleep(for: .milliseconds(still ? 560 : 880))
            guard let self, !Task.isCancelled else { return }
            if still {
                // Reduce Motion: the caps simply appear, then fade.
                for cap in self.keyLayers { self.fadeCapOut(cap) }
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
            }
            for cap in self.keyLayers { cap.removeFromSuperlayer() }
            self.keyLayers = []
        }
    }

    /// Puts a key cap into the stage with its starting opacity, without implicit animations.
    /// Layers never cross an isolation boundary through a closure: these run on the main actor with the caller.
    private func placeCap(_ cap: CALayer, in root: CALayer, hidden: Bool) {
        silent {
            root.addSublayer(cap)
            cap.opacity = hidden ? 0 : 1
        }
    }

    /// Reduce Motion: a cap leaves by fading where it stands.
    private func fadeCapOut(_ cap: CALayer) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = 0.15
        silent { cap.opacity = 0 }
        cap.add(fade, forKey: "fade")
    }

    private func makeCap(_ label: String, font: NSFont, width: CGFloat, height: CGFloat, center: CGPoint) -> CALayer {
        let cap = CALayer()
        cap.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        cap.position = center
        cap.cornerRadius = min(10, height * 0.26)
        cap.backgroundColor = CGColor(srgbRed: 0.04, green: 0.14, blue: 0.17, alpha: 0.90)
        cap.borderColor = mint
        cap.borderWidth = 1.5
        cap.shadowColor = mint
        cap.shadowOpacity = 0.5
        cap.shadowRadius = 7
        cap.shadowOffset = .zero
        cap.contentsScale = scale
        let text = CATextLayer()
        text.string = label
        text.font = font
        text.fontSize = font.pointSize
        text.foregroundColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.97)
        text.alignmentMode = .center
        text.isWrapped = false
        text.contentsScale = scale
        let line = ceil(font.ascender - font.descender + font.leading)
        text.bounds = CGRect(x: 0, y: 0, width: width - 10, height: line)
        text.position = CGPoint(x: width / 2, y: height / 2)
        cap.addSublayer(text)
        return cap
    }

    private func clearKeys() {
        keyPlan?.cancel()
        keyPlan = nil
        for layer in keyLayers { layer.removeFromSuperlayer() }
        keyLayers = []
    }

    /// While typing: a small row of blank caps that ripples, with "Typing" beside it. Never the letters.
    private func showTyping(count: Int) {
        guard let stage, let root = stage.layer, let geo = keyGeometry(stage.bounds.size) else { return }
        clearKeys()
        let until = CACurrentMediaTime() + HandMotion.typingTime(count: count)
        if let row = typingRow, row.superlayer === root {
            // Already rippling: it just stays a little longer.
            typingEnd = max(typingEnd, until)
            endTypingLater(row)
            return
        }
        clearTyping()
        typingEnd = until
        let size = stage.bounds.size
        let blanks = 5
        let capW = (geo.height * 0.76).rounded()
        let gap: CGFloat = 7
        let font = NSFont.systemFont(ofSize: (geo.height * 0.38).rounded(), weight: .semibold)
        let label = "Typing"
        let textW = ceil((label as NSString).size(withAttributes: [.font: font]).width)
        let pillW = textW + 24, pillH = (geo.height * 0.72).rounded()
        let rowW = CGFloat(blanks) * capW + CGFloat(blanks - 1) * gap + 12 + pillW
        let originX = ((size.width - rowW) / 2).rounded()
        let quiet = still

        let row = CALayer()
        row.bounds = CGRect(x: 0, y: 0, width: rowW, height: geo.height)
        row.anchorPoint = .zero
        // bottom is measured from the top of the picture; the stage counts y up from the bottom.
        row.position = CGPoint(x: originX, y: size.height - geo.bottom)
        row.contentsScale = scale
        row.opacity = 0
        var blanksLayers: [CALayer] = []
        for index in 0..<blanks {
            let cap = CALayer()
            cap.bounds = CGRect(x: 0, y: 0, width: capW, height: geo.height)
            cap.position = CGPoint(x: CGFloat(index) * (capW + gap) + capW / 2, y: geo.height / 2)
            cap.cornerRadius = min(9, geo.height * 0.26)
            cap.backgroundColor = CGColor(srgbRed: 0.05, green: 0.16, blue: 0.19, alpha: 0.88)
            cap.borderColor = mint.copy(alpha: 0.55) ?? mint
            cap.borderWidth = 1.25
            cap.shadowColor = mint
            cap.shadowOpacity = 0.3
            cap.shadowRadius = 4
            cap.shadowOffset = .zero
            row.addSublayer(cap)
            blanksLayers.append(cap)
        }
        let pill = CALayer()
        pill.bounds = CGRect(x: 0, y: 0, width: pillW, height: pillH)
        pill.position = CGPoint(x: CGFloat(blanks) * capW + CGFloat(blanks - 1) * gap + 12 + pillW / 2, y: geo.height / 2)
        pill.cornerRadius = pillH / 2
        pill.backgroundColor = CGColor(srgbRed: 0.03, green: 0.11, blue: 0.13, alpha: 0.86)
        pill.borderColor = mint.copy(alpha: 0.45) ?? mint
        pill.borderWidth = 1
        row.addSublayer(pill)
        let word = CATextLayer()
        word.string = label
        word.font = font
        word.fontSize = font.pointSize
        word.foregroundColor = mint
        word.alignmentMode = .center
        word.isWrapped = false
        word.contentsScale = scale
        let line = ceil(font.ascender - font.descender + font.leading)
        word.bounds = CGRect(x: 0, y: 0, width: textW + 2, height: line)
        word.position = CGPoint(x: pillW / 2, y: pillH / 2)
        pill.addSublayer(word)

        silent {
            root.addSublayer(row)
            row.opacity = 1
        }
        // Stagger the ripple once the row is in the tree, in the layers' own time.
        if !quiet {
            let base = row.convertTime(CACurrentMediaTime(), from: nil)
            for (index, cap) in blanksLayers.enumerated() {
                let bob = CAKeyframeAnimation(keyPath: "transform.translation.y")
                // y is up: the blank caps bob up a little.
                bob.values = [0.0, 7.0, 0.0]
                bob.keyTimes = [0.0, 0.5, 1.0]
                bob.duration = 0.62
                bob.repeatCount = .infinity
                bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bob.beginTime = base + Double(index) * 0.085
                cap.add(bob, forKey: "bob")
            }
        }
        typingRow = row
        if !quiet {
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0.0
            fadeIn.toValue = 1.0
            fadeIn.duration = 0.15
            row.add(fadeIn, forKey: "in")
        }
        endTypingLater(row)
    }

    /// Takes the typing row away once no typing sign has come for its time.
    private func endTypingLater(_ row: CALayer) {
        typingTask?.cancel()
        typingTask = Task { @MainActor [weak self, weak row] in
            guard let self, let row else { return }
            while !Task.isCancelled {
                let left = self.typingEnd - CACurrentMediaTime()
                if left <= 0 { break }
                try? await Task.sleep(for: .seconds(min(left, 0.25)))
            }
            guard !Task.isCancelled, self.typingRow === row else { return }
            self.fadeRowOut(row)
            try? await Task.sleep(for: .milliseconds(170))
            guard !Task.isCancelled else { return }
            row.removeFromSuperlayer()
            if self.typingRow === row {
                self.typingRow = nil
                self.typingEnd = 0
            }
        }
    }

    private func fadeRowOut(_ row: CALayer) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = 0.16
        silent { row.opacity = 0 }
        row.add(fade, forKey: "out")
    }

    private func clearTyping() {
        typingTask?.cancel()
        typingTask = nil
        typingRow?.removeFromSuperlayer()
        typingRow = nil
        typingEnd = 0
    }

    // MARK: The "Show me" ring

    private func buildGuide(scale: CGFloat) {
        guard let root = stage?.layer, let guide else { return }
        let size = stage?.bounds.size ?? .zero
        let holder = CALayer()
        holder.bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        holder.anchorPoint = .zero
        holder.position = .zero
        holder.contentsScale = scale
        // Measured from the top left as the sign says, kept 20 points inside the picture.
        let fromTop = min(max(guide.point.y * size.height, 20), max(20, size.height - 20))
        let at = CGPoint(x: guide.point.x * size.width, y: size.height - fromTop)
        let circle = CGPath(ellipseIn: CGRect(x: 3, y: 3, width: 48, height: 48), transform: nil)
        let outer = CAShapeLayer()
        outer.bounds = CGRect(x: 0, y: 0, width: 54, height: 54)
        outer.position = at
        outer.path = circle
        outer.fillColor = nil
        outer.strokeColor = CGColor(gray: 0, alpha: 0.45)
        outer.lineWidth = 6
        holder.addSublayer(outer)
        let ring = CAShapeLayer()
        ring.bounds = outer.bounds
        ring.position = at
        ring.path = circle
        ring.fillColor = nil
        ring.strokeColor = mint
        ring.lineWidth = 3
        holder.addSublayer(ring)
        if !still {
            let wave = CAShapeLayer()
            wave.bounds = outer.bounds
            wave.position = at
            wave.path = CGPath(ellipseIn: CGRect(x: 4, y: 4, width: 46, height: 46), transform: nil)
            wave.fillColor = nil
            wave.strokeColor = mint
            wave.lineWidth = 2
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 1.0
            grow.toValue = 1.8
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.9, 0.0]
            fade.keyTimes = [0.0, 1.0]
            let group = CAAnimationGroup()
            group.animations = [grow, fade]
            group.duration = 1.4
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            wave.add(group, forKey: "wave")
            holder.addSublayer(wave)
        }
        // Label capsule beside the ring, on the inside of the picture.
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let textW = ceil((guide.label as NSString).size(withAttributes: [.font: font]).width)
        let line = ceil(font.ascender - font.descender + font.leading)
        let pillW = textW + 24, pillH = line + 14
        let left = at.x > size.width - 200
        let wanted = left ? at.x - 39 - pillW / 2 : at.x + 39 + pillW / 2
        let center = CGPoint(
            x: min(max(wanted, pillW / 2 + 4), max(pillW / 2 + 4, size.width - pillW / 2 - 4)),
            y: size.height - min(max(fromTop, pillH / 2 + 4), max(pillH / 2 + 4, size.height - pillH / 2 - 4))
        )
        let pill = CALayer()
        pill.bounds = CGRect(x: 0, y: 0, width: pillW, height: pillH)
        pill.position = center
        pill.cornerRadius = pillH / 2
        pill.backgroundColor = CGColor(gray: 0, alpha: 0.78)
        holder.addSublayer(pill)
        let text = CATextLayer()
        text.string = guide.label
        text.font = font
        text.fontSize = 14
        text.foregroundColor = CGColor(gray: 1, alpha: 1)
        text.alignmentMode = .center
        text.isWrapped = false
        text.contentsScale = scale
        text.bounds = CGRect(x: 0, y: 0, width: textW + 2, height: line)
        text.position = CGPoint(x: pillW / 2, y: pillH / 2)
        pill.addSublayer(text)
        silent { root.addSublayer(holder) }
        guideLayer = holder
    }
}

/// The one overlay window: it never takes a click, a key or focus, and VoiceOver skips it.
private final class HandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
}

/// The picture-sized view her hands are drawn in, in AppKit's ordinary coordinates (y up from the bottom left).
private final class StageView: NSView {
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
