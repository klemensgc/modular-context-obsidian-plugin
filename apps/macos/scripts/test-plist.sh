#!/bin/bash
# Test treści Info.plist i entitlements moduleONE (K0-09b, WP3-03). Offline, tylko odczyt (PlistBuddy, plutil,
# codesign -d); jedyny zapis to katalog tymczasowy (kopia plist do ustaw_pola_plist, atrapa security). Na końcu
# (§6) polityka trybów podpisu make-app.sh z lib-app.sh: ikona, SUPublicEDKey i szukanie tożsamości w adhoc,
# lokalny (bez G1/G2, tożsamość także niezaufana) i devid — bez podpisywania i bez pęku kluczy.
#
# Użycie:
#   scripts/test-plist.sh [--plist <Info.plist>] [--entitlements <katalog>]
#       Szablon Resources/Info.plist i entitlements/{moduleONE,moduleONE.dev,node}.entitlements (albo ich kopie):
#       dokładnie klucze D4 v2 §6 + trzy klucze folderów (K1 §2.3 pkt 1), wartości z typem, teksty zgód dosłownie
#       (D4 §6, D3 §13.3), bez MOSupportEmail (K0-05a korekta) i kluczy metadanych budowy (K0-08), tożsamość
#       Ekranika albo moduleONE w całości (K0-05c), ustaw_pola_plist na kopii; entitlements (D4 §7): node = sam
#       allow-jit (bez apple-events, K0-03/K0-04), aplikacja = audio-input + apple-events, dev = to samo
#       + disable-library-validation.
#   scripts/test-plist.sh --app <moduleONE.app> [--feed <https://…>]
#       --feed: oczekiwany SUFeedURL zamiast K0-10 (gotowa aplikacja z make-app.sh --sparkle-feed).
#       Te same reguły na złożonym i podpisanym bundlu: Contents/Info.plist (tożsamość moduleONE, spójne wersje)
#       oraz entitlements z podpisu aplikacji i Contents/Helpers/node; aplikacja bez Team ID = zestaw dev,
#       z Team ID = zestaw wydania (D4 §7.3).
#   MO_TEST_NAZWA_SYSTEMOWA=1 (tylko scripts/testy.sh): dodatkowo pyta system o nazwę wyświetlaną pakietu złożonego
#       w katalogu tymczasowym. Bez tej zmiennej (make-app.sh i inne drogi budowy) wyłącznie sprawdzenia statyczne.
# Kod 0 = wszystkie przypadki zielone · 1 = rozjazd z kontraktem · 2 = błąd użycia.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"

pomoc() { sed -n '2,22p' "$0" | sed -e 's/^# //' -e 's/^#$//'; }

PLIST="$EKRANIK_ROOT/Resources/Info.plist"; ENTDIR="$EKRANIK_ROOT/entitlements"; APP=""; WLASNE=0
FEED=https://github.com/klemensgc/modular-os/releases/latest/download/appcast.xml   # kanał stable z scripts/kanaly-wydania.tsv (K0-10 uchylone przez K0-105/106); --feed: adres z kanału wydania (make-app.sh --sparkle-feed)
while [ $# -gt 0 ]; do
  case "$1" in
    --plist|--entitlements|--app|--feed)
      [ $# -ge 2 ] && [ -n "$2" ] || { blad "po $1 podaj ścieżkę"; exit 2; }
      case "$1" in --plist) PLIST=$2; WLASNE=1 ;; --entitlements) ENTDIR=${2%/}; WLASNE=1 ;; --app) APP=${2%/} ;; --feed) FEED=$2 ;; esac
      shift ;;
    -h|--help) pomoc; exit 0 ;;
    *) blad "nieznana opcja: $1 (pomoc: scripts/test-plist.sh --help)"; exit 2 ;;
  esac
  shift
done
if [ -n "$APP" ]; then
  [ $WLASNE = 0 ] || { blad "--app nie łączy się z --plist/--entitlements"; exit 2; }
  [ -d "$APP/Contents" ] || { blad "--app: „${APP}” to nie bundel .app"; exit 2; }
  PLIST="$APP/Contents/Info.plist"
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/mo-test-plist.XXXXXX")
# Sprzątanie tylko własnego katalogu z mktemp (wzorzec nazwy sprawdzany przed usunięciem).
sprzataj() { case "$T" in */mo-test-plist.??????) find "$T" -depth -delete 2>/dev/null || true ;; esac; }
trap sprzataj EXIT

PRZYPADKI=0; BLEDY=0
zle() { BLEDY=$((BLEDY + 1)); blad "$1"; }

# ── Kontrakt (D4 v2 §6, §7; D3 v2 §13.3; K0-04, K0-05a, K0-05c, K0-08, K0-22; K1 §2.3) ─────────────────────────
T_MIKROFON='modularOS records your voice only when you click the mic (in the notch widget, in the board window or on moduleONE) and turns what you say into text for your agents.'
T_MOWA='modularOS turns a recorded command into text with Apple speech recognition. If your language is not available on this Mac, the recording goes to Apple.'
T_ZRZUT='modularOS takes a screenshot only when you ask for one and attaches it to the task for your agent.'
T_AUTOMATYZACJA='modularOS switches to and opens the terminal windows (Terminal, iTerm) your agents work in.'
T_FOLDER='An agent started from modularOS works on a project in this folder.'
KLUCZ_ZASTEPCZY='SET-KEY-FROM-generate_keys'
RE_KLUCZ_EDDSA='^<string>[A-Za-z0-9+/]{43}=</string>$'      # klucz publiczny Ed25519: 32 B w base64

