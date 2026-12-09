#!/bin/bash
# Testy scripts/zbuduj.sh bez pęku kluczy, bez /Applications i bez sieci (WP-PAKIET C7): strażnik podpisu,
# --cel, alias --pkg, plan bez sterownika, wybór SDK macOS (atrapy xcode-select i xcrun w sztucznym korzeniu). Atrapy: codesign (MO_CODESIGN), lsof (MO_LSOF), nc (MO_NC), katalog
# domowy w katalogu tymczasowym (HOME). Prawdziwy /Applications i działająca aplikacja nie są czytane ani zmieniane.
#
# Użycie: scripts/test-zbuduj.sh        Kod wyjścia: 0 = wszystko zielone, 1 = co najmniej jeden błąd.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d -t modularos-test-zbuduj); trap 'rm -rf "$TMP"' EXIT
BLEDY=0; N=0
sprawdz() {  # opis, oczekiwany kod, faktyczny kod, [wzorzec w wyjściu], [plik wyjścia]
  N=$((N + 1))
  if [ "$2" != "$3" ]; then echo "FAIL  $1 (kod $3, oczekiwany $2)"; BLEDY=$((BLEDY + 1)); return; fi
  if [ -n "${4:-}" ] && ! grep -qF -- "$4" "$5"; then echo "FAIL  $1 (brak w wyjściu: $4)"; BLEDY=$((BLEDY + 1)); return; fi
  echo "ok    $1"
}

# Atrapy
mkdir -p "$TMP/bin" "$TMP/home/Applications"
cat > "$TMP/bin/codesign" <<'EOF'
#!/bin/bash
# atrapa: podpis zapisany w pliku <app>/.podpis (wiersz „Authority=…” albo „Signature=adhoc”)
app=${@: -1}
[ -f "$app/.podpis" ] || { echo "$app: code object is not signed at all" >&2; exit 1; }
cat "$app/.podpis" >&2
EOF
printf '#!/bin/bash\nexit 1\n' > "$TMP/bin/lsof"
printf '#!/bin/bash\nexit 1\n' > "$TMP/bin/nc"
chmod +x "$TMP/bin/"*
export MO_CODESIGN="$TMP/bin/codesign" MO_LSOF="$TMP/bin/lsof" MO_NC="$TMP/bin/nc" MO_PORT_TABLICY=47991

# ── lib-zbuduj.sh ─────────────────────────────────────────────────────────────────────────────────────────────────
(
  HOME="$TMP/home"
  source "$ROOT/scripts/lib-zbuduj.sh"
  [ "$(cel_instalacji /Applications)" = /Applications ] && [ "$(cel_instalacji /Applications/)" = /Applications ] \
    && [ "$(cel_instalacji '~/Applications')" = "$HOME/Applications" ] && [ "$(cel_instalacji "$HOME/Applications")" = "$HOME/Applications" ]
) ; sprawdz "cel_instalacji: /Applications i ~/Applications przyjęte" 0 $?
for zly in /tmp "$TMP/home/Desktop" /Applications/Utilities "$TMP/home/Applications/x" ""; do
  ( HOME="$TMP/home"; source "$ROOT/scripts/lib-zbuduj.sh"; cel_instalacji "$zly" >/dev/null ); sprawdz "cel_instalacji odmawia: „${zly}”" 2 $?
done

APP="$TMP/home/Applications/moduleONE.app"; mkdir -p "$APP"
echo "Authority=Example Local Signing" > "$APP/.podpis"
( source "$ROOT/scripts/lib-zbuduj.sh"; [ "$(autorytet_podpisu "$APP")" = "Example Local Signing" ] ); sprawdz "autorytet_podpisu czyta pierwszy Authority=" 0 $?
( source "$ROOT/scripts/lib-zbuduj.sh"; straznik_podpisu "$APP" "Example Local Signing" 0 ); sprawdz "strażnik: ten sam podpis przepuszcza" 0 $?
( source "$ROOT/scripts/lib-zbuduj.sh"; straznik_podpisu "$APP" "modularOS Local Signing" 0 ) 2> "$TMP/s.err"
sprawdz "strażnik: inny certyfikat odmawia (kod 3)" 3 $? "--tozsamosc \"Example Local Signing\"" "$TMP/s.err"
( source "$ROOT/scripts/lib-zbuduj.sh"; straznik_podpisu "$APP" "modularOS Local Signing" 1 ) 2>/dev/null; sprawdz "strażnik: --zmien-podpis przepuszcza" 0 $?
echo "Signature=adhoc" > "$APP/.podpis"
( source "$ROOT/scripts/lib-zbuduj.sh"; straznik_podpisu "$APP" "modularOS Local Signing" 0 ) 2> "$TMP/s.err"; sprawdz "strażnik: ad hoc to też inny podpis" 3 $? "»ad hoc«" "$TMP/s.err"
rm -f "$APP/.podpis"
( source "$ROOT/scripts/lib-zbuduj.sh"; straznik_podpisu "$APP" "modularOS Local Signing" 0 ) 2>/dev/null; sprawdz "strażnik: niepodpisana aplikacja odmawia" 3 $?
( source "$ROOT/scripts/lib-zbuduj.sh"; straznik_podpisu "$TMP/home/Applications/brak.app" "x" 0 ); sprawdz "strażnik: brak aplikacji przepuszcza" 0 $?
( source "$ROOT/scripts/lib-zbuduj.sh"; [ "$(port_tablicy "$APP")" = none ] ); sprawdz "port_tablicy: nikt nie słucha (atrapy)" 0 $?
printf '#!/bin/bash\nexit 0\n' > "$TMP/bin/nc"
( source "$ROOT/scripts/lib-zbuduj.sh"; case "$(port_tablicy "$APP")" in other*) exit 0 ;; *) exit 1 ;; esac ); sprawdz "port_tablicy: słucha ktoś niewidoczny dla lsof = other" 0 $?
printf '#!/bin/bash\nexit 1\n' > "$TMP/bin/nc"

