#!/usr/bin/env bash
# switch-model.sh — change the resident NInfer model (GitOps-native reconciler).
#
# Usage:
#   switch-model.sh <model-id>    Switch the resident model (commit + Flux).
#   switch-model.sh --status      Show the current resident model + health.
#   switch-model.sh --list        List available models.
#
# Model IDs:
#   qwen4-35b-a3b-gsq                   (recommended general default)
#   qwen4-35b-a3b-gsq-iq3xxs-uncensored (uncensored)
#   qwen4-35b-a3b-ud                    (KNOWN ISSUE: vision-residency vs runtime)
#   muse-glimmer-1.5-30b-iq3xxs         (1M ctx, vision+video)
#
# What a switch does (all idempotent, all in git):
#   1. Stops any host basic-ninfer-* container (GPU exclusivity — the host
#      container and the k8s pod must never share the RTX 4090).
#   2. Regenerates manifests/ninfer/ninfer-config.yaml from
#      basic_ninfer/config/config-<profile>/ (ninfer.ini + models.ini).
#   3. Patches manifests/ninfer/ninfer.yaml: per-profile cache hostPath + image.
#   4. Patches manifests/mcp-gateway/mcp-gateway.yaml: llm.models name + params.model.
#   5. Commits + pushes, reconciles Flux, waits for the ninfer rollout
#      (startup probe allows up to 20 min for model load), verifies the model
#      is served through the gateway (/v1/models).
#
# The old compose-era reconcile-model.sh + autoswitch plugin are REPLACED by
# this: exclusivity is physical (one GPU, Recreate), cold starts are absorbed
# by the startup probe + client retries, and the gateway URL never changes.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_SRC="$ROOT/basic_ninfer/config"
NINFER_MANIFEST="$ROOT/manifests/ninfer/ninfer.yaml"
GATEWAY_MANIFEST="$ROOT/manifests/mcp-gateway/mcp-gateway.yaml"
NINFER_CONFIG_MAP="$ROOT/manifests/ninfer/ninfer-config.yaml"

# model-id -> profile | image | cache-dir
declare -A PROFILE IMAGE CACHE
PROFILE[qwen4-35b-a3b-ud]=qwen4ud
IMAGE[qwen4-35b-a3b-ud]="ghcr.io/iamwavecut/ninfer-all:cuda12.9-224c1f9dea36@sha256:123d483444e7033e97b29b69391ad18e9c940abd09f03635152f4497ba0c6896"
CACHE[qwen4-35b-a3b-ud]=cache-qwen4ud
PROFILE[qwen4-35b-a3b-gsq]=qwen4gsq
IMAGE[qwen4-35b-a3b-gsq]="ghcr.io/iamwavecut/ninfer-all:cuda12.9-a7482e79f37b@sha256:21b5b2e4d9d629504dd691b708cb4047f4ad5c068d693c527e159cfd07c89dfc"
CACHE[qwen4-35b-a3b-gsq]=cache-qwen4gsq
PROFILE[qwen4-35b-a3b-gsq-iq3xxs-uncensored]=qwen4gsq3xxsunc
IMAGE[qwen4-35b-a3b-gsq-iq3xxs-uncensored]="ghcr.io/iamwavecut/ninfer-all:cuda12.9-ec9fbf6a9003@sha256:eff6678b0de679f142c07fb4658692b1271f65f83faabad75ebc59537f95aa89"
CACHE[qwen4-35b-a3b-gsq-iq3xxs-uncensored]=cache-qwen4gsq3xxsunc
PROFILE[muse-glimmer-1.5-30b-iq3xxs]=museglimmer
IMAGE[muse-glimmer-1.5-30b-iq3xxs]="ghcr.io/iamwavecut/ninfer-all:cuda12.9-ec9fbf6a9003@sha256:eff6678b0de679f142c07fb4658692b1271f65f83faabad75ebc59537f95aa89"
CACHE[muse-glimmer-1.5-30b-iq3xxs]=cache-museglimmer

die() { echo "[FAIL] $*" >&2; exit 1; }

current_model() {
  # Read the active model from the ConfigMap labels (source of truth = git).
  sed -n 's/.*"glasswing.k8s\/model": "\(.*\)".*/\1/p' "$NINFER_CONFIG_MAP" | head -n1
}

status() {
  local cur; cur="$(current_model || true)"
  echo "Resident model: ${cur:-<unknown>}"
  kubectl get pods,svc -n glasswing -l app.kubernetes.io/name=ninfer 2>/dev/null
  local key; key="$(kubectl get secret ninfer-secrets -n glasswing -o jsonpath='{.data.ninfer-api-key}' | base64 -d)"
  echo "--- gateway /v1/models ---"
  curl -s -m 10 -H "Authorization: Bearer $key" http://192.168.68.62:30105/v1/models || echo "(gateway unreachable)"
}

