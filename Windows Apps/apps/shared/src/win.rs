//! Small, safe wrappers around the Windows calls this app uses.
use std::{ffi::c_void, path::Path};
use windows::core::{HSTRING, PCWSTR, PWSTR};
use windows::Win32::{
    Foundation::*,
    Graphics::{Dwm::*, Gdi::*},
    System::{Registry::*, Threading::*},
    UI::{Shell::*, WindowsAndMessaging::*},
};

pub const NONE: HWND = HWND(std::ptr::null_mut());

pub fn w(r: &RECT) -> i32 { r.right - r.left }
pub fn h(r: &RECT) -> i32 { r.bottom - r.top }
pub fn contains(outer: &RECT, r: &RECT) -> bool {
    r.left >= outer.left && r.top >= outer.top && r.right <= outer.right && r.bottom <= outer.bottom
}

pub fn alive(h: HWND) -> bool { !h.is_invalid() && unsafe { IsWindow(Some(h)).as_bool() } }
pub fn visible(h: HWND) -> bool { unsafe { IsWindowVisible(h).as_bool() } }
pub fn minimized(h: HWND) -> bool { unsafe { IsIconic(h).as_bool() } }
pub fn hung(h: HWND) -> bool { unsafe { IsHungAppWindow(h).as_bool() } }
pub fn rect(h: HWND) -> Option<RECT> {
    let mut r = RECT::default();
    unsafe { GetWindowRect(h, &mut r).ok()? };
    Some(r)
}
/// The part of a window you can see, without Windows' invisible resize edge.
pub fn visible_rect(h: HWND) -> Option<RECT> {
    let mut r = RECT::default();
    unsafe { DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, &mut r as *mut _ as *mut c_void, 16).ok()? };
    Some(r)
}
pub fn title(h: HWND) -> String {
    let mut b = [0u16; 256];
    let n = unsafe { GetWindowTextW(h, &mut b) } as usize;
    String::from_utf16_lossy(&b[..n]).trim().to_string()
}
pub fn class(h: HWND) -> String {
    let mut b = [0u16; 256];
    let n = unsafe { GetClassNameW(h, &mut b) } as usize;
    String::from_utf16_lossy(&b[..n])
}
pub fn pid(h: HWND) -> u32 {
    let mut p = 0;
    unsafe { GetWindowThreadProcessId(h, Some(&mut p)) };
    p
}
/// Asks only for the program's path. This access can't read or change the program's memory.
pub fn path_of(pid: u32) -> String {
    unsafe {
        let Ok(p) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else { return String::new() };
        let (mut b, mut n) = ([0u16; 1024], 1024u32);
        let ok = QueryFullProcessImageNameW(p, PROCESS_NAME_WIN32, PWSTR(b.as_mut_ptr()), &mut n).is_ok();
        let _ = CloseHandle(p);
        if ok { String::from_utf16_lossy(&b[..n as usize]) } else { String::new() }
    }
}
pub fn file_name(path: &str) -> String {
    Path::new(path).file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default()
}
pub fn windows() -> Vec<HWND> {
    unsafe extern "system" fn each(h: HWND, l: LPARAM) -> windows::core::BOOL {
        unsafe { (*(l.0 as *mut Vec<HWND>)).push(h) };
        true.into()
    }
    let mut v: Vec<HWND> = Vec::with_capacity(256);
    unsafe { let _ = EnumWindows(Some(each), LPARAM(&mut v as *mut _ as isize)); };
    v
}
pub struct Monitor { pub full: RECT, pub work: RECT }
/// The screen to use: the widest ultrawide, or the widest of any kind if there is none.
pub fn widest() -> Option<Monitor> {
    unsafe extern "system" fn each(m: HMONITOR, _: HDC, _: *mut RECT, l: LPARAM) -> windows::core::BOOL {
        unsafe { (*(l.0 as *mut Vec<HMONITOR>)).push(m) };
        true.into()
    }
    let mut v: Vec<HMONITOR> = vec![];
    unsafe { let _ = EnumDisplayMonitors(None, None, Some(each), LPARAM(&mut v as *mut _ as isize)); }
    v.into_iter()
        .filter_map(|m| {
            let mut i = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..Default::default() };
            unsafe { GetMonitorInfoW(m, &mut i).as_bool() }.then_some(Monitor { full: i.rcMonitor, work: i.rcWork })
        })
        .max_by_key(|m| (ultrawide(&m.full), w(&m.full)))
}
/// About 21:9 or wider, so there is room beside a game. Goes by shape, as a 4K TV is wide in pixels but has no room to spare.
pub fn ultrawide(r: &RECT) -> bool { h(r) > 0 && w(r) * 10 >= h(r) * 22 }

