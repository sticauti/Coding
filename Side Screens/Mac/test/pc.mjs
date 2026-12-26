// A pretend PC, written from "Link Bytes.md" with Node's own crypto. It shares no code with the Mac app.
import crypto from 'node:crypto'; import net from 'node:net';
export const H = (...p) => { const h = crypto.createHash('sha256'); p.forEach(x => h.update(x)); return h.digest(); }, T = s => Buffer.from(s, 'latin1');
export const pair = () => crypto.generateKeyPairSync('ec', {namedCurve: 'P-256'});
export const raw = k => { const j = k.export({format: 'jwk'}); return Buffer.concat([Buffer.from(j.x, 'base64url'), Buffer.from(j.y, 'base64url')]); };
export const pub = b => crypto.createPublicKey({format: 'jwk', key: {kty: 'EC', crv: 'P-256', x: b.subarray(0, 32).toString('base64url'), y: b.subarray(32, 64).toString('base64url')}});
export const sign = (k, d) => crypto.sign('sha256', d, {key: k, dsaEncoding: 'ieee-p1363'}), check = (k, d, s) => crypto.verify('sha256', d, {key: pub(k), dsaEncoding: 'ieee-p1363'}, s);
export const len = n => { const b = Buffer.alloc(4); b.writeUInt32BE(n); return b; }, frame = b => Buffer.concat([len(b.length), b]);
export const wait = ms => new Promise(r => setTimeout(r, ms));
const nonce = n => { const b = Buffer.alloc(12); b.writeBigUInt64BE(n, 4); return b; };
export class Conn {   // whole frames in and out
  constructor(port, host = '127.0.0.1') { this.q = []; this.w = []; this.closed = false; this.t0 = Date.now(); let buf = Buffer.alloc(0);
    this.s = net.connect({port, host}); this.s.setNoDelay(true);
    this.s.on('data', d => { buf = Buffer.concat([buf, d]); while (buf.length >= 4 && buf.length >= 4 + buf.readUInt32BE(0)) { const n = buf.readUInt32BE(0); this.got(buf.subarray(4, 4 + n)); buf = buf.subarray(4 + n); } });
    const end = () => { if (!this.closed) { this.closed = true; this.ms = Date.now() - this.t0; this.w.splice(0).forEach(f => f(null)); } }; this.s.on('close', end); this.s.on('end', end); this.s.on('error', end); }
  got(b) { this.w.length ? this.w.shift()(b) : this.q.push(b); }
  next(ms = 6500) { if (this.q.length) return Promise.resolve(this.q.shift()); if (this.closed) return Promise.resolve(null); return new Promise(r => { const f = b => { clearTimeout(t); r(b); }; const t = setTimeout(() => { this.w = this.w.filter(x => x !== f); r(null); }, ms); this.w.push(f); }); }
  send(b) { this.s.write(b); } end() { this.s.destroy(); }
}
export class Box { constructor(k) { this.k = k; this.n = 0n; }
  seal(m) { const l = len(m.length + 16), c = crypto.createCipheriv('aes-256-gcm', this.k, nonce(this.n++)); c.setAAD(l); return Buffer.concat([l, c.update(m), c.final(), c.getAuthTag()]); }
  open(b) { const c = crypto.createDecipheriv('aes-256-gcm', this.k, nonce(this.n++)); c.setAAD(len(b.length)); c.setAuthTag(b.subarray(-16)); return Buffer.concat([c.update(b.subarray(0, -16)), c.final()]); } }
/// Pairing. o changes one step for an attack.
export async function pairWith(port, pc, o = {}) { const c = new Conn(port), P = raw(pc.publicKey), r = crypto.randomBytes(32), commit = H(T('macwindow/1 commit'), P, r);
  c.send(frame(Buffer.concat([Buffer.from([0x20, 1]), commit]))); const b = await c.next(); if (!b) return {c, refused: true}; if (o.stop) return {c};
  const mac = Buffer.from(b.subarray(2, 66)), mr = b.subarray(66), pr = o.rand ?? r, h = H(T('macwindow/1 pair'), commit, mac, mr, P, pr);
  c.send(frame(Buffer.concat([Buffer.from([0x22]), P, pr, sign((o.key ?? pc).privateKey, Buffer.concat([T('macwindow/1 pair ' + (o.role ?? 'pc')), h]))])));
  const f = await c.next(2500); if (!f) return {c, refused: true};
  return {c, mac, ok: b.length === 98 && f.length === 65 && f[0] === 0x23 && check(mac, Buffer.concat([T('macwindow/1 pair mac'), h]), f.subarray(1)), number: String(H(T('macwindow/1 number'), h).readBigUInt64BE(0) % 1000000n).padStart(6, '0')}; }
/// Connecting. Resolves once the Mac has proved itself, or with refused.
export async function connect(port, pc, mac, o = {}) { const c = new Conn(port, o.host), once = pair(), P = raw(pc.publicKey), size = Buffer.alloc(4); size.writeUInt16BE(o.w ?? 1270); size.writeUInt16BE(o.h ?? 1360, 2);
  const one = o.one ?? Buffer.concat([Buffer.from([0x10, 1]), o.once ?? raw(once.publicKey), crypto.randomBytes(32), Buffer.from([o.side ?? 1]), size]);
  c.send(frame(one)); const two = await c.next(); if (!two) return {c, refused: true};
  const t = H(T('macwindow/1 connect'), one, two), z = crypto.diffieHellman({privateKey: once.privateKey, publicKey: pub(two.subarray(2, 66))}), k = Buffer.from(crypto.hkdfSync('sha256', z, t, T('macwindow/1 keys'), 64));
  const out = new Box(k.subarray(0, 32)), inn = new Box(k.subarray(32)), who = o.claim ?? P;
  const sig = sign((o.key ?? pc).privateKey, Buffer.concat([T('macwindow/1 connect ' + (o.role ?? 'pc')), o.t ?? t, who, mac])); let f = out.seal(Buffer.concat([Buffer.from([1]), who, sig]));
  if (o.early) { c.send(out.seal(Buffer.concat([Buffer.from([0x12]), T('{"t":"m","x":0.5,"y":0.5}')]))); } else { if (o.flip) f[o.flip < 0 ? f.length + o.flip : o.flip] ^= 1; c.send(o.replay ?? f); }
  const a = await c.next(2500); if (!a) return {c, refused: true, f}; let m; try { m = inn.open(a); } catch { return {c, refused: true}; }
  const r = {c, out, inn, f, t, pics: 0, states: 0, pongs: 0, bad: 0, times: [], ok: m.length === 65 && m[0] === 2 && check(mac, Buffer.concat([T('macwindow/1 connect mac'), t, P, mac]), m.subarray(1))};
  const take = b => { let x; try { x = inn.open(b); } catch { r.bad++; return; } if (x[0] === 0x10) { r.pics++; r.lastKey = x[1]; if (r.pics === 1) r.firstKey = x[1]; if (x.readUInt32BE(10) !== 1) r.bad++; } else if (x[0] === 0x11) { r.states++; r.text = x.subarray(1).toString(); } else if (x[0] === 0x13) { r.pings = (r.pings ?? 0) + 1; if (!o.mute) r.send(0x14, x.subarray(1)); } else if (x[0] === 0x14) { r.pongs++; r.pong = x.subarray(1); } else r.bad++; };
  r.send = (kind, d) => { const f = out.seal(Buffer.concat([Buffer.from([kind]), Buffer.from(d)])); c.send(f); return f; }; c.q.splice(0).forEach(take); c.got = take; return r; }
