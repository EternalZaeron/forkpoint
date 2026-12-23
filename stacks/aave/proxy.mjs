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
// Every new block writes one slot of these two ring buffers (EIP-4788 beacon roots, EIP-2935
// block hashes), and anvil first reads the slot's old value from upstream. Nothing reads those
// old values, and the block overwrites them, so the proxy answers zero without asking anyone.
const RING_BUFFERS = new Set(['0x000f3df6d732807ef1319fb7b8bb8522d0beac02', '0x0000f90827f1c53a10cb7a02335b175320002935']);
const ZERO = '0x' + '0'.repeat(64);
let offlineUntil = 0; // after a network failure, refuse at once for a while instead of waiting
const TIMEOUT = Number(process.env.UPSTREAM_TIMEOUT_MS || 15000);
const stats = { hits: 0, fetched: 0, ring: 0, misses: 0 };
const keyOf = (r) => r.method + JSON.stringify(r.params ?? []);

async function answer(req) {
  const key = keyOf(req);
  if (cache.has(key)) { stats.hits++; return { jsonrpc: '2.0', id: req.id, result: cache.get(key) }; }
  if (req.method === 'eth_getStorageAt' && RING_BUFFERS.has(String(req.params?.[0]).toLowerCase())) {
    stats.ring++; return { jsonrpc: '2.0', id: req.id, result: ZERO };
  }
  if (Date.now() < offlineUntil) return miss(req, key);
  for (let attempt = 0; attempt < 2; attempt++) {
    try { return await fetchUpstream(req, key); } catch (e) { if (e.name === 'TypeError') break; } // TypeError: no route at all
  }
  offlineUntil = Date.now() + 10_000;
  return miss(req, key);
}

function miss(req, key) {
  stats.misses++;
  appendFileSync(LOG, `${new Date().toISOString()} MISS ${key}\n`);
  return { jsonrpc: '2.0', id: req.id, error: { code: -32000, message: `not in the copy: ${req.method}` } };
}

async function fetchUpstream(req, key) {
  {
    const res = await fetch(UPSTREAM, {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: req.method, params: req.params }),
      signal: AbortSignal.timeout(TIMEOUT),
    });
    const body = await res.json();
    if (body.error) return { jsonrpc: '2.0', id: req.id, error: body.error };
    cache.set(key, body.result); stats.fetched++;
    return { jsonrpc: '2.0', id: req.id, result: body.result };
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
}).listen(PORT, process.env.PROXY_HOST || '127.0.0.1');
