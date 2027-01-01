# glasswing-k8s Documentation

Project documentation for the Glasswing Kubernetes platform — a single-node kubeadm
cluster on **pathfinder** (`192.168.68.62`) running ~30 services with observability,
GitOps, an LLM/MCP gateway, and a shared PostgreSQL.

## Documentation map

| Doc | Covers |
|---|---|
| [architecture.md](architecture.md) | Full architecture: cluster, GitOps, access model, observability, MCP+LLM gateway, shared Postgres, codeintel, dev MCPs, migration pattern, pinned versions |
| [operations.md](operations.md) | Operations runbook: GitOps deploy flow, verify, monitor, troubleshoot, secrets, dashboard, helm, image build, model switch, Postgres tenants, backups |
| [backup.md](backup.md) | Cluster backup & rebuild runbook: restic PVC backup + etcd snapshot → `/mnt/cold`, restore scenarios, rebuild blueprint |
| [commands.md](commands.md) | Command cheat-sheet: kubectl, Flux, MCP handshake, gateway, model switch, Postgres, build, troubleshooting |
| [secrets.md](secrets.md) | Sealed Secrets: retrieval, rotation, addition runbook |
| [ninfer-model-switch.md](ninfer-model-switch.md) | Switching the resident NInfer model (single GPU) |
| [../scripts/README.md](../scripts/README.md) | Bootstrap install scripts (numbered, idempotent) |
| [../README.md](../README.md) | Project root: contents, install, architecture summary |
| [stack-diagram.webp](stack-diagram.webp) | Stack infographic: single-node K8s + agentgateway (6 MCP targets / 94 tools) + memory trio |

## At a glance

- **Cluster:** single-node kubeadm v1.37.4 on `pathfinder` (Ubuntu 26.04, LAN
  `192.168.68.62/22`, RTX 4090, 128GB). Calico CNI, Traefik ingress.
- **GitOps:** FluxCD 2.10.2 syncs `manifests/` from `origin/main`. Committed
  manifests are the source of truth — uncommitted cluster edits get overwritten.
- **Access:** NodePort only (`http://192.168.68.62:<port>`). Service directory:
  Homarr `:30101`. Monitoring: Grafana `:30110`.
- **Gateway:** agentgateway v1.9.0 — ONE endpoint (`:30105`) serving MCP (`/mcp`,
  6 targets / 99 tools) + LLM (`/v1`) + embeddings.
- **Data:** shared CloudNativePG cluster `glasswing-postgres` for all systems;
  SeaweedFS for S3 (codeintel shards/corpus; restic backups).
- **Observability:** kube-prometheus-stack (Grafana/Prometheus/Alertmanager) +
  Loki/Promtail (logs). Single provisioned Grafana dashboard.

## Service directory (NodePort registry)

