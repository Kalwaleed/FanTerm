// Draws Resources/FanTerm.icns: a fan of terminal blocks in the colors of Theme.swift.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

func draw(_ size: CGFloat) {
    let unit = size / 1024
    let body = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185 * unit, yRadius: 185 * unit)
    NSGradient(starting: NSColor(srgbRed: 0.06, green: 0.13, blue: 0.08, alpha: 1),
               ending: NSColor(srgbRed: 0.02, green: 0.05, blue: 0.03, alpha: 1))!.draw(in: shape, angle: -90)
    NSColor(srgbRed: 0.14, green: 0.62, blue: 0.28, alpha: 0.55).setStroke()
    shape.lineWidth = 6 * unit; shape.stroke()

    // Small icons get fewer and larger blocks.
    let cells = size <= 32 ? 11 : 19
    let field = 640 * unit, cell = field / CGFloat(cells), gap = size <= 64 ? 0 : cell * 0.14
    let left = (size - field) / 2, middle = CGFloat(cells - 1) / 2
    for row in 0..<cells {
        for column in 0..<cells {
            let x = (CGFloat(column) - middle) / (middle + 0.5), y = (CGFloat(row) - middle) / (middle + 0.5)
            let r = hypot(x, y), angle = atan2(y, x)
            let hub = r < 0.17, blade = r > 0.27 && r < 1.0 && sin(3 * (angle + 1.15 * r)) > 0.05
            guard hub || blade else { continue }
            // Brighter at the front edge of each blade.
            let light = hub ? 1 : 0.55 + 0.45 * max(0, cos(3 * (angle + 1.15 * r)))
            NSColor(srgbRed: 0.25 * light, green: light, blue: 0.45 * light, alpha: 1).setFill()
            NSRect(x: left + CGFloat(column) * cell + gap / 2, y: left + CGFloat(row) * cell + gap / 2,
                   width: cell - gap, height: cell - gap).fill()
        }
    }
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        draw(CGFloat(pixels))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
}
