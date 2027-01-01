//! Copied text, copied files and dropped files, shared with the Mac over the proven connection. See "Sharing" in "Link Bytes.md".
//! At most four file pieces are on their way without the Mac saying they are written, so pictures, keys and clicks never wait behind a video.
//! Files are read and written on threads of their own. The log never holds text, file names or paths.
use crate::link::Out;
use serde_json::{json, Value};
use shared::log;
use std::{collections::HashMap, ffi::OsString, fs::File, os::windows::fs::OpenOptionsExt, hash::{DefaultHasher, Hasher}, io::{BufWriter, Read, Write}, os::windows::ffi::{OsStrExt, OsStringExt}, path::{Path, PathBuf},
    sync::{atomic::{AtomicBool, AtomicIsize, AtomicU32, AtomicU64, Ordering::Relaxed}, mpsc::{sync_channel, Receiver, SyncSender}, Arc, Condvar, Mutex}, thread, time::{Duration, Instant}};
use windows::{core::{w, GUID, HSTRING}, Win32::{Foundation::*, Security::Cryptography::*, Storage::FileSystem::{GetDiskFreeSpaceExW, MoveFileExW, SetFileAttributesW, FILE_ATTRIBUTE_HIDDEN, FILE_ATTRIBUTE_NORMAL, MOVE_FILE_FLAGS},
    System::{Com::CoTaskMemFree, DataExchange::*, Memory::*, Ole::{CF_HDROP, CF_UNICODETEXT}}, UI::{Shell::*, WindowsAndMessaging::*}}};

pub const PIECE: usize = 262_144;
const AHEAD: usize = 4;
const MOST_FILES: usize = 1000;
const MOST_TEXT: usize = 8_000_000;
const SPARE: u64 = 1 << 30;
/// Tells the window there is something to put on the clipboard.
pub const NOTE: u32 = WM_APP + 3;
const CLIP: u8 = 0x15; const OFFER: u8 = 0x16; const ANSWER: u8 = 0x17; const DATA: u8 = 0x18; const DONE: u8 = 0x19; const STOP: u8 = 0x1a; const WRITTEN: u8 = 0x1b;

// ---------- names, the same on both computers ----------

/// A received file name, made safe ("Sharing" in "Link Bytes.md").
pub fn safe_name(n: &str) -> String {
    let n = n.rsplit(['/', '\\']).next().unwrap_or("");
    let hidden = |c: char| matches!(c as u32, 0..=0x1f | 0x7f..=0x9f | 0x200b..=0x200f | 0x202a..=0x202e | 0x2060..=0x2069 | 0xfeff);
    let s: String = n.chars().filter(|c| !hidden(*c)).map(|c| if "<>:\"|?*".contains(c) { '_' } else { c }).collect();
    let mut s = s.trim_start_matches(' ').trim_end_matches([' ', '.']).to_string();
    if s.is_empty() { s = "file".into() }
    let stem: Vec<char> = s.split('.').next().unwrap_or("").to_uppercase().chars().collect();
    let st: String = stem.iter().collect();
    if matches!(st.as_str(), "CON" | "PRN" | "AUX" | "NUL") || (stem.len() == 4 && (st.starts_with("COM") || st.starts_with("LPT")) && ('1'..='9').contains(&stem[3])) { s.insert(0, '_') }
    if s.len() > 200 {
        let cut = |t: &str, most: usize| { let mut o = String::new(); for c in t.chars() { if o.len() + c.len_utf8() > most { break } o.push(c) } o };
        s = match s.rfind('.') { Some(d) if d > 0 && s.len() - d <= 20 => { let (b, e) = s.split_at(d); cut(b, 200 - e.len()) + e } _ => cut(&s, 200) };
    }
    s
}
/// "clip.mov", "clip (2).mov", ...
pub fn numbered(n: &str, i: u32) -> String {
    if i < 2 { return n.into() }
    match n.rfind('.') { Some(d) if d > 0 => format!("{} ({i}){}", &n[..d], &n[d..]), _ => format!("{n} ({i})") }
}
fn text_out(t: &str) -> String { t.replace("\r\n", "\n") }
fn text_in(t: &str) -> String { t.replace("\r\n", "\n").replace('\n', "\r\n") }

