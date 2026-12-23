// Follows Aave events on the fork into Postgres and keeps every position's health factor current.
import { A, chain, rpc, poolAbi, db, sleep, log } from './common.mjs';

const pg = db();
await pg.query(`create table if not exists positions (
  address text primary key, collateral numeric, debt numeric, hf numeric, block bigint, updated_at timestamptz default now())`);
await pg.query(`create table if not exists liquidations (
  tx text primary key, block bigint, borrower text, debt_covered numeric, collateral_seized numeric, liquidator text, at timestamptz default now())`);
await pg.query(`create table if not exists cursor (id int primary key, block bigint)`);

// From the block after the fork: anvil knows where it forked, wherever the indexer runs.
const forkBlock = async () => BigInt((await rpc('anvil_nodeInfo')).forkConfig.forkBlockNumber) + 1n;
const start = process.env.FROM_BLOCK ? BigInt(process.env.FROM_BLOCK) : await forkBlock();
let { rows } = await pg.query('select block from cursor where id = 1');
let next = rows.length ? BigInt(rows[0].block) + 1n : start;
const known = new Set((await pg.query('select address from positions')).rows.map((r) => r.address));

async function refresh(block) {
  const all = [...known];
  const data = await Promise.all(all.map((user) =>
    chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getUserAccountData', args: [user] })));
  const client = await pg.connect();
  try {
    await client.query('begin');
    for (let i = 0; i < all.length; i++) {
      const [col, debt, , , , hf] = data[i];
      await client.query(
        `insert into positions (address, collateral, debt, hf, block) values ($1,$2,$3,$4,$5)
         on conflict (address) do update set collateral=$2, debt=$3, hf=$4, block=$5, updated_at=now()`,
        [all[i], col.toString(), debt.toString(), hf.toString(), block.toString()]);
    }
    await client.query('commit');
    client.release();
  } catch (e) { client.release(true); throw e; } // a broken connection is not given back to the pool
}

for (;;) {
  try { await step(); } catch (e) { log('indexer step failed, retrying', e.shortMessage || e.message); }
  await sleep(Number(process.env.TICK_MS || 250));
}

async function step() {
  const head = await chain.getBlockNumber();
  if (head >= next) {
    const logs = await chain.getContractEvents({ address: A.pool, abi: poolAbi, fromBlock: next, toBlock: head });
    for (const l of logs) {
      if (l.eventName === 'Supply' || l.eventName === 'Borrow') known.add(l.args.onBehalfOf);
      if (l.eventName === 'LiquidationCall') {
        await pg.query(`insert into liquidations (tx, block, borrower, debt_covered, collateral_seized, liquidator)
          values ($1,$2,$3,$4,$5,$6) on conflict do nothing`,
          [l.transactionHash, l.blockNumber.toString(), l.args.user, l.args.debtToCover.toString(), l.args.liquidatedCollateralAmount.toString(), l.args.liquidator]);
      }
    }
    await refresh(head);
    await pg.query('insert into cursor (id, block) values (1, $1) on conflict (id) do update set block = $1', [head.toString()]);
    next = head + 1n;
  }
}
