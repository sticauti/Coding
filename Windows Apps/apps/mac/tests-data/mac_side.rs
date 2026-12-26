//! The Mac's half of the link, only for tests on this PC. It isn't part of the app.
use super::*;

pub enum Met { Paired(String, Public), Connected { from: Way, to: Way, right: bool, w: u16, h: u16 } }
/// Answers one connection the way the Mac should. `pcs`: the PC it is paired with. `spoil` breaks its proof.
pub fn meet(s: &mut TcpStream, key: &Me, pc: &Public, spoil: bool) -> Result<Met> {
    s.set_read_timeout(Some(Duration::from_secs(8)))?;
    let (mine, rand, b1) = (key.public_bytes().unwrap(), random()?, frame(s, EARLY)?);
    if b1.len() == 34 && b1[..2] == [0x20, 1] {
        s.write_all(&plain(&cat(&[&[0x21, 1], &mine, &rand])))?;
        let b = frame(s, EARLY)?; if b.len() != 161 || b[0] != 0x22 { return Err(bad("size")) }
        let (q, r, sig) = (&b[1..65], &b[65..97], &b[97..]);
        if commitment(q.try_into().unwrap(), r)?[..] != b1[2..] { return Err(bad("commitment")) }
        let p = pairing(&b1[2..], &mine, &rand, q, r)?;
        if !signed_bytes(q, &cat(&[b"macwindow/1 pair pc", &p]), sig) { return Err(bad("signature")) }
        let mut sig = sign(key, &cat(&[b"macwindow/1 pair mac", &p]))?; if spoil { sig[9] ^= 1 }
        s.write_all(&plain(&cat(&[&[0x23], &sig])))?;
        return Ok(Met::Paired(number(&p)?, q.try_into().unwrap()));
    }
    if b1.len() != 103 || b1[..2] != [0x10, 1] { return Err(bad("size")) }
    let one = Once::new()?; let b2 = cat(&[&[0x11, 1], &one.public()?, &rand]); s.write_all(&plain(&b2))?;
    let t = h(&[b"macwindow/1 connect", &b1, &b2])?; let (k1, k2) = keys(&one.shared(&b1[2..66])?, &t)?;
    let (mut from, mut to) = (Way::new(&k1)?, Way::new(&k2)?);
    let m = from.open(&frame(s, EARLY)?)?;
    if m.len() != 129 || m[1..65] != *pc || !signed_bytes(pc, &cat(&[b"macwindow/1 connect pc", &t, pc, &mine]), &m[65..]) { return Err(bad("not the paired PC")) }
    let mut sig = sign(key, &cat(&[b"macwindow/1 connect mac", &t, pc, &mine]))?; if spoil { sig[9] ^= 1 }
    s.write_all(&to.seal(&cat(&[&[2], &sig]))?)?; s.set_read_timeout(None)?;
    Ok(Met::Connected { from, to, right: b1[98] == 1, w: u16::from_be_bytes([b1[99], b1[100]]), h: u16::from_be_bytes([b1[101], b1[102]]) })
}
