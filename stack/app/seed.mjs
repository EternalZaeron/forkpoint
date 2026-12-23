// Opens N real Aave v3 positions on the fork: WETH collateral, USDC debt, each at its own distance
// from liquidation, so a price drop of X% liquidates a predictable slice of them.
import { parseEther, maxUint256, toHex } from 'viem';
import { A, chain, wallet, rpc, poolAbi, erc20Abi, borrower, log } from './common.mjs';

const N = Number(process.env.N || 300);
const send = (from, address, abi, functionName, args, value) =>
  wallet.writeContract({ account: from, address, abi, functionName, args, value, chain: undefined });

const debtOf = async (who) => (await chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getUserAccountData', args: [who] }))[1];

async function open(i) {
  const who = borrower(i);
  if ((await debtOf(who)) > 0n) return;
  const eth = parseEther(String(1 + (i % 20))); // 1 to 20 ETH of collateral
  await rpc('anvil_setBalance', [who, toHex(eth + parseEther('1'))]);
  await send(who, A.weth, erc20Abi, 'deposit', [], eth);
  await send(who, A.weth, erc20Abi, 'approve', [A.pool, maxUint256]);
  await send(who, A.pool, poolAbi, 'supply', [A.weth, eth, who, 0]);
  const [, , available] = await chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getUserAccountData', args: [who] });
  const share = 50n + BigInt((i * 37) % 49); // borrow 50% to 98% of what Aave allows
  const usdc = (available * share) / 100n / 100n; // base currency has 8 decimals, USDC 6
  await send(who, A.pool, poolAbi, 'borrow', [A.usdc, usdc, 2n, 0, who]);
}

const t0 = Date.now();
const chunk = Number(process.env.CHUNK || 16);
for (let i = 0; i < N; i += chunk) {
  await Promise.all(Array.from({ length: Math.min(chunk, N - i) }, (_, k) => open(i + k).catch((e) => log('open failed', i + k, e.shortMessage || e.message))));
  if ((i / chunk) % 5 === 0) log(`seeded ${Math.min(i + chunk, N)}/${N}`);
}
// A cold fork can drop a call; check every position on chain and open again what is missing.
for (let round = 0; round < 5; round++) {
  const missing = [];
  for (let i = 0; i < N; i++) if ((await debtOf(borrower(i))) === 0n) missing.push(i);
  if (!missing.length) break;
  log(`round ${round + 1}: ${missing.length} positions without debt, opening them again`);
  for (const i of missing) await open(i).catch((e) => log('open failed', i, e.shortMessage || e.message));
}
log(`seeded ${N} positions in ${Date.now() - t0} ms`);
