//! The worker: a tray icon, a message loop and nothing else. It never loads the browser part.
use crate::{log, win, Info};
use serde_json::{json, Map, Value};
use std::{cell::RefCell, path::{Path, PathBuf}};
use windows::core::{w, HSTRING, PCSTR, PCWSTR};
use windows::Win32::{Foundation::*, System::{DataExchange::COPYDATASTRUCT, LibraryLoader::*, Threading::*}, UI::{Accessibility::*, Shell::*, WindowsAndMessaging::*}};

pub struct Item { pub text: &'static str, pub ticked: bool, pub action: &'static str }

pub trait Program {
    /// Looks at the world and acts. Sets its own timer (number 1) when it needs another look.
    fn check(&mut self);
    /// Something you did in the window or the tray. Returns a reply for the window, if it has one.
    fn act(&mut self, what: &str, v: &Value) -> Option<Value>;
    fn state(&self) -> Value;
    fn tip(&self) -> String;
    fn menu(&self) -> Vec<Item>;
    fn stop(&mut self);
    /// Windows moved something, so look closely next time.
    fn hurry(&mut self) {}
    /// The global shortcut. Returns the window that should get the keyboard.
    fn shortcut(&mut self) -> Option<HWND> { None }
    fn window_closed(&mut self) {}
    fn ending(&mut self, _yes: bool) {}
    /// True when there is nothing to do, so it needn't stay running without its window.
    fn idle(&self) -> bool { false }
    /// Which of the program's icons to show.
    fn icon(&self) -> u16 { 1 }
    /// Something was plugged in or unplugged.
    fn devices(&mut self) {}
    /// Any other message Windows sends the worker, such as the screen turning off.
    fn heard(&mut self, _message: u32, _w: usize, _l: isize) {}
    /// Whether to listen to Windows' announcements about windows.
    fn listens(&self) -> bool { false }
}
pub type Make = fn(&Path, HWND) -> Box<dyn Program>;

const TRAY: u32 = WM_APP + 1;
const ACT: u32 = WM_APP + 2;

