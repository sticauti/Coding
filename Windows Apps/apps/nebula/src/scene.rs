//! The sky itself: what is where and how it moves. The few dozen heavy bodies are moved here; the thousands of stars on the graphics card.
use crate::{gpu::Gpu, stars::{CATC, CATN}};

pub const GX: usize = 64;
pub const GY: usize = 36;
pub const CELL: usize = 32;
const MAXH: usize = 54;
const GC: f32 = 0.18;
const T: f32 = 0.6;
const CAM: f32 = 0.1;
/// Where the light tiles bent around black holes are counted from: 12 by 12 around each.
const LENSQ: usize = 12;

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Tune { pub stars: usize, pub bh: usize, pub neb: usize, pub tw: usize, pub ev: usize, pub ts: usize, pub fps: usize, pub rest: usize }
/// The same choices as on the Mac.
impl Default for Tune { fn default() -> Self { Tune { stars: 0, bh: 3, neb: 4, tw: 2, ev: 2, ts: 0, fps: 1, rest: 1 } } }
impl Tune { pub fn count(&self) -> usize { [10240, 24576, 50176][self.stars.min(2)] } }

pub struct Rng(u64);
impl Rng {
    pub fn new(s: u64) -> Self { Rng(s.wrapping_mul(0x9E3779B97F4A7C15) | 1) }
    fn next(&mut self) -> u64 { self.0 ^= self.0 << 13; self.0 ^= self.0 >> 7; self.0 ^= self.0 << 17; self.0.wrapping_mul(0x2545F4914F6CDD1D) }
    pub fn f(&mut self) -> f32 { (self.next() >> 40) as f32 / (1u64 << 24) as f32 }
    fn d(&mut self) -> f64 { (self.next() >> 11) as f64 / (1u64 << 53) as f64 }
    fn n(&mut self, n: usize) -> usize { (self.next() >> 33) as usize % n }
}
pub fn now_seed() -> u64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(7) }

macro_rules! numbers { ($n:ident { $($f:ident),* }) => {
    #[derive(Clone, Copy, Default)] pub struct $n { $(pub $f: f64f!($f)),* }
    impl $n { fn pack(&self, v: &mut Vec<f64>) { $(v.push(self.$f as f64);)* } fn unpack(i: &mut impl Iterator<Item = f64>) -> Option<Self> { Some(Self { $($f: i.next()? as _),* }) } }
} }
macro_rules! f64f { (born) => { f64 }; (life) => { f64 }; ($f:ident) => { f32 } }
// bh (black hole), wd (white dwarf), dead and dive are 0 or 1
numbers!(Body { x, y, z, vx, vy, vz, m, bh, wd, age, temp, spin, sz, flare, dead, dive, px, py, pz, pvx, pvy });
numbers!(Halo { x, y, r, born, life, pa, inc, z, tw });
impl Body {
    fn size(&mut self) { self.sz = 0.7 + self.m.cbrt() * 0.42 }
    fn mark(&mut self) { (self.px, self.py, self.pz, self.pvx, self.pvy) = (self.x, self.y, self.z, self.vx, self.vy) }
    fn hole(&self) -> bool { self.bh > 0.0 }
}
#[derive(Clone, Copy)]
struct Comet { x: f32, y: f32, vx: f32, vy: f32, t0: f64, t: f64, sx: f32, sy: f32 }
#[repr(C)] #[derive(Clone, Copy, Default)]
pub struct Quad { pub a: [f32; 4], pub b: [f32; 4], pub c: [f32; 4] }
#[repr(C)] #[derive(Clone, Copy, Default)]
pub struct Job { pub h: [f32; 8], pub c1: [[f32; 4]; 7], pub c2: [[f32; 4]; 7] }

/// Lists for one picture, filled by the scene and handed to the card.
pub struct Lists { pub quads: Vec<Quad>, pub holes: usize, pub lights: usize, pub clouds: [Quad; 10], pub sky: Vec<[f32; 4]>, pub lens: Vec<[f32; 4]>, pub far: Vec<[f32; 8]>, pub new_sky: bool, pub new_lens: bool }

pub struct Scene {
    pub w: f32, pub h: f32, pub dg: usize, pub cn: usize, pub np: usize, pub tune: Tune,
    pub hash: Vec<f32>, perm: Vec<u8>, rand: Vec<f32>, seed0: u64, rng: Rng, lst: f64, lat: f64,
    pub u: [f32; 188], pub heavy: [f32; 320], pub stars: Vec<f32>, far: Vec<[f32; 8]>,
    hs: Vec<Body>, halos: Vec<Halo>, clouds: Vec<[f32; 7]>, clock: f64, run: f64, sim_t: f64, cam_t: f64, phase: f64, pub k: f32, acc: f32, tick: u32, seed: u32,
    gals: Vec<[f32; 16]>, bursts: Vec<[f32; 8]>, ripples: Vec<(f32, f32, f64, f32)>, flashes: Vec<(f32, f32, f64, f32)>, comets: Vec<Comet>, next_ev: f64,
    pub grabbed: bool, at: (f32, f32), g: (f32, f32), gv: (f32, f32), last_down: (f64, f32, f32), settle: f64, was_live: bool, drift: (f32, f32),
    pub bg_a: usize, pub bg_fade: f32, bg_row: i32, pub jobs: [Job; 2], bg_n: f32, bg_wait: f64, twk: [[f32; 4]; 8], mesh_due: bool, sky_ticks: u32, sum: Vec<i32>, aimed: Vec<[f32; 3]>, pub lists: Lists,
}

fn wrap(a: f32, b: f32) -> f32 { let r = a % b; if r < 0.0 { r + b } else { r } }
fn smooth(x: f64) -> f64 { let t = x.clamp(0.0, 1.0); t * t * (3.0 - 2.0 * t) }
fn bits(n: usize) -> f32 { f32::from_bits(n as u32) }
fn mod360(x: f64) -> f64 { x.rem_euclid(360.0) }

/// Roughly where this PC is, from its time zone, so the real bright stars are the ones above it.
fn place() -> (f64, f64) {
    use windows::Win32::System::Time::*;
    let mut z = DYNAMIC_TIME_ZONE_INFORMATION::default();
    unsafe { GetDynamicTimeZoneInformation(&mut z); }
    let n = String::from_utf16_lossy(&z.TimeZoneKeyName);
    let known = [("Pacific Standard", 34.05, -118.25), ("Mountain Standard", 39.74, -104.99), ("US Mountain", 33.45, -112.07), ("Central Standard", 41.88, -87.63), ("Eastern Standard", 40.71, -74.0), ("Alaskan", 61.2, -149.9), ("Hawaiian", 21.3, -157.86), ("GMT Standard", 51.5, -0.13), ("Romance", 48.86, 2.35), ("W. Europe", 52.52, 13.4), ("Tokyo", 35.68, 139.69), ("China", 31.23, 121.47), ("India", 28.61, 77.2), ("Arabian", 25.2, 55.27), ("Singapore", 1.35, 103.82), ("AUS Eastern", -33.87, 151.21), ("New Zealand", -36.85, 174.76), ("South Africa", -26.2, 28.05), ("E. South America", -23.55, -46.63)];
    known.iter().find(|k| n.starts_with(k.0)).map_or((40.0, -(z.Bias as f64) / 4.0), |k| (k.1, k.2))
}

