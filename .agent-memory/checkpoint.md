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

## Resume here
All pillars + homepage done, Flux reconciles cleanly. Next: migrate remaining compose stacks (manifests/<service>/ in glasswing ns, NodePort 30102+), each added to helm/homepage/config/services.yaml. Or session closure.