#!/bin/bash
# One command: build and sign modularOS on your own Mac. Installing for the first time? Read INSTALL.md.
#
# Usage:
#   scripts/zbuduj.sh [--instaluj] [--cel /Applications | ~/Applications] [--tozsamosc "<name>"]
#                     [--sterownik <driver .pkg>] [--zmien-podpis] [--bez-gpg] [--bez-npm-ci] [--testy] [--sprawdz]
#
#   --instaluj          (install) after the build, copies the app to the target folder (default /Applications).
#                       The previous version is first moved to ~/modularOS-kopie/. Refuses while it is running.
#   --cel <folder>      (target) /Applications (default) or ~/Applications. Anything else is refused: the app
#                       only runs from these two folders.
#   --tozsamosc <name>  (identity) local signing identity (default "modularOS Local Signing"; created if missing).
#                       Or your Developer ID, exactly "Developer ID Application: <name> (<TEAMID>)": see "Source
#                       builds signed with your Developer ID" below.
#   --zmien-podpis      (change signature) allow replacing an app signed with a different certificate (see
#                       "Signature guard" below).
#   --sterownik <file>  (driver) bundles the moduleONE display driver package, which is not part of this
#                       repository. Without it the build is "Notch only": the widget at the notch, no display.
#                       The old flag name --pkg works the same way.
#   --bez-gpg           (no gpg) downloads Node without checking its GPG signature (HTTPS and the checksum pinned
#                       in vendor.lock are still checked). Turned on automatically when gpg is not installed.
#   --bez-npm-ci        (no npm ci) skips npm ci in core/ (when core/node_modules is already up to date).
#   --testy             (tests) also runs the full daemon unit test suite (Node and Python) on the bundled node.
#                       For developers and for checks before merging. Without it the build runs only the smoke
#                       tests S1–S4 and the bundle checks: unit tests check the code (CI and review do that), smoke
#                       tests check that the built app works on this Mac.
#   --sprawdz           (check) only checks the tools and says what it would do. Installs and changes nothing.
#
# What it does, in order:
#   1. Checks macOS 14+, Apple Silicon, the Xcode command line tools, swift, the macOS SDK, Node 22+, npm, git,
#      openssl, security. With --instaluj it also checks the target (signature guard, running app, port 47823).
#      macOS SDK: Command Line Tools whose default SDK is macOS 27 or newer cannot compile the app's SwiftUI views
#      without the full Xcode (the SwiftUIMacros compiler plugin ships only with Xcode). Then the build uses the
#      newest installed macOS 26.x SDK (SDKROOT for the whole build, one line in the output), or stops before
#      building with exit code 4 when there is none. With the full Xcode nothing changes; your own SDKROOT wins.
#   2. npm ci in core/ (downloads the dependencies pinned in package-lock.json).
#   3. App components in apps/macos/vendor/ (Node for the bundle and Sparkle; the driver only with --sterownik):
#      apps/macos/scripts/fetch-vendor.sh, when vendor/ does not match vendor.lock.
#   4. A local signing identity in the login keychain (self-signed "Code Signing" certificate), if missing.
#      A stable signature keeps the macOS permissions (microphone, screen recording, accessibility) across builds.
#   5. apps/macos/scripts/make-app.sh --podpis lokalny "<name>" --buduj-demona [--bez-sterownika]
#      [--bez-testow-demona unless --testy].
#   6. Optionally (--instaluj) the copy to the target folder.
#
# Signature guard: when the target already holds an app signed with a different certificate than the chosen
# identity, the script refuses (exit code 3), because replacing it would reset the macOS permissions and the
# keychain access. Pass the identity of the installed app with --tozsamosc "<name>", or add --zmien-podpis.
#
# Source builds signed with your Developer ID: --tozsamosc "Developer ID Application: <name> (<TEAMID>)" (the
# identity must already be in the keychain; this script never creates one). The app is built and checked as a local
# build (signed "modularOS Local Signing" first), then signed again with the Developer ID, inside out, with the same
# entitlements, and checked: every level signed by that identity with that Team ID, the designated requirement with
# the Team ID, no ready-app markers, no real Sparkle key. It is not notarized and Sparkle stays off. With --instaluj
# the downloadable app from the .dmg is never replaced, and over an app of the same identity the designated
# requirement must not change (the same text, and codesign --verify -R passes). Switching a copy from the local
# identity once: add --instaluj --zmien-podpis; the local identity of the replaced copy is recorded in the updater's
# state folder (developer-id-poprzednia), and aktualizuj.sh --przywroc goes back only to a backup signed with it.
#
# Exit codes: 0 done · 1 build or tool error · 2 bad option · 3 refused by the guard or the app is running
#             · 4 the macOS SDK of these Command Line Tools can't build the app and no macOS 26 SDK is installed.
# This is a local build for your own Mac, signed with a local certificate or your own Developer ID (no notarization).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP_DIR="$ROOT/apps/macos"
CORE="$ROOT/core"
source "$ROOT/scripts/lib-zbuduj.sh"

