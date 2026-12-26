#![windows_subsystem = "windows"]
//! Mac Side Screens: shows the Mac beside the middle of an ultrawide screen, on both sides or one.
mod link;
mod mac;
mod picture;
mod side;
mod trust;
mod waiting;

use mac::{Mac, State};
use serde_json::{json, Value};
use shared::{games, tray::{Item, Program}, win, Info};
use std::{path::{Path, PathBuf}, time::{Duration, Instant}};
use windows::Win32::{Foundation::HWND, UI::WindowsAndMessaging::*};

static INFO: Info = Info {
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

struct Sides { set: Set, mac: Mac, folder: PathBuf, main: HWND, narrow: bool, screen: (i32, i32), settle: Instant, ending: bool, wait: u32, window: bool }

impl Sides {
    fn new(folder: &Path, main: HWND) -> Self {
        let set = Set::parse(&std::fs::read_to_string(folder.join("settings.txt")).unwrap_or_default());
        let mut mac = Mac::new(folder);
        mac.want = set.sides; mac.reverse = set.reverse;
        if set.on { mac.open() }
        // It starts just before its window, so give that time to appear before deciding there is nothing to do.
        Self { set, mac, folder: folder.into(), main, narrow: false, screen: (0, 0), settle: Instant::now(), ending: false, wait: 0, window: true }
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
            State::Problem(p) => ("The Mac can't open", p),
        }
    }
}

impl Program for Sides {
    fn check(&mut self) {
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
        let wait = match self.mac.state { _ if !self.set.on => 0, State::On => 1000, State::Connecting => 250, _ => 1000 };
        if wait != self.wait { self.wait = wait; unsafe { if wait == 0 { let _ = KillTimer(Some(self.main), 1); } else { SetTimer(Some(self.main), 1, wait, None); } } }
    }
    fn state(&self) -> Value {
        let (title, detail) = self.say();
        let s = match self.mac.state { State::Off => "off", State::Connecting => "connecting", State::On => "on", State::Unreachable => "unreachable", State::Problem(_) => "problem" };
        json!({ "title": title, "detail": detail, "mac": s, "sides": self.set.sides(), "room": self.room(), "rooms": self.rooms(), "screen": [self.screen.0, self.screen.1], "narrow": self.narrow, "on": { "mac": self.set.on, "reverse": self.set.reverse, "boot": win::starts_with_windows(INFO.name) } })
    }
    fn act(&mut self, what: &str, v: &Value) -> Option<Value> {
        match what {
            "hello" => self.window = true,
            "mac" => self.turn(v.as_bool().unwrap_or(false)),
            "retry" => { self.mac.close(); self.turn(true) }
            "sides" => { self.set.sides = [v != "right", v != "left"]; self.mac.choose(self.set.sides); self.save(); self.check() }
            // The page learns this when it opens, so the windows open again.
            "reverse" => {
                (self.set.reverse, self.mac.reverse) = (v == true, v == true);
                if self.set.on { self.mac.close(); self.mac.open() }
                self.save(); self.check()
            }
            "room" => { self.set.room = v.as_i64().unwrap_or(0) as i32; self.save(); self.check() }
            "boot" => { if !win::start_with_windows(INFO.name, v.as_bool().unwrap_or(false)) { shared::log("Start with Windows couldn't be changed") } }
            _ => {}
        }
        None
    }
    fn tip(&self) -> String { self.say().0.into() }
    fn menu(&self) -> Vec<Item> { vec![Item { text: "Show the Mac", ticked: self.set.on, action: "mac" }] }
    fn stop(&mut self) { if self.set.on && !self.ending { self.mac.close() } }
    fn ending(&mut self, yes: bool) { self.ending = yes } // Windows closing the Mac windows isn't your choice
    fn window_closed(&mut self) { self.window = false }
    fn idle(&self) -> bool { !self.set.on && !self.window }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    // Writes this PC's public key beside the settings, for the Mac to keep.
    if args.iter().any(|a| a == "--public-key") {
        let folder = std::env::current_exe().ok().and_then(|p| p.parent().map(|p| p.to_path_buf())).unwrap_or_default();
        let r = trust::Me::new(Some(side::KEY)).and_then(|m| m.public());
        let _ = std::fs::write(folder.join("pc-public-key.txt"), r.unwrap_or_else(|e| format!("failed: {e}")));
        return;
    }
    if args.iter().any(|a| a == "--side") {
        let folder = args.iter().position(|a| a == "--folder").and_then(|i| args.get(i + 1)).map(PathBuf::from).unwrap_or_default();
        shared::log_to(&folder);
        return side::run(&folder, &args);
    }
    shared::run(&INFO, |folder: &Path, main| Box::new(Sides::new(folder, main)))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn settings() {
        for sides in [[true, true], [true, false], [false, true]] { let s = Set { on: true, reverse: true, sides, room: 1920 }; assert_eq!(Set::parse(&s.text()), s) }
        assert_eq!(Set::parse("junk\nsides=\nroom=x"), Set { on: false, reverse: false, sides: [true; 2], room: 0 });
    }
}
