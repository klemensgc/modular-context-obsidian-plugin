#!/bin/bash
# Przełącza tryb Ekranika bez dotyku: tablica agentów ↔ pulpit macOS na ekranie modułu (sygnał USR2, bez restartu).
# Użycie: scripts/tryb.sh [pulpit|tablica] [--proba]
#   bez argumentu    przełącza na drugi tryb
#   pulpit|tablica   ustawia ten tryb (gdy już jest — nic nie robi)
#   --proba          pokazuje, co by zrobił, bez wysyłania sygnału
# Proces: agent launchd (albo EKRANIK_PID=<pid>). Bieżący tryb: ostatnia linia „tryb:” w logu od startu tego procesu.
set -uo pipefail
source "$(dirname "$0")/wspolne.sh"
CEL=""
PROBA=0
for a in "$@"; do
  case "$a" in
    pulpit|tablica) CEL=$a ;;
    --proba) PROBA=1 ;;
    -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
    *) koniec "Nieznana opcja: $a (pomoc: scripts/tryb.sh --help)" ;;
  esac
done

PID="${EKRANIK_PID:-$(agent_pid)}"
[ -n "$PID" ] || koniec "Ekranik nie działa (agent $LABEL bez procesu). Uruchom go: scripts/restart.sh"
kill -0 "$PID" 2>/dev/null || koniec "Nie ma procesu $PID"
NAZWA=$(ps -p "$PID" -o comm= 2>/dev/null)
if [[ "$NAZWA" != *Ekranik ]]; then
  [ -n "${EKRANIK_PID:-}" ] || koniec "Proces $PID to „${NAZWA}”, nie Ekranik"
  uwaga "Proces $PID to „${NAZWA}”, nie Ekranik (EKRANIK_PID podany ręcznie — wysyłam mimo to)"
fi
LOG="${EKRANIK_LOG:-$LOG_EKRANIKA}"
[ -r "$LOG" ] || koniec "Nie ma logu $LOG"

# Z logu, od linii startu tego procesu: czy ta wersja zna USR2 i jaki jest tryb teraz.
# Starsza wersja (bez trybu pulpit) nie łapie USR2 — sygnał by ją ZAKOŃCZYŁ, więc wtedy odmawiamy.
read -r ZNA TERAZ < <(awk -v s="start (pid $PID)" '
  index($0, s) { start = 1; zna = 0; t = "tablica"; next }
  start && /^ekranik: tryb: tablica ↔ pulpit na żądanie/ { zna = 1 }
  start && /^ekranik: tryb: (pulpit|tablica) \(/ { split($0, a, " "); t = a[3] }
  END { print (start ? zna : "brak-startu"), (start ? t : "?") }' "$LOG")

[ "$ZNA" = "brak-startu" ] && koniec "W $LOG nie ma startu procesu $PID — nie wiem, czy ta wersja zna tryb pulpit (USR2 zakończyłby starszą)"
[ "$ZNA" = 1 ] || koniec "Ekranik $PID nie zna trybu pulpit (starsza wersja) — USR2 by go zakończył. Najpierw nowa wersja (scripts/install.sh)"

if [ -n "$CEL" ] && [ "$CEL" = "$TERAZ" ]; then ok "Ekranik już jest w trybie: $TERAZ"; exit 0; fi
NOWY=$([ "$TERAZ" = pulpit ] && echo tablica || echo pulpit)
info "teraz: $TERAZ → $NOWY (PID $PID)"
if [ $PROBA = 1 ]; then echo "  ${d}[próba]${n} kill -USR2 $PID"; exit 0; fi

LINIE=$(wc -l < "$LOG")
kill -USR2 "$PID" || koniec "Nie udało się wysłać sygnału do $PID"
# Odpowiedź Ekranika w logu (najwyżej ok. 2 s): nowy tryb albo powód odmowy (np. brak zgody Dostępność).
for _ in $(seq 1 20); do
  ODP=$(tail -n +"$((LINIE + 1))" "$LOG" 2>/dev/null | grep -m1 '^ekranik: tryb:')
  [ -n "$ODP" ] && break
  sleep 0.1
done
if [ -z "${ODP:-}" ]; then uwaga "Ekranik nie odpisał w logu w ciągu 2 s — sprawdź: scripts/logs.sh"; exit 1; fi
case "$ODP" in
  *"tryb: $NOWY ("*) ok "${ODP#ekranik: }" ;;
  *) uwaga "${ODP#ekranik: }"; exit 1 ;;
esac
