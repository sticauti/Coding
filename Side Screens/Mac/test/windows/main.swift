import AppKit
func log(_ s: String) { print("   log:", s) }
let pid = Int32(CommandLine.arguments[1])!, file = URL(fileURLWithPath: CommandLine.arguments[2])
func list() -> [UInt32: CGRect] { var o: [UInt32: CGRect] = [:]; for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as! [[String: Any]] where w["kCGWindowOwnerPID"] as? Int32 == pid && w["kCGWindowLayer"] as? Int == 0 { o[w["kCGWindowNumber"] as! UInt32] = CGRect(dictionaryRepresentation: w["kCGWindowBounds"] as! CFDictionary)! }; return o }
func ok(_ n: String, _ b: Bool) { print(b ? "ok  " : "FAIL", n) }
print("accessibility", AXIsProcessTrusted())
let ax = AXUIElementCreateApplication(pid), eui = "AXEnhancedUserInterface" as CFString
func animated() -> Bool { var v: CFTypeRef?; AXUIElementCopyAttributeValue(ax, eui, &v); return (v as? Bool) == true }
if CommandLine.arguments.contains("--animated") { AXUIElementSetAttributeValue(ax, eui, kCFBooleanTrue) }
let startedAnimated = animated(); print("animated like Finder:", startedAnimated)
let W = NSScreen.main!.frame.width, v = CGRect(x: W * 0.4, y: 40, width: W * 0.6, height: 1200), before = list(); print("windows", before.count)
var w: Windows! = Windows(file: file, only: pid)
func wait(_ f: (@escaping () -> Void) -> Void) { var d = false; f { d = true }; while !d { RunLoop.main.run(until: Date() + 0.02) } }
wait { w.remember(then: $0) }; wait { w.fit(v, then: $0) }; RunLoop.main.run(until: Date() + 0.3)
let mid = list(); for (k, f) in before.sorted(by: { $0.key < $1.key }) { print("  ", f, "->", mid[k]!) }; ok("all fully inside", mid.count == 5 && mid.values.allSatisfy { v.insetBy(dx: -1, dy: -1).contains($0) })
ok("a window already inside didn't move", before.allSatisfy { !v.insetBy(dx: -1, dy: -1).contains($0.value) || mid[$0.key] == $0.value })
wait { w.remember(then: $0) }   // a second change must not overwrite the real places
w = nil; w = Windows(file: file, only: pid); ok("places survive a crash", w.pending)
wait { w.restore(then: $0) }; RunLoop.main.run(until: Date() + 0.3)
let end = list(); ok("every window exactly back", end == before); if end != before { print(before, end) }
ok("saved file gone", !FileManager.default.fileExists(atPath: file.path) && !w.pending)
let bar = CGRect(x: 1263, y: 30, width: 1280, height: 1329), sc = [CGRect(x: 0, y: 0, width: 2540, height: 1360)]
ok("AgentBar's windows recognized", [CGRect(x: 1263, y: 74, width: 1280, height: 1285), CGRect(x: 2539, y: 1328, width: 1280, height: 1286), CGRect(x: 2539, y: 1296, width: 1270, height: 1330)].allSatisfy { Windows.managed($0, bars: [bar], screens: sc) })
ok("others not", ![CGRect(x: 100, y: 74, width: 900, height: 900), CGRect(x: 2300, y: 300, width: 400, height: 300)].contains { Windows.managed($0, bars: [bar], screens: sc) })

// The same app playing AgentBar: its frames are left alone when fitting, and put back afterwards.
let b = Windows(file: file, only: pid, bar: pid)
wait { b.remember(then: $0) }; wait { b.fit(v, then: $0) }; RunLoop.main.run(until: Date() + 0.2); ok("AgentBar's frames untouched while fitting", list() == before)
wait { w.fit(CGRect(x: W * 0.5, y: 200, width: 320, height: 400), then: $0) }; RunLoop.main.run(until: Date() + 0.2); let moved = list(); ok("(moved by something else)", moved != before)
wait { b.restore(then: $0) }; RunLoop.main.run(until: Date() + 0.3); ok("AgentBar's frames not touched afterwards either", list() == moved)
ok("parked 130 higher recognized", Windows.managed(CGRect(x: 2539, y: 1230, width: 1280, height: 1286), bars: [], screens: sc))
ok("window under a moving bar recognized", Windows.managed(CGRect(x: 1263, y: 74, width: 1280, height: 1285), bars: [CGRect(x: 1263, y: 30, width: 1280, height: 64)], screens: sc))
ok("the app's setting is left as it was", animated() == startedAnimated)
