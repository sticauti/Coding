//! The encrypted link, version 1, as written in "Link Bytes.md". Used once this PC has paired with it; until then today's link stays.
//! Only Windows' own cryptography. Nothing here listens; this PC only connects outwards.
use crate::trust::{hash, signed_bytes, Me};
use std::{ffi::c_void, io::{Error, ErrorKind, Read, Result, Write}, net::TcpStream, time::{Duration, Instant}};
use windows::Win32::{Foundation::NTSTATUS, Security::Cryptography::*};

pub type Public = [u8; 64];
const EARLY: usize = 4096;
pub const MOST: usize = 8 << 20;
const PATIENCE: Duration = Duration::from_secs(5);

/// The other side has a different key than the one we paired with.
pub const STRANGER: ErrorKind = ErrorKind::PermissionDenied;
/// The Mac hung up when it saw this PC's key, so it may have forgotten this PC.
pub const TURNED_AWAY: ErrorKind = ErrorKind::ConnectionRefused;
/// The Mac hung up before saying anything: it hasn't confirmed a PC.
pub const UNCONFIRMED: ErrorKind = ErrorKind::NotConnected;
/// The other side hung up.
fn gone(e: &Error) -> bool { matches!(e.kind(), ErrorKind::UnexpectedEof | ErrorKind::ConnectionReset | ErrorKind::ConnectionAborted) }
fn bad(t: &str) -> Error { Error::other(t.to_string()) }
fn ok(s: NTSTATUS) -> Result<()> { s.ok().map_err(|e| Error::other(e.message())) }
fn cat(p: &[&[u8]]) -> Vec<u8> { p.concat() }
fn h(p: &[&[u8]]) -> Result<[u8; 32]> { hash(&p.concat()).map_err(|e| Error::other(e.message())) }
fn random() -> Result<[u8; 32]> { let mut r = [0; 32]; ok(unsafe { BCryptGenRandom(None, &mut r, BCRYPT_USE_SYSTEM_PREFERRED_RNG) })?; Ok(r) }
fn sign(me: &Me, t: &[u8]) -> Result<[u8; 64]> { me.sign_bytes(t).map_err(|e| Error::other(e.message())) }

/// A key pair used for one connection and thrown away.
struct Once(BCRYPT_KEY_HANDLE);
impl Drop for Once { fn drop(&mut self) { unsafe { let _ = BCryptDestroyKey(self.0); } } }
impl Once {
    fn new() -> Result<Self> { unsafe { let mut k = Once(BCRYPT_KEY_HANDLE::default()); ok(BCryptGenerateKeyPair(BCRYPT_ECDH_P256_ALG_HANDLE, &mut k.0, 256, 0))?; ok(BCryptFinalizeKeyPair(k.0, 0))?; Ok(k) } }
    fn load(kind: windows::core::PCWSTR, magic: u32, key: &[u8]) -> Result<Self> {
        let b = cat(&[&magic.to_le_bytes(), &32u32.to_le_bytes(), key]);
        let mut k = Once(BCRYPT_KEY_HANDLE::default()); ok(unsafe { BCryptImportKeyPair(BCRYPT_ECDH_P256_ALG_HANDLE, None, kind, &mut k.0, &b, 0) })?; Ok(k)
    }
    fn public(&self) -> Result<Public> {
        let (mut b, mut n) = ([0; 72], 0);
        ok(unsafe { BCryptExportKey(self.0, None, BCRYPT_ECCPUBLIC_BLOB, Some(&mut b), &mut n, 0) })?;
        if n == 72 { Ok(b[8..].try_into().unwrap()) } else { Err(bad("odd key")) }
    }
    /// The shared secret. Windows gives it back to front.
    fn shared(&self, theirs: &[u8]) -> Result<[u8; 32]> {
        let t = Once::load(BCRYPT_ECCPUBLIC_BLOB, BCRYPT_ECDH_PUBLIC_P256_MAGIC, theirs)?;
        unsafe {
            let (mut s, mut z, mut n) = (BCRYPT_SECRET_HANDLE::default(), [0; 32], 0);
            ok(BCryptSecretAgreement(self.0, t.0, &mut s, 0))?;
            let r = ok(BCryptDeriveKey(s, BCRYPT_KDF_RAW_SECRET, None, Some(&mut z), &mut n, 0));
            let _ = BCryptDestroySecret(s); r?;
            if n != 32 { return Err(bad("odd secret")) }
            z.reverse(); Ok(z)
        }
    }
}

