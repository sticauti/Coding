//! One Mac window, in a small program of its own. The video has its own thread, so input never waits for a picture.
use crate::{link::{self, In, Out}, picture::Screen, trust, waiting::Waiting};
use serde_json::json;
use shared::log;
use std::{cell::RefCell, ffi::c_void, net::{Shutdown, TcpStream}, path::Path, sync::{atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::Relaxed}, mpsc::{channel, Sender}, Mutex}, time::{Duration, Instant}};
use windows::{core::{w, BOOL, HSTRING, PCWSTR}, Win32::{Foundation::*, Graphics::{Dwm::*, Gdi::*}, System::{Com::{CoInitializeEx, COINIT_MULTITHREADED}, LibraryLoader::GetModuleHandleW}, UI::{Controls::*, Input::KeyboardAndMouse::*, Shell::SetCurrentProcessExplicitAppUserModelID, WindowsAndMessaging::*}}};

pub const KEY: &str = "Mac Side Screens";
pub const CLASS: &str = "MacSide";
const NOTE: u32 = WM_APP + 1;
/// How long the waiting screen pulses before it stays still, so a night of waiting costs nothing.
const PULSE: Duration = Duration::from_millis(10_800);
static OUT: Mutex<Option<Sender<Out>>> = Mutex::new(None);
static LINE: Mutex<Option<TcpStream>> = Mutex::new(None);
static SAY: Mutex<String> = Mutex::new(String::new());
static SIZE: AtomicU64 = AtomicU64::new(0);
static ASKED: AtomicU64 = AtomicU64::new(0); // the size the Mac was last told
static LIVE: AtomicBool = AtomicBool::new(false);
pub static SHOWN: AtomicU32 = AtomicU32::new(0);

struct Ui { video: HWND, right: bool, dir: f64, wait: Option<Waiting>, start: Instant, clicks: (u32, POINT, u32, u16), buttons: u32 }
thread_local!(static UI: RefCell<Option<Ui>> = const { RefCell::new(None) });

fn split(v: u64) -> (u32, u32) { ((v >> 32) as u32, v as u32) }
fn size() -> (u32, u32) { split(SIZE.load(Relaxed)) }
fn even((w, h): (u32, u32)) -> (u32, u32) { (w & !1, h & !1) }
fn send(m: Out) { if let Some(o) = &*OUT.lock().unwrap() { let _ = o.send(m); } }
fn note(h: isize, t: &str) {
    { let mut s = SAY.lock().unwrap(); if *s == t { return } *s = t.into(); }
    unsafe { let _ = PostMessageW(Some(HWND(h as *mut _)), NOTE, WPARAM(0), LPARAM(0)); }
}

/// Where the pointer is across the Mac's screen, from 0 to 1. Dragging past the inner edge waits there while over the game, then carries on across the other window.
pub fn across(x: f64, w: f64, gap: f64, right: bool) -> f64 {
    if !right && x >= w { return if x - w < gap { 1.0 } else { 1.0 + (x - w - gap) / w } }
    if right && x < 0.0 { return if -x < gap { 0.0 } else { (x + gap) / w } }
    x / w
}

