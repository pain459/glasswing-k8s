#!/usr/bin/env bash
# render-codeintel.sh — Render the codeintel Helm chart (from the codeintel-mcp
# repo) into manifests/codeintel/ for Flux to sync. Design B (see
# codeintel-mcp/docs/migration_guide/kubernetes.md): the chart lives in the codeintel repo;
# glasswing-k8s consumes the RENDERED manifests.
#
# SINGLE SOURCE OF TRUTH: codeintel-mcp :: charts/codeintel/ (chart + values +
# templates). The rendered manifest is a DERIVED artifact — never hand-edit it.
# Every render stamps a GENERATED banner; --check verifies the committed file
# still matches the chart (drift detection).
#
# Overrides: controlplane exposed on NodePort 30119 (port registry — next free
# app port). Everything else uses the chart defaults (namespace glasswing,
# local-path PVCs, shared CNPG tenant + SeaweedFS S3).
#
# Usage: scripts/render-codeintel.sh            # render + stamp banner
#        scripts/render-codeintel.sh --check    # drift check (exit 1 on drift)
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

BANNER='# GENERATED FILE — DO NOT EDIT BY HAND
# Source of truth: codeintel-mcp repo :: charts/codeintel/ (Helm chart)
# Regenerate: scripts/render-codeintel.sh    Drift check: scripts/render-codeintel.sh --check'

render_to() {  # $1 = output path (banner + template)
  { printf '%s\n' "$BANNER"; helm template codeintel "$CHART" \
      -n glasswing \
      --set controlplane.serviceType=NodePort \
      --set controlplane.nodePort="$NODEPORT"; } > "$1"
}

if [[ "${1:-}" == "--check" ]]; then
  tmp="$(mktemp)"
  render_to "$tmp"
  if diff -q "$tmp" "$OUT" >/dev/null 2>&1; then
    ok "No drift: committed manifest matches the chart (source of truth: codeintel-mcp)."
    rm -f "$tmp"
    exit 0
  fi
  rm -f "$tmp"
  fail "DRIFT: $OUT differs from the chart. Re-run scripts/render-codeintel.sh and commit."
fi

info "Rendering chart -> $OUT (controlplane NodePort $NODEPORT)..."
render_to "$OUT"

count=$(grep -c '^kind:' "$OUT")
ok "Rendered $count resources to $OUT (banner stamped; source of truth: codeintel-mcp chart)."
info "Commit + push to sync via Flux."
info "Prereqs before the pods come up:"
info "  - images in containerd: scripts/16-build-codeintel.sh"
info "  - tenant: scripts/add-postgres-tenant.sh codeintel (+ db/init.sql applied)"
info "  - seaweedfs-s3-secrets + codeintel-secrets SealedSecrets unsealed by Flux"