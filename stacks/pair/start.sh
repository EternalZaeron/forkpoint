#!/bin/bash
# start.sh ROLE: brings up one machine of the pair.
set -eu
cd /stack/app
case $1 in
  srv) setsid node srv.mjs > /tmp/srv.log 2>&1 < /dev/null &
       until (echo > /dev/tcp/127.0.0.1/9001) 2>/dev/null; do sleep 0.1; done ;;
  cli) setsid node cli.mjs > /tmp/cli.log 2>&1 < /dev/null &
       until [ -s /tmp/n ] && [ "$(cat /tmp/n)" -gt 20 ]; do sleep 0.1; done ;;
esac
