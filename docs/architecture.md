# Architecture

glasswing-k8s runs Project Glasswing on a single-node Kubernetes cluster with
GitOps, observability, an LLM/MCP gateway, and a shared PostgreSQL. This doc is
the full architectural reference.

## Cluster

| Concern | Value |
|---|---|
| Host | `pathfinder` — Ubuntu 26.04, LAN `192.168.68.62/22` (enp6s0), RTX 4090, 128GB RAM |
| Orchestration | kubeadm **v1.37.4**, single-node control plane |
| CRI | containerd 2.4.3 (k8s uses containerd; Docker 29.10.2 coexists as a build tool only) |
| CNI | Calico **3.28.0** (pod networking + network policy) |
| Ingress | Traefik **27.0.0** (NodePort 32160 webnode / 32504 websecurenode) |
| Pod CIDR | `10.42.0.0/16` |
| Service CIDR | `10.96.0.0/12` |
| Storage | local-path-provisioner 0.0.22 (default StorageClass, Delete policy, WaitForFirstConsumer) |
| GPU | `nvidia.com/gpu` allocatable = 1 (NVIDIA device plugin 0.20.2) — RTX 4090 |
| Control plane endpoint | `192.168.68.62` |

> **Coexistence with Docker Compose:** the legacy Glasswing stacks (~53 compose
> services at `/home/ravik/src_git/project_glasswing/stacks/`) keep running
> alongside k8s. k8s pods use containerd directly (no runtime conflict); pod CIDR
> (`10.42.0.0/16`) doesn't overlap the glasswing Docker bridge (`10.89.0.0/24`);
> k8s NodePorts use a different range (30100+) to avoid host-port conflicts.

## GitOps (source of truth)

**FluxCD 2.10.2**: a `GitRepository` + `Kustomization "glasswing"` (in `flux-system`)
reconciles `manifests/` from `origin/main` (poll 1m, reconcile 5m, prune=true).

- **`manifests/` = Flux-synced k8s manifests** — the source of truth. Flux
  re-applies COMMITTED manifests every reconcile, so uncommitted cluster edits get
  overwritten. There is **no `kustomization.yaml`** — Flux's kustomize builds an
  implicit kustomization that includes every `manifests/**/*.yaml` (subdir
  manifests auto-include).
- **`helm/` = bootstrap infra** — Helm values + non-manifest source files
  (monitoring values). NOT Flux-synced.
- **Bootstrap infra** = numbered idempotent scripts (`scripts/00-preflight` …
  `13-install-flux`, driven by `scripts/install.sh`, shared config in
  `scripts/lib.sh`). Helm-managed releases (kps, loki, promtail, traefik,
  sealed-secrets, nvidia-device-plugin, cnpg, headlamp) are installed by these
  scripts, NOT by Flux.
- **Steady-state service changes** = git-driven (edit `manifests/` → commit →
  push → Flux converges).

## Namespaces

| Namespace | Contents |
|---|---|
| `glasswing` | All app services (workloads, MCP servers, gateway, postgres, seaweedfs, ninfer) |
| `monitoring` | kube-prometheus-stack, Loki, Promtail |
| `flux-system` | FluxCD GitRepository + Kustomization |
| `kube-system` | sealed-secrets controller, Calico, Traefik, nvidia-device-plugin |
| `cnpg-system` | CloudNativePG operator |

## Access model

**NodePort only** — no DNS/ingress (rejected as unsustainable for ~100 services).
kube-proxy serves NodePorts on the node IP (`192.168.68.62`). The full port
registry is in [README.md](README.md). **Homarr `:30101`** = the service
directory (dashboard; board state in the `homarr-appdata` PVC).

Monitoring reserves 30110-30112 (grafana/prometheus/alertmanager). Headlamp
`:30118` is HELM-managed (not Flux). **Next app port: 30133.**

Gateway-only stacks (ClusterIP, no NodePort/UI): browser-mcp `:8931`, embeddings
`:80`, dbhub `:8080`, kubernetes-mcp `:8080`, flux-mcp `:8080`, open-notebook-mcp
`:8000`, ninfer `:8080` (accessed via the gateway), **hindsight `:8888`** (agent
memory engine — native MCP `/mcp`; reuses CNPG Postgres + TEI embeddings +
agentgateway LLM; replaces open-notebook once migrated), dreaming (windmill-scheduled
Job — windmill cron trigger `f/automation/six-hourly-dreaming`; no service).

