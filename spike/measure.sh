#!/usr/bin/env bash
# First numbers: a cold mainnet fork in anvil against a machine cloned from a point of a warm one.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
set -a; . .virtax-state/env; set +a
RPC=${RPC:-https://ethereum-rpc.publicnode.com}
mkdir -p results
debug() { # what the machines say when something stops
  vx machine list || true
  for m in ${m:-} ${c1:-}; do
    echo "== $m"; vx machine get "$m" || true; vx machine logs "$m" 2>&1 | tail -30 || true
  done
}
trap debug ERR
now() { date +%s%3N; }
log() { echo "$*" | tee -a results/numbers.txt; }

# A workload that touches real mainnet state: code and the first storage slots of 14 contracts.
ADDRS="0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2 0x6B175474E89094C44Da98b954EedeAC495271d0F 0xdAC17F958D2ee523a2206206994597C13D831ec7 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599 0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640 0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2 0x61fFE014bA17989E743c5F6cB21bF9697530B21e 0x514910771AF9Ca656af840dff83E8264EcF986CA 0x1f9840a85d5aF5bf1D1762F925BDADdC4201F984 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84 0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419"
WORK="for a in $ADDRS; do cast code \$a -r http://127.0.0.1:8545 | wc -c >/dev/null; for s in 0 1 2 3 4; do cast storage \$a \$s -r http://127.0.0.1:8545 >/dev/null; done; done"
work() { local t0; t0=$(now); vx machine exec "$1" -- sh -c "$WORK"; echo $(( $(now) - t0 )); }
ready() { # until anvil answers inside the machine
  local m=$1 t0; t0=$(now)
  until vx machine exec "$m" -- sh -c 'cast block-number -r http://127.0.0.1:8545' >/dev/null 2>&1; do sleep 0.05; done
  echo $(( $(now) - t0 ))
}

net=$(vx network create --name fork --json | jq -r .id)
t0=$(now); boot=$(vx disk from-image ghcr.io/foundry-rs/foundry:latest --name foundry --json | jq -r .id); vx disk wait "$boot"
log "disk from image: $(( $(now) - t0 )) ms"

t0=$(now)
m=$(vx machine create "$boot" --name warm --cpus 1 --memory 1G --net eth0="$net" --json \
  -- "anvil --host 0.0.0.0 --port 8545 --fork-url $RPC" | jq -r .id)
timeout 240 vx machine wait "$m" running || { vx machine get "$m"; vx machine logs "$m" | tail -40; vx machine exec "$m" -- ps aux | head; false; }
log "cold: anvil answers $(( $(now) - t0 )) ms after create (+$(ready "$m") ms of it waiting for anvil)"
log "cold: workload $(work "$m") ms"
log "warm, same machine: workload $(work "$m") ms"

t0=$(now); p=$(vx machine capture "$m" --name warm-fork --json | jq -r .id); vx point wait "$p"
log "capture point: $(( $(now) - t0 )) ms"
pboot=$(vx point get "$p" --json | jq -r '.disks[0].disk // .boot // empty')
echo "point disk: $pboot"; vx point get "$p"

clone() { # name, extra args...
  local name=$1; shift; local d c t0
  t0=$(now)
  d=$(vx disk copy "$pboot" --name "$name-boot" --json | jq -r .id)
  c=$(vx machine create "$d" --point "$p" --name "$name" --net eth0="$net" "$@" --json | jq -r .id)
  timeout 120 vx machine wait "$c" running >/dev/null
  local r; r=$(ready "$c")
  echo "$c $(( $(now) - t0 )) $r"
}
read -r c1 ms r <<<"$(clone clone-1)"
log "clone from point: answers $ms ms after copy+create (anvil wait $r ms)"
log "clone: workload $(work "$c1") ms"
read -r c2 ms r <<<"$(clone offline --egress eth0=none)"
log "clone with no way out: answers $ms ms; workload $(work "$c2") ms"

t0=$(now)
for i in $(seq 1 10); do clone "par-$i" > "results/par-$i" & done; wait
log "10 clones in parallel: all answering after $(( $(now) - t0 )) ms"
vx machine list | tee -a results/numbers.txt
