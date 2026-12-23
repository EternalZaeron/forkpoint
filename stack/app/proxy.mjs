// The stack's only way to mainnet: a JSON-RPC proxy between anvil and the upstream RPC.
// It remembers every answer, so a copy of the stack carries what was fetched, and when a copy
// with no way out asks for something nobody fetched, it answers at once with an error and logs
// the miss, where anvil alone would hang on retries.
import http from 'node:http';
import { appendFileSync } from 'node:fs';

const UPSTREAM = process.env.UPSTREAM;
const PORT = Number(process.env.PROXY_PORT || 8546);
const LOG = process.env.PROXY_LOG || '/var/log/proxy-misses.log';
const cache = new Map();
const stats = { hits: 0, fetched: 0, misses: 0 };
const keyOf = (r) => r.method + JSON.stringify(r.params ?? []);

async function answer(req) {
  const key = keyOf(req);
  if (cache.has(key)) { stats.hits++; return { jsonrpc: '2.0', id: req.id, result: cache.get(key) }; }
  try {
    const res = await fetch(UPSTREAM, {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: req.method, params: req.params }),
      signal: AbortSignal.timeout(Number(process.env.UPSTREAM_TIMEOUT_MS || 2000)),
    });
    const body = await res.json();
    if (body.error) return { jsonrpc: '2.0', id: req.id, error: body.error };
    cache.set(key, body.result); stats.fetched++;
    return { jsonrpc: '2.0', id: req.id, result: body.result };
  } catch (e) {
    stats.misses++;
    appendFileSync(LOG, `${new Date().toISOString()} MISS ${key}\n`);
    return { jsonrpc: '2.0', id: req.id, error: { code: -32000, message: `not in the copy: ${req.method}` } };
  }
}

http.createServer((req, res) => {
  if (req.method === 'GET') { res.end(JSON.stringify({ ...stats, cached: cache.size })); return; }
  let data = '';
  req.on('data', (c) => (data += c));
  req.on('end', async () => {
    const body = JSON.parse(data);
    const out = Array.isArray(body) ? await Promise.all(body.map(answer)) : await answer(body);
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify(out));
  });
}).listen(PORT, '127.0.0.1');
