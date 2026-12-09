#!/bin/bash
# modularOS command for agents
# Launcher polecenia `modularos` w pakiecie (Contents/Resources/agent): Node z Contents/Helpers/node i bundel
# Contents/Resources/daemon/modularos.cjs. Na wzór vault/mo-launcher.sh; pętla szukania jest ta sama co w szablonie
# core/packages/shared/agent/shim.sh (test porównuje obie). Szuka aplikacji: pakiet tego skryptu → MODULAROS_APP →
# /Applications → ~/Applications. Nie uruchamia aplikacji.
set -u
app_from_self() {
  local src=$0 d
  while [ -L "$src" ]; do
    d=$(cd "$(dirname "$src")" && pwd -P); src=$(readlink "$src"); case "$src" in /*) ;; *) src="$d/$src" ;; esac
  done
  d=$(cd "$(dirname "$src")" 2>/dev/null && pwd -P) || return 1
  case "$d" in */Contents/Resources/agent) printf '%s' "${d%/Contents/Resources/agent}"; return 0 ;; esac
  return 1
}
first="$(app_from_self)"
for app in "$first" "${MODULAROS_APP:-}" /Applications/moduleONE.app "$HOME/Applications/moduleONE.app"; do
  [ -n "$app" ] || continue
  node="$app/Contents/Helpers/node"; js="$app/Contents/Resources/daemon/modularos.cjs"
  if [ -x "$node" ] && [ -f "$js" ]; then exec "$node" "$js" "$@"; fi
done
echo "modularos: modularOS is not on this Mac." >&2
echo "next: the person installs modularOS and opens it once." >&2
exit 69
