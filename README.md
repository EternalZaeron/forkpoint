# forkpoint

**Fork a whole running stack, not just a chain: every machine of it, at one instant, with the
connections between them still open.**

A DeFi system is more than its contracts. There is a mainnet fork, a database, an indexer that
fills it and a bot that acts on what the indexer says, often on separate machines. To test what
that system does in a crash, you have to bring all of it up, seed it and let it sync. Then you
have to do it all again for the next scenario, because each scenario changes the state.

forkpoint does the slow part once. It brings the stack up and pauses all of its machines in the
same few milliseconds. It captures each one as a [virtax](https://github.com/boxd-sh/virtax) point
(memory and disks). After that, every scenario runs in its own copy of the running stack:
- with its own network, so copies don't share state;
- with no way out to the internet;
- with the TCP connections between its machines intact.

On one 8-core host, measured with the final code:

| Aave v3 stack: anvil mainnet fork, 300 positions, Postgres, indexer, liquidation bot | one machine | four machines |
|---|---|---|
| Bring it up and seed it, once | 128 s | 161 s |
| Pause every machine, then capture them all | 15 ms, 6.5 s | 16 ms, 12.6 s |
| A copy's machines running | 0.37 s | 0.56 s |
| A copy's chain and database answering | **1.5 s** | **1.6 s** |
| 15 scenarios, one copy at a time | 171 s | |
| 15 scenarios, all copies at once | **61 s** | |
| 30 scenarios, all copies at once | **133 s** | |
| 10 failure scenarios, all copies at once | | **45 s** |

For comparison, bringing the stack up again for every scenario costs 128 s plus the scenario
itself. For 30 scenarios that is about 70 minutes (computed: 30 × (128 s + ~10 s)).

## What it finds

A scenario is one line of a file ([aave.txt](scenarios/aave.txt), [aave-mesh.txt](scenarios/aave-mesh.txt)):

```
eth-30-bot-thin          set bot BOT_USDC=250000; price WETH -30
eth-staged-15-30-45      price WETH -15; wait 3; price WETH -30; wait 3; price WETH -45
eth-30-db-frozen-10s     pause db; price WETH -30; wait 10; resume db
bot-cut-db-{5,10,20}s    cut bot db; price WETH -30; wait {5,10,20}; heal bot db
```

### A crash, played 15 ways

All 15 scenarios ran at once, in 61 s ([raw results](docs/results/scenarios-15-at-a-time.json)):

| scenario | liquidations | repaid | bot profit | still liquidatable | new Aave deficit | blocks mined |
|---|---|---|---|---|---|---|
| eth-10 | 30 | $201k | $8k | 0 | $0 | 71 |
| eth-30 | 159 | $1.58M | $63k | 0 | **$107k** | 204 |
| eth-60 | 300 | $1.87M | $74k | 0 | **$1.07M** | 355 |
| eth-30-bot-down | 0 | $0 | $0 | 159 | $0, but $58k underwater | 1 |
| eth-30-bot-thin | 27 | $249k | $10k | 132 | $42k | **425** |
| eth-30-indexer-down | 0 | $0 | $0 | **159** | $0, but $58k underwater | 1 |
| eth-staged-15-30-45 | 250 | $2.16M | **−$43k** | 0 | $342k | 298 |
| usdc-up-15 | 48 | $449k | $88k | 0 | $0 | 79 |

What these runs show:

- **Liquidating everyone is not enough.** At −30% the bot clears every unhealthy position, and
  Aave still books $107k of deficit. Aave 3.3 and later write off what the collateral cannot cover.
- **A bot that runs out of money keeps spending.** With $250k of capital the bot runs dry after
  27 liquidations. It then keeps sending liquidations that revert, and they are mined as blocks:
  425 blocks, against about 200 in the other scenarios.
- **A stopped indexer hides the risk.** With the indexer down, the stack's own database says
  nothing is liquidatable. The chain says 159 positions are. This is why forkpoint's report reads
  the chain, not the stack's database.
- **A crash in steps costs the bot money.** It buys collateral at −15% that is worth less at −45%,
  and ends at −$43k.

The same crash at 30 depths, −2% to −60%, all at once, took 133 s
([raw results](docs/results/grid-30-at-a-time.json)):

| ETH drop | 6% | 10% | 18% | 20% | 30% | 40% | 50% | 52% | 60% |
|---|---|---|---|---|---|---|---|---|---|
| liquidations | 6 | 30 | 80 | 97 | 159 | 220 | 286 | 299 | 297 |
| new deficit | $0 | $0 | $1.4k | $7k | $107k | $318k | $637k | $715k | $1.07M |
| bot profit | $1.2k | $8k | $33k | $40k | $63k | $77k | $85k | **$85k** | $73k |

The deficit starts at −18%. The bot's profit peaks at −52% and falls after that.

### The machines fail, the network splits

The four-machine stack ran 10 failure scenarios at once, in 45 s
([raw results](docs/results/mesh-failures-10-at-a-time.json)). forkpoint does these steps itself,
to whole machines:

| scenario | liquidations | still liquidatable | first liquidation after the last step |
|---|---|---|---|
| eth-30 | 157 | 0 | 4.4 s |
| eth-30-db-frozen-10s: `pause db` through the crash | 159 | 0 | 7.0 s |
| eth-30-chain-frozen-10s | 159 | 0 | 4.9 s |
| eth-30-indexer-frozen-10s | 159 | 0 | 6.8 s |
| eth-30-bot-cut-from-db: `cut`, 10 s, `heal` | 159 | 0 | 5.4 s |
| eth-30-indexer-cut-chain | 159 | 0 | 7.1 s |
| eth-30-db-dies: `kill db` | 0 | 159, $63k underwater | never |
| eth-30-bot-machine-dies | 0 | 159, $63k underwater | never |
| eth-30-split-for-good: `cut` with no `heal` | 0 | 159, $63k underwater | never |

The stack rides through a frozen machine or a short split. It cannot get past a dead database.

### How long a healed network keeps the bot down

Cut the bot off from its database during the crash, heal the network, and measure how long the
bot takes to liquidate again ([raw results](docs/results/mesh-partition-recovery.json)):

| cut for | bot back after the heal, pg defaults | with a 2 s query timeout |
|---|---|---|
| 5 s | 3.7 s | 3.2 s |
| 10 s | 5.3 s | 4.8 s |
| 20 s | 16.0 s | 2.9 s |
| 30 s | **24.1 s** | 2.7 s |
| 45 s | 8.1 s | 2.8 s |
| 60 s | **47.0 s** | 3.2 s |

With pg's defaults the recovery time is a sawtooth, not a curve. A query sent during the split
sits in TCP's retransmit queue, and TCP retries with an exponential backoff. The retries land
about 6, 13, 25, 51 and 102 s into the split. After the network heals, nothing happens until the
next retry. A 30 s split heals just after the retry at 25 s, so the bot waits for the one at 51 s:
24 s of extra downtime. A 45 s split waits only for the same retry at 51 s, so it costs less.

The fix is a query timeout ([common.mjs](stacks/aave/common.mjs)). pg then throws the stuck
connection away and opens a new one. Both columns come from one run against one capture: the
no-timeout scenarios start with `set bot PG_TIMEOUT_MS=0`, which brings back pg's default. One
`forkpoint run` found the problem, checked the fix and showed the old behaviour side by side.

## How it works

```
 prepare (once)                                       run (each scenario)
 ┌─ network 10.96.K.0/24 ──────────────────────┐       ┌─ network 10.96.J.0/24, no way out ─┐
 │ chain .10   anvil ── proxy ── mainnet RPC   │       │ chain .10  db .11  indexer .12 ... │
 │ db .11      Postgres                        │ copy  │ each machine, inside:              │
 │ indexer .12 ── reads chain, writes db       │ ───►  │   still 10.96.K.x, still talking   │
 │ bot .13     ── reads db, liquidates on chain│       │   over the connections it had      │
 └── pause all (16 ms) ── capture all (12.6 s) ┘       └─ steps (act.sh, pause/kill/cut) ───┘
                                                          → report.mjs until it settles
```

### One instant for the whole stack

`prepare` brings each machine up with `start.sh ROLE`. Then it pauses all of them in parallel,
with `vx machine pause`, which takes 16 ms for four machines. Only then does it capture each one.
No machine runs on past the others. A packet one machine sent in that window is still in the
sender's kernel, unacknowledged, and TCP sends it again in the copy.

### A copy keeps its addresses

Every copy needs a network of its own, or two copies would talk to each other. virtax will not let
two networks share a range, so every copy comes up with new addresses. That breaks every
connection open at the instant of capture. We first measured this with two machines and one long
TCP connection between them. In the copy, the socket stayed `ESTABLISHED` between the old
addresses, data stopped flowing and no error came. Linux would have retried for about 15 minutes
before giving up. In the stack, that is the indexer's and the bot's pools of connections to
Postgres, and the bot's keep-alive connection to the chain.

[forkpoint-net](guest/forkpoint-net) solves this inside each machine of a copy, before anything
else runs:
- it puts the machine's old address back, on `lo`;
- it installs a 1:1 translation of the whole range with nftables prefix NAT, both ways.

Inside the machine everything still lives on the old range. On the wire everything travels on
the new one. With this in place, the stuck connection from the experiment came back at once and
flushed the 700 messages it had queued. No application in the stack knows it was copied. The
indexer's connection still points at `db`'s old address, and that address still works. New
connections can use the old address or the name, through virtax's `--known-as`.

### A copy has no way out

Each copy is created with `--egress eth0=none`, so everything it needs has to be in memory
already. Four things make that true:

1. *A caching proxy between anvil and mainnet* ([proxy.mjs](stacks/aave/proxy.mjs)). anvil fetches
   state lazily from the fork RPC. With no network it retries and hangs, so one missing slot
   freezes the copy. The proxy remembers every answer. In a copy it answers a miss at once, with
   an error, and counts it. Every run above had 0 misses.
2. *Two system contracts read on every block.* Every new block writes one slot of the EIP-4788
   beacon-root ring buffer and one of the EIP-2935 block-hash ring buffer. anvil first fetches
   the old value of each. That was 4,500 of the 7,000 fork requests in a prepare, and the first
   offline copies stalled on them. Nothing reads those old values, and the block overwrites them,
   so the proxy answers zero for those two addresses without asking anyone.
3. *A rehearsal before the capture* ([warm.mjs](stacks/aave/warm.mjs)). Inside an `evm_snapshot`
   it plays crashes from 10% to 60%, liquidates every position each one makes liquidatable, then
   reverts. A full liquidation, a partial one and one that leaves a deficit each read different
   storage slots, and the rehearsal caches all of them: 2,186 liquidations, played and undone.
4. *Prices that scenarios move.* `warm.mjs` also reads the WETH and USDC price sources' code,
   balance and slot 0, because `price` writes there.

### The report reads the chain

[report.mjs](stacks/aave/report.mjs) prints one line of JSON. It asks only the chain: the
borrowers are deterministic, and the liquidations are `LiquidationCall` events. That keeps it
working when a scenario freezes the database or cuts the network. All 300 positions come back in
one `eth_call` through Multicall3. An earlier version made 300 calls per poll and took enough
CPU from the bot it was watching to slow it down.

The report also decides when the copy has settled. It carries a `done` flag and a `progress`
value. forkpoint stops waiting when `done` is true, or when `progress` has not changed for 10 s.
New blocks do not count as progress: the bot with thin capital mines reverts forever.

### The cluster has limits, and forkpoint respects them

- **Room for machines.** When the scheduler answers `exhausted`, forkpoint queues that copy and
  starts it when another one ends.
- **Room on disk.** Every capture keeps frozen disks in the storage pool, a 64 GiB file on a
  single-server install. During development the pool filled up, and new copies waited for room
  that never came. Now `prepare` removes the points of the stack's earlier prepare. A copy that
  is not ready within `LIMIT` seconds fails with the reason virtax gives. `forkpoint clean --all`
  removes every machine, point and disk that no captured stack needs.

## Run it

You need a Linux host with KVM and kernel 6.17 or later. The numbers above come from a GCP
`n2-standard-8` (8 vCPU, 32 GB) with nested virtualization, running Ubuntu 26.04.

```bash
bash spike/install-virtax.sh      # virtax on this one server
bin/forkpoint template            # the disk every machine starts from: node 22, Postgres, foundry, nftables

bin/forkpoint prepare aave      RPC=https://ethereum-rpc.publicnode.com N=300   # one machine
bin/forkpoint prepare aave-mesh RPC=https://ethereum-rpc.publicnode.com N=300   # four machines

bin/forkpoint run aave scenarios/aave.txt             # every scenario at once
bin/forkpoint run aave scenarios/aave.txt -j 1        # one at a time
bin/forkpoint run aave scenarios/aave-grid.txt        # 30 crash depths
bin/forkpoint run aave-mesh scenarios/aave-mesh.txt   # failures of machines and network

bin/forkpoint list            # captured stacks; copies still running
bin/forkpoint clean [--all]   # copies left by --keep; with --all, everything unused
```

The RPC is needed only during `prepare`. Each run writes `results/<stack>-<time>/` with
`summary.json`, a JSON file and a log for each scenario, and the tail of every machine's logs
from inside each copy.

### Steps

| step | done by | what it does |
|---|---|---|
| `wait 3` | forkpoint | waits while the copy keeps running |
| `pause db`, `resume db` | forkpoint | freezes a whole machine and lets it carry on |
| `kill bot` | forkpoint | ends a machine at once |
| `cut bot db`, `heal bot db` | forkpoint | drops all traffic between two machines, then lets it through |
| `price WETH -30` | act.sh | moves an asset's Aave oracle price, relative to the capture |
| `stop bot`, `start bot` | act.sh | stops one process of the stack and keeps it stopped |
| `set bot TICK_MS=4000` | act.sh | restarts a process with these variables (`BOT_USDC`, `PG_TIMEOUT_MS`) |
| `mine 10` | act.sh | mines empty blocks |

`{a..b..c}` and `{x,y,z}` in a line make one scenario for each value.

## Bring your own stack

A stack is a directory under `stacks/`:

- `stack.conf` lists the machines (`MACHINES="chain:2:2G db:1:1G …"`, name:cpus:memory, in the
  order they come up). It also says where the report runs, how to tell a copy is ready, the
  variables every machine gets, and which machine each step goes to (`ROUTE_price=chain`).
- `start.sh ROLE` brings up one machine. forkpoint captures the stack when the last one returns.
- `act.sh VERB ARGS…` is what a scenario can do to the stack.
- `report.mjs` prints one line of JSON: whatever you want to measure, plus `done` and `progress`.

[aave](stacks/aave) and [aave-mesh](stacks/aave-mesh) are the same stack on one machine and on
four, and share their code. Nothing in `bin/forkpoint` or `guest/forkpoint-net` knows about Aave.

## Built during the hackathon

All of it. The repository started on 23 December 2026, with a spike that measured a plain anvil
fork against clones from a point ([spike/measure.sh](spike/measure.sh)). That spike is why
forkpoint copies a whole stack rather than a chain. Plain anvil starts cold in 1.8 s, so a clone
saves little. The time goes into seeding, syncing and warming a stack, and a point keeps all of it.

## Limits

- **Contention.** Copies share the host's 8 cores. Alone, a copy settles a −30% crash in about
  5 s. With 15 copies at once it takes 11 to 35 s. The run as a whole is still 2.8× faster than
  one copy at a time.
- **A cold host.** The first copy after the host reboots took 15 s, not 1.5 s.
- **Prices are set, not traded.** `price` replaces the oracle's price source with a contract that
  returns a fixed value. That bypasses Aave's price caps, so a USDC depeg can go further than the
  cap adapter would allow on mainnet.
- **IPv4, one network per stack.** forkpoint-net translates one IPv4 range. Each copy takes one
  10.96.K.0/24 range, so a cluster runs at most 250 copies at a time.
- **The guests need nftables.** The template installs it. A stack built on another image needs
  `nft` and `ip` inside each machine.

## License

MIT
