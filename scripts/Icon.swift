// Render the original Blackbox glyph at each size to keep small strokes legible.
import AppKit

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: swift scripts/Icon.swift .build/Blackbox.iconset\n", stderr)
    exit(64)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ points: Int, _ scale: Int) throws {
    let pixels = points * scale
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let tiny = points <= 16
    let unit = CGFloat(pixels) / 100
    cg.scaleBy(x: unit, y: unit)
    let inset: CGFloat = tiny ? 3 : 7
    let rect = CGRect(x: inset, y: inset, width: 100 - inset * 2, height: 100 - inset * 2)
    let shell = NSBezierPath(roundedRect: rect, xRadius: 20, yRadius: 20)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -1.4 * unit), blur: 2.8 * unit,
                 color: NSColor.black.withAlphaComponent(0.4).cgColor)
    NSColor.black.setFill()
    shell.fill()
    cg.restoreGState()

    let graphite = NSColor(srgbRed: 0.195, green: 0.22, blue: 0.24, alpha: 1)
    let charcoal = NSColor(srgbRed: 0.052, green: 0.063, blue: 0.075, alpha: 1)
    NSGradient(starting: graphite, ending: charcoal)!.draw(in: shell, angle: -90)
    if points > 32 {
        NSColor.white.withAlphaComponent(0.15).setStroke()
        shell.lineWidth = 0.6
        shell.stroke()
    }

    func line(_ coordinates: [(CGFloat, CGFloat)], _ color: NSColor, _ width: CGFloat) {
        let path = NSBezierPath()
        for (index, xy) in coordinates.enumerated() {
            let point = NSPoint(x: xy.0, y: xy.1)
            if index == 0 { path.move(to: point) } else { path.line(to: point) }
        }
        color.setStroke()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    let teal = NSColor(srgbRed: 0.22, green: 0.82, blue: 0.79, alpha: 1)
    let x: CGFloat = tiny ? 15.625 : 21
    let y: CGFloat = tiny ? 21.875 : 27
    for direction: CGFloat in [-1, 1] {
        let outer = 50 + direction * (50 - x)
        let inner = outer - direction * 10
        line([(inner, y), (outer, y), (outer, 100-y), (inner, 100-y)], teal, tiny ? 7.5 : 5)
    }
    if tiny {
        line([(28, 50), (35, 50), (42, 69), (51, 32)], .white, 8)
        line([(61, 50), (72, 50)], .white, 8)
    } else {
        line([(31, 50), (37, 50), (43, 68), (51, 32), (54, 41)], .white, 5.6)
        line([(62, 50), (69, 50)], .white, 5.6)
    }
    NSGraphicsContext.restoreGraphicsState()
    let suffix = (scale == 2 ? "@2x" : "")
    let name = "icon_\(points)x\(points)\(suffix).png"
    try image.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}

for points in [16, 32, 128, 256, 512] {
    try render(points, 1)
    try render(points, 2)
}
