#!/bin/bash
# Próbna notaryzacja (D4 v2 §11.3, D4-29, H-D4-04): sprawdza, czy Apple przyjmie aplikację, zanim powstanie prawdziwe wydanie.
# Składa zaślepkę moduleONE.app z elementami ryzykownymi dla notaryzacji i podpisuje ją tak jak wydanie.
#
# Użycie:
#   scripts/proba-notaryzacji.sh [--podpis adhoc | --podpis devid] [--dmg] [--core <katalog>] [--wyjscie <katalog>]
#     --podpis adhoc   (domyślnie) tożsamość „-”, entitlements dev (D4 §7.3); sprawdzenie skryptu, offline (agent)
#     --podpis devid   Developer ID z MODULEONE_SIGN_ID i MODULEONE_TEAM_ID, entitlements wydania (D4 §7.1),
#                      znaczniki czasu Apple (sieć); uruchamia WYŁĄCZNIE właściciel, potem scripts/notarize.sh <wyjście>
#     --dmg            tylko z adhoc: także moduleONE-0.0.0-ADHOC.dmg (zrob_dmg); w devid DMG robi notarize.sh (runda 2)
#     --core           repo core (domyślnie $MO_CORE, potem ../../core — monorepo modularOS): daemon/{dockd.cjs,dock-hook.cjs} z dist/
#     --wyjscie        domyślnie dist/proba (tę ścieżkę dostaje scripts/notarize.sh)
# Zaślepka: pusty pakiet SPM (AppKit, NSApplication.run) w <wyjście>/stub, `swift build -c release --arch arm64
# --product moduleONE` (K0-06, bez własnego swiftc). W bundlu: Contents/Helpers/node (vendor/), Sparkle.framework
# bez XPCServices (vendor/), Contents/Resources/UsbDisplayV1.2.0.pkg bajt w bajt (po sprawdz_pkg) i daemon/*.cjs
# z core; Info.plist z szablonu z tożsamością moduleONE i wersją 0.0.0 / 0.0.0.0 (H-D4-22). Podpis od środka
# (K0-11a), weryfikacja jak etap 9 make-app.sh. Zaślepki nikt nie uruchamia. vendor/ spoza drzewa: MO_VENDOR_DIR.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"

pomoc() { sed -n '2,19p' "$0" | sed -e 's/^# //' -e 's/^#$//'; }

TRYB=adhoc; Z_DMG=0; CORE="${MO_CORE:-$EKRANIK_ROOT/../../core}"; OUT="$EKRANIK_ROOT/dist/proba"
while [ $# -gt 0 ]; do
  case "$1" in
    --podpis|--core|--wyjscie)
      [ $# -ge 2 ] && [ -n "$2" ] || { blad "po $1 podaj wartość"; exit 2; }
      case "$1" in --podpis) TRYB=$2 ;; --core) CORE=$2 ;; --wyjscie) OUT=$2 ;; esac
      shift ;;
    --dmg) Z_DMG=1 ;;
    -h|--help) pomoc; exit 0 ;;
    *) blad "nieznana opcja: $1 (pomoc: scripts/proba-notaryzacji.sh --help)"; exit 2 ;;
  esac
  shift
done

# Tryb podpisu — przed czymkolwiek innym, żeby odmowa niczego nie ruszyła.
case "$TRYB" in
  adhoc)
    ID=-; ENT_APP="$EKRANIK_ROOT/entitlements/moduleONE.dev.entitlements" ;;
  devid)
    [ $Z_DMG = 0 ] || { blad "--dmg tylko z --podpis adhoc: w devid DMG ze zszytej aplikacji robi scripts/notarize.sh (runda 2)"; exit 2; }
    TEAM=${MODULEONE_TEAM_ID:-}; ID=${MODULEONE_SIGN_ID:-}
    [[ $TEAM =~ ^[A-Z0-9]{10}$ ]] \
      || { blad "--podpis devid: ustaw MODULEONE_TEAM_ID (10 znaków A-Z, 0-9). Ten tryb uruchamia wyłącznie właściciel (D4 §15)."; exit 2; }
    case "$ID" in
      "Developer ID Application: "*"($TEAM)") ;;
      *) blad "--podpis devid: MODULEONE_SIGN_ID musi mieć postać „Developer ID Application: <nazwa> ($TEAM)”"; exit 2 ;;
    esac
    ENT_APP="$EKRANIK_ROOT/entitlements/moduleONE.entitlements" ;;
  *) blad "--podpis: adhoc albo devid (tryb lokalny nie dotyczy próbnej notaryzacji)"; exit 2 ;;
