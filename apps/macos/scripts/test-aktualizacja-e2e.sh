#!/bin/bash
# Próba CAŁEJ aktualizacji jednym przyciskiem bez ruszania Maca. Wszystko w
# /private/tmp/mo-akt-e2e: lokalne „origin” (HEAD tego repo + jeden commit nad nim jako main), atrapa Aplikacji
# (MO_UPDATE_APPS_DIR), katalog stanu, kopie i log. Aplikacja testowa = bundel z uprzężą (testdata/aktualizacja-e2e,
# PRAWDZIWY GitUpdater ze wszystkimi źródłami celu), skryptem update/aktualizuj.sh i BUILDINFO z HEAD, podpisany tą
# samą lokalną tożsamością co zainstalowana aplikacja; uruchamiana przez `env -i … PATH=/usr/bin:/bin:/usr/sbin:/sbin
# open` (jak przy zwykłym starcie). Budowa nowej wersji jest PRAWDZIWA (scripts/zbuduj.sh w klonie aktualizatora, kilka minut,
# pierwsza ~10). Atrapy tylko dla: open nowej wersji (zapis zamiast startu), osascript, pgrep (prawdziwy + znacznik).
# /Applications, ~/Library/Application Support/modularOS, port 47823 i działająca aplikacja właściciela — nietknięte.
#
# Przypadki: 1) brak startu — katalog logów tylko do odczytu → okno błędu ze zdaniem; 2) proces aktualizatora ginie
# bez wyniku (budowa zabija grupę procesów) → okno „stopped unexpectedly (exit code 137)” z logiem; 3) pełna aktualizacja: potwierdzenie
# z tytułami → postęp od razu → budowa → @@ zamknij → podmiana → 4) po restarcie „Updated to …”; nowa aplikacja ma
# CFBundleVersion X.Y.Z.<rrrrMMddHHmm>.
# Użycie: scripts/test-aktualizacja-e2e.sh [--tozsamosc "<nazwa>"] [--bez-budowy]   (kod 0 = zielono)
set -uo pipefail
source "$(dirname "$0")/wspolne.sh"
ID="Ekranik Local Signing"; BEZ_BUDOWY=0
while [ $# -gt 0 ]; do
  case "$1" in --tozsamosc) ID=$2; shift ;; --bez-budowy) BEZ_BUDOWY=1 ;; *) koniec "nieznana opcja $1" ;; esac; shift
done
REPO=$(cd "$EKRANIK_ROOT/../.." && pwd)
SB=/private/tmp/mo-akt-e2e
HARN="$EKRANIK_ROOT/scripts/testdata/aktualizacja-e2e/main.swift"
BLEDY=0
zle() { BLEDY=$((BLEDY + 1)); echo "  FAIL $1"; }
dobrze() { echo "  ok   $1"; }

odcisk() {
  for f in /Applications/moduleONE.app/Contents/MacOS/moduleONE /Applications/moduleONE.app/Contents/Resources/BUILDINFO.json; do
    [ -f "$f" ] && shasum -a 256 < "$f" | cut -c1-16 || echo "brak $f"
  done
  ls -la "$HOME/Library/Application Support/modularOS/update" 2>/dev/null | awk 'NR > 1 { print $1, $6, $7, $8, $9 }'
  pgrep -f /Applications/moduleONE.app/Contents/MacOS/moduleONE || echo "nie działa"
}
PRZED=$(odcisk)

rm -rf "$SB"; mkdir -p "$SB/home" "$SB/apps" "$SB/apps2" "$SB/stan" "$SB/kopie" "$SB/setup" "$SB/bin" "$SB/out" "$SB/mc"
# Pęk kluczy logowania widoczny z domu piaskownicy (codesign tożsamością lokalną szuka go przez $HOME); tylko odczyt.
mkdir -p "$SB/home/Library/Preferences"
ln -s "$HOME/Library/Keychains" "$SB/home/Library/Keychains"
[ -f "$HOME/Library/Preferences/com.apple.security.plist" ] && ln -s "$HOME/Library/Preferences/com.apple.security.plist" "$SB/home/Library/Preferences/"