if [ -t 1 ]; then b=$'\033[1m'; g=$'\033[32m'; y=$'\033[33m'; r=$'\033[31m'; d=$'\033[2m'; n=$'\033[0m'; else b= g= y= r= d= n=; fi
krok()  { echo; echo "${b}== $1${n}"; }
ok()    { echo "  ${g}OK${n}  $1"; }
uwaga() { echo "  ${y}!!${n}  $1"; }
info()  { echo "  ${d}$1${n}"; }
blad()  { echo "  ${r}ERROR${n} $1" >&2; }
koniec(){ blad "$1"; exit "${2:-1}"; }
# Brak narzędzia: to samo zdanie co dotąd i jedno więcej o instalatorze startowym (WP-ENABLER-etap2 D-9).
START_SH="$ROOT/start.sh"; case "$START_SH" in "$HOME"/*) START_SH="~/${START_SH#"$HOME"/}" ;; esac
brak()  { blad "$1"; echo "       Easiest: bash $START_SH installs whatever is missing (INSTALL.md)." >&2; exit 1; }
pomoc() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }

PKG=""; BEZ_GPG=0; INSTALUJ=0; NPM_CI=1; SPRAWDZ=0; TESTY=0; NAZWA="modularOS Local Signing"; CEL_ARG=/Applications; ZMIEN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --sterownik|--pkg) [ $# -ge 2 ] && [ -n "$2" ] || koniec "after $1 give the path to UsbDisplayV1.2.0.pkg" 2; PKG=$2; shift ;;
    --tozsamosc) [ $# -ge 2 ] && [ -n "$2" ] || koniec "after --tozsamosc give a name" 2; NAZWA=$2; shift ;;
    --cel) [ $# -ge 2 ] && [ -n "$2" ] || koniec "after --cel give /Applications or ~/Applications" 2; CEL_ARG=$2; shift ;;
    --zmien-podpis) ZMIEN=1 ;;
    --bez-gpg) BEZ_GPG=1 ;;
    --instaluj) INSTALUJ=1 ;;
    --bez-npm-ci) NPM_CI=0 ;;
    --sprawdz) SPRAWDZ=1 ;;
    --testy) TESTY=1 ;;
    -h|--help) pomoc; exit 0 ;;
    *) koniec "unknown option: $1 (help: scripts/zbuduj.sh --help)" 2 ;;
  esac
  shift
done
CEL=$(cel_instalacji "$CEL_ARG") \
  || koniec "--cel \"${CEL_ARG}\": the app runs only from /Applications or ~/Applications (anywhere else it shows only the \"Move\" screen)" 2
CEL_APP="$CEL/$NAZWA_APP"
STAN_AKT="$HOME/Library/Application Support/modularOS/update"   # katalog stanu aktualizatora (scripts/aktualizuj.sh)
if [ -n "$PKG" ]; then
  case "$PKG" in /*) ;; *) PKG="$PWD/$PKG" ;; esac
  [ -f "$PKG" ] || koniec "no such file: $PKG" 2
fi
DEVID=""; TEAM=""
case "$NAZWA" in
  -) koniec "--tozsamosc: \"-\" is an ad hoc signature, not an identity" 2;;
  "Developer ID Application: "*)
    TEAM=$(zespol_developer_id "$NAZWA") \
      || koniec "--tozsamosc: give the exact Developer ID, \"Developer ID Application: <name> (<TEAMID>)\" (as security find-identity -v -p codesigning shows it)" 2
    DEVID=$NAZWA; NAZWA="modularOS Local Signing" ;;   # budowa lokalna, potem przepodpisanie (krok 5b)
esac
TOZ_POKAZ=${DEVID:-$NAZWA}
STER_ARGS=(--bez-sterownika); [ -n "$PKG" ] && STER_ARGS=()

# ── 1. Narzędzia ───────────────────────────────────────────────────────────────────────────────────────────────
krok "1. Tools"
[ "$(uname -s)" = Darwin ] || koniec "this works only on macOS"
[ "$(uname -m)" = arm64 ] || koniec "needs a Mac with Apple Silicon (arm64); this one is $(uname -m)"
MACOS=$(sw_vers -productVersion)
[ "${MACOS%%.*}" -ge 14 ] 2>/dev/null || koniec "needs macOS 14 or later; this one has $MACOS"
ok "macOS $MACOS, Apple Silicon"
xcode-select -p >/dev/null 2>&1 || brak "Xcode Command Line Tools are missing: run xcode-select --install, then run this again"
command -v swift >/dev/null 2>&1 || brak "swift is missing (Command Line Tools: xcode-select --install)"
ok "Xcode tools: $(xcode-select -p), $(swift --version 2>/dev/null | head -1 | sed 's/^.*Swift version /Swift /; s/ (.*//')"
# SDK macOS (mo_sdk_check z lib-zbuduj.sh). MO_SDK_ROOT = sztuczny korzeń przed ścieżkami systemowymi (testy).
declare -F mo_sdk_check >/dev/null || koniec "the macOS SDK check is missing: $ROOT/enabler/bin/modularos-setup must be in the repository"
SDK_RC=0; mo_sdk_check "${MO_SDK_ROOT:-}" || SDK_RC=$?
case "$SDK_DECISION" in
  older)
    export SDKROOT="$SDK_PATH"
    ok "macOS SDK $SDK_VERSION: the default macOS $SDK_DEFAULT SDK of these Command Line Tools can't compile SwiftUI views without the full Xcode, so this build uses $SDK_PATH" ;;
  none)
    mo_sdk_way
    koniec "the macOS $SDK_DEFAULT SDK of these Command Line Tools can't compile SwiftUI views without the full Xcode, and no macOS 26 SDK is installed. $SDK_WAY, then run this again." 4 ;;
  manual)
    ok "macOS SDK: SDKROOT=$SDK_PATH (yours, used as is)"
    # Ręczne SDKROOT wygrywa; ostrzegamy tylko, gdy bez niego budowa wzięłaby inne SDK, a ono samo ma wersję 27+.
    SDK_AUTO=$(unset SDKROOT; mo_sdk_check "${MO_SDK_ROOT:-}" >/dev/null 2>&1; printf '%s' "$SDK_DECISION")
    SDK_RECZNE=$(cd "$SDK_PATH" 2>/dev/null && pwd -P || true); SDK_RECZNE=${SDK_RECZNE##*/MacOSX}; SDK_RECZNE=${SDK_RECZNE%.sdk}
    case "$SDK_AUTO:$SDK_RECZNE" in
      older:2[7-9]*|none:2[7-9]*|older:[3-9][0-9]*|none:[3-9][0-9]*)
        uwaga "SDKROOT points to the macOS $SDK_RECZNE SDK, which these Command Line Tools can't use for SwiftUI views without the full Xcode."
        uwaga "If the build fails, run it again without SDKROOT (unset SDKROOT): this script then picks a macOS 26 SDK by itself." ;;
    esac ;;
  *) if [ -n "$SDK_DEFAULT" ]; then ok "macOS SDK $SDK_DEFAULT"; fi ;;
