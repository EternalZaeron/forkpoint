// What every process of the stack shares: the chain, the database and Aave v3 on mainnet.
import { createPublicClient, createWalletClient, http, parseAbi, keccak256, encodePacked, getAddress } from 'viem';
import { mainnet } from 'viem/chains';
import pg from 'pg';

export const RPC = process.env.RPC_LOCAL || 'http://127.0.0.1:8545';
const transport = http(RPC, { batch: { batchSize: 200, wait: 2 }, retryCount: 0, timeout: 60_000 });
export const chain = createPublicClient({ chain: mainnet, transport });
export const wallet = createWalletClient({ chain: mainnet, transport }); // anvil runs with --auto-impersonate
export const rpc = (method, params = []) => chain.request({ method, params });

export const A = {
  pool: '0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2',
  oracle: '0x54586bE62E3c3580375aE3723C145253060Ca0C2',
  weth: '0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2',
  usdc: '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48',
};
export const poolAbi = parseAbi([
  'function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode)',
  'function borrow(address asset, uint256 amount, uint256 interestRateMode, uint16 referralCode, address onBehalfOf)',
  'function liquidationCall(address collateralAsset, address debtAsset, address user, uint256 debtToCover, bool receiveAToken)',
  'function getReserveDeficit(address asset) view returns (uint256)',
  'function getUserAccountData(address user) view returns (uint256 totalCollateralBase, uint256 totalDebtBase, uint256 availableBorrowsBase, uint256 currentLiquidationThreshold, uint256 ltv, uint256 healthFactor)',
  'event Supply(address indexed reserve, address user, address indexed onBehalfOf, uint256 amount, uint16 indexed referralCode)',
  'event Borrow(address indexed reserve, address user, address indexed onBehalfOf, uint256 amount, uint8 interestRateMode, uint256 borrowRate, uint16 indexed referralCode)',
  'event LiquidationCall(address indexed collateralAsset, address indexed debtAsset, address indexed user, uint256 debtToCover, uint256 liquidatedCollateralAmount, address liquidator, bool receiveAToken)',
]);
export const erc20Abi = parseAbi([
  'function approve(address spender, uint256 amount) returns (bool)',
  'function balanceOf(address who) view returns (uint256)',
  'function deposit() payable',
]);
export const oracleAbi = parseAbi([
  'function getAssetPrice(address asset) view returns (uint256)',
  'function getSourceOfAsset(address asset) view returns (address)',
]);

// Borrowers are deterministic addresses, so every copy of the stack names the same people.
export const borrower = (i) => getAddress('0x' + keccak256(encodePacked(['string', 'uint256'], ['forkpoint-borrower', BigInt(i)])).slice(26));
export const LIQUIDATOR = borrower(1_000_000);

// A query that has not answered in PG_TIMEOUT_MS fails, and pg throws its connection away, so
// the next one opens a fresh connection instead of waiting on TCP to retry a dead one. A network
// that was cut and healed again would otherwise stall the stack for as long as TCP backs off.
// PG_TIMEOUT_MS=0 waits forever, as pg does by default.
const PG_TIMEOUT = Number(process.env.PG_TIMEOUT_MS ?? 2000) || undefined;
export const db = () => {
  const pool = new pg.Pool({ host: process.env.PGHOST || '/var/run/postgresql', user: 'postgres', database: 'postgres', max: 4,
    query_timeout: PG_TIMEOUT, connectionTimeoutMillis: PG_TIMEOUT, keepAlive: true });
  pool.on('error', () => {}); // an idle connection that breaks is dropped; the next query opens another
  return pool;
};
export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
export const log = (...a) => console.log(new Date().toISOString(), ...a);
