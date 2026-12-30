# Checkpoint - 2026-12-30 - glasswing-k8s observability + flux

## Current state
- Repo pushed through `498b5e2`. kps 96.13.1 INSTALLED and healthy (Grafana :30110 auth OK, Prometheus :30111 scraping, Alertmanager :30112).
- Grafana datasources registered: Prometheus, Loki, Alertmanager (verified via /api/datasources).
- Grafana admin creds: SealedSecret `grafana-admin-credentials` in `monitoring` ns (sealed file committed at c44e472).

## Loki fixes applied (all committed)
- loki-values.yaml: SingleBinary + filesystem + write/read/backend replicas 0 + test.enabled false + auth_enabled false + **commonConfig.replication_factor: 1** (chart default 3 broke ring health → "too many unhealthy instances in the ring")
- Background shell sh_2c597c28c001jMqB14KINnMirN: helm upgrade loki with replication_factor fix — VERIFY after it completes
- Promtail: tenant field NOT supported (CrashLoop with it); upgraded WITHOUT tenant at sh_2c595d534001m8xLXNXg1jjLnU — verify pod Running + pushing logs

## Verify checklist (next steps)
1. loki-0 healthy + queries work: port-forward 3100, `curl -H ... /loki/api/v1/labels` (no org id needed now)
2. promtail pod Running, no 401s, logs flowing into Loki
3. Run `scripts/13-install-flux.sh` (FluxCD 2.10.2, public repo, watches manifests/)
4. Commit any drift; update docs if needed
5. Session closure: promote checkpoint to durable notes

## Key facts
- Port registry: 30100 uptime-kuma; 30110 Grafana, 30111 Prometheus, 30112 Alertmanager; traefik 32160/32504 (NodePort)
- Namespaces: glasswing (apps), monitoring (obs), flux-system, kube-system
- Access: NodePort-only at 192.168.68.62; MetalLB REMOVED
- sudo: `echo 'W!n8@007' | sudo -S ...`
- Loki chart 7.8.0 gotchas: needs test.enabled=false, zero scalable replicas, replication_factor=1 for single instance

## Resume here
Check loki upgrade result → verify log ingestion end-to-end (Loki labels query via Grafana proxy) → run 13-install-flux.sh → verify Flux reconciles manifests/ → done.