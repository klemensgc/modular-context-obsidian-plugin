#!/bin/bash
# Atrapa skryptu E3 o tym samym interfejsie (WP-ENABLER §5.3).
. "$MO_STUB_DIR/_wspolne.sh"; _log CHANGE "$@"
cel="" tryb=""; while [ $# -gt 0 ]; do case "$1" in --cel) cel=$2; shift;; --tryb) tryb=$2; shift;; esac; shift; done
if [ "$tryb" = nowy ] && [ -d "$cel" ] && [ -n "$(ls -A "$cel")" ]; then echo "Cel nie jest pusty." >&2; exit 22; fi
/bin/mkdir -p "$cel/_claude/budowniczy"; [ "$tryb" = nowy ] && echo "# Vault" > "$cel/CLAUDE.md"; exit 0
