//! The picture's window behind the desktop icons, on a thread of its own. Exists only while the desktop can be seen.
use crate::{gpu::Gpu, scene::{Scene, Tune}, INFO};
use shared::{log, win};
use std::{sync::{atomic::{AtomicIsize, Ordering}, Arc, Mutex}, thread::JoinHandle, time::Instant};
use windows::core::{w, HSTRING, PCWSTR};
use windows::Win32::{Foundation::*, Graphics::{Dwm::*, Gdi::*}, System::{Com::*, LibraryLoader::*, Threading::*, Variant::*}, UI::{Accessibility::*, Input::KeyboardAndMouse::*, WindowsAndMessaging::*}};

/// What the picture should do, as the deciding thread sees it.
#[derive(Clone, PartialEq)]
pub struct Order { pub show: bool, pub parts: Vec<RECT>, pub tune: Tune, pub quit: bool }
pub struct Sky { thread: Option<JoinHandle<Option<Scene>>>, order: Arc<Mutex<Order>>, wake: usize, at: Arc<AtomicIsize> }

impl Sky {
    pub fn open(scene: Scene, order: Order, note: bool) -> Option<Sky> {
        let e = unsafe { CreateEventW(None, false, false, None) }.ok()?;
        let (wake, order) = (e.0 as usize, Arc::new(Mutex::new(order)));
        let (o, at) = (order.clone(), Arc::new(AtomicIsize::new(0))); let a = at.clone();
        let thread = std::thread::Builder::new().name("sky".into()).spawn(move || run(scene, o, HANDLE(wake as *mut _), note, a)).ok()?;
        Some(Sky { thread: Some(thread), order, wake, at })
    }
    pub fn tell(&self, f: impl FnOnce(&mut Order)) {
        let Ok(mut o) = self.order.lock() else { return };
        let was = o.clone(); f(&mut o);
        if *o != was { drop(o); unsafe { let _ = SetEvent(HANDLE(self.wake as *mut _)); } }
    }
    /// Also true when its window is gone: Explorer takes it along when it restarts, without a word to this app.
    pub fn ended(&self) -> bool { let h = self.at.load(Ordering::Relaxed); self.thread.as_ref().is_none_or(|t| t.is_finished()) || h != 0 && !win::alive(HWND(h as *mut _)) }
    /// Ends it and takes the scene back. The card's memory is free when this returns.
    pub fn close(mut self) -> Option<Scene> {
        self.tell(|o| o.quit = true);
        let t = self.thread.take()?;
        for _ in 0..300 { if t.is_finished() { return t.join().ok().flatten() } std::thread::sleep(std::time::Duration::from_millis(10)) }
        log("The picture is slow to close"); std::mem::forget(self); None
    }
}
impl Drop for Sky { fn drop(&mut self) { unsafe { let _ = CloseHandle(HANDLE(self.wake as *mut _)); } } }

fn child(p: HWND, class: PCWSTR) -> HWND { unsafe { FindWindowExW(Some(p), None, class, None).unwrap_or(win::NONE) } }
/// Where the picture goes: its parent, and the icons it must stay behind when they share that parent.
fn place() -> Option<(HWND, HWND)> {
    unsafe {
        let desk = FindWindowW(w!("Progman"), None).ok()?;
        // The usual request for a layer behind the icons. Harmless to repeat.
        for l in [0, 1] { SendMessageTimeoutW(desk, 0x052C, WPARAM(0xD), LPARAM(l), SMTO_NORMAL, 1000, None); }
        let icons = child(desk, w!("SHELLDLL_DefView"));
        if !icons.is_invalid() { return Some((desk, icons)) } // Windows 11 24H2 and later
        // Older: the icons moved to a WorkerW, and the one after it is the layer behind them.
        let holder = win::windows().into_iter().find(|h| win::class(*h) == "WorkerW" && !child(*h, w!("SHELLDLL_DefView")).is_invalid())?;
        Some((FindWindowExW(None, Some(holder), w!("WorkerW"), None).ok()?, win::NONE))
    }
}
unsafe extern "system" fn proc(h: HWND, m: u32, wp: WPARAM, l: LPARAM) -> LRESULT {
    match m {
        WM_NCHITTEST => LRESULT(HTTRANSPARENT as isize),
        WM_ERASEBKGND => LRESULT(1),
        WM_DESTROY => { unsafe { PostQuitMessage(0) } LRESULT(0) }
        _ => unsafe { DefWindowProcW(h, m, wp, l) },
    }
}
fn window(size: (i32, i32)) -> Result<(HWND, RECT), Box<dyn std::error::Error>> {
    unsafe {
        let inst = GetModuleHandleW(None)?;
        let (parent, icons) = place().ok_or("the desktop wasn't found")?;
        let class = HSTRING::from(INFO.view);
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(proc), hInstance: inst.into(), lpszClassName: PCWSTR(class.as_ptr()), hbrBackground: HBRUSH(GetStockObject(BLACK_BRUSH).0), ..Default::default() });
        let f = win::widest().ok_or("no screen")?.full;
        let mut at = [POINT { x: f.left, y: f.top }];
        MapWindowPoints(None, Some(parent), &mut at);
        // The newer desktop is drawn in layers, so the picture has to be one too.
        let h = CreateWindowExW(WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT, &class, w!("Nebula"), WS_CHILD | WS_CLIPSIBLINGS, at[0].x, at[0].y, size.0, size.1, Some(parent), None, Some(inst.into()), None)?;
        SetLayeredWindowAttributes(h, COLORREF(0), 255, LWA_ALPHA)?;
        SetWindowPos(h, Some(if icons.is_invalid() { HWND_TOP } else { icons }), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)?;
        Ok((h, f))
    }
}