( source "$ROOT/scripts/lib-zbuduj.sh"; ! gpg_sciezka_za_dluga /Users/alex/modularos/apps/macos ); sprawdz "gpg: krótka ścieżka repo zostaje z GPG" 0 $?
( source "$ROOT/scripts/lib-zbuduj.sh"; gpg_sciezka_za_dluga "/Users/alex/$(printf 'x%.0s' $(seq 1 70))/apps/macos" ); sprawdz "gpg: ścieżka gniazda > 103 znaków = bez GPG" 0 $?

# ── SDK macOS: mo_sdk_check (z enabler/bin/modularos-setup) na atrapach xcode-select i xcrun ───────────────────────
# Każdy sztuczny korzeń leży pod ścieżką ze spacją. Atrapy czytają katalog deweloperski i domyślne SDK z <korzeń>/stan.
CLT=/Library/Developer/CommandLineTools
korzen() {  # <nazwa> <katalog deweloperski> <wersja domyślnego SDK> → ścieżka korzenia z atrapami
  local r="$TMP/korzeń z spacją/$1"
  mkdir -p "$r/usr/bin" "$r/stan" "$r$2"
  printf '%s\n' "$2" > "$r/stan/dev"; printf '%s\n' "$3" > "$r/stan/wersja"
  cat > "$r/usr/bin/xcode-select" <<'ATRAPA'
#!/bin/bash
s="$(cd "$(dirname "$0")/../.." && pwd)/stan"
[ "$1" = -p ] && [ -s "$s/dev" ] && { cat "$s/dev"; exit 0; }
echo "xcode-select: error: unable to get active developer directory" >&2; exit 2
ATRAPA
  cat > "$r/usr/bin/xcrun" <<'ATRAPA'
#!/bin/bash
s="$(cd "$(dirname "$0")/../.." && pwd)/stan"; d=$(cat "$s/dev")
case "$*" in
  "--sdk macosx --show-sdk-version") cat "$s/wersja" ;;
  "--sdk macosx --show-sdk-path") echo "$d/SDKs/MacOSX.sdk" ;;
  "--find swiftc") echo "$d/usr/bin/swiftc" ;;
  *) exit 1 ;;