fn hmac(key: &[u8], t: &[u8]) -> Result<[u8; 32]> { let mut o = [0; 32]; ok(unsafe { BCryptHash(BCRYPT_HMAC_SHA256_ALG_HANDLE, Some(key), t, &mut o) })?; Ok(o) }
/// HKDF-SHA256, 64 bytes: the key for each direction.
fn keys(z: &[u8], salt: &[u8]) -> Result<([u8; 32], [u8; 32])> {
    let (k, info) = (hmac(salt, z)?, b"macwindow/1 keys");
    let a = hmac(&k, &cat(&[info, &[1]]))?;
    Ok((a, hmac(&k, &cat(&[&a, info, &[2]]))?))
}

/// One direction of the encrypted link. Each message has its own number, so a repeated, missing or changed one never opens.
pub struct Way { key: BCRYPT_KEY_HANDLE, count: u64 }
unsafe impl Send for Way {}
impl Drop for Way { fn drop(&mut self) { unsafe { let _ = BCryptDestroyKey(self.key); } } }
impl Way {
    fn new(key: &[u8; 32]) -> Result<Self> { let mut w = Way { key: BCRYPT_KEY_HANDLE::default(), count: 0 }; ok(unsafe { BCryptGenerateSymmetricKey(BCRYPT_AES_GCM_ALG_HANDLE, &mut w.key, None, key, 0) })?; Ok(w) }
    fn with<R>(&mut self, len: &[u8; 4], tag: *mut u8, f: impl FnOnce(BCRYPT_KEY_HANDLE, *const c_void) -> R) -> Result<R> {
        let mut nonce = [0; 12]; nonce[4..].copy_from_slice(&self.count.to_be_bytes());
        self.count = self.count.checked_add(1).ok_or_else(|| bad("too many messages"))?;
        let i = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO { cbSize: size_of::<BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO>() as u32, dwInfoVersion: 1, pbNonce: nonce.as_mut_ptr(), cbNonce: 12, pbAuthData: len.as_ptr() as *mut u8, cbAuthData: 4, pbTag: tag, cbTag: 16, ..Default::default() };
        Ok(f(self.key, &i as *const _ as *const c_void))
    }
    /// The whole frame, ready to send.
    pub fn seal(&mut self, plain: &[u8]) -> Result<Vec<u8>> {
        if plain.len() + 16 > MOST { return Err(bad("too long to send")) }
        let len = (plain.len() as u32 + 16).to_be_bytes();
        let mut f = vec![0; plain.len() + 20]; f[..4].copy_from_slice(&len);
        let (out, tag) = f[4..].split_at_mut(plain.len()); let mut n = 0;
        ok(self.with(&len, tag.as_mut_ptr(), |k, i| unsafe { BCryptEncrypt(k, Some(plain), Some(i), None, Some(out), &mut n, BCRYPT_FLAGS(0)) })?)?;
        Ok(f)
    }
    pub fn open(&mut self, body: &[u8]) -> Result<Vec<u8>> {
        let size = body.len().checked_sub(16).ok_or_else(|| bad("too short"))?;
        let (len, mut tag, mut plain, mut n) = ((body.len() as u32).to_be_bytes(), [0; 16], vec![0; size], 0);
        tag.copy_from_slice(&body[size..]);
        ok(self.with(&len, tag.as_mut_ptr(), |k, i| unsafe { BCryptDecrypt(k, Some(&body[..size]), Some(i), None, Some(&mut plain), &mut n, BCRYPT_FLAGS(0)) })?)?;
        Ok(plain)
    }
}

