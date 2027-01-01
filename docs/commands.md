# Commands

Quick-reference cheat-sheet for common operations on glasswing-k8s.

## kubectl — cluster & workload

```bash
# Health
kubectl get nodes
kubectl get pods -A | grep -vE 'Running|Completed'        # non-running pods
kubectl -n glasswing get pods,svc,pvc                     # app services
kubectl top nodes && kubectl top pods -n glasswing        # resource usage

# Logs / inspect
kubectl -n glasswing logs deploy/<svc> --tail=50 -f
kubectl -n glasswing logs <pod> --previous                # previous crash
kubectl -n glasswing describe pod <pod>                   # events / probes
kubectl -n glasswing get deploy <svc> -o yaml             # full spec

# Restart / rollout (mutations — the shell exception for restarts)
kubectl -n glasswing rollout restart deploy/<svc>
kubectl -n glasswing rollout status deploy/<svc> --timeout=120s
kubectl -n glasswing delete pod -l app.kubernetes.io/name=<svc>   # recreate

# Apply a one-off (not Flux-managed)
kubectl apply -f <file>.yaml
kubectl replace -f <file>.yaml
```

## Flux — GitOps

```bash
flux --namespace flux-system get kustomizations,gitrepositories   # convergence
flux --namespace flux-system reconcile source git glasswing-k8s    # fetch latest (do this FIRST)
flux --namespace flux-system reconcile kustomization glasswing     # then apply
kubectl -n flux-system describe kustomization glasswing            # apply errors
```

## Git

```bash
git add manifests/<svc>/ && git commit -m "..." && git push origin main
git log --oneline -5
git status -sb
```

## MCP gateway — handshake + tools

```bash
BASE=http://192.168.68.62:30105/mcp
ACC='Accept: application/json, text/event-stream'

# initialize -> capture session id
SID=$(curl -si -X POST $BASE -H 'Content-Type: application/json' -H "$ACC" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}' \
  | grep -i '^mcp-session-id:' | tr -d '\r' | awk '{print $2}')

# initialized notification
curl -s -X POST $BASE -H "mcp-session-id: $SID" -H 'Content-Type: application/json' -H "$ACC" \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null

# list tools (SSE — strip data: lines)
curl -s -X POST $BASE -H "mcp-session-id: $SID" -H 'Content-Type: application/json' -H "$ACC" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | grep '^data:' | sed 's/^data: //'

# call a tool
curl -s -X POST $BASE -H "mcp-session-id: $SID" -H 'Content-Type: application/json' -H "$ACC" \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"kubernetes_namespaces_list","arguments":{}}}' \
  | grep '^data:' | sed 's/^data: //'
```

Gateway endpoints: MCP `:30105/mcp` · UI `:30105/ui` · LLM `:30105/v1`.

### Call MCP tools from an agent (Code Mode)

```js
// cluster inspection (read-only)
await tools.glasswing["kubernetes_pods_list"]({namespace: "glasswing"})
await tools.glasswing["kubernetes_pods_log"]({name: "<pod>", namespace: "glasswing"})
await tools.glasswing["kubernetes_events_list"]({namespace: "glasswing"})
// SQL (read-only)
await tools.glasswing["dbhub_execute_sql"]({sql: "SELECT count(*) FROM symbols"})
await tools.glasswing["dbhub_search_objects"]({})
// code intelligence
await tools.glasswing["codeintel_find_symbol"]({repo: "glasswing-k8s", query: "..."})
// memory (hindsight)
await tools.glasswing["hindsight_recall"]({bank_id: "glasswing-k8s", query: "...", limit: 5})
await tools.glasswing["hindsight_retain"]({bank_id: "glasswing-k8s", items: [{content: "...", tags: ["type:codemap", "status:active"]}]})
await tools.glasswing["hindsight_reflect"]({bank_id: "glasswing-k8s", query: "..."})
```

## NInfer model switch (single GPU)

```bash
cd /home/ravik/src_git/glasswing-k8s
make ninfer-list        # switchable profiles
make ninfer-status      # resident vs gateway-advertised
make ninfer-switch MODEL=qwen4-35b-a3b-gsq-iq3xxs-uncensored
make ninfer-switch MODEL=muse-glimmer-1.5-30b-iq3xxs
make ninfer-switch MODEL=qwen4-35b-a3b-dealign-uncensored
make ninfer-switch MODEL=muse-glimmer-1.5-30b-nvfp4-uncensored
# verify
curl -s http://192.168.68.62:30105/v1/models -H "Authorization: Bearer test"
```

## LLM gateway (OpenAI-compatible)

