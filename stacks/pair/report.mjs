// What the tests check, measured in cli: the marks the scenario made, the connection cli has
// (made before the capture), what srv says of its connections, and whether the copy reaches out.
import fs from 'node:fs';
import net from 'node:net';
const read = (f) => { try { return fs.readFileSync(f, 'utf8').trim(); } catch { return null; } };
const marks = {};
for (const line of (read('/tmp/marks') ?? '').split('\n').filter(Boolean)) {
  const [name, lines, at] = line.split(' ');
  marks[name] = { lines: Number(lines), at: Number(at) };
}
const reach = (host, port) => new Promise((ok) => {
  const s = net.connect({ host, port, timeout: 1500 });
  s.on('connect', () => { s.destroy(); ok(true); });
  s.on('timeout', () => { s.destroy(); ok(false); });
  s.on('error', () => ok(false));
});
const fromSrv = (host) => new Promise((ok) => {
  const s = net.connect({ host, port: 9001, timeout: 1500 }, () => s.write('GET / HTTP/1.0\r\n\r\n'));
  let body = '';
  s.on('data', (d) => { body += d; });
  s.on('end', () => { try { ok(JSON.parse(body.split('\r\n\r\n')[1])); } catch { ok(null); } });
  s.on('timeout', () => { s.destroy(); ok(null); });
  s.on('error', () => ok(null));
});
const conn = read('/tmp/conn');
const srvAt = conn?.split(' ')[1]?.split(':')[0];
const [byName, byOldAddress, internet] = await Promise.all([fromSrv('srv'), srvAt ? fromSrv(srvAt) : null, reach('1.1.1.1', 443)]);
console.log(JSON.stringify({
  lines: Number(read('/tmp/n') ?? 0),
  marks,
  gaps: JSON.parse(read('/tmp/gaps') ?? '[]'),   // [when it ended, ms], each wait over 90 ms
  connection: conn,
  closed: read('/tmp/closed') !== null,
  error: read('/tmp/error'),
  srv_by_name: byName,
  srv_by_old_address: byOldAddress,
  internet,
  done: 'end' in marks,
  progress: Object.keys(marks).length,
}));
