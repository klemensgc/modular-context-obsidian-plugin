#!/bin/bash
# Gotowa aplikacja do pobrania: jedno polecenie na Macu budującym (Apple Silicon) daje modularOS-<wersja>.dmg
# z moduleONE.app (usługa, node, Sparkle i zasoby w środku) i dowiązaniem do Applications, a obok sumę SHA-256.
# Pomoc dla użytkownika (po angielsku): --help.
#
# Źródło aplikacji: drzewo eksportu publicznego commitu, złożone tą samą funkcją co wydanie repo publicznego
# (eksport_drzewo w scripts/publikacja/lib-eksport.sh: git archive, lista publiczna minus wyłączenia, nakładka,
# przepięcie nazwy repo na repo wydań kanału z kanaly-wydania.tsv) i przepuszczone przez bramki eksportu B1–B7
# PRZED budową. Budowa idzie w jednorazowym repo gita z dokładnie tym drzewem (HEAD^{tree} = odcisk eksportu), więc
# do aplikacji nie trafia nic, czego nie ma w eksporcie. Klon repo wydań przy commicie z rejestru eksportów byłby
# drugą drogą do tego samego drzewa, ale wymaga sieci, istniejącego wydania i repo z kodem (repo publiczne go nie
# ma), a nie sprawdza niczego więcej: zasięg tej drogi jest mniejszy.
#
# Po budowie druga bramka NA BUNDLU (bramka_bundla w lib-eksport.sh): H7 na tekstach i binarkach, ślady (hashe
# commitów repo prywatnego, ścieżki maszyn), nazwa repo prywatnego, pliki przenoszone z drzewa bez zmian
# (kalibracja z nakładki, aktualizator, instalator, vault), BUILDINFO z odciskiem drzewa eksportu. Ta sama bramka
# idzie jeszcze raz na aplikacji z zamontowanego obrazu. Obie bramki działają w każdym trybie (--szybko, ad hoc,
# Developer ID) i nie mają przełącznika. Zmienne, którymi make-app.sh pozwala podmienić źródła (MO_CORE,
# MO_AKTUALIZATOR, MO_ENABLER_DIR, MO_VENDOR_LOCK, MO_UZYTKOWNIK), są czyszczone przed budową.
#
# Etapy: 1 plan · 2 drzewo eksportu i bramki eksportu · 3 make-app.sh (release arm64, --przenosny, usługa z jawnym
# kanałem) · 4 kontrole gotowej aplikacji i bramka bundla · 5 obraz, podpis i bramka na obrazie · 6 podsumowanie.
# Nic nie wysyła poza notaryzacją (tylko z MODULEONE_NOTARY_PROFILE). Niczego nie instaluje i nie uruchamia aplikacji.
# Publikacja (wpis-appcastu.sh) wymaga znacznika firstRunReady w BUILDINFO.json (make-app.sh --przenosny go wpisuje
# razem z exportTree); aplikacja bez niego (obraz sprzed obsługi pierwszego uruchomienia) dostaje „nie publikuj”.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"

