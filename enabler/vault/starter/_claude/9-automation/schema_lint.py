#!/usr/bin/env python3
"""schema_lint.py — write-contract checker for an MC 2.0 vault (starter edition).

Rules come from _schemas/ (map.yaml + the per-type files). Standard library only.

Modes:
  python3 _claude/9-automation/schema_lint.py FILE [FILE...]   # lint the given files
  python3 _claude/9-automation/schema_lint.py --staged         # staged .md files (pre-commit)
  python3 _claude/9-automation/schema_lint.py --all            # whole vault (informational sweep)
  python3 _claude/9-automation/schema_lint.py --hook           # PostToolUse: JSON on stdin, report on stderr

Exit: any FAIL -> 1 (in --hook mode 2, so the report goes back to the agent), otherwise 0.
"""
import json, os, re, subprocess, sys

VAULT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCHEMAS = os.path.join(VAULT, "_schemas")

TYPE_ENUM = {"modul", "osoba", "deal", "event", "spotkanie", "log", "sesja"}
REMOVED_FIELDS = ("cadence", "audience", "depends-on", "sources")
STATUS_ENUM = {
    "modul": {"stable", "draft", "needs-update", "archive"},
    "osoba": {"aktywna", "eks", "zamknieta", "draft"},
}
RELACJA_ENUM = {"zespol", "kontakt", "kandydat", "external"}
RODZAJ_ENUM = {"decyzja", "hire", "sprzedaz", "cena", "incydent", "inne"}
AGENT_ENUM = {"claude-code", "codex"}
ZRODLO_ENUM = {"interview", "files", "gmail", "calendar", "whatsapp", "manual"}
EVENT_FILENAME = re.compile(
    r"^\d{4}-\d{2}-\d{2}-(decyzja|hire|sprzedaz|cena|incydent|inne)-[\w-]+\.md$")
SESJA_FILENAME = re.compile(r"^\d{4}-\d{2}-\d{2}-(claude-code|codex)-[\w-]+\.md$")
SESJA_SECTIONS = ("## Goal", "## Done", "## Result")
DEFAULT_CATEGORIES = ["meetings", "product", "clients", "research", "strategy", "personal", "other"]

_GIT_TRACKED = None


def git_tracked(rel):
    """Is the file known to git? A new file without `updated:` is a WARN, not a FAIL:
    the pre-commit hook stamps the field when the file is committed."""
    global _GIT_TRACKED
    if _GIT_TRACKED is None:
        try:
            out = subprocess.run(["git", "ls-files"], capture_output=True,
                                 text=True, cwd=VAULT, check=True).stdout
            _GIT_TRACKED = set(out.splitlines())
        except Exception:
            _GIT_TRACKED = set()
    return rel in _GIT_TRACKED


# ── small YAML subset parser (no PyYAML needed) ─────────────────────────────

def _strip_comment(line):
    out, quote = [], None
    for i, ch in enumerate(line):
        if quote:
            out.append(ch)
            if ch == quote:
                quote = None
            continue
        if ch in ("'", '"'):
            quote = ch
            out.append(ch)
            continue
        if ch == "#" and (i == 0 or line[i - 1] in " \t"):
            break
        out.append(ch)
    return "".join(out).rstrip()


def _unquote(s):
    s = s.strip()
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ("'", '"'):
        return s[1:-1]
    return s


def _split_top(s, sep):
    parts, depth, quote, cur = [], 0, None, []
    for ch in s:
        if quote:
            cur.append(ch)
            if ch == quote:
                quote = None
            continue
        if ch in ("'", '"'):
            quote = ch
            cur.append(ch)
            continue
        if ch in "[{":
            depth += 1
        elif ch in "]}":
            depth -= 1
        if ch == sep and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    if cur:
        parts.append("".join(cur))
    return [p.strip() for p in parts if p.strip()]


def _parse_value(raw):
    raw = raw.strip()
    if raw == "" or raw == "null":
        return None
    if raw.startswith("[") and raw.endswith("]"):
        inner = raw[1:-1].strip()
        return [_unquote(x) for x in _split_top(inner, ",")] if inner else []
    if raw.startswith("{") and raw.endswith("}"):
        d = {}
        for part in _split_top(raw[1:-1], ","):
            if ":" in part:
                k, _, v = part.partition(":")
                d[_unquote(k)] = _parse_value(v)
        return d
    return _unquote(raw)


