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
  if lsmod | grep -q "^${mod}"; then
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
EOF
ok "Sysctl config written to $SYSCTL_FILE"

sysctl --system >/dev/null 2>&1
ok "Sysctl parameters applied"

# ── 4. Verify ───────────────────────────────────────────────────────────────
info "Verifying..."
[[ "$(sysctl -n net.bridge.bridge-nf-call-iptables)" == "1" ]] || fail "bridge-nf-call-iptables not set"
[[ "$(sysctl -n net.ipv4.ip_forward)" == "1" ]] || fail "ip_forward not set"
lsmod | grep -q br_netfilter || fail "br_netfilter not loaded"
lsmod | grep -q overlay || fail "overlay not loaded"
ok "All kernel parameters verified"

echo
ok "System preparation complete. Proceed to 02-install-k8s.sh"