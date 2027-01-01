#!/usr/bin/env bash
# check-updates.sh — host wrapper: runs the canonical in-pod audit script
# (dagu-dags ConfigMap key `check-updates.sh`) via kubectl exec. Single source
# of truth; the check-updates Dagu DAG runs the same script weekly (Mon 09:00 IST)
# and posts a dated Run note to the glasswing-k8s Open Notebook notebook.
# On-demand audit:  bash scripts/check-updates.sh
set -euo pipefail
kubectl exec -n glasswing deploy/dagu -- bash /dags/check-updates.sh