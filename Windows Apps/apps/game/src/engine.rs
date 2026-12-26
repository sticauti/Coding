//! Finds the game, centers it and keeps the mouse in it.
//! It listens to Windows' own announcements about windows. No keyboard or mouse hook, and nothing is put inside a game.
use crate::settings::{self, Settings, Shortcut};
use shared::{games::{self, Installed}, log, win::{self, Monitor, NONE}};
use std::{collections::HashMap, path::{Path, PathBuf}, time::{Duration, Instant}};
use windows::Win32::{Foundation::*, UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*}};

const FRAME: i32 = 0x00CF0000; // title bar, borders and their buttons
const MAX_TRIES: u32 = 10;
/// Games offer to resize in the outermost pixels of their window, so a visible pointer is kept this far inside.
const EDGE: i32 = 12;
const NOT_GAMES: [&str; 11] = ["explorer.exe", "msedge.exe", "chrome.exe", "brave.exe", "vivaldi.exe", "applicationframehost.exe", "textinputhost.exe", "systemsettings.exe", "epicgameslauncher.exe", "game center.exe", "mac side screens.exe"];

struct Original { style: i32, place: RECT, width: i32, height: i32, tries: u32, good: u32, at: RECT, last: Option<Instant>, settled: bool }

pub struct Engine {
    pub set: Settings, pub installed: Vec<Installed>, pub folder: PathBuf,
    main: HWND, game: HWND, pub game_name: Option<String>, pub game_path: String,
    moved: HashMap<isize, Original>, known: HashMap<isize, (u32, bool)>,
    pub locked: bool, released: bool, pub key_ok: bool, pub narrow: bool, pub screen: (i32, i32), pub first: bool,
    over: bool, gap: bool, aside: bool, pushed: HashMap<isize, (u32, Instant)>, next_sweep: Instant, restored: u32, dragged: Option<Instant>, last_loss: Option<Instant>, next_slow: Instant, settle: Instant, wait: u32, gone: bool, armed: bool, retry: bool,
}

impl Engine {
    pub fn new(folder: &Path, main: HWND) -> Self {
        let now = Instant::now();
        let mut e = Self {
            set: Settings::load(folder), installed: games::installed(), folder: folder.into(), main, game: NONE, game_name: None, game_path: String::new(),
            moved: HashMap::new(), known: HashMap::new(), locked: false, released: false, key_ok: false, narrow: false, screen: win::widest().map_or((0, 0), |m| (win::w(&m.full), win::h(&m.full))), first: !folder.join("settings.txt").exists(),
            over: false, gap: false, aside: folder.join("taskbar.txt").exists(), pushed: HashMap::new(), next_sweep: now, restored: 0, dragged: None, last_loss: None, next_slow: now, settle: now, wait: 0, gone: false, armed: false, retry: false,
        };
        e.taskbar_aside(false); win::cut_taskbar(None); // in case the PC lost power during a game
        e.key_on();
        // A game that was open before this app. The mouse is held once you go to it.
        if let Some(h) = win::windows().into_iter().find(|h| !win::minimized(*h) && e.is_game(*h)) {
            e.game = h; e.game_path = win::path_of(win::pid(h)); e.game_name = Some(e.name_of(h));
        }
        e
    }
    pub fn stop(&mut self) {
        self.free(); self.lower(); self.put_back(); self.taskbar_aside(false); win::cut_taskbar(None); self.key_off();
    }

    // ---- choices

