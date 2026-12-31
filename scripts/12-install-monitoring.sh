#!/usr/bin/env bash
# 12-install-monitoring.sh — Install kube-prometheus-stack (metrics + dashboards)
# and Loki + Promtail (log aggregation). Grafana is the single UI for both.
# Idempotent: skips installs that already exist.
#
# Access (NodePort on the node IP):
#   Grafana      : http://192.168.68.62:30110
#   Prometheus   : http://192.168.68.62:30111
#   Alertmanager : http://192.168.68.62:30112
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

KPS_VERSION="96.13.1"        # kube-prometheus-stack chart (Prometheus v0.96.0)
LOKI_VERSION="7.8.0"         # grafana/loki chart (Loki 3.6.21)
PROMTAIL_VERSION="6.17.1"    # grafana/promtail chart
# Grafana panel plugin: honeycomb status boards (one hexagon per metric series).
# Grafana 13 native preinstall (GF_PLUGINS_PREINSTALL_SYNC); pin syntax is
# <pluginID>@<version>. Needs egress to grafana.com at container startup.
GRAFANA_PLUGINS="grafana-polystat-panel@2.1.16"

MONITORING_NS="monitoring"
GRAFANA_NODEPORT=30110
PROMETHEUS_NODEPORT=30111
ALERTMANAGER_NODEPORT=30112

info "Installing observability stack..."

# ── 0. Add Helm repos ───────────────────────────────────────────────────────
helm repo list 2>/dev/null | grep -q prometheus-community || {
  helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
  helm repo update
}
helm repo list 2>/dev/null | grep -q grafana || {
  helm repo add grafana https://grafana.github.io/helm-charts
  helm repo update
}

# ── 1. Grafana admin credentials (SealedSecret) ─────────────────────────────
# Sealed once, committed to the repo. Regenerate by deleting the sealed secret.
SEALED_ADMIN="manifests/monitoring/grafana-admin-sealed.yaml"
if kubectl get secret grafana-admin-credentials -n "$MONITORING_NS" >/dev/null 2>&1; then
  ok "Grafana admin secret already exists"
elif [[ -f "$MANIFEST_DIR/monitoring/grafana-admin-sealed.yaml" ]]; then
  kubectl apply -f "$MANIFEST_DIR/monitoring/grafana-admin-sealed.yaml"
  ok "Sealed Grafana admin secret applied"
else
  info "Generating Grafana admin password + sealing..."
  kubectl get namespace "$MONITORING_NS" >/dev/null 2>&1 || kubectl create namespace "$MONITORING_NS"
  GRAFANA_ADMIN_PASSWORD="$(openssl rand -base64 24)"
  kubectl create secret generic grafana-admin-credentials -n "$MONITORING_NS" \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$GRAFANA_ADMIN_PASSWORD" \
    --dry-run=client -o yaml \
    | kubeseal --controller-name=sealed-secrets --controller-namespace=kube-system --format yaml \
    > "$MANIFEST_DIR/monitoring/grafana-admin-sealed.yaml"
  kubectl apply -f "$MANIFEST_DIR/monitoring/grafana-admin-sealed.yaml"
  ok "Grafana admin credentials sealed (commit the sealed file to the repo)"
  echo "  NOTE: commit manifests/monitoring/grafana-admin-sealed.yaml"
fi

# ── 2. kube-prometheus-stack (Prometheus + Grafana + Alertmanager) ──────────
if helm status kps -n "$MONITORING_NS" >/dev/null 2>&1; then
  ok "kube-prometheus-stack already installed"
else
  info "Installing kube-prometheus-stack ${KPS_VERSION}..."
  helm install kps prometheus-community/kube-prometheus-stack \
    --version "$KPS_VERSION" \
    --namespace "$MONITORING_NS" \
    --create-namespace \
    --set grafana.service.type=NodePort \
    --set grafana.service.nodePort="$GRAFANA_NODEPORT" \
    --set grafana.admin.existingSecret=grafana-admin-credentials \
    --set grafana.adminPasswordKey=admin-password \
    --set grafana.sidecar.dashboards.label=glasswing_dashboard \
    --set grafana.sidecar.dashboards.labelValue=glasswing \
    --set grafana.defaultDashboardsEnabled=false \
    --set-string "grafana.env.GF_PLUGINS_PREINSTALL_SYNC=$GRAFANA_PLUGINS" \
    --set prometheus.service.type=NodePort \
    --set prometheus.service.nodePort="$PROMETHEUS_NODEPORT" \
    --set prometheus.prometheusSpec.retention=30d \
    --set prometheus.prometheusSpec.storageSpec.volumeClaimTemplate.spec.storageClassName=local-path \
    --set prometheus.prometheusSpec.storageSpec.volumeClaimTemplate.spec.resources.requests.storage=50Gi \
    --set alertmanager.service.type=NodePort \
    --set alertmanager.service.nodePort="$ALERTMANAGER_NODEPORT" \
    --set alertmanager.alertmanagerSpec.storage.volumeClaimTemplate.spec.storageClassName=local-path \
    --set alertmanager.alertmanagerSpec.storage.volumeClaimTemplate.spec.resources.requests.storage=1Gi \
    --wait --timeout 10m
  ok "kube-prometheus-stack installed"
