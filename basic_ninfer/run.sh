#!/usr/bin/env bash
# Basic NInfer model runner (local, single GPU).
# Usage:
#   ./run.sh <model-id|profile>   # start (exclusive) the selected model
#   ./run.sh --status             # show which basic-ninfer container is up
#   ./run.sh --stop               # stop any running basic-ninfer container
#   ./run.sh --list               # list selectable models
set -Eeuo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE=(docker compose --env-file "$DIR/.env" -f "$DIR/compose.yaml")

ALL_CONTAINERS=(basic-ninfer-qwen4ud basic-ninfer-qwen4gsq basic-ninfer-qwen4gsq3xxsunc basic-ninfer-museglimmer basic-ninfer-qwen4dealignunc basic-ninfer-museglimmerunc)

usage() {
  cat <<'EOF'
Usage: ./run.sh <model-id|profile> | --status | --stop | --list

Models (pick ONE; only one runs at a time on the RTX 4090):
  qwen4-35b-a3b-ud                    (profile qwen4ud)        port 18082  [KNOWN ISSUE: see README]
  qwen4-35b-a3b-gsq                   (profile qwen4gsq)       port 18084  [recommended default]
  qwen4-35b-a3b-gsq-iq3xxs-uncensored (profile qwen4gsq3xxsunc) port 18086 [uncensored]
  muse-glimmer-1.5-30b-iq3xxs         (profile museglimmer)    port 18087
  qwen4-35b-a3b-dealign-uncensored    (profile qwen4dealignunc) port 18088 [uncensored, DealignAI weights]
  muse-glimmer-1.5-30b-nvfp4-uncensored (profile museglimmerunc) port 18089 [uncensored, NVFP4, 131K ctx]

Examples:
  ./run.sh qwen4-35b-a3b-gsq
  ./run.sh --status
  ./run.sh --stop
EOF
}

die() { echo "[FAIL] $*" >&2; exit 1; }
info() { echo "[INFO] $*"; }

need_env() {
  [[ -f "$DIR/.env" ]] || die "Missing $DIR/.env. Copy .env.example to .env and set NINFER_API_KEY."
  # shellcheck disable=SC1090
  set -a; source "$DIR/.env"; set +a
  [[ -n "${NINFER_API_KEY:-}" ]] || die "NINFER_API_KEY is empty in .env"
}

resolve() {
  case "${1:-}" in
    qwen4-35b-a3b-ud|qwen4ud)                   PROFILE=qwen4ud;        CONTAINER=basic-ninfer-qwen4ud;        PORT="${NINFER_QWEN4UD_PORT:-18082}"; MODEL="qwen4-35b-a3b-ud" ;;
    qwen4-35b-a3b-gsq|qwen4gsq)                 PROFILE=qwen4gsq;       CONTAINER=basic-ninfer-qwen4gsq;       PORT="${NINFER_QWEN4GSQ_PORT:-18084}"; MODEL="qwen4-35b-a3b-gsq" ;;
    qwen4-35b-a3b-gsq-iq3xxs-uncensored|qwen4gsq3xxsunc)
                                                PROFILE=qwen4gsq3xxsunc; CONTAINER=basic-ninfer-qwen4gsq3xxsunc; PORT="${NINFER_QWEN4GSQ3XXSUNC_PORT:-18086}"; MODEL="qwen4-35b-a3b-gsq-iq3xxs-uncensored" ;;
    muse-glimmer-1.5-30b-iq3xxs|museglimmer)    PROFILE=museglimmer;    CONTAINER=basic-ninfer-museglimmer;    PORT="${NINFER_MUSEGLIMMER_PORT:-18087}"; MODEL="muse-glimmer-1.5-30b-iq3xxs" ;;
    qwen4-35b-a3b-dealign-uncensored|qwen4dealignunc)
                                                PROFILE=qwen4dealignunc; CONTAINER=basic-ninfer-qwen4dealignunc; PORT="${NINFER_QWEN4DEALIGNUNC_PORT:-18088}"; MODEL="qwen4-35b-a3b-dealign-uncensored" ;;
    muse-glimmer-1.5-30b-nvfp4-uncensored|museglimmerunc)
                                                PROFILE=museglimmerunc; CONTAINER=basic-ninfer-museglimmerunc;  PORT="${NINFER_MUSEGLIMMERUNC_PORT:-18089}"; MODEL="muse-glimmer-1.5-30b-nvfp4-uncensored" ;;
    *) die "Unknown model '$1'. Run ./run.sh --list" ;;
  esac
  BIND_IP="${NINFER_BIND_IP:-127.0.0.1}"
  BASE_URL="http://${BIND_IP}:${PORT}"
}

