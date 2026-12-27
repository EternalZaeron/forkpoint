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
export PATH="$HOME/.local/bin:$PATH"
[ -f "$HOME/.virtax-state/env" ] && { set -a; . "$HOME/.virtax-state/env"; set +a; }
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
check kill-srv     "lines come while srv runs"                     "$(between a b) >= 20"
check kill-srv     "nothing comes once srv is killed"              "$(between killed end) <= 1"
jq -r '"\(.scenarios | length) copies at once in \(.wall_ms) ms"' "$sum"

# Scenarios that must fail: forkpoint says so, and removes their copies all the same.
out=$(bin/forkpoint run pair test/pair-errors.txt 2>&1)
esum="$(sed -n 's/^results: //p' <<<"$out")/summary.json"
must_fail() {   # must_fail SCENARIO WHAT TEXT-IN-ERROR
  if jq -e --arg s "$1" --arg t "$3" '.scenarios[] | select(.name == $s) | .error // "" | contains($t)' "$esum" >/dev/null 2>&1 &&
     ! vx machine list --json | jq -e --arg p "fp-$1-" '.machines[] | select(.name | startswith($p))' >/dev/null; then
    printf '  ok    %-18s %s\n' "$1" "$2"
  else printf '  FAIL  %-18s %s\n' "$1" "$2"; fails=$((fails + 1)); fi
}
must_fail bad-step    "an unknown step fails the scenario, and its copy goes"    "step failed: frobnicate"
must_fail bad-machine "a step on a machine the stack has not fails it"          "step failed: pause nosuch"
must_fail act-fails   "a step act.sh refuses fails it"                          "step failed: mark"
must_fail cut-one     "cut with one machine fails it"                           "step failed: cut srv"

# The guest service's fallback: when it says nothing in time (here at once, TRANSLATE_WAIT=0),
# forkpoint translates the machine from outside, and the connection still holds.
if [ "${1:-}" != --control ]; then
  printf 'fallback  mark a; wait 2; mark end\n' > "$STATE/fallback.txt"
  out=$(TRANSLATE_WAIT=0 bin/forkpoint run pair "$STATE/fallback.txt" 2>&1)
  fsum="$(sed -n 's/^results: //p' <<<"$out")/summary.json"
  if jq -e '.scenarios[0] | (.translated_from_outside | sort) == ["cli", "srv"] and
            (.after.marks.end.lines - .after.marks.a.lines) >= 30 and (.after.closed | not)' "$fsum" >/dev/null 2>&1; then
    printf '  ok    %-18s %s\n' fallback "a copy the guest service did not answer for is translated from outside, and keeps its connection"
  else printf '  FAIL  %-18s %s\n' fallback "a copy the guest service did not answer for is translated from outside, and keeps its connection"; fails=$((fails + 1)); fi
fi

# With two workers or more: machines moved to another worker while they run.
if [ "$(vx node list --json | jq '[.. | objects | select(.kind? == "worker")] | length')" -ge 2 ]; then
  out=$(bin/forkpoint run pair test/pair-cluster.txt 2>&1) || { echo "$out"; exit 1; }
  sum="$(sed -n 's/^results: //p' <<<"$out")/summary.json"
  moved() { echo "(.on_at_end.$1 != .on.$1)"; }
  for s in move-srv move-cli move-both move-back; do
    check $s "lines keep coming on the old connection after the move"  "$(between moved end) >= 40 and (.closed | not) and .error == null"
    check $s "srv has had one connection, this copy's own"            ".srv_by_old_address.ever == 1"
  done
  check2() {   # like check, on the whole scenario rather than .after
    if [ "$(jq -r --arg s "$1" ".scenarios[] | select(.name == \$s) | $3" "$sum")" = true ]; then printf '  ok    %-18s %s\n' "$1" "$2"
    else printf '  FAIL  %-18s %s\n' "$1" "$2"; fails=$((fails + 1)); fi
  }
  check2 move-srv  "srv is on the other worker"               "$(moved srv) and ($(moved cli) | not)"
  check2 move-cli  "cli is on the other worker"               "$(moved cli) and ($(moved srv) | not)"
  check2 move-both "both are on the other worker"             "$(moved srv) and $(moved cli)"
  check2 move-back "srv moved twice is back where it was"     "($(moved srv) | not)"
  # How long the connection stood still for the move: the longest wait for a line in the move.
  for s in move-srv move-cli move-both move-back; do
    jq -r --arg s "$s" '.scenarios[] | select(.name == $s) | .after as $x | ($x.gaps // []) as $gs
      | ([$gs[] | select((.[0] - .[1]) >= ($x.marks.a.at // 0) and (.[0] - .[1]) <= ($x.marks.moved.at // 0)) | .[1]] | max // 0) as $g
      | "        \($s): the connection stood still for at most \($g) ms"' "$sum"
  done
fi
# bisect: copies of checkpoints of a copy. The marks make the answer known beforehand: the fix
# (mark fix) comes too late once s3 has been marked, which is step 5. Every probe is a copy of a
# copy, started from a checkpoint taken while the connection ran: it must keep that connection,
# made before the stack was first captured.
if [ "${1:-}" != --control ]; then
  out=$(bin/forkpoint bisect pair "mark s1; wait 1; mark s2; wait 1; mark s3; wait 1; mark s4; wait 1; mark end" \
          --fix "mark fix; wait 1; mark fixed" --fail '(.after.marks.fix == null) or (.after.marks.fix.at > .after.marks.s3.at)' -j 3 2>&1)
  bdir=$(sed -n 's/.*results: //p' <<<"$out")
  bcheck() {   # bcheck WHAT JQ on bisect.json and probes.json
    if jq -e -n --slurpfile b "$bdir/bisect.json" --slurpfile p "$bdir/probes.json" "$2" >/dev/null 2>&1; then printf '  ok    %-18s %s\n' bisect "$1"
    else printf '  FAIL  %-18s %s\n' bisect "$1"; fails=$((fails + 1)); fi
  }
  bcheck "finds the step after which the fix is too late (step 5, mark s3)"  '$b[0].too_late_after == 5 and $b[0].last_in_time == 4'
  bcheck "each probe, a copy of a copy, keeps the connection made before the first capture" \
    '$p[0] | length >= 3 and all(.[]; .error == null and (.after.closed | not) and .after.srv_by_old_address.ever == 1)'
  bcheck "lines keep coming in each probe after its fix"                    '$p[0] | all(.[]; (.after.marks.fixed.lines - .after.marks.fix.lines) >= 15)'
  bcheck "no checkpoint is left: their points are removed"                  "$(vx point list --json | jq '[.points[] | select(.name | startswith("fp-"))] | length') == 0"
  grep -E '^(round|in time|too late)' <<<"$out" | sed 's/^/        /'
fi
# Every copy above is gone, whether it passed or failed: no machine, disk or network of one is left.
left=$(vx machine list --json | jq '[.machines[] | select(.name | startswith("fp-"))] | length')
left_d=$(vx disk list --json | jq '[.disks[] | select(.name | startswith("fp-"))] | length')
left_n=$(vx network list --json | jq '[.networks[] | select(.name | startswith("fp-"))] | length')
if [ "$left" = 0 ] && [ "$left_d" = 0 ] && [ "$left_n" = 0 ]; then
  printf '  ok    %-18s %s\n' "cleanup" "no copy left: 0 machines, 0 disks, 0 networks"
else
  printf '  FAIL  %-18s %s\n' "cleanup" "left behind: $left machines, $left_d disks, $left_n networks"; fails=$((fails + 1))
fi
[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed: $dir"; exit 1; }
