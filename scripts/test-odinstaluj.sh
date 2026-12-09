#!/bin/bash
# Testy scripts/odinstaluj.sh bez prawdziwej aplikacji, bez /Applications i bez prawdziwego ~/.claude: atrapa bundla
# w katalogu tymczasowym (Helpers/node = node z systemu, Resources/daemon/dockd.cjs = atrapa demona), HOME i
# MO_KOPIE w katalogu tymczasowym. Sprawdza, że wszystko, co skrypt pokazuje człowiekowi, jest po angielsku (atrapa
# demona w trybie tekstowym mówi po polsku, jak prawdziwy dockd, więc przeciek tekstu demona = FAIL), że zapis idzie
# z --expect z podglądu, że odmowa demona zostawia aplikację na miejscu, a aplikacja ląduje w kopii, i że na końcu
# stoi lista tego, czego skrypt nie rusza (pęk kluczy, tailscale serve, pary Multiplayera), z poleceniami, oraz że
# pliki raportów (~/.modular-context/telemetry/) znikają zawsze, a skrypt mówi o tym na ekranie.
#
# Użycie: scripts/test-odinstaluj.sh        Kod wyjścia: 0 = wszystko zielone, 1 = co najmniej jeden błąd.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d -t modularos-test-odinstaluj); trap 'rm -rf "$TMP"' EXIT
NODE_SYS=$(command -v node || true)
[ -n "$NODE_SYS" ] || { echo "test-odinstaluj: node is needed for this test"; exit 1; }
BLEDY=0; N=0
ok_()   { N=$((N + 1)); echo "ok    $1"; }
fail_() { N=$((N + 1)); BLEDY=$((BLEDY + 1)); echo "FAIL  $1"; }
ma()    { if grep -qF -- "$2" "$3"; then ok_ "$1"; else fail_ "$1 (brak w wyjściu: $2)"; fi; }
nie_ma(){ if grep -qF -- "$2" "$3"; then fail_ "$1 (jest w wyjściu: $2)"; else ok_ "$1"; fi; }
angielski() {  # bez polskich liter i bez zdań demona w trybie tekstowym
  if LC_ALL=C grep -q $'\xc4[\x84-\x87\x98\x99]\|\xc5[\x81-\x84\x9a\x9b\xb9-\xbc]\|\xc3[\x93\xb3]' "$2" \
     || grep -qiE 'podgląd|nic nie zapisano|kopia zapasowa|usunięto|ODMOWA|BŁĄD|ostrzeżenie|użycie' "$2"; then
    fail_ "$1 (polski tekst w wyjściu)"; sed 's/^/      | /' "$2"
  else ok_ "$1"; fi
}

# Atrapa `defaults delete <domena> <klucz>` na pliku plist w HOME testu: prawdziwa domena aplikacji nigdy nie jest
# czytana ani zmieniana (cfprefsd nie patrzy na HOME, więc prawdziwe defaults poszłoby do ustawień właściciela).
mkdir -p "$TMP/bin"
cat > "$TMP/bin/defaults" <<'EOF'
#!/bin/bash
echo "$*" >> "$HOME/defaults.log"
[ $# = 3 ] || exit 2
case "$1" in
  # zapis odrzucony (np. ustawienia zablokowane): komunikat i kod 1, klucz zostaje
  delete) if [ -e "$HOME/defaults-zablokowane" ]; then echo "Could not write domain $2" >&2; exit 1; fi
          /usr/libexec/PlistBuddy -c "Delete :$3" "$HOME/Library/Preferences/$2.plist" >/dev/null 2>&1 ;;
  read) /usr/libexec/PlistBuddy -c "Print :$3" "$HOME/Library/Preferences/$2.plist" 2>/dev/null || { echo "does not exist" >&2; exit 1; } ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$TMP/bin/defaults"
export MO_DEFAULTS="$TMP/bin/defaults"
zrob_aplikacje() {  # $1 = katalog Applications; $2 = tryb atrapy demona (ok | odmowa | puste)
  local app="$1/moduleONE.app"
  mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/daemon" "$app/Contents/MacOS"
  printf '#!/bin/bash\nexec "%s" "$@"\n' "$NODE_SYS" > "$app/Contents/Helpers/node"
  chmod +x "$app/Contents/Helpers/node"
  printf '%s\n' "$2" > "$app/Contents/Resources/daemon/tryb"
  cat > "$app/Contents/Resources/daemon/dockd.cjs" <<'EOF'
// Atrapa dockd: `hooks uninstall` jak prawdziwy demon (tekst po polsku, --json = kontrakt schema 1).
const fs = require("fs"), path = require("path");
const a = process.argv.slice(2), tryb = fs.readFileSync(path.join(__dirname, "tryb"), "utf8").trim();
fs.appendFileSync(path.join(__dirname, "wywolania"), a.join(" ") + "\n");
const SUMA = "ab".repeat(32), dry = a.includes("--dry-run"), json = a.includes("--json");
// `agent-link uninstall --json`: plik `link` obok (brak = nic do zdjęcia, `blad` = błąd bez listy plików).
if (a[0] === "agent-link" && a[1] === "uninstall" && json) {
  const lt = fs.existsSync(path.join(__dirname, "link")) ? fs.readFileSync(path.join(__dirname, "link"), "utf8").trim() : "nic";
  const lb = { schema: 1, command: "uninstall", dryRun: false, expect: null, backups: [], warnings: [] };
  // `jeden` / `oba`: plik (pliki) zmienione przez osobę zostają z ostrzeżeniem `edited` (ścieżki w HOME testu).
  const cmd = path.join(process.env.HOME, ".local/bin/modularos"), note = path.join(process.env.CLAUDE_CONFIG_DIR || path.join(process.env.HOME, ".claude"), "skills/modularos/SKILL.md");
  const ed = (p) => ({ code: "edited", path: p, message: `${p} was changed by hand after modularOS added it, so it stays.` });
  if (lt === "jeden") { process.stdout.write(JSON.stringify({ ...lb, result: "uninstalled", exitCode: 0, warnings: [ed(note)],
    files: [{ target: "command", path: cmd, status: "delete" }, { target: "note", path: note, status: "absent" }] })); process.exit(0); }
  if (lt === "oba") { process.stdout.write(JSON.stringify({ ...lb, result: "nothing-to-remove", exitCode: 0, warnings: [ed(cmd), ed(note)],
    files: [{ target: "command", path: cmd, status: "absent" }, { target: "note", path: note, status: "absent" }] })); process.exit(0); }
  if (lt === "blad") { process.stdout.write(JSON.stringify({ ...lb, result: "error", exitCode: 1, files: [], error: { kind: "io", code: "EACCES", message: "EACCES", path: null } })); process.exit(1); }
  process.stdout.write(JSON.stringify({ ...lb, result: "nothing-to-remove", exitCode: 0, files: [] }));
  process.exit(0);
}
if (a[0] !== "hooks" || a[1] !== "uninstall") { process.stderr.write("użycie: dockd hooks …\n"); process.exit(2); }
if (!json) {
  process.stdout.write("=== /HOME/.claude/settings.json (zmiana)\nhooks (teraz)\nPodgląd — nic nie zapisano. Zatwierdź: dockd hooks uninstall\n");
  process.exit(0);
}
const base = { schema: 1, command: "uninstall", dryRun: dry, expect: SUMA, warnings: [] };
if (tryb === "odmowa") {
  process.stdout.write(JSON.stringify({ ...base, result: null, exitCode: 2, files: [], backups: [],
    error: { kind: "refusal", code: "legacy-other-file", message: "ODMOWA: wpisy w innym pliku", path: "/HOME/.claude/settings.local.json", hint: null } }));
  process.exit(2);
}
if (!dry && a[a.indexOf("--expect") + 1] !== SUMA) { process.stdout.write(JSON.stringify({ ...base, error: { kind: "changed-since-preview", code: "changed-since-preview", message: "zmiana od podglądu" } })); process.exit(1); }
// Ostrzeżenia jak prawdziwy demon: angielskie tylko przy MC_DOCK_LANG=en, inaczej po polsku.
const en = (process.env.MC_DOCK_LANG || "") === "en";
const ostrz = [];
if (tryb === "zostaje" || tryb === "tylko-zostaje") ostrz.push({ code: "entries-elsewhere", message: en
  ? "modularOS entries (2) stay in /HOME/.claude/settings.local.json. To remove them: dockd hooks uninstall --only claude --claude-settings /HOME/.claude/settings.local.json"
  : "wpisy tablicy (2) zostają w /HOME/.claude/settings.local.json — usuń: dockd hooks uninstall --only claude --claude-settings /HOME/.claude/settings.local.json" });
if (tryb === "zostaje") ostrz.push({ code: "codex-skipped", message: en ? "skipping /HOME/.codex/hooks.json (symlink)" : "pomijam /HOME/.codex/hooks.json (dowiązanie)" });
base.warnings = ostrz;
const pliki = tryb === "puste" || tryb === "tylko-zostaje"
  ? [{ target: "claude", path: "/HOME/.claude/settings.json", status: "unchanged", before: { ours: 0 }, changes: { removed: [], legacyRemoved: 0 } }]
  : [{ target: "claude", path: "/HOME/.claude/settings.json", status: "change", before: { ours: 3 }, changes: { removed: ["Stop", "SessionStart", "Notification"], legacyRemoved: 0 } },
     { target: "codex", path: "/HOME/.codex/hooks.json", status: "delete", before: { ours: 2 }, changes: { removed: ["Stop", "SessionStart"], legacyRemoved: 0 } }];
const nic = tryb === "puste" || tryb === "tylko-zostaje";
process.stdout.write(JSON.stringify({ ...base, result: dry ? "preview" : (nic ? "nothing-to-remove" : "uninstalled"), exitCode: 0,
  files: tryb === "zostaje" ? pliki.slice(0, 1) : pliki, backups: dry || nic ? [] : ["/HOME/.modular-context/dock/backups/settings.json.1"] }, null, 2) + "\n");
EOF
}