const SIZES: [(i32, i32); 9] = [(1280, 720), (1600, 900), (1920, 1080), (2560, 1080), (2560, 1440), (3200, 1800), (3440, 1440), (3840, 2160), (5120, 2160)];
fn plain((w, h): (i32, i32)) -> bool { w * 9 == h * 16 }
/// Game sizes that leave room at the sides of this screen: ordinary widescreen ones, and wider ones that use its full height.
pub fn sizes(sw: i32, sh: i32) -> Vec<(i32, i32)> { SIZES.into_iter().filter(|s| s.0 + 320 <= sw && s.1 <= sh && (plain(*s) || s.1 == sh)).collect() }
/// The biggest ordinary size that fits.
pub fn best(sw: i32, sh: i32) -> (i32, i32) { sizes(sw, sh).into_iter().rfind(|s| plain(*s)).unwrap_or((sw * 3 / 5, sh)) }
pub fn close(h: HWND) { unsafe { let _ = PostMessageW(Some(h), WM_CLOSE, WPARAM(0), LPARAM(0)); } }
pub fn free_cursor() { unsafe { let _ = ClipCursor(None); } }

pub fn reg_read(root: HKEY, key: &str, name: &str) -> Option<String> {
    let (mut b, mut n) = ([0u16; 1024], 2048u32);
    let r = unsafe { RegGetValueW(root, &HSTRING::from(key), &HSTRING::from(name), RRF_RT_REG_SZ, None, Some(b.as_mut_ptr() as *mut c_void), Some(&mut n)) };
    r.is_ok().then(|| String::from_utf16_lossy(&b[..(n as usize / 2).saturating_sub(1)]))
}

const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
fn me() -> std::path::PathBuf { std::env::current_exe().unwrap_or_default() }
pub fn starts_with_windows(name: &str) -> bool { runs_at_sign_in(name, &me()) }
pub fn start_with_windows(name: &str, on: bool) -> bool { run_at_sign_in(name, &me(), on) }
pub fn runs_at_sign_in(name: &str, exe: &Path) -> bool { reg_read(HKEY_CURRENT_USER, RUN, name).is_some_and(|v| v.eq_ignore_ascii_case(&format!("\"{}\" --tray", exe.display()))) }
pub fn run_at_sign_in(name: &str, exe: &Path, on: bool) -> bool {
    if on { reg_text(RUN, name, &format!("\"{}\" --tray", exe.display())) } else { unsafe { RegDeleteKeyValueW(HKEY_CURRENT_USER, &HSTRING::from(RUN), &HSTRING::from(name)).is_ok() } }
}
/// Both write only to this user's part of the registry.
pub fn reg_text(key: &str, name: &str, v: &str) -> bool {
    let v: Vec<u16> = v.encode_utf16().chain([0]).collect();
    unsafe { RegSetKeyValueW(HKEY_CURRENT_USER, &HSTRING::from(key), &HSTRING::from(name), REG_SZ.0, Some(v.as_ptr() as *const c_void), v.len() as u32 * 2).is_ok() }
}
pub fn reg_number(key: &str, name: &str, v: u32) -> bool {
    unsafe { RegSetKeyValueW(HKEY_CURRENT_USER, &HSTRING::from(key), &HSTRING::from(name), REG_DWORD.0, Some(&v as *const _ as *const c_void), 4).is_ok() }
}