impl Scene {
    pub fn new(w: i32, h: i32, tune: Tune, seed: u64) -> Self {
        let (wf, hf) = (w as f32, h as f32);
        let dg = ((wf.hypot(hf) * 1.08).ceil() as usize).next_multiple_of(2);
        let mut r = Rng::new(seed);
        let mut perm: Vec<u8> = (0..=255).collect();
        for i in (1..256).rev() { perm.swap(i, r.n(i + 1)) }
        let rand: Vec<f32> = (0..256).map(|_| r.f()).collect();
        let hash = (0..65536).map(|i| rand[perm[((i & 255) + perm[i >> 8] as usize) & 255] as usize]).collect();
        let (lat, lon) = place();
        let days = now_seed() as f64 / 1e9 / 86400.0 + 2440587.5 - 2451545.0;
        let twk = std::array::from_fn(|_| [r.f() * wf, r.f() * hf, r.f() * 100.0, 0.6 + r.f() * 0.4]);
        let cn = dg.div_ceil(CELL);
        let mut s = Scene {
            w: wf, h: hf, dg, cn, np: tune.count(), tune, hash, perm, rand, seed0: seed, lst: mod360(280.46061837 + 360.98564736629 * days + lon), lat,
            u: [0.0; 188], heavy: [0.0; 320], stars: vec![], far: vec![], hs: vec![], halos: vec![], clouds: vec![], clock: 0.0, run: 0.0, sim_t: 0.0, cam_t: 0.0, phase: 0.0, k: 1.0, acc: 0.0, tick: 0, seed: seed as u32 | 1,
            gals: vec![], bursts: vec![], ripples: vec![], flashes: vec![], comets: vec![], next_ev: 0.0, grabbed: false, at: (0.0, 0.0), g: (0.0, 0.0), gv: (0.0, 0.0), last_down: (-9.0, 0.0, 0.0), settle: 0.0, was_live: false, drift: (0.0, 0.0),
            bg_a: 0, bg_fade: 0.0, bg_row: -1, jobs: [Job::default(); 2], bg_n: 1.0, bg_wait: 0.0, twk, mesh_due: true, sky_ticks: 0, sum: vec![0; (cn + 1) * (cn + 1)], aimed: vec![], rng: r,
            lists: Lists { quads: vec![], holes: 0, lights: 0, clouds: [Quad::default(); 10], sky: vec![], lens: vec![], far: vec![], new_sky: true, new_lens: true },
        };
        s.make_far();
        s.jobs[0] = s.make_job(0.0);
        s
    }
    fn rate(&self) -> f32 { 60.0 * [0.053, 0.15, 0.4, 1.0][self.tune.ts.min(3)] }
    /// How much slower than the first "Slow" this runs: the hand's pull is scaled up to match, so it feels the same at any pace.
    fn pace(&self) -> f32 { if self.tune.ts == 0 { 0.08 / 0.053 } else { 1.0 } }
    pub fn live(&self) -> bool { self.grabbed || self.settle > 0.0 }
    pub fn retune(&mut self, t: Tune) { self.tune = t; self.next_ev = self.clock + self.ev_gap() }
    fn ev_gap(&mut self) -> f64 { let e = [0.0, 3.0, 1.0, 0.25][self.tune.ev.min(3)]; if e == 0.0 { f64::INFINITY } else { (5400.0 + self.rng.d() * 16200.0) * e } }

    /// The card is new (first start, or back after a game). Fills it from what is remembered, or makes the first moments.
    pub fn wake(&mut self, gpu: &mut Gpu) {
        (self.mesh_due, self.was_live) = (true, false);
        self.aimed.clear(); gpu.lit = [None, None];
        for s in [self.bg_a, 1 - self.bg_a] {
            // The next backdrop is finished if a fade is under way, or half made if not; a half-made one is just started again.
            if s == self.bg_a || self.bg_fade > 0.0 || self.bg_row >= self.dg as i32 { gpu.backdrop(s, &self.jobs[s], 0, self.dg); gpu.note(s); } else if self.bg_row > 0 { self.bg_row = 0 }
        }
        if self.stars.len() == self.np * 8 { gpu.put_stars(&self.stars); self.k = 1.0; self.acc = T; self.common(); gpu.no_field(); }
        else { self.begin(gpu) }
        for b in &mut self.hs { b.mark() }
    }
    /// Takes everything back from the card, so nothing is lost when it is let go.
    pub fn rest(&mut self, gpu: &mut Gpu) { if self.was_live || self.k < 1.0 { self.bake(gpu) } self.stars = gpu.get_stars(self.np); self.grabbed = false; self.settle = 0.0 }

    // ---- first moments ----
    fn begin(&mut self, gpu: &mut Gpu) {
        let (w, h, np) = (self.w, self.h, self.np);
        let fix = (np as f32 * 0.18) as usize;
        for _ in 0..5 { let r = &mut self.rng; self.clouds.push([r.f() * w, r.f() * h, 120.0 + r.f() * 160.0, (r.f() - 0.5) * 0.3, (r.f() - 0.5) * 0.3, r.f() * 6.0, (r.f() - 0.5) * 2e-4]) }
        let mut s = Vec::with_capacity(np * 8);
        for i in 0..np {
            let r = &mut self.rng;
            if i < fix { s.extend([r.f() * w, r.f() * h, r.f() * 100.0, 0.0, 1.0, 0.0, if r.f() < 0.3 { 60.0 + r.f() * 40.0 } else { r.f() * 40.0 }, 1e6]); continue }
            let (mut x, mut y) = (r.f() * w, r.f() * h);
            let q = r.f();
            if r.f() < 0.2 { let c = self.clouds[r.n(5)]; let (a, d) = (r.f() * 6.283, r.f().sqrt() * c[2] * 0.7); x = wrap(c[0] + a.cos() * d, w); y = wrap(c[1] + a.sin() * d, h) }
            s.extend([x, y, (r.f() - 0.5) * 0.3, (r.f() - 0.5) * 0.3, if q < 0.8 { 1.0 } else if q < 0.97 { 4.0 + r.f() * 6.0 } else { 30.0 + r.f() * 80.0 }, r.f() * 95.0, (r.f() * 2.0 - 1.0) * 320.0, 0.0]);
        }
        gpu.put_stars(&s);
        for _ in 0..34 { let r = &mut self.rng; let b = Body { x: r.f() * w, y: r.f() * h, vx: (r.f() - 0.5) * 0.3, vy: (r.f() - 0.5) * 0.3, m: 150.0 + r.f().powi(2) * 900.0, age: r.f() * 70.0, ..self.body() }; self.add(b) }
        let c = self.tune.bh; let n = c as f32;
        for j in 0..c {
            let r = &mut self.rng;
            let (x, y) = (w * (j as f32 + 0.5) / n + (r.f() - 0.5) * 40.0, h * if c > 2 { if j % 2 == 1 { 0.7 } else { 0.3 } } else { 0.3 + 0.4 * r.f() });
            let (vx, vy, m) = ((r.f() - 0.5) * 0.1, (r.f() - 0.5) * 0.1, (3000.0 + r.f() * 2500.0) * (2.5 / n).min(1.0));
            self.galaxy(x, y, true, (vx, vy), m, np as f32 * (0.42 / n.max(1.0)).min(0.14), if c > 2 { w / n * 0.32 } else { 0.0 });
        }
        self.common(); gpu.no_field();
        for i in 0..160 { self.advance(gpu, 1.5, i % 3 == 0); if i % 3 == 0 { gpu.field_now() } }
        self.flashes.clear(); self.ripples.clear();
        self.next_ev = self.clock + self.ev_gap();
    }
    fn body(&mut self) -> Body { let r = &mut self.rng; Body { z: (r.f() * 2.0 - 1.0) * 300.0, m: 300.0, temp: r.f(), spin: if r.f() < 0.5 { 1.0 } else { -1.0 }, sz: 1.0, flare: -1.0, dive: (r.f() < 0.1) as u8 as f32, ..Default::default() } }
    fn add(&mut self, mut b: Body) {
        b.size(); b.mark();
        if self.hs.len() >= MAXH {
            let Some(k) = (0..self.hs.len()).filter(|i| !self.hs[*i].hole()).min_by(|a, b| self.hs[*a].m.total_cmp(&self.hs[*b].m)) else { return };
            self.hs.remove(k);
        }
        self.hs.push(b);
    }
    fn hole(&mut self, x: f32, y: f32) { let b = Body { x, y, z: 0.0, m: 5000.0, bh: 1.0, ..self.body() }; self.add(b); self.flash(x, y, 4.0); self.ripples.push((x, y, self.clock, 0.6)) }
    #[allow(clippy::too_many_arguments)]
    fn galaxy(&mut self, x: f32, y: f32, quiet: bool, v: (f32, f32), m: f32, n: f32, r: f32) {
        let q = &mut self.rng;
        let (gz, pa, inc) = (if quiet { (q.f() * 2.0 - 1.0) * 220.0 } else { 0.0 }, q.f() * 6.283, 0.5 + q.f() * 0.8);
        let cnt = if n > 0.0 { n } else { self.np as f32 * 0.16 };
        let free = self.np - (self.np as f32 * 0.18) as usize;
        let g = [x, y, cnt / free as f32 / 0.97, if r > 0.0 { r } else { 170.0 + q.f() * 90.0 }, m, 2.0 + (q.f() * 2.0).floor(), if q.f() < 0.5 { 1.0 } else { -1.0 }, q.f() * 6.283, 0.0, v.0, v.1, 0.0, pa.cos(), pa.sin(), inc.cos(), gz];
        let b = Body { x, y, z: gz, m, bh: 1.0, vx: v.0, vy: v.1, ..self.body() }; self.add(b);
        self.gals.push(g);
        if !quiet { self.flash(x, y, 5.0); self.ripples.push((x, y, self.clock, 1.0)) }
    }
    fn flash(&mut self, x: f32, y: f32, s: f32) { self.flashes.push((x, y, self.phase, s)); if self.flashes.len() > 6 { self.flashes.remove(0); } }