/// SHA-256, a piece at a time.
struct Hash(BCRYPT_HASH_HANDLE);
unsafe impl Send for Hash {}
impl Hash {
    fn new() -> Option<Self> { let mut h = BCRYPT_HASH_HANDLE::default(); unsafe { BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &mut h, None, None, 0) }.ok().ok()?; Some(Hash(h)) }
    fn add(&mut self, d: &[u8]) { unsafe { let _ = BCryptHashData(self.0, d, 0); } }
    fn end(self) -> [u8; 32] { let mut o = [0; 32]; unsafe { let _ = BCryptFinishHash(self.0, &mut o, 0); } o }
}
impl Drop for Hash { fn drop(&mut self) { unsafe { let _ = BCryptDestroyHash(self.0); } } }

// ---------- state for the one connection this window has ----------

struct Outgoing { id: u32, drop: bool, files: Vec<(PathBuf, u64)>, stop: AtomicBool, started: AtomicBool }
struct Incoming { tx: SyncSender<Piece>, drop: bool }
enum Piece { Data(Vec<u8>), Done([u8; 32]) }
#[derive(Default)]
struct State { on: bool, next: u32, sending: HashMap<u32, Arc<Outgoing>>, getting: HashMap<u32, Incoming> }
static STATE: Mutex<Option<State>> = Mutex::new(None);
fn with<R>(f: impl FnOnce(&mut State) -> R) -> R { f(STATE.lock().unwrap().get_or_insert_with(State::default)) }
/// File pieces sent that the Mac hasn't confirmed yet.
static QUEUED: (Mutex<usize>, Condvar) = (Mutex::new(0), Condvar::new());
static MAIN: AtomicIsize = AtomicIsize::new(0);
static OURS: AtomicU32 = AtomicU32::new(0);
static PUT: Mutex<Vec<Put>> = Mutex::new(Vec::new());
static DROP_AT: Mutex<Option<(Instant, PathBuf)>> = Mutex::new(None);
/// Windows reports one copy as two changes, so the same copy within a moment isn't sent twice.
static LAST: Mutex<Option<(Instant, u64)>> = Mutex::new(None);
fn again(what: &impl std::hash::Hash) -> bool {
    let mut h = DefaultHasher::new(); what.hash(&mut h); let (now, sig) = (Instant::now(), h.finish());
    let mut l = LAST.lock().unwrap(); let same = l.is_some_and(|(t, s)| s == sig && now - t < Duration::from_millis(1500)); *l = Some((now, sig)); same
}
static MOVED: AtomicU64 = AtomicU64::new(0);
static TOTAL: AtomicU64 = AtomicU64::new(0);
static ACTIVE: AtomicU32 = AtomicU32::new(0);
/// One transfer on its way, for the progress on the taskbar.
struct Busy;
impl Busy { fn new() -> Self { ACTIVE.fetch_add(1, Relaxed); note(); Busy } }
impl Drop for Busy { fn drop(&mut self) { if ACTIVE.fetch_sub(1, Relaxed) == 1 { MOVED.store(0, Relaxed); TOTAL.store(0, Relaxed) } } }
/// Bytes moved and bytes in all, while files are on their way.
pub fn progress() -> Option<(u64, u64)> { (ACTIVE.load(Relaxed) > 0).then(|| (MOVED.load(Relaxed), TOTAL.load(Relaxed).max(1))) }
enum Put { Text(String), Files(Vec<PathBuf>, u32) }

fn send(kind: u8, d: Vec<u8>) { crate::side::send(Out::Share(kind, d)) }
fn answer(id: u32, go: bool) { send(ANSWER, json!({ "id": id, "go": go }).to_string().into_bytes()) }
fn note() { unsafe { let _ = PostMessageW(Some(HWND(MAIN.load(Relaxed) as *mut _)), NOTE, WPARAM(0), LPARAM(0)); } }

/// A proven connection started.
pub fn begin() { with(|s| *s = State { on: true, ..Default::default() }); *QUEUED.0.lock().unwrap() = 0 }
/// It ended: everything on its way stops and unfinished files are removed.
pub fn ended() {
    with(|s| { for o in s.sending.values() { o.stop.store(true, Relaxed) } *s = State::default() }); // dropping the senders ends the writers
    *QUEUED.0.lock().unwrap() = 0; QUEUED.1.notify_all();
}
/// The Mac wrote one file piece.
fn written() { let mut q = QUEUED.0.lock().unwrap(); *q = q.saturating_sub(1); QUEUED.1.notify_all() }

