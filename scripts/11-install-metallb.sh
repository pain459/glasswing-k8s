#!/usr/bin/env bash
# 11-install-metallb.sh — Install MetalLB for bare-metal LoadBalancer support.
# Idempotent: skips if already installed.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

METALLB_VERSION="v0.16.2"
# L2 mode: ARP-based, no BGP router needed. Perfect for single-node LAN.
# Reserve a small pool of IPs for LoadBalancer services.
METALLB_IP_RANGE="192.168.68.200-192.168.68.254"

info "Installing MetalLB (${METALLB_VERSION})..."

# ── 1. Skip if already installed ────────────────────────────────────────────
if kubectl get namespace metallb-system >/dev/null 2>&1; then
  ok "MetalLB namespace already exists"
else
  # ── 2. Install MetalLB ───────────────────────────────────────────────────
  info "Applying MetalLB manifests..."
  kubectl apply -f "https://raw.githubusercontent.com/metallb/metallb/${METALLB_VERSION}/config/manifests/metallb-native.yaml"
  ok "MetalLB manifests applied"

  # Wait for pods
  info "Waiting for MetalLB pods..."
  wait_for "MetalLB controller" 120 \
    kubectl get deployment -n metallb-system controller -o jsonpath='{.status.readyReplicas}' 2>/dev/null
  wait_for "MetalLB speaker" 120 \
    kubectl get daemonset -n metallb-system speaker -o jsonpath='{.status.numberReady}' 2>/dev/null
fi

# ── 3. Configure IP pool ────────────────────────────────────────────────────
# Skip if IPAddressPool already exists
if kubectl get ipaddresspool -n metallb-system default >/dev/null 2>&1; then
  ok "IPAddressPool 'default' already exists"
else
  info "Creating IPAddressPool (${METALLB_IP_RANGE})..."
  kubectl apply -f - <<EOF
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: default
  namespace: metallb-system
spec:
  addresses:
    - ${METALLB_IP_RANGE}
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: default
  namespace: metallb-system
spec:
  ipAddressPools:
    - default
EOF
  ok "IPAddressPool + L2Advertisement created"
fi

# ── 4. Switch Traefik to LoadBalancer ───────────────────────────────────────
if kubectl get svc traefik -n kube-system -o jsonpath='{.spec.type}' 2>/dev/null | grep -q LoadBalancer; then
  ok "Traefik already LoadBalancer type"
else
  info "Switching Traefik to LoadBalancer..."
  kubectl patch svc traefik -n kube-system -p '{"spec":{"type":"LoadBalancer"}}'
  sleep 5
  ok "Traefik switched to LoadBalancer"
fi

# ── 5. Add IPs to host interface (fallback for ARP issues) ──────────────────
# MetalLB's L2 mode uses ARP to announce IPs, but some networks/switches
# may not forward ARP properly. Adding the IPs directly to the interface
# ensures they're always reachable.
info "Adding MetalLB IPs to host interface..."
METALLB_IP_ADD_SCRIPT="/usr/local/bin/metallb-ip-add.sh"
cat > "$METALLB_IP_ADD_SCRIPT" <<'SCRIPT'
#!/bin/bash
# Add MetalLB LoadBalancer IPs to enp6s0 (idempotent)
for ip in 192.168.68.240 192.168.68.241 192.168.68.242; do
  /usr/sbin/ip addr add "${ip}/32" dev enp6s0 2>/dev/null || true
done
SCRIPT
chmod +x "$METALLB_IP_ADD_SCRIPT"

# Create systemd service for persistence
cat > /etc/systemd/system/metallb-ip.service <<'UNIT'
[Unit]
Description=Add MetalLB LoadBalancer IPs to enp6s0
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/metallb-ip-add.sh

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable metallb-ip.service
systemctl start metallb-ip.service
ok "MetalLB IPs added to enp6s0 (persistent via systemd)"

# ── 6. Add DNS entry for Traefik ingress ────────────────────────────────────
# Add uptime.glasswing.local to /etc/hosts so the server can resolve it
if ! grep -q "uptime.glasswing.local" /etc/hosts; then
  info "Adding DNS entry for uptime.glasswing.local..."
  echo "${TRAEFIK_IP:-192.168.68.240} uptime.glasswing.local" >> /etc/hosts
  ok "DNS entry added"
else
  ok "DNS entry already exists"
fi

# ── 7. Verify ───────────────────────────────────────────────────────────────
kubectl get pods -n metallb-system
kubectl get ipaddresspool -n metallb-system
TRAEFIK_IP="$(kubectl get svc traefik -n kube-system -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || echo 'pending')"
ok "MetalLB ready — LoadBalancer services will get IPs from ${METALLB_IP_RANGE}"
ok "Traefik external IP: ${TRAEFIK_IP}"

echo
info "Access services via: http://${TRAEFIK_IP} (with Host header or DNS)"
info "Add to /etc/hosts on LAN clients: ${TRAEFIK_IP}  uptime.glasswing.local"