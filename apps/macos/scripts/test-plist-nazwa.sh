#!/bin/bash
# Testy kroku 4b scripts/test-plist.sh (nazwa wyświetlana modularOS, K0-87) na atrapach, bez pytania systemu:
# (1) droga budowy (make-app.sh, a przez niego zbuduj.sh, aktualizator i próba notaryzacji) nie pyta systemu o nazwę:
#     każde wywołanie test-plist.sh w make-app.sh niesie MO_TEST_NAZWA_SYSTEMOWA=0, a test-plist.sh wołany tak jak
#     w make-app.sh nie uruchamia miernika (atrapa w MO_NAZWA_MIERNIK zapisuje każde wywołanie).
# (2) sprawdzenia statyczne na drodze budowy łapią zepsuty pakiet: kopia drzewa bez en.lproj/InfoPlist.strings,
#     z inną nazwą w InfoPlist.strings, bez LSHasLocalizedDisplayName albo z nazwą pliku pakietu ≠ CFBundleDisplayName.
# (3) pomiar systemowy (MO_TEST_NAZWA_SYSTEMOWA=1) na atrapie miernika: modularOS przechodzi; nazwa pliku bez
#     rozszerzenia to błąd; nazwa z „.app” albo włączone pokazywanie rozszerzeń to informacja, nie błąd; pusty wynik
#     i miernik, który nie widzi braku InfoPlist.strings, to błąd.
# (4) --app z pomiarem: miernik dostaje pakiet złożony w katalogu tymczasowym pod identyfikatorem testowym, nigdy
#     sam gotowy pakiet.
# Uruchamia go scripts/testy.sh.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"
S="$EKRANIK_ROOT/scripts"
T=$(mktemp -d "${TMPDIR:-/tmp}/mo-test-plist-nazwa.XXXXXX")
sprzataj() { case "$T" in */mo-test-plist-nazwa.??????) find "$T" -depth -delete 2>/dev/null || true ;; esac; }
trap sprzataj EXIT
N=0; ZLE=0
przypadek() {  # <opis> <oczekiwany kod> <napis w wyjściu|-> <polecenie…>
  local rc=0; N=$((N + 1))
  "${@:4}" >"$T/out" 2>&1 || rc=$?
  if [ "$rc" = "$2" ] && { [ "$3" = - ] || grep -qF -- "$3" "$T/out"; }; then ok "$1"
  else ZLE=$((ZLE + 1)); blad "$1 (kod $rc, oczekiwany $2 z napisem „$3”)"; sed 's/^/      /' "$T/out" | tail -8 >&2; fi
}
fakt() {  # <opis> <polecenie…> — warunek ma być spełniony
  N=$((N + 1)); if "${@:2}"; then ok "$1"; else ZLE=$((ZLE + 1)); blad "$1"; fi
}

# Atrapa miernika: zapisuje pakiet, język i identyfikator z jego Info.plist; wynik według ATRAPA_TRYB.
MIERNIK="$T/miernik"; LOG="$T/miernik.log"
cat > "$MIERNIK" <<'ATRAPA'
#!/bin/bash
P=${1%/}
printf '%s|%s|%s\n' "$P" "$2" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$P/Contents/Info.plist" 2>/dev/null)" >> "$ATRAPA_LOG"
n=$(basename "$P" .app)
lok=0; [ -f "$P/Contents/Resources/en.lproj/InfoPlist.strings" ] && lok=1
case "$ATRAPA_TRYB" in
  ok) if [ $lok = 1 ]; then echo modularOS; else echo "$n"; fi ;;
  nazwa-pliku) echo "$n" ;;
  rozszerzenie) echo "$n.app" ;;
  pusta) ;;
  martwy) echo modularOS ;;
esac
ATRAPA
chmod 755 "$MIERNIK"
wywolania() { if [ -f "$LOG" ]; then grep -c . "$LOG" || true; else echo 0; fi; }
z_miernikiem() {  # <tryb> <MO_POKAZ_ROZSZERZENIA> <polecenie…>
  local tryb=$1 rozsz=$2; shift 2
  : > "$LOG"
  env ATRAPA_LOG="$LOG" ATRAPA_TRYB="$tryb" MO_NAZWA_MIERNIK="$MIERNIK" MO_POKAZ_ROZSZERZENIA="$rozsz" "$@"
}

krok "1. Droga budowy: make-app.sh nie pyta systemu o nazwę wyświetlaną"
WYW=$(grep -n 'scripts/test-plist.sh"' "$S/make-app.sh" | grep -v '^[0-9]*:[[:space:]]*#' || true)
fakt "make-app.sh woła test-plist.sh dwa razy (szablon i --app)" [ "$(grep -c . <<<"$WYW")" = 2 ]
fakt "każde wywołanie test-plist.sh w make-app.sh ma MO_TEST_NAZWA_SYSTEMOWA=0" \
  [ "$(grep -c 'MO_TEST_NAZWA_SYSTEMOWA=0 "\$EKRANIK_ROOT/scripts/test-plist.sh"' <<<"$WYW")" = 2 ]
