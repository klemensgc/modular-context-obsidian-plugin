#!/bin/bash
# Uninstall modularOS. The app is moved to ~/modularOS-kopie/, not deleted. Deleted for good: the report files in
# ~/.modular-context/telemetry/ and, for the app downloaded ready to use, its update cache.
#
# Usage:
#   scripts/odinstaluj.sh [--cel /Applications | ~/Applications] [--bez-hookow] [--wszystko] [--tak]
#
#   --cel         (target) where the app is (default /Applications)
#   --bez-hookow  (no hooks) leaves the Claude Code / Codex hooks in place (only moves the app)
#   --wszystko    (everything) also moves the daemon state ~/.modular-context/dock/ to the backup (kept otherwise)
#   --tak         (yes) no confirmation question (when asked, type yes)
#
# Order:
#   1. Refuses while the app is running (first use "Quit modularOS" in its menu).
#   2. Hooks: a preview from the app's own daemon (dockd hooks uninstall --dry-run), then the removal after you
#      confirm. It removes only the modularOS entries from ~/.claude/settings.json (and from ~/.codex/, if there).
#      Entries it cannot remove (another Claude Code settings file, a Codex file that is a link or damaged) are
#      listed with their file; the app moves only after you confirm that they stay.
#      Then the modularos command (~/.local/bin/modularos) and the note for Claude (skills/modularos in the Claude
#      Code settings folder) that Connect added (dockd agent-link uninstall: only files modularOS wrote, before the
#      daemon state moves). With --bez-hookow the script removes those two by itself, only if they carry the
#      modularOS mark and you did not change them (a file you changed stays, with its path on screen).
#   3. The app → ~/modularOS-kopie/moduleONE-uninstalled-<date>.app. The app's "set up for agents" mark is cleared,
#      so agents cannot change modularOS again until you choose Set up... in Settings > Agents.
#   4. With --wszystko: ~/.modular-context/dock/ → ~/modularOS-kopie/dock-<date>/.
#   5. Always (also without --wszystko): the report files in ~/.modular-context/telemetry/ are deleted (the queue of
#      reports not sent yet, the random installation ID, the reports on/off setting).
# Not touched (the script prints this list at the end, with the commands to clean up by hand):
#   - the keychain: the signing identity, the Multiplayer key, the phone access record, API keys, secrets and the
#     reports switch;
#   - Tailscale: "tailscale serve" on :8443 (Multiplayer) and :443 (phone) keeps running until you turn it off;
#   - Multiplayer pairs: this Mac stays on the list of every Mac it was paired with;
#   - the Obsidian plugin (scripts/zainstaluj-wtyczke.sh --przywroc "<vault>"), logs in ~/Library/Logs/modular-context/.
#
# The app downloaded ready to use (.dmg) next to modularOS built from source on the same Mac: the script removes only
# what the downloaded app set up and leaves the source build working.
#   - Hooks that point to another copy of modularOS (or were edited by hand) stay as they are.
#   - Hooks the downloaded app took over with "Use this app" go back to the source build, byte for byte, from the
#     backup in ~/Library/Application Support/moduleONE/source-switch/ (refused if those files changed since).
#   - The report files, the Sparkle cache and ~/.modular-context/dock/ (also with --wszystko) are shared with the
#     source build, so they stay.
#   - The service consent and the source build choice in the app's settings are cleared: installed again, the app
#     asks in Set Up before it starts its service.
#
# Exit codes: 0 done, 1 stopped (the app stays where it is), 2 wrong option, 3 the app is running, 5 the app was moved,
# but the service consent or the agents setting could not be cleared (the command to clear it by hand is printed).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
source "$ROOT/scripts/lib-zbuduj.sh"
blad() { echo "  ERROR $1" >&2; exit "${2:-1}"; }
ok()   { echo "  OK  $1"; }
uwaga(){ echo "  !!  $1"; }

CEL_ARG=/Applications; HOOKI=1; BEZ_HOOKOW=0; WSZYSTKO=0; TAK=0; ZOSTALY=0; ZGODA_ZOSTALA=0
while [ $# -gt 0 ]; do
  case "$1" in
    --cel) [ $# -ge 2 ] || blad "after --cel give a folder" 2; CEL_ARG=$2; shift ;;
    --bez-hookow) HOOKI=0; BEZ_HOOKOW=1 ;;
    --wszystko) WSZYSTKO=1 ;;
    --tak) TAK=1 ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) blad "unknown option: $1" 2 ;;
  esac
  shift
done
CEL=$(cel_instalacji "$CEL_ARG") || blad "--cel: /Applications or ~/Applications" 2
APP="$CEL/$NAZWA_APP"
KOPIE=${MO_KOPIE:-$HOME/modularOS-kopie}
DATA=$(date +%Y%m%d-%H%M%S)
LAUNCHCTL=${MO_LAUNCHCTL:-/bin/launchctl}
DEFAULTS=${MO_DEFAULTS:-/usr/bin/defaults}
LAUNCHER="$HOME/.modular-context/dock/dock-hook.sh"
PRZEPIECIA="$HOME/Library/Application Support/moduleONE/source-switch"

