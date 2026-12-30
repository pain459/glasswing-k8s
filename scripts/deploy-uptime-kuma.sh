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
kubectl rollout status deployment/uptime-kuma -n uptime-kuma --timeout=120s
ok "Deployment ready"

# ── 3. Verify ───────────────────────────────────────────────────────────────
kubectl get pods -n uptime-kuma
kubectl get svc -n uptime-kuma
kubectl get ingress -n uptime-kuma

# ── 4. Print access info ────────────────────────────────────────────────────
echo
ok "uptime-kuma deployed!"
echo "  Namespace : uptime-kuma"
echo "  Service   : uptime-kuma.uptime-kuma.svc:3001 (ClusterIP)"
echo "  Ingress   : uptime.glasswing.local (via Traefik)"
echo "  NodePort  : $(kubectl get svc -n uptime-kuma uptime-kuma -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || echo 'N/A')"
echo
echo "  To access via Traefik, add to /etc/hosts:"
echo "    192.168.68.62  uptime.glasswing.local"
echo "  Then open: http://uptime.glasswing.local"
echo
echo "  Or via NodePort (if Traefik is on NodePort):"
echo "    http://192.168.68.62:$(kubectl get svc -n kube-system traefik -o jsonpath='{.spec.ports[?(@.name=="web")].nodePort}' 2>/dev/null || echo 32160)"