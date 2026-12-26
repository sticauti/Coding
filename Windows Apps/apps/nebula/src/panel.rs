//! The settings window: small, drawn with Direct2D, on its own thread, and gone completely when closed.
use crate::{gpu, scene::{Scene, Tune}, INFO};
use serde_json::json;
use shared::{log, tray, win};
use std::sync::Mutex;
use windows::core::{w, Interface, Result, HSTRING, PCWSTR};
use windows::Win32::{Foundation::*, Graphics::{Direct2D::{Common::*, *}, DirectWrite::*, Dwm::*, Dxgi::Common::*, Gdi::*}, System::LibraryLoader::*, UI::{Controls::*, HiDpi::*, Input::KeyboardAndMouse::*, WindowsAndMessaging::*}};
use windows_numerics::Vector2;

pub struct Row { pub key: &'static str, pub title: &'static str, pub choices: &'static [&'static str] }
pub const ROWS: [Row; 10] = [
    Row { key: "on", title: "Show the nebula", choices: &["Off", "On"] },
    Row { key: "stars", title: "Stars", choices: &["10k", "25k", "50k"] },
    Row { key: "bh", title: "Black holes at start", choices: &["0", "1", "2", "3", "4", "5"] },
    Row { key: "neb", title: "Nebula brightness", choices: &["1", "2", "3", "4", "5"] },
    Row { key: "tw", title: "Twinkle", choices: &["Off", "Low", "High"] },
    Row { key: "ev", title: "Comets and flares", choices: &["Off", "Rare", "Normal", "Often"] },
    Row { key: "ts", title: "Time speed", choices: &["Slow", "Normal", "Fast", "Very fast"] },
    Row { key: "fps", title: "Frames per second", choices: &["30", "60"] },
    Row { key: "rest", title: "Rest behind windows", choices: &["Off", "On"] },
    Row { key: "boot", title: "Start with Windows", choices: &["Off", "On"] },
];
/// What is chosen now, by row. The deciding thread keeps it up to date.
pub static CHOSEN: Mutex<[usize; 10]> = Mutex::new([0; 10]);

const W: f32 = 520.0;
const TOP: f32 = 132.0;
const TALL: f32 = 44.0;
const H: f32 = TOP + 16.0 + TALL * 10.0 + 60.0;
const SEG: (f32, f32) = (212.0, 280.0);
const LOOK: u32 = WM_APP + 7;

struct Panel { to: ID2D1RenderTarget, window: Option<ID2D1HwndRenderTarget>, sky: ID2D1Bitmap, big: IDWriteTextFormat, text: IDWriteTextFormat, small: IDWriteTextFormat, pick: IDWriteTextFormat, hover: Option<(usize, usize)>, focus: Option<usize>, slide: [f32; 10], tracking: bool, moves: bool, unseen: bool }
thread_local! { static P: std::cell::RefCell<Option<Panel>> = const { std::cell::RefCell::new(None) }; }

fn rgb(c: u32, a: f32) -> D2D1_COLOR_F { D2D1_COLOR_F { r: (c >> 16 & 255) as f32 / 255.0, g: (c >> 8 & 255) as f32 / 255.0, b: (c & 255) as f32 / 255.0, a } }
fn boxy(l: f32, t: f32, w: f32, h: f32) -> D2D_RECT_F { D2D_RECT_F { left: l, top: t, right: l + w, bottom: t + h } }
fn round(r: D2D_RECT_F, q: f32) -> D2D1_ROUNDED_RECT { D2D1_ROUNDED_RECT { rect: r, radiusX: q, radiusY: q } }
fn chosen() -> [usize; 10] { CHOSEN.lock().map(|c| *c).unwrap_or_default() }
pub fn find() -> HWND { unsafe { FindWindowW(w!("NebulaSettings"), None).unwrap_or(win::NONE) } }
/// Tells an open window to look again.
pub fn changed() { let h = find(); if !h.is_invalid() { unsafe { let _ = PostMessageW(Some(h), LOOK, WPARAM(0), LPARAM(0)); } } }
fn choose(row: usize, i: usize) {
    if chosen()[row] == i { return }
    let core = unsafe { FindWindowW(&HSTRING::from(INFO.core), None).unwrap_or(win::NONE) };
    if !core.is_invalid() { tray::send(core, &json!({ "do": "set", "v": [ROWS[row].key, i] })); }
}

/// A piece of this very nebula, for the top of the window.
fn banner() -> std::result::Result<(Vec<u8>, usize, usize), Box<dyn std::error::Error>> {
    let mut s = Scene::new(1600, 420, Tune { bh: 1, ..Tune::default() }, 2026);
    let mut g = gpu::Gpu::new(None, &s, None)?;
    s.wake(&mut g); s.prepare(&mut g); g.draw(&mut s, &[]);
    Ok((g.picture()?, 1600, 420))
}

