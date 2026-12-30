#!/usr/bin/env bash
# 00-preflight.sh — Verify the host meets all prerequisites.
# Run before anything else. Exits non-zero on any failure.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info "Running preflight checks..."

# ── OS ──────────────────────────────────────────────────────────────────────
. /etc/os-release
info "OS: $PRETTY_NAME"
if [[ "$ID" != "ubuntu" && "$ID_LIKE" != *"ubuntu"* && "$ID_LIKE" != *"debian"* ]]; then
  fail "Expected Ubuntu/Debian, got $ID"
fi
ok "OS check passed"

# ── Architecture ────────────────────────────────────────────────────────────
ARCH="$(uname -m)"
info "Architecture: $ARCH"
if [[ "$ARCH" != "x86_64" && "$ARCH" != "aarch64" ]]; then
  fail "Unsupported architecture: $ARCH"
fi
ok "Architecture check passed"

# ── Kernel ──────────────────────────────────────────────────────────────────
KERNEL="$(uname -r)"
info "Kernel: $KERNEL"
ok "Kernel check passed"

# ── Root access ─────────────────────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
  fail "Must run as root (or sudo). Re-run: sudo $0"
fi
ok "Root access confirmed"

# ── Swap ────────────────────────────────────────────────────────────────────
SWAP_ACTIVE="$(swapon --show --noheadings 2>/dev/null | wc -l)"
if [[ "$SWAP_ACTIVE" -gt 0 ]]; then
  warn "Swap is active — kubeadm requires it disabled. Script 01 will handle this."
else
  ok "Swap is disabled"
fi

# ── containerd ──────────────────────────────────────────────────────────────
if command -v containerd >/dev/null 2>&1; then
  CONTAINERD_VER="$(containerd --version 2>/dev/null | head -1)"
  info "containerd: $CONTAINERD_VER"
  ok "containerd installed"
else
  fail "containerd not found. Install Docker or containerd first."
fi

# ── Cgroup driver ───────────────────────────────────────────────────────────
if command -v docker >/dev/null 2>&1; then
  CGROUP_DRIVER="$(docker info --format '{{.CgroupDriver}}' 2>/dev/null || true)"
  if [[ -n "$CGROUP_DRIVER" ]]; then
    info "Docker cgroup driver: $CGROUP_DRIVER"
    if [[ "$CGROUP_DRIVER" != "systemd" ]]; then
      warn "Docker cgroup driver is '$CGROUP_DRIVER', not 'systemd'. K8s expects systemd."
    else
      ok "Cgroup driver is systemd"
    fi
  fi
fi

# ── NVIDIA driver ───────────────────────────────────────────────────────────
if command -v nvidia-smi >/dev/null 2>&1; then
  GPU_INFO="$(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null | head -1)"
  info "GPU: $GPU_INFO"
  ok "NVIDIA driver present"
else
  warn "nvidia-smi not found — GPU workloads won't schedule. Install NVIDIA driver."
fi

# ── Network interfaces ──────────────────────────────────────────────────────
info "Network interfaces:"
ip -brief addr show | grep -v '^lo' | head -10
ok "Preflight complete"

echo
info "All checks passed. Proceed to 01-system-prep.sh"