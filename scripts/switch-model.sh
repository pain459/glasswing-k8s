#!/usr/bin/env bash
# switch-model.sh — change the resident NInfer model (GitOps-native reconciler).
#
# Usage:
#   bash scripts/switch-model.sh <model-id>     Switch resident model (commit+Flux+wait+verify).
#   bash scripts/switch-model.sh --status       Show resident (loaded) vs advertised models.
#   bash scripts/switch-model.sh --list         List switchable model profiles.
#   make ninfer-status                          (same, via Makefile)
#   make ninfer-switch MODEL=<model-id>         (same, via Makefile)
#
# Model IDs (switchable profiles):
#   qwen4-35b-a3b-gsq-iq3xxs-uncensored  (uncensored)          [registered in gateway]
#   muse-glimmer-1.5-30b-iq3xxs          (1M ctx, vision)      [registered in gateway]
#   qwen4-35b-a3b-dealign-uncensored     (uncensored, DealignAI weights) [registered in gateway]
#   muse-glimmer-1.5-30b-nvfp4-uncensored (uncensored, NVFP4, 131K ctx) [registered in gateway]
#   qwen4-35b-a3b-gsq                    (general default)     [not registered by default]
#   qwen4-35b-a3b-ud                     (KNOWN BOOT ISSUE: vision-residency vs runtime)
#
# What a switch does (all idempotent, all in git):
#   1. Stops any host basic-ninfer-* container (GPU exclusivity).
#   2. Regenerates manifests/ninfer/ninfer-config.yaml from basic_ninfer/config/config-<profile>/.
#   3. Patches manifests/ninfer/ninfer.yaml (cache hostPath + image).
#   4. (Gateway model list is pre-registered; only the ninfer backend changes.)
#   5. Commits + pushes, reconciles Flux, waits for rollout (model load can take minutes).
#   6. WAITS + VERIFIES: polls ninfer /v1/models until the target is loaded, then sends a
#      real chat completion through the gateway and asserts the served model + content.
#      The command exits non-zero on timeout/mismatch — so a clean exit = switch confirmed.
#   7. SYNCS the global opencode config (~/.config/opencode/opencode.json) default model
#      to the new resident model, so opencode works from ANY directory after a switch
#      (provider glasswing -> agentgateway; no per-directory project configs needed).
#
# Single-GPU reality: ONLY the resident model is loaded. Non-resident registered names
# return "model ... not found" at the backend until switched.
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
PROFILE[qwen4-35b-a3b-dealign-uncensored]=qwen4dealignunc
IMAGE[qwen4-35b-a3b-dealign-uncensored]="ghcr.io/iamwavecut/ninfer-all:cuda12.9-ec9fbf6a9003@sha256:eff6678b0de679f142c07fb4658692b1271f65f83faabad75ebc59537f95aa89"
CACHE[qwen4-35b-a3b-dealign-uncensored]=cache-qwen4dealignunc
PROFILE[muse-glimmer-1.5-30b-nvfp4-uncensored]=museglimmerunc
IMAGE[muse-glimmer-1.5-30b-nvfp4-uncensored]="ghcr.io/iamwavecut/ninfer-all:cuda12.9-ec9fbf6a9003@sha256:eff6678b0de679f142c07fb4658692b1271f65f83faabad75ebc59537f95aa89"
CACHE[muse-glimmer-1.5-30b-nvfp4-uncensored]=cache-museglimmerunc

die() { echo "[FAIL] $*" >&2; exit 1; }

current_model() {
  # Read the active model from the ConfigMap labels (source of truth = git).
  # yaml.safe_dump writes the label as a PLAIN scalar (no quotes) — parse via
  # YAML, not sed, so both quoted and unquoted forms resolve.
  python3 -c "import yaml; print(yaml.safe_load(open('$NINFER_CONFIG_MAP'))['metadata']['labels'].get('glasswing.k8s/model', ''))" 2>/dev/null || true
}

status() {
  local cur; cur="$(current_model || true)"
  echo "Resident model (config): ${cur:-<unknown>}"
  kubectl get pods,svc -n glasswing -l app.kubernetes.io/name=ninfer 2>/dev/null || true
  local key; key="$(kubectl get secret ninfer-secrets -n glasswing -o jsonpath='{.data.ninfer-api-key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
  [ -n "$key" ] || { echo "(ninfer-secrets not readable)"; return 0; }
  echo "--- ninfer /v1/models (actual loaded) ---"
  local served
  served="$(kubectl exec -n glasswing deploy/ninfer -- curl -sf -m 10 -H "Authorization: Bearer $key" http://127.0.0.1:8080/v1/models 2>/dev/null || true)"
  if [ -n "$served" ]; then
    echo "$served" | python3 -c "import sys,json; d=json.load(sys.stdin); ids=[m['id'] for m in d.get('data',[])]; print('loaded:', ids)"
  else
    echo "(ninfer not reachable / model not loaded yet)"
  fi
  echo "--- gateway /v1/models (advertised) ---"
  curl -s -m 10 -H "Authorization: Bearer $key" http://192.168.68.62:30105/v1/models || echo "(gateway unreachable)"
  echo
}

