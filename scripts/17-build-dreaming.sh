#!/usr/bin/env bash
# 17-build-dreaming.sh — Build the dreaming worker image and store it in
# containerd's k8s.io namespace, so the dreaming CronJob pod runs with
# imagePullPolicy: IfNotPresent (single-node cluster; no registry).
#
# The dreaming worker (stacks/dreaming in the project_glasswing repo) is a
# single self-contained stdlib-only Python script (dream.py: urllib/json/os/sys,
# no pip installs). It is a ONE-SHOT worker: runs the nightly memory-consolidation
# cycle (consolidate Open Notebook Session/Checkpoint notes into Digest notes),
# writes digests, exits. Never a long-lived service; never touches containers.
#
# Containerd-native toolchain (NO docker): nerdctl builds straight into the
# k8s.io namespace via a rootful buildkitd (same pattern as 16-build-codeintel.sh).
# Idempotent: skips the image if already present unless --force.
#
# Root: containerd.sock + buildkitd.sock are root-owned. Run `sudo -v` first,
# or run the whole script as root.
#
# Usage: scripts/17-build-dreaming.sh [--force]
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ── 0. Root precheck + toolchain ────────────────────────────────────────────
# Prefer the system-wide install (/usr/local/bin); fall back to ~/.local/bin.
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
[[ -x "$BIN/buildctl" ]] || fail "buildctl not found at $BIN (nerdctl build needs it)"

if [[ $EUID -ne 0 ]]; then
  sudo -n true 2>/dev/null || fail "containerd/buildkit need root. Run 'sudo -v' first, or: sudo bash $0"
  SUDO="sudo -n"
else
  SUDO=""
fi

# Source repo (project_glasswing) — the dreaming stack lives at stacks/dreaming.
DREAMING_REPO="${DREAMING_REPO:-/home/ravik/src_git/project_glasswing}"
DREAM_CONTEXT="$DREAMING_REPO/stacks/dreaming"
IMAGE="glasswing/dreaming:latest"
FORCE=0
[[ "${1:-}" == "--force" ]] && FORCE=1

[[ -d "$DREAM_CONTEXT" ]] || fail "dreaming stack not found at $DREAM_CONTEXT (set DREAMING_REPO)"
[[ -f "$DREAM_CONTEXT/Dockerfile" ]] || fail "Dockerfile missing at $DREAM_CONTEXT"
[[ -f "$DREAM_CONTEXT/dream.py" ]] || fail "dream.py missing at $DREAM_CONTEXT"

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

# ── 2. Build + store the image (nerdctl -> containerd k8s.io namespace) ─────
if image_present "$IMAGE" && [[ $FORCE -eq 0 ]]; then
  ok "$IMAGE already in containerd (skip; --force to rebuild)"
else
  info "Building $IMAGE from $DREAM_CONTEXT ..."
  $SUDO "$NERDCTL" --namespace k8s.io build -t "$IMAGE" "$DREAM_CONTEXT" >/dev/null
  ok "$IMAGE built into containerd k8s.io"
fi

# ── 3. Verify ───────────────────────────────────────────────────────────────
image_present "$IMAGE" || fail "$IMAGE missing from containerd"
ok "dreaming image ready in containerd (k8s.io namespace)."
info "Next: Flux syncs manifests/dreaming/ -> CronJob 'dreaming' (nightly 03:30)."
info "Manual run: kubectl create job dream-manual --from=cronjob/dreaming -n glasswing"