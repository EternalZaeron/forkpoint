// Sends every connection on :9000 a numbered line every 50 ms, and says on :9001 how many
// connections it has had: the copy of this machine should have had exactly one, made before the
// capture, whatever else ran beside it.
import net from 'node:net';
import http from 'node:http';
let ever = 0, open = 0;
net.createServer((s) => {
  ever++; open++;
  let i = 0;
  const t = setInterval(() => s.write(`${i++}\n`), 50);
  s.on('close', () => { clearInterval(t); open--; });
  s.on('error', () => {});
}).listen(9000);
http.createServer((_, res) => res.end(JSON.stringify({ ever, open }))).listen(9001);
