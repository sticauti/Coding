//! Installing and removing. The app is its own installer: a copy named "... Setup" puts itself in place, for this user only,
//! so there is nothing extra to download and no administrator is needed.
use crate::{win, Info};
use std::{fs, path::{Path, PathBuf}, process::Command, time::Duration};
use windows::core::{w, Interface, Result, BOOL, GUID, HRESULT, HSTRING, PCWSTR};
use windows::Win32::{Foundation::*, System::{Com::*, LibraryLoader::*, Registry::*, Threading::*}, UI::{Controls::*, Shell::*, WindowsAndMessaging::*}};

/// Everything the apps write beside themselves. Only these are ever deleted, so a file of yours is never lost.
const CACHE: [&str; 1] = ["log.txt"];
const SETTINGS: [&str; 10] = ["settings.txt", "settings.new", "scene.bin", "scene.new", "taskbar.txt", "mac.txt", "paired.txt", "pc-public-key.txt", "mac-link.txt", "mac-link.new"];
/// For an app that keeps something elsewhere, such as a key: removes it, and says whether that worked.
pub static CLEAN: std::sync::OnceLock<fn(&Path) -> bool> = std::sync::OnceLock::new();

struct Place { dir: PathBuf, exe: PathBuf, menu: PathBuf, desktop: Option<PathBuf>, key: String, test: Option<PathBuf> }

fn known(id: &GUID) -> Option<PathBuf> {
    unsafe {
        let p = SHGetKnownFolderPath(id, KNOWN_FOLDER_FLAG(0), None).ok()?;
        let s = p.to_string().ok(); CoTaskMemFree(Some(p.0 as *const _)); s.map(PathBuf::from)
    }
}

impl Place {
    fn new(info: &Info, test: Option<PathBuf>) -> Option<Self> {
        let (n, link) = (info.name, format!("{}.lnk", info.name));
        let uninstall = r"Software\Microsoft\Windows\CurrentVersion\Uninstall";
        let dir = match &test { Some(t) => t.join(n), None => known(&FOLDERID_LocalAppData)?.join(n) };
        Some(Self {
            exe: dir.join(format!("{n}.exe")), dir,
            menu: match &test { Some(t) => t.join(&link), None => known(&FOLDERID_Programs)?.join(&link) },
            desktop: if test.is_some() { None } else { known(&FOLDERID_Desktop).map(|d| d.join(&link)) },
            key: format!(r"{uninstall}\{n}{}", if test.is_some() { " (test)" } else { "" }), test,
        })
    }
}

/// Runs the installer or the uninstaller if that is what was asked for. `--quiet` asks nothing; `--test <folder>` stays inside that folder.
pub fn run(info: &Info) -> bool {
    let args: Vec<String> = std::env::args().collect();
    let has = |a: &str| args.iter().any(|x| x == a);
    let Ok(me) = std::env::current_exe() else { return false };
    let remove = has("--uninstall");
    if !remove && !me.file_stem().is_some_and(|s| s.to_string_lossy().to_lowercase().contains("setup")) { return false }
    let test = args.iter().position(|a| a == "--test").and_then(|i| args.get(i + 1)).map(PathBuf::from);
    let Some(p) = Place::new(info, test) else { return true };
    unsafe { let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED); }
    let quiet = has("--quiet");
    let done = if remove { uninstall(info, &p, quiet) } else { install(info, &p, &me, quiet) };
    if let Err(e) = done {
        if quiet { eprintln!("{e}"); std::process::exit(1) }
        ask(info, &format!("{} couldn't be {}", info.name, if remove { "removed" } else { "installed" }), &e, "OK", None);
    }
    true
}

