#!/usr/bin/env bash
# 03-init-cluster.sh — Initialize the single-node control plane.
# Idempotent: skips if /etc/kubernetes/admin.conf exists.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
require_root

info "Initializing Kubernetes cluster..."

# ── 1. Skip if already initialized ──────────────────────────────────────────
if [[ -f /etc/kubernetes/admin.conf ]]; then
  ok "Cluster already initialized (/etc/kubernetes/admin.conf exists)"
  info "To re-initialize, run: sudo kubeadm reset --force"
  # Still set up kubeconfig for the current user
  setup_kubeconfig
  exit 0
fi

# ── 2. Pre-flight port checks ───────────────────────────────────────────────
for port in 6443 10250 10257 10259; do
  check_port "$port" || fail "Port $port is in use — stop the conflicting service first."
done
ok "Control plane ports available"

# ── 3. Pull control plane images ────────────────────────────────────────────
info "Pulling control plane images..."
kubeadm config images pull \
  --kubernetes-version "$K8S_PATCH" \
  --cri-socket unix:///run/containerd/containerd.sock
ok "Images pulled"

# ── 4. Init ─────────────────────────────────────────────────────────────────
info "Running kubeadm init..."
kubeadm init \
  --pod-network-cidr="$POD_CIDR" \
  --service-cidr="$SVC_CIDR" \
  --control-plane-endpoint="$CONTROL_PLANE_ENDPOINT" \
  --cri-socket unix:///run/containerd/containerd.sock \
  --kubernetes-version "$K8S_PATCH" \
  --node-name "$(hostname)"

ok "Cluster initialized"

# ── 5. Set up kubeconfig ────────────────────────────────────────────────────
setup_kubeconfig

# ── 6. Remove control-plane taint (single node) ─────────────────────────────
info "Removing control-plane taint so workloads can schedule..."
kubectl taint nodes --all node-role.kubernetes.io/control-plane- >/dev/null 2>&1 || true
ok "Taint removed"

echo
ok "Cluster initialized. Proceed to 04-install-calico.sh"