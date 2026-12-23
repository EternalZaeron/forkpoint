#!/bin/bash
# Builds forkpoint-net as one static program, pushes it as a one-layer image to the cluster's
# registry and makes it the cluster's guest service of that name. Run it on the host that runs
# `virtax-install`, beside its cluster.toml.
#   REGISTRY   where the workers fetch it from (127.0.0.1:5000: a registry on the one host)
#   CLUSTER    the cluster file (~/cluster.toml)
set -euo pipefail
cd "$(dirname "$0")"
registry=${REGISTRY:-127.0.0.1:5000}
cluster=${CLUSTER:-$HOME/cluster.toml}
tag=$(date +%Y%m%d%H%M%S)
cargo build --release --target x86_64-unknown-linux-musl
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"; cp target/x86_64-unknown-linux-musl/release/forkpoint-net "$work/bin/"
tar -C "$work" --owner=0 --group=0 -cf "$work/layer.tar" bin
crane append --insecure -f "$work/layer.tar" -t "$registry/forkpoint/net:$tag" 2>/dev/null
crane mutate --insecure "$registry/forkpoint/net:$tag" --entrypoint=/bin/forkpoint-net 2>/dev/null >/dev/null
image="$registry/forkpoint/net:$tag@$(crane digest --insecure "$registry/forkpoint/net:$tag")"
python3 - "$cluster" "$image" <<'PY'
import re, sys
path, image = sys.argv[1:]
text = open(path).read()
entry = f'''[[cluster.guest_services]]
name = "forkpoint-net"
image = "{image}"
command = ["/bin/forkpoint-net"]
hooks = ["before-capture", "after-start-from-point"]

'''
text, n = re.subn(r'\[\[cluster\.guest_services\]\]\nname = "forkpoint-net"\n(?:[^\[\n].*\n|\n)*', entry, text)
if n == 0:
    text = text.replace('[cluster.worker]', entry + '[cluster.worker]', 1)
open(path, 'w').write(text)
PY
"$(dirname "$cluster")/virtax-install-linux-x86_64" up "$cluster" | tail -1
echo "$image"
