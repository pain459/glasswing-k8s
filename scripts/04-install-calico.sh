#!/usr/bin/env bash
# 04-install-calico.sh — Install Calico CNI.
# Idempotent: skips if Calico pods are already running.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Installing Calico CNI (${CALICO_VERSION})..."

# ── 1. Skip if already running ──────────────────────────────────────────────
if kubectl get pods -n kube-system -l k8s-app=calico-node --no-headers 2>/dev/null | grep -q Running; then
  ok "Calico already running"
  exit 0
fi

# ── 2. Wait for API server ──────────────────────────────────────────────────
info "Waiting for API server..."
wait_for "API server ready" 120 kubectl cluster-info

# ── 3. Apply manifest ───────────────────────────────────────────────────────
info "Applying Calico manifest..."
kubectl apply -f "$CALICO_MANIFEST"
ok "Calico manifest applied"

# ── 4. Wait for pods ────────────────────────────────────────────────────────
info "Waiting for Calico pods to be ready..."
wait_for "Calico pods ready" 180 \
  kubectl get pods -n kube-system -l k8s-app=calico-node \
    --field-selector=status.phase=Running --no-headers

# ── 5. Verify ───────────────────────────────────────────────────────────────
info "Calico node status:"
kubectl get pods -n kube-system -l k8s-app=calico-node
ok "Calico CNI installed"

echo
ok "Proceed to 05-install-traefik.sh"