pomoc() { cat <<'EOF'
Usage: apps/macos/scripts/zbuduj-dmg.sh --kanal stable|candidate [--commit <ref>] [--wyjscie <folder>]
                                        [--ze-sterownikiem | --bez-sterownika] [--szybko] [--sprawdz]

Builds modularOS-<version>.dmg (moduleONE.app with the agents service, node and Sparkle inside, and a link to
Applications) plus its SHA-256, from the public export tree of a commit. Runs only in the source repository.

  --kanal           channel written into the app, for reports and updates: stable or candidate (required)
  --commit          commit to build (default: HEAD)
  --wyjscie         output folder (default: apps/macos/dist/moduleONE/<VERSION>-<BUILDNUMBER>)
  --ze-sterownikiem with the moduleONE display driver from vendor/ (default only for candidate)
  --bez-sterownika  without the moduleONE display driver (default for stable: the plugin installs this app
                    automatically, and the display maker's driver is not shipped with it)
  --szybko          ad hoc build without the full service tests (the smoke tests still run)
  --sprawdz         print the plan only: what would be built, how it is signed, what is missing

Signing, from environment variables. Without them the image is signed ad hoc, for local inspection only:
  MODULEONE_SIGN_ID         "Developer ID Application: <name> (<TEAMID>)" (security find-identity -v -p codesigning)
  MODULEONE_TEAM_ID         Team ID (default: the one in brackets in MODULEONE_SIGN_ID)
  MO_SPARKLE_PUBLIC_KEY     Sparkle EdDSA public key (generate_keys -p); required with MODULEONE_SIGN_ID
  MODULEONE_NOTARY_PROFILE  notarytool keychain profile (xcrun notarytool store-credentials): notarizes and
                            staples the app and the image

Every build checks the export tree before building and the finished app afterwards (forbidden strings, commit
hashes of the source repository, machine paths, the source repository name, files that must come from the
export tree, BUILDINFO.json), then the app inside the image. There is no option to skip these checks.

Channel to release repository and appcast address: apps/macos/scripts/kanaly-wydania.tsv.
After a notarized build: apps/macos/scripts/wpis-appcastu.sh --kanal <channel> <output folder>. It refuses an app
without the first-run marker in BUILDINFO.json, so such an image is not published.

Exit codes: 0 done, 1 build or check failed, 2 bad call or missing parameter.
EOF
}
odmowa() { blad "$1"; exit 2; }

KANAL=""; REF=HEAD; OUT=""; STER=""; SZYBKO=0; SPRAWDZ=0
while [ $# -gt 0 ]; do
  case "$1" in
    --kanal|--commit|--wyjscie)
      [ $# -ge 2 ] && [ -n "$2" ] || odmowa "after $1 give a value"
      case "$1" in --kanal) KANAL=$2 ;; --commit) REF=$2 ;; --wyjscie) OUT=$2 ;; esac
      shift ;;
    --bez-sterownika|--ze-sterownikiem)
      [ -z "$STER" ] || [ "$STER" = "$1" ] || odmowa "--ze-sterownikiem and --bez-sterownika exclude each other"
      STER=$1 ;;
    --szybko) SZYBKO=1 ;;
    --sprawdz) SPRAWDZ=1 ;;
    -h|--help) pomoc; exit 0 ;;
    *) odmowa "unknown option: $1 (help: apps/macos/scripts/zbuduj-dmg.sh --help)" ;;
  esac
  shift
done
# Plik kanałów z otoczenia tylko dla planu (testy): budowa bierze repo wydań i adres appcastu z pliku w repo.
[ -z "${MO_KANALY_PLIK:-}" ] || [ $SPRAWDZ = 1 ] || odmowa "MO_KANALY_PLIK works only with --sprawdz: a build takes the channel file from the repository"

# ── 1. Plan: kanał, podpis, wersja — przed czymkolwiek, żeby odmowa niczego nie ruszyła ─────────────────────────
[ -n "$KANAL" ] || odmowa "--kanal is required: stable (public release) or candidate (beta). The channel decides where the app's reports and updates go, so it is never guessed."
case "$KANAL" in stable|candidate) ;; *) odmowa "--kanal \"${KANAL}\": stable or candidate" ;; esac
kanal_wydania "$KANAL" || odmowa "apps/macos/scripts/kanaly-wydania.tsv has no usable row for $KANAL"
REPO_WYDAN=$KW_REPO; FEED=$KW_FEED
# Display maker's driver: stable (the app the plugin installs automatically) is built without it by default,
# candidate with it; an explicit flag always wins.
case "$STER:$KANAL" in
  --ze-sterownikiem:*) BEZ_STER=0 ;;
  --bez-sterownika:*|:stable) BEZ_STER=1 ;;
  *) BEZ_STER=0 ;;
esac

KORZEN=$(cd "$EKRANIK_ROOT/../.." && pwd)
LIB_EKSPORT="$KORZEN/scripts/publikacja/lib-eksport.sh"
[ -f "$LIB_EKSPORT" ] || odmowa "this script runs only in the source repository: it builds the app from the public export tree and needs the release checks that only the source repository has"
source "$LIB_EKSPORT"