# ── Gotowa aplikacja i instalacja ze źródeł ─────────────────────────────────────────────────────────────────────
# Ta sama reguła co ReadyAppUninstallPlan (MOCore): gotowa aplikacja = BUILDINFO.json z exportTree; instalacja ze
# źródeł obok = klon ~/modularos/.git, inna kopia moduleONE.app, dawny wpis launchd albo kopia przepięcia.
GOTOWA=0
BI="$APP/Contents/Resources/BUILDINFO.json"
if [ -f "$BI" ] && [ ! -L "$BI" ] && [ "$(wc -c < "$BI" | tr -d ' ')" -le 65536 ] \
   && [[ "$(plutil -extract exportTree raw -o - "$BI" 2>/dev/null)" =~ ^[0-9a-f]{40}$ ]]; then GOTOWA=1; fi
ostatnie_przepiecie() {  # najnowszy katalog kopii bez przyrostka z czytelnym manifest.tsv → PRZEP (pusty: brak)
  PRZEP=""
  [ -d "$PRZEPIECIA" ] && [ ! -L "$PRZEPIECIA" ] || return 0
  local d
  for d in $(ls -1 "$PRZEPIECIA" 2>/dev/null | grep -v '\.' | sort -r); do
    [ -f "$PRZEPIECIA/$d/manifest.tsv" ] && [ ! -L "$PRZEPIECIA/$d/manifest.tsv" ] && { PRZEP="$PRZEPIECIA/$d"; return 0; }
  done
  return 0
}
ostatnie_przepiecie
ZRODLA=0
[ -e "$HOME/modularos/.git" ] && ZRODLA=1
[ -e "$HOME/Library/LaunchAgents/com.modular-context.dock.plist" ] && ZRODLA=1
[ -n "$PRZEP" ] && ZRODLA=1
for d in ${MO_APPS_DIRS:-/Applications $HOME/Applications}; do
  [ -d "$d/$NAZWA_APP" ] && [ "$(cd "$d/$NAZWA_APP" && pwd -P)" != "$(cd "$APP" && pwd -P)" ] && ZRODLA=1