/// Reads one frame. The length is checked before anything is set aside for it.
pub fn frame(s: &mut impl Read, most: usize) -> Result<Vec<u8>> {
    let mut l = [0; 4]; s.read_exact(&mut l)?; let n = u32::from_be_bytes(l) as usize;
    if n == 0 || n > most { return Err(bad("not a valid length")) }
    let mut b = vec![0; n]; s.read_exact(&mut b)?; Ok(b)
}
fn plain(body: &[u8]) -> Vec<u8> { cat(&[&(body.len() as u32).to_be_bytes(), body]) }

/// A connection with one time limit for all of it, so a slow drip of bytes can't keep it waiting.
struct Timed<'a>(&'a TcpStream, Instant);
impl Timed<'_> { fn left(&self) -> Result<Option<Duration>> { let d = self.1.saturating_duration_since(Instant::now()); if d.is_zero() { Err(bad("took too long")) } else { Ok(Some(d)) } } }
impl Read for Timed<'_> { fn read(&mut self, b: &mut [u8]) -> Result<usize> { self.0.set_read_timeout(self.left()?)?; self.0.read(b) } }
impl Write for Timed<'_> { fn write(&mut self, b: &[u8]) -> Result<usize> { self.0.set_write_timeout(self.left()?)?; self.0.write(b) } fn flush(&mut self) -> Result<()> { Ok(()) } }

fn commitment(pc: &Public, rand: &[u8]) -> Result<[u8; 32]> { h(&[b"macwindow/1 commit", pc, rand]) }
fn pairing(commit: &[u8], mac: &[u8], mac_rand: &[u8], pc: &[u8], pc_rand: &[u8]) -> Result<[u8; 32]> { h(&[b"macwindow/1 pair", commit, mac, mac_rand, pc, pc_rand]) }
fn number(p: &[u8; 32]) -> Result<String> { Ok(format!("{:06}", u64::from_be_bytes(h(&[b"macwindow/1 number", p])?[..8].try_into().unwrap()) % 1_000_000)) }

/// What pairing found. Keep the Mac's key only once the person has said the numbers match.
pub struct Found { pub number: String, pub mac: Public }
pub fn pair(s: &TcpStream, me: &Me) -> Result<Found> {
    let mut t = Timed(s, Instant::now() + PATIENCE);
    let (pc, rand) = (me.public_bytes().map_err(|e| Error::other(e.message()))?, random()?);
    let commit = commitment(&pc, &rand)?;
    t.write_all(&plain(&cat(&[&[0x20, 1], &commit])))?;
    let b = frame(&mut t, EARLY)?;
    if b.len() != 98 || b[..2] != [0x21, 1] { return Err(bad("not a Mac that is pairing")) }
    let (mac, mac_rand) = (&b[2..66], &b[66..]);
    if mac == pc || mac_rand == rand { return Err(bad("an echo of this PC")) }
    let p = pairing(&commit, mac, mac_rand, &pc, &rand)?;
    t.write_all(&plain(&cat(&[&[0x22], &pc, &rand, &sign(me, &cat(&[b"macwindow/1 pair pc", &p]))?])))?;
    let b = frame(&mut t, EARLY)?;
    if b.len() != 65 || b[0] != 0x23 || !signed_bytes(mac, &cat(&[b"macwindow/1 pair mac", &p]), &b[1..]) { return Err(bad("the Mac didn't prove its key")) }
    Ok(Found { number: number(&p)?, mac: mac.try_into().unwrap() })
}