# 27 kluczy D4 §6 + 3 klucze folderów (K1 §2.3 pkt 1) + 2 klucze nazwy wyświetlanej (K0-87: LSHasLocalizedDisplayName,
# SUBundleName). Każdy inny klucz to rozjazd z kontraktem.
KLUCZE_PLIST="CFBundleIdentifier CFBundleName CFBundleDisplayName CFBundleExecutable CFBundlePackageType LSHasLocalizedDisplayName SUBundleName
CFBundleInfoDictionaryVersion CFBundleShortVersionString CFBundleVersion CFBundleIconFile CFBundleDevelopmentRegion
LSMinimumSystemVersion LSApplicationCategoryType LSUIElement NSPrincipalClass NSHighResolutionCapable
NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription NSScreenCaptureUsageDescription
NSAppleEventsUsageDescription NSAppTransportSecurity CFBundleURLTypes
SUFeedURL SUPublicEDKey SUEnableAutomaticChecks SUAutomaticallyUpdate SUScheduledCheckInterval
SUVerifyUpdateBeforeExtraction SURequireSignedFeed
NSDesktopFolderUsageDescription NSDocumentsFolderUsageDescription NSDownloadsFolderUsageDescription"

E_JIT=com.apple.security.cs.allow-jit
E_AUDIO=com.apple.security.device.audio-input
E_AE=com.apple.security.automation.apple-events
E_DLV=com.apple.security.cs.disable-library-validation
ENT_NODE="$E_JIT"
ENT_APLIKACJA="$E_AUDIO $E_AE"
ENT_DEV="$E_AUDIO $E_AE $E_DLV"

# ── Sprawdzenia ───────────────────────────────────────────────────────────────────────────────────────────────
# Wartość klucza (XML z typem) ma być równa oczekiwanej.
wartosc_rowna() {  # <opis> <plik> <klucz> <oczekiwany XML>
  local got rc=0
  PRZYPADKI=$((PRZYPADKI + 1))
  got=$(wartosc_plist "$2" "$3") || rc=$?
  if [ $rc -ne 0 ]; then zle "$1: brak klucza $3"
  elif [ "$got" != "$4" ]; then zle "$1: $3 = ${got} ≠ $4"; fi
  return 0
}
napis_rowny() { wartosc_rowna "$1" "$2" "$3" "<string>$4</string>"; }