## Observability

**kube-prometheus-stack 96.13.1** (Helm, `monitoring` ns):
- **Grafana** `:30110` — ONE provisioned dashboard "Kubernetes Overview"
  (uid `glasswing-k8s-overview`, 14 panels). The kiwigrid sidecar (2.20.1) watches
  label key `glasswing_dashboard`; `defaultDashboardsEnabled=false` removes the 29
  bundled kps dashboards. Admin creds: SealedSecret `grafana-admin-credentials`.
- **Prometheus** `:30111` (30d retention).
- **Alertmanager** `:30112`.

**Loki 7.8.0** SingleBinary (filesystem, `auth_enabled=false`, replication=1) +
**Promtail 6.17.1** (cluster-wide log collection). Logs carry component labels.

**codeintel observability** (attach mode — reuses the kps stack, no separate
observability stack): 3 PodMonitors (rendered from the codeintel chart) labeled
`release=kps` (the Prometheus CR `podMonitorSelector`); job-exporter reads
`POSTGRES_DSN`. A dedicated codeintel Grafana dashboard (uid `glasswing-codeintel`,
15 panels) is sidecar-provisioned via the `glasswing_dashboard` label
(`manifests/monitoring/grafana-codeintel.yaml`). Dashboards = cluster wiring (live
in glasswing-k8s, NOT the codeintel chart).

## Secrets model

**SealedSecrets** (kubeseal 0.41.2, controller in `kube-system`). Git holds sealed
YAML only; the cluster Secret is the runtime source of truth; plaintext is
retrieved via `kubectl get secret | base64 -d`. Full runbook:
[secrets.md](secrets.md).

Inventory (keys only): `grafana-admin-credentials` (monitoring),
`open-notebook-secrets`, `mcp-gateway-secrets`, `jupyterlab-secrets`,
`open-webui-secrets`, `stirling-pdf-secrets`, `enigma-secrets`,
`ninfer-secrets`, `agentgateway-db-secrets`, `glasswing-postgres-superuser`,
`codeintel-secrets`, `codeintel-git-secret`, `seaweedfs-s3-secrets`.

## MCP + LLM gateway

**agentgateway v1.9.0** (Linux Foundation, standalone mode) — ONE gateway serves
BOTH MCP and LLM. Config = a ConfigMap (GitOps); `SESSION_KEY` sealed;
`failureMode: failOpen`.

### MCP (`:30105/mcp`)

Virtual-MCP multiplexing federates targets behind ONE endpoint. Tool names are
**prefixed per target** when there are multiple targets. UI + Tool Playground at
`:30105/ui`. **Six registered targets (99 tools):**

| Target | Tools | Prefix | Backend |
|---|---|---|---|
| `open-notebook` | 33 | `open-notebook_*` | open-notebook-mcp bridge `:8000/mcp` |
| `codeintel` | 7 | `codeintel_*` | codeintel-mcp `:8000/mcp` |
| `browser` | 31 | `browser_*` | Playwright MCP `:8931/mcp` |
| `dbhub` | 2 | `dbhub_*` | DBHub `:8080/mcp` |
| `kubernetes` | 14 | `kubernetes_*` | kubernetes-mcp-server `:8080/mcp` |
| `flux` | 12 | `flux_*` | flux-mcp `:8080/mcp` |

- **open-notebook** — long-term memory (session history, decisions, fixes, code
  maps). Backend: open-notebook-mcp bridge → open-notebook API (`:5055`).
- **codeintel** — code intelligence (tree-sitter symbol index + Zoekt content
  search over registered repos). Tools: `find_symbol`, `find_references`,
  `get_definition`, `search_code`, `list_repos`, `job_status`, `git_log`.
- **browser** — Playwright MCP (accessibility-tree automation + `--caps=vision`
  coordinate tools + screenshots for the vision-enabled resident model).
- **dbhub** — SQL against the shared Postgres (codeintel symbol-index DB;
  read-only). Tools: `execute_sql`, `search_objects`.