    // ---- your hand ----
    pub fn down(&mut self, x: f32, y: f32, now: f64, ctrl: bool) {
        self.at = (x, y);
        if ctrl { return self.galaxy(x, y, false, (0.0, 0.0), 3500.0, 0.0, 0.0) }
        let (t, lx, ly) = self.last_down;
        if now - t < 0.35 && (x - lx).hypot(y - ly) < 20.0 { self.last_down.0 = -9.0; self.up(); return self.hole(x, y) }
        self.last_down = (now, x, y); (self.g, self.gv, self.grabbed) = ((x, y), (0.0, 0.0), true);
    }
    pub fn pull(&mut self, x: f32, y: f32) { self.at = (x, y) }
    pub fn up(&mut self) { if self.grabbed { self.grabbed = false; self.settle = 1.5 } }

    // ---- heavy bodies: big stars and black holes ----
    fn collide(&mut self, j: usize, i: usize) {
        let (a, b) = (self.hs[j], self.hs[i]);
        let (rv, m) = ((a.vx - b.vx).hypot(a.vy - b.vy), a.m + b.m);
        let (nx, ny) = ((a.vx * a.m + b.vx * b.m) / m, (a.vy * a.m + b.vy * b.m) / m);
        if a.hole() && b.hole() { self.ripples.push((a.x, a.y, self.clock, (m / 4000.0).min(3.0))); self.flash(a.x, a.y, 6.0) }
        if a.hole() || b.hole() {
            let (k, o) = if a.hole() { (j, i) } else { (i, j) };
            let h = &mut self.hs[k]; (h.m, h.vx, h.vy) = (m.min(26000.0), nx, ny); h.size();
            let o = &mut self.hs[o]; o.dead = 1.0; let (x, y) = (o.x, o.y); return self.flash(x, y, 1.0);
        }
        self.hs[i].dead = 1.0;
        let h = &mut self.hs[j]; (h.vx, h.vy) = (nx, ny);
        if (a.wd + b.wd > 0.0 && rv > 1.0) || (a.wd > 0.0 && b.wd > 0.0) { self.pop(j); self.hs[j].dead = 1.0; return }
        h.m = m; h.wd = 0.0; if m > 4000.0 { h.bh = 1.0 } h.size();
        self.flash(a.x, a.y, if m > 2500.0 && rv > 0.5 { 4.0 } else { 0.6 });
    }
    fn pop(&mut self, i: usize) { let h = self.hs[i]; self.flash(h.x, h.y, 3.0); self.bursts.push([h.x, h.y, h.sz, (h.m * 6.0).min(9000.0) / self.np as f32 * 1.4, h.vx, h.vy, h.z, 0.0]); if self.bursts.len() > 4 { self.bursts.remove(0); } }
    fn cell(&self, x: f32, y: f32) -> usize { ((y / self.h * GY as f32) as usize).min(GY - 1) * GX + ((x / self.w * GX as f32) as usize).min(GX - 1) }
    fn bodies(&mut self, fld: &[[f32; 4]], dt: f32) {
        let (w, h) = (self.w, self.h);
        self.clock += dt as f64; self.run += (dt / self.rate()) as f64;
        let clock = self.clock;
        self.ripples.retain(|r| clock - r.2 <= 400.0);
        for c in &mut self.clouds { c[0] = wrap(c[0] + c[3] * dt, w); c[1] = wrap(c[1] + c[4] * dt, h); c[5] += c[6] * dt }
        if clock > self.next_ev { self.next_ev = clock + self.ev_gap(); self.event() }
        for c in &mut self.comets { c.x += c.vx * dt; c.y += c.vy * dt }
        self.comets.retain(|c| clock - c.t0 <= c.t);
        for i in 0..self.hs.len() {
            if self.hs[i].dead > 0.0 { continue }
            if self.hs[i].flare >= 0.0 { self.hs[i].flare += dt; if self.hs[i].flare > 220.0 { self.pop(i); self.hs[i].dead = 1.0; continue } }
            let b = &mut self.hs[i];
            if !b.hole() && b.wd == 0.0 { b.age += dt * b.m.sqrt() / 400.0; if b.age > 100.0 { let big = b.m >= 300.0; if big { self.pop(i) } let b = &mut self.hs[i]; b.m = if big { (b.m * 0.2).max(60.0) } else { (b.m * 0.3).max(30.0) }; b.wd = 1.0; b.size() } }
        }
        let few = 34 - self.hs.iter().filter(|b| !b.hole()).count() as i32;
        if few > 0 && self.rng.f() < dt * 0.0015 * few as f32 {
            let r = &mut self.rng; let c = self.clouds[r.n(5)]; let (a, d) = (r.f() * 6.283, r.f() * c[2] * 0.5);
            let b = Body { x: wrap(c[0] + a.cos() * d, w), y: wrap(c[1] + a.sin() * d, h), vx: c[3], vy: c[4], m: 120.0 + r.f().powi(2) * 900.0, ..self.body() }; self.add(b)
        }
        let slow = 0.06 * 0.15 / (self.rate() / 60.0).max(0.03);
        self.drift = ((self.cam_t / 900.0).cos() as f32 * slow, (self.cam_t / 700.0).sin() as f32 * slow);
        let (ux, uy) = self.drift;
        let n = self.hs.len();
        for i in 0..n {
            let mut b = self.hs[i]; // worked on as a copy, written back below
            if b.dead > 0.0 { continue }
            let f = fld[self.cell(b.x, b.y)];
            let (mut ax, mut ay, mut az, mut near) = (f[0] * 0.55, f[1] * 0.55, 0.0, false);
            b.m += (f[2] * 2.0 * b.sz * dt * if b.hole() { 1.0 } else { 0.3 }).min(b.m * if b.hole() { 2e-5 } else { 1e-4 } * dt);
            let mut hit = false;
            for ji in 0..n {
                let j = self.hs[ji];
                if ji == i || j.dead > 0.0 { continue }
                let (dx, dy, dz) = (j.x - b.x, j.y - b.y, j.z - b.z);
                let (r2, rr) = (dx * dx + dy * dy + dz * dz, (j.sz + b.sz) * 0.8);
                if r2 < rr * rr { self.hs[i] = b; if j.m >= b.m { self.collide(ji, i) } else { self.collide(i, ji) } hit = true; break }
                let s2 = r2 + 100.0;
                let mut fo = GC * if j.hole() { 2.0 } else { 1.0 } * j.m / (s2 * s2.sqrt());
                if !j.hole() && r2 < 90000.0 { fo += GC * j.m * 0.0035 / s2 }
                if j.hole() { let q = r2 / (j.sz * j.sz * 676.0); fo /= 1.0 + q * q; if b.hole() { if r2 > 48400.0 { fo = 0.0 } else { fo *= 6.7 } } }
                ax += dx * fo; ay += dy * fo; az += dz * fo;
                near |= j.hole() && r2 < 6400.0;
                // falling past a black hole: bend into an orbit
                let (reach, r) = (j.sz * 10.0, r2.sqrt());
                if j.hole() && !b.hole() && b.dive == 0.0 && r < reach {
                    let (n, u) = ([dx / r, dy / r, dz / r], [b.vx - j.vx, b.vy - j.vy, b.vz - j.vz]);
                    let dot = |a: [f32; 3], b: [f32; 3]| a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
                    let (s, vr) = (dot(u, u).sqrt() + 1e-4, dot(u, n));
                    if vr > 0.0 {
                        let mut t: [f32; 3] = std::array::from_fn(|k| u[k] - n[k] * vr);
                        let mut tl = dot(t, t).sqrt();
                        if tl > 0.03 * s { t = t.map(|x| x / tl) } else { let q = n[0].hypot(n[1]) + 1e-4; t = [-n[1] / q, n[0] / q, 0.0]; tl = 0.0 }
                        let e = ((reach - r) / (reach * 0.72)).clamp(0.0, 1.0); let e = e * e * (3.0 - 2.0 * e) * 0.995 * s;
                        if tl < e { tl += (e - tl) * (dt * s / r * 8.0).min(1.0); let m = (s * s - tl * tl).max(0.0).sqrt(); b.vx = j.vx + t[0] * tl + n[0] * m; b.vy = j.vy + t[1] * tl + n[1] * m; b.vz = j.vz + t[2] * tl + n[2] * m }
                    }
                }
            }
            if hit { if self.hs[i].dead > 0.0 { continue } b = self.hs[i] }
            // black holes keep their distance and settle back to a normal size, so the sky never wears out
            if b.hole() {
                if b.m > 6000.0 { b.m -= b.m * 3e-4 * dt }
                ax *= 0.15; ay *= 0.15;
                let others = self.hs.iter().enumerate().filter(|(j, o)| *j != i && o.hole()).map(|(_, o)| (o.x, o.y, 1300.0, 220.0)).chain(self.halos.iter().map(|o| (o.x, o.y, h * 0.6, 0.0)));
                for (x, y, reach, close) in others {
                    let (mut dx, mut dy) = (b.x - x, b.y - y); dx -= w * (dx / w).round(); dy -= h * (dy / h).round();
                    let r = dx.hypot(dy) + 1.0; if r > close && r < reach { let f = (reach - r) / reach * 0.0012; ax += dx / r * f; ay += dy / r * f }
                }
                if b.y < h * 0.18 { ay += 0.0008 } else if b.y > h * 0.82 { ay -= 0.0008 }
                let v = b.vx.hypot(b.vy); if v > 0.12 { let q = 1.0 - ((v - 0.12) * 0.02 * dt).min(0.5); b.vx *= q; b.vy *= q }
            }
            if self.grabbed {
                let (r, p) = (130.0f32, self.pace());
                let (dx, dy) = (self.g.0 - b.x, self.g.1 - b.y); let (r2, c2) = (dx * dx + dy * dy, r * r * 0.12);
                let (f, q) = (0.55 * p * p * r * r / ((r2 + c2) * (r2 + c2).sqrt()), (-r2 / (r * r * 4.0)).exp());
                ax += dx * f + (self.gv.0 * p - b.vx) * 0.05 * p * q; ay += dy * f + (self.gv.1 * p - b.vy) * 0.05 * p * q;
            }
            b.vx += ax * dt; b.vy += ay * dt; b.vz = (b.vz + az * dt).clamp(-8.0, 8.0); b.z += b.vz * dt; if b.z.abs() > 320.0 && b.z * b.vz > 0.0 { b.vz *= -1.0 }
            let (cap, sp) = (if near { 18.0 } else { 8.0 }, b.vx.hypot(b.vy)); if sp > cap { b.vx *= cap / sp; b.vy *= cap / sp }
            b.x = wrap(b.x + (b.vx + ux) * dt, w); b.y = wrap(b.y + (b.vy + uy) * dt, h); if !b.hole() && b.m > 4000.0 { b.bh = 1.0; b.wd = 0.0 }
            b.size(); self.hs[i] = b;
        }
        self.hs.retain(|b| b.dead == 0.0);
        self.slow_galaxies();
    }
    fn event(&mut self) {
        let (w, h) = (self.w, self.h);
        if self.rng.f() < 0.5 {
            let c: Vec<usize> = (0..self.hs.len()).filter(|i| { let b = &self.hs[*i]; !b.hole() && b.wd == 0.0 && b.flare < 0.0 && b.m > 150.0 }).collect();
            if !c.is_empty() { let i = c[self.rng.n(c.len())]; self.hs[i].flare = 0.0 }
        } else {
            let r = &mut self.rng;
            let (side, a) = (r.f() < 0.5, r.f() * 6.283);
            let (sx, sy, ty, t) = (if side { -60.0 } else { w + 60.0 }, h * (0.15 + 0.7 * r.f()), h * (0.15 + 0.7 * r.f()), 900.0 + r.f() * 700.0);
            self.comets.push(Comet { x: sx, y: sy, vx: (if side { w + 60.0 } else { -60.0 } - sx) / t, vy: (ty - sy) / t, t0: self.clock, t: t as f64, sx: a.cos() * w * 2.0 + w / 2.0, sy: a.sin() * h * 2.0 + h / 2.0 })
        }
    }
    /// Little galaxies that gather by themselves, over hours of running time.
    fn slow_galaxies(&mut self) {
        let run = self.run;
        self.halos.retain(|h| run - h.born <= h.life);
        if self.halos.len() >= ((self.w / 1700.0) as usize).clamp(1, 4) { return }
        let (mut best, rad) = ((-1.0, 0.0, 0.0), self.h * (0.055 + 0.035 * self.rng.f()));
        for _ in 0..40 {
            let (x, y) = (self.w * (0.06 + 0.88 * self.rng.f()), self.h * (0.14 + 0.72 * self.rng.f()));
            let d = self.halos.iter().map(|h| (h.x - x).hypot(h.y - y)).chain(self.hs.iter().filter(|b| b.hole()).map(|b| (b.x - x).hypot(b.y - y))).fold(1e9, f32::min);
            if d > best.0 { best = (d, x, y) }
        }
        let r = &mut self.rng;
        self.halos.push(Halo { x: best.1, y: best.2, r: rad, born: run + self.halos.len() as f64 * 900.0, life: (18.0 + r.d() * 14.0) * 3600.0, pa: r.f() * 6.283, inc: 0.35 + r.f() * 0.75, z: (r.f() * 2.0 - 1.0) * 120.0, tw: if r.f() < 0.5 { 1.0 } else { -1.0 } });
    }
    fn strength(&self, h: &Halo) -> f32 { let a = self.run - h.born; if a <= 0.0 { 0.0 } else { (smooth(a / 5400.0) * smooth((h.life - a) / 5400.0)) as f32 } }

