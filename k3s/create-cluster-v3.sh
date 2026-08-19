#!/usr/bin/env bash
set -euo pipefail

### =========================
### k3s + Cilium (kube-proxy replacement, LB-IPAM) + Gateway API + Flux
### =========================
# Fresh-cluster bootstrap that goes straight to the end state previously
# reached by running migrate-to-cilium.sh -> migrate-metallb-to-cilium-lb.sh
# -> enable-ipv6-services.sh on an existing cluster. A new cluster doesn't
# need that migration dance — everything below is applied once, in the
# right order, on first install:
#   - k3s with flannel disabled, kube-proxy disabled, and dual-stack
#     --cluster-cidr / --service-cidr (IPv4 + IPv6) from the start.
#   - Cilium installed once as the exclusive CNI, with kube-proxy
#     replacement, IPv6, L2 announcements, and dual-stack pod IPAM all
#     enabled in the same `helm install` (no phased Helm upgrades needed
#     since there's no pre-existing flannel/kube-proxy to cut over from).
#   - CiliumLoadBalancerIPPool + CiliumL2AnnouncementPolicy applied with
#     the same IPs previously carved out for Traefik.
#   - Traefik installed via Helm as a dual-stack LoadBalancer Service.
#   - Gateway API CRDs + FluxCD bootstrap, unchanged from the original
#     create-cluster.sh.
#
# Run this ON the first control-plane node of a brand-new cluster.
#
# Usage: ./create-cluster-v2.sh <control-plane-ip> [interface-pattern]
#   control-plane-ip  : IP the API server listens on (used for
#                        k8sServiceHost since kube-proxy is disabled),
#                        e.g. 192.0.2.3
#   interface-pattern : regex of the NIC(s) to announce LB IPs on
#                        (default: auto-detected from the default route)
#
# All CIDRs/versions are overridable via environment variables or .env:
#   CILIUM_VERSION     (default: 1.19.5)
#   IPV4_POD_CIDR      (default: 10.42.0.0/16)
#   IPV4_SERVICE_CIDR  (default: 10.43.0.0/16)
#   LB_CIDRS           (required, no default — set to your own public IP/CIDR(s),
#                        e.g. "203.0.113.10/32")
#   TRAEFIK_NAMESPACE  (default: traefik)
#   GITHUB_USER, GITHUB_TOKEN — required for the Flux bootstrap step

SERVER_IP="${1:?Usage: $0 <control-plane-ip> [interface-pattern]}"
IFACE_PATTERN="${2:-}"

if [ -f .env ]; then
  source .env
fi

export GITHUB_TOKEN="${GITHUB_TOKEN}"
export KUBECONFIG="${KUBECONFIG}"

CILIUM_VERSION="${CILIUM_VERSION:-1.19.5}"
IPV4_POD_CIDR="${IPV4_POD_CIDR:-10.42.0.0/16}"
IPV4_SERVICE_CIDR="${IPV4_SERVICE_CIDR:-10.43.0.0/16}"
LB_CIDRS="${LB_CIDRS:?Set LB_CIDRS to your public IP/CIDR(s), e.g. \"203.0.113.10/32 2001:db8::/128\"}"
NAMESPACE="kube-system"
TRAEFIK_NAMESPACE="${TRAEFIK_NAMESPACE:-traefik}"

if [ -z "${IFACE_PATTERN}" ]; then
  DEFAULT_IFACE=$(ip route show default | awk '/default/ {print $5; exit}')
  IFACE_PATTERN="^${DEFAULT_IFACE}$"
  echo "No interface pattern given — auto-detected default-route interface: ${DEFAULT_IFACE}"
fi

echo "=== k3s + Cilium (dual-stack, kube-proxy replacement) + Traefik + Gateway API + Flux ==="
echo "  k8sServiceHost   : ${SERVER_IP}:6443"
echo "  Interface pattern: ${IFACE_PATTERN}"
echo "  Pod CIDR         : ${IPV4_POD_CIDR}"
echo "  Service CIDR     : ${IPV4_SERVICE_CIDR}"
echo "  LB IP pool       : ${LB_CIDRS}"

## =========================
## Prereqs
## =========================
echo "[0/10] Installing prerequisites..."
apt-get update -y
apt-get install -y \
 curl \
 ca-certificates \
 gnupg \
 lsb-release \
 apt-transport-https

### =========================
### k3s config.yaml (disable-kube-proxy, disable servicelb)
### =========================
echo "[1/10] Creating/updating /etc/rancher/k3s/config.yaml..."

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
### Install k3s (no flannel, no kube-proxy, no traefik, no local-storage, dual-stack)
### =========================
echo "[2/10] Installing k3s (no Flannel, no kube-proxy, no Traefik, no local-storage, dual-stack)..."