fi

# ── 2b. Grafana plugins on an EXISTING kps release (idempotent) ─────────────
# Adds GF_PLUGINS_PREINSTALL_SYNC to the running release without redoing the
# install. Rewrites user values via a values file so a stale legacy
# GF_INSTALL_PLUGINS key can be dropped cleanly (helm --set null would render
# the literal string "<nil>" into the pod env and crash-loop grafana).
if helm status kps -n "$MONITORING_NS" >/dev/null 2>&1; then
  CUR="$(helm get values kps -n "$MONITORING_NS" -o jsonpath='{.grafana.env.GF_PLUGINS_PREINSTALL_SYNC}' 2>/dev/null || true)"
  if [[ "$CUR" == *"grafana-polystat-panel"* ]]; then
    ok "Grafana plugins already configured ($CUR)"
  else
    info "Setting GF_PLUGINS_PREINSTALL_SYNC=$GRAFANA_PLUGINS on kps..."
    VALUES_FILE="$(mktemp)"
    helm get values kps -n "$MONITORING_NS" -o yaml > "$VALUES_FILE"
    sed -i '/GF_INSTALL_PLUGINS:/d' "$VALUES_FILE"
    helm upgrade kps prometheus-community/kube-prometheus-stack \
      --version "$KPS_VERSION" \
      --namespace "$MONITORING_NS" \
      -f "$VALUES_FILE" \
      --force \
      --wait --timeout 5m
    rm -f "$VALUES_FILE"
    ok "GF_PLUGINS_PREINSTALL_SYNC set — grafana restarts and installs the plugin(s)"
  fi
fi

# ── 3. Loki datasource for Grafana ──────────────────────────────────────────
kubectl apply -f "$MANIFEST_DIR/monitoring/loki-datasource.yaml"
ok "Loki datasource manifest applied (picked up by Grafana sidecar)"

# ── 4. Loki (log storage) ───────────────────────────────────────────────────
if helm status loki -n "$MONITORING_NS" >/dev/null 2>&1; then
  ok "Loki already installed"
else
  info "Installing Loki ${LOKI_VERSION} (single binary, filesystem storage)..."
  helm install loki grafana/loki \
    --version "$LOKI_VERSION" \
    --namespace "$MONITORING_NS" \
    -f "$REPO_DIR/helm/monitoring/loki-values.yaml" \
    --wait --timeout 5m
  ok "Loki installed"
fi

# ── 5. Promtail (log collection from all pods) ──────────────────────────────
if helm status promtail -n "$MONITORING_NS" >/dev/null 2>&1; then
  ok "Promtail already installed"
else
  info "Installing Promtail ${PROMTAIL_VERSION}..."
  helm install promtail grafana/promtail \
    --version "$PROMTAIL_VERSION" \
    --namespace "$MONITORING_NS" \
    --set config.clients[0].url=http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/push \
    --wait --timeout 5m
  ok "Promtail installed"
fi

# ── 6. Verify ───────────────────────────────────────────────────────────────
kubectl get pods -n "$MONITORING_NS"

echo
ok "Observability stack ready!"
echo "  Grafana      : http://${CONTROL_PLANE_ENDPOINT}:${GRAFANA_NODEPORT}  (admin / secret: grafana-admin-credentials)"
echo "  Prometheus   : http://${CONTROL_PLANE_ENDPOINT}:${PROMETHEUS_NODEPORT}"
echo "  Alertmanager : http://${CONTROL_PLANE_ENDPOINT}:${ALERTMANAGER_NODEPORT}"
echo "  Logs         : query LogQL in Grafana (Explore → Loki datasource)"
echo
echo "  Grafana password: kubectl get secret grafana-admin-credentials -n ${MONITORING_NS} -o jsonpath='{.data.admin-password}' | base64 -d"