    fn saved(&mut self) { self.set.save(&self.folder); self.hurry(); self.check() }
    pub fn hurry(&mut self) { self.next_slow = Instant::now(); self.next_sweep = self.next_slow }
    pub fn set_center(&mut self, on: bool) { self.set.center = on; if !on { self.put_back() } self.saved() }
    pub fn set_mouse(&mut self, on: bool) { self.set.mouse = on; self.released = false; self.saved() }
    pub fn set_top(&mut self, on: bool) { self.set.top = on; self.saved() }
    pub fn set_sweep(&mut self, on: bool) { self.set.sweep = on; self.pushed.clear(); self.saved() }
    pub fn set_winkey(&mut self, on: bool) { self.set.winkey = on; self.saved() }
    pub fn set_taskbar(&mut self, on: bool) { self.set.taskbar = on; self.saved() }
    pub fn set_size(&mut self, size: &str) { if let Some(s) = settings::size(size) { (self.set.width, self.set.height) = s; self.saved() } }
    /// The first-run page is finished. Until then nothing is written unless you change something.
    pub fn ready(&mut self) { self.first = false; self.saved() }
    /// Your size if this screen has room for it, otherwise the biggest ordinary one that does.
    fn pick(&self) -> (i32, i32) { let (s, (w, h)) = ((self.set.width, self.set.height), self.screen); if win::sizes(w, h).contains(&s) { s } else { win::best(w, h) } }
    /// The sizes to offer: the three biggest, and yours.
    pub fn sizes(&self) -> Vec<String> {
        let (all, now) = (win::sizes(self.screen.0, self.screen.1), self.pick());
        all.iter().enumerate().filter(|(i, s)| i + 3 >= all.len() || **s == now).map(|(_, s)| format!("{}x{}", s.0, s.1)).collect()
    }
    pub fn chosen(&self) -> String { let s = self.pick(); format!("{}x{}", s.0, s.1) }
    pub fn add_game(&mut self, path: &str) { self.set.add(&win::file_name(path), path); self.known.clear(); self.saved() }
    pub fn remove_game(&mut self, name: &str) {
        self.set.games.retain(|g| !g.name.eq_ignore_ascii_case(name));
        self.known.clear();
        if win::alive(self.game) && !self.is_game(self.game) { self.free(); self.lower(); self.put_back(); self.forget() }
        self.saved()
    }

    // The shortcut is taken only while the mouse is held, so the same keys do their usual job everywhere else.
    // While you press a new shortcut there is none, so the mouse isn't held either.
    pub fn key_off(&mut self) { self.disarm(); self.key_ok = false; self.retry = false }
    /// Checks that the shortcut can be had.
    pub fn key_on(&mut self) {
        self.disarm();
        self.key_ok = self.arm();
        self.retry = !self.key_ok; // another app has it now, but may let it go
        if !self.locked { self.disarm() }
    }
    fn arm(&mut self) -> bool {
        if self.armed { return true }
        let s = self.set.shortcut;
        let reg = |id, mods| unsafe { RegisterHotKey(Some(self.main), id, HOT_KEY_MODIFIERS(mods) | MOD_NOREPEAT, s.key).is_ok() };
        let ok = reg(1, s.mods);
        if ok && s == settings::DEFAULT { reg(2, settings::CTRL | settings::SHIFT | settings::ALT); } // for a Mac keyboard set to Windows
        self.armed = ok;
        ok
    }
    fn disarm(&mut self) {
        if std::mem::take(&mut self.armed) { unsafe { let _ = UnregisterHotKey(Some(self.main), 1); let _ = UnregisterHotKey(Some(self.main), 2); } }
    }
    pub fn change_key(&mut self, s: Shortcut) -> bool {
        let old = std::mem::replace(&mut self.set.shortcut, s);
        self.key_on();
        if !self.key_ok { self.set.shortcut = old; self.key_off(); return false }
        self.saved();
        true
    }
    /// The release shortcut. Returns where to send the keyboard, so the next click on the game is noticed and holds the mouse again.
    pub fn release(&mut self) -> bool {
        if !self.locked { return false }
        self.free(); self.released = true;
        true
    }

    // ---- the regular check

    pub fn check(&mut self) {
        let front = unsafe { GetForegroundWindow() };
        let playing = !front.is_invalid() && self.is_game(front);
        if playing && front != self.game {
            self.lower();
            self.released = false;
            self.game = front; self.game_path = win::path_of(win::pid(front));
            self.game_name = Some(self.name_of(front)); self.hurry();
        }
        if !front.is_invalid() && !playing || win::minimized(self.game) { self.released = false }
        if !self.game.is_invalid() && !win::alive(self.game) { self.forget() }
        let now = Instant::now();
        let look = now >= self.next_slow;
        if look { self.next_slow = now + Duration::from_millis(480); self.slow(); if self.retry { self.key_on() } }

        // While a KVM has your mouse on the other computer, nothing is held. When it comes back, everything is as you left it.
        if look && !self.game.is_invalid() {
            let gone = !win::mouse_connected();
            if gone != self.gone { self.gone = gone; log(if gone { "The mouse was switched away" } else { "The mouse is back" }) }
        }
        let up = !self.game.is_invalid() && !win::minimized(self.game);
        if up && !self.narrow { self.pin() }
        // If you chose it, Start opening frees the mouse. Going back to the game holds it again.
        if self.set.winkey && self.locked && !playing && win::is_start(front) { self.free() }
        // Once held, only the shortcut, or closing or minimizing the game, lets go. Without a working shortcut it never holds.
        if self.set.mouse && self.key_ok && up && !self.released && !self.gone && !self.narrow && (playing || self.locked) { self.hold() } else { self.free() }

        // Windows announces most things that free the mouse, but not a game doing it itself, so look now and then,
        // and more often just after it happened.
        let wait = if self.game.is_invalid() { if self.maybe(front) { 500 } else { 0 } } else if !self.locked { 500 } else if self.last_loss.is_some_and(|t| t.elapsed() < Duration::from_secs(2)) { 15 } else { 50 };
        if wait != self.wait { self.wait = wait; unsafe { if wait == 0 { let _ = KillTimer(Some(self.main), 1); } else { SetTimer(Some(self.main), 1, wait, None); } } }
    }

