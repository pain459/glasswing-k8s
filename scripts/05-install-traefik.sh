#!/usr/bin/env bash
# 05-install-traefik.sh — Install Traefik ingress controller via Helm.
# Idempotent: skips if the Helm release exists.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Installing Traefik ingress controller..."

# ── 1. Install Helm if missing ──────────────────────────────────────────────
if ! command -v helm >/dev/null 2>&1; then
  info "Installing Helm..."
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
  ok "Helm installed"
else
  ok "Helm already installed: $(helm version --short)"
fi

# ── 2. Add Traefik repo ─────────────────────────────────────────────────────
if ! helm repo list 2>/dev/null | grep -q traefik; then
  info "Adding Traefik Helm repo..."
  helm repo add traefik https://traefik.github.io/charts
  helm repo update
  ok "Traefik repo added"
else
  ok "Traefik repo already configured"
fi

# ── 3. Skip if release exists ───────────────────────────────────────────────
if helm status traefik -n kube-system >/dev/null 2>&1; then
  ok "Traefik release already installed"
  exit 0
fi

# ── 4. Install ──────────────────────────────────────────────────────────────
info "Installing Traefik ${TRAEFIK_VERSION}..."
helm install traefik traefik/traefik \
  --version "$TRAEFIK_VERSION" \
  --namespace kube-system \
  --set ingressClass.enabled=true \
  --set ingressClass.name=traefik \
  --set ports.web.port=80 \
  --set service.type=LoadBalancer \
  --wait --timeout 5m

ok "Traefik installed"

# ── 5. Verify ───────────────────────────────────────────────────────────────
info "Traefik pods:"
kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik
ok "Traefik ingress controller ready"

echo
ok "Proceed to 06-install-gpu.sh"