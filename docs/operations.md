# Operations

Operational runbook for glasswing-k8s: deploying, verifying, monitoring,
troubleshooting, and maintaining the platform.

## GitOps deploy flow (steady-state changes)

The canonical way to change a service — edit manifests, commit, push, let Flux
converge:

```bash
# 1. edit manifests/<service>/<service>.yaml
# 2. commit + push
git add manifests/<service>/ && git commit -m "..." && git push origin main
# 3. Flux converges (poll 1m / reconcile 5m) — or force:
flux --namespace flux-system reconcile source git glasswing-k8s
flux --namespace flux-system reconcile kustomization glasswing
flux --namespace flux-system get kustomizations   # Ready=True, Applied revision
# 4. verify
kubectl get pods,svc,pvc -n glasswing
kubectl logs -n glasswing deploy/<service> --tail=20
```

> **GOTCHA:** after a push, reconcile the Flux **SOURCE** first, then the
> kustomization — reconciling the kustomization alone can apply a stale revision
> (race with the push).
> **GOTCHA:** Flux re-applies COMMITTED manifests every reconcile — uncommitted
> cluster edits get overwritten. Commit before relying on a change.
> **GOTCHA:** `manifests/` has no `kustomization.yaml` — Flux's implicit
> kustomization includes every `manifests/**/*.yaml` (subdir manifests auto-include).
> A new `manifests/<name>/` dir is picked up automatically.

## Bootstrap (first install)

```bash
cd glasswing-k8s && sudo ./scripts/install.sh   # numbered 00-13, idempotent
bash scripts/09-verify.sh                        # cluster health
```

Individual steps + cluster config: [../scripts/README.md](../scripts/README.md).
Full reset: `sudo kubeadm reset --force && sudo rm -rf /etc/kubernetes`.

## Verify cluster health

```bash
kubectl get nodes
kubectl get pods -A | grep -vE 'Running|Completed'   # non-running pods
kubectl -n glasswing get pods --no-headers | awk '{print $3}' | sort | uniq -c
kubectl top nodes && kubectl top pods -n glasswing   # resource usage (metrics-server)
flux --namespace flux-system get kustomizations       # GitOps convergence
```

## Monitor

- **Grafana** `http://192.168.68.62:30110` — "Kubernetes Overview" dashboard
  (uid `glasswing-k8s-overview`) + codeintel dashboard (uid `glasswing-codeintel`).
  Admin creds: `kubectl -n monitoring get secret grafana-admin-credentials -o jsonpath='{.data.admin-password}' | base64 -d`.
- **Prometheus** `http://192.168.68.62:30111` (30d retention).
- **Loki logs** via Grafana Explore (LogQL), or:
  ```bash
  kubectl logs -n glasswing deploy/<service> --tail=50 -f
  ```
- **Alerts:** Alertmanager `http://192.168.68.62:30112`.

## Troubleshooting

### Pod crash / CrashLoopBackOff
```bash
kubectl -n glasswing describe pod <pod>          # events, probe failures
kubectl -n glasswing logs <pod> --tail=50        # application error
kubectl -n glasswing logs <pod> --previous       # previous crash
```

### Gateway / MCP issues
```bash
kubectl -n glasswing logs deploy/mcp-gateway --tail=50 | grep -iE 'error|target|403'
kubectl rollout restart deploy/mcp-gateway -n glasswing   # after a target/config change
```
- **Added a target but tools missing?** agentgateway loads config at startup —
  `kubectl rollout restart deploy/mcp-gateway`.
- **Upstream 403 / 0 tools?** the backend rejects the gateway's Host header —
  set allowed-hosts (e.g. `DBHUB_ALLOWED_HOSTS=*`, `PLAYWRIGHT_MCP_ALLOWED_HOSTS=*`).
- **Pod → gateway timing out?** use ClusterIP `mcp-gateway:3000`, NOT NodePort `:30105`.

### Flux not converging
```bash
flux --namespace flux-system get kustomizations,gitrepositories
flux --namespace flux-system reconcile source git glasswing-k8s   # fetch latest
kubectl -n flux-system describe kustomization glasswing           # apply errors
```

### Node inotify exhaustion (EMFILE)
Pods that watch files (fs.watch/inotify) can crash with "too many open files" when
`fs.inotify.max_user_instances` (default 128) is exhausted. Fixed via
`scripts/01-system-prep.sh` (raise to 8192, persisted in `/etc/sysctl.d/k8s.conf`).
Manual: `sudo sysctl -w fs.inotify.max_user_instances=8192`.

## Secrets

Retrieve / rotate / add SealedSecrets — full runbook: [secrets.md](secrets.md).

```bash
# retrieve a key
kubectl get secret <name> -n <ns> -o jsonpath='{.data.<key>}' | base64 -d
```

## Homarr (deprecated 2027-01-01 — replaced by Homepage)

