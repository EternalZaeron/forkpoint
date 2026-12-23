// What a scenario did, measured in the sink: how many jobs were paid, how many twice, and how
// many the queue still holds. The database is given a second to answer.
//
// The queue is read before the sink: a job is paid before it is marked done, so every job the
// queue counts as done is in the sink's count by then. Read the other way round, the last
// payments can fall between the two reads.
import pg from 'pg';
let left = null;
const client = new pg.Client({ host: process.env.PGHOST, user: 'postgres', database: 'postgres',
  connectionTimeoutMillis: 1000, query_timeout: 1000 });
try {
  await client.connect();
  left = Number((await client.query('select count(*) from jobs where not done')).rows[0].count);
} catch {} finally { client.end().catch(() => {}); }
const stats = await fetch('http://127.0.0.1:8080/stats').then((r) => r.json());
console.log(JSON.stringify({
  ...stats, left, db: left !== null,
  // No "done" when the queue is empty: a worker that comes back with a batch it leased before can
  // still pay after that. The copy has settled when nothing has changed for QUIET seconds, which
  // is longer than a lease.
  progress: [stats.paid, stats.extra, stats.refused, left],
}));