przebieg() {  # $1 = nazwa, $2 = tryb atrapy; reszta = opcje odinstaluj.sh
  local nazwa=$1 tryb=$2; shift 2
  local H="$TMP/$nazwa/home"
  mkdir -p "$H/Applications" "$H/.codex"
  zrob_aplikacje "$H/Applications" "$tryb"
  [ -n "${MO_LINK_TRYB:-}" ] && printf '%s\n' "$MO_LINK_TRYB" > "$H/Applications/moduleONE.app/Contents/Resources/daemon/link"
  local TD="$H/.modular-context/telemetry"
  case "${TEL_TRYB:-katalog}" in   # pliki raportów: katalog z kolejką, identyfikatorem i stanem | dowiązanie | brak
    katalog) mkdir -p "$TD/sub"; printf '{"v":1}\n' > "$TD/outbox.jsonl"; printf '01234567-89ab-4cde-8f01-23456789abcd\n' > "$TD/install-id"
             printf '{"enabled":true}\n' > "$TD/state.json"; : > "$TD/disabled"; : > "$TD/sub/x" ;;
    dowiazanie) mkdir -p "$TMP/$nazwa/cel-dowiazania" "$H/.modular-context"; : > "$TMP/$nazwa/cel-dowiazania/zostaje"
                ln -s "$TMP/$nazwa/cel-dowiazania" "$TD" ;;
  esac
  HOME="$H" MO_CODESIGN="${MO_CODESIGN:-/usr/bin/false}" MO_KOPIE="$H/kopie" TMPDIR="$TMP/$nazwa/" /bin/bash "$ROOT/scripts/odinstaluj.sh" --cel "$H/Applications" "$@" \
    > "$TMP/$nazwa/out.txt" 2>&1
  echo $? > "$TMP/$nazwa/kod"
}

# 1. Zwykłe odinstalowanie z --tak: podgląd, zapis z --expect, aplikacja w kopii, wszystko po angielsku.
przebieg t1 ok --tak
O="$TMP/t1/out.txt"
[ "$(cat "$TMP/t1/kod")" = 0 ] && ok_ "zwykłe: kod 0" || { fail_ "zwykłe: kod $(cat "$TMP/t1/kod")"; sed 's/^/      | /' "$O"; }
angielski "zwykłe: wyjście po angielsku" "$O"
ma "zwykłe: podgląd pliku Claude" "/HOME/.claude/settings.json: remove 3 modularOS hook entries (Stop, SessionStart, Notification)" "$O"
ma "zwykłe: plik Codex do usunięcia" "/HOME/.codex/hooks.json: remove the file" "$O"
ma "zwykłe: kopia zapasowa po zapisie" "backup of the previous file: /HOME/.modular-context/dock/backups/settings.json.1" "$O"
ma "zwykłe: hooki zdjęte" "hooks removed" "$O"
[ "$(grep -c "settings.json: remove 3 modularOS hook entries" "$O")" = 1 ] && ok_ "zwykłe: lista hooków raz (podgląd), bez powtórki po zapisie" || fail_ "zwykłe: lista hooków powtórzona po zapisie"
W="$TMP/t1/home/kopie"
if ls -d "$W"/moduleONE-uninstalled-*.app/Contents/Resources/daemon >/dev/null 2>&1; then ok_ "zwykłe: aplikacja w kopii (moduleONE-uninstalled-<data>.app)"; else fail_ "zwykłe: brak aplikacji w kopii"; fi
WY=$(cat "$W"/moduleONE-uninstalled-*.app/Contents/Resources/daemon/wywolania 2>/dev/null)
if grep -q -- "--dry-run --json" <<<"$WY" && grep -q -- "--json --expect $(printf 'ab%.0s' {1..32})" <<<"$WY"; then ok_ "zwykłe: podgląd --json, zapis --json --expect <suma z podglądu>"; else fail_ "zwykłe: wywołania demona: $WY"; fi
if grep -qv -- "--json" <<<"$WY"; then fail_ "zwykłe: wywołanie demona bez --json (tekst demona jest po polsku)"; else ok_ "zwykłe: każde wywołanie demona z --json"; fi
nie_ma "zwykłe: bez „are gone”, gdy polecenia i notki nie było" "are gone" "$O"
# ~/.codex istnieje, ale bez --codex: demon sam sprząta Codexa, a plik, którego nie umie zapisać, pomija z ostrzeżeniem.
if grep -q -- "--codex" <<<"$WY"; then fail_ "zwykłe: --codex dodane automatycznie (dowiązanie w pliku Codexa zablokowałoby całość)"; else ok_ "zwykłe: bez --codex mimo ~/.codex"; fi

# 2. Odmowa demona: aplikacja zostaje, zdanie po angielsku z klasą odmowy.
przebieg t2 odmowa --tak
O="$TMP/t2/out.txt"
angielski "odmowa: wyjście po angielsku" "$O"
ma "odmowa: klasa odmowy" "the daemon refused (refusal, legacy-other-file)" "$O"
ma "odmowa: hooki zostają" "The hooks stay" "$O"
ma "odmowa: aplikacja zostaje" "the app stays where it is" "$O"
[ "$(cat "$TMP/t2/kod")" = 1 ] && ok_ "odmowa: kod 1" || fail_ "odmowa: kod $(cat "$TMP/t2/kod")"
if [ -d "$TMP/t2/home/Applications/moduleONE.app" ]; then ok_ "odmowa: aplikacja na miejscu"; else fail_ "odmowa: aplikacja przeniesiona mimo odmowy"; fi

# 3. Nic do zdjęcia: bez pytania, aplikacja przeniesiona.
przebieg t3 puste --tak
O="$TMP/t3/out.txt"
angielski "puste: wyjście po angielsku" "$O"
ma "puste: nic do zdjęcia" "no modularOS hooks to remove" "$O"
nie_ma "puste: bez zapisu" "hooks removed" "$O"

