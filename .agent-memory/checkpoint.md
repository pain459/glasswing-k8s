# Checkpoint - 2026-12-30 - glasswing-k8s observability + flux — COMPLETE

## Final state (all verified)
- **Flux GitOps LIVE**: kustomization `glasswing` Ready=True, applied e8db125+. Watches public repo manifests/ (1m poll / 5m reconcile). Push → cluster converges.
- **Observability LIVE**: kps 96.13.1 (Grafana :30110 auth OK, Prometheus :30111, Alertmanager :30112) + Loki 7.8.0 + Promtail 6.17.1. Logs flowing from all namespaces (verified via Loki label API through Grafana proxy).
- uptime-kuma: 302 on :30100. MetalLB gone. NodePort-only access at 192.168.68.62.
- Repo pushed through e8db125.

## Conventions established
- `manifests/` = Flux-synced k8s manifests ONLY (k8s resources, SealedSecrets)
- `helm/` = Helm values for bootstrap infra (NOT Flux-synced)
- Namespace: `glasswing` for all app services; `monitoring`/`flux-system` for infra
- Port registry: 30100 uptime-kuma, 30101+ next apps; 30110-30112 monitoring; 32160/32504 traefik
- Grafana admin: SealedSecret `grafana-admin-credentials` (monitoring ns), sealed file committed

## Gotchas hit (durable)
- Loki chart 7.8.0 SingleBinary needs: test.enabled=false, write/read/backend replicas=0, **commonConfig.replication_factor=1** (default 3 → "too many unhealthy instances in the ring"), auth_enabled=false for single-tenant
- Promtail 6.17.1: clients have NO `tenant` field (CrashLoop)
- Flux 2.10 CRD groups: `source.toolkit.fluxcd.io/v1`, `kustomize.toolkit.fluxcd.io/v1` (NOT toolflux.dev); Kustomization requires `spec.sourceRef` (path alone rejected)
- Flux Kustomization build fails on non-k8s YAML in manifests/ ("missing Resource metadata") → keep helm values in helm/
- helm install/upgrade: GitHub release-asset fetch times out intermittently → `helm pull -d /tmp` then install from local .tgz
- `install` to /usr/local/bin needs root → script uses sudo fallback