impl Panel {
    fn new(h: HWND) -> Result<Panel> {
        unsafe {
            let f: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            let (dpi, mut r) = (GetDpiForWindow(h) as f32, RECT::default()); GetClientRect(h, &mut r)?;
            let to = f.CreateHwndRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES { dpiX: dpi, dpiY: dpi, ..Default::default() }, &D2D1_HWND_RENDER_TARGET_PROPERTIES { hwnd: h, pixelSize: D2D_SIZE_U { width: r.right as u32, height: r.bottom as u32 }, presentOptions: D2D1_PRESENT_OPTIONS_NONE })?;
            let mut p = Panel::over(to.cast()?)?; p.window = Some(to); Ok(p)
        }
    }
    fn over(to: ID2D1RenderTarget) -> Result<Panel> {
        unsafe {
            let (pic, w, t) = banner().unwrap_or_else(|_| (vec![0; 4], 1, 1));
            let sky = to.CreateBitmap(D2D_SIZE_U { width: w as u32, height: t as u32 }, Some(pic.as_ptr() as _), w as u32 * 4, &D2D1_BITMAP_PROPERTIES { pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_IGNORE }, dpiX: 96.0, dpiY: 96.0 })?;
            let d: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let font = |name: PCWSTR, weight, size, middle: bool| -> Result<IDWriteTextFormat> { let t = d.CreateTextFormat(name, None, weight, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, w!("en-us"))?; t.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER)?; if middle { t.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER)? } Ok(t) };
            let (display, text) = (w!("Segoe UI Variable Display"), w!("Segoe UI Variable Text"));
            let mut moves = windows::core::BOOL(1);
            let _ = SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, Some(&mut moves as *mut _ as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
            Ok(Panel { to, window: None, sky, big: font(display, DWRITE_FONT_WEIGHT_SEMI_BOLD, 30.0, false)?, text: font(text, DWRITE_FONT_WEIGHT_NORMAL, 14.0, false)?, small: font(text, DWRITE_FONT_WEIGHT_NORMAL, 12.0, false)?, pick: font(text, DWRITE_FONT_WEIGHT_NORMAL, 13.0, true)?, hover: None, focus: None, slide: chosen().map(|c| c as f32), tracking: false, moves: moves.as_bool(), unseen: false })
        }
    }
    /// Draws it. True while something is still sliding into place.
    fn draw(&mut self) -> Result<bool> {
        unsafe {
            let (t, now) = (self.to.clone(), chosen());
            let ink = |c: u32, a: f32| t.CreateSolidColorBrush(&rgb(c, a), None);
            let write = |s: &str, f: &IDWriteTextFormat, r: D2D_RECT_F, a: f32| -> Result<()> { let c: Vec<u16> = s.encode_utf16().collect(); t.DrawText(&c, f, &r, &ink(0xffffff, a)?, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL); Ok(()) };
            t.BeginDraw(); t.Clear(Some(&rgb(0x0d0d11, 1.0)));
            t.DrawBitmap(&self.sky, Some(&boxy(0.0, 0.0, W, TOP)), 1.0, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None);
            let stops = t.CreateGradientStopCollection(&[D2D1_GRADIENT_STOP { position: 0.0, color: rgb(0x0d0d11, 0.0) }, D2D1_GRADIENT_STOP { position: 1.0, color: rgb(0x0d0d11, 1.0) }], D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP)?;
            t.FillRectangle(&boxy(0.0, 0.0, W, TOP + 1.0), &t.CreateLinearGradientBrush(&D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES { startPoint: Vector2 { X: 0.0, Y: 30.0 }, endPoint: Vector2 { X: 0.0, Y: TOP } }, None, &stops)?);
            write("Nebula", &self.big, boxy(28.0, TOP - 52.0, 300.0, 42.0), 1.0)?;
            let mut busy = false;
            for (i, row) in ROWS.iter().enumerate() {
                let y = TOP + 16.0 + TALL * i as f32; let off = i > 0 && i < 9 && now[0] == 0; let dim = if off { 0.45 } else { 1.0 };
                write(row.title, &self.text, boxy(28.0, y, SEG.0 - 36.0, TALL), 0.86 * dim)?;
                let n = row.choices.len(); let w = if n == 2 { 140.0 } else { SEG.1 }; let (x, each) = (SEG.0 + SEG.1 - w, w / n as f32);
                let field = round(boxy(x, y + 6.0, w, 32.0), 9.0);
                t.FillRoundedRectangle(&field, &ink(0xffffff, 0.07)?);
                let gap = now[i] as f32 - self.slide[i];
                if gap.abs() < 0.01 || !self.moves { self.slide[i] = now[i] as f32 } else { self.slide[i] += gap * 0.32; busy = true }
                t.FillRoundedRectangle(&round(boxy(x + each * self.slide[i] + 3.0, y + 9.0, each - 6.0, 26.0), 6.5), &ink(0x4b78e8, dim)?);
                for (k, c) in row.choices.iter().enumerate() { let a = if k == now[i] { 1.0 } else if self.hover == Some((i, k)) { 0.95 } else { 0.62 }; write(c, &self.pick, boxy(x + each * k as f32, y + 5.0, each, 32.0), a * if off { 0.6 } else { 1.0 })?; }
                if self.focus == Some(i) { t.DrawRoundedRectangle(&round(boxy(x - 2.5, y + 3.5, w + 5.0, 37.0), 11.0), &ink(0xffffff, 0.9)?, 1.5, None) }
            }
            write("Drag the empty desktop to pull stars.\nDouble-click for a black hole, Ctrl+click for a galaxy.", &self.small, boxy(28.0, H - 52.0, W - 56.0, 36.0), 0.6)?;
            t.EndDraw(None, None)?;
            // With the screen off, Windows throws the drawing away, so try again until it is on.
            self.unseen = self.window.as_ref().is_some_and(|w| w.CheckWindowState() == D2D1_WINDOW_STATE_OCCLUDED); Ok(busy || self.unseen)
        }
    }
    fn hit(&self, x: f32, y: f32) -> Option<(usize, usize)> {
        let i = (y - TOP - 16.0) / TALL; if i < 0.0 || i >= 10.0 { return None } let i = i as usize;
        let n = ROWS[i].choices.len(); let w = if n == 2 { 140.0 } else { SEG.1 }; let k = (x - (SEG.0 + SEG.1 - w)) / (w / n as f32);
        (k >= 0.0 && k < n as f32).then_some((i, k as usize))
    }
}
fn with<R>(f: impl FnOnce(&mut Panel) -> R) -> Option<R> { P.with(|p| p.try_borrow_mut().ok().and_then(|mut p| p.as_mut().map(f))) }
fn redraw(h: HWND) { unsafe { let _ = InvalidateRect(Some(h), None, false); } }