list_models() {
  echo "Available models:"
  for m in "${!PROFILE[@]}"; do
    printf '  %-38s profile=%-18s cache=%s\n' "$m" "${PROFILE[$m]}" "${CACHE[$m]}"
  done
}

# Sync the global opencode config's default model to the resident model so
# opencode works from any directory (universal fix: no per-directory project
# configs; provider glasswing -> agentgateway :30105/v1). Only rewrites the
# "model" field when the target is registered in the global config's provider.
sync_opencode() {
  local model="$1"
  local cfg="$HOME/.config/opencode/opencode.json"
  [ -f "$cfg" ] || { echo "[opencode] no global config at $cfg (skip)"; return 0; }
  python3 - "$cfg" "$model" <<'PYEOF'
import json, sys, pathlib
cfg_path, model = pathlib.Path(sys.argv[1]), sys.argv[2]
cfg = json.loads(cfg_path.read_text())
models = cfg.get("providers", {}).get("glasswing", {}).get("models", {})
if model in models:
    cfg["model"] = f"glasswing/{model}"
    cfg_path.write_text(json.dumps(cfg, indent=2) + "\n")
    print(f"[opencode] global config default model -> glasswing/{model}")
else:
    print(f"[opencode] '{model}' not registered in the global config (skip; pick it manually)")
PYEOF
}

