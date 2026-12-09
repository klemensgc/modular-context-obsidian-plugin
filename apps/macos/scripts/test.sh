#!/bin/bash
# Wszystkie testy bez Xcode: `swift test` (cele MOCoreTests i AppTests, swift-testing), scripts/testy.sh (stare runnery Pulpitu
# i dyktowania, strażniki struktury) i scripts/test-dmg.sh (potok gotowej aplikacji na atrapach). Przy samych narzędziach CLT (xcode-select -p = /Library/Developer/CommandLineTools)
# dokłada flagi frameworka Testing z CLT (D3 v2 §14.1), przy pełnym Xcode woła `swift test` bez nich. Testy nie
# dotykają USB, portu 47823, ~/.modular-context, ~/.claude ani ~/Library/LaunchAgents.
# Użycie: scripts/test.sh [opcje swift test, np. --filter PulpitGranicaTests]
set -euo pipefail
source "$(dirname "$0")/wspolne.sh"
case "${1:-}" in -h|--help) sed -n '2,6p' "$0"; exit 0 ;; esac

CLT_DIR=/Library/Developer/CommandLineTools
FLAGI=()
if [ "$(xcode-select -p 2>/dev/null || true)" = "$CLT_DIR" ]; then
  T="$CLT_DIR/Library/Developer"
  [ -d "$T/Frameworks/Testing.framework" ] \
    || koniec "Narzędzia CLT bez Testing.framework ($T/Frameworks) — zaktualizuj je (Uaktualnienia oprogramowania)"
  FLAGI=(-Xswiftc -F -Xswiftc "$T/Frameworks" -Xlinker -F -Xlinker "$T/Frameworks"
         -Xlinker -rpath -Xlinker "$T/Frameworks" -Xlinker -rpath -Xlinker "$T/usr/lib")
fi

krok "swift test (MOCoreTests, AppTests)"
# ${FLAGI[@]+…}: pusta tablica przy set -u w bash 3.2 (macOS) to błąd „unbound variable”.
( cd "$EKRANIK_ROOT" && swift test ${FLAGI[@]+"${FLAGI[@]}"} "$@" ) || koniec "swift test"
ok "swift test"

bash "$EKRANIK_ROOT/scripts/testy.sh"
bash "$EKRANIK_ROOT/scripts/test-dmg.sh"
