import SwiftUI

/// The world of the installer's little game: the ant, its rocket and the night around them.
/// Everything is drawn from whole blocks, so it stays sharp at every size.
enum Pixels {
    static let night = Color(red: 0.02, green: 0.05, blue: 0.08)
    static let deep = Color(red: 0.03, green: 0.15, blue: 0.17)
    static let teal = Color(red: 0.36, green: 0.89, blue: 0.80)
    static let amber = Color(red: 1.00, green: 0.74, blue: 0.32)
    static let paper = Color(red: 0.90, green: 0.98, blue: 0.96)
    static let coral = Color(red: 1.00, green: 0.42, blue: 0.40)
    static let violet = Color(red: 0.47, green: 0.33, blue: 0.95)

    static let ant = [
        "............#..#", "...........#..#.", "..###......####.", ".#####.##.######",
        ".########.###o##", "..###..##..####.", "...#..#..#......", "..#...#...#.....",
    ]
    static let antStep = [
        "...........#..#.", "............#..#", "..###......####.", ".#####.##.######",
        ".########.###o##", "..###..##..####.", "....#.#.#.......", "...#..#..#......",
    ]
    static let antAsleep = [
        "................", "................", "..###.......##..", ".#####.##..####.",
        ".########.#####.", ".#######.##oo##.", "..#.#.#.#.####..", "................",
    ]
    static let rocket = [
        ".aaa........................",
        "..aaa.......................",
        "..aaawwwwwwwwwwwwww.........",
        ".aawwwwwwwwwwwwwwwwwwaa.....",
        "kkwwwwwwttwwwttwwwttwwaaaa..",
        "kkwwwwwwttwwwttwwwttwwaaaaaa",
        "kkssssssssssssssssssssaaaa..",
        ".aassssssssssssssssssaa.....",
        "..aaassssssssssssss.........",
        "..aaa.......................",
        ".aaa........................",
    ]
    /// The same rocket standing on its fins.
    static let standingRocket: [String] = {
        let rows = rocket.map(Array.init)
        return (0..<rows[0].count).reversed().map { column in String(rows.map { $0[column] }) }
    }()
    static let flames = [
        ["......aa...", "..aaaaaw...", "aaaaawwwwww", "..aaaaaw...", "......aa..."],
        [".......aa..", "....aaaaw..", "..aaaawwwww", "....aaaaw..", ".......aa.."],
    ]
    static let coin = [".aa.", "abba", "abba", "abba", "abba", ".aa."]
    static let lock = [".aaaa.", ".a..a.", "aaaaaa", "aabbaa", "aabbaa", "aaaaaa"]
    static let cloud = [".........wwwwwwwwwwwww..........", "....wwwwwwwwwwwwwwwwwwwwwwww....", "wwwwwwwwwwwwwwwwwwwwwwwwwwwwwwww"]

    /// Blocks of one colour go into one shape, so no hairlines show between them.
    static func draw(_ rows: [String], at point: CGPoint, size: CGFloat, in context: GraphicsContext, colors: (Character) -> Color?) {
        var paths: [Character: Path] = [:]
        for (row, line) in rows.enumerated() {
            for (column, mark) in line.enumerated() where mark != "." {
                paths[mark, default: Path()].addRect(CGRect(
                    x: point.x + CGFloat(column) * size, y: point.y + CGFloat(row) * size, width: size, height: size))
            }
        }
        for (mark, path) in paths {
            if let color = colors(mark) { context.fill(path, with: .color(color)) }
        }
    }

    // MARK: Letters

