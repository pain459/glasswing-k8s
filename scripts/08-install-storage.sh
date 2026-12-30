#!/usr/bin/env bash
# 08-install-storage.sh — Install local-path-provisioner for persistent volumes.
# Idempotent: skips if StorageClass exists.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Installing local-path-provisioner (${LOCAL_PATH_PROVISIONER_VERSION})..."

# ── 1. Skip if already installed ────────────────────────────────────────────
if kubectl get storageclass local-path >/dev/null 2>&1; then
  ok "local-path StorageClass already exists"
  exit 0
fi

# ── 2. Apply manifest ───────────────────────────────────────────────────────
info "Applying local-path-provisioner manifest..."
kubectl apply -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/v${LOCAL_PATH_PROVISIONER_VERSION}/deploy/local-path-storage.yaml"

ok "Manifest applied"

# ── 3. Set as default ───────────────────────────────────────────────────────
kubectl patch storageclass local-path \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
ok "local-path set as default StorageClass"

# ── 4. Verify ───────────────────────────────────────────────────────────────
kubectl get storageclass
ok "Storage provisioner ready"

echo
ok "Proceed to 09-verify.sh"