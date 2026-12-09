#!/bin/bash
# modularOS command for agents
# ~/.local/bin/modularos: uruchamia polecenie `modularos` z pakietu aplikacji (Contents/Helpers/node
# i Contents/Resources/daemon/modularos.cjs). Instalacja wstawia ścieżkę pakietu w miejsce @@MODULAROS_APP@@.
# Szuka aplikacji: ścieżka z instalacji → MODULAROS_APP → /Applications → ~/Applications. Nie uruchamia aplikacji.
set -u
first="@@MODULAROS_APP@@"
for app in "$first" "${MODULAROS_APP:-}" /Applications/moduleONE.app "$HOME/Applications/moduleONE.app"; do
  [ -n "$app" ] || continue
  node="$app/Contents/Helpers/node"; js="$app/Contents/Resources/daemon/modularos.cjs"
  if [ -x "$node" ] && [ -f "$js" ]; then exec "$node" "$js" "$@"; fi
done
echo "modularos: modularOS is not on this Mac." >&2
echo "next: the person installs modularOS and opens it once." >&2
exit 69