    private static let letters: [Character: [UInt8]] = [
        "A": [14, 17, 17, 31, 17, 17, 17], "B": [30, 17, 17, 30, 17, 17, 30], "C": [14, 17, 16, 16, 16, 17, 14],
        "D": [30, 17, 17, 17, 17, 17, 30], "E": [31, 16, 16, 30, 16, 16, 31], "F": [31, 16, 16, 30, 16, 16, 16],
        "G": [14, 17, 16, 23, 17, 17, 15], "H": [17, 17, 17, 31, 17, 17, 17], "I": [14, 4, 4, 4, 4, 4, 14],
        "J": [7, 2, 2, 2, 2, 18, 12], "K": [17, 18, 20, 24, 20, 18, 17], "L": [16, 16, 16, 16, 16, 16, 31],
        "M": [17, 27, 21, 21, 17, 17, 17], "N": [17, 25, 21, 19, 17, 17, 17], "O": [14, 17, 17, 17, 17, 17, 14],
        "P": [30, 17, 17, 30, 16, 16, 16], "Q": [14, 17, 17, 17, 21, 18, 13], "R": [30, 17, 17, 30, 20, 18, 17],
        "S": [15, 16, 16, 14, 1, 1, 30], "T": [31, 4, 4, 4, 4, 4, 4], "U": [17, 17, 17, 17, 17, 17, 14],
        "V": [17, 17, 17, 17, 17, 10, 4], "W": [17, 17, 17, 21, 21, 27, 17], "X": [17, 17, 10, 4, 10, 17, 17],
        "Y": [17, 17, 10, 4, 4, 4, 4], "Z": [31, 1, 2, 4, 8, 16, 31], "0": [14, 17, 17, 17, 17, 17, 14],
        "1": [4, 12, 4, 4, 4, 4, 14], "2": [14, 17, 1, 2, 4, 8, 31], "3": [31, 2, 4, 2, 1, 17, 14],
        "4": [2, 6, 10, 18, 31, 2, 2], "5": [31, 16, 30, 1, 1, 17, 14], "6": [6, 8, 16, 30, 17, 17, 14],
        "7": [31, 1, 2, 4, 8, 8, 8], "8": [14, 17, 17, 14, 17, 17, 14], "9": [14, 17, 17, 15, 1, 2, 12],
        "!": [4, 4, 4, 4, 4, 0, 4],
    ]

    static func shape(_ text: String, at point: CGPoint, size: CGFloat) -> Path {
        var path = Path()
        for (index, letter) in text.uppercased().enumerated() {
            for (row, bits) in (letters[letter] ?? []).enumerated() {
                for column in 0..<5 where bits & (16 >> column) != 0 {
                    path.addRect(CGRect(x: point.x + CGFloat(index * 6 + column) * size, y: point.y + CGFloat(row) * size, width: size, height: size))
                }
            }
        }
        return path
    }

    static func width(_ text: String, size: CGFloat) -> CGFloat { max(0, CGFloat(text.count * 6 - 1) * size) }
}

/// A line of game letters.
struct PixelText: View {
    let text: String
    let size: CGFloat
    var top = Pixels.paper
    var bottom = Pixels.paper
    var glow: CGFloat = 0

    var body: some View {
        Canvas { context, area in
            let shape = Pixels.shape(text, at: .zero, size: size)
            if glow > 0 {
                var light = context
                light.addFilter(.blur(radius: glow))
                light.fill(shape, with: .color(bottom.opacity(0.7)))
            }
            context.fill(shape.offsetBy(dx: size * 0.6, dy: size * 0.6), with: .color(Pixels.night.opacity(0.8)))
            context.fill(shape, with: .linearGradient(Gradient(colors: [top, bottom]), startPoint: .zero, endPoint: CGPoint(x: 0, y: 7 * size)))
        }
        .frame(width: Pixels.width(text, size: size) + size, height: 8 * size)
    }
}

/// The sky, its planet and, for a parked rocket, the moon it stands on.
struct SpaceSky: View {
    let flying: Bool
    let trouble: Bool
    let tick: Int