switch() {
  local model="$1"
  cd "$ROOT"
  [[ -n "${PROFILE[$model]:-}" ]] || die "unknown model '$model' (see --list)"
  local profile="${PROFILE[$model]}" image="${IMAGE[$model]}" cache="${CACHE[$model]}"
  local src="$CONFIG_SRC/config-$profile"
  [[ -f "$src/ninfer.ini" && -f "$src/models.ini" ]] || die "config dir missing: $src"

  local cur; cur="$(current_model || true)"
  local force_reload="${FORCE_RELOAD:-0}"
  local manifest_changed=0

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

  echo "[4/6] Gateway llm.models: all models pre-registered (no patch needed; resident = ninfer backend)."

  echo "[5/6] Committing + pushing..."
  git -C "$ROOT" add manifests/ninfer manifests/mcp-gateway
  if git -C "$ROOT" diff --cached --quiet; then
    echo "  (no manifest changes)"
  else
    manifest_changed=1
    git -C "$ROOT" commit -m "ninfer: switch resident model -> $model" -q
    git -C "$ROOT" push origin main -q
    echo "  pushed manifest changes"
  fi

  # If same model is already loaded and no manifest changes requested, we can exit early.
  # If manifests changed (e.g. config-only tweak for same model) we must force a rollout.
  if [[ "$cur" == "$model" && "$manifest_changed" -eq 0 && "$force_reload" -ne 1 ]]; then
    local key_chk; key_chk="$(kubectl get secret ninfer-secrets -n glasswing -o jsonpath='{.data.ninfer-api-key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
    local pod_chk served_chk=""
    pod_chk="$(kubectl get pods -n glasswing -l app.kubernetes.io/name=ninfer --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null || true)"
    if [ -n "$key_chk" ] && [ -n "$pod_chk" ]; then
      served_chk="$(kubectl exec -n glasswing "$pod_chk" -- curl -sf -m 5 -H "Authorization: Bearer $key_chk" http://127.0.0.1:8080/v1/models 2>/dev/null || true)"
    fi
    if echo "$served_chk" | python3 -c "import sys,json; d=json.load(sys.stdin); ids=[m['id'] for m in d.get('data',[])]; raise SystemExit(0 if '$model' in ids else 1)" 2>/dev/null; then
      echo "Already resident and serving: $model (no manifest changes). Nothing to do."
      sync_opencode "$model"
      return 0
    fi
    echo "  Model config unchanged but model is NOT serving — continuing to reconcile+wait."
  fi

  echo "[6/6] Triggering Flux reconcile (best-effort) and waiting for model load..."
  # Trigger reconcile but don't block the whole switch on Flux's reconcile timeout.
  # The push already happened — Flux will pick it up. We watch the actual rollout below.
  flux reconcile kustomization glasswing -n flux-system --with-source --timeout=2m 2>&1 | sed 's/^/  /' \
    || echo "  (reconcile timed out/failed — continuing; watching rollout directly)"

  # If config changed but the Deployment spec didn't (ConfigMap-only change),
  # Kubernetes won't roll the pod. Force a restart so the new ConfigMap is picked up.
  if [ "$manifest_changed" -eq 1 ]; then
    echo "  Forcing ninfer rollout restart to pick up config/manifest changes..."
    kubectl rollout restart deployment/ninfer -n glasswing 2>&1 | sed 's/^/  /' || true
  elif [ "$force_reload" -eq 1 ]; then
    echo "  FORCE_RELOAD=1: restarting ninfer..."
    kubectl rollout restart deployment/ninfer -n glasswing 2>&1 | sed 's/^/  /' || true
  fi

  local key
  key="$(kubectl get secret ninfer-secrets -n glasswing -o jsonpath='{.data.ninfer-api-key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
  [ -n "$key" ] || die "cannot read ninfer-secrets (needed for model verification)"

  local deadline=$(( $(date +%s) + 1500 ))  # 25 min
  local loaded=0
  echo "  Watching ninfer rollout + model load (timeout 25m). Ctrl-C to stop waiting (deploy continues)."
  echo "  Flux status:"
  flux get kustomizations -n flux-system glasswing 2>/dev/null | sed 's/^/    /' || true

  while [ "$(date +%s)" -lt "$deadline" ]; do
    local now; now="$(date +%H:%M:%S)"
    local pod
    pod="$(kubectl get pods -n glasswing -l app.kubernetes.io/name=ninfer --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null || true)"
    local podline
    podline="$(kubectl get pods -n glasswing -l app.kubernetes.io/name=ninfer --sort-by=.metadata.creationTimestamp \
      -o custom-columns='NAME:.metadata.name,PHASE:.status.phase,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount,START:.metadata.creationTimestamp' \
      --no-headers 2>/dev/null | tail -n 2 | tr '\n' '; ' || true)"

    # Check if target model is loaded (only when pod exists)
    local served=""
    if [ -n "$pod" ]; then
      served="$(kubectl exec -n glasswing "$pod" -- curl -sf -m 5 -H "Authorization: Bearer $key" http://127.0.0.1:8080/v1/models 2>/dev/null || true)"
    fi
    if echo "$served" | python3 -c "import sys,json; d=json.load(sys.stdin); ids=[m['id'] for m in d.get('data',[])]; raise SystemExit(0 if '$model' in ids else 1)" 2>/dev/null; then
      echo "  [$now] model loaded: $model (pod: ${pod:-unknown})"
      loaded=1
      break
    fi

    # Show recent log line for progress (model loading prints progress)
    local logline="(no pod yet)"
    if [ -n "$pod" ]; then
      logline="$(kubectl logs -n glasswing "$pod" --tail=1 --since=20s 2>/dev/null | tail -n 1 | cut -c1-200 || true)"
      [ -z "$logline" ] && logline="(no recent logs; pod may still be starting/loading)"
    fi

    echo "  [$now] pods: ${podline:-(none)}"
    echo "         log: $logline"
    sleep 10
  done

  [ "$loaded" -eq 1 ] || {
    echo "  --- diagnostics (timeout) ---"
    echo "  Flux kustomization:"
    flux get kustomizations -n flux-system glasswing 2>/dev/null || true
    echo "  Pods:"
    kubectl get pods -n glasswing -l app.kubernetes.io/name=ninfer -o wide 2>/dev/null || true
    echo "  Recent events:"
    kubectl get events -n glasswing --sort-by=.lastTimestamp --field-selector involvedObject.kind=Pod 2>/dev/null | tail -n 20 || true
    echo "  Ninfer logs (tail):"
    kubectl logs -n glasswing deploy/ninfer --tail=60 2>/dev/null || true
    die "timed out waiting for '$model' to load in ninfer"
  }

  # Best-effort: gateway rollout (does not block model readiness)
  kubectl rollout status deployment/mcp-gateway -n glasswing --timeout=5m 2>/dev/null || echo "  (gateway rollout not confirmed; continuing)"

  echo "[verify] confirming real chat completion through the gateway..."
  local reply
  reply="$(curl -sf -m 60 http://192.168.68.62:30105/v1/chat/completions \
    -H "Content-Type: application/json" -H "Authorization: Bearer $key" \
    -d "{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: SWITCH-OK\"}],\"max_tokens\":8}" 2>/dev/null || true)"
  echo "$reply" | python3 -c "
import sys,json
d=json.load(sys.stdin)
m=d.get('model','')
c=((d.get('choices') or [{}])[0].get('message') or {}).get('content','')
assert m=='$model', f'model mismatch: {m}'
assert c.strip(), 'empty content'
print('  served_model =', m)
print('  content      =', c.strip())
" || die "gateway completion check failed for '$model' (reply: ${reply:0:300})"

  echo "[opencode] syncing global config default model to the new resident model..."
  sync_opencode "$model"

  echo
  echo "============================================================"
  echo " SWITCH CONFIRMED"
  echo "   resident model : $model"
  echo "   profile        : $profile"
  echo "   gateway        : http://192.168.68.62:30105/v1"
  echo "   verification   : /v1/models lists model + chat completion OK"
  echo "============================================================"
}

case "${1:-}" in
  --status) status ;;
  --list)   list_models ;;
  ""|-h|--help)
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' ;;
  *)        switch "$1" ;;
esac