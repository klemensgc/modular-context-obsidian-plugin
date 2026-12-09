#!/bin/bash
# Buduje Ekranik.app do build/Ekranik.app z pakietu SwiftPM (Package.swift, produkt moduleONE). Kompiluje wyłącznie
# `swift build` (K0-06); skrypt tylko składa z gotowej binarki dzisiejszy bundel Ekranika (Resources/Info.plist,
# identyfikator com.modular-context.ekranik) i go podpisuje — dla scripts/install.sh,
# dopóki moduleONE.app nie składa scripts/make-app.sh (WP3). Wystarczą narzędzia CLT (xcode-select --install).
#
# Użycie: scripts/build.sh [--szybko] [--wyjscie <katalog>]
#   --szybko             tylko procesor tego Maca (szybciej, do codziennej pracy; paczka testowa wymaga pełnego buildu)
#   --wyjscie <katalog>  gdzie złożyć aplikację (domyślnie build/ w repo)
#
# Podpis: domyślnie „ad hoc” (bez certyfikatu). Z EKRANIK_SIGN_ID="Ekranik Local Signing" (albo inną nazwą
# certyfikatu z pęku kluczy) podpis tą tożsamością — wtedy zgody macOS przeżywają przebudowę, bo macOS wiąże je z podpisem.
set -euo pipefail
source "$(dirname "$0")/wspolne.sh"
# Wersja z VERSION i BUILDNUMBER przez ustaw_pola_plist (K0-05c, D4 §10.6) — ta sama co w moduleONE.app z make-app.sh.
source "$(dirname "$0")/lib-app.sh"

SZYBKO=0
OUT="$EKRANIK_ROOT/build"
while [ $# -gt 0 ]; do
  case "$1" in
    --szybko) SZYBKO=1 ;;
    --wyjscie) OUT="${2:?po --wyjscie podaj katalog}"; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) koniec "Unknown option: $1 (help: scripts/build.sh --help)" ;;
  esac
  shift
done

PLIST="$EKRANIK_ROOT/Resources/Info.plist"
APP="$OUT/Ekranik.app"
PB=/usr/libexec/PlistBuddy
# Package.swift linkuje Sparkle tylko, gdy jest ten katalog (K0-05a); wtedy framework jedzie też do bundla.
SPARKLE="$EKRANIK_ROOT/vendor/Sparkle-2.10.1/Sparkle.framework"

krok "Tools"
command -v swift >/dev/null 2>&1 || koniec "Swift is missing. Install the Xcode tools: xcode-select --install"
ok "$(swift --version 2>/dev/null | grep -m1 -i 'swift version' || echo swift)"
[ -f "$EKRANIK_ROOT/Package.swift" ] || koniec "Missing $EKRANIK_ROOT/Package.swift"
/usr/bin/plutil -lint -s "$PLIST" || koniec "Resources/Info.plist is broken"
WERSJA=$(wersja_repo) || koniec "VERSION is invalid (X.Y.Z or X.Y.Z-beta.N)"
NUMER_BUDOWY=$(numer_budowy_repo) || koniec "BUILDNUMBER is invalid (1–999)"
if [ $SZYBKO = 1 ]; then ARCHS=$(uname -m); else ARCHS="arm64 x86_64"; fi
if [ -d "$SPARKLE" ]; then Z_SPARKLE=1; else Z_SPARKLE=0; fi

# Ten sam `swift build`, którego używa make-app.sh (K0-06), raz na procesor. --manifest-cache none: SwiftPM pamięta
# wynik Package.swift (także po rm -rf .build), a ten zależy od obecności vendor/Sparkle.
kompiluj() {
  local a
  for a in $ARCHS; do
    info "swift build -c release --arch $a --product moduleONE"
    ( cd "$EKRANIK_ROOT" && swift build --manifest-cache none -c release --arch "$a" --product moduleONE ) \
      || koniec "swift build ($a) failed"
  done
}
binarka() { echo "$(cd "$EKRANIK_ROOT" && swift build -c release --arch "$1" --show-bin-path)/moduleONE"; }
# Każda binarka linkuje Sparkle wtedy i tylko wtedy, gdy jest vendor/ (inaczej plan budowy z poprzedniego stanu).
zgodna_ze_sparkle() {
  local a l L
  for a in $ARCHS; do
    l=0; L=$(otool -L "$(binarka "$a")"); grep -q '@rpath/Sparkle\.framework/' <<<"$L" && l=1
    [ $l = $Z_SPARKLE ] || return 1
  done
}