# Zestaw kluczy słownika ma być dokładnie taki (bez braków i bez nadmiaru).
klucze_rowne() {  # <opis> <plik> <ścieżka słownika|""> <klucze rozdzielone białymi znakami>
  local got want brak nadmiar
  PRZYPADKI=$((PRZYPADKI + 1))
  got=$(klucze_plist "$2" "$3" 2>/dev/null) || { zle "$1: nie czytam słownika${3:+ $3} w $2"; return 0; }
  want=$(tr -s ' \t' '\n\n' <<<"$4" | grep -v '^$' | LC_ALL=C sort)
  if [ "$got" = "$want" ]; then return 0; fi
  brak=$(LC_ALL=C comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$got") | tr '\n' ' ')
  nadmiar=$(LC_ALL=C comm -13 <(printf '%s\n' "$want") <(printf '%s\n' "$got") | tr '\n' ' ')
  if [ -n "${brak// /}" ]; then zle "$1: brak kluczy: ${brak% }"; fi
  if [ -n "${nadmiar// /}" ]; then zle "$1: klucze spoza kontraktu: ${nadmiar% }"; fi
  return 0
}

# Klucza ma nie być (jawne sprawdzenie punktu kontraktu, z jego uzasadnieniem w komunikacie).
bez_klucza() {  # <opis> <plik> <klucz>
  PRZYPADKI=$((PRZYPADKI + 1))
  if wartosc_plist "$2" "$3" >/dev/null 2>&1; then zle "$1"; fi
  return 0
}

# plutil -lint przyjmuje dowolny ogon po </plist>; xmllint (gdy jest, /usr/bin/xmllint) wymaga poprawnego XML.
lint() {  # <plik>
  PRZYPADKI=$((PRZYPADKI + 1))
  if [ ! -f "$1" ]; then zle "brak pliku $1"; return 0; fi
  plutil -lint -s "$1" >/dev/null 2>&1 || zle "plutil -lint: $1 uszkodzony"
  if command -v xmllint >/dev/null 2>&1; then
    xmllint --noout --nonet "$1" >/dev/null 2>&1 || zle "xmllint: $1 to niepoprawny XML"
  fi
  return 0
}

# Entitlements: dokładnie podane klucze, każdy z wartością <true/> (nie napisem „true”).
entitlements_rowne() {  # <opis> <plik> <klucze>
  local k
  klucze_rowne "$1" "$2" "" "$3"
  for k in $3; do wartosc_rowna "$1" "$2" "$k" "<true/>"; done
  return 0
}

tozsamosc() {  # <plik> → cztery pola tożsamości (D4-01) rozdzielone „|”
  local k w out=""
  for k in CFBundleIdentifier CFBundleName CFBundleDisplayName CFBundleExecutable; do
    w=$(wartosc_plist "$1" "$k" 2>/dev/null) || w="(brak)"
    out="$out|$w"
  done
  printf '%s\n' "${out#|}"
}
# Tożsamość moduleONE (D4-01) z nazwą modularOS (K0-87, DT-15): identyfikator i wykonywalny bez zmian, niezlokalizowany
# CFBundleDisplayName = nazwa pliku pakietu bez „.app” (warunek nazwy zlokalizowanej w Finderze, krok 4b).
TOZ_MO="<string>$MO_BUNDLE_ID</string>|<string>$MO_NAZWA_WYSW</string>|<string>$MO_NAZWA</string>|<string>$MO_NAZWA</string>"
# K0-87 dosłownie (nie przez stałe lib-app.sh, żeby zmiana stałej nie przeszła po cichu): identyfikator i wykonywalny
# zostają, CFBundleName = modularOS, niezlokalizowany CFBundleDisplayName = moduleONE (nazwa pliku moduleONE.app).
nazwy_k087() {  # <opis> <plik>
  napis_rowny "$1: K0-87 (identyfikator bez zmian)" "$2" CFBundleIdentifier com.receptionos.moduleone
  napis_rowny "$1: K0-87 (wykonywalny bez zmian)" "$2" CFBundleExecutable moduleONE
  napis_rowny "$1: K0-87 (niezlokalizowana nazwa wyświetlana = nazwa pliku)" "$2" CFBundleDisplayName moduleONE
  napis_rowny "$1: K0-87 (nazwa)" "$2" CFBundleName modularOS
}
TOZ_EKRANIK="<string>com.modular-context.ekranik</string>|<string>Ekranik</string>|<string>Ekranik</string>|<string>Ekranik</string>"

# ── Info.plist ────────────────────────────────────────────────────────────────────────────────────────────────
if [ -n "$APP" ]; then krok "Bundel: $APP"; else krok "Szablon: $PLIST · entitlements: $ENTDIR"; fi

krok "1. Składnia (plutil -lint)"
lint "$PLIST"
if [ -z "$APP" ]; then for e in moduleONE moduleONE.dev node; do lint "$ENTDIR/$e.entitlements"; done; fi
info "$PRZYPADKI przypadków"

krok "2. Info.plist: dokładnie klucze D4 §6 + trzy klucze folderów (K1 §2.3 pkt 1)"
klucze_rowne "Info.plist" "$PLIST" "" "$KLUCZE_PLIST"
bez_klucza "Info.plist ma MOSupportEmail — adres wsparcia żyje w AppConfig.supportEmail (K0-05a)" "$PLIST" MOSupportEmail
for k in EkranikCommit moduleONECommit moduleONEDaemonCommit MOCommit MODockdSHA256; do
  bez_klucza "Info.plist ma $k — metadane budowy wyłącznie w BUILDINFO.json (K0-08, D4-24)" "$PLIST" "$k"
done
klucze_rowne "NSAppTransportSecurity" "$PLIST" ":NSAppTransportSecurity" "NSAllowsLocalNetworking"
# Etap 5 Multiplayera: jedyny schemat adresów aplikacji to `modularos` (link z zaproszeniem, MultiplayerURLOpen).
napis_rowny   "Multiplayer etap 5" "$PLIST" ":CFBundleURLTypes:0:CFBundleURLSchemes:0" modularos
info "$PRZYPADKI przypadków"

krok "3. Info.plist: wartości D4 §6 i teksty zgód (D4 §6, D3 §13.3, K0-04, K0-22)"
napis_rowny   "D4 §6" "$PLIST" CFBundlePackageType APPL
napis_rowny   "D4 §6" "$PLIST" CFBundleInfoDictionaryVersion 6.0
napis_rowny   "D4 §6" "$PLIST" CFBundleIconFile AppIcon
napis_rowny   "D4 §6" "$PLIST" CFBundleDevelopmentRegion pl
napis_rowny   "D4 §6" "$PLIST" LSMinimumSystemVersion 14.0
napis_rowny   "D4 §6" "$PLIST" LSApplicationCategoryType public.app-category.productivity
wartosc_rowna "K0-09" "$PLIST" LSUIElement "<true/>"
wartosc_rowna "K0-87 (nazwa zlokalizowana w Finderze)" "$PLIST" LSHasLocalizedDisplayName "<true/>"
napis_rowny   "K0-87 (nazwa w oknach Sparkle)" "$PLIST" SUBundleName modularOS
napis_rowny   "D4 §6" "$PLIST" NSPrincipalClass NSApplication
wartosc_rowna "D4 §6" "$PLIST" NSHighResolutionCapable "<true/>"
napis_rowny   "D4 §6 (mikrofon)" "$PLIST" NSMicrophoneUsageDescription "$T_MIKROFON"
napis_rowny   "D4 §6 / K0-22 (mowa)" "$PLIST" NSSpeechRecognitionUsageDescription "$T_MOWA"
napis_rowny   "D4 §6 (zrzut)" "$PLIST" NSScreenCaptureUsageDescription "$T_ZRZUT"
napis_rowny   "D4 §6 / K0-04 (Automatyzacja)" "$PLIST" NSAppleEventsUsageDescription "$T_AUTOMATYZACJA"
for k in NSDesktopFolderUsageDescription NSDocumentsFolderUsageDescription NSDownloadsFolderUsageDescription; do
  napis_rowny "D3 §13.3 (folder)" "$PLIST" "$k" "$T_FOLDER"
done
wartosc_rowna "D4 §6 (ATS)" "$PLIST" NSAppTransportSecurity:NSAllowsLocalNetworking "<true/>"
napis_rowny   "K0-10 (SUFeedURL)" "$PLIST" SUFeedURL "$FEED"
wartosc_rowna "K0-07" "$PLIST" SUEnableAutomaticChecks "<true/>"
wartosc_rowna "K0-113" "$PLIST" SUAutomaticallyUpdate "<true/>"
wartosc_rowna "D4-15" "$PLIST" SUScheduledCheckInterval "<integer>86400</integer>"
wartosc_rowna "D4-15" "$PLIST" SUVerifyUpdateBeforeExtraction "<true/>"
wartosc_rowna "K0-07" "$PLIST" SURequireSignedFeed "<true/>"
PRZYPADKI=$((PRZYPADKI + 1))
KLUCZ=$(wartosc_plist "$PLIST" SUPublicEDKey 2>/dev/null) || KLUCZ=""
if [ "$KLUCZ" = "<string>$KLUCZ_ZASTEPCZY</string>" ]; then
  uwaga "SUPublicEDKey = napis zastępczy: czeka na G1 właściciela (make-app.sh odmawia budowy devid, adhoc i lokalny z uwagą; D4 §5.2 etap 1)"
elif [[ $KLUCZ =~ $RE_KLUCZ_EDDSA ]]; then
  ok "SUPublicEDKey: klucz publiczny EdDSA (32 B w base64)"
else
  zle "SUPublicEDKey = ${KLUCZ:-(brak)} — oczekiwany napis zastępczy albo klucz publiczny z generate_keys (44 znaki base64)"
fi
info "$PRZYPADKI przypadków"

krok "4. Info.plist: pola „*” — tożsamość i wersje (D4 §6, D4-01, K0-05c, K0-08)"
PRZYPADKI=$((PRZYPADKI + 1))
TOZ=$(tozsamosc "$PLIST")
if [ -n "$APP" ]; then
  [ "$TOZ" = "$TOZ_MO" ] || zle "bundel: tożsamość ${TOZ} ≠ moduleONE ($TOZ_MO) — make-app.sh/proba nie wywołały ustaw_pola_plist"
  nazwy_k087 "bundel" "$PLIST"
  PRZYPADKI=$((PRZYPADKI + 1))
  V=$(wartosc_plist "$PLIST" CFBundleShortVersionString 2>/dev/null) || V=""
  C=$(wartosc_plist "$PLIST" CFBundleVersion 2>/dev/null) || C=""
  V=${V#<string>}; V=${V%</string>}; C=${C#<string>}; C=${C%</string>}
  if ! poprawna_wersja "$V"; then
    zle "bundel: CFBundleShortVersionString „${V}” ≠ X.Y.Z albo X.Y.Z-beta.N"
  else
    BAZA=${V%%-*}
    # Numer budowy 1–999 albo data budowy rrrrMMddHHmm (buildy lokalne adhoc/lokalny, make-app.sh, AKTUALIZACJE).
    if [[ $C =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.([0-9]{1,3}|20[0-9]{10})$ ]]; then
      [ "${BASH_REMATCH[1]}" = "$BAZA" ] || zle "bundel: CFBundleVersion ${C} nie zaczyna się od $BAZA (D4 §10.6)"
      if [ "${BASH_REMATCH[2]}" = 0 ] && [ "$V" != 0.0.0 ]; then zle "bundel: numer budowy 0 tylko w zaślepce 0.0.0 (D4 §11.3)"; fi
    elif [[ $C =~ ^[1-9][0-9]{0,8}$ ]] && [ "$C" = "$(wersja_cfbundle "$BAZA" "$(( C % 1000 ))" 9 2>/dev/null || true)" ]; then
      :
    else
      zle "bundel: CFBundleVersion „${C}” ≠ X.Y.Z.N ani XXYYZZNNN dla $V (D4 §10.6)"
    fi
  fi
  info "CFBundleShortVersionString $V · CFBundleVersion $C"
else
  case "$TOZ" in
    "$TOZ_EKRANIK") info "tożsamość Ekranika w szablonie — okres przejściowy K0-05c (moduleONE ustawia ustaw_pola_plist)" ;;
    "$TOZ_MO") info "tożsamość moduleONE w szablonie (po wycofaniu scripts/build.sh)" ;;
    *) zle "szablon: tożsamość ${TOZ} — oczekiwana w całości Ekranika (K0-05c) albo moduleONE (D4-01)" ;;
  esac
  wartosc_rowna "D4 §6 (szablon)" "$PLIST" CFBundleShortVersionString "<string>0.0.0</string>"
  wartosc_rowna "D4 §6 (szablon)" "$PLIST" CFBundleVersion "<string>0.0.0.0</string>"
  # ustaw_pola_plist na kopii: tożsamość moduleONE i wersje z VERSION/BUILDNUMBER, bez zmiany zestawu kluczy.
  PRZYPADKI=$((PRZYPADKI + 1))
  cp "$PLIST" "$T/Info.plist"
  if V=$(wersja_repo) && N=$(numer_budowy_repo) && C=$(wersja_cfbundle "$V" "$N") && ustaw_pola_plist "$T/Info.plist" "$V" "$N"; then
    [ "$(tozsamosc "$T/Info.plist")" = "$TOZ_MO" ] || zle "ustaw_pola_plist: kopia bez tożsamości moduleONE"
    nazwy_k087 "ustaw_pola_plist (kopia)" "$T/Info.plist"
    wartosc_rowna "ustaw_pola_plist" "$T/Info.plist" CFBundleShortVersionString "<string>$V</string>"
    wartosc_rowna "ustaw_pola_plist" "$T/Info.plist" CFBundleVersion "<string>$C</string>"
    klucze_rowne "ustaw_pola_plist (kopia)" "$T/Info.plist" "" "$KLUCZE_PLIST"
    info "kopia po ustaw_pola_plist: $MO_BUNDLE_ID, $V, $C"
  else
    zle "ustaw_pola_plist nie ustawił pól na kopii szablonu"
  fi
