// A liquidation bot that trusts the indexer: it reads unhealthy positions from Postgres and
// liquidates each one through Aave, paying with USDC it holds.
import { maxUint256, keccak256, encodeAbiParameters, toHex } from 'viem';
import { A, wallet, rpc, poolAbi, erc20Abi, db, sleep, log, LIQUIDATOR } from './common.mjs';

const pg = db();
// Fund the bot: write its USDC balance straight into the token's storage (balances live at slot 9).
const slot = keccak256(encodeAbiParameters([{ type: 'address' }, { type: 'uint256' }], [LIQUIDATOR, 9n]));
// BOT_USDC sets how much the bot can spend, in dollars; a billion unless a scenario says less.
const capital = BigInt(process.env.BOT_USDC || 1_000_000_000) * 10n ** 6n;
await rpc('anvil_setStorageAt', [A.usdc, slot, toHex(capital, { size: 32 })]);
await rpc('anvil_setBalance', [LIQUIDATOR, toHex(10n ** 21n)]);
await wallet.writeContract({ account: LIQUIDATOR, address: A.usdc, abi: erc20Abi, functionName: 'approve', args: [A.pool, maxUint256], chain: undefined });
log('bot ready', LIQUIDATOR, 'capital', capital / 10n ** 6n, 'USDC');

const tried = new Map();
for (;;) {
  try { await step(); } catch (e) { log('bot step failed, retrying', e.shortMessage || e.message); }
  await sleep(Number(process.env.TICK_MS || 250));
}

async function step() {
  const { rows } = await pg.query(`select address from positions where debt > 0 and hf < 1000000000000000000 order by hf asc limit 500`);
  for (const { address } of rows) {
    if ((tried.get(address) || 0) > Date.now() - 1000) continue;
    tried.set(address, Date.now());
    try {
      await wallet.writeContract({ account: LIQUIDATOR, address: A.pool, abi: poolAbi, functionName: 'liquidationCall',
        args: [A.weth, A.usdc, address, maxUint256, false], chain: undefined });
    } catch (e) { log('liquidation failed', address, e.shortMessage || e.message); }
  }
}