esac
ATRAPA
  chmod +x "$r/usr/bin/xcode-select" "$r/usr/bin/xcrun"
  printf '%s' "$r"
}
sdk() { mkdir -p "$1$CLT/SDKs/MacOSX$2.sdk"; echo '{}' > "$1$CLT/SDKs/MacOSX$2.sdk/SDKSettings.json"; }  # <korzeń> <wersja>
wybor() {  # <korzeń> → „kod decyzja|ścieżka|wersja|domyślne|powód”
  ( unset SDKROOT; source "$ROOT/scripts/lib-zbuduj.sh"; mo_sdk_check "$1"; k=$?
    echo "$k $SDK_DECISION|$SDK_PATH|$SDK_VERSION|$SDK_DEFAULT|$SDK_WHY" )
}
porownaj() {  # opis, oczekiwane, faktyczne
  N=$((N + 1))
  if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1"; echo "      oczekiwane: $2"; echo "      jest:       $3"; BLEDY=$((BLEDY + 1)); fi
}
K26=$(korzen clt26 "$CLT" 26.5); sdk "$K26" 26.5; sdk "$K26" 15.4
porownaj "SDK: Command Line Tools 26 → bez zmian" "0 keep|||26.5|below-27" "$(wybor "$K26")"
# CLT 27 z kilkoma SDK 26.x i z wpisami, które tylko udają SDK (wyższe numery): wygrywa prawdziwe 26.10
K27=$(korzen clt27 "$CLT" 27.2); for v in 27.2 26.2 26.9 26.10 15.4; do sdk "$K27" "$v"; done
ln -s MacOSX26.2.sdk "$K27$CLT/SDKs/MacOSX26.sdk"; ln -s MacOSX27.2.sdk "$K27$CLT/SDKs/MacOSX.sdk"
mkfifo "$K27$CLT/SDKs/MacOSX26.99.sdk"                                   # potok nazwany zamiast katalogu
ln -s "$TMP/nie-ma" "$K27$CLT/SDKs/MacOSX26.98.sdk"                       # wiszące dowiązanie
mkdir -p "$K27$CLT/SDKs/MacOSX26.97.sdk"                                   # katalog bez SDKSettings.json
mkdir -p "$K27$CLT/SDKs/MacOSX26.96.sdk"; mkfifo "$K27$CLT/SDKs/MacOSX26.96.sdk/SDKSettings.json"
mkdir -p "$K27$CLT/SDKs/MacOSX26.x.sdk"; echo '{}' > "$K27$CLT/SDKs/MacOSX26.x.sdk/SDKSettings.json"
mkdir -p "$K27$CLT/usr/lib/swift/host/plugins"; : > "$K27$CLT/usr/lib/swift/host/plugins/libObservationMacros.dylib"
porownaj "SDK: CLT 27 bez SwiftUIMacros → najnowsze prawdziwe SDK 26.x" "0 older|$K27$CLT/SDKs/MacOSX26.10.sdk|26.10|27.2|" "$(wybor "$K27")"
KB=$(korzen bez26 "$CLT" 27.2); sdk "$KB" 27.2; sdk "$KB" 15.4; ln -s MacOSX27.2.sdk "$KB$CLT/SDKs/MacOSX.sdk"
mkfifo "$KB$CLT/SDKs/MacOSX26.5.sdk"
porownaj "SDK: CLT 27 bez starszego SDK → none, kod 4" "4 none|||27.2|" "$(wybor "$KB")"
KM=$(korzen makra "$CLT" 27.2); sdk "$KM" 27.2; sdk "$KM" 26.5
mkdir -p "$KM$CLT/usr/lib/swift/host/plugins"; : > "$KM$CLT/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"
porownaj "SDK: CLT 27 z wtyczką SwiftUIMacros → bez zmian" "0 keep|||27.2|macros" "$(wybor "$KM")"
KX=$(korzen xcode "/Applications/Xcode 27.app/Contents/Developer" 27.2); mkdir -p "$KX/Applications/Xcode 27.app/Contents/Developer/Platforms/MacOSX.platform"
porownaj "SDK: pełny Xcode (ścieżka ze spacją) → bez zmian" "0 keep|||27.2|xcode" "$(wybor "$KX")"
REKA="$TMP/moje SDK/MacOSX27.2.sdk"; mkdir -p "$REKA"
porownaj "SDK: ręczne SDKROOT ma pierwszeństwo" "0 manual|$REKA|||" \
  "$( ( source "$ROOT/scripts/lib-zbuduj.sh"; SDKROOT="$REKA" mo_sdk_check "$KB"; echo "$? $SDK_DECISION|$SDK_PATH|$SDK_VERSION|$SDK_DEFAULT|$SDK_WHY" ) )"
KP=$(korzen puste "$CLT" 27.2); rm -f "$KP/usr/bin/xcrun"
porownaj "SDK: bez xcrun → bez zmian (inne sprawdzenia mówią o braku narzędzi)" "0 keep||||no-tools" "$(wybor "$KP")"

# ── zbuduj.sh: argumenty (przed narzędziami) ─────────────────────────────────────────────────────────────────────
HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --cel /tmp --sprawdz > "$TMP/o" 2>&1; sprawdz "zbuduj.sh --cel /tmp odmawia (kod 2)" 2 $? "only from /Applications or ~/Applications" "$TMP/o"
HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --pkg "$TMP/nie-ma.pkg" --sprawdz > "$TMP/o" 2>&1; sprawdz "zbuduj.sh --pkg (alias) sprawdza plik" 2 $? "no such file" "$TMP/o"
HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --sterownik "$TMP/nie-ma.pkg" --sprawdz > "$TMP/o" 2>&1; sprawdz "zbuduj.sh --sterownik sprawdza plik" 2 $? "no such file" "$TMP/o"
HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --tozsamosc - --sprawdz > "$TMP/o" 2>&1; sprawdz "zbuduj.sh --tozsamosc - odmawia" 2 $?
HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --nieznana > "$TMP/o" 2>&1; sprawdz "zbuduj.sh nieznana opcja (kod 2)" 2 $?

# ── D-9: brak narzędzia odsyła do start.sh; podsumowanie mówi o oknie Setup ─────────────────────────────────────────
if [ ! -x /usr/bin/node ] && [ ! -x /bin/node ]; then
  HOME="$TMP/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin "$ROOT/scripts/zbuduj.sh" --sprawdz > "$TMP/o" 2>&1
  sprawdz "brak Node w PATH: odmowa ze zdaniem o start.sh (kod 1)" 1 $? "start.sh installs whatever is missing" "$TMP/o"
  ! grep -qF "== 2." "$TMP/o"; sprawdz "brak Node: nic poza sprawdzeniem narzędzi" 0 $?
else
  echo "pominięte: brak Node (node leży w /usr/bin)"
