# Secrets runbook — retrieval, rotation, addition

How Glasswing handles secrets on Kubernetes. Rarely needed, so written down once.

## How it works

```
plaintext value  ──kubeseal──▶  SealedSecret YAML (committed to git, encrypted)
                                      │  sealed-secrets controller (kube-system)
                                      ▼
                                regular Secret (per namespace)  ──▶  pods (envFrom/secretKeyRef)
```

- **Git holds only the sealed form** — plaintext never gets committed.
- **The cluster Secret is the runtime source of truth**; the sealed YAML in git is
  the recoverable source of truth. They stay in sync because git drives the cluster (Flux).
- Sealing is **one-way**: you can always retrieve the plaintext from the cluster,
  but you can never unseal the committed YAML without cluster access.

## Current secrets inventory

| SealedSecret (git) | Secret (cluster) | Namespace | Keys | Used by |
|---|---|---|---|---|
| `manifests/monitoring/grafana-admin-sealed.yaml` | `grafana-admin-credentials` | `monitoring` | `admin-user`, `admin-password` | Grafana (kps helm) |
| `manifests/postgres/hindsight-secrets.yaml` | `hindsight-secrets` | `glasswing` | `username`, `password` (CNPG basic-auth) | CNPG `DatabaseRole/hindsight` + `hindsight` (DATABASE_URL) |
| `manifests/postgres/agentgateway-db-secrets.yaml` | `agentgateway-db-secrets` | `glasswing` | `username`, `password` (CNPG basic-auth), `db-password` (gateway env) | CNPG `DatabaseRole/agentgateway` + `mcp-gateway` |
| `manifests/postgres/glasswing-postgres-superuser.yaml` | `glasswing-postgres-superuser` | `glasswing` | `username` (`postgres`), `password` | CNPG superuser + `postgres-backup` CronJob |

Tenant secrets created by `scripts/add-postgres-tenant.sh` follow the same
`kubernetes.io/basic-auth` pattern (`username`, `password`) and carry the
`cnpg.io/reload: "true"` label so password changes apply promptly.

Check sync status: `kubectl get sealedsecret -A` (STATUS should be `True`).

## Retrieve a plaintext value

The unsealed Secret lives in the cluster — decode the key you need:

```bash
# Grafana admin password
kubectl get secret grafana-admin-credentials -n monitoring \
  -o jsonpath='{.data.admin-password}' | base64 -d

# Hindsight CNPG tenant DB password (hindsight connects via DATABASE_URL)
kubectl get secret hindsight-secrets -n glasswing \
  -o jsonpath='{.data.password}' | base64 -d
```

List all keys of a secret first if unsure:

```bash
kubectl get secret hindsight-secrets -n glasswing -o json | jq '.data | keys'
```

## Rotate a value (same keys)

1. Generate or pick the new value.
2. Re-seal (same Secret name → replaces `encryptedData` in place):

```bash
NEW_PASSWORD="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)"

kubectl create secret generic hindsight-secrets -n glasswing \
  --dry-run=client \
  --from-literal=username="hindsight" \
  --from-literal=password="$NEW_PASSWORD" \
  # ... repeat --from-literal for the OTHER keys with their current values
  #     (retrieve them first — sealed YAML can't be unsealed!) \
  -o yaml | kubeseal \
    --controller-name=sealed-secrets \
    --controller-namespace=kube-system \
    --format yaml \
  > manifests/postgres/hindsight-secrets.yaml
```

3. `kubectl apply -f <sealed file>` (or commit + let Flux sync).
4. **Restart consumers** — env-var secrets are read at pod start:
   `kubectl rollout restart deployment/<name> -n <ns>`.

> ⚠️ Rotating a CNPG tenant password also rotates the DB role's password
> (CNPG `DatabaseRole` + `cnpg.io/reload`), so restart the consumer (e.g.
> hindsight) so its `DATABASE_URL` picks up the new value. Rotate deliberately.

## Add a secret for a new service

```bash
kubectl create secret generic <name> -n glasswing \
  --dry-run=client \
  --from-literal=key1=value1 \
  --from-literal=key2=value2 \
  -o yaml | kubeseal \
    --controller-name=sealed-secrets \
    --controller-namespace=kube-system \
    --format yaml \
  > manifests/<service>/<name>-sealed.yaml
```

Then reference it in the workload manifest:

```yaml
env:
  - name: KEY1
    valueFrom:
      secretKeyRef:
        name: <name>
        key: key1
```

Commit the sealed YAML → Flux syncs it → the controller unseals it into the
namespace as a regular Secret before the workload starts.

## Gotchas

- **kubeseal flags matter**: `--controller-name=sealed-secrets
  --controller-namespace=kube-system` (see `scripts/10-install-sealed-secrets.sh`).
  Wrong flags → sealed for a different cert → `UnsealedSecret` errors.
- **SealedSecrets are namespace-scoped** — the manifest's `metadata.namespace`
  must match where the workload reads it.
- **`kubectl apply` on a SealedSecret replaces `encryptedData` wholesale** —
  include ALL keys you want kept (re-seal from the full set, not one key).
- Plaintext in shell history: prefix commands with a space (or use `HISTCONTROL=ignorespace`)
  when pasting values interactively.
- The old compose stacks pulled secrets from **Infisical** — that path is gone on
  k8s; the sealed Secret IS the store now. Values migrated from Infisical only
  once, at creation time.