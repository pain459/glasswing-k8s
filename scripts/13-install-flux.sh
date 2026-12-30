#!/usr/bin/env bash
# 13-install-flux.sh — Install FluxCD for GitOps-driven service updates.
# Idempotent: skips if Flux is already installed.
#
# Model: push manifests to git → Flux polls → cluster converges.
# The repo is public, so anonymous read access is used (no deploy key/token).
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

FLUX_VERSION="2.10.2"
GIT_REPO_URL="https://github.com/pain459/glasswing-k8s"
GIT_BRANCH="main"
MANIFESTS_PATH="manifests"

info "Installing FluxCD (${FLUX_VERSION})..."

# ── 1. Install flux CLI if missing ──────────────────────────────────────────
if ! command -v flux >/dev/null 2>&1; then
  info "Installing flux CLI ${FLUX_VERSION}..."
  TMPDIR_FLUX="$(mktemp -d)"
  curl -fsSL "https://github.com/fluxcd/flux2/releases/download/v${FLUX_VERSION}/flux_${FLUX_VERSION}_linux_amd64.tar.gz" \
    | tar -xz -C "$TMPDIR_FLUX"
  if [[ $EUID -eq 0 ]]; then
    install -m 0755 "$TMPDIR_FLUX/flux" /usr/local/bin/flux
  else
    sudo install -m 0755 "$TMPDIR_FLUX/flux" /usr/local/bin/flux
  fi
  rm -rf "$TMPDIR_FLUX"
  ok "flux CLI installed: $(flux --version | head -1)"
else
  ok "flux CLI already installed: $(flux --version | head -1)"
fi

# ── 2. Install Flux controllers ─────────────────────────────────────────────
if kubectl get namespace flux-system >/dev/null 2>&1; then
  ok "flux-system namespace already exists"
else
  info "Installing Flux components..."
  flux install \
    --components-extra=image-reflector-controller,image-automation-controller
  wait_for "Flux source-controller" 120 \
    kubectl get deployment -n flux-system source-controller -o jsonpath='{.status.readyReplicas}' 2>/dev/null
  wait_for "Flux kustomize-controller" 120 \
    kubectl get deployment -n flux-system kustomize-controller -o jsonpath='{.status.readyReplicas}' 2>/dev/null
  ok "Flux controllers running"
fi

# ── 3. Wire the git repo + Kustomization ────────────────────────────────────
info "Creating GitRepository + Kustomization..."
kubectl apply -f - <<EOF
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: glasswing-k8s
  namespace: flux-system
spec:
  url: ${GIT_REPO_URL}
  ref:
    branch: ${GIT_BRANCH}
  interval: 1m
  timeout: 60s
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: glasswing
  namespace: flux-system
spec:
  sourceRef:
    kind: GitRepository
    name: glasswing-k8s
  path: ${MANIFESTS_PATH}
  interval: 5m
  prune: true
  wait: true
  timeout: 5m
EOF
ok "GitRepository + Kustomization created (polling every 1m/5m)"

# ── 4. Wait for first sync ──────────────────────────────────────────────────
info "Waiting for first reconcile..."
wait_for "Kustomization ready" 180 \
  bash -c "kubectl get kustomization glasswing -n flux-system -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}' | grep -q True"
ok "Flux is reconciling ${MANIFESTS_PATH}/ from ${GIT_REPO_URL}@${GIT_BRANCH}"

# ── 5. Expose controller metrics to Prometheus ──────────────────────────────
# kps Prometheus only scrapes monitors labeled release=kps, and Flux ships
# none. A PodMonitor (not ServiceMonitor — most controllers have no Service)
# selects all six controller pods by app label; each serves metrics on the
# named port http-prom (8080).
# NOTE: lives in the monitoring namespace — kps's podMonitorNamespaceSelector
# ({}) does not span namespaces, so monitors must colocate with Prometheus;
# the PodMonitor's own namespaceSelector points at flux-system pods.
info "Creating PodMonitor for Flux controller metrics..."
kubectl apply -f - <<'EOF'
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: flux-system
  namespace: monitoring
  labels:
    release: kps
spec:
  namespaceSelector:
    matchNames:
      - flux-system
  selector:
    matchExpressions:
      - key: app
        operator: In
        values:
          - helm-controller
          - image-automation-controller
          - image-reflector-controller
          - kustomize-controller
          - notification-controller
          - source-controller
  podMetricsEndpoints:
    - port: http-prom
      path: /metrics
EOF
ok "PodMonitor created (Flux metrics → kps Prometheus)"

# ── 6. Verify ───────────────────────────────────────────────────────────────
kubectl get kustomization -n flux-system
kubectl get gitrepository -n flux-system
kubectl get pods -n flux-system

echo
ok "FluxCD ready — push manifest changes to git; the cluster converges automatically."
echo "  Repo  : ${GIT_REPO_URL} @ ${GIT_BRANCH}"
echo "  Path  : ${MANIFESTS_PATH}/"
echo "  Check : flux get kustomizations --reconcile"