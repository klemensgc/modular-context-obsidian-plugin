#!/bin/bash
# Instaluje zbudowany Ekranik na tym Macu: kopiuje aplikację do ~/Applications/Ekranik.app i zakłada agenta
# launchd com.modular-context.ekranik, który uruchamia Ekranik przy logowaniu i czeka w tle na moduł.
# Tablicy agentów (usługa com.modular-context.dock) nie rusza.
#
# Użycie: scripts/install.sh [--proba] [--tak] [--app <ścieżka do Ekranik.app>]
#   --proba   niczego nie zmienia, tylko pokazuje polecenia
#   --tak     bez pytania (do codziennej pracy: scripts/build.sh && scripts/install.sh --tak)
#   --app     inna zbudowana aplikacja (domyślnie build/Ekranik.app)
set -uo pipefail
source "$(dirname "$0")/wspolne.sh"

PROBA=0; TAK=0; ZRODLO="$APP_ZBUDOWANA"
while [ $# -gt 0 ]; do
  case "$1" in
    --proba) PROBA=1 ;;
    --tak) TAK=1 ;;
    --app) ZRODLO="${2:?po --app podaj ścieżkę do Ekranik.app}"; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) koniec "Nieznana opcja: $1 (pomoc: scripts/install.sh --help)" ;;
  esac
  shift
done

echo "${b}Ekranik — instalacja na tym Macu${n}"
[ $PROBA = 1 ] && uwaga "Tryb próby: niczego nie zmieniam, tylko pokazuję polecenia."

krok "Sprawdzam"
[ -x "$ZRODLO/Contents/MacOS/Ekranik" ] || koniec "Nie ma zbudowanej aplikacji: $ZRODLO. Najpierw scripts/build.sh"
codesign --verify --strict "$ZRODLO" 2>/dev/null || koniec "Podpis $ZRODLO się nie zgadza. Zbuduj ponownie: scripts/build.sh"
ok "aplikacja: $ZRODLO ($(xcrun lipo -archs "$ZRODLO/Contents/MacOS/Ekranik" 2>/dev/null || echo '?'))"
[ -d "/Applications/UsbDisplay.app" ] && ok "sterownik ekranu UsbDisplay jest" \
  || uwaga "Nie ma /Applications/UsbDisplay.app — bez sterownika ekran modułu się nie pojawi (instalator jest w paczce testowej)."
if /usr/bin/curl -fsS -m 2 -o /dev/null "http://127.0.0.1:47823/"; then ok "tablica agentów odpowiada na porcie 47823"
else uwaga "Tablica agentów nie odpowiada na porcie 47823 — Ekranik będzie czekał i ponawiał co 3 s (README: skąd jest tablica)."; fi

TERAZ=$(agent_program)
if [ -n "$TERAZ" ] && [ "$TERAZ" != "$APP_DOCELOWA/Contents/MacOS/Ekranik" ]; then
  uwaga "Agent uruchamia teraz: $TERAZ"
  info "Po instalacji będzie uruchamiał: $APP_DOCELOWA/Contents/MacOS/Ekranik"
fi
# Zgody macOS są związane z podpisem. Inny podpis niż obecnego Ekranika = zgody nie przejdą na nową wersję,
# choć przełącznik w Ustawieniach dalej wygląda na włączony.
STARA="${TERAZ%/Contents/MacOS/Ekranik}"
{ [ -n "$STARA" ] && [ -d "$STARA" ]; } || STARA="$APP_DOCELOWA"
INNY_PODPIS=0
if [ -d "$STARA" ] && [ "$(wymog_podpisu "$STARA")" != "$(wymog_podpisu "$ZRODLO")" ]; then
  INNY_PODPIS=1
  uwaga "Nowy Ekranik ma inny podpis niż obecny ($STARA) — macOS nie przeniesie na niego zgód."
  info "Po instalacji dotyk może nie działać, choć zgoda wygląda na włączoną. Wtedy wyczyść stare zgody:"
  info "  tccutil reset ListenEvent $LABEL; tccutil reset Accessibility $LABEL   i włącz je od nowa."
  info "Żeby tego uniknąć, buduj ze stałym podpisem: EKRANIK_SIGN_ID=\"Ekranik Local Signing\" scripts/build.sh"
fi
# Ekranik puszczony ręcznie z terminala trzyma blokadę /tmp/ekranik.lock — nowy proces od razu by się zakończył.
# Szukamy po nazwie procesu (-x), nie po całym poleceniu: inaczej trafilibyśmy np. w debugger albo codesign.
RECZNY=$(pgrep -x Ekranik | grep -vx "$(agent_pid || true)" || true)
[ -n "$RECZNY" ] && uwaga "Działa Ekranik uruchomiony poza agentem (PID: $(echo $RECZNY)). Zamknij go (kill <PID>), inaczej nowy się nie uruchomi."