    var body: some View {
        Canvas { context, area in
            let wide = area.width, high = area.height
            context.fill(Path(CGRect(origin: .zero, size: area)), with: .linearGradient(
                Gradient(colors: [Pixels.night, Color(red: 0.05, green: 0.06, blue: 0.17), Pixels.deep]),
                startPoint: .zero, endPoint: CGPoint(x: wide * 0.3, y: high)))
            nebula(context, x: wide * 0.95, y: high * 0.1, radius: high * 0.95, color: trouble ? Pixels.coral : Pixels.violet, strength: 0.55)
            nebula(context, x: wide * 0.15, y: high * 0.75, radius: high * 0.8, color: Pixels.teal, strength: 0.20)

            for index in 0..<Int(wide * high / 480) {
                let x = CGFloat((index * index * 37 + index * 61) % Int(wide)), y = CGFloat((index * index * 53 + index * 17) % Int(high))
                let bright = [0.25, 0.45, 0.9][(index + tick) % 3]
                // Stars turn into streaks when the rocket flies.
                let long: CGFloat = flying && index % 4 == 0 ? CGFloat(6 + index % 3 * 5) : (index % 7 == 0 ? 2 : 1)
                context.fill(Path(CGRect(x: x, y: y, width: long, height: index % 7 == 0 ? 2 : 1)), with: .color(Pixels.paper.opacity(bright * (long > 2 ? 0.45 : 1))))
            }
            planet(context, area: area)
            if !flying { moon(context, area: area) }

            // The faint lines of an old screen
            var lines = Path()
            for y in stride(from: CGFloat(0), to: high, by: 3) { lines.addRect(CGRect(x: 0, y: y, width: wide, height: 1)) }
            context.fill(lines, with: .color(.black.opacity(0.13)))
        }
    }

    private func nebula(_ context: GraphicsContext, x: CGFloat, y: CGFloat, radius: CGFloat, color: Color, strength: Double) {
        let area = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: area), with: .radialGradient(
            Gradient(colors: [color.opacity(strength), color.opacity(strength * 0.35), color.opacity(0)]),
            center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius))
    }

    /// A ringed planet, lit from the left, its shadow made of dots.
    private func planet(_ context: GraphicsContext, area: CGSize) {
        // On the small widget it hangs below the title, half out of the picture.
        let size: CGFloat = 2, wide = area.width > 250, radius = wide ? 17 : 11
        let center = wide ? CGPoint(x: area.width - 56, y: 42) : CGPoint(x: area.width - 15, y: 59)
        let tones = trouble
            ? [Color(red: 1, green: 0.70, blue: 0.55), Pixels.coral, Color(red: 0.62, green: 0.20, blue: 0.30), Color(red: 0.28, green: 0.09, blue: 0.20)]
            : [Color(red: 0.98, green: 0.72, blue: 0.95), Color(red: 0.72, green: 0.47, blue: 0.98), Color(red: 0.42, green: 0.27, blue: 0.80), Color(red: 0.17, green: 0.12, blue: 0.40)]
        var paths = [Path](repeating: Path(), count: 4), back = Path(), front = Path()
        for y in -radius...radius {
            for x in -(radius * 2)...(radius * 2) {
                let block = CGRect(x: center.x + CGFloat(x) * size, y: center.y + CGFloat(y) * size, width: size, height: size)
                let far = Double(x * x + y * y).squareRoot() / Double(radius)
                if far <= 1 {
                    let light = (Double(x) * 0.75 + Double(y) * 0.65) / Double(radius) + 0.35 + 0.16 * sin(Double(y) * 1.1)
                    let tone = light * 2.1 + ((x + y) % 2 == 0 ? 0.32 : 0)
                    paths[min(3, max(0, Int(tone.rounded(.down))))].addRect(block)
                }
                let ringY = Double(y) - Double(x) * -0.28, ring = (Double(x * x) / pow(Double(radius) * 1.85, 2) + ringY * ringY / pow(Double(radius) * 0.42, 2)).squareRoot()
                if ring < 1, ring > 0.76 {
                    if ringY >= 0 { front.addRect(block) } else if far > 1 { back.addRect(block) }
                }
            }
        }
        context.fill(back, with: .color(Pixels.amber.opacity(0.55)))
        for (path, tone) in zip(paths, tones) { context.fill(path, with: .color(tone)) }
        context.fill(front, with: .color(Pixels.amber))
    }

    private func moon(_ context: GraphicsContext, area: CGSize) {
        let size: CGFloat = 2, ground = SpaceScene.ground(area)
        var hills = Path(), edge = Path()
        for column in 0...Int(area.width / size) {
            let x = Double(column)
            let far = 5 + 3.5 * sin(x * 0.11 + 1) + 2 * sin(x * 0.27)
            hills.addRect(CGRect(x: CGFloat(column) * size, y: ground - CGFloat(far.rounded()) * size, width: size, height: area.height))
            edge.addRect(CGRect(x: CGFloat(column) * size, y: ground, width: size, height: size))
        }
        context.fill(hills, with: .color(Color(red: 0.07, green: 0.16, blue: 0.25)))
        context.fill(Path(CGRect(x: 0, y: ground, width: area.width, height: area.height)), with: .linearGradient(
            Gradient(colors: [Color(red: 0.06, green: 0.30, blue: 0.31), Color(red: 0.02, green: 0.11, blue: 0.13)]),
            startPoint: CGPoint(x: 0, y: ground), endPoint: CGPoint(x: 0, y: area.height)))
        context.fill(edge, with: .color(trouble ? Pixels.coral : Pixels.teal))
        for index in 0..<Int(area.width / 34) {
            context.fill(Path(CGRect(x: CGFloat(index) * 34 + 8, y: ground + 6, width: CGFloat(8 + index % 3 * 5), height: 2)), with: .color(Pixels.teal.opacity(0.28)))
        }
    }
}

