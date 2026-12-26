// AgentBar: stacks. Each stack is one window with a row of logos on top; the real windows are stacked in
// the same spot under the logos, so clicking a logo swaps which one you see.
// macOS can't embed another app's window, so we line the real ones up via Accessibility.
//
// It must stay light: everything reacts to an event. No timer runs while nothing is moving or opening.
import AppKit
import Carbon.HIToolbox
import CommonCrypto
import LocalAuthentication
import ServiceManagement

let barHeight: CGFloat = 44
func commandDown() -> Bool { NSEvent.modifierFlags.contains(.command) }
var trusted = false  // Accessibility permission; asking the system each time costs a round trip
// Ticked to begin with when you choose the apps for your first stack, if you have them.
let builtIn = ["com.google.GeminiMacOS", "com.meta.endo", "com.anthropic.claudefordesktop",
               "com.openai.codex", "com.t3tools.t3code"]

// All rects are in Accessibility/CoreGraphics space (origin top-left of the main display).
var mainHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }
func flip(_ r: CGRect) -> CGRect {
    CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
}
func flip(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: mainHeight - p.y) }
func near(_ a: CGRect, _ b: CGRect) -> Bool { near(a.origin, b.origin) && near(a.size, b.size) }
func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 2 && abs(a.y - b.y) < 2 }
func near(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2 }

/// The displays' sizes and positions, straight from the window server: right even before AppKit has heard of a change.
var layoutNow: String {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).map { NSStringFromRect(CGDisplayBounds($0)) }.sorted().joined(separator: " ")
}

/// The window server's number for a window. Not in Apple's headers, but the only exact way to get it.
@_silgen_name("_AXUIElementGetWindow") func AXWindowNumber(_ e: AXUIElement, _ n: UnsafeMutablePointer<CGWindowID>) -> AXError

// MARK: another app's window. Every call here is a round trip to that app, so make few.

struct Window: Equatable {
    let el: AXUIElement
    static func == (a: Window, b: Window) -> Bool { CFEqual(a.el, b.el) }

    /// The app's normal windows, main one first.
    static func all(of app: NSRunningApplication) -> [Window] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var list = (get(root, kAXWindowsAttribute) as? [AXUIElement] ?? []).map(Window.init)
        if let main = main(of: app) { list.removeAll { $0 == main }; list.insert(main, at: 0) }
        return list.filter { get($0.el, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole }
    }
    static func main(of app: NSRunningApplication) -> Window? {
        guard let m = get(AXUIElementCreateApplication(app.processIdentifier), kAXMainWindowAttribute),
              CFGetTypeID(m) == AXUIElementGetTypeID() else { return nil }
        return Window(el: m as! AXUIElement)
    }
    static func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    /// Closed, as opposed to merely slow to answer.
    var isGone: Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &v) == .invalidUIElement
    }
    /// False when the app is frozen: every further call would wait out the timeout too.
    var answers: Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &v) != .cannotComplete
    }
    var title: String { Self.get(el, kAXTitleAttribute) as? String ?? "" }
    var document: String? { Self.get(el, kAXDocumentAttribute) as? String }

    /// Position and size in one round trip; nil if the window is gone, busy or full screen.
    var frame: CGRect? {
        var out: CFArray?
        let keys = [kAXPositionAttribute, kAXSizeAttribute, "AXFullScreen"] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(el, keys, [], &out) == .success,
              let v = out as? [AnyObject], v.count == 3, v[2] as? Bool != true else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard CFGetTypeID(v[0]) == AXValueGetTypeID(), AXValueGetValue(v[0] as! AXValue, .cgPoint, &pt),
              CFGetTypeID(v[1]) == AXValueGetTypeID(), AXValueGetValue(v[1] as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    /// Some tools switch an app to "enhanced" accessibility, often Finder. macOS then animates every move we ask for, so the
    /// window trails its bar, and a move right after a resize gets lost. Off for the moment we need, then back as it was.
    private func atOnce<T>(_ go: () -> T) -> T {
        var pid: pid_t = 0; AXUIElementGetPid(el, &pid)
        let app = AXUIElementCreateApplication(pid), key = "AXEnhancedUserInterface"
        guard Window.get(app, key) as? Bool == true else { return go() }
        AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanFalse)
        defer { AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue) }
        return go()
    }
    /// False when its app doesn't answer.
    @discardableResult func move(to p: CGPoint) -> Bool { atOnce { put(p) } }
    @discardableResult private func put(_ p: CGPoint) -> Bool {
        var p = p
        return AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!) != .cannotComplete
    }
    func resize(to s: CGSize) {
        var s = s
        AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
    }
    /// Returns where the window ended up; some can't take every size.
    @discardableResult func set(_ r: CGRect) -> CGRect? {
        guard let now = frame else { return nil }
        return near(now, r) ? now : atOnce { fill(r, from: now) }
    }
    private func fill(_ r: CGRect, from now: CGRect) -> CGRect? {
        if near(now.size, r.size) { put(r.origin) }
        else {
            resize(to: r.size)
            // Usually that was it, and the window doesn't have to lay itself out twice.
            if let f = frame, near(f.size, r.size) {
                if near(f, r) { return f }
                put(r.origin); return frame
            }
            // A window that can't get that wide (System Settings) goes in the middle.
            let w = frame?.width ?? r.width
            put(CGPoint(x: r.minX + max(0, (r.width - w) / 2).rounded(), y: r.minY))
            resize(to: r.size)  // again: macOS clamps size to the old position
            if let f = frame, abs(f.width - w) > 2 { put(CGPoint(x: r.minX + max(0, (r.width - f.width) / 2).rounded(), y: r.minY)) }
        }
        return frame
    }
    func raise() {
        AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)  // picks this window among the app's others
        AXUIElementPerformAction(el, kAXRaiseAction as CFString)
    }
}

/// A window as the window server sees it, front to back.
struct ScreenWindow {
    let pid: pid_t, number: Int, bounds: CGRect
    static func list(_ opt: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements], _ id: CGWindowID = kCGNullWindowID) -> [ScreenWindow] {
        (CGWindowListCopyWindowInfo(opt, id) as? [[String: Any]] ?? []).compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let n = w[kCGWindowNumber as String] as? Int, let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b) else { return nil }
            return ScreenWindow(pid: pid, number: n, bounds: r)
        }
    }
    var now: ScreenWindow? { Self.list(.optionIncludingWindow, CGWindowID(number)).first }
}

// MARK: Finder. Its windows don't expose their folder through Accessibility, so ask Finder itself.

enum Finder {
    static let id = "com.apple.finder"
    /// macOS asks once whether AgentBar may talk to Finder. Never call with ask = true on the main thread.
    static func allowed(ask: Bool) -> Bool {
        let t = NSAppleEventDescriptor(bundleIdentifier: id)
        return AEDeterminePermissionToAutomateTarget(t.aeDesc, typeWildCard, typeWildCard, ask) == noErr
    }
    /// "URL of target of Finder window id n". Finder's window ids are the window server's.
    static func folder(ofWindow n: Int) -> String? {
        func code(_ s: String) -> OSType { s.utf8.reduce(0) { $0 << 8 | OSType($1) } }
        func spec(want: String, form: String, _ seld: NSAppleEventDescriptor, from: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            let r = NSAppleEventDescriptor.record()
            r.setDescriptor(.init(typeCode: code(want)), forKeyword: code("want"))
            r.setDescriptor(.init(enumCode: code(form)), forKeyword: code("form"))
            r.setDescriptor(seld, forKeyword: code("seld")); r.setDescriptor(from, forKeyword: code("from"))
            return r.coerce(toDescriptorType: typeObjectSpecifier)!
        }
        let win = spec(want: "brow", form: "ID  ", .init(int32: Int32(n)), from: .null())
        let target = spec(want: "prop", form: "prop", .init(typeCode: code("fvtg")), from: win)
        let url = spec(want: "prop", form: "prop", .init(typeCode: code("pURL")), from: target)
        let e = NSAppleEventDescriptor(eventClass: code("core"), eventID: code("getd"), targetDescriptor: .init(bundleIdentifier: id),
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        e.setParam(url, forKeyword: keyDirectObject)
        let s = (try? e.sendEvent(options: .waitForReply, timeout: 1))?.paramDescriptor(forKeyword: keyDirectObject)?.stringValue
        return s.flatMap { $0.hasPrefix("file:") ? $0 : nil }
    }
}

// MARK: bar views. Clicks must not pull our window in front of the agent's window.

final class LogoButton: NSButton, NSDraggingSource {
    var selected = false { didSet { needsDisplay = true } }
    var badge = false { didSet { if badge != oldValue { needsDisplay = true } } }  // this one locks itself
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)) }
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    var onMenu: (() -> NSMenu)?
    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
    // Shown by us: AppKit's own way brings our panel in front of the window it belongs behind.
    override func rightMouseDown(with event: NSEvent) {
        if let m = onMenu?(), let w = window { m.popUp(positioning: nil, at: w.convertPoint(toScreen: event.locationInWindow), in: nil) }
    }
    var onDrag: ((NSPoint) -> Void)?, onDrop: ((NSPoint) -> Void)?
    private var down: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    // Not calling super: NSButton's own tracking would swallow the drag.
    override func mouseDown(with event: NSEvent) { NSApp.preventWindowOrdering(); down = event }
    override func mouseUp(with event: NSEvent) {
        if down != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { sendAction(action, to: target) }
        down = nil
    }
    override func mouseDragged(with event: NSEvent) {
        guard onDrop != nil, let d = down, let image,
              hypot(event.locationInWindow.x - d.locationInWindow.x, event.locationInWindow.y - d.locationInWindow.y) > 5 else { return }
        down = nil
        let item = NSPasteboardItem()  // private type, so no other app accepts the drop
        item.setString("", forType: .init("agentbar.logo"))
        let drag = NSDraggingItem(pasteboardWriter: item)
        drag.setDraggingFrame(NSRect(x: bounds.midX - 14, y: bounds.midY - 14, width: 28, height: 28), contents: image)
        beginDraggingSession(with: [drag], event: d, source: self).animatesToStartingPositionsOnCancelOrFail = false
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .move }
    func draggingSession(_ s: NSDraggingSession, movedTo p: NSPoint) { onDrag?(p) }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { onDrop?(p) }

    override func draw(_ dirtyRect: NSRect) {
        if selected {
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        } else if hovered {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        }
        super.draw(dirtyRect)
        if badge { Self.lock?.draw(in: NSRect(x: bounds.maxX - 16, y: isFlipped ? bounds.maxY - 15 : 1, width: 14, height: 14), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
    }
    static let lock = NSImage(systemSymbolName: "lock.circle.fill", accessibilityDescription: "Locks itself")?
        .withSymbolConfiguration(.init(paletteColors: [.white, .systemOrange]))
}

final class BarView: NSView {
    var glowing = false { didSet { if glowing != oldValue { needsDisplay = true } } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {  // colors follow light and dark mode
        layer!.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer!.borderColor = (glowing ? NSColor.controlAccentColor : .separatorColor).cgColor
        layer!.borderWidth = glowing ? 4 : 1
    }
    var onDrag: ((CGSize) -> Void)?, onDrop: (() -> Void)?
    private var last = NSPoint.zero
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override func mouseDown(with event: NSEvent) { NSApp.preventWindowOrdering(); last = NSEvent.mouseLocation }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        onDrag?(CGSize(width: p.x - last.x, height: last.y - p.y)); last = p
    }
    override func mouseUp(with event: NSEvent) { onDrop?() }
}

/// Borderless windows report themselves as system dialogs, which Rectangle and friends refuse to snap.
final class BarPanel: NSPanel {
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .standardWindow }
    /// A click brings our window forward when the button comes up, even after preventWindowOrdering(). So back behind the
    /// real window: before the click does anything (a menu may stay open), and after it (at the edges macOS keeps the click).
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseUp { goBack() }
        super.sendEvent(e)
        if e.type == .leftMouseUp || e.type == .leftMouseDown { goBack() }
    }
    private func goBack() { if let s = delegate as? Stack, s.on, !s.minimized { s.slotBehind() } }
}

