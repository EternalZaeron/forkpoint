#!/usr/bin/env bash
# Host side: from the tools point, bring up the whole Aave stack once, then capture it as a point.
set -euo pipefail
. ~/stack/lib.sh
RPC=${RPC:-https://ethereum-rpc.publicnode.com}; N=${N:-300}
net=$(cat ~/stack/net.id); tools=$(cat ~/stack/tools.point)
tboot=$(vx point get "$tools" --json | jq -r '.. | .disk? // empty' | grep ^dsk_ | head -1)

T=$(now)
d=$(vx disk copy "$tboot" --name stack-boot --json | jq -r .id)
m=$(vx machine create "$d" --point "$tools" --name stack --net eth0="$net" --json | jq -r .id)
vx machine wait "$m" running >/dev/null
echo "machine from tools point: $(since $T) ms"
B64=$(tar -C ~/stack -czf - --exclude node_modules app | base64 -w0)
vx machine exec "$m" -- bash -c "mkdir -p /stack && echo $B64 | base64 -d | tar -xz -C /stack"
vx machine exec "$m" -- env RPC="$RPC" N="$N" bash /stack/app/start.sh
echo "prepared in $(since $T) ms"

T=$(now)
p=$(vx machine capture "$m" --name aave-stack --json | jq -r .id); vx point wait "$p" >/dev/null
echo "captured the stack in $(since $T) ms: $p"
echo "$p" > ~/stack/stack.point; echo "$m" > ~/stack/stack.id
