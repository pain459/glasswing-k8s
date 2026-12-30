#!/usr/bin/env bash
# gen-homepage-configmap.sh — Regenerate the homepage ConfigMap from config files.
# Run after editing manifests/homepage/config/*.yaml, then commit + push (Flux syncs).
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# Source config lives in helm/ (NOT under manifests/, which Flux applies as
# k8s manifests). The generated ConfigMap goes into manifests/ for Flux to sync.
CONFIG_DIR="$REPO_DIR/helm/homepage/config"
OUT="$MANIFEST_DIR/homepage/homepage-configmap.yaml"

info "Generating homepage ConfigMap from ${CONFIG_DIR}..."
kubectl create configmap homepage-config -n glasswing \
  --from-file="$CONFIG_DIR/" \
  --dry-run=client -o yaml > "$OUT"
ok "ConfigMap written: $OUT"
echo "  Commit + push to sync via Flux."