ID=${MODULEONE_SIGN_ID:-}; TEAM=${MODULEONE_TEAM_ID:-}; KLUCZ=${MO_SPARKLE_PUBLIC_KEY:-}; PROFIL=${MODULEONE_NOTARY_PROFILE:-}
if [ -n "$ID" ]; then
  TRYB=devid
  [ -n "$TEAM" ] || TEAM=$(sed -nE 's/^Developer ID Application: .+ \(([A-Z0-9]{10})\)$/\1/p' <<<"$ID")
  case "$ID" in "Developer ID Application: "*"($TEAM)") ;; *)
    odmowa "MODULEONE_SIGN_ID must look like \"Developer ID Application: <name> (<TEAMID>)\" with the Team ID in brackets (security find-identity -v -p codesigning lists it)" ;;
  esac
  [[ $TEAM =~ ^[A-Z0-9]{10}$ ]] || odmowa "Team ID \"${TEAM}\": 10 characters A-Z, 0-9"
  [ -n "$KLUCZ" ] || odmowa "MO_SPARKLE_PUBLIC_KEY is required with MODULEONE_SIGN_ID: a Developer ID build turns on Sparkle updates, which need the EdDSA public key (Sparkle generate_keys -p prints it)"
  poprawny_klucz_sparkle "$KLUCZ" || odmowa "MO_SPARKLE_PUBLIC_KEY must be the 44-character base64 key printed by Sparkle's generate_keys -p"
  KT=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$EKRANIK_ROOT/scripts/testdata/appcast-klucz-testowy.xml" 2>/dev/null || true)
  [ -z "$KT" ] || [ "$KLUCZ" != "$KT" ] || odmowa "MO_SPARKLE_PUBLIC_KEY is the test key from scripts/testdata: updates signed for it would never install"
  [ $SZYBKO = 0 ] || odmowa "--szybko works only for an ad hoc build: a Developer ID build always runs the full service tests"
else
  TRYB=adhoc
  [ -z "$PROFIL" ] || odmowa "MODULEONE_NOTARY_PROFILE is set but MODULEONE_SIGN_ID is not: Apple notarizes only apps signed with a Developer ID"
  [ -z "$KLUCZ" ] || uwaga "MO_SPARKLE_PUBLIC_KEY is ignored without MODULEONE_SIGN_ID (Sparkle starts only in a Developer ID build)"
  KLUCZ=""
fi
# Testy (test-dmg.sh): atrapa zamiast drzewa eksportu i make-app.sh, dalej prawdziwy etap 4; obrazu w tym trybie nie ma.
ATRAPA=${MO_DMG_ATRAPA_BUDOWY:-}
[ -z "$ATRAPA" ] || [ "$TRYB" = adhoc ] || odmowa "MO_DMG_ATRAPA_BUDOWY (tests only) works only without signing variables"

command -v git >/dev/null 2>&1 || koniec "missing tool: git"
SHA=$(git -C "$KORZEN" rev-parse --verify --quiet "$REF^{commit}") || odmowa "--commit \"${REF}\" is not a commit in $KORZEN"
VER=$(git -C "$KORZEN" show "$SHA:apps/macos/VERSION" 2>/dev/null | tr -d ' \n') || VER=""
NUM=$(git -C "$KORZEN" show "$SHA:apps/macos/BUILDNUMBER" 2>/dev/null | tr -d ' \n') || NUM=""
poprawna_wersja "$VER" || koniec "apps/macos/VERSION at ${SHA:0:12} is \"${VER}\" (expected X.Y.Z or X.Y.Z-beta.N)"
poprawny_numer_budowy "$NUM" || koniec "apps/macos/BUILDNUMBER at ${SHA:0:12} is \"${NUM}\" (expected 1–999)"
case "$KANAL:$VER" in stable:*-beta.*) uwaga "the stable channel with a beta version ($VER): is that intended?" ;; candidate:*) ;; esac
[ -n "$OUT" ] || OUT="$EKRANIK_ROOT/dist/moduleONE/$VER-$NUM"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
OUT=${OUT%/}
case "$TRYB:$PROFIL" in
  adhoc:*) DMG_NAZWA="modularOS-$VER-unsigned.dmg" ;;
  devid:) DMG_NAZWA="modularOS-$VER-not-notarized.dmg" ;;
  *) DMG_NAZWA="modularOS-$VER.dmg" ;;