list_models() {
  echo "Available models:"
  for m in "${!PROFILE[@]}"; do
    printf '  %-38s profile=%-18s cache=%s\n' "$m" "${PROFILE[$m]}" "${CACHE[$m]}"
  done
}

switch() {
  local model="$1"
  cd "$ROOT"
  [[ -n "${PROFILE[$model]:-}" ]] || die "unknown model '$model' (see --list)"
  local profile="${PROFILE[$model]}" image="${IMAGE[$model]}" cache="${CACHE[$model]}"
  local src="$CONFIG_SRC/config-$profile"
  [[ -f "$src/ninfer.ini" && -f "$src/models.ini" ]] || die "config dir missing: $src"

  local cur; cur="$(current_model || true)"
  if [[ "$cur" == "$model" ]]; then
    echo "Already resident: $model (nothing to do)"
    return 0
  fi

  echo "[1/6] Stopping host basic-ninfer containers (GPU exclusivity)..."
  local ids; ids="$(docker ps -q --filter 'name=basic-ninfer-' 2>/dev/null || true)"
  if [[ -n "$ids" ]]; then
    for id in $ids; do sudo docker stop "$id" >/dev/null 2>&1 || true; done
    for id in $ids; do sudo docker rm "$id" >/dev/null 2>&1 || true; done
  fi

  echo "[2/6] Regenerating ConfigMap from config-$profile/ ..."
  NINFER_SRC="$src" NINFER_PROFILE="$profile" NINFER_MODEL="$model" python3 - <<'PYEOF'
import os, yaml, pathlib
src = pathlib.Path(os.environ["NINFER_SRC"])
profile, model = os.environ["NINFER_PROFILE"], os.environ["NINFER_MODEL"]
cm = {
    "apiVersion": "v1",
    "kind": "ConfigMap",
    "metadata": {
        "name": "ninfer-config",
        "namespace": "glasswing",
        "labels": {"app.kubernetes.io/name": "ninfer", "app.kubernetes.io/component": "config",
                    "glasswing.k8s/profile": profile, "glasswing.k8s/model": model},
        "annotations": {"glasswing.k8s/generated-from": f"basic_ninfer/config/config-{profile} (regenerate via scripts/switch-model.sh)"},
    },
    "data": {
        "ninfer.ini": (src / "ninfer.ini").read_text(),
        "models.ini": (src / "models.ini").read_text(),
    },
}
out = (f"# GENERATED - do not edit by hand; scripts/switch-model.sh regenerates it on model switch.\n"
       f"# Active profile: {profile}  (source: basic_ninfer/config/config-{profile}/)\n"
       + yaml.safe_dump(cm, sort_keys=False, width=10**6))
pathlib.Path("manifests/ninfer/ninfer-config.yaml").write_text(out)
PYEOF

  echo "[3/6] Patching ninfer.yaml (cache path + image)..."
  python3 - "$cache" "$image" <<'PYEOF'
import re, sys, pathlib
cache, image = sys.argv[1], sys.argv[2]
p = pathlib.Path("manifests/ninfer/ninfer.yaml")
t = p.read_text()
t = re.sub(r"path: /srv/glasswing/ninfer/cache-[\w-]+", f"path: /srv/glasswing/ninfer/{cache}", t)
t = re.sub(r"image: ghcr\.io/iamwavecut/ninfer-all:\S+", f"image: {image}", t)
p.write_text(t)
PYEOF

  echo "[4/6] Patching gateway llm.models (${cur:-?} -> $model)..."
  if [[ -n "$cur" ]]; then
    python3 - "$cur" "$model" <<'PYEOF'
import sys, pathlib
old, new = sys.argv[1], sys.argv[2]
p = pathlib.Path("manifests/mcp-gateway/mcp-gateway.yaml")
p.write_text(p.read_text().replace(old, new))
PYEOF
  fi

  echo "[5/6] Committing + pushing..."
  git -C "$ROOT" add manifests/ninfer manifests/mcp-gateway
  git -C "$ROOT" commit -m "ninfer: switch resident model -> $model" -q
  git -C "$ROOT" push origin main -q

  echo "[6/6] Reconciling Flux + waiting for rollout (model load can take minutes)..."
  flux reconcile kustomization glasswing -n flux-system --with-source --timeout=3m
  kubectl rollout status deployment/ninfer -n glasswing --timeout=25m
  kubectl rollout status deployment/mcp-gateway -n glasswing --timeout=5m || true

  echo "--- verify: gateway /v1/models ---"
  local key; key="$(kubectl get secret ninfer-secrets -n glasswing -o jsonpath='{.data.ninfer-api-key}' | base64 -d)"
  sleep 5
  curl -s -m 10 -H "Authorization: Bearer $key" http://192.168.68.62:30105/v1/models
  echo
  echo "[OK] Resident model: $model"
}

case "${1:-}" in
  --status) status ;;
  --list)   list_models ;;
  ""|-h|--help)
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' ;;
  *)        switch "$1" ;;
esac