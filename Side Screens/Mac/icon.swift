// Draws the app icon: an ultrawide with a dark game in the middle and two bright Mac sides. Usage: swift icon.swift <folder>
import AppKit
func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r) }
func color(_ h: Int) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
func fill(_ p: NSBezierPath, _ a: Int, _ b: Int, _ angle: CGFloat) { NSGradient(starting: color(a), ending: color(b))!.draw(in: p, angle: angle) }
func flat(_ p: NSBezierPath, _ c: Int) { color(c).setFill(); p.fill() }
for (px, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    fill(box(100, 100, 824, 824, 185), 0x2B3350, 0x12162A, -90); flat(box(170, 360, 684, 330, 46), 0x070914)
    fill(box(196, 386, 158, 278, 26), 0x7FD8FF, 0x3B7BFF, -60); fill(box(670, 386, 158, 278, 26), 0xC8A2FF, 0x7A4DFF, -60)
    flat(box(376, 386, 272, 278, 18), 0x252C45); flat(box(452, 286, 120, 40, 20), 0x8F9BC4); flat(box(496, 310, 32, 60, 8), 0x8F9BC4)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(CommandLine.arguments[1])/icon_\(name).png"))
}
