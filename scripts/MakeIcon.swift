import Cocoa

// Vector drawing in macOS icon coordinates. Rasterize independently at each size.
let output = URL(filePath: CommandLine.arguments[1])
func draw(_ n: Int, _ file: String) throws {
    let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }
    let tile = NSBezierPath(roundedRect: NSRect(x: 99, y: 99, width: 826, height: 826), xRadius: 189, yRadius: 189)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0, 12, 53, 0.3).cgColor)
    color(16, 91, 220).setFill()
    tile.fill()
    context.restoreGState()
    tile.addClip()
    NSGradient(colors: [color(40, 24, 157), color(18, 101, 246), color(20, 212, 245)])!
        .draw(in: tile, angle: 65)
    func streak(_ x: CGFloat, _ y: CGFloat, _ len: CGFloat, _ width: CGFloat) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x, y: y))
        p.relativeLine(to: NSPoint(x: len, y: len))
        p.lineWidth = width
        p.lineCapStyle = .round
        color(166, 246, 255, 0.85).setStroke()
        p.stroke()
    }
    streak(284, 343, 81, 30)
    streak(347, 243, 117, 30)
    let wing = NSBezierPath()
    wing.move(to: NSPoint(x: 255, y: 578))
    wing.line(to: NSPoint(x: 756, y: 767))
    wing.curve(to: NSPoint(x: 788, y: 733), controlPoint1: NSPoint(x: 782, y: 777), controlPoint2: NSPoint(x: 798, y: 760))
    wing.line(to: NSPoint(x: 599, y: 237))
    wing.curve(to: NSPoint(x: 548, y: 236), controlPoint1: NSPoint(x: 591, y: 213), controlPoint2: NSPoint(x: 556, y: 212))
    wing.line(to: NSPoint(x: 488, y: 439))
    wing.line(to: NSPoint(x: 680, y: 657))
    wing.line(to: NSPoint(x: 457, y: 471))
    wing.line(to: NSPoint(x: 255, y: 528))
    wing.curve(to: NSPoint(x: 255, y: 578), controlPoint1: NSPoint(x: 228, y: 535), controlPoint2: NSPoint(x: 229, y: 570))
    wing.close()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 25, color: color(0, 20, 122, 0.36).cgColor)
    NSColor.white.setFill()
    wing.fill()
    NSGraphicsContext.current!.flushGraphics()
    try pixels.representation(using: .png, properties: [:])!.write(to: output.appending(path: file))
}
for size in [16, 32, 128, 256, 512] {
    try draw(size, "icon_\(size)x\(size).png")
    try draw(size * 2, "icon_\(size)x\(size)@2x.png")
}