fn first(one: &Public, rand: &[u8; 32], right: bool, w: u16, hi: u16) -> Vec<u8> { cat(&[&[0x10, 1], one, rand, &[right as u8], &w.to_be_bytes(), &hi.to_be_bytes()]) }
/// Turns a new connection into an encrypted one with the paired Mac: what to send with, and what to read with.
pub fn connect(s: &TcpStream, me: &Me, mac: &Public, right: bool, w: u16, hi: u16) -> Result<(Way, Way)> {
    let mut s_ = Timed(s, Instant::now() + PATIENCE);
    let (one, pc) = (Once::new()?, me.public_bytes().map_err(|e| Error::other(e.message()))?);
    let b1 = first(&one.public()?, &random()?, right, w, hi);
    s_.write_all(&plain(&b1))?;
    let b2 = frame(&mut s_, EARLY).map_err(|e| if gone(&e) { Error::new(UNCONFIRMED, "the Mac hung up before proving itself") } else { e })?;
    if b2.len() != 98 || b2[..2] != [0x11, 1] { return Err(bad("not a Mac with this version")) }
    let t = h(&[b"macwindow/1 connect", &b1, &b2])?;
    let (out, back) = keys(&one.shared(&b2[2..66])?, &t)?;
    let (mut out, mut back) = (Way::new(&out)?, Way::new(&back)?);
    let sig = sign(me, &cat(&[b"macwindow/1 connect pc", &t, &pc, mac]))?;
    s_.write_all(&out.seal(&cat(&[&[1], &pc, &sig]))?)?;
    let b = frame(&mut s_, EARLY).map_err(|e| if gone(&e) { Error::new(TURNED_AWAY, "the Mac hung up on this PC's key") } else { e })?;
    let b = back.open(&b)?;
    if b.len() != 65 || b[0] != 2 || !signed_bytes(mac, &cat(&[b"macwindow/1 connect mac", &t, &pc, mac]), &b[1..]) { return Err(Error::new(STRANGER, "this isn't the paired Mac")) }
    s.set_read_timeout(None)?; s.set_write_timeout(Some(PATIENCE))?;
    Ok((out, back))
}

#[cfg(any(test, feature = "pretend"))]
#[path = "../tests-data/mac_side.rs"]
pub mod mac_side;

#[cfg(test)]
mod tests {
    use super::{*, mac_side::{meet, Met}};
    use std::{collections::HashMap, net::TcpListener, thread};

    fn hex(t: &str) -> Vec<u8> { (0..t.len() / 2).map(|i| u8::from_str_radix(&t[i * 2..i * 2 + 2], 16).unwrap()).collect() }
    fn private(d: &[u8], q: &[u8]) -> Once { Once::load(BCRYPT_ECCPRIVATE_BLOB, BCRYPT_ECDH_PRIVATE_P256_MAGIC, &cat(&[q, d])).unwrap() }