done
WSPOLNE=1   # pliki raportów, pamięć Sparkle, stan demona: wspólne z instalacją ze źródeł
[ $GOTOWA = 1 ] && [ $ZRODLA = 1 ] && WSPOLNE=0
# Dokąd prowadzą hooki: N= z launchera (tekst zapisany przez dockd hooks install; inny kształt = zmieniony ręcznie).
HOOKI_CEL=brak
if [ -L "$LAUNCHER" ] || { [ -e "$LAUNCHER" ] && [ ! -f "$LAUNCHER" ]; }; then HOOKI_CEL=inne
elif [ -f "$LAUNCHER" ]; then
  N_LINIA=$(sed -n '3p' "$LAUNCHER" 2>/dev/null)
  N_SCIEZKA=${N_LINIA#N=}; N_SCIEZKA=${N_SCIEZKA#\'}; N_SCIEZKA=${N_SCIEZKA%\'}
  case "$N_LINIA" in
    N=*) case "$N_SCIEZKA" in "$APP"/*) HOOKI_CEL=ta ;; *) HOOKI_CEL=inne ;; esac ;;
    *) HOOKI_CEL=inne ;;
  esac
fi
potwierdz() {
  [ $TAK = 1 ] && return 0
  [ -t 0 ] || blad "confirmation needed: run this in Terminal, or with --tak"
  printf '  %s Type yes: ' "$1"; read -r ODP
  case "$(printf '%s' "$ODP" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')" in yes|y|tak|t) return 0 ;; *) return 1 ;; esac
}

[ -d "$APP" ] || blad "$APP does not exist (somewhere else? --cel ~/Applications)"
if pgrep -f "$APP/Contents/MacOS/" >/dev/null 2>&1; then
  blad "$NAZWA_APP is running. Quit it from its menu (Quit modularOS) and run this again." 3
fi

# ── Hooki ───────────────────────────────────────────────────────────────────────────────────────────────────────────
# dockd mówi do człowieka po polsku, więc skrypt czyta wyłącznie jego JSON (--json, kontrakt schema 1) i sam pisze
# zdania po angielsku. Zapis idzie z --expect <suma z podglądu>: demon zdejmuje dokładnie to, co pokazał podgląd.
# Surowe wyjście demona (do diagnozy) trafia do pliku w katalogu tymczasowym, nie na ekran.
# Ostrzeżenia demona (entries-elsewhere: nasze wpisy w innym pliku Claude, codex-skipped: plik Codexa pominięty) to
# wpisy, które zostają: każde dostaje własne zdanie ze ścieżką, a lista trafia do $TMPH/zostaje. Ścieżkę niesie tekst
# ostrzeżenia, dlatego demon mówi tu po angielsku (MC_DOCK_LANG=en).
hooki_opis() {   # $1 = plik JSON z dockd; wypisuje zdania po angielsku; kod 0 = jest co zdjąć, 6 = nic do zdjęcia, ale wpisy zostają, 7 = nic
  "$NODE" -e '
    const fs = require("fs");
    let d; try { d = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch { process.exit(9); }
    if (!d || d.schema !== 1) process.exit(9);
    const log = (s) => process.stdout.write("  " + s + "\n");
    const out = (s) => { if (d.dryRun) log(s); };   // po zapisie pliki były już w podglądzie: tylko kopie zapasowe
    if (d.error) { log(`the daemon refused (${d.error.kind}${d.error.code ? ", " + d.error.code : ""})${d.error.path ? ": " + d.error.path : ""}`); process.exit(8); }
    const files = Array.isArray(d.files) ? d.files : [];
    let n = 0;
    for (const f of files) {
      const removed = (f.changes && f.changes.removed) || [];
      const legacy = (f.changes && f.changes.legacyRemoved) || 0;
      const count = (f.before && f.before.ours) || removed.length;
      if (f.status === "delete") { out(`${f.path}: remove the file (only modularOS hooks in it)`); n++; }
      else if (f.status === "change") { out(`${f.path}: remove ${count + legacy} modularOS hook entr${count + legacy === 1 ? "y" : "ies"}` + (removed.length ? ` (${removed.join(", ")})` : "") + ", keep everything else"); n++; }
      else if (f.status === "absent") out(`${f.path}: not there, nothing to do`);
      else out(`${f.path}: no modularOS hooks, nothing to do`);
    }
    if (!d.dryRun) for (const b of d.backups || []) log(`backup of the previous file: ${b}`);
    const stays = [];
    for (const w of Array.isArray(d.warnings) ? d.warnings : []) {
      const msg = typeof w.message === "string" ? w.message : "";
      if (w.code === "entries-elsewhere") {
        const m = /stay in (.+?)\. To remove them:/.exec(msg);
        const p = m ? m[1] : "another Claude Code settings file";
        stays.push(p);
        out(`!! ${p}: modularOS hook entries stay there; this script does not remove them`);
      } else if (w.code === "codex-skipped") {
        const m = /^skipping (.+?) \(/.exec(msg);
        const p = m ? m[1] : "~/.codex/hooks.json";
        stays.push(p);
        out(`!! ${p}: skipped (a link, damaged, or it cannot be rewritten as it is); its modularOS hook entries stay`);
      }
    }
    fs.writeFileSync(process.argv[3], stays.map((p) => p + "\n").join(""));
    if (d.expect) fs.writeFileSync(process.argv[2], d.expect);
    process.exit(n ? 0 : stays.length ? 6 : 7);
  ' "$1" "$TMPH/expect" "$TMPH/zostaje"
}
# Wpisy, które zostają po zdjęciu hooków: pytanie przed przeniesieniem aplikacji (bez niej wskazują brakujący program).
zostaja_pytanie() {
  local p
  uwaga "These modularOS hook entries stay after the uninstall:"
  while IFS= read -r p; do echo "      $p"; done < "$TMPH/zostaje"
  uwaga "Without the app they point to a missing program. Remove the entries with \"dock-hook\" from those files by hand."
  if ! potwierdz "Move the app anyway?"; then
    uwaga "Nothing else was changed. Remove those entries by hand, then run this script again."
    blad "the app stays where it is"
  fi
  ZOSTALY=1
}
# Polecenie `modularos` i notka dla Claude (Connect). Katalog konfiguracji Claude Code jak u usługi: CLAUDE_CONFIG_DIR,
# inaczej ~/.claude.
CLAUDE_DIR=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
POLECENIE="$HOME/.local/bin/modularos"
NOTKA="$CLAUDE_DIR/skills/modularos/SKILL.md"
recznie_polecenie() {   # $1 = ścieżki (z dokumentu usługi albo domyślne)
  uwaga "The modularos command and the note for Claude stay. Delete them by hand: $1"
}
# Bez usługi (--bez-hookow): tylko pliki ze znacznikiem modularOS, jak `agent-link uninstall`. Zwykły plik (nie
# dowiązanie): skrypt ze znacznikiem w drugiej linii; notka z `name: modularos` w nagłówku i komentarzem znacznika.
# Plik zmieniony przez osobę zostaje: ze stanem usługi (agent-link-state.json) suma musi się zgadzać; bez stanu treść
# musi równać się szablonowi (skrypt: shim.sh poza linią `first=`, notka: NOTE_TEXT albo wcześniejsza treść NOTE_TEXT_V<n>
# z texts.ts, więc notka sprzed aktualizacji też jest nasza). Bez szablonu w repo
# plik też zostaje. Katalog skills/modularos znika tylko pusty.
STAN_LINK="$HOME/.modular-context/dock/agent-link-state.json"
SZABLON_POLECENIA="$ROOT/core/packages/shared/agent/shim.sh"
TEKSTY_LINK="$ROOT/core/packages/daemon/src/agent-link/texts.ts"
suma_ze_stanu() {   # $1 = command | note, $2 = ścieżka → suma ze stanu (pusto: brak stanu albo wpisu)
  [ -f "$STAN_LINK" ] && [ ! -L "$STAN_LINK" ] || return 0
  [ "$(plutil -extract schema raw -o - "$STAN_LINK" 2>/dev/null)" = 1 ] || return 0
  local i t p
  for i in 0 1 2 3; do
    t=$(plutil -extract "files.$i.target" raw -o - "$STAN_LINK" 2>/dev/null) || return 0
    p=$(plutil -extract "files.$i.path" raw -o - "$STAN_LINK" 2>/dev/null) || continue
    if [ "$t" = "$1" ] && [ "$p" = "$2" ]; then plutil -extract "files.$i.sha256" raw -o - "$STAN_LINK" 2>/dev/null; return 0; fi
  done
}
szablony_notki_nazwy() {   # nazwy tablic treści notki w texts.ts: NOTE_TEXT i wcześniejsze NOTE_TEXT_V<n>
  [ -f "$TEKSTY_LINK" ] || return 0
  grep -E '^export const NOTE_TEXT(_V[0-9]+)? = \[$' "$TEKSTY_LINK" | awk '{ print $3 }'
}
szablon_notki() {   # $1 = nazwa tablicy z texts.ts (elementy tablicy, NOTE_MARKER jako komentarz znacznika, \" jako ")
  [ -f "$TEKSTY_LINK" ] || return 1
  awk -v nazwa="$1" '$0 == "export const " nazwa " = [" { on = 1; next }
    on && /^\]\.join\(/ { exit }
    on { s = $0; sub(/^ +/, "", s); sub(/,$/, "", s)
         if (s == "NOTE_MARKER") s = "<!-- installed by modularOS Connect -->"
         else { sub(/^"/, "", s); sub(/"$/, "", s); gsub(/\\"/, "\"", s) }
         printf "%s%s", (n++ ? "\n" : ""), s }' "$TEKSTY_LINK"
}
bez_zmian_osoby() {   # $1 = command | note, $2 = plik: 0 = treść od modularOS (suma ze stanu albo szablon)
  local suma
  suma=$(suma_ze_stanu "$1" "$2")
  if [ -n "$suma" ]; then [ "$(shasum -a 256 "$2" | awk '{print $1}')" = "$suma" ]; return; fi
  if [ "$1" = command ]; then
    [ -f "$SZABLON_POLECENIA" ] || return 1
    cmp -s "$SZABLON_POLECENIA" <(awk '!d && /^first=".*"$/ { print "first=\"@@MODULAROS_APP@@\""; d = 1; next } { print }' "$2")
  else
    local nazwa
    for nazwa in $(szablony_notki_nazwy); do
      [ -n "$(szablon_notki "$nazwa")" ] && cmp -s <(szablon_notki "$nazwa") "$2" && return 0
    done
    return 1
  fi
}
zmieniony_zostaje() {   # $1 = plik (w zdaniu od ~, bez pełnego katalogu domowego)
  local p=$1
  case "$p" in "$HOME"/*) p="~/${p#"$HOME"/}" ;; esac
  uwaga "$p was changed by hand after modularOS added it, so it stays. Delete it by hand if you do not need it."
}
zdejmij_polecenie_po_znaczniku() {
  local zdjete=0
  if [ -f "$POLECENIE" ] && [ ! -L "$POLECENIE" ] && [ "$(sed -n '1p' "$POLECENIE" | cut -c1-2)" = "#!" ] && [ "$(sed -n '2p' "$POLECENIE")" = "# modularOS command for agents" ]; then
    if bez_zmian_osoby command "$POLECENIE"; then rm -f -- "$POLECENIE" && zdjete=1; else zmieniony_zostaje "$POLECENIE"; fi
  fi
  if [ -f "$NOTKA" ] && [ ! -L "$NOTKA" ] && [ ! -L "$(dirname "$NOTKA")" ] && [ "$(sed -n '1p' "$NOTKA")" = "---" ] \
     && awk 'NR > 1 && /^---$/ { exit } NR > 1 && $0 == "name: modularos" { f = 1 } END { exit !f }' "$NOTKA" \
     && grep -qx '<!-- installed by modularOS Connect -->' "$NOTKA"; then
    if bez_zmian_osoby note "$NOTKA"; then
      rm -f -- "$NOTKA" && zdjete=1
      rmdir -- "$(dirname "$NOTKA")" 2>/dev/null || true
    else
      zmieniony_zostaje "$NOTKA"
    fi
  fi
  if [ $zdjete = 1 ]; then ok "the modularos command and the note for Claude are gone"; fi
  return 0
}
# Z usługą: `agent-link uninstall --json`; „are gone” tylko przy `uninstalled` bez ostrzeżeń `edited`. Plik zmieniony
# przez osobę (`warnings[]` z kodem `edited`) zostaje i jest na ekranie ścieżką od ~; przy jednym takim pliku zdanie
# mówi, który plik zniknął (`files[]` ze statusem `delete`). Ścieżki do ręcznego usunięcia przy błędzie z `files[].path`
# dokumentu (prawdziwy katalog konfiguracji Claude).
zdejmij_polecenie_usluga() {
  local wynik="" linia rodzaj reszta zostaly="" znikly=""
  MC_DOCK_LANG=en "$NODE" "$DOCKD" agent-link uninstall --json > "$TMPH/link.json" 2> "$TMPH/link.err" || true
  wynik=$("$NODE" -e '
    const fs = require("fs");
    let d; try { d = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch { process.stdout.write("error\t"); process.exit(0); }
    const files = (Array.isArray(d.files) ? d.files : []).filter((f) => f && typeof f.path === "string");
    const out = [`${d.error ? "error" : String(d.result)}\t${files.map((f) => f.path).join(" ")}`];
    out.push(`gone\t${files.filter((f) => f.status === "delete").map((f) => f.target).join(" ")}`);
    for (const w of Array.isArray(d.warnings) ? d.warnings : []) {
      if (w && w.code === "edited" && typeof w.path === "string" && !w.path.includes("\n")) out.push(`edited\t${w.path}`);
    }
    process.stdout.write(out.join("\n"));
  ' "$TMPH/link.json" 2>/dev/null) || wynik="error	"
  while IFS= read -r linia; do
    rodzaj=${linia%%	*}; reszta=${linia#*	}
    case "$rodzaj" in
      gone) znikly=$reszta ;;
      edited) zmieniony_zostaje "$reszta"; zostaly=1 ;;
    esac
  done <<< "$(sed 1d <<< "$wynik")"
  wynik=$(head -n 1 <<< "$wynik")
  case "${wynik%%	*}" in
    uninstalled)
      if [ -z "$zostaly" ]; then ok "the modularos command and the note for Claude are gone"
      else
        case " $znikly " in *" command "*) ok "the modularos command is gone" ;; esac
        case " $znikly " in *" note "*) ok "the note for Claude is gone" ;; esac
      fi ;;
    nothing-to-remove) ;;
    *) if [ -n "${wynik#*	}" ]; then recznie_polecenie "${wynik#*	}"; else recznie_polecenie "$POLECENIE $(dirname "$NOTKA")"; fi ;;
  esac
}

# Polecenie /ask dla Claude Code (etap 4): skill skills/ask/SKILL.md i hook PreSkillShellCommand w settings.json.
# Z usługą: `ask-link uninstall --json` (settings.json wraca bajt w bajt, póki nikt go nie zmienił). Bez usługi: tylko
# skill ze znacznikiem i treścią równą SKILL_TEXT z ask-link/texts.ts; wpis hooka (adres /ask/typed) zostaje ze
# zdaniem dla osoby (bez usługi hook i tak niczego nie blokuje).
SKILL_ASK="$CLAUDE_DIR/skills/ask/SKILL.md"
TEKSTY_ASK="$ROOT/core/packages/daemon/src/ask-link/texts.ts"
szablon_ask() {
  [ -f "$TEKSTY_ASK" ] || return 1
  local znacznik
  znacznik=$(sed -n 's/^export const SKILL_MARKER = "\(.*\)";$/\1/p' "$TEKSTY_ASK")
  awk -v znacznik="$znacznik" '$0 == "export const SKILL_TEXT = [" { on = 1; next }
    on && /^\]\.join\(/ { exit }
    on { s = $0; sub(/^ +/, "", s); sub(/,$/, "", s)
         if (s == "SKILL_MARKER") s = znacznik
         else { sub(/^"/, "", s); sub(/"$/, "", s); gsub(/\\"/, "\"", s) }
         printf "%s%s", (n++ ? "\n" : ""), s }' "$TEKSTY_ASK"
}
zdejmij_ask_po_znaczniku() {
  if [ -f "$SKILL_ASK" ] && [ ! -L "$SKILL_ASK" ] && [ ! -L "$(dirname "$SKILL_ASK")" ] && grep -q 'modularOS /ask: installed by modularOS' "$SKILL_ASK"; then
    if [ -n "$(szablon_ask)" ] && cmp -s <(szablon_ask) "$SKILL_ASK"; then
      rm -f -- "$SKILL_ASK" && ok "the /ask command for Claude is gone"
      rmdir -- "$(dirname "$SKILL_ASK")" 2>/dev/null || true
    else
      zmieniony_zostaje "$SKILL_ASK"
    fi
  fi
  if [ -f "$CLAUDE_DIR/settings.json" ] && grep -q '127.0.0.1:[0-9]*/ask/typed' "$CLAUDE_DIR/settings.json"; then
    uwaga "Remove the /ask entry (\"/ask/typed\", under PreSkillShellCommand) from the hooks section of $CLAUDE_DIR/settings.json by hand."
  fi
  return 0
}
zdejmij_ask_usluga() {
  local wynik
  MC_DOCK_LANG=en "$NODE" "$DOCKD" ask-link uninstall --json > "$TMPH/ask.json" 2> "$TMPH/ask.err" || true
  wynik=$("$NODE" -e '
    const fs = require("fs");
    let d; try { d = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch { process.stdout.write("error"); process.exit(0); }
    const edited = (Array.isArray(d.warnings) ? d.warnings : []).filter((w) => w && w.code === "edited" && typeof w.path === "string" && !w.path.includes("\n"));
    process.stdout.write([d.error ? "error" : String(d.result), ...edited.map((w) => `edited\t${w.path}`)].join("\n"));
  ' "$TMPH/ask.json" 2>/dev/null) || wynik="error"
  local linia
  while IFS= read -r linia; do
    case "$linia" in edited*) zmieniony_zostaje "${linia#*	}" ;; esac
  done <<< "$(sed 1d <<< "$wynik")"
  case "$(head -n 1 <<< "$wynik")" in
    uninstalled) ok "the /ask command for Claude is gone" ;;
    nothing-to-remove) ;;
    *) zdejmij_ask_po_znaczniku ;;
  esac
}

