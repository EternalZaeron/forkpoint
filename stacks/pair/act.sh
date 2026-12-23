#!/bin/bash
# act.sh mark NAME: notes how many lines cli has had at this moment.
set -eu
case $1 in
  mark) echo "$2 $(cat /tmp/n) $(date +%s%3N)" >> /tmp/marks ;;
  *) echo "unknown step $1" >&2; exit 2 ;;
esac
