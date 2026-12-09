#!/bin/bash
# Kalibracja dotyku modułu: na module pokażą się po kolei 4 krzyżyki w rogach — stuknij środek każdego palcem.
# Wynik: ~/.modular-context/dock/ekranik-kalibracja.json. Agent Ekranika jest na ten czas zatrzymany,
# a po kalibracji (albo po Ctrl+C) uruchamiany z powrotem.
# Użycie: scripts/calibrate.sh [--app <ścieżka do Ekranik.app>]   (domyślnie ~/Applications/Ekranik.app)
set -uo pipefail
source "$(dirname "$0")/wspolne.sh"

APP="$APP_DOCELOWA"
case "${1:-}" in
  --app) APP="${2:?po --app podaj ścieżkę do Ekranik.app}" ;;
  -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
  "") ;;
  *) koniec "Nieznana opcja: $1" ;;
esac
[ -x "$APP/Contents/MacOS/Ekranik" ] || koniec "Nie ma $APP — najpierw scripts/build.sh i scripts/install.sh"

echo "${b}Kalibracja dotyku${n} — moduł musi być podłączony i pokazywać obraz."
LOG=$(mktemp -t ekranik-kalibracja)
WZOR="MacOS/Ekranik --kalibracja"
przywroc() {
  # Kopia kalibracyjna musi naprawdę zniknąć (i zwolnić /tmp/ekranik.lock), zanim wróci agent — inaczej agent
  # trafi na blokadę, zakończy się kodem 0 i launchd go nie uruchomi ponownie (moduł zostaje czarny).
  local i
  pkill -f "$WZOR" 2>/dev/null
  for i in $(seq 1 25); do pgrep -f "$WZOR" >/dev/null || break; sleep 0.2; done
  if pgrep -f "$WZOR" >/dev/null; then pkill -9 -f "$WZOR" 2>/dev/null; sleep 0.5; fi
  if [ -f "$AGENT_PLIST" ] && ! agent_wczytany; then
    uruchom_agenta && ok "Ekranik znowu działa w tle."
  fi
}
trap przywroc EXIT
trap 'exit 130' INT TERM

if agent_wczytany; then
  launchctl bootout "$GUI/$LABEL" 2>/dev/null
  czekaj_na_zatrzymanie || uwaga "agent zatrzymuje się dłużej niż zwykle"
fi
# Przez open (jak zwykła aplikacja), nie wprost z Terminala: wtedy Ekranik korzysta z własnej zgody
# „Monitorowanie wejścia”, a nie ze zgody Terminala.
open -n -g -a "$APP" --stdout "$LOG" --stderr "$LOG" --args --kalibracja || koniec "Nie udało się uruchomić $APP"

# Najpierw ekran modułu (do 15 s), potem 4 stuknięcia (do 2 min).
for i in $(seq 1 30); do
  grep -q 'ekran modułu:' "$LOG" && break
  grep -q 'inny Ekranik już działa' "$LOG" && koniec "Działa inny Ekranik (uruchomiony ręcznie?). Zamknij go i spróbuj ponownie."
  sleep 0.5
done
if ! grep -q 'ekran modułu:' "$LOG"; then
  koniec "Nie widzę ekranu modułu. Podłącz moduł, sprawdź, czy działa UsbDisplay (ikona w pasku menu), i spróbuj ponownie. Log: $LOG"
fi
if grep -q 'brak zgody Monitorowanie wejścia' "$LOG"; then
  koniec "Ekranik nie ma zgody „Monitorowanie wejścia” — włącz ją (Ustawienia systemowe → Prywatność i ochrona) i spróbuj ponownie."
fi
echo "  Na module jest krzyżyk — stuknij jego środek, potem kolejne (razem 4)."
for i in $(seq 1 240); do
  grep -q 'kalibracja zapisana' "$LOG" && break
  grep -q 'kalibracja: punkt' "$LOG" && printf '\r  stuknięte: %s z 4 ' "$(grep -c 'kalibracja: punkt' "$LOG")"
  pgrep -f "$WZOR" >/dev/null || break
  sleep 0.5
done
echo
if grep -q 'kalibracja zapisana' "$LOG"; then
  ok "Kalibracja zapisana: $KALIBRACJA"
  grep 'kalibracja zapisana' "$LOG" | sed 's/^/  /'
  sleep 1      # napis „Gotowe” na module
else
  blad "Kalibracja nie skończyła się (log: $LOG). Poprzednia kalibracja zostaje."
  exit 1
fi
