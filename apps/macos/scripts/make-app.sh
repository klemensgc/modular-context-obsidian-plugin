#!/bin/bash
# Budowa moduleONE.app (D4 v2 §5; K0-05, K0-06, K0-08, K0-11, K0-12, K0-37). WP3-04: 1–9, 13; WP3-05: 10–12; WP3-06: 9b;
# WP3-07: gałąź devid (warunki przed zapisem w dist/, DR, syspolicy_check, z_limitem).
# Użycie:
#   scripts/make-app.sh [--podpis adhoc | --podpis lokalny "<nazwa>" | --podpis devid] [--dmg] [--core <katalog>]
#                       [--wyjscie <katalog>] [--bez-testow-demona] [--buduj-demona] [--bez-sterownika]
#                       [--przenosny --odcisk-eksportu <SHA drzewa>] [--sparkle-klucz <klucz publiczny>] [--sparkle-feed <https://…>]
#     --podpis adhoc             (domyślnie) tożsamość „-”, hardened runtime, entitlements dev (D4 §7.3); NIE do klienta
#     --podpis lokalny "<nazwa>" stała tożsamość deweloperska z pęku kluczy (także niezaufana, samopodpisana), entitlements
#                                dev, bez G1/G2 (ikona i SUPublicEDKey zastępcze jak w adhoc); zgody TCC przeżywają
#                                przebudowy; NIE do klienta
#     --podpis devid             Developer ID z MODULEONE_SIGN_ID i MODULEONE_TEAM_ID, entitlements wydania, czyste
#                                drzewa ekranik/ i core/, ikona Resources/AppIcon-1024.png (G2), SUPublicEDKey (G1),
#                                BUILDNUMBER większy od dist/appcast/appcast.xml; uruchamia właściciel (D4 §15) —
#                                potem scripts/notarize.sh i scripts/release-appcast.sh (docs/wydanie.md)
#     --dmg                      dodatkowo DMG: moduleONE-<VERSION>[-ADHOC|-DEV].dmg + .sha256 (D4 §9)
#     --core                     repo core (domyślnie $MO_CORE, potem ../../core — monorepo modularOS): demon z packages/daemon/dist/
#     --wyjscie                  domyślnie dist/moduleONE/<VERSION>-<BUILDNUMBER>/
#     --bez-testow-demona        pomija testy demona na Contents/Helpers/node (D4 §5.4); z adhoc albo lokalny (budowa
#                                u użytkownika: scripts/zbuduj.sh bez --testy); devid zawsze je uruchamia
#     --buduj-demona             najpierw w <core>: build:shared, build:daemon, build:mcp-google, build:plugin (bez npm
#                                install); przy devid zawsze. Przy devid i --przenosny wtyczka i serwer MCP z MC_RELEASE=1
#                                (pliki wydania wtyczki: bez znacznika +noc i bez mapy źródeł)
#     --bez-sterownika           build „Notch only” (WP-PAKIET P-5, K0-86): bez pkg producenta modułu i bez
#                                UsbDisplay.json w bundlu (układ ich ZAKAZUJE), BUILDINFO "usbDisplayPkg": "none";
#                                vendor/ bez UsbDisplayV1.2.0.pkg wystarcza. Działa w każdym trybie podpisu, także devid:
#                                aplikacja instalowana automatycznie przez wtyczkę (kanał stable) wychodzi bez sterownika
#                                producenta (zbuduj-dmg.sh przekazuje tę flagę). Tryb z modułem wymaga przebudowy bez flagi
#     --przenosny                gotowa aplikacja do pobrania (scripts/zbuduj-dmg.sh): swift build z -file-prefix-map
#                                korzenia budowy na „.” i bez informacji debugowania (-Xlinker -S); przed podpisem
#                                etap 7 odmawia, gdy którykolwiek plik bundla zawiera katalog domowy, nazwę użytkownika
#                                albo korzeń budowy (sciezki_maszyny w lib-app.sh). Wymaga --odcisk-eksportu.
#     --odcisk-eksportu <sha>    SHA drzewa eksportu publicznego (scripts/publikacja/lib-eksport.sh), z którego powstaje
#                                gotowa aplikacja: drzewo budowy musi być czystym repo z dokładnie tym drzewem w HEAD,
#                                a BUILDINFO.json dostaje go zamiast opisu commita (moduleONECommit i daemonCommit =
#                                12 znaków odcisku, exportTree = cały). Tylko z --przenosny.
#     --sparkle-klucz <klucz>    SUPublicEDKey wpisywany w Info.plist bundla zamiast wartości z szablonu (32 B base64,
#                                generate_keys -p); klucz testowy ze scripts/testdata odrzucony
#     --sparkle-feed <url>       SUFeedURL wpisywany w Info.plist bundla zamiast K0-10 z szablonu (tylko https://)
# Etapy (D4 §5.2): 1 wejścia · 2 vendor · 3 czystość (devid) · 4 demon · 5 swift build · 6 składanie · 7 kontrole ·
# 8 podpis · 9 weryfikacja · 9b Sparkle w bundlu (WP3-06) · 10 testy dymne S1–S4 · 11 testy demona · 12 DMG · 13 koniec.
# Instalator „Set Up This Mac” (WP-ENABLER etap 2, K-1): Contents/Resources/enabler/{bin/modularos-setup, vault/ bez
# test/, plugin/ z czterema plikami wtyczki}. Źródło: MO_ENABLER_DIR (domyślnie <korzeń monorepo>/enabler) i zbudowana
# wtyczka z <core>/packages/plugin (wersja manifest.json = najnowsza w versions.json = VERSION aplikacji, jedna wersja
# K-A). Brak silnika albo inna wersja wtyczki = odmowa w etapie 1.
# Aktualizator „Update modularOS…”: Contents/Resources/update/aktualizuj.sh (755) ze
# scripts/aktualizuj.sh w korzeniu monorepo (MO_AKTUALIZATOR = inny plik). Brak skryptu = odmowa w etapie 1.
# Kompiluje wyłącznie `swift build` (K0-06). Offline poza devid (znaczniki czasu Apple); vendor/ spoza tego drzewa:
# MO_VENDOR_DIR; piaskownice testów (gniazdo UNIX, sun_path) w MO_PIASKOWNICA albo /private/tmp (K0-40b).
# Odmowa nadpisania: katalog wyjściowy z notary-*.json albo ze zszytą aplikacją (Contents/CodeResources) to artefakt
# wydania — poprawka po notaryzacji wymaga podbicia BUILDNUMBER, więc trafia do nowego katalogu (D4 §5.2).
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"

pomoc() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }   # nagłówek pliku do pierwszej linii kodu

MO_PKG_ID=com.artinchip.usbdisplay                 # identyfikator pakietu producenta (pkgutil, K0-33; D4 §2)
KLUCZ_ZASTEPCZY='SET-KEY-FROM-generate_keys'       # SUPublicEDKey w szablonie do G1 (D4 §6, §10.3)

TRYB=adhoc; NAZWA=""; BEZ_TESTOW=0; BUDUJ=0; DMG=0; BEZ_STER=0; CORE="${MO_CORE:-$EKRANIK_ROOT/../../core}"; OUT=""
PRZENOSNY=0; SP_KLUCZ=""; SP_FEED=""; ODCISK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --sparkle-klucz|--sparkle-feed|--odcisk-eksportu)
      [ $# -ge 2 ] && [ -n "$2" ] || { blad "after $1 give a value"; exit 2; }
      case "$1" in --sparkle-klucz) SP_KLUCZ=$2 ;; --sparkle-feed) SP_FEED=$2 ;; --odcisk-eksportu) ODCISK=$2 ;; esac
      shift ;;
    --przenosny) PRZENOSNY=1 ;;
    --podpis)
      [ $# -ge 2 ] && [ -n "$2" ] || { blad "after --podpis give adhoc, lokalny \"<name>\" or devid"; exit 2; }
      TRYB=$2; shift
      if [ "$TRYB" = lokalny ]; then
        [ $# -ge 2 ] && [ -n "$2" ] || { blad "--podpis lokalny needs the name of an identity in the keychain, e.g. \"modularOS Local Signing\""; exit 2; }
        NAZWA=$2; shift
      fi ;;
    --core|--wyjscie)
      [ $# -ge 2 ] && [ -n "$2" ] || { blad "after $1 give a folder"; exit 2; }
      case "$1" in --core) CORE=$2 ;; --wyjscie) OUT=$2 ;; esac
      shift ;;
    --bez-testow-demona) BEZ_TESTOW=1 ;;
    --buduj-demona) BUDUJ=1 ;;
    --bez-sterownika) BEZ_STER=1 ;;
    --dmg) DMG=1 ;;
    -h|--help) pomoc; exit 0 ;;
    *) blad "unknown option: $1 (help: scripts/make-app.sh --help)"; exit 2 ;;
  esac
  shift
done

# ── Tryb podpisu (K0-11, D4-23) — przed czymkolwiek innym, żeby odmowa niczego nie ruszyła ──────────────────────
TEAM=""
case "$TRYB" in
  adhoc)
    ID=-; ENT_APP="$EKRANIK_ROOT/entitlements/moduleONE.dev.entitlements" ;;
  lokalny)
    case "$NAZWA" in
      -) blad "--podpis lokalny \"-\" is an ad hoc signature: use --podpis adhoc"; exit 2 ;;
      "Developer ID Application: "*) blad "\"${NAZWA}\" is a release identity: use --podpis devid"; exit 2 ;;
    esac
    ID=$NAZWA; ENT_APP="$EKRANIK_ROOT/entitlements/moduleONE.dev.entitlements" ;;
  devid)
    TEAM=${MODULEONE_TEAM_ID:-}; ID=${MODULEONE_SIGN_ID:-}
    if [ -z "$ID" ] || [ -z "$TEAM" ]; then
      blad "--podpis devid needs MODULEONE_SIGN_ID=\"Developer ID Application: <name> (<TEAMID>)\" and MODULEONE_TEAM_ID=<TEAMID>$([ -n "$ID" ] || echo ' (MODULEONE_SIGN_ID missing)')$([ -n "$TEAM" ] || echo ' (MODULEONE_TEAM_ID missing)'). This mode is for signed releases only."
      exit 2
    fi
    [[ $TEAM =~ ^[A-Z0-9]{10}$ ]] \
      || { blad "--podpis devid: MODULEONE_TEAM_ID \"${TEAM}\" must be 10 characters A-Z, 0-9 (the Team ID of the Developer ID certificate)"; exit 2; }
    case "$ID" in
      "Developer ID Application: "*"($TEAM)") ;;
      *) blad "--podpis devid: MODULEONE_SIGN_ID must look like \"Developer ID Application: <name> ($TEAM)\""; exit 2 ;;
    esac
    ENT_APP="$EKRANIK_ROOT/entitlements/moduleONE.entitlements"; BUDUJ=1 ;;
  *) blad "--podpis: adhoc, lokalny \"<name>\" or devid"; exit 2 ;;
esac
if [ $BEZ_TESTOW = 1 ] && [ "$TRYB" = devid ]; then blad "--bez-testow-demona works only with --podpis adhoc or lokalny: a release build always runs the daemon tests"; exit 2; fi
# Flaga jest jedynym źródłem trybu (sprawdz_vendor, zapisz_buildinfo w lib-app.sh); otoczenie go nie zmienia.
export MO_BEZ_STEROWNIKA=$BEZ_STER
if [ -n "$SP_KLUCZ" ]; then
  poprawny_klucz_sparkle "$SP_KLUCZ" \
    || { blad "--sparkle-klucz must be the EdDSA public key printed by Sparkle's generate_keys -p (44 characters of base64)"; exit 2; }