/// The names the Mac expects. Command sits beside the space bar there, which is Alt on this PC, so those two trade places.
pub fn key(scan: u32) -> Option<&'static str> {
    const ROWS: [(u32, &[&str]); 4] = [
        (0x01, &["Escape","Digit1","Digit2","Digit3","Digit4","Digit5","Digit6","Digit7","Digit8","Digit9","Digit0","Minus","Equal","Backspace","Tab","KeyQ","KeyW","KeyE","KeyR","KeyT","KeyY","KeyU","KeyI","KeyO","KeyP","BracketLeft","BracketRight","Enter","ControlLeft",
            "KeyA","KeyS","KeyD","KeyF","KeyG","KeyH","KeyJ","KeyK","KeyL","Semicolon","Quote","Backquote","ShiftLeft","Backslash","KeyZ","KeyX","KeyC","KeyV","KeyB","KeyN","KeyM","Comma","Period","Slash","ShiftRight","NumpadMultiply","MetaLeft","Space","CapsLock",
            "F1","F2","F3","F4","F5","F6","F7","F8","F9","F10","Pause","ScrollLock","Numpad7","Numpad8","Numpad9","NumpadSubtract","Numpad4","Numpad5","Numpad6","NumpadAdd","Numpad1","Numpad2","Numpad3","Numpad0","NumpadDecimal"]),
        (0x56, &["IntlBackslash","F11","F12"]), (0x64, &["F13","F14","F15","F16","F17","F18","F19","F20"]),
        (0x147, &["Home","ArrowUp","PageUp","","ArrowLeft","","ArrowRight","","End","ArrowDown","PageDown","Insert","Delete"]),
    ];
    match scan { 0x11c => return Some("NumpadEnter"), 0x11d => return Some("ControlRight"), 0x135 => return Some("NumpadDivide"), 0x138 => return Some("MetaRight"), 0x145 => return Some("NumLock"), 0x15b => return Some("AltLeft"), 0x15c => return Some("AltRight"), _ => {} }
    ROWS.iter().find_map(|(from, names)| names.get(scan.checked_sub(*from)? as usize)).copied().filter(|n| !n.is_empty())
}

/// Talks to the Mac and shows what it sends, reconnecting for as long as the window is open.
fn stream(main: isize, video: isize, host: String, port: u16, token: String, paired: Option<(trust::Me, String)>, right: bool) {
    unsafe { let _ = CoInitializeEx(None, COINIT_MULTITHREADED); }
    let side = if right { "right" } else { "left" };
    let mut screen: Option<Screen> = None;
    loop {
        let now = size();
        if now.0 < 480 || now.1 < 480 { std::thread::sleep(Duration::from_millis(200)); continue }
        if screen.is_none() {
            match Screen::new(HWND(video as *mut _), now) { Ok(s) => screen = Some(s), Err(e) => { log(&format!("The picture couldn't start: {e}")); note(main, "The picture can't start\nTrying the graphics card again."); std::thread::sleep(Duration::from_secs(3)); continue } }
        }
        let Some(s) = screen.as_mut() else { continue };
        if let Ok((mut l, line)) = link::connect(&host, port) {
            let (tx, rx) = channel();
            let Ok(w) = line.try_clone() else { continue };
            let writer = std::thread::spawn(move || link::write(w, rx));
            let (w, h) = even(now);
            ASKED.store((w as u64) << 32 | h as u64, Relaxed);
            l.wait(Some(Duration::from_secs(5)));
            let known = match &paired {
                None => { let _ = tx.send(Out::Other(json!({ "token": token, "side": side, "w": w, "h": h }).to_string())); true }
                Some((me, mac)) => prove(&mut l, &tx, me, mac, side, w, h),
            };
            l.wait(None);
            if !known {
                drop(tx); let _ = line.shutdown(Shutdown::Both); let _ = writer.join();
                log("The Mac couldn't prove who it is, so nothing was sent to it");
                note(main, "This may not be your Mac\nIt couldn't prove who it is, so nothing was sent to it.");
                std::thread::sleep(Duration::from_secs(5)); continue
            }
            (*OUT.lock().unwrap(), *LINE.lock().unwrap()) = (Some(tx), Some(line));
            note(main, "Connecting to your Mac\nIts screen is starting.");
            if let Err(e) = watch(main, &mut l, s) { log(&format!("Picture fault, starting it again: {e}")); screen = None }
            LIVE.store(false, Relaxed);
            *OUT.lock().unwrap() = None;
            if let Some(l) = LINE.lock().unwrap().take() { let _ = l.shutdown(Shutdown::Both); }
            let _ = writer.join();
        }
        note(main, "Can't find your Mac\nIt comes back by itself once the Mac is awake and Side Screens is open.");
        std::thread::sleep(Duration::from_millis(1500));
    }
}

