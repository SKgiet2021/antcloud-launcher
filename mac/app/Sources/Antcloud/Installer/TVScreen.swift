import AppKit

/// What the old television shows, drawn in 320 x 240 real pixels.
@MainActor
final class TVScreen {
    enum Show: Equatable {
        case insert
        case level
        case ready(coins: Int)
        case message([String])
    }

    static let width = 320, height = 240
    private static let levelLength: CGFloat = 1500
    private static let antX: CGFloat = 86
    private static let ground: CGFloat = 52

    var show: Show = .insert
    /// How far the ant is, 0 to 1. Follows the real copy.
    var progress: CGFloat = 0
    private(set) var coins = 0

    private let context: CGContext
    private var time: CGFloat = 0
    private var height: CGFloat = 0
    private var speed: CGFloat = 0
    private var taken: Set<Int> = []
    private var sparks: [(x: CGFloat, y: CGFloat, dx: CGFloat, dy: CGFloat, life: CGFloat)] = []

    private static let crates: [CGFloat] = [230, 390, 412, 590, 760, 782, 960, 1130, 1300]
    private static let coinSpots: [(CGFloat, CGFloat)] = [
        (180, 14), (200, 14), (238, 46), (320, 14), (340, 14), (408, 50), (500, 14), (520, 30), (540, 14), (598, 46),
        (690, 14), (710, 14), (779, 50), (880, 30), (900, 14), (968, 46), (1050, 14), (1070, 30), (1138, 46), (1220, 14), (1308, 46), (1400, 14),
    ]
    private static let ant = [
        ["............#..#", "...........#..#.", "..###......####.", ".#####.##.######", ".########.###o##", "..###..##..####.", "...#..#..#......", "..#...#...#....."],
        ["...........#..#.", "............#..#", "..###......####.", ".#####.##.######", ".########.###o##", "..###..##..####.", "....#.#.#.......", "...#..#..#......"],
    ]

    private let teal = NSColor(srgbRed: 0.36, green: 0.89, blue: 0.80, alpha: 1)
    private let amber = NSColor(srgbRed: 1.00, green: 0.74, blue: 0.32, alpha: 1)
    private let paper = NSColor(srgbRed: 0.90, green: 0.98, blue: 0.96, alpha: 1)

    var onCoin: (() -> Void)?
    var onJump: (() -> Void)?

