#!/bin/bash
# A copy of a copy of a copy: capture the running machine, start the next one from that point,
# remove the old machine and every point but the one the new machine was started from.
# On virtax 0.1.21 the capture of the 63rd copy never goes through:
#   its memory on this worker has 64 layers, as many as a region may have, and cannot be frozen once more
# Needs vx, jq and VIRTAX_API / VIRTAX_API_KEY. Removes everything it made, unless KEEP=1.
set -uo pipefail
DEPTH=${DEPTH:-70}; WAIT=${WAIT:-60}; IMAGE=${IMAGE:-docker.io/library/alpine:3.22}
net=$(vx network create --name chain-64 --range ${RANGE:-10.96.248.0/24} --json | jq -r .id)
d=$(vx disk from-image $IMAGE --name chain-0 --json | jq -r .id); vx disk wait $d >/dev/null
m=$(vx machine create --json $d --name chain-0 --cpus 1 --memory 512M --net eth0=$net --egress eth0=none \
      -- sh -c 'i=0; while :; do i=$((i+1)); echo $i > /dev/shm/n; sleep 0.1; done' | jq -r .id)
vx machine wait $m running >/dev/null
parent=""
cleanup() { [ "${KEEP:-0}" = 1 ] && return; vx machine stop $m --force --wait >/dev/null 2>&1; vx machine remove $m --disks all >/dev/null 2>&1
  for p in $parent ${p:-}; do vx point remove $p >/dev/null 2>&1; done; vx network remove $net >/dev/null 2>&1; }
trap cleanup EXIT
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
  n=$(vx machine exec $m2 --no-terminal -- cat /dev/shm/n)
  echo "copy $k of $p: running, counter at $n"
  vx machine stop $m --force --wait >/dev/null; vx machine remove $m --disks all >/dev/null
  [ -n "$parent" ] && vx point remove $parent >/dev/null
  parent=$p; m=$m2; p=""
done
echo "all $DEPTH copies captured"
