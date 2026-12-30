#!/usr/bin/env bash
# 14-install-headlamp.sh — Install Headlamp (kubernetes-sigs, sig-ui).
# Idempotent: skips helm install if the release already exists.
#
# Headlamp is the maintained successor to Kubernetes Dashboard (archived
# Jan 2026; Dashboard's own README recommends Headlamp). Helm-managed
# infra like the other numbered scripts — NOT Flux-managed.
#
# Port registry: 30118 → 80 (NodePort, namespace glasswing).
# Auth: bearer token from SA `headlamp-admin` (cluster-admin binding).
#   kubectl -n glasswing create token headlamp-admin --duration=24h
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

HEADLAMP_VERSION="0.47.0"
NAMESPACE="glasswing"
NODEPORT=30118
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ── 1. Add chart repo ───────────────────────────────────────────────────────
helm repo list 2>/dev/null | grep -q '^headlamp' || \
  helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm repo update headlamp >/dev/null

# ── 2. Install (or upgrade) the release ─────────────────────────────────────
if helm status headlamp -n "$NAMESPACE" >/dev/null 2>&1; then
  ok "headlamp release already exists (revision $(helm history headlamp -n "$NAMESPACE" -o json | jq -r '.[-1].revision' 2>/dev/null || echo '?'))"
  info "Upgrading to ${HEADLAMP_VERSION}..."
  helm upgrade headlamp headlamp/headlamp \
    --version "$HEADLAMP_VERSION" \
    -n "$NAMESPACE" \
    -f "$REPO_DIR/helm/headlamp/values.yaml" \
    --wait --timeout 5m
else
  info "Installing headlamp ${HEADLAMP_VERSION} (NodePort ${NODEPORT})..."
  helm install headlamp headlamp/headlamp \
    --version "$HEADLAMP_VERSION" \
    -n "$NAMESPACE" \
    -f "$REPO_DIR/helm/headlamp/values.yaml" \
    --wait --timeout 5m
fi
ok "headlamp release deployed"

# ── 3. Login ServiceAccount (cluster-admin; idempotent) ─────────────────────
# Headlamp's in-cluster login uses the token's identity — the chart's own
# SA stays unprivileged, so the operator SA carries the permissions.
kubectl apply -f - <<EOF
apiVersion: v1
kind: ServiceAccount
metadata:
  name: headlamp-admin
  namespace: ${NAMESPACE}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: headlamp-admin
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: headlamp-admin
    namespace: ${NAMESPACE}
EOF
ok "headlamp-admin SA + cluster-admin binding ready"

# ── 4. Verify ───────────────────────────────────────────────────────────────
kubectl rollout status deployment/headlamp -n "$NAMESPACE" --timeout=180s
kubectl get pods,svc -n "$NAMESPACE" -l app.kubernetes.io/name=headlamp 2>/dev/null || \
  kubectl get pods,svc -n "$NAMESPACE" | grep headlamp || true

CODE="$(curl -s -m 8 -o /dev/null -w '%{http_code}' "http://192.168.68.62:${NODEPORT}/" || echo 000)"
[[ "$CODE" == "200" ]] && ok "headlamp serving on :${NODEPORT} (HTTP 200)" \
  || warn "headlamp :${NODEPORT} returned HTTP ${CODE} — check pod logs"

echo
ok "Headlamp ready — log in at http://192.168.68.62:${NODEPORT} with a bearer token:"
echo "  kubectl -n ${NAMESPACE} create token headlamp-admin --duration=24h"