esac
command -v node >/dev/null 2>&1 || brak "Node.js is missing (version 22 or later): https://nodejs.org or brew install node"
NODE_MAJ=$(node -p 'process.versions.node.split(".")[0]')
[ "$NODE_MAJ" -ge 22 ] || brak "Node $(node -v) is too old: version 22 or later is needed"
command -v npm >/dev/null 2>&1 || brak "npm is missing (it comes with Node.js)"
ok "Node $(node -v), npm $(npm -v)"
for t in git curl shasum tar codesign security pkgutil; do command -v "$t" >/dev/null 2>&1 || brak "missing tool: $t"; done
OPENSSL=/usr/bin/openssl; [ -x "$OPENSSL" ] || OPENSSL=$(command -v openssl || true)
[ -n "$OPENSSL" ] || brak "openssl is missing (needed for the local signing identity)"
ok "git, curl, codesign, security, $("$OPENSSL" version)"
if command -v python3 >/dev/null 2>&1; then
  ok "python3 (daemon hook tests)"
else
  uwaga "no usable python3: the daemon's Python tests will be skipped"
fi
if [ $BEZ_GPG = 0 ] && ! command -v gpg >/dev/null 2>&1; then
  BEZ_GPG=1
  info "Node GPG signature check skipped (no gpg). The SHA-256 from vendor.lock is still checked."