fn install(info: &Info, p: &Place, me: &Path, quiet: bool) -> std::result::Result<(), String> {
    let update = p.exe.exists();
    let mut boot = if update { win::runs_at_sign_in(info.name, &p.exe) } else { true };
    if !quiet {
        let (head, text, button) = if update { (format!("Update {}?", info.name), "Your settings stay as they are.", "Update") } else { (format!("Install {}?", info.name), "Only for you on this PC. No administrator needed.", "Install") };
        let Some(b) = ask(info, &head, text, button, Some(("Start with Windows", boot))) else { return Ok(()) };
        boot = b;
    }
    // Read and written rather than copied, so Windows' "came from the internet" mark doesn't follow it to every start.
    let bytes = fs::read(me).map_err(|e| format!("The installer couldn't be read. {e}"))?;
    if p.test.is_none() { close(info)?; }
    fs::create_dir_all(&p.dir).map_err(|e| format!("The folder couldn't be made. {e}"))?;
    let new = p.dir.join("update.new");
    fs::write(&new, &bytes).and_then(|_| again(|| fs::rename(&new, &p.exe))).map_err(|e| { let _ = fs::remove_file(&new); format!("Close {} and try again. {e}", info.name) })?;
    link(&p.menu, &p.exe).map_err(|e| format!("The Start menu entry couldn't be made. {}", e.message()))?;
    let (exe, dir) = (p.exe.display().to_string(), p.dir.display().to_string());
    let test = p.test.as_ref().map(|t| format!(" --test \"{}\"", t.display())).unwrap_or_default();
    for (k, v) in [("DisplayName", info.name), ("DisplayVersion", info.version), ("DisplayIcon", &exe), ("InstallLocation", &dir), ("UninstallString", &format!("\"{exe}\" --uninstall{test}")), ("QuietUninstallString", &format!("\"{exe}\" --uninstall --quiet{test}"))] { win::reg_text(&p.key, k, v); }
    for (k, v) in [("NoModify", 1), ("NoRepair", 1), ("EstimatedSize", bytes.len() as u32 / 1024)] { win::reg_number(&p.key, k, v); }
    if p.test.is_none() {
        win::run_at_sign_in(info.name, &p.exe, boot);
        Command::new(&p.exe).spawn().map_err(|e| format!("It is installed but didn't start. {e}"))?;
    }
    Ok(())
}

fn uninstall(info: &Info, p: &Place, quiet: bool) -> std::result::Result<(), String> {
    let mut keep = false;
    if !quiet { match ask(info, &format!("Remove {}?", info.name), "It stops now and won't start with Windows any more.", "Remove", Some(("Keep my settings", false))) { Some(k) => keep = k, None => return Ok(()) } }
    if p.test.is_none() { close(info)?; win::run_at_sign_in(info.name, &p.exe, false); }
    // A running program can't be deleted, but it can be moved out of its folder first.
    let old = std::env::temp_dir().join(format!("removed-{}.tmp", std::process::id()));
    if p.exe.exists() { again(|| fs::rename(&p.exe, &old)).map_err(|e| format!("Close {} and try again. {e}", info.name))?; }
    let cache = p.dir.join("Window data");
    if cache.is_dir() { let _ = again(|| fs::remove_dir_all(&cache)); }
    let clean = keep || CLEAN.get().is_none_or(|f| f(&p.dir));
    for f in CACHE.iter().chain(if keep { &[][..] } else { &SETTINGS[..] }) { let _ = fs::remove_file(p.dir.join(f)); }
    let _ = fs::remove_dir(&p.dir); // only if nothing is left in it
    let _ = fs::remove_file(&p.menu);
    if let Some(d) = p.desktop.as_ref().filter(|d| target(d).is_some_and(|t| t.eq_ignore_ascii_case(&p.exe.display().to_string()))) { let _ = fs::remove_file(d); }
    unsafe { let _ = RegDeleteTreeW(HKEY_CURRENT_USER, &HSTRING::from(&p.key)); }
    if !quiet { ask(info, &format!("{} is removed", info.name), if keep { "Your settings are kept for next time." } else if !clean { "Windows still holds its pairing key, which is no use without the app." } else { "Nothing of it is left on this PC." }, "OK", None); }
    use std::os::windows::process::CommandExt;
    let _ = Command::new("cmd").raw_arg(format!("/c ping -n 3 127.0.0.1 >nul & del \"{}\"", old.display())).creation_flags(CREATE_NO_WINDOW.0).spawn();
    Ok(())
}

/// Something may hold a file for a moment after it closes.
fn again(f: impl Fn() -> std::io::Result<()>) -> std::io::Result<()> {
    for _ in 0..30 { if f().is_ok() { return Ok(()) } std::thread::sleep(Duration::from_millis(100)) }
    f()
}

