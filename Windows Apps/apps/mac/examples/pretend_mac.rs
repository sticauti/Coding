//! A pretend Mac for tests: real H.264 video of a moving bar over known colours, and a list of everything the window sends back.
#[path = "../src/trust.rs"]
mod trust;
#[path = "../src/secure.rs"]
#[allow(dead_code)]
mod secure;
use std::{io::Write, mem::ManuallyDrop, net::{TcpListener}, time::{Duration, Instant}};
use windows::{core::Interface, Win32::{Media::MediaFoundation::*, System::Com::*}};

struct Enc { t: IMFTransform, w: usize, h: usize, n: u64, head: Vec<u8> }
impl Enc {
    unsafe fn new(w: usize, h: usize) -> windows::core::Result<Self> {
        let t: IMFTransform = CoCreateInstance(&CLSID_MSH264EncoderMFT, None, CLSCTX_INPROC_SERVER)?;
        let c: ICodecAPI = t.cast()?; let _ = c.SetValue(&CODECAPI_AVLowLatencyMode, &true.into());
        let make = |sub| -> windows::core::Result<IMFMediaType> { let m = MFCreateMediaType()?; m.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?; m.SetGUID(&MF_MT_SUBTYPE, &sub)?; m.SetUINT64(&MF_MT_FRAME_SIZE, (w as u64) << 32 | h as u64)?; m.SetUINT64(&MF_MT_FRAME_RATE, 60 << 32 | 1)?; m.SetUINT32(&MF_MT_INTERLACE_MODE, 2)?; m.SetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, 2)?; m.SetUINT32(&MF_MT_YUV_MATRIX, 1)?; Ok(m) };
        let o = make(MFVideoFormat_H264)?; o.SetUINT32(&MF_MT_AVG_BITRATE, 20_000_000)?; o.SetUINT32(&MF_MT_MPEG2_PROFILE, 77)?;
        t.SetOutputType(0, &o, 0)?; t.SetInputType(0, &make(MFVideoFormat_NV12)?, 0)?;
        let mut head = vec![0; 256]; let mut n = 0; let cur = t.GetOutputCurrentType(0)?; if cur.GetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &mut head, Some(&mut n)).is_err() { n = 0 } head.truncate(n as usize);
        t.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)?;
        Ok(Self { t, w, h, n: 0, head })
    }
    /// Top left red, top right green, bottom left blue, bottom right white, with a black bar moving across.
    unsafe fn next(&mut self) -> windows::core::Result<Option<(bool, Vec<u8>)>> {
        let (w, h) = (self.w, self.h); let bar = (self.n as usize * 8) % w;
        let mut p = vec![0u8; w * h * 3 / 2];
        for y in 0..h { let (a, b) = if y < h / 2 { (63, 173) } else { (32, 235) }; p[y * w..y * w + w / 2].fill(a); p[y * w + w / 2..y * w + w].fill(b); for x in bar..(bar + 16).min(w) { p[y * w + x] = 16 } }
        for y in 0..h / 2 { for x in 0..w / 2 { let (u, v) = match (y < h / 4, x < w / 4) { (true, true) => (102, 240), (true, false) => (42, 26), (false, true) => (240, 118), _ => (128, 128) }; let i = w * h + y * w + x * 2; p[i] = u; p[i + 1] = v } }
        let sample = |d: &[u8]| -> windows::core::Result<IMFSample> { let b = MFCreateMemoryBuffer(d.len() as u32)?; let mut q = std::ptr::null_mut(); b.Lock(&mut q, None, None)?; std::ptr::copy_nonoverlapping(d.as_ptr(), q, d.len()); b.Unlock()?; b.SetCurrentLength(d.len() as u32)?; let s = MFCreateSample()?; s.AddBuffer(&b)?; Ok(s) };
        let s = sample(&p)?; s.SetSampleTime(self.n as i64 * 166_667)?; s.SetSampleDuration(166_667)?; self.n += 1;
        self.t.ProcessInput(0, &s, 0)?;
        let size = self.t.GetOutputStreamInfo(0)?.cbSize.max(4 << 20) as usize;
        let mut o = [MFT_OUTPUT_DATA_BUFFER { pSample: ManuallyDrop::new(Some(sample(&vec![0; size])?)), ..Default::default() }]; let mut st = 0;
        let r = self.t.ProcessOutput(0, &mut o, &mut st); let s = ManuallyDrop::take(&mut o[0].pSample);
        match r { Err(e) if e.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => return Ok(None), r => r? }
        let b = s.unwrap().ConvertToContiguousBuffer()?; let (mut q, mut n) = (std::ptr::null_mut(), 0); b.Lock(&mut q, None, Some(&mut n))?; let mut d = std::slice::from_raw_parts(q, n as usize).to_vec(); b.Unlock()?;
        let key = d.windows(4).take(400).any(|x| x[..3] == [0, 0, 1] && x[3] & 31 == 5);
        if key && !d.windows(4).take(100).any(|x| x[..3] == [0, 0, 1] && x[3] & 31 == 7) { let mut x = self.head.clone(); x.extend(d); d = x }
        Ok(Some((key, d)))
    }
}