    // ---- one step of gravity ----
    fn common(&mut self) {
        let (cam, sim, dg) = (self.cam_t, self.sim_t, self.dg as f64);
        let (a, s) = (-sim / 780000.0 * 2.0 * std::f64::consts::PI * 1.0027, 1.02 + 0.04 * (0.5 + 0.5 * (sim / 160000.0).sin()));
        let va = (0.30 * CAM * (cam / 21.0).sin() as f32, 0.20 * CAM * (cam / 29.0 + 0.8).sin() as f32);
        let live = self.live();
        self.u[..20].copy_from_slice(&[self.w, self.h, GX as f32, GY as f32, va.0, va.1, self.drift.0, self.drift.1, (a.cos() * s) as f32, (a.sin() * s) as f32, ((sim / 90000.0).sin() * 0.02 * dg) as f32 + va.0 * 520.0, ((sim / 120000.0).cos() * 0.02 * dg) as f32 + va.1 * 520.0,
            1.0, self.dg as f32, (self.phase % 7200.0) as f32, [0.0, 0.5, 1.0][self.tune.tw.min(2)], self.k, if live { 0.0001 } else { T }, self.bg_fade, [0.6, 0.8, 1.0, 1.2, 1.4][self.tune.neb.min(4)]]);
    }
    fn advance(&mut self, gpu: &mut Gpu, dt: f32, field: bool) {
        for b in &mut self.hs { b.mark() }
        gpu.field_soon();
        self.bodies(&gpu.field, dt); self.common();
        self.seed = self.seed.wrapping_mul(1664525).wrapping_add(1013904223);
        let p = self.pace();
        self.u[20..36].copy_from_slice(&[dt, GC, f32::from_bits(self.seed), bits(self.hs.len().min(MAXH)), bits(self.ripples.len().min(4)), bits(self.bursts.len().min(4)), 0.0, bits(self.halos.len()), if self.grabbed { 1.0 } else { 0.0 }, self.g.0, self.g.1, 130.0, self.gv.0 * p, self.gv.1 * p, 0.55 * p * p, (self.clock % (2.0 * std::f64::consts::PI / 0.0011)) as f32]);
        for (i, r) in self.ripples.iter().rev().take(4).enumerate() { let a = (self.clock - r.2) as f32; self.u[36 + i * 4..40 + i * 4].copy_from_slice(&[r.0, r.1, a * 6.0, r.3 * (1.0 - a / 400.0)]) }
        for (i, c) in self.clouds.iter().enumerate() { self.u[52 + i * 4..55 + i * 4].copy_from_slice(&c[..3]) }
        for (i, b) in self.bursts.drain(..).take(4).enumerate() { self.u[72 + i * 4..76 + i * 4].copy_from_slice(&b[..4]); self.u[88 + i * 4..92 + i * 4].copy_from_slice(&b[4..]) }
        let g = if self.gals.is_empty() { [0.0; 16] } else { self.gals.remove(0) }; self.u[104..120].copy_from_slice(&g);
        for i in 0..self.halos.len().min(4) { let h = self.halos[i]; let s = self.strength(&h); self.u[156 + i * 4..160 + i * 4].copy_from_slice(&[h.x, h.y, h.r, s]); self.u[172 + i * 4..176 + i * 4].copy_from_slice(&[h.pa.cos(), h.pa.sin(), h.inc.cos(), h.tw * (h.z + 200.0)]) }
        self.heavy.fill(0.0);
        for (i, b) in self.hs.iter().take(MAXH).enumerate() { self.heavy[i * 4..i * 4 + 4].copy_from_slice(&[b.x, b.y, b.m, b.bh]); self.heavy[256 + i] = b.z }
        self.tick += 1;
        gpu.step(self, field);
    }
    fn bake(&mut self, gpu: &mut Gpu) {
        self.common(); gpu.bake(self);
        for i in 0..self.hs.len() { let p = self.place_of(&self.hs[i]); let (w, h, k) = (self.w, self.h, self.k); let b = &mut self.hs[i]; (b.x, b.y, b.z) = (wrap(p.0, w), wrap(p.1, h), p.2); b.vx = b.pvx + (b.vx - b.pvx) * k; b.vy = b.pvy + (b.vy - b.pvy) * k; b.mark() }
        self.k = 1.0; self.acc = T;
    }
    fn place_of(&self, b: &Body) -> (f32, f32, f32) {
        if self.k >= 1.0 { return (b.x, b.y, b.z) }
        let (mut dx, mut dy, k) = (b.x - b.px, b.y - b.py, self.k); dx -= self.w * (dx / self.w).round(); dy -= self.h * (dy / self.h).round();
        let (k2, k3, (ux, uy)) = (k * k, k * k * k, self.drift);
        let (a, p, c) = (3.0 * k2 - 2.0 * k3, (k3 - 2.0 * k2 + k) * T, (k3 - k2) * T);
        (b.px + dx * a + (b.pvx + ux) * p + (b.vx + ux) * c, b.py + dy * a + (b.pvy + uy) * p + (b.vy + uy) * c, b.pz + (b.z - b.pz) * k)
    }
    /// Moves everything on by `sec` real seconds, eased by `flow`.
    pub fn go(&mut self, gpu: &mut Gpu, sec: f64, flow: f64) {
        let s = sec * flow; let rate = self.rate();
        self.sim_t += s * rate as f64; self.cam_t += s; self.phase += s; self.settle = (self.settle - sec).max(0.0);
        let dt = s as f32 * rate;
        if self.live() {
            if !self.was_live { self.bake(gpu) }
            self.was_live = true;
            if self.grabbed {
                let per = sec as f32 * 30.0;
                let (f, e) = (1.0 - 0.4f32.powf(per), 1.0 - 0.7f32.powf(per));
                let n = (self.g.0 + (self.at.0 - self.g.0) * f, self.g.1 + (self.at.1 - self.g.1) * f);
                self.gv.0 += ((n.0 - self.g.0) / per.max(0.2) - self.gv.0) * e; self.gv.1 += ((n.1 - self.g.1) / per.max(0.2) - self.gv.1) * e; self.g = n;
            }
            (self.k, self.acc) = (1.0, T);
            if dt > 0.0 { let n = (dt / 1.5).ceil().max(1.0) as usize; for i in 0..n { let f = i == 0 && self.tick % 6 == 0; self.advance(gpu, dt / n as f32, f) } }
        } else {
            self.was_live = false; self.acc += dt; let mut g = 0;
            while self.acc >= T && g < 8 { self.acc -= T; let f = self.tick % 4 == 0; self.advance(gpu, T, f); g += 1 }
            if g == 8 { self.acc = 0.0 }
            self.k = (self.acc / T).min(1.0);
        }
        self.bg_wait += s; if self.bg_wait > 0.5 { self.bg_wait = 0.0; self.sky_tick(gpu) }
    }

