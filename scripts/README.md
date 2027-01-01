# Kubernetes Install Scripts

Reproducible, idempotent scripts to install a single-node Kubernetes cluster on Pathfinder.

## Cluster backup / DR

`scripts/dr.sh` — cluster DR / restore orchestrator. Uses the backups on
`/mnt/cold/cluster-backup` (restic PVC repo + etcd snapshot) to rebuild/restore
after a node/disk event. GOA: host `restic` + `sudo nerdctl` (etcdutl/postgres).
Nothing leaves the machine. See [../docs/backup.md](../docs/backup.md) for the
full runbook.

```bash
scripts/dr.sh list                 # list backups (restic snapshots + restorable PVC dirs + etcd)
scripts/dr.sh verify               # verify integrity (restic check + etcdutl status)
scripts/dr.sh restore-all [--dry-run]   # restore ALL PVC data (preview with --dry-run)
scripts/dr.sh restore-pvc <pvc> [--dry-run]  # restore ONE PVC (preview with --dry-run)
scripts/dr.sh restore-etcd         # restore the etcd snapshot (cluster state)
scripts/dr.sh restore-postgres <db> # restore a Postgres tenant (pg_dump -> pg_restore)
scripts/dr.sh rebuild              # full DR: restore-all + restore-etcd + rebuild guide
```

`--dry-run` previews what WOULD be restored (restic ls) without writing. `list`
shows the restorable PVC dirs (use `restore-pvc <pvc>` to restore one).

Requires `SUDO_PASSWORD` env (or prompts on a tty) — the restic repo is root-owned
(the cluster-backup CronJob runs as root). Works pre- AND post-k8s.

## Quick start

```bash
sudo ./scripts/install.sh
```

Or run individual steps:

```bash
sudo ./scripts/00-preflight.sh          # Verify host prerequisites
sudo ./scripts/01-system-prep.sh        # Disable swap, load modules, set sysctl
sudo ./scripts/02-install-k8s.sh        # Install kubeadm, kubelet, kubectl
sudo ./scripts/03-init-cluster.sh       # Initialize single-node control plane
sudo ./scripts/04-install-calico.sh     # Install Calico CNI
sudo ./scripts/05-install-traefik.sh    # Install Traefik ingress
sudo ./scripts/06-install-gpu.sh        # Install NVIDIA device plugin
sudo ./scripts/07-install-observability.sh  # Install metrics-server
sudo ./scripts/08-install-storage.sh    # Install local-path-provisioner
sudo ./scripts/12-install-monitoring.sh # Install Prometheus + Grafana + Loki
sudo ./scripts/13-install-flux.sh       # Install FluxCD (GitOps)
sudo ./scripts/09-verify.sh             # End-to-end verification
```

## What gets installed

| Component | Version | Purpose |
|---|---|---|
| Kubernetes | 1.37.4 | Control plane + kubelet |
| Calico | v3.28.0 | CNI (pod networking + network policy) |
| Traefik | 27.0.0 | Ingress controller (NodePort 32160/32504) |
| NVIDIA device plugin | v0.20.2 | GPU scheduling |
| metrics-server | 0.7.2 | `kubectl top` |
| local-path-provisioner | 0.0.22 | Persistent volumes |
| Sealed Secrets | 2.22.0 | Secret encryption (kubeseal 0.41.2) |
| kube-prometheus-stack | 96.13.1 | Prometheus + Grafana (:30110) + Alertmanager (:30112) |
| Loki | 7.8.0 | Log storage (SingleBinary, filesystem) |
| Promtail | 6.17.1 | Log collection (all pods) |
| FluxCD | 2.10.2 | GitOps — syncs `manifests/` from git |

## Cluster config

| Setting | Value |
|---|---|
| Control plane endpoint | `192.168.68.62` |
| Pod CIDR | `10.42.0.0/16` |
| Service CIDR | `10.96.0.0/12` |
| CRI socket | `unix:///run/containerd/containerd.sock` |
| Node name | `$(hostname)` |

## Idempotency

Every script is safe to re-run:
- **00-preflight**: read-only checks
- **01-system-prep**: skips if already configured
- **02-install-k8s**: skips if packages already installed
- **03-init-cluster**: skips if `/etc/kubernetes/admin.conf` exists
- **04–08**: skip if the component is already running/deployed

To fully reset: `sudo kubeadm reset --force && sudo rm -rf /etc/kubernetes`

## Coexistence with Docker Compose

The existing Glasswing stacks (64 Docker Compose services) keep running alongside Kubernetes:
- K8s pods use containerd directly (not Docker), so no runtime conflict
- Pod CIDR (`10.42.0.0/16`) doesn't overlap with the glasswing Docker bridge (`10.89.0.0/24`)
- Assign k8s NodePorts in a different range to avoid host port conflicts
- Migrate individual stacks to k8s manifests over time

## After install

```bash
# Verify cluster
kubectl get nodes
kubectl get pods -A

# Test a pod
kubectl run test --image=busybox --rm -it --restart=Never -- ping -c 3 kubernetes.default

# Check GPU
kubectl get nodes -o jsonpath='{.items[0].status.capacity.nvidia\.com/gpu}'
```