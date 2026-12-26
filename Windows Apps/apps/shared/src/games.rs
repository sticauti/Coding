//! What counts as a game, and which games are installed.
use crate::win;
use std::{fs, path::Path};
use windows::Win32::System::Registry::HKEY_CURRENT_USER;

const FOLDERS: [&str; 8] = [r"\steamapps\common\", r"\epic games\", r"\riot games\", r"\xboxgames\", r"\ea games\", r"\ubisoft game launcher\games\", r"\gog games\", r"\gog galaxy\games\"];

pub struct Installed { pub name: String, pub folder: String, pub exe: String, pub store: &'static str }

pub fn is_game_path(path: &str, installed: &[Installed]) -> bool {
    let p = path.to_lowercase();
    !p.contains(r"\launcher\") && !p.contains(r"\wallpaper_engine\") && (FOLDERS.iter().any(|f| p.contains(f)) || find(&p, installed).is_some())
}
pub fn find<'a>(path: &str, installed: &'a [Installed]) -> Option<&'a Installed> {
    let p = path.to_lowercase();
    installed.iter().find(|g| p.strip_prefix(&g.folder.to_lowercase()).is_some_and(|r| r.starts_with('\\')))
}

pub fn installed() -> Vec<Installed> {
    let mut v = epic(Path::new(&std::env::var("ProgramData").unwrap_or_default()).join(r"Epic\EpicGamesLauncher\Data\Manifests").as_path());
    if let Some(s) = win::reg_read(HKEY_CURRENT_USER, r"Software\Valve\Steam", "SteamPath") { v.extend(steam(&s.replace('/', r"\"))) }
    // Epic's own list can be missing, so also look for its games by folder.
    for root in ["ProgramFiles", "ProgramFiles(x86)"].iter().filter_map(|k| std::env::var(k).ok()) {
        for d in fs::read_dir(format!(r"{root}\Epic Games")).into_iter().flatten().flatten().filter(|d| d.path().join(".egstore").exists()) {
            let folder = d.path().display().to_string();
            if v.iter().any(|g| g.folder.eq_ignore_ascii_case(&folder)) { continue }
            v.push(Installed { name: d.file_name().to_string_lossy().into(), folder, exe: String::new(), store: "Epic Games" });
        }
    }
    v.retain(|g| !g.folder.to_lowercase().ends_with("wallpaper_engine"));
    for g in v.iter_mut().filter(|g| !Path::new(&g.exe).is_file()) { g.exe = main_exe(&g.folder) }
    v.sort_by_key(|g| g.name.to_lowercase());
    v
}

/// The biggest program in a game's usual places is nearly always the game itself.
fn main_exe(folder: &str) -> String {
    let mut dirs = vec![Path::new(folder).to_path_buf()];
    dirs.extend(fs::read_dir(folder).into_iter().flatten().flatten().map(|d| d.path().join(r"Binaries\Win64")));
    dirs.iter().flat_map(|d| fs::read_dir(d).into_iter().flatten().flatten())
        .filter(|f| f.path().extension().is_some_and(|e| e.eq_ignore_ascii_case("exe")))
        .filter(|f| { let n = f.file_name().to_string_lossy().to_lowercase(); !["crash", "protected", "_eac", "setup", "install", "unins", "launcher"].iter().any(|w| n.contains(w)) })
        .max_by_key(|f| f.metadata().map(|m| m.len()).unwrap_or(0))
        .map(|f| f.path().display().to_string()).unwrap_or_default()
}

fn epic(dir: &Path) -> Vec<Installed> {
    fs::read_dir(dir).into_iter().flatten().flatten()
        .filter(|f| f.path().extension().is_some_and(|e| e == "item"))
        .filter_map(|f| {
            let j: serde_json::Value = serde_json::from_str(&fs::read_to_string(f.path()).ok()?).ok()?;
            let s = |k: &str| j[k].as_str().unwrap_or("").to_string();
            let game = j["AppCategories"].as_array().is_some_and(|a| a.iter().any(|c| c == "games")) && !j["AppCategories"].as_array().is_some_and(|a| a.iter().any(|c| c == "addons"));
            let folder = s("InstallLocation").replace('/', r"\").trim_end_matches('\\').to_string();
            (game && folder.len() > 3 && Path::new(&folder).exists()).then(|| Installed { name: s("DisplayName"), exe: format!(r"{folder}\{}", s("LaunchExecutable").replace('/', r"\")), folder, store: "Epic Games" })
        }).collect()
}

/// The value in a Steam `"key"  "value"` line.
fn vdf<'a>(line: &'a str, key: &str) -> Option<&'a str> {
    let q: Vec<&str> = line.split('"').collect();
    (q.len() >= 4 && q[1] == key).then(|| q[3])
}
fn steam(root: &str) -> Vec<Installed> {
    let text = fs::read_to_string(format!(r"{root}\steamapps\libraryfolders.vdf")).unwrap_or_default();
    let mut v = vec![];
    for lib in text.lines().filter_map(|l| vdf(l, "path")).map(|p| p.replace(r"\\", r"\")) {
        for f in fs::read_dir(format!(r"{lib}\steamapps")).into_iter().flatten().flatten() {
            if f.path().extension().is_none_or(|e| e != "acf") { continue }
            let t = fs::read_to_string(f.path()).unwrap_or_default();
            let get = |k| t.lines().find_map(|l| vdf(l, k)).unwrap_or("").to_string();
            let (name, dir) = (get("name"), get("installdir"));
            if name.is_empty() || dir.is_empty() || name.contains("Redistributable") { continue }
            v.push(Installed { name, folder: format!(r"{lib}\steamapps\common\{dir}"), exe: String::new(), store: "Steam" });
        }
    }
    v
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn paths() {
        let i = [Installed { name: "Fortnite".into(), folder: r"D:\Play\Fortnite".into(), exe: String::new(), store: "Epic Games" }];
        assert!(is_game_path(r"C:\Program Files\Epic Games\Fortnite\FortniteGame\Binaries\Win64\FortniteClient-Win64-Shipping.exe", &[]));
        assert!(!is_game_path(r"C:\Program Files (x86)\Epic Games\Launcher\Portal\Binaries\Win64\EpicGamesLauncher.exe", &[]));
        assert!(is_game_path(r"d:\play\fortnite\x.exe", &i));
        assert!(!is_game_path(r"D:\Play\FortniteTracker\x.exe", &i));
        assert!(!is_game_path(r"C:\Windows\explorer.exe", &i));
        assert!(!is_game_path(r"C:\Steam\steamapps\common\wallpaper_engine\ui32.exe", &[]));
    }
    #[test] fn steam_lines() { assert_eq!(vdf("\t\"path\"\t\t\"D:\\\\Steam\"", "path"), Some(r"D:\\Steam")); }
}
