#![windows_subsystem = "windows"]
//! Nebula: a live space wallpaper that is gone completely while you play. One process, no browser.
//! This thread only decides; the picture has a thread of its own, and closing it frees everything on the graphics card.
mod gpu;
mod panel;
mod scene;
mod sight;
mod sky;
mod stars;

use panel::{CHOSEN, ROWS};
use scene::{Scene, Tune};
use serde_json::{json, Value};
use shared::{games::{self, Installed}, log, tray::{self, Item, Program}, win, Info};
use sight::Sight;
use sky::{Order, Sky};
use std::{path::{Path, PathBuf}, time::{Duration, Instant}};
use windows::{core::HSTRING, Win32::{Foundation::{HANDLE, HWND}, System::{Power::*, RemoteDesktop::*, SystemServices::GUID_CONSOLE_DISPLAY_STATE}, UI::WindowsAndMessaging::*}};

pub static INFO: Info = Info { name: "Nebula", version: env!("CARGO_PKG_VERSION"), id: "Nebula.App", mutex: r"Local\Nebula.App", core: "NebulaCore", view: "NebulaSky", html: "", size: (0, 0) };
/// How long the desktop may stay covered before the graphics card is let go, not just paused.
const COVERED: Duration = Duration::from_secs(30);
/// How long after a game before the picture comes back, so a restart or a loading window doesn't make it flicker.
const AFTER_GAME: Duration = Duration::from_secs(5);

struct Nebula {
    folder: PathBuf, main: HWND, test: bool, pick: [usize; 10], games: Vec<Installed>, sight: Sight,
    locked: bool, dark: bool, hidden: Option<Instant>, game: Option<Instant>, sky: Option<Sky>, scene: Option<Scene>, born: Instant, fell: u32, not_before: Instant,
    size: (i32, i32), every: u32, soon: u32, whole: Instant, say: &'static str,
}

fn tune(p: &[usize; 10]) -> Tune { Tune { stars: p[1], bh: p[2], neb: p[3], tw: p[4], ev: p[5], ts: p[6], fps: p[7], rest: p[8] } }
fn read(folder: &Path) -> [usize; 10] {
    let d = Tune::default(); let mut p = [1, d.stars, d.bh, d.neb, d.tw, d.ev, d.ts, d.fps, d.rest, 0];
    for l in std::fs::read_to_string(folder.join("settings.txt")).unwrap_or_default().lines() {
        if let Some((k, v)) = l.split_once('=') { if let (Some(i), Ok(v)) = (ROWS.iter().position(|r| r.key == k), v.trim().parse::<usize>()) { if v < ROWS[i].choices.len() { p[i] = v } } }
    }
    p
}

impl Nebula {
    fn new(folder: &Path, main: HWND, test: bool) -> Self {
        unsafe {
            let _ = WTSRegisterSessionNotification(main, NOTIFY_FOR_THIS_SESSION);
            let _ = RegisterPowerSettingNotification(HANDLE(main.0), &GUID_CONSOLE_DISPLAY_STATE, DEVICE_NOTIFY_WINDOW_HANDLE); // Windows tells us the state right away
        }
        let now = Instant::now();
        let mut n = Self { folder: folder.into(), main, test, pick: read(folder), games: games::installed(), sight: Sight::default(), locked: false, dark: false, hidden: None, game: None, sky: None, scene: None, born: now, fell: 0, not_before: now, size: (0, 0), every: 0, soon: 0, whole: now, say: "Starting" };
        n.pick[9] = win::starts_with_windows(INFO.name) as usize; n.publish(); n
    }
    fn publish(&self) { if let Ok(mut c) = CHOSEN.lock() { *c = self.pick } panel::changed() }
    fn close(&mut self) {
        let Some(s) = self.sky.take() else { return };
        self.scene = s.close();
        if let Some(s) = self.scene.as_ref().filter(|s| !s.stars.is_empty()) {
            // written beside the real file first, so losing power halfway can't spoil it
            let new = self.folder.join("scene.new");
            if let Err(e) = std::fs::write(&new, s.save()).and_then(|_| std::fs::rename(&new, self.folder.join("scene.bin"))) { log(&format!("Couldn't save the scene: {e}")) }
        }
    }
    fn open(&mut self, order: Order) {
        let (w, h) = self.size; let t = order.tune;
        let same = self.scene.take().filter(|s| (s.w as i32, s.h as i32, s.np, s.tune.bh) == (w, h, t.count(), t.bh));
        let mut s = same.unwrap_or_else(|| { let mut s = Scene::new(w, h, t, scene::now_seed()); if let Ok(d) = std::fs::read(self.folder.join("scene.bin")) { s.load(&d); } s });
        if s.tune != t { s.retune(t) }
        self.born = Instant::now(); self.sky = Sky::open(s, order, self.test);
    }
    fn timer(&mut self, ms: u32) { if self.every != ms { self.every = ms; unsafe { SetTimer(Some(self.main), 1, ms, None); } } }
}

