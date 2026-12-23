// One connection to srv, made once and never again: if lines keep coming in a copy, they come on
// the connection that was open when the stack was captured.
import net from 'node:net';
import fs from 'node:fs';
let n = 0;
// Every wait of more than 90 ms between two lines (srv sends one every 50 ms), and when it
// ended: a move, a pause or a cut shows here as how long the connection stood still.
let lastAt = performance.now();
const gaps = [];
const c = net.connect(9000, 'srv');
c.on('connect', () => fs.writeFileSync('/tmp/conn', `${c.localAddress}:${c.localPort} ${c.remoteAddress}:${c.remotePort}`));
c.on('data', (d) => {
  n += d.toString().split('\n').length - 1; fs.writeFileSync('/tmp/n', String(n));
  const t = performance.now();
  if (t - lastAt > 90) { gaps.push([Date.now(), Math.round(t - lastAt)]); fs.writeFileSync('/tmp/gaps', JSON.stringify(gaps.slice(-50))); }
  lastAt = t;
});
c.on('close', () => fs.writeFileSync('/tmp/closed', String(Date.now())));
c.on('error', (e) => fs.writeFileSync('/tmp/error', e.message));
