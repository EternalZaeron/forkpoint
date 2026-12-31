#!/usr/bin/env bash
# Single-node virtax on this host (control, worker and ingress on one machine), for a
# disposable runner or VM. Follows docs.virtax.dev/setup/install/one-server.
set -euo pipefail
releases=https://storage.googleapis.com/virtax-releases
# A release such as 0.1.28, or latest.
version=${VIRTAX_VERSION:-latest}
if [ "$version" = latest ]; then from=$releases/latest; else from=$releases/releases/$version; fi

uname -r; nproc; free -h | head -2; ls -l /dev/kvm

read -r card addr < <(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<NF;i++){if($i=="dev")d=$(i+1);if($i=="src")s=$(i+1)}} END{print d,s}')

# The installer reaches every node over SSH with passwordless sudo, this host included.
mkdir -p ~/.ssh && chmod 700 ~/.ssh
[ -f ~/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519
cat ~/.ssh/id_ed25519.pub >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && chmod go-w ~
sudo systemctl start ssh
ssh-keyscan -H "$addr" >> ~/.ssh/known_hosts 2>/dev/null
ssh -o BatchMode=yes "$USER@$addr" 'sudo -n true'

# Let machines on 10.64.0.0/10 out through the runner's card.
sudo sysctl -qw net.ipv4.conf.all.rp_filter=2
sudo iptables -I FORWARD -s 10.64.0.0/10 -j ACCEPT
sudo iptables -I FORWARD -d 10.64.0.0/10 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

curl -fsSLO "$from/virtax-install-linux-x86_64"
curl -fsSLO "$from/vx-linux-x86_64.tar.gz"
curl -fsSLO "$from/SHA256SUMS"
grep -E ' (virtax-install-linux-x86_64|vx-linux-x86_64\.tar\.gz)$' SHA256SUMS | sha256sum -c
chmod +x virtax-install-linux-x86_64
./virtax-install-linux-x86_64 init --example single-node
sed -i -e "s/ubuntu@192\.0\.2\.10/$USER@$addr/" -e "s/192\.0\.2\.10/$addr/g" -e "s/^outside = .*/outside = \"$card\"/" \
  -e "s/^# overcommit = 2.0$/overcommit = 2.0/" cluster.toml   # 0.1.25 made 1.0 the default
# The worker keeps 20 GiB of its disk free and holds machines' writes while it has less, so the
# pool file is made only as large as the disk leaves past that (a runner has some 45 GiB free).
free_gib=$(df -BG --output=avail /var/lib | tail -1 | tr -dc 0-9)
pool_gib=$(( free_gib - 26 )); [ "$pool_gib" -gt 64 ] && pool_gib=64
[ "$pool_gib" -ge 8 ] || { echo "only ${free_gib} GiB free: the worker keeps 20 GiB of it" >&2; exit 1; }
sed -i "s/^size = \"64GiB\"$/size = \"${pool_gib}GiB\"/" cluster.toml
grep -q "^size = \"${pool_gib}GiB\"$" cluster.toml && echo "pool file: ${pool_gib} GiB of ${free_gib} GiB free"
./virtax-install-linux-x86_64 up cluster.toml

mkdir -p ~/.local/bin && tar -xzf vx-linux-x86_64.tar.gz -C ~/.local/bin vx
key=$(cat .virtax-state/api-key)
[ -n "${GITHUB_ACTIONS:-}" ] && echo "::add-mask::$key"
{ echo "VIRTAX_API=$addr"; echo "VIRTAX_API_KEY=$key"; } > .virtax-state/env
