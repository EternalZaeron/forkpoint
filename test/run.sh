#!/bin/bash
# forkpoint's own tests. They run on stacks/pair, two machines with one TCP connection between
# them, through forkpoint itself: every test is a scenario of test/pair.txt, all of them at once,
# each in its own copy of the pair. Then this checks what each copy measured.
#   test/run.sh            prepare the pair if it has not been, run, check
#   test/run.sh --prepare  prepare it again first
#   test/run.sh --control  the control: a pair whose copies do not keep their addresses. The
#                          connection checks must fail there, or they could not tell.
set -uo pipefail
cd "$(dirname "$0")/.."
STATE=${FORKPOINT_STATE:-$HOME/.forkpoint}
if [ "${1:-}" = --control ]; then
  export FORKPOINT_SERVICE=0 FORKPOINT_NO_REMAP=1
  bin/forkpoint prepare pair >/dev/null 2>&1 || { echo "prepare failed"; exit 1; }
elif [ "${1:-}" = --prepare ] || [ ! -s "$STATE/pair.json" ] || ! jq -e .guest_service "$STATE/pair.json" >/dev/null; then
  bin/forkpoint prepare pair >/dev/null 2>&1 || { echo "prepare failed"; exit 1; }
fi
out=$(bin/forkpoint run pair test/pair.txt 2>&1) || { echo "$out"; exit 1; }
dir=$(sed -n 's/^results: //p' <<<"$out")
sum="$dir/summary.json"
fails=0
check() {   # check SCENARIO WHAT JQ-EXPRESSION-ON-.after
  local got; got=$(jq -r --arg s "$1" ".scenarios[] | select(.name == \$s) | .after | $3" "$sum" 2>/dev/null)
  if [ "$got" = true ]; then printf '  ok    %-18s %s\n' "$1" "$2"
  else printf '  FAIL  %-18s %s\n' "$1" "$2"; fails=$((fails + 1)); fi
}
between() { echo "(.marks[\"$2\"].lines - .marks[\"$1\"].lines)"; }
for s in keeps-connection twin-1 twin-2 twin-3; do
  check $s "lines keep coming on the connection made before the capture" "$(between a end) >= 30 and (.closed | not) and .error == null"
  check $s "srv has had one connection, this copy's own"                 ".srv_by_old_address.ever == 1"
  check $s "srv answers new connections at its old address and its name" ".srv_by_old_address != null and .srv_by_name != null"
  check $s "the copy cannot reach the internet"                          ".internet == false"
done
check cut-and-heal "nothing comes while it is cut"                 "$(between cut b) <= 1"
check cut-and-heal "what was sent during the cut comes after heal" "$(between b end) >= 40 and (.closed | not)"
check pause-srv    "nothing comes while srv is paused"             "$(between paused b) <= 1"
check pause-srv    "it carries on once srv is resumed"             "$(between b end) >= 20"
check kill-srv     "nothing comes once srv is killed"              "$(between killed end) <= 1"
jq -r '"\(.scenarios | length) copies at once in \(.wall_ms) ms"' "$sum"
[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed: $dir"; exit 1; }