fi
info "$PRZYPADKI przypadków"

# ── Nazwa wyświetlana (K0-87) ─────────────────────────────────────────────────────────────────────────────────
# Finder, Launchpad, Spotlight i Dock pokazują „modularOS” z {pl,en}.lproj/InfoPlist.strings, choć plik nazywa się
# moduleONE.app. Warunek systemu: niezlokalizowany CFBundleDisplayName = nazwa pliku bez „.app” (inna wartość znaczy
# dla systemu „człowiek zmienił nazwę sam” i wtedy widać nazwę pliku). Plik pakietu, wykonywalny, identyfikator,
# katalog wydania i ścieżki aktualizatora, instalatora i hooków zostają takie jak przed nazwą zlokalizowaną.
krok "4b. Nazwa wyświetlana modularOS: InfoPlist.strings, nazwa pliku pakietu, nazwa w systemie (K0-87)"
# Wartość klucza z pliku .strings (plutil czyta też stary format tekstowy).
napis_strings() {  # <plik> <klucz>
  plutil -extract "$2" raw -o - "$1" 2>/dev/null
}
strings_k087() {  # <opis> <katalog Resources>
  local l f k w
  for l in pl en; do
    f="$2/$l.lproj/InfoPlist.strings"
    PRZYPADKI=$((PRZYPADKI + 1))
    if [ ! -f "$f" ]; then zle "$1: brak $l.lproj/InfoPlist.strings — Finder pokazałby nazwę pliku moduleONE"; continue; fi
    plutil -lint -s "$f" >/dev/null 2>&1 || { zle "$1: $l.lproj/InfoPlist.strings uszkodzony"; continue; }
    for k in CFBundleDisplayName CFBundleName; do
      PRZYPADKI=$((PRZYPADKI + 1))
      w=$(napis_strings "$f" "$k") || w="(brak)"
      [ "$w" = modularOS ] || zle "$1: $l.lproj/InfoPlist.strings: $k = ${w} ≠ modularOS"
    done
  done
}
# Pomiar systemowy (NSFileManager displayNameAtPath, jak Finder) idzie tylko z testów (scripts/testy.sh ustawia
# MO_TEST_NAZWA_SYSTEMOWA=1). Wynik zależy od ustawień człowieka (pokazywanie rozszerzeń w Finderze, język), więc na
# drodze budowy (make-app.sh, zbuduj.sh, aktualizator, próba notaryzacji) zostają same sprawdzenia statyczne wyżej.
# MO_NAZWA_MIERNIK: polecenie zamiast osascript (atrapa w testach), woła się je z <pakiet> <język>.
# MO_POKAZ_ROZSZERZENIA: 1/0 zamiast odczytu ustawienia AppleShowAllExtensions (tylko odczyt, nic nie zmienia).
nazwa_systemowa() {  # <pakiet .app> <język>
  if [ -n "${MO_NAZWA_MIERNIK:-}" ]; then "$MO_NAZWA_MIERNIK" "$1" "$2" 2>/dev/null; return; fi
  osascript -l JavaScript -e 'ObjC.import("Foundation"); function run(a) { return ObjC.unwrap($.NSFileManager.defaultManager.displayNameAtPath(a[0])); }' \
    "$1" -AppleLanguages "($2)" 2>/dev/null
}
pokaz_rozszerzenia() {  # kod 0 = Finder pokazuje wszystkie rozszerzenia (wtedy widać nazwę pliku, nie nazwę zlokalizowaną)
  local w
  if [ -n "${MO_POKAZ_ROZSZERZENIA:-}" ]; then w=$MO_POKAZ_ROZSZERZENIA; else w=$(defaults read -g AppleShowAllExtensions 2>/dev/null || true); fi
  case "$w" in 1|YES|yes|true|TRUE) return 0 ;; *) return 1 ;; esac
}
# Pakiet do pomiaru złożony od zera w katalogu tymczasowym: Info.plist z identyfikatorem testowym (system nie łączy go
# z zainstalowaną aplikacją), atrapa wykonywalnego i podane katalogi lproj (bez nich: kontrola miernika).
zloz_pakiet() {  # <pakiet .app> <Info.plist> <przyrostek identyfikatora> [<katalog lproj>…]
  local P=$1 plist=$2 id=$3 l
  shift 3
  mkdir -p "$P/Contents/MacOS" "$P/Contents/Resources"
  cp "$plist" "$P/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $MO_BUNDLE_ID.$id-$$" "$P/Contents/Info.plist" >/dev/null
  printf '#!/bin/sh\nexit 0\n' > "$P/Contents/MacOS/$MO_NAZWA"; chmod 755 "$P/Contents/MacOS/$MO_NAZWA"
  for l in "$@"; do
    [ -d "$l" ] || continue
    mkdir -p "$P/Contents/Resources/$(basename "$l")"
    cp "$l/"*.strings "$P/Contents/Resources/$(basename "$l")/" 2>/dev/null || true
  done
}
# Nazwa z rozszerzeniem „.app” albo włączone pokazywanie rozszerzeń: system pokazuje wtedy nazwę pliku, więc pomiar
# nazwy zlokalizowanej na tym Macu niczego nie mówi o pakiecie. Informacja, nie błąd.
nazwa_bez_pomiaru() {  # <wynik pomiaru> → kod 0 = pomiar niemiarodajny na tym Macu
  case "$1" in *.app) return 0 ;; esac
  pokaz_rozszerzenia
}
pomiar_systemowy() {  # <opis> <Info.plist do pakietu> <katalog z {pl,en}.lproj>
  local opis=$1 P Q l w bylo=$BLEDY info_rozsz=0
  P="$T/nazwa/$PLIK_MAKE.app"; Q="$T/nazwa-kontrola/$PLIK_MAKE.app"
  zloz_pakiet "$P" "$2" test-nazwa "$3/pl.lproj" "$3/en.lproj"
  for l in pl en de fr; do
    PRZYPADKI=$((PRZYPADKI + 1))
    w=$(nazwa_systemowa "$P" "$l") || w=""
    [ "$w" = modularOS ] && continue
    if [ -n "$w" ] && nazwa_bez_pomiaru "$w"; then
      info_rozsz=1; info "$opis: nazwa w systemie ($l) „${w}”: system pokazuje tu nazwy plików z rozszerzeniem (Finder: Show all filename extensions), nazwy zlokalizowanej nie da się zmierzyć"
      continue
    fi
    zle "$opis: nazwa w systemie ($l): „${w:-(pusta)}” ≠ modularOS — Finder, Launchpad i Dock pokazałyby nazwę pliku"
  done
  # Kontrola miernika: pakiet zbudowany od zera bez katalogów lproj ma w systemie nazwę pliku (gdyby nie, krok wyżej
  # niczego nie mierzy). Nazwa pliku z „.app” też jest nazwą pliku.
  zloz_pakiet "$Q" "$2" test-nazwa-kontrola
  PRZYPADKI=$((PRZYPADKI + 1))
  w=$(nazwa_systemowa "$Q" en) || w=""
  if [ "$w" != "$PLIK_MAKE" ] && [ "$w" != "$PLIK_MAKE.app" ]; then
    if [ -n "$w" ] && pokaz_rozszerzenia; then info "$opis: kontrola miernika „${w}” przy włączonym pokazywaniu rozszerzeń: bez oceny"
    else zle "$opis: kontrola: pakiet bez InfoPlist.strings ma nazwę „${w:-(pusta)}” — oczekiwana nazwa pliku $PLIK_MAKE (miernik nie działa)"; fi
  fi
  if [ "$BLEDY" = "$bylo" ] && [ $info_rozsz = 0 ]; then info "$opis: nazwa w systemie modularOS (pl, en, de, fr) przy pliku $PLIK_MAKE.app"; fi
  return 0
}
# Nazwa pliku pakietu w budowie: make-app.sh (APP="$OUT/<nazwa>.app") i obraz .dmg (zrob_dmg w lib-app.sh).
PLIK_MAKE=$(sed -n 's#^APP="\$OUT/\([^"/]*\)\.app".*#\1#p' "$EKRANIK_ROOT/scripts/make-app.sh" | head -1)
PLIK_DMG=$(sed -n 's#.*ditto "\$APP" "\$STAGE/\([^"/]*\)\.app".*#\1#p' "$EKRANIK_ROOT/scripts/lib-app.sh" | head -1)
PRZYPADKI=$((PRZYPADKI + 1))
[ "$PLIK_MAKE" = moduleONE ] || zle "make-app.sh: pakiet nazywa się „${PLIK_MAKE:-(nie znaleziono)}.app” — oczekiwany moduleONE.app (bez zmiany nazwy pliku, K0-87)"
PRZYPADKI=$((PRZYPADKI + 1))
[ "$PLIK_DMG" = moduleONE ] || zle "zrob_dmg: w obrazie „${PLIK_DMG:-(nie znaleziono)}.app” — oczekiwany moduleONE.app"
POMIAR=0; [ "${MO_TEST_NAZWA_SYSTEMOWA:-0}" = 1 ] && POMIAR=1
if [ -n "$APP" ]; then
  # Gotowy pakiet (make-app.sh krok 9): odczyt plików; pomiar systemowy (tylko z testów) na pakiecie złożonym od zera
  # z jego Info.plist i {pl,en}.lproj w katalogu tymczasowym, nigdy na samym pakiecie.
  BAZA_APP=$(basename "$APP"); BAZA_APP=${BAZA_APP%.app}
  napis_rowny "bundel: niezlokalizowany CFBundleDisplayName = nazwa pliku ${BAZA_APP}.app" "$PLIST" CFBundleDisplayName "$BAZA_APP"
  napis_rowny "bundel: niezlokalizowany CFBundleDisplayName = nazwa pliku z make-app.sh" "$PLIST" CFBundleDisplayName "$PLIK_MAKE"
  strings_k087 "bundel" "$APP/Contents/Resources"
  if [ $POMIAR = 1 ]; then pomiar_systemowy "bundel (kopia)" "$PLIST" "$APP/Contents/Resources"; fi