# Oddanie hooków instalacji ze źródeł z kopii przepięcia: każdy plik musi mieć dziś sumę „po” z manifestu.
oddaj_hooki() {
  local m="$PRZEP/manifest.tsv" rodzaj sc bylo tryb przed po kopia teraz zmienione="" tmp
  while IFS=$'\t' read -r rodzaj sc bylo tryb przed po kopia; do
    case "$rodzaj" in file) ;; agent) [ "$bylo" = 1 ] && [ -e "$sc" ] && zmienione="$zmienione $sc"; continue ;; *) continue ;; esac
    if [ -L "$sc" ]; then zmienione="$zmienione $sc"; continue; fi
    if [ -f "$sc" ]; then teraz=$(shasum -a 256 "$sc" | awk '{print $1}'); else teraz=-; fi
    [ "$teraz" = "$po" ] || zmienione="$zmienione $sc"
  done < "$m"
  if [ -n "$zmienione" ]; then
    uwaga "Changed since this app took over, so nothing was put back:$zmienione"
    uwaga "The backup is in $PRZEP. Put those files back by hand, or keep them, then run this again with --bez-hookow."
    blad "the app stays where it is"
  fi
  echo "These files go back to the source build (from $PRZEP):"
  while IFS=$'\t' read -r rodzaj sc bylo tryb przed po kopia; do
    case "$rodzaj" in file|agent) [ "$bylo" = 1 ] && echo "  $sc: previous version" || echo "  $sc: remove (it was not there before)" ;; esac
  done < "$m"
  potwierdz "Give the hooks back to the source build?" || { uwaga "The hooks stay."; blad "the app stays where it is"; }
  while IFS=$'\t' read -r rodzaj sc bylo tryb przed po kopia; do
    case "$rodzaj" in file|agent) ;; *) continue ;; esac
    if [ "$bylo" = 0 ]; then [ "$rodzaj" = file ] && rm -f -- "$sc"; continue; fi
    mkdir -p "$(dirname "$sc")"
    tmp="$(dirname "$sc")/.$(basename "$sc").mo-$$"
    cp "$PRZEP/$kopia" "$tmp" && chmod "$tryb" "$tmp" && mv -f "$tmp" "$sc" || { rm -f "$tmp"; blad "could not put back $sc (the backup is in $PRZEP)"; }
    [ "$rodzaj" = agent ] && "$LAUNCHCTL" bootstrap "gui/$(id -u)" "$sc" >/dev/null 2>&1 || true
  done < "$m"
  mv "$PRZEP" "$PRZEP.reverted" 2>/dev/null || true
  ok "hooks given back to the source build. Restart your Claude Code sessions."
}

