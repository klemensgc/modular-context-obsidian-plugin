#!/bin/bash
# Notaryzacja dwurundowa moduleONE (D4 v2 §11.2, D4-12, K0-11). Uruchamia WYŁĄCZNIE właściciel: skrypt wysyła
# pliki do Apple (D4 §11, §15). Agent nie uruchamia go nawet po to, żeby zobaczyć odmowę — sprawdza tylko `bash -n`.
#
# Użycie:   scripts/notarize.sh <katalog wydania>        (np. dist/moduleONE/1.0.0-beta.1-1 albo dist/proba)
# Zmienne:  MODULEONE_SIGN_ID="Developer ID Application: <nazwa> (<TEAMID>)", MODULEONE_TEAM_ID=<TEAMID>,
#           MODULEONE_NOTARY_PROFILE (domyślnie moduleone-notary; xcrun notarytool store-credentials, D4 §11.1 krok 4)
#           MO_DMG_NAZWA, MO_DMG_WOLUMIN: nazwa pliku DMG (domyślnie moduleONE-<wersja>.dmg) i woluminu (moduleONE);
#           scripts/zbuduj-dmg.sh podaje modularOS-<wersja>.dmg i modularOS
# Przyjmuje wyłącznie build devid (sprawdz_devid w lib-app.sh): ad hoc i lokalny są odrzucane, podobnie
# entitlements deweloperskie (disable-library-validation) i kod bez hardened runtime albo znacznika czasu.
#   Runda 1: zip aplikacji → notarytool submit --wait → notarytool log → stapler staple + validate na .app,
#            potem syspolicy_check notary-submission i distribution na zszytej aplikacji: bez zgłoszeń (twardo).
#   Runda 2: DMG ze ZSZYTEJ aplikacji (zrob_dmg z MODULEONE_SIGN_ID) → submit --wait → log → staple + validate.
#   Na końcu Gatekeeper (spctl) na aplikacji i DMG oraz <dmg>.sha256.
# Wyniki: notary-{app,dmg}.json (odpowiedź submit) i notary-{app,dmg}-log.json (log Apple, zawsze — także przy
# Accepted, bo niesie ostrzeżenia). Ponowne uruchomienie po zerwanym łączu nie wysyła drugi raz rundy przyjętej;
# runda „In Progress” jest odświeżana przez notarytool info. Wynik Invalid: poprawka, podbicie BUILDNUMBER,
# nowa budowa w nowym katalogu (D4 §11.2, §13) — nic nie jest opublikowane, więc rollback nie jest potrzebny.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"

pomoc() { sed -n '2,21p' "$0" | sed -e 's/^# //' -e 's/^#$//'; }
case "${1-}" in -h|--help) pomoc; exit 0 ;; esac
[ $# -eq 1 ] && [ -n "$1" ] || { blad "użycie: scripts/notarize.sh <katalog wydania> (pomoc: --help)"; exit 2; }

D=${1%/}; APP="$D/moduleONE.app"
PROFIL="${MODULEONE_NOTARY_PROFILE:-moduleone-notary}"
TEAM=${MODULEONE_TEAM_ID:-}; ID=${MODULEONE_SIGN_ID:-}
PB=/usr/libexec/PlistBuddy

krok "1. Czy to build devid (K0-11)"
[ -d "$APP/Contents" ] || koniec "brak $APP"
[[ $TEAM =~ ^[A-Z0-9]{10}$ ]] || koniec "ustaw MODULEONE_TEAM_ID (10 znaków A-Z, 0-9)"
case "$ID" in
  "Developer ID Application: "*"($TEAM)") ;;
  *) koniec "MODULEONE_SIGN_ID musi mieć postać „Developer ID Application: <nazwa> ($TEAM)”" ;;
esac
for t in codesign ditto hdiutil spctl plutil shasum syspolicy_check; do command -v "$t" >/dev/null 2>&1 || koniec "brak narzędzia: $t"; done
for t in notarytool stapler; do xcrun --find "$t" >/dev/null 2>&1 || koniec "brak xcrun $t (narzędzia CLT)"; done
[ "$("$PB" -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null)" = "$MO_BUNDLE_ID" ] \
  || koniec "$APP nie ma identyfikatora $MO_BUNDLE_ID"
