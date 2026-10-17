import AppKit

// Keep the icon reproducible and crisp at every macOS icon size.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appendingPathComponent("Assets", isDirectory: true)
let iconset = assets.appendingPathComponent("Orc.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
}

func render(_ size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let scale = CGFloat(size) / 1024
    let transform = NSAffineTransform()
    transform.scale(by: scale)
    transform.concat()

    // Standard macOS padding and a soft silhouette, rather than a full-bleed square.
    let tile = NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 204, yRadius: 204)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    color(0.30, 0.25, 0.88).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0.25, 0.20, 0.75), color(0.43, 0.34, 0.98), color(0.57, 0.49, 1)])!
        .draw(in: tile, angle: 85)

    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    let glow = NSBezierPath(ovalIn: NSRect(x: -110, y: 540, width: 1000, height: 700))
    NSColor.white.withAlphaComponent(0.065).setFill()
    glow.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Four rounded app tiles; the lifted top-right tile adds a distinctive accent.
    let tiles = [
        NSRect(x: 264, y: 276, width: 224, height: 224),
        NSRect(x: 264, y: 524, width: 224, height: 224),
        NSRect(x: 512, y: 276, width: 224, height: 224),
        NSRect(x: 536, y: 548, width: 224, height: 224)
    ]
    for (index, rect) in tiles.enumerated() {
        let path = NSBezierPath(roundedRect: rect, xRadius: 49, yRadius: 49)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = color(0.13, 0.08, 0.40).withAlphaComponent(0.21)
        shadow.shadowBlurRadius = 15
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.set()
        NSColor.white.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        let top = index == 3 ? color(0.91, 0.96, 1) : color(0.99, 0.98, 1)
        let bottom = index == 3 ? color(0.72, 0.84, 1) : color(0.87, 0.84, 1)
        NSGradient(starting: bottom, ending: top)!.draw(in: path, angle: 90)
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 2 ? "@2x" : ""
        try render(points * factor).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
try render(1024).write(to: assets.appendingPathComponent("OrcIcon.png"))
print("Rendered Orc icon sizes 16–1024 px.")
