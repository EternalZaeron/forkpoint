#!/usr/bin/env bash
# What a scenario can do to this stack. forkpoint runs it inside a copy, one step at a time:
#   price ASSET PCT      move an asset's oracle price, relative to where it was when the stack was
#                        captured: price WETH -30, price USDC +5
#   stop NAME            stop a part of the stack (bot, indexer) and keep it stopped
#   start NAME           let it run again
#   set NAME K=V...      restart a part with these variables: set bot TICK_MS=3000, set bot BOT_USDC=200000
#   mine N               mine N empty blocks
set -euo pipefail
R=http://127.0.0.1:8545
ORACLE=0x54586bE62E3c3580375aE3723C145253060Ca0C2
declare -A ASSET=([WETH]=0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2 [USDC]=0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48)
MOCK=0x60005460005260206000f3   # returns storage slot 0 to any call, such as latestAnswer()
kill_part() { pkill -f "^node $1.mjs" || true; }

verb=${1:?verb}; shift
case $verb in
  price)
    sym=${1:?asset}; pct=${2:?percent}; a=${ASSET[$sym]:?unknown asset $sym}
    src=$(cast call $ORACLE 'getSourceOfAsset(address)(address)' "$a" -r $R)
    base=/stack/run/price.$sym
    [ -f "$base" ] || cast call $ORACLE 'getAssetPrice(address)(uint256)' "$a" -r $R | awk '{print $1}' > "$base"
    new=$(( $(cat "$base") * (100 + pct) / 100 ))
    # The price goes in before the code, so no call ever sees the mock without its price.
    cast rpc anvil_setStorageAt "$src" 0x0 "$(cast to-uint256 $new)" -r $R >/dev/null
    cast rpc anvil_setCode "$src" $MOCK -r $R >/dev/null
    cast rpc anvil_mine 0x1 -r $R >/dev/null
    echo "$sym $(cat "$base") -> $new" ;;
  stop)  touch /stack/run/${1:?part}.off; kill_part "$1" ;;
  start) rm -f /stack/run/${1:?part}.off ;;
  set)   part=${1:?part}; shift; printf '%s\n' "$@" >> /stack/run/$part.env; kill_part "$part" ;;
  mine)  cast rpc anvil_mine "$(printf '0x%x' "${1:-1}")" -r $R >/dev/null ;;
  *) echo "unknown step: $verb" >&2; exit 2 ;;
esac
