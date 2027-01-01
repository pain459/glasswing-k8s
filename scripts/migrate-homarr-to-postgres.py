#!/usr/bin/env python3
"""migrate-homarr-to-postgres.py — one-time Homarr SQLite -> Postgres data migration.

Homarr v2 moved its database off SQLite (better-sqlite3) onto the shared CNPG
Postgres (DB_DRIVER=node-postgres). Changing the driver alone does NOT move data,
so this copies the rows from the old SQLite db into the (already-schema-created)
Postgres tenant.

Runs as the Postgres SUPERUSER with `session_replication_role = replica`, which
disables FK/trigger checks for the session — so tables can be copied in any order
even with circular FKs (board <-> user). Reset to `origin` afterward.

Copies only columns present in BOTH schemas (Drizzle uses the same schema for
SQLite and Postgres, so they match); skips `__drizzle_migrations` (Postgres has
its own) and `sqlite_*` internals.

Usage:
  migrate-homarr-to-postgres.py --sqlite <path> --pg-host <h> --pg-port <p> \
      --pg-db <db> --pg-user <u> --pg-password <pw> [--only t1,t2] [--dry-run]
"""
import argparse
import sqlite3
import sys

import psycopg2


def q(name: str) -> str:
    return '"' + name.replace('"', '""') + '"'


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sqlite", required=True)
    ap.add_argument("--pg-host", required=True)
    ap.add_argument("--pg-port", type=int, default=5432)
    ap.add_argument("--pg-db", required=True)
    ap.add_argument("--pg-user", required=True)
    ap.add_argument("--pg-password", required=True)
    ap.add_argument("--only", help="comma-separated tables to migrate")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--no-truncate", action="store_true",
                    help="keep existing target rows (default: truncate for a clean slate)")
    args = ap.parse_args()

    only = set(args.only.split(",")) if args.only else None
    lite = sqlite3.connect(args.sqlite)
    pg = psycopg2.connect(
        host=args.pg_host, port=args.pg_port, dbname=args.pg_db,
        user=args.pg_user, password=args.pg_password, connect_timeout=10,
    )
    pg.autocommit = False
    cur = pg.cursor()

    # Disable FK/trigger checks for this session (superuser only).
    cur.execute("SET session_replication_role = replica")

    # Source tables (SQLite) minus internals + the drizzle migrations ledger.
    lite_tables = [
        r[0] for r in lite.execute(
            "SELECT name FROM sqlite_master WHERE type='table' "
            "AND name NOT LIKE 'sqlite_%' AND name <> '__drizzle_migrations' "
            "ORDER BY name"
        )
    ]
    if only:
        lite_tables = [t for t in lite_tables if t in only]

    # Target tables (Postgres public schema).
    cur.execute("SELECT tablename FROM pg_tables WHERE schemaname='public'")
    pg_tables = {r[0] for r in cur.fetchall()}

    # Clean slate: Homarr seeds default rows (board/layout/widgets/group) on first
    # run against an empty DB. Truncate the migration tables so the SQLite data
    # replaces the defaults instead of duplicating them. FK checks are disabled
    # (session_replication_role=replica), so TRUNCATE ... CASCADE is safe.
    if not args.no_truncate:
        targets = [t for t in lite_tables if t in pg_tables]
        if targets:
            cur.execute(
                "TRUNCATE TABLE " + ", ".join(q(t) for t in targets) + " CASCADE"
            )
            pg.commit()
            print(f"Truncated {len(targets)} target tables (clean slate).")

    total = 0
    skipped = []
    for t in lite_tables:
        if t not in pg_tables:
            skipped.append((t, "not in Postgres"))
            continue
        # Column intersection (copy only columns present in BOTH).
        lite_cols = [r[1] for r in lite.execute(f'PRAGMA table_info({q(t)})')]
        cur.execute(
            "SELECT column_name FROM information_schema.columns "
            "WHERE table_schema='public' AND table_name=%s", (t,),
        )
        cur.execute(
            "SELECT column_name, data_type FROM information_schema.columns "
            "WHERE table_schema='public' AND table_name=%s", (t,),
        )
        pg_types = {r[0]: r[1] for r in cur.fetchall()}
        cols = [c for c in lite_cols if c in pg_types]
        if not cols:
            skipped.append((t, "no common columns"))
            continue

        rows = lite.execute(f'SELECT * FROM {q(t)}').fetchall()
        if not rows:
            continue
        idx = {c: lite_cols.index(c) for c in cols}
        col_list = ", ".join(q(c) for c in cols)
        placeholders = ", ".join(["%s"] * len(cols))
        sql = f'INSERT INTO {q(t)} ({col_list}) VALUES ({placeholders})'

        # SQLite stores booleans as 0/1 and timestamps as text/epoch; Postgres
        # wants real boolean/timestamp. Convert per the target column type.
        def convert(col, val):
            if val is None:
                return None
            dt = pg_types.get(col, "")
            if dt == "boolean":
                if isinstance(val, bool):
                    return val
                if isinstance(val, (int, float)):
                    return bool(val)
                if isinstance(val, str):
                    return val.strip().lower() in ("1", "t", "true", "yes")
                return bool(val)
            if dt.startswith("timestamp"):
                if hasattr(val, "isoformat"):
                    return val
                s = str(val).strip()
                if not s:
                    return None
                # epoch seconds/ms (numeric) or ISO text
                try:
                    if s.isdigit():
                        n = int(s)
                        from datetime import datetime, timezone
                        if n > 1_000_000_000_000:  # ms
                            return datetime.fromtimestamp(n / 1000, tz=timezone.utc)
                        return datetime.fromtimestamp(n, tz=timezone.utc)
                    from datetime import datetime
                    return datetime.fromisoformat(s.replace("Z", "+00:00"))
                except ValueError:
                    return None
            return val

        payload = [tuple(convert(c, r[idx[c]]) for c in cols) for r in rows]
        if args.dry_run:
            print(f"  {t}: {len(payload)} rows (dry-run)")
            total += len(payload)
            continue
        try:
            if len(payload) == 1:
                cur.execute(sql, payload[0])
            else:
                cur.executemany(sql, payload)
            pg.commit()
            total += len(payload)
            print(f"  {t}: {len(payload)} rows")
        except Exception as e:  # noqa: BLE001
            pg.rollback()
            print(f"  {t}: FAILED ({len(payload)} rows) — {e}", file=sys.stderr)
            skipped.append((t, str(e)[:80]))

    cur.execute("SET session_replication_role = origin")
    pg.commit()

    print(f"\nMigrated {total} rows across {len(lite_tables) - len(skipped)} tables.")
    if skipped:
        print("Skipped/failed:")
        for t, why in skipped:
            print(f"  {t}: {why}")

    # Verify: compare row counts for the key tables.
    print("\nVerification (Postgres counts):")
    for t in ["board", "item", "item_layout", "layout", "section", "app", "user", "apiKey", "group"]:
        if t in pg_tables:
            cur.execute(f'SELECT count(*) FROM {q(t)}')
            print(f"  {t}: {cur.fetchone()[0]}")

    lite.close()
    pg.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())