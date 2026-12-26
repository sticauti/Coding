import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow") private func windowID(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Remembers where windows are, fits them on the side screen and puts them back, through the Accessibility permission.
/// AgentBar (3.5 and later) looks after its own frames and the windows in them on every screen, so those are never touched.
final class Windows {
    private struct Place: Codable { var pid: Int32, id: UInt32, frame: CGRect }
    private struct Window { let e: AXUIElement, pid: Int32, id: UInt32, frame: CGRect }
    static let agentBar = "app.agentbar.mac"
    private let queue = DispatchQueue(label: "side.windows")   // a slow app must not hold up the picture
    private let file: URL
    private let only: Int32?                                    // tests: this app's windows and no others
    private var places: [Place] = []
    private let bar: Int32?                                     // tests: this app plays AgentBar
    init(file: URL, only: Int32? = nil, bar: Int32? = nil) {
        self.file = file; self.only = only; self.bar = bar
        // Left behind only if this app ended without putting the windows back.
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode([Place].self, from: d) { places = p }
    }
    var pending: Bool { queue.sync { !places.isEmpty } }

    private func get<T>(_ e: AXUIElement, _ k: String) -> T? {
        var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v as? T : nil
    }
    private func frame(_ w: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?, r = CGRect.zero
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success, AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success else { return nil }
        AXValueGetValue(p as! AXValue, .cgPoint, &r.origin); AXValueGetValue(s as! AXValue, .cgSize, &r.size); return r
    }
    private func place(_ w: AXUIElement, _ r: CGRect) {
        // With this on (Finder often has it), macOS animates the change and loses part of it. Off for the move, then back on.
        var pid: pid_t = 0; AXUIElementGetPid(w, &pid)
        let app = AXUIElementCreateApplication(pid), key = "AXEnhancedUserInterface"
        let animated = (get(app, key) as Bool?) == true
        if animated { AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanFalse) }
        defer { if animated { AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue) } }
        var p = r.origin, s = r.size
        let size = AXValueCreate(.cgSize, &s)!
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, size)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, size)
    }

    /// Every normal window that isn't AgentBar's, minimized or full screen.
    private func all() -> [Window] {
        var out: [Window] = [], bars: [CGRect] = []
        for app in NSWorkspace.shared.runningApplications {
            let bar = self.bar.map { $0 == app.processIdentifier } ?? (app.bundleIdentifier == Self.agentBar)
            guard only.map({ $0 == app.processIdentifier }) ?? (app.activationPolicy == .regular || bar) else { continue }
            let a = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(a, 0.3)
            for w in (get(a, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
                AXUIElementSetMessagingTimeout(w, 0.3)
                guard let f = frame(w) else { continue }
                var id: CGWindowID = 0
                guard windowID(w, &id) == .success else { continue }
                if bar { if f.width >= 300 { bars.append(f) }; continue }
                guard (get(w, kAXMinimizedAttribute) as Bool?) != true, (get(w, "AXFullScreen") as Bool?) != true else { continue }
                out.append(Window(e: w, pid: app.processIdentifier, id: id, frame: f))
            }
        }
        let screens = Self.online().map { CGDisplayBounds($0) }
        return out.filter { !Self.managed($0.frame, bars: bars, screens: screens) }
    }
    static func online() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n); return Array(ids.prefix(Int(n)))
    }
    /// Lying inside one of AgentBar's frames, hanging under its bar (it is only a bar while it moves), or parked by it at a
    /// screen's right edge near the bottom. macOS shifts parked windows up by as much as 130 points.
    static func managed(_ f: CGRect, bars: [CGRect], screens: [CGRect]) -> Bool {
        bars.contains { $0.insetBy(dx: -6, dy: -6).contains(f) || ($0.height < 80 && abs(f.minX - $0.minX) < 12 && abs(f.minY - $0.maxY) < 30) }
            || screens.contains { f.minX >= $0.maxX - 6 && f.minX <= $0.maxX && f.minY >= $0.maxY - 200 }
    }

    /// Notes every window's place before the screens change. Places already noted stay, so a second change can't replace the real ones.
    func remember(then: @escaping () -> Void) {
        queue.async {
            if self.places.isEmpty {
                self.places = self.all().map { Place(pid: $0.pid, id: $0.id, frame: $0.frame) }
                try? JSONEncoder().encode(self.places).write(to: self.file, options: .atomic)
                log("remembered \(self.places.count) windows")
            }
            DispatchQueue.main.async(execute: then)
        }
    }

    /// Moves windows that stick out fully inside, and makes them smaller only if they don't fit.
    static func inside(_ f: CGRect, _ v: CGRect) -> CGRect {
        let w = min(f.width, v.width), h = min(f.height, v.height)
        return CGRect(x: max(v.minX, min(f.minX, v.maxX - w)), y: max(v.minY, min(f.minY, v.maxY - h)), width: w, height: h)
    }
    func fit(_ v: CGRect, then: @escaping () -> Void) {
        queue.async {
            var n = 0, out = 0
            for w in self.all() where !v.insetBy(dx: -1, dy: -1).contains(w.frame) {
                n += 1; self.place(w.e, Self.inside(w.frame, v))
                // Some windows refuse to get smaller. Then at least their title bar and left edge are in view.
                if let now = self.frame(w.e), !v.insetBy(dx: -1, dy: -1).contains(now) {
                    self.place(w.e, CGRect(origin: Self.inside(now, v).origin, size: now.size))
                    if let end = self.frame(w.e), !v.insetBy(dx: -1, dy: -1).contains(end) { out += 1 }
                }
            }
            log("moved \(n) windows inside, \(out) too big")
            DispatchQueue.main.async(execute: then)
        }
    }

    func restore(then: @escaping () -> Void) {
        queue.async {
            var missed = 0
            for round in 0..<3 where !self.places.isEmpty {   // macOS may still be moving windows itself
                if round > 0 { Thread.sleep(forTimeInterval: 0.4) }
                let now = Dictionary(self.all().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }); missed = 0
                for p in self.places { if let w = now[p.id], w.pid == p.pid, !Self.near(w.frame, p.frame) { missed += 1; self.place(w.e, p.frame) } }
                if missed == 0 { break }
            }
            let now = Dictionary(self.all().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let off = self.places.filter { p in now[p.id].map { !Self.near($0.frame, p.frame) } ?? false }.count
            if !self.places.isEmpty { log("put \(self.places.count) windows back, \(off) not exactly") }
            self.places = []; try? FileManager.default.removeItem(at: self.file)
            DispatchQueue.main.async(execute: then)
        }
    }
    private static func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2 }

    /// Puts an app's front window over one side, unless AgentBar has it.
    func move(_ pid: Int32, to r: CGRect) {
        queue.async {
            let a = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(a, 0.5)
            guard let w: AXUIElement = self.get(a, kAXFocusedWindowAttribute) ?? self.get(a, kAXMainWindowAttribute) else { return }
            var id: CGWindowID = 0; guard windowID(w, &id) == .success, self.all().contains(where: { $0.id == id }) else { return }
            self.place(w, r)
        }
    }
}
