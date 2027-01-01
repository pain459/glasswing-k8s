#!/usr/bin/env bash
# dr.sh — Cluster DR / restore orchestrator. Uses the backups on /mnt/cold
# (restic PVC repo + etcd snapshot) to rebuild/restore after a node/disk event.
# GOA: host restic (/usr/bin/restic, no pod); containerd images (etcdutl/postgres)
# via `sudo nerdctl -n k8s.io run` (works pre- AND post-k8s — containerd is always
# up). Nothing leaves the machine — backups + restores live on /mnt/cold +
# /opt/local-path-provisioner.
#
# Usage: scripts/dr.sh <command> [args]
#
# Commands:
#   list                  — list backups (restic snapshots + restorable PVC dirs + etcd snapshot)
#   verify                — verify integrity (restic check + etcd snapshot status)
#   restore-all [--dry-run] — restore ALL PVC data (restic -> /opt/local-path-provisioner)
#   restore-pvc <pvc> [--dry-run] — restore ONE app PVC (bridges PV uuid on rebuild)
#   restore-etcd          — restore the etcd snapshot (cluster state, runtime)
#   restore-postgres <db> [dump] — restore a Postgres tenant (pg_dump -> pg_restore)
#   rebuild               — full DR: restore-all + restore-etcd + print rebuild guide
#
# --dry-run lists what WOULD be restored (restic ls) without writing.
#
# Examples:
#   scripts/dr.sh list
#   scripts/dr.sh restore-pvc memos-data --dry-run   # preview
#   scripts/dr.sh restore-pvc memos-data             # restore
#   scripts/dr.sh restore-etcd
#   scripts/dr.sh restore-postgres hindsight
#   scripts/dr.sh rebuild
#
# Requires: k8s up for `restore-etcd`/`restore-postgres` (kubectl run pods);
#           `restore-all`/`restore-pvc` use HOST restic (work pre- and post-k8s).
#           Set RESTIC_PASSWORD env if k8s is down (else read from the secret).
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# ── sudo password (restic repo is root-owned — the cluster-backup CronJob runs
# as root, so the host DR user reads it via sudo). Use `sudo -S` (piped pw, no
# ticket/tty reliance — this sudo config doesn't cache tickets reliably).
if [ -z "${SUDO_PASSWORD:-}" ] && [ -t 0 ]; then
  read -s -p "sudo password (for restic repo access): " SUDO_PASSWORD; echo
fi
sudo_pw() { printf '%s\n' "${SUDO_PASSWORD:-}"; }
# sudo wrapper — piped password (no ticket/tty reliance).
sudo_run() { sudo_pw | sudo -S -p '' "$@"; }

# ── Paths / config ──────────────────────────────────────────────────────────
COLD_BACKUP="/mnt/cold/cluster-backup"
RESTIC_REPO="$COLD_BACKUP/restic"
ETCD_SNAP="$COLD_BACKUP/etcd/etcd-snapshot.db"
LP_DIR="/opt/local-path-provisioner"          # local-path hostPath dir (all PVC data)
ETCD_IMAGE="registry.k8s.io/etcd:3.7.0-0"
PG_IMAGE="postgres:16-alpine"                  # has pg_restore (matches postgres-backup CronJob)
ETCD_NAME="pathfinder"
ETCD_PEER="https://127.0.0.1:2380"
ETCD_DATA_DIR="/var/lib/etcd"

# ── Helpers ─────────────────────────────────────────────────────────────────
restic_password() {
  if [ -n "${RESTIC_PASSWORD:-}" ]; then echo "$RESTIC_PASSWORD"; return; fi
  if kubectl get secret seaweedfs-s3-secrets -n glasswing >/dev/null 2>&1; then
    kubectl get secret seaweedfs-s3-secrets -n glasswing -o jsonpath='{.data.restic-password}' | base64 -d
  else
    fail "RESTIC_PASSWORD not set (export RESTIC_PASSWORD=<pw> if k8s is down)"
  fi
}