else
  strings_k087 "Resources" "$EKRANIK_ROOT/Resources"
  # Niezlokalizowany CFBundleDisplayName po ustaw_pola_plist = nazwa pliku z make-app.sh i z obrazu .dmg.
  cp "$PLIST" "$T/Info-nazwa.plist"
  if V=$(wersja_repo) && N=$(numer_budowy_repo) && ustaw_pola_plist "$T/Info-nazwa.plist" "$V" "$N"; then
    napis_rowny "ustaw_pola_plist: CFBundleDisplayName = nazwa pliku z make-app.sh" "$T/Info-nazwa.plist" CFBundleDisplayName "$PLIK_MAKE"
    napis_rowny "ustaw_pola_plist: CFBundleDisplayName = nazwa pliku w obrazie .dmg" "$T/Info-nazwa.plist" CFBundleDisplayName "$PLIK_DMG"
    # Pakiet złożony jak w make-app.sh (szablon po ustaw_pola_plist, {pl,en}.lproj).
    if [ $POMIAR = 1 ]; then pomiar_systemowy "pakiet z szablonu" "$T/Info-nazwa.plist" "$EKRANIK_ROOT/Resources"; fi
  else
    zle "ustaw_pola_plist nie ustawił pól na kopii szablonu (nazwa wyświetlana)"
  fi