/// The encrypted link: this PC and the pretend Mac are paired already, with a key Windows keeps, so the real window can connect.
fn secured(secs: u64) {
    use secure::{frame, mac_side::{meet, Met}, MOST};
    let (me, other, name) = (trust::Me::new().unwrap(), trust::Me::new().unwrap(), "Mac Side Screens trial");
    let pc = trust::Me::kept(name, false, true).unwrap().public_bytes().unwrap();
    std::fs::write("mac-link.txt", format!("id=\nat=127.0.0.1:47999\nkey={}\nchip=no\n", trust::b64(&me.public_bytes().unwrap()))).unwrap();
    let l = TcpListener::bind("127.0.0.1:47999").unwrap(); println!("READY"); l.set_nonblocking(true).unwrap();
    let (begin, mut turn) = (Instant::now(), 0);
    while begin.elapsed().as_secs() < secs {
        let Ok((mut s, _)) = l.accept() else { std::thread::sleep(Duration::from_millis(20)); continue };
        s.set_nonblocking(false).unwrap(); s.set_nodelay(true).unwrap(); turn += 1;
        let at = move || begin.elapsed().as_secs_f32();
        // The third connection meets a Mac with another key, to see the window refuse it.
        let (mut from, mut to, w, h) = match meet(&mut s, if turn == 3 { &other } else { &me }, &pc, false) {
            Ok(Met::Connected { from, to, right, w, h }) => { println!("{:.1} connection {turn} answered, right {right}, {w}x{h}", at()); (from, to, w, h) }
            Ok(_) => continue, Err(e) => { println!("{:.1} connection {turn} ended: {e}", at()); continue }
        };
        let mut r = s.try_clone().unwrap();
        std::thread::spawn(move || { while let Ok(m) = frame(&mut r, MOST).and_then(|b| from.open(&b)) { println!("{:.2} got {:x} {}", at(), m[0], String::from_utf8_lossy(&m[1..])) } println!("line {turn} closed") });
        let (mut e, start, mut i) = (unsafe { Enc::new(w as usize, h as usize) }.unwrap(), Instant::now(), 0u32);
        let _ = s.write_all(&to.seal(b"\x13hi").unwrap());
        // The first line breaks after 5 seconds. The second sends one changed byte after 8. The fourth rests with only pings, then says nothing at all.
        while start.elapsed().as_secs() < match turn { 1 => 5, 2 => 9, _ => 4 } {
            if let Some((key, d)) = unsafe { e.next() }.unwrap() {
                let mut m = vec![0x10, key as u8]; m.extend((start.elapsed().as_secs_f64() * 1000.0).to_le_bytes()); m.extend(d);
                let mut f = to.seal(&m).unwrap(); if turn == 2 && start.elapsed().as_secs() >= 8 { f[40] ^= 1 }
                if s.write_all(&f).is_err() { println!("{:.1} the window hung up on {turn}", at()); break }
            }
            i += 1; if let Some(t) = (Duration::from_micros(16_667) * i).checked_sub(start.elapsed()) { std::thread::sleep(t) }
        }
        if turn > 3 {
            for n in 0..4 { println!("{:.2} ping {n}, no picture", at()); let _ = s.write_all(&to.seal(format!("\x13{n}").as_bytes()).unwrap()); std::thread::sleep(Duration::from_secs(2)) }
            println!("{:.1} silent from here", at()); std::thread::sleep(Duration::from_secs(18));
        }
        let _ = s.shutdown(std::net::Shutdown::Both);
    }
    trust::Me::remove(name, false);
}
fn main() {
    let secs: u64 = std::env::args().nth(1).and_then(|v| v.parse().ok()).unwrap_or(20);
    unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).unwrap(); MFStartup(MF_VERSION, MFSTARTUP_FULL).unwrap(); }
    std::thread::spawn(move || { std::thread::sleep(Duration::from_secs(secs + 20)); std::process::exit(1) });
    secured(secs)
}
