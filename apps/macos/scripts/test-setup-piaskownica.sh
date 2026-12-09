#!/bin/bash
# Próba integracyjna okna „Set Up This Mac” z PRAWDZIWYM silnikiem (WP-ENABLER etap 2, odbiór A-5), bez ruszania Maca:
# sterownik (scripts/testdata/setup-piaskownica/main.swift, skompilowany z obiektami MOCore z .build/debug) woła
# `modularos-setup` z MO_ENABLER_DIR (domyślnie <repo>/enabler tego klonu) przez `SetupEngineClient`,
# tak jak okno: katalog zgód i lista (strona Permissions), zapis zgód `--source app`, `check --phase all` przez
# `SetupSession` w zakresie okna (K-9), plan na sucho („Show me first”), naprawa `obsidian` na atrapie `brew`,
# rejestr i przekazanie kroku `claude-login` do Terminala (kod 10, plik .command — NIE jest otwierany).
#
# Piaskownica: korzeń i HOME w /private/tmp/mo-enabler-app/sb.<pid>/, atrapy poleceń z <enabler>/test/atrapy,
# MO_SETUP_SANDBOX_ONLY=1. Przed i po: sumy kontrolne ~/.zprofile, ~/.claude/settings.json, binarki
# /Applications/moduleONE.app i obsidian.json (tylko odczyt) oraz lista ~/.modular-context/setup — muszą być równe.
# Kod 0 = wszystko zielone. Użycie: scripts/test-setup-piaskownica.sh
set -euo pipefail
source "$(dirname "$0")/wspolne.sh"
export MO_SETUP_SANDBOX_ONLY=1
ENABLER=${MO_ENABLER_DIR:-$(cd "$(dirname "$0")/../../.." && pwd)/enabler}
ENGINE="$ENABLER/bin/modularos-setup"
ATR="$ENABLER/test/atrapy"
[ -f "$ENGINE" ] || koniec "brak silnika $ENGINE (MO_ENABLER_DIR)"
[ -d "$ATR" ] || koniec "brak atrap $ATR"

BASE=/private/tmp/mo-enabler-app
SB="$BASE/sb.$$"
OUT="$BASE/build"
mkdir -p "$SB/root/usr/bin" "$SB/root/usr/sbin" "$SB/home" "$SB/stan" "$SB/app" "$OUT"
: > "$SB/calls.log"
trap 'rm -rf "$SB"' EXIT

# ── Prawdziwy Mac: odcisk przed ─────────────────────────────────────────────────────────────────────────────────
odcisk() {
  local f
  for f in "$HOME/.zprofile" "$HOME/.claude/settings.json" "/Applications/moduleONE.app/Contents/MacOS/moduleONE" \
           "$HOME/Library/Application Support/obsidian/obsidian.json"; do
    if [ -f "$f" ]; then printf '%s %s\n' "$(shasum -a 256 < "$f" | cut -c1-64)" "$f"; else printf 'brak %s\n' "$f"; fi
  done
  ls -la "$HOME/.modular-context/setup" 2>/dev/null | awk 'NR > 1 { print $1, $5, $6, $7, $8, $9 }' || echo "brak ~/.modular-context/setup"
}
PRZED=$(odcisk)

# ── Piaskownica jak po instalatorze startowym (CLT, Homebrew, pakiety, Claude Code zalogowany, repo, aplikacja) ──
krok "Piaskownica $SB"
for s in uname sw_vers id df curl xcode-select sudo git python3 security codesign open pgrep; do cp "$ATR/$s" "$SB/root/usr/bin/$s"; done
cp "$ATR/softwareupdate" "$SB/root/usr/sbin/softwareupdate"
mkdir -p "$SB/root/Library/Developer/CommandLineTools/usr/bin" "$SB/root/opt/homebrew/bin" "$SB/home/.local/bin"
cp "$ATR/git" "$ATR/python3" "$SB/root/Library/Developer/CommandLineTools/usr/bin/"
cp "$ATR/brew" "$SB/root/opt/homebrew/bin/brew"
printf '%s\n' '# modularOS setup' 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> "$SB/home/.zprofile"
for t in python3 node git rg gh jq uv wget; do
  case $t in node|gh|git) cp "$ATR/$t" "$SB/root/opt/homebrew/bin/$t" ;; *) cp "$ATR/narzedzie" "$SB/root/opt/homebrew/bin/$t" ;; esac
done
cp "$ATR/claude" "$SB/home/.local/bin/claude"
: > "$SB/stan/gh_logged"
ok "korzeń i HOME w /private/tmp, atrapy z ${ATR#"$ENABLER/"}"

# ── Sterownik ───────────────────────────────────────────────────────────────────────────────────────────────────
krok "Sterownik: SetupEngineClient + SetupSession (MOCore z .build/debug)"
( cd "$EKRANIK_ROOT" && swift build --manifest-cache none --target MOCore >/dev/null ) || koniec "swift build MOCore"
xcrun --sdk macosx swiftc -swift-version 5 -module-name SetupPiaskownica -module-cache-path "$OUT/mc" \
  -I "$EKRANIK_ROOT/.build/debug/Modules" "$EKRANIK_ROOT/scripts/testdata/setup-piaskownica/main.swift" \
  "$EKRANIK_ROOT"/.build/debug/MOCore.build/*.o -o "$OUT/setup-piaskownica" || koniec "kompilacja sterownika"
ok "skompilowany"

# Środowisko dla sterownika: tylko to, co okno przekazałoby silnikowi, plus atrapy (MO_STUB_*). Bez dziedziczenia.
env -i PATH=/usr/bin:/bin HOME="$SB/home" USER=tester LANG=en_US.UTF-8 TMPDIR="$SB/" \
  MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW=2026-11-15T12:00:00Z MO_SETUP_WAIT=0 \
  MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$ATR" MO_SETUP_VAULT_DIR="$ATR/vault" \
  MO_REPO=demo/modularos SP_ENGINE="$ENGINE" SP_APPDIR="$SB/app" SP_HOME="$SB/home" \
  "$OUT/setup-piaskownica" || koniec "próba integracyjna nie przeszła (wyżej: co)"

# ── Prawdziwy Mac: odcisk po ────────────────────────────────────────────────────────────────────────────────────
krok "Prawdziwy Mac bez zmian"
PO=$(odcisk)
[ "$PRZED" = "$PO" ] || { diff <(echo "$PRZED") <(echo "$PO") >&2 || true; koniec "odcisk Maca przed ≠ po"; }
ok "~/.zprofile, ~/.claude/settings.json, /Applications/moduleONE.app, obsidian.json, ~/.modular-context/setup: bez zmian"
NIE=$(grep -vE '^(READ|CHANGE) ' "$SB/calls.log" || true)
[ -z "$NIE" ] || koniec "nieoczekiwane wiersze w dzienniku atrap: $NIE"
ok "dziennik atrap: $(grep -c '^CHANGE' "$SB/calls.log" | tr -d ' ') zmian, wszystkie w piaskownicy"