esac
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
OUT=${OUT%/}
APP="$OUT/moduleONE.app"; STUB="$OUT/stub"; FW="$APP/Contents/Frameworks/Sparkle.framework"
DIST="$CORE/packages/daemon/dist"

krok "1. Wejścia (offline)"
for t in codesign plutil file ditto otool hdiutil pkgutil shasum install; do
  command -v "$t" >/dev/null 2>&1 || koniec "brak narzędzia: $t"
done
xcrun --find swift >/dev/null 2>&1 || koniec "brak Swifta (xcode-select --install)"
xcrun --find lipo >/dev/null 2>&1 || koniec "brak lipo (xcode-select --install)"
TP=$(MO_TEST_NAZWA_SYSTEMOWA=0 "$EKRANIK_ROOT/scripts/test-plist.sh" 2>&1) || { printf '%s\n' "$TP" >&2; koniec "szablon Info.plist albo entitlements ≠ kontrakt (scripts/test-plist.sh)"; }
ok "scripts/test-plist.sh: $(tail -1 <<<"$TP" | sed 's/^ *OK *//')"
RC=0; sprawdz_vendor || RC=$?
[ $RC = 0 ] || koniec "vendor/ nie zgadza się z vendor.lock (kod $RC) — scripts/fetch-vendor.sh --sprawdz"
if [ -f "$DIST/dockd.cjs" ]; then ok "demon: $DIST/dockd.cjs"; else uwaga "brak $DIST/dockd.cjs — zaślepka bez daemon/ (D4 §11.3: „gdy jest”)"; fi
info "tryb: $TRYB · tożsamość: $ID · entitlements aplikacji: ${ENT_APP#"$EKRANIK_ROOT"/}"

krok "2. Katalog wyjściowy: $OUT"
# Ochrona wyników (D4 §5.2): wynik notaryzacji i zszyta aplikacja to dowód G3 — nie nadpisujemy ich.
# Bez `stapler validate`: zawsze pyta CloudKit, także przy zszytym bilecie (WP3-02); zszycie = Contents/CodeResources.
for f in "$OUT"/notary-*.json; do
  [ ! -e "$f" ] || koniec "$f istnieje: to wynik notaryzacji. Skopiuj go do dziennika wydań i usuń $OUT ręcznie."
done
[ ! -e "$APP/Contents/CodeResources" ] || koniec "$APP jest zszyta (bilet w Contents/CodeResources) — usuń $OUT ręcznie, jeśli to zamierzone"
rm -rf "$APP" "$OUT/DR.txt" "$OUT/signatures.txt" "$OUT/syspolicy-notary-submission.txt" "$OUT/moduleONE-app.zip"
rm -f "$OUT"/moduleONE-*.dmg "$OUT"/moduleONE-*.dmg.sha256
mkdir -p "$STUB/Sources/moduleONE"
ok "gotowy (stub/.build zostaje między przebiegami)"

krok "3. Zaślepka: swift build -c release --arch arm64 --product moduleONE"
zapisz_jesli_inny() {  # <plik> <treść> — bez zmiany daty pliku, gdy treść ta sama (build przyrostowy)
  if ! printf '%s\n' "$2" | cmp -s - "$1" 2>/dev/null; then printf '%s\n' "$2" > "$1"; fi
}
zapisz_jesli_inny "$STUB/Package.swift" '// swift-tools-version: 6.0
// Zaślepka moduleONE do próbnej notaryzacji (scripts/proba-notaryzacji.sh, D4 v2 §11.3). Plik generowany.
import PackageDescription

let package = Package(
  name: "moduleONE-proba",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "moduleONE", targets: ["moduleONE"])],
  targets: [.executableTarget(name: "moduleONE", swiftSettings: [.swiftLanguageMode(.v5)])]
)'
zapisz_jesli_inny "$STUB/Sources/moduleONE/main.swift" '// Zaślepka moduleONE do próbnej notaryzacji (D4 v2 §11.3): pusta aplikacja AppKit. Nie trafia do klienta.
import AppKit