# restic wrapper — the cluster-backup CronJob runs as ROOT, so the repo files
# are root-owned; the host DR user (ravik) reads via sudo. Passes RESTIC_* env
# explicitly (sudo strips exported env unless given via `env`). Uses `sudo -S`
# (piped password — no ticket/tty reliance; this sudo config doesn't cache).
restic_run() {
  sudo_pw | sudo -S -p '' env RESTIC_REPOSITORY="$RESTIC_REPO" RESTIC_PASSWORD="$(restic_password)" restic "$@"
}

# Find the hostPath dir for a bound PVC (post-rebuild, NEW uuid).
pvc_hostpath_dir() {
  local pvc="$1" pv newdir
  pv=$(kubectl get pvc "$pvc" -n glasswing -o jsonpath='{.spec.volumeName}' 2>/dev/null) || return 1
  newdir=$(kubectl get pv "$pv" -o jsonpath='{.spec.hostPath.path}' 2>/dev/null) || return 1
  basename "$newdir"
}

# ── Commands ────────────────────────────────────────────────────────────────
cmd_list() {
  info "=== restic snapshots (PVC data) ==="
  restic_run snapshots --no-lock 2>/dev/null || warn "  (no restic repo yet — run cluster-backup CronJob first)"
  info "=== restorable PVC data dirs (latest snapshot) ==="
  # List the PVC dirs in the latest snapshot (what restore-pvc/restore-all can
  # restore). Each line is a PVC hostPath dir basename (pvc-<uuid>_glasswing_<pvc>).
  local dirs; dirs=$(restic_run ls latest /source/ --no-lock 2>/dev/null | grep -E "^/source/pvc-" | sed 's|^/source/||') || dirs=""
  if [ -n "$dirs" ]; then
    echo "$dirs" | sed 's/^/  /'
    echo "  ($(echo "$dirs" | wc -l) restorable PVC dirs — restore with: dr.sh restore-pvc <pvc>)"
  else
    warn "  (no restic snapshot — run cluster-backup CronJob first)"
  fi
  info "=== etcd snapshot ==="
  if [ -f "$ETCD_SNAP" ]; then
    ls -la "$ETCD_SNAP" 2>/dev/null || sudo_run ls -la "$ETCD_SNAP" 2>/dev/null || warn "  (snapshot present; ls needs sudo)"
    info "  (run: scripts/dr.sh verify for etcd snapshot status)"
  else
    warn "  (no etcd snapshot at $ETCD_SNAP — run etcd-snapshot CronJob first)"
  fi
}

cmd_verify() {
  info "=== restic check (PVC data repo) ==="
  restic_run check --read-data-subset=5% --no-lock 2>&1 | tail -5
  info "=== etcd snapshot status (etcdutl) ==="
  if [ -f "$ETCD_SNAP" ]; then
    sudo_run nerdctl -n k8s.io run --rm -v "$ETCD_SNAP:/snap.db:ro" \
      "$ETCD_IMAGE" etcdutl snapshot status /snap.db 2>&1 | tail -3 \
      || echo "  (etcd snapshot present; status check needs sudo nerdctl)"
  else
    warn "  (no etcd snapshot)"
  fi
}

cmd_restore_all() {
  local dry=0
  for a in "$@"; do case "$a" in --dry-run) dry=1 ;; esac; done
  info "=== restore ALL PVC data -> $LP_DIR$( [ $dry -eq 1 ] && echo '  (DRY-RUN)' ) ==="
  if [ $dry -eq 1 ]; then
    info "  would restore all PVC dirs from the latest snapshot to $LP_DIR:"
    restic_run ls latest /source/ --no-lock 2>/dev/null | grep -E "^/source/pvc-" | sed 's|^/source/|    /|' | head -40 || warn "  (no snapshot)"
    info "  (dry-run — no data written; run without --dry-run to restore)"
    return 0
  fi
  [ -d "$LP_DIR" ] || { info "  creating $LP_DIR"; sudo_run mkdir -p "$LP_DIR"; }
  restic_run restore latest --target "$LP_DIR" --no-lock
  ok "  restored all PVC data to $LP_DIR"
}

