#!/bin/bash
# inwentarz-plikow.sh — spis plików ze zgodzonych folderów (ścieżka, rozmiar, data, rodzaj), BEZ treści.
#
#   inwentarz-plikow.sh [--vault <ścieżka>] [--out <katalog>] [--limit 300] [--na-sucho]
#
# Foldery bierze wyłącznie ze zgody `d.files` w silniku (`consent list --json`); bez zgody kod 11
# i żaden folder nie jest otwierany. Wynik w <out> (domyślnie <MO_SETUP_HOME>/scan, 0700):
#   files.manifest.tsv   pliki do przeczytania, najnowsze pierwsze, najwyżej --limit (domyślnie 300)
#   files.skipped.tsv    co pominięto i dlaczego (klasa), bez treści
#   files.summary.tsv    liczby per klasa
# Pomija: .git, node_modules, Library, ukryte pliki i foldery, .env*, *.pem, *.p12, *.pfx, *.key,
# id_rsa*/id_ed25519*/id_ecdsa*, *.kdbx, pęki kluczy, eksporty haseł; plik tekstowy do 1 MB
# z wzorcem sekretu (pominięty i policzony). Limity: txt/md/csv do 5 MB, pdf/doc/docx/rtf do 20 MB.
# pptx i xlsx są pomijane i liczone. Dowiązań symbolicznych nie śledzi.
# --na-sucho: sprawdza zgodę i foldery, mówi, co by spisał i gdzie; niczego nie otwiera poza listą zgód
# i niczego nie zapisuje.
# Kody: 0 · 2 · 11 (brak zgody) · 12 (brak silnika albo Pythona) · 20 · 22 (folder łamie reguły §3).
set -u
TU=$(cd "$(dirname "$0")/.." && pwd)
. "$TU/lib/wspolne.sh"

VAULT="" OUT="" LIMIT=300
while [ $# -gt 0 ]; do
    case "$1" in
        --vault) VAULT=${2:-}; shift 2 ;;
        --out) OUT=${2:-}; shift 2 ;;
        --limit) LIMIT=${2:-}; shift 2 ;;
        --na-sucho) MO_NA_SUCHO=1; shift ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        *) mo_die 2 "Unknown option: $1" ;;
    esac
done
case "$LIMIT" in ''|*[!0-9]*) mo_die 2 "--limit must be a whole number." ;; esac
mo_guard_base
[ -n "$OUT" ] || OUT="${MO_SETUP_HOME:-$HOME/.modular-context/setup}/scan"
OUT=$(mo_abs "$OUT")
[ -z "$VAULT" ] || VAULT=$(mo_abs "$VAULT")
mo_guard_path "$OUT"
mo_need_python
SILNIK=$(mo_engine) || mo_die 12 "The setup engine modularos-setup was not found."

TMPD=$(mktemp -d "${TMPDIR:-/tmp}/mo-inwentarz.XXXXXX") || mo_die 1 "No temporary folder."
trap 'rm -rf "$TMPD"' EXIT
"$SILNIK" consent list --json > "$TMPD/zgody.ndjson" || mo_die 20 "The setup engine could not list consents."
"$MO_PY" -I "$TU/lib/zgody.py" on "$TMPD/zgody.ndjson" d.files \
    || mo_die 11 "The consent \"Folders I choose\" is off, so no folder was read."
"$MO_PY" -I "$TU/lib/zgody.py" folders "$TMPD/zgody.ndjson" --home "$HOME" --vault "$VAULT" > "$TMPD/foldery" \
    || exit $?
[ -s "$TMPD/foldery" ] || mo_die 2 "The consent \"Folders I choose\" has no folders yet. Add a folder in modularOS."
if [ "$MO_NA_SUCHO" = 1 ]; then
    ILE=$(grep -c . "$TMPD/foldery")
    mo_say "would list up to $LIMIT files (names, sizes and dates, no contents) from $ILE chosen folders:"
    while IFS= read -r f; do mo_say "  $(mo_tilde "$f")"; done < "$TMPD/foldery"
    mo_say "would write $(mo_tilde "$OUT")/files.manifest.tsv, files.skipped.tsv and files.summary.tsv"
    mo_say "Dry run: nothing was read or written."
    exit 0
fi

mkdir -p "$OUT" && chmod 700 "$OUT" || mo_die 20 "Could not create $(mo_tilde "$OUT")."
"$MO_PY" -I - "$TMPD/foldery" "$OUT" "$LIMIT" <<'PY' || mo_die 20 "The file list could not be made."
import os, re, sys
from datetime import datetime, timezone