VER=$("$PB" -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")     # wersja z aplikacji, nie z VERSION
poprawna_wersja "$VER" || koniec "CFBundleShortVersionString „${VER}” ≠ X.Y.Z albo X.Y.Z-beta.N"
codesign --verify --deep --strict "$APP" 2>/dev/null || koniec "codesign --verify --deep --strict odrzuca $APP"
sprawdz_devid "$APP" "$TEAM" || koniec "to nie jest build devid (ad hoc i lokalny odrzucone; make-app.sh --podpis devid)"
DMG="$D/${MO_DMG_NAZWA:-moduleONE-$VER.dmg}"; WOLUMIN=${MO_DMG_WOLUMIN:-moduleONE}
[[ $(basename "$DMG") =~ ^[A-Za-z0-9][A-Za-z0-9.+-]*\.dmg$ ]] || koniec "MO_DMG_NAZWA „$(basename "$DMG")” is not a plain .dmg file name"
ok "$APP: Developer ID ($TEAM), hardened runtime, znaczniki czasu; wersja $VER; profil notarytool: $PROFIL"

# Pole JSON odpowiedzi notarytool (H-D4-18: plutil czyta JSON; zapas: node z bundla, bez python3).
pole_json() {  # <plik> <pole>
  plutil -extract "$2" raw -o - "$1" 2>/dev/null && return 0
  "$APP/Contents/Helpers/node" -e '
    const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); const v = j[process.argv[2]];
    if (v === undefined || v === null) process.exit(1); console.log(String(v));' "$1" "$2" 2>/dev/null
}

# Jedna runda: wysyłka (o ile nie była już przyjęta), log Apple, zszycie i walidacja biletu.
runda() {  # <app|dmg> <plik do wysłania> <cel zszycia>
  local n=$1 plik=$2 cel=$3 j="$D/notary-$1.json" l="$D/notary-$1-log.json" id="" st=""
  if [ -f "$j" ]; then
    id=$(pole_json "$j" id) || id=""; st=$(pole_json "$j" status) || st=""
    if [ "$st" = "In Progress" ] && [ -n "$id" ]; then
      info "runda $n: poprzednio „In Progress” (id $id) — odświeżam przez notarytool info"
      xcrun notarytool info "$id" --keychain-profile "$PROFIL" --output-format json > "$j.part" 2>/dev/null \
        && pole_json "$j.part" status >/dev/null && mv -f "$j.part" "$j" || rm -f "$j.part"
      st=$(pole_json "$j" status) || st=""
    fi
    case "$st" in
      Accepted) info "runda $n: już przyjęta (id $id) — bez ponownej wysyłki" ;;
      "In Progress") koniec "runda $n: Apple nadal sprawdza (id $id). Poczekaj: xcrun notarytool wait $id --keychain-profile $PROFIL — potem uruchom ponownie" ;;
      *) koniec "runda $n: poprzedni wynik „${st:-nieczytelny}” ($j). Poprawka, podbicie BUILDNUMBER, nowa budowa w nowym katalogu" ;;
    esac
  else
    info "runda $n: wysyłam $(basename "$plik") ($(du -h "$plik" | cut -f1)) do Apple — przy zerwanym łączu: xcrun notarytool history"
    xcrun notarytool submit "$plik" --keychain-profile "$PROFIL" --wait --timeout 2h --output-format json > "$j.part" || true
    id=$(pole_json "$j.part" id) || { cat "$j.part" >&2 2>/dev/null || true; rm -f "$j.part"; koniec "runda $n: wysyłka bez identyfikatora zgłoszenia (komunikat wyżej)"; }
    mv -f "$j.part" "$j"
    st=$(pole_json "$j" status) || st=""
  fi
  if [ ! -f "$l" ] || [ "$st" != Accepted ]; then
    xcrun notarytool log "$id" --keychain-profile "$PROFIL" "$l" >/dev/null 2>&1 || uwaga "runda $n: nie pobrałem logu Apple (xcrun notarytool log $id …)"
  fi
  case "$st" in
    Accepted) ok "runda $n: Accepted (id $id; log: $l)" ;;
    "In Progress") koniec "runda $n: przekroczony czas oczekiwania (id $id). Poczekaj: xcrun notarytool wait $id --keychain-profile $PROFIL — potem uruchom ponownie" ;;
    *) koniec "runda $n: ${st:-brak statusu} (szczegóły: $l). Poprawka, podbicie BUILDNUMBER, nowa budowa" ;;
  esac
  z_limitem 600 "stapler staple ($n) nie skończył się w 10 min — sprawdź łącze i uruchom ponownie" xcrun stapler staple "$cel" \
    || koniec "runda $n: stapler staple się nie udał"
  z_limitem 300 "stapler validate ($n) nie skończył się w 5 min" xcrun stapler validate "$cel" \
    || koniec "runda $n: stapler validate odrzuca $(basename "$cel")"
  ok "runda $n: bilet zszyty z $(basename "$cel")"
}

