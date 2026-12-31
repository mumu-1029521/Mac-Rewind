import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                 isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let shape = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                             xRadius: 190, yRadius: 190)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -18), blur: 25, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    NSColor.systemTeal.setFill()
    shape.fill()
    context.restoreGState()
    NSGradient(colors: [NSColor(srgbRed: 0.06, green: 0.24, blue: 0.39, alpha: 1),
                        NSColor(srgbRed: 0.01, green: 0.56, blue: 0.60, alpha: 1),
                        NSColor(srgbRed: 0.23, green: 0.86, blue: 0.8, alpha: 1)])!.draw(in: shape, angle: 60)
    NSColor.white.setStroke()
    let clock = NSBezierPath()
    clock.lineCapStyle = .round
    clock.lineJoinStyle = .round
    clock.lineWidth = 64
    clock.appendArc(withCenter: CGPoint(x: 520, y: 506), radius: 267, startAngle: 213, endAngle: 505, clockwise: false)
    clock.line(to: CGPoint(x: 304, y: 789))
    clock.move(to: CGPoint(x: 301, y: 659))
    clock.line(to: CGPoint(x: 433, y: 659))
    clock.move(to: CGPoint(x: 521, y: 642))
    clock.line(to: CGPoint(x: 521, y: 501))
    clock.line(to: CGPoint(x: 630, y: 434))
    clock.stroke()
    return image.representation(using: .png, properties: [:])!
}

for n in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let suffix = scale == 2 ? "@2x" : ""
        try render(n * scale).write(to: folder.appendingPathComponent("icon_\(n)x\(n)\(suffix).png"))
    }
}
