#!/bin/bash
# modularOS mo-launcher — uruchamia polecenie `mo` z pakietu aplikacji: Node z Contents/Helpers/node i bundel
# Contents/Resources/daemon/mo.cjs (docs/SEJF.md). NIE jest instalowany automatycznie; „Install the mo command”
# w oknie Secrets (albo właściciel ręcznie) tworzy dowiązanie albo kopię w katalogu z PATH, np. ~/.local/bin/mo.
# Szuka aplikacji: MO_APP (ścieżka .app) → katalog tego skryptu w pakiecie → /Applications → ~/Applications.
set -u
app_from_self() {
  local src=$0 d
  while [ -L "$src" ]; do
    d=$(cd "$(dirname "$src")" && pwd -P); src=$(readlink "$src"); case "$src" in /*) ;; *) src="$d/$src" ;; esac
  done
  d=$(cd "$(dirname "$src")" 2>/dev/null && pwd -P) || return 1
  case "$d" in */Contents/Resources/vault) printf '%s' "${d%/Contents/Resources/vault}"; return 0 ;; esac
  return 1
}
for app in "${MO_APP:-}" "$(app_from_self)" /Applications/moduleONE.app "$HOME/Applications/moduleONE.app"; do
  [ -n "$app" ] || continue
  node="$app/Contents/Helpers/node"; js="$app/Contents/Resources/daemon/mo.cjs"
  if [ -x "$node" ] && [ -f "$js" ]; then exec "$node" "$js" "$@"; fi
done
echo "mo: moduleONE.app with the mo command was not found. Install or update moduleONE, or set MO_APP." >&2
exit 123