class _Node:
    def __init__(self):
        self.map = {}
        self.items = []

    def resolve(self):
        if self.items:
            return [v.resolve() if isinstance(v, _Node) else v for v in self.items]
        return {k: (v.resolve() if isinstance(v, _Node) else v) for k, v in self.map.items()}


def parse_yaml_subset(text):
    root = _Node()
    stack = [(-1, root)]
    for line in text.splitlines():
        line2 = _strip_comment(line)
        if not line2.strip():
            continue
        indent = len(line2) - len(line2.lstrip())
        content = line2.strip()
        while len(stack) > 1 and indent <= stack[-1][0]:
            stack.pop()
        parent = stack[-1][1]
        if content.startswith("- "):
            item = content[2:].strip()
            m = re.match(r"^([\w-]+):\s+(.+)$", item)
            if m and not item.startswith(("'", '"', "[", "{")):
                parent.items.append({m.group(1): _parse_value(m.group(2))})
            else:
                parent.items.append(_parse_value(item))
        elif content.endswith(":"):
            key = _unquote(content[:-1])
            child = _Node()
            parent.map[key] = child
            stack.append((indent, child))
        elif ":" in content:
            key, _, rest = content.partition(":")
            parent.map[_unquote(key)] = _parse_value(rest)
    return root.resolve()


# ── map.yaml -> configuration ───────────────────────────────────────────────

def load_map():
    with open(os.path.join(SCHEMAS, "map.yaml"), encoding="utf-8", errors="ignore") as f:
        return parse_yaml_subset(f.read())


def glob_to_re(glob):
    """map.yaml glob -> regex (fnmatch does not know '**')."""
    out, i = [], 0
    while i < len(glob):
        c = glob[i]
        if glob[i:i + 2] == "**":
            out.append(".*")
            i += 2
            if i < len(glob) and glob[i] == "/":
                i += 1
        elif c == "*":
            out.append("[^/]*")
            i += 1
        elif c == "[":
            j = glob.index("]", i)
            out.append(glob[i:j + 1])
            i = j + 1
        else:
            out.append(re.escape(c))
            i += 1
    return re.compile("^" + "".join(out) + "$")


def _prefix_matcher(p):
    """A tree entry is a plain prefix ('osoby') or a glob of the first segment ('[0-9]_*')."""
    p = p.rstrip("/")
    if any(ch in p for ch in "*["):
        rx = glob_to_re(p)
        return lambda rel: rx.match(rel.split("/")[0]) is not None
    return lambda rel: rel == p or rel.startswith(p + "/")


class Config:
    def __init__(self):
        m = load_map()
        self.default_type = [(glob_to_re(g), t, g) for g, t in (m.get("default-type") or {}).items()]
        self.project_by_glob = [(glob_to_re(g), p) for g, p in (m.get("project-by-glob") or {}).items()]
        trees = m.get("trees") or {}
        self.wiedza = [_prefix_matcher(p) for p in (trees.get("wiedza") or [])]
        self.prywatne_prefixes = [p.rstrip("/") for p in (trees.get("prywatne") or [])]
        self.prywatne = [_prefix_matcher(p) for p in self.prywatne_prefixes]
        self.hubs = list(m.get("hubs") or [])
        self.categories = set(m.get("transcript-categories") or DEFAULT_CATEGORIES)
        lints = m.get("lints") or {}
        dh = lints.get("dated-headers") or {}
        self.dated_forbid = re.compile(dh.get("forbid-pattern") or r"(^#{1,6} .*20\d{2}[-.]\d{2}|🆕 NEW)")
        onum = lints.get("operational-numbers") or {}
        self.opnum_forbid = re.compile(onum.get("forbid-pattern") or r"\b\d+ +(customers|clients|users) +(live|active)\b",
                                       re.IGNORECASE)
        self.opnum_allow = re.compile(onum.get("allow-format") or r"as of \d{4}-\d{2}-\d{2}, canon: \S+")
        hb = lints.get("hub-budget") or {}
        self.hub_budget_kb = int(hb.get("max-kb") or 25)
        cd = lints.get("content-denylist") or {}
        self.denylist_paths = [glob_to_re(g) for g in (cd.get("paths") or [])]
        self.denylist_patterns = [re.compile(p, re.IGNORECASE) for p in (cd.get("patterns") or [])]

    def resolve_type(self, rel):
        for rx, t, _ in self.default_type:
            if rx.match(rel):
                return t, True
        return None, False

    def resolve_project(self, rel):
        for rx, p in self.project_by_glob:
            if rx.match(rel):
                if p == "{folder}":
                    top = rel.split("/")[0]
                    return re.sub(r"^\d+_", "", top).lower() or None
                return p
        return None

    def in_wiedza(self, rel):
        return any(f(rel) for f in self.wiedza)

    def in_prywatne(self, rel):
        return any(f(rel) for f in self.prywatne)

    def is_hub(self, rel):
        if rel in self.hubs:
            return True
        parts = rel.split("/")
        return (len(parts) == 2 and re.match(r"^\d+_", parts[0]) is not None
                and parts[1] == parts[0] + "_index.md")


