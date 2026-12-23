#!/usr/bin/env bash
# Runs inside the stack machine as root: the whole stack, in the order it depends on itself.
set -euo pipefail
cd /stack/app
: "${RPC:?mainnet RPC}"; : "${N:=300}"
t() { date +%s%3N; }
T0=$(t)

sed -i 's/^\(local\s\+all\s\+all\s\+\)peer/\1trust/; s/^\(local\s\+all\s\+postgres\s\+\)peer/\1trust/' /etc/postgresql/15/main/pg_hba.conf
pg_ctlcluster 15 main start
echo "postgres $(( $(t) - T0 )) ms"

# Each long-running part runs under a loop that starts it again if it ever exits. A scenario
# steers a part through /stack/run: NAME.off holds it stopped, NAME.env adds variables to it.
mkdir -p /stack/run
keep() {
  local name=$1; shift
  setsid nohup bash -c "while :; do
    if [ -e /stack/run/$name.off ]; then sleep 0.2; continue; fi
    ( set -a; [ -f /stack/run/$name.env ] && . /stack/run/$name.env; set +a; exec $* )
    echo \"[\$(date -Is)] $name exited \$?\"; sleep 0.2
  done" >> "/var/log/$name.log" 2>&1 < /dev/null &
}
echo "UPSTREAM=$RPC" > /stack/run/proxy.env
keep proxy node proxy.mjs
until curl -s http://127.0.0.1:8546 >/dev/null; do sleep 0.1; done
# anvil reaches mainnet only through the proxy, and gives up on a miss instead of retrying.
setsid nohup anvil --host 0.0.0.0 --port 8545 --fork-url http://127.0.0.1:8546 --auto-impersonate --no-rate-limit \
  --retries 1 --fork-retry-backoff 100 --timeout 5000 > /var/log/anvil.log 2>&1 < /dev/null &
until cast block-number -r http://127.0.0.1:8545 >/dev/null 2>&1; do sleep 0.1; done
FROM=$(cast block-number -r http://127.0.0.1:8545)
echo "anvil $(( $(t) - T0 )) ms (fork at block $FROM)"

npm ci --silent --no-audit --no-fund >/dev/null 2>&1 || npm install --silent --no-audit --no-fund >/dev/null
echo "npm $(( $(t) - T0 )) ms"

N=$N CHUNK=4 node seed.mjs | tail -4
echo "seed $(( $(t) - T0 )) ms"
N=$N node warm.mjs
echo "rehearsal $(( $(t) - T0 )) ms"

echo "FROM_BLOCK=$FROM" > /stack/run/indexer.env
keep indexer node indexer.mjs
until [ "$(psql -h /var/run/postgresql -U postgres -tAc 'select count(*) from positions where debt > 0' 2>/dev/null || echo 0)" -ge "$N" ]; do sleep 0.2; done
echo "indexer caught up $(( $(t) - T0 )) ms"
keep bot node bot.mjs
until grep -q 'bot ready' /var/log/bot.log 2>/dev/null; do sleep 0.1; done
echo "bot $(( $(t) - T0 )) ms"
echo "stack ready $(( $(t) - T0 )) ms"