krok "Co zmienię"
info "1. skopiuję nową wersję obok obecnej ($APP_DOCELOWA.nowy)"
info "2. zatrzymam agenta $LABEL (jeśli działa) i podmienię $APP_DOCELOWA"
info "3. zapiszę $AGENT_PLIST"
[ -f "$KALIBRACJA" ] || info "4. skopiuję domyślną kalibrację dotyku do $KALIBRACJA (jej brak = dotyk z przesunięciem)"
info "   i uruchomię agenta od nowa. Log: $LOG_EKRANIKA"
pytaj "Instalować?" || { echo "  Przerwane, nic nie zmieniłem."; exit 0; }

krok "Instalacja"
# Najpierw kopia obok: gdy kopiowanie się nie uda (brak miejsca, zła ścieżka w --app), obecny Ekranik działa dalej.
NOWA="$APP_DOCELOWA.nowy"
zrob mkdir -p "$HOME/Applications" "$DOCK_DIR" "$HOME/Library/LaunchAgents"
zrob rm -rf "$NOWA"
zrob /usr/bin/ditto "$ZRODLO" "$NOWA" || koniec "Kopiowanie do $NOWA się nie udało (miejsce na dysku?). Niczego nie podmieniłem."
zrob /usr/bin/xattr -dr com.apple.quarantine "$NOWA"
if [ $PROBA = 0 ] && ! codesign --verify --strict "$NOWA" 2>/dev/null; then
  rm -rf "$NOWA"; koniec "Skopiowana aplikacja ma uszkodzony podpis. Niczego nie podmieniłem."
fi
if agent_wczytany; then
  zrob launchctl bootout "$GUI/$LABEL"
  [ $PROBA = 1 ] || czekaj_na_zatrzymanie || uwaga "agent zatrzymuje się dłużej niż zwykle — próbuję dalej"
fi
zrob rm -rf "$APP_DOCELOWA"
zrob mv "$NOWA" "$APP_DOCELOWA" || koniec "Nie udało się przenieść $NOWA na miejsce $APP_DOCELOWA. Agent jest zatrzymany — uruchom scripts/install.sh ponownie."
if [ $INNY_PODPIS = 1 ] && [ $TAK = 0 ]; then
  if pytaj "Wyczyścić stare zgody Ekranika (Monitorowanie wejścia, Dostępność), żeby macOS zapytał o nie od nowa?"; then
    for s in ListenEvent Accessibility; do
      zrob tccutil reset "$s" "$LABEL" || uwaga "tccutil reset $s się nie udał — usuń Ekranik z tej listy w Ustawieniach (minus) i dodaj ponownie (plus)."
    done
  fi
fi
if [ ! -f "$KALIBRACJA" ]; then
  zrob cp "$EKRANIK_ROOT/config/ekranik-kalibracja.json" "$KALIBRACJA"
fi

# Ten sam agent co w paczce testowej: KeepAlive tylko po nieudanym wyjściu, bo Ekranik po włączeniu zgody
# „Monitorowanie wejścia” kończy się kodem 75 i launchd ma go uruchomić od nowa (po 10 s, ThrottleInterval).
PLIST_TRESC="<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$APP_DOCELOWA/Contents/MacOS/Ekranik</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$LOG_EKRANIKA</string>
  <key>StandardErrorPath</key><string>$LOG_EKRANIKA</string>
</dict>
</plist>"
if [ $PROBA = 1 ]; then
  echo "  ${d}[próba]${n} zapis $AGENT_PLIST:"
  printf '%s\n' "$PLIST_TRESC" | sed 's/^/      /'
else
  printf '%s\n' "$PLIST_TRESC" > "$AGENT_PLIST"
  /usr/bin/plutil -lint -s "$AGENT_PLIST" || koniec "zapisany plik agenta jest uszkodzony: $AGENT_PLIST"
fi
if [ $PROBA = 1 ]; then
  echo "  ${d}[próba]${n} launchctl bootstrap $GUI $AGENT_PLIST"
elif uruchom_agenta; then
  ok "Ekranik działa w tle (PID $(agent_pid || echo '?')) i czeka na moduł."
else
  koniec "launchctl bootstrap się nie udał. Sprawdź: launchctl print $GUI/$LABEL (albo wyloguj się i zaloguj — agent wystartuje sam)."
fi

krok "Zgody macOS dla Ekranika"
info "Ekranik spod launchd ma własne zgody (nie dziedziczy ich po Terminalu):"
info "  Monitorowanie wejścia — dotyk modułu. Po włączeniu Ekranik sam uruchomi się ponownie (ok. 10 s)."
info "  Dostępność — przenoszenie okien, które macOS postawi na module, na główny ekran."
info "  Mikrofon — macOS zapyta przy pierwszym dyktowaniu na module."
if [ $TAK = 0 ]; then
  pytaj "Otworzyć ustawienia „Monitorowanie wejścia”?" && zrob open "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
  pytaj "Otworzyć ustawienia „Dostępność”?" && zrob open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
fi
if [ $PROBA = 0 ]; then
  sleep 1
  krok "Ostatnie linie logu ($LOG_EKRANIKA)"
  tail -n 5 "$LOG_EKRANIKA" 2>/dev/null | sed 's/^/  /'
fi
echo
info "Na żywo: scripts/logs.sh · restart: scripts/restart.sh · dotyk obok: scripts/calibrate.sh"
