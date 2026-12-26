//! What can be seen of the desktop, and whether a game is open. Only asks Windows where windows are.
use shared::{games::{self, Installed}, win};
use std::{collections::HashMap, ffi::c_void};
use windows::Win32::{Foundation::*, Graphics::Dwm::*, UI::WindowsAndMessaging::*};

pub struct Seen { pub game: bool, pub free: f32, pub over: Vec<[i32; 4]>, pub size: (i32, i32) }
/// Remembers which programs are games, so a program is only looked up once.
#[derive(Default)]
pub struct Sight { known: HashMap<u32, bool> }

impl Sight {
    pub fn look(&mut self, installed: &[Installed]) -> Seen {
        let Some(m) = win::widest() else { return Seen { game: false, free: 0.0, over: vec![], size: (0, 0) } };
        let (f, mut over, mut game, mut ids) = (m.full, vec![], false, vec![]);
        for h in win::windows() {
            if !win::visible(h) { continue }
            let id = win::pid(h);
            if !ids.contains(&id) { ids.push(id) }
            game |= *self.known.entry(id).or_insert_with(|| games::is_game_path(&win::path_of(id), installed));
            if solid(h) { if let Some(r) = win::visible_rect(h).and_then(|r| inside(&r, &f)) { over.push(r) } }
        }
        self.known.retain(|k, _| ids.contains(k)); // a number can be given to another program later
        Seen { game, free: free(&over, win::w(&f), win::h(&f)), over, size: (win::w(&f), win::h(&f)) }
    }
}

/// Hides what is behind it: not see-through, minimized, or part of the desktop.
fn solid(h: HWND) -> bool {
    let ex = unsafe { GetWindowLongPtrW(h, GWL_EXSTYLE) } as u32;
    if win::minimized(h) || ex & (WS_EX_TRANSPARENT.0 | WS_EX_LAYERED.0) != 0 && !opaque(h) { return false }
    let mut cloaked = 0u32;
    unsafe { let _ = DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut cloaked as *mut _ as *mut c_void, 4); }
    cloaked == 0 && !matches!(win::class(h).as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "Windows.UI.Core.CoreWindow" | "XamlExplorerHostIslandWindow")
}
fn opaque(h: HWND) -> bool {
    let (mut a, mut f) = (0u8, LAYERED_WINDOW_ATTRIBUTES_FLAGS(0));
    unsafe { GetLayeredWindowAttributes(h, None, Some(&mut a), Some(&mut f)).is_ok() && f == LWA_ALPHA && a == 255 }
}
fn inside(r: &RECT, f: &RECT) -> Option<[i32; 4]> {
    let (l, t, x, b) = (r.left.max(f.left), r.top.max(f.top), r.right.min(f.right), r.bottom.min(f.bottom));
    (x - l > 40 && b - t > 40).then_some([l - f.left, t - f.top, x - l, b - t])
}
/// The share of the screen nothing covers. The taskbar's strip doesn't count as desktop.
pub fn free(over: &[[i32; 4]], w: i32, h: i32) -> f32 {
    const N: i32 = 40;
    let h = h - 48;
    let open = (0..N * N).filter(|i| { let (x, y) = ((2 * (i % N) + 1) * w / (2 * N), (2 * (i / N) + 1) * h / (2 * N)); !over.iter().any(|r| x >= r[0] && x < r[0] + r[2] && y >= r[1] && y < r[1] + r[3]) }).count();
    open as f32 / (N * N) as f32
}

/// The parts of the screen windows leave open, as a few boxes that never overlap, with room around each. Empty means all of it.
pub fn parts(over: &[[i32; 4]], w: i32, h: i32) -> Vec<RECT> {
    const EDGE: i32 = 48;
    let cuts = |at: usize, end: i32| { let mut v: Vec<i32> = over.iter().flat_map(|r| [r[at], r[at] + r[at + 2]]).chain([0, end]).map(|x| x.clamp(0, end)).collect(); v.sort(); v.dedup(); v };
    let (xs, ys) = (cuts(0, w), cuts(1, h));
    let size = |r: &RECT| (r.right - r.left) as i64 * (r.bottom - r.top) as i64;
    let join = |a: &RECT, b: &RECT| RECT { left: a.left.min(b.left), top: a.top.min(b.top), right: a.right.max(b.right), bottom: a.bottom.max(b.bottom) };
    let mut out: Vec<RECT> = vec![];
    for x in xs.windows(2) {
        let open: Vec<_> = ys.windows(2).filter(|y| !over.iter().any(|r| x[0] >= r[0] && x[0] < r[0] + r[2] && y[0] >= r[1] && y[0] < r[1] + r[3])).collect();
        let (Some(a), Some(b)) = (open.first(), open.last()) else { continue };
        let g = RECT { left: (x[0] - EDGE).max(0), top: (a[0] - EDGE).max(0), right: (x[1] + EDGE).min(w), bottom: (b[1] + EDGE).min(h) };
        match out.last_mut() { Some(l) if l.right >= g.left && size(&join(l, &g)) * 100 <= (size(l) + size(&g)) * 115 => *l = join(l, &g), _ => out.push(g) }
    }
    while out.len() > 4 { let i = (0..out.len() - 1).min_by_key(|i| size(&join(&out[*i], &out[i + 1])) - size(&out[*i]) - size(&out[i + 1])).unwrap(); out[i] = join(&out[i], &out[i + 1]); out.remove(i + 1); }
    // neighbours reach into each other by their edges: give each strip to one of them
    for i in 1..out.len() { let r = out[i - 1].right; if out[i].left < r { let mid = (out[i].left + r) / 2; out[i - 1].right = mid; out[i].left = mid } }
    out.retain(|r| r.right > r.left && r.bottom > r.top);
    if out.iter().map(size).sum::<i64>() * 100 >= w as i64 * h as i64 * 95 { out.clear() }
    out
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn sees_what_is_free() {
        assert_eq!(free(&[], 5120, 1440), 1.0);
        assert_eq!(free(&[[0, 0, 5120, 1440]], 5120, 1440), 0.0);
        assert_eq!(free(&[[0, 0, 5120, 1392]], 5120, 1440), 0.0); // maximized, taskbar showing
        assert_eq!(free(&[[0, 0, 2560, 1440], [1000, 0, 1560, 1440]], 5120, 1440), 0.5); // overlap counts once
    }
    #[test] fn finds_the_open_parts() {
        assert!(parts(&[], 5120, 1440).is_empty());
        assert_eq!(parts(&[[1280, 0, 3840, 1440]], 5120, 1440), [RECT { left: 0, top: 0, right: 1328, bottom: 1440 }]);
        let two = parts(&[[1280, 0, 2560, 1440]], 5120, 1440); assert_eq!(two.len(), 2); assert!(two[0].right <= two[1].left);
        let many = parts(&[[100, 0, 700, 1400], [900, 200, 900, 900], [1900, 0, 900, 1440], [2850, 100, 700, 700], [3600, 0, 1400, 1440]], 5120, 1440);
        assert!(!many.is_empty() && many.len() <= 4 && many.windows(2).all(|p| p[0].right <= p[1].left));
    }
    #[test] fn stays_on_the_screen() {
        let f = RECT { left: 0, top: 0, right: 5120, bottom: 1440 };
        assert_eq!(inside(&RECT { left: -10, top: -10, right: 200, bottom: 100 }, &f), Some([0, 0, 200, 100]));
        assert_eq!(inside(&RECT { left: -900, top: 0, right: 10, bottom: 500 }, &f), None);
    }
}