- **kubernetes** — cluster inspection (read-only: `view` role + `read_only` +
  Secret denied). Tools: `pods_list`, `pods_log`, `events_list`, `nodes_top`,
  `resources_get`, …
- **flux** — live Flux CD troubleshooting (flux-operator-mcp v0.66.0; read-only:
  `--read-only` + `view` role + a CRD-read binding; secret values masked). Tools:
  `get_flux_instance`, `get_kubernetes_resources`, `trace_kubernetes_resource`,
  `diff_kubernetes_manifest`, `search_flux_docs`, … Powers the `gitops-cluster-debug`
  agent skill and serves the gitops skills as MCP resources (`skill://` URIs).

> **GOTCHA:** agentgateway loads config at **startup** — adding a gateway target
> needs `kubectl rollout restart deploy/mcp-gateway` (a ConfigMap edit alone is
> not hot-reloaded).
> **GOTCHA:** the gateway Service is NodePort (port 3000, nodePort 30105). Pods
> reach it via ClusterIP `mcp-gateway:3000`, NOT NodePort `:30105` (host-only;
> `:30105` on the ClusterIP times out).

### LLM (`:30105/v1`)

A top-level `llm` section exposes a unified OpenAI-compatible API fronting the
resident NInfer model (single GPU). Only the **resident** model is loaded (single
RTX 4090); registered models:
- `qwen4-35b-a3b-gsq-iq3xxs-uncensored` (vision-enabled; the resident model)
- `muse-glimmer-1.5-30b-iq3xxs`
- `bge-small-en-v1.5` (embeddings backend → `embeddings.glasswing.svc/v1`)

The gateway injects the real `NINFER_API_KEY` (env from `ninfer-secrets`);
`params` is a **sibling** of `provider` (nesting crashes). Switch =
`make ninfer-switch MODEL=<id>` ([ninfer-model-switch.md](ninfer-model-switch.md)).

### Embeddings

**HuggingFace TEI CPU** (`text-embeddings-inference:cpu-1.10.1`,
`BAAI/bge-small-en-v1.5` — 33M, 384-dim, MIT, CPU). `/data` PVC = HF model cache
(no re-download). Serves OpenAI `/v1/embeddings` + native `/embed`. Wired into:
- **open-notebook vector search** (credential `openai_compatible` → register →
  auto-assign `default_embedding_model` → rebuild embeddings).
- **gateway `/v1/embeddings`** (agents get embeddings directly, 384 dims).

> **GOTCHA:** open-notebook vector search needs the DEFAULT embedding model set
> (`POST /api/models/auto-assign`); registering a model alone → search errors
> "configure one in the Models section".

## Services catalog

