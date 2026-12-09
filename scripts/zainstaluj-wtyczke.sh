#!/bin/bash
# Install the Obsidian plugin from this repository into a vault, with a backup outside the vault. Optional:
# modularOS in "Notch only" mode works without the plugin. The plugin adds the Obsidian tabs as dots to the right of
# the notch and the jump to a terminal inside Obsidian.
#
# Usage:
#   scripts/zainstaluj-wtyczke.sh "<vault path>" [--tak] [--bez-budowania]
#   scripts/zainstaluj-wtyczke.sh --przywroc "<vault path>" [--z <backup folder>]
#
#   --tak            (yes) no confirmation question when Google accounts are connected (see below)
#   --bez-budowania  (no build) uses the files already built in core/packages/plugin/ (tests; normally not needed)
#   --przywroc       (restore) puts back the four plugin files from the newest backup of this vault (the state
#                    before the last install); --z <folder> picks an older backup (list: ls ~/modularOS-kopie/)
#
# What it does:
#   1. Checks that <vault>/.obsidian/ exists and that core/node_modules is there (otherwise run scripts/zbuduj.sh first).
#   2. Checks that the version in core/packages/plugin/manifest.json equals the newest release in versions.json.
#      This way BRAT sees no version difference and does not replace the files. You can tell this build by the
#      "<version>+noc.<date>.<sha>" label in the plugin settings.
#   3. Builds: shared packages, daemon, mcp-google, plugin → main.js, styles.css, manifest.json, mcp-server.js.
#   4. Backup: the whole <vault>/.obsidian/plugins/modular-context/ folder goes to ~/modularOS-kopie/wtyczka-<vault>-<date>/
#      (outside the vault: a copy in plugins/ would be a second plugin, and a copy in the vault would be synced).
#   5. Replaces ONLY those four files. data.json (settings, encrypted accounts) and everything else stay untouched.
#
# Google (U5): the build takes the "Quick Connect" client data from the environment, from
# core/packages/plugin/.env.local or from ~/.modular-context/google-oauth-client.env (a file on this Mac, outside the
# repo). With it, Google accounts in the plugin connect and refresh normally. Without it the build still works, but
# Quick Connect is off and the plugin cannot refresh Google accounts, so the script asks for consent when accounts
# are connected (or --tak). Such a build never wipes the client data in ~/.modular-context/mcp-google/: an empty
# client never overwrites stored client data, so the Google MCP server keeps refreshing. To go back: --przywroc.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CORE="$ROOT/core"; PLUGIN="$CORE/packages/plugin"
PLIKI=(main.js styles.css manifest.json mcp-server.js)
KOPIE=${MO_KOPIE:-$HOME/modularOS-kopie}

blad() { echo "  ERROR $1" >&2; exit "${2:-1}"; }
ok()   { echo "  OK  $1"; }
uwaga(){ echo "  !!  $1"; }

PRZYWROC=0; TAK=0; BUDUJ=1; VAULT=""; Z=""
while [ $# -gt 0 ]; do
  case "$1" in
    --przywroc) PRZYWROC=1 ;;
    --tak) TAK=1 ;;
    --bez-budowania) BUDUJ=0 ;;
    --z) [ $# -ge 2 ] || blad "after --z give a backup folder" 2; Z=$2; shift ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    -*) blad "unknown option: $1" 2 ;;
    *) [ -z "$VAULT" ] || blad "give one vault" 2; VAULT=$1 ;;
  esac
  shift
done
[ -n "$VAULT" ] || blad "give the vault path: scripts/zainstaluj-wtyczke.sh \"<vault>\"" 2
VAULT=$(cd "$VAULT" 2>/dev/null && pwd) || blad "the vault folder does not exist" 2
[ -d "$VAULT/.obsidian" ] || blad "$VAULT does not look like an Obsidian vault (no .obsidian/)" 2
CEL="$VAULT/.obsidian/plugins/modular-context"
SLUG=$(basename "$VAULT" | tr -c 'A-Za-z0-9._-' '-' | sed 's/-*$//')

# ── Powrót ──────────────────────────────────────────────────────────────────────────────────────────────────────────
if [ $PRZYWROC = 1 ]; then
  ILE=$(ls -1d "$KOPIE/wtyczka-$SLUG-"* 2>/dev/null | wc -l | tr -d ' ')
  OST=${Z:-$(ls -1d "$KOPIE/wtyczka-$SLUG-"* 2>/dev/null | sort | tail -1 || true)}
  [ -n "$OST" ] || blad "no backup for the vault \"${SLUG}\" in $KOPIE"
  [ -d "$OST" ] || blad "the backup folder $OST does not exist"
  [ -z "$Z" ] && [ "$ILE" -gt 1 ] && echo "  Backups of this vault: $ILE. Using the newest; pick an older one with --z <folder> (ls $KOPIE)."
  for f in "${PLIKI[@]}"; do [ -f "$OST/$f" ] || blad "the backup $OST lacks $f"; done
  mkdir -p "$CEL"
  for f in "${PLIKI[@]}"; do cp -p "$OST/$f" "$CEL/$f"; done
  ok "4 files restored from $OST"
  echo "  Restart Obsidian, or turn the Modular Context plugin off and on."
  exit 0
fi

# ── 1. Warunki ──────────────────────────────────────────────────────────────────────────────────────────────────────
[ -d "$CORE/node_modules" ] || blad "core/node_modules is missing: run scripts/zbuduj.sh first (it runs npm ci in core/)"
ok "vault: $VAULT"

