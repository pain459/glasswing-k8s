#!/usr/bin/env bash
# 09-verify.sh — End-to-end cluster verification.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Running cluster verification..."
PASS=0
FAIL=0

check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    ok "$desc"
    PASS=$((PASS + 1))
  else
    warn "$desc"
    FAIL=$((FAIL + 1))
  fi
}

# ── Node status ─────────────────────────────────────────────────────────────
info "Node status:"
kubectl get nodes -o wide
check "Node is Ready" \
  bash -c 'kubectl get nodes --no-headers | grep -q " Ready"'

# ── System pods ─────────────────────────────────────────────────────────────
info "System pods:"
kubectl get pods -n kube-system
check "All system pods running" \
  bash -c '[[ -z "$(kubectl get pods -n kube-system --no-headers | grep -v Running | grep -v Completed)" ]]'

# ── CNI ─────────────────────────────────────────────────────────────────────
check "Calico CNI running" \
  bash -c 'kubectl get pods -n kube-system -l k8s-app=calico-node --no-headers | grep -q Running'

# ── Ingress ─────────────────────────────────────────────────────────────────
check "Traefik ingress running" \
  bash -c 'kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik --no-headers | grep -q Running'

# ── GPU ─────────────────────────────────────────────────────────────────────
GPU_COUNT="$(kubectl get nodes -o jsonpath='{.items[0].status.capacity.nvidia\.com/gpu}' 2>/dev/null || echo 0)"
if [[ "$GPU_COUNT" -gt 0 ]]; then
  ok "GPU capacity available: $GPU_COUNT"
  PASS=$((PASS + 1))
else
  warn "No GPU capacity detected (check NVIDIA device plugin)"
fi

# ── Storage ─────────────────────────────────────────────────────────────────
check "Default StorageClass exists" kubectl get storageclass local-path

# ── Metrics ─────────────────────────────────────────────────────────────────
check "metrics-server deployed" kubectl get deployment -n kube-system metrics-server

# ── DNS ─────────────────────────────────────────────────────────────────────
check "CoreDNS running" \
  bash -c 'kubectl get pods -n kube-system -l k8s-app=kube-dns --no-headers | grep -q Running'

# ── Summary ─────────────────────────────────────────────────────────────────
echo
info "Verification summary: ${PASS} passed, ${FAIL} failed"
if (( FAIL == 0 )); then
  ok "Cluster is healthy!"
  echo
  info "Cluster info:"
  kubectl cluster-info
  echo
  info "Quick test — deploy a busybox pod:"
  echo "  kubectl run test --image=busybox --rm -it --restart=Never -- ping -c 3 kubernetes.default"
else
  warn "Some checks failed. Review the output above."
fi