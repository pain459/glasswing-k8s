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

# ── 2. Apply manifest ───────────────────────────────────────────────────────
info "Applying NVIDIA device plugin manifest..."
kubectl apply -f "$NVIDIA_PLUGIN_MANIFEST"
ok "Manifest applied"

# ── 3. Wait for DaemonSet ───────────────────────────────────────────────────
info "Waiting for NVIDIA device plugin..."
wait_for "NVIDIA device plugin ready" 120 \
  kubectl get daemonset -n kube-system nvidia-device-plugin-daemonset \
    -o jsonpath='{.status.numberReady}' --field-manager=kubectl 2>/dev/null

# ── 4. Verify GPU capacity ──────────────────────────────────────────────────
verify_gpu

echo
ok "Proceed to 07-install-observability.sh"