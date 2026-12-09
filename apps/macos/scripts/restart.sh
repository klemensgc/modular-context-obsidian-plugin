#!/bin/bash
# Uruchamia Ekranik od nowa (agent launchd com.modular-context.ekranik). Nowej wersji nie kopiuje —
# do tego służy scripts/install.sh --tak.
# Użycie: scripts/restart.sh [--proba]
set -uo pipefail
source "$(dirname "$0")/wspolne.sh"
PROBA=0
case "${1:-}" in
  --proba) PROBA=1 ;;
  -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
  "") ;;
  *) koniec "Nieznana opcja: $1" ;;
esac

[ -f "$AGENT_PLIST" ] || koniec "Agent nie jest zainstalowany ($AGENT_PLIST). Najpierw scripts/install.sh"
agent_wczytany || zrob launchctl bootstrap "$GUI" "$AGENT_PLIST"
zrob launchctl kickstart -k "$GUI/$LABEL"
[ $PROBA = 1 ] && exit 0
sleep 1
ok "Ekranik zrestartowany (PID $(agent_pid || echo '?')), log: $LOG_EKRANIKA"
tail -n 3 "$LOG_EKRANIKA" 2>/dev/null | sed 's/^/  /'