fakt "make-app.sh nie włącza pomiaru i nie pyta systemu sam (MO_TEST_NAZWA_SYSTEMOWA=1, osascript, displayNameAtPath)" \
  bash -c '! grep -nE "MO_TEST_NAZWA_SYSTEMOWA=1|osascript|displayNameAtPath" "$1"' _ "$S/make-app.sh"
# Wywołanie z make-app.sh dosłownie: przedrostek środowiska sprzed ścieżki skryptu, nawet gdy w otoczeniu ktoś ma =1.
PRZED=$(sed -n 's#^TP=\$(\(.*\)"\$EKRANIK_ROOT/scripts/test-plist.sh" 2>&1).*#\1#p' "$S/make-app.sh" | head -1)
fakt "make-app.sh: przedrostek wywołania szablonu odczytany („${PRZED% }”)" [ -n "$PRZED" ]
# shellcheck disable=SC2086
przypadek "test-plist.sh wołany jak w make-app.sh: kod 0, informacja o braku pomiaru" 0 "bez pomiaru (droga budowy)" \
  z_miernikiem ok 0 env MO_TEST_NAZWA_SYSTEMOWA=1 env $PRZED bash "$S/test-plist.sh"
fakt "test-plist.sh wołany jak w make-app.sh: miernik nie uruchomiony (0 wywołań)" [ "$(wywolania)" = 0 ]
przypadek "test-plist.sh bez zmiennej (proba-notaryzacji.sh, ręcznie): bez pomiaru" 0 "bez pomiaru (droga budowy)" \
  z_miernikiem ok 0 env -u MO_TEST_NAZWA_SYSTEMOWA bash "$S/test-plist.sh"
fakt "test-plist.sh bez zmiennej: miernik nie uruchomiony (0 wywołań)" [ "$(wywolania)" = 0 ]
fakt "scripts/testy.sh włącza pomiar (MO_TEST_NAZWA_SYSTEMOWA=1)" \
  grep -qF 'MO_TEST_NAZWA_SYSTEMOWA=1 bash "$EKRANIK_ROOT/scripts/test-plist.sh"' "$S/testy.sh"

krok "2. Sprawdzenia statyczne na drodze budowy łapią zepsuty pakiet (kopia drzewa)"
# Minimalne drzewo, którego potrzebuje test-plist.sh: skrypty, szablon, oba lproj, ikona, entitlements, wersja.
drzewo() {  # <katalog> → kopia apps/macos w <katalog>/apps/macos
  local D="$1/apps/macos"
  mkdir -p "$D/Resources"
  /usr/bin/ditto "$EKRANIK_ROOT/scripts" "$D/scripts"
  /usr/bin/ditto "$EKRANIK_ROOT/entitlements" "$D/entitlements"
  /usr/bin/ditto "$EKRANIK_ROOT/Resources/pl.lproj" "$D/Resources/pl.lproj"
  /usr/bin/ditto "$EKRANIK_ROOT/Resources/en.lproj" "$D/Resources/en.lproj"
  cp "$EKRANIK_ROOT/Resources/Info.plist" "$EKRANIK_ROOT/Resources/AppIcon-1024.png" "$D/Resources/"
  [ ! -f "$EKRANIK_ROOT/Resources/AppIcon.icns" ] || cp "$EKRANIK_ROOT/Resources/AppIcon.icns" "$D/Resources/"
  cp "$EKRANIK_ROOT/VERSION" "$EKRANIK_ROOT/BUILDNUMBER" "$D/"
  printf '%s\n' "$D"
}
jak_make_app() { z_miernikiem ok 0 env MO_TEST_NAZWA_SYSTEMOWA=0 bash "$1/scripts/test-plist.sh"; }
D=$(drzewo "$T/cale")
przypadek "kopia drzewa bez zmian: kod 0" 0 "0 errors" jak_make_app "$D"
D=$(drzewo "$T/bez-en")
mv "$D/Resources/en.lproj/InfoPlist.strings" "$T/odlozony-InfoPlist.strings"
przypadek "brak en.lproj/InfoPlist.strings: kod 1" 1 "brak en.lproj/InfoPlist.strings" jak_make_app "$D"
D=$(drzewo "$T/zla-nazwa")
printf '"CFBundleDisplayName" = "moduleONE";\n"CFBundleName" = "modularOS";\n' > "$D/Resources/pl.lproj/InfoPlist.strings"
przypadek "pl.lproj/InfoPlist.strings z inną nazwą: kod 1" 1 "pl.lproj/InfoPlist.strings: CFBundleDisplayName = moduleONE" jak_make_app "$D"
D=$(drzewo "$T/bez-lshas")
/usr/libexec/PlistBuddy -c 'Delete :LSHasLocalizedDisplayName' "$D/Resources/Info.plist" >/dev/null
przypadek "Info.plist bez LSHasLocalizedDisplayName: kod 1" 1 "LSHasLocalizedDisplayName" jak_make_app "$D"
D=$(drzewo "$T/inny-plik")
sed -i '' 's#^APP="\$OUT/moduleONE\.app"#APP="$OUT/modularOS.app"#' "$D/scripts/make-app.sh"
fakt "kopia make-app.sh buduje modularOS.app (przygotowanie przypadku)" grep -q '^APP="\$OUT/modularOS\.app"' "$D/scripts/make-app.sh"
przypadek "nazwa pliku pakietu ≠ niezlokalizowany CFBundleDisplayName: kod 1" 1 "CFBundleDisplayName = nazwa pliku z make-app.sh" jak_make_app "$D"