krok "Compiling $WERSJA (architectures: $ARCHS, Sparkle: $([ $Z_SPARKLE = 1 ] && echo yes || echo no))"
kompiluj
if ! zgodna_ze_sparkle; then
  uwaga "The build plan remembers another vendor/Sparkle state: cleaning .build and compiling from scratch"
  rm -rf "$EKRANIK_ROOT/.build"
  kompiluj
  zgodna_ze_sparkle || koniec "The binary still does not match vendor/Sparkle (check Package.swift)"
fi
# Najstarszy obsługiwany macOS bierzemy z binarki (Package.swift: platforms), żeby plik i kompilator mówiły to samo.
KOMENDY=$(otool -l "$(binarka "${ARCHS%% *}")")
MIN=$(awk '$1 == "minos" { print $2; exit }' <<<"$KOMENDY")
[ -n "$MIN" ] || koniec "Could not read the minimum macOS version from the binary"
ok "compiled (macOS $MIN+)"

krok "Assembling the app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
BINS=()
for a in $ARCHS; do BINS+=("$(binarka "$a")"); done
if [ ${#BINS[@]} -gt 1 ]; then
  xcrun lipo -create -output "$APP/Contents/MacOS/Ekranik" "${BINS[@]}"
else
  cp "${BINS[0]}" "$APP/Contents/MacOS/Ekranik"
fi
cp "$PLIST" "$APP/Contents/Info.plist"
"$PB" -c "Set :LSMinimumSystemVersion $MIN" "$APP/Contents/Info.plist"
if [ $Z_SPARKLE = 1 ]; then
  mkdir -p "$APP/Contents/Frameworks"
  /usr/bin/ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
  info "Sparkle.framework in Contents/Frameworks (the binary links it)"
fi
# Wersje z VERSION i BUILDNUMBER (CFBundleVersion X.Y.Z.N), bez zmiany tożsamości: Ekranik.app zostaje Ekranikiem
# (identyfikator, nazwa i plik wykonywalny z szablonu, K0-05c). W EkranikCommit opis commita: z działającej aplikacji
# (Info.plist w ~/Applications) od razu widać, z którego kodu jest.
ustaw_pola_plist "$APP/Contents/Info.plist" "$WERSJA" "$NUMER_BUDOWY" --bez-tozsamosci \
  || koniec "Could not set the version in Info.plist (ustaw_pola_plist)"
OPIS=$(git -C "$EKRANIK_ROOT" describe --tags --always --dirty 2>/dev/null) || OPIS="no-commit"
"$PB" -c "Add :EkranikCommit string $OPIS" "$APP/Contents/Info.plist"
ok "$APP"
info "architectures: $(xcrun lipo -archs "$APP/Contents/MacOS/Ekranik"), build number $("$PB" -c "Print :CFBundleVersion" "$APP/Contents/Info.plist"), commit $OPIS"

krok "Signing"
if [ -n "${EKRANIK_SIGN_ID:-}" ]; then
  security find-identity -p codesigning 2>/dev/null | grep -qF -- "$EKRANIK_SIGN_ID" \
    || koniec "The keychain has no signing certificate \"${EKRANIK_SIGN_ID}\". scripts/zbuduj.sh creates a local one. Without EKRANIK_SIGN_ID the app is signed ad hoc."
  info "identity: $EKRANIK_SIGN_ID (macOS may ask once for access to the keychain)"
  codesign --force --sign "$EKRANIK_SIGN_ID" --identifier "$LABEL" --timestamp=none "$APP"
else
  info "ad hoc (no certificate)"
  codesign --force --sign - --identifier "$LABEL" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP" 2>&1 | sed 's/^/  /'
ok "signature checked"

krok "Done"
echo "  App: $APP"
if [ -z "${EKRANIK_SIGN_ID:-}" ]; then
  info "Ad hoc signature: after every rebuild macOS may treat the app as new, and you have to"
  info "grant its permissions again (Input Monitoring, Accessibility). A stable signature: scripts/zbuduj.sh."
fi
info "To build, sign and install the app, run scripts/zbuduj.sh --instaluj from the repository root (INSTALL.md)."