    fn hold(&mut self) {
        if !self.arm() { (self.key_ok, self.retry) = (false, true); return self.free() } // never hold without a way out
        let placed = self.moved.get(&(self.game.0 as isize)).filter(|o| self.set.center && o.tries < MAX_TRIES).map(|o| o.at);
        let Some(r) = placed.or_else(|| win::visible_rect(self.game)).filter(|r| win::w(r) > 100 && win::h(r) > 100) else { return self.free() };
        let mut now = RECT::default();
        unsafe {
            // While you aim, the pointer is hidden and there is no edge to grab, so the game may use all of its window.
            // If the game itself holds the mouse in a smaller area, leave that alone.
            let safe = if win::pointer_showing() { RECT { left: r.left + EDGE, top: r.top + EDGE, right: r.right - EDGE, bottom: r.bottom - EDGE } } else { r };
            if GetClipCursor(&mut now).is_err() || !win::contains(&safe, &now) {
                if ClipCursor(Some(&safe)).is_err() { return }
                if self.locked && !win::contains(&r, &now) { self.restored += 1; self.last_loss = Some(Instant::now()) }
            }
        }
        self.locked = true;
    }
    fn free(&mut self) {
        self.disarm();
        if !self.locked { return }
        self.locked = false; win::free_cursor();
        if self.restored > 0 { log(&format!("Mouse let go. It was put back {} times.", self.restored)) }
        self.restored = 0;
    }
    fn forget(&mut self) {
        self.known.remove(&(self.game.0 as isize)); self.over = false; self.moved.remove(&(self.game.0 as isize));
        self.game = NONE; self.game_name = None; self.game_path.clear();
        self.hurry(); // put the taskbar back now, as nothing may wake this up later
    }

    fn slow(&mut self) {
        let Some(m) = win::widest() else { return };
        self.screen = (win::w(&m.full), win::h(&m.full));
        let was = std::mem::replace(&mut self.narrow, !win::ultrawide(&m.full));
        if self.narrow { if std::mem::take(&mut self.gap) { win::cut_taskbar(None); } return } // Sunshine is streaming, or the screen is switched away
        let now = Instant::now();
        if was {
            self.settle = now + Duration::from_millis(1500); // let Windows finish moving things first
            for o in self.moved.values_mut() { o.tries = 0 }
        }
        if now < self.settle { return }
        if self.set.center && !self.game.is_invalid() { self.center(&m) }
        let up = !self.game.is_invalid() && !win::minimized(self.game);
        self.taskbar_aside(self.set.taskbar && !self.game.is_invalid());
        self.cut(self.set.taskbar && up, &m);
        if up && self.set.top { self.raise() } else { self.lower() }
        if up && self.set.sweep && now >= self.next_sweep { self.next_sweep = now + Duration::from_secs(2); self.sweep(&m) }
    }

