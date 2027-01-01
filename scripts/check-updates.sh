#!/usr/bin/env bash
# check-updates.sh — compare pinned app versions against upstream latest.
# Sources: GitHub releases (tagged repos) + Docker Hub latest tags (fallback).
# Usage: bash scripts/check-updates.sh
# NOTE: unauthenticated GitHub API = 60 req/hr; add GITHUB_TOKEN env if rate-limited.
set -euo pipefail

norm() { echo "${1#v}"; }

# app|repo-or-dockerhub|pinned
APPS=(
  "homarr|homarr-labs/homarr|v2.17.1"
  "agentgateway|agentgateway/agentgateway|v1.8.1"
  "uptime-kuma|louislam/uptime-kuma|2.5.13"
  "open-webui|open-webui/open-webui|v0.13.5"
  "memos|neosmemo/memos|26.11.3"
  "glance|glanceapp/glance|v0.8.8"
  "cyberchef|gchq/cyberchef|11.5.0"
  "dagu|dagucloud/dagu|2.28.1"
  "seaweedfs|chrislusf/seaweedfs|4.59"
  "cloudbeaver|dbeaver/cloudbeaver|26.3.1"
  "stirling-pdf|stirlingtools/Stirling-PDF|3.2.2"
  "excalidraw|excalidraw/excalidraw|sha-67fe156"
  "it-tools|corentinth/it-tools|2024.10.22-7ca5933"
  "actual-budget|actualbudget/actual-server|26.12.0"
  "enigma|boopboopboop/enigma|1.6.0"
  "vaultwarden|vaultwarden/server|1.38.0"
  "mealie|mealie-recipes/mealie|v3.33.0"
  "patzer|sikamikanikobg/patzer|7.27.0"
  "headlamp|headlamp-k8s/headlamp|0.47.0"
  "cloudnative-pg|cloudnative-pg/cloudnative-pg|1.31.0"
  "loki|grafana/loki|3.6.21"
  "grafana-kps|prometheus-community/kube-prometheus-stack|96.13.1"
  "prometheus|prometheus/prometheus|"
  "alertmanager|prometheus/alertmanager|"
  "traefik|traefik/traefik|"
  "restic|restic/restic|0.20.0"
  "surrealdb|surrealdb/surrealdb|v2"
  "freshrss|FreshRSS/FreshRSS|1.30.4"
  "open-notebook|lfnovo/open_notebook|v1-latest"
  "TEI|huggingface/text-embeddings-inference|cpu-1.9.4"
)

AUTH=()
[ -n "${GITHUB_TOKEN:-}" ] && AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")

printf "%-18s %-24s %-24s %-12s %s\n" APP PINNED LATEST PUBLISHED STATE
for entry in "${APPS[@]}"; do
  IFS='|' read -r app repo pinned <<< "$entry"
  tag=""; date=""
  # GitHub releases/latest first
  resp=$(curl -s "${AUTH[@]}" "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null || echo '{}')
  tag=$(echo "$resp" | python3 -c "import json,sys; print(json.load(sys.stdin).get('tag_name',''))" 2>/dev/null || true)
  date=$(echo "$resp" | python3 -c "import json,sys; print(json.load(sys.stdin).get('published_at','')[:10])" 2>/dev/null || true)
  # fallback: Docker Hub latest tag date (version unknown for tag-based repos)
  if [ -z "$tag" ]; then
    hub=$(curl -s "https://hub.docker.com/v2/repositories/${repo}/tags/latest" 2>/dev/null || echo '{}')
    hdate=$(echo "$hub" | python3 -c "import json,sys; print(json.load(sys.stdin).get('last_updated','')[:10])" 2>/dev/null || true)
    [ -n "$hdate" ] && { printf "%-18s %-24s %-24s %-12s %s\n" "$app" "${pinned:-?}" "(tag-based)" "$hdate" "CHECK-HUB"; continue; }
  fi
  [ -z "$tag" ] && { printf "%-18s %-24s %-24s %-12s %s\n" "$app" "${pinned:-?}" "?" "?" "UNKNOWN"; continue; }
  if [ -n "$pinned" ] && [ "$(norm "$tag")" = "$(norm "$pinned")" ]; then
    printf "%-18s %-24s %-24s %-12s %s\n" "$app" "$pinned" "$tag" "$date" "current"
  else
    printf "%-18s %-24s %-24s %-12s %s\n" "$app" "${pinned:-?}" "$tag" "$date" "UPDATE"
  fi
done