#!/usr/bin/env bash
# 10-install-sealed-secrets.sh — Install Sealed Secrets controller + kubeseal CLI.
# Idempotent: skips if controller deployment exists.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

SEALED_SECRETS_CHART_VERSION="2.22.0"
KUBESEAL_VERSION="0.41.2"

info "Installing Sealed Secrets..."

# ── 1. Install controller (skip if exists) ──────────────────────────────────
if kubectl get deployment sealed-secrets -n kube-system >/dev/null 2>&1; then
  ok "Sealed Secrets controller already installed"
else
  # Add Helm repo
  if ! helm repo list 2>/dev/null | grep -q sealed-secrets; then
    info "Adding Sealed Secrets Helm repo..."
    helm repo add sealed-secrets https://bitnami.github.io/sealed-secrets
    helm repo update
    ok "Repo added"
  fi

  info "Installing Sealed Secrets controller..."
  helm install sealed-secrets sealed-secrets/sealed-secrets \
    --namespace kube-system \
    --version "$SEALED_SECRETS_CHART_VERSION" \
    --wait --timeout 3m
  ok "Controller installed"
fi

# ── 2. Install kubeseal CLI ─────────────────────────────────────────────────
if command -v kubeseal >/dev/null 2>&1; then
  ok "kubeseal already installed: $(kubeseal --version 2>&1)"
else
  info "Installing kubeseal ${KUBESEAL_VERSION}..."
  local_tar="/tmp/kubeseal-${KUBESEAL_VERSION}.tar.gz"
  curl -fsSL "https://github.com/bitnami/sealed-secrets/releases/download/v${KUBESEAL_VERSION}/kubeseal-${KUBESEAL_VERSION}-linux-amd64.tar.gz" -o "$local_tar"
  tar -xzf "$local_tar" -C /tmp kubeseal
  install -m 755 /tmp/kubeseal /usr/local/bin/kubeseal
  rm -f "$local_tar" /tmp/kubeseal
  ok "kubeseal installed: $(kubeseal --version 2>&1)"
fi

# ── 3. Verify ───────────────────────────────────────────────────────────────
kubectl get deployment sealed-secrets -n kube-system
ok "Sealed Secrets ready"

echo
info "Usage:"
echo "  kubectl create secret generic NAME --dry-run=client --from-literal=KEY=VALUE -o yaml | \\"
echo "    kubeseal --controller-name=sealed-secrets --controller-namespace=kube-system --format yaml > sealed.yaml"
echo "  kubectl apply -f sealed.yaml"
echo
ok "Proceed to deploy workloads"