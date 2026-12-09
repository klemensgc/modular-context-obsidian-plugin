#!/usr/bin/env python3
"""pre-commit.py — stamps `updated:` and `projekt:` on staged .md files (MC 2.0 starter edition).

Called from .githooks/pre-commit. What it does:
1. A file is stamped when it lies in a wiki tree (its type resolves from
   _schemas/map.yaml default-type) or declares `type:` itself, and it HAS frontmatter
   (files without frontmatter, such as raw transcripts, are never touched).
2. `updated:` -> today's date (replaced or inserted).
3. `projekt:` -> from map.yaml project-by-glob, inserted only when missing.

Bypass: MC_SKIP_STAMP=1 (mechanical batches committed with the `Meta: true` trailer).
The stamp never blocks a commit; the gate is schema_lint.py --staged.
Standard library only.
"""
import os, re, subprocess, sys
from datetime import date

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from schema_lint import Config, FM_RE   # noqa: E402


def staged_md():
    out = subprocess.run(["git", "diff", "--cached", "--name-only", "--diff-filter=ACM"],
                         capture_output=True, text=True).stdout
    return [f for f in out.splitlines() if f.endswith(".md")]


def main():
    if os.environ.get("MC_SKIP_STAMP"):
        sys.exit(0)
    try:
        cfg = Config()
    except Exception as e:
        print("[pre-commit] cannot read _schemas/map.yaml (%s) — stamp skipped" % e, file=sys.stderr)
        sys.exit(0)
    today = date.today().isoformat()
    restaged = []
    for rel in staged_md():
        try:
            with open(rel, encoding="utf-8", errors="ignore") as f:
                text = f.read()
        except Exception:
            continue
        m = FM_RE.match(text)
        if not m:
            continue
        fm = m.group(0)
        typ, _ = cfg.resolve_type(rel)
        has_type = re.search(r"^type:\s*\S", fm, re.MULTILINE)
        if typ is None and not has_type:
            continue
        new_fm = fm
        if re.search(r"^updated:", new_fm, re.MULTILINE):
            new_fm = re.sub(r"^updated:.*$", "updated: %s" % today, new_fm, count=1, flags=re.MULTILINE)
        else:
            new_fm = re.sub(r"\n---$", "\nupdated: %s\n---" % today, new_fm, count=1)
        projekt = cfg.resolve_project(rel)
        if projekt and not re.search(r"^projekt:", new_fm, re.MULTILINE):
            new_fm = re.sub(r"\n---$", "\nprojekt: %s\n---" % projekt, new_fm, count=1)
        if new_fm != fm:
            with open(rel, "w", encoding="utf-8") as f:
                f.write(new_fm + text[len(fm):])
            subprocess.run(["git", "add", "--", rel], check=False)
            restaged.append(rel)
    if restaged:
        print("[pre-commit] stamped updated:/projekt: in %d files" % len(restaged), file=sys.stderr)
    sys.exit(0)


if __name__ == "__main__":
    main()