elif [ $BEZ_GPG = 0 ] && gpg_sciezka_za_dluga "$APP_DIR"; then
  BEZ_GPG=1
  info "Node GPG signature check skipped (the repo path is too deep: the gpg-agent socket would exceed 103 characters). The SHA-256 from vendor.lock is still checked."
fi
if [ -n "$PKG" ]; then ok "module driver: $PKG"; else ok "\"Notch only\" build: no module driver (add it with --sterownik)"; fi

VENDOR_OK=0; "$APP_DIR/scripts/fetch-vendor.sh" --sprawdz ${STER_ARGS[@]+"${STER_ARGS[@]}"} >/dev/null 2>&1 && VENDOR_OK=1
TOZ=0; /usr/bin/security find-identity -p codesigning 2>/dev/null | grep -qF -- "\"$NAZWA\"" && TOZ=1
if [ -n "$DEVID" ]; then
  # Developer ID: ważna tożsamość z pęku (find-identity -v); ten skrypt jej nie tworzy. MO_SECURITY: atrapa w testach.
  "${MO_SECURITY:-/usr/bin/security}" find-identity -v -p codesigning 2>/dev/null | grep -qF -- "\"$DEVID\"" \
    || koniec "\"${DEVID}\" is not a valid signing identity in the keychain (security find-identity -v -p codesigning)"
  ok "Developer ID \"${DEVID}\" (Team ID $TEAM) is in the keychain"
fi

# Miejsce docelowe: sprawdzane PRZED budową, żeby odmowa nie kosztowała kilku minut.
if [ $INSTALUJ = 1 ]; then
  krok "Destination: $CEL_APP"
  if [ -d "$CEL_APP" ]; then
    if [ -n "$DEVID" ]; then straznik_developer_id "$CEL_APP" "$DEVID" "$TEAM" "$ZMIEN" || exit 3
    else straznik_podpisu "$CEL_APP" "$NAZWA" "$ZMIEN" || exit 3; fi
    ok "installed app signed by: »$(autorytet_podpisu "$CEL_APP")«"
    if pgrep -f "$CEL_APP/Contents/MacOS/" >/dev/null 2>&1; then
      koniec "$NAZWA_APP is running. Quit it from its menu (Quit modularOS), then run the same command again." 3
    fi
  else
    ok "no earlier installation"
  fi
  PORT=$(port_tablicy "$CEL_APP")
  case "$PORT" in
    other*) uwaga "Another daemon holds the board port 127.0.0.1:${MO_PORT_TABLICY:-47823} (another macOS account or an old installation; ${PORT#other: })."
            uwaga "Quit it before you start the app. The build goes on." ;;
    *) ok "board port ${MO_PORT_TABLICY:-47823}: ${PORT}" ;;
  esac
fi

