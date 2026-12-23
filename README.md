# forkpoint

**Fork a whole running stack, not just a chain: every machine of it, at one instant, with the
connections between them still open.**

A system is more than its code. A DeFi protocol runs with a mainnet fork, a database, an indexer
that fills it and a bot that acts on what the indexer says. A job queue runs with a database,
workers and the service they call. To test what such a system does when something breaks, you
have to bring all of it up and get it into the state you care about: seeded, synced, busy. Then
you have to do it all again for the next scenario, because each scenario changes the state.

forkpoint does the slow part once. It brings the stack up, pauses all of its machines within a
few milliseconds of each other, and captures each one as a [virtax](https://github.com/boxd-sh/virtax)
point (memory and disks). After that, every scenario runs in its own copy of the running stack:
- with its own network, so copies don't share state;
- with no way out to the internet;
- with the TCP connections between its machines intact, kept by a guest service that runs inside
  every machine.

On one 8-core host, measured with the final code:

| | Aave v3 stack, one machine | Aave v3 stack, four machines | job queue, four machines |
|---|---|---|---|
| What is in it | anvil mainnet fork, 300 positions, Postgres, indexer, liquidation bot | the same, one machine for each part | Postgres queue, two workers, the service they pay |
| Bring it up, once | 153 s | 145 s | 15 s |
| Pause every machine, then capture them all | 23 ms, 6.3 s | 30 ms, 12.7 s | 33 ms, 6.5 s |
| A copy ready, alone | **1.4 s** | **1.6 s** | |
| 15 scenarios, one copy at a time | 168 s | | |
| 15 scenarios, all copies at once | **58 s** | | |
| 30 scenarios, all copies at once | **124 s** | | |
| 10 failure scenarios, all copies at once | | **47 s** | |
| 17 scenarios, 4 copies at a time | | | **112 s** |

For comparison, bringing the stack up again for every scenario costs 153 s plus the scenario
itself. For 30 scenarios that is about 80 minutes (computed: 30 × (153 s + ~10 s)).

## What it finds

A scenario is one line of a file ([scenarios/](scenarios)):

```
eth-30-bot-thin          set bot BOT_USDC=250000; price WETH -30
eth-staged-15-30-45      price WETH -15; wait 3; price WETH -30; wait 3; price WETH -45
eth-30-db-frozen-10s     pause db; price WETH -30; wait 10; resume db
bot-cut-db-{5,10,20}s    cut bot db; price WETH -30; wait {5,10,20}; heal bot db
w1-paused-{1..10}s       pause w1; wait {1..10}; resume w1
```

### A crash, played 15 ways

All 15 scenarios ran at once on the one-machine stack, in 58 s
([raw results](docs/results/scenarios-15-at-a-time.json)):

| scenario | liquidations | repaid | bot profit | still liquidatable | new Aave deficit | blocks mined |
|---|---|---|---|---|---|---|
| eth-10 | 30 | $189k | $8k | 0 | $0 | 61 |
| eth-30 | 159 | $1.69M | $67k | 0 | **$108k** | 180 |
| eth-60 | 300 | $2.00M | $79k | 0 | **$1.13M** | 346 |
| eth-30-bot-down | 0 | $0 | $0 | 159 | $0, but $59k underwater | 1 |
| eth-30-bot-thin | 26 | $250k | $10k | 133 | $42k | **686** |
| eth-30-indexer-down | 0 | $0 | $0 | **159** | $0, but $59k underwater | 1 |
| eth-staged-15-30-45 | 250 | $2.25M | $20k | 0 | $424k | 393 |
| usdc-up-15 | 48 | $456k | $89k | 0 | $0 | 88 |

What these runs show:

- **Liquidating everyone is not enough.** At −30% the bot clears every unhealthy position, and
  Aave still books $108k of deficit. Aave 3.3 and later write off what the collateral cannot cover.
- **A bot that runs out of money keeps spending.** With $250k of capital the bot runs dry after
  26 liquidations. It then keeps sending liquidations that revert, and they are mined as blocks:
  686 blocks, against about 200 in the other scenarios. Alone on the host, it mined 1,176.
- **A stopped indexer hides the risk.** With the indexer down, the stack's own database says
  nothing is liquidatable. The chain says 159 positions are. This is why the report reads the
  chain, not the stack's database.
- **In a crash that comes in steps, a fast bot loses and the protocol wins.** The bot buys
  collateral at −15% that is worth less at −45%. Alone on the host, the bot lost $146k, and the
  new deficit was $272k ([raw results](docs/results/scenarios-1-at-a-time.json)). With 15 copies
  sharing the host, the slower bot liquidated less before each drop. It made $20k, and the deficit
  rose to $424k. The same scenario, two answers: how fast the bot is decides who pays.

The same crash at 30 depths, −2% to −60%, all at once, took 124 s
([raw results](docs/results/grid-30-at-a-time.json)):

| ETH drop | 6% | 10% | 18% | 20% | 30% | 40% | 50% | 52% | 60% |
|---|---|---|---|---|---|---|---|---|---|
| liquidations | 6 | 30 | 80 | 98 | 159 | 220 | 286 | 300 | 300 |
| new deficit | $0 | $0 | $1.6k | $7k | $108k | $333k | $677k | $759k | $1.13M |
| bot profit | $1.4k | $8k | $34k | $41k | $67k | $83k | $90k | **$91k** | $79k |

The deficit starts at −18%. The bot's profit peaks at −52%, where every position is liquidated,
and falls after that.

### The machines fail, the network splits

The four-machine stack ran 10 failure scenarios at once, in 47 s
([raw results](docs/results/mesh-failures-10-at-a-time.json)). forkpoint does these steps itself,
to whole machines:

| scenario | liquidations | still liquidatable | first liquidation after the last step |
|---|---|---|---|
| eth-30 | 159 | 0 | 5.7 s |
| eth-30-db-frozen-10s: `pause db` through the crash | 159 | 0 | 9.2 s |
| eth-30-chain-frozen-10s | 159 | 0 | 6.2 s |
| eth-30-indexer-frozen-10s | 159 | 0 | 7.3 s |
| eth-30-bot-cut-from-db: `cut`, 10 s, `heal` | 159 | 0 | 4.0 s |
| eth-30-indexer-cut-chain | 159 | 0 | 9.1 s |
| eth-30-db-dies: `kill db` | 0 | 159, $55k underwater | never |
| eth-30-bot-machine-dies | 0 | 159, $55k underwater | never |
| eth-30-split-for-good: `cut` with no `heal` | 0 | 159, $55k underwater | never |

The stack rides through a frozen machine or a short split. It cannot get past a dead database.

### How long a healed network keeps the bot down

Cut the bot off from its database during the crash, heal the network, and measure how long the
bot takes to liquidate again ([raw results](docs/results/mesh-partition-recovery.json)):

| cut for | bot back after the heal, pg defaults: three runs | with a 2 s query timeout |
|---|---|---|
| 5 s | 3.7 s, 2.7 s, 4.9 s | 4.4 s |
| 10 s | 5.3 s, 4.9 s, 7.4 s | 3.8 s |
| 20 s | 16.0 s, 7.7 s, 16.4 s | 3.0 s |
| 30 s | **24.1 s, 23.8 s, 23.8 s** | 2.6 s |
| 45 s | 8.1 s, 10.5 s, 8.1 s | 2.9 s |
| 60 s | **47.0 s, 48.3 s**, 9.1 s | 2.7 s |

With pg's defaults the recovery time is a sawtooth, not a curve. A query sent during the split
sits in TCP's retransmit queue, and TCP retries with an exponential backoff. The retries land
about 6, 13, 25, 51 and 102 s into the split. After the network heals, nothing happens until the
next retry. A 30 s split heals just after the retry at 25 s, so the bot waits for the one at 51 s:
24 s of extra downtime, in all three runs. A 45 s split waits only for the same retry, so it costs
less. Where the sawtooth falls depends on when the first query was sent, so a 60 s split cost 47 s
twice and 9 s once.

The fix is a query timeout ([common.mjs](stacks/aave/common.mjs)). pg then throws the stuck
connection away and opens a new one, and the bot is back within 3 to 4 s of any split. Both
columns come from one run against one capture: the no-timeout scenarios start with
`set bot PG_TIMEOUT_MS=0`, which brings back pg's default.

### A job queue pays twice

The second stack has nothing to do with chains ([stacks/jobs](stacks/jobs)):
- `db` is Postgres with 1,500 jobs;
- `w1` and `w2` are workers that lease 10 jobs for 5 s, pay each one through `sink` and mark it done;
- `sink` counts how many times each job was paid.

It is captured with the queue half drained and both workers in the middle of a batch. Each
scenario counts the jobs paid twice after the copy woke
([raw results](docs/results/jobs-4-at-a-time.json), 4 copies at a time):

| scenario | jobs paid twice |
|---|---|
| nothing happens | 0 |
| `pause w1` for 1, 2, 3 or 4 s | 0, 0, 0, 0 |
| `pause w1` for 5, 6, 7, 8, 9 or 10 s | **5, 6, 2, 7, 6, 2** |
| `cut w1 db` for 8 s | 2 |
| `cut w1 sink` for 8 s | 6 |
| `pause db` for 8 s | 6 |
| `kill w1` | 0 |
| `pause w1` for 8 s, with idempotency keys | **0**, and 10 repeats refused |
| `cut w1 db` for 8 s, with idempotency keys | **0**, and 1 repeat refused |

The double payments start exactly at the lease. A worker that stops for longer comes back and pays
the jobs in its batch, which the other worker has paid since. A worker that dies pays nothing
twice; the dangerous worker is one that is only slow. Pausing the database alone also pays jobs
twice: when it wakes, its clock has jumped over every lease. Idempotency keys, which the scenarios
switch on in the running copy with the `idempotent` step, stop all of it.

Copying the stack showed one more thing. Every copy pays 0 to 4 jobs twice in its first second,
before any scenario starts. A copy wakes minutes after the capture, and virtax sets every
machine's clock to the present. So, for the queue, every lease taken before the capture has run
out at once, and the workers take each other's batches. A live migration or a long stop-the-world
pause does the same to a real queue.

Under load the picture blurs. With all 17 copies at once (68 machines on 8 cores), workers stall
long enough on their own to overrun a 5 s lease, and pauses of 1 to 3 s also paid jobs twice
([raw results](docs/results/jobs-17-at-a-time.json)).

## Same answer every time

Ten copies of the four-machine stack played the same −30% crash at once
([raw results](docs/results/repeat-10-at-a-time.json)). Every copy ended with the same 159
liquidations, $1,574,098 repaid, $62,586 bot profit and $101,619 of new deficit, to the dollar.
Only the number of blocks differed, from 160 to 234: how many liquidations that revert the bot
sent depends on timing.

The first time this ran, 2 copies out of 20 said 153 and 154 liquidations, with the same final
debt as the others. Kept copies (`--keep`) showed 159 identical liquidations in every one. The
report had read the events up to one block and the balances at a later one, while the bot kept
mining. Now the report reads everything at one block. The job queue's report had the same kind
of race between its two reads, and it is fixed the same way.

## Two workers

The same runs on a cluster of two workers (two `n2-standard-8`, a small control node, one
NVMe-oF pool that both workers reach; [deploy/cluster](deploy/cluster)). `ON="worker-0 worker-1"`
places the machines of the copies on the workers in turn, so every copy of the four-machine
stack has two machines on each worker, and its traffic crosses between hosts.

| | one worker | two workers |
|---|---|---|
| 15 scenarios, all copies at once | 58 s | **34 s** ([raw](docs/results/cluster-scenarios-15.json)) |
| 30 scenarios, all copies at once | 124 s | **74 s** ([raw](docs/results/cluster-grid-30.json)) |
| 10 failure scenarios, four machines each, all at once | 47 s | 37 s ([raw](docs/results/cluster-mesh-failures-10.json)) |
| Pause the four machines on two hosts | 30 ms | 39 ms |

The answers did not change. All 15 single-machine scenarios gave the same number of
liquidations as on one worker; their dollars differ a little because the stack was forked again
at a later block. All 10 failure scenarios gave the same liquidations as on one worker. Ten copies
of the same −30% crash, five with the chain on one worker and five with it on the other, all
ended with 159 liquidations, $1,587,715 repaid and $102,857 of new deficit
([raw](docs/results/cluster-repeat-10.json)).

Two workers found a bug that one worker had hidden. Split over two hosts, the machines of one copy
wake at different moments. A machine that woke before its translation was in answered its
peer's packets with a reset, and 2 of the 7 self-tests lost their connection. Now forkpoint
drops all traffic on each machine's network card just before the capture, and the guest service
lifts that only once the translation is in. With that change, two runs in a row passed 21 of 21
checks with `srv` and `cli` on different workers ([raw](docs/results/cluster-self-test.json)).

## forkpoint tests itself

[test/run.sh](test/run.sh) checks forkpoint with forkpoint. Its stack ([stacks/pair](stacks/pair))
is two machines: `srv` sends `cli` a line every 50 ms over one TCP connection. Every test is a
scenario ([test/pair.txt](test/pair.txt)), and all 7 run at once in 18 s
([raw results](docs/results/self-test.json)):

```
  ok    keeps-connection   lines keep coming on the connection made before the capture
  ok    keeps-connection   srv has had one connection, this copy's own
  ok    keeps-connection   srv answers new connections at its old address and its name
  ok    keeps-connection   the copy cannot reach the internet
  ok    twin-1 … twin-3    the same four checks, in three more copies at the same time
  ok    cut-and-heal       nothing comes while it is cut
  ok    cut-and-heal       what was sent during the cut comes after heal
  ok    pause-srv          nothing comes while srv is paused
  ok    pause-srv          it carries on once srv is resumed
  ok    kill-srv           nothing comes once srv is killed
7 copies at once in 17784 ms
all passed
```

A test that cannot fail proves nothing. `test/run.sh --control` prepares the pair without the
guest service and runs its copies with the addresses virtax gives them. There, 14 checks fail as
they should: no lines arrive on the old connection, and srv cannot be reached.

## How it works

```
 prepare (once)                                        run (each scenario)
 ┌─ network 10.96.K.0/24 ──────────────────────┐       ┌─ network 10.96.J.0/24, no way out ─┐
 │ chain .10   anvil ── proxy ── mainnet RPC   │       │ chain .10  db .11  indexer .12 ... │
 │ db .11      Postgres                        │ copy  │ each machine, inside:              │
 │ indexer .12 ── reads chain, writes db       │ ───►  │   still 10.96.K.x, still talking   │
 │ bot .13     ── reads db, liquidates on chain│       │   over the connections it had      │
 └── pause all (30 ms) ── capture all (12.7 s) ┘       └─ steps (act.sh, pause/kill/cut) ───┘
                                                          → report.mjs until it settles
```

### One instant for the whole stack

`prepare` brings each machine up with `start.sh ROLE`. Then it pauses all of them in parallel and
waits until each one is paused, which takes about 30 ms for four machines. Only then does it
capture each one. No machine runs on past the others. A packet one machine sent in that window
is still in the sender's kernel, unacknowledged, and TCP sends it again in the copy.

`vx machine pause` returns before the machine has stopped. An earlier version measured that
return and claimed 16 ms; a capture that followed it at once was once refused, because the
machine was still on its way to paused.

### A copy keeps its addresses, inside virtax

Every copy needs a network of its own, or two copies would talk to each other. virtax will not let
two networks share a range, so every copy comes up with new addresses. That breaks every
connection open at the instant of capture. We first measured this with two machines and one long
TCP connection between them. In the copy, the socket stayed `ESTABLISHED` between the old
addresses, data stopped flowing and no error came. Linux would have retried for about 15 minutes
before giving up. In the stack, that is the indexer's and the bot's pools of connections to
Postgres, and the bot's keep-alive connection to the chain.

[forkpoint-net](guest/service) is a virtax *guest service*: a program the cluster runs inside
every machine that asks for it, and tells about the moments of a machine's life. It is 1.1 MB of
static Rust and speaks virtax's init protocol on a socket. It works like this:
- In the machine that is captured, it remembers the machine's address. That memory is part of
  the point.
- When virtax tells it the machine started from a point (`after-start-from-point`), it waits for
  the new address and puts the old one back, on `lo`.
- It installs a 1:1 translation of the whole range with nftables prefix NAT, both ways.

Inside the machine everything still lives on the old range. On the wire everything travels on
the new one. No application knows it was copied, and forkpoint does nothing per machine: the
translation is in place 80 to 100 ms after the copy starts, before forkpoint could have reached
the machine. The one thing the service is told is how big the stack's network is
(`--config forkpoint-net={"prefix":24}`). virtax gives each machine a /32, so the machine cannot
see that itself. [publish.sh](guest/service/publish.sh) builds it, pushes it to the cluster's
registry and adds it to `cluster.toml`. On a cluster without the service, forkpoint does the same
from outside with [a shell script](guest/forkpoint-net), machine by machine; that script also
does `cut` and `heal`.

### A copy has no way out

Each copy is created with `--egress eth0=none`, so everything it needs has to be in memory
already. For the Aave stack, four things make that true:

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

### The report reads the chain, at one block

[report.mjs](stacks/aave/report.mjs) prints one line of JSON. It asks only the chain: the
borrowers are deterministic, and the liquidations are `LiquidationCall` events. That keeps it
working when a scenario freezes the database or cuts the network. All 300 positions come back in
one `eth_call` through Multicall3, read at the same block as the events. An earlier version made
300 calls per poll and took enough CPU from the bot it was watching to slow it down.

The report also decides when the copy has settled. It carries a `done` flag and a `progress`
value. forkpoint stops waiting when `done` is true, or when `progress` has not changed for
`QUIET` seconds. New blocks do not count as progress: the bot with thin capital mines reverts
forever. `QUIET` has to be longer than the stack can be stuck and still recover. For the
partition runs it is 70 s, because a bot waiting on TCP can make no progress for most of a minute.

### The cluster has limits, and forkpoint respects them

- **Room for machines.** When the scheduler answers `exhausted`, forkpoint queues that copy and
  starts it when another one ends.
- **Room on disk.** Every capture keeps frozen disks in the storage pool, a 64 GiB file on a
  single-server install. During development the pool filled up, and new copies waited for room
  that never came. Now `prepare` removes the points of the stack's earlier prepare. A copy that
  is not ready within `LIMIT` seconds fails with the reason virtax gives. `forkpoint clean --all`
  removes every machine, point and disk that no captured stack needs.
- **Time.** A copy whose report never answers fails after `LIMIT` seconds, with the report's last
  error, instead of waiting forever.

## Run it

You need a Linux host with KVM and kernel 6.17 or later. The numbers above come from a GCP
`n2-standard-8` (8 vCPU, 32 GB) with nested virtualization, running Ubuntu 26.04 and virtax 0.1.18.

```bash
bash spike/install-virtax.sh      # virtax on this one server
guest/service/publish.sh          # the forkpoint-net guest service, in the cluster (optional)
bin/forkpoint template            # the disk every machine starts from: node 22, Postgres, foundry, nftables

bin/forkpoint prepare aave      RPC=https://ethereum-rpc.publicnode.com N=300   # one machine
bin/forkpoint prepare aave-mesh RPC=https://ethereum-rpc.publicnode.com N=300   # four machines
bin/forkpoint prepare jobs                                                      # the job queue

bin/forkpoint run aave scenarios/aave.txt                    # every scenario at once
bin/forkpoint run aave scenarios/aave.txt -j 1               # one at a time
bin/forkpoint run aave scenarios/aave-grid.txt               # 30 crash depths
bin/forkpoint run aave-mesh scenarios/aave-mesh-failures.txt # machines and network fail
QUIET=70 bin/forkpoint run aave-mesh scenarios/aave-mesh-partition.txt
bin/forkpoint run aave-mesh scenarios/aave-repeat.txt        # the same crash ten times
bin/forkpoint run jobs scenarios/jobs.txt -j 4

test/run.sh [--control]       # forkpoint's own tests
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
| `price WETH -30` | Aave act.sh | moves an asset's Aave oracle price, relative to the capture |
| `stop bot`, `start bot` | act.sh | stops one process of the stack and keeps it stopped |
| `set bot TICK_MS=4000` | act.sh | restarts a process with these variables (`BOT_USDC`, `PG_TIMEOUT_MS`) |
| `mine 10` | Aave act.sh | mines empty blocks |
| `idempotent w1` | jobs act.sh | the worker on w1 sends an idempotency key from now on |

`{a..b..c}` and `{x,y,z}` in a line make one scenario for each value.

## Bring your own stack

A stack is a directory under `stacks/`:

- `stack.conf` lists the machines (`MACHINES="db:1:1G sink:1:1G w1:1:1G w2:1:1G"`,
  name:cpus:memory, in the order they come up). It also says where the report runs, how to tell
  a copy is ready, the variables every machine gets, which machine each step goes to
  (`ROUTE_price=chain`), the columns of the results table, and `QUIET` and `LIMIT`.
- `start.sh ROLE` brings up one machine. forkpoint captures the stack when the last one returns.
- `act.sh VERB ARGS…` is what a scenario can do to the stack.
- `report.mjs` prints one line of JSON: whatever you want to measure, plus `done` and `progress`.

[aave](stacks/aave) and [aave-mesh](stacks/aave-mesh) are the same stack on one machine and on
four, and share their code. [jobs](stacks/jobs) is a job queue, and [pair](stacks/pair) is the
stack of forkpoint's own tests. Nothing in `bin/forkpoint` or `guest/` knows about any of them.

## Built during the hackathon

All of it. The repository started on 23 December 2026, with a spike that measured a plain anvil
fork against clones from a point ([spike/measure.sh](spike/measure.sh)). That spike is why
forkpoint copies a whole stack rather than a chain. Plain anvil starts cold in 1.8 s, so a clone
saves little. The time goes into seeding, syncing and warming a stack, and a point keeps all of it.

## Limits

- **Contention.** Copies share the host's 8 cores. Alone, a copy settles a −30% crash in about
  6 s. With 15 copies at once it takes 10 to 31 s, and timing-sensitive results change, as the
  staged crash and the job queue show. The run as a whole is still almost 3× faster than one copy
  at a time.
- **The clock moves on.** A copy wakes with its clocks set to the present, as if every machine
  had been stopped since the capture. Leases, timeouts and anything else measured by the wall
  clock see that jump.
- **Two workers, one pool.** The cluster runs were made with two workers and one NVMe-oF target
  on one of their hosts: that host is a single point of failure for every disk. Moving a running
  copy between workers (`vx machine move`) was not tried.
- **A cold host.** The first copy after the host reboots took 15 s, not 1.5 s.
- **Prices are set, not traded.** `price` replaces the oracle's price source with a contract that
  returns a fixed value. That bypasses Aave's price caps, so a USDC depeg can go further than the
  cap adapter would allow on mainnet.
- **IPv4, one network per stack.** forkpoint-net translates one IPv4 range. Each copy takes one
  10.96.K.0/24 range, so a cluster runs at most 250 copies at a time.
- **The guests need nftables and iproute2.** The template installs them. A stack built on another
  image needs `nft` and `ip` inside each machine.

## License

MIT