/// The Mac answers first, and nothing you do is sent until its answer checks out. Once paired, the old shared key is never used again.
fn prove(l: &mut link::Link, tx: &Sender<Out>, me: &trust::Me, mac: &str, side: &str, w: u32, h: u32) -> bool {
    let Ok(mine) = trust::nonce() else { return false };
    let _ = tx.send(Out::Other(json!({ "v": 2, "nonce": mine, "side": side, "w": w, "h": h }).to_string()));
    let Ok(In::Text(t)) = l.next() else { return false };
    let v: serde_json::Value = serde_json::from_str(&t).unwrap_or_default();
    let (theirs, sig) = (v["nonce"].as_str().unwrap_or(""), v["sig"].as_str().unwrap_or(""));
    if theirs.len() != 44 || theirs == mine || !trust::signed(mac, &trust::words("mac", &mine, theirs, side, w, h), sig) { return false }
    let Ok(s) = me.sign(&trust::words("pc", &mine, theirs, side, w, h)) else { return false };
    tx.send(Out::Other(json!({ "sig": s }).to_string())).is_ok()
}

/// Returns when the connection ends, or with a fault when the graphics card has to start over.
fn watch(main: isize, l: &mut link::Link, s: &mut Screen) -> windows::core::Result<()> {
    let (mut dec, mut ready, mut bad) = (s.decoder()?, false, 0);
    let (mut last, mut told, mut count, mut since) = (0.0, 0.0, 0u32, Instant::now());
    let began = Instant::now();
    loop {
        let m = match l.next() { Ok(m) => m, Err(e) => { log(&format!("The connection ended after {} s: {e}", began.elapsed().as_secs())); return Ok(()) } };
        for p in l.pings.drain(..) { send(Out::Pong(p)) }
        match m {
            In::Text(t) if t.starts_with("{\"clip\":") => {} // the clipboard isn't shared
            In::Text(t) => { ready = false; LIVE.store(false, Relaxed); note(main, &t) }
            In::Data(d) if d.len() > 9 => {
                let first = d[0] == 1;
                if first && !ready { dec = s.decoder()?; ready = true }
                if !ready { continue }
                let at = f64::from_le_bytes(d[1..9].try_into().unwrap());
                match s.feed(&mut dec, &d[9..], at, size()) {
                    Ok(0) => {}
                    Ok(n) => { last = at; count += n; bad = 0; SHOWN.fetch_add(n, Relaxed); if !LIVE.swap(true, Relaxed) { let z = dec.size(); log(&format!("Showing the Mac at {}x{}", z.0, z.1)) } note(main, "") }
                    Err(e) => { bad += 1; if bad > 3 { return Err(e) } ready = false; send(Out::Other(json!({ "t": "key" }).to_string())) }
                }
            }
            In::Data(_) => {}
        }
        if since.elapsed() > Duration::from_secs(5) {
            if last != told { send(Out::Other(json!({ "t": "s", "fps": (count as f64 / since.elapsed().as_secs_f64()).round(), "at": last }).to_string())); told = last }
            (count, since) = (0, Instant::now());
        }
    }
}

fn client(h: HWND) -> (i32, i32) { let mut r = RECT::default(); unsafe { let _ = GetClientRect(h, &mut r); } (r.right, r.bottom) }
fn place(h: HWND, u: &Ui, p: POINT) -> (f64, f64) {
    let (w, t) = client(h);
    let mut r = RECT::default(); unsafe { let _ = GetWindowRect(h, &mut r); }
    let gap = (unsafe { GetSystemMetrics(SM_CXSCREEN) } - 2 * (r.right - r.left)) as f64;
    (across(p.x as f64, w.max(1) as f64, gap, u.right), p.y as f64 / t.max(1) as f64)
}
fn point(l: LPARAM) -> POINT { POINT { x: l.0 as i16 as i32, y: (l.0 >> 16) as i16 as i32 } }

unsafe extern "system" fn video(h: HWND, m: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    match m { WM_NCHITTEST => LRESULT(HTTRANSPARENT as isize), WM_ERASEBKGND => LRESULT(1), _ => DefWindowProcW(h, m, w, l) }
}

unsafe extern "system" fn proc(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    let done = UI.with(|u| { let mut u = u.try_borrow_mut().ok()?; handle(h, u.as_mut()?, m, wp, lp) });
    done.unwrap_or_else(|| DefWindowProcW(h, m, wp, lp))
}

