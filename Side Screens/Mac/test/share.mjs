// Clipboard and files against the real app in test mode, with its own pasteboards and folder. Usage: node share.mjs <app binary>
import {spawn} from 'node:child_process'; import crypto from 'node:crypto'; import fs from 'node:fs'; import os from 'node:os';
import {pair, pairWith, connect, wait, H} from './pc.mjs';
setTimeout(() => { console.log('TIME LIMIT'); process.exit(1); }, 110000);
const dir = fs.mkdtempSync(os.tmpdir() + '/share-'), port = 47970, down = dir + '/Downloads', pc = pair(); let log = '', bad = 0;
const ok = (n, c) => { if (!c) bad++; console.log(c ? 'ok  ' : 'FAIL', n); };
const app = spawn(process.argv[2], [], {env: {...process.env, SIDE_TEST: '99999', SIDE_PORT: '' + port, SIDE_FOLDER: dir}}); app.stdout.on('data', d => log += d);
process.on('exit', () => { app.kill(); fs.rmSync(dir, {recursive: true, force: true}); });
const type = async s => { app.stdin.write(s + '\n'); await wait(200); };
const hex = b => b.toString('hex'), u32 = n => { const b = Buffer.alloc(4); b.writeUInt32BE(n); return b; };
const until = async (f, ms = 5000) => { const t = Date.now(); while (!f() && Date.now() - t < ms) await wait(20); return f(); };
const pasted = async () => { const n = log.length; await type('paste'); await until(() => /pasteboard: /.test(log.slice(n))); return log.slice(n).match(/pasteboard: text (\w+) files (.*)/); };

/// A pretend PC window that keeps what the Mac shares.
async function side(n) {
  const r = await connect(port, pc, mac, {side: n}); r.got = []; r.pics = 0; r.files = {};
  r.c.q.splice(0); r.c.got = b => { let x; try { x = r.inn.open(b); } catch { r.bad++; return; }
    const k = x[0], d = x.subarray(1);
    if (k === 0x10) r.pics++; else if (k === 0x13) r.send(0x14, d); else if (k === 0x18) { const id = d.readUInt32BE(0); (r.files[id] ??= []).push(d.subarray(4)); r.biggest = Math.max(r.biggest ?? 0, d.length - 4); if (!r.hold) r.send(0x1b, d.subarray(0, 4)); else r.held.push(d.subarray(0, 4)); }
    else if (k === 0x1b) r.written = (r.written ?? 0) + 1;
    else if (k !== 0x11 && k !== 0x14) r.got.push([k, k === 0x16 || k === 0x17 ? JSON.parse(d) : Buffer.from(d)]); };
  r.held = []; r.next = async kind => { await until(() => r.got.some(m => m[0] === kind)); const i = r.got.findIndex(m => m[0] === kind); return i < 0 ? null : r.got.splice(i, 1)[0][1]; };
  return r;
}
/// Sends files the way the PC does: offer, wait for the answer, pieces, one done per file. o.spoil breaks something.
async function give(r, id, files, o = {}) {
  r.send(0x16, JSON.stringify({id, drop: !!o.drop, files: files.map(([name, d]) => ({name, size: d.length + (o.more ? -1 : 0)}))}));
  const a = await r.next(0x17); if (!a?.go) return a;
  for (const [, d] of files) { for (let i = 0; i < d.length || i === 0; i += 262144) { if (d.length) r.send(0x18, Buffer.concat([u32(id), d.subarray(i, i + 262144)])); if (o.stopAt === i) { r.send(0x1a, u32(id)); return a; } } r.send(0x19, Buffer.concat([u32(id), o.wrong ? crypto.randomBytes(32) : H(d)])); }
  return a;
}
const temps = () => fs.existsSync(down) ? fs.readdirSync(down).filter(f => f.endsWith('.sidescreens-part')) : [];

await wait(1000); await type('pair'); const mac = (await pairWith(port, pc)).mac; await type('yes');
const R = await side(1), L = await side(0); await wait(1500);

