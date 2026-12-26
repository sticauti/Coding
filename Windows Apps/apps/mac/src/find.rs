//! Finds Macs on the home network with Windows' own Bonjour support. It only asks while you pair or connect, and never announces this PC.
//! Whatever is found is a hint. Only the Mac's key decides whether it is the right one.
use std::{ffi::c_void, net::{Ipv4Addr, SocketAddrV4}, sync::Mutex, time::{Duration, Instant}};
use windows::{core::{w, PCWSTR, PWSTR}, Win32::NetworkManagement::Dns::*};

pub const PORT: u16 = 41731;
const MOST: usize = 64; // answers looked at, in case something on the network sends rubbish

#[derive(Clone, PartialEq, Debug)]
pub struct Found { pub name: String, pub id: String, pub at: SocketAddrV4 }

struct Seen { full: String, asked: bool, found: Option<Found> }
/// What Windows was handed for one question. It uses this until the question ends, and an unanswered one never ends by itself, so it is cancelled
/// and only let go of well after Windows has said it is over.
struct Asked { n: usize, name: Vec<u16>, stop: DNS_SERVICE_CANCEL, over: Option<Instant> }
unsafe impl Send for Asked {}
static SEEN: Mutex<Vec<Seen>> = Mutex::new(vec![]);
static ONE: Mutex<()> = Mutex::new(());
static ASKED: Mutex<Vec<Box<Asked>>> = Mutex::new(vec![]);

/// Home networks and this PC itself, nothing else.
pub fn allowed(a: &Ipv4Addr) -> bool { a.is_private() || a.is_link_local() || a.is_loopback() }
/// What you type: an address, with a port if it isn't the usual one.
pub fn typed(t: &str) -> Option<SocketAddrV4> {
    let t = t.trim();
    let a = t.parse().ok().or_else(|| t.parse().ok().map(|a| SocketAddrV4::new(a, PORT)))?;
    (allowed(a.ip()) && a.port() != 0).then_some(a)
}
pub fn is_id(t: &str) -> bool { t.len() == 32 && t.bytes().all(|b| b.is_ascii_hexdigit()) }

unsafe fn text(p: PWSTR) -> String { if p.is_null() { String::new() } else { String::from_utf16_lossy(p.as_wide()) } }
fn ask(name: &str) {
    let mut all = ASKED.lock().unwrap();
    all.retain(|a| a.over.is_none_or(|t| t.elapsed() < Duration::from_secs(10)));
    static N: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(1);
    let n = N.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    all.push(Box::new(Asked { n, name: name.encode_utf16().chain([0]).collect(), stop: DNS_SERVICE_CANCEL::default(), over: None }));
    let a = all.last_mut().unwrap();
    let q = DNS_SERVICE_RESOLVE_REQUEST { Version: DNS_QUERY_REQUEST_VERSION1.0, InterfaceIndex: 0, QueryName: PWSTR(a.name.as_mut_ptr()), pResolveCompletionCallback: Some(resolved), pQueryContext: n as *mut c_void };
    if unsafe { DnsServiceResolve(&q, &mut a.stop) } != 9506 { a.over = Some(Instant::now()) }
}
/// Ends every question still open. Windows then calls back once more for each.
fn stop_asking() {
    // Not while holding the list, as Windows may call back at once.
    let open: Vec<DNS_SERVICE_CANCEL> = ASKED.lock().unwrap().iter().filter(|a| a.over.is_none()).map(|a| a.stop).collect();
    for c in &open { unsafe { DnsServiceResolveCancel(c); } }
}

unsafe extern "system" fn browsed(_: u32, _: *const c_void, list: *const DNS_RECORDW) {
    let mut r = list;
    while let Some(x) = r.as_ref() {
        if x.wType == DNS_TYPE_PTR.0 && x.dwTtl != 0 {
            let full = text(x.Data.PTR.pNameHost);
            let mut s = SEEN.lock().unwrap();
            if s.len() < MOST && !full.is_empty() && !s.iter().any(|s| s.full == full) { s.push(Seen { full, asked: false, found: None }) }
        }
        r = x.pNext;
    }
    if !list.is_null() { DnsFree(Some(list as *const c_void), DnsFreeRecordList) }
}
unsafe extern "system" fn resolved(_: u32, n: *const c_void, i: *const DNS_SERVICE_INSTANCE) {
    if let Some(a) = ASKED.lock().unwrap().iter_mut().find(|a| a.n == n as usize) { a.over = Some(Instant::now()) }
    let Some(x) = i.as_ref() else { return };
    let full = text(x.pszInstanceName);
    let (mut id, mut version) = (String::new(), String::new());
    if !x.keys.is_null() && !x.values.is_null() {
        for n in 0..x.dwPropertyCount.min(16) as usize {
            match text(*x.keys.add(n)).as_str() { "id" => id = text(*x.values.add(n)), "v" => version = text(*x.values.add(n)), _ => {} }
        }
    }
    let ip = x.ip4Address.as_ref().map(|a| Ipv4Addr::from(a.to_ne_bytes()));
    let port = x.wPort;
    DnsServiceFreeInstance(i);
    let Some(ip) = ip.filter(|a| allowed(a) && !a.is_loopback()) else { return };
    if port == 0 || (cfg!(not(test)) && (version != "1" || !is_id(&id))) { return }
    let mut s = SEEN.lock().unwrap();
    if let Some(s) = s.iter_mut().find(|s| s.full.eq_ignore_ascii_case(&full)) { s.found = Some(Found { name: label(&s.full), id: id.to_ascii_lowercase(), at: SocketAddrV4::new(ip, port) }) }
}
/// Characters that can hide or reorder text.
pub fn odd(c: char) -> bool { c.is_control() || matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2069}') }
/// The part of the name people see, kept short and without anything odd in it.
fn label(full: &str) -> String {
    let t = full.split("._").next().unwrap_or("");
    let (mut o, mut c) = (String::new(), t.chars());
    while let Some(x) = c.next() {
        let x = if x == '\\' { match c.next() { Some(x) => x, None => break } } else { x };
        if !odd(x) { o.push(x) }
        if o.chars().count() >= 40 { break }
    }
    o.trim().into()
}