fi
if [ -n "$SP_FEED" ]; then
  poprawny_feed_sparkle "$SP_FEED" || { blad "--sparkle-feed must be one https:// address without spaces (up to 300 characters)"; exit 2; }
fi
# Gotowa aplikacja do pobrania powstaje wyłącznie z drzewa eksportu: BUILDINFO niesie jego odcisk, nie commit źródeł.
if [ $PRZENOSNY = 1 ] || [ -n "$ODCISK" ]; then
  [ $PRZENOSNY = 1 ] && [ -n "$ODCISK" ] || { blad "--przenosny and --odcisk-eksportu go together (a portable app is built only from an export tree)"; exit 2; }
  [[ $ODCISK =~ ^[0-9a-f]{40}$ ]] || { blad "--odcisk-eksportu must be the 40-character git tree hash of the export tree"; exit 2; }
  ZB=$(cd "$EKRANIK_ROOT/../.." && pwd)
  [ "$(git -C "$ZB" rev-parse --show-toplevel 2>/dev/null)" -ef "$ZB" ] \
    && [ "$(git -C "$ZB" rev-parse 'HEAD^{tree}' 2>/dev/null)" = "$ODCISK" ] \
    || { blad "the build tree is not the export tree $ODCISK (HEAD^{tree} of $ZB differs)"; exit 2; }
fi