/// Asks the running copy to quit the normal way, so it puts everything back first, and waits for it.
fn close(info: &Info) -> std::result::Result<(), String> {
    for class in [info.core, info.view] {
        unsafe {
            let Ok(h) = FindWindowW(&HSTRING::from(class), None) else { continue };
            let p = OpenProcess(PROCESS_SYNCHRONIZE, false, win::pid(h));
            win::close(h);
            let Ok(p) = p else { continue };
            let gone = WaitForSingleObject(p, 10_000) == WAIT_OBJECT_0;
            let _ = CloseHandle(p);
            if !gone { return Err(format!("{} is still closing. Try again in a moment.", info.name)) }
        }
    }
    Ok(())
}

fn link(at: &Path, exe: &Path) -> Result<()> {
    unsafe {
        let l: IShellLinkW = CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER)?;
        l.SetPath(&HSTRING::from(exe))?;
        if let Some(d) = exe.parent() { l.SetWorkingDirectory(&HSTRING::from(d))? }
        l.cast::<IPersistFile>()?.Save(&HSTRING::from(at), true)
    }
}
fn target(at: &Path) -> Option<String> {
    unsafe {
        let l: IShellLinkW = CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER).ok()?;
        l.cast::<IPersistFile>().ok()?.Load(&HSTRING::from(at), STGM_READ).ok()?;
        let mut b = [0u16; 1024]; l.GetPath(&mut b, std::ptr::null_mut(), 0).ok()?;
        Some(String::from_utf16_lossy(&b[..b.iter().position(|c| *c == 0)?]))
    }
}

/// Windows' own dialog, with the app's icon. Returns the tick box, or nothing if you cancelled.
fn ask(info: &Info, head: &str, text: &str, button: &str, tick: Option<(&str, bool)>) -> Option<bool> {
    type Show = unsafe extern "system" fn(*const TASKDIALOGCONFIG, *mut i32, *mut i32, *mut BOOL) -> HRESULT;
    let h = |s: &str| HSTRING::from(s);
    let (title, head, text, button, box_text) = (h(info.name), h(head), h(text), h(button), h(tick.map_or("", |t| t.0)));
    unsafe {
        let buttons = [TASKDIALOG_BUTTON { nButtonID: 100, pszButtonText: PCWSTR(button.as_ptr()) }];
        let mut c = TASKDIALOGCONFIG { cbSize: size_of::<TASKDIALOGCONFIG>() as u32, dwFlags: TDF_ALLOW_DIALOG_CANCELLATION | TDF_SIZE_TO_CONTENT, cButtons: 1, pButtons: buttons.as_ptr(), nDefaultButton: 100,
            pszWindowTitle: PCWSTR(title.as_ptr()), pszMainInstruction: PCWSTR(head.as_ptr()), pszContent: PCWSTR(text.as_ptr()), ..Default::default() };
        if let Ok(i) = GetModuleHandleW(None) { c.hInstance = i.into(); }
        c.Anonymous1.pszMainIcon = PCWSTR(1 as *const u16);
        if let Some((_, on)) = tick { c.pszVerificationText = PCWSTR(box_text.as_ptr()); c.dwCommonButtons = TDCBF_CANCEL_BUTTON; if on { c.dwFlags = TDF_ALLOW_DIALOG_CANCELLATION | TDF_SIZE_TO_CONTENT | TDF_VERIFICATION_FLAG_CHECKED } }
        // Looked up while running, as only the newer version of this library has it.
        let f = LoadLibraryW(w!("comctl32.dll")).ok().and_then(|l| GetProcAddress(l, windows::core::s!("TaskDialogIndirect")));
        if let Some(f) = f {
            let f: Show = std::mem::transmute(f);
            let (mut pressed, mut on) = (0, BOOL(0));
            if f(&c, &mut pressed, std::ptr::null_mut(), &mut on).is_ok() { return (pressed == 100).then_some(on.as_bool()) }
        }
        let both = HSTRING::from(format!("{head}\n\n{text}"));
        (MessageBoxW(None, &both, &title, if tick.is_some() { MB_OKCANCEL } else { MB_OK }) == IDOK).then_some(tick.is_some_and(|t| t.1))
    }
}
