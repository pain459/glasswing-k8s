#!/usr/bin/env bash
# check-db-grants.sh — audit (and optionally fix) tenant-role grants on the
# shared CNPG cluster (glasswing-postgres).
#
# Usage:
#   scripts/check-db-grants.sh          # audit: exit 1 if any tenant role is
#                                       # missing table/sequence grants
#   scripts/check-db-grants.sh --fix    # audit + re-grant missing privileges
#
# Why: tenant tables should be owned by the tenant role, but objects created by
# the postgres superuser (migrations run ad hoc, DR restores, DB rebuilds) carry
# no grants by default — the tenant role then loses access ("permission denied
# for table ...") while catalog queries still succeed. Every tenant DB therefore
# keeps ALTER DEFAULT PRIVILEGES FOR ROLE postgres → tenant role, and this script
# audits the result. Run after any DB rebuild/restore or manual migration.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

FIX=0
[[ "${1:-}" == "--fix" ]] && FIX=1

NAMESPACE="glasswing"
CLUSTER="glasswing-postgres"

kubectl get cluster "$CLUSTER" -n "$NAMESPACE" >/dev/null 2>&1 \
  || fail "cluster $CLUSTER not found in $NAMESPACE"

PRIMARY="$(kubectl get cluster "$CLUSTER" -n "$NAMESPACE" -o jsonpath='{.status.targetPrimary}')"
[[ -n "$PRIMARY" ]] || fail "cluster targetPrimary unknown"
info "primary instance: $PRIMARY"

# Tenant DBs = Database CRs; the role name comes from the matching DatabaseRole.
mapfile -t DBS < <(kubectl get databases.postgresql.cnpg.io -n "$NAMESPACE" \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')
[[ ${#DBS[@]} -gt 0 ]] || fail "no Database CRs found in $NAMESPACE"

problems=0
for db in "${DBS[@]}"; do
  role="$(kubectl get databaseroles.postgresql.cnpg.io "$db" -n "$NAMESPACE" \
    -o jsonpath='{.spec.name}' 2>/dev/null || echo "$db")"
  [[ -n "$role" ]] || role="$db"

  # OID-based checks inside MATERIALIZED CTEs: the privilege functions validate
  # relkind at call time, and AND-predicate order is not guaranteed, so
  # non-public / non-table rows must be filtered BEFORE the function sees them.
  audit_sql="
    WITH tbls AS MATERIALIZED (
      SELECT c.oid FROM pg_class c
        JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='public' AND c.relkind IN ('r','p','f')
    ), seqs AS MATERIALIZED (
      SELECT c.oid FROM pg_class c
        JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='public' AND c.relkind='S'
    )
    SELECT 'tables_missing=' || (SELECT count(*) FROM tbls
        WHERE NOT has_table_privilege('$role', oid, 'SELECT'))
      || ' seqs_missing=' || (SELECT count(*) FROM seqs
        WHERE NOT has_sequence_privilege('$role', oid, 'USAGE'))
      || ' defaults_missing=' || CASE WHEN EXISTS (
        SELECT 1 FROM pg_default_acl d
        WHERE d.defaclrole='postgres'::regrole
          AND EXISTS (SELECT 1 FROM unnest(d.defaclacl) a WHERE a::text LIKE '%$role%')
      ) THEN 0 ELSE 1 END;
  "
  out="$(kubectl exec -i -n "$NAMESPACE" "$PRIMARY" -c postgres -- \
    psql -U postgres -d "$db" -tA -v ON_ERROR_STOP=1 <<< "$audit_sql" 2>&1)" \
    || fail "audit failed for $db: $out"

  tmiss="$(grep -oP 'tables_missing=\K[0-9]+' <<< "$out" | head -1)"
  smiss="$(grep -oP 'seqs_missing=\K[0-9]+' <<< "$out" | head -1)"
  dmiss="$(grep -oP 'defaults_missing=\K[0-9]+' <<< "$out" | head -1)"

  if [[ "$tmiss" == "0" && "$smiss" == "0" && "$dmiss" == "0" ]]; then
    ok "$db (role $role): grants intact"
    continue
  fi

  problems=$((problems + 1))
  warn "$db (role $role): tables_missing=$tmiss seqs_missing=$smiss defaults_missing=$dmiss"
  if [[ $FIX -eq 1 ]]; then
    kubectl exec -i -n "$NAMESPACE" "$PRIMARY" -c postgres -- \
      psql -U postgres -d "$db" -tA -v ON_ERROR_STOP=1 <<SQL
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO $role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO $role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL PRIVILEGES ON TABLES TO $role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL PRIVILEGES ON SEQUENCES TO $role;
SQL
    ok "$db: re-granted (tables + sequences + default privileges)"
  fi
done

if [[ $problems -gt 0 && $FIX -eq 0 ]]; then
  fail "$problems tenant DB(s) with missing grants — re-run with --fix"
fi
ok "audit complete (${#DBS[@]} tenant DBs)"