unsafe extern "system" fn proc(h: HWND, m: u32, wp: WPARAM, l: LPARAM) -> LRESULT {
    unsafe {
        let at = || { let s = GetDpiForWindow(h) as f32 / 96.0; ((l.0 & 0xffff) as i16 as f32 / s, (l.0 >> 16 & 0xffff) as i16 as f32 / s) };
        match m {
            WM_PAINT => {
                let mut p = PAINTSTRUCT::default(); BeginPaint(h, &mut p);
                if with(|p| p.draw().unwrap_or_else(|e| { log(&format!("The settings couldn't be drawn: {e}")); false })) == Some(true) { let wait = if with(|p| p.unseen) == Some(true) { 500 } else { 15 }; SetTimer(Some(h), 1, wait, None); }
                let _ = EndPaint(h, &p);
            }
            WM_TIMER => { let _ = KillTimer(Some(h), 1); redraw(h) }
            WM_ERASEBKGND => return LRESULT(1),
            LOOK => redraw(h),
            WM_MOUSEMOVE => { let (x, y) = at(); with(|p| { if !p.tracking { p.tracking = true; let mut t = TRACKMOUSEEVENT { cbSize: size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: h, dwHoverTime: 0 }; let _ = TrackMouseEvent(&mut t); } let n = p.hit(x, y); if n != p.hover { p.hover = n; redraw(h) } }); }
            WM_MOUSELEAVE => { with(|p| { p.hover = None; p.tracking = false }); redraw(h) }
            WM_LBUTTONDOWN => { let (x, y) = at(); if let Some((r, i)) = with(|p| { p.focus = None; p.hit(x, y) }).flatten() { choose(r, i) } redraw(h) }
            WM_KEYDOWN => {
                let key = VIRTUAL_KEY(wp.0 as u16); let shift = GetKeyState(VK_SHIFT.0 as i32) < 0;
                if key == VK_ESCAPE { let _ = DestroyWindow(h); return LRESULT(0) }
                let step: i32 = match key { VK_LEFT => -1, VK_RIGHT => 1, _ => 0 };
                let row = with(|p| { let f = p.focus; match key { VK_TAB if shift => p.focus = Some(f.map_or(9, |f| (f + 9) % 10)), VK_UP => p.focus = Some(f.map_or(9, |f| (f + 9) % 10)), VK_TAB | VK_DOWN => p.focus = Some(f.map_or(0, |f| (f + 1) % 10)), _ => {} } p.focus }).flatten();
                if let (Some(r), true) = (row, step != 0) { choose(r, (chosen()[r] as i32 + step).clamp(0, ROWS[r].choices.len() as i32 - 1) as usize) }
                redraw(h)
            }
            WM_DPICHANGED => { let r = &*(l.0 as *const RECT); let _ = SetWindowPos(h, None, r.left, r.top, win::w(r), win::h(r), SWP_NOZORDER | SWP_NOACTIVATE); let p = Panel::new(h).ok(); P.with(|q| *q.borrow_mut() = p); redraw(h) }
            WM_DESTROY => PostQuitMessage(0),
            _ => return DefWindowProcW(h, m, wp, l),
        }
        LRESULT(0)
    }
}