## Homepage dashboard (DONE, e8689d5 → 86f40d9)
- gethomepage v2.9.1, glasswing ns, NodePort 30101. Verified 200, all service links render.
- services.yaml TRIMMED to k8s-only (the port registry the user wanted): Homepage :30101, Uptime Kuma :30100, Grafana :30110, Prometheus :30111, Alertmanager :30112.
- Config source: helm/homepage/config/ (NOT manifests/ — Flux applies manifests/ as k8s manifests; config/*.yaml broke it with "missing Resource metadata").
- Flow: edit helm/homepage/config/*.yaml → scripts/gen-homepage-configmap.sh → commit → Flux syncs the generated manifests/homepage/homepage-configmap.yaml.
- Gotchas fixed: (1) /app/config/logs needs writable emptyDir overlay (ConfigMap mount is ro); (2) tcpSocket probes (httpGet trips homepage host validation); (3) HOMEPAGE_ALLOWED_HOSTS must include LAN host:port.
- docker.sock mounted ro for container-health widget; homepage runs as root.

## Homepage polish (DONE, 572803c)
- Icons: homepage fetches mdi-* SVG masks from cdn.jsdelivr.net IN THE BROWSER → broke for the user. Now served locally: gen-homepage-icons.sh downloads mdi icons (pinned @mdi/svg@7.4.47) into helm/homepage/icons/, bakes fill #e4e4e7, generates homepage-icons ConfigMap mounted at /app/public/icons; services.yaml uses /icons/<name>.svg. NOTE: chart-areas-quantile is 404 in @mdi/svg → Grafana uses chart-line.
- Unwanted links gone: bookmarks.yaml emptied (Github/Reddit/YouTube removed); settings.yaml old layouts removed.
- GOTCHA: homepage v2.9.1 REQUIRES bookmarks/docker/kubernetes/proxmox.yaml to EXIST — missing → seeds skeleton from /app/src/skeleton/ into /app/config → EROFS crash on read-only ConfigMap mount. Keep them as comment-only stubs.
- GOTCHA: kubectl apply on ConfigMaps keeps REMOVED keys (client-side merge) → use kubectl replace when keys are deleted (deploy-homepage.sh does this).
- GOTCHA: Flux re-applies COMMITTED manifests every reconcile — uncommitted cluster edits get overwritten. Commit before verifying.
- Alertmanager fix: volumeClaimTemplate needs resources.requests.storage (else StatefulSet create fails: "spec.volumeClaimTemplates[0].spec.resources[storage]: Required value"). Now 2/2 Running, :30112 → 200.

## Grafana dashboard consolidation (DONE — f2356bb, Flux-applied)
- **Exactly 1 dashboard**: "Kubernetes Overview" (uid glasswing-k8s-overview) — Datadog-style single page, 14 panels: stat tiles (nodes/pods/namespaces/CPU%/mem%/restarts-24h), per-node CPU/mem timeseries, node bargauges, network I/O, top pods by mem/CPU, pod-states donut. All queries verified against live Prometheus.
- 29 bundled kps dashboards REMOVED via `grafana.defaultDashboardsEnabled=false` → helm deletes CMs → sidecar removes files → Grafana prunes (provider disableDeletion=false, 30s rescan). Upgrade-stable.
- Sidecar: `grafana.sidecar.dashboards.label=glasswing_dashboard` (our CM's label). Wired in 12-install-monitoring.sh.
- GOTCHAS (durable):
  - kiwigrid sidecar 2.20.1 IGNORES LABEL_VALUE; kps chart RELABELS bundled CMs to match sidecar label config → labels can't discriminate; the enabled-flag is the lever.
  - grafana 13 blocks API deletion of provisioned dashboards ("provisioned dashboard cannot be deleted") — prune via source removal.
  - ksm 2.x: kube_namespace_labels GONE → use kube_namespace_status_phase{phase="Active"}.
  - helm upgrade chart fetch times out intermittently → upgrade from local untarred chart dir (/tmp/opencode/kube-prometheus-stack).
- Datasources: Prometheus uid=prometheus, Loki uid=loki, Alertmanager uid=alertmanager.

## Plex onboarded (DONE — 28c8e41, Flux-applied)
- plex-0 1/1 Running, glasswing ns, NodePort 30102 → 32400. manifests/plex/plex.yaml.
- StatefulSet + volumeClaimTemplate (config-plex-0, local-path 10Gi — persists machine identifier).
- GPU: nvidia.com/gpu limit → /dev/nvidia0 + nvidia-uvm verified IN POD (RTX 4090 NVENC ready; user enables HW transcode in Plex UI, needs Plex Pass).
- Media: hostPath /mnt/cold/media (ro, 1.1T: movies/tv/documentaries/home-videos).
- Transcode: memory-backed emptyDir /transcode 8Gi (mirrors compose tmpfs); memory limit 16Gi.
- ADVERTISE_IP omitted (LAN NodePort). PUID/PGID omitted (root default, reads media fine).
- VERIFIED: /web → 302 (setup), /identity → 200 claimed="0" (user must claim via plex.tv), GPU devices present, homepage Plex entry + plex.svg icon 200.
- Homepage: Plex in "Media" group, :30102, icon /icons/plex.svg (mdi plex brand icon — exists in @mdi/svg).
- Gotcha: "Critical: libusb_init failed" in pms-docker logs = benign (USB tuner detection, no USB in container).
- First-run: Plex DB init ~1min; readiness/liveness tcpSocket probes w/ generous delays (first run slow).

## Port registry (current)
30100 uptime-kuma · 30101 homepage · 30102 plex · 30110-30112 monitoring · 32160/32504 traefik · NEXT: 30103+

## Plex claim flow (hostNetwork fix — 34fdcac)
- "Not authorized / You do not have access" = unclaimed server + browser has a plex.tv session that doesn't include it. Desktop-app claim path ("Open Plex...") needs GDM discovery (UDP 32414 broadcast) — NodePort doesn't forward it → switched Plex to hostNetwork: true (dnsPolicy ClusterFirstWithHostNet). Now binds 32400 + GDM on the node; NodePort 30102 Service still routes (endpoint 192.168.68.62:32400). Verified: pod Ready, :32400 + :30102 → 302, GPU OK.
- Claim paths: (a) Plex desktop app "Open Plex..." → GDM discovers → claim; (b) incognito web window → /web → sign in plex.tv → claim wizard.
- After claim: name server, add libraries (/media/movies, /media/tv, /media/documentaries, /media/home-videos), enable HW transcode (Settings → Transcoder, needs Plex Pass; GPU already allocated).

## Open Notebook onboarded (DONE — 4b7b1b7, Flux-applied)
- FRESH START (user: old stack not working, data not needed; old volumes glasswing-notebook-data/-surreal-data left on host as backup).
- surrealdb StatefulSet (v2, rocksdb, runAsUser 0, SURREAL_EXPERIMENTAL_GRAPHQL=true, UPGRADE_FROM_3X=true) + Service ClusterIP :8000. Namespace/DATABASE = glasswing/open_notebook.
- open-notebook Deployment (lfnovo/open_notebook:v1-latest, strategy Recreate, PVC notebook-data 5Gi local-path). SURREAL_URL=ws://surrealdb:8000.
- Web UI :30103 → 8502 (verified 307→200 follow). API 5055 cluster-internal (Service port 5055 also got nodePort 32435 — harmless). open-notebook-mcp future: http://open-notebook:5055.
- SealedSecret open-notebook-secrets (surreal-password, open-notebook-encryption-key, open-notebook-password) — generated fresh, sealed via kubeseal, committed. UI password shown to user in chat.
- Verified: DB migrations v28, API ready, worker running, frontend Next.js on 8502, homepage entry + notebook.svg icon 200.
- GOTCHA: compose `user: root` → k8s `securityContext.runAsUser: 0` (pod spec has no `user` field; strict decoding error).
- Homepage: Open Notebook in "Research" group, :30103.

## Port registry (current)
30100 uptime-kuma · 30101 homepage · 30102 plex (hostNetwork 32400) · 30103 open-notebook web · 30104 open-notebook API · 30110-30112 monitoring · 32160/32504 traefik · NEXT: 30105+

## MCP Gateway onboarded (DONE — de71440, Flux-applied)
- agentgateway v1.8.1 STANDALONE mode (flat config via ConfigMap, GitOps) — single MCP endpoint NodePort 30105. UI + Tool Playground at http://192.168.68.62:30105/ui (ui: {} block serves UI on gateway port). Admin port 15000 = loopback-only.
- Virtual-MCP multiplexing: targets federated, tool names prefixed per-target when >1 target. TARGETS TRIMMED per user: ONLY open-notebook (http://open-notebook-mcp.glasswing.svc:8000/mcp). Add others as stacks migrate.
- failureMode: failOpen. SESSION_KEY from SealedSecret mcp-gateway-secrets (session ids encrypted; agentgateway warns + tries to write generated key to read-only CM without it).
- open-notebook-mcp migrated: manifests/open-notebook-mcp/ — ClusterIP :8000, MCP_PATH=/mcp, STATELESS_HTTP=1, JSON_RESPONSE=1, OPEN_NOTEBOOK_URL=http://open-notebook.glasswing.svc:5055, password from open-notebook-secrets. Inbound: NO auth (bridge auths upstream).
- VERIFIED end-to-end: initialize → session → tools/list = 33 tools (notebooks/sources/notes/chat/search/models/settings).
- GOTCHAS (durable):
  - MCP SDK host check (DNS-rebinding protection) 421s when Host header not in MCP_ALLOWED_HOSTS; agentgateway forwards Host PORT-LESS → allowlist needs port-less DNS entries too.
  - Custom glasswing images live in DOCKER store; k8s uses containerd → `docker save | sudo -S ctr -n k8s.io images import -` (sudo -S eats piped stdin — save to file first). Permanent home: push to `registry` stack when migrated.
  - open-notebook app has NO /mcp route (401 pre-auth is global middleware; 404 post-auth) — MCP = the separate open-notebook-mcp bridge (PyPI open-notebook-mcp, MCP_TRANSPORT streamable-http).
  - agentgateway config: routes[].backends[].mcp.{targets,failureMode,server}; HTTP target = mcp.host URL; ui: {} serves UI on gateway port.

## Port registry (current)
30100 uptime-kuma · 30101 homepage · 30102 plex (hostNetwork 32400) · 30103 open-notebook web · 30104 open-notebook API · 30105 mcp-gateway · 30110-30112 monitoring · 32160/32504 traefik · NEXT: 30106+

## Agent protocol + MCP client wiring (DONE 2026-12-30)
- AGENTS.md (~/.config/opencode/AGENTS.md): RESTORED the backup (AGENTS.md.bak = codeintel-mcp + Open Notebook protocol, 40KB, richer than the native-tools version) + adapted header: Glasswing MCP Gateway single endpoint :30105/mcp (opencode server name `glasswing`), Open Notebook registered (33 tools), codeintel PENDING (:8081 dead; joins as gateway target when migrated). Safety copies: AGENTS.md.pre-mcp-restore.bak (native-tools version), AGENTS.md.bak (original backup).
- opencode.json: mcp section = single remote server glasswing → http://192.168.68.62:30105/mcp (replaces the 5 dead compose endpoints: codeintel :8081, open-notebook :8001, rea :8003, seq-thinking :8004, searxng :8005). Backup: opencode.json.bak-pre-gateway-20261230.
- Old per-server endpoints all dead (compose stacks down). New pattern: client → ONE gateway; servers join as gateway targets, never as client entries.
- NOTE: opencode hot-loaded the mcp config — glasswing tools (33) LIVE in-session (tools.glasswing.*, list_notebooks verified).

## Gateway UI visibility fix (badc0db) + codeintel decision
- "Why can't I see open-notebook in the gateway UI?" → UI navigation gates on a TOP-LEVEL `mcp:` section; without it the nav shows "Get started" instead of "MCP > Servers". Targets under routes[].backends[] served traffic fine but were UI-invisible. FIX: restructured to canonical top-level form (mcp.{failureMode,server,targets}) — hot reload, 33 tools retained. User: refresh UI → MCP > Servers lists open-notebook.
- Code Map (note:ouqaj9d1i7zfucp77r1n) + Gotcha (note:vhtefxe890y7nba5xk3q) notes updated in place.
- DECISION (user): codeintel-mcp runs on kubernetes ONLY — "think about a different way" (redesign discussion pending; source /home/ravik/src_git/codeintel-mcp). For now codeintel NOT required — AGENTS.md marks it PENDING (native grep/read fallback).

## LLM layer (2026-12-30, option A — agentgateway + ninfer on k8s)
- agentgateway now fronts BOTH MCP and LLM. Top-level `llm:` section = OpenAI-compatible :30105/v1.
- GOTCHA: `params` is a SIBLING of `provider` (nesting under provider crashes the pod: LocalModelAIProvider enum error). Fixed 0450227.
- ninfer on k8s: manifests/ninfer (Deployment Recreate + nvidia.com/gpu 1, ClusterIP :8080, generated ninfer-config.yaml, SealedSecret ninfer-secrets). Gateway injects NINFER_API_KEY.
- plex CPU-only (a3e83d2) to free the 4090; host basic-ninfer stopped.
- Registered ONLY uncensored + muse-glimmer (user decision). Resident now = qwen4-35b-a3b-gsq-iq3xxs-uncensored (2431c88, verified READY).
- scripts/switch-model.sh + Makefile + docs/ninfer-model-switch.md: GitOps reconciler (regenerate config, patch cache/image, commit, Flux, wait+verify → SWITCH CONFIRMED). Replaces compose reconcile-model.sh + autoswitch.
- opencode.json rewired: providers.glasswing → :30105/v1 (2 models).

## Resume here
LLM layer LIVE (agentgateway fronts resident NInfer uncensored; gateway advertises uncensored+muse-glimmer; completion verified). MCP 33 tools unaffected. Switch = make ninfer-switch MODEL=<id> (waits+confirms). opencode → :30105/v1 (restart for picker). plex CPU-only. Next: remaining compose stacks, registry stack, or session closure.
## 6 utility stacks onboarded (00eeb4f + 6619c87, Flux-applied, READY=True)
- cyberchef :30106 · it-tools :30107 · datetime :30108 · stirling-pdf :30109 (StatefulSet, PVC configs+storage, login SealedSecret stirling-pdf-secrets) · excalidraw :30113 · enigma :30114 (StatefulSet, PVC data, SealedSecret enigma-secrets session-secret). All HTTP 200 verified.
- Homepage Utilities group + 6 local icons (gen-homepage-icons.sh).
- Gotchas hit+fixed: runAsNonRoot breaks on named/root images (datetime/excalidraw/it-tools CreateContainerConfigError) → drop it; cyberchef readOnlyRootFilesystem breaks nginx (/tmp/proxy_temp) → drop; stirling-pdf entrypoint symlinks /usr/local/bin/diagnostics needs write → run as root (image default user is empty=root); STS pod stale on spec change → delete pod to force recreation.
- `flux reconcile --with-source` "context deadline exceeded" is BENIGN: apply succeeds, only the wait-for-Ready times out (stirling-pdf CrashLoop blocked Ready). Re-reconcile after the resource is healthy → READY=True.

## Resume here
6 utilities live (cyberchef/it-tools/datetime/stirling-pdf/excalidraw/enigma). Port registry: next app 30115. Next candidates: more utilities, productivity (stateful), MCP servers (→gateway targets), or dev/infra.

## JupyterLab onboarded (2840492, Flux-applied)
- jupyterlab :30115 — Deployment (Recreate, RWO PVC jupyterlab-work 10Gi, fsGroup 1000/jovyan), SealedSecret jupyterlab-secrets (jupyter-token fresh), homepage Development group + notebook-outline icon. Pod Running, PVC Bound, 302 no-token / 200 with-token. Token: kubectl get secret jupyterlab-secrets -n glasswing -o jsonpath='{.data.jupyter-token}' | base64 -d
- Port registry: next app 30116.

## Docker cleanup (2026-12-30)
- Deleted ALL 116 docker volumes (70.2GB) + 3 stopped containers + pruned build cache (190.7GB) + all images (271.3GB). Disk / 575G → 133G (~442GB reclaimed). Docker store now empty (0 images/containers/volumes/cache).
- Models INTACT on /mnt/storage (131GB: muse 16G, gsq 28G, gsq-iq3xxs-unc 55G, ud 32G). containerd images (156) untouched — k8s unaffected, all pods Running.
- NOTE: docker store is now empty — future custom glasswing/* images need rebuild/pull + ctr import (or registry stack once migrated). basic_ninfer host runner images gone (ninfer on k8s now).

## open-webui + memos onboarded (dc69c9a + f0f84f6, Flux-applied)
- open-webui :30116 — chat UI fronting the LLM gateway (OPENAI_API_BASE_URL=http://mcp-gateway.glasswing.svc:3000/v1 in-cluster), PVC open-webui-data 5Gi, SealedSecret open-webui-secrets (webui-secret-key), reuses ninfer-secrets for OPENAI_API_KEY. 200 OK.
- memos :30117 — neosmemo/memos:26.11.3 (pinned stable), PVC memos-data 2Gi (SQLite), MEMOS_PORT=5230 env (GOTCHA: memos binds EPHEMERAL port otherwise — "Server running on port 0"; set MEMOS_PORT explicitly). 200 OK. First account created via UI.
- Homepage: AI group (Open WebUI) + Memos under Research; chat-outline + note-text-outline icons.
- Port registry: next app 30118.

## Headlamp onboarded (7abf26b)
- headlamp :30118 — helm release (scripts/14-install-headlamp.sh, chart 0.47.0 kubernetes-sigs sig-ui). NOT Flux-managed (helm infra). Pod Running, HTTP 200, token auth verified (Bearer → 200).
- GOTCHA: Kubernetes Dashboard ARCHIVED Jan 2026 (kubernetes-retired/dashboard; chart repo 404s; README recommends Headlamp). 7.x is helm-only + multi-container (Kong gateway). Headlamp = maintained successor.
- Auth: SA headlamp-admin (cluster-admin binding); token: kubectl -n glasswing create token headlamp-admin --duration=24h. Chart SA unprivileged (clusterRoleBinding.create=false).
- Homepage: Headlamp under Kubernetes Platform + kubernetes icon (18 icons).
- Port registry: next app 30119.

## mcp-gateway analytics fixed (cec75f7)
- UI Analytics error "request log storage is not running" → agentgateway needs config.database. Added: config.database.url=sqlite:///data/agentgateway.db?mode=rwc + PVC mcp-gateway-data 1Gi mounted at /data (writable) + Recreate strategy. Applied at startup only.
- GOTCHA: switching an EXISTING Deployment to Recreate requires `rollingUpdate: null` — live default (25%/25%) is Forbidden alongside Recreate; Flux dry-run stalled the whole apply until fixed. Direct kubectl apply unblocked; Flux then converged (drift detection saw live==desired → READY=True).
- GOTCHA: Flux Ready-condition message can be STALE from a prior failed revision; check status.lastAppliedRevision + Progressing conditions instead.
- Verified: schema migrated ("request log database schema is ready"), POST /api/logs/analytics/summary → 200 with real buckets (requests/tokens/TTFT/cache). Cost=0.0 (no modelCatalog for custom ninfer models — expected; add config.modelCatalog for $ display).

## agentgateway HA: 2 replicas + shared PostgreSQL (3a6c016, Flux READY=True)
- agentgateway-db StatefulSet (postgres:16-alpine, PVC 2Gi local-path, ClusterIP :5432, SealedSecret agentgateway-db-secrets key db-password). DB user/db = agentgateway.
- config.database.url=postgres://agentgateway:$AGENTGATEWAY_DB_PASSWORD@agentgateway-db.glasswing.svc:5432/agentgateway?sslmode=disable (env injected; startup-only). Replaces SQLite (removed mcp-gateway-data PVC + Recreate strategy).
- mcp-gateway Deployment: replicas=2, RollingUpdate maxSurge=1/maxUnavailable=0. Both pods Ready, shared analytics across both, cost catalog still active. Verified: 4 completions → analytics reqs=4 cost=1.35862e-05; MCP tools/list → 33 tools.
- LIMITATION: single-node cluster; Postgres itself is 1 pod (DB SPOF). Gateway HA covers pod crash/rollout only; node HA needs 2nd node or CNPG replication (Option B, not chosen).

## Shared PostgreSQL via CloudNativePG (fcbe1e7, Flux READY=True)
- Operator: CNPG 1.31.0 / chart 0.30.0 in cnpg-system (scripts/15-install-cnpg.sh, helm/cnpg/values.yaml); PodMonitors cnpg-operator + cnpg-instances in monitoring (single Grafana dashboard rule kept).
- Cluster glasswing-postgres (manifests/postgres/cluster.yaml): 2 instances, ghcr.io/cloudnative-pg/postgresql:16.16-standard-trixie (pgvector/pgaudit), 10Gi local-path PVC each, max_connections=200, synchronous {method:any, number:1, dataDurability:preferred}, affinity preferred (co-locate on single node); set required after 2nd node. Services -rw/-ro/-r (ClusterIP :5432).
- Tenant #1 agentgateway: DatabaseRole + Database CRDs, SealedSecret agentgateway-db-secrets (kubernetes.io/basic-auth, cnpg.io/reload=true, keys username/password/db-password); gateway config.database.url → glasswing-postgres-rw (startup-only → kubectl rollout restart deploy/mcp-gateway).
- Superuser SealedSecret glasswing-postgres-superuser (basic-auth). CronJob postgres-backup daily 03:15 UTC pg_dump -Fc all DBs → PVC postgres-backups 5Gi, 7-day retention.
- scripts/add-postgres-tenant.sh <db> [role] = one-command tenant onboarding (SealedSecret + DatabaseRole + Database).
- Verified: 2/2 healthy, pg_stat_replication streaming/quorum/caught_up, DatabaseRole+Database applied=true, analytics 200 with electricity cost, MCP 33 tools, manual backup dumps for app/postgres/agentgateway, primary pod deletion → failover to -2 in ~25s with gateway UI 200 + analytics intact.
- Gotchas: Secret.type immutable (delete cluster secret before re-sealing as basic-auth); CNPG doesn't auto-create explicitly named superuserSecret; local-path no volume expansion; no S3/VolumeSnapshotClass so pg_dump CronJob instead of ScheduledBackup.
- Orphaned PVCs left untouched (no storage deleted without asking): data-agentgateway-db-0 (2Gi, retired STS), mcp-gateway-data (1Gi, retired SQLite).