    /// The game can't be moved or resized by hand. A drag is ended as it starts, and any change is undone.
    fn pin(&mut self) {
        if !self.set.center { return }
        let Some(at) = self.moved.get(&(self.game.0 as isize)).map(|o| o.at) else { return };
        if win::being_moved(self.game) {
            self.dragged = Some(Instant::now());
            win::end_drag(self.game);
        }
        if win::rect(self.game).is_some_and(|r| r != at) && Instant::now() >= self.settle {
            if let Some(m) = win::widest() { self.center(&m) }
        }
    }
    fn center(&mut self, m: &Monitor) {
        let h = self.game;
        if win::minimized(h) || win::hung(h) { return } // a frozen game must not freeze this app too
        let Some(r) = win::rect(h) else { return };
        let style = unsafe { GetWindowLongW(h, GWL_STYLE) };
        let (sw, sh) = self.pick();
        let o = self.moved.entry(h.0 as isize).or_insert(Original { style, place: r, width: sw, height: sh, tries: 0, good: 0, at: r, last: None, settled: false });
        let tall = o.height.min(win::h(&m.full));
        let (x, y) = (m.full.left + (win::w(&m.full) - o.width) / 2, m.full.top + (win::h(&m.full) - tall) / 2);
        o.at = RECT { left: x, top: y, right: x + o.width, bottom: y + tall };
        if (r.left, r.top, win::w(&r), win::h(&r)) == (x, y, o.width, tall) && style & FRAME == 0 {
            o.good += 1; o.settled = true;
            if o.good >= 10 { o.tries = 0 } // stayed put for about five seconds
            return;
        }
        o.good = 0;
        // Changing a running game's size makes it hitch, so never do that while you aim. It waits for a menu or the inventory.
        if o.settled && (win::w(&r), win::h(&r)) != (o.width, tall) && !win::pointer_showing() { return }
        // If the game or another tool keeps moving it back, ease off but never give up.
        let pause = Duration::from_millis(if o.tries >= MAX_TRIES { 500 } else { 100 });
        if o.last.is_some_and(|t| t.elapsed() < pause) { return }
        o.last = Some(Instant::now());
        if !self.dragged.is_some_and(|t| t.elapsed() < Duration::from_secs(2)) { o.tries = (o.tries + 1).min(MAX_TRIES) }
        unsafe {
            // Touch only what differs. Redoing the frame or size of a running game could make it hitch; a plain move doesn't.
            let mut how = SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS;
            if style & FRAME != 0 { SetWindowLongW(h, GWL_STYLE, style & !FRAME); how |= SWP_FRAMECHANGED }
            if (win::w(&r), win::h(&r)) == (o.width, tall) { how |= SWP_NOSIZE }
            let _ = SetWindowPos(h, None, x, y, o.width, tall, how);
        }
    }
    fn put_back(&mut self) {
        for (h, o) in self.moved.drain() {
            let h = HWND(h as *mut _);
            if self.narrow || !win::alive(h) || win::hung(h) { continue }
            unsafe {
                SetWindowLongW(h, GWL_STYLE, o.style);
                let _ = SetWindowPos(h, None, o.place.left, o.place.top, win::w(&o.place), win::h(&o.place), SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED | SWP_ASYNCWINDOWPOS);
            }
        }
    }

    // ---- on top, and nothing underneath

    fn raise(&mut self) {
        if win::hung(self.game) || (win::on_top(self.game) && !win::under_taskbar(self.game)) { self.over |= win::on_top(self.game); return }
        win::keep_on_top(self.game, true); self.over = true;
    }
    fn lower(&mut self) {
        if std::mem::take(&mut self.over) && win::alive(self.game) { win::keep_on_top(self.game, false) }
    }
    /// Windows hidden by the game go to a side, a free one if the Mac is only on the other.
    fn sweep(&mut self, m: &Monitor) {
        let Some(g) = win::visible_rect(self.game) else { return };
        let left = RECT { right: g.left, ..m.work };
        let right = RECT { left: g.right, ..m.work };
        let (l, r) = (win::w(&left) >= 400, win::w(&right) >= 400);
        if !l && !r { return }
        let mut macs = None;
        for h in win::windows() {
            if h == self.game || !win::ordinary(h) || self.is_game(h) { continue }
            let Some(v) = win::visible_rect(h) else { continue };
            // A few pixels under the edge don't matter.
            if v.right <= g.left + 16 || v.left >= g.right - 16 || v.bottom <= g.top + 16 || v.top >= g.bottom - 16 { continue }
            if win::hung(h) || win::being_moved(h) { continue }
            let t = self.pushed.entry(h.0 as isize).or_insert((0, Instant::now()));
            if t.1.elapsed() > Duration::from_secs(60) { *t = (0, Instant::now()) }
            if t.0 >= 3 { continue } // it insists on being there, or it runs as administrator
            t.0 += 1;
            let (ml, mr) = *macs.get_or_insert_with(|| (win::mac_side("Mac Left").is_some(), win::mac_side("Mac Right").is_some()));
            let go_left = if !l || !r { l } else if ml != mr { mr } else { v.left + v.right < g.left + g.right };
            win::move_aside(h, if go_left { &left } else { &right }, go_left);
        }
        if self.pushed.len() > 200 { self.pushed.clear() }
    }
    /// While the game shows, the taskbar has a gap where the game is. Checked again each time, as Windows can restart it.
    fn cut(&mut self, on: bool, m: &Monitor) {
        let gap = win::visible_rect(self.game).filter(|g| on && g.left > m.full.left && g.right < m.full.right).map(|g| (g.left, g.right));
        if gap.is_some() || self.gap { self.gap = win::cut_taskbar(gap) && gap.is_some() }
    }
    /// Puts the taskbar's buttons at the left while a game is open, using Windows' own setting, and back after.
    /// What it was is kept in a file, so it is put back even after a crash.
    fn taskbar_aside(&mut self, on: bool) {
        if on == self.aside { return }
        let file = self.folder.join("taskbar.txt");
        if on {
            self.aside = true;
            let was = win::taskbar_align();
            if was != 0 && std::fs::write(&file, was.to_string()).is_ok() { win::set_taskbar_align(0); }
        } else {
            self.aside = false;
            if let Some(v) = std::fs::read_to_string(&file).ok().and_then(|t| t.trim().parse().ok()) { win::set_taskbar_align(v); }
            let _ = std::fs::remove_file(&file);
        }
    }