foldery, out, limit = sys.argv[1], sys.argv[2], int(sys.argv[3])
MB = 1024 * 1024
KINDS = {".pdf": ("pdf", 20 * MB), ".txt": ("txt", 5 * MB), ".md": ("md", 5 * MB), ".csv": ("csv", 5 * MB),
         ".doc": ("doc", 20 * MB), ".docx": ("docx", 20 * MB), ".rtf": ("rtf", 20 * MB)}
OFFICE = {".pptx", ".ppt", ".xlsx", ".xls", ".key", ".numbers", ".pages"}
PRUNE_DIRS = {".git", "node_modules", "Library"}
SECRET_NAME = re.compile(
    r"(^\.env|\.pem$|\.p12$|\.pfx$|\.key$|^id_(rsa|dsa|ecdsa|ed25519)|\.kdbx$|\.keychain(-db)?$|\.1pux$|\.agilekeychain$"
    r"|(password|passwort|passwd|hasla|hasła|1password|bitwarden|lastpass|keepass|dashlane).*\.(csv|txt|json|xml|1pif)$)",
    re.IGNORECASE)
SECRET_TEXT = re.compile(
    rb"(sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}"
    rb"|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"
    rb"|-----BEGIN [A-Z ]*PRIVATE KEY-----|Bearer [A-Za-z0-9._~+/-]{16,})")
TEXT_KINDS = {"txt", "md", "csv", "rtf"}

kept, skipped, counts = [], [], {}

def skip(path, why):
    skipped.append((path, why))
    counts[why] = counts.get(why, 0) + 1

with open(foldery, encoding="utf-8") as f:
    roots = [l.rstrip("\n") for l in f if l.strip()]
seen = set()
for root in roots:
    for cur, dirs, files in os.walk(root, followlinks=False):
        keep_dirs = []
        for d in dirs:
            if d.startswith(".") or d in PRUNE_DIRS:
                skip(os.path.join(cur, d) + "/", "excluded-folder")
            elif os.path.islink(os.path.join(cur, d)):
                skip(os.path.join(cur, d), "link")
            else:
                keep_dirs.append(d)
        dirs[:] = sorted(keep_dirs)
        for fn in sorted(files):
            p = os.path.join(cur, fn)
            if p in seen:
                continue
            seen.add(p)
            if "\t" in p or "\n" in p:
                skip(p.replace("\t", " ").replace("\n", " "), "odd-name")
                continue
            if fn.startswith("."):
                skip(p, "hidden" if not SECRET_NAME.search(fn) else "secret-name")
                continue
            if os.path.islink(p):
                skip(p, "link")
                continue
            if SECRET_NAME.search(fn):
                skip(p, "secret-name")
                continue
            ext = os.path.splitext(fn)[1].lower()
            if ext in OFFICE:
                skip(p, "office-not-read")
                continue
            if ext not in KINDS:
                skip(p, "other-type")
                continue
            try:
                st = os.stat(p)
            except OSError:
                skip(p, "unreadable")
                continue
            kind, cap = KINDS[ext]
            if st.st_size > cap:
                skip(p, "too-large")
                continue
            if kind in TEXT_KINDS and st.st_size <= MB:
                try:
                    with open(p, "rb") as fh:
                        if SECRET_TEXT.search(fh.read()):
                            skip(p, "secret-content")
                            continue
                except OSError:
                    skip(p, "unreadable")
                    continue
            kept.append((st.st_mtime, p, st.st_size, kind))

kept.sort(key=lambda r: (-r[0], r[1]))
for _, p, _, _ in kept[limit:]:
    skip(p, "over-limit")
kept = kept[:limit]

def iso(ts):
    return datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

def write(name, lines):
    path = os.path.join(out, name)
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    os.replace(tmp, path)

write("files.manifest.tsv", ["# path\tsize\tmodified\tkind"] +
      ["%s\t%d\t%s\t%s" % (p, size, iso(m), kind) for m, p, size, kind in kept])
write("files.skipped.tsv", ["# path\treason"] + ["%s\t%s" % (p, why) for p, why in skipped])
write("files.summary.tsv", ["# class\tcount", "listed\t%d" % len(kept)] +
      ["%s\t%d" % (k, counts[k]) for k in sorted(counts)])
print("Listed %d files to read; skipped %d (%s)." % (
    len(kept), len(skipped), ", ".join("%s %d" % (k, counts[k]) for k in sorted(counts)) or "none"))
PY
mo_say "File list: $(mo_tilde "$OUT")/files.manifest.tsv"
exit 0
