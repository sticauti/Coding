// Pairing, connecting and attacks against the real app in test mode. Usage: node link.mjs <app binary>
import {spawn} from 'node:child_process'; import crypto from 'node:crypto'; import fs from 'node:fs'; import os from 'node:os';
import {pair, raw, sign, pairWith, connect, Conn, wait, frame, len} from './pc.mjs';
setTimeout(() => { console.log('TIME LIMIT'); process.exit(1); }, 58000);
const dir = fs.mkdtempSync(os.tmpdir() + '/link-'), port = 47960; let app, log = '', bad = 0;
const ok = (n, c) => { if (!c) bad++; console.log(c ? 'ok  ' : 'FAIL', n); };
async function start() { app = spawn(process.argv[2], [], {env: {...process.env, SIDE_TEST: '3000', SIDE_PORT: '' + port, SIDE_FOLDER: dir}}); app.stdout.on('data', d => log += d); await wait(1000); }
const type = async s => { app.stdin.write(s + '\n'); await wait(250); }, closed = async r => { for (let i = 0; i < 12 && !r.c.closed; i++) await wait(50); return r.c.closed; };
process.on('exit', () => { app?.kill(); fs.rmSync(dir, {recursive: true, force: true}); });
const pc = pair(), evil = pair(); await start();
let c = new Conn(port); await wait(300); ok('nothing listens before pairing', c.closed);
await type('pair');
let r = await connect(port, pc, raw(pc.publicKey)); ok('no connection while only pairing is open', r.refused);
r = await pairWith(port, pc, {rand: crypto.randomBytes(32)}); ok('refused: values changed after the commitment', r.refused);
r = await pairWith(port, pc, {key: evil}); ok("refused: someone else's key offered", r.refused);
r = await pairWith(port, pc, {role: 'mac'}); ok('refused: signature for the other role', r.refused); await wait(200);
ok('three bad tries close pairing', /Three tries/.test(log)); c = new Conn(port); await wait(300); ok('and listening stops', c.closed);
await type('pair'); r = await pairWith(port, pc); await wait(200); ok('paired: Mac proof valid, same number', r.ok && log.includes(`number("${r.number}")`)); const mac = r.mac;
const r2 = await pairWith(port, evil); ok('refused: second PC while a number is shown', r2.refused);
ok('nothing saved before the person confirms', !fs.existsSync(dir + '/paired_pc')); await type('no'); ok('nothing saved after "no"', !fs.existsSync(dir + '/paired_pc'));
r = await pairWith(port, pc); await type('yes'); ok('saved after "yes", private', fs.readFileSync(dir + '/paired_pc').equals(raw(pc.publicKey)) && (fs.statSync(dir + '/paired_pc').mode & 0o777) === 0o600 && (fs.statSync(dir + '/mac_key').mode & 0o777) === 0o600);
r = await pairWith(port, evil); ok('refused: pairing after it closed', r.refused);
const good = await connect(port, pc, mac); ok('connected: Mac proof valid', good.ok); const t0 = Date.now(); let first = 0; while (good.pics <= 20 && Date.now() - t0 < 8000) { await wait(20); if (!first && good.pics) first = Date.now() - t0; }
ok(`pictures arrive and open (first after ${first} ms), first is a key picture`, good.pics > 20 && good.firstKey === 1 && good.bad === 0);
good.send(0x12, '{"t":"m","x":0.5,"y":0.5}'); good.send(0x13, 'abc'); await wait(500); ok('input accepted, ping answered', /input type/.test(log) && good.pongs === 1 && good.pong.toString() === 'abc');
const before = log.length;
const P = raw(pc.publicKey), off = Buffer.alloc(64, 7), bads = {
  'unknown PC': () => connect(port, evil, mac), "paired PC's key, wrong signature": () => connect(port, evil, mac, {claim: P}), 'proof for the other role': () => connect(port, pc, mac, {role: 'mac'}),
  'proof from another connection': () => connect(port, pc, mac, {t: good.t}), 'whole message from another connection': () => connect(port, pc, mac, {replay: good.f}), 'changed byte in the proof': () => connect(port, pc, mac, {flip: 40}), 'changed check bytes': () => connect(port, pc, mac, {flip: -1}),
  'proof meant for another Mac': () => connect(port, pc, raw(evil.publicKey)), 'point off the curve': () => connect(port, pc, mac, {once: off}), 'zero key': () => connect(port, pc, mac, {once: Buffer.alloc(64)}), 'bad size': () => connect(port, pc, mac, {w: 9999}), 'bad side': () => connect(port, pc, mac, {side: 2}), 'input before proof': () => connect(port, pc, mac, {early: true})};