fi
grep -qF 'ok "Smoke tests: PASS. Unit tests: not run (use --testy)."' "$ROOT/scripts/zbuduj.sh"; sprawdz "zbuduj.sh mówi, które testy poszły (bez --testy: jednostkowe nie)" 0 $?
grep -qF 'MAKE_ARGS+=(--bez-testow-demona)' "$ROOT/scripts/zbuduj.sh"; sprawdz "zbuduj.sh bez --testy przekazuje make-app.sh --bez-testow-demona" 0 $?
( b=""; n=""; eval "$(sed -n '/^podsumowanie() {/,/^}/p' "$ROOT/scripts/zbuduj.sh")"; podsumowanie /Applications/moduleONE.app ) > "$TMP/o" 2>&1
sprawdz "podsumowanie: pierwszy ekran Connect your agents" 0 $? "Connect your agents" "$TMP/o"
grep -qF "menu bar icon › Set Up…" "$TMP/o"; sprawdz "podsumowanie: dodatek Obsidian w Set Up…" 0 $?
! grep -qF "zainstaluj-wtyczke.sh" "$TMP/o"; sprawdz "podsumowanie: bez ręcznej wtyczki" 0 $?
[ "$(grep -c . "$TMP/o")" = 4 ]; sprawdz "podsumowanie: cztery wiersze" 0 $?
( b=""; n=""; ok() { echo "  OK  $1"; }; eval "$(sed -n '/^podsumowanie() {/,/^}/p' "$ROOT/scripts/zbuduj.sh")"
  MO_ZBUDUJ_CICHO=1 podsumowanie /Applications/moduleONE.app ) > "$TMP/o" 2>&1
[ "$(grep -c . "$TMP/o")" = 1 ] && ! grep -qF "Connect your agents" "$TMP/o"
sprawdz "podsumowanie z instalatora (MO_ZBUDUJ_CICHO=1): jeden wiersz, bez drugiego zakończenia" 0 $?

# ── zbuduj.sh --sprawdz: plan (na macOS z narzędziami; bez zmian w systemie) ────────────────────────────────────────
if [ "$(uname -s)" = Darwin ] && command -v swift >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
  HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --sprawdz > "$TMP/o" 2>&1; sprawdz "plan domyślny: bez sterownika" 0 $? "--bez-sterownika" "$TMP/o"
  grep -qF "module driver: no" "$TMP/o"; sprawdz "plan domyślny mówi „module driver: no”" 0 $?
  grep -qF -- "--bez-testow-demona" "$TMP/o" && grep -qF "smoke tests S1–S4 only (unit tests: add --testy)" "$TMP/o"
  sprawdz "plan domyślny: tylko testy dymne, make-app z --bez-testow-demona" 0 $?
  HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --sprawdz --testy > "$TMP/o" 2>&1; sprawdz "plan z --testy" 0 $? "full unit test suite (--testy)" "$TMP/o"
  ! grep -qF -- "--bez-testow-demona" "$TMP/o"; sprawdz "plan z --testy: make-app bez --bez-testow-demona" 0 $?
  : > "$TMP/atrapa.pkg"
  HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --pkg "$TMP/atrapa.pkg" --sprawdz > "$TMP/o" 2>&1; sprawdz "plan z --pkg: ze sterownikiem" 0 $? "module driver: yes" "$TMP/o"
  ! grep -qF -- "make-app.sh --podpis lokalny \"modularOS Local Signing\" --buduj-demona --bez-sterownika" "$TMP/o"; sprawdz "plan z --pkg: make-app bez --bez-sterownika" 0 $?
  echo "Authority=Example Local Signing" > "$APP/.podpis"
  HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --sprawdz --instaluj --cel '~/Applications' > "$TMP/o" 2>&1
  sprawdz "--instaluj na aplikację z innym podpisem: odmowa przed budową (kod 3)" 3 $? "Replacing it with »modularOS Local Signing«" "$TMP/o"
  HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --sprawdz --instaluj --cel '~/Applications' --tozsamosc "Example Local Signing" > "$TMP/o" 2>&1
  sprawdz "--instaluj z tą samą tożsamością: plan" 0 $? "copy to $TMP/home/Applications/moduleONE.app" "$TMP/o"
  HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --sprawdz --instaluj --cel '~/Applications' --zmien-podpis > "$TMP/o" 2>&1
  sprawdz "--instaluj --zmien-podpis: plan mimo innego podpisu" 0 $? "--zmien-podpis" "$TMP/o"
  # Prawdziwy zbuduj.sh na atrapach SDK (MO_SDK_ROOT): wybór SDK przed budową, odmowa kodem 4, ręczne SDKROOT
  env -u SDKROOT HOME="$TMP/home" MO_SDK_ROOT="$K27" "$ROOT/scripts/zbuduj.sh" --sprawdz > "$TMP/o" 2>&1
  sprawdz "zbuduj.sh, CLT 27 z SDK 26.10: jedno zdanie o wybranym SDK" 0 $? "so this build uses $K27$CLT/SDKs/MacOSX26.10.sdk" "$TMP/o"
  grep -qF "macOS SDK: SDKROOT=$K27$CLT/SDKs/MacOSX26.10.sdk" "$TMP/o"; sprawdz "zbuduj.sh, CLT 27 z SDK 26.10: plan buduje z SDKROOT" 0 $?
  env -u SDKROOT HOME="$TMP/home" MO_SDK_ROOT="$KB" "$ROOT/scripts/zbuduj.sh" --sprawdz > "$TMP/o" 2>&1
  sprawdz "zbuduj.sh, CLT 27 bez SDK 26: kod 4 i co zainstalować" 4 $? "Install Xcode from the App Store, or Command Line Tools for Xcode 26 from developer.apple.com/download/all, then run this again." "$TMP/o"
  ! grep -qF "== Plan" "$TMP/o"; sprawdz "zbuduj.sh, CLT 27 bez SDK 26: koniec przed planem i budową" 0 $?
  env SDKROOT="$REKA" HOME="$TMP/home" MO_SDK_ROOT="$KB" "$ROOT/scripts/zbuduj.sh" --sprawdz > "$TMP/o" 2>&1
  sprawdz "zbuduj.sh, ręczne SDKROOT przy CLT 27: użyte tak, jak jest" 0 $? "macOS SDK: SDKROOT=$REKA" "$TMP/o"
  grep -qF "unset SDKROOT" "$TMP/o"; sprawdz "zbuduj.sh, ręczne SDKROOT 27 przy CLT 27: ostrzeżenie" 0 $?
  env -u SDKROOT HOME="$TMP/home" MO_SDK_ROOT="$KX" "$ROOT/scripts/zbuduj.sh" --sprawdz > "$TMP/o" 2>&1
  sprawdz "zbuduj.sh, pełny Xcode: domyślne SDK bez zmian" 0 $? "macOS SDK: the default one (27.2)" "$TMP/o"
