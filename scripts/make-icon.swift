// Renders the ClipVault app icon at every size macOS needs.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

func render(pixels: Int) -> Data? {
    let size = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    // macOS icon grid: the rounded square occupies ~80% of the canvas.
    let inset = size * 0.1
    let tile = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = tile.width * 0.225
    let background = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)

    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = size * 0.03
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.012)
    shadow.set()
    NSColor.black.setFill()
    background.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    NSGradient(colors: [NSColor(srgbRed: 0.33, green: 0.42, blue: 0.98, alpha: 1),
                        NSColor(srgbRed: 0.20, green: 0.22, blue: 0.72, alpha: 1)])?
        .draw(in: background, angle: -90)

    // Clipboard body.
    let w = tile.width
    let body = NSRect(x: tile.minX + w * 0.24, y: tile.minY + w * 0.15, width: w * 0.52, height: w * 0.64)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: w * 0.075, yRadius: w * 0.075)
    NSColor.white.setFill()
    bodyPath.fill()

    // Clip at the top.
    let clip = NSRect(x: tile.midX - w * 0.12, y: body.maxY - w * 0.055, width: w * 0.24, height: w * 0.115)
    let clipPath = NSBezierPath(roundedRect: clip, xRadius: w * 0.045, yRadius: w * 0.045)
    NSColor(srgbRed: 0.82, green: 0.85, blue: 0.97, alpha: 1).setFill()
    clipPath.fill()
    NSColor(srgbRed: 0.20, green: 0.22, blue: 0.72, alpha: 1).setStroke()
    clipPath.lineWidth = max(1, w * 0.012)
    clipPath.stroke()

    // Vault dial.
    let accent = NSColor(srgbRed: 0.24, green: 0.28, blue: 0.82, alpha: 1)
    let center = NSPoint(x: tile.midX, y: body.minY + body.height * 0.43)
    let r = w * 0.155
    let dial = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    dial.lineWidth = w * 0.042
    accent.setStroke()
    dial.stroke()
    for i in 0..<8 {
        let angle = CGFloat(i) * .pi / 4
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: center.x + cos(angle) * r * 0.62, y: center.y + sin(angle) * r * 0.62))
        tick.line(to: NSPoint(x: center.x + cos(angle) * r * 0.80, y: center.y + sin(angle) * r * 0.80))
        tick.lineWidth = w * 0.018
        tick.lineCapStyle = .round
        accent.withAlphaComponent(0.55).setStroke()
        tick.stroke()
    }
    let hub = w * 0.045
    accent.setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - hub, y: center.y - hub, width: hub * 2, height: hub * 2)).fill()
    let handle = NSBezierPath()
    handle.move(to: center)
    handle.line(to: NSPoint(x: center.x + r * 0.42, y: center.y + r * 0.42))
    handle.lineWidth = w * 0.03
    handle.lineCapStyle = .round
    accent.setStroke()
    handle.stroke()

    return rep.representation(using: .png, properties: [:])
}

guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.iconset>\n".utf8))
    exit(1)
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    guard let png = render(pixels: points * scale) else { exit(1) }
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try png.write(to: out.appendingPathComponent(name))
}