for (const [n, f] of Object.entries(bads)) { const r = await f(); ok('refused: ' + n, r.refused && await closed(r)); }
for (const [n, b] of Object.entries({'huge length': len(0xffffffff), 'zero length': len(0), 'wrong first length': frame(Buffer.alloc(35)), 'web browser': Buffer.from('GET / HTTP/1.1\r\n\r\n'), 'wrong version': frame(Buffer.concat([Buffer.from([0x10, 2]), Buffer.alloc(101)]))})) { const c = new Conn(port); c.send(b); await wait(250); ok('refused: ' + n, c.closed); }
ok('no input from any of them', !/input type/.test(log.slice(before)));
for (const j of ['{"t":"d","b":1e300}', '{"t":"d","b":-1.5}', '{"t":"m","x":1e308,"y":-1e308}', '{"t":"w","dx":1e300,"dy":-1e300}', '{"t":"d","b":0,"n":1e300}', '{"t":"s","at":1e308,"fps":1e300}', '[]', 'rubbish']) good.send(0x12, j);
await wait(300); ok('extreme input values do no harm', app.exitCode === null && app.signalCode === null && !good.c.closed);
const mute = await connect(port, pc, mac, {side: 0, mute: true}), muteAt = Date.now(); ok('the good connection kept running', !good.c.closed);
const many = [1, 2, 3].map(() => new Conn(port)); await wait(400); ok('third waiting connection from one address refused', many.filter(c => c.closed).length === 1);
const drip = many.find(c => !c.closed); const iv = setInterval(() => drip.send(Buffer.from([0])), 1500); await wait(5200); clearInterval(iv); ok(`silent and slow connections dropped (${many.map(c => c.ms).join(', ')} ms)`, many.every(c => c.closed && c.ms < 6000));
async function live() { const r = await connect(port, pc, mac); await wait(400); return r; }
let g = await live(); ok('a new window replaces the old one', g.ok && good.c.closed);
let f = g.out.seal(Buffer.concat([Buffer.from([0x13]), Buffer.from('x')])); g.c.send(f); g.c.send(f); ok('a repeat ends the connection', await closed(g));
g = await live(); g.out.n++; g.send(0x13, 'x'); ok('a gap ends the connection', await closed(g));
g = await live(); f = g.out.seal(Buffer.from([0x13, 1])); f[4] ^= 1; g.c.send(f); ok('a changed byte ends the connection', await closed(g));
g = await live(); g.c.send(len(8388609)); ok('a too-long message ends the connection', await closed(g));
g = await live(); g.send(0x77, 'x'); ok('an unknown kind ends the connection', await closed(g));
const R = await connect(port, pc, mac, {side: 1}); await wait(2200); ok(`left and right together (${mute.pics}, ${R.pics})`, mute.pics > 10 && R.pics > 10);
while (!mute.c.closed && Date.now() - muteAt < 22000) await wait(100); ok(`a PC that goes silent is let go (${Date.now() - muteAt} ms), one that answers stays`, mute.c.closed && !R.c.closed && R.pings > 1);
app.kill(); await wait(600); log = ''; await start(); g = await live(); ok('same keys after a restart', g.ok);
await type('forget'); ok('forgetting ends the connection and removes the pairing', await closed(g) && !fs.existsSync(dir + '/paired_pc')); c = new Conn(port); await wait(300); ok('and listening stops', c.closed);
ok('no keys or addresses in the log', !log.includes(raw(pc.publicKey).toString('hex')) && !/127\.0/.test(log));
console.log(bad ? bad + ' FAILED\n' + log.slice(-3000) : 'ALL OK'); process.exit(bad ? 1 : 0);