VER=$(wersja_repo) || exit 2
NUM=$(numer_budowy_repo) || exit 2
CFV=$(wersja_cfbundle "$VER" "$NUM") || exit 2
[ -n "$OUT" ] || OUT="$EKRANIK_ROOT/dist/moduleONE/$VER-$NUM"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
case "$CORE" in /*) ;; *) CORE="$PWD/$CORE" ;; esac
OUT=${OUT%/}; CORE=${CORE%/}
APP="$OUT/moduleONE.app"; C="$APP/Contents"; R="$C/Resources"; FW="$C/Frameworks/Sparkle.framework"
DIST="$CORE/packages/daemon/dist"
KLUCZ_TESTOWY=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$EKRANIK_ROOT/scripts/testdata/appcast-klucz-testowy.xml" 2>/dev/null || true)
png_1024() {  # <plik> — PNG 1024×1024
  local o
  o=$(sips -g format -g pixelWidth -g pixelHeight "$1" 2>/dev/null) || return 1
  grep -q 'format: png$' <<<"$o" && grep -q 'pixelWidth: 1024$' <<<"$o" && grep -q 'pixelHeight: 1024$' <<<"$o"
}

# ── Warunki --podpis devid (WP3-07; K0-07, K0-11, D4 §5.1, D4-21, §15) — przed jakimkolwiek zapisem w dist/ ─────
# Odmowa tutaj nie zostawia niczego (ani katalogu wyjściowego, ani dziennika). Pozostałe kontrole devid: etap 3
# (czyste drzewa), 8 (podpis z --timestamp, z_limitem), 9 (DR, syspolicy_check, z_limitem), 12 (DMG z podpisem).
if [ "$TRYB" = devid ]; then
  P="$EKRANIK_ROOT/Resources/AppIcon-1024.png"
  [ -f "$P" ] && png_1024 "$P" \
    || koniec "--podpis devid needs the real icon Resources/AppIcon-1024.png (PNG 1024×1024); the placeholder icon is allowed only in adhoc and lokalny"
  P=$SP_KLUCZ
  [ -n "$P" ] || P=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$EKRANIK_ROOT/Resources/Info.plist" 2>/dev/null || true)
  [[ $P =~ ^[A-Za-z0-9+/]{43}=$ ]] \
    || koniec "--podpis devid needs a real SUPublicEDKey: --sparkle-klucz <key> or Resources/Info.plist (it is \"${P}\"; create one with Sparkle generate_keys)"
  [ -z "$KLUCZ_TESTOWY" ] || [ "$P" != "$KLUCZ_TESTOWY" ] \
    || koniec "SUPublicEDKey is the TEST KEY from scripts/testdata: a release signed with it would be useless"
  for t in security syspolicy_check; do command -v "$t" >/dev/null 2>&1 || koniec "missing tool: $t"; done
  case "$VER" in *-beta.*) P=beta ;; *) P=domyslny ;; esac
  "$EKRANIK_ROOT/scripts/release-appcast.sh" --sprawdz-rosnaco "$EKRANIK_ROOT/dist/appcast/appcast.xml" "$P" "$CFV" \
    || koniec "CFBundleVersion $CFV is not higher than in dist/appcast/appcast.xml: raise BUILDNUMBER in a commit, then build"
  for d in "$EKRANIK_ROOT"/dist/moduleONE/*-"$NUM"; do
    [ -d "$d" ] || continue
    [ "$d" -ef "$OUT" ] && continue
    if ls "$d"/notary-*.json >/dev/null 2>&1; then koniec "build number $NUM already has a notarized build $d: raise BUILDNUMBER in a commit"; fi
  done
  # Na końcu (jedyny dostęp do pęku kluczy przed etapem 8): tożsamość istnieje — inaczej odmowa po 70 s budowy.
  P=$(z_limitem 30 "security find-identity did not answer within 30 s" security find-identity -v -p codesigning 2>/dev/null) \
    || koniec "could not read the signing identities from the keychain (security find-identity)"
  grep -qF -- "\"$ID\"" <<<"$P" || koniec "\"${ID}\" is not in the keychain (a Developer ID certificate is needed)"
fi

# Ochrona wyników (D4 §5.2): wynik notaryzacji i zszyta aplikacja to artefakty wydania — nie nadpisujemy ich.
# Bez `stapler validate`: zawsze pyta CloudKit, także przy zszytym bilecie (WP3-02); zszycie = Contents/CodeResources.
chron_wyniki() {
  local f
  for f in "$OUT"/notary-*.json; do
    [ ! -e "$f" ] || koniec "$f exists: $OUT is a notarized release artifact and will not be overwritten. A new build needs a higher BUILDNUMBER (a new folder)."
  done
  [ ! -e "$C/CodeResources" ] || koniec "$APP is stapled (notarization ticket in Contents/CodeResources) and will not be overwritten. A new build needs a higher BUILDNUMBER."
}
chron_wyniki

# Dziennik całego przebiegu w katalogu wyjściowym (etap 13); kolory wyłączone, bo trafiają też do pliku. Do etapu 6
# dziennik idzie do .make-app.log.tmp: odmowa przed składaniem nie nadpisuje make-app.log poprzedniej budowy (ta
# aplikacja zostaje nietknięta), tylko zostawia make-app-interrupted.log. Od etapu 6 plik nazywa się make-app.log
# (zmiana nazwy otwartego pliku — tee pisze dalej do tego samego i-węzła).
mkdir -p "$OUT"
LOG="$OUT/make-app.log"; LOG_TMP="$OUT/.make-app.log.tmp"
exec 3>&1 4>&2
exec > >(tee "$LOG_TMP") 2>&1
_b=""; _d=""; _g=""; _y=""; _r=""; _n=""
W=$(mktemp -d "${TMPDIR:-/tmp}/mo-make-app.XXXXXX")
sprzataj() {
  rm -rf "$W"
  if [ -f "$LOG_TMP" ]; then mv -f "$LOG_TMP" "$OUT/make-app-interrupted.log" 2>/dev/null || true; fi
  exec 1>&3 2>&4
}
trap sprzataj EXIT

# Ikona z grafiki 1024² (G2): iconset 16–1024 przez sips, potem iconutil.
zrob_icns() {  # <png 1024×1024> <icns>
  local set="$W/AppIcon.iconset" s d
  rm -rf "$set"; mkdir -p "$set" || return 1
  for s in 16 32 128 256 512; do
    d=$((s * 2))
    sips -z "$s" "$s" "$1" --out "$set/icon_${s}x${s}.png" >/dev/null || return 1
    sips -z "$d" "$d" "$1" --out "$set/icon_${s}x${s}@2x.png" >/dev/null || return 1
  done
  iconutil -c icns "$set" -o "$2" || return 1
}
# Wersja osadzona w dockd.cjs przez esbuild z package.json (pusty wynik = nie rozpoznano).
wersja_w_dockd() { awk '/^\/\/ package\.json$/ { if ((getline l) > 0 && l ~ /^var version = "/) { sub(/^var version = "/, "", l); sub(/".*$/, "", l); print l; exit } }' "$1"; }

# Lista dozwolonych wpisów Contents/ (D4 §2; K0-05, K0-05a, K1 P-8): wszystko spoza listy przerywa budowę
# (np. pakiet zasobów SPM *.bundle, którego D3 zakazuje). Obowiązkowe minimum z K0-05 musi istnieć. _CodeSignature/
# jest w układzie D4 §2 (po podpisie); bilet notaryzacji (Contents/CodeResources) — nie.
sprawdz_uklad() {  # <app>
  local a=$1 wpis f zle=0
  while IFS= read -r wpis; do
    case "$wpis" in
      Info.plist|MacOS|MacOS/moduleONE|Helpers|Helpers/node|_CodeSignature|_CodeSignature/CodeResources) ;;
      Frameworks|Frameworks/Sparkle.framework|Frameworks/Sparkle.framework/*) ;;
      Resources|Resources/daemon|Resources/daemon/dockd.cjs|Resources/daemon/dock-hook.cjs) ;;
      Resources/daemon/mo.cjs|Resources/vault|Resources/vault/op-shim.sh|Resources/vault/mo-launcher.sh) ;;  # secrets vault (mo)
      Resources/daemon/modularos.cjs|Resources/agent|Resources/agent/modularos-launcher.sh|Resources/agent/AGENTS.md) ;;  # polecenie modularos
      "Resources/$PKG_NAZWA"|Resources/UsbDisplay.json)
        if bez_sterownika; then blad "Contents/$wpis: a build without the driver (--bez-sterownika) must not contain it"; zle=1; fi ;;
      Resources/BUILDINFO.json) ;;
      Resources/AppIcon.icns|Resources/StatusIcon.pdf|Resources/pl.lproj|Resources/pl.lproj/*.strings) ;;
      Resources/en.lproj|Resources/en.lproj/InfoPlist.strings) ;;   # nazwa wyświetlana modularOS (K0-87)
      Resources/config|Resources/config/ekranik-kalibracja.json|Resources/ThirdParty) ;;
      Resources/ThirdParty/*/*) blad "Contents/$wpis: ThirdParty/ must not have subfolders"; zle=1 ;;
      Resources/ThirdParty/*) ;;
      Resources/enabler|Resources/enabler/*) ;;            # szczegóły: sprawdz_uklad_enablera (K-1)
      Resources/update|Resources/update/aktualizuj.sh) ;;   # aktualizator jednym przyciskiem (AKTUALIZACJE)
      Resources/Advisors|Resources/Advisors/*) ;;          # wyglądy doradców galerii; szczegóły: sprawdz_uklad_doradcow
      Resources/Pets|Resources/Pets/*) ;;                  # wbudowane postacie (Glauka); szczegóły: sprawdz_uklad_postaci
      Resources/Skills|Resources/Skills/*) ;;              # skill modularos-notes (Learn w Terminalu); szczegóły: sprawdz_uklad_skilli
      *) blad "Contents/$wpis: not on the list of allowed entries"; zle=1 ;;
    esac
  done < <(cd "$a/Contents" && find . -mindepth 1 | sed 's#^\./##' | LC_ALL=C sort)
  for f in Info.plist MacOS/moduleONE Helpers/node Frameworks/Sparkle.framework/Versions/B/Sparkle \
           Resources/daemon/dockd.cjs Resources/BUILDINFO.json \
           Resources/StatusIcon.pdf Resources/pl.lproj/Localizable.strings Resources/ThirdParty/README.txt \
           Resources/pl.lproj/InfoPlist.strings Resources/en.lproj/InfoPlist.strings \
           Resources/update/aktualizuj.sh; do
    [ -e "$a/Contents/$f" ] || { blad "missing Contents/$f"; zle=1; }
  done
  if ! bez_sterownika; then
    for f in "Resources/$PKG_NAZWA" Resources/UsbDisplay.json; do
      [ -e "$a/Contents/$f" ] || { blad "missing Contents/$f (for a build without the driver use --bez-sterownika)"; zle=1; }
    done
  fi
  sprawdz_uklad_enablera "$a/Contents" || zle=1
  sprawdz_uklad_doradcow "$a/Contents" || zle=1
  sprawdz_uklad_postaci "$a/Contents" || zle=1
  sprawdz_uklad_skilli "$a/Contents" || zle=1
  if [ "$TRYB" != adhoc ]; then
    for f in Resources/daemon/dock-hook.cjs Resources/AppIcon.icns; do
      [ -e "$a/Contents/$f" ] || { blad "missing Contents/$f (required except in adhoc)"; zle=1; }
    done
  fi
  return $zle
}

# Polecenie `modularos` w pakiecie: AGENTS.md, bundel i launcher są zawsze razem (Connect instaluje polecenie z pakietu,
# więc pakiet bez nich jest błędem), a AGENTS.md jest bajt w bajt wydrukiem `Helpers/node … modularos.cjs guide`
# z TEGO pakietu (czyste środowisko, katalog usługi w katalogu tymczasowym; `guide` nie czyta locka i nie łączy się
# z usługą).
sprawdz_przewodnik_agenta() {  # <app>
  local c="$1/Contents" tmp wynik=0 n=0 f
  for f in Resources/daemon/modularos.cjs Resources/agent/modularos-launcher.sh Resources/agent/AGENTS.md; do
    [ -e "$c/$f" ] && n=$((n + 1))
  done
  [ $n = 3 ] || { blad "Contents/: the modularos command needs modularos.cjs, modularos-launcher.sh and AGENTS.md ($n of 3)"; return 1; }
  [ -x "$c/Resources/agent/modularos-launcher.sh" ] || { blad "Contents/Resources/agent/modularos-launcher.sh is not executable"; return 1; }
  tmp=$(mktemp -d) || return 1
  if env -i PATH=/usr/bin:/bin HOME="$tmp" MC_DOCK_DIR="$tmp/dock" "$c/Helpers/node" "$c/Resources/daemon/modularos.cjs" guide >"$tmp/guide.md" 2>"$tmp/guide.err"; then
    cmp -s "$tmp/guide.md" "$c/Resources/agent/AGENTS.md" || { blad "AGENTS.md in the bundle differs from modularos guide of the bundle"; wynik=1; }
  else
    blad "modularos guide failed in the bundle: $(head -c 300 "$tmp/guide.err")"; wynik=1
  fi
  rm -f "$tmp/guide.md" "$tmp/guide.err"; rmdir "$tmp" 2>/dev/null || true
  [ $wynik = 0 ] && ok "Contents/Resources/agent/AGENTS.md = modularos guide of this bundle (byte for byte)"
  return $wynik
}

# ── Kolejność podpisu po fakcie (WP3-06; K0-11a, K1 P-7, D4 §8) ───────────────────────────────────────────────────
# Podpis zewnętrzny zapisuje w swoim _CodeSignature/CodeResources (files2 → <ścieżka> → cdhash) skrót podpisu
# każdego zagnieżdżonego kodu. Wewnętrzny podpisany PRZED zewnętrznym ⇔ pieczęć zewnętrznego = obecny CDHash
# wewnętrznego i ≠ CDHash oryginału z vendor/. Pieczęć = oryginał, a obecny inny: zewnętrzny podpisany, zanim
# przepodpisano wewnętrzny (odwrócona kolejność; to łapie też codesign --verify). Pieczęć = oryginał = obecny:
# wewnętrzny w ogóle nieprzepodpisany — tego codesign --verify NIE łapie (oryginały Sparkle są ad hoc z hardened
# runtime, a sprawdz_podpis w adhoc wymaga tylko „ad hoc + runtime”). Krawędzie: Autoupdate, Updater.app →
# Sparkle.framework → .app oraz Helpers/node → .app. Kolejność node względem grupy Sparkle i Autoupdate względem
# Updater.app nie ma znaczenia (rozłączne pieczęcie; K0-11a i D4 §8 różnią się tylko tym) i nie da się jej odczytać
# z gotowego bundla. Znaczniki czasu podpisu są tylko przy tożsamości (ad hoc ich nie ma), mają rozdzielczość 1 s
# i format zależny od ustawień regionu — etap 9b wypisuje je informacyjnie, dowodem kolejności są pieczęcie.
cdhashe_kodu() {  # <kod: plik Mach-O albo bundel> <jego plik Mach-O> → CDHash każdej architektury (posortowane)
  local a
  for a in $(xcrun lipo -archs "$2" 2>/dev/null); do
    codesign -dvvv --arch "$a" "$1" 2>&1 | sed -n 's/^CDHash=//p'
  done | LC_ALL=C sort -u
}
pieczec_kodu() {  # <CodeResources zewnętrznego> <klucz files2> → cdhash zagnieżdżonego kodu zapisany w pieczęci (hex)
  /usr/libexec/PlistBuddy -x -c "Print :files2:$2:cdhash" "$1" 2>/dev/null | sed -n '/<data>/,/<\/data>/p' \
    | sed -e 's#</*data>##g' | tr -d ' \t\n' | base64 -D 2>/dev/null | od -An -v -tx1 | tr -d ' \n'
}
krawedz_podpisu() {  # <wewn. nazwa> <wewn. kod> <wewn. Mach-O> <oryginał w vendor/> <jego Mach-O> <zewn. nazwa> <zewn. CodeResources> <klucz files2>
  local wn=$1 wk=$2 wm=$3 vk=$4 vm=$5 zn=$6 cr=$7 klucz=$8 s teraz oryg
  s=$(pieczec_kodu "$cr" "$klucz") || s=""
  teraz=$(cdhashe_kodu "$wk" "$wm") || teraz=""
  oryg=$(cdhashe_kodu "$vk" "$vm") || oryg=""
  [ -n "$s" ] || { blad "$zn does not seal $wn as code (no files2 → $klucz → cdhash in ${cr#"$OUT"/})"; return 1; }
  [ -n "$teraz" ] && [ -n "$oryg" ] || { blad "could not read the CDHash of $wn or of the original in vendor/"; return 1; }
  if grep -qx "$s" <<<"$oryg"; then
    if grep -qx "$s" <<<"$teraz"; then
      blad "$wn not re-signed: it has the signature of the original in vendor/ (CDHash $s), sealed like that by $zn"
    else
      blad "$wn signed AFTER $zn: $zn sealed the signature of the original in vendor/ ($s), current CDHash {$(echo $teraz)}: wrong signing order"
    fi
    return 1
  fi
  grep -qx "$s" <<<"$teraz" || { blad "$wn changed after $zn was signed: seal $s ∉ current CDHash {$(echo $teraz)}"; return 1; }
  ok "$wn before $zn: the seal of $zn = the current signature of $wn (cdhash ${s:0:16}…), ≠ the original in vendor/"
}
sprawdz_kolejnosc_podpisu() {  # <app> — wymaga SPK (etap 2) i VENDOR
  local a=${1%/} fw vfw zle=0
  fw="$a/Contents/Frameworks/Sparkle.framework"; vfw="$SPK/Sparkle.framework"
  krawedz_podpisu Autoupdate "$fw/Versions/B/Autoupdate" "$fw/Versions/B/Autoupdate" \
    "$vfw/Versions/B/Autoupdate" "$vfw/Versions/B/Autoupdate" \
    Sparkle.framework "$fw/Versions/B/_CodeSignature/CodeResources" Autoupdate || zle=1
  krawedz_podpisu Updater.app "$fw/Versions/B/Updater.app" "$fw/Versions/B/Updater.app/Contents/MacOS/Updater" \
    "$vfw/Versions/B/Updater.app" "$vfw/Versions/B/Updater.app/Contents/MacOS/Updater" \
    Sparkle.framework "$fw/Versions/B/_CodeSignature/CodeResources" Updater.app || zle=1
  krawedz_podpisu Sparkle.framework "$fw" "$fw/Versions/B/Sparkle" "$vfw" "$vfw/Versions/B/Sparkle" \
    moduleONE.app "$a/Contents/_CodeSignature/CodeResources" Frameworks/Sparkle.framework || zle=1
  krawedz_podpisu Helpers/node "$a/Contents/Helpers/node" "$a/Contents/Helpers/node" "$VENDOR/node/bin/node" "$VENDOR/node/bin/node" \
    moduleONE.app "$a/Contents/_CodeSignature/CodeResources" Helpers/node || zle=1
  return $zle
}
# Wpisy frameworka (typ|ścieżka[ -> cel dowiązania]) bez XPCServices (D4-09) — do porównania bundla z vendor/.
lista_frameworka() { ( cd "$1" && find . -mindepth 1 -exec stat -f '%HT|%N%SY' {} + ) | grep -v -e '|\./XPCServices' -e '|\./Versions/B/XPCServices' | LC_ALL=C sort; }

case $TRYB in lokalny) TRYB_EN=local ;; devid) TRYB_EN="Developer ID" ;; *) TRYB_EN="ad hoc" ;; esac   # etykieta w logu
info "make-app.sh $VER ($CFV) · signature $TRYB_EN$([ $BEZ_STER = 0 ] || echo ' · WITHOUT the UsbDisplay driver') · output $OUT · $(date '+%Y-%m-%d %H:%M:%S')"

# ── 1. Wejścia ────────────────────────────────────────────────────────────────────────────────────────────────
krok "1. Inputs (offline)"
for t in codesign plutil file ditto otool pkgutil shasum install sips iconutil git xattr cmp; do
  command -v "$t" >/dev/null 2>&1 || koniec "missing tool: $t"
done
xcrun --find swift >/dev/null 2>&1 || koniec "Swift is missing (xcode-select --install)"
xcrun --find lipo >/dev/null 2>&1 || koniec "lipo is missing (xcode-select --install)"
ok "Command Line Tools: $(xcrun swift --version 2>/dev/null | grep -m1 -i 'swift version' || echo swift)"
# MO_TEST_NAZWA_SYSTEMOWA=0: na drodze budowy bez pytania systemu o nazwę wyświetlaną (wynik zależy od ustawień
# Findera człowieka); nazwę sprawdzają tu pliki InfoPlist.strings i równość CFBundleDisplayName z nazwą pliku.
TP=$(MO_TEST_NAZWA_SYSTEMOWA=0 "$EKRANIK_ROOT/scripts/test-plist.sh" 2>&1) || { printf '%s\n' "$TP" >&2; koniec "the Info.plist template or the entitlements do not match the contract (scripts/test-plist.sh)"; }
ok "plutil -lint and template contents + 3 entitlements, scripts/test-plist.sh: $(tail -1 <<<"$TP" | sed 's/^ *OK *//')"
ok "VERSION $VER · BUILDNUMBER $NUM → CFBundleVersion $CFV (K0-08, K0-08b)"
IKONA_PNG="$EKRANIK_ROOT/Resources/AppIcon-1024.png"; IKONA_ICNS="$EKRANIK_ROOT/Resources/AppIcon.icns"
# Polityka ikony i klucza: polityka_ikony / polityka_klucza w lib-app.sh (adhoc i lokalny bez G1/G2; devid — tak).
IKONA=$(polityka_ikony "$TRYB" "$([ -f "$IKONA_PNG" ] && echo 1 || echo 0)" "$([ -f "$IKONA_ICNS" ] && echo 1 || echo 0)") \
  || koniec "--podpis $TRYB needs an icon: the real Resources/AppIcon-1024.png (PNG 1024×1024)$([ "$TRYB" = devid ] || echo ' or the placeholder Resources/AppIcon.icns'); the placeholder is allowed only in adhoc and lokalny"