status() {
  local any=0
  for c in "${ALL_CONTAINERS[@]}"; do
    local raw state
    if ! raw="$(docker inspect --format '{{.State.Status}}' "$c" 2>/dev/null)"; then
      echo "$c  missing"
      continue
    fi
    state="$(printf '%s' "$raw" | tr -d '[:space:]')"
    if [[ -z "$state" ]]; then
      echo "$c  missing"
      continue
    fi
    echo "$c  $state"
    any=1
  done
  if [[ $any -eq 0 ]]; then
    echo "No basic-ninfer containers present (none running)."
  fi
}

stop_all() {
  info "Stopping any running basic-ninfer container..."
  for c in "${ALL_CONTAINERS[@]}"; do
    if docker inspect --format '{{.State.Status}}' "$c" >/dev/null 2>&1; then
      docker stop "$c" >/dev/null 2>&1 || true
      docker rm "$c" >/dev/null 2>&1 || true
      echo "  stopped $c"
    fi
  done
}

wait_health() {
  local url="$1/health" name="$2" waited=0 max=180
  info "Waiting for $name to become healthy ($url) ..."
  until curl -fsS --max-time 3 "$url" >/dev/null 2>&1; do
    sleep 3; waited=$((waited+3))
    if (( waited >= max )); then
      echo "[FAIL] $name not healthy after ${max}s. Recent logs:" >&2
      docker logs --tail 40 "$name" 2>&1 | tail -40 >&2 || true
      exit 1
    fi
    printf '.'
  done
  echo
  echo "[PASS] $name healthy."
}

cmd="${1:-}"
case "$cmd" in
  ""|-h|--help) usage; exit 0 ;;
  --list) usage; exit 0 ;;
  --status) status; exit 0 ;;
  --stop) need_env; stop_all; echo "[PASS] stopped."; exit 0 ;;
esac

need_env
resolve "$cmd"

info "Selected model: $MODEL (profile=$PROFILE, container=$CONTAINER, port=$PORT)"
# Exclusivity: stop others, then start target.
for c in "${ALL_CONTAINERS[@]}"; do
  if [[ "$c" != "$CONTAINER" ]]; then
    if docker inspect --format '{{.State.Status}}' "$c" >/dev/null 2>&1; then
      local_state="$(docker inspect --format '{{.State.Status}}' "$c" 2>/dev/null || true)"
      if [[ "$local_state" == "running" ]]; then
        info "Stopping other running container $c (single-GPU exclusivity)..."
        docker stop "$c" >/dev/null || true
      fi
      docker rm "$c" >/dev/null 2>&1 || true
    fi
  fi
done

info "Starting $CONTAINER (profile $PROFILE)..."
"${COMPOSE[@]}" --profile "$PROFILE" up -d --remove-orphans

wait_health "$BASE_URL" "$CONTAINER"

echo
echo "[READY] Model '$MODEL' is serving."
echo "  Base URL : $BASE_URL/v1  (OpenAI-compatible)"
echo "  Health   : $BASE_URL/health"
echo "  Models   : curl -s -H 'Authorization: Bearer $NINFER_API_KEY' $BASE_URL/v1/models"
echo "  Chat     : see README.md for a curl example"
echo "  Stop     : ./run.sh --stop"
