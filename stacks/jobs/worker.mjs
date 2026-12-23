// A worker: lease a batch of jobs, pay each through the sink, mark it done. The lease is how the
// queue copes with a worker that dies: when it runs out, another worker may take the job. A
// worker that is only slow, or cut off, comes back and pays too.
import pg from 'pg';
import { existsSync } from 'node:fs';
const me = process.env.ME;
const lease = Number(process.env.LEASE_S || 5);
const pool = new pg.Pool({ host: process.env.PGHOST, user: 'postgres', database: 'postgres', max: 2,
  query_timeout: 2000, connectionTimeoutMillis: 2000, keepAlive: true });
pool.on('error', () => {});
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

for (;;) {
  let batch = [];
  try {
    ({ rows: batch } = await pool.query(
      `update jobs set owner = $1, lease_until = now() + make_interval(secs => $2), attempts = attempts + 1
        where id in (select id from jobs where not done and (lease_until is null or lease_until < now())
                     order by id limit 10 for update skip locked)
        returning id, attempts`, [me, lease]));
  } catch { await sleep(200); continue; }
  if (batch.length === 0) { await sleep(200); continue; }
  for (const { id, attempts } of batch.sort((a, b) => a.id - b.id)) {
    await sleep(20);   // the work a job takes before it pays
    const headers = { 'content-type': 'application/json' };
    // The fix, switched on in a running copy by a scenario: the payment says which job it pays.
    if (existsSync('/stack/run/idempotent')) headers['idempotency-key'] = `job-${id}`;
    try {
      const r = await fetch(`${process.env.SINK}/pay`, { method: 'POST', headers, signal: AbortSignal.timeout(2000),
        body: JSON.stringify({ job: id, by: me, attempt: attempts }) });
      if (!r.ok) continue;
    } catch { continue; }   // not paid: the lease runs out and the job is taken again
    // Done only if the lease is still this worker's: otherwise another has taken the job.
    await pool.query('update jobs set done = true where id = $1 and owner = $2', [id, me]).catch(() => {});
  }
}
