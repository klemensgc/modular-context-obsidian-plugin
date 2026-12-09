#!/bin/bash
# Usuwa Ekranik z tego Maca: agenta launchd com.modular-context.ekranik i ~/Applications/Ekranik.app.
# Tablicy agentów (com.modular-context.dock), jej danych ani sterownika UsbDisplay nie rusza.
# Użycie: scripts/uninstall.sh [--proba] [--tak]
#   --proba   niczego nie zmienia, tylko pokazuje polecenia
#   --tak     bez pytania (kalibracja dotyku wtedy zostaje)
set -uo pipefail
source "$(dirname "$0")/wspolne.sh"

PROBA=0; TAK=0
for a in "$@"; do
  case "$a" in
    --proba) PROBA=1 ;;
    --tak) TAK=1 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) koniec "Nieznana opcja: $a" ;;
  esac
done

echo "${b}Ekranik — usuwanie z tego Maca${n}"
[ $PROBA = 1 ] && uwaga "Tryb próby: niczego nie zmieniam, tylko pokazuję polecenia."
info "Usunę: agenta $LABEL, $AGENT_PLIST, $APP_DOCELOWA"
info "Zostaje: tablica agentów, jej dane w $DOCK_DIR, sterownik UsbDisplay."
pytaj "Usunąć Ekranik?" || { echo "  Przerwane, nic nie zmieniłem."; exit 0; }

if agent_wczytany; then
  zrob launchctl bootout "$GUI/$LABEL"
  [ $PROBA = 1 ] || czekaj_na_zatrzymanie || uwaga "agent zatrzymuje się dłużej niż zwykle"
fi
zrob rm -f "$AGENT_PLIST"
zrob rm -rf "$APP_DOCELOWA"
[ $PROBA = 1 ] || ok "Ekranik usunięty."

if [ $TAK = 0 ] && [ -f "$KALIBRACJA" ]; then
  TAK=0 pytaj "Usunąć też kalibrację dotyku ($KALIBRACJA)?" && zrob rm -f "$KALIBRACJA"
fi
info "Wpisy Ekranika w Ustawieniach systemowych (Monitorowanie wejścia, Dostępność, Mikrofon) zostają na liście."
info "Można je wyczyścić: tccutil reset ListenEvent $LABEL; tccutil reset Accessibility $LABEL; tccutil reset Microphone $LABEL"
