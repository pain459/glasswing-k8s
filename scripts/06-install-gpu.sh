#!/usr/bin/env bash
# 06-install-gpu.sh — Install NVIDIA device plugin so pods can request GPUs.
# Idempotent: skips if DaemonSet exists.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Installing NVIDIA device plugin (${NVIDIA_PLUGIN_VERSION})..."

# ── 1. Skip if already installed ────────────────────────────────────────────
if kubectl get daemonset -n kube-system nvidia-device-plugin-daemonset >/dev/null 2>&1; then
  ok "NVIDIA device plugin already installed"
  verify_gpu
  exit 0
fi

# ── 2. Add Helm repo ────────────────────────────────────────────────────────
if ! helm repo list 2>/dev/null | grep -q nvidia; then
  info "Adding NVIDIA Helm repo..."
  helm repo add nvidia https://nvidia.github.io/k8s-device-plugin
  helm repo update
  ok "NVIDIA repo added"
else
  ok "NVIDIA repo already configured"
fi

# ── 3. Install via Helm ─────────────────────────────────────────────────────
info "Installing NVIDIA device plugin..."
helm install nvidia-device-plugin nvidia/nvidia-device-plugin \
  --namespace kube-system \
  --version "$NVIDIA_PLUGIN_VERSION" \
  --set gfd.enabled=false \
  --wait --timeout 3m

ok "NVIDIA device plugin installed"

# ── 4. Verify GPU capacity ──────────────────────────────────────────────────
sleep 5
verify_gpu

echo
ok "Proceed to 07-install-observability.sh"