    #[test] fn every_written_value_comes_out_the_same() {
        let v: HashMap<String, String> = serde_json::from_str(include_str!("../tests-data/link-values.json")).unwrap();
        let g = |k: &str| hex(&v[k]);
        let (pc, mac, pr, mr): (Public, Public, Vec<u8>, Vec<u8>) = (g("pc_public").try_into().unwrap(), g("mac_public").try_into().unwrap(), g("pc_random"), g("mac_random"));
        // pairing
        let c = commitment(&pc, &pr).unwrap(); assert_eq!(c[..], g("commit"));
        let p = pairing(&c, &mac, &mr, &pc, &pr).unwrap(); assert_eq!(p[..], g("pair_P")); assert_eq!(number(&p).unwrap(), v["number"]);
        assert!(signed_bytes(&pc, &cat(&[b"macwindow/1 pair pc", &p]), &g("pair_sig_pc")) && signed_bytes(&mac, &cat(&[b"macwindow/1 pair mac", &p]), &g("pair_sig_mac")));
        assert!(!signed_bytes(&mac, &cat(&[b"macwindow/1 pair pc", &p]), &g("pair_sig_pc")));
        // private keys belong to the public ones: Windows refuses a pair that doesn't match
        private(&g("pc_private"), &pc); private(&g("mac_private"), &mac);
        // connection
        let (b1, b2) = (g("body1_side_right_1270x1360"), g("body2"));
        assert_eq!(first(&b1[2..66].try_into().unwrap(), &pr.clone().try_into().unwrap(), true, 1270, 1360), b1);
        assert_eq!(b2, cat(&[&[0x11, 1], &b2[2..66], &mr]));
        let t = h(&[b"macwindow/1 connect", &b1, &b2]).unwrap(); assert_eq!(t[..], g("connect_T"));
        let (a, b) = (private(&g("pc_one_private"), &b1[2..66]), private(&g("mac_one_private"), &b2[2..66]));
        let z = a.shared(&b2[2..66]).unwrap(); assert_eq!(z[..], g("ecdh_Z")); assert_eq!(b.shared(&b1[2..66]).unwrap(), z);
        let (k1, k2) = keys(&z, &t).unwrap(); assert_eq!(k1[..], g("key_pc_to_mac")); assert_eq!(k2[..], g("key_mac_to_pc"));
        let (m3, m4, m5) = (g("message3_plain"), g("message4_plain"), g("message5_plain"));
        let (mut out, mut back) = (Way::new(&k1).unwrap(), Way::new(&k2).unwrap());
        assert_eq!(out.seal(&m3).unwrap(), g("frame3")); assert_eq!(out.seal(&m5).unwrap(), g("frame5_pc_counter_1")); assert_eq!(back.seal(&m4).unwrap(), g("frame4"));
        let (mut out, mut back) = (Way::new(&k1).unwrap(), Way::new(&k2).unwrap());
        assert_eq!(out.open(&g("frame3")[4..]).unwrap(), m3); assert_eq!(out.open(&g("frame5_pc_counter_1")[4..]).unwrap(), m5); assert_eq!(back.open(&g("frame4")[4..]).unwrap(), m4);
        assert_eq!(m3[1..65], pc); assert!(signed_bytes(&pc, &cat(&[b"macwindow/1 connect pc", &t, &pc, &mac]), &m3[65..]));
        assert!(signed_bytes(&mac, &cat(&[b"macwindow/1 connect mac", &t, &pc, &mac]), &m4[1..]));
    }

    #[test] fn changed_repeated_or_missing_messages_never_open() {
        let k = [7; 32]; let (mut a, mut b) = (Way::new(&k).unwrap(), Way::new(&k).unwrap());
        let (one, two, three) = (a.seal(b"one").unwrap(), a.seal(b"two").unwrap(), a.seal(b"three").unwrap());
        for i in 4..one.len() { let mut x = one.clone(); x[i] ^= 1; assert!(Way::new(&k).unwrap().open(&x[4..]).is_err()) }
        assert_eq!(b.open(&one[4..]).unwrap(), b"one"); assert!(b.open(&one[4..]).is_err()); // a repeat
        let mut b = Way::new(&k).unwrap(); b.open(&one[4..]).unwrap(); assert!(b.open(&three[4..]).is_err()); // a gap
        let mut b = Way::new(&k).unwrap(); b.open(&one[4..]).unwrap(); assert_eq!(b.open(&two[4..]).unwrap(), b"two");
        assert!(Way::new(&[8; 32]).unwrap().open(&one[4..]).is_err()); assert!(Way::new(&k).unwrap().open(&[1; 15]).is_err());
        assert!(frame(&mut &[0u8, 0, 0x10, 1, 0][..], EARLY).is_err()); assert!(frame(&mut &[0u8; 4][..], EARLY).is_err());
        assert!(Way::new(&k).unwrap().seal(&vec![0; MOST]).is_err());
    }
    #[test] fn refuses_keys_off_the_curve() {
        let me = Once::new().unwrap();
        for k in [[0u8; 64], [0xff; 64], [1; 64]] { assert!(me.shared(&k).is_err()); assert!(!signed_bytes(&k, b"x", &[1; 64])) }
    }

    #[derive(Clone, Copy, PartialEq)] enum Trick { None, OtherKey, BadProof, Silent }
    fn mac_side(key: Me, pc: Public, trick: Trick) -> (u16, thread::JoinHandle<Result<String>>) {
        let l = TcpListener::bind("127.0.0.1:0").unwrap(); let port = l.local_addr().unwrap().port();
        (port, thread::spawn(move || {
            let (mut s, _) = l.accept()?;
            if trick == Trick::Silent { let _ = frame(&mut s, EARLY); let _ = frame(&mut s, EARLY); return Err(bad("silent")) }
            match meet(&mut s, &key, &pc, trick == Trick::BadProof)? {
                Met::Paired(n, _) => Ok(n),
                Met::Connected { mut from, mut to, .. } => { let m = from.open(&frame(&mut s, MOST)?)?; s.write_all(&to.seal(&m)?)?; Ok(String::from_utf8_lossy(&m).into()) }
            }
        }))
    }
    fn reach(port: u16) -> TcpStream { TcpStream::connect(("127.0.0.1", port)).unwrap() }

    #[test] fn pairs_and_shows_the_same_number() {
        let (me, mac) = (Me::new().unwrap(), Me::new().unwrap()); let q = mac.public_bytes().unwrap();
        let (port, m) = mac_side(mac, [0; 64], Trick::None);
        let f = pair(&reach(port), &me).unwrap(); assert!(f.mac == q); assert_eq!(f.number, m.join().unwrap().unwrap()); assert_eq!(f.number.len(), 6);
        let (port, m) = mac_side(Me::new().unwrap(), [0; 64], Trick::BadProof); assert!(pair(&reach(port), &me).is_err()); let _ = m.join();
    }
    /// Someone in the middle has to pair with each side separately, and then the numbers differ.
    #[test] fn someone_in_the_middle_shows_different_numbers() {
        let (pc, mac, thief) = (Me::new().unwrap(), Me::new().unwrap(), Me::new().unwrap());
        let (p1, a) = mac_side(thief, [0; 64], Trick::None); let (p2, b) = mac_side(mac, [0; 64], Trick::None);
        let shown_pc = pair(&reach(p1), &pc).unwrap().number; let shown_mac = { pair(&reach(p2), &Me::new().unwrap()).unwrap(); b.join().unwrap().unwrap() };
        a.join().unwrap().unwrap(); assert_ne!(shown_pc, shown_mac); // the same once in a million
    }
    #[test] fn connects_only_to_the_paired_mac() {
        let me = Me::new().unwrap(); let pc = me.public_bytes().unwrap();
        for trick in [Trick::None, Trick::OtherKey, Trick::BadProof] {
            let mac = Me::new().unwrap();
            let paired = if trick == Trick::OtherKey { Me::new().unwrap().public_bytes().unwrap() } else { mac.public_bytes().unwrap() };
            let (port, m) = mac_side(mac, pc, trick); let mut s = reach(port); let r = connect(&s, &me, &paired, true, 1270, 1360);
            if trick != Trick::None { assert!(r.is_err()); drop(s); assert!(m.join().unwrap().is_err()); continue }
            let (mut out, mut back) = r.unwrap(); s.write_all(&out.seal(b"hello").unwrap()).unwrap(); assert_eq!(back.open(&frame(&mut s, MOST).unwrap()).unwrap(), b"hello"); assert_eq!(m.join().unwrap().unwrap(), "hello");
        }
        // an unpaired PC is turned away
        let mac = Me::new().unwrap(); let q = mac.public_bytes().unwrap(); let (port, m) = mac_side(mac, pc, Trick::None);
        assert!(connect(&reach(port), &Me::new().unwrap(), &q, true, 1270, 1360).is_err()); assert!(m.join().unwrap().is_err());
    }
    #[test] fn gives_up_after_five_seconds() {
        let me = Me::new().unwrap(); let (port, m) = mac_side(Me::new().unwrap(), [0; 64], Trick::Silent); let from = Instant::now();
        { let s = reach(port); assert!(connect(&s, &me, &[0; 64], true, 1270, 1360).is_err()); }
        assert!((4.8..5.6).contains(&from.elapsed().as_secs_f32())); let _ = m.join();
    }
    #[test] fn what_it_costs() {
        let (mut a, mut b) = (Way::new(&[7; 32]).unwrap(), Way::new(&[7; 32]).unwrap());
        for n in [60usize, 60_000, 1_000_000] {
            let p = vec![5; n]; let (mut s, mut o) = (0.0, 0.0);
            for _ in 0..500 { let t = Instant::now(); let f = a.seal(&p).unwrap(); s += t.elapsed().as_secs_f64(); let t = Instant::now(); b.open(&f[4..]).unwrap(); o += t.elapsed().as_secs_f64() }
            println!("{n} bytes: locking {:.1} us, opening {:.1} us", s * 2000.0, o * 2000.0);
        }
    }
}