    // ---- the slowly changing sky ----
    fn make_job(&mut self, so: f32) -> Job {
        let pal = [[0.95, 0.3, 0.35], [0.15, 0.45, 0.75], [0.2, 0.35, 0.9], [0.9, 0.55, 0.25], [0.25, 0.55, 0.85], [0.85, 0.25, 0.3], [0.12, 0.3, 0.7]];
        let (g, r) = (self.dg as f32, &mut self.rng);
        let mut j = Job { h: [g, so, self.lst as f32, if self.lat >= 0.0 { 1.0 } else { -1.0 }, (180.0 - self.lat.abs()) as f32, 1.0, 0.0, 0.0], ..Default::default() };
        for k in 0..7 {
            let (a, q) = (k as f32 / 7.0 * 6.283 + r.f() * 0.6, g * (0.15 + r.f() * 0.25));
            j.c1[k] = [g / 2.0 + a.cos() * q, g / 2.0 + a.sin() * q, g * (0.12 + r.f() * 0.14), r.f() * 50.0];
            j.c2[k] = [pal[k][0], pal[k][1], pal[k][2], 1.5 + r.f() * 2.0];
        }
        j
    }
    fn sky_tick(&mut self, gpu: &mut Gpu) {
        self.sky_ticks += 1; if self.sky_ticks % 8 == 0 { self.mesh_due = true }
        let (next, dg) = (1 - self.bg_a, self.dg as i32);
        if self.bg_fade == 0.0 && self.bg_row < 0 { self.jobs[next] = self.make_job(self.bg_n * 37.3); self.bg_n += 1.0; self.bg_row = 0 }
        if self.bg_row >= 0 && self.bg_row < dg { gpu.lit[next] = None; gpu.backdrop(next, &self.jobs[next], self.bg_row as usize, 16); self.bg_row += 16; if self.bg_row >= dg { gpu.note(next) } return }
        if self.bg_fade == 0.0 { self.mesh_due = true }
        self.bg_fade = (self.bg_fade + (self.rate() * self.pace() / 60.0 / 0.15).max(0.2) / 10800.0).min(1.0);
        if self.bg_fade >= 1.0 { self.bg_a = next; self.bg_fade = 0.0; self.bg_row = -1; self.mesh_due = true }
    }
    fn band(&self, x: f64, y: f64) -> f64 {
        let (r2d, dg, n) = (180.0 / std::f64::consts::PI, self.dg as f64, if self.lat >= 0.0 { 1.0 } else { -1.0 });
        let (dx, dy) = ((x - dg / 2.0) * n, y - dg / 2.0);
        let (d, a) = ((90.0 - dx.hypot(dy) / (dg / 2.0) * (180.0 - self.lat.abs())) * n / r2d, (self.lst - dx.atan2(dy) * r2d) / r2d);
        let (ag, g) = (192.85948 / r2d, 27.12825 / r2d);
        let b = (d.sin() * g.sin() + d.cos() * g.cos() * (a - ag).cos()).clamp(-1.0, 1.0).asin() * r2d;
        let l = mod360(122.93192 - (d.cos() * (a - ag).sin()).atan2(d.sin() * g.cos() - d.cos() * g.sin() * (a - ag).cos()) * r2d + 180.0) - 180.0;
        (-b * b / (242.0 * (1.0 + 0.35 * (l / r2d * 3.0).sin()))).exp()
    }
    fn make_far(&mut self) {
        let (mut r, d, n) = (Rng::new(self.seed0 ^ 0xFA5), self.dg as f64, if self.lat >= 0.0 { 1.0 } else { -1.0 });
        let mut v = Vec::with_capacity(15000);
        let mut st = |x: f64, y: f64, r: f64, c: [f32; 3], a: f64, k: f32| v.push([x as f32, y as f32, r as f32, a as f32, c[0] / 255.0, c[1] / 255.0, c[2] / 255.0, k]);
        for _ in 0..14000 {
            let (mut x, mut y) = (r.d() * d, r.d() * d);
            if r.d() < 0.55 { for _ in 0..8 { x = r.d() * d; y = r.d() * d; if r.d() < self.band(x, y) { break } } }
            let m = r.d(); let q = if m < 0.9 { 0.25 + r.d() * 0.5 } else if m < 0.985 { 0.7 + r.d() * 0.8 } else { 1.4 + r.d() * 1.2 };
            let t = r.d(); let c = if t < 0.15 { [255.0, 210.0, 170.0] } else if t < 0.3 { [170.0, 200.0, 255.0] } else if t < 0.35 { [255.0, 180.0, 150.0] } else { [255.0, 250.0, 245.0] };
            let a = 0.35 + r.d() * 0.65;
            if q > 1.3 { st(x, y, q * 6.0, c, 0.35, 1.0) } st(x, y, q, c, a, 0.0);
        }
        for (i, k) in CATC.iter().enumerate() {
            let (ra, de, m) = (CATN[i * 3] as f64, CATN[i * 3 + 1] as f64, CATN[i * 3 + 2] as f64);
            let q = (90.0 - de * n) / (180.0 - self.lat.abs()) * d / 2.0; if q > d / 2.0 * 1.02 { continue }
            let h = (self.lst - ra * 15.0).to_radians(); let (x, y) = (d / 2.0 + n * h.sin() * q, d / 2.0 + h.cos() * q);
            let c = match k { b'B' => [170.0, 195.0, 255.0], b'A' => [215.0, 225.0, 255.0], b'F' => [250.0, 250.0, 245.0], b'G' => [255.0, 240.0, 210.0], b'K' => [255.0, 205.0, 150.0], _ => [255.0, 170.0, 120.0] };
            let sz = (1.9 - 0.42 * m).max(0.55);
            if m < 1.6 { st(x, y, sz * 5.0, c, 0.28, 1.0) } st(x, y, sz, c, (0.55 + 0.25 * (3.0 - m)).min(1.0), 0.0);
        }
        self.far = v;
    }
    fn noise(&self, x: f32, y: f32) -> f32 {
        let (fx, fy) = (x.floor(), y.floor()); let (i, j, a, b) = (fx as i32, fy as i32, x - fx, y - fy);
        let p = |i: i32| self.perm[(i & 255) as usize] as i32; let at = |i: i32, j: i32| self.rand[p((i & 255) + p(j)) as usize];
        let (u, v) = (a * a * (3.0 - 2.0 * a), b * b * (3.0 - 2.0 * b)); let (a, b, c, e) = (at(i, j), at(i + 1, j), at(i, j + 1), at(i + 1, j + 1));
        a + (b - a) * u + (c - a) * v + (a - b - c + e) * u * v
    }
    fn fbm(&self, mut x: f32, mut y: f32, o: u32) -> f32 { let (mut t, mut a) = (0.0, 0.5); for _ in 0..o { t += a * self.noise(x, y); x = x * 2.03 + 3.1; y = y * 2.03 + 1.7; a *= 0.5 } t }
    /// The five soft clouds, and the list of their 16-pixel tiles that hold any light.
    pub fn make_clouds(&self) -> (Vec<Vec<u8>>, Vec<[u16; 4]>) {
        let col = [[230.0, 90.0, 100.0], [80.0, 140.0, 230.0], [220.0, 150.0, 80.0], [200.0, 80.0, 110.0], [60.0, 120.0, 200.0f32]];
        let (mut pics, mut puffs, mut r, s) = (vec![], vec![], Rng::new(self.seed0 ^ 0xC10D), 256usize);
        for (i, c) in col.iter().enumerate() {
            let (o, mut d) = (r.f() * 90.0, vec![0u8; s * s * 4]);
            for y in 0..s { for x in 0..s {
                let (a, b) = ((x as f32 - 128.0) / 128.0, (y as f32 - 128.0) / 128.0); let q = a * a + b * b; if q > 1.0 { continue }
                let (n, fl) = (self.fbm(a * 2.2 + o, b * 2.2 + o, 5), 1.0 - (self.fbm(a * 4.0 + o, b * 4.0, 4) * 2.0 - 1.0).abs());
                let v = ((1.0 - q).powf(1.6) * ((n - 0.35).max(0.0) * 1.6 + fl.powi(8) * 0.5) * 170.0).min(255.0) / 255.0;
                let p = (y * s + x) * 4; for k in 0..3 { d[p + k] = (c[k] * v) as u8 } d[p + 3] = (v * 255.0) as u8;
            } }
            let lit: Vec<(usize, usize)> = (0..256).map(|t| (t % 16, t / 16)).filter(|(cx, cy)| (((cy * 16).max(1) - 1)..(cy * 16 + 17).min(s)).any(|y| (((cx * 16).max(1) - 1)..(cx * 16 + 17).min(s)).any(|x| d[(y * s + x) * 4..][..3].iter().any(|v| *v > 3)))).collect();
            for l in 0..2 { puffs.extend(lit.iter().map(|t| [(i * 2 + l) as u16, t.0 as u16, t.1 as u16, i as u16])) }
            pics.push(d);
        }
        (pics, puffs)
    }

