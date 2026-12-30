# Kubernetes Install Scripts

Reproducible, idempotent scripts to install a single-node Kubernetes cluster on Pathfinder.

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
sudo ./scripts/09-verify.sh             # End-to-end verification
```

## What gets installed

| Component | Version | Purpose |
|---|---|---|
| Kubernetes | 1.37.4 | Control plane + kubelet |
| Calico | v3.28.0 | CNI (pod networking + network policy) |
| Traefik | 27.0.0 | Ingress controller |
| NVIDIA device plugin | v0.14.5 | GPU scheduling |
| metrics-server | 0.7.2 | `kubectl top` |
| local-path-provisioner | 0.0.22 | Persistent volumes |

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