else
  echo "pominięte: plan --sprawdz (wymaga macOS z swift i node)"
fi

# ── Budowa ze źródeł podpisana Developer ID (atrapy: codesign z magazynem podpisów, security) ──────────────────────
# Atrapa codesign: podpis każdej ścieżki w $TMP/podpisy/<ścieżka z / → _>; --sign zapisuje go jak codesign (Authority,
# TeamIdentifier z nawiasu, hardened runtime, Identifier, DR z Team ID) i dopisuje ścieżkę do $TMP/podpisy.log.
mkdir -p "$TMP/podpisy"
cat > "$TMP/bin/codesign-devid" <<EOF
#!/bin/bash
M="$TMP/podpisy"
EOF
cat >> "$TMP/bin/codesign-devid" <<'EOF'
cel=${@: -1}; plik="$M/$(printf '%s' "${cel%/}" | tr '/' '_')"
id=""; ident=""; r=""; v=0
while [ $# -gt 1 ]; do case "$1" in --sign) id=$2; shift ;; --identifier) ident=$2; shift ;; -R) r=$2; shift ;; --verify) v=1 ;; esac; shift; done
if [ -n "$id" ]; then
  [ -f "$M/pada" ] && exit 1
  z=${id##*(}; z=${z%)}; ident=${ident:-com.example.$(basename "$cel")}
  printf 'Identifier=%s\nCodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1\nAuthority=%s\nTeamIdentifier=%s\ndesignated => identifier "%s" and anchor apple generic and certificate leaf[subject.OU] = %s\n' \
    "$ident" "$id" "$z" "$ident" "$z" > "$plik"
  echo "${cel%/}" >> "$M.log"; exit 0
fi
[ -f "$plik" ] || { echo "$cel: code object is not signed at all" >&2; exit 1; }
# --verify -R "=<wymaganie>": spełnione, gdy to DR z magazynu i nie ma znacznika <plik>.nie-spelnia (ten sam tekst DR,
# ale certyfikat, który go kryptograficznie nie spełnia)
if [ $v = 1 ]; then
  [ -n "$r" ] || exit 0
  case "$r" in =*) ;; *) exit 1 ;; esac
  [ ! -f "$plik.nie-spelnia" ] && [ "${r#=}" = "$(sed -n 's/^designated => //p' "$plik" | head -1)" ] || exit 3
  echo "-R ${cel%/}" >> "$M.log"; exit 0
fi
cat "$plik" >&2
EOF
cat > "$TMP/bin/security-devid" <<'EOF'
#!/bin/bash
echo '  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Developer ID Application: Nora (ABCDE12345)"'
echo '     1 valid identities found'
EOF
chmod +x "$TMP/bin/"*
DEV="Developer ID Application: Nora (ABCDE12345)"
podpisz() { MO_CODESIGN="$TMP/bin/codesign-devid" "$TMP/bin/codesign-devid" --force --sign "$2" ${3:+--identifier "$3"} "$1"; }
bundel() {  # <app> [<BUILDINFO>]: atrapa bundla z pięcioma poziomami kodu
  local a=$1 fw="$1/Contents/Frameworks/Sparkle.framework" bi=${2:-}
  [ -n "$bi" ] || bi='{"moduleONECommit":"aaaaaaaaaaaa"}'
  rm -rf "$a"; mkdir -p "$fw/Versions/B/Updater.app" "$a/Contents/Helpers" "$a/Contents/MacOS" "$a/Contents/Resources"
  : > "$fw/Versions/B/Autoupdate"; : > "$a/Contents/Helpers/node"
  printf '%s' "$bi" > "$a/Contents/Resources/BUILDINFO.json"
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>SUPublicEDKey</key><string>SET-KEY-FROM-generate_keys</string></dict></plist>' > "$a/Contents/Info.plist"
}
ENT="$ROOT/apps/macos/entitlements"
lib() { ( export MO_CODESIGN="$TMP/bin/codesign-devid"; source "$ROOT/scripts/lib-zbuduj.sh"; "$@" ); }
NOWA="$TMP/dist/moduleONE.app"