# ── frontmatter ─────────────────────────────────────────────────────────────

FM_RE = re.compile(r"^---\n(.*?)\n---", re.DOTALL)


def parse_fm(text):
    m = FM_RE.match(text)
    if not m:
        return None, text
    fields = {}
    for line in m.group(1).splitlines():
        km = re.match(r"^([\w-]+):\s*(.*)$", line)
        if km:
            fields[km.group(1)] = km.group(2).strip().strip('"').strip("'")
    return fields, text[m.end():]


# ── lints ───────────────────────────────────────────────────────────────────

def lint_dated_headers(cfg, rel, text, typ):
    """No dated headings outside ## Log (history lives in git)."""
    if typ not in ("modul", "osoba"):
        return []
    findings, in_log = [], False
    for n, line in enumerate(text.splitlines(), 1):
        if re.match(r"^##\s+Log\b", line):
            in_log = True
            continue
        if in_log and re.match(r"^#{1,2}\s", line):
            in_log = False
        if in_log:
            continue
        if cfg.dated_forbid.search(line):
            findings.append(("FAIL", rel, "l.%d: dated heading outside ## Log — history is git ('%s')"
                             % (n, line.strip()[:60])))
    return findings


def lint_links_directional(cfg, rel, text):
    """A wiki file never links into a private tree (link-rules: deny wiedza -> prywatne)."""
    if not cfg.in_wiedza(rel):
        return []
    findings = []
    targets = re.findall(r"\[\[([^\]|#]+)", text) + re.findall(r"\]\(([^)#\s]+)", text)
    for t in targets:
        t = t.strip()
        while t.startswith("./") or t.startswith("../"):
            t = t[3:] if t.startswith("../") else t[2:]
        if cfg.in_prywatne(t) or any(("/" + p + "/") in ("/" + t + "/") for p in cfg.prywatne_prefixes):
            findings.append(("FAIL", rel, "link from the wiki into a private tree: [[%s]]" % t))
    return findings


def lint_operational_numbers(cfg, rel, text, typ):
    if typ not in ("modul", "deal"):
        return []
    findings = []
    for n, line in enumerate(text.splitlines(), 1):
        if cfg.opnum_forbid.search(line) and not cfg.opnum_allow.search(line):
            findings.append(("FAIL", rel, "l.%d: operational number written as a fact — use "
                             "'N (as of YYYY-MM-DD, canon: <system>)'" % n))
    return findings


def head_body_size(rel):
    r = subprocess.run(["git", "show", "HEAD:%s" % rel], capture_output=True, cwd=VAULT)
    if r.returncode != 0:
        return None
    body = FM_RE.sub("", r.stdout.decode("utf-8", errors="ignore"), count=1)
    return len(body.encode("utf-8"))


def lint_hub_budget(cfg, rel, raw_bytes, typ, status=None):
    """Hub budget in delta mode: FAIL only when the file is over budget AND grew."""
    if not cfg.is_hub(rel) or status == "archive":
        return []
    body = FM_RE.sub("", raw_bytes.decode("utf-8", errors="ignore"), count=1)
    size = len(body.encode("utf-8"))
    if size / 1024 <= cfg.hub_budget_kb:
        return []
    prev = head_body_size(rel)
    grew = prev is None or size > prev
    return [("FAIL" if grew else "WARN", rel,
             "hub budget: %.0f KB > %d KB — split into a short hub and child modules"
             % (size / 1024, cfg.hub_budget_kb))]