case "$IKONA" in
  png)
    png_1024 "$IKONA_PNG" || koniec "Resources/AppIcon-1024.png must be a 1024×1024 PNG"
    ok "icon: Resources/AppIcon-1024.png (1024×1024) → AppIcon.icns in step 6" ;;
  zastepcza)
    info "icon: Resources/AppIcon.icns, the default icon made from StatusIcon.pdf (fine for a build on your own Mac)" ;;
  brak) uwaga "no icon (neither Resources/AppIcon-1024.png nor Resources/AppIcon.icns): $TRYB without an icon" ;;
esac
KL=$(wartosc_plist "$EKRANIK_ROOT/Resources/Info.plist" SUPublicEDKey 2>/dev/null) || KL=""
[ -z "$SP_KLUCZ" ] || KL="<string>$SP_KLUCZ</string>"
if [ "$KL" = "<string>$KLUCZ_ZASTEPCZY</string>" ]; then
  polityka_klucza "$TRYB" zastepczy || koniec "SUPublicEDKey is a placeholder: create a key with Sparkle generate_keys first; without a key only adhoc and lokalny work"
  info "Sparkle key: not set, as expected for a build on your own Mac (Sparkle stays off; updates come from git)"
elif [ -n "$KLUCZ_TESTOWY" ] && [ "$KL" = "<string>$KLUCZ_TESTOWY</string>" ]; then
  polityka_klucza "$TRYB" testowy || koniec "SUPublicEDKey is the TEST KEY from scripts/testdata: not allowed outside adhoc"
  uwaga "SUPublicEDKey is the TEST KEY from scripts/testdata: allowed in adhoc only"
else
  ok "SUPublicEDKey: EdDSA public key$([ -n "$SP_KLUCZ" ] && echo ' from --sparkle-klucz' || echo ' (format checked by test-plist.sh)')"
fi
[ -z "$SP_FEED" ] || ok "SUFeedURL from --sparkle-feed: $SP_FEED"
if [ $PRZENOSNY = 1 ]; then
  KORZEN_BUDOWY=$(cd "$EKRANIK_ROOT/../.." && pwd -P)
  info "portable build (--przenosny): source paths mapped to \".\", no debug information, no paths of this Mac in the bundle"
fi
[ -f "$EKRANIK_ROOT/Resources/StatusIcon.pdf" ] || koniec "missing Resources/StatusIcon.pdf"
[ -f "$EKRANIK_ROOT/Resources/pl.lproj/Localizable.strings" ] || koniec "missing Resources/pl.lproj/Localizable.strings"
for f in pl.lproj/InfoPlist.strings en.lproj/InfoPlist.strings; do
  [ -f "$EKRANIK_ROOT/Resources/$f" ] || koniec "missing Resources/$f (the name modularOS in Finder, K0-87)"
