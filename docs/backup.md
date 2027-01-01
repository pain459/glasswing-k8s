# Cluster Backup & Rebuild Runbook

Single-node kubeadm cluster (`pathfinder`), GitOps via Flux. **GOA**: reuses
platform components (restic — already used for SeaweedFS; `seaweedfs-s3-secrets`
restic-password). No new operator (Velero/K8up judged overkill for single-node
+ local-path hostPath storage). Nothing leaves the machine — all backups land on
the cold-storage mount `/mnt/cold` (a separate 3.6T disk; `cluster-backup/` is
our dedicated folder; existing `/cold` data untouched).

## What is backed up (the rebuild blueprint)

| Layer | What | Tool / target | Retention |
|---|---|---|---|
| **Cluster state (declarative)** | manifests (Deployments, Services, CronJobs, RBAC, CNPG, SealedSecrets…) | **git repo** (`glasswing-k8s`, pushed to GitHub) | git history (source of truth) |
| **Cluster state (runtime)** | etcd snapshot (sealed-secrets resolution, HNC status, generated CNPG secrets…) | `etcd-snapshot` CronJob → `/cold/cluster-backup/etcd/etcd-snapshot.db` | latest (overwrite) |
| **PVC data (all apps)** | every local-path PVC hostPath dir | `cluster-backup` CronJob (restic) → `/cold/cluster-backup/restic` | 7 daily (`--keep-daily 7 --prune`) |
| **Postgres (logical)** | all tenant DBs | `postgres-backup` CronJob (`pg_dump -Fc`) → PVC `postgres-backups` | 7 daily |
| **SeaweedFS (S3 data)** | codeintel shards/corpus | `seaweedfs-backup` CronJob (restic) → PVC `seaweedfs-backups` | 7 daily |

Why restic (not Velero/K8up): single-node + `local-path` PVs are **hostPath**
(Velero FSB excludes hostPath; K8up needs an operator + doesn't back up k8s
objects). Homelab consensus: etcd-snapshot + restic of the PV mount point. The
`cluster-backup` CronJob mounts `/opt/local-path-provisioner` (hostPath, ro) and
restic's **all** PVC data in one shot (no per-PVC mounting, no RWO contention).
It excludes the `seaweedfs-backups` PVC (a restic repo — avoid repo-in-repo);
its DATA is in `seaweedfs-data`, which IS backed up.

## CronJobs

| CronJob | Schedule (UTC) | Namespace | Target |
|---|---|---|---|
| `postgres-backup` | `15 3 * * *` | glasswing | PVC `postgres-backups` (pg_dump) |
| `seaweedfs-backup` | `0 4 * * *` | glasswing | PVC `seaweedfs-backups` (restic) |
| `cluster-backup` | `30 4 * * *` | glasswing | `/cold/cluster-backup/restic` (restic, all PVCs) |
| `etcd-snapshot` | `0 5 * * *` | glasswing | `/cold/cluster-backup/etcd/etcd-snapshot.db` (etcdctl) |

Staggered to avoid I/O contention. `concurrencyPolicy: Forbid`, `backoffLimit: 2`.

The `etcd-snapshot` CronJob uses `hostNetwork: true` (etcd listens client-urls on
`127.0.0.1:2379` only) + peer certs (`/etc/kubernetes/pki/etcd/peer.{crt,key}`,
clientAuth EKU) for client auth. The etcd image is **distroless** (no shell) —
`etcdctl` is invoked directly via `command:`; the subcommand is `snapshot save`
(two words), NOT `snapshot-save`.

## Verify a backup ran

