// Draws AgentBar's icon: a dark window with a row of logo dots on top.
import AppKit
let out = CommandLine.arguments[1]
for (px, name) in [(16,"16x16"),(32,"16x16@2x"),(32,"32x32"),(64,"32x32@2x"),(128,"128x128"),(256,"128x128@2x"),(256,"256x256"),(512,"256x256@2x"),(512,"512x512"),(1024,"512x512@2x")] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    NSColor(white: 0.13, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 100*s, y: 100*s, width: 824*s, height: 824*s), xRadius: 185*s, yRadius: 185*s).fill()
    for (i, c) in [NSColor.systemBlue, .systemPurple, .systemOrange, .systemTeal].enumerated() {
        c.setFill(); NSBezierPath(ovalIn: NSRect(x: (190 + CGFloat(i)*170)*s, y: 700*s, width: 130*s, height: 130*s)).fill()
    }
    NSColor(white: 0.27, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 180*s, y: 180*s, width: 664*s, height: 450*s), xRadius: 60*s, yRadius: 60*s).fill()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
