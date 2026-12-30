#!/usr/bin/env bash
# 16-build-codeintel.sh — Build the codeintel-mcp images and store them in
# containerd's k8s.io namespace, so the codeintel stack pods run with
# imagePullPolicy: IfNotPresent (single-node cluster; no registry).
#
# Containerd-native toolchain (NO docker): nerdctl (containerd's CLI) builds
# straight into the k8s.io namespace via a rootful buildkitd. Images land where
# kubelet reads them — no docker store, no ctr import handoff.
#
# Builds 6 app images from the codeintel-mcp repo (mcp, controlplane, executor,
# tsworker, s3sync, job-exporter) and pulls the 1 upstream image (zoekt).
# Idempotent: skips images already present in containerd unless --force.
#
# Root: containerd.sock + buildkitd.sock are root-owned. Run `sudo -v` first
# (cache credentials), or run the whole script as root.
#
# Usage: scripts/16-build-codeintel.sh [--force]
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ── 0. Root precheck + toolchain ────────────────────────────────────────────
# nerdctl/buildkitd: prefer the system-wide install (/usr/local/bin); fall back
# to the invoking user's ~/.local/bin. Resolve BEFORE any sudo (HOME differs
# root vs user — system path is HOME-independent).
if [[ -x /usr/local/bin/nerdctl ]]; then
  BIN="/usr/local/bin"
else
  BIN="${HOME}/.local/bin"
fi
NERDCTL="$BIN/nerdctl"
BUILDKITD="$BIN/buildkitd"
BUILDKIT_SOCK="/run/buildkit/buildkitd.sock"

[[ -x "$NERDCTL" ]] || fail "nerdctl not found at $NERDCTL (install: containerd/nerdctl releases)"
[[ -x "$BUILDKITD" ]] || fail "buildkitd not found at $BUILDKITD (install: moby/buildkit releases)"
[[ -x "$BIN/buildctl" ]] || fail "buildctl not found at $BIN (nerdctl build needs it; install: moby/buildkit releases)"

if [[ $EUID -ne 0 ]]; then
  sudo -n true 2>/dev/null || fail "containerd/buildkit need root. Run 'sudo -v' first, or: sudo bash $0"
  SUDO="sudo -n"
else
  SUDO=""
fi

CODEINTEL_REPO="${CODEINTEL_REPO:-/home/ravik/src_git/codeintel-mcp}"
FORCE=0
[[ "${1:-}" == "--force" ]] && FORCE=1

[[ -d "$CODEINTEL_REPO" ]] || fail "codeintel-mcp repo not found at $CODEINTEL_REPO (set CODEINTEL_REPO)"

# ── 1. Ensure buildkitd is running (rootful; nerdctl bridges build->containerd) ──
if ! $SUDO test -S "$BUILDKIT_SOCK" 2>/dev/null; then
  info "Starting buildkitd (rootful)..."
  $SUDO setsid "$BUILDKITD" >/tmp/opencode-buildkitd.log 2>&1 < /dev/null &
  for i in $(seq 1 30); do
    $SUDO test -S "$BUILDKIT_SOCK" 2>/dev/null && break
    sleep 1
  done
  $SUDO test -S "$BUILDKIT_SOCK" 2>/dev/null || fail "buildkitd did not start (see /tmp/opencode-buildkitd.log)"
fi
ok "buildkitd reachable at $BUILDKIT_SOCK"

# ctr (containerd's native CLI) lists k8s.io images reliably; nerdctl 2.x
# `images ls` returns an empty list (listing bug). Match the tag as a suffix
# (nerdctl prefixes refs: docker.io/ or docker.io/library/).
image_present() { $SUDO ctr -n k8s.io images ls -q 2>/dev/null | grep -qE "(^|/)${1}$"; }

# ── 2. Build + store app images (nerdctl -> containerd k8s.io namespace) ────
SERVICES=(
  "services/mcp|codeintel-mcp"
  "services/controlplane|codeintel-controlplane"
  "services/executor|codeintel-executor"
  "services/tsworker|codeintel-tsworker"
  "services/s3sync|codeintel-s3sync"
  "observability/job-exporter|codeintel-job-exporter"
)
UPSTREAM=(
  "ghcr.io/sourcegraph/zoekt:latest"
)

for entry in "${SERVICES[@]}"; do
  dir="${entry%%|*}"
  tag="${entry##*|}:latest"
  if image_present "$tag" && [[ $FORCE -eq 0 ]]; then
    ok "$tag already in containerd (skip; --force to rebuild)"
    continue
  fi
  info "Building $tag from $CODEINTEL_REPO/$dir ..."
  $SUDO "$NERDCTL" --namespace k8s.io build -t "$tag" "$CODEINTEL_REPO/$dir" >/dev/null
  ok "$tag built into containerd k8s.io"
done

# ── 3. Pull upstream images ─────────────────────────────────────────────────
for img in "${UPSTREAM[@]}"; do
  if image_present "$img" && [[ $FORCE -eq 0 ]]; then
    ok "$img already in containerd (skip)"
    continue
  fi
  info "Pulling $img into containerd ..."
  $SUDO "$NERDCTL" --namespace k8s.io pull "$img" >/dev/null
  ok "$img pulled"
done

# ── 4. Verify ───────────────────────────────────────────────────────────────
info "Verifying all images present in containerd..."
for entry in "${SERVICES[@]}"; do
  image_present "${entry##*|}:latest" || fail "${entry##*|}:latest missing"
done
for img in "${UPSTREAM[@]}"; do image_present "$img" || fail "$img missing"; done

ok "All codeintel images ready in containerd (k8s.io namespace)."
info "Next: scripts/add-postgres-tenant.sh codeintel  (tenant + sealed secret)"
info "Then: scripts/render-codeintel.sh               (render chart -> manifests)"