krok "3. Pomiar systemowy (scripts/testy.sh) na atrapie miernika"
mierz() { z_miernikiem "$1" "$2" env MO_TEST_NAZWA_SYSTEMOWA=1 bash "$S/test-plist.sh"; }
przypadek "modularOS w każdym języku i nazwa pliku w kontroli: kod 0" 0 "nazwa w systemie modularOS (pl, en, de, fr)" mierz ok 0
fakt "miernik wołany 5 razy (pl, en, de, fr i kontrola)" [ "$(wywolania)" = 5 ]
fakt "miernik dostaje pakiety pod identyfikatorem testowym" \
  bash -c '[ "$(cut -d"|" -f3 "$1" | grep -cE "^com\.receptionos\.moduleone\.test-nazwa(-kontrola)?-[0-9]+$")" = 5 ]' _ "$LOG"
przypadek "nazwa pliku zamiast modularOS przy wyłączonym pokazywaniu rozszerzeń: kod 1" 1 "nazwa w systemie (pl): „moduleONE” ≠ modularOS" mierz nazwa-pliku 0
przypadek "to samo przy włączonym pokazywaniu rozszerzeń: informacja, kod 0" 0 "Show all filename extensions" mierz nazwa-pliku 1
przypadek "nazwa z rozszerzeniem „moduleONE.app”: informacja, kod 0" 0 "„moduleONE.app”: system pokazuje tu nazwy plików z rozszerzeniem" mierz rozszerzenie 0
przypadek "pusty wynik miernika: kod 1 także przy włączonym pokazywaniu rozszerzeń" 1 "„(pusta)” ≠ modularOS" mierz pusta 1
przypadek "miernik, który nie widzi braku InfoPlist.strings: kod 1" 1 "miernik nie działa" mierz martwy 0

krok "4. --app z pomiarem: miernik dostaje kopię w katalogu tymczasowym, nie gotowy pakiet"
A="$T/gotowy/moduleONE.app"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp "$EKRANIK_ROOT/Resources/Info.plist" "$A/Contents/Info.plist"
ustaw_pola_plist "$A/Contents/Info.plist" "$(wersja_repo)" "$(numer_budowy_repo)"
/usr/bin/ditto "$EKRANIK_ROOT/Resources/pl.lproj" "$A/Contents/Resources/pl.lproj"
/usr/bin/ditto "$EKRANIK_ROOT/Resources/en.lproj" "$A/Contents/Resources/en.lproj"
# Atrapa pakietu nie ma podpisu, więc test-plist.sh kończy się kodem 1 (entitlements); tu liczy się tylko pomiar.
przypadek "atrapa gotowego pakietu: pomiar kopii przechodzi (kod 1 wyłącznie z braku podpisu)" 1 "bundel (kopia): nazwa w systemie modularOS" \
  z_miernikiem ok 0 env MO_TEST_NAZWA_SYSTEMOWA=1 bash "$S/test-plist.sh" --app "$A"
fakt "miernik wołany 5 razy, nigdy na gotowym pakiecie" \
  bash -c '[ "$(grep -c . "$1")" = 5 ] && ! cut -d"|" -f1 "$1" | grep -qxF "$2"' _ "$LOG" "$A"
fakt "gotowy pakiet nietknięty (identyfikator bez przyrostka testowego)" \
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$A/Contents/Info.plist")" = "$MO_BUNDLE_ID" ]

krok "Wynik"
if [ $ZLE -eq 0 ]; then ok "test-plist-nazwa: $N cases, 0 errors"; exit 0; fi
blad "test-plist-nazwa: $N cases, errors: $ZLE"
exit 1
