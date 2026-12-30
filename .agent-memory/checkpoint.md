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

## Grafana dashboard consolidation (FINAL MECHANISM)
- User wants ONE Datadog-style k8s page, 29 bundled dashboards deleted.
- New: manifests/monitoring/grafana-k8s-overview.yaml — ConfigMap "k8s-overview-dashboard" (uid glasswing-k8s-overview), 14 panels: stat tiles (nodes/pods/namespaces/CPU%/mem%/restarts-24h), per-node CPU/mem timeseries, node bargauges, network I/O, top pods by mem/CPU, pod-states donut. datasource uid=prometheus (hardcoded — stable). Label: glasswing_dashboard: glasswing.
- Mechanism (final): grafana.defaultDashboardsEnabled=false → helm deletes the 29 bundled CMs → sidecar removes files → Grafana prunes dashboards (provider disableDeletion=false, 30s rescan). Upgrade-stable. Sidecar label=glasswing_dashboard (kiwigrid sidecar IGNORES LABEL_VALUE; chart RELABELS bundled CMs to match sidecar config — so labels can't discriminate; the enabled-flag is the real lever).
- Wired in 12-install-monitoring.sh: --set grafana.sidecar.dashboards.label=glasswing_dashboard + labelValue=glasswing + defaultDashboardsEnabled=false.
- Background shell sh_2c5b938ed001atMS7Mq5dsomVw: final upgrade — VERIFY /tmp/dashboards has only k8s-overview.json + grafana list = 1.
- Datasources: Prometheus uid=prometheus, Loki uid=loki, Alertmanager uid=alertmanager.
- GOTCHA: grafana 13 blocks API deletion of provisioned dashboards ("provisioned dashboard cannot be deleted") — prune via source removal is the way.

## Resume here
Verify final upgrade → /tmp/dashboards = 1 file, grafana list = 1 dashboard → commit + push (manifest, 12-install-monitoring.sh, README) → Flux sync. Then migrate compose stacks (NodePort 30102+) or session closure.