/// A program's own icon as a picture the interface can show.
pub fn icon(path: &str) -> Option<String> {
    if path.is_empty() || !Path::new(path).exists() { return None; }
    unsafe {
        let f: IShellItemImageFactory = SHCreateItemFromParsingName(PCWSTR(HSTRING::from(path).as_ptr()), None).ok()?;
        let bmp = f.GetImage(SIZE { cx: 128, cy: 128 }, SIIGBF_ICONONLY).ok()?;
        let mut b = BITMAP::default();
        GetObjectW(bmp.into(), size_of::<BITMAP>() as i32, Some(&mut b as *mut _ as *mut c_void));
        let (bw, bh) = (b.bmWidth, b.bmHeight.abs());
        let mut px = vec![0u8; (bw * bh * 4) as usize];
        let mut info = BITMAPINFO::default();
        info.bmiHeader = BITMAPINFOHEADER { biSize: size_of::<BITMAPINFOHEADER>() as u32, biWidth: bw, biHeight: -bh, biPlanes: 1, biBitCount: 32, ..Default::default() };
        let dc = CreateCompatibleDC(None);
        let got = GetDIBits(dc, bmp, 0, bh as u32, Some(px.as_mut_ptr() as *mut c_void), &mut info, DIB_RGB_COLORS);
        let _ = DeleteDC(dc);
        let _ = DeleteObject(bmp.into());
        if got == 0 { return None; }
        for p in px.chunks_exact_mut(4) {
            p.swap(0, 2);
            let a = p[3] as u32;
            if a > 0 && a < 255 { for c in &mut p[..3] { *c = (*c as u32 * 255 / a).min(255) as u8 } }
        }
        let mut out = vec![];
        let mut e = png::Encoder::new(&mut out, bw as u32, bh as u32);
        e.set_color(png::ColorType::Rgba);
        e.set_depth(png::BitDepth::Eight);
        e.write_header().ok()?.write_image_data(&px).ok()?;
        use base64::Engine;
        Some(format!("data:image/png;base64,{}", base64::engine::general_purpose::STANDARD.encode(out)))
    }
}

const TASKBAR: &str = r"Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced";
/// Where Windows puts the taskbar's buttons: 0 left, 1 middle. This is its own setting, under Taskbar behaviors.
pub fn taskbar_align() -> u32 {
    let (mut v, mut n) = (1u32, 4u32);
    let ok = unsafe { RegGetValueW(HKEY_CURRENT_USER, &HSTRING::from(TASKBAR), &HSTRING::from("TaskbarAl"), RRF_RT_REG_DWORD, None, Some(&mut v as *mut _ as *mut c_void), Some(&mut n)).is_ok() };
    if ok { v } else { 1 }
}
pub fn set_taskbar_align(v: u32) -> bool {
    reg_number(TASKBAR, "TaskbarAl", v)
}
/// Whether the taskbar is drawn over this window.
pub fn under_taskbar(h: HWND) -> bool {
    unsafe {
        let Ok(bar) = FindWindowW(windows::core::w!("Shell_TrayWnd"), None) else { return false };
        let mut p = h;
        for _ in 0..300 { match GetWindow(p, GW_HWNDPREV) { Ok(n) if n == bar => return visible(bar), Ok(n) => p = n, Err(_) => return false } }
    }
    false
}
/// Cuts a strip out of the taskbar, from `x1` to `x2` on the screen, or makes it whole again. Nothing shows or can be
/// clicked there, even when Start brings the taskbar forward. Returns false if Windows has no taskbar right now.
pub fn cut_taskbar(gap: Option<(i32, i32)>) -> bool {
    unsafe {
        let Ok(bar) = FindWindowW(windows::core::w!("Shell_TrayWnd"), None) else { return false };
        let mut now = RECT::default();
        let cut = GetWindowRgnBox(bar, &mut now) == COMPLEXREGION;
        let Some((x1, x2)) = gap else { if cut { if let Some(b) = rect(bar) { let _ = SetWindowRgn(bar, Some(CreateRectRgn(0, 0, w(&b), h(&b))), true); } } return true };
        let Some(b) = rect(bar) else { return false };
        let all = CreateRectRgn(0, 0, w(&b), h(&b));
        let hole = CreateRectRgn(x1 - b.left, 0, x2 - b.left, h(&b));
        CombineRgn(Some(all), Some(all), Some(hole), RGN_DIFF);
        let _ = DeleteObject(hole.into());
        // Already right? A game often starts in a small window, so the gap has to follow it.
        let old = CreateRectRgn(0, 0, 0, 0);
        let same = cut && GetWindowRgn(bar, old) != RGN_ERROR && EqualRgn(old, all).as_bool();
        let _ = DeleteObject(old.into());
        if same { let _ = DeleteObject(all.into()); return true }
        if SetWindowRgn(bar, Some(all), true) == 0 { let _ = DeleteObject(all.into()); return false } // otherwise Windows owns it now
        true
    }
}
/// Whether this window is the Start menu, which is what the Windows key opens.
pub fn is_start(h: HWND) -> bool {
    class(h) == "Windows.UI.Core.CoreWindow" && matches!(file_name(&path_of(pid(h))).to_lowercase().as_str(), "startmenuexperiencehost.exe" | "searchhost.exe")
}
pub fn pointer_showing() -> bool {
    let mut c = CURSORINFO { cbSize: size_of::<CURSORINFO>() as u32, ..Default::default() };
    unsafe { GetCursorInfo(&mut c).is_err() || c.flags == CURSOR_SHOWING }
}
/// Ends a move or resize that is under way, with the message Windows itself uses for that.
pub fn end_drag(h: HWND) { unsafe { let _ = PostMessageW(Some(h), WM_CANCELMODE, WPARAM(0), LPARAM(0)); } }
/// A Mac side window, if one is open.
pub fn mac_side(name: &str) -> Option<HWND> { windows().into_iter().find(|h| visible(*h) && title(*h).starts_with(name) && class(*h) == "MacSide") }