// text
await type('copy hello\\r\\nfrom the Mac ✓'); await until(() => L.got.length);
const t = await L.next(0x15); ok('copied text goes to the left window only, with \\n line ends', t?.toString() === 'hello\nfrom the Mac ✓' && !R.got.some(m => m[0] === 0x15));
await type('copyprivate secret'); await wait(900); ok('a private copy is not sent', !L.got.length && !R.got.length);
R.send(0x15, 'from the right window'); await wait(300); let p = await pasted(); ok('text from the other window is ignored', p && p[1] !== hex(H(Buffer.from('from the right window'))));
L.send(0x15, 'from the PC ✓'); await wait(300); p = await pasted(); ok('text from the sharing window becomes the Mac clipboard', p && p[1] === hex(H(Buffer.from('from the PC ✓'))));
await wait(900); ok('and is not sent back', !L.got.some(m => m[0] === 0x15));

// files from the Mac
const big = crypto.randomBytes(40 << 20), src = dir + '/src'; fs.mkdirSync(src); fs.writeFileSync(src + '/big.bin', big); fs.writeFileSync(src + '/empty.txt', ''); fs.mkdirSync(src + '/folder');
await type(`copyfiles ${src}/big.bin|${src}/empty.txt|${src}/folder`);
let o = await L.next(0x16); ok('copied files are offered, folders left out', o && !o.drop && o.files.length === 2 && o.files[0].name === 'big.bin' && o.files[0].size === big.length && o.files[1].size === 0);
ok('nothing is sent before the answer', !Object.keys(L.files).length);
const before = L.pics, t0 = Date.now(); L.send(0x17, JSON.stringify({id: o.id, go: true}));
await until(() => L.got.filter(m => m[0] === 0x19).length === 2, 20000); const ms = Date.now() - t0;
const dones = L.got.filter(m => m[0] === 0x19).map(m => m[1]); L.got = L.got.filter(m => m[0] !== 0x19);
const got = Buffer.concat(L.files[o.id] ?? []);
ok(`40 MB arrives whole in ${ms} ms, pieces at most 256 KB`, got.equals(big) && L.biggest <= 262144 && dones[0].subarray(4).equals(H(big)) && dones[1].subarray(4).equals(H(Buffer.alloc(0))));
ok(`pictures kept coming meanwhile (${L.pics - before})`, L.pics - before > 0);

// a PC that doesn't confirm pieces gets no more than four
L.hold = true; fs.writeFileSync(src + '/four.bin', crypto.randomBytes(3 << 20)); await type(`copyfiles ${src}/four.bin`); o = await L.next(0x16); L.send(0x17, JSON.stringify({id: o.id, go: true})); await wait(800);
ok(`at most four pieces without a confirmation (${L.files[o.id]?.length})`, L.files[o.id]?.length === 4);
L.hold = false; L.held.splice(0).forEach(x => L.send(0x1b, x)); await until(() => L.got.some(m => m[0] === 0x19));
ok('confirming lets the rest follow', Buffer.concat(L.files[o.id]).equals(fs.readFileSync(src + '/four.bin'))); L.got = L.got.filter(m => m[0] !== 0x19);

// a transfer stopped by a newer copy
const huge = src + '/huge.bin'; fs.writeFileSync(huge, crypto.randomBytes(200 << 20));
await type(`copyfiles ${huge}`); o = await L.next(0x16); L.send(0x17, JSON.stringify({id: o.id, go: true})); await until(() => (L.files[o.id]?.length ?? 0) > 2);
L.c.s.pause(); await wait(300); await type('copy newer'); await wait(300); L.c.s.resume(); const stop = await L.next(0x1a); ok('a newer copy stops the one on its way', stop && stop.readUInt32BE(0) === o.id);
await wait(500); const n1 = L.files[o.id].length; await wait(500); ok('and nothing more of it is sent', L.files[o.id].length === n1 && n1 < 800); await L.next(0x15);