| Port | Service | Access |
|---|---|---|
| 30100 | uptime-kuma | http://192.168.68.62:30100 |
| 30101 | **homarr** (service directory / dashboard) | http://192.168.68.62:30101 |
| 30102 | plex (hostNetwork; also 32400 + GDM UDP 32414) | http://192.168.68.62:30102 |
| 30103 | ~~open-notebook web~~ (retired 2027-01-01 — hindsight) | — |
| 30104 | ~~open-notebook API~~ (retired 2027-01-01 — hindsight) | — |
| 30105 | **mcp-gateway** (MCP `/mcp`, UI `/ui`, LLM `/v1`) | http://192.168.68.62:30105 |
| 30106 | cyberchef | http://192.168.68.62:30106 |
| 30107 | it-tools | http://192.168.68.62:30107 |
| 30108 | datetime | http://192.168.68.62:30108 |
| 30109 | stirling-pdf | http://192.168.68.62:30109 |
| 30110 | grafana | http://192.168.68.62:30110 |
| 30111 | prometheus | http://192.168.68.62:30111 |
| 30112 | alertmanager | http://192.168.68.62:30112 |
| 30113 | excalidraw | http://192.168.68.62:30113 |
| 30114 | enigma | http://192.168.68.62:30114 |
| 30115 | jupyterlab | http://192.168.68.62:30115 |
| 30116 | open-webui | http://192.168.68.62:30116 |
| 30117 | memos | http://192.168.68.62:30117 |
| 30118 | headlamp (HELM-managed, not Flux) | http://192.168.68.62:30118 |
| 30119 | codeintel controlplane | http://192.168.68.62:30119 |
| 30120 | cloudbeaver | http://192.168.68.62:30120 |
| 30121 | freshrss | http://192.168.68.62:30121 |
| 30122 | glance | http://192.168.68.62:30122 |
| 30123 | patzer | http://192.168.68.62:30123 |
| 30124 | sudokui | http://192.168.68.62:30124 |
| 30126 | seaweedfs | http://192.168.68.62:30126 |
| 30127 | gamenest (LAN party games) | http://192.168.68.62:30127 |
| 30128 | mealie (recipes) | http://192.168.68.62:30128 |
| 30129 | actual-budget (finance) | http://192.168.68.62:30129 |
| 30130 | vaultwarden (passwords) | http://192.168.68.62:30130 |
| 30131 | meilisearch (full-text search) | http://192.168.68.62:30131 |
| 30132 | windmill (scripts/workflows) | http://192.168.68.62:30132 |
| 30133 | hindsight controlplane (memory bank UI) | http://192.168.68.62:30133 |
| 30134 | karakeep (bookmarks / read-later + AI tags) | http://192.168.68.62:30134 |
| 30135 | paperless (document archive + OCR) | http://192.168.68.62:30135 |
| 30136 | vikunja (tasks / todo / kanban) | http://192.168.68.62:30136 |
| 30137 | homepage (declarative start page / launcher) | http://192.168.68.62:30137 |
| 32160/32504 | traefik (webnode/websecurenode) | — |

**hostNetwork (no NodePort):** — none since 2027-01-01. **Dagu deprecated**: the
workflow scheduler moved entirely to **windmill** (cron triggers in the `glasswing`
workspace; UI `http://192.168.68.62:30132`). All three former DAGs (dreaming,
check-updates, stack-health-check) are windmill cron triggers now.

**Next app port: 30138.** Gateway-only ClusterIP stacks (no NodePort): browser-mcp
`:8931`, embeddings `:80`, dbhub `:8080`, kubernetes-mcp `:8080`, flux-mcp `:8080`,
ninfer `:8080` (accessed via the gateway), **hindsight `:8888`** (agent memory
engine — native MCP `/mcp`; replaced open-notebook 2027-01-01; reuses CNPG
Postgres + TEI embeddings + agentgateway LLM; MCP `/mcp` gateway-only, but the
**Control Plane UI** is a separate NodePort `:30133` — the memory-bank dashboard),
dreaming (windmill cron trigger
`f/automation/six-hourly-dreaming` → script `f/automation/dreaming` nudges hindsight
consolidation across all banks via REST — repurposed 2027-01-01 from the legacy
open-notebook dreamer; consolidation is native in hindsight, no Job/image).

## For agents

The agent operating protocol lives in `~/.config/opencode/AGENTS.md` (Hindsight
+ codeintel-mcp + browser + dbhub + kubernetes + flux MCP tools, prefixed per
target, plus installed agent skills — `gitops-cluster-debug`, `mcp-builder`,
`skill-creator`, `repo-survey`). Durable knowledge (Code Maps, Refs, Gotchas,
Runbooks) is in **Hindsight** (the `glasswing-k8s` bank); `recall` retrieves it,
mental models + directives catalog and shape it. Prefer the MCP tools
(`kubernetes_*`, `dbhub_*`, `codeintel_*`, `hindsight_*`, `flux_*`) over shell
brute-force — see AGENTS.md Section 15.

## Conventions

- **TZ:** Asia/Kolkata (all services).
- **Secrets:** SealedSecrets only (kubeseal); plaintext lives in cluster Secrets.
  Never commit plaintext. See [secrets.md](secrets.md).
- **Postgres:** shared — every system needing a DB gets a tenant on
  `glasswing-postgres` via `scripts/add-postgres-tenant.sh <db> [role]`. No
  per-stack Postgres.
- **Manifests vs Helm:** `manifests/` = Flux-synced k8s manifests (source of
  truth); `helm/` = bootstrap infra values + non-manifest sources (NOT Flux-synced).
- **Build:** containerd-native (nerdctl/ctr/buildctl, NO docker) for custom images.