```bash
# CronJob schedules + last run
kubectl get cronjobs -n glasswing | grep -E 'postgres-backup|seaweedfs-backup|cluster-backup|etcd-snapshot'
# recent Jobs (success/fail)
kubectl get jobs -n glasswing --sort-by=.metadata.creationTimestamp | grep -iE 'backup|etcd-snapshot' | tail
# restic snapshots + integrity (one-off pod mounting the repo)
PASS=$(kubectl get secret seaweedfs-s3-secrets -n glasswing -o jsonpath='{.data.restic-password}' | base64 -d)
kubectl run restic-check -n glasswing --rm -i --restart=Never \
  --image=restic/restic:0.20.0 \
  --overrides='{"spec":{"containers":[{"name":"r","image":"restic/restic:0.20.0","command":["/bin/sh","-c"],"args":["restic snapshots"],"env":[{"name":"RESTIC_REPOSITORY","value":"/repo"},{"name":"RESTIC_PASSWORD","value":"'"$PASS"'"}],"volumeMounts":[{"name":"repo","mountPath":"/repo"}]}],"volumes":[{"name":"repo","hostPath":{"path":"/mnt/cold/cluster-backup/restic"}}]}}'
# etcd snapshot present?
ls -la /mnt/cold/cluster-backup/etcd/   # sudo if needed
```

## Trigger manually

```bash
kubectl create job --from=cronjob/cluster-backup  cluster-backup-manual  -n glasswing
kubectl create job --from=cronjob/etcd-snapshot   etcd-snapshot-manual   -n glasswing
kubectl create job --from=cronjob/postgres-backup postgres-backup-manual -n glasswing
kubectl create job --from=cronjob/seaweedfs-backup seaweedfs-backup-manual -n glasswing
```

## DR script (`scripts/dr.sh`)

The restore flows above are automated by `scripts/dr.sh` (GOA: host restic +
`sudo nerdctl` for etcdutl/postgres; works pre- AND post-k8s; nothing leaves the
machine). Requires `SUDO_PASSWORD` env (the restic repo is root-owned — the
cluster-backup CronJob runs as root):

```bash
SUDO_PASSWORD=<pw> scripts/dr.sh list               # list backups (restic + restorable PVC dirs + etcd)
SUDO_PASSWORD=<pw> scripts/dr.sh verify             # verify (restic check + etcdutl status)
SUDO_PASSWORD=<pw> scripts/dr.sh restore-all --dry-run   # preview ALL PVC restore
SUDO_PASSWORD=<pw> scripts/dr.sh restore-all         # restore ALL PVC data
SUDO_PASSWORD=<pw> scripts/dr.sh restore-pvc <pvc> --dry-run  # preview ONE PVC
SUDO_PASSWORD=<pw> scripts/dr.sh restore-pvc <pvc>   # restore ONE PVC (bridges PV uuid)
SUDO_PASSWORD=<pw> scripts/dr.sh restore-etcd        # restore etcd snapshot
SUDO_PASSWORD=<pw> scripts/dr.sh restore-postgres <db> # restore a Postgres tenant
SUDO_PASSWORD=<pw> scripts/dr.sh rebuild             # full DR: restore-all + etcd + guide
```

`--dry-run` previews what WOULD be restored (`restic ls`) without writing. `list`
lists the restorable PVC dirs (use `restore-pvc <pvc>` to restore one).