done
for f in "$EKRANIK_ROOT/Resources/pl.lproj"/* "$EKRANIK_ROOT/Resources/en.lproj"/*; do
  case "$f" in *.strings) plutil -lint -s "$f" >/dev/null || koniec "broken file: $f" ;; *) koniec "Resources/$(basename "$(dirname "$f")"): $(basename "$f") is not a .strings file" ;; esac
done
ENABLER=$(katalog_enablera); case "$ENABLER" in /*) ;; *) ENABLER="$PWD/$ENABLER" ;; esac
sprawdz_zrodlo_enablera "$ENABLER" || koniec "the \"Set Up This Mac\" installer: no source in $ENABLER"
ok "installer: $ENABLER/bin/modularos-setup + vault/ ($ENABLER_SKRYPTY_VAULTA)"
AKTUALIZATOR=${MO_AKTUALIZATOR:-$EKRANIK_ROOT/../../scripts/aktualizuj.sh}
[ -f "$AKTUALIZATOR" ] && bash -n "$AKTUALIZATOR" \
  || koniec "the updater $AKTUALIZATOR is missing or broken (without it \"Update modularOS…\" does not work; MO_AKTUALIZATOR=<file>)"
ok "updater: $AKTUALIZATOR"
PLUGIN_DIR="$CORE/packages/plugin"
# One version (K-A): refuse before building when the plugin manifest differs from VERSION (full check: step 4).
if [ -f "$PLUGIN_DIR/manifest.json" ]; then
  wersja_wtyczki_rowna "$PLUGIN_DIR" "$VER" || koniec "the app and the plugin must have one version"
  ok "one version: apps/macos/VERSION = plugin manifest.json = $VER"
fi
# Release build (devid or a downloadable app): plugin and MCP server built with MC_RELEASE=1, the same bytes as the
# plugin release files; a local build keeps the +noc tag (K0-68) so a copy can be recognised.
WYDANIE=0
if [ "$TRYB" = devid ] || [ $PRZENOSNY = 1 ]; then WYDANIE=1; fi
KAL="$EKRANIK_ROOT/config/ekranik-kalibracja.json"
if [ -f "$KAL" ]; then ok "resources: StatusIcon.pdf, pl.lproj/, config/ekranik-kalibracja.json"
else ok "resources: StatusIcon.pdf, pl.lproj/"; info "no config/ekranik-kalibracja.json: the bundle has no default calibration"; fi
if [ "$TRYB" = lokalny ]; then
  # Także niezaufana (samopodpisana, CSSMERR_TP_NOT_TRUSTED) — tozsamosc_w_peku w lib-app.sh.
  tozsamosc_w_peku "$ID" lokalny \
    || koniec "the identity \"${ID}\" is not in the keychain (security find-identity -p codesigning; scripts/zbuduj.sh creates it)"
  info "local signature \"${ID}\": the first codesign with this identity may open a keychain window; click \"Always Allow\" (limit 120 s)"
fi
info "mode $TRYB_EN · identity $ID · app entitlements ${ENT_APP#"$EKRANIK_ROOT"/}"

# ── 2. Vendor ─────────────────────────────────────────────────────────────────────────────────────────────────
krok "2. Vendor: $VENDOR (offline check)"
RC=0; sprawdz_vendor || RC=$?
if [ $RC != 0 ]; then
  if [ $BEZ_STER = 1 ]; then koniec "vendor/ does not match vendor.lock (code $RC): run scripts/fetch-vendor.sh --bez-sterownika"; fi
  koniec "vendor/ does not match vendor.lock (code $RC): run scripts/fetch-vendor.sh$([ "$TRYB" = devid ] || echo ' (without the module driver file: both commands with --bez-sterownika)')"
fi
SPK=$(katalog_sparkle); PKG_NAZWA=$(czytaj_lock usbdisplay-pkg plik)
if [ $BEZ_STER = 1 ]; then
  info "\"Notch only\" build, without the display driver (for the moduleONE display: scripts/zbuduj.sh --sterownik <driver .pkg>)"
fi

# ── 3. Czystość (tylko devid) ─────────────────────────────────────────────────────────────────────────────────
krok "3. Clean trees (devid only)"
if [ "$TRYB" = devid ]; then
  for r in "$EKRANIK_ROOT" "$CORE"; do
    [ -z "$(git -C "$r" status --porcelain)" ] || koniec "$r has uncommitted changes: a release must be reproducible from commits"
  done
  ok "app and core match their commits"
else
  info "skipped ($TRYB_EN): app $(opis_commita "$EKRANIK_ROOT" || echo '?'), core $(opis_commita "$CORE" || echo '?')"
fi

# ── 4. Demon ──────────────────────────────────────────────────────────────────────────────────────────────────
krok "4. Daemon: $DIST"
[ -f "$CORE/packages/daemon/package.json" ] || koniec "missing $CORE/packages/daemon/package.json (--core or MO_CORE)"
if [ $BUDUJ = 1 ]; then
  command -v npm >/dev/null 2>&1 || koniec "--buduj-demona: npm is missing"
  [ -d "$CORE/node_modules" ] || koniec "missing $CORE/node_modules: make-app.sh does not run npm install (scripts/zbuduj.sh does)"
  ( cd "$CORE" && npm run build:shared && npm run build:daemon ) || koniec "npm run build:shared / build:daemon failed"
  # Wtyczka razem z demonem (K-1): cztery pliki jadą do Contents/Resources/enabler/plugin/.
  ( cd "$CORE" && export MC_RELEASE=$WYDANIE && npm run build:mcp-google && npm run build:plugin ) \
    || koniec "npm run build:mcp-google / build:plugin failed"
fi
sprawdz_wtyczke "$PLUGIN_DIR" "$VER" || koniec "plugin for the bundle: $PLUGIN_DIR"
ok "plugin: $WTYCZKA_PLIKI, version $(plutil -extract version raw -o - "$PLUGIN_DIR/manifest.json") = newest in versions.json = VERSION"
if [ $WYDANIE = 1 ]; then
  sprawdz_wtyczke_wydania "$PLUGIN_DIR" \
    || koniec "a release bundle carries the release build of the plugin (--buduj-demona builds it with MC_RELEASE=1)"
  ok "plugin: release build (MC_RELEASE=1, no +noc build tag, no source map, no Google OAuth client)"
fi
[ -f "$DIST/dockd.cjs" ] || koniec "missing $DIST/dockd.cjs: build the daemon with npm --prefix \"$CORE\" run build:daemon (or --buduj-demona)"
# Connect instaluje polecenie `modularos` z pakietu: bez bundla polecenia budowa staje przed kompilacją.
[ -f "$DIST/modularos.cjs" ] || koniec "missing $DIST/modularos.cjs: the package must carry the modularos command (npm --prefix \"$CORE\" run build:daemon or --buduj-demona)"
DH=1
if [ ! -f "$DIST/dock-hook.cjs" ]; then
  [ "$TRYB" = adhoc ] || koniec "missing $DIST/dock-hook.cjs (the hook shim is read from the bundle)"
  DH=0; uwaga "missing $DIST/dock-hook.cjs: adhoc build without the hook shim"
fi
# Aktualność: dist/ nowszy od każdego pliku, z którego powstaje (bez testów i plików wzorcowych testów).
ZRODLA=()
for p in packages/daemon/src packages/shared/src packages/shared/agent packages/daemon/hooks packages/daemon/package.json packages/daemon/esbuild.config.mjs \
         packages/shared/telemetry packages/daemon/scripts/telemetry-channel.mjs ../telemetry/config.json; do
  [ -e "$CORE/$p" ] && ZRODLA+=("$CORE/$p")
done
# Kanał raportów wpisany w bundel wynika z adresu origin klonu (telemetry-channel.mjs): zmiana origin zmienia
# konfigurację gita, więc bundel starszy od niej też jest nieaktualny.
GITCFG=$(git -C "$CORE" rev-parse --path-format=absolute --git-path config 2>/dev/null || true)
[ -n "$GITCFG" ] && [ -f "$GITCFG" ] && ZRODLA+=("$GITCFG")
for f in dockd.cjs dock-hook.cjs mo.cjs modularos.cjs; do
  [ -f "$DIST/$f" ] || continue
  NOWSZE=$(find "${ZRODLA[@]}" -type f ! -name '*.test.ts' ! -name '*.test.mjs' ! -name 'test-*.py' ! -name .DS_Store \
             ! -path '*/src/hooks/fixtures/*' -newer "$DIST/$f" 2>/dev/null | head -5 || true)
  [ -z "$NOWSZE" ] || { printf '  newer than dist/%s:\n' "$f" >&2; printf '    %s\n' $NOWSZE >&2; koniec "dist/$f is out of date: npm --prefix \"$CORE\" run build:daemon (or --buduj-demona)"; }
done
DV=$(plutil -extract version raw -o - "$CORE/packages/daemon/package.json" 2>/dev/null) || koniec "no version field in core/packages/daemon/package.json"
EV=$(wersja_w_dockd "$DIST/dockd.cjs")
[ -z "$EV" ] || [ "$EV" = "$DV" ] || koniec "dist/dockd.cjs has version $EV but package.json has $DV: rebuild the daemon"
ok "dockd.cjs ($(du -h "$DIST/dockd.cjs" | cut -f1 | tr -d ' '), version ${EV:-?} = package.json $DV)$([ $DH = 1 ] && echo ' and dock-hook.cjs' || true) newer than the daemon sources"

# ── 5. Kompilacja (D3, K0-06) ─────────────────────────────────────────────────────────────────────────────────
krok "5. Compile: swift build -c release --arch arm64 --product moduleONE"
# --manifest-cache none: Package.swift zależy od obecności vendor/Sparkle (SwiftPM pamięta wynik manifestu).
# Pamięć podręczna, konfiguracja i zaufanie SwiftPM w .build/ (nie we wspólnych katalogach w ~/Library).
SPM=(-c release --arch arm64 --manifest-cache none
     --cache-path "$EKRANIK_ROOT/.build/swiftpm/cache" --config-path "$EKRANIK_ROOT/.build/swiftpm/config"
     --security-path "$EKRANIK_ROOT/.build/swiftpm/security")
if [ $PRZENOSNY = 1 ]; then
  # Ścieżki źródeł w napisach #file i w informacji debugowania → „.”; linker bez STABS/DWARF (-S). Dowód: etap 7.
  for k in "$KORZEN_BUDOWY" "$(cd "$EKRANIK_ROOT/../.." && pwd)"; do
    SPM+=(-Xswiftc -file-prefix-map -Xswiftc "$k=." -Xswiftc -debug-prefix-map -Xswiftc "$k=.")
  done
  SPM+=(-Xlinker -S)
fi
if [ "$SPK" -ef "$EKRANIK_ROOT/vendor/$(basename "$SPK")" ]; then
  info "Sparkle: flags from Package.swift (vendor/ in this tree)"
else
  # Package.swift wykrywa Sparkle od #filePath, więc w worktree bez vendor/ (K0-07a) by go nie zlinkował.
  # Te same flagi co w Package.swift (K0-05a), ale ze ścieżką MO_VENDOR_DIR; binarka jak z głównego drzewa.
  SPM+=(-Xswiftc -F -Xswiftc "$SPK" -Xlinker -F -Xlinker "$SPK" -Xlinker -framework -Xlinker Sparkle)
  info "Sparkle: vendor/ outside the tree (MO_VENDOR_DIR): flags -F $SPK and -framework Sparkle passed to swift build"
fi
( cd "$EKRANIK_ROOT" && z_limitem 3600 "swift build did not finish within 60 min" swift build "${SPM[@]}" --product moduleONE ) \
  || koniec "swift build failed"
BIN="$(cd "$EKRANIK_ROOT" && swift build "${SPM[@]}" --show-bin-path)/moduleONE"
[ -f "$BIN" ] || koniec "missing binary $BIN"
[ "$(xcrun lipo -archs "$BIN")" = arm64 ] || koniec "the binary is not arm64 only: $(xcrun lipo -archs "$BIN")"
MINOS=$(otool -l "$BIN" | awk '$1 == "cmd" { c = $2 } c == "LC_BUILD_VERSION" && $1 == "minos" { print $2; exit }')
[ "$MINOS" = 14.0 ] || koniec "LC_BUILD_VERSION minos ${MINOS:-?} ≠ 14.0 (Package.swift: platforms .macOS(.v14))"
BL=$(otool -L "$BIN")
grep -Eq '^[[:space:]]+@rpath/Sparkle\.framework/Versions/B/Sparkle ' <<<"$BL" \
  || koniec "the binary does not link @rpath/Sparkle.framework/Versions/B/Sparkle (the Sparkle linker flags did not work)"
otool -l "$BIN" | grep -q 'path @executable_path/../Frameworks (' || koniec "the binary has no LC_RPATH @executable_path/../Frameworks"
INNE=$(awk 'NR > 1 { print $1 }' <<<"$BL" | grep -v -e '^/usr/lib/' -e '^/System/Library/' -e '^@rpath/Sparkle\.framework/Versions/B/Sparkle$' || true)
[ -z "$INNE" ] || koniec "the binary links libraries other than the system and Sparkle (they are not in the bundle): $INNE"
ok "$BIN (arm64, minos $MINOS, @rpath/Sparkle.framework/Versions/B/Sparkle, rpath @executable_path/../Frameworks)"

# ── 6. Składanie (D4 §2, §5.5, §5.6; K0-05, K0-05a, K0-05c) ───────────────────────────────────────────────────
krok "6. Assembling: $APP"
chron_wyniki
# Wyniki poprzedniej budowy w tym katalogu (aplikacja, DMG, dzienniki testów) — nieaktualne od tej chwili.
rm -rf "$APP"
rm -f "$OUT/DR.txt" "$OUT/DR-node.txt" "$OUT/signatures.txt" "$OUT/BUILDINFO.json" "$OUT/daemon-tests.log" "$OUT/smoke-test.txt" \
      "$OUT/smoke-test-dockd.log" "$OUT/syspolicy-distribution.txt" "$OUT/syspolicy-notary-submission.txt" "$OUT/make-app-interrupted.log" "$OUT"/moduleONE-*.dmg \
      "$OUT"/moduleONE-*.dmg.sha256
mv -f "$LOG_TMP" "$LOG"
mkdir -p "$C/MacOS" "$C/Helpers" "$C/Frameworks" "$R/daemon"
cp "$BIN" "$C/MacOS/moduleONE"
cp "$EKRANIK_ROOT/Resources/Info.plist" "$C/Info.plist"
ustaw_pola_plist "$C/Info.plist" "$VER" "$NUM" || koniec "ustaw_pola_plist did not set the Info.plist fields"
if [ -n "$SP_KLUCZ" ]; then
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $SP_KLUCZ" "$C/Info.plist" >/dev/null || koniec "could not set SUPublicEDKey"
fi
if [ -n "$SP_FEED" ]; then
  /usr/libexec/PlistBuddy -c "Set :SUFeedURL $SP_FEED" "$C/Info.plist" >/dev/null || koniec "could not set SUFeedURL"
fi
ok "Contents/Info.plist: template + build fields → $MO_BUNDLE_ID, $MO_NAZWA (display name $MO_NAZWA_WYSW), $VER ($CFV)"
# Czytelna wersja (inaczej każda lokalna budowa miałaby „1.0.0.1”): w adhoc i lokalny CFBundleVersion =
# X.Y.Z.<rrrrMMddHHmm> (UTC), rosnący przy każdej budowie (Sparkle tam nie działa); menu i Settings czytają z niego
# „Version <data> · <commit>” (BuildVersionLabel). Bez nowego klucza w Info.plist (metadane budowy tylko w BUILDINFO,
# D4-24). devid zostaje przy BUILDNUMBER (appcast, D4-21).
if [ "$TRYB" != devid ] && [ "$FORMAT_CFBUNDLEVERSION" = 4 ]; then
  CFV="${CFV%.*}.$(date -u +%Y%m%d%H%M)"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $CFV" "$C/Info.plist" >/dev/null || koniec "could not set CFBundleVersion $CFV"
  ok "readable version: CFBundleVersion $CFV (build date UTC)"
fi
install -m 755 "$VENDOR/node/bin/node" "$C/Helpers/node"
[ "$(sha256_pliku "$C/Helpers/node")" = "$(czytaj_lock node-bin sha256)" ] || koniec "Contents/Helpers/node ≠ node-bin from vendor.lock"
ok "Contents/Helpers/node (Node v$(czytaj_lock node-bin wersja), byte for byte node-bin from vendor.lock)"
ditto "$SPK/Sparkle.framework" "$FW"
rm -rf "$FW/Versions/B/XPCServices"; rm -f "$FW/XPCServices"
[ ! -e "$FW/XPCServices" ] && [ ! -L "$FW/XPCServices" ] && [ ! -e "$FW/Versions/B/XPCServices" ] || koniec "XPCServices are still in Sparkle.framework"
ok "Contents/Frameworks/Sparkle.framework $(czytaj_lock sparkle wersja) without XPCServices"
cp "$DIST/dockd.cjs" "$R/daemon/dockd.cjs"
if [ $DH = 1 ]; then cp "$DIST/dock-hook.cjs" "$R/daemon/dock-hook.cjs"; fi
# Secrets vault: the `mo` command (bundled by build:daemon) and two scripts the user turns on BY HAND: the `op`
# shim and the `mo` launcher. Nothing is installed in PATH; without dist/mo.cjs the package has no `mo` (warning).
if [ -f "$DIST/mo.cjs" ]; then
  cp "$DIST/mo.cjs" "$R/daemon/mo.cjs"
  mkdir -p "$R/vault"
  install -m 755 "$EKRANIK_ROOT/Resources/vault/op-shim.sh" "$R/vault/op-shim.sh"
  install -m 755 "$EKRANIK_ROOT/Resources/vault/mo-launcher.sh" "$R/vault/mo-launcher.sh"
  ok "Contents/Resources/daemon/mo.cjs and Resources/vault/{op-shim.sh,mo-launcher.sh} (not installed in PATH)"
else
  uwaga "no $DIST/mo.cjs: the package has no mo command (npm --prefix \"$CORE\" run build:daemon)"
fi
# The `modularos` command for agents: the bundle, its launcher and the guide (AGENTS.md = `modularos guide`). The
# launcher is installed into PATH only by the app (Connect or "Set up…" in Settings > Agents), never by this build.
if [ -f "$DIST/modularos.cjs" ]; then
  cp "$DIST/modularos.cjs" "$R/daemon/modularos.cjs"
  mkdir -p "$R/agent"
  install -m 755 "$EKRANIK_ROOT/Resources/agent/modularos-launcher.sh" "$R/agent/modularos-launcher.sh"
  install -m 644 "$EKRANIK_ROOT/Resources/agent/AGENTS.md" "$R/agent/AGENTS.md"
  ok "Contents/Resources/daemon/modularos.cjs and Resources/agent/{modularos-launcher.sh,AGENTS.md} (not installed in PATH)"
else
  koniec "no $DIST/modularos.cjs: the package must carry the modularos command (npm --prefix \"$CORE\" run build:daemon)"
fi
ok "Contents/Resources/daemon/: $(cd "$R/daemon" && ls | tr '\n' ' ')(from $DIST)"
# Learn how you work: the modularos-notes skill (copied by the app into the notes folder on "Open in Terminal").
if [ -d "$EKRANIK_ROOT/Resources/Skills" ]; then
  /usr/bin/ditto "$EKRANIK_ROOT/Resources/Skills" "$R/Skills" || koniec "could not copy Resources/Skills"
  ok "Contents/Resources/Skills/: $(cd "$R/Skills" && ls | tr '\n' ' ')"
fi
# Agent Gallery: built-in advisor looks (archetypes) go to Contents/Resources/Advisors/<ref>/.
if [ -d "$EKRANIK_ROOT/Resources/Advisors" ]; then
  /usr/bin/ditto "$EKRANIK_ROOT/Resources/Advisors" "$R/Advisors" || koniec "could not copy Resources/Advisors"
  ok "Contents/Resources/Advisors/: $(cd "$R/Advisors" && ls | tr '\n' ' ')"
fi
# Built-in pets (Glauka): the service serves them when the user's pets folder lacks them.
if [ -d "$EKRANIK_ROOT/Resources/Pets" ]; then
  /usr/bin/ditto "$EKRANIK_ROOT/Resources/Pets" "$R/Pets" || koniec "could not copy Resources/Pets"
  ok "Contents/Resources/Pets/: $(cd "$R/Pets" && ls | tr '\n' ' ')"
fi
if [ $BEZ_STER = 1 ]; then
  ok "no Contents/Resources/$PKG_NAZWA and UsbDisplay.json (--bez-sterownika; BUILDINFO usbDisplayPkg = none)"
else
  cp "$VENDOR/$PKG_NAZWA" "$R/$PKG_NAZWA"
  sprawdz_pkg "$R/$PKG_NAZWA" || koniec "the pkg copy in the bundle fails sprawdz_pkg"
  PV=$(czytaj_lock usbdisplay-pkg wersja); PS=$(czytaj_lock usbdisplay-pkg sha256)
  case "$PKG_NAZWA" in *"V$PV.pkg") ;; *) koniec "the name $PKG_NAZWA does not carry the version $PV from vendor.lock" ;; esac
  printf '{\n  "bundleID": "%s",\n  "pkgId": "%s",\n  "version": "%s",\n  "teamID": "%s",\n  "sha256": "%s",\n  "file": "%s"\n}\n' \
    "$MO_PKG_ID" "$MO_PKG_ID" "$PV" "$MO_PKG_TEAM_ID" "$PS" "$PKG_NAZWA" > "$R/UsbDisplay.json"
  node_vendor -e 'const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const k = Object.keys(o).sort().join(","); if (k !== "bundleID,file,pkgId,sha256,teamID,version") throw new Error(k);' "$R/UsbDisplay.json" \
    || koniec "UsbDisplay.json is not valid"
  ok "Contents/Resources/$PKG_NAZWA (sprawdz_pkg) + UsbDisplay.json (from vendor.lock: $PV, ${PS:0:12}…, $MO_PKG_TEAM_ID)"
fi
case "$IKONA" in
  png) zrob_icns "$IKONA_PNG" "$R/AppIcon.icns" || koniec "could not make AppIcon.icns from Resources/AppIcon-1024.png"
       ok "Contents/Resources/AppIcon.icns from Resources/AppIcon-1024.png (sips + iconutil)" ;;
  zastepcza) cp "$IKONA_ICNS" "$R/AppIcon.icns"; info "Contents/Resources/AppIcon.icns: the default icon" ;;
  brak) uwaga "no Contents/Resources/AppIcon.icns" ;;
esac
cp "$EKRANIK_ROOT/Resources/StatusIcon.pdf" "$R/StatusIcon.pdf"
mkdir -p "$R/pl.lproj"; cp "$EKRANIK_ROOT/Resources/pl.lproj/"*.strings "$R/pl.lproj/"
mkdir -p "$R/en.lproj"; cp "$EKRANIK_ROOT/Resources/en.lproj/InfoPlist.strings" "$R/en.lproj/"
if [ -f "$KAL" ]; then
  node_vendor -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$KAL" || koniec "config/ekranik-kalibracja.json is not valid JSON"
  mkdir -p "$R/config"; cp "$KAL" "$R/config/ekranik-kalibracja.json"
fi
ok "resources: StatusIcon.pdf, pl.lproj/$([ -f "$KAL" ] && echo ', config/ekranik-kalibracja.json' || true)"
skladaj_thirdparty "$R/ThirdParty" "$CORE" "$TRYB" || koniec "ThirdParty/: fix provenance.json in core or vendor/"
ok "Contents/Resources/ThirdParty/: $(cd "$R/ThirdParty" && ls | tr '\n' ' ')"
skladaj_enabler "$R" "$ENABLER" "$PLUGIN_DIR" || koniec "could not assemble Contents/Resources/enabler/"
if [ $WYDANIE = 1 ]; then
  sprawdz_wtyczke_wydania "$R/enabler/plugin" || koniec "Contents/Resources/enabler/plugin/main.js is not the release build"
fi
ok "Contents/Resources/enabler/: bin/modularos-setup (755), vault/ without test/, plugin/ ($WTYCZKA_PLIKI)"
rm -rf "$R/update"; mkdir -p "$R/update"
install -m 755 "$AKTUALIZATOR" "$R/update/aktualizuj.sh" || koniec "could not copy the updater to Contents/Resources/update/"
ok "Contents/Resources/update/aktualizuj.sh (755)"
zapisz_buildinfo "$APP" "$CORE" "$TRYB" "$ODCISK" || koniec "BUILDINFO.json (K0-08)"
UP_WANT=none; [ $BEZ_STER = 1 ] || UP_WANT=$(czytaj_lock usbdisplay-pkg wersja)
node_vendor -e 'const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  const want = "buildNumber,daemonCommit,daemonVersion,dockdSHA256," + (process.argv[3] ? "exportTree,firstRunReady," : "") + "macosSDKVersion,moduleONECommit,nodeVersion,sparkleVersion,usbDisplayPkg";
  const k = Object.keys(o).sort().join(","); if (k !== want) throw new Error("keys " + k);
  if (process.argv[3] && (o.exportTree !== process.argv[3] || o.moduleONECommit !== process.argv[3].slice(0, 12) || o.daemonCommit !== o.moduleONECommit)) throw new Error("exportTree");
  if (process.argv[3] && o.firstRunReady !== true) throw new Error("firstRunReady");
  if (!Number.isInteger(o.buildNumber) || o.buildNumber < 1) throw new Error("buildNumber");
  for (const x of Object.keys(o)) if (x !== "buildNumber" && x !== "firstRunReady" && (typeof o[x] !== "string" || o[x] === "")) throw new Error(x);
  if (!/^[0-9a-f]{64}$/.test(o.dockdSHA256)) throw new Error("dockdSHA256");
  if (o.usbDisplayPkg !== process.argv[2]) throw new Error("usbDisplayPkg " + o.usbDisplayPkg);' "$R/BUILDINFO.json" "$UP_WANT" "$ODCISK" \
  || koniec "BUILDINFO.json does not have the typed keys (usbDisplayPkg = $UP_WANT$([ -z "$ODCISK" ] || echo ", exportTree = $ODCISK"))"
ok "Contents/Resources/BUILDINFO.json: 9 keys (incl. daemonVersion, usbDisplayPkg $UP_WANT and macosSDKVersion $(plutil -extract macosSDKVersion raw -o - "$R/BUILDINFO.json"))"

# ── 7. Kontrole przed podpisem (D4 §5.2 etap 7) ───────────────────────────────────────────────────────────────
krok "7. Checks before signing"
sprawdz_uklad "$APP" || koniec "the bundle layout is wrong"
ok "Contents/: only allowed entries, required minimum present"
sprawdz_przewodnik_agenta "$APP" || koniec "Contents/Resources/agent/AGENTS.md ≠ the guide printed by the modularos command of this bundle"
MR=$(pliki_macho "$R") || koniec "could not check Contents/Resources"
[ -z "$MR" ] || { printf '  %s\n' $MR >&2; koniec "Mach-O in Contents/Resources"; }
KOD=$(pliki_macho "$APP") || koniec "could not check the bundle"
[ "$KOD" = "$(printf '%s\n' "$MO_KOD_W_BUNDLU" | LC_ALL=C sort)" ] || { printf '  %s\n' $KOD >&2; koniec "code in the bundle ≠ MO_KOD_W_BUNDLU (lib-app.sh)"; }
ok "Contents/Resources: 0 Mach-O files; code in the bundle = 5 files to sign"
for b in MacOS/moduleONE Helpers/node; do
  [ "$(xcrun lipo -archs "$C/$b")" = arm64 ] || koniec "Contents/$b is not arm64"
done
plutil -lint -s "$C/Info.plist" || koniec "Contents/Info.plist is damaged"
xattr -cr "$APP" 2>/dev/null || uwaga "xattr -cr: some attributes cannot be removed (com.apple.provenance); codesign decides"
[ -z "$(find "$APP" -name .DS_Store)" ] || koniec ".DS_Store in the bundle"
ok "MacOS/moduleONE and Helpers/node: arm64; Info.plist valid; attributes removed; no .DS_Store"
if [ $PRZENOSNY = 1 ]; then
  ZS=$(sciezki_maszyny "$APP" "$KORZEN_BUDOWY" "$(cd "$EKRANIK_ROOT/../.." && pwd)" "$CORE") \
    || { printf '%s\n' "$ZS" | sed 's/^/    /' >&2; koniec "the bundle names paths of this Mac (home folder, user name or the build folder): a downloaded app must not"; }
  ok "no paths of this Mac in the bundle (home folder, user name, build folder): $(find "$APP" -type f | wc -l | tr -d ' ') files checked"
fi

# ── 8. Podpis (D4 §8, K0-11, K0-11a) ──────────────────────────────────────────────────────────────────────────
krok "8. Signing ($TRYB_EN): Sparkle helpers → Sparkle.framework → Helpers/node → .app"
podpisz_bundel "$APP" "$ID" "$ENT_APP" || koniec "signing failed"
ok "signed (hardened runtime, $([ "$ID" = - ] && echo 'ad hoc' || echo "\"${ID}\""), without --deep)"

# ── 9. Weryfikacja (D4 §5.2 etap 9, §12.1) ────────────────────────────────────────────────────────────────────
krok "9. Verification"
WER=0
if [ "$TRYB" = devid ]; then
  # Przy Developer ID weryfikacja sięga do sieci (OCSP certyfikatu, syspolicy_check notary-submission — H-D4-17).
  z_limitem 600 "devid signature verification (codesign, syspolicy_check notary-submission) did not finish within 10 min: check the network" \
    sprawdz_podpis "$APP" "$ID" "$ENT_APP" "$OUT" "$TEAM" || WER=1
else
  sprawdz_podpis "$APP" "$ID" "$ENT_APP" "$OUT" "$TEAM" || WER=1
fi
if [ $WER != 0 ]; then
  # „nested code is modified or invalid” bywa skutkiem złej kolejności podpisu — pieczęcie (etap 9b) nazywają krawędź.
  info "signing order diagnosis (seals, as in step 9b):"
  sprawdz_kolejnosc_podpisu "$APP" || true
  koniec "signature verification: see the problems above"
fi
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | sed 's/^/  /'
ok "5 signatures: --verify --strict, hardened runtime; identifiers $MO_BUNDLE_ID and $MO_NODE_ID (details: $OUT/signatures.txt)"
ok "entitlements in the signature = ${ENT_APP#"$EKRANIK_ROOT"/} (app) and entitlements/node.entitlements (node)"
TPF=(); [ -z "$SP_FEED" ] || TPF=(--feed "$SP_FEED")
TP=$(MO_TEST_NAZWA_SYSTEMOWA=0 "$EKRANIK_ROOT/scripts/test-plist.sh" --app "$APP" ${TPF[@]+"${TPF[@]}"} 2>&1) || { printf '%s\n' "$TP" >&2; koniec "Info.plist or entitlements in the signature do not match the contract"; }
ok "scripts/test-plist.sh --app: $(tail -1 <<<"$TP" | sed 's/^ *OK *//')"
if [ $BEZ_STER = 1 ]; then
  [ ! -e "$R/$PKG_NAZWA" ] && [ ! -e "$R/UsbDisplay.json" ] || koniec "a build without the driver, but after signing the bundle has a pkg or UsbDisplay.json"
  PKG_OPIS="no pkg (--bez-sterownika)"