NSApplication.shared.run()'
# Pamięć podręczna, konfiguracja i zaufanie SwiftPM w .build zaślepki (nie we wspólnych katalogach w ~/Library).
SPM=(-c release --arch arm64 --manifest-cache local
     --cache-path "$STUB/.build/swiftpm/cache" --config-path "$STUB/.build/swiftpm/config"
     --security-path "$STUB/.build/swiftpm/security")
( cd "$STUB" && z_limitem 1800 "swift build zaślepki nie skończył się w 30 min" swift build "${SPM[@]}" --product moduleONE ) \
  || koniec "swift build zaślepki się nie udał"
BIN="$(cd "$STUB" && swift build "${SPM[@]}" --show-bin-path)/moduleONE"
[ -f "$BIN" ] || koniec "brak binarki $BIN"
[ "$(xcrun lipo -archs "$BIN")" = arm64 ] || koniec "binarka zaślepki nie jest arm64"
MINOS=$(otool -l "$BIN" | awk '$1 == "minos" { print $2; exit }')
[ "$MINOS" = 14.0 ] || koniec "binarka zaślepki ma minos ${MINOS:-?} ≠ 14.0"
ok "$BIN (arm64, minos $MINOS)"

krok "4. Składanie (układ K0-05 dla elementów ryzykownych)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/moduleONE"
cp "$EKRANIK_ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
_ustaw_pola_plist "$APP/Contents/Info.plist" 0.0.0 0.0.0.0 || koniec "nie ustawiłem pól Info.plist"
ok "Contents/Info.plist: $MO_BUNDLE_ID, 0.0.0 / 0.0.0.0"
install -m 755 "$VENDOR/node/bin/node" "$APP/Contents/Helpers/node"
ok "Contents/Helpers/node (v$(czytaj_lock node-bin wersja), suma z vendor.lock; z bundla nic się nie uruchamia)"
ditto "$(katalog_sparkle)/Sparkle.framework" "$FW"
rm -rf "$FW/Versions/B/XPCServices"; rm -f "$FW/XPCServices"
[ ! -e "$FW/XPCServices" ] && [ ! -L "$FW/XPCServices" ] && [ ! -e "$FW/Versions/B/XPCServices" ] \
  || koniec "XPCServices zostały w Sparkle.framework"
ok "Contents/Frameworks/Sparkle.framework $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$FW/Versions/B/Resources/Info.plist") bez XPCServices (D4-09)"
PKG_NAZWA=$(czytaj_lock usbdisplay-pkg plik)
cp "$VENDOR/$PKG_NAZWA" "$APP/Contents/Resources/$PKG_NAZWA"
sprawdz_pkg "$APP/Contents/Resources/$PKG_NAZWA" || koniec "kopia pkg w bundlu nie przechodzi sprawdz_pkg"
ok "Contents/Resources/$PKG_NAZWA (SHA-256 z vendor.lock, Developer ID Installer $MO_PKG_TEAM_ID, notaryzacja)"
if [ -f "$DIST/dockd.cjs" ]; then
  mkdir -p "$APP/Contents/Resources/daemon"
  cp "$DIST/dockd.cjs" "$APP/Contents/Resources/daemon/dockd.cjs"
  if [ -f "$DIST/dock-hook.cjs" ]; then cp "$DIST/dock-hook.cjs" "$APP/Contents/Resources/daemon/dock-hook.cjs"; fi
  ok "Contents/Resources/daemon/: $(cd "$APP/Contents/Resources/daemon" && ls | tr '\n' ' ')"
fi

krok "5. Kontrole przed podpisem (D4 §5.2 etap 7)"
MR=$(pliki_macho "$APP/Contents/Resources") || koniec "nie sprawdziłem Contents/Resources"
[ -z "$MR" ] || { printf '  %s\n' $MR >&2; koniec "Mach-O w Contents/Resources (K0-05)"; }
ok "Contents/Resources: 0 plików Mach-O (pkg producenta to archiwum xar)"
for b in Contents/MacOS/moduleONE Contents/Helpers/node; do
  [ "$(xcrun lipo -archs "$APP/$b")" = arm64 ] || koniec "$b nie jest arm64"
