import AppKit
import SceneKit

/// The room: a television, a console, and the cartridge that goes into it.
@MainActor
final class InstallerStage {
    static let hoverY: CGFloat = 2.72
    static let seatY: CGFloat = 1.02
    private static let eye = SCNVector3(0, 2.95, 12.3)

    let scene = SCNScene()
    let camera = SCNNode()
    let cartridge = SCNNode()
    let tv = TVScreen()

    private let picture = SCNMaterial()
    private let glow = SCNNode()
    private let led = SCNMaterial()
    private let trim = SCNMaterial()
    private let slotLight = SCNNode()
    private let halo = SCNMaterial()
    private var clouds: [SCNNode] = []
    private var time: CGFloat = 0
    private var power: CGFloat = 0
    private var isOn = false

    private let teal = NSColor(srgbRed: 0.28, green: 0.86, blue: 0.77, alpha: 1)
    private let amber = NSColor(srgbRed: 1.00, green: 0.70, blue: 0.28, alpha: 1)

    init(icon: NSImage) {
        scene.background.contents = NSColor(srgbRed: 0.018, green: 0.035, blue: 0.042, alpha: 1)
        scene.lightingEnvironment.contents = Self.softbox()
        scene.lightingEnvironment.intensity = 1.1
        scene.fogColor = NSColor(srgbRed: 0.018, green: 0.035, blue: 0.042, alpha: 1)
        scene.fogStartDistance = 15
        scene.fogEndDistance = 34
        buildRoom()
        buildTelevision()
        buildConsole()
        buildCartridge(icon)
        buildClouds()
        buildCamera()
        step(0)
    }

    // MARK: Movement

    /// `pull` is where the pointer is, -1 to 1 both ways: the room leans a little with it.
    func step(_ dt: CGFloat, pull: CGPoint = .zero, floats: Bool = true) {
        time += dt
        tv.step(dt)
        picture.emission.contents = tv.image()
        if floats {
            cartridge.position.y = Self.hoverY + sin(time * 1.7) * 0.07
            cartridge.eulerAngles = SCNVector3(-0.05 + pull.y * 0.10, pull.x * 0.38 + sin(time * 0.9) * 0.10, sin(time * 1.3) * 0.02)
        }
        camera.position.x += (pull.x * 0.55 - camera.position.x) * min(1, dt * 3)
        for (index, cloud) in clouds.enumerated() {
            cloud.position.x += dt * (0.10 + CGFloat(index % 3) * 0.05)
            if cloud.position.x > 13 { cloud.position.x = -13 }
            cloud.position.y += sin(time * 0.6 + CGFloat(index)) * dt * 0.05
        }
        power += ((isOn ? 1 : 0) - power) * min(1, dt * 4)
        let beat = 0.88 + 0.12 * sin(time * 3)
        led.emission.contents = isOn ? teal : amber.withAlphaComponent(0.9)
        led.emission.intensity = isOn ? 3 : 1.2 + sin(time * 2.4)
        trim.emission.intensity = 0.06 + 2.2 * power * beat
        slotLight.light?.intensity = isOn ? 42 * power * beat : 26 + 16 * sin(time * 2.4)
        slotLight.light?.color = isOn ? teal : amber
        halo.emission.intensity = 0.5 + 0.7 * power
        glow.light?.intensity = 420 + 520 * power * beat
    }

    /// 0 is hovering, 1 is all the way in.
    func setInserted(_ part: CGFloat) {
        cartridge.position.y = Self.hoverY + (Self.seatY - Self.hoverY) * part
        cartridge.eulerAngles = SCNVector3(-0.05 * (1 - part), cartridge.eulerAngles.y * (1 - part), 0)
    }

    func switchOn() {
        isOn = true
        guard let still = camera.camera else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        still.colorFringeIntensity = 1.6
        still.colorFringeStrength = 1.2
        SCNTransaction.commit()
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.9
        still.colorFringeIntensity = 0
        SCNTransaction.commit()
        scene.rootNode.addChildNode(sparks(at: SCNVector3(0, 1.05, 1.5)))
        cartridge.runAction(.sequence([.moveBy(x: 0, y: -0.07, z: 0, duration: 0.05), .moveBy(x: 0, y: 0.07, z: 0, duration: 0.16)]))
    }

