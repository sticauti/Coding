import AppKit
let app = NSApplication.shared; app.setActivationPolicy(.regular); var ws: [NSWindow] = []
let H = NSScreen.main!.frame.height
func w(_ t: String, _ r: CGRect, min: NSSize = NSSize(width: 100, height: 80)) { let n = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
  n.title = t; n.minSize = min; n.isReleasedWhenClosed = false; n.setFrame(NSRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height), display: true); n.orderBack(nil); ws.append(n) }
let W = NSScreen.main!.frame.width, a = W * 0.4   // the test area is the right 60% of whatever screen this is
w("ok", CGRect(x: a + 60, y: 200, width: 300, height: 200)); w("across the edge", CGRect(x: a - 150, y: 300, width: 400, height: 300)); w("outside", CGRect(x: 20, y: 400, width: 300, height: 200))
w("big", CGRect(x: 40, y: 100, width: W - 60, height: 900)); w("stubborn", CGRect(x: 30, y: 900, width: 600, height: 300), min: NSSize(width: 600, height: 300))
DispatchQueue.main.asyncAfter(deadline: .now() + 25) { exit(0) }; app.run()