esac

BRAK=()
if [ "$TRYB" = adhoc ]; then
  BRAK+=("MODULEONE_SIGN_ID: a \"Developer ID Application\" certificate in the keychain (security find-identity -v -p codesigning)")
  BRAK+=("MO_SPARKLE_PUBLIC_KEY: the Sparkle EdDSA public key (generate_keys -p)")
fi
[ -n "$PROFIL" ] || BRAK+=("MODULEONE_NOTARY_PROFILE: a notarytool profile in the keychain (xcrun notarytool store-credentials)")
if ! git -C "$KORZEN" cat-file -e "$SHA:apps/macos/Resources/AppIcon-1024.png" 2>/dev/null; then
  [ "$TRYB" = adhoc ] || koniec "a Developer ID build needs apps/macos/Resources/AppIcon-1024.png (1024×1024 PNG) committed at ${SHA:0:12}"
  BRAK+=("apps/macos/Resources/AppIcon-1024.png: the real 1024×1024 icon (a Developer ID build refuses the placeholder)")
fi

krok "1. Plan"
info "commit ${SHA:0:12} · modularOS $VER (build $NUM) · channel $KANAL → $REPO_WYDAN"
info "source: the public export tree of ${SHA:0:12} for $REPO_WYDAN, checked before the build; the app checked after it"
info "telemetry channel in the service: $KANAL · updates (Sparkle): $FEED"
if [ $BEZ_STER = 1 ]; then info "display driver: not included$([ -n "$STER" ] || echo " (default for $KANAL; --ze-sterownikiem adds it)")"
else info "display driver: included from vendor/ ($(czytaj_lock usbdisplay-pkg plik 2>/dev/null || echo 'usbdisplay-pkg'))"; fi
case "$TRYB" in
  adhoc) info "signature: ad hoc (unsigned build: for local inspection only)" ;;
  devid) info "signature: $ID · hardened runtime · notarization: $([ -n "$PROFIL" ] && echo "profile $PROFIL" || echo 'no')" ;;
esac
info "output: $OUT/$DMG_NAZWA (+ .sha256)"
if [ ${#BRAK[@]} -gt 0 ]; then
  info "missing for a signed, notarized release:"
  for b in "${BRAK[@]}"; do info "  - $b"; done
fi
info "the app carries the first-run marker (BUILDINFO.json \"firstRunReady\": true); wpis-appcastu.sh checks it again"
if [ $SPRAWDZ = 1 ]; then info "--sprawdz: nothing was built"; exit 0; fi

# Etap 4 jako funkcja: ta sama droga dla prawdziwej budowy i dla atrapy testów. Kontrola ścieżek maszyny dostaje
# katalog domowy z systemu i bez MO_UZYTKOWNIK, więc zmienne otoczenia (HOME=, MO_UZYTKOWNIK=) jej nie wyłączą.
DOM=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p')
case "$DOM" in /?*) ;; *) koniec "could not read the home folder of $(id -un) from the system" ;; esac
# Odrzucona aplikacja dostaje inną nazwę: notarize.sh i zrob_dmg szukają moduleONE.app, więc nie da się jej spakować
# ani notaryzować ręcznie; zostaje do obejrzenia.
odrzuc() {  # <ścieżka>
  rm -rf "$1.rejected"; mv "$1" "$1.rejected" 2>/dev/null || rm -rf "$1"
}
kontrole_aplikacji() {
  krok "4. Checks of the finished app"
  ( unset MO_UZYTKOWNIK; export HOME="$DOM"
    sprawdz_gotowa_aplikacje "$APP" "$KANAL" "$FEED" "$W" "$KORZEN" ) || koniec "the finished app failed the checks above"
  bramka_bundla "$APP" "$NARZ" "$KORZEN" "$DR" "$DRZEWO" \
    || { odrzuc "$APP"; koniec "the finished app failed the bundle checks above: nothing was packed (kept for inspection as $APP.rejected)"; }
  ok "bundle checks: no forbidden strings, traces or source repository name; files and BUILDINFO from the export tree"
}

