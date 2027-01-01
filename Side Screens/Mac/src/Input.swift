import AppKit
import CoreGraphics

/// Turns what the PC window reports into Mac mouse and keyboard events on one side screen.
final class Input {
    static var post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    private let source = CGEventSource(stateID: .hidSystemState)
    private var buttons = Set<Int>()
    private var keys = Set<CGKeyCode>()
    private var at = CGPoint.zero

    func handle(_ m: [String: Any], bounds: CGRect, all: CGRect) {
        func num(_ k: String) -> Double { let d = (m[k] as? NSNumber)?.doubleValue ?? 0; return d.isFinite ? d : 0 }
        func move() {
            at = CGPoint(x: min(max(bounds.minX + num("x") * (bounds.width - 1), all.minX), all.maxX - 1),   // a drag may reach the other side
                         y: bounds.minY + min(max(num("y"), 0), 1) * (bounds.height - 1))
        }
        switch m["t"] as? String {
        case "m":
            move()
            let held = buttons.min()
            mouse(held == 0 ? .leftMouseDragged : held == 2 ? .rightMouseDragged : held != nil ? .otherMouseDragged : .mouseMoved, held ?? 0, 0)
        case "d", "u":
            let down = m["t"] as? String == "d"
            guard let b = Int(exactly: num("b")), (0...4).contains(b), down != buttons.contains(b) else { return }
            move()
            if down { buttons.insert(b) } else { buttons.remove(b) }
            button(b, down, Int64(min(max(num("n"), 1), 3)))
        case "w":
            // Scrolling goes to whatever is under the Mac's pointer, so bring the pointer here first.
            let before = at
            move()
            if before != at || CGEvent(source: nil)?.location != at { mouse(.mouseMoved, 0, 0) }
            let dy = Int32(max(min(-num("dy"), 2000), -2000)), dx = Int32(max(min(-num("dx"), 2000), -2000))
            if let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) { Input.post(e) }
        case "k":
            guard let code = m["c"] as? String, let key = Input.keyCodes[code] else { return }
            let down = m["v"] as? Bool ?? false
            if !down && !keys.contains(key) { return }
            let again = keys.contains(key)
            if down { keys.insert(key) } else { keys.remove(key) }
            self.key(key, down, repeating: down && again)
        case "r": releaseAll()
        default: break
        }
    }

    /// Cancels a drag that is still going on the Mac, so letting go outside the Mac windows drops nothing there.
    func escape() { key(53, true, repeating: false); key(53, false, repeating: false) }

    func releaseAll() {
        for k in keys { keys.remove(k); key(k, false, repeating: false) }
        for b in buttons { buttons.remove(b); button(b, false, 1) }
    }

    private var flags: CGEventFlags {
        var f = CGEventFlags()
        if !keys.isDisjoint(with: [55, 54]) { f.insert(.maskCommand) }
        if !keys.isDisjoint(with: [56, 60]) { f.insert(.maskShift) }
        if !keys.isDisjoint(with: [58, 61]) { f.insert(.maskAlternate) }
        if !keys.isDisjoint(with: [59, 62]) { f.insert(.maskControl) }
        return f
    }

    private func button(_ b: Int, _ down: Bool, _ clicks: Int64) {
        mouse(b == 0 ? (down ? .leftMouseDown : .leftMouseUp) : b == 2 ? (down ? .rightMouseDown : .rightMouseUp)
              : (down ? .otherMouseDown : .otherMouseUp), b, clicks)
    }

    private func mouse(_ type: CGEventType, _ b: Int, _ clicks: Int64) {
        // Browser: 0 left, 1 middle, 2 right. Mac: 0 left, 1 right, 2 middle.
        let button = CGMouseButton(rawValue: b == 1 ? 2 : b == 2 ? 1 : UInt32(b))!
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button) else { return }
        e.flags = flags
        if clicks > 0 { e.setIntegerValueField(.mouseEventClickState, value: clicks) }
        Input.post(e)
    }

    private func key(_ k: CGKeyCode, _ down: Bool, repeating: Bool) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: k, keyDown: down) else { return }
        e.flags = flags
        if repeating { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        Input.post(e)
    }

    // While you sit at the PC, Windows habits work: Ctrl+C on the PC keyboard is Command+C on the Mac.
    static let keyCodes: [String: CGKeyCode] = [
        "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5, "KeyZ": 6, "KeyX": 7, "KeyC": 8, "KeyV": 9, "IntlBackslash": 10,
        "KeyB": 11, "KeyQ": 12, "KeyW": 13, "KeyE": 14, "KeyR": 15, "KeyY": 16, "KeyT": 17, "Digit1": 18, "Digit2": 19, "Digit3": 20,
        "Digit4": 21, "Digit6": 22, "Digit5": 23, "Equal": 24, "Digit9": 25, "Digit7": 26, "Minus": 27, "Digit8": 28, "Digit0": 29,
        "BracketRight": 30, "KeyO": 31, "KeyU": 32, "BracketLeft": 33, "KeyI": 34, "KeyP": 35, "Enter": 36, "KeyL": 37, "KeyJ": 38,
        "Quote": 39, "KeyK": 40, "Semicolon": 41, "Backslash": 42, "Comma": 43, "Slash": 44, "KeyN": 45, "KeyM": 46, "Period": 47,
        "Tab": 48, "Space": 49, "Backquote": 50, "Backspace": 51, "Escape": 53,
        "ControlLeft": 55, "ControlRight": 54, "ShiftLeft": 56, "ShiftRight": 60, "AltLeft": 58, "AltRight": 61, "MetaLeft": 59, "MetaRight": 62,
        "NumpadDecimal": 65, "NumpadMultiply": 67, "NumpadAdd": 69, "NumpadDivide": 75, "NumpadEnter": 76, "NumpadSubtract": 78,
        "Numpad0": 82, "Numpad1": 83, "Numpad2": 84, "Numpad3": 85, "Numpad4": 86, "Numpad5": 87, "Numpad6": 88, "Numpad7": 89,
        "Numpad8": 91, "Numpad9": 92, "F5": 96, "F6": 97, "F7": 98, "F3": 99, "F8": 100, "F9": 101, "F11": 103, "F10": 109, "F12": 111,
        "Home": 115, "PageUp": 116, "Delete": 117, "F4": 118, "End": 119, "F2": 120, "PageDown": 121, "F1": 122,
        "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
    ]
}