// MARK: locking. A plain cover that takes the clicks and the typing, while the locked window waits out of sight. A privacy screen, not encryption.

/// Kept in the login Keychain: macOS encrypts it and lets only this signed app read it. It never syncs or leaves
/// this Mac, and even there it's only a salted, slow hash, never the PIN. It is never logged.
enum PIN {
    /// 32 bytes of salt and 32 of hash, then the wrong tries in a row and until when to wait. All in one item, so nobody can
    /// clear the tries and keep the PIN: without the item, it takes Touch ID or the Mac's password.
    private static let item: [CFString: Any] =
        [kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "AgentBarTest", kSecAttrAccount: "pin"]
    private static var saved: Data? {
        var out: CFTypeRef?
        let q = item.merging([kSecReturnData: true]) { a, _ in a }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, d.count >= 64 else { return nil }
        return d
    }
    private static func store(_ d: Data) -> Bool {
        let r = SecItemUpdate(item as CFDictionary, [kSecValueData: d] as CFDictionary)
        if r != errSecItemNotFound { return r == errSecSuccess }
        let new = item.merging([kSecValueData: d, kSecAttrLabel: "AgentBar PIN (hash)", kSecAttrSynchronizable: false]) { a, _ in a }
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }
    static func forget() { SecItemDelete(item as CFDictionary) }
    static var isSet: Bool { SecItemCopyMatching(item as CFDictionary, nil) == errSecSuccess }
    private static func hash(_ pin: String, _ salt: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 32), p = Array(pin.utf8).map { Int8(bitPattern: $0) }; let s = [UInt8](salt)
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p, p.count, s, s.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &out, 32)
        memset_s(&p, p.count, 0, p.count)
        return salt + Data(out)
    }
    @discardableResult static func set(_ pin: String) -> Bool { store(hash(pin, Data((0..<32).map { _ in UInt8.random(in: 0...255) }))) }

    private static func tries(_ d: Data) -> (misses: Int, wait: Double) {
        let v = String(decoding: d.dropFirst(64), as: UTF8.self).split(separator: " ")
        return v.count == 2 ? (max(0, Int(v[0]) ?? 0), Double(v[1]) ?? 0) : (0, 0)
    }
    /// Seconds left to wait. Never longer than the longest wait, whatever the clock did.
    private static var left: Double { saved.map { min(tries($0).wait - Date().timeIntervalSince1970, 1920) } ?? 0 }
    static var waiting: Bool { left > 0 }
    static func matches(_ pin: String) -> Bool {
        guard !pin.isEmpty, let saved, !waiting else { return false }
        let known = Data(saved.prefix(64)), n = tries(saved).misses + 1
        let wait = n % 5 == 0 ? Date().timeIntervalSince1970 + 30 * pow(2, Double(min(n / 5 - 1, 6))) : 0  // 30 s, 1 min, 2 min…
        guard store(known + Data("\(n) \(wait)".utf8)) else { return false }  // counted before checking, so quitting in between isn't a free try
        // Takes the same time wherever the first difference is.
        let h = hash(pin, known.prefix(32))
        guard h.withUnsafeBytes({ x in known.withUnsafeBytes { y in timingsafe_bcmp(x.baseAddress!, y.baseAddress!, 64) } }) == 0 else { return false }
        _ = store(known); return true
    }
    static var problem: String { waiting ? "Too many tries. Wait \(Int(left.rounded(.up))) seconds." : "Wrong PIN" }
}

/// A plain gray page over the stack. The locked window isn't behind it: it's tucked away until you unlock.
final class CoverView: NSView {
    // A color on the layer, not a drawing: a full-size picture of plain gray would cost 4 bytes per pixel.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer!.backgroundColor = Cover.gray.cgColor }
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

final class Cover: NSPanel {
    let icon = NSImageView(), titleLine = NSTextField(labelWithString: ""), field = NSSecureTextField(), note = NSTextField(labelWithString: " ")
    var onPIN: ((String) -> Void)?, onOther: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {}
    // Only we may move it; other programs could otherwise push it aside.
    private var ours = false
    func place(_ r: NSRect) { ours = true; setFrame(r, display: true); ours = false }
    override func setFrame(_ r: NSRect, display: Bool) { if ours { super.setFrame(r, display: display) } }
    override func setFrameOrigin(_ p: NSPoint) { if ours { super.setFrameOrigin(p) } }
    override func setContentSize(_ s: NSSize) { if ours { super.setContentSize(s) } }
    static let gray = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? NSColor(white: 0.88, alpha: 1) : NSColor(white: 0.19, alpha: 1) }
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating  // above every ordinary window, so nothing locked can come out in front
        isMovable = false; canHide = false; hidesOnDeactivate = false; isReleasedWhenClosed = false
        isOpaque = true; backgroundColor = Self.gray; hasShadow = false
        let v = CoverView(); v.wantsLayer = true
        v.onClick = { [weak self] in self?.takeKeys() }
        icon.imageScaling = .scaleProportionallyUpOrDown; icon.symbolConfiguration = .init(pointSize: 40, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        titleLine.font = .systemFont(ofSize: 20, weight: .semibold); titleLine.lineBreakMode = .byTruncatingTail
        field.placeholderString = "Enter PIN"; field.alignment = .center; field.font = .systemFont(ofSize: 15)
        field.bezelStyle = .roundedBezel; field.controlSize = .large
        field.target = self; field.action = #selector(entered); (field.cell as! NSTextFieldCell).sendsActionOnEndEditing = false
        note.textColor = .secondaryLabelColor; note.font = .systemFont(ofSize: 12)
        let other = NSButton(title: "Use Touch ID or Mac Password", target: self, action: #selector(useOther))
        other.isBordered = false; other.contentTintColor = .linkColor; other.font = .systemFont(ofSize: 12)
        let box = NSStackView(views: [icon, titleLine, field, note, other]); box.orientation = .vertical; box.spacing = 10
        box.setCustomSpacing(18, after: titleLine); box.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(box)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 72), icon.heightAnchor.constraint(equalToConstant: 72),
            field.widthAnchor.constraint(equalToConstant: 220),
            box.centerXAnchor.constraint(equalTo: v.centerXAnchor), box.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            box.widthAnchor.constraint(lessThanOrEqualTo: v.widthAnchor, constant: -40),
        ])
        contentView = v
    }
    private var shown = ""
    func describe(_ name: String, _ app: URL?) {
        let key = name + (app?.path ?? ""); if key == shown { return }
        shown = key; titleLine.stringValue = "\(name) is locked"
        icon.image = app.map { Item.icon($0, 72) } ?? NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
    }
    @objc func entered() { let p = field.stringValue; field.stringValue = ""; if !p.isEmpty { onPIN?(p) } }
    @objc func useOther() { onOther?() }
    /// Bring the keyboard here, away from the app underneath.
    func takeKeys() {
        NSApp.activate(ignoringOtherApps: true)
        makeKey(); if field.currentEditor() == nil { makeFirstResponder(field) }
    }
}

// MARK: one logo and the window behind it

final class Item {
    let id: String        // bundle id
    let name: String
    let url: URL
    var title: String     // title and doc find the same window again among several of one app
    var doc: String?      // file or folder it shows; lets us reopen exactly that
    weak var stack: Stack?
    let button = LogoButton(title: "", target: nil, action: nil)
    let queue = DispatchQueue(label: "agentbar.window")  // moves this window while it's hidden; one each, so a slow app holds up no other
    private(set) var win: Window?
    private(set) var pid: pid_t = 0
    private var observer: AXObserver?
    private var windowNumber: Int?
    var original: CGRect? // where the window was before we touched it
    var protect = false { didSet { button.badge = protect } }  // you chose to lock this one: it locks again whenever you switch away
    var locked = false
    var covered: Bool { locked || stack?.locked == true }
    var closing = false   // you closed its app from the logo
    var waiting = false   // its app is opening; a window should turn up

    init?(id: String, title: String = "", doc: String? = nil) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        self.id = id; self.url = url; self.title = title; self.doc = doc
        // OpenAI ships Codex inside ChatGPT.app, so name it by what it is used for here.
        name = id == "com.openai.codex" ? "Codex" : url.deletingPathExtension().lastPathComponent
        button.image = Self.icon(url); button.isBordered = false; button.imagePosition = .imageOnly
        button.setAccessibilityLabel(name)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
    }
    deinit { unwatch() }

    /// Just the pixels we show. App icons carry sizes up to 1024 px, megabytes each.
    /// Its app is frozen, so its window can't be brought back now; letting go of it would lose it out of sight.
    var stuck: Bool { win.map { !$0.answers } ?? false }
    static func icon(_ url: URL, _ pt: CGFloat = 28) -> NSImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pt) * 2, pixelsHigh: Int(pt) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: pt, height: pt)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSWorkspace.shared.icon(forFile: url.path).draw(in: NSRect(x: 0, y: 0, width: pt, height: pt))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size); image.addRepresentation(rep)
        return image
    }

    var app: NSRunningApplication? {
        win != nil ? NSRunningApplication(processIdentifier: pid) : NSRunningApplication.runningApplications(withBundleIdentifier: id).first
    }

    func take(_ w: Window, _ p: pid_t, from: CGRect? = nil) {
        unwatch(); win = w; pid = p; windowNumber = nil; waiting = false; closing = false
        if original == nil { original = Stack.seen(from ?? w.frame) }
        watch()
    }
    func lose() { unwatch(); win = nil; windowNumber = nil; locked = protect }

    /// Window-server number, needed to slot our window directly behind this one. Looked up once.
    var number: Int? {
        if let windowNumber { return windowNumber }
        guard let win else { return nil }
        var n: CGWindowID = 0
        if AXWindowNumber(win.el, &n) == .success, n != 0 { windowNumber = Int(n); return windowNumber }
        guard let f = win.frame else { return nil }
        let mine = ScreenWindow.list().filter { $0.pid == pid }
        windowNumber = mine.first { near($0.bounds, f) }?.number
        // Just after a move the window server still lists the old position, hence the fallback.
        return windowNumber ?? mine.first { $0.bounds.height > 200 }?.number
    }

    /// Hear when the window is moved, resized or closed.
    func watch() {
        guard observer == nil, let win else { return }
        var o: AXObserver?
        AXObserverCreate(pid, { _, _, name, ctx in
            let i = Unmanaged<Item>.fromOpaque(ctx!).takeUnretainedValue()
            i.stack?.heard(name as String, i)
        }, &o)
        guard let o else { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        // Titles change all day in chat apps; only follow them where they mean "went to another folder".
        for n in [kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification] + (id == Finder.id ? [kAXTitleChangedNotification] : []) {
            AXObserverAddNotification(o, win.el, n as CFString, me)
        }
        AXObserverAddNotification(o, AXUIElementCreateApplication(pid), kAXFocusedWindowChangedNotification as CFString, me)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
        observer = o
    }
    func unwatch() {
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes) }
        observer = nil
    }
}

// MARK: one stack: a bar and the windows under it

final class Stack: NSObject, NSWindowDelegate {
    unowned let host: AgentBar
    var name: String { didSet { nameChanged() } }
    var on = false
    var items: [Item] = []
    var missing: [[String: String]] = []  // saved logos whose app can't be found right now; kept for later
    var current: Item? { didSet { if oldValue !== current { wantOpen = false; if let o = oldValue, o.protect {
        o.locked = true  // and out of the way at once, so ⌘-Tab can't bring it up uncovered
        if on, let win = o.win { let c = Self.corner; o.queue.async { win.move(to: c) } }
    } } } }
    var retrying = false
    var wantOpen = false                 // a closed, locked logo was clicked: open it once unlocked
    var locked = false                   // the whole stack
    var minimized = false                // everything tucked away; not the Dock, whose thumbnails would show locked windows
    var cover: Cover?                    // made the first time something is locked
    var covered: Bool { on && !minimized && trusted && (locked || current?.locked == true) }
    var guarded: Bool { on && (locked || items.contains { $0.locked }) }
    var area: CGRect                     // bar + window underneath
    var places: [String: CGRect] = [:]   // the area on each layout of the displays, so every one keeps its own
    var placed = CGRect.zero             // where the visible window ended up; some can't take our size
    var dragging = false
    var line: NSView?
    var stuck = false                    // the visible window's app is frozen; don't wait for it on every step of a drag
    var home: CGRect?                    // where a drag of the bar began
    var barLeads = false                 // the bar was snapped or resized; the visible window has yet to catch up
    var moving = false                   // from the first sign of a move until the hidden windows are back behind
    var slim = false                     // our window is just the logo strip, so nothing blank shows during a move
    var placing = false                  // we are the ones moving our window
    var settleTimer: Timer?
    let message = NSTextField(labelWithString: ""), label = LogoButton(title: "", target: nil, action: nil)
    let row = NSStackView(), root = BarView()
    let panel = BarPanel(contentRect: .zero, styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: true)