# Tylko gotowa aplikacja zostawia hooki innej kopii; budowa ze źródeł zdejmuje je przez demona jak dotąd.
if [ $HOOKI = 1 ] && [ $GOTOWA = 1 ] && [ "$HOOKI_CEL" = inne ]; then
  ok "the hooks point to another copy of modularOS (or were edited by hand); left as they are"
  HOOKI=0
elif [ $HOOKI = 1 ] && [ "$HOOKI_CEL" = ta ] && [ -n "$PRZEP" ]; then
  oddaj_hooki
  HOOKI=0
fi
if [ $HOOKI = 1 ]; then
  NODE="$APP/Contents/Helpers/node"; DOCKD="$APP/Contents/Resources/daemon/dockd.cjs"
  if [ -x "$NODE" ] && [ -f "$DOCKD" ]; then
    # Bez --codex: demon sam sprząta istniejący plik Codexa, a plik, którego nie da się zapisać (dowiązanie,
    # uszkodzony), pomija z ostrzeżeniem zamiast odmawiać całego odinstalowania.
    TMPH=$(mktemp -d "${TMPDIR:-/tmp}/modularos-odinstaluj.XXXXXX")
    echo "Preview of the hooks to remove:"
    MC_DOCK_LANG=en "$NODE" "$DOCKD" hooks uninstall --dry-run --json > "$TMPH/podglad.json" 2> "$TMPH/podglad.err" || true
    set +e; hooki_opis "$TMPH/podglad.json"; KOD=$?; set -e
    if [ $KOD = 7 ]; then
      ok "no modularOS hooks to remove"
    elif [ $KOD = 6 ]; then
      ok "nothing this script can remove"
      zostaja_pytanie
    elif [ $KOD != 0 ]; then
      [ $KOD = 8 ] || echo "  the daemon could not prepare the preview (details: $TMPH/podglad.err)"
      uwaga "The hooks stay. Remove the modularOS entries (\"dock-hook\") from ~/.claude/settings.json (hooks section) and ~/.codex/hooks.json by hand, then run this script again with --bez-hookow."
      blad "the app stays where it is"
    elif potwierdz "Remove these hooks?"; then
      EXPECT=(); [ -s "$TMPH/expect" ] && EXPECT=(--expect "$(cat "$TMPH/expect")")
      set +e
      MC_DOCK_LANG=en "$NODE" "$DOCKD" hooks uninstall --json ${EXPECT[@]+"${EXPECT[@]}"} > "$TMPH/zapis.json" 2> "$TMPH/zapis.err"
      KOD_D=$?
      hooki_opis "$TMPH/zapis.json" >/dev/null; KOD=$?
      set -e
      if [ $KOD_D != 0 ] || { [ $KOD != 0 ] && [ $KOD != 7 ]; }; then
        hooki_opis "$TMPH/zapis.json" || true
        blad "dockd hooks uninstall failed (the app stays where it is; details: $TMPH/zapis.err)"
      fi
      hooki_opis "$TMPH/zapis.json" || true
      if [ -s "$TMPH/zostaje" ]; then
        ok "hooks removed, except the entries listed below. Restart your Claude Code sessions."
        zostaja_pytanie
      else
        ok "hooks removed (as listed above). Restart your Claude Code sessions."
      fi
    else
      uwaga "The hooks stay. Without the app they point to a missing program, so Claude Code may report a hook error. Remove the modularOS entries (\"dock-hook\") from ~/.claude/settings.json (hooks section) and ~/.codex/hooks.json by hand, or run this script again before moving the app back."
    fi
    # Polecenie `modularos` w ~/.local/bin i notka dla Claude (Connect): przed przeniesieniem aplikacji i katalogu
    # usługi, bo usługa zdejmuje tylko pliki ze swojego stanu w tym katalogu (bez stanu: pliki ze znacznikiem).
    zdejmij_polecenie_usluga
    zdejmij_ask_usluga
  else
    uwaga "the app has no daemon, so the hooks cannot be removed automatically."
    uwaga "Remove the entries with \"dock-hook\" from ~/.claude/settings.json (hooks section) and ~/.codex/hooks.json by hand."
    zdejmij_polecenie_po_znaczniku
    zdejmij_ask_po_znaczniku
  fi