# 3a. Nic do zdjęcia, ale wpisy zostają w innym pliku Claude: bez „no modularOS hooks to remove”, ścieżka na ekranie,
#     pytanie przed przeniesieniem aplikacji (bez terminala i bez --tak: aplikacja zostaje).
przebieg t3a tylko-zostaje < /dev/null
O="$TMP/t3a/out.txt"
angielski "zostają, bez potwierdzenia: po angielsku" "$O"
nie_ma "zostają: bez „nic do zdjęcia”" "no modularOS hooks to remove" "$O"
ma "zostają: ścieżka pliku z wpisami" "/HOME/.claude/settings.local.json: modularOS hook entries stay there" "$O"
ma "zostają, bez potwierdzenia: pytanie wymaga terminala" "confirmation needed" "$O"
[ "$(cat "$TMP/t3a/kod")" = 1 ] && ok_ "zostają, bez potwierdzenia: kod 1" || fail_ "zostają, bez potwierdzenia: kod $(cat "$TMP/t3a/kod")"
[ -d "$TMP/t3a/home/Applications/moduleONE.app" ] && ok_ "zostają, bez potwierdzenia: aplikacja na miejscu" || fail_ "zostają, bez potwierdzenia: aplikacja przeniesiona bez pytania"
[ -e "$TMP/t3a/home/.modular-context/telemetry/install-id" ] && ok_ "zostają, bez potwierdzenia: pliki raportów nietknięte" || fail_ "zostają, bez potwierdzenia: pliki raportów usunięte"
przebieg t3b tylko-zostaje --tak
O="$TMP/t3b/out.txt"
angielski "zostają, --tak: po angielsku" "$O"
ma "zostają, --tak: lista na końcu" "Not fully uninstalled: modularOS hook entries stay in:" "$O"
nie_ma "zostają, --tak: bez „nic do zdjęcia”" "no modularOS hooks to remove" "$O"
[ "$(cat "$TMP/t3b/kod")" = 0 ] && ok_ "zostają, --tak: kod 0 (zgoda na pozostawienie)" || fail_ "zostają, --tak: kod $(cat "$TMP/t3b/kod")"
# 3b. Część zdjęta, część zostaje (inny plik Claude, plik Codexa pominięty): nie „hooks removed (as listed above)”.
przebieg t3c zostaje --tak
O="$TMP/t3c/out.txt"
angielski "część zostaje: po angielsku" "$O"
ma "część zostaje: Codex pominięty ze ścieżką" "/HOME/.codex/hooks.json: skipped" "$O"
ma "część zostaje: inny plik Claude ze ścieżką" "/HOME/.claude/settings.local.json: modularOS hook entries stay there" "$O"
ma "część zostaje: zdanie o wyjątkach" "hooks removed, except the entries listed below" "$O"
nie_ma "część zostaje: bez zdania o pełnym zdjęciu" "hooks removed (as listed above)" "$O"
ma "część zostaje: lista na końcu" "Not fully uninstalled" "$O"

# 3c. Zgoda na start usługi, której nie da się usunąć z ustawień aplikacji: bez „were cleared”, polecenie i kod 5.
gotowa_c13() {
  local H="$TMP/$1/home" A
  mkdir -p "$H/Applications" "$H/Library/Preferences"
  zrob_aplikacje "$H/Applications" puste
  A="$H/Applications/moduleONE.app"
  printf '{\n  "moduleONECommit": "abababababab",\n  "exportTree": "%s"\n}\n' "$(printf 'ab%.0s' {1..20})" > "$A/Contents/Resources/BUILDINFO.json"
  /usr/libexec/PlistBuddy -c "Add :readyApp.setupAccepted bool true" -c "Add :readyApp.sourceChoice string useThisApp" \
    "$H/Library/Preferences/com.receptionos.moduleone.plist" >/dev/null
}
gotowa_c13 c13; : > "$TMP/c13/home/defaults-zablokowane"
HOME="$TMP/c13/home" MO_CODESIGN=/usr/bin/false MO_KOPIE="$TMP/c13/home/kopie" TMPDIR="$TMP/c13/" MO_APPS_DIRS="$TMP/c13/home/Applications" \
  /bin/bash "$ROOT/scripts/odinstaluj.sh" --cel "$TMP/c13/home/Applications" --bez-hookow --tak > "$TMP/c13/out.txt" 2>&1; KOD13=$?
O="$TMP/c13/out.txt"
angielski "zgoda zostaje: po angielsku" "$O"
nie_ma "zgoda zostaje: bez „were cleared”" "were cleared" "$O"
ma "zgoda zostaje: polecenie ręczne" "defaults delete com.receptionos.moduleone readyApp.setupAccepted" "$O"
ma "zgoda zostaje: zdanie na końcu" "the service consent is still in the app's settings" "$O"
[ $KOD13 = 5 ] && ok_ "zgoda zostaje: kod 5" || fail_ "zgoda zostaje: kod $KOD13"
/usr/libexec/PlistBuddy -c "Print :readyApp.setupAccepted" "$TMP/c13/home/Library/Preferences/com.receptionos.moduleone.plist" >/dev/null 2>&1 \
  && ok_ "zgoda zostaje: atrapa naprawdę zostawiła klucz" || fail_ "zgoda zostaje: klucz zniknął (atrapa nie blokuje)"
gotowa_c13 c13b
HOME="$TMP/c13b/home" MO_CODESIGN=/usr/bin/false MO_KOPIE="$TMP/c13b/home/kopie" TMPDIR="$TMP/c13b/" MO_APPS_DIRS="$TMP/c13b/home/Applications" \
  /bin/bash "$ROOT/scripts/odinstaluj.sh" --cel "$TMP/c13b/home/Applications" --bez-hookow --tak > "$TMP/c13b/out.txt" 2>&1; KOD13=$?
ma "zgoda usunięta: zdanie" "were cleared" "$TMP/c13b/out.txt"
[ $KOD13 = 0 ] && ok_ "zgoda usunięta: kod 0" || fail_ "zgoda usunięta: kod $KOD13"

