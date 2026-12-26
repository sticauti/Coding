// The Settings window's own process: what it shows, and what it asks AgentBar for.
import AppKit
import Observation
import SwiftUI

@Observable final class SettingsModel {
    var state = SettingsState()
    var showNames = Prefs.showNames { didSet { ask(.showNames, on: showNames) } }
    var shortcuts = Prefs.shortcuts { didSet { ask(.shortcuts, on: shortcuts) } }
    var lockWithMac = Prefs.lockWithMac { didSet { ask(.lockWithMac, on: lockWithMac) } }
    var dockIcon = Prefs.dockIcon { didSet { ask(.dockIcon, on: dockIcon) } }
    var look = Prefs.look { didSet { ask(.look, text: look) } }
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    func icon(_ path: String) -> NSImage {
        if let i = icons[path] { return i }
        let i = Item.icon(URL(fileURLWithPath: path)); icons[path] = i; return i
    }
    func ask(_ action: SettingsRequest.Action, id: Int = 0, on: Bool = false, text: String = "") {
        guard var d = try? JSONEncoder().encode(SettingsRequest(action: action, id: id, on: on, text: text)) else { return }
        d.append(10)
        if let main = NSRunningApplication(processIdentifier: getppid()) { NSApp.yieldActivation(to: main) }  // it may need to show an alert
        try? FileHandle.standardOutput.write(contentsOf: d)
    }
}

final class SettingsApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = SettingsModel()
    private var window: NSWindow!

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared, me = SettingsApp()
        app.setActivationPolicy(.accessory); app.delegate = me
        withExtendedLifetime(me) { app.run() }
        exit(0)
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        AgentBar.buildMainMenu()
        // Bytes until the pipe closes, which means AgentBar is gone.
        Thread.detachNewThread { [self] in
            while let line = readLine(strippingNewline: true) {
                guard let s = try? JSONDecoder().decode(SettingsState.self, from: Data(line.utf8)) else { continue }
                DispatchQueue.main.async { self.show(s) }
            }
            exit(0)
        }
    }
    private func show(_ s: SettingsState) {
        let summoned = window == nil || s.summons != model.state.summons
        model.state = s; NSApp.appearance = Prefs.appearance(model.look)
        if window == nil {
            window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = "AgentBar Settings"; window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.isReleasedWhenClosed = false; window.delegate = self; window.setContentSize(NSSize(width: 720, height: 540)); window.center()
        }
        if summoned { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    }
    func windowWillClose(_ n: Notification) { exit(0) }
}