/// A newer copy on either computer replaces copies still on their way.
fn stop_copies(s: &mut State) {
    s.sending.retain(|id, o| { if o.drop { return true } o.stop.store(true, Relaxed); send(STOP, id.to_be_bytes().to_vec()); false });
    s.getting.retain(|id, i| { if i.drop { return true } answer(*id, false); false });
}

// ---------- folders ----------

fn known(id: &GUID) -> Option<PathBuf> {
    unsafe { let p = SHGetKnownFolderPath(id, KNOWN_FOLDER_FLAG(0), None).ok()?; let s = p.to_string().ok(); CoTaskMemFree(Some(p.0 as _)); s.map(PathBuf::from) }
}
fn downloads() -> PathBuf {
    if crate::trial() { if let Some(f) = TRIAL_FOLDER.lock().unwrap().clone() { return f.join("Downloads") } }
    known(&FOLDERID_Downloads).unwrap_or_else(|| std::env::temp_dir())
}
pub static TRIAL_FOLDER: Mutex<Option<PathBuf>> = Mutex::new(None);
fn free(p: &Path) -> u64 { let mut n = 0u64; unsafe { let _ = GetDiskFreeSpaceExW(&HSTRING::from(p.as_os_str()), Some(&mut n), None, None); } n }
fn wide(p: &Path) -> Vec<u16> { p.as_os_str().encode_wide().chain([0]).collect() }

/// Letting go of the button: true when that was outside both Mac windows. Remembers where, in case the Mac drops files there.
pub fn outside() -> bool {
    unsafe {
        let mut p = POINT::default(); if GetCursorPos(&mut p).is_err() { return false }
        let c = shared::win::class(GetAncestor(WindowFromPoint(p), GA_ROOT));
        if c == crate::side::class() { return false }
        let place = if (c == "Progman" || c == "WorkerW") && !crate::trial() { known(&FOLDERID_Desktop) } else { None };
        *DROP_AT.lock().unwrap() = Some((Instant::now(), place.unwrap_or_else(downloads)));
        true
    }
}

// ---------- the clipboard, on the window's thread ----------

pub fn watch(h: HWND) { MAIN.store(h.0 as isize, Relaxed); unsafe { let _ = AddClipboardFormatListener(h); DragAcceptFiles(h, true); } }

unsafe fn open(h: HWND) -> bool { for _ in 0..10 { if OpenClipboard(Some(h)).is_ok() { return true } thread::sleep(Duration::from_millis(15)) } false } // someone else may hold it a moment

pub unsafe fn dropped(d: HDROP) -> Vec<PathBuf> {
    (0..DragQueryFileW(d, u32::MAX, None)).filter_map(|i| {
        let mut b = vec![0u16; DragQueryFileW(d, i, None) as usize + 1];
        let n = DragQueryFileW(d, i, Some(&mut b)) as usize; (n > 0).then(|| PathBuf::from(OsString::from_wide(&b[..n])))
    }).collect()
}

/// The clipboard changed. Only what the person copied goes to the Mac, and never what came from it.
pub fn copied(h: HWND) {
    if !with(|s| s.on) || unsafe { GetClipboardSequenceNumber() } == OURS.load(Relaxed) { return }
    enum Got { Text(String), Files(Vec<PathBuf>) }
    let got = unsafe {
        if !open(h) { return }
        let private = RegisterClipboardFormatW(w!("ExcludeClipboardContentFromMonitorProcessing"));
        let got = if private != 0 && IsClipboardFormatAvailable(private).is_ok() { log("Sharing: a private copy was not sent"); None }
        else if IsClipboardFormatAvailable(CF_HDROP.0 as u32).is_ok() { GetClipboardData(CF_HDROP.0 as u32).ok().map(|d| Got::Files(dropped(HDROP(d.0)))) }
        else if IsClipboardFormatAvailable(CF_UNICODETEXT.0 as u32).is_ok() {
            GetClipboardData(CF_UNICODETEXT.0 as u32).ok().and_then(|d| {
                let g = HGLOBAL(d.0); let p = GlobalLock(g) as *const u16; if p.is_null() { return None }
                let all = std::slice::from_raw_parts(p, GlobalSize(g) / 2); let end = all.iter().position(|c| *c == 0).unwrap_or(all.len());
                let t = String::from_utf16_lossy(&all[..end]); let _ = GlobalUnlock(g); Some(Got::Text(t))
            })
        } else { None };
        let _ = CloseClipboard(); got
    };
    match got {
        Some(Got::Text(t)) => {
            let t = text_out(&t);
            if t.len() > MOST_TEXT { log(&format!("Sharing: copied text too long to send ({} bytes)", t.len())); return }
            if again(&t) { return }
            with(stop_copies); send(CLIP, t.into_bytes());
        }
        Some(Got::Files(p)) if !p.is_empty() && !again(&p) => { thread::spawn(move || offer(p, false)); }
        _ => {}
    }
}

