#!/usr/bin/env python3
"""Migrate all open-notebook notes into Hindsight banks.

Mapping:
  notebook -> hindsight bank (bank_id = slug of notebook name)
  note     -> hindsight memory (content = title + body, tags/status parsed from
              the note header block, provenance in metadata, timestamp preserved)

Reads open-notebook via its REST API (Bearer auth) and writes to Hindsight via
its REST API. Runs against port-forwards:
  OPEN_NOTEBOOK_URL=http://localhost:30104  (NodePort API)
  HINDSIGHT_URL=http://localhost:18888      (port-forward svc/hindsight)
Auth:
  OPEN_NOTEBOOK_PASSWORD env (Bearer)
  Hindsight MCP/REST auth is OPEN (ClusterIP + gateway-only, LAN).
"""
import json
import os
import re
import sys
import time
import urllib.request
import urllib.error
from datetime import datetime

ON_URL = os.environ.get("OPEN_NOTEBOOK_URL", "http://localhost:30104")
HS_URL = os.environ.get("HINDSIGHT_URL", "http://localhost:18888")
ON_PW = os.environ.get("OPEN_NOTEBOOK_PASSWORD", "")
BATCH = int(os.environ.get("MIGRATE_BATCH", "5"))
DRY = os.environ.get("MIGRATE_DRY", "") == "1"


def http(method, url, body=None, headers=None, timeout=120):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read().decode()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, raw


def on_headers():
    return {"Authorization": f"Bearer {ON_PW}"}


def slug(name):
    s = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
    return s or "bank"


def parse_header(content):
    """Parse the open-notebook header block for Status and Tags. Returns
    (status, tags_list, repo)."""
    status = "active"
    tags = []
    repo = ""
    if not content:
        return status, tags, repo
    head = content[:2000]
    for line in head.splitlines():
        line = line.strip()
        m = re.match(r"^Status:\s*(\w+)", line)
        if m:
            status = m.group(1).lower()
        m = re.match(r"^Tags:\s*(.+)", line)
        if m:
            tags = [t.strip().lstrip("#") for t in m.group(1).split() if t.strip()]
        m = re.match(r"^Repo:\s*(\S+)", line)
        if m:
            repo = m.group(1)
    return status, tags, repo


def iso_ts(created):
    """Convert open-notebook created ('YYYY-MM-DD HH:MM:SS.ffffff+00:00') to ISO."""
    if not created:
        return None
    try:
        return datetime.fromisoformat(created.replace(" ", "T", 1)).isoformat()
    except Exception:
        return None


def main():
    if not ON_PW:
        print("ERROR: OPEN_NOTEBOOK_PASSWORD not set", file=sys.stderr)
        sys.exit(1)

    # 1. list notebooks
    st, nbs = http("GET", f"{ON_URL}/api/notebooks?limit=200", headers=on_headers())
    if st != 200 or not isinstance(nbs, list):
        print(f"ERROR listing notebooks: {st} {nbs}", file=sys.stderr)
        sys.exit(1)
    print(f"notebooks: {len(nbs)}")

    total_migrated = 0
    total_failed = 0
    for nb in nbs:
        nb_id = nb["id"]
        nb_name = nb.get("name", nb_id)
        bank_id = slug(nb_name)
        print(f"\n=== notebook {nb_name} ({nb_id}) -> bank {bank_id} ===")

        # create bank (idempotent PUT)
        if not DRY:
            st, res = http("PUT", f"{HS_URL}/v1/default/banks/{bank_id}",
                           body={"name": nb_name})
            if st not in (200, 201):
                print(f"  WARN bank create {bank_id}: {st} {res}")

        # list notes in notebook
        st, notes = http("GET",
                         f"{ON_URL}/api/notes?notebook_id={nb_id}&limit=5000",
                         headers=on_headers())
        if st != 200:
            print(f"  ERROR notes list: {st}", file=sys.stderr)
            continue
        if isinstance(notes, dict):
            notes = notes.get("notes", notes.get("items", []))
        print(f"  notes: {len(notes)}")

        # fetch full content + retain in batches
        items_buf = []
        for n in notes:
            nid = n["id"]
            st, full = http("GET", f"{ON_URL}/api/notes/{nid}", headers=on_headers())
            if st != 200 or not isinstance(full, dict):
                print(f"  WARN fetch {nid}: {st}")
                total_failed += 1
                continue
            content = full.get("content") or ""
            title = full.get("title", nid)
            note_type = full.get("note_type", "ai")
            status, htags, repo = parse_header(content)
            body_tags = n.get("tags") or []
            if isinstance(body_tags, str):
                body_tags = [body_tags]

            tags = sorted(set(htags + list(body_tags) +
                              [note_type, status, "migrated",
                               f"type:{title.split(' - ')[0].lower().replace(' ', '-')}"]))
            item = {
                "content": f"{title}\n\n{content}".strip(),
                "tags": tags,
                "context": f"migrated from open-notebook: notebook={nb_name} note={nid} repo={repo}",
                "metadata": {
                    "source": "open-notebook",
                    "note_id": nid,
                    "notebook_id": nb_id,
                    "notebook_name": nb_name,
                    "note_type": note_type,
                    "status": status,
                    "repo": repo,
                    "created": full.get("created"),
                    "updated": full.get("updated"),
                },
            }
            ts = iso_ts(full.get("created"))
            if ts:
                item["timestamp"] = ts
            items_buf.append(item)

            if len(items_buf) >= BATCH:
                ok, fail = flush(bank_id, items_buf)
                total_migrated += ok
                total_failed += fail
                items_buf = []
                time.sleep(0.5)

        if items_buf:
            ok, fail = flush(bank_id, items_buf)
            total_migrated += ok
            total_failed += fail

    print(f"\n=== DONE migrated={total_migrated} failed={total_failed} ===")


def flush(bank_id, items):
    if DRY:
        print(f"  [dry] bank {bank_id}: {len(items)} items "
              f"(tags sample: {items[0]['tags'][:4]})")
        return len(items), 0
    st, res = http("POST", f"{HS_URL}/v1/default/banks/{bank_id}/memories",
                   body={"items": items, "async": False}, timeout=180)
    if st == 200 and isinstance(res, dict) and res.get("success"):
        cnt = res.get("items_count", len(items))
        print(f"  retained {cnt} -> bank {bank_id}")
        return cnt, 0
    print(f"  ERROR retain bank {bank_id}: {st} {str(res)[:200]}")
    return 0, len(items)


if __name__ == "__main__":
    main()