//! What both apps have in common: a tiny tray process that does the work, and a window that is its own
//! process and exists only while you look at it.
pub mod games;
pub mod setup;
pub mod tray;
pub mod view;
pub mod win;
use std::{fs, path::{Path, PathBuf}, sync::OnceLock};

pub struct Info {
    pub name: &'static str, pub version: &'static str, pub id: &'static str, pub mutex: &'static str,
    pub core: &'static str, pub view: &'static str, pub html: &'static str, pub size: (i32, i32),
}

/// `--tray` is the worker. Anything else opens the window, starting the worker first if needed.
/// `--test <folder>` uses separate settings, for trials.
pub fn run(info: &'static Info, make: tray::Make) {
    if setup::run(info) { return }
    let args: Vec<String> = std::env::args().collect();
    let test = args.iter().position(|a| a == "--test").and_then(|i| args.get(i + 1)).map(PathBuf::from);
    let folder = test.clone().unwrap_or_else(|| std::env::current_exe().ok().and_then(|p| p.parent().map(|p| p.into())).unwrap_or_default());
    let _ = LOG.set(folder.join("log.txt"));
    if args.iter().any(|a| a == "--tray") { tray::run(info, &folder, test.is_some(), make) } else { view::run(info, &folder, test.is_some()) }
}

/// This program again, as the worker or the window.
pub(crate) fn again(worker: bool, folder: &Path, test: bool) {
    let Ok(exe) = std::env::current_exe() else { return };
    let mut c = std::process::Command::new(exe);
    if worker { c.arg("--tray"); }
    if test { c.arg("--test").arg(folder); }
    if let Err(e) = c.spawn() { log(&format!("Couldn't start: {e}")) }
}

/// Written beside the real file first, so losing power halfway can't leave it empty.
pub fn save(folder: &Path, text: &str) {
    let new = folder.join("settings.new");
    if let Err(e) = fs::write(&new, text).and_then(|_| fs::rename(&new, folder.join("settings.txt"))) { log(&format!("Couldn't save settings: {e}")) }
}

pub fn log_to(folder: &Path) { let _ = LOG.set(folder.join("log.txt")); }
static LOG: OnceLock<PathBuf> = OnceLock::new();
/// A short log for faults. The Mac's address and key must never be written here.
pub fn log(text: &str) {
    use std::io::Write;
    let Some(f) = LOG.get() else { return };
    if fs::metadata(f).is_ok_and(|m| m.len() > 100_000) { let _ = fs::remove_file(f); }
    if let Ok(mut o) = fs::OpenOptions::new().create(true).append(true).open(f) {
        let t = unsafe { windows::Win32::System::SystemInformation::GetLocalTime() };
        let _ = o.write_all(format!("{}-{:02}-{:02} {:02}:{:02}:{:02} {text}\n", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond).as_bytes()); // in one piece, as two windows share the log
    }
}

/// An app that is only a tray icon.
pub fn run_tray(info: &'static Info, make: tray::Make) {
    let folder = std::env::current_exe().ok().and_then(|p| p.parent().map(|p| p.to_path_buf())).unwrap_or_default();
    let _ = LOG.set(folder.join("log.txt"));
    tray::run(info, &folder, false, make)
}