impl Program for Nebula {
    fn check(&mut self) {
        let now = Instant::now();
        // The picture ended without being asked, for example because Explorer restarted.
        if self.sky.as_ref().is_some_and(|s| s.ended()) {
            self.close();
            self.fell = if now - self.born < Duration::from_secs(20) { self.fell + 1 } else { 1 };
            self.not_before = now + if self.fell > 3 { Duration::from_secs(300) } else { Duration::from_secs(2) };
        }
        let on = self.pick[0] == 1;
        let seen = self.sight.look(&self.games);
        if seen.game { self.game = Some(now) }
        let playing = self.game.is_some_and(|t| now - t < AFTER_GAME);
        let away = !self.test && (self.dark || !win::mouse_connected()); // screen off, or you are at the Mac
        let covered = self.locked || away || seen.free < 0.005;
        if covered { self.hidden.get_or_insert(now); } else { self.hidden = None }
        let long = self.hidden.is_some_and(|t| now - t >= COVERED);
        let resized = self.sky.is_some() && self.size != seen.size;
        // While a window is on the move, draw everything, so whatever it uncovers is already right.
        let moving = win::being_moved(unsafe { GetForegroundWindow() }); if moving { self.whole = now + Duration::from_millis(700) }
        let parts = if self.pick[8] == 0 || now < self.whole { vec![] } else { sight::parts(&seen.over, seen.size.0, seen.size.1) };
        let order = Order { show: !covered, parts, tune: tune(&self.pick), quit: false };
        if !on || playing || long || resized { self.close() }
        else if self.sky.is_none() && !covered && now >= self.not_before && seen.size.0 > 0 { self.size = seen.size; self.open(order) }
        else if let Some(s) = &self.sky { s.tell(|o| { let q = o.quit; *o = order; o.quit = q }) }
        let say = if !on { "Off" } else if playing { "Resting while you play" } else if self.sky.is_none() { "Resting" } else if covered { "Paused" } else { "On" };
        if self.test && say != self.say { log(&format!("{say}: {:.0}% of the desktop free, game {}, screen off {}, locked {}", seen.free * 100.0, seen.game, self.dark, self.locked)) }
        self.say = say;
        // Windows announces nearly everything that matters. The slow look only catches what it doesn't, such as a window resizing itself.
        self.soon = self.soon.saturating_sub(1);
        self.timer(if !on { 60_000 } else if self.soon > 0 || moving { 250 } else if self.sky.is_some() && !covered { 1000 } else if self.sky.is_some() { 2000 } else { 3000 });
    }
    fn act(&mut self, what: &str, v: &Value) -> Option<Value> {
        let flip = |b: bool| b as usize;
        let (row, i) = match what {
            "settings" => { panel::open(); return None }
            "on" => (0, flip(v.as_bool()?)), "boot" => (9, flip(v.as_bool()?)),
            "set" => (ROWS.iter().position(|r| v[0].as_str() == Some(r.key))?, v[1].as_u64()? as usize),
            _ => return None,
        };
        if i >= ROWS[row].choices.len() { return None }
        if row == 9 { if !self.test && !win::start_with_windows(INFO.name, i == 1) { log("Start with Windows couldn't be changed"); return None } }
        self.pick[row] = i; self.publish();
        shared::save(&self.folder, &ROWS.iter().zip(self.pick).filter(|(r, _)| r.key != "boot").map(|(r, v)| format!("{}={v}\n", r.key)).collect::<String>());
        // Stars and black holes start the sky afresh.
        if row == 1 || row == 2 { self.close(); self.scene = None; let _ = std::fs::remove_file(self.folder.join("scene.bin")); }
        self.fell = 0; self.not_before = Instant::now(); self.check(); None
    }
    fn state(&self) -> Value { json!({}) }
    fn tip(&self) -> String { self.say.into() }
    fn menu(&self) -> Vec<Item> {
        vec![Item { text: "Settings", ticked: false, action: "settings" }, Item { text: "Show the nebula", ticked: self.pick[0] == 1, action: "on" }, Item { text: "Start with Windows", ticked: self.pick[9] == 1, action: "boot" }]
    }
    fn stop(&mut self) { let h = panel::find(); if !h.is_invalid() { win::close(h) } self.close(); unsafe { let _ = WTSUnRegisterSessionNotification(self.main); } }
    fn listens(&self) -> bool { true }
    fn hurry(&mut self) { self.soon = 4 }
    fn devices(&mut self) { self.soon = 4; self.check() }
    fn heard(&mut self, m: u32, w: usize, l: isize) {
        if m == WM_WTSSESSION_CHANGE { match w as u32 { WTS_SESSION_LOCK => self.locked = true, WTS_SESSION_UNLOCK => self.locked = false, _ => {} } }
        if m == WM_POWERBROADCAST && w as u32 == PBT_POWERSETTINGCHANGE {
            if let Some(p) = unsafe { (l as *const POWERBROADCAST_SETTING).as_ref() } { if p.PowerSetting == GUID_CONSOLE_DISPLAY_STATE { self.dark = p.Data[0] == 0; if self.test { log(&format!("screen off {}", self.dark)) } } }
        }
    }
}

/// `--tray` starts quietly, as at sign-in. Opening the app yourself shows its settings, starting it first if needed.
fn main() {
    let args: Vec<String> = std::env::args().collect();
    let test = args.iter().position(|a| a == "--test").and_then(|i| args.get(i + 1)).map(PathBuf::from);
    let folder = test.clone().unwrap_or_else(|| std::env::current_exe().ok().and_then(|p| p.parent().map(|p| p.into())).unwrap_or_default());
    if shared::setup::run(&INFO) { return }
    shared::log_to(&folder);
    let quiet = args.iter().any(|a| a == "--tray");
    let core = unsafe { FindWindowW(&HSTRING::from(INFO.core), None).unwrap_or(win::NONE) };
    if !core.is_invalid() { if !quiet { unsafe { let _ = AllowSetForegroundWindow(win::pid(core)); } tray::send(core, &json!({ "do": "settings" })); } return }
    if !quiet { panel::open() }
    tray::run(&INFO, &folder, test.is_some(), |f, h, | Box::new(Nebula::new(f, h, std::env::args().any(|a| a == "--test"))));
}
