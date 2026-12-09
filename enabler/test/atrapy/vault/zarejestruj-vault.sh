#!/bin/bash
# Atrapa skryptu E3 o tym samym interfejsie (WP-ENABLER §5.3, etap 2 K-5: --sprawdz tylko czyta).
. "$MO_STUB_DIR/_wspolne.sh"
v="" p="" s=""; args=("$@")
while [ $# -gt 0 ]; do case "$1" in --vault) v=$2; shift;; --przywroc) p=1;; --sprawdz) s=1;; esac; shift; done
f="$HOME/Library/Application Support/obsidian/obsidian.json"
if [ -n "$s" ]; then _log READ "${args[@]}"; /usr/bin/grep -qsF "\"$v\"" "$f" && exit 0; exit 3; fi
_log CHANGE "${args[@]}"
if pgrep -x Obsidian >/dev/null; then echo "Quit Obsidian" >&2; exit 10; fi
_st obsidian_json_weird && exit 22
/bin/mkdir -p "${f%/*}"
if [ -n "$p" ]; then echo '{"vaults":{}}' > "$f"; exit 0; fi
printf '{"vaults":{"abc":{"path":"%s","ts":1}}}\n' "$v" > "$f"; exit 0