/// What the ant and its rocket are doing: the state of the PC as a picture.
struct SpaceScene: View {
    let state: PCState?
    /// Your place in line; -1 while no PC is free, nil when there is no line.
    let line: Int?
    let tick: Int

    static func flies(_ state: PCState?) -> Bool { state == .streaming }
    static func ground(_ area: CGSize) -> CGFloat { (area.height * 0.665 / 2).rounded() * 2 }

    var body: some View {
        Canvas { context, area in
            let wide = area.width > 250
            if Self.flies(state) { flight(context, area, wide) } else { launchPad(context, area, wide) }
        }
    }

    private func flight(_ context: GraphicsContext, _ area: CGSize, _ wide: Bool) {
        let size: CGFloat = wide ? 2.5 : 2
        let bob = [0, -2, 0, 2][tick % 4]
        let left = wide ? area.width * 0.46 : 40, top = area.height * (wide ? 0.47 : 0.46) + CGFloat(bob)
        // The light of the engine
        var light = context
        light.addFilter(.blur(radius: 12))
        light.fill(Path(ellipseIn: CGRect(x: left - 34, y: top - 2, width: 60, height: 30)), with: .color(Pixels.amber.opacity(0.75)))
        light.fill(Path(ellipseIn: CGRect(x: left + 6, y: top - 14, width: 26 * size, height: 14 * size)), with: .color(Pixels.teal.opacity(0.35)))

        Pixels.draw(Pixels.flames[tick % 2], at: CGPoint(x: left - 10 * size, y: top + 3 * size), size: size, in: context, colors: rocketColor)
        rocket(context, Pixels.rocket, x: left, y: top, size: size)
        ant(context, tick % 2 == 0 ? Pixels.ant : Pixels.antStep, x: left + 4 * size, y: top - 6 * size, size: size)
        if wide {
            for index in 0..<3 { coin(context, x: left + 31 * size + CGFloat(index) * 20, y: top + 3 * size - CGFloat(index * index) * 3, size: 2) }
        }
    }

