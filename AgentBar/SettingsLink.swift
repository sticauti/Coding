// The Settings window runs as a second, short-lived AgentBar process, so closing it gives all its memory back.
// The two talk over a private pipe that no other program can reach. The window only shows and asks;
// every action, and every PIN check, happens in AgentBar itself.
import AppKit
import ServiceManagement

enum Prefs {
    static let d = UserDefaults.standard
    static func bool(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }
    static var showNames: Bool { bool("showNames", true) }
    static var shortcuts: Bool { bool("shortcuts", true) }
    static var lockWithMac: Bool { bool("lockWithMac", false) }
    static var dockIcon: Bool { bool("dockIcon", true) }
    static var policy: NSApplication.ActivationPolicy { dockIcon ? .regular : .accessory }
    static var look: String { d.string(forKey: "look") ?? "system" }
    static var appearance: NSAppearance? { appearance(look) }
    static func appearance(_ look: String) -> NSAppearance? {
        switch look { case "light": NSAppearance(named: .aqua); case "dark": NSAppearance(named: .darkAqua); default: nil }
    }
}

/// What AgentBar tells the window.
struct SettingsState: Codable, Equatable {
    struct App: Codable, Equatable, Identifiable { let id: Int, name: String, path: String, isOpen: Bool, locks: Bool }
    struct Stack: Codable, Equatable, Identifiable { let id: Int, name: String, isOn: Bool, isMinimized: Bool, isLocked: Bool, apps: [App] }
    var stacks: [Stack] = []
    var hasPIN = false, opensAtLogin = false, loginProblem = ""
    var refusals = 0  // goes up when a switch has to go back
    var summons = 0  // goes up when the window should come to the front
}

/// What the window asks for.
struct SettingsRequest: Codable {
    enum Action: String, Codable { case toggle, lock, remove, addApp, rename, delete, new, pin, lockAll, login, look, showNames, shortcuts, lockWithMac, dockIcon, uninstall }
    let action: Action
    var id = 0, on = false, text = ""
}

/// AgentBar's end.
final class SettingsLink {
    unowned let host: AgentBar
    private let process = Process(), send = Pipe(), receive = Pipe()
    var state = SettingsState()
    private var last: SettingsState?, rest = Data(), queued = false
    var pid: pid_t { process.processIdentifier }

    init?(host: AgentBar) {
        self.host = host
        process.executableURL = Bundle.main.executableURL; process.arguments = ["--settings"]
        process.standardInput = send; process.standardOutput = receive
        process.terminationHandler = { [weak self] _ in DispatchQueue.main.async { if let self { self.receive.fileHandleForReading.readabilityHandler = nil; if self.host.settings === self { self.host.settings = nil } } } }
        receive.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            // Not the main queue: an alert opened from there would hold up everything else on it.
            RunLoop.main.perform(inModes: [.default]) { self?.received(d) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        let fd = send.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1); _ = fcntl(fd, F_SETFL, O_NONBLOCK)  // a closed or stuck window can't hurt us
        guard (try? process.run()) != nil else { return nil }
        try? send.fileHandleForReading.close(); try? receive.fileHandleForWriting.close()
        askSystem(); reload()
    }
    /// Too slow to ask on every change.
    private func askSystem() { state.hasPIN = PIN.isSet; state.opensAtLogin = SMAppService.mainApp.status == .enabled }
    func close() { process.terminate() }
    func summon() {
        if let app = NSRunningApplication(processIdentifier: pid) { NSApp.yieldActivation(to: app) }
        state.summons += 1; askSystem(); push()
    }
    /// Several changes in a row become one message.
    func reload() {
        if queued { return }
        queued = true
        DispatchQueue.main.async { [weak self] in self?.queued = false; self?.push() }
    }
    private func push() {
        state.stacks = host.stacks.map { s in
            .init(id: ObjectIdentifier(s).hashValue, name: s.name, isOn: s.on, isMinimized: s.minimized, isLocked: s.locked,
                  apps: s.items.map { .init(id: ObjectIdentifier($0).hashValue, name: $0.name, path: $0.url.path, isOpen: $0.win != nil, locks: $0.protect) })
        }
        guard state != last, var d = try? JSONEncoder().encode(state) else { return }
        last = state; d.append(10)
        let n = d.withUnsafeBytes { write(send.fileHandleForWriting.fileDescriptor, $0.baseAddress, d.count) }
        if n != d.count { close() }
    }
    private func received(_ d: Data) {
        rest.append(d)
        while let end = rest.firstIndex(of: 10) {
            let line = rest[..<end]; rest = Data(rest[rest.index(after: end)...])
            if let r = try? JSONDecoder().decode(SettingsRequest.self, from: line) { act(r) }
        }
        handBack(); push()
    }
    /// An alert took the front; give it back to the window.
    func handBack() {
        if NSApp.isActive, !host.authenticating, NSApp.modalWindow == nil, let app = NSRunningApplication(processIdentifier: pid), !host.stacks.contains(where: { $0.cover?.isKeyWindow == true }) {
            NSApp.yieldActivation(to: app); app.activate()
        }
    }
    private func act(_ r: SettingsRequest) {
        let s = host.stacks.first { ObjectIdentifier($0).hashValue == r.id }
        let i = host.stacks.lazy.flatMap { $0.items }.first { ObjectIdentifier($0).hashValue == r.id }
        switch r.action {
        case .toggle: if let s, s.on != r.on { host.toggle(s); if s.on != r.on { state.refusals += 1 } }
        case .lock: if let i, i.protect != r.on { i.stack?.toggleLock(i) }
        case .remove: if let i { host.takeOut(i) }
        case .addApp: if let s { host.addApp(to: s) }
        case .rename: if let s { host.rename(s) }
        case .delete: if let s { host.confirmDelete(s) }
        case .new: host.menuNew()
        case .pin: host.menuPIN()
        case .lockAll: host.menuLockAll()
        case .uninstall: host.uninstall()
        case .login: setLogin(r.on); if state.opensAtLogin != r.on { state.refusals += 1 }
        case .look: Prefs.d.set(r.text, forKey: "look"); host.applyPrefs()
        case .showNames, .shortcuts, .lockWithMac, .dockIcon: Prefs.d.set(r.on, forKey: r.action.rawValue); host.applyPrefs()
        }
    }
    private func setLogin(_ yes: Bool) {
        Prefs.d.set(true, forKey: "loginSet")  // your choice from here on
        do { yes ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister(); state.loginProblem = "" }
        catch { state.loginProblem = "macOS said no. Check System Settings › General › Login Items." }
        askSystem(); let opens = state.opensAtLogin
        if yes, state.loginProblem.isEmpty, !opens { state.loginProblem = "Allow AgentBar in System Settings › General › Login Items." }
    }
}
