//! The connection to Side Screens on the Mac: a WebSocket, which is all the Mac speaks. Only what is needed of it.
use std::{io::{self, BufReader, Error, Read, Write}, net::{SocketAddr, TcpStream, ToSocketAddrs}, os::windows::io::AsRawSocket, sync::mpsc::Receiver, time::Duration};
use windows::Win32::Networking::WinSock::*;

const MOST: u64 = 64 << 20;
pub enum In { Text(String), Data(Vec<u8>) }
pub enum Out { Move(String), Other(String), Pong(Vec<u8>) }

pub struct Link { r: BufReader<TcpStream>, pub pings: Vec<Vec<u8>> }

pub fn connect(host: &str, port: u16) -> io::Result<(Link, TcpStream)> {
    let at: SocketAddr = (host, port).to_socket_addrs()?.next().ok_or_else(|| Error::other("no address"))?;
    let s = TcpStream::connect_timeout(&at, Duration::from_secs(3))?;
    s.set_nodelay(true)?;
    alive(&s);
    s.set_read_timeout(Some(Duration::from_secs(5)))?;
    (&s).write_all(format!("GET / HTTP/1.1\r\nHost: {host}:{port}\r\nOrigin: http://{host}:{}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: TWFjIFNpZGUgU2NyZWVucw==\r\nSec-WebSocket-Version: 13\r\n\r\n", port - 1).as_bytes())?; // in one piece
    let mut r = BufReader::with_capacity(256 << 10, s.try_clone()?);
    let (mut head, mut b) = (Vec::new(), [0]);
    while !head.ends_with(b"\r\n\r\n") {
        if head.len() > 8192 { return Err(Error::other("answer too long")) }
        r.read_exact(&mut b)?; head.push(b[0]);
    }
    if !head.starts_with(b"HTTP/1.1 101") { return Err(Error::other("refused")) }
    r.get_ref().set_read_timeout(None)?; // a still picture sends nothing, and that is fine
    s.set_write_timeout(Some(Duration::from_secs(5)))?;
    Ok((Link { r, pings: vec![] }, s))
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
    /// How long a read may take. Windows keeps this for each copy of a connection, so it has to be set on the copy that reads.
    pub fn wait(&self, most: Option<Duration>) { let _ = self.r.get_ref().set_read_timeout(most); }
    pub fn next(&mut self) -> io::Result<In> {
        let (mut all, mut text) = (Vec::new(), false);
        loop {
            let mut h = [0u8; 2]; self.r.read_exact(&mut h)?;
            let (last, kind) = (h[0] & 0x80 != 0, h[0] & 15);
            let n = match h[1] & 127 {
                126 => { let mut b = [0; 2]; self.r.read_exact(&mut b)?; u16::from_be_bytes(b) as u64 }
                127 => { let mut b = [0; 8]; self.r.read_exact(&mut b)?; u64::from_be_bytes(b) }
                n => n as u64,
            };
            if h[1] & 128 != 0 || n > MOST || all.len() as u64 + n > MOST { return Err(Error::other("not a valid message")) }
            let from = all.len();
            if kind >= 8 {
                let mut p = vec![0; n as usize]; self.r.read_exact(&mut p)?;
                match kind { 8 => return Err(Error::other("closed by the Mac")), 9 => { self.pings.push(p); continue } _ => continue }
            }
            if kind != 0 { text = kind == 1 }
            all.resize(from + n as usize, 0); self.r.read_exact(&mut all[from..])?;
            if last { return Ok(if text { In::Text(String::from_utf8_lossy(&all).into_owned()) } else { In::Data(all) }) }
        }
    }
}

/// A message from this side. The rules want it masked; the mask hides nothing.
pub fn pack(kind: u8, data: &[u8], mask: [u8; 4]) -> Vec<u8> {
    let mut o = Vec::with_capacity(data.len() + 14);
    o.push(0x80 | kind);
    match data.len() { n @ 0..=125 => o.push(128 | n as u8), n @ 126..=65535 => { o.push(254); o.extend((n as u16).to_be_bytes()) } n => { o.push(255); o.extend((n as u64).to_be_bytes()) } }
    o.extend(mask);
    o.extend(data.iter().enumerate().map(|(i, b)| b ^ mask[i & 3]));
    o
}

/// Sends until the connection or the window goes. Only the newest pointer position matters, so older ones are dropped.
pub fn write(mut s: TcpStream, rx: Receiver<Out>) {
    let mut n = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(1, |d| d.subsec_nanos()) | 1;
    let mut put = |kind, d: &[u8]| { n ^= n << 13; n ^= n >> 17; n ^= n << 5; s.write_all(&pack(kind, d, n.to_le_bytes())).is_ok() };
    let mut held = None;
    while let Some(m) = held.take().or_else(|| rx.recv().ok()) {
        let ok = match m {
            Out::Other(t) => put(1, t.as_bytes()),
            Out::Pong(d) => put(10, &d),
            Out::Move(mut t) => {
                while let Ok(m) = rx.try_recv() { if let Out::Move(new) = m { t = new } else { held = Some(m); break } }
                let ok = put(1, t.as_bytes());
                if held.is_none() { std::thread::sleep(Duration::from_millis(3)) }
                ok
            }
        };
        if !ok { return }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    #[test] fn talks_like_a_websocket() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap(); let port = l.local_addr().unwrap().port();
        let t = std::thread::spawn(move || {
            let (mut s, _) = l.accept().unwrap(); let mut b = [0; 1024]; let n = s.read(&mut b).unwrap(); assert!(b[..n].ends_with(b"\r\n\r\n"));
            s.write_all(b"HTTP/1.1 101 Switching Protocols\r\n\r\n").unwrap();
            s.write_all(&[0x81, 2, b'h', b'i', 0x02, 1, 7, 0x89, 1, 9, 0x80, 1, 8]).unwrap(); // text, half a message, a ping, the other half
            let mut big = vec![0x82, 126, 0x01, 0x2c]; big.extend([5; 300]); s.write_all(&big).unwrap();
            let mut h = [0; 6]; s.read_exact(&mut h).unwrap(); let mut d = [0; 3]; s.read_exact(&mut d).unwrap();
            assert_eq!(h[..2], [0x81, 0x83]); for i in 0..3 { d[i] ^= h[2 + i] } assert_eq!(&d, b"abc");
        });
        let (mut k, s) = connect("127.0.0.1", port).unwrap();
        assert!(matches!(k.next().unwrap(), In::Text(t) if t == "hi"));
        assert!(matches!(k.next().unwrap(), In::Data(d) if d == [7, 8]));
        assert_eq!(k.pings, [[9]]);
        assert!(matches!(k.next().unwrap(), In::Data(d) if d.len() == 300));
        let (tx, rx) = std::sync::mpsc::channel(); tx.send(Out::Other("abc".into())).unwrap(); drop(tx); write(s, rx);
        t.join().unwrap();
    }
}
