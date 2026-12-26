import {spawn, execFileSync} from 'node:child_process'; import crypto from 'node:crypto'; import fs from 'node:fs'; import os from 'node:os'; import net from 'node:net';
setTimeout(() => { console.log('TIME LIMIT'); process.exit(1); }, 55000);
const bin = process.argv[2], dir = fs.mkdtempSync(os.tmpdir() + '/sidev2-'), real = os.homedir() + '/Library/Application Support/Side Screens', base = 47960;
const wait = ms => new Promise(r => setTimeout(r, ms));
const pcIP = fs.readFileSync(real + '/pc', 'utf8').trim(), id = JSON.parse(execFileSync('tailscale', ['whois', '--json', pcIP])).Node.StableID;
const pair = () => crypto.generateKeyPairSync('ec', {namedCurve: 'P-256'}), raw = k => { const j = k.export({format: 'jwk'}); return Buffer.concat([Buffer.from(j.x, 'base64url'), Buffer.from(j.y, 'base64url')]).toString('base64'); };
const pc = pair(), evil = pair(), OLD = 'o'.repeat(64);
fs.writeFileSync(dir + '/pc_key', raw(pc.publicKey)); fs.writeFileSync(dir + '/pc', '127.0.0.1'); fs.writeFileSync(dir + '/pc_node', id); fs.writeFileSync(dir + '/token', OLD);
let app, log = '';
async function start(x = {}) { log = ''; app = spawn(bin, [], {env: {...process.env, SIDE_TEST: '3000', SIDE_BIND: '127.0.0.1', SIDE_PORT: '' + base, SIDE_FOLDER: dir, SIDE_WHOIS: pcIP, ...x}}); app.stdout.on('data', d => log += d); await wait(1200); }
const stop = async () => { app.kill(); await wait(500); };
process.on('exit', () => { app?.kill(); fs.rmSync(dir, {recursive: true, force: true}); });
let bad = 0; const ok = (n, c) => { if (!c) bad++; console.log(c ? 'ok  ' : 'FAIL', n); };
const sign = (k, t) => crypto.sign('sha256', Buffer.from(t), {key: k, dsaEncoding: 'ieee-p1363'}).toString('base64');
let macKey;
// Returns what happened: number of pictures, whether it closed, and the Mac's answer.
function go(o = {}) { return new Promise(res => {
  const ws = new WebSocket(`ws://127.0.0.1:${base + 1}/`); ws.binaryType = 'arraybuffer'; const r = {pics: 0, closed: false, early: 0, t: Date.now(), ws}; let sent = false;
  const n1 = o.n1 ?? crypto.randomBytes(32).toString('base64'), h = {v: 2, nonce: n1, side: 'right', w: 1270, h: 1360, ...o.hello};
  ws.onopen = () => { if (o.silent) return; ws.send(o.first ?? JSON.stringify(h)); };
  ws.onmessage = e => { if (typeof e.data !== 'string') { r.pics++; if (!sent && !o.first) r.early++; return; }
    const m = JSON.parse(e.data); if (!m.sig) return; r.ans = m; const T = who => `mac-side-screens/2|${who}|${n1}|${m.nonce}|${h.side}|${h.w}|${h.h}`;
    r.macOK = crypto.verify('sha256', Buffer.from(T('mac')), {key: macKey, dsaEncoding: 'ieee-p1363'}, Buffer.from(m.sig, 'base64'));
    if (o.hold) { ws.send(JSON.stringify({t: 'm', x: .5, y: .5})); return; }
    const s = o.reply ? o.reply(m, T) : sign(pc.privateKey, T('pc')); sent = true; ws.send(JSON.stringify({sig: s})); };
  ws.onclose = () => { r.closed = true; r.ms = Date.now() - r.t; if (!o.stay) res(r); }; ws.onerror = () => {};
  setTimeout(() => { r.ms ??= Date.now() - r.t; res(r); }, o.for ?? 2500);
}); }
await start(); const pub = log.match(/public key: (\S+)/)?.[1]; const b = Buffer.from(pub, 'base64'); ok('Mac key is 64 bytes', b.length === 64);
macKey = crypto.createPublicKey({format: 'jwk', key: {kty: 'EC', crv: 'P-256', x: b.subarray(0, 32).toString('base64url'), y: b.subarray(32).toString('base64url')}});
ok('key file private', (fs.statSync(dir + '/mac_key').mode & 0o777) === 0o600);
ok('page port answers plain TCP', await new Promise(r => { const c = net.connect(base, '127.0.0.1', () => r(true)); c.on('error', () => r(false)); }));
const bads = {
  'wrong PC key': {reply: (m, T) => sign(evil.privateKey, T('pc'))}, "Mac's own signature sent back": {reply: m => m.sig},
  'signature for another size': {reply: (m, T) => sign(pc.privateKey, T('pc').replace('1270', '1280'))}, 'rubbish signature': {reply: () => 'AAAA'},
  'input instead of proof': {hold: true}, 'short nonce': {n1: 'YWJj'}, 'wrong old key': {first: JSON.stringify({token: 'x'.repeat(64), side: 'right', w: 1270, h: 1360})},
  'old key labelled v2': {first: JSON.stringify({v: 2, token: OLD, side: 'right', w: 1270, h: 1360})}, 'bad size': {hello: {w: 99999}}, 'oversized message': {first: '{"x":"' + 'a'.repeat(9000) + '"}'}};
for (const [n, o] of Object.entries(bads)) { const r = await go(o); ok('refused: ' + n, r.closed && r.pics === 0); }
ok('no input accepted from any of them', !/input type/.test(log)); ok('old key still valid after failures', fs.existsSync(dir + '/token'));
let r = await go({silent: true, for: 7000}); ok(`silent connection dropped (${r.ms} ms)`, r.closed && r.ms < 6000);
const oldMsg = {first: JSON.stringify({token: OLD, side: 'right', w: 1270, h: 1360})};
r = await go({...oldMsg, for: 5000}); ok(`old key works before pairing (${r.pics} pictures)`, r.pics > 20); r.ws.close(); await wait(300);
r = await go(); ok(`own key works (${r.pics} pictures), Mac's proof valid`, r.pics > 20 && r.macOK && r.early === 0);
r.ws.send(JSON.stringify({t: 'm', x: .5, y: .5})); await wait(200); ok('input accepted afterwards', /input type/.test(log));
const n1 = r.ans.nonce; r.ws.close(); await wait(300);
ok('old key deleted', !fs.existsSync(dir + '/token')); r = await go(oldMsg); ok('old key refused', r.closed && r.pics === 0);
await stop(); await start(); ok('same Mac key after restart', log.includes(pub)); r = await go(oldMsg); ok('old key refused after restart', r.closed && r.pics === 0);
r = await go(); ok('own key works after restart', r.pics > 20 && r.macOK && r.ans.nonce !== n1); r.ws.close();
await stop(); fs.writeFileSync(dir + '/pc_node', 'someotherdevice'); await start(); r = await go(); ok('refused: another Tailscale device', r.closed && r.pics === 0);
ok('no secrets in log', !log.includes(OLD));
console.log(bad ? bad + ' FAILED\n' + log : 'ALL OK'); process.exit(bad);