krok "2. Runda 1: aplikacja (zip → Apple → zszycie)"
if [ ! -f "$D/notary-app.json" ]; then
  rm -f "$D/moduleONE-app.zip"
  ditto -c -k --keepParent "$APP" "$D/moduleONE-app.zip" || koniec "nie spakowałem $APP"
fi
runda app "$D/moduleONE-app.zip" "$APP"
# Kontrola wstępna sprzed notaryzacji przepuszcza ogólne odrzucenie Gatekeepera; tu, na zszytej aplikacji, każde
# zgłoszenie zatrzymuje wydanie, zanim powstanie obraz.
if ! sprawdz_po_zszyciu "$APP" "$D"; then
  [ ! -f "$DMG" ] || mv -f "$DMG" "$DMG.rejected"     # obraz z wcześniejszego przebiegu nie zostaje do publikacji
  rm -f "$DMG.sha256"
  koniec "zszyta aplikacja nie przechodzi syspolicy_check (wyżej): obraz nie powstaje"
fi

krok "3. Runda 2: DMG ze zszytej aplikacji, podpisany $ID"
if [ ! -f "$D/notary-dmg.json" ]; then
  zrob_dmg "$APP" "$DMG" "$ID" "$WOLUMIN" || koniec "DMG się nie udał"
  ok "$(basename "$DMG") podpisany ($MO_DMG_ID)"
else
  [ -f "$DMG" ] || koniec "jest $D/notary-dmg.json, ale brak $DMG — usuń notary-dmg.json, żeby zbudować i wysłać DMG od nowa"
fi
runda dmg "$DMG" "$DMG"

krok "4. Gatekeeper (D4 §12.1)"
spctl --assess --type execute --verbose=2 "$APP" 2>&1 | sed 's/^/  /'
spctl --assess --type execute "$APP" 2>/dev/null || koniec "spctl odrzuca $APP"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG" 2>&1 | sed 's/^/  /'
spctl --assess --type open --context context:primary-signature "$DMG" 2>/dev/null || koniec "spctl odrzuca $(basename "$DMG")"
( cd "$D" && shasum -a 256 "$(basename "$DMG")" ) > "$DMG.sha256" || koniec "nie zapisałem $DMG.sha256"
ok "aplikacja i DMG przyjęte; $(cut -c1-16 "$DMG.sha256")… → $DMG.sha256"

krok "Gotowe"
echo "  Aplikacja (zszyta): $APP"
echo "  DMG (zszyty):       $DMG"
if [ "$(basename "$D")" = proba ]; then
  info "Próbna notaryzacja (G3): log rundy 1 i werdykt H-D4-04 zapisz w dzienniku wydań:"
  info "  log: $D/notary-app-log.json"
elif [ -z "${MO_DMG_NAZWA:-}" ]; then
  info "Dalej (właściciel): scripts/release-appcast.sh $D"
fi
# Obraz z scripts/zbuduj-dmg.sh (MO_DMG_NAZWA): następny krok i warunek publikacji podaje jego podsumowanie.
