#!/bin/bash
. "$MO_STUB_DIR/_wspolne.sh"; _n=zbuduj.sh; _log CHANGE "$@"
# K-4: działająca aplikacja → kod 3 (jak prawdziwy zbuduj.sh); --cel ~/Applications → instalacja w domu
_st app_running && { echo "  BŁĄD moduleONE.app działa. Zamknij ją z menu (Quit modularOS)." >&2; exit 3; }
# Kod 4: SDK narzędzi Apple nie zbuduje aplikacji (jak prawdziwy zbuduj.sh przed budową)
_st zbuduj_sdk && { echo "  ERROR the macOS 27.2 SDK of these Command Line Tools can't compile SwiftUI views without the full Xcode" >&2; exit 4; }
cel="$R/Applications"
while [ $# -gt 0 ]; do case "$1" in --cel) case "$2" in "~/Applications"|"$HOME/Applications") cel="$HOME/Applications";; esac; shift;; esac; shift; done
here=$(cd "$(dirname "$0")/.." && pwd)
head=$(/bin/cat "$here/.git/stub-head"); a="$cel/moduleONE.app/Contents"
/bin/mkdir -p "$a/Resources/daemon" "$a/Helpers"
printf '{\n  "moduleONECommit": "%s",\n  "buildNumber": 1\n}\n' "${head:0:12}" > "$a/Resources/BUILDINFO.json"
/bin/cp "$MO_STUB_DIR/aplikacja/node" "$a/Helpers/node"; echo "// atrapa" > "$a/Resources/daemon/dockd.cjs"
echo "installed: $cel/moduleONE.app"
