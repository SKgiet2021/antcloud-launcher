// Draws the picture behind the icons of the disk image: 720 x 572 points, once and twice as sharp.
// It is the same game as the installer: Sources/Antcloud/Installer.
import AppKit

func draw(scale: CGFloat, to path: String) {
    let wide: CGFloat = 720, high: CGFloat = 572
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(wide * scale), pixelsHigh: Int(high * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: wide, height: high)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let teal = NSColor(srgbRed: 0.36, green: 0.89, blue: 0.80, alpha: 1)
    let amber = NSColor(srgbRed: 1.00, green: 0.74, blue: 0.32, alpha: 1)
    let paper = NSColor(srgbRed: 0.90, green: 0.98, blue: 0.96, alpha: 1)

    // Everything is measured from the top, as in the Finder
    func block(_ color: NSColor, _ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        color.setFill()
        NSRect(x: x, y: high - top - height, width: width, height: height).fill(using: .sourceOver)
    }
    func words(_ string: String, x: CGFloat, top: CGFloat, width: CGFloat, font: NSFont, color: NSColor, center: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = center ? .center : .left
        style.lineSpacing = 4
        (string as NSString).draw(in: NSRect(x: x, y: 0, width: width, height: high - top),
                                  withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
    /// Monaco at 10 points is made of whole pixels; enlarged it gives game letters.
    func pixels(_ string: String, top: CGFloat, size: CGFloat, color: NSColor, x: CGFloat? = nil) {
        let line = NSAttributedString(string: string, attributes: [.font: NSFont(name: "Monaco", size: 10)!, .foregroundColor: color])
        let area = NSSize(width: ceil(line.size().width) + 2, height: 14)
        let small = CGContext(data: nil, width: Int(area.width), height: Int(area.height), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        small.setShouldAntialias(false)
        let before = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: small, flipped: false)
        line.draw(at: .zero)
        line.draw(at: CGPoint(x: 0.6, y: 0))
        NSGraphicsContext.current = before
        let context = NSGraphicsContext.current!.cgContext
        context.interpolationQuality = .none
        context.draw(small.makeImage()!, in: CGRect(x: x ?? (wide - area.width * size) / 2, y: high - top - area.height * size, width: area.width * size, height: area.height * size))
    }
    func cloud(_ x: CGFloat, _ top: CGFloat, _ size: CGFloat, _ color: NSColor) {
        block(color, x + 9 * size, top, 13 * size, 4 * size)
        block(color, x + 4 * size, top + 4 * size, 24 * size, 5 * size)
        block(color, x, top + 9 * size, 32 * size, 6 * size)
    }

    NSGradient(colors: [NSColor(srgbRed: 0.02, green: 0.07, blue: 0.08, alpha: 1), NSColor(srgbRed: 0.03, green: 0.17, blue: 0.17, alpha: 1)])!
        .draw(in: NSRect(x: 0, y: 0, width: wide, height: high), angle: -90)
    for index in 0..<90 {
        block(paper.withAlphaComponent([0.15, 0.3, 0.55][index % 3]), CGFloat((index * index * 37 + index * 61) % 720), CGFloat((index * index * 53 + index * 17) % 270), 2, 2)
    }
    cloud(56, 92, 3, paper.withAlphaComponent(0.20)); cloud(566, 66, 3.4, paper.withAlphaComponent(0.26)); cloud(616, 196, 2, paper.withAlphaComponent(0.13)); cloud(20, 206, 2, paper.withAlphaComponent(0.13))

    pixels("DOUBLE-CLICK TO PLAY", top: 18, size: 3, color: teal)
    // The Finder writes the name in black or white, by its own appearance. This suits both.
    let plate = NSColor(srgbRed: 0.27, green: 0.55, blue: 0.52, alpha: 1)
    plate.setFill()
    NSBezierPath(roundedRect: NSRect(x: 310, y: high - 259, width: 100, height: 22), xRadius: 5, yRadius: 5).fill()

    // The ground, with the ant on its way
    block(NSColor(srgbRed: 0.04, green: 0.20, blue: 0.20, alpha: 1), 0, 285, wide, high - 285)
    block(teal.withAlphaComponent(0.9), 0, 282, wide, 3)
    for index in 0..<24 { block(teal.withAlphaComponent(0.22), CGFloat(index) * 32, 292, 16, 3) }
    let ant = ["............#..#", "...........#..#.", "..###......####.", ".#####.##.######", ".########.###o##", "..###..##..####.", "...#..#..#......", "..#...#...#....."]
    for (row, line) in ant.enumerated() {
        for (column, mark) in line.enumerated() where mark != "." {
            block(mark == "o" ? .black : teal, 150 + CGFloat(column) * 3, 258 + CGFloat(row) * 3, 3, 3)
        }
    }
    for x in [236.0, 468.0, 500.0] {
        block(amber, x, 258, 24, 24)
        block(NSColor(srgbRed: 0.45, green: 0.28, blue: 0.08, alpha: 1), x + 3, 261, 18, 18)
        block(amber, x + 9, 267, 6, 6)
    }
    for (x, top) in [(100.0, 262.0), (560.0, 262.0), (584.0, 262.0), (608.0, 262.0)] { block(amber, x, top, 6, 12) }

    plate.setFill()
    NSBezierPath(roundedRect: NSRect(x: 548, y: high - 489, width: 136, height: 22), xRadius: 5, yRadius: 5).fill()
    let card = NSBezierPath(roundedRect: NSRect(x: 36, y: high - 494, width: 488, height: 178), xRadius: 14, yRadius: 14)
    NSColor(srgbRed: 0.01, green: 0.06, blue: 0.07, alpha: 0.72).setFill()
    card.fill()
    pixels("LEVEL 0: GET PAST THE GUARD", top: 324, size: 1.5, color: amber, x: 58)
    let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
    for (index, step) in ["Double-click Antcloud. macOS blocks it at first. Press Done.",
                          "Open System Settings > Privacy & Security and scroll down.",
                          "Next to “Antcloud was blocked”, press Open Anyway and confirm.",
                          "Now the game opens and installs Antcloud. You do this only once."].enumerated() {
        let top = 356 + CGFloat(index) * 32
        if index < 3 { pixels("\(index + 1)", top: top - 3, size: 1.6, color: teal, x: 58) }
        words(step, x: 84, top: top, width: 430, font: font, color: index < 3 ? paper : paper.withAlphaComponent(0.65))
    }
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

draw(scale: 1, to: CommandLine.arguments[1])
draw(scale: 2, to: CommandLine.arguments[2])