fi
# --bez-hookow: hooki zostają, ale polecenie i notka idą razem z aplikacją (skrypt sam, bez usługi).
[ $BEZ_HOOKOW = 1 ] && zdejmij_polecenie_po_znaczniku
[ $BEZ_HOOKOW = 1 ] && zdejmij_ask_po_znaczniku

# Podpis odczytany przed przeniesieniem aplikacji: lista na końcu podaje prawdziwą nazwę tożsamości.
PODPIS=$(autorytet_podpisu "$APP")
case "$PODPIS" in ""|"ad hoc") PODPIS="" ;; esac

# ── Aplikacja ───────────────────────────────────────────────────────────────────────────────────────────────────────
mkdir -p "$KOPIE"
mv "$APP" "$KOPIE/${NAZWA_APP%.app}-uninstalled-$DATA.app" || blad "could not move $APP (permissions?)"
ok "app moved to $KOPIE/${NAZWA_APP%.app}-uninstalled-$DATA.app"
# Zgoda na start usługi i wybór wobec instalacji ze źródeł: ponowna instalacja z obrazu pyta od nowa (bez gestu
# usługa nie startuje). Ten sam klucz co ReadyAppGate.acceptedKey i SourceInstallChoice.key (MOCore).
# Sam kod wyjścia `defaults delete` nic nie mówi (brak klucza też daje 1): o wyniku decyduje odczyt po usunięciu.
# Znacznik gestu „Set up…” (agents.installedByGesture, AgentSwitch w MOCore): zdejmowany przy każdym odinstalowaniu,
# także budowy ze źródeł, więc polecenie założone potem z Terminala nie otwiera sterowania przez agenta bez nowego gestu.
KLUCZE_APLIKACJI="agents.installedByGesture"
[ $GOTOWA = 1 ] && KLUCZE_APLIKACJI="readyApp.setupAccepted readyApp.sourceChoice $KLUCZE_APLIKACJI"
ZGODA_KLUCZE=""
# Każdy klucz w osobnej linii `"$DEFAULTS" delete … <klucz>`: test aplikacji (ReadyAppFirstRunTests) czyta stąd klucze.
if [ $GOTOWA = 1 ]; then
  "$DEFAULTS" delete com.receptionos.moduleone readyApp.setupAccepted >/dev/null 2>&1 || true
  "$DEFAULTS" delete com.receptionos.moduleone readyApp.sourceChoice >/dev/null 2>&1 || true