    var content: CGRect { CGRect(x: area.minX, y: area.minY + barHeight, width: area.width, height: area.height - barHeight) }
    var strip: CGRect { CGRect(x: area.minX, y: area.minY, width: area.width, height: barHeight) }
    /// What our own window covers: all of it, or only the top while moving or when there is nothing to show.
    var shell: CGRect {
        let empty = !trusted || !items.contains { $0.win != nil }
        return CGRect(x: area.minX, y: area.minY, width: area.width, height: empty ? 190 : slim ? barHeight + 20 : area.height)
    }

    init(host: AgentBar, name: String, area: CGRect, items: [Item] = []) {
        self.host = host; self.name = name; self.area = area; self.items = items
        super.init()
        items.forEach { $0.stack = self }
        current = items.first
        buildPanel(); rebuildRow()
    }

    // MARK: on / off

    func turnOn(focus: Bool) {
        on = true; area = fit(area)
        for i in items {
            if let w = i.win { if w.isGone || host.live.contains(where: { $0 !== i && $0.win == w }) { i.lose() } else { i.original = i.original ?? Stack.seen(w.frame); i.watch() } }
        }
        host.findWindows(for: items)
        if current?.win == nil { current = items.first { $0.win != nil } ?? current }
        syncOthers(); panel.orderFront(nil)
        guard let c = current, c.win != nil else { refresh(); return }  // never launches an app; that takes a click on its logo
        if focus { select(c) } else { show(c) }
    }
    /// Put every window back where it was. Nothing is watched while a stack is off.
    func turnOff() {
        settleTimer?.invalidate(); moving = false; slim = false; barLeads = false
        for i in items {
            i.queue.sync {}
            if let w = i.win, w.set(fit(i.original ?? content)) != nil { i.original = nil }  // else try again next time
            if host.opening === i { host.opening = nil }
            i.waiting = false; i.unwatch()
        }
        on = false; locked = false; minimized = false; items.forEach { $0.locked = $0.protect }
        panel.orderOut(nil); updateCover()
    }
    @objc func close() { host.toggle(self) }

    // MARK: switching

    @objc func clicked(_ b: NSButton) { if let i = items.first(where: { $0.button === b }) { select(i) } }
    @objc func messageClicked() { if !AXIsProcessTrusted() { host.openSettings() } }

    /// Bring a logo's window forward, launching its app if needed.
    func select(_ i: Item) {
        if i.win?.isGone == true { i.lose() }
        if i.win == nil { host.findWindows(for: [i]) }
        if i.win == nil, i.covered {  // opening it now would show its window before we can cover it
            current = i; wantOpen = true
            if minimized { minimized = false; panel.orderFront(nil) }
            refresh(); cover?.takeKeys(); host.active = self; return
        }
        if i.win != nil, i.covered { show(i); cover?.takeKeys() }
        else if i.win != nil { host.opening = i; show(i); host.activate(i) } else { current = i; host.open(i); refresh() }
        host.active = self
    }

    /// Line a window up under the bar and put our window right behind it.
    func show(_ i: Item) {
        let switched = current !== i
        current = i; refresh()
        guard on, let win = i.win else { return }
        if minimized { minimized = false; i.queue.sync {}; updateCover(); placeBar(); syncOthers() }
        if covered {  // it stays out of sight until unlocked
            placed = content; leaveFullScreen(i); tuckAll(); slotBehind()
            if switched { host.note(i) }
            return
        }
        guard win.answers else { placed = content; panel.orderFrontRegardless(); slotBehind(); return }
        i.queue.sync {}  // it may still be on its way out of sight
        placed = win.set(content) ?? content; updateCover()
        win.raise(); slotBehind(); if !panel.isVisible { panel.orderFront(nil); slotBehind() }
        if switched { host.note(i) }
    }
    func slotBehind() {
        if covered { panel.orderFront(nil); return }
        if let n = current?.number { panel.order(.below, relativeTo: n) }
    }