unsafe fn handle(h: HWND, u: &mut Ui, m: u32, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
    let hi = (wp.0 >> 16) as u16;
    match m {
        WM_MOUSEMOVE => { let (x, y) = place(h, u, point(lp)); send(Out::Move(json!({ "t": "m", "x": x, "y": y }).to_string())) }
        WM_LBUTTONDOWN | WM_LBUTTONUP | WM_RBUTTONDOWN | WM_RBUTTONUP | WM_MBUTTONDOWN | WM_MBUTTONUP | WM_XBUTTONDOWN | WM_XBUTTONUP => {
            let b = match m { WM_LBUTTONDOWN | WM_LBUTTONUP => 0, WM_MBUTTONDOWN | WM_MBUTTONUP => 1, WM_RBUTTONDOWN | WM_RBUTTONUP => 2, _ => 2 + hi };
            let (down, p) = (matches!(m, WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_XBUTTONDOWN), point(lp));
            if down {
                let (t, c) = (GetMessageTime() as u32, u.clicks);
                let again = c.3 == b && t.wrapping_sub(c.0) <= GetDoubleClickTime() && (p.x - c.1.x).abs() <= 4 && (p.y - c.1.y).abs() <= 4;
                u.clicks = (t, p, if again { c.2 + 1 } else { 1 }, b);
                u.buttons |= 1 << b;
                SetCapture(h);
            } else { u.buttons &= !(1 << b) }
            let (x, y) = place(h, u, p);
            send(Out::Other(json!({ "t": if down { "d" } else { "u" }, "x": x, "y": y, "b": b, "n": u.clicks.2.max(1) }).to_string()));
            if !down && u.buttons == 0 { return Some(LRESULT(1)).inspect(|_| { let _ = PostMessageW(Some(h), WM_APP + 2, WPARAM(0), LPARAM(0)); }) }
            if m == WM_XBUTTONDOWN || m == WM_XBUTTONUP { return Some(LRESULT(1)) }
        }
        x if x == WM_APP + 2 => { if u.buttons == 0 { return Some(LRESULT(0)).inspect(|_| { let _ = PostMessageW(Some(h), WM_CANCELMODE, WPARAM(0), LPARAM(0)); }) } }
        WM_MOUSEWHEEL | WM_MOUSEHWHEEL => {
            let mut p = point(lp); let _ = ScreenToClient(h, &mut p);
            let (x, y) = place(h, u, p);
            let d = hi as i16 as f64 * 100.0 / 120.0 * u.dir;
            let (dx, dy) = if m == WM_MOUSEWHEEL { (0.0, -d) } else { (d, 0.0) };
            send(Out::Other(json!({ "t": "w", "x": x, "y": y, "dx": dx, "dy": dy }).to_string()));
        }
        // Alt and F10 would open a menu here, so all keys stop at this window.
        WM_KEYDOWN | WM_KEYUP | WM_SYSKEYDOWN | WM_SYSKEYUP => {
            let scan = (lp.0 >> 16) as u32 & 0x1ff;
            if let Some(c) = key(scan) { send(Out::Other(json!({ "t": "k", "c": c, "v": m == WM_KEYDOWN || m == WM_SYSKEYDOWN }).to_string())) }
        }
        WM_CHAR | WM_SYSCHAR | WM_DEADCHAR | WM_SYSDEADCHAR => {}
        WM_KILLFOCUS => send(Out::Other(json!({ "t": "r" }).to_string())),
        WM_SETCURSOR if (lp.0 & 0xffff) as u32 == HTCLIENT && LIVE.load(Relaxed) => { SetCursor(None); return Some(LRESULT(1)) } // the Mac draws its own
        WM_SIZE => {
            let (x, y) = ((lp.0 & 0xffff) as i32, (lp.0 >> 16 & 0xffff) as i32);
            if wp.0 as u32 == SIZE_MINIMIZED || x == 0 || y == 0 { return None }
            SIZE.store((x as u64) << 32 | y as u64, Relaxed);
            let _ = SetWindowPos(u.video, None, 0, 0, x, y, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOMOVE);
            SetTimer(Some(h), 1, 500, None);
        }
        WM_TIMER if wp.0 == 2 => { if u.start.elapsed() > PULSE { let _ = KillTimer(Some(h), 2); let _ = InvalidateRect(Some(h), None, false); } else if u.wait.as_ref().is_some_and(|w| !w.moves) || !IsWindowVisible(h).as_bool() { let _ = KillTimer(Some(h), 2); } else { let _ = InvalidateRect(Some(h), None, false); } }
        // The Mac makes its screen exactly as big as this window, so text stays sharp.
        WM_TIMER => {
            let _ = KillTimer(Some(h), 1);
            let (now, asked) = (even(size()), split(ASKED.load(Relaxed)));
            if asked.0 != 0 && now != asked && now.0 >= 480 && now.1 >= 480 { if let Some(l) = &*LINE.lock().unwrap() { let _ = l.shutdown(Shutdown::Both); } }
        }
        NOTE => {
            let live = SAY.lock().unwrap().is_empty();
            if live { u.wait = None; let _ = KillTimer(Some(h), 2); let _ = ShowWindow(u.video, SW_SHOWNA); } else { let _ = ShowWindow(u.video, SW_HIDE); }
            let _ = InvalidateRect(Some(h), None, false);
        }
        WM_PAINT => {
            let mut p = PAINTSTRUCT::default();
            BeginPaint(h, &mut p);
            let _ = EndPaint(h, &p);
            let said = SAY.lock().unwrap().clone();
            if !said.is_empty() {
                if u.wait.is_none() { u.start = Instant::now(); u.wait = Waiting::new(h).ok(); if u.wait.as_ref().is_some_and(|w| w.moves) { SetTimer(Some(h), 2, 33, None); } }
                let (title, detail) = said.split_once('\n').unwrap_or(("The Mac isn't showing yet", &said));
                let failed = u.wait.as_ref().is_some_and(|w| {
                    let beat = if !w.moves || u.start.elapsed() > PULSE { 1.0 } else { 0.5 - 0.5 * (u.start.elapsed().as_secs_f32() * std::f32::consts::TAU / 2.4).cos() };
                    w.draw(size(), u.right, beat, title, detail).is_err()
                });
                if failed { u.wait = None }
            }
        }
        WM_ERASEBKGND => return Some(LRESULT(1)),
        WM_DESTROY => { send(Out::Other(json!({ "t": "r" }).to_string())); PostQuitMessage(0) }
        _ => return None,
    }
    Some(LRESULT(0))
}

