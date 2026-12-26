//! The paired Mac, and pairing itself. The file holds the Mac's public key and where it was last seen; nothing in it is secret, but none of it is logged.
use crate::{find::{self, Found}, secure::{self, Public}, trust::{b64, Me}};
use base64::{engine::general_purpose::STANDARD, Engine};
use shared::log;
use std::{net::{SocketAddrV4, TcpStream}, path::{Path, PathBuf}, sync::{atomic::{AtomicBool, Ordering::Relaxed}, mpsc::{channel, Receiver, Sender}, Arc}, time::{Duration, Instant}};
use windows::{core::w, Win32::{Foundation::{CloseHandle, HANDLE}, System::Threading::{CreateMutexW, ReleaseMutex, WaitForSingleObject}}};

/// This PC's key for the link.
pub fn key() -> &'static str { if crate::trial() { "Mac Side Screens trial" } else { "Mac Side Screens link" } }
const FILE: &str = "mac-link.txt";

#[derive(Clone, PartialEq, Debug)]
pub struct Known { pub id: String, pub at: Option<SocketAddrV4>, pub mac: Public, pub chip: bool }
impl Known {
    fn parse(t: &str) -> Option<Self> {
        let g = |n: &str| t.lines().filter_map(|l| l.split_once('=')).find(|(k, _)| k.trim() == n).map(|(_, v)| v.trim().to_string());
        Some(Self { id: g("id").filter(|i| find::is_id(i)).unwrap_or_default(), at: g("at").and_then(|a| find::typed(&a)), mac: STANDARD.decode(g("key")?).ok()?.try_into().ok()?, chip: g("chip")? == "yes" })
    }
    fn text(&self) -> String { format!("id={}\nat={}\nkey={}\nchip={}\n", self.id, self.at.map(|a| a.to_string()).unwrap_or_default(), b64(&self.mac), if self.chip { "yes" } else { "no" }) }
    pub fn load(folder: &Path) -> Option<Self> { Self::parse(&std::fs::read_to_string(folder.join(FILE)).ok()?) }
    /// True only when the file is really gone, not when it can't be read for a moment.
    pub fn forgotten(folder: &Path) -> bool { matches!(folder.join(FILE).try_exists(), Ok(false)) }
    /// Written beside the old one first, so a power cut can't leave half a file.
    fn save(&self, folder: &Path) -> bool {
        let new = folder.join("mac-link.new");
        std::fs::write(&new, self.text()).and_then(|_| std::fs::rename(&new, folder.join(FILE))).inspect_err(|e| log(&format!("The pairing couldn't be saved, error {:?}", e.raw_os_error()))).is_ok()
    }
    /// True when the file and the key are both gone.
    pub fn forget(folder: &Path) -> bool {
        let _one = Turn::take();
        for f in [FILE, "mac-link.new"] { let _ = std::fs::remove_file(folder.join(f)); }
        let keys = [true, false].map(|chip| Me::remove(key(), chip));
        let ok = Self::forgotten(folder) && keys == [true; 2];
        if !ok { log("The pairing couldn't be removed completely") }
        ok
    }
    /// Whether anything that may be the Mac answers. Only the window, which checks its key, decides whether it is.
    pub fn answers(&self) -> bool { self.at.is_some_and(|a| TcpStream::connect_timeout(&a.into(), Duration::from_secs(1)).is_ok()) || !self.search(None).is_empty() }
    /// Every place it may be, likeliest last. The Mac with its id comes first, but another device can claim that id, so the others count too.
    pub fn search(&self, not: Option<SocketAddrV4>) -> Vec<SocketAddrV4> {
        let mut all = find::look(Duration::from_secs(4), |f| f.iter().any(|f| f.id == self.id && Some(f.at) != not));
        all.sort_by_key(|f| (f.id == self.id, Some(f.at) != not));
        all.dedup_by_key(|f| f.at);
        all.split_off(all.len().saturating_sub(8)).into_iter().map(|f| f.at).collect()
    }
    /// Where it was when it proved who it is. Kept only if it is still the paired Mac.
    pub fn remember(&mut self, folder: &Path, at: SocketAddrV4) {
        if self.at == Some(at) { return }
        self.at = Some(at);
        let _one = Turn::take();
        if Self::load(folder).is_some_and(|k| k.mac == self.mac) { self.save(folder); }
    }
}

/// The app and its windows change the file one at a time.
struct Turn(HANDLE);
impl Turn { fn take() -> Option<Self> { unsafe { let m = CreateMutexW(None, false, w!(r"Local\MacSideScreens.Pairing")).ok()?; WaitForSingleObject(m, 5000); Some(Self(m)) } } }
impl Drop for Turn { fn drop(&mut self) { unsafe { let _ = ReleaseMutex(self.0); let _ = CloseHandle(self.0); } } }