if [ $SPRAWDZ = 1 ]; then
  krok "Plan (--sprawdz: nothing is changed)"
  if [ $NPM_CI = 1 ]; then info "2. npm ci in core/ (network)"; else info "2. skipped (--bez-npm-ci)"; fi
  if [ $VENDOR_OK = 1 ]; then info "3. vendor/ matches vendor.lock: nothing to download"
  else info "3. apps/macos/scripts/fetch-vendor.sh $([ -n "$PKG" ] && echo "--pkg $PKG" || echo "--bez-sterownika")$([ $BEZ_GPG = 1 ] && echo ' --bez-gpg') (network, about 44 MB)"; fi
  if [ $TOZ = 1 ]; then info "4. identity \"${NAZWA}\" is in the keychain"
  else info "4. will create the identity \"${NAZWA}\" in the login keychain"; fi
  info "5. apps/macos/scripts/make-app.sh --podpis lokalny \"$NAZWA\" --buduj-demona$([ -z "$PKG" ] && echo ' --bez-sterownika')$([ $TESTY = 1 ] || echo ' --bez-testow-demona')"
  if [ $TESTY = 1 ]; then info "   tests: smoke tests S1–S4 and the full unit test suite (--testy)"; else info "   tests: smoke tests S1–S4 only (unit tests: add --testy)"; fi
  if [ -z "$PKG" ]; then info "   module driver: no (\"Notch only\" build)"; else info "   module driver: yes ($PKG)"; fi
  if [ -n "${SDKROOT:-}" ]; then info "   macOS SDK: SDKROOT=$SDKROOT"; else info "   macOS SDK: the default one${SDK_DEFAULT:+ ($SDK_DEFAULT)}"; fi
  if [ -n "$DEVID" ]; then info "5b. sign again with \"${DEVID}\" (Team ID $TEAM): not notarized, Sparkle stays off"; fi
  if [ -n "$DEVID" ] && [ $INSTALUJ = 1 ] && [ -d "$CEL_APP" ]; then
    info "6a. record the installed app's local identity (if it has one) in $STAN_AKT/developer-id-poprzednia"; fi
  if [ $INSTALUJ = 1 ]; then info "6. copy to $CEL_APP (the old version goes to ~/modularOS-kopie/)"; else info "6. no installation (add --instaluj)"; fi
  exit 0
fi

# ── 2. Zależności rdzenia ──────────────────────────────────────────────────────────────────────────────────────
krok "2. Core dependencies (core/)"
if [ $NPM_CI = 1 ]; then
  ( cd "$CORE" && npm ci --no-audit --no-fund ) || koniec "npm ci in core/ failed (network? Node version?)"
  ok "npm ci in core/"
else
  [ -d "$CORE/node_modules" ] || koniec "--bez-npm-ci was given but core/node_modules does not exist: run without this flag"
  info "skipped (--bez-npm-ci)"
fi

# ── 3. Vendor ──────────────────────────────────────────────────────────────────────────────────────────────────
krok "3. App components (apps/macos/vendor/)"
if [ $VENDOR_OK = 1 ]; then
  ok "vendor/ matches vendor.lock"
else
  ARGS=(); if [ -n "$PKG" ]; then ARGS+=(--pkg "$PKG"); else ARGS+=(--bez-sterownika); fi
  [ $BEZ_GPG = 1 ] && ARGS+=(--bez-gpg)
  "$APP_DIR/scripts/fetch-vendor.sh" "${ARGS[@]}" || koniec "fetch-vendor.sh failed (see the message above)"
  "$APP_DIR/scripts/fetch-vendor.sh" --sprawdz ${STER_ARGS[@]+"${STER_ARGS[@]}"} >/dev/null \
    || koniec "vendor/ still does not match vendor.lock after the download"
  ok "vendor/ downloaded and checked"
fi


# ── 4. Lokalna tożsamość podpisu ───────────────────────────────────────────────────────────────────────────────
krok "4. Local signing identity \"${NAZWA}\""
if [ $TOZ = 1 ]; then
  ok "it is in the keychain"
else
  info "Creating a self-signed \"Code Signing\" certificate in the login keychain (valid for 10 years)."
  info "The system does not trust it and does not need to: codesign signs with it, and Gatekeeper does not check a local build."
  TMP=$(mktemp -d -t modularos-podpis); trap 'rm -rf "$TMP"' EXIT
  ( umask 077
    cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = $NAZWA
[v3]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
    "$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
      -keyout "$TMP/klucz.pem" -out "$TMP/cert.pem" >/dev/null 2>&1
    HASLO=$("$OPENSSL" rand -hex 16)
    # security import czyta PKCS#12 tylko w starszym szyfrowaniu: LibreSSL (/usr/bin/openssl) robi je domyślnie,
    # OpenSSL 3 wymaga -legacy.
    LEG=(); "$OPENSSL" version | grep -q '^OpenSSL 3' && LEG=(-legacy)
    "$OPENSSL" pkcs12 -export ${LEG[@]+"${LEG[@]}"} -inkey "$TMP/klucz.pem" -in "$TMP/cert.pem" -name "$NAZWA" \
      -out "$TMP/tozsamosc.p12" -passout "pass:$HASLO" >/dev/null 2>&1
    /usr/bin/security import "$TMP/tozsamosc.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$HASLO" \
      -T /usr/bin/codesign >/dev/null
  ) || koniec "could not create the signing identity (openssl or security import); the login keychain must be unlocked"
  rm -rf "$TMP"; trap - EXIT
  /usr/bin/security find-identity -p codesigning 2>/dev/null | grep -qF -- "\"$NAZWA\"" \
    || koniec "the identity \"${NAZWA}\" did not show up in security find-identity -p codesigning"
  ok "created in the login keychain"
