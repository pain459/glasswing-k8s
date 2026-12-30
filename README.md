# glasswing-k8s

Project Glasswing on Kubernetes — single-node kubeadm cluster on **pathfinder** (192.168.68.62).

## Contents

- `scripts/` — Reproducible, idempotent install scripts for the cluster
- `manifests/` — Kubernetes manifests for workloads (source of truth; **FluxCD syncs everything under here**)
- `helm/` — Bootstrap infra: Helm values + non-manifest source files (NOT synced by Flux — keep out of `manifests/`)
  - `helm/monitoring/loki-values.yaml` — Loki Helm values
  - `helm/homepage/config/` — Homepage config source; `scripts/gen-homepage-configmap.sh` compiles these into `manifests/homepage/homepage-configmap.yaml` (which Flux syncs)
  - `helm/homepage/icons/` — Local MDI icons; `scripts/gen-homepage-icons.sh` downloads icons referenced as `/icons/<name>.svg` in services.yaml and generates `manifests/homepage/homepage-icons-configmap.yaml`. Icons are served locally because homepage's `mdi-*` names fetch from a CDN **in the browser** (offline-hostile)
- `basic_ninfer/` — Standalone NInfer model runner (Docker Compose, runs alongside k8s)

## Install

```bash
sudo ./scripts/install.sh
```

See `scripts/README.md` for details, individual steps, and cluster config.

## Architecture

| Concern | Solution |
|---|---|
| Orchestration | kubeadm v1.37.4, single node `pathfinder`, Calico CNI |
| Service access | **NodePort** — `http://192.168.68.62:<port>` from anywhere on the LAN |
| Namespaces | `glasswing` (all app services), `monitoring`, infra in `kube-system`/`flux-system` |
| Secrets | Sealed Secrets (kubeseal → committed sealed YAML) — see `docs/secrets.md` for retrieval/rotation |
| Metrics/dashboards | kube-prometheus-stack (Grafana :30110, Prometheus :30111, Alertmanager :30112) |
| Logs | Loki + Promtail — query LogQL in Grafana (Explore → Loki) |
| Updates | **FluxCD GitOps** — push manifest changes to git; cluster converges automatically |

## Service access model

Every service is a NodePort service in the `glasswing` namespace:

| Service | NodePort | URL |
|---|---|---|
| uptime-kuma | 30100 | http://192.168.68.62:30100 |
| (next) | 30101 | ... |

Port registry: `30100+` for app services; `30110-30112` reserved for monitoring.
No DNS, no ingress required — kube-proxy serves NodePorts on the node IP directly.

## Update flow (GitOps)

1. Edit `manifests/<service>/<service>.yaml` (image tag, env, resources)
2. `git push`
3. Flux polls every 1m / reconciles every 5m → cluster converges
4. Verify: `flux get kustomizations` or watch the rollout

Bootstrap infra (monitoring, flux, traefik, ...) is installed by numbered scripts;
steady-state service changes are git-driven.

## NInfer model switching (single GPU)

Only one model is resident at a time. See `docs/ninfer-model-switch.md`.

```bash
make ninfer-list
make ninfer-status
make ninfer-switch MODEL=muse-glimmer-1.5-30b-iq3xxs
```

## Observability

- **Grafana**: http://192.168.68.62:30110 — admin password:
  `kubectl get secret grafana-admin-credentials -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d`
- **Prometheus**: http://192.168.68.62:30111 — all node/pod/kube-state metrics, 30d retention
- **Alertmanager**: http://192.168.68.62:30112
- **Logs**: Grafana → Explore → Loki datasource. All pod logs cluster-wide, indexed by
  namespace/pod/container labels.
- **Dashboards**: one provisioned page — **Kubernetes Overview** (Datadog-style single
  page: stat tiles, per-node CPU/memory, top pods, pod states). Source:
  `manifests/monitoring/grafana-k8s-overview.yaml` (ConfigMap, label `glasswing_dashboard`).
  The kps sidecar watches the dedicated key `glasswing_dashboard` (set via
  `grafana.sidecar.dashboards.label` in 12-install-monitoring.sh) — the 29 bundled
  kps dashboards carry `grafana_dashboard` and are excluded. (The kiwigrid sidecar
  ignores `LABEL_VALUE`, so a unique label KEY is what filters.)
  To add a dashboard: drop a ConfigMap labeled `glasswing_dashboard` into
  `manifests/monitoring/` and commit — Flux syncs it, the sidecar provisions it.