else
  sprawdz_pkg "$R/$PKG_NAZWA" || koniec "the pkg in the bundle was changed by signing"
  PKG_OPIS="pkg untouched"
fi
[ "$(plutil -extract dockdSHA256 raw -o - "$R/BUILDINFO.json")" = "$(sha256_pliku "$R/daemon/dockd.cjs")" ] \
  || koniec "BUILDINFO.dockdSHA256 ≠ SHA-256 Contents/Resources/daemon/dockd.cjs"
MINOS=$(otool -l "$C/MacOS/moduleONE" | awk '$1 == "cmd" { c = $2 } c == "LC_BUILD_VERSION" && $1 == "minos" { print $2; exit }')
[ "$MINOS" = 14.0 ] || koniec "signed binary: minos ${MINOS:-?} ≠ 14.0"
MR=$(pliki_macho "$R") || koniec "could not check Contents/Resources"
[ -z "$MR" ] || koniec "Mach-O in Contents/Resources after signing"
ok "$PKG_OPIS; BUILDINFO.dockdSHA256 = dockd.cjs in the bundle; minos $MINOS; 0 Mach-O in Resources"
ok "DR: $(sed -nE 's/^(# )?designated => //p' "$OUT/DR.txt" | cut -c1-90) → $OUT/DR.txt"
if [ "$TRYB" = devid ]; then
  # DR wydania (D4 §8, TN3127): identyfikator + Developer ID (kotwica Apple, pola certyfikatu pośredniego i liścia)
  # + Team ID. Zgody TCC u klientów wiszą na DR, więc porównanie z poprzednim notaryzowanym wydaniem (D3 §11.3).
  DRA=$(sed -nE 's/^(# )?designated => //p' "$OUT/DR.txt")
  for w in "identifier \"$MO_BUNDLE_ID\"" 'anchor apple generic' 'certificate 1[field.1.2.840.113635.100.6.2.6]' \
           'certificate leaf[field.1.2.840.113635.100.6.1.13]'; do
    grep -qF -- "$w" <<<"$DRA" || koniec "the app DR lacks \"${w}\" (Developer ID): $DRA"
  done
  grep -Eq "certificate leaf\[subject\.OU\] = \"?$TEAM\"?( |$)" <<<"$DRA" || koniec "the app DR lacks Team ID $TEAM: $DRA"
  DRN=$(codesign -dr - "$C/Helpers/node" 2>/dev/null | sed -nE 's/^(# )?designated => //p')
  { grep -qF -- "identifier \"$MO_NODE_ID\"" <<<"$DRN" && grep -Eq "certificate leaf\[subject\.OU\] = \"?$TEAM\"?( |$)" <<<"$DRN"; } \
    || koniec "the Helpers/node DR lacks identifier $MO_NODE_ID or Team ID $TEAM: $DRN"
  printf 'designated => %s\n' "$DRN" > "$OUT/DR-node.txt"
  ok "DR: $MO_BUNDLE_ID + Developer ID + Team ID $TEAM; Helpers/node: $MO_NODE_ID + $TEAM → $OUT/DR-node.txt"
  POPRZ=""; PN=0
  for d in "$EKRANIK_ROOT"/dist/moduleONE/*/; do
    d=${d%/}; n=${d##*-}
    [ -f "$d/DR.txt" ] && [[ $n =~ ^[0-9]+$ ]] && [ "$n" -lt "$NUM" ] && [ "$n" -gt "$PN" ] || continue
    ls "$d"/notary-*.json >/dev/null 2>&1 || continue
    POPRZ=$d; PN=$n
  done
  if [ -n "$POPRZ" ]; then
    [ "$(sed -nE 's/^(# )?designated => //p' "$POPRZ/DR.txt")" = "$DRA" ] \
      || koniec "DR ≠ DR of release $(basename "$POPRZ"): after the update users would lose their macOS permissions (identifier and Team ID are frozen)"
    ok "DR = DR of the previous notarized release $(basename "$POPRZ"): macOS permissions survive the update"
  else
    info "no earlier notarized release in dist/moduleONE/: DR not compared (first release)"
  fi
  # syspolicy_check distribution (sieć: status notaryzacji, H-D4-21): przed notarize.sh brak biletu jest oczekiwany,
  # więc tutaj tylko informacyjnie; twardo — po notaryzacji w release-appcast.sh (krok 3).
  SPD="$OUT/syspolicy-distribution.txt"
  if z_limitem 300 "syspolicy_check distribution did not finish within 5 min (network)" syspolicy_check distribution "$APP" >"$SPD" 2>&1; then
    ok "syspolicy_check distribution: no findings"
  else
    info "syspolicy_check distribution before notarization: findings (a missing notarization ticket is expected here), $SPD:"
    sed -n '1,8p' "$SPD" | sed 's/^/    /'
  fi
fi

# ── 9b. Sparkle w bundlu (WP3-06; D4 §10.1, D4-09, K0-07, K0-07c, K0-11a, K1 P-7, H-D4-24) ──────────────────────────
# Na gotowym, podpisanym bundlu (etap 5 oglądał binarkę w .build/): linkowanie i rpath binarki w bundlu, framework =
# vendor/ bez XPCServices, codesign --verify --strict każdego poziomu Sparkle, kolejność podpisu z pieczęci.
krok "9b. Sparkle in the bundle: linking, rpath, no XPCServices, inside-out signing"
SPL="@rpath/Sparkle.framework/Versions/B/Sparkle"
BL=$(otool -L "$C/MacOS/moduleONE") || koniec "otool -L Contents/MacOS/moduleONE failed"
LS=$(awk -v n="$SPL" 'NR > 1 && $1 == n' <<<"$BL")
N=$(grep -c . <<<"$LS" || true)
[ "$N" = 1 ] || koniec "Contents/MacOS/moduleONE: $SPL appears ${N}× in otool -L, expected exactly 1"
if grep -q 'weak)' <<<"$LS"; then koniec "Contents/MacOS/moduleONE links Sparkle weakly: the app would start without the framework"; fi
RP=$(otool -l "$C/MacOS/moduleONE" | awk '$1 == "cmd" { c = $2 } c == "LC_RPATH" && $1 == "path" { sub(/^[[:space:]]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print }') \
  || koniec "otool -l Contents/MacOS/moduleONE failed"
grep -qxF '@executable_path/../Frameworks' <<<"$RP" || koniec "Contents/MacOS/moduleONE has no LC_RPATH @executable_path/../Frameworks"
# dyld próbuje LC_RPATH po kolei: pierwsza ścieżka z Sparkle.framework musi być bundlem (@executable_path i @loader_path
# głównej binarki = Contents/MacOS; ścieżki bezwzględne, np. z CLT, sprawdzane na tej maszynie — u klienta ich nie ma).
CEL=""
while IFS= read -r r; do
  case "$r" in
    @executable_path*|@loader_path*) d="$C/MacOS${r#@*_path}" ;;
    @*|"") continue ;;
    *) d=$r ;;
  esac
  if [ -e "$d/Sparkle.framework/Versions/B/Sparkle" ]; then CEL=$d; break; fi
done <<<"$RP"
[ -n "$CEL" ] && [ "$CEL/Sparkle.framework" -ef "$FW" ] \
  || koniec "dyld would load Sparkle from outside the bundle, or none (first rpath with the framework: ${CEL:-none}; LC_RPATH: $(echo $RP))"
ok "Contents/MacOS/moduleONE: $SPL exactly 1× (not weak); LC_RPATH: $(echo $RP | sed 's/ / · /g'); dyld → Contents/Frameworks"
IDFW=$(otool -D "$FW/Versions/B/Sparkle" | awk 'NR > 1 && !/:$/' | LC_ALL=C sort -u) || koniec "otool -D Sparkle.framework/Versions/B/Sparkle failed"
[ "$IDFW" = "$SPL" ] || koniec "Sparkle.framework/Versions/B/Sparkle: install name „$(echo $IDFW)” ≠ $SPL"
case " $(xcrun lipo -archs "$FW/Versions/B/Sparkle") " in *" arm64 "*) ;; *) koniec "Sparkle.framework has no arm64 slice" ;; esac
[ "$(readlink "$FW/Versions/Current")" = B ] || koniec "Sparkle.framework/Versions/Current is not a link to B"
ok "Sparkle.framework/Versions/B/Sparkle: install name $SPL, arm64, Versions/Current -> B"
if [ -e "$FW/Versions/B/XPCServices" ] || [ -L "$FW/Versions/B/XPCServices" ] || [ -e "$FW/XPCServices" ] || [ -L "$FW/XPCServices" ]; then
  koniec "Sparkle.framework has XPCServices (they are removed while assembling, step 6)"
fi
XPC=$(find "$APP" -name '*.xpc' | head -3 || true)
[ -z "$XPC" ] || koniec "XPC services in the bundle: $(echo $XPC)"
RO=$(diff <(lista_frameworka "$SPK/Sparkle.framework") <(lista_frameworka "$FW") | sed -n 's/^< /  missing: /p; s/^> /  extra: /p' || true)
[ -z "$RO" ] || { printf '%s\n' "$RO" >&2; koniec "Sparkle.framework in the bundle ≠ ${SPK#"$VENDOR"/}/Sparkle.framework without XPCServices (entries, links)"; }
ZM=""
while IFS= read -r -d '' f; do
  f=${f#./}
  case "$f" in Versions/B/XPCServices/*|_CodeSignature/*|*/_CodeSignature/*) continue ;; esac
  case "$(file -b -- "$SPK/Sparkle.framework/$f")" in *Mach-O*) continue ;; esac
  cmp -s "$SPK/Sparkle.framework/$f" "$FW/$f" || ZM="$ZM $f"
done < <(cd "$SPK/Sparkle.framework" && find . -type f -print0)
[ -z "$ZM" ] || koniec "Sparkle.framework: data files differ from vendor/:$ZM"
ok "no Versions/B/XPCServices and *.xpc; framework = vendor/ ($(lista_frameworka "$FW" | wc -l | tr -d ' ') entries, data byte for byte) except the signatures"
for p in Versions/B/Autoupdate Versions/B/Updater.app .; do
  if [ "$p" = . ]; then cel=$FW; n=Sparkle.framework; else cel="$FW/$p"; n=${p#Versions/B/}; fi
  v=$(codesign --verify --strict --verbose=2 "$cel" 2>&1) || { printf '%s\n' "$v" | sed 's/^/  /' >&2; koniec "codesign --verify --strict rejects $n"; }
  grep -q 'valid on disk' <<<"$v" && grep -q 'satisfies its Designated Requirement' <<<"$v" \
    || { printf '%s\n' "$v" | sed 's/^/  /' >&2; koniec "codesign --verify --strict $n: no \"valid on disk\" / \"satisfies its Designated Requirement\""; }
done
ok "codesign --verify --strict: Autoupdate, Updater.app, Sparkle.framework — valid on disk, satisfies its Designated Requirement"
sprawdz_kolejnosc_podpisu "$APP" \
  || koniec "wrong signing order (Autoupdate, Updater.app → Sparkle.framework → .app; Helpers/node → .app): see podpisz_bundel in lib-app.sh"
if [ "$TRYB" != adhoc ]; then
  for p in Frameworks/Sparkle.framework/Versions/B/Autoupdate Frameworks/Sparkle.framework/Versions/B/Updater.app \
           Frameworks/Sparkle.framework Helpers/node .; do
    if [ "$p" = . ]; then cel=$APP; n=moduleONE.app; else cel="$C/$p"; n=${p#Frameworks/}; fi
    info "timestamp $n: $(codesign -dvvv "$cel" 2>&1 | sed -nE 's/^(Timestamp|Signed Time)=//p' | head -1 || true) (for information, not compared)"
  done
fi
ok "Sparkle in the bundle: layout and signing order correct (seals at every level)"

# ── 10. Testy dymne (D4 §5.3, K0-03, K0-37, K0-02; H-D4-01, H-D4-12) ──────────────────────────────────────────
krok "10. Smoke tests S1–S4: node from the bundle under hardened runtime, dockd.cjs in the DaemonSupervisor environment"
test_dymny "$APP" "$TRYB" "$OUT" || koniec "smoke tests S1–S4 failed (see above; sandbox daemon log: $OUT/smoke-test-dockd.log)"
ok "S1–S4 PASS (stdout/stderr of the daemon, shim and CLI: $OUT/smoke-test.txt)"

# ── 11. Testy demona na node z bundla (D4 §5.4, K0-37) ────────────────────────────────────────────────────────
# Bez npm: test.mjs to cały `npm run test:daemon` (packages/daemon: "test": "node scripts/test.mjs", cwd = pakiet);
# bundluje testy esbuildem z core/node_modules i uruchamia je przez process.execPath (= Contents/Helpers/node, pod
# hardened runtime z node.entitlements), potem testy Pythona hooków (/usr/bin/python3, o ile użyteczny). Izolacja
# K0-37: env -i, HOME = TMPDIR w krótkiej piaskownicy (gniazda UNIX), MC_DOCK_NOTIFY=0, MC_DOCK_OFFLINE=1 (K0-39b).
# Odstępstwa od D4 §5.4 (dziennik WP3-05): cwd = core/packages/daemon jak w npm (dwa testy statyczne szukają src/
# względem cwd, z piaskownicy byłyby pominięte); PATH z /usr/sbin, bo testy wołają `lsof` po nazwie (bez niego
# „port zwolniony” przechodziłoby na pusto); PYTHONDONTWRITEBYTECODE=1, bo /usr/bin/python3 (CLT) pisze kopie .pyc
# do $HOME/Library/Caches/com.apple.python, a testy instalatora porównują całą piaskownicę („nic nie zapisano”).
# Testy nie mogą zmienić drzewa core (git status przed = po).
testy_demona() {
  local tm="$CORE/packages/daemon/scripts/test.mjs" node="$C/Helpers/node" b t2 tl rc=0 nv t0 resz f gs_przed gs_po
  local n_tests n_pass n_fail n_canc n_skip n_todo py_ran py_ok
  [ -f "$tm" ] || koniec "missing $tm (--core or MO_CORE)"
  [ -f "$CORE/node_modules/esbuild/package.json" ] \
    || koniec "missing $CORE/node_modules/esbuild: test.mjs bundles the tests with esbuild from core/node_modules; make-app.sh does not run npm install"
  b=$(katalog_piaskownic) || koniec "test sandbox folder (MO_PIASKOWNICA)"
  t2=$(mktemp -d "$b/mo-testy.XXXXXX") || koniec "could not create a test sandbox in $b"
  tl="$OUT/daemon-tests.log"
  nv=$(env -i PATH=/usr/bin:/bin "$node" --version 2>/dev/null) || nv="?"
  info "node $nv from the bundle · $tm · HOME = TMPDIR = $t2 · MC_DOCK_NOTIFY=0 MC_DOCK_OFFLINE=1 · no npm"
  gs_przed=$(git -C "$CORE" status --porcelain 2>/dev/null || echo '?')
  t0=$SECONDS
  ( cd "$CORE/packages/daemon" && z_limitem 2700 "daemon tests did not finish within 45 min" \
      env -i HOME="$t2" LANG=en_US.UTF-8 PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$t2" MC_DOCK_NOTIFY=0 MC_DOCK_OFFLINE=1 \
      PYTHONDONTWRITEBYTECODE=1 "$node" "$tm" ) >"$tl" 2>&1 3>&- 4>&- || rc=$?
  gs_po=$(git -C "$CORE" status --porcelain 2>/dev/null || echo '?')
  resz=$(/usr/bin/pgrep -f "$t2" 2>/dev/null || true)
  if [ -n "$resz" ]; then
    uwaga "processes left in the test sandbox: $(echo $resz); stopped"
    for f in $resz; do _zatrzymaj_drzewo "$f"; done
  fi
  rm -rf "$t2"
  [ "$gs_po" = "$gs_przed" ] || { printf '%s\n' "$gs_po" | head -10 | sed 's/^/    /' >&2; koniec "the daemon tests changed the tree $CORE (git status before ≠ after)"; }
  # Podsumowanie node --test (reporter spec: „ℹ tests N”, tap: „# tests N”) i unittest Pythona („Ran N tests”, „OK”).
  _licz() { sed -nE "s/^(ℹ|#) $1 ([0-9]+)\$/\2/p" "$tl" | tail -1; }
  n_tests=$(_licz tests); n_pass=$(_licz pass); n_fail=$(_licz fail); n_canc=$(_licz cancelled)
  n_skip=$(_licz skipped); n_todo=$(_licz todo)
  py_ran=$(grep -cE '^Ran [0-9]+ tests? in ' "$tl" || true); py_ok=$(grep -cE '^OK( \(.*\))?$' "$tl" || true)
  if [ $rc != 0 ] || [ -z "$n_tests" ] || [ "${n_fail:-1}" != 0 ] || [ "${n_canc:-1}" != 0 ] || [ "$n_tests" = 0 ] \
     || [ $((${n_pass:-0} + ${n_skip:-0} + ${n_todo:-0})) != "$n_tests" ] || grep -qE '^FAILED( |$)' "$tl"; then
    grep -E '^(✖|not ok)' "$tl" | head -20 | sed 's/^/    /' >&2 || true
    tail -15 "$tl" | sed 's/^/    /' >&2
    koniec "daemon tests on Contents/Helpers/node: code $rc, tests ${n_tests:-?} pass ${n_pass:-?} fail ${n_fail:-?} cancelled ${n_canc:-?} (log: $tl; check node.entitlements)"
  fi
  [ "${n_skip:-0}" = 0 ] && [ "${n_todo:-0}" = 0 ] || uwaga "daemon tests: skipped ${n_skip:-0}, todo ${n_todo:-0} (details: $tl)"
  if grep -q 'pominięto testy Pythona' "$tl"; then
    uwaga "hook Python tests skipped (python3 not usable: $(sed -n 's/.*pominięto testy Pythona[^:]*: //p' "$tl" | head -1))"
  elif [ "$py_ran" != "$py_ok" ] || [ "$py_ran" = 0 ]; then
    koniec "hook Python tests: $py_ran test files, $py_ok with OK (log: $tl)"
  fi
  ok "daemon tests on Contents/Helpers/node ($nv, hardened runtime): tests $n_tests, pass $n_pass, fail 0, cancelled 0, skipped ${n_skip:-0}; Python: OK ($(grep -E '^Ran [0-9]+ tests? in ' "$tl" | awk '{ print $2 }' | paste -sd+ -) tests, files: $py_ran); $((SECONDS - t0)) s → $tl"
}
krok "11. Daemon tests on Contents/Helpers/node"
if [ $BEZ_TESTOW = 1 ]; then
  info "Unit tests: not run (--bez-testow-demona; scripts/zbuduj.sh --testy runs them). The smoke tests S1–S4 above passed."
else
  testy_demona
fi

# ── 12. DMG (D4 §9, K0-11) ────────────────────────────────────────────────────────────────────────────────────
krok "12. DMG"
DMGF=""
if [ $DMG = 1 ]; then
  case "$TRYB" in
    adhoc)   DMGF="$OUT/moduleONE-$VER-ADHOC.dmg"; DMG_ID=- ;;
    lokalny) DMGF="$OUT/moduleONE-$VER-DEV.dmg"; DMG_ID=- ;;    # DMG zespołu: bez podpisu (D4 §9)
    devid)   DMGF="$OUT/moduleONE-$VER.dmg"; DMG_ID=$ID ;;      # zwykle robi go dopiero notarize.sh na zszytej aplikacji
  esac
  zrob_dmg "$APP" "$DMGF" "$DMG_ID" || koniec "DMG failed"
  FMT=$(hdiutil imageinfo "$DMGF" 2>/dev/null | sed -n 's/^Format: //p' | head -1)
  [ "$FMT" = ULMO ] || koniec "$(basename "$DMGF"): format ${FMT:-?} ≠ ULMO"
  ok "$(basename "$DMGF"): $(du -h "$DMGF" | cut -f1 | tr -d ' '), ULMO, hdiutil verify OK, $([ "$DMG_ID" = - ] && echo 'unsigned' || echo "signed $MO_DMG_ID"); SHA-256 → $(basename "$DMGF").sha256"
else
  info "skipped (no --dmg)"
fi

# ── 13. Podsumowanie ──────────────────────────────────────────────────────────────────────────────────────────
krok "13. Summary"
cp "$R/BUILDINFO.json" "$OUT/BUILDINFO.json"
echo "  App:        $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"
info "  MacOS/moduleONE $(du -h "$C/MacOS/moduleONE" | cut -f1 | tr -d ' ') · Helpers/node $(du -h "$C/Helpers/node" | cut -f1 | tr -d ' ') · Sparkle.framework $(du -sh "$FW" | cut -f1 | tr -d ' ') · daemon/ $(du -sh "$R/daemon" | cut -f1 | tr -d ' ') · $([ $BEZ_STER = 1 ] && echo 'no pkg (--bez-sterownika)' || echo "pkg $(du -h "$R/$PKG_NAZWA" | cut -f1 | tr -d ' ')")"
echo "  BUILDINFO:  $OUT/BUILDINFO.json"
sed 's/^/    /' "$OUT/BUILDINFO.json"
echo "  DR:         $OUT/DR.txt"
echo "  Signatures: $OUT/signatures.txt"
echo "  Tests:      $OUT/smoke-test.txt, $OUT/smoke-test-dockd.log$([ $BEZ_TESTOW = 1 ] || echo ", $OUT/daemon-tests.log")"
if [ -n "$DMGF" ]; then
  echo "  DMG:        $DMGF ($(du -h "$DMGF" | cut -f1 | tr -d ' '))"
  echo "  SHA-256:    $(cut -d' ' -f1 < "$DMGF.sha256")"
fi
echo "  Log:        $LOG"
if [ "$IKONA" = brak ]; then uwaga "icon: none; add Resources/AppIcon-1024.png (1024×1024 PNG)"; fi
if [ "$TRYB" = adhoc ]; then info "Ad hoc signature: a build for checks, NOT for distribution."; fi
if [ "$TRYB" = devid ] && [ $PRZENOSNY = 0 ]; then   # --przenosny: kolejne kroki podaje scripts/zbuduj-dmg.sh
  info "Next (release): scripts/notarize.sh \"$OUT\" (2× Accepted), then scripts/release-appcast.sh \"$OUT\"."
fi
