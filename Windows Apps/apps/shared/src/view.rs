//! The window, in its own process. Closing it ends the process, so nothing of it is left while you play.
use crate::{again, log, tray::{received, send}, win, Info};
use raw_window_handle::{HandleError, HasWindowHandle, RawWindowHandle, Win32WindowHandle, WindowHandle};
use serde_json::{json, Value};
use std::{cell::RefCell, collections::HashMap, ffi::c_void, num::NonZeroIsize, path::Path, time::Duration};
use windows::core::{w, BOOL, HSTRING, PCWSTR};
use windows::Win32::{Foundation::*, Graphics::{Dwm::*, Gdi::*}, System::{Com::*, LibraryLoader::*}, UI::{Controls::MARGINS, HiDpi::*, Input::KeyboardAndMouse::*, Shell::*, WindowsAndMessaging::*}};
use wry::{WebContext, WebView, WebViewBuilder, WebViewBuilderExtWindows};

const GOT: u32 = WM_APP + 1;
const SAID: u32 = WM_APP + 2;
thread_local! {
    static VIEW: RefCell<Option<WebView>> = const { RefCell::new(None) };
    static IN: RefCell<Vec<Value>> = const { RefCell::new(vec![]) };
    static OUT: RefCell<Vec<Value>> = const { RefCell::new(vec![]) };
    static ICONS: RefCell<HashMap<String, Value>> = RefCell::new(HashMap::new());
    static CORE: RefCell<&'static str> = const { RefCell::new("") };
}
fn find(class: &str) -> HWND { unsafe { FindWindowW(&HSTRING::from(class), None).unwrap_or(win::NONE) } }
fn core() -> HWND { find(CORE.with(|c| *c.borrow())) }

/// The worker sends program paths. Their icons are made here, to keep that work out of it.
fn icons(v: &mut Value) {
    match v {
        Value::Array(a) => a.iter_mut().for_each(icons),
        Value::Object(o) => {
            if let Some(Value::String(p)) = o.remove("exe") {
                let i = ICONS.with(|c| c.borrow_mut().entry(p.clone()).or_insert_with(|| json!(win::icon(&p))).clone());
                o.insert("icon".into(), i);
            }
            o.values_mut().for_each(icons)
        }
        _ => {}
    }
}

fn front(h: HWND) {
    unsafe { let _ = ShowWindow(h, if IsIconic(h).as_bool() { SW_RESTORE } else { SW_SHOW }); let _ = SetForegroundWindow(h); }
}
fn said(h: HWND, a: Value) {
    match a["do"].as_str().unwrap_or("") {
        "ready" => { send(core(), &json!({ "do": "hello", "v": h.0 as isize as i64 })); front(h); VIEW.with(|v| v.borrow().as_ref().map(|v| v.focus())); }
        "drag" => unsafe { if GetAsyncKeyState(VK_LBUTTON.0 as i32) < 0 { let _ = ReleaseCapture(); SendMessageW(h, WM_NCLBUTTONDOWN, Some(WPARAM(HTCAPTION as usize)), Some(LPARAM(0))); } },
        "min" => unsafe { let _ = ShowWindow(h, SW_MINIMIZE); },
        "close" => win::close(h),
        _ => { if !send(core(), &a) { log("The app didn't answer its window") } }
    }
}

unsafe extern "system" fn proc(h: HWND, m: u32, wp: WPARAM, l: LPARAM) -> LRESULT {
    match m {
        WM_NCCALCSIZE if wp.0 != 0 => {} // the page draws its own title bar
        WM_ERASEBKGND => return LRESULT(1),
        WM_COPYDATA => { let Some(v) = received(l) else { return LRESULT(0) }; IN.with(|q| q.borrow_mut().push(v)); unsafe { let _ = PostMessageW(Some(h), GOT, WPARAM(0), LPARAM(0)); } return LRESULT(1) }
        GOT => for mut v in IN.with(|q| std::mem::take(&mut *q.borrow_mut())) { icons(&mut v); VIEW.with(|w| w.borrow().as_ref().map(|w| w.evaluate_script(&format!("got({v})")))); },
        SAID => for v in OUT.with(|q| std::mem::take(&mut *q.borrow_mut())) { said(h, v) },
        WM_SETFOCUS => { VIEW.with(|v| v.try_borrow().ok().map(|v| v.as_ref().map(|v| v.focus()))); }
        WM_TIMER => unsafe { let _ = KillTimer(Some(h), 1); if !win::visible(h) { log("The page was slow to load"); front(h) } },
        WM_CLOSE => unsafe { if wp.0 == 0 { send(core(), &json!({ "do": "bye" })); } let _ = ShowWindow(h, SW_HIDE); PostQuitMessage(0) },
        _ => return unsafe { DefWindowProcW(h, m, wp, l) },
    }
    LRESULT(0)
}