/// The monitor's exact refresh rate.
fn refresh() -> f64 {
    let mut t = DWM_TIMING_INFO { cbSize: size_of::<DWM_TIMING_INFO>() as u32, ..Default::default() };
    unsafe { let _ = DwmGetCompositionTimingInfo(HWND::default(), &mut t); }
    let r = t.rateRefresh; if r.uiDenominator > 0 && r.uiNumerator > 0 { r.uiNumerator as f64 / r.uiDenominator as f64 } else { 60.0 }
}

/// The mouse on the empty desktop. Looks only while the desktop itself is in front, and only at the pointer and the left button
/// (and, at the moment of a click there, whether Ctrl is down).
struct Hand { held: bool, screen: RECT, born: Instant }
impl Hand {
    fn look(&mut self, s: &mut Scene) {
        unsafe {
            let mut p = POINT::default();
            let desk = matches!(win::class(GetForegroundWindow()).as_str(), "Progman" | "WorkerW") && GetCursorPos(&mut p).is_ok();
            let b = if desk { GetAsyncKeyState(VK_LBUTTON.0 as i32) } else { 0 };
            let (down, tapped) = (b < 0, b & 1 != 0);
            let (x, y) = ((p.x - self.screen.left) as f32, (p.y - self.screen.top) as f32);
            if self.held { if down { s.pull(x, y) } else { self.held = false; s.up() } return }
            if (down || tapped) && on_nothing(p) {
                s.down(x, y, self.born.elapsed().as_secs_f64(), GetAsyncKeyState(VK_CONTROL.0 as i32) < 0);
                if down { self.held = s.grabbed } else { s.up() }
            }
        }
    }
}
/// On the desktop, and not on an icon.
fn on_nothing(p: POINT) -> bool {
    unsafe {
        if win::class(WindowFromPoint(p)) != "SysListView32" { return false }
        let (mut a, mut v) = (None, VARIANT::default());
        if AccessibleObjectFromPoint(p, &mut a, &mut v).is_err() { return false }
        a.and_then(|a| a.get_accRole(&v).ok()).and_then(|r| i32::try_from(&r).ok()) == Some(ROLE_SYSTEM_LIST as i32)
    }
}

fn run(mut scene: Scene, order: Arc<Mutex<Order>>, wake: HANDLE, note: bool, at: Arc<AtomicIsize>) -> Option<Scene> {
    unsafe { let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED); let _ = SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL); }
    let (h, screen) = match window((scene.w as i32, scene.h as i32)) { Ok(w) => w, Err(e) => { log(&format!("The picture didn't open: {e}")); return Some(scene) } };
    at.store(h.0 as isize, Ordering::Relaxed);
    match Gpu::new(Some(h), &scene, None) {
        Ok(mut g) => {
            if let Err(e) = frames(&mut scene, &mut g, h, screen, &order, wake, note) { log(&format!("The picture stopped: {e}")); scene.stars.clear(); return None } // a lost card: start from the last saved scene
            scene.rest(&mut g);
        }
        Err(e) => log(&format!("The graphics card said no: {e}")),
    }
    unsafe { if win::alive(h) { let _ = DestroyWindow(h); } CoUninitialize(); }
    Some(scene)
}