cmd_restore_pvc() {
  local dry=0 pvc=""
  for a in "$@"; do
    case "$a" in --dry-run) dry=1 ;; *) pvc="$a" ;; esac
  done
  [ -n "$pvc" ] || fail "usage: dr.sh restore-pvc <pvc-name> [--dry-run]"
  info "=== restore PVC '$pvc'$( [ $dry -eq 1 ] && echo '  (DRY-RUN)' ) ==="
  if [ $dry -eq 1 ]; then
    # Find the PVC dir in the latest snapshot + list what WOULD be restored.
    local dir; dir=$(restic_run ls latest /source/ --no-lock 2>/dev/null | grep -E "^/source/pvc-.*_glasswing_${pvc}$" | head -1) || dir=""
    [ -n "$dir" ] || fail "  no PVC dir matching '*_glasswing_${pvc}' in the latest snapshot"
    info "  would restore: $dir -> $LP_DIR"
    info "  contents (restic ls --recursive):"
    restic_run ls latest "$dir" --recursive --no-lock 2>&1 | tail -25
    info "  (dry-run — no data written; run without --dry-run to restore)"
    return 0
  fi
  [ -d "$LP_DIR" ] || { sudo_run mkdir -p "$LP_DIR"; }
  # Restore the app's data dir (matches pvc-*_glasswing_<pvc>) from the LATEST
  # snapshot. `latest` is the special restic snapshotID for the newest snapshot.
  restic_run restore latest --include "/source/pvc-*_glasswing_${pvc}" --target "$LP_DIR" --no-lock
  # Bridge PV uuid: on rebuild the PVC/PV is re-created with a NEW uuid (new empty
  # hostPath dir). If the PVC is bound, copy the restored (OLD uuid) dir -> NEW dir.
  # NOTE: olddir/newdir are BASENAMES (consistent — pvc_hostpath_dir returns a
  # basename). When the backup was taken from the CURRENT cluster, olddir==newdir
  # (same uuid) -> bridge skipped (data already in place).
  if kubectl get pvc "$pvc" -n glasswing >/dev/null 2>&1; then
    local newdir; newdir=$(pvc_hostpath_dir "$pvc") || newdir=""
    local olddir; olddir=$(sudo_run ls -d "$LP_DIR"/pvc-*_glasswing_"$pvc" 2>/dev/null | head -1 | xargs -r basename 2>/dev/null) || olddir=""
    if [ -n "$olddir" ] && [ -n "$newdir" ] && [ "$olddir" != "$newdir" ]; then
      info "  bridging $olddir -> $newdir (PV uuid changed on rebuild)"
      sudo_run cp -a "$LP_DIR/$olddir/." "$LP_DIR/$newdir/" && sudo_run rm -rf "$LP_DIR/$olddir"
      ok "  bridged to new PV dir $newdir"
    else
      info "  (PV uuid unchanged — restored data already in place)"
    fi
  fi
  ok "  restored '$pvc' data to $LP_DIR"
}

cmd_restore_etcd() {
  info "=== restore etcd snapshot -> $ETCD_DATA_DIR-restored ==="
  [ -f "$ETCD_SNAP" ] || fail "  no etcd snapshot at $ETCD_SNAP"
  # etcdutl (not etcdctl — etcd 3.7's `etcdctl snapshot` has only `save`; status/
  # restore live in etcdutl). snapshot restore is a LOCAL file op (no endpoint).
  # Writes to a separate data-dir so you can swap it in atomically.
  local out="$ETCD_DATA_DIR-restored"
  sudo_run nerdctl -n k8s.io run --rm \
    -v "$ETCD_SNAP:$ETCD_SNAP:ro" -v "$ETCD_DATA_DIR:$ETCD_DATA_DIR" \
    "$ETCD_IMAGE" etcdutl snapshot restore "$ETCD_SNAP" \
    --name "$ETCD_NAME" --initial-cluster "$ETCD_NAME=$ETCD_PEER" \
    --initial-advertise-peer-urls "$ETCD_PEER" --data-dir "$out"
  ok "  restored etcd snapshot to $out"
  echo "  To activate: stop kubelet, swap $ETCD_DATA_DIR -> $out, restart kubelet:"
  echo "    sudo systemctl stop kubelet"
  echo "    sudo mv $ETCD_DATA_DIR ${ETCD_DATA_DIR}.old && sudo mv $out $ETCD_DATA_DIR"
  echo "    sudo systemctl start kubelet"
}

