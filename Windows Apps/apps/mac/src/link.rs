//! The connection to the Mac, once both sides have proven who they are. The encryption itself is in secure.rs.
use crate::{known::Known, secure::{self, Way}, trust::Me};
use std::{io::{self, BufReader, Error, Write}, net::{Shutdown, SocketAddr, TcpStream}, os::windows::io::AsRawSocket, sync::mpsc::Receiver, time::Duration};
use windows::Win32::Networking::WinSock::*;

pub enum In { Text(String), Data(Vec<u8>), Ping(Vec<u8>), Share(u8, Vec<u8>) }
/// `Share` is a sharing message of that kind; `Bulk` a piece of a file, sent only when nothing else waits ahead of it in the queue.
pub enum Out { Move(String), Other(String), Pong(Vec<u8>), Share(u8, Vec<u8>), Bulk(Vec<u8>) }
/// How many messages may wait to be sent. A person can't make that many in the time a healthy connection takes.
pub const WAITING: usize = 2048;
const LONGEST_PING: usize = 125;
/// The Mac pings every four seconds, so this long without a word means it is gone or something is holding it back.
const SILENCE: Duration = Duration::from_secs(15);

pub struct Link { r: BufReader<TcpStream>, way: Way }

/// Nothing is returned until both sides have proven who they are.
pub fn secured(at: SocketAddr, me: &Me, mac: &Known, right: bool, w: u32, h: u32) -> io::Result<(Link, TcpStream, Way)> {
    let s = TcpStream::connect_timeout(&at, Duration::from_secs(2)).map_err(|e| Error::new(io::ErrorKind::NotFound, e))?;
    s.set_nodelay(true)?;
    alive(&s);
    let (out, back) = secure::connect(&s, me, &mac.mac, right, w as u16, h as u16)?;
    let r = s.try_clone()?;
    r.set_read_timeout(Some(SILENCE))?;
    Ok((Link { r: BufReader::with_capacity(256 << 10, r), way: back }, s, out))
}

/// Windows checks a silent connection itself, so a Mac that was unplugged is noticed in about ten seconds.
fn alive(s: &TcpStream) {
    let k = SOCKET(s.as_raw_socket() as usize);
    unsafe {
        setsockopt(k, SOL_SOCKET, SO_KEEPALIVE, Some(&1i32.to_ne_bytes()));
        for (o, v) in [(TCP_KEEPIDLE, 5i32), (TCP_KEEPINTVL, 1), (TCP_KEEPCNT, 5)] { setsockopt(k, IPPROTO_TCP.0, o, Some(&v.to_ne_bytes())); }
    }
}

impl Link {
    pub fn next(&mut self) -> io::Result<In> {
        loop {
            let mut b = self.way.open(&secure::frame(&mut self.r, secure::MOST)?)?;
            match b.first() {
                Some(0x10) => { b.remove(0); return Ok(In::Data(b)) }
                Some(0x11) => return Ok(In::Text(tidy(&String::from_utf8_lossy(&b[1..])))),
                Some(0x13) if b.len() > LONGEST_PING + 1 => return Err(Error::other("a ping that long isn't one")),
                Some(0x13) => { b.remove(0); return Ok(In::Ping(b)) }
                Some(&k @ 0x15..=0x1a) => { b.remove(0); return Ok(In::Share(k, b)) }
                _ => {} // something newer
            }
        }
    }
}

/// What the Mac says, short enough to show and without characters that can disguise it.
fn tidy(t: &str) -> String { t.chars().filter(|c| *c == '\n' || !crate::find::odd(*c)).take(300).collect() }