fi
[ $POMIAR = 1 ] || info "nazwa w systemie: bez pomiaru (droga budowy); mierzy scripts/testy.sh (MO_TEST_NAZWA_SYSTEMOWA=1)"
# Wartości sprzed nazwy zlokalizowanej (dosłownie): stałe budowy i ścieżki aktualizatora, instalatora i `mo`. Hooki
# biorą ścieżki node i shima z miejsca pakietu (DaemonSupervisor), więc przy tej samej nazwie pliku się nie zmieniają.
PRZYPADKI=$((PRZYPADKI + 1))
[ "$MO_NAZWA" = moduleONE ] && [ "$MO_BUNDLE_ID" = com.receptionos.moduleone ] && [ "$MO_NAZWA_WYSW" = modularOS ] \
  || zle "lib-app.sh: MO_NAZWA=$MO_NAZWA MO_BUNDLE_ID=$MO_BUNDLE_ID MO_NAZWA_WYSW=$MO_NAZWA_WYSW — oczekiwane moduleONE, com.receptionos.moduleone, modularOS"
PRZYPADKI=$((PRZYPADKI + 1))
grep -qF 'OUT="$EKRANIK_ROOT/dist/moduleONE/$VER-$NUM"' "$EKRANIK_ROOT/scripts/make-app.sh" \
  || zle "make-app.sh: katalog wydania inny niż dist/moduleONE/<wersja>-<numer> (aktualizator szuka go tam)"
KORZEN_REPO=$(cd "$EKRANIK_ROOT/../.." && pwd)
while IFS='|' read -r plik wzorzec; do
  [ -f "$KORZEN_REPO/$plik" ] || { info "brak $plik w tym drzewie: pomijam"; continue; }
  PRZYPADKI=$((PRZYPADKI + 1))
  grep -qF -- "$wzorzec" "$KORZEN_REPO/$plik" || zle "$plik: brak „${wzorzec}” — nazwa pliku pakietu ma zostać moduleONE.app"