done
ok "MacOS/moduleONE i Helpers/node: arm64"
plutil -lint -s "$APP/Contents/Info.plist" || koniec "Contents/Info.plist uszkodzony"
xattr -cr "$APP" 2>/dev/null || uwaga "xattr -cr: części atrybutów nie da się zdjąć (com.apple.provenance) — codesign zdecyduje"
[ -z "$(find "$APP" -name .DS_Store)" ] || koniec ".DS_Store w bundlu"
ok "plist poprawny, atrybuty zdjęte, bez .DS_Store"

krok "6. Podpis ($TRYB): pomocniki Sparkle → Sparkle.framework → Helpers/node → .app (K0-11a, K1 P-7)"
podpisz_bundel "$APP" "$ID" "$ENT_APP" || koniec "podpis zaślepki się nie udał"
ok "podpisane"

krok "7. Weryfikacja (D4 §5.2 etap 9, §12.1)"
# Te same kontrole co budowa .dmg (sprawdz_podpis w lib-app.sh): codesign --verify --deep --strict, pięć podpisów
# z hardened runtime, identyfikatory i entitlements, DR; w devid także sprawdz_devid, Team ID w DR i
# syspolicy_check notary-submission z jedyną ulgą dla zmierzonego ogólnego odrzucenia głównego programu.
# Wyniki: $OUT/signatures.txt, $OUT/DR.txt (devid także $OUT/syspolicy-notary-submission.txt). Twardą kontrolę
# po zszyciu biletu (sprawdz_po_zszyciu) robi scripts/notarize.sh na tym samym katalogu.
sprawdz_podpis "$APP" "$ID" "$ENT_APP" "$OUT" "${TEAM-}" || koniec "weryfikacja podpisu zaślepki nie przeszła (wyżej)"
ok "5 podpisów kodu: --verify --strict, hardened runtime; identyfikatory $MO_BUNDLE_ID i $MO_NODE_ID (szczegóły: $OUT/signatures.txt)"
TP=$(MO_TEST_NAZWA_SYSTEMOWA=0 "$EKRANIK_ROOT/scripts/test-plist.sh" --app "$APP" 2>&1) || { printf '%s\n' "$TP" >&2; koniec "Info.plist albo entitlements w podpisie ≠ kontrakt"; }
ok "scripts/test-plist.sh --app: $(tail -1 <<<"$TP" | sed 's/^ *OK *//')"
sprawdz_pkg "$APP/Contents/Resources/$PKG_NAZWA" || koniec "pkg w bundlu zmieniony przez podpis"
ok "pkg po podpisie nietknięty (suma i podpis producenta)"
ok "DR: $(sed -nE 's/^(# )?designated => //p' "$OUT/DR.txt" | cut -c1-90) → $OUT/DR.txt"
[ "$TRYB" != devid ] || ok "devid: Team ID $TEAM na całym kodzie, znaczniki czasu, DR, syspolicy_check notary-submission ($OUT/syspolicy-notary-submission.txt)"

if [ $Z_DMG = 1 ]; then
  krok "8. DMG (adhoc, zrob_dmg … -)"
  zrob_dmg "$APP" "$OUT/moduleONE-0.0.0-ADHOC.dmg" - || koniec "DMG się nie udał"
  ok "$OUT/moduleONE-0.0.0-ADHOC.dmg ($(du -h "$OUT/moduleONE-0.0.0-ADHOC.dmg" | cut -f1); hdiutil verify OK; $(cut -c1-16 "$OUT/moduleONE-0.0.0-ADHOC.dmg.sha256")…)"
fi

krok "Gotowe"
echo "  Zaślepka: $APP ($(du -sh "$APP" | cut -f1))"
if [ "$TRYB" = adhoc ]; then
  info "To sprawdzenie skryptu (podpis ad hoc nie przejdzie notaryzacji). Próbna notaryzacja z certyfikatem Developer ID:"
  info "  MODULEONE_SIGN_ID=\"Developer ID Application: <nazwa> (<TEAMID>)\" MODULEONE_TEAM_ID=<TEAMID> scripts/proba-notaryzacji.sh --podpis devid"
  info "  scripts/notarize.sh $OUT"
else
  info "Dalej (sieć, wysyłka do Apple): scripts/notarize.sh $OUT"
fi
