// One connection to srv, made once and never again: if lines keep coming in a copy, they come on
// the connection that was open when the stack was captured.
import net from 'node:net';
import fs from 'node:fs';
let n = 0;
const c = net.connect(9000, 'srv');
c.on('connect', () => fs.writeFileSync('/tmp/conn', `${c.localAddress}:${c.localPort} ${c.remoteAddress}:${c.remotePort}`));
c.on('data', (d) => { n += d.toString().split('\n').length - 1; fs.writeFileSync('/tmp/n', String(n)); });
c.on('close', () => fs.writeFileSync('/tmp/closed', String(Date.now())));
c.on('error', (e) => fs.writeFileSync('/tmp/error', e.message));