fi
"$DEFAULTS" delete com.receptionos.moduleone agents.installedByGesture >/dev/null 2>&1 || true
for k in $KLUCZE_APLIKACJI; do
  "$DEFAULTS" read com.receptionos.moduleone "$k" >/dev/null 2>&1 && ZGODA_KLUCZE="$ZGODA_KLUCZE $k"
done
if [ -z "$ZGODA_KLUCZE" ]; then
  [ $GOTOWA = 1 ] && ok "the service consent and the source build choice were cleared: if you install the app again, Set Up asks again"
else
  ZGODA_ZOSTALA=1
  case "$ZGODA_KLUCZE" in
    *readyApp.*) uwaga "could not clear the service consent in the app's settings: installed again, the app would start its service without asking in Set Up." ;;
    *) uwaga "could not clear the agents setting in the app's settings: installed again, agents could change modularOS without Set up... in Settings > Agents." ;;
  esac
  uwaga "Clear it by hand in Terminal, then check that it is gone (\"does not exist\"):"
  for k in $ZGODA_KLUCZE; do echo "       defaults delete com.receptionos.moduleone $k"; done
  for k in $ZGODA_KLUCZE; do echo "       defaults read com.receptionos.moduleone $k"; done
fi

# ── Stan demona ─────────────────────────────────────────────────────────────────────────────────────────────────────
if [ $WSZYSTKO = 1 ] && [ $WSPOLNE = 0 ]; then
  echo "  The daemon state stays in ~/.modular-context/dock/: modularOS built from source on this Mac uses it too."
elif [ $WSZYSTKO = 1 ] && [ -d "$HOME/.modular-context/dock" ]; then
  mv "$HOME/.modular-context/dock" "$KOPIE/dock-$DATA" && ok "daemon state moved to $KOPIE/dock-$DATA"