    init() {
        context = CGContext(data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setShouldAntialias(false)
        context.setAllowsFontSmoothing(false)
        context.interpolationQuality = .none
    }

    func jump() {
        guard show == .level, height == 0 else { return }
        speed = 205
        onJump?()
    }

    func step(_ dt: CGFloat) {
        time += dt
        if show == .level {
            let world = progress * Self.levelLength
            // Nobody can lose here: the ant looks out for itself.
            if height == 0, Self.crates.contains(where: { $0 - world > 0 && $0 - world < 30 }) { jump() }
            speed -= 560 * dt
            height = max(0, height + speed * dt)
            if height == 0 { speed = max(0, speed) }
            for (index, spot) in Self.coinSpots.enumerated() where !taken.contains(index) {
                if abs(spot.0 - world) < 12, abs(spot.1 - height - 8) < 20 {
                    taken.insert(index)
                    coins += 1
                    burst(x: Self.antX + 8, y: Self.ground + spot.1)
                    onCoin?()
                }
            }
        }
        if case .ready = show, Int(time * 60) % 26 == 0 {
            burst(x: .random(in: 40...280), y: .random(in: 90...210), count: 14)
        }
        sparks = sparks.compactMap { spark in
            let left = spark.life - dt
            return left > 0 ? (spark.x + spark.dx * dt, spark.y + spark.dy * dt, spark.dx, spark.dy - 160 * dt, left) : nil
        }
    }

    private func burst(x: CGFloat, y: CGFloat, count: Int = 6) {
        for _ in 0..<count {
            sparks.append((x, y, .random(in: -70...70), .random(in: 10...110), .random(in: 0.25...0.7)))
        }
    }

    // MARK: Drawing

    func image() -> CGImage {
        fill(NSColor(srgbRed: 0.02, green: 0.07, blue: 0.08, alpha: 1), 0, 0, 320, 240)
        stars()
        switch show {
        case .insert: drawInsert()
        case .level: drawLevel()
        case .ready(let coins): drawReady(coins)
        case .message(let lines): drawMessage(lines)
        }
        for spark in sparks { fill(spark.life > 0.3 ? amber : teal, spark.x, spark.y, 2, 2) }
        return context.makeImage()!
    }

    private func drawInsert() {
        text("INSERT", y: 202, scale: 3, color: paper)
        text("CARTRIDGE", y: 174, scale: 3, color: teal)
        guard Int(time * 2) % 2 == 0 else { return }
        for row in 0..<4 { fill(amber, 160 - CGFloat(4 - row) * 5, 24 + CGFloat(row) * 5, CGFloat(4 - row) * 10, 5) }
    }

    private func drawLevel() {
        let world = progress * Self.levelLength
        for index in 0..<9 { cloud(x: CGFloat(index) * 120 - (world * 0.25).truncatingRemainder(dividingBy: 120) - 40, y: 118 + CGFloat(index * 37 % 60), size: 1, alpha: 0.16) }
        for index in 0..<14 {
            let x = CGFloat(index) * 34 - (world * 0.5).truncatingRemainder(dividingBy: 34) - 30
            let tall = CGFloat((index + Int(world * 0.5 / 34)) * 53 % 40) + 14
            fill(NSColor(srgbRed: 0.05, green: 0.17, blue: 0.18, alpha: 1), x, Self.ground - 2, 24, tall)
        }
        fill(teal.withAlphaComponent(0.85), 0, Self.ground - 4, 320, 3)
        fill(NSColor(srgbRed: 0.05, green: 0.22, blue: 0.22, alpha: 1), 0, 0, 320, Self.ground - 4)
        for index in 0..<24 { fill(teal.withAlphaComponent(0.25), CGFloat(index) * 16 - world.truncatingRemainder(dividingBy: 16), Self.ground - 12, 8, 3) }

        for crate in Self.crates {
            let x = Self.antX + crate - world
            guard x > -30, x < 330 else { continue }
            fill(amber, x, Self.ground, 16, 16)
            fill(NSColor(srgbRed: 0.45, green: 0.28, blue: 0.08, alpha: 1), x + 2, Self.ground + 2, 12, 12)
            fill(amber, x + 6, Self.ground + 6, 4, 4)
        }
        for (index, spot) in Self.coinSpots.enumerated() where !taken.contains(index) {
            let x = Self.antX + spot.0 - world
            guard x > -10, x < 330 else { continue }
            let thin = [6, 4, 2, 4][Int(time * 8 + CGFloat(index)) % 4]
            fill(amber, x + 4 - CGFloat(thin) / 2, Self.ground + spot.1, CGFloat(thin), 8)
        }
        let goal = Self.antX + Self.levelLength - world
        if goal < 380 {
            cloud(x: goal + 10, y: Self.ground + 4, size: 2.4, alpha: 1)
            fill(paper, goal + 44, Self.ground + 44, 2, 44)
            fill(teal, goal + 46, Self.ground + 70 + (Int(time * 6) % 2 == 0 ? 0 : 1), 26, 16)
        }
        sprite(Self.ant[height > 0 ? 0 : Int(time * 12) % 2], x: Self.antX - 14, y: Self.ground + height, scale: 2)

        text("COINS \(coins)", x: 12, y: 214, scale: 1, color: amber)
        text("\(Int(progress * 100))%", x: 274, y: 214, scale: 1, color: paper)
        for block in 0..<20 {
            fill(CGFloat(block) / 20 < progress ? teal : teal.withAlphaComponent(0.18), 60 + CGFloat(block) * 10, 14, 8, 12)
        }
        text("SPACE = JUMP", y: 31, scale: 1, color: paper.withAlphaComponent(0.75))
    }

    private func drawReady(_ coins: Int) {
        cloud(x: 108, y: 92, size: 3.2, alpha: 0.9)
        sprite(Self.ant[Int(time * 3) % 2], x: 136, y: 128 + abs(sin(time * 5)) * 8, scale: 3)
        text("LEVEL CLEAR", y: 200, scale: 3, color: teal)
        text(coins == Self.coinSpots.count ? "ALL \(coins) COINS. PERFECT!" : "COINS \(coins) OF \(Self.coinSpots.count)", y: 76, scale: 1, color: amber)
        if Int(time * 2.4) % 3 != 0 { text("PRESS START", y: 34, scale: 3, color: paper) }
    }

    private func drawMessage(_ lines: [String]) {
        text("PAUSED", y: 192, scale: 3, color: amber)
        for (index, line) in lines.enumerated() { text(line, y: 150 - CGFloat(index) * 18, scale: 1, color: paper) }
        if Int(time * 2) % 2 == 0 { text("SPACE = TRY AGAIN", y: 30, scale: 1, color: teal) }
    }

    private func stars() {
        for index in 0..<46 {
            let x = CGFloat(index * 73 % 320), y = CGFloat(index * 131 % 180) + 60
            let blink = (sin(time * (1 + CGFloat(index % 5) * 0.4) + CGFloat(index)) + 1) / 2
            fill(paper.withAlphaComponent(0.12 + 0.4 * blink), x, y, 1, 1)
        }
    }

    private func cloud(x: CGFloat, y: CGFloat, size: CGFloat, alpha: CGFloat) {
        let color = paper.withAlphaComponent(alpha)
        for part in [(0.0, 0.0, 32.0, 6.0), (4.0, 6.0, 24.0, 5.0), (9.0, 11.0, 13.0, 4.0)] {
            fill(color, (x + part.0 * size).rounded(), (y + part.1 * size).rounded(), (part.2 * size).rounded(), (part.3 * size).rounded())
        }
    }

    private func sprite(_ rows: [String], x: CGFloat, y: CGFloat, scale: CGFloat) {
        for (row, line) in rows.enumerated() {
            for (column, mark) in line.enumerated() where mark != "." {
                fill(mark == "o" ? .black : teal, (x + CGFloat(column) * scale).rounded(), (y + CGFloat(rows.count - 1 - row) * scale).rounded(), scale, scale)
            }
        }
    }

    private func fill(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height))
    }

    /// Monaco at 10 points is drawn pixel by pixel, so enlarging it gives game letters.
    private func text(_ string: String, x: CGFloat? = nil, y: CGFloat, scale: CGFloat, color: NSColor) {
        let font = NSFont(name: "Monaco", size: 10) ?? .monospacedSystemFont(ofSize: 10, weight: .bold)
        let line = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
        let size = CGSize(width: ceil(line.size().width) + 1, height: 14)
        guard let small = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                    space: context.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        small.setShouldAntialias(false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: small, flipped: false)
        line.draw(at: .zero)
        if scale > 1 { line.draw(at: CGPoint(x: 0.6, y: 0)) }
        NSGraphicsContext.restoreGraphicsState()
        guard let picture = small.makeImage() else { return }
        let wide = size.width * scale
        context.draw(picture, in: CGRect(x: x ?? ((320 - wide) / 2).rounded(), y: y, width: wide, height: size.height * scale))
    }
}
