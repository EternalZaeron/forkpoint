**Title:** A copy of a copy can be captured only 62 deep: the point it was started from holds every layer back

**Release:** 0.1.21 and 0.1.22, two workers (also one worker). #1935 is fixed for a machine's own points; this is the same limit reached through the point a machine was started from.

**What I run:** a chain of copies. Capture the running machine, wait for the point, start the next machine from it (`vx disk copy` of the point's disk, `vx machine create --point`), then remove the old machine and every point except the one the new machine was started from. So each machine has at most one point it came from and one of its own. The script is below; it needs only `vx`, `jq` and alpine.

**What I expect:** this goes on for ever, as a machine capturing itself in a loop does since 0.1.20.

**What happens:** the capture of the 63rd copy never goes through. Its point stays `Ready: no`, the worker logs

```
its memory on this worker has 64 layers, as many as a region may have, and cannot be frozen once more
```

and tries again every 5 s. `vx machine get` says the same under `Waiting for`. It happened at the same depth in all three runs, on worker-0 and on worker-1.

Two things follow from it:
- `vx machine move` to the other worker waits for that capture (since 0.1.20 a move waits for a point still to be taken): `its move to worker-0 waits until its capture as point … is taken here`. A drain of the worker would wait the same way.
- `vx machine hibernate` did not go through within 60 s either while it waited.

Removing the point the machine was started from lets the capture through at once: the point became ready within 20 s.

**Why, as far as I can see:** the fix for #1935 lets a machine's *own* points hold its layers back only up to 32. The point a machine was started from belongs to another machine, so it still holds back every layer it names, and it names all of them: one more for each generation of the chain. At 63 generations the new machine has 64 layers, none of them mergeable while that point is kept.

**What I need it for:** forking a running stack, then forking the copy that found something, and so on: branches of branches. Keeping the point a branch started from is the natural thing to do, and capture should not stop working because of it.

**Reproduction** (0.1.22, about 2 minutes):

```bash
#!/bin/bash
set -uo pipefail
DEPTH=${DEPTH:-70}; WAIT=${WAIT:-60}; IMAGE=${IMAGE:-docker.io/library/alpine:3.22}
net=$(vx network create --name chain-64 --range ${RANGE:-10.96.248.0/24} --json | jq -r .id)
d=$(vx disk from-image $IMAGE --name chain-0 --json | jq -r .id); vx disk wait $d >/dev/null
m=$(vx machine create --json $d --name chain-0 --cpus 1 --memory 512M --net eth0=$net --egress eth0=none \
      -- sh -c 'i=0; while :; do i=$((i+1)); echo $i > /dev/shm/n; sleep 0.1; done' | jq -r .id)
vx machine wait $m running >/dev/null
parent=""
for k in $(seq 1 $DEPTH); do
  p=$(vx machine capture $m --json | jq -r .id)
  if ! timeout $WAIT vx point wait $p >/dev/null 2>&1; then
    echo "copy $((k-1)): its capture $p is not ready after ${WAIT}s"
    vx machine get $m | grep -i 'waiting for'
    exit 1
  fi
  d=$(vx disk copy "$(vx point get $p --json | jq -r '.disks[0].disk')" --name chain-$k --json | jq -r .id)
  m2=$(vx machine create --json $d --point $p --name chain-$k --net eth0=$net --egress eth0=none | jq -r .id)
  vx machine wait $m2 running >/dev/null
  echo "copy $k of $p: running, counter at $(vx machine exec $m2 --no-terminal -- cat /dev/shm/n)"
  vx machine stop $m --force --wait >/dev/null; vx machine remove $m --disks all >/dev/null
  [ -n "$parent" ] && vx point remove $parent >/dev/null
  parent=$p; m=$m2
done
echo "all $DEPTH copies captured"
```

Output, last lines:

```
copy 62 of pnt_84b8c530761bd74d156a: running, counter at 133
copy 63 of pnt_8fac2c3e62446a566c16: running, counter at 135
copy 63: its capture pnt_eb3b4ce7005a71129f15 is not ready after 60s
 Waiting for: its capture as point pnt_eb3b4ce7005a71129f15 has not gone through yet, and is tried again: its memory on this worker has 64 layers, as many as a region may have, and cannot be frozen once more
```

Each copy carried on from its parent's counter, so the memory of every generation was right up to there.
