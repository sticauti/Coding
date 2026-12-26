use shared::save;
use std::{fs, path::Path};

pub const ALT: u32 = 1;
pub const CTRL: u32 = 2;
pub const SHIFT: u32 = 4;
pub const WIN: u32 = 8;

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Shortcut { pub mods: u32, pub key: u32 }
pub const DEFAULT: Shortcut = Shortcut { mods: CTRL | SHIFT | WIN, key: 0x27 };

impl Shortcut {
    /// At least two modifiers, so it can't be hit by accident or take a key the game needs.
    pub fn valid(&self) -> bool { self.key > 0 && self.key < 255 && self.mods < 16 && self.mods.count_ones() >= 2 }
    pub fn name(&self) -> String {
        let mut p: Vec<String> = [(CTRL, "Ctrl"), (WIN, "Windows"), (ALT, "Alt"), (SHIFT, "Shift")].iter().filter(|m| self.mods & m.0 != 0).map(|m| m.1.into()).collect();
        p.push(match self.key {
            0x25 => "Left Arrow".into(), 0x26 => "Up Arrow".into(), 0x27 => "Right Arrow".into(), 0x28 => "Down Arrow".into(),
            0x20 => "Space".into(), 0x0D => "Enter".into(), 0x09 => "Tab".into(), 0x08 => "Backspace".into(), 0x2E => "Delete".into(), 0x2D => "Insert".into(),
            0x24 => "Home".into(), 0x23 => "End".into(), 0x21 => "Page Up".into(), 0x22 => "Page Down".into(),
            k @ (0x30..=0x39 | 0x41..=0x5A) => (k as u8 as char).to_string(),
            k @ 0x70..=0x87 => format!("F{}", k - 0x6F),
            k @ 0x60..=0x69 => format!("Num {}", k - 0x60),
            k => [(186, ";"), (187, "="), (188, ","), (189, "-"), (190, "."), (191, "/"), (192, "`"), (219, "["), (220, "\\"), (221, "]"), (222, "'")]
                .iter().find(|x| x.0 == k).map(|x| x.1.to_string()).unwrap_or(format!("Key {k}")),
        });
        p.join(" + ")
    }
}

/// "2560x1440". No size at all means whichever suits the screen best.
pub fn size(t: &str) -> Option<(i32, i32)> { let (w, h) = t.split_once('x')?; let s = (w.parse().ok()?, h.parse().ok()?); (s.0 >= 1280 && s.1 >= 720).then_some(s) }

#[derive(Clone, PartialEq, Debug)]
pub struct Added { pub name: String, pub path: String }

#[derive(Clone, PartialEq, Debug)]
pub struct Settings { pub center: bool, pub mouse: bool, pub top: bool, pub sweep: bool, pub taskbar: bool, pub winkey: bool, pub width: i32, pub height: i32, pub shortcut: Shortcut, pub games: Vec<Added> }

impl Default for Settings {
    fn default() -> Self { Self { center: true, mouse: true, top: true, sweep: true, taskbar: true, winkey: false, width: 0, height: 0, shortcut: DEFAULT, games: vec![] } }
}

impl Settings {
    pub fn parse(text: &str) -> Self {
        let mut s = Self::default();
        for (k, v) in text.lines().filter_map(|l| l.trim_start_matches('\u{feff}').split_once('=')) {
            let v = v.trim();
            match k.trim() {
                "center" => s.center = v != "off",
                "mouse" => s.mouse = v != "off",
                "top" => s.top = v != "off",
                "sweep" => s.sweep = v != "off",
                "taskbar" => s.taskbar = v != "off",
                "winkey" => s.winkey = v == "on",
                "size" => if let Some(x) = size(v) { (s.width, s.height) = x },
                "shortcut" => if let Some((Ok(mods), Ok(key))) = v.split_once(',').map(|(a, b)| (a.parse(), b.parse())) {
                    let c = Shortcut { mods, key };
                    if c.valid() { s.shortcut = c }
                },
                "game" => { let (n, p) = v.split_once('|').unwrap_or((v, "")); s.add(n, p) }
                _ => {}
            }
        }
        s
    }
    pub fn text(&self) -> String {
        let on = |b| if b { "on" } else { "off" };
        let mut t = format!("center={}\nmouse={}\ntop={}\nsweep={}\ntaskbar={}\nwinkey={}\nsize={}x{}\nshortcut={},{}\n", on(self.center), on(self.mouse), on(self.top), on(self.sweep), on(self.taskbar), on(self.winkey), self.width, self.height, self.shortcut.mods, self.shortcut.key);
        for g in &self.games { t += &format!("game={}|{}\n", g.name, g.path) }
        t
    }
    pub fn add(&mut self, name: &str, path: &str) {
        if !name.is_empty() && !self.has(name) { self.games.push(Added { name: name.into(), path: path.into() }) }
    }
    pub fn has(&self, name: &str) -> bool { self.games.iter().any(|g| g.name.eq_ignore_ascii_case(name)) }
    pub fn load(folder: &Path) -> Self { fs::read_to_string(folder.join("settings.txt")).map(|t| Self::parse(&t)).unwrap_or_default() }
    pub fn save(&self, folder: &Path) { save(folder, &self.text()) }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn reads_the_first_version() {
        let s = Settings::parse("center=on\nmouse=off\nmac=on\ngame=Old.exe\n");
        assert!(s.center && !s.mouse && s.top && s.has("OLD.EXE") && s.width == 0 && s.shortcut == DEFAULT);
    }
    #[test] fn round_trip() {
        let mut s = Settings { width: 1920, height: 1080, mouse: false, winkey: true, shortcut: Shortcut { mods: 6, key: 0x4B }, ..Default::default() };
        s.add("a.exe", r"C:\x y\a.exe"); s.add("A.exe", "");
        assert_eq!(s.games.len(), 1); assert_eq!(Settings::parse(&s.text()), s);
    }
    #[test] fn ignores_damage() { assert_eq!(Settings::parse("size=junk\nshortcut=0,39\nshortcut=x\n=\ngame=\nnonsense"), Settings::default()); }
    #[test] fn names() {
        assert_eq!(DEFAULT.name(), "Ctrl + Windows + Shift + Right Arrow");
        assert!(!Shortcut { mods: CTRL, key: 0x4B }.valid());
        assert_eq!(Shortcut { mods: CTRL | ALT, key: 0x7A }.name(), "Ctrl + Alt + F11");
    }
}
