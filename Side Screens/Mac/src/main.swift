// Side Screens: two extra Mac screens that a PC shows on the left and right of its own picture.
// Nothing runs until the PC connects, and everything goes back to normal when it leaves.
import AppKit
import ApplicationServices
import CoreVideo
import IOKit
import IOKit.usb

let env = ProcessInfo.processInfo.environment
let testing = env["SIDE_TEST"] != nil          // moving test picture, no extra screens, input only logged
let folder = env["SIDE_FOLDER"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Side Screens")
let linkPort = UInt16(env["SIDE_PORT"] ?? "") ?? 41731
let leaveDelay = testing ? 4.0 : 15.0          // a quick reconnect keeps the screens

let logFile: FileHandle? = {
    let u = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Side Screens.log")
    if ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0) > 2_000_000 { try? FileManager.default.removeItem(at: u) }
    if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
    let h = try? FileHandle(forWritingTo: u); _ = try? h?.seekToEnd(); return h
}()
let logQueue = DispatchQueue(label: "side.log")
func log(_ s: String) {
    let line = "\(Date().formatted(.iso8601)) \(s)\n"
    logQueue.async {
        if testing { print(line, terminator: ""); fflush(stdout); return }
        if ((try? logFile?.offset()) ?? 0) > 2_000_000 { try? logFile?.truncate(atOffset: 0) }   // a noisy network can't fill the disk
        try? logFile?.write(contentsOf: Data(line.utf8))
    }
}