[ "$(lib zespol_developer_id "$DEV")" = ABCDE12345 ]; sprawdz "Developer ID: Team ID z nazwy tożsamości" 0 $?
for zly in "Developer ID Application: Nora" "Developer ID Application: Nora (abcde12345)" "Nora Local Signing" "Developer ID Application: Nora (ABCDE12345) x"; do
  lib zespol_developer_id "$zly" >/dev/null; sprawdz "Developer ID: zły kształt odrzucony: „${zly}”" 1 $?
done

# Przepodpisanie od środka i sprawdzenie
bundel "$NOWA"; : > "$TMP/podpisy.log"
lib przepodpisz_developer_id "$NOWA" "$DEV" "$ENT/moduleONE.dev.entitlements" "$ENT/node.entitlements"; sprawdz "przepodpisanie Developer ID" 0 $?
F="$NOWA/Contents/Frameworks/Sparkle.framework"
[ "$(cat "$TMP/podpisy.log")" = "$(printf '%s\n' "$F/Versions/B/Autoupdate" "$F/Versions/B/Updater.app" "$F" "$NOWA/Contents/Helpers/node" "$NOWA")" ]
sprawdz "przepodpisanie od środka: Autoupdate, Updater.app, Sparkle.framework, node, aplikacja" 0 $?
lib sprawdz_budowe_developer_id "$NOWA" "$DEV" ABCDE12345 2> "$TMP/s.err"; sprawdz "budowa z Developer ID przechodzi sprawdzenie" 0 $?
lib sprawdz_budowe_developer_id "$NOWA" "$DEV" ZZZZZZZZZZ 2> "$TMP/s.err"; sprawdz "sprawdzenie: inny Team ID odmawia" 1 $? "TeamIdentifier ≠ ZZZZZZZZZZ" "$TMP/s.err"
podpisz "$F/Versions/B/Updater.app" "Developer ID Application: Sam (QQQQQQQQQQ)"
lib sprawdz_budowe_developer_id "$NOWA" "$DEV" ABCDE12345 2> "$TMP/s.err"; sprawdz "sprawdzenie: jeden poziom inną tożsamością odmawia" 1 $? "Updater.app: not signed by" "$TMP/s.err"
bundel "$NOWA" '{"moduleONECommit":"aaaaaaaaaaaa","exportTree":"0123456789012345678901234567890123456789","firstRunReady":true}'
lib przepodpisz_developer_id "$NOWA" "$DEV" "$ENT/moduleONE.dev.entitlements" "$ENT/node.entitlements"
lib sprawdz_budowe_developer_id "$NOWA" "$DEV" ABCDE12345 2> "$TMP/s.err"; sprawdz "sprawdzenie: znaczniki gotowej aplikacji odmawiają" 1 $? "ready-app markers" "$TMP/s.err"
bundel "$NOWA"; plutil -replace SUPublicEDKey -string "$(printf '%032d' 0 | base64)" "$NOWA/Contents/Info.plist"
lib przepodpisz_developer_id "$NOWA" "$DEV" "$ENT/moduleONE.dev.entitlements" "$ENT/node.entitlements"
lib sprawdz_budowe_developer_id "$NOWA" "$DEV" ABCDE12345 2> "$TMP/s.err"; sprawdz "sprawdzenie: prawdziwy klucz Sparkle odmawia" 1 $? "SUPublicEDKey" "$TMP/s.err"
bundel "$NOWA"; touch "$TMP/podpisy/pada"
lib przepodpisz_developer_id "$NOWA" "$DEV" "$ENT/moduleONE.dev.entitlements" "$ENT/node.entitlements" 2>/dev/null; sprawdz "przepodpisanie: błąd codesign = kod 1" 1 $?
rm -f "$TMP/podpisy/pada"