    // ---- what one picture holds ----
    pub fn prepare(&mut self, gpu: &mut Gpu) {
        self.common();
        let (w, h, va, phase) = (self.w, self.h, (self.u[4], self.u[5]), self.phase);
        let on = |x: f32, y: f32, z: f32| (wrap(x + z * va.0, w), wrap(y + z * va.1, h));
        let (mut q, mut b) = (std::mem::take(&mut self.lists.quads), 0); q.clear(); self.heavy.fill(0.0);
        let light = |q: &mut Vec<Quad>, p: (f32, f32), r: f32, z: f32, c: [f32; 3], a: f32, s: [f32; 4]| if q.len() < 100 { q.push(Quad { a: [p.0, p.1, r, z], b: [c[0] * a / 255.0, c[1] * a / 255.0, c[2] * a / 255.0, a], c: s }) };
        let at: Vec<(f32, f32, f32)> = self.hs.iter().map(|b| self.place_of(b)).collect();
        for (o, p) in self.hs.iter().zip(&at).filter(|(o, _)| o.hole()) {
            let s = on(p.0, p.1, p.2);
            if b < 9 { self.heavy[(63 - b) * 4..(64 - b) * 4].copy_from_slice(&[p.0, p.1, 0.7 + o.m.cbrt() * 0.42, 1.0]); self.heavy[256 + 63 - b] = p.2; self.u[120 + b * 4..124 + b * 4].copy_from_slice(&[s.0, s.1, o.sz * 2.3, 0.0]); b += 1 }
            let r = o.sz * 0.78; light(&mut q, s, r * 2.2, 1.0, [0.0; 3], 1.0, [2.0, r, (gpu.field[self.cell(o.x, o.y)][2] * 60.0).min(1.0), o.spin]);
        }
        self.u[26] = bits(b); self.lists.holes = q.len();
        self.flashes.retain(|f| phase - f.2 <= 1.8);
        for f in &self.flashes { let k = ((phase - f.2) / 1.8) as f32; let r = 4.0 + f.3 * 14.0 * k.max(0.0).sqrt(); light(&mut q, on(f.0, f.1, 0.0), r + 1.0, 1.0, [255.0, 210.0, 160.0], (1.0 - k) * (1.0 - k) * 0.175, [-1.0, r, 0.0, (1.0 - k) * 0.35]) }
        for (o, p) in self.hs.iter().zip(&at).filter(|(o, _)| !o.hole()) {
            let s = on(p.0, p.1, p.2);
            if o.wd > 0.0 { light(&mut q, s, 2.0, 1.0, [215.0, 230.0, 255.0], 0.95, [1.0, 0.0, 0.0, 0.0]); continue }
            let z = o.sz * (1.0 - p.2 / 620.0).clamp(0.55, 1.7); let sp = o.m > 700.0 && o.temp > 0.55;
            let (g, l) = if sp { (z * (0.7 + (o.m / 2500.0).min(0.8)), z * (2.5 + (o.m / 500.0).min(4.0))) } else { (0.0, 0.0) };
            let t = ((o.m - 100.0) / 900.0).min(1.0) * 0.6 + 0.4 * o.temp - (o.age / 100.0).min(1.0) * 0.6;
            let c = if t > 0.6 { [170.0, 195.0, 255.0] } else if t > 0.35 { [235.0, 240.0, 255.0] } else if t > 0.15 { [255.0, 240.0, 200.0] } else if t > 0.0 { [255.0, 205.0, 140.0] } else { [255.0, 160.0, 110.0] };
            light(&mut q, s, (l * 1.45).max(z * 0.32).max(1.0) + 1.0, 1.0, c, 1.0, [l, (z * 0.32).max(0.7), g, 0.22]);
        }
        if self.tune.tw > 0 {
            let t = (phase % 3600.0) as f32;
            for w in &self.twk[..if self.tune.tw < 2 { 4 } else { 8 }] {
                let nz = 0.55 + 0.25 * (t * 23.0 + w[2]).sin() + 0.15 * (t * 37.7 + w[2] * 2.0).sin() + 0.12 * (t * 61.3 + w[2] * 3.0).sin(); let (k, cc) = (nz.clamp(0.15, 1.0) * w[3], (t * 9.1 + w[2] * 5.0).sin());
                light(&mut q, (w[0], w[1]), 9.0, 1.0, if cc > 0.55 { [200.0, 215.0, 255.0] } else if cc < -0.6 { [255.0, 200.0, 185.0] } else { [255.0, 252.0, 248.0] }, k, [3.0, 0.75 + k * 0.45, 4.8 + k * 3.2, k * 0.35]);
            }
        }
        self.lists.lights = q.len();
        for i in 0..self.clouds.len() { for l in 0..2 {
            let c = self.clouds[i]; let far = l == 1; let s = on(c[0], c[1], if far { 380.0 } else { 60.0 } + i as f32 * 30.0);
            let (r, z) = (c[5] * if far { -1.3 } else { 1.0 } + l as f32, c[2] * if far { 1.3 } else { 1.6 });
            self.lists.clouds[i * 2 + l] = Quad { a: [s.0, s.1, r.cos(), r.sin()], b: [0.0, 0.0, 0.0, 0.16], c: [z, z, 0.0, 0.0] };
        } }
        let mut sprite = |x: f32, y: f32, ax: f32, ay: f32, b: [f32; 4], c: [f32; 4]| q.push(Quad { a: [x, y, ax, ay], b, c });
        for (o, p) in self.hs.iter().zip(&at).filter(|(o, _)| o.flare >= 0.0) { let s = on(p.0, p.1, p.2); let k = (o.flare / 220.0).min(1.0); let g = (3.0 + k * k * 16.0) * (o.sz * 0.4).max(1.0); sprite(s.0, s.1, 1.0, 0.0, [1.0, 1.0, 1.0, 0.25 + 0.45 * k * k], [g, g, 0.0, 0.0]) }
        if let Some(c) = self.comets.first() {
            let lead = if self.live() { 0.0 } else { self.acc - T }; let (x, y, kk) = (c.x + c.vx * lead, c.y + c.vy * lead, ((self.clock - c.t0) / c.t) as f32);
            let f = (kk * 6.0).min((1.0 - kk) * 6.0).clamp(0.0, 1.0); let (mut ax, mut ay) = (x - c.sx, y - c.sy); let al = ax.hypot(ay); ax /= al; ay /= al;
            let v = c.vx.hypot(c.vy); let (vx, vy, li) = (c.vx / v, c.vy / v, 220.0 * f);
            sprite(x + ax * li / 2.0, y + ay * li / 2.0, ax, ay, [0.55, 0.7, 1.0, 0.32 * f], [li / 2.0, 1.1, 1.0, 0.0]);
            for i in 1..46 { let (d, r) = (i as f32 * 3.4 * f, 2.0 + i as f32 * 0.6); sprite(x + ax * d - vx * d * d * 0.004, y + ay * d - vy * d * d * 0.004, 1.0, 0.0, [1.0, 1.0, 1.0, 0.15 * f * (1.0 - i as f32 / 46.0)], [r, r, 0.0, 0.0]) }
            sprite(x, y, 1.0, 0.0, [1.0, 1.0, 1.0, 0.9 * f], [5.0, 5.0, 0.0, 0.0]); sprite(x, y, 1.0, 0.0, [1.0, 1.0, 1.0, f], [1.8, 1.8, 0.0, 0.0]);
        }
        q.truncate(160); self.lists.quads = q;
        if self.mesh_due { self.build_mesh(gpu) }
        self.aim_lens(b);
    }
    /// Which 32-pixel cells of the backdrop hold light. Anything under 21/255 comes out as exactly black, so it isn't drawn at all.
    /// Redone every four seconds, with room for how far things move meanwhile.
    fn build_mesh(&mut self, gpu: &mut Gpu) {
        self.mesh_due = false; gpu.lit_soon();
        let (cn, c, mid, w, h) = (self.cn, CELL as f32, self.dg as f32 / 2.0, self.w, self.h);
        let (sx, sy, ox, oy) = (self.u[8], self.u[9], w / 2.0 + self.u[10], h / 2.0 + self.u[11]);
        let (f0, f1) = (self.bg_fade, (self.bg_fade + 0.01).min(1.0));
        let (a, b) = (gpu.lit[self.bg_a].as_ref(), if f0 > 0.0 { gpu.lit[1 - self.bg_a].as_ref() } else { None });
        let unsure = a.is_none() || (f0 > 0.0 && b.is_none()); self.mesh_due = unsure;
        let out = &mut self.lists.sky; out.clear();
        for y in 0..cn {
            let (mut start, mut row) = (None, 0);
            for x in 0..=cn {
                let mut on = false;
                if x < cn {
                    let i = y * cn + x;
                    let lit = unsure || { let p = a.unwrap()[i] as f32; b.map_or(p, |b| { let q = b[i] as f32; (p + (q - p) * f0).max(p + (q - p) * f1) }) >= 21.0 };
                    row += lit as i32; self.sum[(y + 1) * (cn + 1) + x + 1] = self.sum[y * (cn + 1) + x + 1] + row;
                    if lit { let (qx, qy) = ((x as f32 + 0.5) * c - mid, (y as f32 + 0.5) * c - mid); let (px, py) = (qx * sx - qy * sy + ox, qx * sy + qy * sx + oy); on = px > -80.0 && px < w + 80.0 && py > -80.0 && py < h + 80.0 }
                }
                if on { start.get_or_insert(x); } else if let Some(s) = start.take() { out.push([s as f32 * c - 1.0, y as f32 * c - 1.0, x as f32 * c + 1.0, (y + 1) as f32 * c + 1.0]) }
            }
        }
        out.truncate(crate::gpu::TILES);
        self.lists.far.clear();
        self.lists.far.extend(self.far.iter().filter(|s| { let (x, y) = (s[0] - mid, s[1] - mid); let (px, py) = (x * sx - y * sy + ox, x * sy + y * sx + oy); px > -120.0 && px < w + 120.0 && py > -120.0 && py < h + 120.0 }));
        self.lists.new_sky = true; self.aimed.clear(); self.lists.new_lens = true;
    }
    /// The tiles around each hole that bent light can reach; redone when a hole has moved 16 pixels.
    fn aim_lens(&mut self, nb: usize) {
        let hole = |u: &[f32; 188], k: usize| [u[120 + k * 4], u[121 + k * 4], u[122 + k * 4]];
        if !self.lists.new_lens && self.aimed.len() == nb && (0..nb).all(|k| { let (a, b) = (self.aimed[k], hole(&self.u, k)); (a[0] - b[0]).abs() <= 16.0 && (a[1] - b[1]).abs() <= 16.0 && (a[2] - b[2]).abs() <= 0.3 }) { return }
        self.aimed = (0..nb).map(|k| hole(&self.u, k)).collect(); self.lists.new_lens = true; self.lists.lens.clear();
        let (sx, sy, mid, n, c, cn) = (self.u[8], self.u[9], self.dg as f32 / 2.0, LENSQ as f32, CELL as f32, self.cn); let s2 = sx * sx + sy * sy; let w1 = cn + 1;
        for (k, a) in self.aimed.iter().enumerate() { let r = a[2] * 18.35; let hh = r / n * 1.42; for j in 0..LENSQ { for i in 0..LENSQ {
            let (ux, uy) = ((i as f32 + 0.5) / n * 2.0 - 1.0, (j as f32 + 0.5) / n * 2.0 - 1.0); if ux.hypot(uy) * r - hh > r { continue }
            let (px, py) = (a[0] + ux * r, a[1] + uy * r); if px + hh < -20.0 || px - hh > self.w + 20.0 || py + hh < -20.0 || py - hh > self.h + 20.0 { continue }
            let (dx, dy) = (px - self.w / 2.0 - self.u[10], py - self.h / 2.0 - self.u[11]); let (qx, qy, reach) = ((dx * sx + dy * sy) / s2 + mid, (dy * sx - dx * sy) / s2 + mid, (hh + a[2] * 1.45 + 24.0) / s2.sqrt());
            let g = |v: f32, m: usize| ((v / c).max(0.0) as usize + m).min(cn); let (x0, x1, y0, y1) = (g(qx - reach, 0), g(qx + reach, 1), g(qy - reach, 0), g(qy + reach, 1));
            if self.sum[y1 * w1 + x1] - self.sum[y0 * w1 + x1] - self.sum[y1 * w1 + x0] + self.sum[y0 * w1 + x0] > 0 { self.lists.lens.push([k as f32, i as f32, j as f32, 0.0]) }
        } } }
    }

