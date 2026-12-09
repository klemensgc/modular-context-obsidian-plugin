#!/bin/bash
# Składa start.sh w korzeniu repo (instalator startowy): krótki
# nagłówek plus wklejony bez zmian silnik enabler/bin/modularos-setup. Jeden plik, żadnych pobrań własnego kodu
# po drodze. Po każdej zmianie silnika złóż go od nowa; enabler/test/test-start.sh pilnuje identyczności.
#
# Użycie:
#   enabler/scripts/zloz-start.sh [--repo właściciel/nazwa] [--url https://…/start.sh] [--kanal dev|stable|candidate]
#                                 [--wyjscie <plik>]
#
#   --repo     domyślne repo modularOS wpisane w nagłówek (domyślnie klemensgc/modular-os; --repo "" = bez repo)
#   --url      adres, pod którym leży start.sh; silnik podaje go w podpowiedzi, gdy ktoś użyje „curl | bash”
#   --kanal    kanał raportów wpisany w nagłówek (MO_TEL_CHANNEL; domyślnie KANAL niżej, czyli kanał tego repo):
#              stable i candidate wysyłają, dev tylko ze zmienną MO_TELEMETRY_DEV_TOKEN, inna wartość = odmowa (kod 2)
#   --wyjscie  plik wynikowy (domyślnie <korzeń repo>/start.sh)
#
# Kody wyjścia: 0 gotowe, 2 złe argumenty, 1 brak silnika.

set -u
TU=$(cd "$(dirname "$0")" && pwd)
ENABLER=$(cd "$TU/.." && pwd)
KORZEN=$(cd "$ENABLER/.." && pwd)
SILNIK="$ENABLER/bin/modularos-setup"
WYJSCIE="$KORZEN/start.sh"
REPO="klemensgc/modular-os" URL="https://raw.githubusercontent.com/klemensgc/modular-os/main/start.sh"
KANAL="stable"

while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || { echo "zloz-start.sh: --repo needs a value" >&2; exit 2; }; REPO=$2; shift ;;
    --url) [ $# -ge 2 ] || { echo "zloz-start.sh: --url needs a value" >&2; exit 2; }; URL=$2; shift ;;
    --wyjscie) [ $# -ge 2 ] || { echo "zloz-start.sh: --wyjscie needs a path" >&2; exit 2; }; WYJSCIE=$2; shift ;;
    --kanal) [ $# -ge 2 ] || { echo "zloz-start.sh: --kanal needs a value" >&2; exit 2; }; KANAL=$2; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "zloz-start.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

if [ -n "$REPO" ] && ! [[ $REPO =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  echo "zloz-start.sh: --repo must look like owner/name" >&2; exit 2
fi
case $KANAL in dev|stable|candidate) ;; *) echo "zloz-start.sh: --kanal must be dev, stable or candidate" >&2; exit 2 ;; esac
if [ -n "$URL" ] && ! [[ $URL =~ ^https://[A-Za-z0-9._~:/?#@!\&+,=%-]+$ ]]; then
  echo "zloz-start.sh: --url must be an https address without spaces or quotes" >&2; exit 2
fi
[ -f "$SILNIK" ] || { echo "zloz-start.sh: missing $SILNIK" >&2; exit 1; }
/bin/bash -n "$SILNIK" || { echo "zloz-start.sh: the engine has a syntax error" >&2; exit 1; }
WERSJA=$(sed -n 's/^MO_ENGINE_VERSION="\(.*\)"$/\1/p' "$SILNIK")
# Telemetria: host i token projektu przepisane z telemetry/config.json (jedno źródło; skan.py --klucze-posthog
# pilnuje równości). Pusty token = instalator niczego nie wysyła.
KONFIG_TEL="$KORZEN/telemetry/config.json"
[ -f "$KONFIG_TEL" ] || { echo "zloz-start.sh: missing $KONFIG_TEL" >&2; exit 1; }
TEL_HOST=$(sed -n 's/^[[:space:]]*"host"[[:space:]]*:[[:space:]]*"\([^"]*\)"[[:space:]]*,\{0,1\}[[:space:]]*$/\1/p' "$KONFIG_TEL")
TEL_TOKEN=$(sed -n 's/^[[:space:]]*"projectToken"[[:space:]]*:[[:space:]]*"\([^"]*\)"[[:space:]]*,\{0,1\}[[:space:]]*$/\1/p' "$KONFIG_TEL")
if ! [[ $TEL_HOST =~ ^(https://[A-Za-z0-9.-]+)?$ ]] || ! [[ $TEL_TOKEN =~ ^(phc_[A-Za-z0-9]+)?$ ]]; then
  echo "zloz-start.sh: telemetry/config.json: host or projectToken has an unexpected form" >&2; exit 1
fi

tmp="$WYJSCIE.tmp.$$"
{
  echo '#!/bin/bash'
  echo '# modularOS · start.sh: the one-line installer (INSTALL.md).'
  echo '# How to run it: open Terminal (Cmd+Space, type "Terminal") and paste one line:'
  echo '#   /bin/bash -c "$(curl -fsSL <start.sh address>)"   (or: curl -fsSL <start.sh address> | bash)'
  echo '# Downloaded file:  bash ~/Downloads/start.sh   Code read first (git clone):  bash ~/modularos/start.sh'
  echo '# Later updates use the same line from the downloaded code:                  bash ~/modularos/start.sh'
  echo '# Assembled by enabler/scripts/zloz-start.sh from enabler/bin/modularos-setup. Do not edit it by hand.'
  echo '# Everything below only defines functions; the single call (mo_main) is the last line of the engine,'
  echo '# so a file cut off during download runs nothing.'
  echo '# Plain shell variables (never inherited from the environment): the engine checks that they are not exported.'
  echo 'unset MO_SETUP_AS_START MO_TEL_HOST MO_TEL_TOKEN MO_TEL_CHANNEL'
  echo 'MO_SETUP_AS_START=1'
  echo "MO_REPO_DEFAULT='$REPO'"
  echo "MO_START_URL='$URL'"
  echo '# ----- telemetry: the only place for these two values; they equal telemetry/config.json -----'
  echo "MO_TEL_HOST='$TEL_HOST'"
  echo "MO_TEL_TOKEN='$TEL_TOKEN'"
  echo '# release channel of this file: stable and candidate send reports, dev only with MO_TELEMETRY_DEV_TOKEN set'
  echo "MO_TEL_CHANNEL='$KANAL'"
  echo "# ----- BEGIN modularos-setup $WERSJA -----"
  cat "$SILNIK"
  echo '# ----- END modularos-setup -----'
} > "$tmp" || { rm -f -- "$tmp"; exit 1; }
chmod 755 "$tmp"
/bin/bash -n "$tmp" || { rm -f -- "$tmp"; echo "zloz-start.sh: the result has a syntax error" >&2; exit 1; }
mv -f "$tmp" "$WYJSCIE"
echo "zloz-start.sh: wrote $WYJSCIE (engine $WERSJA${REPO:+, repo $REPO})"
