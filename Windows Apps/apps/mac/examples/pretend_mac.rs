//! A pretend Mac for tests: real H.264 video of a moving bar over known colours, and a list of everything the window sends back.
#[path = "../src/trust.rs"]
mod trust;
use std::{io::{Read, Write}, mem::ManuallyDrop, net::{TcpListener, TcpStream}, time::{Duration, Instant}};
use windows::{core::Interface, Win32::{Media::MediaFoundation::*, System::Com::*}};

fn msg(s: &mut TcpStream, kind: u8, d: &[u8]) -> std::io::Result<()> {
    let mut o = vec![0x80 | kind];
    match d.len() { n @ 0..=125 => o.push(n as u8), n @ 126..=65535 => { o.push(126); o.extend((n as u16).to_be_bytes()) } n => { o.push(127); o.extend((n as u64).to_be_bytes()) } }
    o.extend(d); s.write_all(&o)
}
fn read(s: &mut TcpStream) -> std::io::Result<(u8, String)> {
    let mut h = [0; 2]; s.read_exact(&mut h)?;
    let n = match h[1] & 127 { 126 => { let mut b = [0; 2]; s.read_exact(&mut b)?; u16::from_be_bytes(b) as usize } n => n as usize };
    let mut k = [0; 4]; s.read_exact(&mut k)?; let mut d = vec![0; n]; s.read_exact(&mut d)?;
    for (i, b) in d.iter_mut().enumerate() { *b ^= k[i & 3] }
    Ok((h[0] & 15, String::from_utf8_lossy(&d).into()))
}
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
fn main() {
    let secs: u64 = std::env::args().nth(1).and_then(|v| v.parse().ok()).unwrap_or(20);
    unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).unwrap(); MFStartup(MF_VERSION, MFSTARTUP_FULL).unwrap(); }
    let mode = std::env::args().nth(2).unwrap_or_default(); let pc = std::env::args().nth(3).unwrap_or_default();
    let me = trust::Me::new(None).unwrap(); if !mode.is_empty() { std::fs::write("paired.txt", me.public().unwrap()).unwrap(); }
    let me = if mode == "impostor" { trust::Me::new(None).unwrap() } else { me };
    let begin = Instant::now(); std::thread::spawn(move || { std::thread::sleep(Duration::from_secs(secs)); std::process::exit(0) });
    let l = TcpListener::bind("127.0.0.1:47999").unwrap(); println!("READY");
    for (turn, s) in l.incoming().enumerate() {
        let mut s = s.unwrap(); s.set_nodelay(true).unwrap(); let mut b = [0; 2048]; let n = s.read(&mut b).unwrap_or(0);
        println!("{:.1} connection {turn}, upgrade asked: {}", begin.elapsed().as_secs_f32(), String::from_utf8_lossy(&b[..n]).contains("Upgrade: websocket"));
        if s.write_all(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n").is_err() { continue }
        let Ok((_, hello)) = read(&mut s) else { continue }; println!("hello, shared key in it: {}", hello.contains("token"));
        let v: serde_json::Value = serde_json::from_str(&hello).unwrap(); let (w, h) = (v["w"].as_u64().unwrap() as usize, v["h"].as_u64().unwrap() as usize);
        if !mode.is_empty() {
            let (n, m, side) = (v["nonce"].as_str().unwrap().to_string(), trust::nonce().unwrap(), v["side"].as_str().unwrap().to_string());
            let t = |who| trust::words(who, &n, &m, &side, w as u32, h as u32);
            let _ = msg(&mut s, 1, serde_json::json!({ "v": 2, "nonce": m, "sig": me.sign(&t("mac")).unwrap() }).to_string().as_bytes());
            let Ok((_, a)) = read(&mut s) else { println!("the window hung up without answering"); continue };
            let a: serde_json::Value = serde_json::from_str(&a).unwrap(); let ok = trust::signed(&pc, &t("pc"), a["sig"].as_str().unwrap_or(""));
            println!("the PC proved itself: {ok}"); if !ok { continue }
        }
        let mut r = s.try_clone().unwrap(); std::thread::spawn(move || { while let Ok((k, t)) = read(&mut r) { println!("{:.2} got {k} {t}", begin.elapsed().as_secs_f32()) } println!("line closed") });
        if mode == "resting" { let _ = msg(&mut s, 1, "Your keyboard and mouse are on the Mac\nThe picture comes back when they return to this PC.".as_bytes()); std::thread::sleep(Duration::from_secs(16)); println!("pictures start again") }
        let mut e = unsafe { Enc::new(w, h) }.unwrap(); let _ = msg(&mut s, 9, b"hi"); let start = Instant::now(); let mut i = 0u32;
        loop {
            // The first connection breaks after 5 seconds, to see the window come back by itself.
            if turn == 0 && mode != "resting" && start.elapsed().as_secs() >= 5 { let _ = s.shutdown(std::net::Shutdown::Both); break }
            if let Some((key, d)) = unsafe { e.next() }.unwrap() { let mut m = vec![key as u8]; m.extend((start.elapsed().as_secs_f64() * 1000.0).to_le_bytes()); m.extend(d); if msg(&mut s, 2, &m).is_err() { break } }
            i += 1; if let Some(t) = (Duration::from_micros(16_667) * i).checked_sub(start.elapsed()) { std::thread::sleep(t) }
        }
    }
}