# Krótki katalog w /private/tmp (gniazda UNIX testów dymnych; ścieżka bez dowiązań, więc mapa ścieżek jest jedna).
W=$(mktemp -d /private/tmp/mo-dmg.XXXXXX) || koniec "could not create a work folder in /private/tmp"
MNT=""
sprzataj() {
  if [ -n "$MNT" ] && [ -d "$MNT" ]; then hdiutil detach -quiet "$MNT" 2>/dev/null || hdiutil detach -quiet -force "$MNT" 2>/dev/null || true; fi
  rm -rf "$W"
}
trap sprzataj EXIT
mkdir -p "$W/e"
if [ -n "$ATRAPA" ]; then
  krok "2–3. Test stand-in (MO_DMG_ATRAPA_BUDOWY): export tree and app"
  "$ATRAPA" "$W/e" "$OUT" "$KANAL" "$FEED" || koniec "the test stand-in failed"
  DRZEWO=$(cat "$W/e/odcisk" 2>/dev/null || true); DR="$W/e/drzewo"; NARZ="$KORZEN/scripts/publikacja"; APP="$OUT/moduleONE.app"
  kontrole_aplikacji
  info "test stand-in: checks passed, no image is made in this mode"; exit 0
fi

# ── 2. Drzewo eksportu i jego bramki ────────────────────────────────────────────────────────────────────────────
krok "2. Export tree of ${SHA:0:12} for $REPO_WYDAN (channel $KANAL) and its checks"
for t in npm node hdiutil codesign ditto shasum python3 rsync; do command -v "$t" >/dev/null 2>&1 || koniec "missing tool: $t"; done
xcrun --find swift >/dev/null 2>&1 || koniec "Swift is missing (xcode-select --install)"
NODE_MAJ=$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)
[ "$NODE_MAJ" -ge 22 ] 2>/dev/null || koniec "Node 22 or later is needed on the build Mac (this one: $(node -v 2>/dev/null || echo none))"
VSRC=${MO_VENDOR_DIR:-$EKRANIK_ROOT/vendor}
if [ ! -d "$VSRC/node" ]; then
  WSP=$(cd "$KORZEN" && cd "$(git rev-parse --git-common-dir)/.." && pwd)
  [ -d "$WSP/apps/macos/vendor/node" ] && VSRC="$WSP/apps/macos/vendor"
fi
[ -d "$VSRC/node" ] || koniec "no vendor/ with node and Sparkle ($VSRC): run apps/macos/scripts/fetch-vendor.sh first"
eksport_drzewo_wydania "$KORZEN" "$SHA" "$REPO_WYDAN" "$KANAL" "$W/e" 2>&1 | sed 's/^/  /'
[ "${PIPESTATUS[0]}" = 0 ] || koniec "the export tree of ${SHA:0:12} failed a check above: nothing was built"
DRZEWO=$(cat "$W/e/odcisk"); SRC="$W/e/skan"; DR="$W/e/drzewo"; NARZ="$W/e/zrodlo/scripts/publikacja"
[[ $DRZEWO =~ ^[0-9a-f]{40}$ ]] && [ "$(git -C "$SRC" rev-parse 'HEAD^{tree}')" = "$DRZEWO" ] \
  && [ -z "$(git -C "$SRC" status --porcelain)" ] || koniec "the build tree is not the checked export tree"