// files from the PC
const a = crypto.randomBytes(3 << 20), b = Buffer.from('second');
let ans = await give(L, 7, [['../../evil:na|me.txt', a], ['b.txt', b]]); await wait(600);
ok(`each piece from the PC is confirmed once written (${L.written})`, L.written === 13);
ok('files from the PC arrive, names made safe', ans?.go && fs.readFileSync(down + '/evil_na_me.txt').equals(a) && fs.readFileSync(down + '/b.txt').equals(b));
p = await pasted(); ok('and the Mac clipboard holds them', p && p[2].split('|').map(f => f.split('/').pop()).join() === 'evil_na_me.txt,b.txt');
await give(L, 8, [['b.txt', Buffer.from('third')]]); await wait(400); ok('never over an existing file: b (2).txt', fs.readFileSync(down + '/b.txt', 'utf8') === 'second' && fs.readFileSync(down + '/b (2).txt', 'utf8') === 'third');
await give(R, 9, [['right.txt', b]]); await wait(600); ok('a copy offered by the other window is not answered', !fs.existsSync(down + '/right.txt') && !R.got.some(m => m[0] === 0x17));
ans = await give(R, 10, [['dropped.txt', b]], {drop: true}); await wait(400); ok('a drop on either window is taken', ans?.go && fs.existsSync(down + '/dropped.txt'));
await give(L, 11, [['wrong.txt', a]], {wrong: true}); ans = await L.next(0x17); await wait(300);
ok('a wrong hash stops the transfer and leaves nothing', ans && ans.go === false && !fs.existsSync(down + '/wrong.txt') && !temps().length);
await give(L, 12, [['long.txt', a]], {more: true}); ans = await L.next(0x17); await wait(300);
ok('more bytes than offered stop it too', ans?.go === false && !fs.existsSync(down + '/long.txt') && !temps().length);
await give(L, 13, [['stopped.txt', a]], {stopAt: 262144}); await wait(400); ok('a stop from the PC leaves nothing', !fs.existsSync(down + '/stopped.txt') && !temps().length);
L.send(0x16, JSON.stringify({id: 14, files: [{name: 'x', size: 1e18}]})); ans = await L.next(0x17); ok('an offer too big for the disk is declined', ans?.go === false);
L.send(0x16, '{"id":15,"files":[{"name":"a","size":4611686018427387904},{"name":"b","size":4611686018427387904}]}'); ans = await L.next(0x17); ok('sizes that add up past the largest number are declined, no crash', ans?.go === false && app.exitCode === null);
for (const j of ['rubbish', '{"id":-1}', '{"id":16,"files":[{"name":3,"size":1}]}', '{"id":17,"files":[]}']) L.send(0x16, j);
L.send(0x18, Buffer.from([0, 0])); L.send(0x19, u32(999)); L.send(0x1a, Buffer.alloc(0)); await wait(400);
ok('broken sharing messages do no harm', !L.c.closed && app.exitCode === null);

// dragging out of a Mac window
const nIn = log.length;
L.send(0x12, '{"t":"d","x":0.5,"y":0.5,"b":0}'); await wait(100); await type(`dragfiles ${src}/empty.txt`);
L.send(0x12, '{"t":"u","x":1,"y":0.5,"b":0,"out":true}'); o = await L.next(0x16);
const inputs = log.slice(nIn).split('\n').filter(l => /input type/.test(l));
ok('a drag let go outside: Escape, then the button, then a drop offer', o?.drop === true && o.files[0].name === 'empty.txt' && /type=10 .*key=53 /.test(inputs.join('\n')) && inputs.findIndex(l => / type=2 /.test(l)) > inputs.findIndex(l => /type=11 .*key=53 /.test(l)));
L.send(0x12, '{"t":"d","x":0.5,"y":0.5,"b":0}'); L.send(0x12, '{"t":"u","x":1,"y":0.5,"b":0,"out":true}'); await wait(500);
ok('an old drag is not sent again', !L.got.some(m => m[0] === 0x16));

// leaving
L.send(0x16, JSON.stringify({id: 21, files: [{name: 'gone.txt', size: a.length}]})); await L.next(0x17); L.send(0x18, Buffer.concat([u32(21), a.subarray(0, 1000)])); await wait(300); L.c.end(); await wait(600);
ok('a window that closes leaves no unfinished file', !temps().length && !fs.existsSync(down + '/gone.txt'));
const priv = ['hello', 'from the PC', 'evil', 'b.txt', 'big.bin', src, 'secret'];
ok('no text, names or paths in the log', !priv.some(x => log.split('\n').filter(l => !/pasteboard:/.test(l)).join('\n').includes(x)));
console.log(bad ? bad + ' FAILED\n' + log.split('\n').filter(l => !/input|pictures/.test(l)).slice(-40).join('\n') : 'ALL OK'); process.exit(bad ? 1 : 0);
