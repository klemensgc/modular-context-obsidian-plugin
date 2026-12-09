#!/bin/bash
. "$MO_STUB_DIR/_wspolne.sh"; _n=odinstaluj.sh; _log CHANGE "$@"
/bin/mkdir -p "$HOME/modularOS-kopie"; /bin/mv "$R/Applications/moduleONE.app" "$HOME/modularOS-kopie/moduleONE.app-kopia"
