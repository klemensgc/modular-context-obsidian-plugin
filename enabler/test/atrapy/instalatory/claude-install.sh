#!/bin/bash
. "$MO_STUB_DIR/_wspolne.sh"; _n=claude-install.sh; _log CHANGE "$@"
/bin/mkdir -p "$HOME/.local/bin" "$HOME/.local/share/claude"; /bin/cp "$MO_STUB_DIR/claude" "$HOME/.local/bin/claude"
echo "Claude Code successfully installed!"
