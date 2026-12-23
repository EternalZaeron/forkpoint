#!/usr/bin/env bash
# What a scenario can do to this stack, inside a copy:
#   stop NAME          stop a part (w1, w2, sink) and keep it stopped
#   start NAME         let it run again
#   set NAME K=V...    restart a part with these variables: set w1 LEASE_S=20
#   idempotent NAME    from now on the worker on this machine sends an idempotency key
set -euo pipefail
kill_part() { case $1 in w*) pkill -f '^node worker.mjs' || true ;; *) pkill -f "^node $1.mjs" || true ;; esac; }
verb=${1:?verb}; shift
case $verb in
  stop)  touch /stack/run/${1:?part}.off; kill_part "$1" ;;
  start) rm -f /stack/run/${1:?part}.off ;;
  set)   part=${1:?part}; shift; printf '%s\n' "$@" >> /stack/run/$part.env; kill_part "$part" ;;
  idempotent) touch /stack/run/idempotent ;;
  *) echo "unknown step: $verb" >&2; exit 2 ;;
esac