Homarr (`:30101`) was the daily-driver dashboard; **deprecated 2027-01-01** —
Homepage (gethomepage) took over port 30101 as the service directory, and the
orphan homarr postgres tenant was removed (`0ddf0a9`). Historical notes: board
state had been moved off SQLite onto the shared CNPG Postgres (tenant DB
`homarr`, role `homarr`) 2027-01-01 (GOA: one database, CNPG-managed backups);
the `homarr-appdata` PVC held the redis cache + trusted-certificates. One-time
SQLite->Postgres data migration: `scripts/migrate-homarr-to-postgres.py`
(superuser + `session_replication_role=replica`, TRUNCATE CASCADE for a clean
slate, type-convert booleans/timestamps). The orphaned `homarr` DB + role (CR
removed in `0ddf0a9` but database/role left behind) were dropped 2027-01-01
after a final dump (`postgres-backups/<stamp>/homarr.dump`; daily CronJob
dumps ALL databases, 7-day retention).

## Helm upgrades (chart fetch times out → local untar)

```bash
helm pull prometheus-community/kube-prometheus-stack --version 96.13.1 -d /tmp/opencode --untar
helm upgrade kps /tmp/opencode/kube-prometheus-stack -n monitoring --reuse-values --set <key>=<value> --wait --timeout 5m
```

Helm-managed releases (NOT Flux): headlamp, cnpg, kps, loki, promtail, traefik,
sealed-secrets, nvidia-device-plugin. Each installed by its numbered script.

## Custom image build (containerd-native, NO docker)

Build path = nerdctl + buildkitd/buildctl (rootful buildkitd; Ubuntu 26.04 AppArmor
blocks rootless userns). Images import into `k8s.io` containerd namespace.

```bash
# build an image into k8s.io (example: codeintel executor)
sudo nerdctl --namespace k8s.io build -t codeintel-executor:latest services/executor
kubectl rollout restart deploy/codeintel-executor -n glasswing

# import a docker-saved image
docker save glasswing/<img>:<tag> -o /tmp/opencode/img.tar
sudo ctr -n k8s.io images import /tmp/opencode/img.tar
```

> **GOTCHA:** nerdctl 2.x `images ls` returns empty (listing bug) — use
> `ctr -n k8s.io images ls -q` for image-presence checks (match tag as suffix).
> **GOTCHA:** sudo is tty/ppid-keyed — the password is per shell invocation
> (`echo "$SUDO_PW" | sudo -S ...`).

Build scripts: `scripts/16-build-codeintel.sh`, `scripts/17-build-dreaming.sh`
(cross-repo builds via env vars `CODEINTEL_REPO` / `DREAMING_REPO`; idempotent,
`--force` to rebuild).

## Switch the resident NInfer model (single GPU)

Full guide: [ninfer-model-switch.md](ninfer-model-switch.md).

```bash
cd /home/ravik/src_git/glasswing-k8s
make ninfer-list       # switchable profiles
make ninfer-status     # resident (loaded) vs gateway-advertised
make ninfer-switch MODEL=qwen4-35b-a3b-gsq-iq3xxs-uncensored
make ninfer-switch MODEL=muse-glimmer-1.5-30b-iq3xxs
make ninfer-switch MODEL=qwen4-35b-a3b-dealign-uncensored
make ninfer-switch MODEL=muse-glimmer-1.5-30b-nvfp4-uncensored
```

`scripts/switch-model.sh` regenerates `ninfer-config.yaml`, patches `ninfer.yaml`
(cache + image), commits + pushes, Flux-reconciles, waits for rollout, then POLLS
ninfer `/v1/models` + sends a real chat completion. **Clean exit = SWITCH
CONFIRMED.** Registered gateway models: `qwen4-35b-a3b-gsq-iq3xxs-uncensored`,
`muse-glimmer-1.5-30b-iq3xxs`, `qwen4-35b-a3b-dealign-uncensored`,
`muse-glimmer-1.5-30b-nvfp4-uncensored`.

## PostgreSQL tenants + backups

```bash
# add a tenant (logical DB + role on the shared cluster)
./scripts/add-postgres-tenant.sh <db> [role]
# audit tenant-role grants across all tenant DBs (exit 1 if any missing)
./scripts/check-db-grants.sh          # audit only
./scripts/check-db-grants.sh --fix    # audit + re-grant missing privileges
# connect
glasswing-postgres-rw.glasswing.svc:5432/<db>
```

