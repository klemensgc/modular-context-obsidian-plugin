#!/bin/bash
# Atrapa skryptu E3 o tym samym interfejsie (spis plików ze zgodzonych folderów, bez treści).
. "$MO_STUB_DIR/_wspolne.sh"; _log CHANGE "$@"
o=""; while [ $# -gt 0 ]; do case "$1" in --out) o=$2; shift;; esac; shift; done
case "$o" in /private/tmp/?*|/tmp/?*) ;; *) echo "atrapa inwentarz: --out poza piaskownicą" >&2; exit 99;; esac
/bin/mkdir -p "$o"; printf '# path\tsize\tmodified\tkind\n' > "$o/files.manifest.tsv"; echo "Listed 0 files to read; skipped 0 (none)."; exit 0