    /// macOS brings an app's window up a moment after saying so; only then can the bar go right behind it,
    /// instead of staying under whatever covered them both.
    func lift() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            if let self, self.on, !self.minimized, self.current?.win != nil { self.slotBehind() }
        }
    }

    /// A window turned up for a logo (its app was opened, by us or not).
    func arrived(_ i: Item) {
        guard on, let win = i.win else { return }
        if minimized, i.app?.isActive != true { let c = Self.corner; i.queue.async { win.move(to: c) }; return }
        if i === current || current?.win == nil || (i.covered && i.app?.isActive == true) { show(i); host.holdKeys() }
        else if !moving { let target = content, away = covered || i.locked ? Self.corner : nil; i.queue.async { if let away { win.move(to: away) } else { win.set(target) } }; refresh() }
    }

    func heard(_ what: String, _ i: Item) {
        switch what {
        case kAXUIElementDestroyedNotification: i.lose(); refresh(); host.closed(i)
        case kAXTitleChangedNotification: host.note(i)
        case kAXFocusedWindowChangedNotification: host.holdKeys()
        default:
            if i === current { follow() }
            if i.covered {
                leaveFullScreen(i)
                // macOS put a tucked window back in view, for example after a display was unplugged.
                if !dragging, let win = i.win, let f = win.frame, f.minX < Self.corner.x - 5 { let c = Self.corner; i.queue.async { win.move(to: c) } }
            }
        }
    }

    // MARK: adding, removing and reordering logos

    func add(_ i: Item) {
        i.stack = self
        if !items.contains(where: { $0 === i }) { items.append(i) }
        rebuildRow(); host.save(); select(i)
    }
    /// Where along the row a dragged logo would land: 0 is before the first one. Nil when it's off the bar.
    func slot(_ p: NSPoint) -> Int? {
        guard strip.insetBy(dx: -24, dy: -24).contains(flip(p)) else { return nil }
        let x = row.convert(panel.convertPoint(fromScreen: p), from: nil).x, step = 44 + row.spacing
        return max(0, min(items.count, Int((x / step).rounded())))
    }
    /// A vertical line shows the spot while you drag.
    func showSlot(_ p: NSPoint?) {
        guard let p, let n = slot(p) else { line?.isHidden = true; return }
        if line == nil {
            let l = NSView(); l.wantsLayer = true; l.layer!.cornerRadius = 1.5
            l.layer!.backgroundColor = NSColor.controlAccentColor.cgColor; root.addSubview(l); line = l
        }
        let r = root.convert(row.bounds, from: row), step = 44 + row.spacing
        line!.frame = NSRect(x: r.minX + CGFloat(n) * step - row.spacing / 2 - 1.5, y: r.minY - 1, width: 3, height: r.height + 2)
        line!.isHidden = false
    }
    /// The logo was let go: on this bar it stays, on another bar it moves there, anywhere else its window comes out.
    func dropped(_ i: Item, at p: NSPoint) {
        let pt = flip(p)
        showSlot(nil)
        if let n = slot(p), let from = items.firstIndex(where: { $0 === i }) {
            items.remove(at: from); items.insert(i, at: n > from ? n - 1 : n); rebuildRow(); host.save(); return
        }
        if locked || (i.locked && host.stack(at: pt) == nil) { return }  // a locked window stays in
        i.queue.sync {}
        if i.stuck || (i.locked && !tuck(i)) { NSSound.beep(); return }
        remove(i)
        if let other = host.stack(at: pt) { other.add(i); return }
        guard let win = i.win else { return }
        let vis = visible(at: pt), size = i.original?.size ?? content.size
        let s = CGSize(width: min(size.width, vis.width), height: min(size.height, vis.height))
        i.queue.sync {}  // removing it may have sent it out of sight
        i.unwatch()
        win.set(CGRect(x: max(vis.minX, min(pt.x - s.width / 2, vis.maxX - s.width)),
                       y: max(vis.minY, min(pt.y - 14, vis.maxY - s.height)), width: s.width, height: s.height))
        win.raise(); host.activate(i)
    }
    func remove(_ i: Item) {
        guard let n = items.firstIndex(where: { $0 === i }) else { return }
        items.remove(at: n); i.stack = nil; rebuildRow(); host.save()
        guard i === current else { refresh(); return }
        current = items.isEmpty ? nil : items[min(n, items.count - 1)]
        if let c = current { show(c) } else { refresh() }
    }

    // MARK: keeping everything lined up

    func syncOthers() {
        let target = content
        for i in items where i !== current { if let win = i.win { let away = covered || i.locked ? Self.corner : nil; i.queue.async { if let away { win.move(to: away) } else { win.set(target) } } } }
    }

    /// Every move of our own goes through here, so it isn't mistaken for you moving the bar. (macOS may adjust
    /// the frame, e.g. to clear the menu bar, so comparing frames isn't enough.)
    func placeBar() {
        updateCover()
        let r = flip(shell)
        if panel.frame == r { return }
        placing = true; panel.setFrame(r, display: false); placing = false
    }

    /// The bar itself was snapped or resized (Rectangle, its edges): the visible window goes with it.
    func windowDidMove(_ n: Notification) { if !placing { barChanged() } }
    func windowDidResize(_ n: Notification) { if !placing { barChanged() } }
    func barChanged() {
        let now = flip(panel.frame)
        if !on || minimized || !host.steady || near(now, shell) { return }
        area = near(now.size, shell.size) ? area.offsetBy(dx: now.minX - shell.minX, dy: now.minY - shell.minY)
            : CGRect(x: now.minX, y: now.minY, width: now.width, height: abs(now.height - shell.height) < 2 ? area.height : now.height)
        slim = false; barLeads = true; startMoving(); updateCover()
        if panel.inLiveResize { placeCurrent() }
        settleSoon()
    }

    /// The visible window was moved or resized (by hand, Rectangle, …): the bar goes with it.
    func follow() {
        guard on, !minimized, !covered, !dragging, !barLeads, host.steady, let f = current?.win?.frame, !near(f, placed) else { return }
        // It was still on its way out of sight when it became the visible one. Fetch it back; don't go with it.
        if Self.seen(f) == nil { settleSoon(); return }
        area = CGRect(x: area.minX + f.minX - placed.minX, y: area.minY + f.minY - placed.minY,
                      width: area.width + f.width - placed.width, height: area.height + f.height - placed.height)
        placed = f; slim = true
        startMoving(); placeBar(); settleSoon()
    }

    /// Tuck the hidden windows out of sight at once, or they'd show in the old spot until the move is over.
    /// macOS has no way to hide a single window, so they go past the bottom right corner, leaving a one-pixel sliver.
    /// A frame worth going back to: not one of a window that was left tucked away.
    static func seen(_ f: CGRect?) -> CGRect? { f.flatMap { $0.minX >= corner.x - 5 ? nil : $0 } }
    static var corner: CGPoint {
        let s = NSScreen.screens.map { flip($0.frame) }.max { $0.maxX < $1.maxX } ?? CGDisplayBounds(CGMainDisplayID())
        return CGPoint(x: s.maxX - 1, y: s.maxY - 1)
    }
    /// In front of everything, wherever it was: minimized, under other windows, or off the screen.
    func bring(center: Bool = false) {
        settleTimer?.invalidate(); moving = false; slim = false; barLeads = false
        if center {
            let v = visible(at: flip(NSEvent.mouseLocation)), w = min(area.width, v.width), h = min(area.height, v.height)
            area = CGRect(x: (v.midX - w / 2).rounded(), y: (v.midY - h / 2).rounded(), width: w, height: h)
        } else { area = fit(area) }
        let synced = minimized && current?.win != nil  // showing it again does that
        if let c = current, c.win != nil { select(c); if covered { panel.orderFrontRegardless() } }
        else { minimized = false; panel.orderOut(nil); refresh(); panel.orderFrontRegardless(); host.active = self }  // out first: it may be on another desktop
        if !synced { syncOthers() }
        host.save()
    }
    @objc func minimize() {
        guard on, !minimized else { return }
        if covered, let c = current, !tuck(c) { return }  // better covered than in view
        settleTimer?.invalidate(); moving = false; slim = false; barLeads = false; minimized = true
        // Typing shouldn't go on in a window you can't see. And while its app stays the active one, a click on it in the
        // Dock changes nothing, so we'd never hear that you want it back. A plain activate() is only a request; macOS may ignore it, and does
        // once our last window is gone, so this comes before hiding the bar.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == current?.pid { NSApp.activate(ignoringOtherApps: true) }
        let corner = Self.corner
        for i in items { if let win = i.win { i.queue.async { win.move(to: corner) } } }
        panel.orderOut(nil); updateCover(); host.settings?.reload()
    }
    func startMoving() {
        if moving { return }
        moving = true
        let corner = Self.corner
        for i in items where i !== current { if let win = i.win { i.queue.async { win.move(to: corner) } } }
    }
    /// The stack this one reaches into while its bar is dragged with ⌘ held: letting go there swaps the two.
    var swapTarget: Stack? {
        guard dragging, commandDown(), let home, hypot(area.minX - home.minX, area.minY - home.minY) > 30 else { return nil }
        func overlap(_ s: Stack) -> CGFloat { let o = area.intersection(flip(s.panel.frame)); return o.isNull ? 0 : min(o.width, o.height) }
        return host.stacks.filter { $0 !== self && $0.on && !$0.minimized && overlap($0) > 30 }.max { overlap($0) < overlap($1) }
    }
    func jump(to r: CGRect) {
        settleTimer?.invalidate(); area = r; slim = false; barLeads = true
        startMoving(); settle()
    }
    /// That stack comes to the front in this one's place and size, and this one goes where that one was.
    func swap(with s: Stack) {
        guard on, !minimized, host.steady, host.stacks.contains(where: { $0 === s }) else { return }
        let mine = area
        jump(to: s.area); s.area = mine
        s.on ? s.bring() : host.toggle(s)
    }
    func settleSoon() { later(0.1) { $0.settle() } }
    func later(_ s: Double, _ what: @escaping (Stack) -> Void) {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: s, repeats: false) { [weak self] _ in self.map(what) }
    }

    /// Movement stopped: keep the bar on screen and fit the visible window under it.
    func settle() {
        guard host.steady else { return }  // comes back here once the displays are done changing
        if NSEvent.pressedMouseButtons != 0 { settleSoon(); return }
        area = fit(area); placeBar()
        if current?.win != nil { placeCurrent(); slotBehind() }
        barLeads = false; host.save()
        // Give the visible window a moment to redraw at its new size before anything goes back behind it.
        later(0.4) { $0.regroup() }
    }
    /// Go to this layout's own place. On one that's new to us: all of the stack in view, smaller if it has to be, going by
    /// the biggest it has been, so a small display in between doesn't leave it small.
    func takePlace() {
        area = places[host.layout].map { fit($0) } ?? fit(places.values.max { $0.width * $0.height < $1.width * $1.height } ?? area, whole: true)
    }
    func regroup() { moving = false; slim = false; placeBar(); slotBehind(); syncOthers() }

    func visible(at p: CGPoint) -> CGRect {
        (NSScreen.screens.first { flip($0.frame).contains(p) } ?? NSScreen.screens.first).map { flip($0.visibleFrame) } ?? CGDisplayBounds(CGMainDisplayID())
    }
    func fit(_ r: CGRect, whole: Bool = false) -> CGRect {
        func shared(_ v: CGRect) -> CGFloat { let o = v.intersection(r); return o.isNull ? 0 : o.width * o.height }
        let vis = NSScreen.screens.map { flip($0.visibleFrame) }.filter { shared($0) > 0 }.max { shared($0) < shared($1) } ?? visible(at: CGPoint(x: r.midX, y: r.midY))
        var r = r
        let reachable = NSScreen.screens.contains { let v = flip($0.visibleFrame)
            return min(r.maxX, v.maxX) - max(r.minX, v.minX) >= min(120, r.width) && r.maxY > v.minY && r.minY + barHeight <= v.maxY }
        if whole || !reachable {  // its display is gone, or too little of the bar shows to grab it
            r.size.width = min(r.width, vis.width); r.origin.x = max(vis.minX, min(r.minX, vis.maxX - r.width))
            r.size.height = min(r.height, vis.height); r.origin.y = max(vis.minY, min(r.minY, vis.maxY - r.height))
        }
        if r.minY < vis.minY { r.size.height = min(r.height, vis.maxY - vis.minY); r.origin.y = vis.minY }
        if r.maxY > vis.maxY && r.minY + 300 < vis.maxY { r.size.height = vis.maxY - r.minY }
        return r
    }

    // MARK: UI

    func buildPanel() {
        area = fit(area)
        panel.hidesOnDeactivate = false; panel.canHide = false; panel.delegate = self; panel.minSize = NSSize(width: 480, height: 150)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.isReleasedWhenClosed = false
        panel.hasShadow = true; panel.title = name
        root.wantsLayer = true
        root.layer!.cornerRadius = 16; root.layer!.cornerCurve = .continuous
        root.onDrag = { [weak self] d in
            guard let self else { return }
            if self.home == nil { self.settleTimer?.invalidate(); self.home = self.area; self.stuck = self.current?.win?.answers == false
                if self.covered, let win = self.current?.win { self.stuck = true; win.move(to: Self.corner) }  // or it would peek out from behind the moving cover
            }
            self.slim = false; self.dragging = true; self.startMoving()
            self.area = self.area.offsetBy(dx: d.width, dy: d.height); self.placed = self.placed.offsetBy(dx: d.width, dy: d.height)
            self.placeBar()
            if !self.stuck, !self.covered, let win = self.current?.win { self.stuck = !win.move(to: self.placed.origin) }  // it can get locked or freeze on the way
            let target = self.swapTarget
            for s in self.host.stacks where s !== self && s.on { s.glow(s === target) }
        }
        root.onDrop = { [weak self] in
            guard let self else { return }
            let target = self.swapTarget, home = self.home
            self.home = nil; self.host.stacks.forEach { $0.glow(false) }
            guard self.dragging else { self.slotBehind(); return }
            self.dragging = false
            if let target, let home { self.area = target.area; target.jump(to: home); self.jump(to: self.area) } else { self.settle() }
        }
        row.spacing = 6
        func control(_ symbol: String, _ what: String, _ tip: String, _ f: Selector) -> LogoButton {
            let b = LogoButton(title: "", target: self, action: f)
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: what)?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            b.contentTintColor = .secondaryLabelColor; b.isBordered = false; b.toolTip = tip
            b.widthAnchor.constraint(equalToConstant: 30).isActive = true; b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            return b
        }
        let controls = NSStackView(views: [
            control("lock", "Lock this stack", "Lock this stack. To lock one window, right-click its icon.", #selector(lock as () -> Void)),
            control("minus", "Minimize this stack", "Minimize. Bring it back from the menu bar, or by switching to one of its apps.", #selector(minimize)),
            control("xmark", "Turn this stack off", "Turn off and put the windows back. Turn it on again from the menu bar.", #selector(close)),
        ])
        controls.spacing = 2
        label.isBordered = false; label.contentTintColor = .labelColor; label.imagePosition = .imageTrailing
        label.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        label.target = self; label.action = #selector(showMenu); label.lineBreakMode = .byTruncatingTail; label.toolTip = "Options for this stack"
        label.heightAnchor.constraint(equalToConstant: 28).isActive = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameChanged()
        message.textColor = .secondaryLabelColor; message.font = .systemFont(ofSize: 15); message.alignment = .center
        message.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(messageClicked)))
        for v in [row, label, controls, message] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: root.topAnchor, constant: barHeight / 2),
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: root.topAnchor, constant: barHeight / 2),
            label.trailingAnchor.constraint(lessThanOrEqualTo: row.leadingAnchor, constant: -8),
            controls.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            controls.centerYAnchor.constraint(equalTo: root.topAnchor, constant: barHeight / 2),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.topAnchor.constraint(equalTo: root.topAnchor, constant: barHeight + 50),
        ])
        panel.contentView = root
        placeBar()
    }

    func nameChanged() {
        label.attributedTitle = NSAttributedString(string: " \(name) ", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
        label.setAccessibilityLabel(name); label.isHidden = !Prefs.showNames
    }
    /// Make the row match `items`. Buttons are moved, not recreated: one may be mid-drag.
    func rebuildRow() {
        for v in row.arrangedSubviews where !items.contains(where: { $0.button === v }) { v.removeFromSuperview() }
        for (n, i) in items.enumerated() {
            if n >= row.arrangedSubviews.count || row.arrangedSubviews[n] !== i.button { row.insertArrangedSubview(i.button, at: n) }
            i.button.target = self; i.button.action = #selector(clicked)
            let what = i.title.isEmpty || i.covered || i.protect ? i.name : "\(i.name): \(i.title)"
            i.button.toolTip = n < 9 ? "\(what)  ⌃⌥⌘\(n + 1)" : what
            i.button.onMenu = { [weak i] in i.flatMap { $0.stack?.menu($0) } ?? NSMenu() }
            i.button.onDrag = { [weak i] p in if let i { i.stack?.showSlot(p) } }
            i.button.onDrop = { [weak i] p in if let i { i.stack?.dropped(i, at: p) } }
        }
    }

    func refresh() {
        for i in items {
            if i.button.selected != (i === current) { i.button.selected = i === current }
            let a: CGFloat = i.win == nil ? 0.4 : 1
            if i.button.alphaValue != a { i.button.alphaValue = a }
        }
        let text = !trusted
            ? "Turn on AgentBar in System Settings › Privacy & Security › Accessibility\nso it can line your windows up here. Click to open."
            : current == nil ? "Drag any window onto this bar to add it."
            : current!.win != nil ? "" : current!.waiting ? "Opening \(current!.name)…"
            : "\(current!.name) is closed. Click its logo to open it."
        if message.stringValue != text { message.stringValue = text }
        if !dragging { placeBar() }
        updateCover(); host.settings?.reload()
    }

    // MARK: locking

    /// The cover can't follow a window into its own full-screen space, so a locked one has to come back.
    func leaveFullScreen(_ i: Item, _ tries: Int = 3) {
        guard i.covered, let el = i.win?.el, Window.get(el, "AXFullScreen") as? Bool == true else { return }
        AXUIElementSetAttributeValue(el, "AXFullScreen" as CFString, kCFBooleanFalse)
        if tries > 0 { later(1) { $0.settle(); $0.leaveFullScreen(i, tries - 1) } }
    }
    /// Move a window out of sight and make sure it went; a frozen app's doesn't.
    func tuck(_ i: Item) -> Bool {
        guard let win = i.win, win.answers else { return i.win == nil }
        i.queue.sync {}; win.move(to: Self.corner)
        guard let f = win.frame else { return win.isGone }
        return !f.insetBy(dx: 5, dy: 5).intersects(area)
    }
    func tuckAll() {
        let c = Self.corner
        for i in items { if let win = i.win { i.queue.async { win.move(to: c) } } }
    }
    /// The corner is somewhere else once the displays change, and the old one may be in plain view.
    func tuckHidden() {
        let c = Self.corner
        for i in items where minimized || i.covered { if let win = i.win { i.queue.async { win.move(to: c) } } }
    }
    func placeCurrent() {
        guard let i = current, let win = i.win else { return }
        if covered { placed = content; let c = Self.corner; i.queue.async { win.move(to: c) } } else { placed = win.set(content) ?? content }
        updateCover()
    }
    func updateCover() {
        guard covered else {
            // Nothing locked may still be in view when the cover goes.
            if let c = cover, c.isVisible, on, !minimized, !items.allSatisfy({ $0 === current || !$0.locked || $0.win == nil || tuck($0) }) {
                if !retrying { retrying = true; DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.retrying = false; self?.updateCover() } }
                return
            }
            if let c = cover, c.isVisible { c.orderOut(nil); c.field.stringValue = ""; c.note.stringValue = " "; if on && !minimized && !moving { syncOthers() } }
            return
        }
        let c = cover ?? Cover()
        if cover == nil {
            cover = c
            c.onPIN = { [weak self] p in if let self { PIN.matches(p) ? self.unlock() : (self.cover!.note.stringValue = PIN.problem) } }
            c.onOther = { [weak self] in guard let self else { return }; self.host.macAuth("unlock “\(self.name)”") { if $0 { self.unlock() } } }
        }
        if locked { c.describe(name, nil) } else if let i = current { c.describe(i.name, i.url) }
        var r = current?.win == nil && !wantOpen ? shell : area
        r.origin.y += barHeight; r.size.height -= barHeight  // the bar stays usable: move, snap, minimize
        if c.frame != flip(r) { c.place(flip(r)) }
        if !c.isVisible {
            c.orderFront(nil); c.displayIfNeeded(); CATransaction.flush()  // draw it now, not after we're done
            tuckAll()
        }
    }
    @objc func lock() {
        guard on, host.ensurePIN() else { return }
        locked = true; rebuildRow(); updateCover(); host.holdKeys(); host.save()
    }
    func unlock() {
        locked = false; current?.locked = false; rebuildRow(); updateCover(); host.save()
        if wantOpen, let c = current, c.win == nil { wantOpen = false; select(c); return }
        if let c = current, c.win != nil { host.opening = c; show(c); host.activate(c) }
    }
    func lock(_ i: Item) {
        guard host.ensurePIN() else { return }
        i.protect = true; i.locked = true; rebuildRow(); updateCover(); if i !== current { syncOthers() }; host.holdKeys(); host.save()
    }
    func toggleLock(_ i: Item) {
        guard i.protect else { lock(i); return }
        let done = { [self] in
            i.protect = false; i.locked = false; rebuildRow(); refresh(); host.save()
            if i === current, i.win != nil, !locked { show(i) }
        }
        i.covered ? host.authenticate("Stop locking \(i.name)?") { if $0 { done() } } : done()
    }
    func menu(_ i: Item) -> NSMenu {
        let m = NSMenu()
        if i.app != nil && (i.id != Finder.id || i.win != nil) {
            m.add(i.id == Finder.id ? "Close This Window" : "Close \(i.name)", "xmark.circle") { [weak self] in
                guard let self else { return }
                i.covered ? self.host.authenticate("Close \(i.name)?") { if $0 { self.host.close(i) } } : self.host.close(i)
            }
        } else { m.add("Open \(i.name)", "arrow.up.forward.app") { [weak self] in self?.select(i) } }
        m.addItem(.separator())
        if i.protect && !i.locked { m.add("Lock Now", "lock") { [weak self] in self?.lock(i) } }
        m.add(i.protect ? "Stop Locking This Window" : "Lock This Window", i.protect ? "lock.open" : "lock") { [weak self] in self?.toggleLock(i) }
        m.addItem(.separator())
        m.add("Remove from Stack", "minus.circle") { [weak self] in self?.host.takeOut(i) }
        return m
    }
    /// The whole stack's menu: from its name on the bar, and in the menu bar.
    func fill(_ m: NSMenu, swap: Bool = false) {
        func small(_ i: Item?) -> NSImage? { i?.button.image.map { let c = $0.copy() as! NSImage; c.size = NSSize(width: 18, height: 18); return c } }
        if on {
            for i in items {
                let e = m.add(i.name, nil) { [weak self] in self?.select(i) }
                e.image = small(i)
                e.state = i === current && !minimized ? .on : .off
            }
            if !items.isEmpty { m.addItem(.separator()) }
            let others = swap ? host.stacks.filter { $0 !== self } : []
            if !others.isEmpty {
                m.addItem(.sectionHeader(title: "Swap With"))
                for s in others { m.add(s.name + (!s.on ? " (off)" : s.minimized ? " (minimized)" : ""), nil) { [weak self, weak s] in if let s { self?.swap(with: s) } }.image = small(s.current) }
                m.addItem(.separator())
            }
            m.add(minimized ? "Show" : "Bring to Front", "square.stack.3d.up") { [weak self] in self?.bring() }
            m.add("Move to Center", "dot.squareshape.split.2x2") { [weak self] in self?.bring(center: true) }
            m.addItem(.separator())
            m.add("Add App…", "plus") { [weak self] in if let self { self.host.addApp(to: self) } }
            if !minimized { m.add("Minimize", "minus") { [weak self] in self?.minimize() } }
            if !locked { m.add("Lock Stack", "lock") { [weak self] in self?.lock() } }
            m.addItem(.separator())
        }
        m.add("Rename…", "pencil") { [weak self] in if let self { self.host.rename(self) } }
        m.add(on ? "Turn Off" : "Turn On", "power") { [weak self] in if let self { self.host.toggle(self) } }
        m.add("Delete…", "trash") { [weak self] in if let self { self.host.confirmDelete(self) } }
    }
    @objc func showMenu() {
        let m = NSMenu(); fill(m, swap: true)
        // Not `in: label`: that brings our panel forward, in front of the window it belongs behind.
        let r = panel.convertToScreen(label.convert(label.bounds, to: nil))
        m.popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.minY - 6), in: nil)
    }
    func glow(_ yes: Bool) { root.glowing = yes }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) { self.run = run; super.init(title: title, action: #selector(go), keyEquivalent: ""); target = self }
    required init(coder: NSCoder) { fatalError() }
    @objc func go() { bar.soon(run) }  // it may open an alert
}
extension NSMenu {
    @discardableResult func add(_ title: String, _ symbol: String?, _ key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let i = ActionItem(title, run); i.keyEquivalent = key
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        addItem(i); return i
    }
}

/// A list that starts at the top.
final class TopStack: NSStackView { override var isFlipped: Bool { true } }

// MARK: app

final class AgentBar: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var stacks: [Stack] = []
    var active: Stack?                   // the one used last; shortcuts go here
    var opening: Item?                   // logo just clicked, its app is still coming forward
    var carried: ScreenWindow?, carriedFrom = CGPoint.zero, dragSeen = false, carrying = false
    var hotKeys: [EventHotKeyRef] = [], monitor: Any?
    var status: NSStatusItem!
    var live: [Item] { stacks.lazy.filter { $0.on }.flatMap { $0.items } }

    func applicationDidFinishLaunching(_ n: Notification) {
        // A hung app must not hang us: give up on it after a second instead of the default six.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
        NSApp.appearance = Prefs.appearance
        load(); Self.buildMainMenu(); buildAppMenu(); buildMenu()
        // From 3.0 on, opening at login is macOS's own setting, on until you switch it off.
        if !fresh, Bundle.main.bundleIdentifier != nil, !Prefs.d.bool(forKey: "loginSet") { if (try? SMAppService.mainApp.register()) != nil { Prefs.d.set(true, forKey: "loginSet") } }
        let lockUp: (Notification) -> Void = { [weak self] _ in if Prefs.lockWithMac, PIN.isSet { self?.menuLockAll() } }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.displaysChanged()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: lockUp)
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: lockUp); installHotKeyHandler()

        let nc = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ f: @escaping (NSRunningApplication) -> Void) {
            nc.addObserver(forName: name, object: nil, queue: .main) { n in
                if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { f(app) }
            }
        }
        on(NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.activated($0) }
        on(NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.launched($0) }
        on(NSWorkspace.didTerminateApplicationNotification) { [weak self] app in
            guard let self else { return }
            for s in self.stacks {
                let gone = s.items.filter { ($0.win != nil || $0.closing) && $0.pid == app.processIdentifier }
                if gone.isEmpty { continue }
                gone.forEach { $0.lose() }
                if !s.on { continue }
                // You closed the one you were looking at: go on with another that's open.
                if let c = s.current, c.closing, let next = s.items.first(where: { $0.win != nil }) { s.select(next) } else { s.refresh() }
                gone.forEach { $0.closing = false }
            }
        }
        fresh ? soon { self.welcome() } : begin()
    }
    func begin() {
        if AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) { start() }
        else {
            wanted.forEach { $0.panel.orderFront(nil); $0.refresh() }
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in  // only until you allow it
                if AXIsProcessTrusted() { t.invalidate(); self?.start() }
            }
        }
    }
    var wanted: [Stack] = []             // stacks that were on last time
    func start() {
        trusted = true
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for s in wanted {
            if let i = s.items.first(where: { $0.id == front }) { s.current = i; active = s }
            s.turnOn(focus: false)
        }
        active = active ?? wanted.first
        wanted = []; setHotKeys(); save()
        // At login an app can be running with its window still to come.
        for id in Set(live.filter { $0.win == nil }.map { $0.id }) {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first { launched(app) }
        }
    }
    // MARK: locking

    /// For anything that may open an alert: from the main queue, an alert would hold up everything else on it, covers included.
    func soon(_ run: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.default, .modalPanel], block: run); CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    var authenticating = false, context: LAContext?
    /// Touch ID, Apple Watch or the Mac's password, whichever this Mac offers right now.
    func macAuth(_ why: String, _ done: @escaping (Bool) -> Void) {
        if authenticating { done(false); return }
        authenticating = true
        let c = LAContext(); context = c
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why) { ok, _ in
            self.soon { self.authenticating = false; self.context = nil; done(ok); self.holdKeys(); self.settings?.handBack() }
        }
    }
    /// Ask for the PIN in a dialog; for things done from the menu.
    func authenticate(_ title: String, _ done: @escaping (Bool) -> Void) {
        var info = "Something here is locked. Enter your PIN."
        while true {
            let a = NSAlert(), f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            a.messageText = title; a.informativeText = info; a.accessoryView = f; f.bezelStyle = .roundedBezel; a.window.initialFirstResponder = f
            a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Touch ID or Mac Password"); NSApp.activate(ignoringOtherApps: true)
            switch a.runModal() {
            case .alertFirstButtonReturn: if PIN.matches(f.stringValue) { done(true); return }; info = PIN.problem
            case .alertThirdButtonReturn: macAuth("continue", done); return
            default: done(false); return
            }
        }
    }
    func ensurePIN() -> Bool {
        if PIN.isSet { return true }
        if stacks.contains(where: { $0.guarded }) { menuPIN(); return false }
        return setPIN()
    }
    @discardableResult func setPIN() -> Bool {
        var info = "Letters and numbers, at least 4. You can also unlock with Touch ID or your Mac password."
        while true {
            let a = NSAlert(), f = NSSecureTextField(), g = NSSecureTextField()
            f.placeholderString = "New PIN"; g.placeholderString = "Again"
            let box = NSStackView(views: [f, g]); box.orientation = .vertical; box.frame = NSRect(x: 0, y: 0, width: 240, height: 56)
            for x in [f, g] { x.widthAnchor.constraint(equalToConstant: 240).isActive = true }
            f.nextKeyView = g; g.nextKeyView = f
            a.messageText = "Choose a PIN for AgentBar"; a.informativeText = info; a.accessoryView = box; a.window.initialFirstResponder = f
            a.addButton(withTitle: "Set PIN"); a.addButton(withTitle: "Cancel"); NSApp.activate(ignoringOtherApps: true)
            if a.runModal() != .alertFirstButtonReturn { return false }
            if f.stringValue != g.stringValue { info = "Those two didn't match. Try again." }
            else if f.stringValue.count < 4 { info = "Use at least 4 letters or numbers." }
            else if PIN.set(f.stringValue) { settings?.state.hasPIN = true; settings?.reload(); return true }
            else { info = "The Keychain didn't accept it. Try again." }
        }
    }
    @objc func menuPIN() { if PIN.isSet { authenticate("Change the PIN?") { if $0 { self.setPIN() } } }
        else if stacks.contains(where: { $0.guarded }) { macAuth("set a new PIN") { if $0 { self.setPIN() } } }
        else { setPIN() } }
    @objc func menuLockAll() {
        guard ensurePIN() else { return }
        for s in stacks where s.on { s.locked = true; s.rebuildRow(); s.updateCover() }
        holdKeys(); save()
    }
    @objc func menuUnlockAll() {
        authenticate("Unlock everything?") { ok in
            guard ok else { return }
            for s in self.stacks { s.locked = false; s.items.forEach { $0.locked = false }; s.rebuildRow(); s.updateCover() }
            for s in self.stacks where s.on && !s.minimized { if let c = s.current, c.win != nil { s.show(c) } }
            self.save()
        }
    }
    /// If the app in front has a locked window as its main one, typing would still reach it: take the keyboard.
    func holdKeys() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let mine = live.filter { $0.covered && $0.win != nil && $0.pid == app.processIdentifier }
        if mine.isEmpty { return }
        let main = Window.main(of: app)
        guard let i = mine.first(where: { $0.win == main }), let s = i.stack else { return }
        if s.current !== i || s.minimized { s.show(i) }
        s.leaveFullScreen(i)
        context?.invalidate()  // someone went to a locked app while the Touch ID prompt was up
        if NSApp.modalWindow != nil { NSApp.activate(ignoringOtherApps: true) } else { s.cover?.takeKeys() }
    }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        // Logging out or shutting down must not be held up; the locks are still there after the next login.
        let leaving = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        if leaving { noPIN = true }
        if leaving || !stacks.contains(where: { $0.guarded }) { return .terminateNow }
        soon { self.authenticate("Quit AgentBar?") { NSApp.reply(toApplicationShouldTerminate: $0) } }
        return .terminateLater
    }

    func applicationWillTerminate(_ n: Notification) {
        if stacks.isEmpty || removed { return }  // killed before we had loaded them: don't save nothing over them
        for i in live { noteNow(i) }
        save()
        if noPIN { for i in live where i.covered && i.win != nil { shut(i) } }
        for s in stacks where s.on { s.turnOff() }
    }
    /// Closing without the PIN (a logout, or another program) must not bring locked windows back in view: their apps quit too.
    /// Only asked to quit, never forced, so unsaved work isn't lost; a window that stays open stays tucked away.
    var noPIN = false
    func shut(_ i: Item) {
        i.queue.sync {}
        if i.id != Finder.id { i.app?.terminate() }
        else if let w = i.win, let b = Window.get(w.el, kAXCloseButtonAttribute) { AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) }
        i.lose()  // so turning the stack off doesn't put it back
    }
    /// A click on the Dock icon, or opening AgentBar again: every stack that's on comes forward, the one used last on top.
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if NSApp.modalWindow != nil { NSApp.activate(ignoringOtherApps: true); return false }  // an open question goes first
        guard trusted else { return false }
        let on = stacks.filter { $0.on }
        if on.isEmpty { stacks.forEach(toggle) } else { bringAll(on.filter { $0 !== active } + on.filter { $0 === active }) }
        return false
    }
    /// One after the other: apps activated at the same moment race for the top, and for the keyboard.
    func bringAll(_ list: [Stack]) {
        guard let s = list.first else { return }
        if s.on { s.bring() }
        if list.count > 1 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if NSApp.modalWindow == nil { self.bringAll(Array(list.dropFirst())) } } }
    }
    var dockMenu: NSMenu?                // kept, or its items would be gone before one is chosen
    func applicationDockMenu(_ a: NSApplication) -> NSMenu? {
        let m = NSMenu(); fill(m, quit: false); dockMenu = m; return m  // the Dock adds its own Quit
    }
    /// macOS brings all our bars forward with us, in front of the windows they belong behind.
    func applicationDidBecomeActive(_ n: Notification) {
        for s in stacks where s.on && !s.minimized && !s.covered && s.current?.win != nil { s.slotBehind(); s.lift() }
    }

    // MARK: displays

    var layout = layoutNow               // the one our places are on
    var calm: Timer?                     // runs while the displays may still be changing
    var steady: Bool { calm == nil && layoutNow == layout }
    /// Switching displays takes several changes over a few seconds. Leave everything alone until they're over; macOS moves
    /// windows around meanwhile, which isn't you moving them. Only what's hidden is tucked away again at once.
    func displaysChanged() {
        for s in stacks where s.on { s.settleTimer?.invalidate(); s.tuckHidden() }
        calm?.invalidate()
        calm = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in self?.displaysSettled() }
    }
    func displaysSettled() {
        calm = nil
        if NSEvent.pressedMouseButtons != 0, stacks.contains(where: { $0.dragging }) { displaysChanged(); return }  // not from under your hand
        let now = layoutNow
        if now.isEmpty { return }  // no display at all; the next one brings us back here
        let old = stacks.map { $0.area }
        if now != layout { layout = now; stacks.forEach { $0.takePlace() } }  // all of them first: moving one saves them all
        for (s, old) in zip(stacks, old) where s.on {
            s.tuckHidden()
            if !s.minimized { s.area == old ? s.settle() : s.jump(to: s.area) }
        }
        save()
    }

    // MARK: remembering. Written only when something changed.

    func save() {
        if removed { return }
        defer { settings?.reload() }
        if steady { for s in stacks { s.places[layout] = s.area } }
        UserDefaults.standard.set(stacks.map { s in
            ["name": s.name, "area": NSStringFromRect(s.area), "places": s.places.mapValues { NSStringFromRect($0) }, "on": s.on || wanted.contains { $0 === s }, "locked": s.locked, "windows": s.missing + s.items.map { i in
                var d = ["id": i.id, "title": i.title]; d["doc"] = i.doc; if i.protect { d["lock"] = "1" }; return d
            }] as [String: Any]
        }, forKey: "stacks")
    }
    func load() {
        let d = UserDefaults.standard
        if let saved = d.array(forKey: "stacks") as? [[String: Any]], !saved.isEmpty {
            for s in saved {
                let items = (s["windows"] as? [[String: String]] ?? []).compactMap { w in w["id"].flatMap { Item(id: $0, title: w["title"] ?? "", doc: w["doc"]) } }
                let stack = Stack(host: self, name: s["name"] as? String ?? "Stack", area: NSRectFromString(s["area"] as? String ?? ""), items: items)
                stack.missing = (s["windows"] as? [[String: String]] ?? []).filter { w in !items.contains { $0.id == w["id"] } }
                for (i, w) in zip(items, (s["windows"] as? [[String: String]] ?? []).filter { w in items.contains { $0.id == w["id"] } }) where w["lock"] != nil { i.protect = true; i.locked = true }
                stack.locked = s["locked"] as? Bool ?? false
                stack.places = (s["places"] as? [String: String] ?? [:]).mapValues { NSRectFromString($0) }
                stack.takePlace(); stack.placeBar()
                stacks.append(stack)
                if s["on"] as? Bool ?? true { wanted.append(stack) }
            }
            if wanted.isEmpty { wanted = stacks }
        } else if d.object(forKey: "agents") == nil { fresh = true  // `welcome` makes the first stack
        } else {  // an older version with a single bar
            firstStack("AI Agents", d.stringArray(forKey: "agents") ?? [], d.string(forKey: "area").map(NSRectFromString))
        }
    }
    func firstStack(_ name: String, _ ids: [String], _ area: CGRect? = nil) {
        let vis = visibleMain, w = min(vis.width, 1800)
        stacks = [Stack(host: self, name: name, area: area ?? CGRect(x: vis.midX - w / 2, y: vis.minY, width: w, height: vis.height), items: ids.compactMap { Item(id: $0) })]
        wanted = stacks
    }
    var visibleMain: CGRect { flip((NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .init(x: 0, y: 0, width: 1280, height: 800)) }

    // MARK: first run, and leaving for good

    var fresh = false, removed = false
    /// Three short questions. Nothing is saved until the apps are chosen.
    func welcome() {
        let path = Bundle.main.bundlePath
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {  // a place that won't be there next time
            let m = NSAlert(); m.messageText = "Move AgentBar to Applications first"; m.informativeText = "Drag AgentBar into your Applications folder, then open it from there."
            m.addButton(withTitle: "Quit"); NSApp.activate(ignoringOtherApps: true); m.runModal(); NSApp.terminate(nil); return
        }
        let a = NSAlert(), all = Self.installed()
        let boxes = all.map { NSButton(checkboxWithTitle: $0.name, target: nil, action: nil) }
        for (b, app) in zip(boxes, all) { b.state = app.known ? .on : .off }
        let list = TopStack(views: boxes), scroll = NSScrollView(), login = NSButton(checkboxWithTitle: "Open AgentBar at login", target: nil, action: nil)
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 6; list.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        list.frame.size = list.fittingSize; scroll.documentView = list; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 260))
        scroll.frame = NSRect(x: 0, y: 32, width: 300, height: 228); login.frame = NSRect(x: 0, y: 0, width: 300, height: 22)
        box.addSubview(scroll); box.addSubview(login)
        a.messageText = "Welcome to AgentBar"
        a.informativeText = "AgentBar keeps your apps’ windows in one place, with a row of icons to switch between them. Choose the apps for your first stack. You can change this at any time."
        a.accessoryView = box; a.addButton(withTitle: "Continue"); a.addButton(withTitle: "Quit"); NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { NSApp.terminate(nil); return }
        firstStack("My Apps", zip(boxes, all).filter { $0.0.state == .on }.map { $0.1.id }); fresh = false; save()
        Prefs.d.set(true, forKey: "loginSet")  // your choice, from here on in Settings
        if login.state == .on, Bundle.main.bundleIdentifier != nil { try? SMAppService.mainApp.register() }

        let p = NSAlert(); p.messageText = "Do you want a PIN?"
        p.informativeText = "With a PIN you can lock a stack or a single window. It’s a privacy screen: it keeps people at your Mac from seeing a window. It doesn’t encrypt anything, and the locked app keeps running. You can set a PIN later in Settings."
        p.addButton(withTitle: "Set PIN…"); p.addButton(withTitle: "Not Now")
        if !PIN.isSet, p.runModal() == .alertFirstButtonReturn { setPIN() }

        if !AXIsProcessTrusted() {
            let x = NSAlert(); x.messageText = "One permission to allow"
            x.informativeText = "To move and line up other apps’ windows, AgentBar needs Accessibility. macOS asks for it next: open System Settings and switch AgentBar on. AgentBar then starts by itself. It sends nothing anywhere."
            x.addButton(withTitle: "Continue"); x.runModal()
        }
        begin()
    }
    /// The apps on this Mac: the ones we know first, then what's running, then the rest by name.
    static func installed() -> [(id: String, name: String, known: Bool)] {
        let fm = FileManager.default, me = Bundle.main.bundleIdentifier
        let running = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleIdentifier })
        let folders = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }
        var urls = folders.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.filter { $0.pathExtension == "app" }
        urls += builtIn.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } + [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
        var seen = Set<String>()
        let apps = urls.compactMap { u -> (id: String, name: String, known: Bool)? in
            guard let id = Bundle(url: u)?.bundleIdentifier, id != me, seen.insert(id).inserted else { return nil }
            return (id, id == "com.openai.codex" ? "Codex" : u.deletingPathExtension().lastPathComponent, builtIn.contains(id))
        }
        func rank(_ id: String) -> Int { builtIn.contains(id) ? 0 : running.contains(id) ? 1 : 2 }
        return apps.sorted { (rank($0.id), $0.name.lowercased()) < (rank($1.id), $1.name.lowercased()) }
    }
    /// Leaves nothing behind but the Accessibility entry, which only you can take out.
    func uninstall() {
        let a = NSAlert(); a.messageText = "Remove AgentBar from this Mac?"
        a.informativeText = "Your windows go back where they were. Your stacks, PIN and settings are deleted, and AgentBar goes to the Trash. Your apps and files aren’t touched."
        a.addButton(withTitle: "Remove"); a.addButton(withTitle: "Cancel"); a.buttons[0].hasDestructiveAction = true; NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let go = {
            if let i = self.live.first(where: { $0.stuck }) {  // its window would stay out of sight for good
                let b = NSAlert(); b.messageText = "\(i.name) isn’t responding"; b.informativeText = "Its window can’t be put back right now. Quit \(i.name) or wait for it, then try again."; b.runModal(); return
            }
            for s in self.stacks where s.on { s.turnOff() }
            self.removed = true  // nothing is saved from here on
            PIN.forget()
            if let id = Bundle.main.bundleIdentifier { try? SMAppService.mainApp.unregister(); Prefs.d.removePersistentDomain(forName: id) }
            NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, error in
                self.soon {
                    let b = NSAlert(); b.messageText = "AgentBar is removed"
                    b.informativeText = (error == nil ? "" : "The app itself couldn’t be moved, so drag it to the Trash yourself. ") + "To finish, take AgentBar out of the list in System Settings › Privacy & Security › Accessibility."
                    b.addButton(withTitle: "Done"); NSApp.activate(ignoringOtherApps: true); b.runModal(); NSApp.terminate(nil)
                }
            }
        }
        stacks.contains { $0.guarded } ? authenticate("Remove AgentBar?") { if $0 { go() } } : go()
    }

    /// Keep title and folder current, so the same window can be found or reopened later.
    func note(_ i: Item) {
        guard i.win != nil else { return }
        let several = stacks.contains { $0.items.contains { $0 !== i && $0.id == i.id } }
        if !several && i.id != Finder.id && i.doc == nil && !i.title.isEmpty { return }  // the app alone identifies it
        let n = i.id == Finder.id ? i.number : nil, win = i.win!
        DispatchQueue.global(qos: .utility).async {  // may wait on macOS's question about Finder
            let title = win.title, doc = Self.document(win, finderWindow: n, ask: true)
            DispatchQueue.main.async { self.update(i, title, doc) }
        }
    }
    func noteNow(_ i: Item) {
        guard let win = i.win, i.id == Finder.id || i.doc != nil else { return }
        update(i, win.title, Self.document(win, finderWindow: i.id == Finder.id ? i.number : nil, ask: false))
    }
    func update(_ i: Item, _ title: String, _ doc: String?) {
        guard i.win != nil, !title.isEmpty, title != i.title || doc != i.doc else { return }
        i.title = title; i.doc = doc ?? (i.id == Finder.id ? i.doc : nil)
        i.stack?.rebuildRow(); save()
    }
    static func document(_ w: Window, finderWindow n: Int?, ask: Bool) -> String? {
        guard let n else { return w.document }
        return Finder.allowed(ask: ask) ? Finder.folder(ofWindow: n) : nil
    }

    // MARK: finding and opening windows

    /// Match closed logos to windows that are open: same folder or file first, then same title, then any
    /// spare window of that app. A logo with a file or folder only takes that one.
    func findWindows(for want: [Item], loose: Bool = true, listed: (NSRunningApplication, [Window])? = nil) {
        for (id, all) in Dictionary(grouping: want.filter { $0.win == nil }, by: { $0.id }) {
            guard let app = listed?.0 ?? NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { continue }
            let taken = live.compactMap { $0.win }
            var free = (listed?.1 ?? Window.all(of: app)).filter { !taken.contains($0) }, left = all
            func take(_ i: Item, _ n: Int) { i.take(free.remove(at: n), app.processIdentifier); left.removeAll { $0 === i } }
            if free.isEmpty { continue }
            if left.contains(where: { $0.doc != nil }) {
                let shown = id == Finder.id && Finder.allowed(ask: false) ? ScreenWindow.list(.excludeDesktopElements).filter { $0.pid == app.processIdentifier } : []
                var docs = free.map { w -> String? in
                    if id != Finder.id { return w.document }
                    guard let f = w.frame else { return nil }
                    return shown.first { near($0.bounds, f) }.flatMap { Finder.folder(ofWindow: $0.number) }
                }
                for i in left { if let d = i.doc, let n = docs.firstIndex(of: d) { take(i, n); docs.remove(at: n) } }
            }
            for i in left where !i.title.isEmpty { if let n = free.firstIndex(where: { $0.title == i.title }) { take(i, n) } }
            if loose { for i in left where i.doc == nil && !free.isEmpty { take(i, 0) } }
        }
    }

    /// Open a closed logo's app, or the exact file or folder it showed.
    func open(_ i: Item, again: Bool = false) {
        if i.waiting { return }
        opening = i; i.waiting = true
        let before = i.app.map(Window.all) ?? []
        let done: (NSRunningApplication?, Error?) -> Void = { _, error in DispatchQueue.main.async {
            if error != nil, i.waiting {  // still quitting from a moment ago, most likely
                i.waiting = false; self.opening = nil; i.stack?.refresh()
                if !again { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if i.win == nil, i.stack?.current === i { self.open(i, again: true) } } }
            } else { self.wait(i, before) }
        } }
        if let u = i.doc.flatMap(URL.init(string:)), !u.isFileURL || FileManager.default.fileExists(atPath: u.path) {
            NSWorkspace.shared.open([u], withApplicationAt: i.url, configuration: .init(), completionHandler: done)
        } else { NSWorkspace.shared.openApplication(at: i.url, configuration: .init(), completionHandler: done) }
    }
    /// Look for the new window, less and less often, for about half a minute.
    func wait(_ i: Item, _ before: [Window], _ delay: Double = 0.1, _ waited: Double = 0) {
        guard i.waiting, i.stack?.on == true else { return }
        guard let app = i.app else { waitMore(i, before, delay, waited); return }
        i.queue.async {  // an app that is starting up can take long to answer
            let all = Window.all(of: app)
            DispatchQueue.main.async {
                guard i.waiting, let s = i.stack, s.on else { return }
                let taken = self.live.compactMap { $0.win }, free = all.filter { !taken.contains($0) }
                // A window that wasn't there before is ours. If none shows up, the app reused one: take the front one.
                if let w = free.first(where: { !before.contains($0) }) ?? (waited > 1 ? free.first : nil) {
                    i.take(w, app.processIdentifier); self.opening = nil
                    s.arrived(i); self.note(i)
                } else { self.waitMore(i, before, delay, waited) }
            }
        }
    }
    func waitMore(_ i: Item, _ before: [Window], _ delay: Double, _ waited: Double) {
        if waited > 30 { i.waiting = false; opening = nil; i.stack?.refresh(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.wait(i, before, min(delay * 1.3, 1.5), waited + delay) }
    }
    /// An app was opened some other way (login, Dock, Spotlight): its logos pick up its windows as they appear.
    var searches: [pid_t: Int] = [:]  // the newest search for an app's windows replaces an older one
    func launched(_ app: NSRunningApplication, _ delay: Double = 0.2, _ waited: Double = 0, search: Int? = nil) {
        let pid = app.processIdentifier
        guard trusted, !app.isTerminated else { searches[pid] = nil; return }
        if let search, search != searches[pid] { return }
        let search = search ?? (searches[pid] ?? 0) + 1; searches[pid] = search
        let want = live.filter { $0.id == app.bundleIdentifier && $0.win == nil && !$0.waiting }
        if want.isEmpty { searches[pid] = nil; return }
        let secret = want.contains { $0.covered }
        // Its window shows until we find it, so look often at first. (Hiding the app doesn't help: then it lists no windows.)
        let delay = secret && waited < 3 ? 0.03 : delay
        want[0].queue.async {  // an app that is starting up can take long to answer
            let listed = Window.all(of: app)
            DispatchQueue.main.async {
                let want = want.filter { $0.win == nil && $0.stack?.on == true }
                // With several logos for one app, wait a moment for the exact windows before settling for any.
                if !listed.isEmpty { self.findWindows(for: want, loose: secret || waited > 3 || self.live.filter { $0.id == app.bundleIdentifier }.count == 1, listed: (app, listed)) }
                for i in want where i.win != nil { i.stack?.arrived(i) }
                if waited < 30, want.contains(where: { $0.win == nil }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.launched(app, secret && waited < 3 ? 0.2 : min(delay * 1.4, 3), waited + delay, search: search) }
                } else if self.searches[pid] == search { self.searches[pid] = nil }
            }
        }
    }
    /// Quit a logo's app to free what it uses. The logo stays, and a click opens it again.
    func close(_ i: Item) {
        if i.id == Finder.id {  // Finder also runs the desktop, so only its window goes
            if let w = i.win, let b = Window.get(w.el, kAXCloseButtonAttribute) { noteNow(i); AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) }
            return
        }
        guard let app = i.app else { return }
        noteNow(i); i.closing = true; app.terminate()
        // Still there? It's probably asking about unsaved work, which you couldn't see on a hidden window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard i.closing, !app.isTerminated else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { i.closing = false }
            if i.win != nil, let s = i.stack, s.on { s.select(i) }
        }
    }
    /// Raises only the logo's own window, not everything the app has open.
    func activate(_ i: Item) {
        NSWorkspace.shared.openApplication(at: i.url, configuration: .init()) { _, _ in
            DispatchQueue.main.async { if self.opening === i { self.opening = nil }; self.holdKeys() }
        }
    }

    /// An app came forward some other way (cmd-tab, Dock, notification): show its logo's window.
    func activated(_ app: NSRunningApplication) {
        defer { holdKeys() }
        if monitor != nil, dragMonitor == nil, NSEvent.pressedMouseButtons == 0 { dragSeen = false; watchDrags(true) }
        let id = app.bundleIdentifier
        let mine = live.filter { $0.id == id }
        if mine.isEmpty { return }
        if let o = opening, o.id == id { o.stack?.lift(); return }
        guard let main = Window.main(of: app) else { launched(app); return }  // reopened, its window is still to come
        if !mine.contains(where: { $0.win == main }) { findWindows(for: mine) }
        if let hit = mine.first(where: { $0.win == main }), let s = hit.stack { active = s; s.show(hit); s.lift() }
        // cmd-tab and the Dock bring all of an app's windows forward. Where one now covers another stack, that
        // stack switches to it, so its bar tells the truth.
        let rest = mine.filter { i in i.win != nil && i.win != main && i.stack!.current?.id != id }
        if rest.isEmpty { return }
        let order = ScreenWindow.list().map { $0.number }
        for i in rest where i.stack!.current?.id != id {
            if let a = i.number.flatMap(order.firstIndex), let b = order.firstIndex(of: i.stack!.panel.windowNumber), a < b { i.stack!.show(i) }
        }
    }

    /// A window was closed. Its logo stays so a click can reopen it, unless it was a spare window that can't be.
    func closed(_ i: Item) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {  // when the app is quitting, its windows go first
            guard i.win == nil, !i.protect, !i.waiting, !self.live.contains(where: { $0.id == i.id && $0.closing }), i.doc == nil, let s = i.stack, i.app != nil else { return }
            if self.live.contains(where: { $0 !== i && $0.id == i.id && $0.win != nil }) { s.remove(i) }  // none left means the app is quitting
        }
    }

    // MARK: carrying a window onto a bar

    /// Only while a stack is on. Needs no extra permission.
    var dragMonitor: Any?
    func watchDrags(_ yes: Bool) {
        if yes == (dragMonitor != nil) { return }
        if let m = dragMonitor { NSEvent.removeMonitor(m); dragMonitor = nil; return }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] e in self?.mouse(e.type, at: flip(NSEvent.mouseLocation)) }
    }
    func watchMouse(_ yes: Bool) {
        if yes == (monitor != nil) { return }
        watchDrags(yes)
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil; dragSeen = false; carried = nil; return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] e in
            self?.mouse(e.type, at: flip(NSEvent.mouseLocation)); self?.watchDrags(true)
        }
    }
    func mouse(_ type: NSEvent.EventType, at p: CGPoint) {
        if type == .leftMouseDragged {
            if !dragSeen {  // the one window-server query per drag
                dragSeen = true; carrying = false; carriedFrom = p
                guard stacks.contains(where: { $0.on }) else { return }
                carried = ScreenWindow.list().first { $0.pid != getpid() && $0.pid != self.settings?.pid && $0.bounds.contains(p) }
                if let c = carried, stacks.contains(where: { $0.on && $0.current?.pid == c.pid && near($0.placed, c.bounds) }) { carried = nil }  // a bar's own window
            }
            // Nothing to carry, like when selecting text: stop listening until the button is up.
            guard carried != nil else { DispatchQueue.main.async { if self.dragSeen, self.carried == nil { self.watchDrags(false) } }; return }
            let over = stack(at: p)
            if over != nil && !carrying { carrying = isCarrying }  // asks the window server, so only until it's a yes
            for s in stacks where s.on { s.glow(s === over && carrying) }
        } else if dragSeen {
            if let c = carried, let s = stack(at: p), isCarrying {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.add(c, to: s) }  // let the drop finish first
            }
            stacks.forEach { $0.glow(false) }
            dragSeen = false; carried = nil
        }
    }
    /// True once the window itself moved with the mouse (not a text selection, not an edge resize).
    var isCarrying: Bool {
        guard let c = carried, let now = c.now, !near(now.bounds.origin, c.bounds.origin) else { return false }
        return near(now.bounds.size, c.bounds.size) || c.bounds.insetBy(dx: 8, dy: 8).contains(carriedFrom)
    }
    func stack(at p: CGPoint) -> Stack? {
        if let a = active, a.on, !a.minimized, !a.locked, a.strip.contains(p) { return a }
        return stacks.first { $0.on && !$0.minimized && !$0.locked && $0.strip.contains(p) }
    }
    func add(_ c: ScreenWindow, to s: Stack) {
        guard let app = NSRunningApplication(processIdentifier: c.pid), let id = app.bundleIdentifier else { return }
        let all = Window.all(of: app), now = c.now?.bounds ?? c.bounds
        guard let win = all.first(where: { $0.frame.map { near($0, now) } ?? false }) ?? all.first else { return }
        if let hit = live.first(where: { $0.win == win }) { hit.stack?.select(hit); return }
        // A closed logo of the same app takes it, unless that one stands for a particular file or folder.
        guard let i = s.items.first(where: { $0.id == id && $0.win == nil && $0.doc == nil }) ?? Item(id: id) else { return }
        i.original = c.bounds; i.take(win, c.pid, from: c.bounds)
        s.add(i); note(i)
    }

    // MARK: menu bar

    func buildMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button!.image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "AgentBar")
        status.menu = NSMenu(); status.menu!.delegate = self
    }
    func menuNeedsUpdate(_ m: NSMenu) {  // built when you open it
        m.removeAllItems(); fill(m, quit: true)
    }
    func fill(_ m: NSMenu, quit: Bool) {
        for s in stacks {
            let i = NSMenuItem(title: s.name, action: nil, keyEquivalent: ""), sub = NSMenu()
            i.image = NSImage(systemSymbolName: !s.on ? "square.stack" : s.guarded ? "lock.square.stack.fill" : "square.stack.fill", accessibilityDescription: nil)
            i.state = s.on && !s.minimized ? .on : s.on ? .mixed : .off
            s.fill(sub); i.submenu = sub; m.addItem(i)
        }
        if !stacks.isEmpty { m.addItem(.separator()) }
        m.add("New Stack…", "plus.square.on.square", "n") { self.menuNew() }
        let on = stacks.filter { $0.on }
        if !on.isEmpty {
            let hide = on.contains { !$0.minimized }
            m.add(hide ? "Minimize All" : "Show All", hide ? "minus.square" : "square.on.square", "m") { hide ? on.forEach { $0.minimize() } : self.bringAll(on) }
        }
        if !stacks.isEmpty { m.add(on.isEmpty ? "Turn All On" : "Turn All Off", "power") { self.menuAll() } }
        m.addItem(.separator())
        if on.contains(where: { !$0.locked }) { m.add("Lock All", "lock", "l") { self.menuLockAll() } }
        if on.contains(where: { $0.guarded }) { m.add("Unlock All…", "lock.open", "u") { self.menuUnlockAll() } }
        m.add("Settings…", "gearshape", ",") { self.openSettingsWindow() }
        if quit { m.addItem(.separator()); m.add("Quit AgentBar", nil, "q") { NSApp.terminate(nil) } }
    }

    // MARK: settings

    var settings: SettingsLink?
    func openSettingsWindow() {
        if let settings { settings.summon(); return }
        settings = SettingsLink(host: self)
    }
    func applyPrefs() {
        if NSApp.appearance != Prefs.appearance { NSApp.appearance = Prefs.appearance }
        stacks.forEach { $0.label.isHidden = !Prefs.showNames }
        if NSApp.activationPolicy() != Prefs.policy { NSApp.setActivationPolicy(Prefs.policy) }
        setHotKeys()
    }
    /// ⌘C, ⌘V, ⌘A and ⌘W in our own windows come from a main menu, even one that's never shown.
    static func buildMainMenu() {
        let main = NSMenu(), edit = NSMenuItem(), m = NSMenu(title: "Edit"); main.addItem(edit); edit.submenu = m
        for (t, f, k) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                          ("Select All", #selector(NSText.selectAll(_:)), "a"), ("Close", #selector(NSWindow.performClose(_:)), "w")] { m.addItem(withTitle: t, action: f, keyEquivalent: k) }
        NSApp.mainMenu = main
    }
    /// Shown beside the Apple menu while AgentBar is the active app.
    func buildAppMenu() {
        let app = NSMenuItem(), m = NSMenu(); app.submenu = m
        m.add("Settings…", nil, ",") { [weak self] in self?.openSettingsWindow() }
        m.addItem(.separator()); m.add("Quit AgentBar", nil, "q") { NSApp.terminate(nil) }
        NSApp.mainMenu?.insertItem(app, at: 0)
    }
    func addApp(to s: Stack) {
        let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]
        p.prompt = "Add"; p.message = "Choose an app for “\(s.name)”"; NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url, let id = Bundle(url: u)?.bundleIdentifier, let i = Item(id: id) else { return }
        if s.on { s.add(i) } else { i.stack = s; s.items.append(i); s.rebuildRow(); save() }
    }
    /// Out of the stack, and back where the window was.
    func takeOut(_ i: Item) {
        guard let s = i.stack else { return }
        let go = {
            if i.stuck { NSSound.beep(); return }
            s.remove(i); i.queue.sync {}; i.unwatch()
            if s.on, let w = i.win { w.set(s.fit(i.original ?? s.content.insetBy(dx: 40, dy: 40))); w.raise() }
        }
        i.covered ? authenticate("Remove \(i.name)?") { if $0 { go() } } : go()
    }
    func toggle(_ s: Stack) {
        if s.guarded { authenticate("Turn off “\(s.name)”?") { if $0 { self.toggleNow(s) } } } else { toggleNow(s) }
    }
    func toggleNow(_ s: Stack) {
        if s.on { s.items.forEach(noteNow); s.turnOff(); if active === s { active = stacks.first { $0.on } } }
        else { active = s; s.turnOn(focus: true) }
        setHotKeys(); save(); status.button!.appearsDisabled = !stacks.contains { $0.on }
    }
    @objc func menuAll() {
        let off = stacks.contains { $0.on }
        let go = { for s in self.stacks where s.on == off { self.toggleNow(s) } }
        stacks.contains { $0.guarded } ? authenticate("Turn everything off?") { if $0 { go() } } : go()
    }
    @objc func menuNew() { if let n = ask("Name the new stack", "For example Files, Video or Music.", "Stack \(stacks.count + 1)", "Create") { newStack(n) } }
    func newStack(_ name: String) {
        // The first free spot across the screen, else the middle.
        let vis = flip(NSScreen.main!.visibleFrame), w = min(1280, vis.width / 2), busy = stacks.filter { $0.on }.map { $0.area }
        let spots = stride(from: vis.minX, through: vis.maxX - w, by: w / 4).map { CGRect(x: $0, y: vis.minY, width: w, height: vis.height) }
        let area = spots.first { r in !busy.contains { $0.insetBy(dx: 2, dy: 2).intersects(r) } } ?? CGRect(x: vis.midX - w / 2, y: vis.minY, width: w, height: vis.height)
        let s = Stack(host: self, name: name, area: area); stacks.append(s); toggle(s)
    }
    func rename(_ s: Stack) { if let n = ask("Rename “\(s.name)”", "", s.name, "Rename") { s.name = n; s.panel.title = n; save() } }
    func confirmDelete(_ s: Stack) {
        let a = NSAlert()
        a.messageText = "Delete “\(s.name)”?"
        a.informativeText = "Its windows stay open and go back where they were. AgentBar forgets which ones were in it."
        a.addButton(withTitle: "Delete").hasDestructiveAction = true; a.addButton(withTitle: "Cancel"); NSApp.activate(ignoringOtherApps: true)
        if a.runModal() != .alertFirstButtonReturn { return }
        s.guarded ? authenticate("Delete “\(s.name)”?") { if $0 { self.delete(s) } } : delete(s)
    }
    func delete(_ s: Stack) {
        if s.on, s.items.contains(where: { $0.stuck }) { NSSound.beep(); return }
        if s.on { s.turnOff() }
        s.panel.close(); s.cover?.close(); stacks.removeAll { $0 === s }; wanted.removeAll { $0 === s }; if active === s { active = stacks.first { $0.on } }
        setHotKeys(); save()
    }
    func ask(_ title: String, _ info: String, _ value: String, _ ok: String) -> String? {
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        a.messageText = title; a.informativeText = info; f.stringValue = value; a.accessoryView = f
        a.addButton(withTitle: ok); a.addButton(withTitle: "Cancel"); a.window.initialFirstResponder = f; NSApp.activate(ignoringOtherApps: true)
        let n = a.runModal() == .alertFirstButtonReturn ? f.stringValue.trimmingCharacters(in: .whitespaces) : ""
        return n.isEmpty ? nil : n
    }
    @objc func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // MARK: ⌃⌥⌘1…9 jump to a logo in the stack used last

    func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, e, ctx in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let s = Unmanaged<AgentBar>.fromOpaque(ctx!).takeUnretainedValue().active
            if let s, s.on, !s.locked, Int(id.id) < s.items.count { s.select(s.items[Int(id.id)]) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }
    /// Held only while a stack is on.
    func setHotKeys() {
        let want = Prefs.shortcuts && stacks.contains { $0.on }
        watchMouse(stacks.contains { $0.on })
        if want == !hotKeys.isEmpty { return }
        hotKeys.forEach { UnregisterEventHotKey($0) }; hotKeys = []
        guard want else { return }
        for (n, k) in [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].enumerated() {
            var ref: EventHotKeyRef?
            let r = RegisterEventHotKey(UInt32(k), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x41424152, id: UInt32(n)),
                                        GetApplicationEventTarget(), 0, &ref)
            if let ref { hotKeys.append(ref) } else { NSLog("AgentBar: shortcut ⌃⌥⌘\(n + 1) is taken (\(r))") }
        }
    }
}

/// Window managers move the focused window. While a cover has the keyboard, that should be its whole stack.
final class App: NSApplication {
    override func accessibilityFocusedWindow() -> Any? {
        bar.stacks.first { $0.cover?.isKeyWindow == true }?.panel ?? super.accessibilityFocusedWindow()
    }
}

if CommandLine.arguments.contains("--settings") { SettingsApp.run() }
let app = App.shared
app.setActivationPolicy(Prefs.policy)
let bar = AgentBar()
app.delegate = bar
// `kill` closes us without asking anything, so it gets the same treatment as a logout.
signal(SIGTERM, SIG_IGN)
let onKill = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
onKill.setEventHandler { bar.noPIN = true; bar.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); exit(0) }
onKill.resume()
app.run()