# Strażnik i DR przed instalacją
ZAINST="$TMP/home/Applications/moduleONE.app"
bundel "$ZAINST"; podpisz "$ZAINST" "$DEV" com.receptionos.moduleone
lib straznik_developer_id "$ZAINST" "$DEV" ABCDE12345 0; sprawdz "strażnik Developer ID: ta sama tożsamość i Team ID przepuszcza" 0 $?
lib straznik_developer_id "$ZAINST" "$DEV" ZZZZZZZZZZ 0 2>/dev/null; sprawdz "strażnik Developer ID: inny Team ID odmawia" 3 $?
bundel "$ZAINST"; echo "Authority=Example Local Signing" > "$TMP/podpisy/$(printf '%s' "$ZAINST" | tr '/' '_')"
lib straznik_developer_id "$ZAINST" "$DEV" ABCDE12345 0 2>/dev/null; sprawdz "strażnik Developer ID: kopia z tożsamością lokalną bez --zmien-podpis odmawia" 3 $?
lib straznik_developer_id "$ZAINST" "$DEV" ABCDE12345 1 2>/dev/null; sprawdz "strażnik Developer ID: przestawienie z tożsamości lokalnej z --zmien-podpis" 0 $?
lib dr_jak_zainstalowana "$NOWA" "$ZAINST" "$DEV"; sprawdz "DR: kopia z tożsamością lokalną (pierwsze przestawienie) nie jest porównywana" 0 $?
bundel "$ZAINST" '{"moduleONECommit":"aaaaaaaaaaaa","firstRunReady":true}'; podpisz "$ZAINST" "$DEV" com.receptionos.moduleone
lib straznik_developer_id "$ZAINST" "$DEV" ABCDE12345 1 2> "$TMP/s.err"; sprawdz "strażnik Developer ID: gotowej aplikacji z .dmg nigdy (także z --zmien-podpis)" 3 $? "downloadable modularOS app" "$TMP/s.err"
bundel "$ZAINST"; podpisz "$ZAINST" "$DEV" com.receptionos.moduleone
bundel "$NOWA"; lib przepodpisz_developer_id "$NOWA" "$DEV" "$ENT/moduleONE.dev.entitlements" "$ENT/node.entitlements"
: > "$TMP/podpisy.log"
lib dr_jak_zainstalowana "$NOWA" "$ZAINST" "$DEV"; sprawdz "DR: nowa = zainstalowana przepuszcza" 0 $?
grep -qx -- "-R $NOWA" "$TMP/podpisy.log"; sprawdz "DR: nowa sprawdzona przez codesign -R wobec DR zainstalowanej" 0 $?
: > "$TMP/podpisy/$(printf '%s' "$NOWA" | tr '/' '_').nie-spelnia"
lib dr_jak_zainstalowana "$NOWA" "$ZAINST" "$DEV" 2> "$TMP/s.err"; sprawdz "DR: ten sam tekst, ale codesign -R nie spełnione = odmowa" 3 $? "codesign -R" "$TMP/s.err"
rm -f "$TMP/podpisy/$(printf '%s' "$NOWA" | tr '/' '_').nie-spelnia"
podpisz "$ZAINST" "$DEV" com.receptionos.moduleone.inny
lib dr_jak_zainstalowana "$NOWA" "$ZAINST" "$DEV" 2> "$TMP/s.err"; sprawdz "DR: inny niż zainstalowanej odmawia" 3 $? "would forget its permissions" "$TMP/s.err"

# Tożsamość lokalna przy przestawieniu: zapis w katalogu stanu aktualizatora (aktualizuj.sh --przywroc czyta go)
STAN_T="$TMP/home/Library/Application Support/modularOS/update"
PZ="$STAN_T/developer-id-poprzednia"
bundel "$ZAINST"; echo "Authority=Example Local Signing" > "$TMP/podpisy/$(printf '%s' "$ZAINST" | tr '/' '_')"
lib zapisz_poprzednia_tozsamosc "$STAN_T" "$ZAINST"; sprawdz "zapis tożsamości lokalnej przy przestawieniu" 0 $?
[ "$(cat "$PZ")" = "Example Local Signing" ] && [ "$(stat -f %Lp "$PZ")" = 600 ] && [ "$(stat -f %Lp "$STAN_T")" = 700 ]
sprawdz "zapis: dokładna tożsamość, plik 0600, katalog stanu 0700" 0 $?
podpisz "$ZAINST" "$DEV" com.receptionos.moduleone
lib zapisz_poprzednia_tozsamosc "$STAN_T" "$ZAINST"; sprawdz "zapis: kopia już z Developer ID nic nie zmienia (kod 1)" 1 $?
[ "$(cat "$PZ")" = "Example Local Signing" ]; sprawdz "zapis: wcześniejsza tożsamość lokalna zostaje" 0 $?
echo "Signature=adhoc" > "$TMP/podpisy/$(printf '%s' "$ZAINST" | tr '/' '_')"
lib zapisz_poprzednia_tozsamosc "$STAN_T" "$ZAINST"; sprawdz "zapis: ad hoc nic nie zapisuje (kod 1)" 1 $?
printf 'Authority=Sam Local Signing\nTeamIdentifier=QQQQQQQQQQ\n' > "$TMP/podpisy/$(printf '%s' "$ZAINST" | tr '/' '_')"
lib zapisz_poprzednia_tozsamosc "$STAN_T" "$ZAINST"; sprawdz "zapis: tożsamość z Team ID nic nie zapisuje (kod 1)" 1 $?
echo "Authority=Sam Local Signing" > "$TMP/podpisy/$(printf '%s' "$ZAINST" | tr '/' '_')"
chmod 666 "$PZ"
lib zapisz_poprzednia_tozsamosc "$STAN_T" "$ZAINST"; sprawdz "zapis: istniejący plik zapisywalny dla innych = odmowa (kod 2)" 2 $?
chmod 600 "$PZ"; chmod 770 "$STAN_T"
lib zapisz_poprzednia_tozsamosc "$STAN_T" "$ZAINST"; [ $? = 0 ] && [ "$(stat -f %Lp "$STAN_T")" = 700 ] && [ "$(cat "$PZ")" = "Sam Local Signing" ]
sprawdz "zapis: katalog stanu przywrócony do 0700, nowa tożsamość lokalna zapisana" 0 $?
mv "$PZ" "$TMP/pz-cel"; ln -s "$TMP/pz-cel" "$PZ"
lib zapisz_poprzednia_tozsamosc "$STAN_T" "$ZAINST"; sprawdz "zapis: plik będący linkiem = odmowa (kod 2)" 2 $?
unlink "$PZ"
grep -qF 'zapisz_poprzednia_tozsamosc "$STAN_AKT" "$CEL_APP" || ZP=$?' "$ROOT/scripts/zbuduj.sh"
sprawdz "zbuduj.sh --instaluj z Developer ID zapisuje tożsamość lokalną przed podmianą" 0 $?