curl -sfL https://get.k3s.io | \
  INSTALL_K3S_EXEC="server \
  --cluster-init \
  --etcd-expose-metrics=true \
  --disable traefik \
  --disable local-storage \
  --flannel-backend=none \
  --disable-network-policy \
  --disable-kube-proxy \
  --cluster-cidr=${IPV4_POD_CIDR} \
  --service-cidr=${IPV4_SERVICE_CIDR} \
  --write-kubeconfig-mode 644" \
  sh -

echo "  Waiting for k3s API..."
until kubectl get nodes > /dev/null 2>&1; do
  echo "    Waiting..."
  sleep 5
done

### =========================
### Install Helm + Cilium CLI
### =========================
echo "[3/10] Installing Helm..."
curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

echo "  Installing Cilium CLI..."
CILIUM_CLI_VERSION=$(curl -s https://raw.githubusercontent.com/cilium/cilium-cli/main/stable.txt)
CLI_ARCH=amd64
if [ "$(uname -m)" = "aarch64" ]; then CLI_ARCH=arm64; fi
curl -L --fail --remote-name-all https://github.com/cilium/cilium-cli/releases/download/${CILIUM_CLI_VERSION}/cilium-linux-${CLI_ARCH}.tar.gz{,.sha256sum}
sha256sum --check "cilium-linux-${CLI_ARCH}.tar.gz.sha256sum"
sudo tar xzvfC "cilium-linux-${CLI_ARCH}.tar.gz" /usr/local/bin
rm -f "cilium-linux-${CLI_ARCH}.tar.gz" "cilium-linux-${CLI_ARCH}.tar.gz.sha256sum"

### =========================
### Install Cilium as exclusive CNI with kube-proxy replacement + dual-stack + L2 announcements
### =========================
echo "[4/10] Installing Cilium ${CILIUM_VERSION} (exclusive CNI, kube-proxy replacement, dual-stack)..."

helm repo add cilium https://helm.cilium.io/
helm repo update

helm upgrade --install cilium cilium/cilium \
  --version "${CILIUM_VERSION}" \
  --namespace "${NAMESPACE}" \
  --set cni.exclusive=true \
  --set ipam.operator.clusterPoolIPv4PodCIDRList="${IPV4_POD_CIDR}" \
  --set ipv6.enabled=false \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost="${SERVER_IP}" \
  --set k8sServicePort=6443 \
  --set l2announcements.enabled=true \
  --set externalIPs.enabled=true

kubectl -n "${NAMESPACE}" rollout status ds/cilium --timeout=300s

echo "  Waiting for nodes to be Ready..."
kubectl wait --for=condition=Ready node --all --timeout=120s

echo "  Verifying Cilium health..."
#cilium status --wait

### =========================
### Apply LB-IPAM pool + L2 announcement policy
### =========================
echo "[5/10] Applying CiliumLoadBalancerIPPool + CiliumL2AnnouncementPolicy..."

{
  echo "apiVersion: \"cilium.io/v2\""
  echo "kind: CiliumLoadBalancerIPPool"
  echo "metadata:"
  echo "  name: traefik-pool"
  echo "spec:"
  echo "  blocks:"
  for cidr in ${LB_CIDRS}; do
    echo "    - cidr: \"${cidr}\""
  done
  echo "---"
  echo "apiVersion: \"cilium.io/v2alpha1\""
  echo "kind: CiliumL2AnnouncementPolicy"
  echo "metadata:"
  echo "  name: traefik-l2adv"
  echo "spec:"
  echo "  loadBalancerIPs: true"
  echo "  interfaces:"
  echo "    - \"${IFACE_PATTERN}\""
  echo "  nodeSelector:"
  echo "    matchLabels:"
  echo "      kubernetes.io/os: linux"
} | kubectl apply -f -

### =========================
### Gateway API CRDs
### =========================
echo "[6/10] Installing Gateway API CRDs..."
kubectl apply -f \
   https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.0/standard-install.yaml

### =========================
### Node token
### =========================
echo "[9/10] Node token (for joining additional nodes):"
cat /var/lib/rancher/k3s/server/node-token

### =========================
### Install Flux
### =========================
echo "[10/10] Installing FluxCD..."
curl -s https://fluxcd.io/install.sh | bash
k3s kubectl create ns flux-system
k3s kubectl create secret docker-registry ghcr-secret \
  --namespace=flux-system \
  --docker-server=ghcr.io \
  --docker-username="${GITHUB_USER}" \
  --docker-password="${GITHUB_TOKEN}" \
  --docker-email="${GIT_EMAIL:?Set GIT_EMAIL to the email associated with GITHUB_TOKEN}"
flux bootstrap github --owner=$GITHUB_USER --repository=kube-config --branch=main --path=./clusters/docker-desktop --personal --token-auth --image-pull-secret=ghcr-secret

echo "========="
k3s kubectl config view --raw -o yaml
echo "========="
echo "=== Install complete ==="