# 3b. Polecenie `modularos` i notka dla Claude.
# Treść jak z `dockd agent-link install`: skrypt = szablon shim.sh z pierwszym kandydatem, notka = NOTE_TEXT, a obok
# wcześniejsza treść NOTE_TEXT_V1 (osoba, która ma notkę sprzed aktualizacji). Kopie dosłowne; te same treści są
# przypięte w agent-link.test.ts (tam też parytet funkcji odinstaluj.sh z texts.ts), więc zmiana notki wymaga obu.
NOTKA_TEKST='---
name: modularos
description: Use when the person asks about modularOS (the app at the top of their Mac screen that shows their AI agents), how it is set up, or to change one of its settings.
---
<!-- installed by modularOS Connect -->
Run `modularos guide` as a single command, alone, and follow what it prints.
Do not rely on what you remember about modularOS; it changes between versions.
Only if the shell answers "command not found", run `~/.local/bin/modularos guide` as a new, separate command. Never join commands with `||` or `&&`.
If that is not found either, modularOS is not installed on this Mac: tell the person and stop.'
NOTKA_TEKST_V1='---
name: modularos
description: Use when the person asks about modularOS (the app at the top of their Mac screen that shows their AI agents), how it is set up, or to change one of its settings.
---
<!-- installed by modularOS Connect -->
Run `modularos guide` and follow what it prints.
If the shell says that command is not found, run `~/.local/bin/modularos guide` instead.
Do not rely on what you remember about modularOS; it changes between versions.
If neither works, modularOS is not installed on this Mac: tell the person and stop.'
znakowane() {  # $1 = HOME, $2 = katalog konfiguracji Claude: nasz skrypt, nasza notka, cudzy skrypt obok
  mkdir -p "$1/.local/bin" "$2/skills/modularos" "$2/skills/notes"
  sed 's|^first="@@MODULAROS_APP@@"$|first="/Somewhere/moduleONE.app"|' "$ROOT/core/packages/shared/agent/shim.sh" > "$1/.local/bin/modularos"
  printf '%s\n' "$NOTKA_TEKST" > "$2/skills/modularos/SKILL.md"
  printf -- '---\nname: notes\n---\nmine\n' > "$2/skills/notes/SKILL.md"
  printf '#!/bin/sh\necho mine\n' > "$1/.local/bin/other"
}
stan_linku() {  # $1 = HOME, reszta = pary target ścieżka: agent-link-state.json z sumami plików jak teraz na dysku
  local h=$1 out="" t p; shift
  while [ $# -gt 1 ]; do
    t=$1; p=$2; shift 2
    out="$out${out:+,}{\"target\":\"$t\",\"path\":\"$p\",\"sha256\":\"$(shasum -a 256 "$p" | awk '{print $1}')\",\"createdDirs\":[]}"
  done
  mkdir -p "$h/.modular-context/dock"
  printf '{\n  "schema": 1,\n  "files": [%s]\n}\n' "$out" > "$h/.modular-context/dock/agent-link-state.json"
}
# --bez-hookow: hooki zostają, polecenie i notka znikają (skrypt sam, po znaczniku; demon nie jest wołany).
mkdir -p "$TMP/k1/home/cfg" "$TMP/k1/home/Library/Preferences"; znakowane "$TMP/k1/home" "$TMP/k1/home/cfg"
/usr/libexec/PlistBuddy -c "Add :agents.installedByGesture bool true" -c "Add :agents.mayChange bool true" \
  "$TMP/k1/home/Library/Preferences/com.receptionos.moduleone.plist" >/dev/null
CLAUDE_CONFIG_DIR="$TMP/k1/home/cfg" przebieg k1 ok --bez-hookow --tak
O="$TMP/k1/out.txt"; H="$TMP/k1/home"
[ "$(cat "$TMP/k1/kod")" = 0 ] && ok_ "bez hooków: kod 0" || { fail_ "bez hooków: kod $(cat "$TMP/k1/kod")"; sed 's/^/      | /' "$O"; }
[ ! -e "$H/.local/bin/modularos" ] && [ ! -e "$H/cfg/skills/modularos" ] && ok_ "bez hooków: polecenie i notka zdjęte" || fail_ "bez hooków: polecenie albo notka zostały"
[ -f "$H/.local/bin/other" ] && [ -f "$H/cfg/skills/notes/SKILL.md" ] && ok_ "bez hooków: cudze pliki zostają" || fail_ "bez hooków: cudzy plik zniknął"
ma "bez hooków: zdanie" "the modularos command and the note for Claude are gone" "$O"
WY=$(cat "$H"/kopie/moduleONE-uninstalled-*.app/Contents/Resources/daemon/wywolania 2>/dev/null)
[ -z "$WY" ] && ok_ "bez hooków: demon nie wołany" || fail_ "bez hooków: wywołania demona: $WY"
P1=$(/usr/libexec/PlistBuddy -c Print "$H/Library/Preferences/com.receptionos.moduleone.plist" 2>/dev/null)
if ! grep -q installedByGesture <<<"$P1" && grep -q 'agents.mayChange = true' <<<"$P1"; then ok_ "bez hooków: znacznik gestu agents.installedByGesture usunięty, reszta zostaje"
else fail_ "bez hooków: ustawienia aplikacji po odinstalowaniu: $P1"; fi
grep -q "delete com.receptionos.moduleone agents.installedByGesture" "$H/defaults.log" && ok_ "bez hooków: defaults delete znacznika gestu" || fail_ "bez hooków: brak defaults delete agents.installedByGesture"
# Notka wcześniejszej treści bez ręcznych zmian, bez stanu: nadal nasza, znika razem z poleceniem.
mkdir -p "$TMP/k7/home/cfg"; znakowane "$TMP/k7/home" "$TMP/k7/home/cfg"
printf '%s\n' "$NOTKA_TEKST_V1" > "$TMP/k7/home/cfg/skills/modularos/SKILL.md"
CLAUDE_CONFIG_DIR="$TMP/k7/home/cfg" przebieg k7 ok --bez-hookow --tak
H="$TMP/k7/home"; O="$TMP/k7/out.txt"
[ ! -e "$H/.local/bin/modularos" ] && [ ! -e "$H/cfg/skills/modularos" ] && ok_ "bez hooków, bez stanu: wcześniejsza notka zdjęta" \
  || { fail_ "bez hooków, bez stanu: wcześniejsza notka została"; sed 's/^/      | /' "$O"; }
ma "bez hooków, wcześniejsza notka: zdanie" "the modularos command and the note for Claude are gone" "$O"
nie_ma "bez hooków, wcześniejsza notka: bez ostrzeżenia o zmianie" "was changed by hand" "$O"
# Plik ze znacznikiem, ale zmieniony przez osobę: bez stanu (treść inna niż szablon) i ze stanem (suma niezgodna) zostaje
# ze zdaniem ze ścieżką; plik zgodny z sumą ze stanu znika, choć różni się od szablonu (starsza wersja).
mkdir -p "$TMP/k4/home/cfg"; znakowane "$TMP/k4/home" "$TMP/k4/home/cfg"
printf '# my own line\n' >> "$TMP/k4/home/.local/bin/modularos"; printf 'My own line.\n' >> "$TMP/k4/home/cfg/skills/modularos/SKILL.md"
CLAUDE_CONFIG_DIR="$TMP/k4/home/cfg" przebieg k4 ok --bez-hookow --tak
H="$TMP/k4/home"; O="$TMP/k4/out.txt"
[ -f "$H/.local/bin/modularos" ] && [ -f "$H/cfg/skills/modularos/SKILL.md" ] && ok_ "bez hooków, bez stanu: zmienione pliki zostają" || fail_ "bez hooków, bez stanu: zmieniony plik usunięty"
ma "bez hooków: zdanie o zmienionym skrypcie" "~/.local/bin/modularos was changed by hand after modularOS added it, so it stays." "$O"
ma "bez hooków: zdanie o zmienionej notce" "~/cfg/skills/modularos/SKILL.md was changed by hand" "$O"
nie_ma "bez hooków: ścieżka od ~, bez katalogu domowego" "$H/.local/bin/modularos was changed" "$O"
nie_ma "bez hooków: bez „are gone”, gdy wszystko zostało" "are gone" "$O"
angielski "bez hooków, zmienione: po angielsku" "$O"
mkdir -p "$TMP/k5/home/cfg"; znakowane "$TMP/k5/home" "$TMP/k5/home/cfg"
printf '# older text\n' >> "$TMP/k5/home/.local/bin/modularos"
stan_linku "$TMP/k5/home" command "$TMP/k5/home/.local/bin/modularos" note "$TMP/k5/home/cfg/skills/modularos/SKILL.md"
printf 'My own line.\n' >> "$TMP/k5/home/cfg/skills/modularos/SKILL.md"
CLAUDE_CONFIG_DIR="$TMP/k5/home/cfg" przebieg k5 ok --bez-hookow --tak
H="$TMP/k5/home"; O="$TMP/k5/out.txt"
[ ! -e "$H/.local/bin/modularos" ] && ok_ "bez hooków, ze stanem: plik o sumie ze stanu zdjęty" || fail_ "bez hooków, ze stanem: plik o zgodnej sumie został"
[ -f "$H/cfg/skills/modularos/SKILL.md" ] && ok_ "bez hooków, ze stanem: notka o innej sumie zostaje" || fail_ "bez hooków, ze stanem: zmieniona notka usunięta"
ma "bez hooków, ze stanem: zdanie o notce" "~/cfg/skills/modularos/SKILL.md was changed by hand" "$O"
# `name: modularos` tylko w treści, nie w nagłówku: to nie nasza notka. Stan ma sumę tego pliku, więc o wyniku
# decyduje wyłącznie sprawdzenie nagłówka (bez niego plik zgodny z sumą zostałby usunięty).
mkdir -p "$TMP/k6/home/.claude/skills/modularos"
printf -- '---\nname: other\n---\n<!-- installed by modularOS Connect -->\nname: modularos\n' > "$TMP/k6/home/.claude/skills/modularos/SKILL.md"
stan_linku "$TMP/k6/home" note "$TMP/k6/home/.claude/skills/modularos/SKILL.md"
przebieg k6 ok --bez-hookow --tak
[ -f "$TMP/k6/home/.claude/skills/modularos/SKILL.md" ] && ok_ "bez hooków: name: modularos poza nagłówkiem nie wystarcza" || fail_ "bez hooków: notka z name: modularos w treści usunięta"
# Plik bez znacznika (cudzy) zostaje, a zdania „are gone” nie ma.
mkdir -p "$TMP/k2/home/.local/bin"; printf '#!/bin/sh\necho someone else\n' > "$TMP/k2/home/.local/bin/modularos"
przebieg k2 ok --bez-hookow --tak
[ -f "$TMP/k2/home/.local/bin/modularos" ] && ok_ "bez hooków: cudzy modularos zostaje" || fail_ "bez hooków: cudzy modularos usunięty"
nie_ma "bez hooków: bez „are gone”, gdy nic nie zdjęto" "are gone" "$TMP/k2/out.txt"
# Usługa nie zdjęła plików: ręczna wskazówka z prawdziwym katalogiem konfiguracji Claude.
mkdir -p "$TMP/k3/home"
CLAUDE_CONFIG_DIR="$TMP/k3/home/cfg" MO_LINK_TRYB=blad przebieg k3 ok --tak
ma "błąd usługi: ręczna wskazówka z katalogiem konfiguracji" "Delete them by hand: $TMP/k3/home/.local/bin/modularos $TMP/k3/home/cfg/skills/modularos" "$TMP/k3/out.txt"
nie_ma "błąd usługi: bez „are gone”" "are gone" "$TMP/k3/out.txt"
# Usługa zostawia plik zmieniony przez osobę (`warnings[]` z kodem `edited`): bez „are gone”, zdanie o zostawionym
# pliku ze ścieżką od ~ i „Delete it by hand…”; przy jednym zostawionym zdanie mówi, który plik zniknął.
mkdir -p "$TMP/k7/home"
MO_LINK_TRYB=jeden przebieg k7 ok --tak
O="$TMP/k7/out.txt"
nie_ma "usługa, jeden plik został: bez „are gone”" "are gone" "$O"
ma "usługa, jeden plik został: który został, od ~" "~/.claude/skills/modularos/SKILL.md was changed by hand after modularOS added it, so it stays. Delete it by hand if you do not need it." "$O"
ma "usługa, jeden plik został: który zniknął" "the modularos command is gone" "$O"
nie_ma "usługa, jeden plik został: notka nie „gone”" "the note for Claude is gone" "$O"
nie_ma "usługa, jeden plik został: bez katalogu domowego" "$TMP/k7/home/.claude" "$O"
angielski "usługa, jeden plik został: po angielsku" "$O"
mkdir -p "$TMP/k8/home"
MO_LINK_TRYB=oba przebieg k8 ok --tak
O="$TMP/k8/out.txt"
nie_ma "usługa, oba pliki zostały: bez „are gone”" "are gone" "$O"
nie_ma "usługa, oba pliki zostały: bez „is gone”" "is gone" "$O"
ma "usługa, oba pliki zostały: skrypt od ~" "~/.local/bin/modularos was changed by hand after modularOS added it, so it stays. Delete it by hand if you do not need it." "$O"
ma "usługa, oba pliki zostały: notka od ~" "~/.claude/skills/modularos/SKILL.md was changed by hand after modularOS added it, so it stays." "$O"

# 4. Lista tego, czego skrypt nie rusza: pęk kluczy, tailscale serve :8443 i :443, pary Multiplayera, z poleceniami.
O="$TMP/t1/out.txt"
ma "nie rusza: nagłówek listy" "Not touched by this script" "$O"
ma "nie rusza: pary na drugim Macu" "Every Mac you paired with still lists this one" "$O"
ma "nie rusza: serve :8443" "serve --https=8443 off" "$O"
ma "nie rusza: serve :443" "serve --https=443 off" "$O"
ma "nie rusza: najpierw serve status" "serve status" "$O"
ma "nie rusza: klucz Multiplayera" "security delete-generic-password -s com.receptionos.moduleone.multiplayer" "$O"
ma "nie rusza: dostęp z telefonu" "security delete-generic-password -s com.receptionos.moduleone.remote" "$O"
ma "nie rusza: klucze API" "security delete-generic-password -s com.receptionos.modularos.keys" "$O"
ma "nie rusza: sejf" "security delete-generic-password -s com.receptionos.moduleone.secrets" "$O"
ma "nie rusza: przełącznik raportów" "security delete-generic-password -s com.receptionos.moduleone.telemetry" "$O"
ma "nie rusza: tożsamość domyślna bez czytelnego podpisu" 'security delete-identity -c "modularOS Local Signing"' "$O"
O="$TMP/t3/out.txt"
ma "puste: lista też po zdjęciu bez hooków" "Not touched by this script" "$O"
O="$TMP/t2/out.txt"
nie_ma "odmowa: bez listy, aplikacja zostaje" "Not touched by this script" "$O"
# Prawdziwa nazwa tożsamości z podpisu aplikacji (atrapa codesign), odczytana przed przeniesieniem.
mkdir -p "$TMP/bin"; printf '#!/bin/bash\necho "Authority=Example Local Signing"\n' > "$TMP/bin/codesign"; chmod +x "$TMP/bin/codesign"
MO_CODESIGN="$TMP/bin/codesign" przebieg t5 ok --tak
O="$TMP/t5/out.txt"
angielski "podpis: wyjście po angielsku" "$O"
ma "podpis: nazwa tożsamości z aplikacji" 'security delete-identity -c "Example Local Signing"' "$O"
nie_ma "podpis: bez nazwy domyślnej" 'delete-identity -c "modularOS Local Signing"' "$O"

# 5. --help po angielsku.
/bin/bash "$ROOT/scripts/odinstaluj.sh" --help > "$TMP/pomoc.txt" 2>&1
angielski "--help po angielsku" "$TMP/pomoc.txt"
ma "--help: lista mówi o plikach raportów" "the report files in ~/.modular-context/telemetry/ are deleted" "$TMP/pomoc.txt"

# 6. Pliki raportów: usuwane zawsze (także bez --wszystko), skrypt o tym mówi; odmowa zostawia je razem z aplikacją.
O="$TMP/t1/out.txt"
if [ ! -e "$TMP/t1/home/.modular-context/telemetry" ]; then ok_ "raporty: katalog usunięty bez --wszystko"; else fail_ "raporty: katalog został"; fi
ma "raporty: zdanie o usunięciu" "report files deleted: ~/.modular-context/telemetry/" "$O"
if ls "$TMP/t1/home/kopie" | grep -q telemetry; then fail_ "raporty: kopia plików raportów w ~/modularOS-kopie"; else ok_ "raporty: bez kopii"; fi
if [ -e "$TMP/t2/home/.modular-context/telemetry/install-id" ]; then ok_ "raporty: odmowa demona zostawia pliki raportów"; else fail_ "raporty: odmowa demona usunęła pliki raportów"; fi
nie_ma "raporty: odmowa bez zdania o usunięciu" "report files deleted" "$TMP/t2/out.txt"
TEL_TRYB=dowiazanie przebieg t6 puste --tak
O="$TMP/t6/out.txt"
angielski "raporty, dowiązanie: wyjście po angielsku" "$O"
if [ ! -L "$TMP/t6/home/.modular-context/telemetry" ] && [ -f "$TMP/t6/cel-dowiazania/zostaje" ]; then ok_ "raporty: dowiązanie usunięte, cel nietknięty"; else fail_ "raporty: dowiązanie albo jego cel"; fi
ma "raporty, dowiązanie: zdanie" "the link was removed, not what it points to" "$O"
TEL_TRYB=brak przebieg t7 puste --tak
ma "raporty, brak katalogu: zdanie" "No report files in ~/.modular-context/telemetry/, nothing to delete." "$TMP/t7/out.txt"
[ "$(cat "$TMP/t7/kod")" = 0 ] && ok_ "raporty, brak katalogu: kod 0" || fail_ "raporty, brak katalogu: kod $(cat "$TMP/t7/kod")"

# 7. Gotowa aplikacja z obrazu .dmg (BUILDINFO.json z exportTree) obok instalacji ze źródeł.
DRZEWO=$(printf 'ab%.0s' {1..20})
gotowa() {  # $1 = nazwa; ustawia H, A (aplikacja), L (launcher), P (katalog przepięć)
  H="$TMP/$1/home"; A="$H/Applications/moduleONE.app"; L="$H/.modular-context/dock/dock-hook.sh"
  P="$H/Library/Application Support/moduleONE/source-switch"
  mkdir -p "$H/Applications" "$H/.claude" "$H/.modular-context/dock" "$TMP/$1"
  zrob_aplikacje "$H/Applications" ok
  printf '{\n  "moduleONECommit": "%s",\n  "exportTree": "%s",\n  "firstRunReady": true\n}\n' "${DRZEWO:0:12}" "$DRZEWO" > "$A/Contents/Resources/BUILDINFO.json"
  mkdir -p "$H/.modular-context/telemetry" "$H/Library/Caches/com.receptionos.moduleone/org.sparkle-project.Sparkle"
  printf '01234567-89ab-4cde-8f01-23456789abcd\n' > "$H/.modular-context/telemetry/install-id"
}
launcher_na() {  # $1 = katalog bundla → launcher jak z dockd hooks install
  printf '#!/bin/sh\n# moduleONE: launcher hooków tablicy. Zapisany przez `dockd hooks install` — nie edytuj.\nN=%s\nS=%s\n[ -x "$N" ] && [ -r "$S" ] || exit 0\n' \
    "$1/Contents/Helpers/node" "$1/Contents/Resources/daemon/dock-hook.cjs" > "$L"
}
uruchom() {  # $1 = nazwa; reszta = opcje
  local n=$1; shift
  HOME="$H" MO_CODESIGN=/usr/bin/false MO_KOPIE="$H/kopie" TMPDIR="$TMP/$n/" MO_APPS_DIRS="$H/Applications $H/Inne" \
    MO_LAUNCHCTL="$TMP/bin/launchctl" /bin/bash "$ROOT/scripts/odinstaluj.sh" --cel "$H/Applications" "$@" > "$TMP/$n/out.txt" 2>&1
  echo $? > "$TMP/$n/kod"
}
mkdir -p "$TMP/bin"; printf '#!/bin/bash\necho "$*" >> "%s/launchctl.log"\n' "$TMP" > "$TMP/bin/launchctl"; chmod +x "$TMP/bin/launchctl"

# 7a. sama gotowa aplikacja, hooki na nią: hooki zdejmuje demon, pliki raportów i pamięć Sparkle znikają
gotowa g1; launcher_na "$A"
PL="$H/Library/Preferences/com.receptionos.moduleone.plist"; mkdir -p "$H/Library/Preferences"
/usr/libexec/PlistBuddy -c "Add :readyApp.setupAccepted bool true" -c "Add :readyApp.sourceChoice string useThisApp" \
  -c "Add :agents.installedByGesture bool true" -c "Add :inny.klucz string zostaje" "$PL" >/dev/null
uruchom g1 --tak
O="$TMP/g1/out.txt"
P1=$(/usr/libexec/PlistBuddy -c Print "$PL" 2>/dev/null)
if ! grep -q 'readyApp\|installedByGesture' <<<"$P1" && grep -q 'inny.klucz = zostaje' <<<"$P1"; then ok_ "gotowa sama: zgoda, wybór i znacznik gestu usunięte z ustawień aplikacji, reszta zostaje"
else fail_ "gotowa sama: ustawienia aplikacji po odinstalowaniu: $P1"; fi
ma "gotowa sama: zdanie o zgodzie" "Set Up asks again" "$O"
[ "$(cat "$TMP/g1/kod")" = 0 ] && ok_ "gotowa sama: kod 0" || { fail_ "gotowa sama: kod $(cat "$TMP/g1/kod")"; sed 's/^/      | /' "$O"; }
angielski "gotowa sama: po angielsku" "$O"
ma "gotowa sama: hooki zdjęte przez demona" "hooks removed" "$O"
[ ! -e "$H/.modular-context/telemetry" ] && ok_ "gotowa sama: pliki raportów usunięte" || fail_ "gotowa sama: pliki raportów zostały"
[ ! -e "$H/Library/Caches/com.receptionos.moduleone/org.sparkle-project.Sparkle" ] && ok_ "gotowa sama: pamięć Sparkle usunięta" || fail_ "gotowa sama: pamięć Sparkle została"

# 7b. gotowa aplikacja obok instalacji ze źródeł, hooki na bundel ze źródeł: hooki, raporty i stan demona zostają
gotowa g2; mkdir -p "$H/modularos/.git"; ZR="$H/modularos/apps/macos/build/moduleONE.app"; launcher_na "$ZR"
printf '{"hooks":{"Stop":[]}}\n' > "$H/.claude/settings.json"; : > "$H/.modular-context/dock/state.json"
PRZED=$(shasum "$L" "$H/.claude/settings.json")
uruchom g2 --tak --wszystko
O="$TMP/g2/out.txt"
[ "$(cat "$TMP/g2/kod")" = 0 ] && ok_ "obok źródeł: kod 0" || { fail_ "obok źródeł: kod $(cat "$TMP/g2/kod")"; sed 's/^/      | /' "$O"; }
angielski "obok źródeł: po angielsku" "$O"
ma "obok źródeł: hooki innej kopii zostają" "the hooks point to another copy of modularOS" "$O"
[ "$(shasum "$L" "$H/.claude/settings.json")" = "$PRZED" ] && ok_ "obok źródeł: launcher i ustawienia bajt w bajt" || fail_ "obok źródeł: hooki zmienione"
WY=$(cat "$H"/kopie/moduleONE-uninstalled-*.app/Contents/Resources/daemon/wywolania 2>/dev/null)
[ -z "$WY" ] && ok_ "obok źródeł: demon nie wołany" || fail_ "obok źródeł: wywołania demona: $WY"
[ -f "$H/.modular-context/telemetry/install-id" ] && ok_ "obok źródeł: pliki raportów zostają" || fail_ "obok źródeł: pliki raportów usunięte"
[ -f "$H/.modular-context/dock/state.json" ] && ok_ "obok źródeł: --wszystko nie rusza stanu demona" || fail_ "obok źródeł: stan demona przeniesiony"
[ -d "$H/Library/Caches/com.receptionos.moduleone/org.sparkle-project.Sparkle" ] && ok_ "obok źródeł: pamięć Sparkle zostaje" || fail_ "obok źródeł: pamięć Sparkle usunięta"
[ -d "$H/modularos/.git" ] && ok_ "obok źródeł: klon nietknięty" || fail_ "obok źródeł: klon zniknął"

# 7c. po „Use this app”: hooki wracają do instalacji ze źródeł bajt w bajt z kopii przepięcia
przepiecie() {  # kopia stanu źródeł (launcher, ustawienia, wpis launchd), potem stan „po” na tę aplikację
  local K="$P/20261122-120000"; mkdir -p "$K" "$H/Library/LaunchAgents"
  launcher_na "$ZR"; printf '{"hooks":{"Stop":["zrodla"]}}\n' > "$H/.claude/settings.json"; chmod 640 "$H/.claude/settings.json"
  printf '<plist>dawny</plist>\n' > "$K/02-com.modular-context.dock.plist"
  cp "$L" "$K/00-dock-hook.sh"; cp "$H/.claude/settings.json" "$K/01-settings.json"
  ZRODLA_SUMY=$(shasum "$L" "$H/.claude/settings.json")
  launcher_na "$A"; printf '{"hooks":{"Stop":["ta-aplikacja"]}}\n' > "$H/.claude/settings.json"
  { echo "# modularOS"
    printf 'file\t%s\t1\t600\t-\t%s\t00-dock-hook.sh\n' "$L" "$(shasum -a 256 "$L" | awk '{print $1}')"
    printf 'file\t%s\t1\t640\t-\t%s\t01-settings.json\n' "$H/.claude/settings.json" "$(shasum -a 256 "$H/.claude/settings.json" | awk '{print $1}')"
    printf 'file\t%s\t0\t600\t-\t-\t-\n' "$H/.codex/hooks.json"
    printf 'agent\t%s\t1\t644\t-\t-\t02-com.modular-context.dock.plist\n' "$H/Library/LaunchAgents/com.modular-context.dock.plist"
  } > "$K/manifest.tsv"
}
gotowa g3; mkdir -p "$H/modularos/.git"; ZR="$H/modularos/apps/macos/build/moduleONE.app"; przepiecie
: > "$TMP/launchctl.log"
uruchom g3 --tak
O="$TMP/g3/out.txt"
[ "$(cat "$TMP/g3/kod")" = 0 ] && ok_ "oddanie: kod 0" || { fail_ "oddanie: kod $(cat "$TMP/g3/kod")"; sed 's/^/      | /' "$O"; }
angielski "oddanie: po angielsku" "$O"
ma "oddanie: zdanie" "hooks given back to the source build" "$O"
[ "$(shasum "$L" "$H/.claude/settings.json")" = "$ZRODLA_SUMY" ] && ok_ "oddanie: launcher i ustawienia źródeł bajt w bajt" || fail_ "oddanie: pliki nie wróciły"
[ "$(stat -f %Lp "$H/.claude/settings.json")" = 640 ] && ok_ "oddanie: tryb pliku wrócił" || fail_ "oddanie: tryb $(stat -f %Lp "$H/.claude/settings.json")"
[ -f "$H/Library/LaunchAgents/com.modular-context.dock.plist" ] && ok_ "oddanie: wpis launchd wrócił" || fail_ "oddanie: brak wpisu launchd"
grep -q "bootstrap gui/" "$TMP/launchctl.log" && ok_ "oddanie: launchctl bootstrap (atrapa)" || fail_ "oddanie: bez launchctl bootstrap"
[ -d "$P/20261122-120000.reverted" ] && ok_ "oddanie: kopia oznaczona .reverted" || fail_ "oddanie: kopia bez .reverted"
WY=$(cat "$H"/kopie/moduleONE-uninstalled-*.app/Contents/Resources/daemon/wywolania 2>/dev/null)
[ -z "$WY" ] && ok_ "oddanie: bez dockd hooks uninstall" || fail_ "oddanie: wywołania demona: $WY"
[ -f "$H/.modular-context/telemetry/install-id" ] && ok_ "oddanie: pliki raportów zostają" || fail_ "oddanie: pliki raportów usunięte"

# 7d. po „Use this app”, ale ustawienia zmienione od tego czasu: odmowa, nic nie wraca, aplikacja zostaje
gotowa g4; mkdir -p "$H/modularos/.git"; ZR="$H/modularos/apps/macos/build/moduleONE.app"; przepiecie
printf '{"hooks":{"Stop":["recznie"]}}\n' > "$H/.claude/settings.json"
TERAZ=$(shasum "$L" "$H/.claude/settings.json")
uruchom g4 --tak
O="$TMP/g4/out.txt"
[ "$(cat "$TMP/g4/kod")" = 1 ] && ok_ "zmienione: kod 1" || fail_ "zmienione: kod $(cat "$TMP/g4/kod")"
angielski "zmienione: po angielsku" "$O"
ma "zmienione: lista zmienionych" "Changed since this app took over" "$O"
[ "$(shasum "$L" "$H/.claude/settings.json")" = "$TERAZ" ] && ok_ "zmienione: pliki nietknięte" || fail_ "zmienione: pliki zmienione"
[ -d "$A" ] && ok_ "zmienione: aplikacja na miejscu" || fail_ "zmienione: aplikacja przeniesiona"
# 7e. po „Use this app”, bez --tak i ze stdin spoza terminala: odmowa przed oddaniem, pliki bajt w bajt bez zmian
gotowa g6; mkdir -p "$H/modularos/.git"; ZR="$H/modularos/apps/macos/build/moduleONE.app"; przepiecie
TERAZ=$(shasum "$L" "$H/.claude/settings.json"); : > "$TMP/launchctl.log"
uruchom g6 < /dev/null
O="$TMP/g6/out.txt"
[ "$(cat "$TMP/g6/kod")" = 1 ] && ok_ "bez potwierdzenia: kod 1" || fail_ "bez potwierdzenia: kod $(cat "$TMP/g6/kod")"
ma "bez potwierdzenia: odmowa" "confirmation needed" "$O"
[ "$(shasum "$L" "$H/.claude/settings.json")" = "$TERAZ" ] && ok_ "bez potwierdzenia: pliki z manifestu bajt w bajt" || fail_ "bez potwierdzenia: pliki zmienione"
[ ! -e "$H/Library/LaunchAgents/com.modular-context.dock.plist" ] && [ ! -s "$TMP/launchctl.log" ] && ok_ "bez potwierdzenia: wpis launchd nie wrócił" || fail_ "bez potwierdzenia: wpis launchd albo launchctl"
[ -d "$P/20261122-120000" ] && [ ! -e "$P/20261122-120000.reverted" ] && ok_ "bez potwierdzenia: kopia bez .reverted" || fail_ "bez potwierdzenia: kopia oznaczona"
[ -d "$A" ] && ok_ "bez potwierdzenia: aplikacja na miejscu" || fail_ "bez potwierdzenia: aplikacja przeniesiona"
# 7f. budowa ze źródeł (bez exportTree), launcher z node spoza bundla: jak przed gotową aplikacją, hooki zdejmuje demon
gotowa g7; rm -f "$A/Contents/Resources/BUILDINFO.json"
printf '#!/bin/sh\n# moduleONE: launcher\nN=/opt/homebrew/bin/node\nS=/opt/x/dock-hook.cjs\n' > "$L"
uruchom g7 --tak
O="$TMP/g7/out.txt"
ma "źródła, node spoza bundla: hooki zdjęte przez demona" "hooks removed" "$O"
nie_ma "źródła, node spoza bundla: bez „inna kopia”" "the hooks point to another copy" "$O"
# manifest jako dowiązanie: nie jest kopią przepięcia (hooki na tę aplikację → zwykłe zdjęcie przez demona)
gotowa g5; launcher_na "$A"; mkdir -p "$P/20261122-120000"; ln -s /etc/hosts "$P/20261122-120000/manifest.tsv"
uruchom g5 --tak
ma "manifest jako dowiązanie: zwykłe zdjęcie hooków" "hooks removed" "$TMP/g5/out.txt"

# 8. Prawdziwy demon (bundel dockd z core, jak w aplikacji) w HOME testu, port testowy: nasze wpisy w
#    ~/.claude/settings.json i w settings.local.json, a ~/.codex/hooks.json z naszymi wpisami jest dowiązaniem.
#    Hooki z settings.json schodzą, oba pozostałe pliki są na ekranie ze ścieżką, nic nie blokuje całości.
if [ -d "$ROOT/core/node_modules/esbuild" ]; then
  # Krótka ścieżka: gniazdo demona w HOME testu mieści się w limicie sun_path macOS (103 B).
  RD=$(mktemp -d /private/tmp/mo-odi.XXXXXX); trap 'rm -rf "$TMP" "$RD"' EXIT
  if (cd "$ROOT/core/packages/daemon" && perl -e 'alarm 120; exec @ARGV' -- "$NODE_SYS" --input-type=module -e '
        const { build } = await import("esbuild"); const { writeFileSync } = await import("node:fs");
        const { DOCKD_BUILD, shimText } = await import(process.cwd() + "/esbuild.config.mjs");
        await build({ ...DOCKD_BUILD, outfile: process.argv[1] + "/dockd.cjs", logLevel: "error" });
        writeFileSync(process.argv[1] + "/dock-hook.cjs", await shimText());' "$RD") >/dev/null 2>&1; then
    H="$RD/home"; mkdir -p "$H/Applications" "$H/.claude" "$H/.codex"
    zrob_aplikacje "$H/Applications" ok
    A="$H/Applications/moduleONE.app"; cp "$RD/dockd.cjs" "$A/Contents/Resources/daemon/dockd.cjs"
    RDENV=(HOME="$H" CLAUDE_CONFIG_DIR="$H/.claude" MC_DOCK_DIR="$H/.modular-context/dock" MC_DOCK_PORT=47899 MC_DOCK_LANG=pl)
    rdockd() { env "${RDENV[@]}" "$NODE_SYS" "$RD/dockd.cjs" hooks "$@" --node "$NODE_SYS" >> "$RD/przygotowanie.log" 2>&1; }
    rdockd install --json --codex
    env "${RDENV[@]}" "$NODE_SYS" "$RD/dockd.cjs" agent-link install --json --app "$A" >> "$RD/przygotowanie.log" 2>&1
    cp "$H/.claude/settings.json" "$H/.claude/settings.local.json"   # ten sam zestaw także w pliku lokalnym (ręczne przeniesienie)
    mv "$H/.codex/hooks.json" "$RD/dotfiles-codex.json"; ln -s "$RD/dotfiles-codex.json" "$H/.codex/hooks.json"
    grep -q dock-hook "$H/.claude/settings.json" && grep -q dock-hook "$H/.claude/settings.local.json" && grep -q dock-hook "$RD/dotfiles-codex.json" \
      && ok_ "prawdziwy demon: wpisy w trzech plikach przed odinstalowaniem" || { fail_ "prawdziwy demon: przygotowanie wpisów"; sed "s/^/      | /" "$RD/przygotowanie.log" | head -20; }
    env "${RDENV[@]}" MO_CODESIGN=/usr/bin/false MO_KOPIE="$H/kopie" TMPDIR="$RD/" /bin/bash "$ROOT/scripts/odinstaluj.sh" \
      --cel "$H/Applications" --tak > "$RD/out.txt" 2>&1; KODR=$?
    O="$RD/out.txt"
    [ $KODR = 0 ] && ok_ "prawdziwy demon: kod 0" || { fail_ "prawdziwy demon: kod $KODR"; sed 's/^/      | /' "$O" "$RD"/modularos-odinstaluj.*/*.err; }
    angielski "prawdziwy demon: po angielsku (także przy MC_DOCK_LANG=pl u człowieka)" "$O"
    nie_ma "prawdziwy demon: bez odmowy z powodu dowiązania Codexa" "the daemon refused" "$O"
    ma "prawdziwy demon: inny plik Claude ze ścieżką" "$H/.claude/settings.local.json: modularOS hook entries stay there" "$O"
    ma "prawdziwy demon: Codex pominięty ze ścieżką" "$H/.codex/hooks.json: skipped" "$O"
    ma "prawdziwy demon: lista na końcu" "Not fully uninstalled" "$O"
    grep -q dock-hook "$H/.claude/settings.json" 2>/dev/null && fail_ "prawdziwy demon: hooki Claude zostały" || ok_ "prawdziwy demon: hooki Claude zdjęte"
    grep -q dock-hook "$RD/dotfiles-codex.json" && [ -L "$H/.codex/hooks.json" ] && ok_ "prawdziwy demon: plik Codexa i dowiązanie nietknięte" || fail_ "prawdziwy demon: plik Codexa zmieniony"
    [ ! -d "$A" ] && ok_ "prawdziwy demon: aplikacja w kopii (--tak)" || fail_ "prawdziwy demon: aplikacja została"
    [ ! -e "$H/.local/bin/modularos" ] && [ ! -e "$H/.claude/skills/modularos" ] && ok_ "prawdziwy demon: polecenie i notka zdjęte" \
      || fail_ "prawdziwy demon: polecenie albo notka zostały"
    ma "prawdziwy demon: zdanie o poleceniu" "the modularos command and the note for Claude are gone" "$O"
    # --bez-hookow po prawdziwym `agent-link install`: plik bez zmian znika (po sumie ze stanu albo po szablonie bez
    # stanu), plik zmieniony przez osobę zostaje. Bez stanu = stan usługi w innym katalogu niż ~/.modular-context/dock.
    # Zwykła droga (z usługą) po prawdziwym `agent-link install` bez stanu, notka zmieniona przez osobę: skrypt znika,
    # notka zostaje, zdanie mówi, która.
    H3="$RD/h-usluga"; mkdir -p "$H3/Applications" "$H3/.claude"
    zrob_aplikacje "$H3/Applications" ok; A3="$H3/Applications/moduleONE.app"; cp "$RD/dockd.cjs" "$A3/Contents/Resources/daemon/dockd.cjs"
    env HOME="$H3" CLAUDE_CONFIG_DIR="$H3/.claude" MC_DOCK_DIR="$H3/inny-dock" "$NODE_SYS" "$RD/dockd.cjs" agent-link install --json --app "$A3" >> "$RD/przygotowanie.log" 2>&1
    printf 'My own line.\n' >> "$H3/.claude/skills/modularos/SKILL.md"
    env HOME="$H3" CLAUDE_CONFIG_DIR="$H3/.claude" MC_DOCK_DIR="$H3/.modular-context/dock" MC_DOCK_PORT=47899 MO_CODESIGN=/usr/bin/false MO_KOPIE="$H3/kopie" TMPDIR="$RD/" \
      /bin/bash "$ROOT/scripts/odinstaluj.sh" --cel "$H3/Applications" --tak > "$RD/out-usluga.txt" 2>&1
    O="$RD/out-usluga.txt"
    [ ! -e "$H3/.local/bin/modularos" ] && [ -f "$H3/.claude/skills/modularos/SKILL.md" ] && ok_ "prawdziwy demon, z usługą, bez stanu: skrypt zniknął, zmieniona notka została" \
      || { fail_ "prawdziwy demon, z usługą, bez stanu: pliki po odinstalowaniu"; sed 's/^/      | /' "$O"; }
    nie_ma "prawdziwy demon, z usługą, zmieniona notka: bez „are gone”" "are gone" "$O"
    ma "prawdziwy demon, z usługą, zmieniona notka: zdanie od ~" "~/.claude/skills/modularos/SKILL.md was changed by hand after modularOS added it, so it stays. Delete it by hand if you do not need it." "$O"
    ma "prawdziwy demon, z usługą, zmieniona notka: skrypt zniknął" "the modularos command is gone" "$O"
    for wariant in stan-notka bez-stanu bez-stanu-skrypt; do
      H2="$RD/h-$wariant"; mkdir -p "$H2/Applications" "$H2/.claude"
      zrob_aplikacje "$H2/Applications" ok; A2="$H2/Applications/moduleONE.app"
      DOCK2="$H2/.modular-context/dock"; [ "$wariant" = stan-notka ] || DOCK2="$H2/inny-dock"
      env HOME="$H2" CLAUDE_CONFIG_DIR="$H2/.claude" MC_DOCK_DIR="$DOCK2" "$NODE_SYS" "$RD/dockd.cjs" agent-link install --json --app "$A2" >> "$RD/przygotowanie.log" 2>&1
      case "$wariant" in
        stan-notka) printf 'My own line.\n' >> "$H2/.claude/skills/modularos/SKILL.md" ;;
        bez-stanu-skrypt) printf '# my own line\n' >> "$H2/.local/bin/modularos" ;;
      esac
      env HOME="$H2" CLAUDE_CONFIG_DIR="$H2/.claude" MO_CODESIGN=/usr/bin/false MO_KOPIE="$H2/kopie" TMPDIR="$RD/" \
        /bin/bash "$ROOT/scripts/odinstaluj.sh" --cel "$H2/Applications" --bez-hookow --tak > "$RD/out-$wariant.txt" 2>&1
      SK=zniknal; [ -e "$H2/.local/bin/modularos" ] && SK=zostal
      NT=zniknela; [ -e "$H2/.claude/skills/modularos/SKILL.md" ] && NT=zostala
      case "$wariant" in
        stan-notka) OCZ="zniknal zostala" ;;
        bez-stanu) OCZ="zniknal zniknela" ;;
        bez-stanu-skrypt) OCZ="zostal zniknela" ;;
      esac
      [ "$SK $NT" = "$OCZ" ] && ok_ "prawdziwy demon, --bez-hookow ($wariant): skrypt $SK, notka $NT" \
        || { fail_ "prawdziwy demon, --bez-hookow ($wariant): skrypt $SK, notka $NT (oczekiwane: $OCZ)"; sed 's/^/      | /' "$RD/out-$wariant.txt"; }
    done
  else
    fail_ "prawdziwy demon: bundel dockd się nie zbudował"
  fi
else
  echo "info  prawdziwy demon: pominięte (brak core/node_modules; najpierw cd core && npm ci)"
fi

echo "test-odinstaluj: $N sprawdzeń, $BLEDY błędów"
[ "$BLEDY" = 0 ]
