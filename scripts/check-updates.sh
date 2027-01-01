#!/usr/bin/env bash
# check-updates.sh — host wrapper: triggers the canonical windmill script
# f/automation/check-updates (windmill workspace glasswing, glasswing-k8s).
# The schedule lives in windmill (Mon 09:00 IST, cron trigger
# f/automation/mon-check-updates; runs/logs/history in the windmill UI).
# The script posts a dated Run memory to the glasswing-k8s Hindsight bank (REST retain).
# Auth: windmill API token from the windmill-api-token secret (SealedSecret).
# On-demand audit:  bash scripts/check-updates.sh
set -euo pipefail
TOKEN=$(kubectl get secret windmill-api-token -n glasswing -o jsonpath='{.data.token}' | base64 -d)
curl -sf -X POST "http://192.168.68.62:30132/api/w/glasswing/jobs/run_wait_result/p/f/automation/check-updates" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"args":{}}'
echo