    private func launchPad(_ context: GraphicsContext, _ area: CGSize, _ wide: Bool) {
        let ground = Self.ground(area), size: CGFloat = 2
        let padX = area.width - (wide ? 96 : 52)
        let lift: CGFloat = state == .connecting ? 14 : 0
        let rocketTop = ground - 28 * size - 4 - lift
        let burning = state == .connecting || (state == .starting && (line ?? 0) == 0)

        // The pad
        context.fill(Path(CGRect(x: padX - 8, y: ground - 4, width: 38, height: 4)), with: .color(Pixels.paper.opacity(0.55)))
        for index in 0..<4 {
            context.fill(Path(CGRect(x: padX - 6 + CGFloat(index) * 10, y: ground - 4, width: 4, height: 2)),
                         with: .color((index + tick) % 2 == 0 ? Pixels.amber : Pixels.coral))
        }
        if burning {
            var light = context
            light.addFilter(.blur(radius: 11))
            light.fill(Path(ellipseIn: CGRect(x: padX - 24, y: ground - 24, width: 70, height: 30)), with: .color(Pixels.amber.opacity(0.8)))
            let flame = Pixels.flames[tick % 2].map(Array.init)
            let down = (0..<flame[0].count).reversed().map { column in String(flame.map { $0[column] }) }
            Pixels.draw(Array(down.prefix(lift > 8 ? 9 : 6)), at: CGPoint(x: padX + 3 * size, y: rocketTop + 27 * size), size: size, in: context, colors: rocketColor)
        }
        if burning || state == .shuttingDown {
            // The clouds it makes, thin ones once the engine is out
            for (x, high) in [(-30.0, 8.0), (-20.0, 12.0), (26.0, 12.0), (38.0, 7.0)] {
                context.fill(Path(CGRect(x: padX + x, y: ground - high, width: 16, height: high)), with: .color(Pixels.paper.opacity(burning ? 0.75 : 0.3)))
                context.fill(Path(CGRect(x: padX + x + 4, y: ground - high - 4, width: 8, height: 4)), with: .color(Pixels.paper.opacity(burning ? 0.5 : 0.2)))
            }
        }
        rocket(context, Pixels.standingRocket, x: padX, y: rocketTop, size: size)

        let antTop = ground - 8 * size, before = padX - 48
        switch state {
        case .off:
            ant(context, Pixels.antAsleep, x: before, y: antTop + 2, size: size)
            context.fill(Pixels.shape("Z", at: CGPoint(x: before + 32, y: antTop - 10), size: 1.5), with: .color(Pixels.paper.opacity(0.9)))
            context.fill(Pixels.shape("Z", at: CGPoint(x: before + 40, y: antTop - 20), size: 1), with: .color(Pixels.paper.opacity(0.6)))
        case .starting where (line ?? 0) > 0:
            // Everyone who is in front of you, then you
            let small: CGFloat = wide ? 1.5 : 1, gap = 20 * small
            let shown = min((line ?? 1) - 1, Int((padX - 14) / gap) - 1), last = padX - 12 - gap
            for index in 0..<max(0, shown) {
                ant(context, (index + tick) % 2 == 0 ? Pixels.ant : Pixels.antStep, x: last - CGFloat(index) * gap, y: ground - 8 * small, size: small, color: Pixels.paper.opacity(0.55))
            }
            ant(context, Pixels.ant, x: last - CGFloat(max(0, shown)) * gap, y: ground - 8 * small, size: small)
        case .starting where burning: break
        case .loggedOut:
            ant(context, Pixels.ant, x: before - 6, y: antTop, size: size)
            Pixels.draw(Pixels.lock, at: CGPoint(x: padX - 1, y: rocketTop + 9 * size), size: 4, in: context) { $0 == "b" ? Color(red: 0.45, green: 0.28, blue: 0.08) : Pixels.amber }
        case .problem:
            for (index, puff) in [(4.0, 0.7), (12.0, 0.5), (6.0, 0.3)].enumerated() {
                Pixels.draw([".ww.", "wwww", "wwww", ".ww."], at: CGPoint(x: padX + puff.0, y: rocketTop - 8 - CGFloat(index) * 9), size: 2, in: context) { _ in Pixels.paper.opacity(puff.1) }
            }
            ant(context, Pixels.ant, x: before, y: antTop, size: size)
            context.fill(Pixels.shape("!", at: CGPoint(x: before + 18, y: antTop - 17), size: 2), with: .color(Pixels.amber))
        case .shuttingDown:
            // Home for today
            ant(context, (tick % 2 == 0 ? Pixels.ant : Pixels.antStep).map { String($0.reversed()) }, x: before - 22, y: antTop, size: size)
        case .connecting:
            break
        default:
            ant(context, tick % 2 == 0 ? Pixels.ant : Pixels.antStep, x: before, y: antTop, size: size)
            if state == .kept { coin(context, x: before + 12, y: antTop - 16, size: 2) }
        }
        if wide, !dark, state != .shuttingDown {
            for index in 0..<2 { coin(context, x: padX + 48 + CGFloat(index) * 16, y: ground - 20, size: 2) }
        }
    }

    // MARK: Pieces

    private var dark: Bool { [.off, .loggedOut, .problem, .shuttingDown].contains(state) }