unsafe fn set(h: HWND, format: u32, bytes: &[u8]) -> bool {
    if !open(h) { return false }
    let ok = EmptyClipboard().is_ok() && GlobalAlloc(GMEM_MOVEABLE, bytes.len()).is_ok_and(|g| {
        let p = GlobalLock(g) as *mut u8; if p.is_null() { let _ = GlobalFree(Some(g)); return false }
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), p, bytes.len()); let _ = GlobalUnlock(g);
        SetClipboardData(format, Some(HANDLE(g.0))).is_ok() || { let _ = GlobalFree(Some(g)); false }
    });
    let _ = CloseClipboard(); OURS.store(GetClipboardSequenceNumber(), Relaxed); ok
}
/// Puts what came from the Mac on this PC's clipboard. On the window's thread.
pub fn put(h: HWND) {
    let all = std::mem::take(&mut *PUT.lock().unwrap());
    for p in all {
        unsafe {
            match p {
                Put::Text(t) => { let b: Vec<u8> = t.encode_utf16().chain([0]).flat_map(u16::to_le_bytes).collect(); if !set(h, CF_UNICODETEXT.0 as u32, &b) { log("Sharing: the clipboard couldn't be set") } }
                // After a copy, paste puts the files where you want, as long as nothing newer was copied meanwhile.
                Put::Files(files, seq) if GetClipboardSequenceNumber() == seq => {
                    let mut b = vec![20u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0]; // DROPFILES: names start at 20, wide
                    for f in &files { b.extend(wide(f).iter().flat_map(|c| c.to_le_bytes())) }
                    b.extend([0, 0]);
                    if !set(h, CF_HDROP.0 as u32, &b) { log("Sharing: the clipboard couldn't be set") }
                }
                Put::Files(..) => {}
            }
        }
    }
}

// ---------- sending files ----------

/// Offers files the person copied or dropped. Folders are left out.
pub fn offer(paths: Vec<PathBuf>, drop: bool) {
    let skipped = paths.len();
    let files: Vec<(PathBuf, u64)> = paths.into_iter().take(MOST_FILES).filter_map(|p| { let m = std::fs::metadata(&p).ok()?; m.is_file().then(|| (p, m.len())) }).collect();
    if skipped > files.len() { log(&format!("Sharing: {} folders or unreadable items left out", skipped - files.len())) }
    if files.is_empty() { return }
    with(|s| {
        if !s.on { return }
        if !drop { stop_copies(s) }
        s.next = s.next.wrapping_add(1).max(1);
        let id = s.next;
        let list: Vec<Value> = files.iter().map(|(p, n)| json!({ "name": p.file_name().map(|f| f.to_string_lossy().into_owned()).unwrap_or_default(), "size": n })).collect();
        log(&format!("Sharing: offered {} files, {} bytes{}", files.len(), files.iter().map(|f| f.1).sum::<u64>(), if drop { ", dropped" } else { "" }));
        s.sending.insert(id, Arc::new(Outgoing { id, drop, files, stop: AtomicBool::new(false), started: AtomicBool::new(false) }));
        send(OFFER, json!({ "id": id, "drop": drop, "files": list }).to_string().into_bytes());
    })
}

fn room(o: &Outgoing) -> bool {
    let mut q = QUEUED.0.lock().unwrap();
    while *q >= AHEAD { if o.stop.load(Relaxed) { return false } q = QUEUED.1.wait_timeout(q, Duration::from_millis(200)).unwrap().0 }
    *q += 1; !o.stop.load(Relaxed)
}

