#!/usr/bin/env bash
# install.sh — Run the full Kubernetes install from start to finish.
# Usage: sudo ./scripts/install.sh [--skip-preflight]
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SKIP_PREFLIGHT=false
for arg in "$@"; do
  case "$arg" in
    --skip-preflight) SKIP_PREFLIGHT=true ;;
    --help|-h)
      echo "Usage: sudo ./scripts/install.sh [--skip-preflight]"
      echo ""
      echo "Runs the full Kubernetes install:"
      echo "  00-preflight.sh          Verify host prerequisites"
      echo "  01-system-prep.sh        Disable swap, load modules, set sysctl"
      echo "  02-install-k8s.sh        Install kubeadm, kubelet, kubectl"
      echo "  03-init-cluster.sh       Initialize single-node control plane"
      echo "  04-install-calico.sh     Install Calico CNI"
      echo "  05-install-traefik.sh    Install Traefik ingress"
      echo "  06-install-gpu.sh        Install NVIDIA device plugin"
      echo "  07-install-observability.sh  Install metrics-server"
      echo "  08-install-storage.sh    Install local-path-provisioner"
      echo "  12-install-monitoring.sh Install Prometheus + Grafana + Loki"
      echo "  13-install-flux.sh       Install FluxCD (GitOps)"
      echo "  09-verify.sh             End-to-end verification"
      exit 0
      ;;
    *) fail "Unknown argument: $arg" ;;
  esac
done

info "═══════════════════════════════════════════════════════════"
info "  glasswing-k8s — Kubernetes install"
info "  Target: ${CONTROL_PLANE_ENDPOINT}"
info "  Version: ${K8S_PATCH}"
info "  CNI: Calico ${CALICO_VERSION}"
info "  Ingress: Traefik ${TRAEFIK_VERSION}"
info "═══════════════════════════════════════════════════════════"
echo

STEPS=(
  00-preflight.sh
  01-system-prep.sh
  02-install-k8s.sh
  03-init-cluster.sh
  04-install-calico.sh
  05-install-traefik.sh
  06-install-gpu.sh
  07-install-observability.sh
  08-install-storage.sh
  12-install-monitoring.sh
  13-install-flux.sh
  09-verify.sh
)

if $SKIP_PREFLIGHT; then
  STEPS=("${STEPS[@]:1}")
  warn "Skipping preflight (--skip-preflight)"
fi

for step in "${STEPS[@]}"; do
  echo
  info "──────────────────────────────────────────────────────────"
  info "  Running: $step"
  info "──────────────────────────────────────────────────────────"
  bash "$SCRIPTS_DIR/$step"
done

echo
info "═══════════════════════════════════════════════════════════"
ok "  Kubernetes install complete!"
info "═══════════════════════════════════════════════════════════"