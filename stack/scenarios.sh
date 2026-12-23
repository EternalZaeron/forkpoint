#!/usr/bin/env bash
# Host side: run market scenarios, each in its own copy of the captured Aave stack, all at once.
# A copy has no way out to the internet: whatever it needs is already in its memory.
set -euo pipefail
. ~/stack/lib.sh
net=$(cat ~/stack/net.id); sp=$(cat ~/stack/stack.point)
sboot=$(vx point get "$sp" --json | jq -r '.. | .disk? // empty' | grep ^dsk_ | head -1)
SRC=${SRC:-0x5424384B256154046E9667dDFaaa5e550145215e}  # what Aave's oracle reads for WETH
WETH=c02aaa39b223fe8d0a0e5c4f27ead9083c756cc2; ORACLE=0x54586bE62E3c3580375aE3723C145253060Ca0C2
SCENARIOS=${SCENARIOS:-"drop10:10 drop20:20 drop30:30 drop40:40 drop50:50 drop30-bot-down:30:nobot"}
mkdir -p ~/results; RUN=~/results/$(date +%H%M%S); mkdir -p "$RUN"

one() {
  set +e
  local name=$1 drop=$2 opt=${3:-} T d c ip ready
  T=$(now)
  d=$(vx disk copy "$sboot" --name "$name-boot" --json | jq -r .id)
  c=$(vx machine create "$d" --point "$sp" --name "$name" --net eth0="$net" --egress eth0=none --json | jq -r .id)
  vx machine wait "$c" running >/dev/null
  ip=$(ip_of "$c")
  rpc() { curl -s -m 10 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":$2}" "http://$ip:8545"; }
  until rpc eth_blockNumber '[]' | grep -q result; do sleep 0.05; done
  ready=$(since "$T")
  local misses0; misses0=$(vx machine exec "$c" -- curl -s http://127.0.0.1:8546 | jq -r .misses)
  [ "$opt" = nobot ] && vx machine exec "$c" -- pkill -f bot.mjs || true
  local hex price shocked
  hex=$(rpc eth_call "[{\"to\":\"$ORACLE\",\"data\":\"0xb3596f07000000000000000000000000$WETH\"},\"latest\"]" | jq -r .result)
  price=$((16#${hex#0x})); shocked=$(( price * (100 - drop) / 100 ))
  local T2; T2=$(now)
  rpc anvil_setStorageAt "[\"$SRC\",\"0x0\",\"0x$(printf '%064x' "$shocked")\"]" >/dev/null
  rpc anvil_setCode "[\"$SRC\",\"0x60005460005260206000f3\"]" >/dev/null
  rpc anvil_mine '["0x1"]' >/dev/null
  local shock_block; shock_block=$(( $(rpc eth_blockNumber '[]' | jq -r .result) ))
  # The indexer must have seen the crash before anything below means something.
  until [ "$(vx machine exec "$c" -- psql -h /var/run/postgresql -U postgres -tAc 'select block from cursor where id = 1')" -ge "$shock_block" ] 2>/dev/null; do sleep 0.1; done
  # Done when nothing liquidatable is left, or nothing has changed for 3 s.
  local last="" same=0 q
  while :; do
    q=$(vx machine exec "$c" -- psql -h /var/run/postgresql -U postgres -tAc \
      "select (select count(*) from positions where debt > 0 and hf < 1e18), (select count(*) from liquidations)")
    [ "${q%%|*}" = 0 ] && [ "$opt" != nobot ] && break
    if [ "$q" = "$last" ]; then same=$((same+1)); else same=0; last=$q; fi
    [ $same -ge 12 ] && break
    sleep 0.25
  done
  local settled; settled=$(since "$T2")
  vx machine exec "$c" -- psql -h /var/run/postgresql -U postgres -tA -F' ' -c "
    select count(*), coalesce(round(sum(debt_covered)/1e6),0) from liquidations;" > "$RUN/$name.liq"
  vx machine exec "$c" -- psql -h /var/run/postgresql -U postgres -tA -F' ' -c "
    select count(*) filter (where debt > 0 and hf < 1e18),
           coalesce(round(sum(greatest(debt - collateral, 0))/1e8),0)
    from positions;" > "$RUN/$name.pos"
  read -r nliq covered < "$RUN/$name.liq"; read -r left bad < "$RUN/$name.pos"
  local misses; misses=$(( $(vx machine exec "$c" -- curl -s http://127.0.0.1:8546 | jq -r .misses) - misses0 ))
  printf '%-18s ETH -%2s%%  copy ready %5s ms  settled %6s ms  liquidations %3s  repaid $%9s  still liquidatable %3s  bad debt $%9s  mainnet misses %s\n' \
    "$name" "$drop" "$ready" "$settled" "$nliq" "$covered" "$left" "$bad" "$misses" | tee "$RUN/$name.txt"
  vx machine exec "$c" -- bash -c 'tail -40 /var/log/bot.log' > "$RUN/$name.bot.log" 2>&1
  vx machine stop "$c" >/dev/null 2>&1 || true
}

T=$(now)
for s in $SCENARIOS; do IFS=: read -r n dr o <<<"$s"; one "$n" "$dr" "${o:-}" & done
wait
echo "all $(echo $SCENARIOS | wc -w) scenarios, each in its own copy of the stack: $(since $T) ms"
