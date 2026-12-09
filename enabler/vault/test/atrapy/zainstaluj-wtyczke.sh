#!/bin/bash
# Atrapa skryptu pakietu (WP-PAKIET.md §6.2): kopiuje 4 pliki z FAKE_WTYCZKA do <vault>/.obsidian/plugins/modular-context/.
printf 'zainstaluj-wtyczke.sh %s\n' "$*" >> "${ATRAPY_LOG:-/dev/null}"
d="$1/.obsidian/plugins/modular-context"
mkdir -p "$d" && cp "$FAKE_WTYCZKA"/main.js "$FAKE_WTYCZKA"/styles.css "$FAKE_WTYCZKA"/manifest.json "$FAKE_WTYCZKA"/mcp-server.js "$d"/
