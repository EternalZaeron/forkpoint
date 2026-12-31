# forkpoint

**Fork a whole running stack, not just a chain: every machine of it, at one instant, with the
connections between them still open.**

**Video (2:52):** https://youtu.be/JYbjn4jJ1rA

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

And when a scenario goes wrong, forkpoint can find the moment it became too late to fix: it keeps a
checkpoint of the running copy after every step and starts copies of the copy from them
([bisect](#when-is-it-too-late-bisect)).

In short:
- **26 to 39 ms** to pause every machine of a stack, so the copy is one instant of all of them.
- **Copies run side by side.** Each one has its own network and keeps its machines' addresses,
  so 30 copies of a four-machine stack, 120 machines, played a crash at once in 74 s.
- **Two workers, one storage pool.** The machines of one copy can sit on different hosts, and a
  machine can move between them while its scenario runs.
- **Bisect** finds the last step after which a failing scenario could still have been saved.

Every number below was measured with the final code, on virtax 0.1.28, on a cluster of two
workers: two GCP `n2-standard-8` (8 vCPU, 32 GB each, with nested virtualization), a small control
node, and one NVMe-oF storage pool that both workers reach ([deploy/cluster](deploy/cluster)). *One worker* means every copy ran on
worker-0. *Two workers* means the machines of the copies were spread over both
(`ON="worker-0 worker-1"`), so the traffic inside a four-machine copy crosses between hosts.

| | Aave v3 stack, one machine | Aave v3 stack, four machines | job queue, four machines |
|---|---|---|---|
| What is in it | anvil mainnet fork, 300 positions, Postgres, indexer, liquidation bot | the same, one machine for each part | Postgres queue, two workers, the service they pay |
| Bring it up, once | 149 s | 143 s | 14 s |
| Pause every machine, then capture them all | 28 ms, 6.7 s | 39 ms, 12.5 s | 36 ms, 6.5 s |
| A copy ready, alone | **1.5 to 1.7 s** | **1.6 to 1.9 s** | 1.0 to 3.5 s, 4 at a time |

| | one worker | two workers |
|---|---|---|
| 15 crash scenarios, one copy at a time | 165 s | |
| 15 crash scenarios, all copies at once | **51 s** | **29 s** |
| 30 crash depths, all copies at once | 111 s | **55 s** |
| 10 failure scenarios, four machines each, all at once | 39 s | 27 s |
| 10 copies of four machines, one crash | 40 s | 20 s |
| 30 copies of four machines, one crash: 120 machines | | 74 s |
| 17 job-queue scenarios, 4 copies at a time / all 17 at once | 165 s / 89 s | |

For comparison, bringing the stack up again for every scenario costs 149 s plus the scenario
itself. For 30 scenarios that is about 80 minutes (computed: 30 × (149 s + ~10 s)).

The first copy of a stack after the storage host starts comes from a cold pool and can take
10 to 17 s (see Limits). Every run here followed a `prepare`, so none met it.

The answers do not depend on where the copies ran. All 30 crash depths gave the same
liquidations, deficit and bot profit, to the dollar, on one worker and on two. So did 14 of the
15 crash scenarios; the other one is decided by timing (below). The 50 copies of one crash below
all agree, and so do the failure scenarios.

## What it finds

A scenario is one line of a file ([scenarios/](scenarios)):

```
eth-30-bot-thin          set bot BOT_USDC=250000; price WETH -30
eth-staged-15-30-45      price WETH -15; wait 3; price WETH -30; wait 3; price WETH -45
eth-30-db-frozen-10s     pause db; price WETH -30; wait 10; resume db
bot-cut-db-{5,10,20}s    cut bot db; price WETH -30; wait {5,10,20}; heal bot db
w1-paused-{1..10}s       pause w1; wait {1..10}; resume w1
move-srv                 mark a; wait 1; move srv; mark moved; wait 3; mark end
```

### A crash, played 15 ways

All 15 scenarios ran at once on the one-machine stack, on one worker, in 51 s
([raw results](docs/results/w1-scenarios-15.json)):

| scenario | liquidations | repaid | bot profit | still liquidatable | new Aave deficit | blocks mined |
|---|---|---|---|---|---|---|
| eth-10 | 30 | $207k | $8k | 0 | $0 | 66 |
| eth-30 | 159 | $1.72M | $69k | 0 | **$114k** | 169 |
| eth-60 | 300 | $2.03M | $81k | 0 | **$1.16M** | 323 |
| eth-30-bot-down | 0 | $0 | $0 | 159 | $0, but $63k underwater | 1 |
| eth-30-bot-thin | 23 | $249k | $10k | 136 | $43k | **388** |
| eth-30-indexer-down | 0 | $0 | $0 | **159** | $0, but $63k underwater | 1 |
| eth-staged-15-30-45 | 250 | $2.34M | −$12k | 0 | $403k | 399 |
| usdc-up-15 | 48 | $484k | $95k | 0 | $0 | 101 |

What these runs show:

- **Liquidating everyone is not enough.** At −30% the bot clears every unhealthy position, and
  Aave still books $114k of deficit. Aave 3.3 and later write off what the collateral cannot cover.
- **A bot that runs out of money keeps spending.** With $250k of capital the bot runs dry after
  23 liquidations. It then keeps sending liquidations that revert, and they are mined as blocks:
  388 blocks, against 169 for the same crash with enough capital. Alone on the worker, it mined
  1,292 against 160 ([raw results](docs/results/w1-scenarios-1.json)).
- **A stopped indexer hides the risk.** With the indexer down, the stack's own database says
  nothing is liquidatable. The chain says 159 positions are. This is why the report reads the
  chain, not the stack's database.
- **In a crash that comes in steps, a fast bot loses and the protocol wins.** The bot buys
  collateral at −15% that is worth less at −45%. The same scenario gave three answers, one for
  each speed the bot had:

  | where the copy ran | liquidations | bot profit | new deficit |
  |---|---|---|---|
  | alone on worker-0 | 250 | −$135k | $292k |
  | with 14 other copies, on two workers | 250 | −$68k | $346k |
  | with 14 other copies, on one worker | 250 | −$12k | $403k |

  The faster the bot, the earlier it liquidates before each drop, the more it loses, and the less
  the protocol loses. How fast the bot is decides who pays. This is the one scenario of the 15
  whose answer moved with where it ran.

The same crash at 30 depths, −2% to −60%, all at once, took 111 s on one worker and 55 s on two,
with the same liquidations and the same amounts, to the dollar, in every one of the 30 ([raw results](docs/results/w1-grid-30.json),
[two workers](docs/results/w2-grid-30.json)):

| ETH drop | 6% | 10% | 18% | 20% | 30% | 40% | 50% | 52% | 60% |
|---|---|---|---|---|---|---|---|---|---|
| liquidations | 6 | 30 | 80 | 98 | 159 | 220 | 286 | 300 | 300 |
| new deficit | $0 | $0 | $1.6k | $7.9k | $114k | $343k | $694k | $779k | $1.16M |
| bot profit | $1.3k | $8.2k | $35k | $43k | $69k | $85k | $92.8k | **$93.2k** | $81k |

The deficit starts at −18%. The bot's profit peaks at −52%, where every position is liquidated,
and falls after that.

### The machines fail, the network splits

The four-machine stack ran 10 failure scenarios at once, in 39 s on one worker and 27 s on two
([raw results](docs/results/w1-mesh-failures.json), [two workers](docs/results/w2-mesh-failures.json)).
forkpoint does these steps itself, to whole machines. The liquidations were the same on one
worker and on two:

| scenario | liquidations | still liquidatable | first liquidation after the last step, one worker / two |
|---|---|---|---|
| eth-30 | 159 | 0 | 2.7 s / 5.8 s |
| eth-30-db-frozen-10s: `pause db` through the crash | 159 | 0 | 4.8 s / 3.0 s |
| eth-30-chain-frozen-10s | 159 | 0 | 6.1 s / 3.3 s |
| eth-30-indexer-frozen-10s | 159 | 0 | 4.4 s / 3.2 s |
| eth-30-bot-cut-from-db: `cut`, 10 s, `heal` | 159 | 0 | 6.7 s / 3.4 s |
| eth-30-bot-cut-from-chain | 159 | 0 | 6.2 s / 3.1 s |
| eth-30-indexer-cut-chain | 159 | 0 | 6.8 s / 5.1 s |
| eth-30-db-dies: `kill db` | 0 | 159, $62k underwater | never |
| eth-30-bot-machine-dies | 0 | 159, $62k underwater | never |
| eth-30-split-for-good: `cut` with no `heal` | 0 | 159, $62k underwater | never |

The stack rides through a frozen machine or a short split. It cannot get past a dead database.
forkpoint reads the report about once a second, so these times are good to about a second.

### How long a healed network keeps the bot down

Cut the bot off from its database during the crash, heal the network, and measure how long the
bot takes to liquidate again. Each scenario ran three times
([run 1](docs/results/w1-partition-1.json), [2](docs/results/w1-partition-2.json),
[3](docs/results/w1-partition-3.json)):

| cut for | bot back after the heal, pg defaults | with a 2 s query timeout |
|---|---|---|
| 5 s | 2.8 s, 3.2 s, 2.6 s | 2.4 s, 2.5 s, 2.4 s |
| 10 s | 4.6 s, 2.7 s, 4.4 s | 2.9 s, 3.1 s, 3.7 s |
| 20 s | 6.9 s, 7.4 s, 7.0 s | 2.5 s, 2.3 s, 2.4 s |
| 30 s | **25.6 s, 24.5 s, 24.3 s** | 2.3 s, 2.5 s, 2.5 s |
| 45 s | 8.5 s, 8.5 s, 8.5 s | 2.4 s, 2.3 s, 2.3 s |
| 60 s | **47.9 s, 46.3 s, 48.1 s** | 2.7 s, 2.7 s, 2.3 s |

With pg's defaults the recovery time is a sawtooth, not a curve. A query sent during the split
sits in TCP's retransmit queue, and TCP retries with an exponential backoff. The retries land
about 6, 13, 25, 51 and 102 s after the query was sent. After the network heals, nothing happens
until the next retry. A 60 s split waited for the retry at 102 s: 46 to 48 s of extra downtime,
in all three runs. In these runs a 45 s split cost less than a 30 s one, all three times: 8.5 s
against 24 to 26 s. A longer split is not always a longer outage. Where the sawtooth falls
depends on when the stuck query was sent. Here each length fell on the same tooth in all three
runs. On virtax 0.1.26 the same runs fell elsewhere on the same teeth: there a 30 s split cost
5 to 7 s, and a 45 s one 24 s twice and 10 s once. On 0.1.21 a 30 s split cost 23 s twice, and
a 45 s one 8 s twice.

The fix is a query timeout ([common.mjs](stacks/aave/common.mjs)). pg then throws the stuck
connection away and opens a new one, and the bot was back within 2.3 to 3.7 s in all 18 runs.
Both columns come from one run against one capture: the no-timeout scenarios start with
`set bot PG_TIMEOUT_MS=0`, which brings back pg's default.

### A job queue pays twice

The second stack has nothing to do with chains ([stacks/jobs](stacks/jobs)):
- `db` is Postgres with 1,500 jobs;
- `w1` and `w2` are workers that lease 10 jobs for 5 s, pay each one through `sink` and mark it done;
- `sink` counts how many times each job was paid.

It is captured with the queue half drained and both workers in the middle of a batch. Each
scenario counts the jobs paid twice after the copy woke
([raw results](docs/results/w1-jobs-4.json), 4 copies at a time):

| scenario | jobs paid twice |
|---|---|
| nothing happens | 0 |
| `pause w1` for 1, 2, 3 or 4 s | 0, 0, 0, 0 |
| `pause w1` for 5, 6, 7, 8, 9 or 10 s | **2, 2, 4, 7, 2, 8** |
| `cut w1 db` for 8 s | 10 |
| `cut w1 sink` for 8 s | 7 |
| `pause db` for 8 s | 3 |
| `kill w1` | 0 |
| `pause w1` for 8 s, with idempotency keys | **0**, and 9 repeats refused |
| `cut w1 db` for 8 s, with idempotency keys | **0**, and 10 repeats refused |

The double payments start exactly at the lease. A worker that stops for longer comes back and pays
the jobs in its batch, which the other worker has paid since. A worker that dies pays nothing
twice; the dangerous worker is one that is only slow. Pausing the database alone also pays jobs
twice: when it wakes, its clock has jumped over every lease. Idempotency keys, which the scenarios
switch on in the running copy with the `idempotent` step, stop all of it.

Copying the stack showed one more thing. A copy pays up to 9 jobs twice as it wakes, before any
scenario starts. A copy wakes minutes after the capture, and virtax sets every machine's clock to
the present. So, for the queue, every lease taken before the capture has run out at once, and the
workers take each other's batches. A live migration or a long stop-the-world pause does the same
to a real queue.

Under load the picture blurs. With all 17 copies at once (68 machines on one worker), copies paid
up to 14 jobs twice as they woke, and the pauses past the lease paid 6 to 10 jobs twice in a
different order: a 6 s pause paid 10, a 10 s pause 6, an 8 s pause 7. How many jobs a worker
holds when it stops, and how far its lease has run, depend on when it stops, and under that load
it stops at other moments. Idempotency keys still stopped every one ([raw results](docs/results/w1-jobs-17.json)).

## When is it too late? (bisect)

A scenario that goes wrong raises the next question: up to when would the fix have helped?
`forkpoint bisect` answers it. The bot dies, and ETH slides 5% every 4 s down to 30%. When does
restarting the bot stop being enough to keep every position whole?

```bash
bin/forkpoint bisect aave \
  "stop bot; price WETH -5; wait 4; price WETH -10; wait 4; price WETH -15; wait 4; price WETH -20; wait 4; price WETH -25; wait 4; price WETH -30" \
  --fix "start bot" --fail "(.new_deficit_usd + .after.underwater_usd) > 0" -j 4
```

```
round 1: checkpoints 3 5 8 10, between 1 (right) and 12 (wrong)
round 2: checkpoints 6 7, between 5 (right) and 8 (wrong)
checkpoint  after step      verdict  ready    liquidations  repaid $  bot profit $  left  underwater $  new deficit $  blocks  misses
1           stop bot        right    1836 ms  306           1620033   -110874       0     0             0              759     0
3           wait 4          right    2097 ms  306           1620033   -110874       0     0             0              755     0
5           wait 4          right    2133 ms  249           1635492   -116946       0     0             0              617     0
6           price WETH -15  right    1781 ms  249           1635492   -116946       0     0             0              549     0
7           wait 4          wrong    2416 ms  206           1664209   -91653        0     0             7929           453     0
8           price WETH -20  wrong    2331 ms  206           1664209   -91653        0     0             7929           404     0
10          price WETH -25  wrong    2338 ms  170           1691997   -32856        0     0             45160          383     0
12          price WETH -30  wrong    1896 ms  159           1722203   68549         0     0             113944         166     0

in time after step 6 ('price WETH -15'), too late after step 7 ('wait 4')
8 probes in 2 round(s), 141281 ms
```

A bot back within 4 s of ETH reaching -15% still liquidates every position before it goes
underwater. Four seconds later it leaves $7.9k of bad debt, and at the end of the slide $114k. The
whole search took 141 s, on two workers ([raw results](docs/results/bisect-aave.json)).

How it works:
- One copy runs the steps and keeps a checkpoint of itself after each one: every machine held
  and paused, as at the first capture, then captured, then resumed with its traffic let through
  again. A checkpoint paused the copy for 62 to 98 ms and took 0.9 to 1.5 s in all. It is written
  in the form of a prepared stack, so a copy starts from it as from any other.
- A probe is a copy of a checkpoint (a copy of a copy) that does the fix, then the steps after it,
  and is judged by `--fail` (jq on the result) against where the steps began. Probes were ready in
  1.8 to 2.4 s.
- The first step is what goes wrong, so probing starts after it: the fix right after the first step
  must come out right, and after the last wrong. Each round then probes up to `-j` checkpoints at
  once, evenly spread between the last right and the first wrong one, until they are next to each
  other. A probe that comes out right after one that came out wrong is reported: the answer is not
  one-way then. `--every S` splits each wait into waits of S seconds, to look inside a long one.
- Without copies, each probe would bring the stack up again (149 s) and replay the steps before it.

The self-test runs a bisect whose answer is known from the steps (below), and checks that every
probe keeps the connection that was open when the stack was first captured.

## Same answer every time

Ten copies of the four-machine stack played the same −30% crash at once, on one worker and then
on two ([one worker](docs/results/w1-repeat.json), [two](docs/results/w2-repeat.json)). Then 30
copies, 120 machines, played it at once on two workers, in 74 s
([raw results](docs/results/w2-crowd-30.json)). All 50 copies ended with the same 159
liquidations, $71,673 bot profit, $115,166 of new deficit and $1,800,699 repaid, to the dollar.
Only the number of blocks differed, from 160 to 317: how many liquidations that revert the bot
sent depends on timing.

Getting there took three fixes, each found by a run like this one:
- The first time this ran, 2 copies out of 20 said 153 and 154 liquidations, with the same final
  debt as the others. The report had read the events up to one block and the balances at a later
  one, while the bot kept mining. Now the report reads everything at one block. The job queue's
  report had the same kind of race between its two reads, and it is fixed the same way.
- The first run of 30 copies said 0 liquidations in 13 of them. Under that load one report could
  take longer than `QUIET` to come back, and forkpoint took the silence for a settled copy after
  one look. Now a copy counts as settled only when two reports, `QUIET` apart, agree.
- The four machines of a copy pause and wake as one stack; see below for what that took on two
  hosts.

## Two workers

A copy whose machines are on two hosts does not wake all at once. Each machine wakes when its
own worker brings it back. A machine that woke before its translation was in answered its peer's
packets with a reset, and on the first runs on two workers 2 of the 7 self-tests lost their
connection. Now forkpoint drops all traffic on each machine's network card just before the
capture (`forkpoint-net hold`), and the guest service lifts that only once the translation is in.
The peer's packets wait in its own kernel and are sent again. With that change, every self-test
passed with `srv` and `cli` on different workers.

A running copy can also move between workers in the middle of a scenario: the step `move srv`
calls `vx machine move`. In the self-test, `srv` sends `cli` a line every 50 ms. Moved one at a
time, both at once, and there and back, the connection never broke, and the longest gap between
two lines during a move was 93 to 147 ms ([raw results](docs/results/self-test-moves.json)). Up to 0.1.19,
virtax sometimes called a move off while other moves of the same machines were finishing, and
said it could be tried again; 0.1.20 fixed that. forkpoint still tries a move that is called off,
or that meets a machine still arriving from its last move, up to three times.

## forkpoint tests itself

[test/run.sh](test/run.sh) checks forkpoint with forkpoint. Its stack ([stacks/pair](stacks/pair))
is two machines: `srv` sends `cli` a line every 50 ms over one TCP connection. Every test is a
scenario ([test/pair.txt](test/pair.txt)), and the final run on two workers passed all 44 checks
([output](docs/results/self-test.txt)):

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
  ok    kill-srv           lines come while srv runs
  ok    kill-srv           nothing comes once srv is killed
  ok    bad-step           an unknown step fails the scenario, and its copy goes
  ok    bad-machine        a step on a machine the stack has not fails it
  ok    act-fails          a step act.sh refuses fails it
  ok    cut-one            cut with one machine fails it
  ok    fallback           a copy the guest service did not answer for is translated from outside, and keeps its connection
  ok    move-srv … move-back  lines keep coming on the old connection after the move; srv has had one connection
  ok    move-srv … move-back  each machine is on the worker it was moved to
  ok    bisect             finds the step after which the fix is too late (step 5, mark s3)
  ok    bisect             each probe, a copy of a copy, keeps the connection made before the first capture
  ok    bisect             lines keep coming in each probe after its fix
  ok    bisect             no checkpoint is left: their points are removed
  ok    cleanup            no copy left: 0 machines, 0 disks, 0 networks
all passed
```

A test that cannot fail proves nothing. `test/run.sh --control` prepares the pair without the
guest service and runs its copies with the addresses virtax gives them. There, 23 checks fail as
they should on two workers (15 on one, where the move checks do not run): no lines arrive on the old connection, before or after a move, and `srv` cannot be
reached. The checks that still pass do not depend on the translation: no way out, the errors,
placement, cleanup, and the three "nothing comes" checks, which pass trivially when nothing
comes at all.

## On a free GitHub runner

[live.yml](.github/workflows/live.yml) runs all of it on real virtax on one of GitHub's own
runners, after every change to the code: a new one-server cluster of virtax (0.1.28 unless
another version is asked for), the guest service built and installed, the control (15 checks fail, as they must on one worker, where the
move checks do not run), the self-test (all pass), the Aave stack prepared from mainnet, and the
15 crash scenarios, each in its own copy with no way out. On a runner of this private repository
(2 processors, 7.7 GiB), on virtax 0.1.28, it took 17 minutes; a copy was ready in 2.1 to 15.1 s, one at a time on
the runner's own disk, and the copies had 0 mainnet misses. The worker of 0.1.27 and later keeps 20 GiB of its
disk free and holds machines' writes while it has less; the runner has some 45 GiB free, so its pool file is made
19 GiB rather than the example's 64 GiB. With 64 GiB, the first run on 0.1.28 made two copies and then found no room
for a third. The run's summary page shows every table, and its results are kept as an
artifact.

## What the runs found in the setup

- **A network left behind by every copy.** A copy's network was removed last, in an exit handler
  that stopped at the first failed command before it. Nothing showed it until, a few hundred
  copies later, virtax had no free range left. The handler now carries on past failures and
  retries the removal, and the self-test fails if any copy leaves a machine, disk or network.
- **Slow starts from storage.** Started from a point, a copy took 6.4 s. The NVMe-oF target read
  its backing file with direct I/O, which the host's disk held to about 170 MB/s. With the target
  set to buffered I/O ([fp-nvmet](deploy/cluster/fp-nvmet)), a copy starts in 0.8 to 1.2 s.
- **An answer that came late.** Under load, twice in the 677 machines of an earlier full run,
  forkpoint did not hear back from the guest service in time, although the service had done its
  work. It
  translated those machines from outside, which is harmless and recorded in the result. It now
  waits longer for the answer and asks once more.
- **A retry that met its own half-written file.** Giving a copy the stack's files failed once on
  a retry, because `tar` found the file it had begun to write. The files are now unpacked aside
  and copied over. With both fixes, the 677 machines of the runs above had 0 errors and 0
  translations from outside.
- **The storage target changed under a running cluster.** Changing the target's I/O mode while the
  workers had it open left one worker unable to read some of its data: a database in a new copy
  hung on a read. forkpoint's `prepare` timed out with the reason and removed what it had made.
  Restarting storage on the workers and capturing again fixed it. Change the target only with the
  cluster stopped.
- **A copy of a copy kept its connection and carried nothing.** The first probes of `bisect` had
  their connection open, with no reconnect, and not one line came through it. netfilter
  translates a connection when it first tracks it and keeps that translation while it tracks it.
  A first copy tracks nothing from before the capture. A copy of a copy came with the first copy's
  memory, so every connection was still translated to the first copy's addresses, and TCP waited
  longer before each new try (51 s after 8 tries). The guest service now forgets every tracked
  connection when it translates (ctnetlink, as `conntrack -F` does, which the machines do not
  have), and each connection is tracked again under the new translation from its next packet. The
  self-test checks that lines keep coming in every probe.
- **Three virtax releases in one week.** The cluster went from 0.1.18 to 0.1.21 in place, one
  `virtax-install up` per release, and the numbers were measured again on 0.1.21. One copy
  alone starts as fast as before (0.8 to 1 s from create to running); with many copies at once the
  runs took 5 to 15% longer than on 0.1.18. 0.1.20 fixed points whose disks could be older than
  their memory when the machine wrote between the capture being asked and the machine being held
  (virtax #1987). forkpoint pauses every machine and waits until each one is paused before it asks
  for any capture, so nothing writes in that window.
- **Five more releases, measured again.** The cluster went from 0.1.21 to 0.1.26 in place, one
  `virtax-install up` per release, the last two (0.1.25, 0.1.26) in 3 minutes. 0.1.25 made a
  worker promise only its own memory to machines, where it had promised twice that; the cluster
  file now sets `overcommit = 2.0`, as before, and so does the runner's. The numbers were
  measured again on 0.1.26: the same runs took 8 to 43% less time than on 0.1.21 (the partition
  runs, which wait out `QUIET`, aside), with the same liquidations everywhere. Then the cluster
  went to 0.1.28, and every number here was measured again on it. The runs in the second table at
  the top, and the bisect, took between 7% less and 9% more time than on 0.1.26, most within 5%.
  The Aave stacks fork mainnet at a newer block there, so their dollar figures and counts are new.
- **An answer read before it was written.** In the first full run on 0.1.26, one bisect probe of
  eight ended with "stopped (status 1)" and an empty log. The guest service wrote
  `/run/forkpoint-net` in place, so a read could find it empty; forkpoint took the successful read
  for the answer, and the second try that followed was the last command of an `&&` list, which
  under `set -e` ended the copy before anything was logged. The service now writes the file aside
  and renames it, forkpoint waits for an answer that reads as JSON, and a failed second try falls
  through to translating from outside. With the fix, the 677 machines of the full run had 0
  errors and 0 translations from outside, and so did every bisect probe.
- **A fresh disk refused now and then.** On virtax 0.1.28, with 17 copies of the four-machine job
  queue made at once, virtax now and then refused a fresh copy of the `db` machine's disk as one
  that does not line up with the point: 2 of 17 copies in some runs. On 0.1.26 it never did, in
  677 machines. forkpoint now makes the copy again, up to three times, and in five runs of all 17
  at once every copy started (`take_machines` in [bin/forkpoint](bin/forkpoint)).
- **A copy of a copy stopped at 62.** Forking the copy that found something, then forking its copy,
  is the natural way to narrow a failure down. On virtax 0.1.21 and 0.1.22 such a chain stopped at
  generation 63: the point a copy was started from keeps every layer of every generation before
  it, a machine's memory may have 64, and the 63rd copy's capture never goes through. The worker
  retries it every 5 s, and the machine's move to another worker and its hibernation wait for it
  for ever. The fix for virtax #1935 caps the layers a machine's *own* points hold back, not the
  point it came from; removing that point lets the capture through within seconds. Reproduced 4
  times on both workers with [docs/virtax/chain-64.sh](docs/virtax/chain-64.sh) (plain alpine,
  about 2 minutes) and reported as [virtax #2398](https://github.com/boxd-sh/virtax/issues/2398).
  The virtax team confirmed the cause and fixed it in 0.1.23: past 32 layers the worker now
  merges the layers that only points hold, whoever's points they are, and the chain went into
  their nightly tests. On 0.1.24 and 0.1.26 the same script runs 70 generations, each copy carrying
  on from its parent's memory.

## How it works

```
 prepare (once)                                        run (each scenario)
 ┌─ network 10.96.K.0/24 ──────────────────────┐       ┌─ network 10.96.J.0/24, no way out ─┐
 │ chain .10   anvil ── proxy ── mainnet RPC   │       │ chain .10  db .11  indexer .12 ... │
 │ db .11      Postgres                        │ copy  │ each machine, inside:              │
 │ indexer .12 ── reads chain, writes db       │ ───►  │   still 10.96.K.x, still talking   │
 │ bot .13     ── reads db, liquidates on chain│       │   over the connections it had      │
 └── pause all (39 ms) ── capture all (12.5 s) ┘       └─ steps (act.sh, pause/kill/cut) ───┘
                                                          → report.mjs until it settles
```

### One instant for the whole stack

`prepare` brings each machine up with `start.sh ROLE`. Then it pauses all of them in parallel and
waits until each one is paused, which takes 36 to 39 ms for four machines. Only then does it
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
the new one. No application knows it was copied, and forkpoint does nothing per machine. For a
copy alone, the translation is in 102 to 184 ms after virtax tells the service the machine started
from a point; with 30 copies starting at once, within 1.3 s. The service writes what it did to
`/run/forkpoint-net`, and forkpoint waits for that before the first step. A machine with no answer
in 30 s is logged as it is (addresses, routes, nftables, processes, virtax's view and logs) and
translated from outside; the result names it (`translated_from_outside`). The one thing the service is told is how big the stack's network is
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
   an error, and counts it. All 214 runs above that went through the proxy had 0 misses.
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
forever. Two reports `QUIET` apart have to agree, so one slow report is not taken for a settled
copy. `QUIET` has to be longer than the stack can be stuck and still recover. For the partition
runs it is 70 s, because a bot waiting on TCP can make no progress for most of a minute.

### The cluster has limits, and forkpoint respects them

- **Room for machines.** A copy takes all of its machines or none: under a lock, forkpoint creates
  all of them at once, and when the scheduler answers `exhausted`, it removes what it made,
  waits a few seconds and tries again, for up to `ROOM` seconds. Two copies never each hold half
  of what they need and wait for each other.
- **Room on disk.** Every capture keeps frozen disks in the storage pool (here a 200 GiB file
  behind the NVMe-oF target). During development the pool filled up, and new copies waited for room
  that never came. Now `prepare` removes the points of the stack's earlier prepare. A copy that
  is not ready within `LIMIT` seconds fails with the reason virtax gives. `forkpoint clean --all`
  removes every machine, point and disk that no captured stack needs.
- **Time.** A copy whose report never answers fails after `LIMIT` seconds, counted from when the
  copy runs, with the report's last error, instead of waiting forever.
- **Failure.** A step that fails, such as an unknown verb, a machine the stack has not, or an
  `act.sh` that refuses, fails the scenario with the reason. Whatever happens, the copy's
  machines, disks and network are removed, unless it succeeded and `--keep` was given.

## Run it

You need a Linux host with KVM and kernel 6.17 or later. The numbers above come from the two GCP
`n2-standard-8` workers described at the top, with nested virtualization, running Ubuntu 26.04 and
virtax 0.1.28. One server is enough to start; [deploy/cluster](deploy/cluster) has what the second
worker needs: the NVMe-oF target and the cluster file.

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
bin/forkpoint bisect aave "stop bot; price WETH -10; wait 4; price WETH -20" --fix "start bot" \
  --fail "(.new_deficit_usd + .after.underwater_usd) > 0"   # when is it too late to fix
ON="worker-0 worker-1" bin/forkpoint run aave-mesh scenarios/aave-mesh-crowd.txt  # 30 copies over two workers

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
| `move srv`, `move srv worker-1` | forkpoint | moves a running machine to another worker |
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

- **Contention.** Copies share a worker's 8 cores. Alone, a copy settles a −30% crash in about
  5 s. With 15 copies at once it takes 24 s on one worker and 10 s on two, and timing-sensitive
  results change, as the staged crash and the job queue show. The run as a whole is still 3.2×
  faster than one copy at a time on one worker, and 5.6× on two.
- **The clock moves on.** A copy wakes with its clocks set to the present, as if every machine
  had been stopped since the capture. Leases, timeouts and anything else measured by the wall
  clock see that jump.
- **Two workers, one pool.** The NVMe-oF target runs on worker-0's host: that host is a single
  point of failure for every disk. Change the target only with the cluster stopped (see above).
- **A cold pool.** The first copy of a stack after the storage host starts takes 10 to 17 s, not
  2 s: the target's page cache is empty. On a cluster just started, run one copy before you
  measure.
- **Moves.** A move was measured with two machines and one connection. A move that virtax calls
  off is tried three times, then fails the scenario.
- **Prices are set, not traded.** `price` replaces the oracle's price source with a contract that
  returns a fixed value. That bypasses Aave's price caps, so a USDC depeg can go further than the
  cap adapter would allow on mainnet.
- **IPv4, one network per stack.** forkpoint-net translates one IPv4 range. Each copy takes one
  10.96.K.0/24 range, so a cluster runs at most 250 copies at a time.
- **The guests need nftables and iproute2.** The template installs them. A stack built on another
  image needs `nft` and `ip` inside each machine.

## License

MIT
