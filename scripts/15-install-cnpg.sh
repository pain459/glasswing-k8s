#!/usr/bin/env bash
# 15-install-cnpg.sh — Install CloudNativePG (CNCF Incubating) for the shared
# Glasswing PostgreSQL instance. Idempotent: skips/upgrade if already installed.
#
# Operator 1.31.0 / chart 0.30.0 — supports Kubernetes 1.35-1.37 (we run 1.37.4)
# and PostgreSQL 15-19. Shared Cluster + DatabaseRole + Database CRDs are
# Flux-managed under manifests/postgres/, NOT installed by this script.
#
# Prometheus: kps only scrapes PodMonitors in the `monitoring` namespace, so we
# create two here (operator :8080 and instance :9187). No extra Grafana dashboard
# is added — the project keeps a single "Kubernetes Overview" dashboard.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CNPG_CHART_VERSION="0.30.0"
OPERATOR_NS="cnpg-system"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ── 1. Chart repo ────────────────────────────────────────────────────────────
helm repo list 2>/dev/null | grep -q '^cnpg' || \
  helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update cnpg >/dev/null

# ── 2. Install / upgrade operator ────────────────────────────────────────────
if helm status cnpg -n "$OPERATOR_NS" >/dev/null 2>&1; then
  ok "cnpg release already exists (revision $(helm history cnpg -n "$OPERATOR_NS" -o json | jq -r '.[-1].revision' 2>/dev/null || echo '?'))"
  helm upgrade cnpg cnpg/cloudnative-pg \
    --version "$CNPG_CHART_VERSION" \
    -n "$OPERATOR_NS" \
    -f "$REPO_DIR/helm/cnpg/values.yaml" \
    --wait --timeout 5m
else
  info "Installing CloudNativePG operator chart ${CNPG_CHART_VERSION}..."
  helm install cnpg cnpg/cloudnative-pg \
    --version "$CNPG_CHART_VERSION" \
    --namespace "$OPERATOR_NS" --create-namespace \
    -f "$REPO_DIR/helm/cnpg/values.yaml" \
    --wait --timeout 5m
fi
ok "cnpg operator deployed"

kubectl rollout status deployment/cnpg-cloudnative-pg -n "$OPERATOR_NS" --timeout=180s

# ── 3. PodMonitors in monitoring namespace (kps scrape scope) ────────────────
kubectl apply -f - <<'EOF'
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: cnpg-operator
  namespace: monitoring
  labels:
    release: kps
spec:
  namespaceSelector:
    matchNames: [cnpg-system]
  selector:
    matchLabels:
      app.kubernetes.io/name: cloudnative-pg
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
---
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: cnpg-instances
  namespace: monitoring
  labels:
    release: kps
spec:
  namespaceSelector:
    matchNames: [glasswing]
  selector:
    matchLabels:
      cnpg.io/cluster: glasswing-postgres
      cnpg.io/podRole: instance
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
EOF
ok "PodMonitors created (cnpg-operator, cnpg-instances → kps Prometheus)"

# ── 4. Verify CRDs ───────────────────────────────────────────────────────────
kubectl get crds | grep 'postgresql.cnpg.io' | awk '{print "  "$1}'

echo
ok "CloudNativePG ready — create tenants with scripts/add-postgres-tenant.sh, or let Flux sync manifests/postgres/."
