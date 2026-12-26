import AppKit

/// The small window that shows the number to compare.
final class PairingWindow: NSObject, NSWindowDelegate {
    private let link: Link
    private var window: NSWindow?
    private let title = NSTextField(labelWithString: ""), number = NSTextField(labelWithString: ""), text = NSTextField(wrappingLabelWithString: "")
    private let yes = NSButton(title: "They Match", target: nil, action: nil), no = NSButton(title: "Cancel", target: nil, action: nil)

    init(_ link: Link) { self.link = link; super.init() }

    func open() {
        if window == nil { build() }
        link.onPairing = { [weak self] in self?.show($0) }
        link.openPairing()
        NSApp.activate(ignoringOtherApps: true); window?.center(); window?.makeKeyAndOrderFront(nil)
    }
    private func build() {
        title.font = .systemFont(ofSize: 17, weight: .semibold); number.font = .monospacedDigitSystemFont(ofSize: 44, weight: .medium)
        number.isSelectable = false; text.alignment = .center; text.textColor = .secondaryLabelColor
        for (b, a) in [(yes, #selector(match)), (no, #selector(cancel))] { b.target = self; b.action = a; b.bezelStyle = .rounded }
        no.keyEquivalent = "\u{1b}"
        let row = NSStackView(views: [no, yes]); row.spacing = 12
        let s = NSStackView(views: [title, number, text, row]); s.orientation = .vertical; s.spacing = 14
        s.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 22, right: 28); s.translatesAutoresizingMaskIntoConstraints = false
        text.preferredMaxLayoutWidth = 320; text.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Pair a PC"; w.isReleasedWhenClosed = false; w.delegate = self; w.level = .floating; w.contentView = s; window = w
    }
    private func show(_ s: Link.Pairing) {
        number.isHidden = true; yes.isHidden = true; no.title = "Cancel"
        switch s {
        case .waiting: title.stringValue = "Waiting for your PC"; text.stringValue = "Open Mac Side Screens on the PC and choose Pair. Both computers need to be on the same home network."
        case .number(let n):
            number.stringValue = n.prefix(3) + " " + n.suffix(3); number.isHidden = false; yes.isHidden = false; no.title = "They Don't Match"
            title.stringValue = "Is this the number on your PC?"; text.stringValue = "Confirm only if both screens show exactly the same number. Then confirm on the PC too."
        case .done: title.stringValue = "Paired"; text.stringValue = "Confirm on the PC too, if you haven't yet."; no.title = "Close"
        case .closed(let why): title.stringValue = "Pairing is closed"; text.stringValue = why + " Choose Pair a PC again to start over."; no.title = "Close"
        }
        window?.setContentSize(window?.contentView?.fittingSize ?? .zero)
    }
    @objc private func match() { link.answer(true) }
    @objc private func cancel() { if !yes.isHidden { link.answer(false) } else { window?.close() } }
    func windowWillClose(_ n: Notification) { link.closePairing("") }
}