/// `--side right --at x,y,w,h [--reverse]`. The key is read from the file here, so it never appears on a command line.
pub fn run(folder: &Path, args: &[String]) {
    let after = |n: &str| args.iter().position(|a| a == n).and_then(|i| args.get(i + 1)).cloned().unwrap_or_default();
    let right = after("--side") != "left";
    let at: Vec<i32> = after("--at").split(',').filter_map(|v| v.parse().ok()).collect();
    let [x, y, w, t] = at[..] else { return };
    let Some((host, token)) = crate::mac::details(folder) else { return };
    let paired = match std::fs::read_to_string(folder.join("paired.txt")) {
        Err(_) => None, // not paired yet
        Ok(mac) => match trust::Me::new(Some(KEY)) { Ok(me) => Some((me, mac.trim().to_string())), Err(e) => { log(&format!("The security chip didn't answer: {e}")); return } },
    };
    let (host, port) = match host.split_once(':') { Some((h, p)) => (h.to_string(), p.parse().unwrap_or(0)), None => (host, crate::mac::PORT + 1) }; // a port only appears in tests
    unsafe {
        let _ = SetCurrentProcessExplicitAppUserModelID(w!("MacSideScreens.App.Mac"));
        let Ok(inst) = GetModuleHandleW(None) else { return };
        let icon = LoadImageW(Some(inst.into()), PCWSTR(1 as *const u16), IMAGE_ICON, 0, 0, LR_DEFAULTSIZE | LR_SHARED).map(|i| HICON(i.0)).unwrap_or_default();
        let class = HSTRING::from(CLASS);
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(proc), hInstance: inst.into(), lpszClassName: PCWSTR(class.as_ptr()), hIcon: icon, hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(), ..Default::default() });
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(video), hInstance: inst.into(), lpszClassName: w!("MacSideVideo"), ..Default::default() });
        let name = HSTRING::from(if right { "Mac Right" } else { "Mac Left" });
        let Ok(h) = CreateWindowExW(WINDOW_EX_STYLE(0), &class, &name, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, x, y, w, t, None, None, Some(inst.into()), None) else { return };
        let yes = BOOL(1);
        let _ = DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &yes as *const _ as *const c_void, 4);
        // A quiet bar: no title or icon, no outline next to the game. The name stays for the taskbar.
        let (bar, none) = (COLORREF(0x110d0d), DWMWA_COLOR_NONE);
        let _ = DwmSetWindowAttribute(h, DWMWA_CAPTION_COLOR, &bar as *const _ as *const c_void, 4);
        let _ = DwmSetWindowAttribute(h, DWMWA_BORDER_COLOR, &none as *const _ as *const c_void, 4);
        let plain = WTA_OPTIONS { dwFlags: WTNCA_NODRAWCAPTION | WTNCA_NODRAWICON, dwMask: WTNCA_NODRAWCAPTION | WTNCA_NODRAWICON };
        let _ = SetWindowThemeAttribute(h, WTA_NONCLIENT, &plain as *const _ as *const c_void, size_of::<WTA_OPTIONS>() as u32);
        let (cw, ch) = client(h);
        let Ok(v) = CreateWindowExW(WINDOW_EX_STYLE(0), w!("MacSideVideo"), None, WS_CHILD | WS_CLIPSIBLINGS, 0, 0, cw, ch, Some(h), None, Some(inst.into()), None) else { return };
        SIZE.store((cw as u64) << 32 | ch as u64, Relaxed);
        *SAY.lock().unwrap() = "Connecting to your Mac\nThis takes a few seconds.".into();
        UI.with(|u| *u.borrow_mut() = Some(Ui { video: v, right, dir: if args.iter().any(|a| a == "--reverse") { -1.0 } else { 1.0 }, wait: None, start: Instant::now(), clicks: Default::default(), buttons: 0 }));
        let _ = ShowWindow(h, SW_SHOWNOACTIVATE); // never takes the keyboard from a game
        let (a, b) = (h.0 as isize, v.0 as isize);
        std::thread::spawn(move || stream(a, b, host, port, token, paired, right));
        let mut m = MSG::default();
        while GetMessageW(&mut m, None, 0, 0).as_bool() { let _ = TranslateMessage(&m); DispatchMessageW(&m); }
        std::thread::sleep(Duration::from_millis(60)); // lets the last "let go of everything" reach the Mac
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn keys_have_the_macs_names() {
        for (s, n) in [(0x1e, "KeyA"), (0x2e, "KeyC"), (0x39, "Space"), (0x44, "F10"), (0x53, "NumpadDecimal"), (0x58, "F12"), (0x1c, "Enter"), (0x2a, "ShiftLeft"), (0x36, "ShiftRight"), (0x38, "MetaLeft"), (0x15b, "AltLeft"), (0x148, "ArrowUp"), (0x14b, "ArrowLeft"), (0x14d, "ArrowRight"), (0x150, "ArrowDown"), (0x153, "Delete"), (0x35, "Slash"), (0x47, "Numpad7")] { assert_eq!(key(s), Some(n)) }
        assert_eq!((key(0), key(0x14a), key(0x1ff)), (None, None, None));
    }
    #[test] fn dragging_across_the_game() {
        assert_eq!(across(640.0, 1280.0, 2560.0, true), 0.5);
        assert_eq!(across(-100.0, 1280.0, 2560.0, true), 0.0);
        assert_eq!(across(-3200.0, 1280.0, 2560.0, true), -0.5);
        assert_eq!(across(4480.0, 1280.0, 2560.0, false), 1.5);
    }
}