fi
uwaga "On the first signature macOS shows a keychain window asking for access to the key \"${NAZWA}\"."
uwaga "Click \"Always Allow\" (not \"Allow\") and enter your Mac login password. make-app.sh waits up to 120 s for this."


# ── 5. Budowa ──────────────────────────────────────────────────────────────────────────────────────────────────
krok "5. Building the app (make-app.sh, a few minutes: compile, sign, smoke tests$([ $TESTY = 1 ] && echo ', unit tests'))"
VER=$(tr -d '[:space:]' < "$APP_DIR/VERSION"); NUM=$(tr -d '[:space:]' < "$APP_DIR/BUILDNUMBER")
OUT="$APP_DIR/dist/moduleONE/$VER-$NUM"
MAKE_ARGS=(--podpis lokalny "$NAZWA" --buduj-demona --core "$CORE" --wyjscie "$OUT")
[ -z "$PKG" ] && MAKE_ARGS+=(--bez-sterownika)
[ $TESTY = 1 ] || MAKE_ARGS+=(--bez-testow-demona)
MO_CORE="$CORE" "$APP_DIR/scripts/make-app.sh" "${MAKE_ARGS[@]}" \
  || koniec "make-app.sh failed; log: $OUT/make-app.log"
APP=$(ls -d "$OUT"/*.app 2>/dev/null | head -1)
[ -n "$APP" ] && [ -d "$APP" ] || koniec "make-app.sh finished, but there is no app in $OUT"
[ "$(basename "$APP")" = "$NAZWA_APP" ] || koniec "make-app.sh built $(basename "$APP"), but the installation expects $NAZWA_APP"
ok "done: $APP"
if [ $TESTY = 1 ]; then ok "Smoke tests: PASS. Unit tests: PASS."; else ok "Smoke tests: PASS. Unit tests: not run (use --testy)."; fi

# ── 5b. Podpis Developer ID (tylko z --tozsamosc "Developer ID Application: …") ─────────────────────────────────
if [ -n "$DEVID" ]; then
  krok "5b. Signing again with \"${DEVID}\" (not notarized; Sparkle stays off)"
  uwaga "The first signature with this Developer ID may open a keychain window for its key: click \"Always Allow\"."
  przepodpisz_developer_id "$APP" "$DEVID" "$APP_DIR/entitlements/moduleONE.dev.entitlements" "$APP_DIR/entitlements/node.entitlements" \
    || koniec "signing with \"${DEVID}\" failed (see above); the build in $OUT is not usable"
  sprawdz_budowe_developer_id "$APP" "$DEVID" "$TEAM" \
    || koniec "the app signed with \"${DEVID}\" failed the checks above; nothing was installed"
  ok "signed by \"${DEVID}\", Team ID $TEAM: every level valid, designated requirement with the Team ID, no ready-app markers"
fi

podsumowanie() {
  # Wywołany przez instalator (modularos-setup run): jedno zakończenie drukuje instalator, nie my.
  if [ "${MO_ZBUDUJ_CICHO:-}" = 1 ]; then ok "aplikacja: $1"; return 0; fi
  echo
  echo "${b}App: $1${n}"
  # `open` z terminala agenta (Claude Code, Codex) przekazuje aplikacji jego zmienne (CLAUDECODE=1…).
  echo "Open it from Finder or the Dock (from an agent's terminal: env -i HOME=\"\$HOME\" PATH=/usr/bin:/bin open \"$1\")"
  echo "On first launch the app shows the \"Connect your agents\" screen: one click connects your agents and turns on the widget."
  echo "Obsidian, vault and plugin are an add-on (off by default): menu bar icon › Set Up…  By hand (plan B): INSTALL.md"
}

# ── 6. Instalacja (opcjonalnie) ────────────────────────────────────────────────────────────────────────────────
if [ $INSTALUJ = 0 ]; then
  info "Not installed. Started from dist/, the app shows only the \"Move\" screen (it runs only from /Applications"
  info "or ~/Applications). Install it: scripts/zbuduj.sh --bez-npm-ci --instaluj$([ "$TOZ_POKAZ" != "modularOS Local Signing" ] && echo " --tozsamosc \"$TOZ_POKAZ\"")"
  podsumowanie "$APP"
  exit 0
fi
krok "6. Installing: $CEL_APP"
if [ -n "$DEVID" ]; then
  straznik_developer_id "$CEL_APP" "$DEVID" "$TEAM" "$ZMIEN" || exit 3
  dr_jak_zainstalowana "$APP" "$CEL_APP" "$DEVID" || exit 3
  # Przestawienie z tożsamości lokalnej: aktualizuj.sh --przywroc wróci tylko do kopii z tą tożsamością.
  PRZED=$(autorytet_podpisu "$CEL_APP" 2>/dev/null || true)
  ZP=0; zapisz_poprzednia_tozsamosc "$STAN_AKT" "$CEL_APP" || ZP=$?
  case $ZP in
    0) ok "recorded the local identity before the switch, »${PRZED}«: aktualizuj.sh --przywroc goes back only to a backup signed with it" ;;
    2) koniec "could not record the local identity before the switch in $STAN_AKT (a link, not yours, or writable by others); nothing was installed" 3 ;;
  esac
else
  straznik_podpisu "$CEL_APP" "$NAZWA" "$ZMIEN" || exit 3
fi
if pgrep -f "$CEL_APP/Contents/MacOS/" >/dev/null 2>&1; then
  koniec "$NAZWA_APP is running. Quit it from its menu (Quit modularOS), then run: scripts/zbuduj.sh --bez-npm-ci --instaluj$([ "$CEL" != /Applications ] && echo " --cel ~/Applications")$([ -n "$DEVID" ] && echo " --tozsamosc \"$DEVID\"")" 3
fi
mkdir -p "$CEL" || koniec "could not create the folder $CEL"
if [ -d "$CEL_APP" ]; then
  KOPIE="$HOME/modularOS-kopie"; mkdir -p "$KOPIE"
  K="$KOPIE/${NAZWA_APP%.app}-$(date +%Y%m%d-%H%M%S).app"
  ditto "$CEL_APP" "$K" || koniec "could not back up $CEL_APP"
  ok "backup: $K"
  # Zostają 3 najnowsze kopie aplikacji (jak w aktualizuj.sh): kolejność z daty w nazwie (ditto zachowuje mtime),
  # świeża $K zostaje zawsze; tylko nazwy z wzoru, moje katalogi bez linków i bez zapisu dla grupy/innych.
  n=1
  while IFS= read -r k; do
    [ -n "$k" ] && [ "$k" != "$K" ] || continue
    [[ ${k##*/} =~ ^${NAZWA_APP%.app}-[0-9]{8}-[0-9]{6}(-przed-powrotem)?(-[0-9]+)?\.app$ ]] || continue
    [ -d "$k" ] && [ ! -L "$k" ] && [ "$(stat -f %u "$k")" = "$(id -u)" ] || continue
    case "$(stat -f %Lp "$k")" in *[2367]?|*[2367]) continue ;; esac
    n=$((n + 1)); [ $n -le 3 ] || rm -rf "$k" || true
  done < <(ls -1d "$KOPIE"/"${NAZWA_APP%.app}"-*.app 2>/dev/null | LC_ALL=C sort -r || true)
  rm -rf "$CEL_APP" || koniec "could not remove the old $CEL_APP (permissions?); the backup is in $K"
fi
ditto "$APP" "$CEL_APP" || koniec "could not copy to $CEL (permissions?)"
codesign --verify --strict "$CEL_APP" >/dev/null 2>&1 || koniec "$CEL_APP fails codesign --verify after the copy"
ok "installed: $CEL_APP"
podsumowanie "$CEL_APP"
