#![windows_subsystem = "windows"]
//! Mac Side Screens: shows the Mac beside the middle of an ultrawide screen, on both sides or one.
mod find;
mod known;
mod link;
mod mac;
mod picture;
mod secure;
mod share;
mod side;
mod trust;
mod waiting;

use known::{Known, Pairing, Step};
use mac::{Mac, State};
use serde_json::{json, Value};
use shared::{games, tray::{Item, Program}, win, Info};
use std::{path::{Path, PathBuf}, time::{Duration, Instant}};
use windows::Win32::{Foundation::HWND, UI::WindowsAndMessaging::*};

/// `--test <folder>`: a copy for trials, with its own windows, settings and key, so it can run beside the installed app without touching it.
pub fn trial() -> bool { static T: std::sync::OnceLock<bool> = std::sync::OnceLock::new(); *T.get_or_init(|| std::env::args().any(|a| a == "--test" || a == "--trial")) }
static TRIAL: Info = Info { name: "Mac Side Screens trial", id: "MacSideScreens.Trial", mutex: r"Local\MacSideScreens.Trial", core: "MacSideTrialCore", view: "MacSideTrialWindow", ..INFO };
const INFO: Info = Info {
    name: "Mac Side Screens", version: env!("CARGO_PKG_VERSION"), id: "MacSideScreens.App", mutex: r"Local\MacSideScreens.App",
    core: "MacSideScreensCore", view: "MacSideScreensWindow", html: include_str!("../ui/index.html"), size: (820, 590),
};

#[derive(Clone, PartialEq, Debug)]
struct Set { on: bool, reverse: bool, sides: [bool; 2], room: i32 }
impl Set {
    fn parse(t: &str) -> Self {
        let mut s = Set { on: false, reverse: false, sides: [true; 2], room: 0 };
        for (k, v) in t.lines().filter_map(|l| l.split_once('=')) {
            match (k.trim(), v.trim()) {
                ("on", v) => s.on = v == "on",
                ("reverse", v) => s.reverse = v == "on",
                ("sides", v) => s.sides = [v != "right", v != "left"],
                ("room", v) => s.room = v.parse().unwrap_or(0),
                _ => {}
            }
        }
        s
    }
    fn sides(&self) -> &'static str { match self.sides { [true, false] => "left", [false, true] => "right", _ => "both" } }
    fn text(&self) -> String { format!("on={}\nreverse={}\nsides={}\nroom={}\n", if self.on { "on" } else { "off" }, if self.reverse { "on" } else { "off" }, self.sides(), self.room) }
}

struct Sides { set: Set, mac: Mac, folder: PathBuf, main: HWND, narrow: bool, screen: (i32, i32), settle: Instant, ending: bool, wait: u32, window: bool, pairing: Option<Pairing>, known: bool }

impl Sides {
    fn new(folder: &Path, main: HWND) -> Self {
        let set = Set::parse(&std::fs::read_to_string(folder.join("settings.txt")).unwrap_or_default());
        let mut mac = Mac::new(folder);
        mac.want = set.sides; mac.reverse = set.reverse;
        if set.on { mac.open() }
        // It starts just before its window, so give that time to appear before deciding there is nothing to do.
        Self { set, mac, folder: folder.into(), main, narrow: false, screen: (0, 0), settle: Instant::now(), ending: false, wait: 0, window: true, pairing: None, known: Known::load(folder).is_some() }
    }
    /// Widths for the game that leave each Mac window enough room, widest three.
    fn rooms(&self) -> Vec<i32> {
        let mut v: Vec<i32> = win::sizes(self.screen.0, self.screen.1).iter().map(|s| s.0).filter(|w| (self.screen.0 - w) / 2 >= mac::LEAST).collect();
        v.dedup(); v.split_off(v.len().saturating_sub(3))
    }
    /// Yours if it fits, otherwise the one that suits the screen.
    fn room(&self) -> i32 {
        let (v, best) = (self.rooms(), win::best(self.screen.0, self.screen.1).0);
        if v.contains(&self.set.room) { self.set.room } else if v.contains(&best) { best } else { v.last().copied().unwrap_or(best) }
    }
    fn save(&self) { shared::save(&self.folder, &self.set.text()) }
    fn turn(&mut self, on: bool) { self.set.on = on; if on { self.mac.open() } else { self.mac.close() } self.save(); self.check() }
    fn say(&self) -> (&'static str, &'static str) {
        let one = self.set.sides() != "both";
        match self.mac.state {
            _ if self.narrow && self.set.on => ("Waiting for an ultrawide screen", "The Mac returns when one is connected."),
            State::Off if one => ("The Mac is off", "Turn it on to see it beside your game."),
            State::Off => ("The Mac is off", "Turn it on to see it on both sides of your game."),
            State::Connecting => ("Looking for the Mac", "This takes a few seconds."),
            State::On => match self.set.sides() { "left" => ("The Mac is on your left", "The right side is free."), "right" => ("The Mac is on your right", "The left side is free."), _ => ("The Mac is on both sides", "Close either window to turn it off.") },
            State::Unreachable => ("Can't find the Mac", "Open Side Screens on the Mac, then try again."),
            State::Unpaired => ("Pair your Mac", "You only do this once."),
            State::Locked => ("Pair your Mac again", "This PC's key for it couldn't be opened."),
            State::Problem(p) => ("The Mac can't open", p),
        }
    }
}