fn long(h: HWND, i: WINDOW_LONG_PTR_INDEX) -> u32 { unsafe { GetWindowLongW(h, i) as u32 } }
pub fn on_top(h: HWND) -> bool { long(h, GWL_EXSTYLE) & WS_EX_TOPMOST.0 != 0 }
pub fn keep_on_top(h: HWND, on: bool) {
    unsafe { let _ = SetWindowPos(h, Some(if on { HWND_TOPMOST } else { HWND_NOTOPMOST }), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS); }
}
/// An ordinary app window: has a frame, and isn't a menu, overlay, tooltip, part of Windows' desktop or hidden on another desktop.
pub fn ordinary(h: HWND) -> bool {
    if !visible(h) || minimized(h) { return false }
    if long(h, GWL_STYLE) & (WS_CAPTION.0 | WS_THICKFRAME.0) == 0 || long(h, GWL_EXSTYLE) & (WS_EX_TOOLWINDOW.0 | WS_EX_NOACTIVATE.0 | WS_EX_TRANSPARENT.0) != 0 { return false }
    let mut cloaked = 0u32;
    unsafe { let _ = DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut cloaked as *mut _ as *mut c_void, 4); }
    cloaked == 0 && !matches!(class(h).as_str(), "Windows.UI.Core.CoreWindow" | "XamlExplorerHostIslandWindow" | "Shell_TrayWnd" | "Progman" | "WorkerW")
}
/// True while you are dragging or resizing it.
pub fn being_moved(h: HWND) -> bool {
    let mut g = GUITHREADINFO { cbSize: size_of::<GUITHREADINFO>() as u32, ..Default::default() };
    unsafe { GetGUIThreadInfo(GetWindowThreadProcessId(h, None), &mut g).is_ok() && g.flags.0 & GUI_INMOVESIZE.0 != 0 }
}
/// Where a window goes so all of it you can see is inside `room`, touching the edge away from the game. Sizes are of the visible part.
pub fn fit(v: &RECT, room: &RECT, left: bool, resizable: bool) -> RECT {
    let (cw, ch) = if resizable { (w(v).min(w(room)), h(v).min(h(room))) } else { (w(v), h(v)) };
    let x = if cw >= w(room) { if left { room.right - cw } else { room.left } }
        else { v.left.clamp(room.left, room.right - cw) };
    let y = v.top.min(room.bottom - ch).max(room.top);
    // Too big to fit and can't shrink: keep it off the game as far as the screen allows.
    let x = if cw > w(room) { if left { room.left } else { room.right - cw } } else { x };
    RECT { left: x, top: y, right: x + cw, bottom: y + ch }
}
pub fn move_aside(hwnd: HWND, room: &RECT, left: bool) {
    let Some(r) = rect(hwnd) else { return };
    let v = visible_rect(hwnd).unwrap_or(r);
    let resizable = long(hwnd, GWL_STYLE) & WS_THICKFRAME.0 != 0;
    let t = fit(&v, room, left, resizable);
    unsafe {
        if IsZoomed(hwnd).as_bool() {
            // Leaving full size and moving in one step, without taking the keyboard from the game.
            let mut p = WINDOWPLACEMENT { length: size_of::<WINDOWPLACEMENT>() as u32, ..Default::default() };
            if GetWindowPlacement(hwnd, &mut p).is_err() { return }
            p.flags = WPF_ASYNCWINDOWPLACEMENT; p.showCmd = SW_SHOWNOACTIVATE.0 as u32; p.rcNormalPosition = t;
            let _ = SetWindowPlacement(hwnd, &p);
        } else {
            let (x, y) = (t.left - (v.left - r.left), t.top - (v.top - r.top));
            let _ = SetWindowPos(hwnd, Some(HWND_TOP), x, y, w(&t) + w(&r) - w(&v), h(&t) + h(&r) - h(&v), SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const L: RECT = RECT { left: 0, top: 0, right: 1280, bottom: 1392 };
    const R: RECT = RECT { left: 3840, top: 0, right: 5120, bottom: 1392 };
    fn r(l: i32, t: i32, w: i32, h: i32) -> RECT { RECT { left: l, top: t, right: l + w, bottom: t + h } }
    #[test] fn fits_any_ultrawide() {
        for (s, best_one) in [((5120, 1440), (2560, 1440)), ((3440, 1440), (2560, 1440)), ((2560, 1080), (1920, 1080)), ((3840, 1080), (1920, 1080)), ((3840, 1600), (2560, 1440)), ((5120, 2160), (3840, 2160)), ((7680, 2160), (3840, 2160))] {
            assert!(ultrawide(&r(0, 0, s.0, s.1))); assert_eq!(best(s.0, s.1), best_one); assert!(sizes(s.0, s.1).len() >= 3);
        }
        for s in [(3840, 2160), (2560, 1440), (1920, 1200), (1080, 1920), (0, 0)] { assert!(!ultrawide(&r(0, 0, s.0, s.1))) }
        assert_eq!(sizes(3440, 1440), [(1280, 720), (1600, 900), (1920, 1080), (2560, 1440)]);
    }
    #[test] fn moves_aside() {
        assert_eq!(fit(&r(2000, 100, 800, 600), &L, true, true), r(480, 100, 800, 600));
        assert_eq!(fit(&r(2000, 100, 800, 600), &R, false, true), r(3840, 100, 800, 600));
        assert_eq!(fit(&r(0, 0, 5120, 1392), &R, false, true), R); // full size
        assert_eq!(fit(&r(2000, 1200, 800, 600), &L, true, true), r(480, 792, 800, 600));
        assert_eq!(fit(&r(2000, 0, 1500, 600), &R, false, false), r(3620, 0, 1500, 600));
    }
}

/// Whether a real mouse is connected. False once a KVM has moved it to the other computer. Logitech's software keeps a pretend one, which doesn't count.
pub fn mouse_connected() -> bool {
    use windows::Win32::UI::Input::*;
    unsafe {
        let one = size_of::<RAWINPUTDEVICELIST>() as u32;
        let mut n = 0;
        GetRawInputDeviceList(None, &mut n, one);
        let mut v = vec![RAWINPUTDEVICELIST::default(); n as usize + 8];
        n = v.len() as u32;
        let got = GetRawInputDeviceList(Some(v.as_mut_ptr()), &mut n, one);
        if got == u32::MAX { return true } // couldn't tell, so change nothing
        v.iter().take(got as usize).filter(|d| d.dwType == RIM_TYPEMOUSE).any(|d| {
            let (mut b, mut s) = ([0u16; 512], 512u32);
            let r = GetRawInputDeviceInfoW(Some(d.hDevice), RIDI_DEVICENAME, Some(b.as_mut_ptr() as *mut c_void), &mut s);
            r == u32::MAX || !String::from_utf16_lossy(&b).to_uppercase().contains("VID_046D&PID_C23")
        })
    }
}
