#!/usr/bin/env bash
# start.sh ROLE: brings up one machine of the job stack: db, sink, w1, w2, in that order.
set -euo pipefail
cd /stack/app
role=${1:?role}; : "${JOBS:=1500}"
mkdir -p /stack/run
# A part runs under a loop that starts it again if it exits. NAME.off holds it stopped and
# NAME.env adds variables to it: that is how a scenario steers it (act.sh).
keep() {
  local name=$1; shift
  setsid nohup bash -c "while :; do
    if [ -e /stack/run/$name.off ]; then sleep 0.2; continue; fi
    ( set -a; [ -f /stack/run/$name.env ] && . /stack/run/$name.env; set +a; exec $* )
    echo \"[\$(date -Is)] $name exited \$?\"; sleep 0.2
  done" >> "/var/log/$name.log" 2>&1 < /dev/null &
}
deps() { npm install --silent --no-audit --no-fund >/dev/null; }
case $role in
  db)
    conf=/etc/postgresql/15/main
    echo "listen_addresses = '*'" >> $conf/postgresql.conf
    echo "host all all 0.0.0.0/0 trust" >> $conf/pg_hba.conf
    sed -i 's/^\(local\s\+all\s\+\(all\|postgres\)\s\+\)peer/\1trust/' $conf/pg_hba.conf
    pg_ctlcluster 15 main start
    psql -U postgres -q <<SQL
create table jobs (id int primary key, owner text, lease_until timestamptz, attempts int not null default 0, done boolean not null default false);
insert into jobs (id) select generate_series(1, $JOBS);
SQL
    ;;
  sink)
    deps   # report.mjs runs here
    keep sink node sink.mjs
    until curl -sf http://127.0.0.1:8080/stats >/dev/null; do sleep 0.1; done ;;
  w1|w2)
    deps
    echo "ME=$role" > /stack/run/$role.env
    keep "$role" node worker.mjs
    # back once it is in the middle of its batches
    until [ "$(curl -s http://sink:8080/stats | sed -n 's/.*"paid":\([0-9]*\).*/\1/p')" -ge 100 ]; do sleep 0.05; done ;;
  *) echo "unknown role $role" >&2; exit 2 ;;
esac
