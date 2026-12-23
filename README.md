# forkpoint

**Fork a whole running stack, not just a chain.**

A DeFi system is more than its contracts: a mainnet fork, a database, an indexer that fills it and a
bot that acts on what the indexer says. Testing what that system does in a crash means bringing all
of it up, seeding it and letting it sync, and doing that again for every scenario, because each
scenario changes the state.

forkpoint brings the stack up once, captures it as a [virtax](https://github.com/boxd-sh/virtax)
point (memory and disks), and runs every scenario in its own copy of the running stack. On one
8-core host, a copy of an Aave v3 stack (anvil mainnet fork, 300 seeded positions, Postgres,
indexer, liquidation bot) answers in **1.4 s**. It runs offline, with no way out to the internet.

| | Per scenario | 30 scenarios |
|---|---|---|
| Bring the stack up for each scenario | 119 s to prepare, then the scenario | about 65 min (computed: 30 × (119 s + ~10 s)) |
| forkpoint, one copy at a time | 1.4 s to a ready copy, ~10 s to settle | about 7.5 min (15 scenarios measured: 226 s) |
| forkpoint, all copies at once | | **151 s, measured** |

## What it finds

The [scenario file](scenarios/aave.txt) is one line per scenario:

```
eth-30-bot-thin       set bot BOT_USDC=250000; price WETH -30
eth-30-indexer-down   stop indexer; price WETH -30
eth-staged-15-30-45   price WETH -15; wait 3; price WETH -30; wait 3; price WETH -45
eth-{10..60..10}      price WETH -{10..60..10}
```

One run of the 15 scenarios in that file, 15 copies at once, took 79 s
([raw results](docs/results/scenarios-15-at-a-time.json)):

| scenario | liquidations | repaid | bot profit | still liquidatable | new Aave deficit | blocks mined |
|---|---|---|---|---|---|---|
| eth-10 | 30 | $187k | $7k | 0 | $0 | 62 |
| eth-30 | 159 | $1.62M | $64k | 0 | **$104k** | 232 |
| eth-60 | 300 | $1.92M | $76k | 0 | **$1.09M** | 370 |
| eth-30-bot-down | 0 | $0 | $0 | 159 | $0, but $56k underwater | 1 |
| eth-30-bot-thin | 26 | $250k | $10k | 133 | $43k | **411** |
| eth-30-indexer-down | 0 | $0 | $0 | **159** | $0, but $56k underwater | 1 |
| eth-staged-15-30-45 | 250 | $2.24M | **−$26k** | 0 | $360k | 415 |
| usdc-up-15 | 48 | $434k | $85k | 0 | $0 | 87 |

Four things the runs found that a single happy-path test would not have:

- **Liquidating everyone is not enough.** At −30% the bot clears every unhealthy position and Aave
  still books $104k of deficit. Aave 3.3 and later write off what the collateral cannot cover. The
  grid below shows the deficit starts at −18%.
- **A bot that runs out of money keeps spending.** With $250k of capital the bot runs dry after 26
  liquidations. It then sends liquidations that revert, and they are mined as blocks: 411 blocks in
  a scenario where the others mine about 230.
- **A stopped indexer hides the risk.** With the indexer down, the stack's own database says nothing
  is liquidatable. The chain says 159 positions are. forkpoint's report reads the chain, not the
  stack's database, for this reason.
- **A crash in steps costs the bot money.** It buys collateral at −15% that is worth less at −45%:
  −$26k, where a single drop to −45% makes it money.

The same crash at 30 depths, from −2% to −60%, all 30 at once, took 151 s
([raw results](docs/results/grid-30-at-a-time.json)):

| ETH drop | 6% | 10% | 18% | 20% | 30% | 40% | 50% | 52% | 60% |
|---|---|---|---|---|---|---|---|---|---|
| liquidations | 6 | 30 | 80 | 98 | 159 | 220 | 286 | 300 | 300 |
| new deficit | $0 | $0 | $1.5k | $7k | $104k | $319k | $651k | $731k | $1.09M |
| bot profit | $1.3k | $7k | $32k | $39k | $64k | $80k | $88k | **$88k** | $76k |

## How it works

```
 prepare (once, 119 s)                         run (each scenario)
 ┌──────────────── stack machine ──────────┐    point ──copy disk (15 ms)──► copy 1 ┐
 │ anvil ── proxy ── mainnet RPC           │      │                         copy 2 │ egress none:
 │   │       (remembers every answer)      │      └──────────────────────► …      │ no way out
 │ seed 300 positions in Aave v3           │                                copy N ┘
 │ rehearsal: crash, liquidate, undo       │    in each copy: steps (act.sh), then
 │ Postgres ◄── indexer    bot ──► Aave    │    report.mjs until the stack has settled
 └───────────── capture: point (3.8 s) ────┘    → results/…/summary.json and a table
```

**A copy is the running stack.** `vx machine create --point` resumes the captured machine from its
memory: anvil with its fork cache, Postgres with its rows, the indexer and the bot mid-loop. Nothing
starts again. In the sequential run the disk copy took 15 ms, the machine was running at 0.57 s,
and the chain and the database answered at 1.4 s (averages of 15 runs).

**A copy has no way out.** Each copy is created with `--egress eth0=none`. Everything it needs has
to be in memory already. Three things made that true:

1. *A caching proxy between anvil and mainnet* ([proxy.mjs](stacks/aave/proxy.mjs)). anvil fetches
   state lazily from the fork RPC. With no network it retries and hangs, so a single missing slot
   freezes the copy. The proxy remembers every answer. In a copy it answers a miss at once with an
   error and counts it. Every scenario run reports its misses; all of the runs above had 0.
2. *Two system contracts that are read on every block.* After the merge, every new block writes one
   slot of the EIP-4788 beacon-root ring buffer and one of the EIP-2935 block-hash ring buffer, and
   anvil first fetches the old value. That was 4,500 of the 7,000 fork requests in a prepare, and
   the first offline copies stalled on them. Nothing reads those old values and the block overwrites
   them, so the proxy answers zero for those two addresses without asking anyone.
3. *A rehearsal before the capture* ([warm.mjs](stacks/aave/warm.mjs)). Inside an `evm_snapshot`
   it plays crashes of 10% to 60% and liquidates every position each one makes liquidatable, then
   reverts. A full liquidation, a partial one and one that leaves a deficit read different storage
   slots, and all of them are now cached. The rehearsal ran 2,186 liquidations and undid them all.

**Settling is the stack's call.** `report.mjs` prints one line of JSON with a `done` flag and a
`progress` value. forkpoint stops waiting when `done` is true, or when `progress` has not changed
for 5 s. New blocks do not count as progress: the bot with thin capital mines reverts forever, and
an earlier version that waited for the report to stop changing never settled.

**Steps and the report come from your working copy.** `act.sh` and `report.mjs` are pushed into
each copy when it starts, so a new kind of step or a new metric needs no new prepare.

**The cluster decides how many copies run.** On this host the virtax scheduler admitted about 15
copies of the 4 GiB stack at once and answered `exhausted` for the rest. forkpoint queues those and
starts each one when a slot frees. Host memory in use peaked at 8.8 GiB with 15 copies running.

## Run it

You need a Linux host with KVM and kernel 6.17 or later. The measurements above come from a GCP
`n2-standard-8` (8 vCPU, 32 GB) with nested virtualization, running Ubuntu 26.04.

```bash
# 1. virtax on one server: control, worker and ingress on this host
bash spike/install-virtax.sh

# 2. the tools machine every stack starts from: node 22, Postgres, foundry
bin/forkpoint template

# 3. bring the Aave stack up once and capture it (needs a mainnet RPC only here)
bin/forkpoint prepare aave RPC=https://ethereum-rpc.publicnode.com N=300

# 4. run scenarios, each in its own offline copy
bin/forkpoint run aave scenarios/aave.txt          # all at once
bin/forkpoint run aave scenarios/aave.txt -j 1     # one at a time
bin/forkpoint run aave scenarios/aave-grid.txt     # 30 crash depths

bin/forkpoint list     # captured stacks, copies still running
bin/forkpoint clean    # remove copies left by --keep
```

Each run writes `results/<stack>-<time>/`. It holds `summary.json`, one JSON file and one log per
scenario, and the tail of the bot's log from inside each copy.

### Steps the Aave stack understands

| step | what it does |
|---|---|
| `price WETH -30` | moves an asset's Aave oracle price, relative to the captured stack (WETH, USDC) |
| `stop bot`, `start bot` | stops a part of the stack (bot, indexer) and keeps it stopped, or lets it run again |
| `set bot TICK_MS=4000` | restarts a part with these variables; `BOT_USDC` sets the bot's capital |
| `mine 10` | mines empty blocks |
| `wait 3` | forkpoint waits, the copy keeps running |

## Bring your own stack

A stack is a directory under `stacks/` with three files:

- `start.sh` runs inside the machine and brings the stack up. forkpoint captures the machine when
  the script returns.
- `act.sh VERB ARGS…` is what a scenario can do to the stack, one step at a time.
- `report.mjs` prints one line of JSON: whatever you want to measure, plus `done` and `progress`.

Anything that runs in a Linux machine can be a stack. Nothing in `bin/forkpoint` knows about Aave.

## Built during the hackathon

All of it. The repository started on 23 December 2026, with a spike that measured a plain anvil
fork against clones from a point ([spike/measure.sh](spike/measure.sh)). That spike is also why
forkpoint copies a whole stack: plain anvil starts cold in 1.8 s, so a clone saves little there.
The time goes into seeding, syncing and warming a stack, and that is what a point keeps.

## Limits

- **Contention.** Copies share 8 cores. Alone, a copy settles a −30% crash in about 10 s; with 15
  copies at once it takes 25 to 45 s. The run as a whole is still 3× faster than one at a time.
- **A cold host.** The first copy after the host reboots took 15 s, not 1.4 s.
- **Prices are set, not traded.** `price` replaces the oracle's price source with a contract that
  returns a fixed value. This bypasses Aave's price caps, so for example a USDC depeg goes beyond
  what the cap adapter would allow on mainnet.
- **One machine per stack.** The whole stack runs in one machine. Capturing several machines at
  the same instant would let the chain, the database and the bot run on separate machines.

## License

MIT