    /// A game that is still loading, so it's worth looking again soon. Otherwise nothing runs until Windows announces something.
    fn maybe(&self, h: HWND) -> bool {
        if h.is_invalid() { return true }
        let path = win::path_of(win::pid(h));
        path.is_empty() || self.set.has(&win::file_name(&path)) || games::is_game_path(&path, &self.installed)
    }

    fn is_game(&mut self, h: HWND) -> bool {
        let pid = win::pid(h);
        if let Some((p, g)) = self.known.get(&(h.0 as isize)) { if *p == pid { return *g } }
        if !win::visible(h) || win::rect(h).is_none_or(|r| win::w(&r) < 800) { return false } // small: a launcher or loading window
        let path = win::path_of(pid);
        if path.is_empty() { return false }
        let g = self.set.has(&win::file_name(&path)) || games::is_game_path(&path, &self.installed);
        if self.known.len() > 500 { self.known.clear() }
        self.known.insert(h.0 as isize, (pid, g));
        g
    }
    fn name_of(&self, h: HWND) -> String {
        if let Some(g) = games::find(&self.game_path, &self.installed) { return g.name.clone() }
        let t = win::title(h);
        if !t.is_empty() && t.chars().count() <= 40 { t } else { win::file_name(&self.game_path).trim_end_matches(".exe").to_string() }
    }
    /// Programs with a window open now, for "Add a game".
    pub fn open_apps(&self) -> Vec<String> {
        let mut v: Vec<String> = vec![];
        for h in win::windows() {
            if !win::visible(h) || win::title(h).is_empty() || (!win::minimized(h) && win::rect(h).is_none_or(|r| win::w(&r) < 400)) { continue }
            let path = win::path_of(win::pid(h));
            let name = win::file_name(&path);
            if name.is_empty() || NOT_GAMES.contains(&name.to_lowercase().as_str()) || self.set.has(&name) || games::is_game_path(&path, &self.installed) || v.iter().any(|p| p.eq_ignore_ascii_case(&path)) { continue }
            v.push(path);
        }
        v.sort_by_key(|p| win::file_name(p).to_lowercase());
        v
    }

    // ---- what to tell you

    pub fn size(&self) -> (i32, i32) { self.moved.get(&(self.game.0 as isize)).map(|o| (o.width, o.height)).unwrap_or(self.pick()) }
    pub fn held(&self) -> bool { self.locked && self.say().0.starts_with("Mouse held") }
    pub fn say(&self) -> (String, String) {
        let s = |a: &str, b: &str| (a.to_string(), b.to_string());
        let fighting = self.moved.get(&(self.game.0 as isize)).is_some_and(|o| o.tries >= MAX_TRIES);
        match &self.game_name {
            _ if self.narrow => s("Waiting for an ultrawide screen", "Everything starts when one is connected."),
            Some(g) if fighting => (format!("Something keeps moving {g}"), "Close your other borderless tool, then reopen the game.".into()),
            _ if self.set.mouse && !self.key_ok => s("The mouse isn't held", "Another app uses your release keys. Pick new ones in settings."),
            Some(g) if self.locked => (format!("Mouse held in {g}"), format!("{} frees it.", self.set.shortcut.name())),
            None => s("Ready to play", "Open a game and it moves to the middle."),
            Some(g) if !self.set.mouse => (format!("Playing {g}"), "The mouse can leave the game.".into()),
            Some(g) => s("The mouse is free", &format!("Click {g} to hold it again.")),
        }
    }
}
