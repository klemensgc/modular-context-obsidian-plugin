#!/bin/bash
# Atrapa oficjalnego uninstall.sh Homebrew.
. "$MO_STUB_DIR/_wspolne.sh"; _n=brew-uninstall.sh; _log CHANGE "$@"
/bin/rm -rf "${R:?}/opt/homebrew"; echo "==> Homebrew uninstalled!"