# ── 2. Wersja manifestu = ostatnie wydanie ──────────────────────────────────────────────────────────────────────────
WERSJA=$(node -p 'require(process.argv[1]).version' "$PLUGIN/manifest.json")
WYDANIE=$(node -e '
  const v = Object.keys(require(process.argv[1]));
  const k = (s) => s.split(".").map(Number);
  v.sort((a, b) => { const x = k(a), y = k(b); for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] - y[i]; return 0; });
  console.log(v[v.length - 1]);' "$PLUGIN/versions.json")
[ "$WERSJA" = "$WYDANIE" ] \
  || blad "manifest.json has version $WERSJA, but the latest release in versions.json is $WYDANIE. A local build must have a release version (otherwise BRAT replaces it)."
ok "manifest version $WERSJA = latest release"

# ── Konta Google (U5) ───────────────────────────────────────────────────────────────────────────────────────────────
KONTA=0
INDEKS="${MO_GOOGLE_INDEKS:-$HOME/.modular-context/mcp-google/accounts-index.json}"
if [ -f "$INDEKS" ]; then
  KONTA=$(node -p 'try { (require(process.argv[1]).accounts || []).length } catch { 0 }' "$INDEKS" 2>/dev/null || echo 0)
fi
KLIENT=0
klient_w() { [ -f "$1" ] && grep -Eq '^[[:space:]]*GOOGLE_OAUTH_CLIENT_ID[[:space:]]*=[[:space:]]*[^[:space:]"'"'"']' "$1" \
  && grep -Eq '^[[:space:]]*GOOGLE_OAUTH_CLIENT_SECRET[[:space:]]*=[[:space:]]*[^[:space:]"'"'"']' "$1"; }
if [ $BUDUJ = 0 ]; then
  # --bez-budowania: liczy się to, co już jest w zbudowanym main.js, nie pliki konfiguracji
  grep -aqE '[0-9]{6,}-[a-z0-9]{20,}\.apps\.googleusercontent\.com' "$PLUGIN/main.js" 2>/dev/null && KLIENT=1
elif { [ -n "${GOOGLE_OAUTH_CLIENT_ID:-}" ] && [ -n "${GOOGLE_OAUTH_CLIENT_SECRET:-}" ]; } \
  || klient_w "$PLUGIN/.env.local" || klient_w "$HOME/.modular-context/google-oauth-client.env"; then
  KLIENT=1
fi
if [ "$KONTA" -gt 0 ] && [ $KLIENT = 1 ]; then
  ok "Google \"Quick Connect\" client data found ($KONTA connected account(s) keep refreshing)"
elif [ "$KONTA" -gt 0 ]; then
  uwaga "You have Google accounts connected in the plugin: $KONTA, and this build will have no \"Quick Connect\" data"
  uwaga "(add ~/.modular-context/google-oauth-client.env). Gmail and Calendar in Obsidian stop refreshing after about an hour."
  uwaga "The Google MCP server keeps its client data. To go back: scripts/zainstaluj-wtyczke.sh --przywroc \"$VAULT\""
  if [ $TAK = 0 ]; then
    if [ -t 0 ]; then
      printf '  Type yes to continue: '; read -r ODP
      case "$(printf '%s' "$ODP" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')" in yes|y|tak|t) ;; *) blad "stopped, nothing was changed" 1 ;; esac
    else
      blad "confirmation needed: run this in Terminal, or with --tak" 1
    fi
  fi
fi

# ── 3. Budowa ───────────────────────────────────────────────────────────────────────────────────────────────────────
if [ $BUDUJ = 1 ]; then
  echo "  building the plugin (shared packages, daemon, mcp-google, plugin)…"
  ( cd "$CORE" && npm run -s build:shared && npm run -s build:daemon && npm run -s build:mcp-google && npm run -s build:plugin ) \
    > "${TMPDIR:-/tmp}/modularos-wtyczka-build.log" 2>&1 \
    || blad "the plugin build failed (log: ${TMPDIR:-/tmp}/modularos-wtyczka-build.log)"
fi
for f in "${PLIKI[@]}"; do [ -s "$PLUGIN/$f" ] || blad "core/packages/plugin/$f is missing after the build"; done
ZNACZNIK=$(grep -o "${WERSJA}+noc\.[0-9-]*\.[0-9a-z]*" "$PLUGIN/main.js" | head -1 || true)
ok "built: ${ZNACZNIK:-$WERSJA}"

# ── 4. Kopia zapasowa ───────────────────────────────────────────────────────────────────────────────────────────────
if [ -d "$CEL" ]; then
  K="$KOPIE/wtyczka-$SLUG-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$KOPIE"
  [ -e "$K" ] && K="$K-$$"
  ditto "$CEL" "$K" || blad "could not back up $CEL"
  ok "backup: $K"
else
  mkdir -p "$CEL"
  uwaga "the plugin was not in this vault: turn it on in Obsidian (Settings › Community plugins › Modular Context)"
fi

# ── 5. Podmiana czterech plików ─────────────────────────────────────────────────────────────────────────────────────
for f in "${PLIKI[@]}"; do cp "$PLUGIN/$f" "$CEL/$f.nowy"; mv -f "$CEL/$f.nowy" "$CEL/$f"; done
ok "replaced: ${PLIKI[*]} (data.json and the rest unchanged)"
echo
echo "Restart Obsidian, or turn the Modular Context plugin off and on."
echo "Check the build tag in the plugin settings: ${ZNACZNIK:-$WERSJA+noc…}."
echo "In BRAT you can also freeze version $WERSJA. To go back: scripts/zainstaluj-wtyczke.sh --przywroc \"$VAULT\""
