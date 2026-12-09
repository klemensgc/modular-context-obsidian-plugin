#!/bin/bash
. "$MO_STUB_DIR/_wspolne.sh"; _n=brew-install.sh; _log CHANGE "$@"
_wyjscie_wrogie
/bin/mkdir -p "$R/opt/homebrew/bin"; /bin/cp "$MO_STUB_DIR/brew" "$R/opt/homebrew/bin/brew"
echo "==> Installation successful!"