ok "export tree ${DRZEWO:0:12}: export checks passed; the app is built from exactly this tree"
mkdir -p "$SRC/apps/macos/vendor"
for v in "$VSRC"/*; do
  [ -e "$v" ] || continue
  cp -cR "$v" "$SRC/apps/macos/vendor/" 2>/dev/null || cp -R "$v" "$SRC/apps/macos/vendor/" || koniec "could not copy $v"
done
ok "vendor/ from $VSRC (checked against vendor.lock by make-app.sh)"
# Wyniki poprzednich wydań (appcast, notaryzacje, DR) czyta make-app.sh z <aplikacja>/dist: ten sam katalog co repo.
mkdir -p "$EKRANIK_ROOT/dist"
ln -s "$EKRANIK_ROOT/dist" "$SRC/apps/macos/dist"
printf '/apps/macos/dist\n' >> "$SRC/.git/info/exclude"
( cd "$SRC/core" && npm ci --no-audit --no-fund --prefer-offline ) >"$W/npm-ci.log" 2>&1 \
  || { tail -20 "$W/npm-ci.log" >&2; koniec "npm ci in the export tree failed"; }
[ -z "$(git -C "$SRC" status --porcelain)" ] || koniec "npm ci changed files of the export tree"
ok "npm ci (core/package-lock.json of the export tree)"

# ── 3. Budowa aplikacji ─────────────────────────────────────────────────────────────────────────────────────────
krok "3. make-app.sh: release arm64, portable, service with channel $KANAL"
ARGS=(--podpis "$TRYB" --buduj-demona --przenosny --odcisk-eksportu "$DRZEWO" --core "$SRC/core" --wyjscie "$OUT" --sparkle-feed "$FEED")
[ -z "$KLUCZ" ] || ARGS+=(--sparkle-klucz "$KLUCZ")
[ $BEZ_STER = 0 ] || ARGS+=(--bez-sterownika)
[ $SZYBKO = 0 ] || ARGS+=(--bez-testow-demona)
touch "$W/start"
if ! ( unset MO_CORE MO_AKTUALIZATOR MO_ENABLER_DIR MO_VENDOR_LOCK MO_UZYTKOWNIK
       export MO_RELEASE_CHANNEL="$KANAL" MO_VENDOR_DIR="$SRC/apps/macos/vendor"
       [ "$TRYB" = adhoc ] || export MODULEONE_SIGN_ID="$ID" MODULEONE_TEAM_ID="$TEAM"
       "$SRC/apps/macos/scripts/make-app.sh" "${ARGS[@]}" ); then
  if [ "$TRYB" = devid ] && [ -f "$OUT/daemon-tests.log" ] && [ "$OUT/daemon-tests.log" -nt "$W/start" ] \
     && ! grep -q '== 12\. DMG' "$OUT/make-app.log" 2>/dev/null; then
    blad "the service tests failed (list above, log: $OUT/daemon-tests.log)."
    info "A few service tests depend on timing and can fail when the Mac is busy. Run the failing test file alone"
    info "in the source repository (cd core && npm run test:daemon), and when it passes, run this build again."
    info "A test that fails again is a real failure: fix it, do not skip it."
  fi
  koniec "make-app.sh failed (log: $OUT/make-app.log)"
fi
APP="$OUT/moduleONE.app"
[ -d "$APP/Contents" ] || koniec "make-app.sh finished but $APP is missing"
[ "$(git -C "$SRC" rev-parse 'HEAD^{tree}')" = "$DRZEWO" ] && [ -z "$(git -C "$SRC" status --porcelain)" ] \
  || koniec "the build changed the export tree"

# ── 4. Kontrole gotowej aplikacji ───────────────────────────────────────────────────────────────────────────────
kontrole_aplikacji
V=$(codesign --verify --deep --strict --verbose=2 "$APP" 2>&1) || { printf '%s\n' "$V" | sed 's/^/    /' >&2; koniec "codesign --verify --deep --strict rejects $APP"; }
ok "codesign --verify --deep --strict: valid on disk, satisfies its Designated Requirement"

# ── 5. Obraz i podpis ───────────────────────────────────────────────────────────────────────────────────────────
krok "5. Disk image: $DMG_NAZWA"
DMG="$OUT/$DMG_NAZWA"
case "$TRYB:$PROFIL" in
  adhoc:*)
    zrob_dmg "$APP" "$DMG" - modularOS || koniec "the disk image failed" ;;
  devid:)
    zrob_dmg "$APP" "$DMG" "$ID" modularOS || koniec "the disk image failed"
    spctl --assess --type open --context context:primary-signature "$DMG" >/dev/null 2>&1 \
      && uwaga "Gatekeeper already accepts the image" \
      || info "Gatekeeper rejects the image until it is notarized (expected without MODULEONE_NOTARY_PROFILE)" ;;
  *)
    ( export MODULEONE_SIGN_ID="$ID" MODULEONE_TEAM_ID="$TEAM" MODULEONE_NOTARY_PROFILE="$PROFIL" \
             MO_DMG_NAZWA="$DMG_NAZWA" MO_DMG_WOLUMIN=modularOS
      "$SRC/apps/macos/scripts/notarize.sh" "$OUT" ) \
      || koniec "notarization stopped (the message above names the step). Fix it, then run apps/macos/scripts/notarize.sh \"$OUT\" with the same variables: an accepted round is not sent again" ;;
esac
[ -f "$DMG" ] && [ -f "$DMG.sha256" ] || koniec "missing $DMG or $DMG.sha256"
# Bramka na obrazie: aplikacja z zamontowanego obrazu (tylko do odczytu) i cały wolumin bez nazwy repo prywatnego.
# Wzorzec nazwy sklejony z dwóch napisów (jak PRYW_NAZWA w test-dmg.sh): przepięcie nazw w eksporcie go nie rusza.
MNT="$W/mnt"; mkdir -p "$MNT"
hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$DMG" || { MNT=""; koniec "could not mount $DMG read-only"; }
kontrola_obrazu "$MNT" "$DMG" "$APP" "$TRYB" "$PROFIL" "$OUT" "$NARZ" "$KORZEN" "$DR" "$DRZEWO" 'klemensgc/modular''os([^A-Za-z0-9_-]|$)' \
  || { hdiutil detach -quiet "$MNT" 2>/dev/null || true; MNT=""; koniec "the image failed the checks above: nothing to publish"; }
hdiutil detach -quiet "$MNT" || koniec "could not unmount $MNT"
MNT=""
ok "the app inside the image passed the same checks; the image names no source repository"
printf 'channel\t%s\ncommit\t%s\nexport_tree\t%s\nversion\t%s\nbuild\t%s\nsignature\t%s\nnotarized\t%s\ndmg\t%s\nsha256\t%s\nrepo\t%s\n' \
  "$KANAL" "$SHA" "$DRZEWO" "$VER" "$NUM" "$TRYB" "$([ -n "$PROFIL" ] && echo yes || echo no)" "$DMG_NAZWA" \
  "$(cut -d' ' -f1 < "$DMG.sha256")" "$REPO_WYDAN" > "$OUT/WYDANIE.tsv"
ok "$DMG_NAZWA ($(du -h "$DMG" | cut -f1 | tr -d ' ')), SHA-256 $(cut -c1-16 < "$DMG.sha256")… → $DMG_NAZWA.sha256"

# ── 6. Podsumowanie ─────────────────────────────────────────────────────────────────────────────────────────────
krok "6. Summary"
echo "  Image:   $DMG"
echo "  SHA-256: $DMG.sha256"
echo "  Release: $OUT/WYDANIE.tsv (channel $KANAL, export tree ${DRZEWO:0:12})"
case "$TRYB:$PROFIL" in
  adhoc:*)
    echo
    echo "  unsigned build: for local inspection only"
    echo "  Do not publish it: macOS blocks an ad hoc app downloaded from the internet." ;;
  devid:)
    echo
    echo "  Signed with a Developer ID but NOT notarized: macOS blocks it after download. Do not publish it."
    echo "  The pre-notarization check (syspolicy_check notary-submission) is not resolved: only notarization"
    echo "  and the check after stapling the ticket decide it." ;;
  *)
    echo
    if gotowa_do_publikacji "$APP"; then
      echo "  Notarized and stapled. Next: apps/macos/scripts/wpis-appcastu.sh --kanal $KANAL \"$OUT\"," \
        "then attach $DMG_NAZWA and appcast.xml to release v$VER in $REPO_WYDAN."
    else
      uwaga "Notarized and stapled, but NOT ready to publish: the app has no first-run support yet"
      echo "  (BUILDINFO.json without \"firstRunReady\": true). Do not attach this image to a release;"
      echo "  wpis-appcastu.sh refuses it."
    fi ;;
esac
gotowa_do_publikacji "$APP" || BRAK+=("first-run support in the app: BUILDINFO.json with \"firstRunReady\": true (wpis-appcastu.sh refuses the image without it)")
if [ ${#BRAK[@]} -gt 0 ]; then
  echo "  Missing before an image can be published:"
  for b in "${BRAK[@]}"; do echo "    - $b"; done
fi