impl Program for Sides {
    fn check(&mut self) {
        if self.pairing.as_mut().is_some_and(|p| p.tick()) { self.pairing = None }
        if let Some(m) = win::widest() {
            self.screen = (win::w(&m.full), win::h(&m.full));
            let was = std::mem::replace(&mut self.narrow, !win::ultrawide(&m.full));
            if was && !self.narrow { self.settle = Instant::now() + Duration::from_millis(1500); self.mac.place_again() } // let Windows finish moving things first
            if !self.narrow && Instant::now() >= self.settle {
                let front = unsafe { GetForegroundWindow() };
                // Only worth asking while something still has to open.
                let playing = self.set.on && self.mac.state != State::On && games::is_game_path(&win::path_of(win::pid(front)), &[]);
                if self.mac.tick(&m, self.room(), playing) && !self.ending { self.set.on = false; self.save() }
            }
        }
        // Once connected it only has to notice you closing a window. Off, it doesn't run at all.
        let wait = match self.mac.state { _ if self.pairing.is_some() => 200, _ if !self.set.on => 0, State::On => 1000, State::Connecting => 250, _ => 1000 };
        if wait != self.wait { self.wait = wait; unsafe { if wait == 0 { let _ = KillTimer(Some(self.main), 1); } else { SetTimer(Some(self.main), 1, wait, None); } } }
    }
    fn state(&self) -> Value {
        let (title, detail) = self.say();
        let s = match self.mac.state { State::Off => "off", State::Connecting => "connecting", State::On => "on", State::Unreachable => "unreachable", State::Unpaired | State::Locked => "unpaired", State::Problem(_) => "problem" };
        let pair = self.pairing.as_ref().map(|p| json!({
            "step": match &p.step { Step::Looking => "look", Step::Asking => "ask", Step::Number(_) => "number" }, "number": if let Step::Number(n) = &p.step { n.as_str() } else { "" },
            "macs": p.macs.iter().map(|m| json!([m.id, m.name])).collect::<Vec<_>>(), "said": p.said, "chip": p.chip() }));
        json!({ "title": title, "detail": detail, "mac": s, "sides": self.set.sides(), "room": self.room(), "rooms": self.rooms(), "screen": [self.screen.0, self.screen.1], "narrow": self.narrow, "pair": pair, "known": self.known, "on": { "mac": self.set.on, "reverse": self.set.reverse, "boot": !trial() && win::starts_with_windows(INFO.name) } })
    }
    fn act(&mut self, what: &str, v: &Value) -> Option<Value> {
        match what {
            "hello" => self.window = true,
            "mac" => self.turn(v.as_bool().unwrap_or(false)),
            "retry" => { self.mac.close(); self.turn(true) }
            "pair" => { self.pairing = (v == true).then(|| Pairing::new(&self.folder)); self.check() }
            "pick" => if let Some(p) = &mut self.pairing { p.pick(v[0].as_u64().unwrap_or(99) as usize, v[1].as_str().unwrap_or("")) },
            "address" => if let Some(p) = &mut self.pairing { p.typed(v.as_str().unwrap_or("")) },
            "match" => if let Some(p) = &mut self.pairing {
                if v != true { p.no() } else if p.yes() { (self.pairing, self.known) = (None, true); self.mac.close(); self.turn(true) }
            },
            // The windows close and the key goes. Nothing on this PC can reach that Mac until you pair again.
            "forget" => { self.mac.close(); self.known = !Known::forget(&self.folder); self.turn(false); if self.known { self.mac.state = State::Problem("It couldn't be forgotten completely. Try again.") } }
            "sides" => { self.set.sides = [v != "right", v != "left"]; self.mac.choose(self.set.sides); self.save(); self.check() }
            // The page learns this when it opens, so the windows open again.
            "reverse" => {
                (self.set.reverse, self.mac.reverse) = (v == true, v == true);
                if self.set.on { self.mac.close(); self.mac.open() }
                self.save(); self.check()
            }
            "room" => { self.set.room = v.as_i64().unwrap_or(0) as i32; self.save(); self.check() }
            "boot" => { if !trial() && !win::start_with_windows(INFO.name, v.as_bool().unwrap_or(false)) { shared::log("Start with Windows couldn't be changed") } }
            _ => {}
        }
        None
    }
    fn tip(&self) -> String { self.say().0.into() }
    fn menu(&self) -> Vec<Item> { vec![Item { text: "Show the Mac", ticked: self.set.on, action: "mac" }] }
    fn stop(&mut self) { if self.set.on && !self.ending { self.mac.close() } }
    fn ending(&mut self, yes: bool) { self.ending = yes } // Windows closing the Mac windows isn't your choice
    fn window_closed(&mut self) { self.window = false; self.pairing = None }
    fn idle(&self) -> bool { !self.set.on && !self.window }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--side") {
        let folder = args.iter().position(|a| a == "--folder").and_then(|i| args.get(i + 1)).map(PathBuf::from).unwrap_or_default();
        shared::log_to(&folder);
        return side::run(&folder, &args);
    }
    // Uninstalling takes this PC's keys along, and the one from before version 3.2.
    let _ = shared::setup::CLEAN.set(|folder| { let ok = Known::forget(folder); if !trial() { trust::Me::remove("Mac Side Screens", true); } ok });
    static REAL: Info = INFO;
    shared::run(if trial() { &TRIAL } else { &REAL }, |folder: &Path, main| Box::new(Sides::new(folder, main)))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn settings() {
        for sides in [[true, true], [true, false], [false, true]] { let s = Set { on: true, reverse: true, sides, room: 1920 }; assert_eq!(Set::parse(&s.text()), s) }
        assert_eq!(Set::parse("junk\nsides=\nroom=x"), Set { on: false, reverse: false, sides: [true; 2], room: 0 });
    }
}
