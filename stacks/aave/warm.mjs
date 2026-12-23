// Rehearsal: before the stack is captured, play one crash and one liquidation, then undo them.
// Every storage slot a scenario will need is then in anvil's memory, so a copy of the stack runs
// with no way out to the internet.
import { maxUint256, keccak256, encodeAbiParameters, toHex } from 'viem';
import { A, chain, wallet, rpc, poolAbi, oracleAbi, erc20Abi, borrower, log, LIQUIDATOR } from './common.mjs';

const MOCK = '0x60005460005260206000f3'; // returns storage slot 0 to any call, such as latestAnswer()
const source = await chain.readContract({ address: A.oracle, abi: oracleAbi, functionName: 'getSourceOfAsset', args: [A.weth] });
// A scenario puts its own price into slot 0 of an asset's price source; anvil would first fetch
// the source's account and the slot's mainnet value, which a copy with no way out cannot. Read
// them now for every asset a scenario can move, so they are in memory.
for (const asset of [A.weth, A.usdc]) {
  const src = await chain.readContract({ address: A.oracle, abi: oracleAbi, functionName: 'getSourceOfAsset', args: [asset] });
  await rpc('eth_getStorageAt', [src, '0x0', 'latest']);
  await rpc('eth_getCode', [src, 'latest']);
  await rpc('eth_getBalance', [src, 'latest']);
  await rpc('eth_getTransactionCount', [src, 'latest']);
}
// The report reads every borrower in one call through Multicall3: fetch its code now.
await chain.multicall({ allowFailure: false, contracts: [{ address: A.pool, abi: poolAbi, functionName: 'getUserAccountData', args: [LIQUIDATOR] }] });
// Aave 3.3 and later book what a liquidation cannot cover as the reserve's deficit.
try { await chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getReserveDeficit', args: [A.usdc] }); } catch {}
const id = await rpc('evm_snapshot');
const price = await chain.readContract({ address: A.oracle, abi: oracleAbi, functionName: 'getAssetPrice', args: [A.weth] });
await rpc('anvil_setCode', [source, MOCK]);
await rpc('anvil_setStorageAt', [source, toHex(0, { size: 32 }), toHex((price * 50n) / 100n, { size: 32 })]);
const slot = keccak256(encodeAbiParameters([{ type: 'address' }, { type: 'uint256' }], [LIQUIDATOR, 9n]));
await rpc('anvil_setStorageAt', [A.usdc, slot, toHex(10n ** 15n, { size: 32 })]);
await rpc('anvil_setBalance', [LIQUIDATOR, toHex(10n ** 21n)]);
await wallet.writeContract({ account: LIQUIDATOR, address: A.usdc, abi: erc20Abi, functionName: 'approve', args: [A.pool, maxUint256], chain: undefined });
// Play every level of crash a scenario may ask for, and liquidate everyone it makes liquidatable:
// a full liquidation, a half one and one that leaves bad debt each read different storage.
const N = Number(process.env.N || 300);
const levels = (process.env.WARM_DROPS || '10,20,30,40,50,60').split(',').map(Number);
let done = 0;
await rpc('evm_revert', [id]);
for (const drop of levels) {
  const level = await rpc('evm_snapshot');
  await rpc('anvil_setStorageAt', [source, toHex(0, { size: 32 }), toHex((price * BigInt(100 - drop)) / 100n, { size: 32 })]);
  await rpc('anvil_setCode', [source, MOCK]);
  await rpc('anvil_setStorageAt', [A.usdc, slot, toHex(10n ** 15n, { size: 32 })]);
  await rpc('anvil_setBalance', [LIQUIDATOR, toHex(10n ** 21n)]);
  await wallet.writeContract({ account: LIQUIDATOR, address: A.usdc, abi: erc20Abi, functionName: 'approve', args: [A.pool, maxUint256], chain: undefined });
  for (let i = 0; i < N; i++) {
    const [, debt, , , , hf] = await chain.readContract({ address: A.pool, abi: poolAbi, functionName: 'getUserAccountData', args: [borrower(i)] });
    if (debt === 0n || hf >= 10n ** 18n) continue;
    for (let k = 0; k < 2; k++) { // a second call reaches what is left after the first
      try {
        await wallet.writeContract({ account: LIQUIDATOR, address: A.pool, abi: poolAbi, functionName: 'liquidationCall',
          args: [A.weth, A.usdc, borrower(i), maxUint256, false], chain: undefined });
        done++;
      } catch { break; }
    }
  }
  await rpc('evm_revert', [level]);
}
log(`rehearsal: ${done} liquidations over drops ${levels.join(',')} played and undone; WETH source ${source}, price ${price}`);
