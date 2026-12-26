//! The two windows that show the Mac. Each is this program again, so nothing else has to be installed.
use crate::known::Known;
use shared::{log, win::{self, Monitor, NONE}};
use std::{path::{Path, PathBuf}, process::{Child, Command}, sync::mpsc::{channel, Receiver, TryRecvError}, time::{Duration, Instant}};
use windows::Win32::{Foundation::HWND, UI::WindowsAndMessaging::*};

/// The narrowest a Mac window can usefully be.
pub const LEAST: i32 = 500;
const NAMES: [&str; 2] = ["Left", "Right"];

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum State { Off, Connecting, On, Unreachable, Unpaired, Locked, Problem(&'static str) }

pub struct Mac {
    folder: PathBuf, pub state: State, side: [HWND; 2], started: [Option<Child>; 2],
    enabled: bool, asked: bool, pub want: [bool; 2], pub reverse: bool, placed: i32, launched: Option<Instant>, not_before: Instant, probe: Option<Receiver<bool>>,
}

impl Mac {
    pub fn new(folder: &Path) -> Self {
        Self { folder: folder.into(), state: State::Off, side: [NONE; 2], started: [None, None], enabled: false, asked: false, want: [true; 2], reverse: false, placed: 0, launched: None, not_before: Instant::now(), probe: None }
    }
    pub fn open(&mut self) { (self.enabled, self.asked, self.launched, self.probe, self.state) = (true, true, None, None, State::Connecting) }
    pub fn close(&mut self) {
        for i in 0..2 { self.close_side(i) }
        (self.enabled, self.placed, self.state) = (false, 0, State::Off);
        self.not_before = Instant::now() + Duration::from_secs(2); // time for the old windows to go
    }
    fn close_side(&mut self, i: usize) {
            let h = if win::alive(self.side[i]) { self.side[i] } else { find(i) };
            self.side[i] = NONE;
            let told = !h.is_invalid();
            if told { win::close(h) }
            // One that hasn't shown its window yet has to go as well.
            if let Some(mut c) = self.started[i].take() {
                if matches!(c.try_wait(), Ok(None)) {
                    let mut any = told;
                    for h in win::windows() { if win::pid(h) == c.id() && win::visible(h) && win::class(h) == crate::side::class() { win::close(h); any = true } }
                    if !any { let _ = c.kill(); }
                }
            }
    }
    /// Which sides show the Mac. Only the side that changed is opened or closed.
    pub fn choose(&mut self, want: [bool; 2]) {
        for i in 0..2 {
            if self.want[i] && !want[i] { self.close_side(i); self.not_before = Instant::now() + Duration::from_millis(1500) } // time for it to go
        }
        if self.enabled && want != self.want { (self.asked, self.launched, self.probe, self.state) = (true, None, None, State::Connecting) }
        self.want = want;
    }
    pub fn place_again(&mut self) { self.placed = 0 }

    /// Returns true when you closed a Mac window yourself.
    pub fn tick(&mut self, m: &Monitor, game_width: i32, playing: bool) -> bool {
        let (now, width) = (Instant::now(), (win::w(&m.full) - game_width) / 2);
        if !self.enabled || width < LEAST || now < self.not_before { return false }
        if self.side.iter().any(|h| !h.is_invalid() && !win::alive(*h)) { self.close(); return true }
        for i in 0..2 {
            if self.want[i] && self.side[i].is_invalid() {
                self.side[i] = find(i);
                if !self.side[i].is_invalid() { place(self.side[i], i, m, width) }
            }
        }
        if (0..2).all(|i| !self.want[i] || !self.side[i].is_invalid()) {
            // Placed once. The Mac resizes its screen to match these windows, so they aren't touched again without a reason.
            if (self.state == State::On || self.placed != 0) && self.placed != width { for i in (0..2).filter(|i| self.want[*i]) { place(self.side[i], i, m, width) } }
            (self.placed, self.state, self.asked) = (width, State::On, false);
            return false;
        }
        if let Some(t) = self.launched {
            if self.started.iter_mut().flatten().any(|c| matches!(c.try_wait(), Ok(Some(s)) if s.code() == Some(crate::side::NO_KEY))) { (self.launched, self.asked, self.state) = (None, false, State::Locked); return false }
            if now - t > Duration::from_secs(20) { // it never appeared, so start over in a while
                for i in 0..2 { if !win::alive(self.side[i]) { self.close_side(i) } }
                (self.launched, self.asked, self.state, self.not_before) = (None, false, State::Unreachable, now + Duration::from_secs(10));
            }
            return false;
        }
        if matches!(self.state, State::Problem(_) | State::Unpaired | State::Locked) || (playing && !self.asked) { return false } // never open windows during a game unless you just asked
        // See whether the Mac answers before opening anything, so no error pages appear.
        match self.probe.as_ref().map(|p| p.try_recv()) {
            None => {
                if !self.paired() { return false }
                let known = Known::load(&self.folder);
                let (tx, rx) = channel();
                std::thread::spawn(move || {
                    let _ = tx.send(known.is_some_and(|k| k.answers()));
                });
                self.probe = Some(rx);
            }
            Some(Err(TryRecvError::Empty)) => {}
            Some(Ok(true)) => { self.probe = None; self.launch(m, width) }
            Some(_) => { (self.probe, self.state, self.asked) = (None, State::Unreachable, false); self.not_before = now + Duration::from_secs(10) }
        }
        false
    }

    fn paired(&mut self) -> bool {
        let ok = Known::load(&self.folder).is_some();
        if !ok { self.state = State::Unpaired }
        ok
    }

    fn launch(&mut self, m: &Monitor, width: i32) {
        if !self.paired() { return }
        let Ok(exe) = std::env::current_exe() else { return };
        for i in 0..2 {
            if !self.want[i] || !self.side[i].is_invalid() { continue }
            let x = if i == 0 { m.full.left } else { m.full.right - width };
            let mut c = Command::new(&exe);
            c.args(["--side", &NAMES[i].to_lowercase(), "--at", &format!("{x},{},{width},{}", m.full.top, win::h(&m.work))]).arg("--folder").arg(&self.folder);
            if self.reverse { c.arg("--reverse"); }
            if crate::trial() { c.arg("--trial"); }
            match c.spawn() {
                Ok(c) => self.started[i] = Some(c),
                Err(e) => { log(&format!("The Mac window didn't start, error {:?}", e.raw_os_error())); self.state = State::Problem("Its window didn't start."); return }
            }
        }
        self.launched = Some(Instant::now());
    }
}

fn find(i: usize) -> HWND {
    let t = format!("Mac {}", NAMES[i]);
    win::windows().into_iter().find(|h| win::visible(*h) && win::title(*h).starts_with(&t) && win::class(*h) == crate::side::class()).unwrap_or(NONE)
}

/// The visible edge touches the screen's edge. The invisible edge next to the game stays off the game.
fn place(hwnd: HWND, i: usize, m: &Monitor, width: i32) {
    unsafe {
        let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        let Some(r) = win::rect(hwnd) else { return };
        let (v, a, f) = (win::visible_rect(hwnd).unwrap_or(r), &m.work, &m.full);
        let from = if i == 0 { f.left - (v.left - r.left) } else { f.right - width };
        let to = if i == 0 { f.left + width } else { f.right + (r.right - v.right) };
        let _ = SetWindowPos(hwnd, None, from, a.top - (v.top - r.top), to - from, win::h(a) + (v.top - r.top) + (r.bottom - v.bottom), SWP_NOZORDER | SWP_NOACTIVATE);
    }
}