func setting(_ name: String) -> String? {
    if let v = env["SIDE_" + name.uppercased()] { return v }
    return (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Two hex numbers such as "1234:abcd" from a settings file.
func hexPair(_ name: String) -> (Int, Int)? {
    let p = (setting(name) ?? "").split(separator: ":").compactMap { Int($0, radix: 16) }
    return p.count == 2 ? (p[0], p[1]) : nil
}

/// One connected viewer window.
final class Client {
    let link: Channel
    private let lock = NSLock()
    private var waiting = 0, skipping = false
    private var sent = 0, dropped = 0, since = hostSeconds()
    var onRoom: (() -> Void)?
    init(_ c: Channel) { link = c }

    /// Tells the PC window why there is no picture.
    func hold() {
        link.send(.state, Data("Your keyboard and mouse are on the Mac\nThe picture comes back when they return to this PC.".utf8))
    }

    /// Pictures per second sent since the last time this was asked, and how many were dropped.
    func rate() -> String {
        lock.lock(); defer { lock.unlock() }
        let now = hostSeconds(), s = String(format: "sent %.0f/s, dropped %d", Double(sent) / max(now - since, 0.001), dropped)
        sent = 0; dropped = 0; since = now; return s
    }

    func send(_ d: Data, key: Bool, time: Double) {
        lock.lock()
        // If the network falls behind, drop pictures instead of letting delay build up, then start again on a key frame.
        if waiting > 1_500_000 { skipping = true }
        if skipping && !(key && waiting < 300_000) {
            dropped += 1; let room = waiting < 300_000; lock.unlock(); if room { onRoom?() }; return
        }
        skipping = false; waiting += d.count; sent += 1
        lock.unlock()
        var out = Data([key ? 1 : 0]); withUnsafeBytes(of: (time * 1000).bitPattern.littleEndian) { out.append(contentsOf: $0) }
        out += d
        link.send(.picture, out) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.waiting -= d.count; let retry = self.skipping && self.waiting < 300_000; self.lock.unlock()
            if retry { self.onRoom?() }
        }
    }
}

/// One side: its viewer and its half of the wide screen. Used on the main thread.
final class Side {
    let name: String, index: Int
    var client: Client?
    var leftAt = -1e9   // a short drop keeps its place
    var wanted: Bool { size.w > 0 && (client != nil || hostSeconds() - leftAt < leaveDelay) }
    var size = (w: 0, h: 0), x = 0
    private(set) var encoder: Encoder?
    let input = Input()
    init(_ name: String, _ index: Int) { self.name = name; self.index = index }

    func start(_ w: Int, _ h: Int, at x: Int) {
        self.x = x
        if encoder != nil, size == (w, h) { key(); return }
        stop(); size = (w, h)
        guard let e = Encoder(width: w, height: h) else { log("\(name): no encoder"); return }
        e.onFrame = { [weak self] d, key, t in DispatchQueue.main.async { self?.client?.send(d, key: key, time: t) } }
        encoder = e
    }
    func key() { encoder?.needKeyFrame() }
    func stop() { input.releaseAll(); encoder?.stop(); encoder = nil }
}

/// The one wide Mac screen behind both sides. Each picture is cut in two here, so the sides can never show the same half.
final class Desk {
    private(set) var display: CGVirtualDisplay?
    private(set) var size = (w: 0, h: 0)
    private var source: Source?
    private let lock = NSLock()
    private var parts: [(Encoder, Int, Int, Int)] = []   // encoder, left edge, width, height
    private var last: (CVPixelBuffer, Double)?
    var onEnd: (() -> Void)?
    var running: Bool { source != nil }
    var id: CGDirectDisplayID { display?.displayID ?? 0 }
    var bounds: CGRect { testing ? CGRect(x: 0, y: 0, width: size.w, height: size.h) : CGDisplayBounds(id) }

    func cut(for sides: [Side]) {
        lock.lock(); parts = sides.compactMap { s in s.encoder.map { ($0, s.x, s.size.w, s.size.h) } }; let l = last; lock.unlock()
        if let l { frame(l.0, hostSeconds()) }   // a still screen sends nothing new, so give a new viewer the last picture
    }

    private func frame(_ pb: CVPixelBuffer, _ t: Double) {
        lock.lock(); last = (pb, t); let p = parts; lock.unlock()
        for (e, x, w, h) in p { if let half = crop(pb, x, w, h) { e.encode(half, at: t) } }
    }

    func start(_ w: Int, _ h: Int) -> Bool {
        stop(); size = (w, h)
        let got: (CVPixelBuffer, Double) -> Void = { [weak self] in self?.frame($0, $1) }
        if testing { source = TestSource(width: w, height: h, frames: Int(env["SIDE_TEST"]!) ?? 300, onFrame: got); return true }
        let d = CGVirtualDisplayDescriptor()
        d.queue = .main
        d.name = "Side Screens"
        d.maxPixelsWide = UInt32(w); d.maxPixelsHigh = UInt32(h)
        d.sizeInMillimeters = CGSize(width: Double(w) * 0.2336, height: Double(h) * 0.2336)   // same dot size as the G9
        d.vendorID = 0x5353; d.productID = 0x5345; d.serialNum = 1
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 0
        s.modes = [CGVirtualDisplayMode(width: UInt32(w), height: UInt32(h), refreshRate: 60)]
        guard let v = CGVirtualDisplay(descriptor: d), v.apply(s) else { log("macOS refused the extra screen"); return false }
        display = v
        log("extra screen \(v.displayID) \(w)x\(h)")
        let c = ScreenSource(display: v.displayID, width: w, height: h, onFrame: got)
        c.onEnd = { [weak self] in self?.onEnd?() }
        source = c
        return true
    }
    func aim() { (source as? ScreenSource)?.aim(id) }

    func stop() {
        guard running else { return }
        source?.stop(); source = nil; display = nil; size = (0, 0)
        lock.lock(); parts = []; last = nil; lock.unlock()
        log("extra screen removed")
    }
}

/// Copies one part of a picture (brightness plane, then color plane at half size).
func crop(_ from: CVPixelBuffer, _ x: Int, _ w: Int, _ h: Int) -> CVPixelBuffer? {
    var out: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, CVPixelBufferGetPixelFormatType(from), [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &out)
    guard let out, x + w <= CVPixelBufferGetWidth(from), h <= CVPixelBufferGetHeight(from) else { return nil }
    CVPixelBufferLockBaseAddress(from, .readOnly); CVPixelBufferLockBaseAddress(out, [])
    defer { CVPixelBufferUnlockBaseAddress(out, []); CVPixelBufferUnlockBaseAddress(from, .readOnly) }
    for plane in 0..<2 {
        guard let a = CVPixelBufferGetBaseAddressOfPlane(from, plane), let b = CVPixelBufferGetBaseAddressOfPlane(out, plane) else { return nil }
        let ar = CVPixelBufferGetBytesPerRowOfPlane(from, plane), br = CVPixelBufferGetBytesPerRowOfPlane(out, plane)
        for row in 0..<(plane == 0 ? h : h / 2) { memcpy(b + row * br, a + row * ar + x, w) }
    }
    CVBufferPropagateAttachments(from, out)
    return out
}

/// Optional: tells which computer the keyboard is on, for people whose USB switch moves it between the two.
/// The keyboard is named in the settings file "switch_keyboard" (vendor:product in hex). Without it, the PC gets the picture whenever it connects.
/// macOS reports when it arrives or leaves. It is never opened, so this can't see keys.
final class Desktop {
    private(set) var here = false
    private let keyboard = hexPair("switch_keyboard")
    private var check: DispatchWorkItem?
    private let port = IONotificationPortCreate(kIOMainPortDefault)
    var onChange: (() -> Void)?
    private var match: NSMutableDictionary {
        let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        m["idVendor"] = keyboard?.0; m["idProduct"] = keyboard?.1; return m
    }
    private func look() -> Bool {
        if testing { return (try? String(contentsOf: folder.appendingPathComponent("keyboard"), encoding: .utf8))?.hasPrefix("1") ?? false }
        let s = IOServiceGetMatchingService(kIOMainPortDefault, match); defer { IOObjectRelease(s) }; return s != 0
    }
    /// Optional: only when this monitor is connected ("switch_monitor", its vendor in hex). Away from the desk a MacBook then stays as it is.
    private static let maker = setting("switch_monitor").flatMap { UInt32($0, radix: 16) }
    static var monitor: Bool { testing || maker == nil || Windows.online().contains { CGDisplayVendorNumber($0) == maker } }

    func start() {
        guard testing || keyboard != nil else { return }
        here = look(); log("keyboard on the Mac: \(here)")
        if testing { let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self.map { if $0.look() != $0.here { $0.changed() } } }; RunLoop.main.add(t, forMode: .common); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var list: io_iterator_t = 0
            let r = IOServiceAddMatchingNotification(port, kind, match, { me, list in
                while case let s = IOIteratorNext(list), s != 0 { IOObjectRelease(s) }
                Unmanaged<Desktop>.fromOpaque(me!).takeUnretainedValue().changed()
            }, me, &list)
            if r != KERN_SUCCESS { log("could not watch for the keyboard: \(r)") }
            while case let s = IOIteratorNext(list), s != 0 { IOObjectRelease(s) }
        }
    }
    /// Arrived: act at once. Left: look again first, in case it only reconnected.
    private func changed() {
        if look() { check?.cancel(); check = nil; set(true); return }
        guard check == nil else { return }
        let w = DispatchWorkItem { [weak self] in guard let self else { return }; self.check = nil; self.set(self.look()) }
        check = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }
    private func set(_ now: Bool) { if now != here { here = now; log("keyboard on the Mac: \(now)"); onChange?() } }
}