    private func rocketColor(_ mark: Character) -> Color? {
        switch mark {
        case "a": state == .problem ? Pixels.coral : Pixels.amber
        case "w": Pixels.paper
        case "s": Color(red: 0.52, green: 0.68, blue: 0.74)
        case "k": Color(red: 0.25, green: 0.33, blue: 0.40)
        // The windows are lit while the PC is on.
        case "t": dark ? Color(red: 0.13, green: 0.20, blue: 0.27) : Color(red: 0.10, green: 0.62, blue: 0.72)
        default: nil
        }
    }

    private func rocket(_ context: GraphicsContext, _ rows: [String], x: CGFloat, y: CGFloat, size: CGFloat) {
        Pixels.draw(rows, at: CGPoint(x: x, y: y), size: size, in: context, colors: rocketColor)
    }

    private func ant(_ context: GraphicsContext, _ rows: [String], x: CGFloat, y: CGFloat, size: CGFloat, color: Color = Pixels.teal) {
        Pixels.draw(rows, at: CGPoint(x: x, y: y), size: size, in: context) { $0 == "o" ? Pixels.night : color }
    }

    private func coin(_ context: GraphicsContext, x: CGFloat, y: CGFloat, size: CGFloat) {
        Pixels.draw(Pixels.coin, at: CGPoint(x: x, y: y), size: size, in: context) { $0 == "b" ? Color(red: 1, green: 0.92, blue: 0.62) : Pixels.amber }
    }
}

/// The whole widget: the scene, the state as its title and the time left as its score.
struct SpaceWidgetView: View {
    let summary: SessionSummary?
    let tick: Int
    let wide: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            SpaceScene(state: summary?.state, line: summary?.placeInLine, tick: tick)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Rectangle().fill(lamp).frame(width: 6, height: 6).shadow(color: lamp, radius: 4)
                    PixelText(text: summary?.title ?? "Antcloud", size: 1.5, top: Pixels.paper, bottom: lamp, glow: 4)
                }
                if let detail { small(detail, 0.88).padding(.top, 3).frame(maxWidth: wide ? 150 : 112, alignment: .leading) }
                Spacer(minLength: 0)
                if let minutes = summary?.minutesLeft {
                    score(minutes)
                } else if summary == nil || summary?.state == .loggedOut {
                    PixelText(text: "Press start", size: 2, top: .white, bottom: Pixels.amber, glow: 6).padding(.bottom, 8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 11)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    @ViewBuilder private func score(_ minutes: Int) -> some View {
        let color = minutes < 60 ? Pixels.coral : Pixels.teal
        let text = minutes > 0 ? "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m" : "Game over"
        HStack(alignment: .bottom, spacing: 0) {
            PixelText(text: text, size: wide ? 3 : 2.5, top: .white, bottom: color, glow: 6)
            if wide {
                Spacer(minLength: 8)
                small(checked, 0.7)
            }
        }
        if !wide { small(checked, 0.7).padding(.top, 2) }
    }

    private func small(_ text: String, _ strength: Double) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(Pixels.paper.opacity(strength))
            .shadow(color: Pixels.night, radius: 2)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
    }

    private var checked: String {
        guard let summary, summary.minutesLeft != 0 else { return "No time left" }
        return "left, checked \(SummaryText.datePhrase(summary.checkedAt))"
    }

    private var detail: String? {
        guard let summary else { return "Open Antcloud to check your PC." }
        switch summary.state {
        case .loggedOut: return "Open Antcloud to sign in."
        default: return summary.detail()
        }
    }

    private var lamp: Color {
        switch summary?.state {
        case .streaming, .ready, .kept: Pixels.teal
        case .starting, .connecting, .shuttingDown: Pixels.amber
        case .problem: Pixels.coral
        case .off, .loggedOut, nil: Color(red: 0.62, green: 0.60, blue: 0.95)
        }
    }

    private var spoken: String {
        guard let summary else { return "Antcloud. Open Antcloud to check your PC." }
        return ["Antcloud", summary.title, detail, summary.leftText, summary.checkedText()].compactMap(\.self).joined(separator: ". ")
    }
}