Grant hygiene: objects created by the postgres superuser carry no grants by
default, so a tenant role can silently lose access ("permission denied for
table …") after DB rebuilds/restores or ad-hoc superuser migrations. Every
tenant DB keeps `ALTER DEFAULT PRIVILEGES FOR ROLE postgres → tenant role`;
`check-db-grants.sh` audits table/sequence grants + the default-privilege
presence for all Database CRs. Run it after any DB rebuild/restore.

Backups: daily `pg_dump -Fc` CronJob (03:15) → PVC `postgres-backups`; SeaweedFS
backup CronJob (04:00) → PVC `seaweedfs-backups` (restic snapshot, 7-day retention).
Cluster backup: `cluster-backup` CronJob (04:30, restic) → `/cold/cluster-backup/restic`
(all PVC data, 7-day) + `etcd-snapshot` CronJob (05:00, etcdctl) →
`/cold/cluster-backup/etcd/etcd-snapshot.db` (cluster state). See
[backup.md](backup.md) for the full rebuild/restore runbook. Dreaming runs as a
windmill cron nudge every 6h (see below).

## MCP gateway — add a target

1. Add the target to `manifests/mcp-gateway/mcp-gateway.yaml` (`mcp.targets[]`:
   `name` + `mcp.host`).
2. Deploy the backend stack (`manifests/<name>/`).
3. `kubectl rollout restart deploy/mcp-gateway -n glasswing` (config loads at startup).
4. Verify: `tools/list` shows `<name>_*` tools (prefixed).

Tool names are prefixed per target when there are multiple targets. Register only
**WORKING** stacks.

## Dreaming (memory consolidation — hindsight native, windmill nudge)

> **Repurposed 2027-01-01.** Memory consolidation is **native in Hindsight** (runs
> inside the hindsight API on retain/schedule — dedupes, reconciles overlapping
> memories, retires `status:superseded` material) + **mental-model refresh** (keeps
> curated views current). The windmill dream cycle was repurposed from the legacy
> open-notebook dreamer (`glasswing-dreaming` k8s Job) into a lightweight
> **consolidation nudge** — no Job/kubectl/dreamer image.

Windmill cron (every 6h, `0 0 */6 * * *` Asia/Kolkata — 00:00/06:00/12:00/18:00 IST):
trigger `f/automation/six-hourly-dreaming` runs script `f/automation/dreaming`
(windmill workspace `glasswing`), which nudges consolidation across all banks via
plain REST (lists banks, then `POST .../banks/$b/consolidate` for each) and keeps a
windmill run-history record. On-demand: windmill UI `http://192.168.68.62:30132` →
Scripts → `f/automation/dreaming` → Run, or `POST
/api/w/glasswing/jobs/run_wait_result/p/f/automation/dreaming`. The legacy dreamer
source (`project_glasswing/stacks/dreaming`, `glasswing/dreaming` image via
`scripts/17-build-dreaming.sh`) is unused (kept for reference). Hindsight workers
claim the queued consolidation tasks across replicas.

## App update audit (windmill — consolidated from Dagu 2027-01-01)

Weekly (Mon 09:00 IST, cron trigger `f/automation/mon-check-updates`). Owned by
**windmill** (workspace `glasswing`, script `f/automation/check-updates` — bash;
compares pinned versions vs GitHub releases/latest with a Docker Hub fallback for
tag-based repos) and posts a dated Run memory (`Run - YYYY-MM-DD - check-updates`)
to the glasswing-k8s **Hindsight bank** (REST retain; the API is open/no-auth). The
only secret is `f/automation/GITHUB_TOKEN` (GitHub PAT for release reads), fetched
at runtime via the job's `WM_TOKEN`. On-demand: windmill UI
`http://192.168.68.62:30132` → Scripts → `f/automation/check-updates` → Run, or
`bash scripts/check-updates.sh` (host wrapper triggering the windmill API with the
`windmill-api-token` secret).
`CHECK-HUB`/`UNKNOWN` rows = tag-based repos or no GitHub releases — check Docker
Hub manually. Bump image tags in `manifests/` after reading a report; Flux applies
on commit. The six-hourly HTTP health probe moved with it (windmill cron trigger
`f/automation/six-hourly-health` → script `f/automation/stack-health-check`).

## Verify an MCP endpoint (gateway handshake)

```bash
BASE=http://192.168.68.62:30105/mcp
ACC='Accept: application/json, text/event-stream'
SID=$(curl -si -X POST $BASE -H 'Content-Type: application/json' -H "$ACC" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"1"}}}' \
  | grep -i '^mcp-session-id:' | tr -d '\r' | awk '{print $2}')
curl -s -X POST $BASE -H "mcp-session-id: $SID" -H 'Content-Type: application/json' -H "$ACC" \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
curl -s -X POST $BASE -H "mcp-session-id: $SID" -H 'Content-Type: application/json' -H "$ACC" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | grep '^data:' | sed 's/^data: //'
```
Response is SSE — strip `data:` lines before JSON parse. Expect 99 tools across
6 prefixed targets.

## Prefer MCP tools over shell

For cluster inspection and SQL, prefer the gateway MCP tools over `kubectl`/`psql`
shell brute-force (see [commands.md](commands.md) + AGENTS.md Section 15):
- Cluster state/logs/events → `kubernetes_*` tools.
- SQL/Postgres → `dbhub_*` tools.
Both read-only; mutations via `kubectl`/shell or Flux/Git.