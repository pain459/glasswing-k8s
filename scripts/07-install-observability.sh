#!/usr/bin/env bash
# 07-install-observability.sh — Install metrics-server for kubectl top.
# Idempotent: skips if deployment exists.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Installing metrics-server (${METRICS_SERVER_VERSION})..."

# ── 1. Skip if already installed ────────────────────────────────────────────
if kubectl get deployment -n kube-system metrics-server >/dev/null 2>&1; then
  ok "metrics-server already installed"
  exit 0
fi

# ── 2. Apply manifest ───────────────────────────────────────────────────────
info "Applying metrics-server manifest..."
kubectl apply -f "https://github.com/kubernetes-sigs/metrics-server/releases/download/v${METRICS_SERVER_VERSION}/components.yaml"

# Patch to allow kubelet scraping without TLS verification (single-node, local)
kubectl patch deployment metrics-server -n kube-system --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

ok "Manifest applied and patched"

# ── 3. Wait ─────────────────────────────────────────────────────────────────
info "Waiting for metrics-server..."
wait_for "metrics-server ready" 120 \
  kubectl get deployment -n kube-system metrics-server \
    -o jsonpath='{.status.readyReplicas}' 2>/dev/null

# ── 4. Verify ───────────────────────────────────────────────────────────────
sleep 10  # metrics-server needs a moment to collect
if kubectl top nodes >/dev/null 2>&1; then
  ok "kubectl top works:"
  kubectl top nodes
else
  warn "kubectl top not ready yet — may need a minute to collect metrics"
fi

echo
ok "Proceed to 08-install-storage.sh"