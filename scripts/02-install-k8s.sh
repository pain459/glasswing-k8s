#!/usr/bin/env bash
# 02-install-k8s.sh — Install kubeadm, kubelet, kubectl from pkgs.k8s.io.
# Idempotent: skips install if already present at the right version.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
require_root

info "Installing Kubernetes ${K8S_PATCH} (${K8S_MINOR})..."

# ── 1. Signing key ──────────────────────────────────────────────────────────
KEYRING="/etc/apt/keyrings/kubernetes-apt-keyring.gpg"
if [[ ! -f "$KEYRING" ]]; then
  info "Adding Kubernetes apt signing key..."
  mkdir -p /etc/apt/keyrings
  curl -fsSL "${K8S_REPO}Release.key" \
    | gpg --dearmor -o "$KEYRING"
  ok "Signing key added"
else
  ok "Signing key already present"
fi

# ── 2. Repository ───────────────────────────────────────────────────────────
REPO_FILE="/etc/apt/sources.list.d/kubernetes.list"
REPO_LINE="deb [signed-by=${KEYRING}] ${K8S_REPO} /"
if [[ -f "$REPO_FILE" ]] && grep -qF "$K8S_REPO" "$REPO_FILE"; then
  ok "Repository already configured"
else
  info "Adding Kubernetes apt repository..."
  echo "$REPO_LINE" > "$REPO_FILE"
  ok "Repository added"
fi

# ── 3. Install ──────────────────────────────────────────────────────────────
apt-get update -qq
apt-get install -y -qq kubelet="${K8S_PATCH}-*" kubeadm="${K8S_PATCH}-*" kubectl="${K8S_PATCH}-*"
ok "Packages installed"

# ── 4. Hold versions ────────────────────────────────────────────────────────
apt-mark hold kubelet kubeadm kubectl >/dev/null 2>&1
ok "Versions held (prevent accidental upgrades)"

# ── 5. Enable kubelet ───────────────────────────────────────────────────────
systemctl enable kubelet >/dev/null 2>&1
ok "kubelet service enabled"

# ── 6. Verify ───────────────────────────────────────────────────────────────
KUBEADM_VER="$(kubeadm version -o short 2>/dev/null | tr -d 'v' || true)"
KUBELET_VER="$(kubelet --version 2>/dev/null | awk '{print $2}' | tr -d 'v' || true)"
KUBECTL_VER="$(kubectl version --client -o json 2>/dev/null | grep -o '"gitVersion":"[^"]*"' | head -1 | cut -d'"' -f4 | tr -d 'v' || true)"

info "kubeadm:  v$KUBEADM_VER"
info "kubelet:  v$KUBELET_VER"
info "kubectl:  v$KUBECTL_VER"

[[ "$KUBEADM_VER" == "$K8S_PATCH" ]] || fail "kubeadm version mismatch: expected $K8S_PATCH, got v$KUBEADM_VER"
[[ "$KUBELET_VER" == "$K8S_PATCH" ]] || fail "kubelet version mismatch: expected $K8S_PATCH, got v$KUBELET_VER"

ok "Kubernetes tools installed at ${K8S_PATCH}"
echo
ok "Proceed to 03-init-cluster.sh"