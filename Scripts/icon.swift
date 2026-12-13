// Usage: swift Scripts/icon.swift /path/to/LumaDeck.iconset
// Every size is drawn separately in a 1024-unit coordinate space.
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Pass the output .iconset directory.\n".utf8))
    exit(64)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

func rgb(_ color: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(color >> 16) / 255,
            green: CGFloat((color >> 8) & 255) / 255,
            blue: CGFloat(color & 255) / 255, alpha: alpha)
}

func drawGlyph() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 184, yRadius: 184)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -13)
    shadow.shadowBlurRadius = 24
    shadow.shadowColor = rgb(0x030616, alpha: 0.32)
    shadow.set()
    rgb(0x070D1E).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [rgb(0x273E5D), rgb(0x0D192E), rgb(0x060D1C)])!.draw(in: tile, angle: -62)
    tile.lineWidth = 6
    rgb(0xCAEBFF, alpha: 0.22).setStroke()
    tile.stroke()

    // The three faces join to form a folded, hollow play mark.
    let ribbon = NSBezierPath()
    ribbon.move(to: .init(x: 298, y: 307))
    ribbon.line(to: .init(x: 298, y: 717))
    ribbon.curve(to: .init(x: 408, y: 781),
                 controlPoint1: .init(x: 298, y: 779), controlPoint2: .init(x: 355, y: 814))
    ribbon.line(to: .init(x: 764, y: 575))
    ribbon.curve(to: .init(x: 764, y: 449),
                 controlPoint1: .init(x: 816, y: 545), controlPoint2: .init(x: 816, y: 479))
    ribbon.line(to: .init(x: 408, y: 243))
    ribbon.curve(to: .init(x: 298, y: 307),
                 controlPoint1: .init(x: 355, y: 210), controlPoint2: .init(x: 298, y: 245))
    ribbon.close()
    ribbon.move(to: .init(x: 429, y: 402))
    ribbon.line(to: .init(x: 429, y: 622))
    ribbon.line(to: .init(x: 620, y: 512))
    ribbon.close()
    ribbon.windingRule = .evenOdd
    NSGraphicsContext.saveGraphicsState()
    ribbon.addClip()
    NSGradient(starting: rgb(0x3EE4CB), ending: rgb(0xD2FFF5))!.draw(in: ribbon.bounds, angle: 84)

    func facet(_ points: [(CGFloat, CGFloat)], from: Int, to: Int, angle: CGFloat) {
        let path = NSBezierPath()
        path.move(to: .init(x: points[0].0, y: points[0].1))
        for (x, y) in points.dropFirst() { path.line(to: .init(x: x, y: y)) }
        path.close()
        NSGradient(starting: rgb(from), ending: rgb(to))!.draw(in: path, angle: angle)
    }
    facet([(429, 622), (300, 845), (830, 845), (830, 391), (620, 512)],
          from: 0x61F6FE, to: 0x3185FC, angle: -42)
    facet([(429, 402), (620, 512), (844, 512), (844, 182), (302, 182)],
          from: 0xAB89FE, to: 0x3E57EE, angle: 28)
    NSGraphicsContext.restoreGraphicsState()
}

for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = size * density
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let scale = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: scale, y: scale)
        drawGlyph()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = density == 1 ? "" : "@2x"
        let output = directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
    }
}
