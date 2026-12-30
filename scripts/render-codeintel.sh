#!/usr/bin/env bash
# render-codeintel.sh — Render the codeintel Helm chart (from the codeintel-mcp
# repo) into manifests/codeintel/ for Flux to sync. Design B (see
# codeintel-mcp/docs/kubernetes.md): the chart lives in the codeintel repo;
# glasswing-k8s consumes the RENDERED manifests.
#
# Overrides: controlplane exposed on NodePort 30119 (port registry — next free
# app port). Everything else uses the chart defaults (namespace glasswing,
# local-path PVCs, shared CNPG tenant + MinIO S3).
#
# Usage: scripts/render-codeintel.sh
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CODEINTEL_REPO="${CODEINTEL_REPO:-/home/ravik/src_git/codeintel-mcp}"
CHART="$CODEINTEL_REPO/charts/codeintel"
OUT_DIR="$MANIFEST_DIR/codeintel"
OUT="$OUT_DIR/codeintel.yaml"
NODEPORT=30119   # port registry: next free app port (30100-30118 taken)

[[ -d "$CHART" ]] || fail "chart not found at $CHART (set CODEINTEL_REPO)"
mkdir -p "$OUT_DIR"

info "Linting chart..."
helm lint "$CHART" >/dev/null || fail "helm lint failed"

info "Rendering chart -> $OUT (controlplane NodePort $NODEPORT)..."
helm template codeintel "$CHART" \
  -n glasswing \
  --set controlplane.serviceType=NodePort \
  --set controlplane.nodePort="$NODEPORT" \
  > "$OUT"

count=$(grep -c '^kind:' "$OUT")
ok "Rendered $count resources to $OUT."
info "Commit + push to sync via Flux."
info "Prereqs before the pods come up:"
info "  - images in containerd: scripts/16-build-codeintel.sh"
info "  - tenant: scripts/add-postgres-tenant.sh codeintel (+ db/init.sql applied)"
info "  - minio-secrets + codeintel-secrets SealedSecrets unsealed by Flux"