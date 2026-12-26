// Moves the G9 with the keyboard: Keychron on this Mac = Mac's input, Keychron gone = PC's input.
// It only hears that the USB device arrived or left. It never opens the keyboard, so it can't see keys.
// Sends the exact input, never a toggle. Idle until macOS reports a change; no polling.
import AppKit
import IOKit
import IOKit.usb

let base = NSHomeDirectory() + "/.local/share/mon-switch"
let vendor = 0x3434, product = 0x10F3
let testing = CommandLine.arguments.contains("--test")   // commands from stdin, nothing is sent to the monitor
let settle = 0.8                                          // a USB blip shorter than this does nothing
let quiet = testing ? 2.0 : 10.0                          // after login and after wake
func log(_ s: String) { print(ISO8601DateFormatter().string(from: Date()), s) }

/// Same SmartThings command line tool, monitor id and input names as PageUpSwitch.
func st(_ args: [String]) -> (Int32, Data) {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/local/bin/node")
    p.arguments = [base + "/st/node_modules/.bin/smartthings"] + args
    p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, Data()) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if p.isRunning { p.terminate() } }
    let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, d)
}

final class Switch {
    private let queue = DispatchQueue(label: "monitor")
    private var known = false, asleep = false, quietUntil = Date.distantPast, check: DispatchWorkItem?
    private let port = IONotificationPortCreate(kIOMainPortDefault)
    var fakeKeyboard = true, fakeMonitor = true

    private var match: NSMutableDictionary {
        let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        m["idVendor"] = vendor; m["idProduct"] = product; return m
    }
    func keyboardHere() -> Bool {
        if testing { return fakeKeyboard }
        let s = IOServiceGetMatchingService(kIOMainPortDefault, match); defer { IOObjectRelease(s) }
        return s != 0
    }
    /// The G9 stays connected to the Mac while it shows the PC, so this is false only when it is unplugged.
    func monitorHere() -> Bool {
        if testing { return fakeMonitor }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).contains { CGDisplayVendorNumber($0) == 0x4C2D }   // Samsung
    }

    func start() {
        known = keyboardHere(); quietUntil = Date() + quiet
        log("started: Keychron \(known ? "on the Mac" : "not on the Mac"), monitor \(monitorHere() ? "connected" : "not connected")")
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var list: io_iterator_t = 0
            let r = IOServiceAddMatchingNotification(port, kind, match, { me, list in
                while case let s = IOIteratorNext(list), s != 0 { IOObjectRelease(s) }
                Unmanaged<Switch>.fromOpaque(me!).takeUnretainedValue().changed()
            }, me, &list)
            if r != KERN_SUCCESS { log("could not watch for the keyboard: \(r)"); exit(1) }
            while case let s = IOIteratorNext(list), s != 0 { IOObjectRelease(s) }   // already here: arms the notice, switches nothing
        }
        let c = NSWorkspace.shared.notificationCenter
        c.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in self.sleep() }
        c.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in self.wake() }
    }
    func sleep() { asleep = true }
    func wake() { asleep = false; quietUntil = Date() + quiet; log("woke up"); changed() }

    /// Every arrival or departure restarts the wait, then the keyboard's state is looked up fresh.
    func changed() {
        check?.cancel()
        let w = DispatchWorkItem { self.settled() }
        check = w; DispatchQueue.main.asyncAfter(deadline: .now() + settle, execute: w)
    }
    private func settled() {
        let here = keyboardHere()
        guard here != known else { log("no real move, nothing switched"); return }
        known = here
        let what = here ? "Keychron arrived" : "Keychron left"
        if asleep || Date() < quietUntil { log("\(what) around login or sleep, nothing switched"); return }
        guard monitorHere() else { log("\(what), monitor not connected, nothing switched"); return }
        log("\(what) -> \(here ? "Mac" : "PC")")
        queue.async { self.set(here) }
    }
    private func set(_ mac: Bool) {
        // If the keyboard has moved again meanwhile, only the newest move counts.
        func current() -> Bool { DispatchQueue.main.sync { known == mac } }
        let input = mac ? "HDMI1" : "Display Port", id = (try? String(contentsOfFile: base + "/monitor-id", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for attempt in 1...2 {
            guard current() else { log("skipped \(input), the keyboard moved again"); return }
            let t = Date()
            if testing { log("WOULD SET \(input)"); Thread.sleep(forTimeInterval: 1.3); return }
            let r = st(["devices:commands", id, "main:samsungvd.mediaInputSource:setInputSource(\"\(input)\")"]).0
            log("set \(input) exit \(r) in \(String(format: "%.1f", Date().timeIntervalSince(t)))s")
            if r == 0 { break }
            if attempt == 2 { NSSound(named: "Basso")?.play(); return }
        }
        Thread.sleep(forTimeInterval: 1.5)
        guard current() else { return }
        let (c, d) = st(["devices:capability-status", id, "main", "samsungvd.mediaInputSource", "--json"])
        let now = ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["inputSource"] as? [String: Any])?["value"] as? String
        log(c == 0 && now != nil ? "monitor reports \(now!)\(now == input ? ", right" : ", NOT \(input)")" : "could not read the monitor's input back")
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let s = Switch()
s.start()
if testing {
    DispatchQueue.global().async {
        while let l = readLine() { DispatchQueue.main.async {
            print("  [\(l)]")
            switch l { case "on": s.fakeKeyboard = true; s.changed(); case "off": s.fakeKeyboard = false; s.changed()
            case "sleep": s.sleep(); case "wake": s.wake(); case "undock": s.fakeMonitor = false; case "dock": s.fakeMonitor = true; default: break }
        } }
        exit(0)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.run()