fn send_files(o: Arc<Outgoing>) {
    let total: u64 = o.files.iter().map(|f| f.1).sum();
    TOTAL.fetch_add(total, Relaxed); let _busy = Busy::new();
    let fault = |why: &str| { if !o.stop.swap(true, Relaxed) { log(&format!("Sharing: {why}, transfer stopped")); send(STOP, o.id.to_be_bytes().to_vec()); with(|s| { s.sending.remove(&o.id); }) } };
    let mut buf = vec![0u8; PIECE];
    for (path, size) in &o.files {
        let (Ok(mut f), Some(mut h)) = (File::open(path), Hash::new()) else { return fault("a file couldn't be read") };
        let mut left = *size;
        while left > 0 {
            let n = left.min(PIECE as u64) as usize;
            if f.read_exact(&mut buf[..n]).is_err() { return fault("a file changed or couldn't be read") }
            h.add(&buf[..n]);
            if !room(&o) { return }
            let mut m = Vec::with_capacity(n + 4); m.extend(o.id.to_be_bytes()); m.extend(&buf[..n]);
            send(DATA, m);
            left -= n as u64; MOVED.fetch_add(n as u64, Relaxed);
        }
        if f.read(&mut [0u8; 1]).is_ok_and(|n| n > 0) { return fault("a file changed") } // it grew since the offer
        if o.stop.load(Relaxed) { return }
        send(DONE, [&o.id.to_be_bytes()[..], &h.end()].concat());
    }
    with(|s| { s.sending.remove(&o.id); });
    log(&format!("Sharing: sent {} files", o.files.len()));
}

// ---------- receiving files ----------

fn place(folder: &Path, name: &str, temp: &Path) -> Option<PathBuf> {
    let name = safe_name(name);
    (1..10_000).find_map(|i| {
        let to = folder.join(numbered(&name, i));
        // Never over an existing file: without the replace flag, Windows refuses.
        unsafe { MoveFileExW(&HSTRING::from(temp.as_os_str()), &HSTRING::from(to.as_os_str()), MOVE_FILE_FLAGS(0)) }.is_ok().then_some(to)
    })
}

fn receive(id: u32, drop: bool, files: Vec<(String, u64)>, folder: PathBuf, seq: u32, rx: Receiver<Piece>) {
    let (mut saved, _busy) = (vec![], Busy::new());
    for (name, size) in files {
        let temp = folder.join(format!(".{}.sidescreens-part", random()));
        let gone = |temp: &Path| { let _ = std::fs::remove_file(temp); };
        let fault = |temp: &Path| { gone(temp); if with(|s| s.getting.remove(&id).is_some()) { log("Sharing: a file didn't arrive whole, transfer stopped"); answer(id, false) } };
        let (Ok(f), Some(mut h)) = (std::fs::OpenOptions::new().write(true).create_new(true).attributes(FILE_ATTRIBUTE_HIDDEN.0).open(&temp), Hash::new()) else { return fault(&temp) };
        let (mut out, mut got) = (BufWriter::with_capacity(1 << 20, f), 0u64);
        let sum = loop {
            match rx.recv() {
                Ok(Piece::Data(d)) => {
                    if got + d.len() as u64 > size || out.write_all(&d).is_err() { drop_file(out); return fault(&temp) }
                    h.add(&d); got += d.len() as u64; MOVED.fetch_add(d.len() as u64, Relaxed); send(WRITTEN, id.to_be_bytes().to_vec());
                }
                Ok(Piece::Done(x)) => break x,
                Err(_) => { drop_file(out); return gone(&temp) } // stopped, or the connection ended
            }
        };
        if got != size || h.end() != sum || out.into_inner().map(|f| f.sync_all()).is_err() { return fault(&temp) }
        let Some(to) = place(&folder, &name, &temp) else { return fault(&temp) };
        unsafe { let _ = SetFileAttributesW(&HSTRING::from(to.as_os_str()), FILE_ATTRIBUTE_NORMAL); }
        saved.push(to);
    }
    if !with(|s| s.getting.remove(&id).is_some()) { return }
    log(&format!("Sharing: received {} files", saved.len()));
    if !drop { PUT.lock().unwrap().push(Put::Files(saved, seq)); note() }
}
fn random() -> String { let mut r = [0u8; 12]; unsafe { let _ = BCryptGenRandom(None, &mut r, BCRYPT_USE_SYSTEM_PREFERRED_RNG); } r.iter().map(|b| format!("{b:02x}")).collect() }
fn drop_file(w: BufWriter<File>) { let _ = w.into_parts(); }