struct Parent(HWND);
impl HasWindowHandle for Parent {
    fn window_handle(&self) -> Result<WindowHandle<'_>, HandleError> {
        let h = NonZeroIsize::new(self.0 .0 as isize).ok_or(HandleError::Unavailable)?;
        Ok(unsafe { WindowHandle::borrow_raw(RawWindowHandle::Win32(Win32WindowHandle::new(h))) })
    }
}

fn open(info: &Info, folder: &Path) -> Result<(HWND, WebContext), Box<dyn std::error::Error>> {
    unsafe {
        let inst = GetModuleHandleW(None)?;
        let icon = LoadImageW(Some(inst.into()), PCWSTR(1 as *const u16), IMAGE_ICON, 0, 0, LR_DEFAULTSIZE | LR_SHARED).map(|i| HICON(i.0)).unwrap_or_default();
        let class = HSTRING::from(info.view);
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(proc), hInstance: inst.into(), lpszClassName: PCWSTR(class.as_ptr()), hIcon: icon, hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(), hbrBackground: HBRUSH(GetStockObject(BLACK_BRUSH).0), ..Default::default() });
        let mut at = POINT::default();
        let _ = GetCursorPos(&mut at);
        let monitor = MonitorFromPoint(at, MONITOR_DEFAULTTONEAREST);
        let mut i = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(monitor, &mut i);
        let (mut dpi, mut dy) = (96, 96);
        let _ = GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi, &mut dy);
        let (cw, ch, r) = (info.size.0 * dpi as i32 / 96, info.size.1 * dpi as i32 / 96, i.rcWork);
        let h = CreateWindowExW(WINDOW_EX_STYLE(0), &class, &HSTRING::from(info.name), WS_CAPTION | WS_MINIMIZEBOX | WS_CLIPCHILDREN,
            (r.left + r.right - cw) / 2, (r.top + r.bottom - ch) / 2, cw, ch, None, None, Some(inst.into()), None)?;
        let yes = BOOL(1);
        let _ = DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &yes as *const _ as *const c_void, 4);
        let mica = DWMSBT_MAINWINDOW;
        let _ = DwmSetWindowAttribute(h, DWMWA_SYSTEMBACKDROP_TYPE, &mica as *const _ as *const c_void, 4);
        let _ = DwmExtendFrameIntoClientArea(h, &MARGINS { cxLeftWidth: -1, cxRightWidth: -1, cyTopHeight: -1, cyBottomHeight: -1 });
        let _ = SetWindowPos(h, None, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        let page = info.html.replace("/*BASE*/", include_str!("../ui/base.css")).replace("<!--SCREEN-->", include_str!("../ui/screen.svg")).replace("/*LIB*/", include_str!("../ui/lib.js"));
        let mut context = WebContext::new(Some(folder.join("Window data")));
        let id = h.0 as isize;
        let view = WebViewBuilder::new_with_web_context(&mut context).with_transparent(true).with_devtools(false).with_browser_accelerator_keys(false).with_html(page)
            .with_ipc_handler(move |r| {
                if let Ok(v) = serde_json::from_str(r.body()) { OUT.with(|a| a.borrow_mut().push(v)) }
                let _ = PostMessageW(Some(HWND(id as *mut _)), SAID, WPARAM(0), LPARAM(0));
            })
            .build(&Parent(h))?;
        VIEW.with(|v| *v.borrow_mut() = Some(view));
        SetTimer(Some(h), 1, 4000, None);
        Ok((h, context))
    }
}

pub fn run(info: &'static Info, folder: &Path, test: bool) {
    CORE.with(|c| *c.borrow_mut() = info.core);
    let already = find(info.view);
    if !already.is_invalid() { return front(already) }
    if core().is_invalid() {
        again(true, folder, test);
        for _ in 0..300 { if !core().is_invalid() { break } std::thread::sleep(Duration::from_millis(10)) }
    }
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        let _ = SetCurrentProcessExplicitAppUserModelID(&HSTRING::from(info.id));
    }
    match open(info, folder) {
        Ok((h, _context)) => unsafe {
            let mut m = MSG::default();
            while GetMessageW(&mut m, None, 0, 0).as_bool() { let _ = TranslateMessage(&m); DispatchMessageW(&m); }
            VIEW.with(|v| v.borrow_mut().take());
            let _ = DestroyWindow(h);
        },
        Err(e) => { log(&format!("The window didn't open: {e}")); unsafe { MessageBoxW(None, w!("The window couldn't open. The app itself is still running in the tray."), &HSTRING::from(info.name), MB_OK); } }
    }
}
