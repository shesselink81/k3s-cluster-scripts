#!/usr/bin/env bash
set -euo pipefail

### =========================
### Config
### =========================
# Run this script ON the other nodes you want to add to the existing k3s cluster as control-plane nodes.
# Usage: ./add_k3s_node.sh <server-ip> <node-ip> <token>
#   server-ip  : IP of the existing control-plane (e.g. 192.0.2.3)
#   node-ip    : IP of THIS node (e.g. 192.0.2.6)
#   token      : contents of /var/lib/rancher/k3s/server/node-token on the first control-plane node (or the value of K3S_TOKEN if you set it manually)
#
# PREREQUISITE — run on the existing CP FIRST if it was installed without --cluster-init:
#   ./migrate-cp-to-etcd.sh
# This is needed when the CP uses SQLite (single-server mode). Without it, joining
# a second server node fails with: "failed to bootstrap cluster data: etcd disabled"

SERVER_IP="${1:?Usage: $0 <server-ip> <node-ip> <token>}"
NODE_IP="${2:?Usage: $0 <server-ip> <node-ip> <token>}"
TOKEN="${3:?Usage: $0 <server-ip> <node-ip> <token>}"

### =========================
### k3s config.yaml (disable-kube-proxy, disable servicelb)
### =========================
echo "[1/2] Creating/updating /etc/rancher/k3s/config.yaml..."

K3S_CONFIG_YAML="/etc/rancher/k3s/config.yaml"
sudo mkdir -p "$(dirname "${K3S_CONFIG_YAML}")"
sudo touch "${K3S_CONFIG_YAML}"

if ! command -v yq > /dev/null 2>&1; then
  echo "  Installing yq..."
  YQ_ARCH=amd64
  if [ "$(uname -m)" = "aarch64" ]; then YQ_ARCH=arm64; fi
  sudo curl -sL --fail -o /usr/local/bin/yq \
    "https://github.com/mikefarah/yq/releases/latest/download/yq_linux_${YQ_ARCH}"
  sudo chmod +x /usr/local/bin/yq
fi

sudo yq -i '.["disable-kube-proxy"] = true' "${K3S_CONFIG_YAML}"
sudo yq -i '.disable = ((.disable // []) + ["servicelb"] | unique)' "${K3S_CONFIG_YAML}"

echo "  ${K3S_CONFIG_YAML}:"
sudo cat "${K3S_CONFIG_YAML}"

### =========================
### Install k3s as server (joining existing cluster)
### =========================
echo "[2/2] Installing k3s server (joining cluster)..."
curl -sfL https://get.k3s.io | \
  K3S_TOKEN="${TOKEN}" \
  INSTALL_K3S_EXEC="server \
  --server https://${SERVER_IP}:6443 \
  --node-ip ${NODE_IP} \
  --etcd-expose-metrics=true \
  --disable traefik \
  --disable local-storage \
  --flannel-backend=none \
  --disable-network-policy \
  --disable-kube-proxy \
  --write-kubeconfig-mode 644" \
  sh -

echo ""
echo "=== Done. Verify with: kubectl get nodes ==="