cmd_restore_postgres() {
  local db="${1:?usage: dr.sh restore-postgres <db> [dump-file]}"
  info "=== restore Postgres tenant '$db' ==="
  # Find the latest pg_dump for <db>. The postgres-backup CronJob mounts the PVC
  # at /backups INSIDE the pod, so on the host the dumps are at the PVC ROOT:
  #   pvc-..._postgres-backups/<stamp>/<db>.dump  (no `backups/` prefix).
  local dumps_dir; dumps_dir=$(sudo_run ls -d "$LP_DIR"/pvc-*_glasswing_postgres-backups 2>/dev/null | head -1) || dumps_dir=""
  [ -n "$dumps_dir" ] || fail "  postgres-backups PVC dir not found under $LP_DIR"
  local dump; dump=$(sudo_run find "$dumps_dir" -name "${db}.dump" 2>/dev/null | sort -r | head -1) || dump=""
  [ -z "$dump" ] && dump="${2:-}"  # explicit file override (2nd arg)
  [ -n "$dump" ] && [ -f "$dump" ] || fail "  no pg_dump for '$db' under $dumps_dir"
  info "  dump: $dump"
  # pg_restore into the tenant DB (via nerdctl postgres image; --network host so
  # the node's kube-proxy routes to the ClusterIP). Use the -rw ClusterIP (the
  # host can't resolve k8s service DNS). Needs the superuser password + k8s up.
  local pgpass; pgpass=$(kubectl get secret glasswing-postgres-superuser -n glasswing -o jsonpath='{.data.password}' 2>/dev/null | base64 -d) || pgpass=""
  [ -n "$pgpass" ] || fail "  postgres superuser secret not readable (k8s up?)"
  local pghost; pghost=$(kubectl get svc glasswing-postgres-rw -n glasswing -o jsonpath='{.spec.clusterIP}' 2>/dev/null) || pghost=""
  [ -n "$pghost" ] || fail "  glasswing-postgres-rw ClusterIP not found (k8s up?)"
  sudo_run nerdctl -n k8s.io run --rm --network host \
    -v "$(dirname "$dump"):/dumps:ro" "$PG_IMAGE" \
    pg_restore --clean --if-exists --no-owner --no-privileges \
    -d "postgresql://postgres:${pgpass}@${pghost}:5432/${db}" "/dumps/$(basename "$dump")"
  ok "  restored '$db' (pg_restore --clean --if-exists)"
}

cmd_rebuild() {
  info "=== FULL DR rebuild ==="
  cmd_restore_all
  echo
  cmd_restore_etcd
  echo
  info "=== rebuild guide ==="
  cat <<EOF
  After a node/disk event, rebuild in this order:
    1. Reinstall OS + containerd + kubeadm + kubelet (scripts/00..03).
    2. Restore PVC data:  scripts/dr.sh restore-all   (host restic; works pre-k8s)
       (or per-app:      scripts/dr.sh restore-pvc <pvc>)
    3. Restore etcd (optional, runtime state): scripts/dr.sh restore-etcd
    4. Bootstrap Flux (scripts/13-install-flux.sh) -> Kustomization re-applies
       ALL manifests from git (cluster state is declarative in git).
    5. SealedSecrets re-seal automatically; PVCs bind; apps start.
    6. Restore a Postgres tenant if needed: scripts/dr.sh restore-postgres <db>
  Cluster state source of truth = git (Flux). etcd snapshot = runtime-state
  belt-and-suspenders. Restic (7-day) = all PVC data. See docs/backup.md.
EOF
}

# ── Dispatch ────────────────────────────────────────────────────────────────
case "${1:-}" in
  list)              cmd_list ;;
  verify)            cmd_verify ;;
  restore-all)       shift; cmd_restore_all "$@" ;;
  restore-pvc)       shift; cmd_restore_pvc "$@" ;;
  restore-etcd)      cmd_restore_etcd ;;
  restore-postgres)  shift; cmd_restore_postgres "$@" ;;
  rebuild)           cmd_rebuild ;;
  -h|--help|help|"")
    sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
    exit 0 ;;
  *) fail "unknown command '$1' (try: list|verify|restore-all|restore-pvc|restore-etcd|restore-postgres|rebuild; --dry-run for restore-all/restore-pvc)" ;;
esac