    /// Closer to the television while it loads, and right through its glass at the end.
    func look(at show: Look, seconds: TimeInterval) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = seconds
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.2, 1)
        switch show {
        case .room: camera.position = Self.eye; camera.eulerAngles.x = -0.045
        case .television: camera.position = SCNVector3(0, 3.25, 7.4); camera.eulerAngles.x = -0.015
        case .inside: camera.position = SCNVector3(0, 3.32, 0.2); camera.eulerAngles.x = 0
        }
        SCNTransaction.commit()
    }

    enum Look { case room, television, inside }

    func celebrate() {
        for x in [-3.6, 3.6] as [CGFloat] {
            let party = sparks(at: SCNVector3(x, 0.6, 0.6))
            party.particleSystems?.first?.birthRate = 700
            party.particleSystems?.first?.particleVelocity = 8
            scene.rootNode.addChildNode(party)
        }
    }

    // MARK: Building

    private func plastic(_ white: CGFloat, rough: CGFloat = 0.42, metal: CGFloat = 0.1) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(srgbRed: white * 0.88, green: white, blue: white * 1.02, alpha: 1)
        material.roughness.contents = rough
        material.metalness.contents = metal
        return material
    }

    private func light(_ material: SCNMaterial, _ color: NSColor, _ strength: CGFloat) {
        material.lightingModel = .constant
        material.diffuse.contents = NSColor.black
        material.emission.contents = color
        material.emission.intensity = strength
    }

    @discardableResult
    private func box(_ size: (CGFloat, CGFloat, CGFloat), at place: SCNVector3, round: CGFloat = 0.06, _ material: SCNMaterial, in parent: SCNNode? = nil) -> SCNNode {
        let shape = SCNBox(width: size.0, height: size.1, length: size.2, chamferRadius: round)
        shape.chamferSegmentCount = 8
        shape.materials = [material]
        let node = SCNNode(geometry: shape)
        node.position = place
        (parent ?? scene.rootNode).addChildNode(node)
        return node
    }

    private func buildRoom() {
        let floor = SCNFloor()
        floor.reflectivity = 0.22
        floor.reflectionFalloffEnd = 5
        floor.reflectionResolutionScaleFactor = 0.6
        let material = plastic(0.035, rough: 0.35)
        floor.materials = [material]
        scene.rootNode.addChildNode(SCNNode(geometry: floor))

        // Light on the wall behind the television
        let wall = SCNPlane(width: 22, height: 15)
        light(halo, teal, 0.5)
        halo.emission.contents = Self.radial(teal)
        halo.blendMode = .add
        halo.writesToDepthBuffer = false
        wall.materials = [halo]
        let node = SCNNode(geometry: wall)
        node.position = SCNVector3(0, 3.6, -5.2)
        scene.rootNode.addChildNode(node)

        let dust = SCNParticleSystem()
        dust.birthRate = 9
        dust.particleLifeSpan = 9
        dust.particleSize = 0.018
        dust.particleColor = teal
        dust.particleVelocity = 0.12
        dust.particleVelocityVariation = 0.12
        dust.spreadingAngle = 180
        dust.emitterShape = SCNBox(width: 13, height: 6, length: 6, chamferRadius: 0)
        dust.blendMode = .additive
        dust.warmupDuration = 8
        let air = SCNNode()
        air.position = SCNVector3(0, 3, 1.5)
        air.addParticleSystem(dust)
        scene.rootNode.addChildNode(air)

        let lamp = SCNNode()
        lamp.light = SCNLight()
        lamp.light?.type = .spot
        lamp.light?.intensity = 900
        lamp.light?.color = NSColor(srgbRed: 0.86, green: 0.96, blue: 1, alpha: 1)
        lamp.light?.spotInnerAngle = 24
        lamp.light?.spotOuterAngle = 62
        lamp.light?.castsShadow = true
        lamp.light?.shadowRadius = 9
        lamp.light?.shadowSampleCount = 24
        lamp.light?.shadowMapSize = CGSize(width: 2048, height: 2048)
        lamp.light?.shadowColor = NSColor(white: 0, alpha: 0.75)
        lamp.position = SCNVector3(-4.5, 9.5, 8.5)
        lamp.look(at: SCNVector3(0, 1.4, 0))
        scene.rootNode.addChildNode(lamp)

        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .omni
        rim.light?.intensity = 520
        rim.light?.color = amber
        rim.position = SCNVector3(6.5, 4.2, 3.5)
        scene.rootNode.addChildNode(rim)
    }

    private func buildTelevision() {
        let set = SCNNode()
        set.position = SCNVector3(0, 0, -2.3)
        scene.rootNode.addChildNode(set)
        box((8.6, 0.62, 2.6), at: SCNVector3(0, 0.31, 0), round: 0.08, plastic(0.075, rough: 0.55), in: set)

        let shell = plastic(0.13, rough: 0.5)
        box((6.9, 5.05, 1.7), at: SCNVector3(0, 3.2, 0), round: 0.32, shell, in: set)
        box((5.4, 4.0, 1.2), at: SCNVector3(0, 3.2, -1.1), round: 0.4, shell, in: set)
        box((6.1, 4.2, 0.12), at: SCNVector3(-0.0, 3.36, 0.83), round: 0.06, plastic(0.02, rough: 0.25), in: set)

        let screen = SCNPlane(width: 5.44, height: 3.86)
        screen.cornerRadius = 0.34
        light(picture, .black, 1.05)
        picture.emission.magnificationFilter = .nearest
        picture.emission.minificationFilter = .linear
        screen.materials = [picture]
        let glass = SCNNode(geometry: screen)
        glass.position = SCNVector3(0, 3.36, 0.90)
        set.addChildNode(glass)

        // The dark lines between the rows, as an old tube has them
        let rows = SCNPlane(width: 5.44, height: 3.86)
        rows.cornerRadius = 0.34
        let lines = SCNMaterial()
        lines.lightingModel = .constant
        lines.diffuse.contents = Self.scanline()
        lines.diffuse.wrapT = .repeat
        lines.diffuse.contentsTransform = SCNMatrix4MakeScale(1, 120, 1)
        lines.diffuse.mipFilter = .linear
        lines.writesToDepthBuffer = false
        rows.materials = [lines]
        let rowsNode = SCNNode(geometry: rows)
        rowsNode.position = SCNVector3(0, 3.36, 0.905)
        set.addChildNode(rowsNode)

        for index in 0..<2 {
            let knob = SCNCylinder(radius: 0.13, height: 0.14)
            knob.materials = [plastic(0.4, rough: 0.3, metal: 0.8)]
            let node = SCNNode(geometry: knob)
            node.eulerAngles.x = .pi / 2
            node.position = SCNVector3(2.45 + CGFloat(index) * 0.45, 0.98, 0.9)
            set.addChildNode(node)
        }
        for side in [-1, 1] as [CGFloat] {
            let rod = SCNCylinder(radius: 0.028, height: 1.9)
            rod.materials = [plastic(0.6, rough: 0.25, metal: 0.9)]
            let node = SCNNode(geometry: rod)
            node.position = SCNVector3(side * 0.62, 6.5, -0.3)
            node.eulerAngles.z = -side * 0.55
            set.addChildNode(node)
        }

        glow.light = SCNLight()
        glow.light?.type = .omni
        glow.light?.color = teal
        glow.light?.attenuationStartDistance = 1
        glow.light?.attenuationEndDistance = 11
        glow.position = SCNVector3(0, 3.2, 0.6)
        scene.rootNode.addChildNode(glow)
    }

    private func buildConsole() {
        let set = SCNNode()
        set.position = SCNVector3(0, 0, 1.5)
        scene.rootNode.addChildNode(set)
        let body = plastic(0.17, rough: 0.38)
        box((5.0, 0.62, 2.7), at: SCNVector3(0, 0.40, 0), round: 0.14, body, in: set)
        box((4.7, 0.16, 2.4), at: SCNVector3(0, 0.08, 0), round: 0.06, plastic(0.04), in: set)
        // The hump with the slot: two halves with a gap for the cartridge
        for side in [-1, 1] as [CGFloat] {
            box((2.5, 0.26, 0.42), at: SCNVector3(0, 0.80, side * 0.44), round: 0.08, body, in: set)
            box((0.32, 0.26, 1.30), at: SCNVector3(side * 1.12, 0.80, 0), round: 0.08, body, in: set)
        }
        box((1.95, 0.02, 0.48), at: SCNVector3(0, 0.715, 0), round: 0, plastic(0.005, rough: 0.9), in: set)
        for index in 0..<7 {
            for side in [-1, 1] as [CGFloat] {
                box((0.07, 0.04, 1.5), at: SCNVector3(side * (1.55 + CGFloat(index) * 0.12), 0.715, 0), round: 0.015, plastic(0.05), in: set)
            }
        }
        light(trim, teal, 0.05)
        box((5.02, 0.035, 2.72), at: SCNVector3(0, 0.36, 0), round: 0.01, trim, in: set)

        light(led, amber, 1)
        box((0.26, 0.07, 0.05), at: SCNVector3(-2.0, 0.55, 1.35), round: 0.02, led, in: set)
        for index in 0..<2 {
            box((0.62, 0.20, 0.06), at: SCNVector3(0.95 + CGFloat(index) * 0.85, 0.53, 1.34), round: 0.05, plastic(0.02, rough: 0.7), in: set)
        }
        let name = SCNText(string: "ANTCLOUD", extrusionDepth: 1)
        name.font = .systemFont(ofSize: 12, weight: .heavy)
        name.flatness = 0.1
        name.materials = [plastic(0.75, rough: 0.3, metal: 0.7)]
        let sign = SCNNode(geometry: name)
        sign.scale = SCNVector3(0.016, 0.016, 0.016)
        sign.position = SCNVector3(-1.72, 0.44, 1.345)
        set.addChildNode(sign)

        slotLight.light = SCNLight()
        slotLight.light?.type = .omni
        slotLight.light?.attenuationEndDistance = 3.4
        slotLight.position = SCNVector3(0, 1.25, 1.9)
        scene.rootNode.addChildNode(slotLight)
    }

    private func buildCartridge(_ icon: NSImage) {
        let shell = plastic(0.24, rough: 0.34, metal: 0.15)
        shell.diffuse.contents = NSColor(srgbRed: 0.07, green: 0.30, blue: 0.29, alpha: 1)
        box((1.80, 1.62, 0.34), at: SCNVector3(0, 0.12, 0), round: 0.09, shell, in: cartridge)
        box((1.50, 0.50, 0.26), at: SCNVector3(0, -0.76, 0), round: 0.03, shell, in: cartridge)
        for index in 0..<5 {
            box((1.82, 0.028, 0.36), at: SCNVector3(0, 0.66 + CGFloat(index) * 0.055, 0), round: 0.01, plastic(0.06), in: cartridge)
        }
        let gold = SCNMaterial()
        gold.lightingModel = .physicallyBased
        gold.diffuse.contents = NSColor(srgbRed: 1, green: 0.74, blue: 0.34, alpha: 1)
        gold.metalness.contents = 1
        gold.roughness.contents = 0.22
        for index in 0..<9 {
            box((0.085, 0.22, 0.27), at: SCNVector3(-0.56 + CGFloat(index) * 0.14, -0.90, 0), round: 0.01, gold, in: cartridge)
        }
        let label = SCNPlane(width: 1.48, height: 1.12)
        label.cornerRadius = 0.07
        let print = SCNMaterial()
        print.lightingModel = .physicallyBased
        print.diffuse.contents = Self.label(icon)
        print.diffuse.mipFilter = .linear
        print.diffuse.maxAnisotropy = 8
        print.emission.contents = print.diffuse.contents
        print.emission.intensity = 0.10
        print.roughness.contents = 0.28
        label.materials = [print]
        let node = SCNNode(geometry: label)
        node.position = SCNVector3(0, -0.03, 0.176)
        cartridge.addChildNode(node)
        cartridge.position = SCNVector3(0, Self.hoverY, 1.5)
        cartridge.name = "cartridge"
        scene.rootNode.addChildNode(cartridge)
    }

    /// Clouds made of blocks: this is a cloud PC, and a game.
    private func buildClouds() {
        let white = plastic(0.62, rough: 0.9, metal: 0)
        let places: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(-6.6, 5.3, -4, 0.8), (6.8, 6.0, -4.6, 0.95), (-9.6, 3.4, -5, 0.7), (9.0, 3.6, -4.4, 0.6), (-3.2, 7.2, -5.4, 0.6)]
        for (x, y, z, size) in places {
            let cloud = SCNNode()
            for (dx, dy, wide, tall) in [(0, 0, 2.6, 0.5), (-0.1, 0.45, 1.9, 0.45), (0.2, 0.85, 1.0, 0.4)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                box((wide, tall, 0.9), at: SCNVector3(dx, dy, 0), round: 0.02, white, in: cloud)
            }
            cloud.position = SCNVector3(x, y, z)
            cloud.scale = SCNVector3(size, size, size)
            scene.rootNode.addChildNode(cloud)
            clouds.append(cloud)
        }
    }

    private func buildCamera() {
        let lens = SCNCamera()
        lens.fieldOfView = 40
        lens.zNear = 0.05
        lens.zFar = 60
        lens.wantsHDR = true
        lens.wantsExposureAdaptation = false
        lens.bloomIntensity = 0.75
        lens.bloomThreshold = 0.75
        lens.bloomBlurRadius = 14
        lens.vignettingIntensity = 0.7
        lens.vignettingPower = 0.8
        lens.contrast = 0.12
        lens.saturation = 1.08
        camera.camera = lens
        camera.position = Self.eye
        camera.eulerAngles.x = -0.045
        scene.rootNode.addChildNode(camera)
    }

    private func sparks(at place: SCNVector3) -> SCNNode {
        let system = SCNParticleSystem()
        system.birthRate = 620
        system.emissionDuration = 0.14
        system.loops = false
        system.particleLifeSpan = 0.8
        system.particleLifeSpanVariation = 0.5
        system.particleSize = 0.028
        system.particleVelocity = 5.5
        system.particleVelocityVariation = 3
        system.emittingDirection = SCNVector3(0, 1, 0.15)
        system.spreadingAngle = 62
        system.acceleration = SCNVector3(0, -9, 0)
        system.particleColor = teal
        system.particleColorVariation = SCNVector4(0.35, 0.1, 0.2, 0)
        system.blendMode = .additive
        let node = SCNNode()
        node.position = place
        node.addParticleSystem(system)
        node.runAction(.sequence([.wait(duration: 3), .removeFromParentNode()]))
        return node
    }

    // MARK: Pictures

    private static func draw(_ width: Int, _ height: Int, _ body: (NSRect) -> Void) -> CGImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        body(NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    private static func label(_ icon: NSImage) -> CGImage {
        draw(1036, 784) { all in
            NSGradient(colors: [NSColor(srgbRed: 0.03, green: 0.10, blue: 0.12, alpha: 1), NSColor(srgbRed: 0.06, green: 0.34, blue: 0.33, alpha: 1)])!.draw(in: all, angle: 60)
            NSColor(srgbRed: 0.36, green: 0.89, blue: 0.80, alpha: 0.12).setFill()
            for index in 0..<16 { NSRect(x: 0, y: index * 52, width: 1036, height: 3).fill() }
            icon.draw(in: NSRect(x: 338, y: 300, width: 360, height: 360))
            let center = NSMutableParagraphStyle()
            center.alignment = .center
            func write(_ string: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor, spacing: CGFloat) {
                (string as NSString).draw(in: NSRect(x: 0, y: y, width: 1036, height: size * 1.4), withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .kern: spacing, .paragraphStyle: center,
                ])
            }
            write("ANTCLOUD", y: 150, size: 118, weight: .heavy, color: .white, spacing: 14)
            write("1 PLAYER    CLOUD PC", y: 80, size: 42, weight: .semibold, color: NSColor(srgbRed: 0.36, green: 0.89, blue: 0.80, alpha: 1), spacing: 8)
            NSColor(srgbRed: 1, green: 0.70, blue: 0.28, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 1036, height: 34).fill()
            NSRect(x: 0, y: 750, width: 1036, height: 34).fill()
        }
    }

    private static func radial(_ color: NSColor) -> CGImage {
        draw(512, 512) { all in
            NSColor.black.setFill()
            all.fill()
            NSGradient(colors: [color.blended(withFraction: 0.45, of: .black)!, color.blended(withFraction: 0.86, of: .black)!, .black], atLocations: [0, 0.45, 1], colorSpace: .sRGB)!
                .draw(in: all, relativeCenterPosition: .zero)
        }
    }

    private static func scanline() -> CGImage {
        draw(1, 4) { _ in
            NSColor(white: 0, alpha: 0.26).setFill()
            NSRect(x: 0, y: 0, width: 1, height: 2).fill()
        }
    }

    /// What shiny parts reflect: a soft light above and a little teal below.
    private static func softbox() -> CGImage {
        draw(512, 256) { all in
            NSGradient(colors: [NSColor(srgbRed: 0.02, green: 0.10, blue: 0.10, alpha: 1), NSColor(white: 0.05, alpha: 1), NSColor(white: 0.20, alpha: 1)])!.draw(in: all, angle: 90)
            NSColor(white: 0.95, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 60, y: 178, width: 150, height: 34), xRadius: 12, yRadius: 12).fill()
            NSColor(srgbRed: 1, green: 0.72, blue: 0.4, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 360, y: 150, width: 60, height: 40), xRadius: 12, yRadius: 12).fill()
        }
    }
}