done <<'STALE'
scripts/lib-zbuduj.sh|NAZWA_APP=moduleONE.app
scripts/aktualizuj.sh|NAZWA_APP=moduleONE.app
enabler/bin/modularos-setup|MO_APP_BUNDLE="moduleONE.app"
apps/macos/Resources/vault/mo-launcher.sh|/Applications/moduleONE.app "$HOME/Applications/moduleONE.app"
apps/macos/Sources/MOCore/App/AppLocationRule.swift|public static let bundleName = "moduleONE.app"
STALE
info "$PRZYPADKI przypadków"

# ── Entitlements ──────────────────────────────────────────────────────────────────────────────────────────────
krok "5. Entitlements (D4 §7, K0-03, K0-04, D4-06, D4-31)"
if [ -n "$APP" ]; then
  E_PLIK_NODE="$T/node.entitlements"; E_PLIK_APP="$T/app.entitlements"
  entitlements_kodu "$APP/Contents/Helpers/node" > "$E_PLIK_NODE" || true
  entitlements_kodu "$APP" > "$E_PLIK_APP" || true
  TEAM=$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p') || TEAM=""
  if [ -z "$TEAM" ] || [ "$TEAM" = "not set" ]; then
    WARIANT=dev; OCZEK_APP=$ENT_DEV; info "aplikacja bez Team ID → entitlements dev (D4 §7.3)"
  else
    WARIANT=wydanie; OCZEK_APP=$ENT_APLIKACJA; info "aplikacja z Team ID $TEAM → entitlements wydania (D4 §7.1)"
  fi
  for f in "$E_PLIK_NODE" "$E_PLIK_APP"; do
    PRZYPADKI=$((PRZYPADKI + 1))
    [ -s "$f" ] || { zle "podpis bez entitlements: $([ "$f" = "$E_PLIK_NODE" ] && echo Helpers/node || echo aplikacja)"; : > "$f"; }
  done
  entitlements_rowne "podpis Helpers/node" "$E_PLIK_NODE" "$ENT_NODE"
  bez_klucza "podpis Helpers/node ma automation.apple-events — Apple Events wysyła wyłącznie aplikacja (K0-03, K0-04, D4-31)" "$E_PLIK_NODE" "$E_AE"
  entitlements_rowne "podpis aplikacji ($WARIANT)" "$E_PLIK_APP" "$OCZEK_APP"
else
  E_PLIK_NODE="$ENTDIR/node.entitlements"
  entitlements_rowne "node.entitlements" "$E_PLIK_NODE" "$ENT_NODE"
  bez_klucza "node.entitlements ma automation.apple-events — Apple Events wysyła wyłącznie aplikacja (K0-03, K0-04, D4-31)" "$E_PLIK_NODE" "$E_AE"
  bez_klucza "node.entitlements ma get-task-allow — notaryzacja odrzuca (D4-05)" "$E_PLIK_NODE" com.apple.security.get-task-allow
  entitlements_rowne "moduleONE.entitlements (wydanie)" "$ENTDIR/moduleONE.entitlements" "$ENT_APLIKACJA"
  bez_klucza "moduleONE.entitlements ma disable-library-validation — tylko w .dev (D4-06)" "$ENTDIR/moduleONE.entitlements" "$E_DLV"
  entitlements_rowne "moduleONE.dev.entitlements (adhoc, lokalny)" "$ENTDIR/moduleONE.dev.entitlements" "$ENT_DEV"
fi
info "$PRZYPADKI przypadków"

# ── Polityka trybów podpisu make-app.sh (panel/podpis-lokalny) ────────────────────────────────────────────────
# Czysta logika z lib-app.sh, bez podpisywania i bez pęku kluczy: security podmienione atrapą (MO_SECURITY).
krok "6. Polityka trybów podpisu make-app.sh: ikona, SUPublicEDKey, tożsamość (adhoc · lokalny · devid)"
# Polecenie ma skończyć się kodem <kod> i (gdy podano) wypisać dokładnie <stdout>.
kod_rowny() {  # <opis> <kod> <stdout|-> <polecenie…>
  local opis=$1 want=$2 wout=$3 out rc=0
  shift 3; PRZYPADKI=$((PRZYPADKI + 1))
  out=$("$@" 2>/dev/null) || rc=$?
  if [ "$rc" != "$want" ]; then zle "$opis: kod $rc, oczekiwany $want"
  elif [ "$wout" != - ] && [ "$out" != "$wout" ]; then zle "$opis: „${out}” ≠ „${wout}”"; fi
}
#           tryb    png icns → wynik (kod 1 = odmowa)
while read -r tr png icns wynik; do
  case "$wynik" in ODMOWA) kod_rowny "polityka_ikony $tr png=$png icns=$icns" 1 "" polityka_ikony "$tr" "$png" "$icns" ;;
                   *) kod_rowny "polityka_ikony $tr png=$png icns=$icns" 0 "$wynik" polityka_ikony "$tr" "$png" "$icns" ;; esac
done <<'TABELA'
adhoc   1 1 png
adhoc   0 1 zastepcza
adhoc   0 0 brak
lokalny 1 1 png
lokalny 1 0 png
lokalny 0 1 zastepcza
lokalny 0 0 ODMOWA
devid   1 1 png
devid   1 0 png
devid   0 1 ODMOWA
devid   0 0 ODMOWA
TABELA
kod_rowny "polityka_ikony: nieznany tryb" 2 "" polityka_ikony wydanie 1 1
# Prawdziwa ikona w repo: PNG 1024×1024, więc każdy tryb podpisu bierze ją zamiast zastępczej AppIcon.icns.
IKONA_REPO="$EKRANIK_ROOT/Resources/AppIcon-1024.png"; PRZYPADKI=$((PRZYPADKI + 1))
if [ ! -f "$IKONA_REPO" ]; then zle "brak Resources/AppIcon-1024.png: budowa wróciłaby do ikony zastępczej"
else
  o=$(sips -g format -g pixelWidth -g pixelHeight "$IKONA_REPO" 2>/dev/null || true)
  grep -q 'format: png$' <<<"$o" && grep -q 'pixelWidth: 1024$' <<<"$o" && grep -q 'pixelHeight: 1024$' <<<"$o" \
    || zle "Resources/AppIcon-1024.png nie jest PNG 1024×1024"
  for tr in adhoc lokalny devid; do
    kod_rowny "ikona z repo: $tr" 0 png polityka_ikony "$tr" 1 "$([ -f "$EKRANIK_ROOT/Resources/AppIcon.icns" ] && echo 1 || echo 0)"
  done