else
  echo "  The daemon state stays in ~/.modular-context/dock/ (move it out with --wszystko if you are not coming back)."
fi

# ── Pliki raportów ──────────────────────────────────────────────────────────────────────────────────────────────────
# Kolejka niewysłanych raportów, identyfikator instalacji i stan raportów: usuwane zawsze, bez kopii. Dowiązanie
# w miejscu katalogu: znika samo dowiązanie, to, na co wskazuje, zostaje.
TEL="$HOME/.modular-context/telemetry"
if [ $WSPOLNE = 0 ]; then
  echo "  The report files in ~/.modular-context/telemetry/ stay: modularOS built from source on this Mac uses them too."
elif [ -L "$TEL" ]; then
  rm -f -- "$TEL" && ok "report files: ~/.modular-context/telemetry was a link; the link was removed, not what it points to"
elif [ -d "$TEL" ]; then
  if rm -rf -- "$TEL"; then
    ok "report files deleted: ~/.modular-context/telemetry/ (reports not sent yet, the installation ID, the reports setting)"
  else
    uwaga "could not delete ~/.modular-context/telemetry/ (permissions?). Delete that folder by hand."
  fi
elif [ -e "$TEL" ]; then
  rm -f -- "$TEL" && ok "report files deleted: ~/.modular-context/telemetry"
else
  echo "  No report files in ~/.modular-context/telemetry/, nothing to delete."
fi
# Pamięć Sparkle (aktualizacje gotowej aplikacji): tylko gdy nikt inny jej nie używa.
SPARKLE="$HOME/Library/Caches/com.receptionos.moduleone/org.sparkle-project.Sparkle"
if [ $GOTOWA = 1 ] && [ $WSPOLNE = 1 ] && [ -d "$SPARKLE" ] && [ ! -L "$SPARKLE" ]; then
  rm -rf -- "$SPARKLE" && ok "update cache deleted: ~/Library/Caches/com.receptionos.moduleone/org.sparkle-project.Sparkle"
fi
echo "  To bring the app back, move the copy from $KOPIE to $CEL."

# ── Czego skrypt nie rusza ──────────────────────────────────────────────────────────────────────────────────────────
# Wszystko niżej przeżywa odinstalowanie celowo: ponowna instalacja z tym samym podpisem zachowuje zgody macOS,
# a wpisy Tailscale i pary należą też do innych Maców. Skrypt tylko mówi, jak to zdjąć ręcznie.
TS="tailscale"; [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ] && ! command -v tailscale >/dev/null 2>&1 \
  && TS="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
echo ""
echo "Not touched by this script (remove by hand only if you are not coming back):"
echo "  1. Multiplayer pairs. Every Mac you paired with still lists this one. On each of them: Settings > Multiplayer,"
echo "     select this Mac, \"remove\". This Mac's own Multiplayer key stays in the keychain (point 3), its list of"
echo "     pairs in ~/.modular-context/dock/multiplayer/ (moved out with --wszystko)."
echo "  2. Tailscale serve. If you turned on Multiplayer or the phone page, Tailscale keeps forwarding to a port"
echo "     nothing listens on. See what is there first, then turn off only the modularOS entries:"
echo "       $TS serve status"
echo "       $TS serve --https=8443 off     # Multiplayer"
echo "       $TS serve --https=443 off      # phone page (skip it if you use :443 for something else)"
echo "  3. Keychain entries (Keychain Access, search \"modularOS\", or in Terminal; each command removes one"
echo "     entry, repeat it until it says the item could not be found):"
echo "       security delete-generic-password -s com.receptionos.moduleone.multiplayer   # Multiplayer key"
echo "       security delete-generic-password -s com.receptionos.moduleone.remote        # phone access"
echo "       security delete-generic-password -s com.receptionos.modularos.keys          # API keys (ElevenLabs, OpenAI)"
echo "       security delete-generic-password -s com.receptionos.moduleone.secrets       # secrets"
echo "       security delete-generic-password -s com.receptionos.moduleone.telemetry     # reports switch and seal key"
echo "     The reports entry keeps your choice to turn reports off: keep it if you may install again."
if [ -n "$PODPIS" ]; then
  echo "     The signing identity \"$PODPIS\" (a certificate and its private key):"
  echo "       security delete-identity -c \"$PODPIS\""
else
  echo "     The signing identity (default \"modularOS Local Signing\", or the name you gave with --tozsamosc):"
  echo "       security delete-identity -c \"modularOS Local Signing\""
fi
echo "     Keep the identity if you may install again: a new one makes macOS ask for its permissions again."
echo "  4. The Obsidian plugin (scripts/zainstaluj-wtyczke.sh --przywroc \"<vault>\") and logs in ~/Library/Logs/modular-context/."
if [ $ZOSTALY = 1 ]; then
  echo ""
  uwaga "Not fully uninstalled: modularOS hook entries stay in:"
  while IFS= read -r p; do echo "      $p"; done < "$TMPH/zostaje"
fi
if [ $ZGODA_ZOSTALA = 1 ]; then
  echo ""
  case "$ZGODA_KLUCZE" in
    *readyApp.*) uwaga "Not fully uninstalled: the service consent is still in the app's settings (commands above, after the app was moved)." ;;
    *) uwaga "Not fully uninstalled: the agents setting is still in the app's settings (commands above, after the app was moved)." ;;
  esac
  exit 5
fi
