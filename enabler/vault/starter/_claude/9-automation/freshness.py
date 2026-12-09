#!/usr/bin/env python3
"""freshness.py — vault freshness from git, not from `updated:` (MC 2.0 starter edition).

Modes:
  python3 _claude/9-automation/freshness.py            # full report
  python3 _claude/9-automation/freshness.py --digest   # at most 12 lines (SessionStart hook)

Rules:
- a file's freshness = date of the last commit touching it, SKIPPING commits with the
  `Meta: true` trailer (mechanical batches do not refresh knowledge); fallback: `updated:`
  for files that were never committed.
- budgets per type: hubs 7 days (map.yaml `hubs:` + every project index), modul 60,
  osoba 180, deal 30 (only _sales/pipeline/active/).
- outside staleness: spotkanie, log, event, sesja, type null, `status: archive`.
Standard library only. Always exits 0: a digest must never block a session.
"""
import os, re, subprocess, sys
from datetime import date, datetime
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from schema_lint import Config   # noqa: E402

VAULT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SKIP_DIRS = ("_claude/", ".claude/", "_transcripts/", "_transcripts-backlog/", "_workspace/",
             ".obsidian/", "_private/", "_schemas/", "_sessions/")
TYPE_DAYS = {"modul": 60, "osoba": 180, "deal": 30}
HUB_DAYS = 7
DEAL_ACTIVE_PREFIX = "_sales/pipeline/active/"
re_fm = re.compile(r"^---\n(.*?)\n---", re.DOTALL)


def git_dates():
    try:
        out = subprocess.run(
            ["git", "log", "--name-only", "--no-renames",
             "--format=@%cs|%(trailers:key=Meta,valueonly,separator=;)"],
            capture_output=True, text=True, cwd=VAULT).stdout
    except Exception:
        return {}
    dates, cur, skip = {}, None, False
    for line in out.splitlines():
        if line.startswith("@"):
            cur, _, trailer = line[1:].partition("|")
            skip = "true" in trailer.lower()
        elif line.strip() and cur and not skip and line not in dates:
            dates[line] = cur
    return dates


def fm_fields(path):
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            head = f.read(65536)
    except Exception:
        return {}
    m = re_fm.search(head)
    if not m:
        return {}
    fields = {}
    for key in ("type", "status", "updated"):
        km = re.search(r"^%s:\s*(.+?)\s*$" % key, m.group(1), re.MULTILINE)
        if km:
            fields[key] = km.group(1).strip()
    return fields


def budget_for(cfg, rel, typ):
    if cfg.is_hub(rel):
        return HUB_DAYS
    if typ == "deal":
        return TYPE_DAYS["deal"] if rel.startswith(DEAL_ACTIVE_PREFIX) else None
    return TYPE_DAYS.get(typ)


def collect(cfg):
    today = date.today()
    dates = git_dates()
    rows = []
    for root, dirs, files in os.walk(VAULT):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d != "node_modules"]
        for fn in files:
            if not fn.endswith(".md"):
                continue
            rel = os.path.relpath(os.path.join(root, fn), VAULT)
            if not cfg.is_hub(rel) and any(rel.startswith(s) for s in SKIP_DIRS):
                continue
            fm = fm_fields(os.path.join(root, fn))
            if fm.get("status") == "archive":
                continue
            typ = fm.get("type") or cfg.resolve_type(rel)[0]
            days = budget_for(cfg, rel, typ)
            if days is None:
                continue
            iso = dates.get(rel) or fm.get("updated", "")[:10]
            try:
                d = datetime.strptime(iso, "%Y-%m-%d").date()
            except Exception:
                continue
            age = max(0, (today - d).days)
            label = "hub" if cfg.is_hub(rel) else (typ or "?")
            rows.append((rel, label, age, age / float(days)))
    return rows


def backlog_count():
    bl = os.path.join(VAULT, "_transcripts-backlog")
    try:
        return len([f for f in os.listdir(bl) if not f.startswith(".")])
    except Exception:
        return 0


def drafts_count():
    n = 0
    for root, dirs, files in os.walk(VAULT):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("_private", "_claude", "_workspace")]
        for fn in files:
            if fn.endswith(".md") and fm_fields(os.path.join(root, fn)).get("status") == "draft":
                n += 1
    return n


def main():
    digest = "--digest" in sys.argv
    try:
        cfg = Config()
    except Exception as e:
        print("freshness: cannot read _schemas/map.yaml (%s)" % e)
        return
    rows = collect(cfg)
    per = defaultdict(lambda: [0, 0])
    for _, label, _, ratio in rows:
        per[label][0] += 1
        if ratio > 1:
            per[label][1] += 1
    hub_rows = sorted((r for r in rows if r[1] == "hub"), key=lambda r: -r[3])
    stale_hubs = [r for r in hub_rows if r[3] > 1]
    bl = backlog_count()
    drafts = drafts_count()

    if digest:
        print("-- vault freshness (from git, per type) --")
        for label in ("hub", "modul", "osoba", "deal"):
            n, s = per[label]
            if n:
                print("%s: %d/%d stale" % (label, s, n))
        for rel, label, age, ratio in stale_hubs[:5]:
            print("! stale hub: %s (%d days)" % (rel, age))
        if bl:
            print("! backlog: %d files wait for /process-transcripts or /process-files" % bl)
        if drafts:
            print("! drafts: %d notes with status: draft wait for the owner's review" % drafts)
        if not stale_hubs and not bl and not drafts:
            print("ok: hubs fresh, backlog empty, no drafts waiting")
        return

    print("Vault freshness — %s (source: git log, without Meta: true commits)\n" % date.today())
    for label in ("hub", "modul", "osoba", "deal"):
        n, s = per[label]
        if n:
            print("%-10s: %4d files, %4d stale (%d%%)" % (label, n, s, 100 * s // n))
    print("\nBacklog: %d   Drafts: %d" % (bl, drafts))
    print("\nHubs (by staleness ratio):")
    for rel, label, age, ratio in hub_rows:
        print("  %s %5.1fx %4dd  %s" % ("!" if ratio > 1 else " ", ratio, age, rel))
    print("\nTop 15 stalest:")
    for rel, label, age, ratio in sorted(rows, key=lambda r: -r[3])[:15]:
        print("  %5.1fx %4dd %-8s %s" % (ratio, age, label, rel))


if __name__ == "__main__":
    main()