fn frames(s: &mut Scene, g: &mut Gpu, h: HWND, screen: RECT, order: &Mutex<Order>, wake: HANDLE, note: bool) -> windows::core::Result<()> {
    let now = || order.lock().map(|o| o.clone()).unwrap_or(Order { show: false, parts: vec![], tune: Tune::default(), quit: true });
    s.wake(g);
    let (mut o, mut ease, mut free, mut frame, mut whole) = (now(), 0.0f64, 0u32, 0u32, 3u32);
    let (hz, timer) = (refresh(), unsafe { CreateWaitableTimerExW(None, None, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS.0)? });
    let mut hand = Hand { held: false, screen, born: Instant::now() };
    let (mut last, mut due, mut shown) = (Instant::now(), Instant::now(), false);
    if o.tune.fps == 0 { arm(timer, due) }
    let mut gaps = Gaps::default();
    loop {
        // 60 a second: each picture stays for a whole number of the monitor's refreshes, counted by Windows, so the spacing is always even.
        let sixty = o.tune.fps == 1;
        let every = ((hz / 60.0).round() as u32).clamp(1, 4);
        let each = if sixty { every as f64 / hz } else { 1.0 / 30.0 };
        // An untouched sky is drawn two pictures at a time: half as many wake-ups for the processor and the card.
        let n = if sixty && !s.live() && ease >= 1.0 { 2 } else { 1 };
        let next = if sixty { g.wait } else { timer };
        let handles = [wake, next];
        let got = unsafe { MsgWaitForMultipleObjectsEx(Some(if o.show { &handles } else { &handles[..1] }), INFINITE, QS_ALLINPUT, MWMO_INPUTAVAILABLE) };
        let mut m = MSG::default();
        while unsafe { PeekMessageW(&mut m, None, 0, 0, PM_REMOVE).as_bool() } { if m.message == WM_QUIT { return Ok(()) } unsafe { DispatchMessageW(&m); } }
        if got == WAIT_FAILED { return Err(windows::core::Error::from_thread()) }
        if got == WAIT_OBJECT_0 {
            let was = std::mem::replace(&mut o, now());
            if o.quit { return Ok(()) }
            if o.tune != was.tune { s.retune(o.tune); whole = 3 }
            if o.parts != was.parts { whole = 3 }
            if o.show && !was.show { ease = 0.0; whole = 3; last = Instant::now(); gaps.beat = None }
            if !o.show && hand.held { hand.held = false; s.up() }
            if o.tune.fps == 0 && o.show { due = Instant::now(); arm(timer, due) }
            continue;
        }
        if got.0 != WAIT_OBJECT_0.0 + 1 { continue }
        if note && sixty { gaps.beat(each) }
        if sixty { free += 1; if free < n { continue } free = 0 } else { due = (due + std::time::Duration::from_nanos(33_333_333)).max(Instant::now()); arm(timer, due) }
        hand.look(s);
        let real = last.elapsed().as_secs_f64(); last = Instant::now();
        let plan = each * n as f64;
        // Nothing is holding pictures back, so the screen isn't being drawn: don't run away.
        if sixty && real < plan * 0.3 { gaps.fast += 1; if gaps.fast > 30 { std::thread::sleep(std::time::Duration::from_secs_f64(plan)) } } else { gaps.fast = 0 }
        // Movement follows the time each picture is on the screen. After a late one, the sky has moved on by what was missed, up to a tenth of a second.
        let sec = if real > plan * 1.5 && shown { real.min(0.1).max(plan) / n as f64 } else { each };
        for _ in 0..n {
            ease = (ease + sec / 1.2).min(1.0);
            let flow = ease * ease * (3.0 - 2.0 * ease);
            s.go(g, sec, if s.grabbed { flow.max(0.6) } else { flow });
            s.prepare(g);
            // Parts behind windows are refreshed once a second, in each of the three buffers.
            let all = whole > 0 || o.parts.is_empty() || frame % 60 < 3;
            whole = whole.saturating_sub(1); frame = frame.wrapping_add(1);
            let parts = if all { &[][..] } else { &o.parts[..] };
            g.draw(s, parts); g.show(if sixty { every } else { 1 }, parts)?;
            if !shown { shown = true; unsafe { let _ = ShowWindow(h, SW_SHOWNOACTIVATE); } }
        }
    }
}
fn arm(t: HANDLE, at: Instant) { let d = -((at.saturating_duration_since(Instant::now()).as_nanos() / 100).max(1) as i64); unsafe { let _ = SetWaitableTimer(t, &d, 0, None, None, false); } }

/// Even spacing, measured in tests, and a guard for a screen that isn't being drawn.
#[derive(Default)]
struct Gaps { fast: u32, beats: Vec<f32>, beat: Option<Instant> }
impl Gaps {
    /// The time between two moments Windows took a picture to show it.
    fn beat(&mut self, each: f64) {
        let now = Instant::now(); if let Some(b) = self.beat.replace(now) { self.beats.push((now - b).as_secs_f32() * 1000.0) }
        if self.beats.len() < 600 { return }
        let mut v = std::mem::take(&mut self.beats); v.sort_by(f32::total_cmp); let e = each as f32 * 1000.0;
        log(&format!("beats: {} pictures, typical {:.2} ms, 1% below {:.2}, 99% below {:.2}, longest {:.2}, late by a refresh or more {}", v.len(), v[300], v[6], v[594], v[599], v.iter().filter(|x| **x > e + 3.0).count()));
    }
}

#[cfg(test)]
mod tests {
    /// Needs the desktop showing, with an icon in the top left corner. Run by test/nebula.ps1.
    #[test] #[ignore] fn tells_icons_from_empty_desktop() {
        unsafe { let _ = super::CoInitializeEx(None, super::COINIT_APARTMENTTHREADED); }
        let at = |x, y| super::on_nothing(super::POINT { x, y });
        println!("icon {} empty {} taskbar {}", at(38, 32), at(2500, 700), at(2500, 1420));
        assert!(!at(38, 32) && at(2500, 700) && !at(2500, 1420));
    }
}
