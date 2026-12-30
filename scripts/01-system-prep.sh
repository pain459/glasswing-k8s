#!/usr/bin/env bash
# 01-system-prep.sh — Prepare the host for Kubernetes.
# Idempotent: safe to re-run.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
require_root

info "Preparing system for Kubernetes..."

# ── 1. Disable swap ─────────────────────────────────────────────────────────
if [[ -f /etc/fstab ]] && grep -q 'swap' /etc/fstab; then
  info "Commenting out swap entries in /etc/fstab..."
  sed -i.bak '/\bswap\b/s/^/#/' /etc/fstab
  ok "Swap commented out in /etc/fstab"
fi

if swapon --show --noheadings 2>/dev/null | grep -q .; then
  info "Disabling active swap..."
  swapoff -a
  ok "Swap disabled"
else
  ok "Swap already disabled"
fi

# ── 2. Kernel modules ──────────────────────────────────────────────────────
MODULES_FILE="/etc/modules-load.d/k8s.conf"
if [[ ! -f "$MODULES_FILE" ]]; then
  info "Creating $MODULES_FILE"
  cat > "$MODULES_FILE" <<'EOF'
overlay
br_netfilter
EOF
  ok "Module config created"
fi

for mod in overlay br_netfilter; do
  if lsmod | grep "^${mod}" >/dev/null 2>&1; then
    ok "Module $mod already loaded"
  else
    info "Loading module $mod..."
    modprobe "$mod"
    ok "Module $mod loaded"
  fi
done

# ── 3. Sysctl parameters ───────────────────────────────────────────────────
SYSCTL_FILE="/etc/sysctl.d/k8s.conf"
cat > "$SYSCTL_FILE" <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
# inotify: default max_user_instances=128 is too low for a node running many
# pods that watch files (e.g. DBHub's config hot-reload watcher hit EMFILE at
# 128). Raise so every inotify-using workload gets an instance.
fs.inotify.max_user_instances      = 8192
fs.inotify.max_user_watches        = 524288
EOF
ok "Sysctl config written to $SYSCTL_FILE"

sysctl --system >/dev/null 2>&1
ok "Sysctl parameters applied"

# ── 4. Enable containerd CRI plugin ─────────────────────────────────────────
# Docker's containerd ships with disabled_plugins = ["cri"].
# kubelet needs the CRI plugin enabled.
CONTAINERD_CONFIG="/etc/containerd/config.toml"
if [[ -f "$CONTAINERD_CONFIG" ]]; then
  if grep -q 'disabled_plugins.*=.*\["cri"\]' "$CONTAINERD_CONFIG"; then
    info "Enabling containerd CRI plugin..."
    # Remove the cri entry from disabled_plugins
    sed -i 's/disabled_plugins = \["cri"\]/disabled_plugins = []/' "$CONTAINERD_CONFIG"
    # If the line was already empty, just ensure it's set
    if ! grep -q 'disabled_plugins' "$CONTAINERD_CONFIG"; then
      sed -i '/^#root/i disabled_plugins = []' "$CONTAINERD_CONFIG"
    fi
    ok "CRI plugin enabled in containerd config"
  elif grep -q 'disabled_plugins.*=.*\[\]' "$CONTAINERD_CONFIG"; then
    ok "CRI plugin already enabled"
  else
    info "Adding disabled_plugins = [] to containerd config..."
    sed -i '/^#root/i disabled_plugins = []' "$CONTAINERD_CONFIG"
    ok "CRI plugin enabled"
  fi

  # Restart containerd to pick up the change
  info "Restarting containerd..."
  systemctl restart containerd
  sleep 3
  if systemctl is-active --quiet containerd; then
    ok "containerd restarted"
  else
    fail "containerd failed to restart"
  fi
fi

# ── 5. Verify ───────────────────────────────────────────────────────────────
info "Verifying..."
[[ "$(sysctl -n net.bridge.bridge-nf-call-iptables)" == "1" ]] || fail "bridge-nf-call-iptables not set"
[[ "$(sysctl -n net.ipv4.ip_forward)" == "1" ]] || fail "ip_forward not set"
lsmod | grep "^br_netfilter" >/dev/null 2>&1 || fail "br_netfilter not loaded"
lsmod | grep "^overlay" >/dev/null 2>&1 || fail "overlay not loaded"
ok "All kernel parameters verified"

echo
ok "System preparation complete. Proceed to 02-install-k8s.sh"