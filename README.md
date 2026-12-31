# glasswing-k8s

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](https://github.com/the-shop/mitnc/blob/v1.1/LICENSE)

Project Glasswing on Kubernetes — single-node kubeadm cluster on **pathfinder** (192.168.68.62).

## Contents

- `docs/` — **Project documentation** (start here): [architecture](docs/architecture.md),
  [operations](docs/operations.md), [commands](docs/commands.md), [secrets](docs/secrets.md),
  [model switch](docs/ninfer-model-switch.md). Index: [docs/README.md](docs/README.md)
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
| Shared database | CloudNativePG 1.31.0 (`glasswing-postgres`, 2 instances, pg16 + pgvector, streaming replication, declarative `Database`/`DatabaseRole` CRDs) |
| Metrics/dashboards | kube-prometheus-stack (Grafana :30110, Prometheus :30111, Alertmanager :30112) |
| Logs | Loki + Promtail — query LogQL in Grafana (Explore → Loki) |
| Updates | **FluxCD GitOps** — push manifest changes to git; cluster converges automatically |

## Service access model

Every service is a NodePort service in the `glasswing` namespace. Full port
registry: [docs/README.md](docs/README.md#service-directory-nodeport-registry).
Service directory (browseable UI): **Homepage** `http://192.168.68.62:30101`.

Highlights: mcp-gateway `:30105` (MCP `/mcp` — **6 targets / 99 tools** — + LLM
`/v1` + UI `/ui`), open-notebook `:30103`/`:30104`, grafana `:30110`, codeintel
control-plane `:30119`. Next app port: **30126**. No DNS, no ingress required —
kube-proxy serves NodePorts on the node IP directly.

Gateway-only stacks (ClusterIP, no NodePort/UI): `browser-mcp` (:8931),
`embeddings` (TEI, :80), `dbhub` (:8080), `kubernetes-mcp` (:8080),
`flux-mcp` (:8080), `open-notebook-mcp` (:8000), `ninfer` (:8080). Dreaming runs
as a Dagu-scheduled Job (no service; Dagu UI `:30125`).

## Update flow (GitOps)

1. Edit `manifests/<service>/<service>.yaml` (image tag, env, resources)
2. `git push`
3. Flux polls every 1m / reconciles every 5m → cluster converges
4. Verify: `flux get kustomizations` or watch the rollout

Bootstrap infra (monitoring, flux, traefik, ...) is installed by numbered scripts;
steady-state service changes are git-driven.

## NInfer model switching (single GPU)

Only one model is resident at a time. See `docs/ninfer-model-switch.md`.

## Shared PostgreSQL (CloudNativePG)

One shared Postgres cluster serves all Glasswing tenants (currently `agentgateway`
request logs/analytics). **Going forward, any system needing PostgreSQL uses this
cluster — no per-stack Postgres deployments.** Operator installed by `scripts/15-install-cnpg.sh`
(Helm chart `cnpg/cloudnative-pg` 0.30.0 in `cnpg-system`); cluster and tenants
are Flux-managed under `manifests/postgres/`.

- Endpoints (ClusterIP only, no NodePort):
  - `glasswing-postgres-rw.glasswing.svc:5432` — primary (writes)
  - `glasswing-postgres-ro.glasswing.svc:5432` — replicas (reads)
- `instances: 2` gives async streaming replication + automatic pod failover on
  the single node (`affinity.podAntiAffinityType: preferred` co-locates them).
  Node-level HA requires a 2nd node, then set `podAntiAffinityType: required`.
- Image `16.16-standard-trixie` ships `pgvector`, `pgaudit`, failover slots.
- Add a tenant database + role in one step:
  `./scripts/add-postgres-tenant.sh <db-name> [role-name]`
  → creates a SealedSecret (`<db>-secrets`, key `password`) plus `DatabaseRole`
  and `Database` CRDs. Commit + push → Flux provisions them.
- Daily `pg_dump -Fc` backups at 03:15 UTC into PVC `postgres-backups`,
  7-day retention (`CronJob/postgres-backup`). Trigger manually:
  `kubectl create job --from=cronjob/postgres-backup postgres-backup-manual -n glasswing`.
- `config.database.url` in agentgateway is applied at startup only — after
  changing it, run `kubectl rollout restart deployment/mcp-gateway -n glasswing`.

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

## License

[MITNC-1.1](https://github.com/the-shop/mitnc/blob/v1.1/LICENSE) — MIT + No Capture:
MIT-style rights (use, modify, distribute, sell) with text-and-data-mining rights
reserved against AI labs that capture public knowledge and then restrict public
research. Source-available (shown as `Other` on GitHub), not OSI open source.
See [LICENSE](LICENSE).