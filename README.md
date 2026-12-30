# glasswing-k8s

Project Glasswing on Kubernetes.

## Contents

- `scripts/` — Reproducible, idempotent install scripts for a single-node kubeadm cluster
- `basic_ninfer/` — Standalone NInfer model runner (Docker Compose, runs alongside k8s)
- `manifests/` — Kubernetes manifests for workloads

## Install

```bash
sudo ./scripts/install.sh
```

See `scripts/README.md` for details, individual steps, and cluster config.
