#!/usr/bin/env bash
# Runs inside the template machine (node:22-bookworm, as root): the tools every stack needs.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends postgresql postgresql-client curl git jq ca-certificates procps nftables iproute2 >/dev/null
curl -fsSL https://foundry.paradigm.xyz | bash >/dev/null 2>&1
/root/.foundry/bin/foundryup >/dev/null 2>&1
ln -sf /root/.foundry/bin/* /usr/local/bin/
rm -rf /var/lib/apt/lists/*
anvil --version; psql --version; node --version; nft --version
