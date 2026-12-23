// What a scenario did to this stack, as one line of JSON. forkpoint reads it before the first
// step and while the copy settles, and keeps the last one.
import { formatUnits } from 'viem';
import { A, chain, poolAbi, oracleAbi, db } from './common.mjs';

const pg = db();
// The truth comes from the chain, not from the stack's own database: a scenario that breaks the
// indexer must not also blind the report. The database gives the list of borrowers to ask about,
// and how far behind the indexer is.
const { rows: [r] } = await pg.query(`select
    (select coalesce(block, 0) from cursor where id = 1) as indexed,
    (select count(*) from liquidations) as liquidations,
    (select coalesce(sum(debt_covered), 0) from liquidations) as repaid,
    (select coalesce(sum(collateral_seized), 0) from liquidations) as seized,
    (select coalesce(json_agg(address), '[]') from positions) as addresses`);
const [head, wethPrice, deficit, proxy, accounts] = await Promise.all([
  chain.getBlockNumber(),
  chain.readContract({ address: A.oracle, abi: oracleAbi, functionName: 'getAssetPrice', args: [A.weth] }),
  chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getReserveDeficit', args: [A.usdc] }).catch(() => null),
  fetch('http://127.0.0.1:8546').then((x) => x.json()).catch(() => ({})),
  Promise.all(r.addresses.map((user) =>
    chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getUserAccountData', args: [user] }))),
]);
let borrowers = 0, liquidatable = 0, debt = 0n, underwater = 0n;
for (const [col, d, , , , hf] of accounts) {
  if (d === 0n) continue;
  borrowers++; debt += d;
  if (hf < 10n ** 18n) liquidatable++;
  if (d > col) underwater += d - col;
}
const usd = (base8) => Number(formatUnits(BigInt(base8), 8));
const repaid = Number(formatUnits(BigInt(r.repaid), 6));
const seizedEth = Number(formatUnits(BigInt(r.seized), 18));
const deficitUsd = deficit === null ? null : Math.round(Number(formatUnits(deficit, 6)));
const out = {
  block: Number(head),
  indexer_lag: Number(head) - Number(r.indexed || 0),
  weth_usd: usd(wethPrice),
  borrowers,
  liquidatable,
  liquidations: Number(r.liquidations),
  repaid_usd: Math.round(repaid),
  seized_eth: Number(seizedEth.toFixed(4)),
  // what the bot holds against what it paid, at the oracle price the scenario left
  bot_profit_usd: Math.round(seizedEth * usd(wethPrice) - repaid),
  debt_usd: Math.round(usd(debt)),
  underwater_usd: Math.round(usd(underwater)),
  deficit_usd: deficitUsd,
  mainnet_misses: proxy.misses ?? null,
};
// forkpoint's contract: 'done' ends the wait at once; otherwise the wait ends when 'progress' has
// not changed for a while. New blocks alone are not progress: a bot can mine reverts forever.
out.done = out.indexer_lag === 0 && liquidatable === 0;
out.progress = [liquidatable, out.liquidations, deficitUsd];
console.log(JSON.stringify(out));
await pg.end();