/// Sends until the connection or the window goes. Only the newest pointer position matters, so older ones are dropped.
pub fn write(mut s: TcpStream, rx: Receiver<Out>, mut way: Way) {
    let _ = s.set_write_timeout(Some(Duration::from_secs(5)));
    let mut put = |kind: u8, d: &[u8]| { let mut b = Vec::with_capacity(d.len() + 1); b.push(kind); b.extend(d); way.seal(&b).and_then(|f| s.write_all(&f)).is_ok() };
    let mut held = None;
    while let Some(m) = held.take().or_else(|| rx.recv().ok()) {
        let ok = match m {
            Out::Other(t) => put(0x12, t.as_bytes()),
            Out::Pong(d) => put(0x14, &d),
            Out::Share(k, d) => put(k, &d),
            Out::Bulk(d) => { let ok = put(0x18, &d); crate::share::written(); ok }
            Out::Move(mut t) => {
                while let Ok(m) = rx.try_recv() { if let Out::Move(new) = m { t = new } else { held = Some(m); break } }
                let ok = put(0x12, t.as_bytes());
                if held.is_none() { std::thread::sleep(Duration::from_millis(3)) }
                ok
            }
        };
        if !ok { break }
    }
    let _ = s.shutdown(Shutdown::Both); // so a picture never goes on without your keyboard and mouse
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::secure::{frame, mac_side::{meet, Met}, MOST};
    use std::{net::TcpListener, sync::mpsc::sync_channel, time::Instant};

    /// A pretend Mac that hands over its side of a proven connection.
    fn both(then: impl FnOnce(TcpStream, Way, Way) + Send + 'static) -> (Link, TcpStream, Way, std::thread::JoinHandle<()>) {
        let (me, mac) = (Me::new().unwrap(), Me::new().unwrap()); let (pc, key) = (me.public_bytes().unwrap(), mac.public_bytes().unwrap());
        let l = TcpListener::bind("127.0.0.1:0").unwrap(); let at = l.local_addr().unwrap();
        let t = std::thread::spawn(move || { let (mut s, _) = l.accept().unwrap(); let Ok(Met::Connected { from, to, .. }) = meet(&mut s, &mac, &pc, false) else { panic!() }; then(s, from, to) });
        let (k, s, out) = secured(at, &me, &Known { id: String::new(), at: None, mac: key, chip: false }, true, 1270, 1360).unwrap();
        (k, s, out, t)
    }
    #[test] fn pings_come_at_once_and_text_is_tidied() {
        let (mut l, _s, _out, t) = both(|mut s, _, mut to| for m in [b"\x13".to_vec(), b"\x13hi".to_vec(), b"\x99new".to_vec(), "\x11a\u{202e}b\nc\u{7}".into(), [&b"\x11"[..], &[b'x'; 9000]].concat(), b"\x10\x01picture".to_vec(), vec![0x13; 127]] { s.write_all(&to.seal(&m).unwrap()).unwrap() });
        assert!(matches!(l.next().unwrap(), In::Ping(p) if p.is_empty())); assert!(matches!(l.next().unwrap(), In::Ping(p) if p == b"hi"));
        assert!(matches!(l.next().unwrap(), In::Text(t) if t == "ab\nc")); assert!(matches!(l.next().unwrap(), In::Text(t) if t.len() == 300));
        assert!(matches!(l.next().unwrap(), In::Data(d) if d == b"\x01picture")); assert!(l.next().is_err()); t.join().unwrap();
    }
    #[test] fn input_arrives_and_only_the_newest_position_is_kept() {
        let (_l, s, out, t) = both(|mut s, mut from, _| { let mut all = vec![]; while let Ok(m) = frame(&mut s, MOST).and_then(|b| from.open(&b)) { all.push(String::from_utf8(m).unwrap()) } assert_eq!(all, ["\u{12}3", "\u{12}key", "\u{14}hi"]) });
        let (tx, rx) = sync_channel(WAITING); for m in [Out::Move("1".into()), Out::Move("2".into()), Out::Move("3".into()), Out::Other("key".into()), Out::Pong(b"hi".to_vec())] { tx.send(m).unwrap() } drop(tx);
        write(s, rx, out); t.join().unwrap();
    }
    #[test] fn a_mac_that_stops_reading_ends_the_connection() {
        let (mut l, s, out, t) = both(|s, _, _| { std::thread::sleep(Duration::from_secs(9)); drop(s) });
        let (tx, rx) = sync_channel(WAITING); let from = Instant::now(); let w = std::thread::spawn(move || write(s, rx, out));
        for _ in 0..WAITING { if tx.send(Out::Other("x".repeat(20_000))).is_err() { break } }
        w.join().unwrap(); assert!(from.elapsed().as_secs() < 8, "{:?}", from.elapsed()); assert!(l.next().is_err()); t.join().unwrap();
    }
}