struct App { p: Box<dyn Program>, info: &'static Info, folder: PathBuf, test: bool, main: HWND, ui: HWND, sent: Map<String, Value>, tip: String }

thread_local! {
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
    static ACTS: RefCell<Vec<Value>> = const { RefCell::new(vec![]) };
    static TASKBAR: u32 = unsafe { RegisterWindowMessageW(w!("TaskbarCreated")) };
}
/// Does nothing if Windows calls back while the state is already in use.
fn with<R>(f: impl FnOnce(&mut App) -> R) -> Option<R> { APP.with(|a| a.try_borrow_mut().ok().and_then(|mut a| a.as_mut().map(f))) }

/// Hands text to the other half of the app. Never waits long, so a stuck window can't hold up the worker.
pub fn send(to: HWND, v: &Value) -> bool {
    let t = v.to_string();
    let d = COPYDATASTRUCT { dwData: 0x4A47, cbData: t.len() as u32, lpData: t.as_ptr() as *mut _ };
    unsafe { SendMessageTimeoutW(to, WM_COPYDATA, WPARAM(0), LPARAM(&d as *const _ as isize), SMTO_ABORTIFHUNG, 100, None).0 != 0 }
}
pub fn received(l: LPARAM) -> Option<Value> {
    unsafe {
        let d = (l.0 as *const COPYDATASTRUCT).as_ref()?;
        if d.dwData != 0x4A47 || d.lpData.is_null() || d.cbData > 8_000_000 { return None }
        serde_json::from_slice(std::slice::from_raw_parts(d.lpData as *const u8, d.cbData as usize)).ok()
    }
}

impl App {
    fn check(&mut self) {
        self.p.check();
        self.refresh();
    }
    fn refresh(&mut self) {
        let tip = self.p.tip();
        if tip != self.tip { icon(self.main, NIM_MODIFY, self.p.icon(), self.info.name, &tip); self.tip = tip }
        if self.ui.is_invalid() { return }
        if !win::alive(self.ui) {
            self.ui = win::NONE; self.p.window_closed();
            if self.p.idle() { unsafe { PostQuitMessage(0) } }
            return;
        }
        let Value::Object(now) = self.p.state() else { return };
        let new: Map<String, Value> = now.iter().filter(|(k, v)| self.sent.get(*k) != Some(v)).map(|(k, v)| (k.clone(), v.clone())).collect();
        if !new.is_empty() && send(self.ui, &json!({ "set": new })) { self.sent = now }
    }
    fn act(&mut self, a: Value) {
        let (what, v) = (a["do"].as_str().unwrap_or(""), &a["v"]);
        match what {
            "quit" => return unsafe { PostQuitMessage(0) },
            "bye" => { self.ui = win::NONE; self.p.window_closed(); if self.p.idle() { unsafe { PostQuitMessage(0) } } return }
            "hello" => { self.ui = HWND(v.as_i64().unwrap_or(0) as isize as *mut _); self.sent.clear() }
            _ => {}
        }
        if let Some(r) = self.p.act(what, v) { send(self.ui, &r); }
        self.refresh();
    }
}

fn icon(main: HWND, how: NOTIFY_ICON_MESSAGE, which: u16, name: &str, text: &str) {
    unsafe {
        let mut n = NOTIFYICONDATAW { cbSize: size_of::<NOTIFYICONDATAW>() as u32, hWnd: main, uID: 1, uFlags: NIF_ICON | NIF_MESSAGE | NIF_TIP, uCallbackMessage: TRAY, ..Default::default() };
        if let Ok(i) = GetModuleHandleW(None) { if let Ok(i) = LoadImageW(Some(i.into()), PCWSTR(which as usize as *const u16), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED) { n.hIcon = HICON(i.0) } }
        for (d, s) in n.szTip.iter_mut().zip(format!("{name}: {text}").encode_utf16().take(127)) { *d = s }
        let _ = Shell_NotifyIconW(how, &n);
    }
}

fn open() { with(|a| crate::again(false, &a.folder, a.test)); }

fn menu(main: HWND) {
    let Some((items, name, window)) = with(|a| (a.p.menu(), a.info.name, !a.info.html.is_empty())) else { return };
    unsafe {
        let Ok(m) = CreatePopupMenu() else { return };
        if window {
        let _ = AppendMenuW(m, MF_STRING, 1, &HSTRING::from(format!("Open {name}")));
        let _ = SetMenuDefaultItem(m, 1, 0);
        let _ = AppendMenuW(m, MF_SEPARATOR, 0, None);
        }
        for (i, x) in items.iter().enumerate() { let _ = AppendMenuW(m, if x.ticked { MF_STRING | MF_CHECKED } else { MF_STRING }, 10 + i, &HSTRING::from(x.text)); }
        let _ = AppendMenuW(m, MF_SEPARATOR, 0, None);
        let _ = AppendMenuW(m, MF_STRING, 2, w!("Quit"));
        let mut p = POINT::default();
        let _ = GetCursorPos(&mut p);
        let _ = SetForegroundWindow(main);
        let c = TrackPopupMenu(m, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, p.x, p.y, None, main, None).0;
        let _ = DestroyMenu(m);
        match c {
            1 => open(),
            2 => PostQuitMessage(0),
            c if c >= 10 => { let x = &items[c as usize - 10]; with(|a| a.act(json!({ "do": x.action, "v": !x.ticked }))); }
            _ => {}
        }
    }
}

unsafe extern "system" fn proc(h: HWND, m: u32, wp: WPARAM, l: LPARAM) -> LRESULT {
    match m {
        WM_TIMER => { with(App::check); }
        WM_HOTKEY => {
            if let Some(Some(to)) = with(|a| a.p.shortcut()) {
                unsafe { if !win::alive(to) || !SetForegroundWindow(to).as_bool() { let _ = SetForegroundWindow(GetShellWindow()); } }
                with(App::check);
            }
        }
        WM_COPYDATA => {
            let Some(v) = received(l) else { return LRESULT(0) };
            ACTS.with(|q| q.borrow_mut().push(v));
            unsafe { let _ = PostMessageW(Some(h), ACT, WPARAM(0), LPARAM(0)); }
            return LRESULT(1);
        }
        ACT => for v in ACTS.with(|q| std::mem::take(&mut *q.borrow_mut())) { with(|a| a.act(v)); },
        WM_CLOSE => unsafe { PostQuitMessage(0) },
        WM_DISPLAYCHANGE => { with(|a| { a.p.hurry(); a.check() }); }
        WM_DEVICECHANGE => { with(|a| a.p.devices()); return LRESULT(1) }
        WM_QUERYENDSESSION => { with(|a| a.p.ending(true)); return LRESULT(1) }
        WM_ENDSESSION => { with(|a| if wp.0 == 0 { a.p.ending(false) } else { a.p.stop() }); }
        TRAY => match l.0 as u32 & 0xffff { WM_LBUTTONUP if with(|a| a.info.html.is_empty()) != Some(true) => open(), WM_LBUTTONUP | WM_RBUTTONUP => menu(h), _ => {} },
        _ if m == TASKBAR.with(|t| *t) => { with(|a| icon(a.main, NIM_ADD, a.p.icon(), a.info.name, &a.tip)); }
        WM_POWERBROADCAST | 0x02B1 => { with(|a| { a.p.heard(m, wp.0, l.0); a.check() }); return LRESULT(1) }
        _ => return unsafe { DefWindowProcW(h, m, wp, l) },
    }
    LRESULT(0)
}

unsafe extern "system" fn on_event(_: HWINEVENTHOOK, ev: u32, _: HWND, _: i32, _: i32, _: u32, _: u32) {
    with(|a| {
        if matches!(ev, EVENT_SYSTEM_FOREGROUND | EVENT_SYSTEM_MOVESIZEEND | EVENT_SYSTEM_MINIMIZEEND) { a.p.hurry() }
        a.check()
    });
}

pub fn run(info: &'static Info, folder: &Path, test: bool, make: Make) {
    std::panic::set_hook(Box::new(|p| { win::free_cursor(); win::cut_taskbar(None); log(&format!("Stopped: {p}")) })); // never leave the mouse held
    unsafe {
        let one = CreateMutexW(None, true, &HSTRING::from(info.mutex));
        if one.is_err() || GetLastError() == ERROR_ALREADY_EXISTS { return }
        if FindWindowW(&HSTRING::from(info.core), None).is_ok() { return } // an earlier version, which used another name for that
        // Dark tray menu, to match the window. Missing on old versions of Windows, and harmless then.
        if let Ok(u) = LoadLibraryW(w!("uxtheme.dll")) { if let Some(f) = GetProcAddress(u, PCSTR(135 as *const u8)) { let f: extern "system" fn(i32) -> i32 = std::mem::transmute(f); f(2); } }
        let Ok(inst) = GetModuleHandleW(None) else { return };
        let class = HSTRING::from(info.core);
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(proc), hInstance: inst.into(), lpszClassName: PCWSTR(class.as_ptr()), ..Default::default() });
        let Ok(main) = CreateWindowExW(WS_EX_TOOLWINDOW, &class, &class, WS_POPUP, 0, 0, 0, 0, None, None, Some(inst.into()), None) else { return };
        let p = make(folder, main);
        let listens = p.listens();
        APP.with(|a| *a.borrow_mut() = Some(App { p, info, folder: folder.into(), test, main, ui: win::NONE, sent: Map::new(), tip: String::new() }));
        icon(main, NIM_ADD, 1, info.name, "");
        let hook = listens.then(|| SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MINIMIZEEND, None, Some(on_event), 0, 0, WINEVENT_OUTOFCONTEXT));
        with(App::check);
        let mut m = MSG::default();
        while GetMessageW(&mut m, None, 0, 0).as_bool() { DispatchMessageW(&m); }
        if let Some(h) = hook { let _ = UnhookWinEvent(h); }
        with(|a| { a.p.stop(); if win::alive(a.ui) { let _ = PostMessageW(Some(a.ui), WM_CLOSE, WPARAM(1), LPARAM(0)); } });
        icon(main, NIM_DELETE, 1, info.name, "");
    }
}
