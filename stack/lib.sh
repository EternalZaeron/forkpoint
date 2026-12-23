# Shared helpers for the host side. Source it.
export PATH="$HOME/.local/bin:$PATH"
set -a; . "$HOME/.virtax-state/env"; set +a
now() { date +%s%3N; }
since() { echo $(( $(now) - $1 )); }
ip_of() { vx machine get "$1" --json | jq -r '.. | .address? // empty' | head -1; }