/// Looks until `enough` says so or the time is up.
pub fn look(most: Duration, enough: impl Fn(&[Found]) -> bool) -> Vec<Found> { look_for(w!("_macwindow._tcp.local"), most, enough) }
fn look_for(what: PCWSTR, most: Duration, enough: impl Fn(&[Found]) -> bool) -> Vec<Found> {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    SEEN.lock().unwrap().clear();
    let (from, mut stop) = (Instant::now(), DNS_SERVICE_CANCEL::default());
    let what = DNS_SERVICE_BROWSE_REQUEST { Version: DNS_QUERY_REQUEST_VERSION1.0, InterfaceIndex: 0, QueryName: what, Anonymous: DNS_SERVICE_BROWSE_REQUEST_0 { pBrowseCallback: Some(browsed) }, pQueryContext: std::ptr::null_mut() };
    let r = unsafe { DnsServiceBrowse(&what, &mut stop) };
    if r != 9506 { // 9506: under way
        static LAST: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(0);
        if LAST.swap(r, std::sync::atomic::Ordering::Relaxed) != r { shared::log(&format!("Looking for the Mac didn't start, error {r}")) }
        std::thread::sleep(Duration::from_secs(2)); return vec![]
    }
    let all = loop {
        let (new, all): (Vec<String>, Vec<Found>) = {
            let mut s = SEEN.lock().unwrap();
            (s.iter_mut().filter_map(|s| (!std::mem::replace(&mut s.asked, true)).then(|| s.full.clone())).collect(), s.iter().filter_map(|s| s.found.clone()).collect())
        };
        for n in new { ask(&n) }
        if enough(&all) || from.elapsed() >= most { break all }
        std::thread::sleep(Duration::from_millis(50));
    };
    unsafe { DnsServiceBrowseCancel(&stop); }
    stop_asking();
    all
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn only_home_addresses() {
        assert_eq!(typed(" 192.168.0.9 "), Some("192.168.0.9:41731".parse().unwrap())); assert_eq!(typed("10.0.0.2:5000"), Some("10.0.0.2:5000".parse().unwrap()));
        for t in ["", "8.8.8.8", "100.100.0.1", "0.0.0.0", "255.255.255.255", "192.168.0.9:0", "mac", "http://192.168.0.9"] { assert_eq!(typed(t), None, "{t}") }
        assert!(is_id("0123456789abcdef0123456789abcdef") && !is_id("0123") && !is_id("z123456789abcdef0123456789abcdef"));
    }
    #[test] fn names_are_tidied() {
        assert_eq!(label("Studio\\ Mac._macwindow._tcp.local"), "Studio Mac"); assert_eq!(label("a\u{202e}b\n._x"), "ab"); assert_eq!(label(&"x".repeat(99)).len(), 40);
    }
    /// Says whether a Mac is offering to pair, without its name. Connects to nothing.
    #[test] #[ignore] fn offering() {
        for _ in 0..3 { let all = look(Duration::from_secs(4), |_| false); println!("{} seen, {} offering to pair, {} usual port", all.len(), all.iter().filter(|f| !f.name.is_empty() && !is_id(&f.name)).count(), all.iter().filter(|f| f.at.port() == PORT).count()) }
    }
    /// Names nobody has: every question ends when it is cancelled, so none pile up.
    #[test] #[ignore] fn unanswered_questions_end() {
        let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
        for n in 0..40 { ask(&format!("nobody-has-this-name-{n}._macwindow._tcp.local")) }
        let open = || ASKED.lock().unwrap().iter().filter(|a| a.over.is_none()).count();
        std::thread::sleep(Duration::from_secs(4)); println!("{} open after 4 s", open()); let from = Instant::now(); stop_asking();
        while open() > 0 && from.elapsed().as_secs() < 10 { std::thread::sleep(Duration::from_millis(5)) }
        println!("{} open {} ms after cancelling", open(), from.elapsed().as_millis()); assert_eq!(open(), 0);
        std::thread::sleep(Duration::from_secs(11)); ask("x._macwindow._tcp.local"); assert_eq!(ASKED.lock().unwrap().len(), 1); stop_asking();
    }
    /// Waits for a Mac to appear, for up to half an hour. Connects to nothing.
    #[test] #[ignore] fn wait_for_the_mac() {
        for _ in 0..90 { if !look(Duration::from_secs(4), |f| !f.is_empty()).is_empty() { println!("the Mac is there"); return } std::thread::sleep(Duration::from_secs(16)) }
        println!("no Mac after half an hour");
    }
    /// Asks the real network for a common kind of device, and says only how many answered.
    #[test] #[ignore] fn real_network() {
        for (n, what) in [("AirPlay", w!("_airplay._tcp.local")), ("Mac windows", w!("_macwindow._tcp.local"))] {
            let from = Instant::now(); let all = look_for(what, Duration::from_secs(4), |_| false);
            let s = SEEN.lock().unwrap(); println!("{n}: {} seen, {} with a home address and port, {:.1} s, ports over 1024: {}", s.len(), all.len(), from.elapsed().as_secs_f32(), all.iter().filter(|f| f.at.port() > 1024).count());
            for f in &all { let ok = std::net::TcpStream::connect_timeout(&f.at.into(), Duration::from_secs(1)).is_ok(); println!("  answers at that address and port: {ok}") }
        }
    }
}
