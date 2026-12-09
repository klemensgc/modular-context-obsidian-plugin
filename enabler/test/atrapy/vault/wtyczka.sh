#!/bin/bash
# Atrapa skryptu E3 o tym samym interfejsie (WP-ENABLER §5.3).
. "$MO_STUB_DIR/_wspolne.sh"; _log CHANGE "$@"
v="" z="" p=""; while [ $# -gt 0 ]; do case "$1" in --vault) v=$2; shift;; --zrodlo) z=$2; shift;; --przywroc) p=1;; esac; shift; done
case "$v" in /private/tmp/?*|/tmp/?*) ;; *) echo "atrapa wtyczka.sh: vault poza piaskownicą" >&2; exit 99;; esac
d="$v/.obsidian/plugins/modular-context"
if [ -n "$p" ]; then /bin/rm -rf "${d:?}"; echo '[]' > "$v/.obsidian/community-plugins.json"; exit 0; fi
/bin/mkdir -p "$d"; for f in main.js styles.css manifest.json mcp-server.js; do /bin/cp "$z/$f" "$d/$f" || exit 20; done
echo '["modular-context"]' > "$v/.obsidian/community-plugins.json"; exit 0
