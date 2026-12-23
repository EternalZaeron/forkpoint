#!/usr/bin/env bash
# start.sh ROLE: brings up one machine of the four-machine Aave stack. forkpoint runs it on each
# machine in turn: chain, db, indexer, bot. Each returns when its part is ready.
set -euo pipefail
cd /stack/app
role=${1:?role}; : "${N:=300}"
t() { date +%s%3N; }; T0=$(t)
mkdir -p /stack/run
# Each long-running part runs under a loop that starts it again if it ever exits. A scenario
# steers a part through /stack/run: NAME.off holds it stopped, NAME.env adds variables to it.
keep() {
  local name=$1; shift
  setsid nohup bash -c "while :; do
    if [ -e /stack/run/$name.off ]; then sleep 0.2; continue; fi
    ( set -a; [ -f /stack/run/$name.env ] && . /stack/run/$name.env; set +a; exec $* )
    echo \"[\$(date -Is)] $name exited \$?\"; sleep 0.2
  done" >> "/var/log/$name.log" 2>&1 < /dev/null &
}
deps() { npm ci --silent --no-audit --no-fund >/dev/null 2>&1 || npm install --silent --no-audit --no-fund >/dev/null; }
step() { echo "$role: $1 $(( $(t) - T0 )) ms"; }

case $role in
  chain)
    : "${RPC:?mainnet RPC}"
    printf 'UPSTREAM=%s\nPROXY_HOST=0.0.0.0\n' "$RPC" > /stack/run/proxy.env
    keep proxy node proxy.mjs
    until curl -s http://127.0.0.1:8546 >/dev/null; do sleep 0.1; done
    setsid nohup anvil --host 0.0.0.0 --port 8545 --fork-url http://127.0.0.1:8546 --auto-impersonate --no-rate-limit \
      --retries 1 --fork-retry-backoff 100 --timeout 5000 > /var/log/anvil.log 2>&1 < /dev/null &
    until cast block-number >/dev/null 2>&1; do sleep 0.1; done
    step "anvil (fork at block $(cast block-number))"
    deps; step npm
    RPC_LOCAL=http://127.0.0.1:8545 N=$N CHUNK=4 node seed.mjs | tail -2; step seed
    RPC_LOCAL=http://127.0.0.1:8545 N=$N node warm.mjs; step rehearsal ;;
  db)
    conf=/etc/postgresql/15/main
    echo "listen_addresses = '*'" >> $conf/postgresql.conf
    echo "host all all 0.0.0.0/0 trust" >> $conf/pg_hba.conf
    sed -i 's/^\(local\s\+all\s\+\(all\|postgres\)\s\+\)peer/\1trust/' $conf/pg_hba.conf
    pg_ctlcluster 15 main start; step postgres ;;
  indexer)
    deps; step npm
    keep indexer node indexer.mjs
    until [ "$(psql -h db -U postgres -tAc 'select count(*) from positions where debt > 0' 2>/dev/null || echo 0)" -ge "$N" ]; do sleep 0.2; done
    step "caught up" ;;
  bot)
    deps; step npm
    keep bot node bot.mjs
    until grep -q 'bot ready' /var/log/bot.log 2>/dev/null; do sleep 0.1; done
    step ready ;;
  *) echo "unknown role $role" >&2; exit 2 ;;
esac
