// What a scenario did to this stack, as one line of JSON. forkpoint runs it before the first step
// and while the copy settles, and keeps the last one.
//
// It asks only the chain. A scenario that freezes the database, kills the indexer or cuts the
// network must not also blind the report: the borrowers are deterministic, and the liquidations
// are events on the chain. The database is asked one thing, how far behind the indexer is, and
// is given a second to answer.
import { formatUnits } from 'viem';
import pg from 'pg';
import { A, chain, rpc, poolAbi, oracleAbi, borrower } from './common.mjs';

const N = Number(process.env.N || 300);
const from = BigInt((await rpc('anvil_nodeInfo')).forkConfig.forkBlockNumber) + 1n;
// Everything is read at one block. The bot mines while the report reads, and events read up to
// one block beside balances read at a later one once showed 153 liquidations for a state that 159
// had made.
const head = await chain.getBlockNumber();
const at = { blockNumber: head };
const [wethPrice, deficit, proxy, events, accounts, indexed] = await Promise.all([
  chain.readContract({ address: A.oracle, abi: oracleAbi, functionName: 'getAssetPrice', args: [A.weth], ...at }),
  chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getReserveDeficit', args: [A.usdc], ...at }).catch(() => null),
  proxyStats(),
  chain.getContractEvents({ address: A.pool, abi: poolAbi, eventName: 'LiquidationCall', fromBlock: from, toBlock: head }),
  // one eth_call through Multicall3 for every borrower: the report must not starve the bot it watches
  chain.multicall({ allowFailure: false, batchSize: 0, ...at, contracts: Array.from({ length: N }, (_, i) =>
    ({ address: A.pool, abi: poolAbi, functionName: 'getUserAccountData', args: [borrower(i)] })) }),
  indexerBlock(),
]);

// The proxy's counts, misses above all. Under load it can be slow to answer: two tries, and null
// (not 0) when neither answers, so that a missing count is never read as no misses.
async function proxyStats() {
  for (let i = 0; i < 2; i++) {
    try {
      return await fetch(process.env.PROXY_URL || 'http://127.0.0.1:8546', { signal: AbortSignal.timeout(4000) }).then((x) => x.json());
    } catch {}
  }
  return {};
}

async function indexerBlock() {
  const client = new pg.Client({ host: process.env.PGHOST || '/var/run/postgresql', user: 'postgres',
    database: 'postgres', connectionTimeoutMillis: 1000, query_timeout: 1000 });
  try {
    await client.connect();
    const { rows } = await client.query('select block from cursor where id = 1');
    return rows.length ? Number(rows[0].block) : null;
  } catch { return null; } finally { client.end().catch(() => {}); }
}

let borrowers = 0, liquidatable = 0, debt = 0n, underwater = 0n;
for (const [col, d, , , , hf] of accounts) {
  if (d === 0n) continue;
  borrowers++; debt += d;
  if (hf < 10n ** 18n) liquidatable++;
  if (d > col) underwater += d - col;
}
let repaid = 0n, seized = 0n;
for (const e of events) { repaid += e.args.debtToCover; seized += e.args.liquidatedCollateralAmount; }
const usd = (base8) => Number(formatUnits(BigInt(base8), 8));
const seizedEth = Number(formatUnits(seized, 18));
const repaidUsd = Number(formatUnits(repaid, 6));
const deficitUsd = deficit === null ? null : Math.round(Number(formatUnits(deficit, 6)));
const out = {
  block: Number(head),
  indexer_lag: indexed === null ? null : Number(head) - indexed,   // null: the database did not answer
  weth_usd: usd(wethPrice),
  borrowers,
  liquidatable,
  liquidations: events.length,
  repaid_usd: Math.round(repaidUsd),
  seized_eth: Number(seizedEth.toFixed(4)),
  // what the bot holds against what it paid, at the oracle price the scenario left
  bot_profit_usd: Math.round(seizedEth * usd(wethPrice) - repaidUsd),
  debt_usd: Math.round(usd(debt)),
  underwater_usd: Math.round(usd(underwater)),
  deficit_usd: deficitUsd,
  mainnet_misses: proxy.misses ?? null,
};
// forkpoint's contract: 'done' ends the wait at once; otherwise the wait ends when 'progress' has
// not changed for a while. New blocks alone are not progress: a bot can mine reverts forever.
out.done = liquidatable === 0;
out.progress = [liquidatable, out.liquidations, deficitUsd];
console.log(JSON.stringify(out));
