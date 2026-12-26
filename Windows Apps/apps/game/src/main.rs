#![windows_subsystem = "windows"]
//! Game Center: keeps the game in the middle and on top, and keeps the mouse in it.
mod engine;
mod settings;

use engine::Engine;
use serde_json::{json, Value};
use settings::Shortcut;
use shared::{games, tray::{Item, Program}, win, Info};
use std::path::Path;
use windows::Win32::Foundation::HWND;

static INFO: Info = Info {
    name: "Game Center", version: env!("CARGO_PKG_VERSION"), id: "GameCenter.App", mutex: r"Local\GameCenter.App",
    core: "GameCenterCore", view: "GameCenterWindow", html: include_str!("../ui/index.html"), size: (920, 610),
};

struct Game { e: Engine, games: Value, recording: bool }

impl Game {
    fn list(&mut self) {
        self.e.installed = games::installed();
        let mut v: Vec<Value> = self.e.installed.iter().map(|g| json!({ "id": g.folder, "name": g.name, "note": g.store, "exe": g.exe })).collect();
        v.extend(self.e.set.games.iter().map(|g| json!({ "id": g.name, "name": g.name.trim_end_matches(".exe"), "note": "Added by you", "mine": true, "exe": g.path })));
        self.games = Value::Array(v);
    }
}

impl Program for Game {
    fn check(&mut self) { self.e.check() }
    fn hurry(&mut self) { self.e.hurry() }
    fn devices(&mut self) { self.e.hurry(); self.e.check() } // a KVM took the mouse away or brought it back
    fn listens(&self) -> bool { true }
    fn tip(&self) -> String { self.e.say().0 }
    fn stop(&mut self) { self.e.stop() }
    fn shortcut(&mut self) -> Option<HWND> { self.e.release().then(|| win::mac_side("Mac ").unwrap_or(win::NONE)) }
    fn window_closed(&mut self) { if std::mem::take(&mut self.recording) { self.e.key_on() } self.e.check() }
    fn menu(&self) -> Vec<Item> {
        vec![Item { text: "Hold the mouse", ticked: self.e.set.mouse, action: "mouse" }, Item { text: "Keep the game on top", ticked: self.e.set.top, action: "top" }]
    }
    fn state(&self) -> Value {
        let e = &self.e;
        let (title, detail) = e.say();
        let exe = games::find(&e.game_path, &e.installed).map(|g| g.exe.clone()).filter(|x| !x.is_empty()).unwrap_or(e.game_path.clone());
        json!({ "title": title, "detail": detail, "game": e.game_name, "art": { "exe": exe }, "locked": e.locked, "held": e.held(), "narrow": e.narrow,
            "width": e.size().0, "size": e.chosen(), "sizes": e.sizes(), "screen": [e.screen.0, e.screen.1], "first": e.first, "shortcut": e.set.shortcut.name(), "keyok": e.key_ok, "games": self.games,
            "on": { "center": e.set.center, "mouse": e.set.mouse, "top": e.set.top, "sweep": e.set.sweep, "taskbar": e.set.taskbar, "winkey": e.set.winkey, "boot": win::starts_with_windows(INFO.name) } })
    }
    fn act(&mut self, what: &str, v: &Value) -> Option<Value> {
        let (on, text, e) = (v.as_bool().unwrap_or(false), v.as_str().unwrap_or(""), &mut self.e);
        match what {
            "hello" => { self.list(); self.e.check() }
            "center" => e.set_center(on),
            "mouse" => e.set_mouse(on),
            "top" => e.set_top(on),
            "sweep" => e.set_sweep(on),
            "taskbar" => e.set_taskbar(on),
            "winkey" => e.set_winkey(on),
            "size" => e.set_size(text),
            "ready" => e.ready(),
            "boot" => { if !win::start_with_windows(INFO.name, on) { shared::log("Start with Windows couldn't be changed") } }
            "add" => { e.add_game(text); self.list() }
            "remove" => { e.remove_game(text); self.list() }
            "record" => { e.key_off(); e.check(); self.recording = true }
            "recordstop" => { e.key_on(); e.check(); self.recording = false }
            "shortcut" => {
                let s = Shortcut { mods: v[0].as_u64().unwrap_or(0) as u32, key: v[1].as_u64().unwrap_or(0) as u32 };
                let ok = s.valid() && e.change_key(s);
                if ok { self.recording = false }
                let why = if s.valid() { format!("Another app uses {}. Try different keys.", s.name()) } else { "Hold two or more of Ctrl, Windows, Alt and Shift.".into() };
                return Some(json!({ "fn": "recorded", "args": [ok, why] }));
            }
            "apps" => {
                let l: Vec<Value> = e.open_apps().into_iter().map(|p| json!({ "id": p, "name": win::file_name(&p).trim_end_matches(".exe"), "exe": p })).collect();
                return Some(json!({ "fn": "apps", "args": [l] }));
            }
            _ => {}
        }
        None
    }
}

fn main() { shared::run(&INFO, |folder: &Path, main| Box::new(Game { e: Engine::new(folder, main), games: json!([]), recording: false })) }