def lint_content_denylist(cfg, rel, text):
    findings = []
    if any(rx.match(rel) for rx in cfg.denylist_paths):
        for pat in cfg.denylist_patterns:
            if pat.search(text):
                findings.append(("FAIL", rel, "content-denylist: sensitive content (money, evaluation, "
                                 "phone number or secret) — move it to _private/"))
                break
    return findings


def lint_raw_transcript_frontmatter(rel, text):
    """A raw transcript gets no frontmatter from us; fields live in -summary.md."""
    if not rel.startswith("_transcripts/") or "/" not in rel[len("_transcripts/"):]:
        return []
    if rel.endswith("-summary.md"):
        return []
    fm, _ = parse_fm(text)
    if fm and fm.get("type"):
        return [("FAIL", rel, "type: in a raw transcript — typed fields belong in the -summary.md file")]
    return []


def lint_legacy_fields(rel, fm, typ):
    if not fm:
        return []
    findings = []
    for f in REMOVED_FIELDS:
        if f in fm:
            if f == "sources" and typ == "spotkanie" and rel.endswith("-summary.md"):
                continue
            findings.append(("WARN", rel, "field '%s:' does not exist in this contract" % f))
    return findings


def lint_typed_fields(cfg, rel, fm, typ, explicit, text):
    findings = []
    lvl = "FAIL" if explicit else "WARN"

    def req(field, msg=None):
        if not fm or fm.get(field) in ("", None):
            findings.append((lvl, rel, msg or "missing required field '%s:' (type %s)" % (field, typ)))

    def enum(field, allowed):
        if fm and fm.get(field) and fm[field] not in allowed:
            findings.append((lvl, rel, "'%s: %s' is not one of %s" % (field, fm[field], sorted(allowed))))

    if typ in ("modul", "osoba", "deal", "event", "sesja"):
        req("title")
        if not fm or fm.get("updated") in ("", None):
            u_lvl = "WARN" if not git_tracked(rel) else lvl
            findings.append((u_lvl, rel, "missing 'updated:' (the pre-commit hook stamps it)"))
    if fm and fm.get("zrodlo"):
        vals = [v.strip() for v in re.split(r"[,\[\]]", fm["zrodlo"]) if v.strip()]
        for v in vals:
            if v not in ZRODLO_ENUM:
                findings.append(("WARN", rel, "'zrodlo: %s' is not one of %s" % (v, sorted(ZRODLO_ENUM))))

    if typ == "modul":
        req("status")
        enum("status", STATUS_ENUM["modul"])
    elif typ == "osoba":
        req("relacja")
        enum("relacja", RELACJA_ENUM)
        req("status")
        enum("status", STATUS_ENUM["osoba"])
    elif typ == "event":
        req("data")
        req("rodzaj")
        enum("rodzaj", RODZAJ_ENUM)
        if not EVENT_FILENAME.match(os.path.basename(rel)):
            findings.append(("FAIL", rel, "event file name is not YYYY-MM-DD-{rodzaj}-{slug}.md"))
        if not fm or "osoby" not in fm:
            findings.append(("WARN", rel, "event without 'osoby:' (recommended once people cards exist)"))
    elif typ == "sesja":
        req("data")
        req("agent")
        enum("agent", AGENT_ENUM)
        if not SESJA_FILENAME.match(os.path.basename(rel)):
            findings.append(("FAIL", rel, "session file name is not YYYY-MM-DD-{claude-code|codex}-{slug}.md"))
        for sec in SESJA_SECTIONS:
            if sec not in text:
                findings.append((lvl, rel, "session record without section '%s'" % sec))
    elif typ == "spotkanie" and rel.endswith("-summary.md"):
        if fm:
            req("date")
            req("category")
            enum("category", cfg.categories)
            parts = rel.split("/")
            if fm.get("category") and len(parts) >= 3 and fm["category"] != parts[1]:
                findings.append(("FAIL", rel, "category '%s' does not match folder '%s'" % (fm["category"], parts[1])))
            if "uczestnicy" not in fm and "uczestnicy-nierozpoznani" not in fm:
                findings.append(("WARN", rel, "summary without 'uczestnicy:' or 'uczestnicy-nierozpoznani:'"))
        else:
            findings.append(("WARN", rel, "summary without frontmatter"))
    elif typ == "log" and fm and fm.get("type") == "log":
        req("data")
        req("agent")
    return findings


