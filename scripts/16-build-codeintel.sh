#!/usr/bin/env bash
# 16-build-codeintel.sh — Build the codeintel-mcp images on pathfinder and import
# them into containerd's k8s.io namespace (single-node cluster; no registry —
# pods run with imagePullPolicy: IfNotPresent).
#
# Builds 5 app images from the codeintel-mcp repo (mcp, controlplane, executor,
# tsworker, job-exporter) and pulls the 2 upstream images (zoekt, mc).
# Idempotent: skips images already present in containerd unless --force.
#
# Usage: scripts/16-build-codeintel.sh [--force]
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CODEINTEL_REPO="${CODEINTEL_REPO:-/home/ravik/src_git/codeintel-mcp}"
FORCE=0
[[ "${1:-}" == "--force" ]] && FORCE=1

[[ -d "$CODEINTEL_REPO" ]] || fail "codeintel-mcp repo not found at $CODEINTEL_REPO (set CODEINTEL_REPO)"

# component -> (dockerfile dir, image tag)
SERVICES=(
  "services/mcp|codeintel-mcp"
  "services/controlplane|codeintel-controlplane"
  "services/executor|codeintel-executor"
  "services/tsworker|codeintel-tsworker"
  "observability/job-exporter|codeintel-job-exporter"
)
# upstream images pulled straight into containerd
UPSTREAM=(
  "ghcr.io/sourcegraph/zoekt:latest"
  "cgr.dev/chainguard/mc:latest"
)

image_present() { ctr -n k8s.io images ls -q 2>/dev/null | grep -Fxq "$1"; }

# ── 1. Build + import app images ────────────────────────────────────────────
for entry in "${SERVICES[@]}"; do
  dir="${entry%%|*}"
  tag="${entry##*|}:latest"
  if image_present "$tag" && [[ $FORCE -eq 0 ]]; then
    ok "$tag already in containerd (skip; --force to rebuild)"
    continue
  fi
  info "Building $tag from $CODEINTEL_REPO/$dir ..."
  docker build -t "$tag" "$CODEINTEL_REPO/$dir" >/dev/null
  docker save "$tag" | ctr -n k8s.io images import -
  docker rmi "$tag" >/dev/null 2>&1 || true
  ok "$tag built + imported"
done

# ── 2. Pull upstream images ─────────────────────────────────────────────────
for img in "${UPSTREAM[@]}"; do
  if image_present "$img" && [[ $FORCE -eq 0 ]]; then
    ok "$img already in containerd (skip)"
    continue
  fi
  info "Pulling $img into containerd ..."
  ctr -n k8s.io images pull "$img"
  ok "$img pulled"
done

# ── 3. Verify ───────────────────────────────────────────────────────────────
info "Verifying all images present in containerd..."
for entry in "${SERVICES[@]}"; do
  image_present "${entry##*|}:latest" || fail "${entry##*|}:latest missing"
done
for img in "${UPSTREAM[@]}"; do image_present "$img" || fail "$img missing"; done

ok "All codeintel images ready in containerd."
info "Next: scripts/add-postgres-tenant.sh codeintel  (tenant + sealed secret)"
info "Then: scripts/render-codeintel.sh               (render chart -> manifests)"