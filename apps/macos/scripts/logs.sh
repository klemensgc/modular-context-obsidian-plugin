#!/bin/bash
# Log Ekranika na żywo (/tmp/ekranik.log). Ctrl+C kończy podgląd, Ekranik działa dalej.
# Użycie: scripts/logs.sh [--zrzut]
#   --zrzut   najpierw każe Ekranikowi zapisać do logu pełny stan przewijania (sygnał USR1, bez restartu)
set -uo pipefail
source "$(dirname "$0")/wspolne.sh"

case "${1:-}" in
  --zrzut)
    PID=$(agent_pid)
    # Po nazwie procesu (-x), nie po całym poleceniu: USR1 wysłany np. do debuggera z tą ścieżką by go zakończył.
    [ -n "$PID" ] || PID=$(pgrep -x Ekranik | head -1)
    [ -n "$PID" ] || koniec "Ekranik nie działa — nie ma komu zrobić zrzutu."
    kill -USR1 "$PID" && ok "zrzut zamówiony (PID $PID) — pojawi się poniżej"
    ;;
  -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
  "") ;;
  *) koniec "Nieznana opcja: $1" ;;
esac
[ -f "$LOG_EKRANIKA" ] || uwaga "Nie ma jeszcze $LOG_EKRANIKA — czekam, aż Ekranik coś zapisze."
exec tail -n 40 -F "$LOG_EKRANIKA"
