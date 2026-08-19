#!/usr/bin/env bash
set -e
set -euo pipefail
sudo /usr/local/bin/k3s-uninstall.sh
sudo rm -rf \
  /etc/cni \
  /opt/cni \
  /var/lib/cni \
  ~/.kube
sudo ip link delete cni0 2>/dev/null || true
sudo ip link delete flannel.1 2>/dev/null || true