    // ---- remembering it between starts ----
    pub fn save(&self) -> Vec<u8> {
        let mut v = vec![3.0, self.w as f64, self.h as f64, self.np as f64, self.tune.bh as f64, self.clock, self.run, self.sim_t, self.cam_t, self.hs.len() as f64, self.halos.len() as f64];
        for b in &self.hs { b.pack(&mut v) } for h in &self.halos { h.pack(&mut v) } for c in &self.clouds { v.extend(c.iter().map(|x| *x as f64)) }
        let mut out: Vec<u8> = (v.len() as u32).to_le_bytes().to_vec();
        for x in v { out.extend(x.to_le_bytes()) } for x in &self.stars { out.extend(x.to_le_bytes()) } out
    }
    /// Puts a remembered scene into this new one, if it fits this screen and these settings.
    pub fn load(&mut self, d: &[u8]) -> Option<()> {
        let n = u32::from_le_bytes(d.get(..4)?.try_into().ok()?) as usize;
        let v: Vec<f64> = d.get(4..4 + n.checked_mul(8)?)?.as_chunks::<8>().0.iter().map(|b| f64::from_le_bytes(*b)).collect();
        let stars: Vec<f32> = d[4 + n * 8..].as_chunks::<4>().0.iter().map(|b| f32::from_le_bytes(*b)).collect();
        if v.iter().any(|x| !x.is_finite()) || stars.iter().any(|x| !x.is_finite()) || stars.len() != self.np * 8 || v.get(..5)? != [3.0, self.w as f64, self.h as f64, self.np as f64, self.tune.bh as f64] { return None }
        let (a, b) = (v[9] as usize, v[10] as usize); let mut i = v[11..].iter().copied();
        let hs = (0..a).map(|_| Body::unpack(&mut i)).collect::<Option<Vec<_>>>()?; let halos = (0..b).map(|_| Halo::unpack(&mut i)).collect::<Option<Vec<_>>>()?;
        let c: Vec<f32> = i.map(|x| x as f32).collect(); if c.len() != 35 || a > MAXH || b > 4 { return None }
        (self.clock, self.run, self.sim_t, self.cam_t, self.hs, self.halos, self.stars) = (v[5], v[6], v[7], v[8], hs, halos, stars);
        self.clouds = c.as_chunks::<7>().0.to_vec(); self.next_ev = self.clock + self.ev_gap(); Some(())
    }
    #[cfg(test)] pub fn check(&self) -> (usize, usize) { (self.hs.len(), self.hs.iter().filter(|b| b.hole()).count()) }
    #[cfg(test)] pub fn comet(&mut self) { let n = self.comets.len(); while self.comets.len() == n { self.event() } if let Some(c) = self.comets.last_mut() { c.x = 2500.0; c.t0 = self.clock - c.t * 0.5 } }
}