/// A wide screen with its two sides filled in.
func menuIcon() -> NSImage {
    let i = NSImage(size: NSSize(width: 22, height: 16), flipped: false) { _ in
        NSColor.black.set()
        let o = NSBezierPath(roundedRect: NSRect(x: 0.75, y: 2.75, width: 20.5, height: 10.5), xRadius: 2.6, yRadius: 2.6); o.lineWidth = 1.5; o.stroke()
        for x in [2.6, 15.0] { NSBezierPath(roundedRect: NSRect(x: x, y: 4.6, width: 4.4, height: 6.8), xRadius: 1, yRadius: 1).fill() }
        return true
    }
    i.isTemplate = true; i.accessibilityDescription = "Side Screens"; return i
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let sides = [Side("left", 0), Side("right", 1)]
    let windows = Windows(file: folder.appendingPathComponent("window places")), desk = Desk(), desktop = Desktop()
    var item: NSStatusItem!
    var stats: [String: String] = [:]
    let link = Link(folder: folder, port: linkPort, local: testing && env["SIDE_NETWORK"] == nil)
    lazy var pairing = PairingWindow(link)
    /// Tests use their own pasteboards and folder, never the real ones.
    let share = testing
        ? Share(board: NSPasteboard(name: .init("SideScreensTest-\(getpid())")), drag: NSPasteboard(name: .init("SideScreensTestDrag-\(getpid())")), downloads: folder.appendingPathComponent("Downloads"))
        : Share(board: .general, drag: NSPasteboard(name: .drag), downloads: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])

    func applicationDidFinishLaunching(_ n: Notification) {
        if testing {
            Input.post = { e in
                let p = e.location
                log("input type=\(e.type.rawValue) x=\(Int(p.x)) y=\(Int(p.y)) button=\(e.getIntegerValueField(.mouseEventButtonNumber)) clicks=\(e.getIntegerValueField(.mouseEventClickState)) key=\(e.getIntegerValueField(.keyboardEventKeycode)) flags=\(e.flags.rawValue & 0xFF0000) scroll=\(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))")
            }
        } else {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = menuIcon()
            item.menu = NSMenu(); item.menu?.delegate = self
            if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            log("started: screen recording \(CGPreflightScreenCaptureAccess()), accessibility \(AXIsProcessTrusted())")
        }
        desktop.onChange = { [weak self] in self?.update() }
        desktop.start()
        CGDisplayRegisterReconfigurationCallback({ _, flags, me in
            if !flags.contains(.beginConfigurationFlag) { Unmanaged<App>.fromOpaque(me!).takeUnretainedValue().update(after: 1.5) }
        }, Unmanaged.passUnretained(self).toOpaque())
        if windows.pending { log("putting windows back after an unexpected end"); busy = true; windows.restore { self.busy = false; self.update() } }
        desk.onEnd = { [weak self] in self?.now = .none; self?.desk.stop(); self?.sides.forEach { $0.client?.link.end() } }
        link.onViewer = { [weak self] in self?.accept($0, $1) }
        link.onNewPair = { [weak self] in self?.sides.forEach { $0.client?.link.end() } }
        if testing { testPairing() } else if !link.isPaired { openPairing() }
    }

    // MARK: connections

    /// Tests pair by typing: "pair", then "yes" or "no".
    func testPairing() {
        link.onPairing = { log("pairing: \($0)") }
        DispatchQueue.global().async { while let l = readLine() { DispatchQueue.main.async { switch l { case "pair": self.link.openPairing(); case "yes": self.link.answer(true); case "no": self.link.answer(false); case "forget": self.forget(); default: self.testShare(l) } } } }
    }
    /// Tests copy and drag by typing: "copy <text>", "copyfiles <path>|<path>", "dragfiles <path>|<path>", "paste".
    func testShare(_ l: String) {
        let (word, rest) = (l.prefix { $0 != " " }, String(l.drop { $0 != " " }.dropFirst()))
        let urls = rest.split(separator: "|").map { URL(fileURLWithPath: String($0)) as NSURL }
        switch word {
        case "copy": share.board.clearContents(); share.board.setString(rest.replacingOccurrences(of: "\\r", with: "\r").replacingOccurrences(of: "\\n", with: "\n"), forType: .string)
        case "copyprivate": share.board.clearContents(); share.board.setString(rest, forType: .string); share.board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        case "copyfiles": share.board.clearContents(); share.board.writeObjects(urls)
        case "dragfiles": share.drag.clearContents(); share.drag.writeObjects(urls)
        case "paste":
            let files = (share.board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
            let text = share.board.string(forType: .string).map { Data($0.utf8) } ?? Data()
            log("pasteboard: text \(Wire.hash(text).map { String(format: "%02x", $0) }.joined()) files \(files.joined(separator: "|"))")
        default: break
        }
    }
    @objc func openPairing() { pairing.open() }
    /// Opening the app again shows pairing until a PC is paired.
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { if !link.isPaired { openPairing() }; return false }
    @objc func forget() { link.forget() }

    func json(_ d: Data?) -> [String: Any]? { d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }

    /// A window on the paired PC. Both computers have already proved who they are.
    func accept(_ c: Channel, _ r: Link.Request) {
        guard testing || CGPreflightScreenCaptureAccess() else { log("Screen Recording isn't allowed yet"); c.end(); return }
        let side = sides[r.side], old = side.client, client = Client(c)
        side.client = client; old?.link.end()
        client.onRoom = { [weak side] in side?.key() }
        c.onEnd = { [weak self, weak side, weak client, unowned c] in self?.share.ended(c); if let side, let client, side.client === client { self?.left(side) } }
        c.onMessage = { [weak self, weak side, weak client, unowned c] kind, d in
            guard let self, let side, let client, side.client === client else { return }
            if kind == .input { self.got(d, side, client) } else { self.share.got(kind, d, from: c) }
        }
        log("\(side.name): PC connected, \(r.width)x\(r.height)")
        side.stop(); side.size = (r.width & ~1, r.height & ~1)
        c.start()
        sharing()
        if desktop.here { client.hold() }
        update(after: 0.7)   // both windows report their size within a moment of each other
    }

    /// Copies go through the left window when it is there, otherwise the right.
    func sharing() { share.channel = sides.compactMap { $0.client?.link }.first }

    func got(_ d: Data, _ side: Side, _ client: Client) {
        guard let m = json(d) else { return }
        switch m["t"] as? String {
        case "key": side.key()
        case "s":   // once every few seconds: how the viewer is doing
            let lag = hostSeconds() * 1000 - ((m["at"] as? NSNumber)?.doubleValue ?? 0)
            let s = "\((m["fps"] as? NSNumber)?.intValue ?? 0) pictures/s, \(String(format: "%.1f", lag)) ms from capture to shown and back"
            stats[side.name] = s; log("\(side.name): \(s), \(client.rate())")
        case "r": side.input.releaseAll()
        default: let b = desk.bounds
            // On the way back to the Mac everything was let go. A late press must not stay held.
            guard case .sides = now, !desktop.here, !quitting, desk.running, b.width > 0 else { return }
            let t = m["t"] as? String
            if t == "d" { share.press() }
            // Let go outside both Mac windows with files on the move: cancel the drag here and send the files over.
            let out = t == "u" && m["out"] as? Bool == true ? share.dragged() : nil
            if out != nil { side.input.escape() }
            side.input.handle(m, bounds: CGRect(x: b.minX + CGFloat(side.x), y: b.minY, width: CGFloat(side.size.w), height: CGFloat(side.size.h)), all: b)
            if let out { share.offer(out, drop: true, on: client.link) }
        }
    }

    func left(_ side: Side) {
        guard side.client != nil else { return }
        side.client = nil; side.leftAt = hostSeconds(); sharing()
        side.stop(); desk.cut(for: sides); stats[side.name] = nil
        log("\(side.name): PC left")
        update(after: leaveDelay + 0.1)
    }

    // MARK: screens and windows

    /// What the Mac's screen should be: its own, or exactly the sides you can see.
    enum Layout: Equatable { case none, normal, sides([Int], [Int], Int) }   // side numbers, their widths, height
    private var now = Layout.normal, busy = false, quitting = false
    private var want: Layout {
        let s = sides.filter { $0.wanted }
        if quitting || desktop.here || s.isEmpty || !Desktop.monitor { return .normal }
        return .sides(s.map { $0.index }, s.map { $0.size.w }, s.map { $0.size.h }.max()!)
    }

    /// Every change comes through here. One switch finishes before the next starts, and then the newest state counts.
    func update(after s: Double = 0) {
        if s > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + s) { self.update() }; return }
        if desktop.here { sides.forEach { $0.client?.hold() } }
        guard !busy else { return }
        let w = want
        if w == now { connect(); return }
        busy = true; log("switching to \(w)")
        if w == .normal { now = .none }
        let done = { (ok: Bool) in self.now = ok ? w : .none; self.busy = false; log("switched"); if self.quitting && w == .normal { NSApp.reply(toApplicationShouldTerminate: true) } else { self.update() } }
        if case .sides(_, let widths, let h) = w { toSides(w, widths.reduce(0, +), h, done) } else { toNormal(done) }
    }

    /// Gives each connected window its part of the picture.
    private func connect() {
        guard case .sides(let on, let widths, _) = now else { return }
        var x = 0
        for (i, w) in zip(on, widths) { let s = sides[i]; if s.client != nil, s.size.w == w { s.start(w, s.size.h, at: x) }; x += w }
        desk.cut(for: sides)
    }

    private func toSides(_ to: Layout, _ w: Int, _ h: Int, _ done: @escaping (Bool) -> Void) {
        let go = {
            guard self.desk.start(w, h) else { self.sides.forEach { $0.client?.link.end() }; self.desk.stop(); self.wait(5) { done(false) }; return }
            self.now = to; self.connect()
            if testing { self.wait(0.5) { done(true) }; return }
            self.wait(1) {
                guard self.desk.running else { done(false); return }
                self.arrange()
                self.wait(1) {
                    guard self.desk.running, let v = self.area() else { done(false); return }
                    self.desk.aim()
                    self.windows.fit(v) {
                        // Optional: the apps named in "left_app" and "right_app" (bundle ids) take their own side.
                        if case .sides(let on, _, _) = self.now, on.count == 2 {
                            for (i, f) in ["left_app", "right_app"].enumerated() { if let app = setting(f) { self.bring(NSRunningApplication.runningApplications(withBundleIdentifier: app).first, i) } }
                        }
                        done(true)
                    }
                }
            }
        }
        if testing { go() } else { windows.remember(then: go) }
    }

    /// The real monitor first, so windows have somewhere to go back to.
    private func toNormal(_ done: @escaping (Bool) -> Void) {
        sides.forEach { $0.stop() }
        if testing { desk.stop(); wait(0.5) { done(true) }; return }
        CGRestorePermanentDisplayConfiguration()
        wait(0.7) { self.desk.stop(); self.wait(0.7) { self.windows.restore { done(true) } } }
    }
    private func wait(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

    /// Makes the side screen the only Mac screen. The real ones become copies of it. macOS undoes this when the app ends, even in a crash.
    private func arrange() {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { log("could not arrange the screens"); return }
        CGConfigureDisplayOrigin(config, desk.id, 0, 0)
        for i in Windows.online() where i != desk.id { CGConfigureDisplayMirrorOfDisplay(config, i, desk.id) }
        log("arranged: \(CGCompleteDisplayConfiguration(config, .forAppOnly).rawValue)")
    }
    /// The side screen without the menu bar and Dock.
    private func area() -> CGRect? {
        guard let s = NSScreen.screens.first(where: { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == desk.id }) else { return nil }
        let v = s.visibleFrame, b = CGDisplayBounds(desk.id)
        return CGRect(x: b.minX + v.minX - s.frame.minX, y: b.minY + s.frame.maxY - v.maxY, width: v.width, height: v.height)
    }
    func bring(_ app: NSRunningApplication?, _ side: Int) {
        guard let app, desk.id != 0, let v = area() else { return }
        let s = sides[side]
        windows.move(app.processIdentifier, to: CGRect(x: desk.bounds.minX + CGFloat(s.x), y: v.minY, width: CGFloat(s.size.w), height: v.height))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ t: String, _ a: Selector? = nil, tag: Int = 0) { let i = menu.addItem(withTitle: t, action: a, keyEquivalent: ""); i.target = self; i.tag = tag }
        if !CGPreflightScreenCaptureAccess() { add("Allow Screen Recording…", #selector(openScreen)) }
        if !AXIsProcessTrusted() { add("Allow Accessibility…", #selector(openAX)) }
        if link.lost { add("The pairing was lost. Pair a PC again.") }
        if let s = share.status { add(s) }
        for s in sides where link.isPaired { add("\(s.name.capitalized) side: \(s.client == nil ? "waiting for the PC" : stats[s.name] ?? "connected")") }
        menu.addItem(.separator())
        for s in sides where desk.id != 0 && s.client != nil { add("Move Front Window to \(s.name.capitalized) Side", #selector(bringFront), tag: s.index) }
        add(link.isPaired ? "Pair Another PC…" : "Pair a PC…", #selector(openPairing))
        if link.isPaired || link.lost { add("Forget This PC", #selector(forget)) }
        add("Quit Side Screens", #selector(quit))
    }
    @objc func bringFront(_ i: NSMenuItem) { bring(NSWorkspace.shared.frontmostApplication, i.tag) }
    @objc func openScreen() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
    @objc func openAX() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        if !busy && now == .normal { return .terminateNow }
        quitting = true; update(); return .terminateLater
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
