// The service the workers pay: it counts every payment of every job. A payment with an
// idempotency key, which names its job, is refused when that job has been paid already, as
// payment services do.
import http from 'node:http';
const paid = new Map();       // job -> how many times paid
let refused = 0;
http.createServer((req, res) => {
  if (req.method === 'GET' && req.url === '/stats') {
    let twice = 0, extra = 0;
    for (const n of paid.values()) if (n > 1) { twice++; extra += n - 1; }
    return res.end(JSON.stringify({ paid: paid.size, paid_twice: twice, extra, refused }));
  }
  let body = '';
  req.on('data', (d) => { body += d; });
  req.on('end', () => {
    const { job } = JSON.parse(body || '{}');
    const key = req.headers['idempotency-key'];
    if (key && paid.has(job)) { refused++; return res.end('{"repeat":true}'); }
    paid.set(job, (paid.get(job) || 0) + 1);
    res.end('{}');
  });
}).listen(8080);