# zbuduj.sh z Developer ID
HOME="$TMP/home" "$ROOT/scripts/zbuduj.sh" --tozsamosc "Developer ID Application: Nora" --sprawdz > "$TMP/o" 2>&1
sprawdz "zbuduj.sh: Developer ID bez Team ID odmawia (kod 2)" 2 $? "exact Developer ID" "$TMP/o"
grep -qF 'przepodpisz_developer_id "$APP" "$DEVID" "$APP_DIR/entitlements/moduleONE.dev.entitlements" "$APP_DIR/entitlements/node.entitlements"' "$ROOT/scripts/zbuduj.sh" \
  && grep -qF 'sprawdz_budowe_developer_id "$APP" "$DEVID" "$TEAM"' "$ROOT/scripts/zbuduj.sh" && grep -qF 'dr_jak_zainstalowana "$APP" "$CEL_APP" "$DEVID" || exit 3' "$ROOT/scripts/zbuduj.sh"
sprawdz "zbuduj.sh z Developer ID: przepodpisanie, sprawdzenie i DR przed instalacją" 0 $?
if [ "$(uname -s)" = Darwin ] && command -v swift >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
  zb() { HOME="$TMP/home" MO_CODESIGN="$TMP/bin/codesign-devid" MO_SECURITY="$TMP/bin/security-devid" "$ROOT/scripts/zbuduj.sh" "$@" > "$TMP/o" 2>&1; }
  zb --tozsamosc "Developer ID Application: Sam (QQQQQQQQQQ)" --sprawdz
  sprawdz "zbuduj.sh: Developer ID spoza pęku odmawia" 1 $? "is not a valid signing identity" "$TMP/o"
  rm -rf "$ZAINST"; zb --tozsamosc "$DEV" --sprawdz
  sprawdz "zbuduj.sh --sprawdz z Developer ID: plan z przepodpisaniem" 0 $? "5b. sign again with \"$DEV\"" "$TMP/o"
  grep -qF -- "make-app.sh --podpis lokalny \"modularOS Local Signing\"" "$TMP/o"; sprawdz "plan z Developer ID: najpierw budowa lokalna jak dotąd" 0 $?
  bundel "$ZAINST" '{"moduleONECommit":"aaaaaaaaaaaa","exportTree":"0123456789012345678901234567890123456789"}'; podpisz "$ZAINST" "$DEV" com.receptionos.moduleone
  zb --tozsamosc "$DEV" --sprawdz --instaluj --cel '~/Applications' --zmien-podpis
  sprawdz "zbuduj.sh --instaluj z Developer ID na gotową aplikację z .dmg: odmowa (kod 3)" 3 $? "downloadable modularOS app" "$TMP/o"
  bundel "$ZAINST"; echo "Authority=Example Local Signing" > "$TMP/podpisy/$(printf '%s' "$ZAINST" | tr '/' '_')"
  zb --tozsamosc "$DEV" --sprawdz --instaluj --cel '~/Applications'
  sprawdz "zbuduj.sh --instaluj z Developer ID na kopię lokalną bez --zmien-podpis: odmowa (kod 3)" 3 $?
  zb --tozsamosc "$DEV" --sprawdz --instaluj --cel '~/Applications' --zmien-podpis
  sprawdz "zbuduj.sh --instaluj --zmien-podpis z Developer ID: plan przestawienia" 0 $? "copy to $ZAINST" "$TMP/o"
else
  echo "pominięte: plan --sprawdz z Developer ID (wymaga macOS z swift i node)"
fi

echo
echo "test-zbuduj.sh: $N sprawdzeń, błędów: $BLEDY"
[ $BLEDY = 0 ]