def lint_file(cfg, rel, raw, is_new):
    findings = []
    text = raw.decode("utf-8", errors="ignore")
    fm, _body = parse_fm(text)
    typ, mapped = cfg.resolve_type(rel)
    explicit = bool(fm and fm.get("type"))
    if explicit:
        if fm["type"] not in TYPE_ENUM:
            lvl = "WARN" if (mapped and typ is None) else "FAIL"
            findings.append((lvl, rel, "'type: %s' is not one of %s" % (fm["type"], sorted(TYPE_ENUM))))
            explicit = False
        else:
            typ = fm["type"]

    if is_new and typ is None:
        if cfg.in_wiedza(rel):
            findings.append(("FAIL", rel, "NEW file in a wiki tree without a type (add 'type:' or move it)"))
        elif (not mapped and not cfg.in_prywatne(rel) and not rel.startswith("_transcripts-backlog/")
              and "/" in rel):
            findings.append(("WARN", rel, "new file outside the type map — entity -> give it a type, "
                             "deliverable -> _workspace/"))

    findings += lint_links_directional(cfg, rel, text)
    findings += lint_raw_transcript_frontmatter(rel, text)
    if typ is None:
        return findings
    findings += lint_dated_headers(cfg, rel, text, typ)
    findings += lint_operational_numbers(cfg, rel, text, typ)
    findings += lint_hub_budget(cfg, rel, raw, typ, (fm or {}).get("status"))
    findings += lint_content_denylist(cfg, rel, text)
    findings += lint_legacy_fields(rel, fm, typ)
    findings += lint_typed_fields(cfg, rel, fm, typ, explicit, text)
    if typ == "modul" and fm and fm.get("converted") == "true" and "## Stan" not in text:
        findings.append(("FAIL", rel, "converted: true without a '## Stan' section"))
    return findings


# ── collecting files ────────────────────────────────────────────────────────

def staged_files():
    out = subprocess.run(["git", "diff", "--cached", "--name-status", "--diff-filter=ACM"],
                         capture_output=True, text=True, cwd=VAULT).stdout
    files = []
    for line in out.splitlines():
        parts = line.split("\t")
        if len(parts) >= 2 and parts[-1].endswith(".md"):
            files.append((parts[-1], parts[0].startswith("A")))
    return files


def tracked(rel):
    r = subprocess.run(["git", "ls-files", "--error-unmatch", rel], capture_output=True, cwd=VAULT)
    return r.returncode == 0


def all_files():
    files = []
    for root, dirs, names in os.walk(VAULT):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d != "node_modules"]
        for fn in names:
            if fn.endswith(".md"):
                files.append((os.path.relpath(os.path.join(root, fn), VAULT), False))
    return sorted(files)


def run(pairs, hook_mode=False):
    cfg = Config()
    fails = warns = 0
    stream = sys.stderr if hook_mode else sys.stdout
    for rel, is_new in pairs:
        path = os.path.join(VAULT, rel)
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as f:
            raw = f.read()
        for level, r, msg in lint_file(cfg, rel, raw, is_new):
            print("[schema-lint] %s %s: %s" % (level, r, msg), file=stream)
            if level == "FAIL":
                fails += 1
            else:
                warns += 1
    if fails or warns:
        print("[schema-lint] %d FAIL, %d WARN" % (fails, warns), file=stream)
    return fails


def main():
    args = sys.argv[1:]
    if "--hook" in args:
        try:
            payload = json.load(sys.stdin)
        except Exception:
            sys.exit(0)
        fp = (payload.get("tool_input") or {}).get("file_path", "")
        if not fp.endswith(".md") or not os.path.abspath(fp).startswith(VAULT + os.sep):
            sys.exit(0)
        rel = os.path.relpath(os.path.abspath(fp), VAULT)
        sys.exit(2 if run([(rel, not tracked(rel))], hook_mode=True) else 0)
    if "--staged" in args:
        sys.exit(1 if run(staged_files()) else 0)
    if "--all" in args:
        sys.exit(1 if run(all_files()) else 0)
    if not args:
        print(__doc__)
        sys.exit(0)
    pairs = []
    for a in args:
        rel = os.path.relpath(os.path.abspath(a), VAULT)
        pairs.append((rel, not tracked(rel)))
    sys.exit(1 if run(pairs) else 0)


if __name__ == "__main__":
    main()