Gotchas the script handles: etcd 3.7's `etcdctl snapshot` has only `save`
(status/restore live in `etcdutl`); restic restore needs the `latest` snapshotID;
the pg_dumps are at the postgres-backups PVC ROOT (no `backups/` prefix — the
pod's `/backups` IS the PVC root); pg_restore needs the `-rw` ClusterIP (the
`--network host` container can't resolve k8s service DNS); `sudo` here doesn't
cache tickets (use `sudo -S` with a piped password).

## Restore (rebuild scenarios)

### A. Rebuild the cluster on the same node (disk intact / re-image)
1. Reinstall kubeadm + Flux bootstrap (the repo's bootstrap manifests).
2. `git clone` the repo; Flux `Kustomization/glasswing` (path=`manifests`)
   re-applies **all** manifests (cluster state is declarative in git).
3. SealedSecrets re-seal automatically (sealed-secrets controller); runtime
   secrets resolve from the cluster state.
4. Restore PVC data (see C). Restore etcd only if you need runtime state back.

### B. Restore PVC data (a single app, or all)
```bash
PASS=$(kubectl get secret seaweedfs-s3-secrets -n glasswing -o jsonpath='{.data.restic-password}' | base64 -d)
# list snapshots
kubectl run restic-restore -n glasswing --rm -i --restart=Never \
  --image=restic/restic:0.20.0 \
  --overrides='{"spec":{"containers":[{"name":"r","image":"restic/restic:0.20.0","command":["/bin/sh","-c"],"args":["restic snapshots --latest 3"],"env":[{"name":"RESTIC_REPOSITORY","value":"/repo"},{"name":"RESTIC_PASSWORD","value":"'"$PASS"'"}],"volumeMounts":[{"name":"repo","mountPath":"/repo"},{"name":"out","mountPath":"/restore"}]}],"volumes":[{"name":"repo","hostPath":{"path":"/mnt/cold/cluster-backup/restic"}},{"name":"out","hostPath":{"path":"/opt/local-path-provisioner","type":"Directory"}}]}}'
# restore ONE app's PVC data into its hostPath dir:
#   restic restore <snapshot-id> --include '/source/pvc-<uuid>_glasswing_<app>' --target /restore
#   (the PVC dir name is pvc-<uuid>_glasswing_<pvcname>; restore to where the rebuilt
#    local-path dir lives, then let the app's Deployment re-bind the PVC)
```
For a single PVC, restore into its specific hostPath dir
(`/opt/local-path-provisioner/pvc-<uuid>_glasswing_<app>`), then recreate the
PVC/PV (or let Flux re-apply; the PV is hostPath-backed so the data is already
in place). RWO: stop the consuming pod first.

### C. Restore etcd (cluster state, runtime)
```bash
etcdctl snapshot restore /mnt/cold/cluster-backup/etcd/etcd-snapshot.db \
  --name pathfinder \
  --initial-cluster pathfinder=https://127.0.0.1:2380 \
  --initial-advertise-peer-urls https://127.0.0.1:2380 \
  --data-dir /var/lib/etcd-restored
# point the etcd static pod at the restored data-dir + /etc/kubernetes/pki/etcd certs
```
etcd snapshot = **latest only** (fixed name, overwrite). For history, point a
restic repo at `/cold/cluster-backup/etcd/` (retains daily copies). The git
manifests are the primary cluster-state source; etcd is belt-and-suspenders for
runtime state not in git.

### D. Restore Postgres (logical, a tenant)
```bash
# pg_dump files are in PVC postgres-backups (daily, /backups/<stamp>/<db>.dump)
kubectl -n glasswing cp <pod>:/backups/<stamp>/<db>.dump /tmp/<db>.dump
# pg_restore --clean --if-exists -d <db> /tmp/<db>.dump  (into a fresh tenant DB)
```
Also a second off-disk copy via the `cluster-backup` restic (postgres-backups PVC
is included in the restic backup).

## Notes / gotchas
- **hostPath, not local PV**: all `local-path` PVs are `hostPath` under
  `/opt/local-path-provisioner/`. Velero FSB would exclude them — hence restic of
  the host dir directly (captures every PVC in one shot).
- **crash-consistent, not point-in-time**: restic reads the live hostPath dir
  while pods write. DB consistency is handled by the separate `pg_dump` (logical)
  + SeaweedFS restic; app PVCs are fine at crash-consistency for homelab.
- **`/mnt/cold` is a separate disk** (3.6T, ~2.3T free) — off the main data disk
  (`/opt/local-path-provisioner` on `/`). Nothing leaves the machine.
- **restic password** = `seaweedfs-s3-secrets` `restic-password` (reused, GOA —
  same key, different repo on `/cold`).
- **chown**: `/mnt/cold/cluster-backup` is chowned to `65534:65534` (nobody);
  the restic + etcd images run as root → write fine.