fn offered(v: Value) {
    let Some(id) = v["id"].as_u64().and_then(|n| u32::try_from(n).ok()) else { return };
    let drop = v["drop"].as_bool().unwrap_or(false);
    let list = v["files"].as_array().cloned().unwrap_or_default();
    let files: Vec<(String, u64)> = list.iter().filter_map(|f| Some((f["name"].as_str()?.to_string(), f["size"].as_u64()?))).collect();
    let no = |why: &str| { log(&format!("Sharing: declined an offer: {why}")); answer(id, false) };
    let Some(total) = files.iter().try_fold(0u64, |a, f| a.checked_add(f.1)) else { return no("sizes too large") };
    if files.is_empty() || files.len() != list.len() || files.len() > MOST_FILES || with(|s| s.getting.contains_key(&id)) { return no("not a valid list") }
    let folder = if drop { DROP_AT.lock().unwrap().take().filter(|(t, _)| t.elapsed() < Duration::from_secs(30)).map(|d| d.1).unwrap_or_else(downloads) } else { downloads() };
    let _ = std::fs::create_dir_all(&folder);
    if free(&folder).saturating_sub(total) < SPARE { return no("not enough room on this PC") }
    let (tx, rx) = sync_channel(32); // at most 8 MB waits for the disk
    let seq = unsafe { GetClipboardSequenceNumber() };
    with(|s| { if !drop { stop_copies(s) } s.getting.insert(id, Incoming { tx, drop }) });
    TOTAL.fetch_add(total, Relaxed);
    log(&format!("Sharing: receiving {} files, {total} bytes{}", files.len(), if drop { ", dropped" } else { "" }));
    answer(id, true);
    thread::spawn(move || receive(id, drop, files, folder, seq, rx));
}

/// A sharing message from the Mac. On the connection's thread; only the disk writer may make it wait.
pub fn got(kind: u8, d: Vec<u8>) {
    let id = || d.get(..4).map(|b| u32::from_be_bytes(b.try_into().unwrap()));
    match kind {
        CLIP => {
            let Ok(t) = String::from_utf8(d) else { return };
            with(stop_copies); PUT.lock().unwrap().push(Put::Text(text_in(&t))); note();
            log("Sharing: received copied text");
        }
        OFFER => if let Ok(v) = serde_json::from_slice::<Value>(&d) { offered(v) },
        ANSWER => {
            let Ok(v) = serde_json::from_slice::<Value>(&d) else { return };
            let (Some(n), Some(go)) = (v["id"].as_u64(), v["go"].as_bool()) else { return };
            let Some(o) = with(|s| s.sending.get(&(n as u32)).cloned()) else { return };
            if !go { o.stop.store(true, Relaxed); with(|s| { s.sending.remove(&o.id); }); log("Sharing: the Mac declined or stopped a transfer"); return }
            if !o.started.swap(true, Relaxed) { thread::spawn(move || send_files(o)); }
        }
        DATA | DONE => {
            let Some(n) = id() else { return };
            let Some(tx) = with(|s| s.getting.get(&n).map(|i| i.tx.clone())) else { return }; // pieces still on their way after a stop
            let piece = if kind == DATA { Piece::Data(d[4..].to_vec()) } else if let Ok(h) = d[4..].try_into() { Piece::Done(h) } else { with(|s| s.getting.remove(&n)); answer(n, false); return };
            let _ = tx.send(piece);
        }
        WRITTEN => written(),
        STOP => if let Some(n) = id() { if with(|s| s.getting.remove(&n).is_some()) { log("Sharing: the Mac stopped a transfer") } },
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn names_and_numbers_match_the_written_values() {
        let v: HashMap<String, String> = serde_json::from_str(include_str!("../tests-data/link-values.json")).unwrap();
        for c in v["name_cases"].split('\n') { let (a, b) = c.split_once('\t').unwrap(); assert_eq!(safe_name(a), b, "{a:?}") }
        for c in v["numbered_cases"].split('\n') { let p: Vec<&str> = c.split('\t').collect(); assert_eq!(numbered(p[0], p[1].parse().unwrap()), p[2]) }
        assert_eq!(text_in("a\nb\r\nc"), "a\r\nb\r\nc"); assert_eq!(text_out("a\r\nb\nc"), "a\nb\nc");
    }
    #[test] fn hashes_in_pieces() { let mut h = Hash::new().unwrap(); h.add(b"hel"); h.add(b"lo"); assert_eq!(h.end(), crate::trust::hash(b"hello").unwrap()) }
}