fi
#           tryb    klucz      kod (0 = przyjęty, 1 = odmowa)
while read -r tr kl k; do
  kod_rowny "polityka_klucza $tr $kl" "$k" - polityka_klucza "$tr" "$kl"
done <<'TABELA'
adhoc   zastepczy 0
adhoc   testowy   0
adhoc   prawdziwy 0
lokalny zastepczy 0
lokalny testowy   1
lokalny prawdziwy 0
devid   zastepczy 1
devid   testowy   1
devid   prawdziwy 0
TABELA
kod_rowny "polityka_klucza: nieznany tryb" 2 - polityka_klucza wydanie prawdziwy
kod_rowny "polityka_klucza: nieznany klucz" 2 - polityka_klucza lokalny inny

# Atrapa security: lista jak z prawdziwego `security find-identity -p codesigning` (samopodpisana tożsamość
# lokalna niezaufana, Developer ID ważny) albo z -v (tylko ważne); argumenty dopisuje do pliku.
ATRAPA="$T/security"; ARGI="$T/security-argumenty"
cat > "$ATRAPA" <<'ATRAPA'
#!/bin/bash
echo "$*" >> "${0}-argumenty"
[ -z "${ATRAPA_BLAD:-}" ] || exit 1
L='  1) 1111111111111111111111111111111111111111 "Example Local Signing" (CSSMERR_TP_NOT_TRUSTED)'
D='  1) 2222222222222222222222222222222222222222 "Developer ID Application: Firma Testowa (ABCDE12345)"'
D2='  2) 2222222222222222222222222222222222222222 "Developer ID Application: Firma Testowa (ABCDE12345)"'
case " $* " in
  *" -v "*) printf '%s\n' "$D" '     1 valid identities found' ;;
  *) printf '%s\n' 'Policy: Code Signing' '  Matching identities' "$L" "$D2" '     2 identities found' '' \
       '  Valid identities only' "$D" '     1 valid identities found' ;;
esac
ATRAPA
chmod +x "$ATRAPA"
DEVID_TEST="Developer ID Application: Firma Testowa (ABCDE12345)"
MO_SECURITY_BYLO=$MO_SECURITY; MO_SECURITY=$ATRAPA
: > "$ARGI"
kod_rowny "tozsamosc_w_peku lokalny: niezaufana samopodpisana (CSSMERR_TP_NOT_TRUSTED) przyjęta" 0 - tozsamosc_w_peku "Example Local Signing" lokalny
PRZYPADKI=$((PRZYPADKI + 1))
[ "$(cat "$ARGI")" = "find-identity -p codesigning" ] || zle "tozsamosc_w_peku lokalny: security wywołane z „$(cat "$ARGI")” — oczekiwane bez -v"
: > "$ARGI"
kod_rowny "tozsamosc_w_peku devid: niezaufana odrzucona (tylko -v)" 1 - tozsamosc_w_peku "Example Local Signing" devid
PRZYPADKI=$((PRZYPADKI + 1))
[ "$(cat "$ARGI")" = "find-identity -v -p codesigning" ] || zle "tozsamosc_w_peku devid: security wywołane z „$(cat "$ARGI")” — oczekiwane z -v (bez zmian względem WP3-07)"
kod_rowny "tozsamosc_w_peku devid: ważny Developer ID" 0 - tozsamosc_w_peku "$DEVID_TEST" devid
kod_rowny "tozsamosc_w_peku lokalny: ważna też przyjęta" 0 - tozsamosc_w_peku "$DEVID_TEST" lokalny
kod_rowny "tozsamosc_w_peku lokalny: sam przedrostek nazwy nie wystarcza" 1 - tozsamosc_w_peku "Ekranik Local" lokalny
kod_rowny "tozsamosc_w_peku lokalny: brak tożsamości" 1 - tozsamosc_w_peku "Inna Tożsamość" lokalny
export ATRAPA_BLAD=1
kod_rowny "tozsamosc_w_peku: security z błędem = brak" 1 - tozsamosc_w_peku "Example Local Signing" lokalny
unset ATRAPA_BLAD
kod_rowny "tozsamosc_w_peku: tryb adhoc to błąd użycia" 2 - tozsamosc_w_peku "Example Local Signing" adhoc
kod_rowny "tozsamosc_w_peku: pusta tożsamość to błąd użycia" 2 - tozsamosc_w_peku "" lokalny
MO_SECURITY=$MO_SECURITY_BYLO
# Strażnik: w make-app.sh zostaje jedno `find-identity -v` (warunki devid, WP3-07); lokalny idzie przez tozsamosc_w_peku.
PRZYPADKI=$((PRZYPADKI + 1))
N=$(grep -c 'find-identity -v' "$EKRANIK_ROOT/scripts/make-app.sh" || true)
[ "$N" = 1 ] || zle "make-app.sh: $N × „find-identity -v” — oczekiwane 1 (warunki devid); lokalny przez tozsamosc_w_peku"
info "$PRZYPADKI przypadków"

krok "Wynik"
if [ $BLEDY -eq 0 ]; then
  ok "test-plist: $PRZYPADKI cases, 0 errors"
  exit 0
fi
blad "test-plist: $PRZYPADKI cases, errors: $BLEDY"
exit 1