#[derive(Clone, PartialEq, Debug)]
pub enum Step { Looking, Asking, Number(String) }
enum News { Macs(Vec<Found>), Met(Result<(Known, String), (&'static str, bool)>) }

/// Pairing, while its page is open.
pub struct Pairing { key: &'static str, folder: PathBuf, pub step: Step, pub macs: Vec<Found>, pub said: &'static str, met: Option<Known>, wrong: u8, since: Instant, stop: Arc<AtomicBool>, tx: Sender<News>, rx: Receiver<News> }
impl Drop for Pairing { fn drop(&mut self) { self.stop.store(true, Relaxed) } }
impl Pairing {
    pub fn new(folder: &Path) -> Self {
        let p = Self::quiet(folder, key());
        let (stop, tx) = (p.stop.clone(), p.tx.clone());
        std::thread::spawn(move || while !stop.load(Relaxed) {
            // A Mac gives its name only while its own pairing window is open; otherwise there is just the id.
            let all = find::look(Duration::from_secs(3), |_| stop.load(Relaxed)).into_iter().filter(|f| !f.name.is_empty() && !find::is_id(&f.name)).collect();
            if tx.send(News::Macs(all)).is_err() { break }
            std::thread::sleep(Duration::from_millis(500));
        });
        p
    }
    fn quiet(folder: &Path, key: &'static str) -> Self {
        let (tx, rx) = channel();
        Self { key, folder: folder.into(), step: Step::Looking, macs: vec![], said: "", met: None, wrong: 0, since: Instant::now(), stop: Default::default(), tx, rx }
    }
    /// True when it is time to close, as nobody has touched it for a while. The number waits six minutes, as one monitor may have to switch to the Mac and back.
    pub fn tick(&mut self) -> bool {
        while let Ok(n) = self.rx.try_recv() {
            match n {
                News::Macs(m) => self.macs = m,
                News::Met(_) if self.step != Step::Asking => {}
                News::Met(Ok((k, n))) => { (self.met, self.step, self.said, self.since) = (Some(k), Step::Number(n), "", Instant::now()) }
                News::Met(Err((e, counts))) => { self.wrong += counts as u8; (self.step, self.said, self.since) = (Step::Looking, e, Instant::now()) }
            }
        }
        if self.wrong >= 3 && self.step == Step::Looking { self.said = "That was three times, so pairing has stopped. Close this page, then start again." }
        self.since.elapsed() > Duration::from_secs(if matches!(self.step, Step::Number(_)) { 360 } else { 600 })
    }
    pub fn chip(&self) -> bool { self.met.as_ref().is_none_or(|k| k.chip) }
    /// `n` is its place in the list, and `id` has to match, as the list may have changed since it was drawn.
    pub fn pick(&mut self, n: usize, id: &str) { if let Some(f) = self.macs.get(n).filter(|f| f.id == id).cloned() { self.ask(f.at, f.id) } }
    pub fn typed(&mut self, t: &str) {
        match find::typed(t) {
            Some(a) => { let id = self.macs.iter().find(|f| f.at.ip() == a.ip()).map(|f| f.id.clone()).unwrap_or_default(); self.ask(a, id) }
            None => self.said = "That isn't an address on your home network. It looks like 192.168.1.20.",
        }
    }
    fn ask(&mut self, at: SocketAddrV4, id: String) {
        if self.step != Step::Looking || self.wrong >= 3 { return }
        (self.step, self.said, self.since) = (Step::Asking, "", Instant::now());
        let (tx, key) = (self.tx.clone(), self.key);
        std::thread::spawn(move || { let _ = tx.send(News::Met(meet(at, id, key))); });
    }
    /// The person says the numbers match. Only now is the Mac's key kept.
    pub fn yes(&mut self) -> bool {
        if !matches!(self.step, Step::Number(_)) { return false }
        let ok = self.met.take().is_some_and(|k| { let _one = Turn::take(); k.save(&self.folder) });
        if !ok { (self.step, self.said) = (Step::Looking, "The pairing couldn't be saved. Try again.") }
        ok
    }
    pub fn no(&mut self) { self.wrong += 1; (self.met, self.step, self.said, self.since) = (None, Step::Looking, "Nothing was saved. Something else may have answered, so check that you chose your Mac.", Instant::now()) }
}
fn meet(at: SocketAddrV4, id: String, key: &str) -> Result<(Known, String), (&'static str, bool)> {
    // The key first: making one in the security chip can take a while, and the Mac only waits five seconds.
    let (me, chip) = Me::kept(key, true, true).map(|m| (m, true)).or_else(|e| { log(&format!("No usable security chip, so Windows keeps the key: {}", e.code())); Me::kept(key, false, true).map(|m| (m, false)) })
        .map_err(|e| { log(&format!("This PC's key couldn't be made: {}", e.code())); ("This PC couldn't make its key. Restart it, then try again.", false) })?;
    let s = TcpStream::connect_timeout(&at.into(), Duration::from_secs(3)).map_err(|_| ("The Mac didn't answer. Check that its pairing window is open.", false))?;
    let _ = s.set_nodelay(true);
    let f = secure::pair(&s, &me).map_err(|e| { log(&format!("Pairing stopped: {:?}", e.kind())); ("Pairing didn't finish. Open the pairing window on the Mac again, then try once more.", e.kind() == secure::STRANGER) })?;
    Ok((Known { id, at: Some(at), mac: f.mac, chip }, f.number))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::secure::mac_side::{meet as mac, Met};
    use std::net::TcpListener;
    const TEST: &str = "Mac Side Screens test only";
    fn wait(p: &mut Pairing) { let t = Instant::now(); while p.step == Step::Asking && t.elapsed().as_secs() < 20 { p.tick(); std::thread::sleep(Duration::from_millis(10)) } }

    #[test] fn the_file_reads_back() {
        for (id, at) in [("0123456789abcdef0123456789abcdef", Some("192.168.0.9:41731".parse().unwrap())), ("", None)] { let k = Known { id: id.into(), at, mac: [7; 64], chip: at.is_some() }; assert_eq!(Known::parse(&k.text()), Some(k)) }
        for t in ["", "key=", "key=AAAA\nchip=yes", "id=x"] { assert_eq!(Known::parse(t), None) }
        assert_eq!(Known::parse(&Known { id: String::new(), at: None, mac: [7; 64], chip: true }.text().replace("at=", "at=8.8.8.8")).unwrap().at, None);
    }
    #[test] fn a_new_address_is_kept_unless_forgotten() {
        let folder = std::env::temp_dir().join(format!("macsides-known-{}", std::process::id())); std::fs::create_dir_all(&folder).unwrap();
        let mut k = Known { id: String::new(), at: None, mac: [7; 64], chip: false }; let at = "192.168.0.9:41731".parse().unwrap();
        k.remember(&folder, at); assert!(Known::forgotten(&folder)); k.at = None; assert!(k.save(&folder)); k.remember(&folder, at); assert_eq!(Known::load(&folder), Some(k.clone()));
        let mut other = Known { mac: [8; 64], at: None, ..k.clone() }; other.remember(&folder, "192.168.0.10:1".parse().unwrap()); assert_eq!(Known::load(&folder), Some(k)); std::fs::remove_dir_all(&folder).unwrap();
    }
    #[test] fn pairs_saves_only_on_yes_then_connects() {
        let folder = std::env::temp_dir().join(format!("macsides-test-{}", std::process::id())); std::fs::create_dir_all(&folder).unwrap();
        let l = TcpListener::bind("127.0.0.1:0").unwrap(); let at = l.local_addr().unwrap().to_string();
        let t = std::thread::spawn(move || {
            let (key, mut shown, mut pc) = (Me::new().unwrap(), vec![], [0; 64]);
            for turn in 0..4 { let (mut s, _) = l.accept().unwrap(); match mac(&mut s, &key, &pc, turn == 0) { Ok(Met::Paired(n, k)) => { pc = k; if turn > 0 { shown.push(n) } } Ok(Met::Connected { right, w, h, .. }) => assert_eq!((right, w, h), (false, 1270, 1360)), Err(e) => panic!("{e}") } }
            shown
        });
        let mut p = Pairing::quiet(&folder, TEST);
        p.typed("8.8.8.8"); assert!(p.step == Step::Looking && !p.said.is_empty());
        p.typed(&at); wait(&mut p); assert!(p.step == Step::Looking && !p.yes() && !p.said.is_empty()); // a false proof
        p.typed(&at); wait(&mut p); let Step::Number(a) = p.step.clone() else { panic!("{}", p.said) }; p.no(); assert!(Known::load(&folder).is_none() && !p.yes());
        p.typed(&at); wait(&mut p); let Step::Number(b) = p.step.clone() else { panic!("{}", p.said) }; assert!(p.yes());
        let k = Known::load(&folder).unwrap(); println!("key in the security chip: {}", k.chip);
        assert!(Me::kept(TEST, !k.chip, false).is_err());
        let me = Me::kept(TEST, k.chip, false).unwrap(); let from = Instant::now();
        let s = TcpStream::connect(k.at.unwrap()).unwrap(); secure::connect(&s, &me, &k.mac, false, 1270, 1360).unwrap(); println!("connected and proven in {:.0} ms", from.elapsed().as_secs_f32() * 1000.0);
        assert_eq!(t.join().unwrap(), [a, b]);
        drop(me); for chip in [true, false] { Me::remove(TEST, chip); assert!(Me::kept(TEST, chip, false).is_err()) }
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
