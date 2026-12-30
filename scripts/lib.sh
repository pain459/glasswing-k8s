#!/usr/bin/env bash
# Shared helpers for glasswing-k8s install scripts.
# Source this file; do not execute directly.

set -Eeuo pipefail

# ── Colors ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

info()  { echo -e "${BLUE}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
fail()  { echo -e "${RED}[FAIL]${NC} $*" >&2; exit 1; }

# ── Config ──────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MANIFEST_DIR="$REPO_DIR/manifests"

# Kubernetes version — pinned for reproducibility
K8S_MINOR="v1.37"
K8S_PATCH="1.37.4"
K8S_REPO="https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/"

# Cluster networking
POD_CIDR="10.42.0.0/16"
SVC_CIDR="10.96.0.0/12"
CONTROL_PLANE_ENDPOINT="192.168.68.62"

# CNI
CALICO_VERSION="v3.28.0"
CALICO_MANIFEST="https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests/calico.yaml"

# Traefik (built into k8s via Helm chart)
TRAEFIK_VERSION="27.0.0"

# NVIDIA device plugin
NVIDIA_PLUGIN_VERSION="v0.14.5"
NVIDIA_PLUGIN_MANIFEST="https://raw.githubusercontent.com/NVIDIA/k8s-device-plugin/${NVIDIA_PLUGIN_VERSION}/deployments/static/nvidia-device-plugin.yml"

# Metrics server
METRICS_SERVER_VERSION="0.7.2"

# Local path provisioner
LOCAL_PATH_PROVISIONER_VERSION="0.0.22"

# ── Helpers ─────────────────────────────────────────────────────────────────
require_root() {
  if [[ $EUID -ne 0 ]]; then
    fail "This script must be run as root (or with sudo)."
  fi
}

require_cmd() {
  local cmd="$1"
  command -v "$cmd" >/dev/null 2>&1 || fail "Required command '$cmd' not found. Install it first."
}

check_port() {
  local port="$1"
  if ss -tlnp | grep -q ":${port} "; then
    warn "Port $port is already in use."
    return 1
  fi
  return 0
}

wait_for() {
  local desc="$1" timeout="$2"; shift 2
  local elapsed=0
  until "$@" >/dev/null 2>&1; do
    sleep 2
    elapsed=$((elapsed + 2))
    if (( elapsed >= timeout )); then
      fail "$desc timed out after ${timeout}s"
    fi
    printf '.'
  done
  echo
  ok "$desc"
}

setup_kubeconfig() {
  local kubeconfig="/etc/kubernetes/admin.conf"
  if [[ ! -f "$kubeconfig" ]]; then
    fail "admin.conf not found at $kubeconfig"
  fi

  # For root
  export KUBECONFIG="$kubeconfig"
  mkdir -p "$HOME/.kube"
  cp -f "$kubeconfig" "$HOME/.kube/config"
  chown "$(id -u):$(id -g)" "$HOME/.kube/config" 2>/dev/null || true
  ok "kubeconfig set for root"

  # For the invoking user (if different from root)
  local real_user="${SUDO_USER:-$(logname 2>/dev/null || true)}"
  if [[ -n "$real_user" && "$real_user" != "root" ]]; then
    local real_home
    real_home="$(getent passwd "$real_user" | cut -d: -f6)"
    if [[ -n "$real_home" ]]; then
      mkdir -p "$real_home/.kube"
      cp -f "$kubeconfig" "$real_home/.kube/config"
      chown "$real_user:" "$real_home/.kube/config"
      ok "kubeconfig set for $real_user"
    fi
  fi
}

verify_gpu() {
  local gpu_count
  gpu_count="$(kubectl get nodes -o jsonpath='{.items[0].status.capacity.nvidia\.com/gpu}' 2>/dev/null || echo 0)"
  if [[ "$gpu_count" -gt 0 ]]; then
    ok "GPU capacity: $gpu_count"
  else
    warn "No GPU capacity detected — check NVIDIA device plugin logs"
  fi
}