```bash
# list models
curl -s http://192.168.68.62:30105/v1/models -H "Authorization: Bearer test"
# chat completion (resident model)
curl -s http://192.168.68.62:30105/v1/chat/completions -H "Authorization: Bearer test" \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen4-35b-a3b-gsq-iq3xxs-uncensored","messages":[{"role":"user","content":"hi"}]}'
# embeddings
curl -s http://192.168.68.62:30105/v1/embeddings -H "Authorization: Bearer test" \
  -H 'Content-Type: application/json' \
  -d '{"model":"bge-small-en-v1.5","input":"hello"}'
```

## PostgreSQL (shared CNPG cluster)

```bash
# add a tenant
./scripts/add-postgres-tenant.sh <db> [role]
# audit tenant-role grants (exit 1 if missing; --fix re-grants)
./scripts/check-db-grants.sh [--fix]
# connect (in-cluster)
glasswing-postgres-rw.glasswing.svc:5432/<db>
# superuser / psql into the PRIMARY instance (replicas are read-only)
PGPOD=$(kubectl -n glasswing get cluster glasswing-postgres -o jsonpath='{.status.targetPrimary}')
kubectl -n glasswing exec -i "$PGPOD" -c postgres -- psql -U postgres -Atc "SELECT datname FROM pg_database WHERE datistemplate=false;"
# preferred for queries: dbhub_* MCP tools (read-only) instead of psql shell
```

## Secrets

```bash
# retrieve a key
kubectl get secret <name> -n <ns> -o jsonpath='{.data.<key>}' | base64 -d
# rotate: re-seal the FULL key set, apply, rollout restart consumers
kubectl create secret generic <name> -n <ns> --dry-run=client \
  --from-literal=key=value -o yaml \
  | kubeseal --controller-name=sealed-secrets --controller-namespace=kube-system --format yaml \
  > manifests/<svc>/<name>-sealed.yaml
```

Full runbook: [secrets.md](secrets.md).

## Build images (containerd-native, NO docker)

```bash
# build into k8s.io namespace
sudo nerdctl --namespace k8s.io build -t <img>:<tag> <context>
# import a docker-saved image
docker save glasswing/<img>:<tag> -o /tmp/opencode/img.tar
sudo ctr -n k8s.io images import /tmp/opencode/img.tar
# presence check (nerdctl 2.x images ls is broken — use ctr)
sudo ctr -n k8s.io images ls -q | grep -E "(^|/)<img>:<tag>$"
# build scripts (cross-repo, idempotent)
sudo bash scripts/16-build-codeintel.sh        # CODEINTEL_REPO env
sudo bash scripts/17-build-dreaming.sh         # DREAMING_REPO env
```

## Dreaming (memory consolidation — windmill-scheduled)

Schedule: every 6h (`0 0 */6 * * *`). The windmill cron trigger
`f/automation/six-hourly-dreaming` runs script `f/automation/dreaming`
(windmill workspace `glasswing`); it renders the Job template and creates the Job
via kubectl (windmill-sa RBAC, `manifests/windmill/windmill-rbac.yaml`; kubectl is
downloaded to the worker's cache PVC on first run).

```bash
# on-demand run: windmill UI http://192.168.68.62:30132 → Scripts → f/automation/dreaming → Run
#   (arg dream_mode: full | dry-run | plan-only)
# or API: curl -X POST .../api/w/glasswing/jobs/run_wait_result/p/f/automation/dreaming -d '{"dream_mode":"plan-only"}'
kubectl get jobs -n glasswing | grep -i dream              # job created by windmill
kubectl logs -n glasswing job/<job-name> -f
```

## Troubleshooting quick hits

```bash
# OOMKilled / probe failures
kubectl -n glasswing describe pod <pod> | grep -A5 -iE 'last state|events'
# ImagePullBackOff
kubectl -n glasswing describe pod <pod> | grep -A3 -i 'pull'
# Flux apply error
kubectl -n flux-system describe kustomization glasswing | grep -A5 -i 'error\|fail'
# Gateway upstream error
kubectl -n glasswing logs deploy/mcp-gateway --tail=50 | grep -iE 'error|403|target'
# Node inotify exhaustion (EMFILE)
cat /proc/sys/fs/inotify/max_user_instances    # expect 8192 (scripts/01-system-prep.sh)
sudo sysctl -w fs.inotify.max_user_instances=8192
```

## Conventions

- **TZ:** Asia/Kolkata (all services).
- **NodePorts:** app 30100+ (next: 30137); monitoring 30110-30112; traefik 32160/32504.
- **Pod → gateway:** ClusterIP `mcp-gateway:3000` (NOT NodePort `:30105`).
- **sudo:** tty/ppid-keyed — password per shell invocation (`echo "$SUDO_PW" | sudo -S ...`).
- **Prefer MCP tools** (`kubernetes_*`, `dbhub_*`, `codeintel_*`, `hindsight_*`, `flux_*`) over shell brute-force.