| Service | Manifest | Type | Notes |
|---|---|---|---|
| uptime-kuma | `manifests/uptime-kuma/` | Deployment | :30100 |
| homarr | `manifests/homarr/` | Deployment | :30101; service directory / dashboard; PVC `homarr-appdata` (board state) |
| plex | `manifests/plex/` | StatefulSet | :30102; hostNetwork; CPU-only; hostPath `/mnt/cold/media` (ro) |
| open-notebook | `manifests/open-notebook/` | Deployment + SurrealDB StatefulSet | :30103 web / :30104 API |
| open-notebook-mcp | `manifests/open-notebook-mcp/` | Deployment | ClusterIP :8000; gateway target |
| mcp-gateway | `manifests/mcp-gateway/` | Deployment (×2) | :30105; MCP + LLM |
| cyberchef / it-tools / datetime | `manifests/*/` | Deployment | :30106-30108; stateless |
| stirling-pdf | `manifests/stirling-pdf/` | StatefulSet | :30109; PVC |
| excalidraw / enigma | `manifests/*/` | Deployment/StatefulSet | :30113-30114 |
| jupyterlab | `manifests/jupyterlab/` | Deployment | :30115; Recreate + PVC |
| open-webui | `manifests/open-webui/` | Deployment | :30116; chat UI → LLM gateway |
| memos | `manifests/memos/` | Deployment | :30117; SQLite PVC |
| meilisearch | `manifests/meilisearch/` | Deployment | :30131; index PVC 2Gi |
| windmill | `manifests/windmill/` | Deployment (server+worker) | :30132; owns cron automation (check-updates, stack-health-check) since 2027-01-01 |
| codeintel | `manifests/codeintel/` | Rendered from chart | :30119; mcp×2, controlplane×2, executor, zoekt, job-exporter |
| browser-mcp | `manifests/browser-mcp/` | Deployment | ClusterIP :8931; gateway-only |
| dbhub | `manifests/dbhub/` | Deployment | ClusterIP :8080; gateway-only |
| kubernetes-mcp | `manifests/kubernetes-mcp/` | Deployment | ClusterIP :8080; gateway-only |
| flux-mcp | `manifests/flux-mcp/` | Deployment | ClusterIP :8080; gateway-only; flux-operator-mcp v0.66.0 |
| hindsight | `manifests/hindsight/` | Deployment | ClusterIP :8888; gateway-only; agent memory (open-notebook replacement); native MCP `/mcp`; reuses CNPG + TEI + agentgateway |
| embeddings | `manifests/embeddings/` | Deployment | ClusterIP :80; TEI CPU |
| dreaming | windmill cron (`f/automation/six-hourly-dreaming`) | Job (windmill-triggered) | every 6h; windmill UI :30132; no service |
| ninfer | `manifests/ninfer/` | Deployment | ClusterIP :8080; GPU; LLM backend |
| postgres | `manifests/postgres/` | CNPG Cluster | shared PostgreSQL |
| seaweedfs | `manifests/seaweedfs/` | Deployment | S3 (codeintel; Admin UI :30126; restic backups) |
| monitoring | `manifests/monitoring/` | (dashboards) | codeintel Grafana dashboard |

## Shared database policy

**All services use the single CloudNativePG cluster `glasswing-postgres`**
(`manifests/postgres/cluster.yaml`, 2 instances, PostgreSQL 16.16 + pgvector,
streaming replication, daily `pg_dump -Fc` backups). User decision 2026-12-30:
no per-stack Postgres.

- Add a tenant: `scripts/add-postgres-tenant.sh <db> [role]` → SealedSecret +
  DatabaseRole + Database CRDs.
- Connect: `glasswing-postgres-rw.glasswing.svc:5432/<db>`.
- Logical DBs: `codeintel`, `agentgateway`, `app`.
- Backups: daily `pg_dump -Fc` CronJob (03:15) → PVC `postgres-backups`.

**SeaweedFS** (`weed mini`, single-process S3 gateway) provides S3 for codeintel
(buckets `codeintel-shards` + `codeintel-corpus`); Admin UI on NodePort :30126;
restic backups to PVC `seaweedfs-backups` (7-day retention). Replaced MinIO
2026-12-31 (community edition archived/EOL).

## codeintel-mcp (k8s port)

A stateless, scalable code-intelligence service (chart + rewrite in the
`codeintel-mcp` repo; glasswing-k8s holds only rendered manifests + cluster
wiring). Single source of truth = the codeintel-mcp chart; `scripts/render-codeintel.sh`
renders into `manifests/codeintel/` (Flux-synced) with a GENERATED banner +
`--check` drift mode.

- **Footprint:** mcp ×2, controlplane ×2, executor, zoekt, job-exporter.
- **Workers = k8s Jobs** (docker replaced entirely); containerd-native build.
- **Repos added declaratively** via `values.repos` → ConfigMap → executor
  `manifest_loop` upserts → `__detect__` auto-detects → per-language jobs.
- **Private repos:** executor `GIT_TOKEN` (conditional on `git.tokenSecret`) →
  SealedSecret `codeintel-git-secret` (fine-grained PAT).
- **Corpus↔SeaweedFS sync:** PV = working cache, SeaweedFS = durable store; ref-gated
  mirror; restore-on-missing (no re-clone).
- **4 repos indexed:** glasswing-k8s, project_glasswing, codeintel-mcp, cad-fab.

## Dev MCP servers (local-only policy)

Two local-hostable development MCP servers (2026-12-30), both consumed only via
the gateway, read-only:

- **dbhub** (Bytebase DBHub) — SQL against the shared Postgres (codeintel
  symbol-index DB). Read-only two ways: tool-level `readonly=true` + scoped
  `codeintel` role. `DBHUB_ALLOWED_HOSTS=*` required (gateway Host header).
- **kubernetes-mcp** (Red Hat containers/kubernetes-mcp-server) — cluster
  inspection. Read-only three ways: server `read_only=true` + `view` ClusterRole +
  Secret denied. Auto-detects the in-cluster API via the pod ServiceAccount.

> **Policy: LOCAL-ONLY** — no remote/hosted MCP servers (Context7 reverted).
> Self-hostable only. See `Ref - glasswing-k8s - MCP Server Candidates` (Open
> Notebook) for the candidate shortlist.

## Dreaming (memory consolidation)

A **windmill-scheduled Job** (cron trigger `f/automation/six-hourly-dreaming`,
`0 0 */6 * * *` — every 6h, user-set 2026-12-30; migrated from Dagu 2027-01-01,
dagu fully deprecated) consolidates Open Notebook memory: Session/Checkpoint
notes → Digest notes (with provenance), marks sources superseded, refreshes Index
notes, records state in the `dreaming` control notebook. Script
`f/automation/dreaming` (windmill workspace `glasswing`) renders the Job template
with a unique name and creates it via kubectl — the kubectl binary is downloaded
to the worker's cache PVC on first run; auth via the projected windmill-sa token
(RBAC: `manifests/windmill/windmill-rbac.yaml`). On-demand: windmill UI
`http://192.168.68.62:30132` → Scripts → `f/automation/dreaming` → Run (arg
`dream_mode`: full | dry-run | plan-only). The worker is a one-shot Job
(`restartPolicy: Never`); there is no idle gate — interactive requests may queue
behind the dream on ninfer's single-concurrency slot. Inference: agentgateway
(canonical LLM path; LiteLLM retired 2026-12-31) + ninfer-direct fallback. Worker
source: `project_glasswing/stacks/dreaming` (built containerd-native via
`scripts/17-build-dreaming.sh`).

## Migration pattern (per service)

1. `manifests/<service>/<service>.yaml` in the `glasswing` ns.
2. NodePort from the registry; PVCs local-path; hostPath for host data; GPU via
   `nvidia.com/gpu` limit.
3. Homarr entry: board state lives in the `homarr-appdata` PVC (web UI or REST
   API), not git; icons resolve from Homarr's synced icon repositories.
4. Commit + push → Flux syncs.
5. Custom `glasswing/*` images: docker-store → import into containerd (or push to
   a registry stack once migrated).

## Pinned versions

| Component | Version |
|---|---|
| Kubernetes | 1.37.4 |
| Calico | 3.28.0 |
| Traefik | 27.0.0 |
| kube-prometheus-stack | 96.13.1 (Grafana 13.4.1, sidecar kiwigrid 2.20.1) |
| Loki | 7.8.0 |
| Promtail | 6.17.1 |
| FluxCD | 2.10.2 |
| homarr | v2.17.1 |
| kubeseal | 0.41.2 |
| agentgateway | v1.9.0 |
| CNPG | 1.31.0 (chart 0.30.0) |
| PostgreSQL | 16.16-standard-trixie |
| headlamp | 0.47.0 |
| memos | 26.11.3 |
| open-webui | v0.14.3 |
| uptime-kuma | 2.5.14 |
| ninfer-all | cuda12.9-ec9fbf6a9003 (qwen4gsq3xxsunc/museglimmer) |
| TEI (embeddings) | cpu-1.10.1 |
| Playwright MCP | mcr.microsoft.com/playwright/mcp:latest |
| DBHub | bytebase/dbhub:latest |
| kubernetes-mcp-server | quay.io/containers/kubernetes_mcp_server:latest |

## Host paths

- **Media library:** `/mnt/cold/media` (1.1T) — hostPath ro into plex.
- **NInfer models:** `/mnt/storage/ninfer/models` (artifacts, ro);
  `/srv/glasswing/ninfer/cache-<profile>` (cache).
- **Old compose volumes (backup):** `/var/lib/docker/volumes/glasswing-notebook-data/_data`.
- **local-path PVs:** under the local-path-provisioner dir on the node.