/// Opens the window, or brings the open one to the front.
pub fn open() {
    let h = find();
    if !h.is_invalid() { unsafe { let _ = ShowWindow(h, SW_RESTORE); let _ = SetForegroundWindow(h); } return }
    std::thread::spawn(|| { if let Err(e) = show() { log(&format!("The settings didn't open: {e}")) } P.with(|p| *p.borrow_mut() = None) });
}
fn show() -> Result<()> {
    unsafe {
        let inst = GetModuleHandleW(None)?;
        let big = LoadImageW(Some(inst.into()), PCWSTR(1 as *const u16), IMAGE_ICON, 0, 0, LR_DEFAULTSIZE | LR_SHARED).map(|i| HICON(i.0)).unwrap_or_default();
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(proc), hInstance: inst.into(), lpszClassName: w!("NebulaSettings"), hCursor: LoadCursorW(None, IDC_ARROW)?, hIcon: big, ..Default::default() });
        let mut p = POINT::default(); let _ = GetCursorPos(&mut p);
        let m = MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST); let mut i = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..Default::default() }; let _ = GetMonitorInfoW(m, &mut i);
        let (mut dx, mut dy) = (96, 96); let _ = GetDpiForMonitor(m, MDT_EFFECTIVE_DPI, &mut dx, &mut dy);
        let (style, s) = (WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX, dx as f32 / 96.0);
        let mut r = RECT { left: 0, top: 0, right: (W * s) as i32, bottom: (H * s) as i32 }; AdjustWindowRectExForDpi(&mut r, style, false, WINDOW_EX_STYLE(0), dx)?;
        let (w, t, a) = (win::w(&r), win::h(&r), i.rcWork);
        let h = CreateWindowExW(WINDOW_EX_STYLE(0), w!("NebulaSettings"), w!("Nebula"), style, (a.left + a.right - w) / 2, (a.top + a.bottom - t) / 2, w, t, None, None, Some(inst.into()), None)?;
        let (dark, bar) = (1u32, 0x00110d0du32); // the title bar matches the window
        let _ = DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark as *const _ as _, 4); let _ = DwmSetWindowAttribute(h, DWMWA_CAPTION_COLOR, &bar as *const _ as _, 4);
        let p = Panel::new(h)?; P.with(|q| *q.borrow_mut() = Some(p));
        let _ = ShowWindow(h, SW_SHOW); let _ = SetForegroundWindow(h);
        let mut m = MSG::default();
        while GetMessageW(&mut m, None, 0, 0).as_bool() { DispatchMessageW(&m); }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    /// Draws the window into a picture at 200%, to look at without a screen.
    #[test] fn draws() {
        unsafe {
            let f: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None).unwrap();
            let to = f.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES { pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_IGNORE }, dpiX: 192.0, dpiY: 192.0, ..Default::default() }).unwrap();
            let (w, h) = (W as i32 * 2, H as i32 * 2);
            let dc = CreateCompatibleDC(None); let i = BITMAPINFO { bmiHeader: BITMAPINFOHEADER { biSize: 40, biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, ..Default::default() }, ..Default::default() };
            let mut bits = std::ptr::null_mut(); let b = CreateDIBSection(Some(dc), &i, DIB_RGB_COLORS, &mut bits, None, 0).unwrap(); SelectObject(dc, b.into());
            to.BindDC(dc, &RECT { left: 0, top: 0, right: w, bottom: h }).unwrap();
            *CHOSEN.lock().unwrap() = [1, 0, 3, 4, 2, 2, 0, 1, 1, 1];
            let mut p = Panel::over(to.cast().unwrap()).unwrap(); p.focus = Some(6); p.hover = Some((5, 1));
            assert_eq!(p.hit(SEG.0 + SEG.1 - 5.0, TOP + 16.0 + 22.0), Some((0, 1))); assert_eq!(p.hit(20.0, 300.0), None); assert_eq!(p.hit(SEG.0 + 5.0, TOP + 16.0 + TALL * 2.5), Some((2, 0)));
            while p.draw().unwrap() {}
            crate::gpu::tests::bmp("nebula-panel.bmp", w as usize, h as usize, std::slice::from_raw_parts(bits as *const u8, (w * h * 4) as usize));
        }
    }
}
