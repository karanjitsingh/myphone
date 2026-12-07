import AppKit
func c(_ h: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}
func shadow(_ blur: CGFloat, _ dy: CGFloat, _ a: CGFloat) {
    let s = NSShadow(); s.shadowBlurRadius = blur; s.shadowOffset = NSSize(width: 0, height: dy); s.shadowColor = c(0, a); s.set()
}
func draw() {
    let tile = rr(100, 100, 824, 824, 186)
    NSGraphicsContext.saveGraphicsState(); shadow(24, -10, 0.3); c(0x3B5BFD).setFill(); tile.fill(); NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [c(0x4F8CFF), c(0x4338CA)])!.draw(in: tile, angle: -90)
    // phone body
    let body = rr(352, 202, 320, 620, 64)
    NSGraphicsContext.saveGraphicsState(); shadow(50, -22, 0.4); c(0xFFFFFF).setFill(); body.fill(); NSGraphicsContext.restoreGraphicsState()
    // screen
    let screen = rr(372, 222, 280, 580, 46)
    NSGradient(colors: [c(0x1E2350), c(0x10132B)])!.draw(in: screen, angle: -90)
    c(0xFFFFFF).setFill()
    NSBezierPath(ovalIn: NSRect(x: 500, y: 752, width: 24, height: 24)).fill()
    // app grid
    let colors = [0x5EEAD4, 0xFBBF24, 0xF472B6, 0x60A5FA, 0xA78BFA, 0x4ADE80]
    for i in 0..<6 {
        c(colors[i]).setFill()
        rr(416 + CGFloat(i % 2) * 108, 580 - CGFloat(i / 2) * 108, 84, 84, 24).fill()
    }
    c(0xFFFFFF, 0.9).setFill()
    rr(462, 250, 100, 12, 6).fill()
}
func png(_ px: Int, _ path: String) {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    draw()
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
let d = CommandLine.arguments[1]
for s in [16, 32, 128, 256, 512] {
    png(s, "\(d)/icon.iconset/icon_\(s)x\(s).png"); png(s * 2, "\(d)/icon.iconset/icon_\(s)x\(s)@2x.png")
}
