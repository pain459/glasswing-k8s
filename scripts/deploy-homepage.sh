#!/usr/bin/env bash
# deploy-homepage.sh — Deploy the homepage dashboard to Kubernetes.
# Generates the ConfigMap from config files, applies manifests, verifies.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Deploying homepage dashboard..."

# ── 1. Generate ConfigMaps from config files ────────────────────────────────
bash "$(dirname "${BASH_SOURCE[0]}")/gen-homepage-icons.sh"
bash "$(dirname "${BASH_SOURCE[0]}")/gen-homepage-configmap.sh"

# ── 2. Apply manifests ──────────────────────────────────────────────────────
# ConfigMaps: use replace (not apply) so REMOVED keys are dropped — kubectl
# apply's client-side merge keeps stale keys from the live object.
kubectl apply -f "$MANIFEST_DIR/homepage/homepage-icons-configmap.yaml"
if kubectl get configmap homepage-config -n glasswing >/dev/null 2>&1; then
  kubectl replace -f "$MANIFEST_DIR/homepage/homepage-configmap.yaml"
else
  kubectl apply -f "$MANIFEST_DIR/homepage/homepage-configmap.yaml"
fi
kubectl apply -f "$MANIFEST_DIR/homepage/homepage.yaml"
ok "Manifests applied"

# ── 3. Wait for rollout ─────────────────────────────────────────────────────
info "Waiting for rollout..."
kubectl rollout status deployment/homepage -n glasswing --timeout=120s
ok "Deployment ready"

# ── 4. Verify ───────────────────────────────────────────────────────────────
kubectl get pods -n glasswing -l app.kubernetes.io/name=homepage
kubectl get svc -n glasswing homepage

NODEPORT="$(kubectl get svc -n glasswing homepage -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || echo 'N/A')"
echo
ok "Homepage deployed!"
echo "  Access: http://${CONTROL_PLANE_ENDPOINT}:${NODEPORT}"
echo "  Config: edit helm/homepage/config/*.yaml → gen-homepage-*.sh → commit"