#!/usr/bin/env bash
# deploy-uptime-kuma.sh — Deploy uptime-kuma to Kubernetes.
# Idempotent: safe to re-run.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

MANIFEST="$MANIFEST_DIR/uptime-kuma/uptime-kuma.yaml"

info "Deploying uptime-kuma..."

# ── 1. Apply manifests ──────────────────────────────────────────────────────
kubectl apply -f "$MANIFEST"
ok "Manifests applied"

# ── 2. Wait for rollout ─────────────────────────────────────────────────────
info "Waiting for rollout..."
kubectl rollout status deployment/uptime-kuma -n glasswing --timeout=120s
ok "Deployment ready"

# ── 3. Verify ───────────────────────────────────────────────────────────────
kubectl get pods -n glasswing
kubectl get svc -n glasswing

# ── 4. Print access info ────────────────────────────────────────────────────
NODEPORT="$(kubectl get svc -n glasswing uptime-kuma -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || echo 'N/A')"
echo
ok "uptime-kuma deployed!"
echo "  Namespace : glasswing"
echo "  Service   : uptime-kuma.glasswing.svc:3001 (ClusterIP)"
echo "  NodePort  : ${NODEPORT}"
echo
echo "  Access: http://192.168.68.62:${NODEPORT}"