krok "1. Uprząż (prawdziwe źródła celu moduleONE + main.swift uprzęży)"
( cd "$EKRANIK_ROOT" && swift build --manifest-cache none --target MOCore >/dev/null ) || koniec "swift build MOCore"
SRC=(); while IFS= read -r f; do SRC+=("$f"); done < <(cd "$EKRANIK_ROOT" && find Sources/moduleONE -name '*.swift' ! -path 'Sources/moduleONE/main.swift' | sort)
( cd "$EKRANIK_ROOT" && xcrun --sdk macosx swiftc -swift-version 5 -Onone -module-name AktE2E -module-cache-path "$SB/mc" \
    -I .build/debug/Modules "$HARN" "${SRC[@]}" .build/debug/MOCore.build/*.o -o "$SB/uprzaz" 2>&1 | grep -E "error" ) && koniec "kompilacja uprzęży"
[ -x "$SB/uprzaz" ] || koniec "brak binarki uprzęży"
ok "uprząż skompilowana"

HEAD_SHA=$(git -C "$REPO" rev-parse HEAD)
[ -z "$(git -C "$REPO" status --porcelain --untracked-files=no)" ] || uwaga "drzewo ma niescommitowane zmiany — budowa z origin weźmie tylko commity"

bundel() {  # <katalog Aplikacji> — atrapa zainstalowanej aplikacji z uprzężą
  local a="$1/moduleONE.app"
  mkdir -p "$a/Contents/MacOS" "$a/Contents/Resources/update"
  cp "$SB/uprzaz" "$a/Contents/MacOS/moduleONE"
  cp "$REPO/scripts/aktualizuj.sh" "$a/Contents/Resources/update/aktualizuj.sh"
  printf '{"moduleONECommit":"%s"}\n' "${HEAD_SHA:0:12}" > "$a/Contents/Resources/BUILDINFO.json"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string com.receptionos.moduleone.proba-aktualizacji" \
    -c "Add :CFBundleExecutable string moduleONE" -c "Add :CFBundleName string moduleONE" -c "Add :LSUIElement bool true" \
    -c "Add :CFBundleShortVersionString string 1.0.0-beta.1" -c "Add :CFBundleVersion string 1.0.0.1" \
    -c "Add :CFBundlePackageType string APPL" "$a/Contents/Info.plist" >/dev/null
  codesign --force --sign "$ID" "$a" >/dev/null 2>&1 || koniec "codesign tożsamością „${ID}” (pęk kluczy)"
}
bundel "$SB/apps"; bundel "$SB/apps2"
ok "atrapa Aplikacji: $SB/apps/moduleONE.app (commit ${HEAD_SHA:0:12}, podpis „${ID}”)"

krok "2. Origin: HEAD + jeden commit (main)"
git clone -q --bare "$REPO" "$SB/origin.git" || koniec "clone --bare"
git -C "$SB/origin.git" update-ref refs/heads/main "$HEAD_SHA"
git clone -q "$SB/origin.git" "$SB/praca" && (
  cd "$SB/praca" && git checkout -q main && echo "- próba e2e $(date -u +%FT%TZ)" >> INSTALL.md \
  && git -c user.name=proba -c user.email=proba@invalid commit -qam "Update: próba e2e aktualizacji (commit nad HEAD)" \
  && git push -q origin main ) || koniec "commit próbny"
NOWY=$(git -C "$SB/origin.git" rev-parse main)
ok "main = ${NOWY:0:12} (nad ${HEAD_SHA:0:12})"

cat > "$SB/bin/open" <<A
#!/bin/bash
echo "\$@" >> "$SB/open.log"; touch "$SB/uruchomiona"
A
cat > "$SB/bin/pgrep" <<A
#!/bin/bash
[ -f "$SB/uruchomiona" ] && exit 0
exec /usr/bin/pgrep "\$@"
A
printf '#!/bin/bash\necho "$@" >> "%s/osascript.log"\n' "$SB" > "$SB/bin/osascript"
chmod +x "$SB/bin/"*

uruchom() {  # <tryb> <katalog Aplikacji> [dodatkowe zmienne...] — env -i + open -W, jak zwykły start
  local tryb=$1 apps=$2; shift 2
  local -a e=(--env "HOME=$SB/home" --env "MO_E2E_OUT=$SB/out" --env MO_UPDATE_SANDBOX_ONLY=1
              --env "MO_UPDATE_HOME=$SB/stan" --env "MO_UPDATE_APPS_DIR=$apps" --env "MO_KOPIE=$SB/kopie"
              --env "MO_UPDATE_REMOTE=file://$SB/origin.git" --env "MO_UPDATE_OPEN=$SB/bin/open"
              --env "MO_UPDATE_OSASCRIPT=$SB/bin/osascript" --env "MO_UPDATE_PGREP=$SB/bin/pgrep"
              --env "MO_SETUP_HOME=$SB/setup" --env MO_UPDATE_WAIT_QUIT=60 --env MO_UPDATE_WAIT_LAUNCH=5)
  [ $BEZ_BUDOWY = 1 ] && [[ "$*" != *MO_UPDATE_BUILD=* ]] && e+=(--env "MO_UPDATE_BUILD=$SB/bin/zbuduj")
  local v; for v in "$@"; do e+=(--env "$v"); done
  : > "$SB/out/$tryb.txt"
  env -i HOME="$SB/home" USER="$USER" LOGNAME="$USER" TMPDIR="${TMPDIR:-/tmp/}" LANG=en_US.UTF-8 \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/open -n -W "${e[@]}" --stdout "$SB/out/$tryb.txt" --stderr "$SB/out/$tryb.err" \
    "$apps/moduleONE.app" --args "$tryb"
  sed 's/^/      | /' "$SB/out/$tryb.txt"
}
if [ $BEZ_BUDOWY = 1 ]; then  # szybka wersja: atrapa budowy (składa aplikację z commitem i podpisem)
  cat > "$SB/bin/zbuduj" <<A
#!/bin/bash
a="apps/macos/dist/moduleONE/\$(cat apps/macos/VERSION)-\$(cat apps/macos/BUILDNUMBER)/moduleONE.app"
rm -rf "\$a"; mkdir -p "\$(dirname "\$a")"; cp -R "$SB/apps2/moduleONE.app" "\$a"
printf '{"moduleONECommit":"%s"}\n' "\$(git rev-parse --short=12 HEAD)" > "\$a/Contents/Resources/BUILDINFO.json"
codesign --force --sign "\$2" "\$a"
A
  chmod +x "$SB/bin/zbuduj"
fi

krok "3. Błąd przygotowania (katalog logów tylko do odczytu) → okno błędu"
L="$SB/home/Library/Logs/modular-context"; mkdir -p "$L"; chmod 555 "$L"
uruchom blad "$SB/apps"
chmod 755 "$L"
grep -q "błąd: przygotowanie · modularOS couldn't prepare" "$SB/out/blad.txt" \
  && dobrze "przygotowanie nieudane → ekran błędu ze zdaniem (nie cisza)" || zle "błąd przygotowania"
grep -q "FAIL ekran błędu bez istniejącego logu" "$SB/out/blad.txt" && dobrze "  (log nie powstał — katalog zamknięty, zgodnie z próbą)"

krok "4. Proces aktualizatora ginie bez wyniku → okno „stopped unexpectedly”"
rm -rf "$SB/stan"; mkdir -p "$SB/stan"
printf '#!/bin/bash\necho "atrapa: zabijam grupę procesów aktualizatora"\nkill -9 -- -$(ps -o pgid= $$ | tr -d " ")\n' > "$SB/bin/zabij"
chmod +x "$SB/bin/zabij"
uruchom blad "$SB/apps" "MO_UPDATE_BUILD=$SB/bin/zabij"
grep -q "e2e\[blad\] OK" "$SB/out/blad.txt" && grep -q "kod-137 · The updater stopped unexpectedly (exit code 137)" "$SB/out/blad.txt" \
  && dobrze "proces zginął → ekran błędu z kodem wyjścia i logiem" || zle "cichy koniec procesu"

krok "5. Pełna aktualizacja: klik → budowa → zamknięcie → podmiana"
rm -rf "$SB/stan"; mkdir -p "$SB/stan"
uruchom klik "$SB/apps"
grep -q "postępu od razu" "$SB/out/klik.txt" && dobrze "po kliknięciu okno postępu od razu" || zle "okno postępu"
grep -q "tytuły: [0-9a-f]* Update: próba e2e" "$SB/out/klik.txt" && dobrze "potwierdzenie z tytułem commita" || zle "tytuły commitów"
grep -q "zamknięcie na prośbę aktualizatora" "$SB/out/klik.txt" && dobrze "aplikacja zamknięta na @@ zamknij" || zle "zamknięcie"
grep -q "FAIL" "$SB/out/klik.txt" && zle "uprząż zgłosiła FAIL"
for i in $(seq 1 120); do [ -f "$SB/stan/ostatnia.json" ] && [ ! -d "$SB/stan/blokada" ] && break; sleep 1; done
ST=$(plutil -extract status raw -o - "$SB/stan/ostatnia.json" 2>/dev/null)
LOGP=$(plutil -extract log raw -o - "$SB/stan/ostatnia.json" 2>/dev/null)
[ "$ST" = ok ] && dobrze "ostatnia.json: ok → $(plutil -extract to raw -o - "$SB/stan/ostatnia.json")" || { zle "ostatnia.json: ${ST:-brak}"; [ -f "$LOGP" ] && tail -25 "$LOGP" | sed 's/^/      log| /'; }
case "$LOGP" in "$SB/home/Library/Logs/modular-context/aktualizacja-"*.log) dobrze "log przebiegu: ${LOGP#$SB/}" ;; *) zle "log w złym miejscu: $LOGP" ;; esac
grep -q "updater PATH: .*/opt/homebrew/bin" "$LOGP" 2>/dev/null && dobrze "skrypt dostał pełny PATH (Homebrew)" || zle "PATH skryptu"
grep -qE "^  (CLAUDECODE|CLAUDE_|CODEX_)" "$LOGP" 2>/dev/null && zle "zmienne agenta w logu"
N="$SB/apps/moduleONE.app"
if [ $BEZ_BUDOWY = 0 ]; then
  [ "$(plutil -extract moduleONECommit raw -o - "$N/Contents/Resources/BUILDINFO.json")" = "${NOWY:0:12}" ] \
    && dobrze "nowa aplikacja z BUILDINFO ${NOWY:0:12}" || zle "BUILDINFO nowej"
  CFV=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$N/Contents/Info.plist" 2>/dev/null)
  [[ $CFV =~ ^[0-9]+\.[0-9]+\.[0-9]+\.20[0-9]{10}$ ]] && dobrze "wersja nowej: CFBundleVersion ${CFV} (data budowy)" || zle "wersja nowej: ${CFV:-?}"
  codesign --verify --strict "$N" 2>/dev/null && dobrze "nowa aplikacja: codesign --verify --strict" || zle "podpis nowej"
fi
ls "$SB/kopie"/moduleONE-*.app >/dev/null 2>&1 && dobrze "stara w kopiach" || zle "brak kopii starej"
grep -q "moduleONE.app" "$SB/open.log" 2>/dev/null && dobrze "start nowej wersji zlecony (atrapa open)" || zle "open nowej"

krok "6. Po restarcie: „Updated to …”"
uruchom po-restarcie "$SB/apps2"
grep -q "po restarcie: Updated to ${NOWY:0:7}" "$SB/out/po-restarcie.txt" && dobrze "ekran gotowe po restarcie" || zle "ekran po restarcie"

krok "7. Prawdziwy Mac bez zmian"
PO=$(odcisk)
[ "$PRZED" = "$PO" ] && dobrze "/Applications/moduleONE.app i katalog stanu aktualizatora bez zmian, aplikacja działa dalej" \
  || { zle "odcisk przed ≠ po"; diff <(echo "$PRZED") <(echo "$PO"); }
echo "  zrzuty: $SB/out/*.png"
echo
[ $BLEDY = 0 ] && ok "test-aktualizacja-e2e: zielono" || koniec "test-aktualizacja-e2e: $BLEDY błędów"
