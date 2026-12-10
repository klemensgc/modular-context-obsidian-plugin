#!/bin/bash
# Testy scripts/aktualizuj.sh na atrapach: bez sieci GitHuba, bez /Applications, bez pęku
# kluczy i bez prawdziwej budowy. Wszystko w /private/tmp (MO_UPDATE_SANDBOX_ONLY=1): lokalne repo jako „origin”,
# atrapy codesign / open / osascript / pgrep i zbuduj.sh. Zainstalowana aplikacja użytkownika nie jest czytana.
# Jedyny ruch sieciowy: zapytanie DNS o nazwę z domeny .invalid (scenariusz „brak sieci”), które zawsze zawodzi.
#
# Etapy: --przygotuj (w tle, niski priorytet), --podmien (ponowna weryfikacja: podpis, commit na main, suma
# drzewa), --kopia / --przywroc; porażki: budowa, miejsce, paczka zmieniona po weryfikacji, podłożony stan, dwa
# przebiegi naraz, zmiana main w trakcie budowy; strażnik budowy (cisza, limit łączny), przejęcie przygotowania
# w tle przez ręczny przebieg, martwa blokada, SIGTERM do aplikacji, która ignoruje prośbę o zamknięcie.
# Kanał aktualizacji z konfiguracji instalatora (polecenie `modularos-setup channel`) na podstawionych zdalnych repo
# (lokalne repo bare w katalogu testu) i przejście „poprzednia beta → nowa wersja → nieudana budowa → powrót”.
# MO_TEST_ZOSTAW=1 zostawia piaskownicę do obejrzenia.
#
# Użycie: scripts/test-aktualizuj.sh        Kod wyjścia: 0 = wszystko zielone, 1 = co najmniej jeden błąd.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SKRYPT="$ROOT/scripts/aktualizuj.sh"
T=$(mktemp -d /private/tmp/mo-akt-test.XXXXXX); [ -n "${MO_TEST_ZOSTAW:-}" ] || trap 'rm -rf "$T"' EXIT
# Katalog na pewno spoza /private/tmp do sprawdzeń odmowy piaskownicy (wynik nie zależy od tego, gdzie leży $HOME).
# Odmowa nic w nim nie tworzy; pusty katalog znika na końcu.
POZA_TMP=$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)mo-akt-poza.XXXXXX")
case "$POZA_TMP" in /private/tmp/*|/tmp/*|"") echo "brak katalogu spoza /private/tmp" >&2; exit 1 ;; esac
trap 'rmdir "$POZA_TMP" 2>/dev/null; [ -n "${MO_TEST_ZOSTAW:-}" ] || rm -rf "$T"' EXIT
BLEDY=0; N=0
ok()   { N=$((N + 1)); echo "ok    $1"; }
fail() { N=$((N + 1)); BLEDY=$((BLEDY + 1)); echo "FAIL  $1"; }
t() { if [ $? = 0 ]; then ok "$1"; else fail "$1"; fi; }   # { warunek; }; t "opis"
ma()  { grep -qF -- "$1" "$2"; }
nie() { ! grep -qF -- "$1" "$2"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@t \
       GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@t

# ── Atrapy ─────────────────────────────────────────────────────────────────────────────────────────────────────────
mkdir -p "$T/bin"
cat > "$T/bin/codesign" <<'EOF'
#!/bin/bash
# atrapa: podpis = plik <app>/.podpis („Authority=…” albo „Signature=adhoc”); --verify przechodzi, gdy plik jest
app=${@: -1}
# plik codesign-wolny w katalogu testu: sprawdzenie kopii obok aplikacji (.moduleONE-nowa-PID) trwa 3 s
case "$app" in */.moduleONE-nowa-*) [ -f "$(dirname "$(dirname "$(dirname "$app")")")/codesign-wolny" ] && sleep 3 ;; esac
[ -f "$app/.podpis" ] || { echo "$app: code object is not signed at all" >&2; exit 1; }
case "$1" in --verify)
  [ -f "$app/.zly-podpis" ] && exit 1
  # -R "=<wymaganie>": spełnione, gdy to DR paczki z jej pliku .podpis i paczka nie ma znacznika .dr-nie-spelnia
  # (ten sam tekst DR, ale certyfikat, który go kryptograficznie nie spełnia)
  r=""; while [ $# -gt 1 ]; do [ "$1" = -R ] && { r=$2; shift; }; shift; done
  if [ -n "$r" ]; then
    case "$r" in =*) ;; *) echo "test-requirement: not literal requirement text" >&2; exit 1 ;; esac
    [ -f "$app/.dr-nie-spelnia" ] && { echo "test-requirement: code failed to satisfy specified code requirement(s)" >&2; exit 3; }
    [ "${r#=}" = "$(sed -n 's/^designated => //p' "$app/.podpis" | head -1)" ] \
      || { echo "test-requirement: code failed to satisfy specified code requirement(s)" >&2; exit 3; }
    echo "-R ${r#=}" >> "$(dirname "$0")/codesign-R.log"
  fi
  exit 0 ;;
esac
cat "$app/.podpis" >&2
EOF
cat > "$T/bin/open" <<EOF
#!/bin/bash
# atrapa: zapisuje argumenty i środowisko, „uruchamia” aplikację (plik dziala), chyba że jest plik nie-wstaje
echo "\$@" >> "$T/open.log"
env | LC_ALL=C sort > "$T/open.env"
if [ -f "$T/wstaje-po-1s" ]; then ( sleep 1; touch "$T/dziala" ) >/dev/null 2>&1 &
else [ -f "$T/nie-wstaje" ] || touch "$T/dziala"; fi
EOF
cat > "$T/bin/osascript" <<EOF
#!/bin/bash
echo "\$@" >> "$T/osascript.log"; [ -f "$T/nie-zamyka" ] || rm -f "$T/dziala"
EOF
cat > "$T/bin/pgrep" <<EOF
#!/bin/bash
[ -f "$T/dziala" ]
EOF
cat > "$T/bin/zbuduj" <<EOF
#!/bin/bash
# atrapa scripts/zbuduj.sh: zapisuje argumenty, składa aplikację w dist/ z commitem HEAD i podpisem z --tozsamosc
echo "\$@" > "$T/zbuduj.args"
ps -o nice= -p \$\$ | tr -d ' ' > "$T/zbuduj.nice"
[ -f "$T/budowa-wolna" ] && sleep 4
[ -f "$T/budowa-milczy" ] && { echo "budowa: start (atrapa milczy)"; sleep 1717; }
[ -f "$T/budowa-liczy" ] && { echo "budowa: start (atrapa liczy bez wyjścia)"; k=\$((SECONDS + 9)); while [ \$SECONDS -lt \$k ]; do :; done; }
[ -f "$T/budowa-gada" ] && while :; do echo "budowa: wiersz (atrapa pisze bez końca)"; sleep 0.3; done
if [ -f "$T/main-w-trakcie" ]; then
  ( cd "$T/origin" && echo w-trakcie >> zmiany.txt && git add -A && git commit -qm "Zmiana w trakcie budowy" )
fi
[ -f "$T/budowa-pada" ] && { echo "error: kompilacja (atrapa)"; exit 1; }
[ -f "$T/budowa-sdk" ] && { echo "ERROR the macOS 27.2 SDK of these Command Line Tools can't compile SwiftUI views (atrapa)" >&2; exit 4; }
[ "\$1" = --tozsamosc ] || exit 9
wer=\$(cat apps/macos/VERSION); num=\$(cat apps/macos/BUILDNUMBER)
a="apps/macos/dist/moduleONE/\$wer-\$num/moduleONE.app"
rm -rf "\$a"; mkdir -p "\$a/Contents/MacOS" "\$a/Contents/Resources/enabler/plugin"
echo nowa > "\$a/Contents/MacOS/moduleONE"
c=\$(git rev-parse --short=12 HEAD)
[ -f "$T/zly-commit" ] && c=0000000aaaaa
printf '{"moduleONECommit":"%s"}' "\$c" > "\$a/Contents/Resources/BUILDINFO.json"
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>' "\$wer" > "\$a/Contents/Info.plist"
echo "Authority=\$2" > "\$a/.podpis"
[ -f "$T/inny-podpis" ] && echo "Authority=Obca Tozsamosc" > "\$a/.podpis"
# Developer ID: Team ID z nawiasu i DR jak u codesign; pliki w katalogu testu psują jedno z nich
case "\$2" in "Developer ID Application: "*)
  z=\${2##*(}; z=\${z%)}; zd=\$z
  [ -f "$T/inny-devid" ] && { echo "Authority=Developer ID Application: Sam (QQQQQQQQQQ)" > "\$a/.podpis"; z=QQQQQQQQQQ; zd=\$z; }
  [ -f "$T/inny-zespol" ] && z=ZZZZZZZZZZ          # DR bez zmian: odmowę daje samo sprawdzenie Team ID
  echo "TeamIdentifier=\$z" >> "\$a/.podpis"
  d="identifier \"com.receptionos.moduleone\" and anchor apple generic and certificate leaf[subject.OU] = \$zd"
  [ -f "$T/inny-dr" ] && d="identifier \"com.receptionos.moduleone.inny\" and anchor apple generic and certificate leaf[subject.OU] = \$zd"
  echo "designated => \$d" >> "\$a/.podpis" ;;
esac
[ -f "$T/dr-nie-spelnia" ] && : > "\$a/.dr-nie-spelnia"
[ -f "$T/znaczniki-dmg" ] && printf '{"moduleONECommit":"%s","exportTree":"%s","firstRunReady":true}' "\$c" "\$(git rev-parse HEAD^{tree})" > "\$a/Contents/Resources/BUILDINFO.json"
cp core/plugin/main.js core/plugin/styles.css "\$a/Contents/Resources/enabler/plugin/"
EOF
chmod +x "$T/bin/"*

# ── Repo „origin” (lokalne) ────────────────────────────────────────────────────────────────────────────────────────
R="$T/origin"
mkdir -p "$R/apps/macos" "$R/core/plugin"
git -C "$R" init -q -b main
echo 1.0.0 > "$R/apps/macos/VERSION"; echo 7 > "$R/apps/macos/BUILDNUMBER"
echo 'console.log("v1 1.0.0+noc.2026-11-16.aaaaaaa")' > "$R/core/plugin/main.js"; echo 'a{}' > "$R/core/plugin/styles.css"
git -C "$R" add -A && git -C "$R" commit -qm "Start"
STARY=$(git -C "$R" rev-parse --short=12 HEAD)
nowy_commit() { echo "$1" >> "$R/zmiany.txt"; git -C "$R" add -A && git -C "$R" commit -qm "$1"; }

# ── Środowisko piaskownicy ─────────────────────────────────────────────────────────────────────────────────────────
reset() {  # czysta piaskownica: aplikacja z commitem $1 (domyślnie STARY), bez klonu, bez wyniku
  rm -rf "$T/apps" "$T/stan" "$T/kopie" "$T/setup" "$T/vault" "$T"/*.log "$T/open.env" "$T/zbuduj.args" \
         "$T/dziala" "$T/nie-zamyka" "$T/nie-wstaje" "$T/budowa-pada" "$T/zly-commit" "$T/inny-podpis" \
         "$T/zbuduj.nice" "$T/budowa-wolna" "$T/main-w-trakcie" "$T/budowa-milczy" "$T/budowa-gada" "$T/budowa-liczy" \
         "$T/budowa-sdk" "$T/codesign-wolny" "$T/wstaje-po-1s" "$T/inny-devid" "$T/inny-zespol" "$T/inny-dr" "$T/znaczniki-dmg" \
         "$T/dr-nie-spelnia" "$T/bin/codesign-R.log"
  local a="$T/apps/moduleONE.app"
  mkdir -p "$a/Contents/MacOS" "$a/Contents/Resources/enabler/plugin" "$T/setup" "$T/kopie"
  echo stara > "$a/Contents/MacOS/moduleONE"
  printf '{"moduleONECommit":"%s"}' "${1:-$STARY}" > "$a/Contents/Resources/BUILDINFO.json"
  echo "Authority=${2:-Example Local Signing}" > "$a/.podpis"
  echo 'console.log("v1 1.0.0+noc.2026-11-16.aaaaaaa")' > "$a/Contents/Resources/enabler/plugin/main.js"
  echo 'a{}' > "$a/Contents/Resources/enabler/plugin/styles.css"
}
akt() {  # uruchomienie skryptu (SKRYPT_AKT, domyślnie bieżący) w piaskownicy; wyjście w $T/out, kod w $KOD
  env MO_UPDATE_SANDBOX_ONLY=1 MO_UPDATE_HOME="$T/stan" MO_UPDATE_APPS_DIR="$T/apps" MO_KOPIE="$T/kopie" \
      MO_UPDATE_REMOTE="${ZDALNE:-file://$R}" MO_UPDATE_REMOTES="${ZDALNE_KAT:-}" \
      MO_UPDATE_BUILD="${BUDOWA:-$T/bin/zbuduj}" MO_CODESIGN="$T/bin/codesign" \
      MO_UPDATE_OPEN="$T/bin/open" MO_UPDATE_OSASCRIPT="${OSA:-$T/bin/osascript}" MO_UPDATE_PGREP="$T/bin/pgrep" \
      MO_UPDATE_WAIT_QUIT=3 MO_UPDATE_WAIT_OSASCRIPT=1 MO_UPDATE_WAIT_LAUNCH=1 MO_SETUP_HOME="$T/setup" \
      MO_UPDATE_TEL_DIR="${TEL_AKT:-}" MO_UPDATE_LIMIT_MAX="${LIMIT_MAX:-0}" MO_UPDATE_GIT="${GIT_AKT:-git}" \
      CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli CODEX_SANDBOX=seatbelt MC_AGENT_ID=test \
      /bin/bash "${SKRYPT_AKT:-$SKRYPT}" "$@" > "$T/out" 2>&1
  KOD=$?
}
APP="$T/apps/moduleONE.app"
wynik() { plutil -extract "$1" raw -o - "$T/stan/ostatnia.json" 2>/dev/null; }

# ── 0. Opcje ───────────────────────────────────────────────────────────────────────────────────────────────────────
bash -n "$SKRYPT"; { [ $? = 0 ]; }; t "składnia (bash -n)"
/bin/bash "$SKRYPT" > "$T/out" 2>&1; { [ $? = 2 ]; }; t "bez trybu: kod 2"
/bin/bash "$SKRYPT" --sprawdz --galaz dev > "$T/out" 2>&1; { [ $? = 2 ]; }; t "nie ma opcji gałęzi ani adresu: kod 2"
MO_UPDATE_SANDBOX_ONLY=1 MO_UPDATE_HOME="$POZA_TMP/x" MO_UPDATE_APPS_DIR="$T/apps" MO_KOPIE="$T/kopie" \
  /bin/bash "$SKRYPT" --sprawdz > "$T/out" 2>&1
{ [ $? = 2 ]; }; t "piaskownica poza /private/tmp: odmowa"

# ── 1. Brak aktualizacji ───────────────────────────────────────────────────────────────────────────────────────────
reset
akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ stan aktualna" "$T/out"; }; t "brak aktualizacji: --sprawdz kod 0, stan aktualna"
{ [ ! -d "$T/stan/repo" ]; }; t "brak aktualizacji: --sprawdz nie zakłada klonu (tylko ls-remote)"
akt --aktualizuj
{ [ $KOD = 0 ] && ma "@@ koniec aktualna" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "brak aktualizacji: --aktualizuj kończy „aktualna” bez budowy"

# ── 2. Jest aktualizacja, pierwszy raz bez klonu ───────────────────────────────────────────────────────────────────
nowy_commit "Pierwsza zmiana"; nowy_commit "Druga zmiana"
echo 'console.log("v2 1.0.0+noc.2026-11-16.bbbbbbb")' > "$R/core/plugin/main.js"; nowy_commit "Trzecia zmiana: wtyczka"
NOWY=$(git -C "$R" rev-parse HEAD)
reset
akt --sprawdz
{ ma "@@ stan dostepna" "$T/out"; }; t "jest aktualizacja: stan dostepna"
{ ma "@@ zmian 3" "$T/out"; }; t "jest aktualizacja: 3 zmiany"
{ ma "Trzecia zmiana: wtyczka" "$T/out" && ma "Pierwsza zmiana" "$T/out"; }; t "jest aktualizacja: tytuły zmian"
{ ma "@@ main $NOWY" "$T/out"; }; t "jest aktualizacja: pełne SHA main"
{ ma "@@ pierwsza tak" "$T/out" && [ -d "$T/stan/repo/.git" ]; }; t "pierwszy raz bez klonu: pierwsza budowa = tak, klon założony"
{ [ "$(git -C "$T/stan/repo" remote get-url origin)" = "file://$R" ]; }; t "pierwszy raz: klon wskazuje na zarejestrowane repo"
{ [ ! -d "$T/stan/blokada" ]; }; t "--sprawdz zwalnia blokadę"

akt --aktualizuj --na-sucho
{ ma "@@ koniec na-sucho" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && [ ! -f "$T/stan/ostatnia.json" ] && [ ! -f "$T/zbuduj.args" ]; }; t "na sucho: koniec na-sucho, aplikacja nietknięta, bez wyniku"

# ── 3. Pełna aktualizacja ──────────────────────────────────────────────────────────────────────────────────────────
reset "$STARY" "Moja Tozsamosc Testowa"
mkdir -p "$T/vault/.obsidian/plugins/modular-context"
printf 'config:vault.path\t%s\n' "$T/vault" > "$T/setup/state.tsv"
touch "$T/dziala"                                                       # stara działa; osascript ją „zamknie”
akt --aktualizuj
[ $KOD = 0 ] || tail -12 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out"; }; t "aktualizacja: kod 0 i koniec gotowe"
[ $KOD = 0 ] || cp "$T/out" "$T/out-pelna"
{ ma "@@ etap buduje" "$T/out" && ma "@@ etap weryfikuje" "$T/out" && ma "@@ zamknij" "$T/out" && ma "@@ etap uruchamiam" "$T/out"; }; t "aktualizacja: etapy po kolei"
{ [ "$(cat "$T/zbuduj.args")" = "--tozsamosc Moja Tozsamosc Testowa" ]; }; t "tożsamość z działającej aplikacji przekazana budowie"
{ ma nowa "$APP/Contents/MacOS/moduleONE"; }; t "aplikacja podmieniona na nową"
{ ls "$T/kopie"/moduleONE-*.app/Contents/MacOS/moduleONE >/dev/null 2>&1; }; t "kopia starej w katalogu kopii"
{ [ "$(wynik status)" = ok ] && [ "$(wynik to)" = "${NOWY:0:12}" ] && [ "$(wynik changes)" = 3 ]; }; t "ostatnia.json: ok, cel, 3 zmiany, log"
{ [ "$(wynik pluginChanged)" = true ] && [ "$(wynik vault)" = "$T/vault" ]; }; t "ostatnia.json: wtyczka zmieniona, vault z konfiguracji silnika"
{ ma "to quit" "$T/osascript.log"; }; t "prośba o zamknięcie przez osascript (aplikacja sama nie wyszła)"
{ [ ! -d "$T/stan/blokada" ]; }; t "blokada zwolniona po przebiegu"
{ [ -z "$(ls -A "$T/apps" | grep -v '^moduleONE.app$')" ]; }; t "brak plików tymczasowych w katalogu Aplikacji"
# czyste środowisko nowej aplikacji (wymóg: strażnik tras demona nie może jej wziąć za agenta)
{ [ -s "$T/open.env" ] && bash -c "! grep -E '^(CLAUDECODE|CLAUDE_|CODEX_|MC_)' '$T/open.env'"; }; t "open: nowa aplikacja z czystym środowiskiem (bez CLAUDECODE, CLAUDE_*, CODEX_*, MC_*)"
{ ma "HOME=$HOME" "$T/open.env" && ma "PATH=/usr/bin:/bin:/usr/sbin:/sbin" "$T/open.env"; }; t "open: zostaje HOME i systemowy PATH"
{ [ -s "$T/open.env" ] && bash -c "! grep -E '^MO_' '$T/open.env'"; }; t "open: bez zmiennych piaskownicy aktualizatora"
akt --sprawdz
{ ma "@@ stan aktualna" "$T/out"; }; t "po aktualizacji: --sprawdz mówi aktualna"

# ── 4. --wtyczka ───────────────────────────────────────────────────────────────────────────────────────────────────
W="$T/vault/.obsidian/plugins/modular-context"
echo stary > "$W/main.js"; echo 'stary{}' > "$W/styles.css"; echo '{"version":"1.0.0"}' > "$W/manifest.json"; echo '{"x":1}' > "$W/data.json"
akt --wtyczka --na-sucho
{ ma "@@ koniec na-sucho" "$T/out" && ma stary "$W/main.js"; }; t "wtyczka na sucho: nic nie zmienia"
akt --wtyczka
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out"; }; t "wtyczka: koniec gotowe"
{ cmp -s "$W/main.js" "$APP/Contents/Resources/enabler/plugin/main.js" && cmp -s "$W/styles.css" "$APP/Contents/Resources/enabler/plugin/styles.css"; }; t "wtyczka: main.js i styles.css z aplikacji"
{ ma '"1.0.0"' "$W/manifest.json" && ma '"x":1' "$W/data.json"; }; t "wtyczka: manifest.json i data.json bez zmian"
{ bash -c "grep -q stary '$T'/kopie/wtyczka-*/main.js"; }; t "wtyczka: kopia zapasowa ze starym main.js"
{ ma "Reload the plugin" "$T/out"; }; t "wtyczka: przypomnienie o przeładowaniu"
akt --wtyczka
{ ma "@@ koniec aktualna" "$T/out"; }; t "wtyczka drugi raz: aktualna"
# Never a downgrade (one version): with versions in both manifests, only a higher app version replaces the files.
PM="$APP/Contents/Resources/enabler/plugin/manifest.json"
printf '{"id":"modular-context","version":"2.6.0"}\n' > "$PM"
echo nowsza > "$W/main.js"; printf '{"id":"modular-context","version":"2.7.0"}\n' > "$W/manifest.json"
akt --wtyczka
{ [ $KOD = 0 ] && ma "@@ koniec aktualna" "$T/out" && ma nowsza "$W/main.js" && ma '"2.7.0"' "$W/manifest.json"; }; t "wtyczka: w vaulcie nowsza (2.7.0 > 2.6.0) — nic nie cofa"
{ ma "is the same version as the app's (2.6.0) or newer" "$T/out"; }; t "wtyczka: nowsza w vaulcie — zdanie"
printf '{"id":"modular-context","version":"2.6.0"}\n' > "$W/manifest.json"
akt --wtyczka
{ [ $KOD = 0 ] && ma "@@ koniec aktualna" "$T/out" && ma nowsza "$W/main.js"; }; t "wtyczka: ta sama wersja (2.6.0), inne bajty — nic"
printf '{"id":"modular-context","version":"2.6.0-beta.1"}\n' > "$W/manifest.json"
akt --wtyczka
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && cmp -s "$W/main.js" "$APP/Contents/Resources/enabler/plugin/main.js" && cmp -s "$W/manifest.json" "$PM"; }; t "wtyczka: 2.6.0-beta.1 < 2.6.0 — podmiana z manifest.json"
echo stara > "$W/main.js"; printf '{"id":"modular-context","version":"2.5.0"}\n' > "$W/manifest.json"
akt --wtyczka --na-sucho
{ ma "@@ koniec na-sucho" "$T/out" && ma "main.js, styles.css, manifest.json from" "$T/out" && ma stara "$W/main.js"; }; t "wtyczka 2.5.0 na sucho: zapowiada trzy pliki, nic nie zmienia"
akt --wtyczka
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && cmp -s "$W/main.js" "$APP/Contents/Resources/enabler/plugin/main.js" && ma '"2.6.0"' "$W/manifest.json" && ma '"x":1' "$W/data.json"; }; t "wtyczka 2.5.0 < 2.6.0: main.js, styles.css i manifest.json z aplikacji, data.json bez zmian"
{ ma "replaced: main.js, styles.css, manifest.json (2.6.0;" "$T/out"; }; t "wtyczka 2.5.0: zdanie o trzech plikach"
rm -f "$PM"
rm -f "$T/setup/state.tsv"
akt --wtyczka
{ [ $KOD = 1 ] && ma "@@ blad vault" "$T/out"; }; t "wtyczka bez vaulta w konfiguracji: błąd vault"

# ── 5. Błąd budowy → stara zostaje ────────────────────────────────────────────────────────────────────────────────
reset; touch "$T/budowa-pada" "$T/dziala"
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad budowa" "$T/out"; }; t "błąd budowy: kod 1, klasa budowa"
{ ma stara "$APP/Contents/MacOS/moduleONE" && nie "@@ zamknij" "$T/out" && [ -f "$T/dziala" ]; }; t "błąd budowy: stara aplikacja nietknięta i nie zamknięta"
{ [ "$(wynik status)" = failed ] && [ "$(wynik class)" = budowa ] && [ -n "$(wynik sentence)" ]; }; t "błąd budowy: ostatnia.json failed + zdanie + log"

# ── 5a. SDK macOS: zbuduj.sh kończy kodem 4 (Command Line Tools 27 bez Xcode i bez SDK 26) → klasa sdk ─────────────
ZDANIE_SDK="Apple's developer tools on this Mac can't build modularOS: their macOS SDK needs the full Xcode, and no macOS 26 SDK is installed. Install Xcode from the App Store, or Command Line Tools for Xcode 26 from developer.apple.com/download/all, then try again. Your current version is untouched."
reset; touch "$T/budowa-sdk" "$T/dziala"
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad sdk $ZDANIE_SDK" "$T/out"; }; t "zbuduj.sh kod 4: klasa sdk ze zdaniem, co zainstalować"
{ [ "$(wynik class)" = sdk ] && [ "$(wynik sentence)" = "$ZDANIE_SDK" ] && ma stara "$APP/Contents/MacOS/moduleONE" && nie "@@ zamknij" "$T/out"; }; t "zbuduj.sh kod 4: ostatnia.json klasa sdk, stara aplikacja nietknięta"
reset; touch "$T/budowa-sdk" "$T/dziala"
akt --przygotuj --w-tle
{ [ $KOD = 1 ] && [ "$(plutil -extract class raw -o - "$T/stan/przygotowanie.json")" = sdk ] && [ ! -e "$T/stan/gotowa" ]; }; t "zbuduj.sh kod 4 w tle: przygotowanie.json klasa sdk, nic nie odłożone"
# Prawdziwy scripts/zbuduj.sh na atrapach xcode-select i xcrun (MO_SDK_ROOT): CLT 27 bez SDK 26 → kod 4 przed budową
if [ "$(uname -s)" = Darwin ] && command -v swift >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
  KS="$T/korzeń sdk"; CLTS="$KS/Library/Developer/CommandLineTools"
  mkdir -p "$KS/usr/bin" "$CLTS/SDKs/MacOSX27.2.sdk"; echo '{}' > "$CLTS/SDKs/MacOSX27.2.sdk/SDKSettings.json"
  printf '#!/bin/bash\n[ "$1" = -p ] && echo /Library/Developer/CommandLineTools\n' > "$KS/usr/bin/xcode-select"
  printf '#!/bin/bash\ncase "$*" in "--sdk macosx --show-sdk-version") echo 27.2 ;; *) exit 1 ;; esac\n' > "$KS/usr/bin/xcrun"
  printf '#!/bin/bash\nexec env -u SDKROOT MO_SDK_ROOT="%s" /bin/bash "%s" "$@"\n' "$KS" "$ROOT/scripts/zbuduj.sh" > "$T/bin/zbuduj-prawdziwy"
  chmod +x "$KS/usr/bin/xcode-select" "$KS/usr/bin/xcrun" "$T/bin/zbuduj-prawdziwy"
  reset; touch "$T/dziala"
  BUDOWA="$T/bin/zbuduj-prawdziwy" akt --przygotuj --w-tle
  { [ $KOD = 1 ] && ma "@@ blad sdk" "$T/out" && ma "Command Line Tools for Xcode 26" "$T/out" && nie "== 2. Core dependencies" "$T/out"; }; t "prawdziwy zbuduj.sh, CLT 27 bez SDK 26: klasa sdk przed npm ci"
else
  echo "pominięte: prawdziwy zbuduj.sh na atrapach SDK (wymaga macOS z swift i node)"
fi
{ [ ! -d "$T/stan/blokada" ]; }; t "błąd budowy: blokada zwolniona"

# ── 6. Weryfikacja: inny podpis albo inny commit → stara zostaje ───────────────────────────────────────────────────
for przypadek in inny-podpis zly-commit; do
  reset; touch "$T/$przypadek"
  akt --aktualizuj
  { ma "@@ blad weryfikacja" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "weryfikacja ($przypadek): klasa weryfikacja, stara zostaje"
  cp "$T/out" "$T/out-$przypadek"
done
reset "$STARY" ""
echo "Signature=adhoc" > "$APP/.podpis"
akt --aktualizuj
{ ma "@@ blad podpis" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "aplikacja ad hoc: klasa podpis, nic nie budowane"

# ── 7. Nowa nie wstaje → stara wraca ──────────────────────────────────────────────────────────────────────────────
reset; touch "$T/nie-wstaje"
akt --aktualizuj
{ ma "@@ blad start" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "nowa nie wstaje: klasa start, stara z powrotem na miejscu"
{ [ "$(grep -c . "$T/open.log")" = 2 ] && bash -c "! grep -E '^(CLAUDECODE|CLAUDE_|CODEX_|MC_)' '$T/open.env'"; }; t "nowa nie wstaje: stara uruchomiona ponownie z czystym środowiskiem"
{ [ "$(wynik appClosed)" = true ]; }; t "nowa nie wstaje: ostatnia.json appClosed=true"

# ── 7b. Stara nie chce się zamknąć → nic nie podmienione ──────────────────────────────────────────────────────────
reset; touch "$T/dziala" "$T/nie-zamyka"
akt --aktualizuj
{ ma "@@ blad nie-zamknieta" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && [ ! -f "$T/open.log" ]; }; t "stara się nie zamyka: klasa nie-zamknieta, nic nie podmienione ani nie otwierane"

# ── 7c. Narzędzia budowy (16.11: aplikacja startowana przez `env -i` ma PATH=/usr/bin:/bin…) ───────────────────────
# Start z minimalnym PATH, jak proces z aplikacji bez sondy powłoki: skrypt sam dokłada Homebrew i ~/.local/bin.
reset
env -i HOME="$HOME" USER="${USER:-x}" PATH=/usr/bin:/bin:/usr/sbin:/sbin GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    MO_UPDATE_SANDBOX_ONLY=1 MO_UPDATE_HOME="$T/stan" MO_UPDATE_APPS_DIR="$T/apps" MO_KOPIE="$T/kopie" \
    MO_UPDATE_REMOTE="file://$R" MO_CODESIGN="$T/bin/codesign" MO_SETUP_HOME="$T/setup" \
    /bin/bash "$SKRYPT" --aktualizuj --na-sucho > "$T/out" 2>&1
KOD=$?
if command -v node >/dev/null 2>&1 && [ "$(node -v | tr -d v | cut -d. -f1)" -ge 22 ] 2>/dev/null; then
  { [ $KOD = 0 ] && ma "@@ koniec na-sucho" "$T/out" && ma "node: v" "$T/out" && nie "@@ blad" "$T/out"; }; t "minimalny PATH (env -i): narzędzia znalezione (Homebrew dołożony), przebieg na sucho bez błędu"
  { grep -q "^  PATH: .*/opt/homebrew/bin.*/usr/bin" "$T/out"; }; t "minimalny PATH: log pokazuje pełny PATH skryptu"
else
  ok "minimalny PATH: pominięte (brak node ≥ 22 na tym Macu)"; ok "minimalny PATH: pominięte"
fi
# Brak node: czytelne zdanie z listą braków, nic nie pobrane ani zbudowane, stara aplikacja nietknięta.
reset; touch "$T/dziala"
MO_UPDATE_NODE="$T/bin/nie-ma-node" akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad narzedzia Missing build tools: Node.js 22 or newer (node)." "$T/out"; }; t "brak node: klasa narzedzia, zdanie wymienia Node.js 22"
{ [ ! -f "$T/zbuduj.args" ] && [ ! -d "$T/stan/repo" ] && ma stara "$APP/Contents/MacOS/moduleONE" && [ -f "$T/dziala" ]; }; t "brak node: nic nie pobrane ani zbudowane, aplikacja działa dalej"
{ [ "$(wynik class)" = narzedzia ] && wynik sentence | grep -q "Node.js 22"; }; t "brak node: ostatnia.json z klasą i zdaniem"
# Za stary node i brak npm naraz: oba w jednym zdaniu.
printf '#!/bin/bash\necho v20.11.1\n' > "$T/bin/stary-node"; chmod +x "$T/bin/stary-node"
reset
MO_UPDATE_NODE="$T/bin/stary-node" MO_UPDATE_NPM="$T/bin/nie-ma-npm" akt --aktualizuj
{ ma "Node.js 22 or newer (found 20.11.1), npm." "$T/out"; }; t "stary node i brak npm: oba braki w zdaniu"
# Brak CLT (xcrun nie znajduje swift).
printf '#!/bin/bash\nexit 1\n' > "$T/bin/xcrun-bez-swift"; chmod +x "$T/bin/xcrun-bez-swift"
reset
MO_UPDATE_XCRUN="$T/bin/xcrun-bez-swift" akt --aktualizuj
{ ma "Xcode Command Line Tools (swift)" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "brak CLT: zdanie wymienia Command Line Tools, bez budowy"

# ── 8. Anulowanie przed zamknięciem ───────────────────────────────────────────────────────────────────────────────
reset
printf '#!/bin/bash\nmkdir -p "%s/stan"; touch "%s/stan/anuluj"\nexec "%s/bin/zbuduj" "$@"\n' "$T" "$T" "$T" > "$T/bin/zbuduj-anuluj"
chmod +x "$T/bin/zbuduj-anuluj"
BUDOWA="$T/bin/zbuduj-anuluj" akt --aktualizuj
{ ma "@@ blad anulowano" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && nie "@@ zamknij" "$T/out"; }; t "anulowanie w trakcie budowy: klasa anulowano, stara zostaje, nie zamknięta"

# ── 9. Błąd sieci ─────────────────────────────────────────────────────────────────────────────────────────────────
reset
ZDALNE="https://modularos-test.invalid/klemensgc/modular-os.git" akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ stan offline" "$T/out" && nie "@@ blad" "$T/out"; }; t "brak sieci: --sprawdz kod 0, stan offline, bez błędu"
ZDALNE="https://modularos-test.invalid/klemensgc/modular-os.git" akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad offline" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "brak sieci: --aktualizuj klasa offline, stara zostaje"

# ── 10. Równoległe uruchomienie ───────────────────────────────────────────────────────────────────────────────────
reset; mkdir -p "$T/stan/blokada"; sleep 30 & ZYJE=$!; echo $ZYJE > "$T/stan/blokada/pid"
akt --aktualizuj
{ [ $KOD = 4 ] && ma "@@ blad zajete" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "równolegle: --aktualizuj kod 4, klasa zajete, nic nie budowane"
akt --sprawdz
{ ma "@@ stan zajete" "$T/out"; }; t "równolegle: --sprawdz stan zajete"
{ [ "$(cat "$T/stan/blokada/pid")" = "$ZYJE" ]; }; t "równolegle: cudza blokada zostaje"
kill $ZYJE 2>/dev/null; wait $ZYJE 2>/dev/null
akt --sprawdz
{ ma "@@ stan dostepna" "$T/out"; }; t "blokada po martwym przebiegu jest przejmowana"

# ── 11. Klon wskazujący na inne repo ──────────────────────────────────────────────────────────────────────────────
git -C "$T/stan/repo" remote set-url origin "https://example.invalid/obce.git"
akt --sprawdz
{ ma "@@ blad klon-obcy" "$T/out" && [ "$(git -C "$T/stan/repo" remote get-url origin)" = "https://example.invalid/obce.git" ]; }; t "klon obcy: błąd klon-obcy, bez przepinania"

# ══ Dwa etapy: „przygotuj” w tle i „podmień” po pytaniu o restart ══════════
G="$T/stan/gotowa"
prawa() { stat -f '%Lp' "$1"; }
NOWY12=$(git -C "$R" rev-parse --short=12 HEAD)

# ── 13. --przygotuj --w-tle: buduje i odkłada, aplikacja działa dalej ─────────────────────────────────────────────
reset; touch "$T/dziala"
akt --przygotuj --w-tle
[ $KOD = 0 ] || tail -8 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ koniec przygotowana ${NOWY12}" "$T/out"; }; t "przygotuj: kod 0, koniec przygotowana z celem"
{ nie "@@ zamknij" "$T/out" && [ -f "$T/dziala" ] && [ ! -f "$T/open.log" ] && [ ! -f "$T/osascript.log" ] && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "przygotuj: aplikacja nie zamykana, nie podmieniana, nie otwierana"
{ [ -d "$G/moduleONE.app" ] && ma nowa "$G/moduleONE.app/Contents/MacOS/moduleONE"; }; t "przygotuj: gotowa wersja w <stan>/gotowa"
{ [ "$(prawa "$G")" = 700 ] && [ "$(prawa "$G/gotowa.json")" = 600 ] && [ "$(prawa "$T/stan")" = 700 ] && [ "$(prawa "$T/stan/przygotowanie.json")" = 600 ]; }; t "przygotuj: katalog stanu i gotowa 0700, pliki stanu 0600"
{ [ "$(plutil -extract status raw -o - "$T/stan/przygotowanie.json")" = ready ] && [ "$(plutil -extract target raw -o - "$T/stan/przygotowanie.json")" = "$NOWY" ]; }; t "przygotuj: przygotowanie.json ready z pełnym celem"
{ [ "$(plutil -extract commit raw -o - "$G/gotowa.json")" = "$NOWY" ] && [ "$(plutil -extract changes raw -o - "$G/gotowa.json")" = 3 ] \
  && [[ $(plutil -extract hash raw -o - "$G/gotowa.json") =~ ^[0-9a-f]{64}$ ]]; }; t "przygotuj: gotowa.json z commitem, liczbą zmian i sumą"
{ [ ! -f "$T/stan/ostatnia.json" ] && [ ! -e "$G.nowa" ] && [ ! -d "$T/stan/blokada" ]; }; t "przygotuj: bez ostatnia.json, bez połówek, blokada zwolniona"
{ [ "$(cat "$T/zbuduj.nice")" = 15 ] && ma "low priority" "$T/out"; }; t "przygotuj --w-tle: budowa z nice 15 (taskpolicy -b)"
akt --przygotuj
{ [ "$(cat "$T/zbuduj.nice")" = 0 ]; }; t "przygotuj bez --w-tle: zwykły priorytet"

# ── 14. --podmien: sprawdzona wersja, potem zamknięcie i podmiana ─────────────────────────────────────────────────
mkdir -p "$T/vault/.obsidian/plugins/modular-context"; printf 'config:vault.path\t%s\n' "$T/vault" > "$T/setup/state.tsv"
# Stare kopie do przycięcia: 4 starsze aplikacje (nazwa stara, mtime świeży, a zainstalowana aplikacja ze starym
# mtime: ditto go zachowuje, więc kolejność musi iść z nazwy), link do cudzego katalogu, kopia po odinstalowaniu
# i kopia wtyczki (te trzy zostają).
for i in 1 2 3 4; do mkdir -p "$T/kopie/moduleONE-2020010${i}-000000.app/Contents"; done
touch -t 201801010000 "$APP"
mkdir -p "$T/obcy"; ln -s "$T/obcy" "$T/kopie/moduleONE-20190101-000000.app"; mkdir -p "$T/kopie/wtyczka-x-20200101-000000" "$T/kopie/moduleONE-uninstalled-20190101-000000.app"
akt --podmien
[ $KOD = 0 ] || tail -8 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && ma "@@ etap weryfikuje" "$T/out" && ma "@@ zamknij" "$T/out"; }; t "podmien: sprawdzenie, zamknięcie, koniec gotowe"
{ nie "@@ etap buduje" "$T/out" && nie "@@ etap pobieram" "$T/out"; }; t "podmien: niczego nie pobiera ani nie buduje"
{ ma nowa "$APP/Contents/MacOS/moduleONE" && ls "$T/kopie"/moduleONE-*.app >/dev/null 2>&1; }; t "podmien: aplikacja podmieniona, kopia starej"
{ [ "$(ls -1d "$T"/kopie/moduleONE-2*.app | grep -vc 20190101)" = 3 ] && [ -d "$T/kopie/moduleONE-20200104-000000.app" ] && [ -d "$T/kopie/moduleONE-20200103-000000.app" ] \
  && [ ! -e "$T/kopie/moduleONE-20200102-000000.app" ] && [ ! -e "$T/kopie/moduleONE-20200101-000000.app" ] \
  && ls -1d "$T"/kopie/moduleONE-$(date +%Y)*.app >/dev/null 2>&1 \
  && [ -L "$T/kopie/moduleONE-20190101-000000.app" ] && [ -d "$T/obcy" ] && [ -d "$T/kopie/wtyczka-x-20200101-000000" ] && [ -d "$T/kopie/moduleONE-uninstalled-20190101-000000.app" ]; }; t "podmien: zostają 3 najnowsze kopie (wg nazwy, świeża ze starym mtime też); link, odinstalowana i wtyczka nietknięte"
rm -rf "$T"/kopie/moduleONE-2020010*-000000.app "$T/kopie/moduleONE-20190101-000000.app" "$T/kopie/wtyczka-x-20200101-000000" "$T/kopie/moduleONE-uninstalled-20190101-000000.app" "$T/obcy"
{ [ "$(wynik status)" = ok ] && [ "$(wynik to)" = "$NOWY12" ] && [ "$(wynik changes)" = 3 ] && [ "$(wynik pluginChanged)" = true ] && [ "$(wynik restore)" = false ]; }; t "podmien: ostatnia.json ok, cel, 3 zmiany, wtyczka"
{ [ ! -e "$G" ] && [ ! -f "$T/stan/przygotowanie.json" ]; }; t "podmien: gotowa i przygotowanie.json usunięte po sukcesie"
{ bash -c "! grep -E '^(CLAUDECODE|CLAUDE_|CODEX_|MC_|MO_)' '$T/open.env'"; }; t "podmien: nowa aplikacja z czystym środowiskiem"

# ── 15. Budowa pada w tle: cicho, stara gotowa wersja zostaje cała ────────────────────────────────────────────────
reset; akt --przygotuj --w-tle
SUMA_PRZED=$(plutil -extract hash raw -o - "$G/gotowa.json")
nowy_commit "Czwarta zmiana"; NOWY2=$(git -C "$R" rev-parse HEAD)
touch "$T/budowa-pada" "$T/dziala"
akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad budowa" "$T/out"; }; t "przygotuj, budowa pada: kod 1, klasa budowa"
{ [ "$(plutil -extract status raw -o - "$T/stan/przygotowanie.json")" = failed ] && [ "$(plutil -extract class raw -o - "$T/stan/przygotowanie.json")" = budowa ] \
  && [ "$(plutil -extract target raw -o - "$T/stan/przygotowanie.json")" = "$NOWY2" ]; }; t "przygotuj, budowa pada: przygotowanie.json failed z klasą i celem"
{ [ ! -f "$T/stan/ostatnia.json" ] && [ -f "$T/dziala" ] && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "przygotuj, budowa pada: bez ostatnia.json (cicho), aplikacja działa"
{ [ ! -e "$G.nowa" ] && [ "$(plutil -extract hash raw -o - "$G/gotowa.json")" = "$SUMA_PRZED" ]; }; t "przygotuj, budowa pada: poprzednia gotowa wersja nietknięta, bez połówek"
rm -f "$T/budowa-pada"

# ── 16. Brak miejsca ──────────────────────────────────────────────────────────────────────────────────────────────
reset; touch "$T/dziala"
MO_UPDATE_FREE_MB=500 akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad miejsce" "$T/out" && [ ! -d "$T/stan/repo" ] && [ ! -f "$T/zbuduj.args" ]; }; t "brak miejsca na budowę: klasa miejsce, nic nie pobrane ani budowane"
{ [ "$(plutil -extract class raw -o - "$T/stan/przygotowanie.json")" = miejsce ] && [ -f "$T/dziala" ]; }; t "brak miejsca na budowę: stan failed/miejsce, aplikacja działa"
akt --przygotuj
MO_UPDATE_FREE_MB=500 akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad miejsce" "$T/out" && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && [ -f "$T/dziala" ]; }; t "brak miejsca na podmianę: klasa miejsce, aplikacja nie zamknięta"
{ [ -d "$G/moduleONE.app" ]; }; t "brak miejsca na podmianę: gotowa wersja zostaje na później"

# ── 17. Paczka zmieniona po weryfikacji ───────────────────────────────────────────────────────────────────────────
reset; touch "$T/dziala"; akt --przygotuj
echo podlozone >> "$G/moduleONE.app/Contents/MacOS/moduleONE"
akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && ma "changed after the check" "$T/out"; }; t "paczka zmieniona po weryfikacji: klasa weryfikacja (suma drzewa)"
{ nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && [ -f "$T/dziala" ] && [ ! -e "$G" ]; }; t "paczka zmieniona: nic nie zamknięte ani podmienione, gotowa odrzucona"

# ── 18. Podłożony stan „ready” ────────────────────────────────────────────────────────────────────────────────────
podloz() {  # gotowa/ zbudowana od zera przez „agenta”: aplikacja z podpisem jak działająca i spójny gotowa.json
  local c=${1:-$NOWY}
  rm -rf "$G"; mkdir -p "$G/moduleONE.app/Contents/MacOS" "$G/moduleONE.app/Contents/Resources"
  echo obca > "$G/moduleONE.app/Contents/MacOS/moduleONE"
  printf '{"moduleONECommit":"%s"}' "${c:0:12}" > "$G/moduleONE.app/Contents/Resources/BUILDINFO.json"
  echo "Authority=Example Local Signing" > "$G/moduleONE.app/.podpis"
  local h; h=$(cd "$G/moduleONE.app" && { find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256
             find . -print0 | LC_ALL=C sort -z | xargs -0 stat -f '%Lp %HT %N %Y'; } | shasum -a 256 | awk '{print $1}')
  printf '{"commit":"%s","hash":"%s","changes":1}' "$c" "$h" > "$G/gotowa.json"
  chmod 700 "$G"; chmod 600 "$G/gotowa.json"
}
reset; touch "$T/dziala"; akt --przygotuj                                # klon aktualizatora istnieje
OBCY=$(printf 'f%.0s' {1..40})
podloz "$OBCY"; akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && ma "is not on main from GitHub" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && [ ! -e "$G" ]; }; t "podłożona wersja spoza main: odrzucona, aplikacja nietknięta"
podloz; chmod 777 "$G"; akt --podmien
{ [ $KOD = 1 ] && ma "writable by others" "$T/out" && nie "@@ zamknij" "$T/out"; }; t "gotowa zapisywalna dla innych (0777): odrzucona"
podloz; chmod 666 "$G/gotowa.json"; akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && nie "@@ zamknij" "$T/out"; }; t "gotowa.json zapisywalny dla innych: odrzucony"
mkdir -p "$T/gdzie-indziej"; rm -rf "$G"; akt --przygotuj; mv "$G" "$T/gdzie-indziej/g"; ln -s "$T/gdzie-indziej/g" "$G"
akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "gotowa jako link: odrzucona"
rm -rf "$G" "$T/gdzie-indziej"
podloz; echo "Authority=Obca Tozsamosc" > "$G/moduleONE.app/.podpis"; akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && nie "@@ zamknij" "$T/out"; }; t "podłożona paczka z innym podpisem: odrzucona"
akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad brak-gotowej" "$T/out" && nie "@@ zamknij" "$T/out"; }; t "podmien bez przygotowanej wersji: klasa brak-gotowej"

# ── 19. Dwa uruchomienia naraz ────────────────────────────────────────────────────────────────────────────────────
reset; touch "$T/dziala" "$T/budowa-wolna"
env MO_UPDATE_SANDBOX_ONLY=1 MO_UPDATE_HOME="$T/stan" MO_UPDATE_APPS_DIR="$T/apps" MO_KOPIE="$T/kopie" \
    MO_UPDATE_REMOTE="file://$R" MO_UPDATE_BUILD="$T/bin/zbuduj" MO_CODESIGN="$T/bin/codesign" MO_UPDATE_OPEN="$T/bin/open" \
    MO_UPDATE_OSASCRIPT="$T/bin/osascript" MO_UPDATE_PGREP="$T/bin/pgrep" MO_SETUP_HOME="$T/setup" \
    /bin/bash "$SKRYPT" --przygotuj --w-tle > "$T/out-pierwszy" 2>&1 &
PIERWSZY=$!
for _ in $(seq 1 100); do [ -f "$T/zbuduj.args" ] && break; sleep 0.1; done
akt --przygotuj --w-tle
{ [ $KOD = 4 ] && ma "@@ blad zajete" "$T/out"; }; t "dwa przygotowania naraz: drugie kod 4, zajete"
akt --podmien
{ [ $KOD = 4 ] && nie "@@ zamknij" "$T/out"; }; t "podmiana w trakcie przygotowania: kod 4, bez zamykania"
{ [ "$(plutil -extract status raw -o - "$T/stan/przygotowanie.json")" = preparing ] \
  && [ "$(plutil -extract pid raw -o - "$T/stan/przygotowanie.json")" = "$PIERWSZY" ]; }; t "w trakcie: przygotowanie.json preparing z PID-em przebiegu"
wait $PIERWSZY; KOD1=$?
{ [ $KOD1 = 0 ] && ma "@@ koniec przygotowana" "$T/out-pierwszy" && [ -d "$G/moduleONE.app" ]; }; t "pierwsze przygotowanie kończy się normalnie"
rm -f "$T/budowa-wolna"

# ── 20. main zmienia się w trakcie budowy ─────────────────────────────────────────────────────────────────────────
reset; touch "$T/dziala" "$T/main-w-trakcie"
PRZED=$(git -C "$R" rev-parse HEAD)
akt --przygotuj --w-tle
rm -f "$T/main-w-trakcie"
PO=$(git -C "$R" rev-parse HEAD)
{ [ $KOD = 0 ] && [ "$PRZED" != "$PO" ] && ma "@@ main-przesuniety $PO" "$T/out"; }; t "main w trakcie budowy: zgłoszone (@@ main-przesuniety)"
{ [ "$(plutil -extract commit raw -o - "$G/gotowa.json")" = "$PRZED" ]; }; t "main w trakcie budowy: gotowa = sprawdzony commit sprzed zmiany"
akt --sprawdz
{ ma "@@ stan dostepna" "$T/out" && ma "@@ main $PO" "$T/out"; }; t "main w trakcie budowy: następne sprawdzenie widzi nowszy main"
akt --podmien
{ [ $KOD = 0 ] && [ "$(wynik to)" = "${PRZED:0:12}" ]; }; t "main w trakcie budowy: podmiana starszej gotowej (wciąż na origin/main) przechodzi"

# ── 21. Powrót do poprzedniej wersji (--kopia, --przywroc) ────────────────────────────────────────────────────────
reset; akt --kopia
{ ma "@@ kopia brak" "$T/out"; }; t "kopia: brak kopii"
touch "$T/dziala"; akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad brak-kopii" "$T/out" && nie "@@ zamknij" "$T/out" && [ -f "$T/dziala" ]; }; t "przywroc bez kopii: brak-kopii, aplikacja działa"
akt --przygotuj; akt --podmien                                           # teraz: nowa zainstalowana, stara w kopiach
NOWA_ZAINST=$(plutil -extract moduleONECommit raw -o - "$APP/Contents/Resources/BUILDINFO.json")
akt --kopia
{ ma "@@ kopia $STARY " "$T/out"; }; t "kopia: najnowsza kopia z innym commitem (stara wersja)"
touch "$T/dziala"; : > "$T/open.log"
akt --przywroc
[ $KOD = 0 ] || tail -8 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ koniec gotowe $STARY" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "przywroc: stara wersja z powrotem"
{ [ "$(wynik restore)" = true ] && [ "$(wynik to)" = "$STARY" ] && [ "$(wynik from)" = "$NOWA_ZAINST" ]; }; t "przywroc: ostatnia.json restore=true, z/do"
{ bash -c "grep -l nowa '$T'/kopie/moduleONE-*.app/Contents/MacOS/moduleONE" >/dev/null; }; t "przywroc: wersja, z której wracamy, też ląduje w kopiach"
{ bash -c "! grep -E '^(CLAUDECODE|CLAUDE_|MO_)' '$T/open.env'"; }; t "przywroc: start w czystym środowisku"
reset; akt --przygotuj; akt --podmien
for k in "$T"/kopie/moduleONE-*.app; do touch "$k/.zly-podpis"; done
touch "$T/dziala"; akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && nie "@@ zamknij" "$T/out" && ma nowa "$APP/Contents/MacOS/moduleONE"; }; t "przywroc: kopia z nieważnym podpisem odrzucona, nic nie zamknięte"
reset; akt --przygotuj; akt --podmien
for k in "$T"/kopie/moduleONE-*.app; do echo "Authority=Obca Tozsamosc" > "$k/.podpis"; done
touch "$T/dziala"; akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && nie "@@ zamknij" "$T/out"; }; t "przywroc: kopia z inną tożsamością odrzucona"

# ── 22. Przygotowana wersja jest już w zainstalowanej ─────────────────────────────────────────────────────────────
reset; touch "$T/dziala"; akt --przygotuj
printf '{"moduleONECommit":"%s"}' "$(git -C "$R" rev-parse --short=12 HEAD)" > "$APP/Contents/Resources/BUILDINFO.json"
akt --podmien
{ [ $KOD = 0 ] && ma "@@ koniec aktualna" "$T/out" && nie "@@ zamknij" "$T/out" && [ ! -e "$G" ] && [ -f "$T/dziala" ]; }; t "podmien, gdy zainstalowana już zawiera gotowy commit: aktualna, gotowa usunięta, bez zamykania"
akt --przygotuj
{ [ $KOD = 0 ] && ma "@@ koniec aktualna" "$T/out" && [ ! -e "$G" ]; }; t "przygotuj przy aktualnej aplikacji: koniec aktualna, bez gotowej"

# ══ Kontrole gotowej paczki: TOCTOU, potwierdzenie z GitHubem, sam gotowa.json ═══════════════════════════
# Atrapa osascript, która W CZASIE czekania na zamknięcie (po „@@ zamknij”) podmienia źródło podmiany i dopiero potem
# „zamyka” aplikację — scenariusz A recenzenta.
podmieniacz() {  # <ścieżka bundla do podmiany> <adhoc|ta-sama>
  cat > "$T/bin/osascript-atak" <<EOF
#!/bin/bash
echo zly-kod > "$1/Contents/MacOS/moduleONE"
[ "$2" = adhoc ] && echo "Signature=adhoc" > "$1/.podpis"
rm -f "$T/dziala"
EOF
  chmod +x "$T/bin/osascript-atak"
}
# ── 23. B1: paczka podmieniona po „@@ zamknij” ────────────────────────────────────────────────────────────────────
for wariant in adhoc ta-sama; do
  reset; akt --przygotuj; touch "$T/dziala"; : > "$T/open.log"
  podmieniacz "$G/moduleONE.app" "$wariant"
  OSA="$T/bin/osascript-atak" akt --podmien
  { [ $KOD = 1 ] && ma "@@ zamknij" "$T/out" && ma "@@ blad weryfikacja" "$T/out" && ma "copy before the swap" "$T/out"; }; t "B1 ($wariant): podmiana po @@ zamknij — odmowa na kopii przed mv"
  { ma stara "$APP/Contents/MacOS/moduleONE" && nie zly-kod "$APP/Contents/MacOS/moduleONE" && ma "Authority=Example" "$APP/.podpis"; }; t "B1 ($wariant): dotychczasowa aplikacja nietknięta"
  { [ "$(grep -c . "$T/open.log")" = 1 ] && [ -z "$(ls -A "$T/apps" | grep -v '^moduleONE.app$')" ]; }; t "B1 ($wariant): stara uruchomiona z powrotem, bez resztek w Aplikacjach"
done
# ten sam atak na --przywroc
reset; akt --przygotuj; akt --podmien                                       # w kopiach: stara wersja
touch "$T/dziala"; : > "$T/open.log"
KOP=$(ls -1d "$T"/kopie/moduleONE-*.app | head -1)
podmieniacz "$KOP" ta-sama
OSA="$T/bin/osascript-atak" akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && ma nowa "$APP/Contents/MacOS/moduleONE"; }; t "B1 --przywroc: kopia zmieniona po sprawdzeniu — odmowa, zainstalowana nietknięta"

# ── 24. M1: potwierdzenie z GitHubem tuż przed podmianą ───────────────────────────────────────────────────────────
reset; touch "$T/dziala"; akt --przygotuj
git -C "$T/stan/repo" remote set-url origin "https://modularos-test.invalid/klemensgc/modular-os.git"
ZDALNE="https://modularos-test.invalid/klemensgc/modular-os.git" akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad potwierdzenie Couldn't confirm this version with GitHub. Try again when you're online." "$T/out"; }; t "M1 bez sieci: odmowa „Couldn't confirm this version with GitHub”"
{ nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && [ -d "$G/moduleONE.app" ]; }; t "M1 bez sieci: nic nie zamknięte, gotowa zostaje na później"
# commit gotowej istnieje tylko w lokalnym klonie (referencja przepisana przez „agenta”) — świeży fetch go nie potwierdza
reset; touch "$T/dziala"; akt --przygotuj
OBCY_C=$(git -C "$T/stan/repo" commit-tree "$(git -C "$T/stan/repo" rev-parse 'HEAD^{tree}')" -p HEAD -m "tylko lokalnie")
git -C "$T/stan/repo" update-ref refs/remotes/origin/main "$OBCY_C"
podloz "$OBCY_C"; akt --podmien
{ [ $KOD = 1 ] && ma "is not on main from GitHub" "$T/out" && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "M1: commit spoza main z GitHuba (podrobiona referencja w klonie) — odrzucony"
{ [ "$(git -C "$T/stan/repo" rev-parse refs/remotes/origin/main)" = "$(git -C "$R" rev-parse main)" ]; }; t "M1: fetch przed podmianą nadpisał podrobioną referencję"
# main na GitHubie cofnięty: gotowy commit już na nim nie leży
reset; touch "$T/dziala"; akt --przygotuj
GLOWA=$(git -C "$R" rev-parse main); git -C "$R" update-ref refs/heads/main "$(git -C "$R" rev-parse "main~2")"
akt --podmien
{ [ $KOD = 1 ] && ma "is not on main from GitHub" "$T/out" && nie "@@ zamknij" "$T/out"; }; t "M1: main na GitHubie cofnięty — gotowa wersja odrzucona"
git -C "$R" update-ref refs/heads/main "$GLOWA"

# ── 25. m3: tylko do przodu ───────────────────────────────────────────────────────────────────────────────────────
reset; touch "$T/dziala"; akt --przygotuj
BOK=$(git -C "$T/stan/repo" commit-tree "$(git -C "$T/stan/repo" rev-parse "$STARY^{tree}")" -p "$STARY" -m "gałąź boczna")
printf '{"moduleONECommit":"%s"}' "${BOK:0:12}" > "$APP/Contents/Resources/BUILDINFO.json"
akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad obca" "$T/out" && nie "@@ zamknij" "$T/out"; }; t "m3: zainstalowana z gałęzi bocznej (spoza main) — podmiana odrzucona jako build deweloperski"

# ── 26. M1 w interfejsie: --sprawdz-gotowa (sam gotowa.json nie daje „ready”) ────────────────────────────────────
reset; akt --przygotuj
akt --sprawdz-gotowa
{ [ $KOD = 0 ] && ma "@@ gotowa ok $(plutil -extract commit raw -o - "$G/gotowa.json")" "$T/out"; }; t "sprawdz-gotowa: zbudowana wersja = ok z commitem"
echo x >> "$G/moduleONE.app/Contents/MacOS/moduleONE"; akt --sprawdz-gotowa
{ ma "@@ gotowa zla tree hash" "$T/out"; }; t "sprawdz-gotowa: zmieniona paczka = zla"
rm -rf "$G"; mkdir -m 700 "$G"; printf '{"commit":"%s","hash":"%s","changes":99}' "$NOWY" "$(printf 'c%.0s' {1..64})" > "$G/gotowa.json"; chmod 600 "$G/gotowa.json"
akt --sprawdz-gotowa
{ ma "@@ gotowa zla" "$T/out" && nie "@@ gotowa ok" "$T/out"; }; t "sprawdz-gotowa: sam gotowa.json (scenariusz C) = zla"
rm -rf "$G"; akt --sprawdz-gotowa
{ ma "@@ gotowa zla missing" "$T/out"; }; t "sprawdz-gotowa: brak katalogu = zla missing"

# ── 27. m4: drugi „Go Back” nie wraca do przodu ───────────────────────────────────────────────────────────────────
reset; akt --przygotuj; akt --podmien; touch "$T/dziala"; akt --przywroc
{ ls "$T"/kopie/moduleONE-*-przed-powrotem.app >/dev/null 2>&1; }; t "m4: wersja, z której wróciliśmy, ma znacznik -przed-powrotem"
akt --kopia
{ ma "@@ kopia brak" "$T/out"; }; t "m4: po powrocie --kopia nie proponuje wersji nowszej (brak starszej kopii)"

# ── 28. Build deweloperski: zainstalowany commit spoza historii śledzonego repo (build z innego repo) ────────────
OBCA=$(printf 'd%.0s' {1..12})                                           # np. commit prywatnego monorepo
reset "$OBCA"; touch "$T/dziala"
akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ stan obca" "$T/out" && nie "@@ stan dostepna" "$T/out"; }; t "dev build: --sprawdz stan obca (bez propozycji aktualizacji)"
akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad obca This is a development build. Updates are off." "$T/out" && [ ! -f "$T/zbuduj.args" ] && [ ! -e "$G" ]; }; t "dev build: --przygotuj odmawia, nic nie zbudowane ani odłożone"
{ [ "$(plutil -extract class raw -o - "$T/stan/przygotowanie.json")" = obca ] && [ -f "$T/dziala" ]; }; t "dev build: stan failed/obca, aplikacja działa"
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad obca" "$T/out" && [ ! -f "$T/zbuduj.args" ] && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "dev build: ręczne --aktualizuj też odmawia"
# gotowa wersja zbudowana wcześniej (np. zanim zainstalowano build deweloperski) nie nadpisze go
reset; akt --przygotuj
printf '{"moduleONECommit":"%s"}' "$OBCA" > "$APP/Contents/Resources/BUILDINFO.json"; touch "$T/dziala"
akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad obca" "$T/out" && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "dev build: --podmien nie nadpisuje go starszą wersją z śledzonego repo"

# ── 29. m-b: main przepisany (force push) — stary commit zostaje w klonie jako obiekt ─────────────────────────────
reset; touch "$T/dziala"; akt --sprawdz                                   # klon z historią, zainstalowany STARY
PRZED_MB=$(git -C "$R" rev-parse main)
NOWA_HIST=$(git -C "$R" commit-tree "$(git -C "$R" rev-parse 'main^{tree}')" -m "Nowa historia (przepisana)")
git -C "$R" update-ref refs/heads/main "$NOWA_HIST"
akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ stan obca" "$T/out" && nie "@@ stan dostepna" "$T/out"; }; t "m-b: przepisany main, stary commit w klonie — stan obca"
akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad obca" "$T/out" && [ ! -f "$T/zbuduj.args" ] && [ ! -e "$G" ]; }; t "m-b: --przygotuj bez budowy (bez cyklu gotowa → pytanie → odmowa)"
git -C "$R" update-ref refs/heads/main "$PRZED_MB"

# ── 30. Strażnik budowy: budowa milczy → zatrzymana, klasa zawieszona, blokada zwolniona ─────────────────────────
zostaly() { pgrep -f "sleep 1717" >/dev/null 2>&1; }
reset; touch "$T/dziala" "$T/budowa-milczy"
START=$SECONDS
MO_UPDATE_BUILD_SILENCE=2 akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad zawieszona The update stopped responding and was cancelled. Your current version is untouched." "$T/out"; }; t "strażnik (cisza): kod 1, klasa i zdanie zawieszona"
{ [ $((SECONDS - START)) -lt 30 ]; }; t "strażnik (cisza): koniec po kilku sekundach, nie po 28 minutach"
{ [ "$(plutil -extract status raw -o - "$T/stan/przygotowanie.json")" = failed ] && [ "$(plutil -extract class raw -o - "$T/stan/przygotowanie.json")" = zawieszona ]; }; t "strażnik (cisza): przygotowanie.json failed/zawieszona"
{ [ ! -d "$T/stan/blokada" ] && ! zostaly; }; t "strażnik (cisza): blokada zwolniona, żaden proces budowy nie został"
{ ma stara "$APP/Contents/MacOS/moduleONE" && [ -f "$T/dziala" ]; }; t "strażnik (cisza): aplikacja nietknięta i działa"
reset; touch "$T/dziala" "$T/budowa-gada"
MO_UPDATE_BUILD_LIMIT=3 akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad zawieszona" "$T/out" && [ "$(wynik class)" = zawieszona ] && nie "@@ zamknij" "$T/out"; }; t "strażnik (limit łączny): budowa, która pisze bez końca, też zatrzymana; bez zamykania"
{ [ ! -d "$T/stan/blokada" ] && ! pgrep -f "$T/bin/zbuduj" >/dev/null 2>&1; }; t "strażnik (limit łączny): blokada zwolniona, budowa nie działa"
reset; touch "$T/dziala" "$T/budowa-liczy"
MO_UPDATE_BUILD_SILENCE=4 akt --przygotuj
{ [ $KOD = 0 ] && ma "@@ koniec przygotowana" "$T/out" && nie "zawieszona" "$T/out"; }; t "strażnik: budowa bez wyjścia, ale z pracą procesora (9 s > 4 s ciszy) nie jest zatrzymana"

# ── 31. Ręczny przebieg przejmuje przygotowanie w tle ─────────────────────────────────────────────────────────────
tlo() {  # drugi przebieg w tle (polecenie w argumentach); PID w $PIERWSZY, wyjście w $T/out-pierwszy
  env MO_UPDATE_SANDBOX_ONLY=1 MO_UPDATE_HOME="$T/stan" MO_UPDATE_APPS_DIR="$T/apps" MO_KOPIE="$T/kopie" \
      MO_UPDATE_REMOTE="file://$R" MO_UPDATE_BUILD="$T/bin/zbuduj" MO_CODESIGN="$T/bin/codesign" MO_UPDATE_OPEN="$T/bin/open" \
      MO_UPDATE_OSASCRIPT="$T/bin/osascript" MO_UPDATE_PGREP="$T/bin/pgrep" MO_SETUP_HOME="$T/setup" \
      MO_UPDATE_WAIT_QUIT=3 MO_UPDATE_WAIT_OSASCRIPT=1 MO_UPDATE_WAIT_LAUNCH=1 "$@" > "$T/out-pierwszy" 2>&1 &
  PIERWSZY=$!
  for _ in $(seq 1 100); do [ -f "$T/zbuduj.args" ] && break; sleep 0.1; done
}
reset; touch "$T/dziala" "$T/budowa-milczy"
tlo /bin/bash "$SKRYPT" --przygotuj --w-tle
rm -f "$T/budowa-milczy" "$T/zbuduj.args"                 # ręczna budowa już nie milczy
akt --aktualizuj
[ $KOD = 0 ] || tail -12 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ przejete w-tle" "$T/out" && ma "@@ koniec gotowe" "$T/out" && nie "zajete" "$T/out"; }; t "przejęcie: ręczna aktualizacja zatrzymuje przygotowanie w tle i kończy się podmianą"
wait $PIERWSZY 2>/dev/null; KOD1=$?
{ [ $KOD1 != 0 ] && ! zostaly; }; t "przejęcie: przebieg w tle zakończony, jego budowa nie została"
{ [ "$(cat "$T/zbuduj.nice")" = 0 ] && ma nowa "$APP/Contents/MacOS/moduleONE"; }; t "przejęcie: ręczna budowa ze zwykłym priorytetem, aplikacja nowa"
{ [ ! -d "$T/stan/blokada" ] && [ ! -f "$T/stan/przygotowanie.json" ]; }; t "przejęcie: blokada zwolniona, stan „preparing” zdjęty"
reset; touch "$T/dziala" "$T/budowa-milczy"
tlo /bin/bash "$SKRYPT" --przygotuj --w-tle
rm -f "$T/budowa-milczy"
rm -f "$T/stan/blokada/rodzaj"                            # blokada starszej wersji skryptu: rodzaj z przygotowanie.json
akt --przygotuj
{ [ $KOD = 0 ] && ma "@@ przejete w-tle" "$T/out" && ma "@@ koniec przygotowana" "$T/out"; }; t "przejęcie: --przygotuj bez --w-tle też przejmuje (blokada bez pliku rodzaj)"
wait $PIERWSZY 2>/dev/null
reset; touch "$T/dziala" "$T/budowa-milczy"
tlo /bin/bash "$SKRYPT" --przygotuj --w-tle
akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ stan dostepna" "$T/out" && nie "@@ stan zajete" "$T/out"; }; t "sprawdzenie w trakcie przygotowania w tle: dostępna (nie zajęte)"
{ zostaly && kill -0 $PIERWSZY 2>/dev/null; }; t "sprawdzenie nie przejmuje przygotowania w tle"
akt --przygotuj --w-tle
{ [ $KOD = 4 ] && ma "@@ blad zajete" "$T/out"; }; t "drugie przygotowanie w tle nie przejmuje pierwszego (kod 4)"
akt --podmien
{ [ $KOD = 4 ] && nie "@@ przejete" "$T/out"; }; t "--podmien nie przejmuje przygotowania w tle (kod 4)"
rm -f "$T/budowa-milczy"; akt --aktualizuj; wait $PIERWSZY 2>/dev/null
{ ! zostaly; }; t "sprzątanie po przypadku: budowa w tle zatrzymana"

# ── 32. Dwa ręczne przebiegi naraz: drugi „zajete” ────────────────────────────────────────────────────────────────
reset; touch "$T/dziala" "$T/budowa-milczy"
tlo env MO_UPDATE_BUILD_SILENCE=4 /bin/bash "$SKRYPT" --aktualizuj
akt --aktualizuj
{ [ $KOD = 4 ] && ma "@@ blad zajete An update is already in progress. Wait for it to finish." "$T/out" && nie "@@ przejete" "$T/out"; }; t "dwa ręczne naraz: drugi kod 4 z nowym zdaniem, bez przejęcia"
{ kill -0 $PIERWSZY 2>/dev/null; }; t "dwa ręczne naraz: pierwszy działa dalej"
wait $PIERWSZY 2>/dev/null
{ ma "@@ blad zawieszona" "$T/out-pierwszy" && ! zostaly; }; t "dwa ręczne naraz: pierwszy (milczący) zatrzymany przez własnego strażnika"

# ── 33. Martwa blokada zdejmowana automatycznie ───────────────────────────────────────────────────────────────────
for rodzaj in w-tle reczny podmiana; do
  reset; touch "$T/dziala"; mkdir -p "$T/stan/blokada"; sleep 0 & MARTWY=$!; wait $MARTWY
  echo $MARTWY > "$T/stan/blokada/pid"; echo $rodzaj > "$T/stan/blokada/rodzaj"
  akt --aktualizuj
  { [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && nie "zajete" "$T/out" && [ ! -d "$T/stan/blokada" ]; }; t "martwa blokada ($rodzaj): zdjęta, aktualizacja przechodzi"
done

# ── 34. Aplikacja ignoruje prośbę o zamknięcie: SIGTERM tylko do PID-u z --pid z tej aplikacji ──────────────────────
printf '%s\n' '#!/bin/bash' '# atrapa działającej aplikacji: ignoruje prośbę o zamknięcie i osascript, kończy się na SIGTERM' \
  'trap '"'"'rm -f "$DZIALA"; exit 0'"'"' TERM' 'while :; do sleep 0.2; done' > "$T/bin/atrapa-aplikacji"
chmod +x "$T/bin/atrapa-aplikacji"
reset; touch "$T/dziala" "$T/nie-zamyka"
DZIALA="$T/dziala" bash -c 'exec -a "$0" /bin/bash "$1"' "$APP/Contents/MacOS/moduleONE" "$T/bin/atrapa-aplikacji" &
ATRAPA=$!
sleep 0.3
akt --aktualizuj --pid $ATRAPA
[ $KOD = 0 ] || tail -12 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "sending SIGTERM to PID $ATRAPA" "$T/out" && ma "@@ koniec gotowe" "$T/out" && ma "to quit" "$T/osascript.log"; }; t "aplikacja ignoruje prośbę: po osascript i limicie SIGTERM do --pid, podmiana przechodzi"
wait $ATRAPA 2>/dev/null
{ ! kill -0 $ATRAPA 2>/dev/null; }; t "aplikacja ignoruje prośbę: proces zakończony sygnałem"
reset; touch "$T/dziala" "$T/nie-zamyka"
sleep 60 & OBCY=$!
akt --aktualizuj --pid $OBCY
{ [ $KOD = 1 ] && ma "@@ blad nie-zamknieta" "$T/out" && nie "SIGTERM" "$T/out" && kill -0 $OBCY 2>/dev/null; }; t "PID spoza aplikacji: bez SIGTERM, nie-zamknieta, proces nietknięty"
{ ma stara "$APP/Contents/MacOS/moduleONE"; }; t "PID spoza aplikacji: nic nie podmienione"
kill $OBCY 2>/dev/null; wait $OBCY 2>/dev/null

# ══ Kanał aktualizacji i przejście z poprzedniej bety: podstawione zdalne repo (lokalne repo bare) ═════════════
ZK="$T/zdalne"; mkdir -p "$ZK/demo"
SILNIK="$ROOT/enabler/bin/modularos-setup"
nowe_repo() {  # <katalog>: aplikacja-atrapa poprzedniej bety (wersja, numer, wtyczka), jeden commit
  mkdir -p "$1/apps/macos" "$1/core/plugin"; git -C "$1" init -q -b main
  echo 1.0.0-beta.4 > "$1/apps/macos/VERSION"; echo 4 > "$1/apps/macos/BUILDNUMBER"
  echo 'console.log("v1 1.0.0+noc.2026-11-16.aaaaaaa")' > "$1/core/plugin/main.js"; echo 'a{}' > "$1/core/plugin/styles.css"
  git -C "$1" add -A && git -C "$1" commit -qm "Poprzednia beta"
}
zmiana_w() {  # <repo bare> <gałąź> <tytuł> [<gałąź źródłowa>]: nowy commit wypchnięty na gałąź; wypisuje pełne SHA
  local w="$T/praca"; rm -rf "$w"
  git clone -q "$1" "$w" 2>/dev/null
  if git -C "$w" rev-parse -q --verify "refs/remotes/origin/$2" >/dev/null; then git -C "$w" checkout -q -B "$2" "origin/$2"
  else git -C "$w" checkout -q -b "$2" "origin/${4:-main}"; fi
  echo "$3" >> "$w/zmiany.txt"; git -C "$w" add -A && git -C "$w" commit -qm "$3" && git -C "$w" push -q origin "$2" 2>/dev/null
  git -C "$w" rev-parse HEAD; rm -rf "$w"
}
kanal() {  # polecenie channel instalatora w piaskownicy; pisze ten sam plik konfiguracji, który czyta aktualizator
  mkdir -p "$T/dom" "$T/korzen"
  env -i HOME="$T/dom" PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 MO_SETUP_SANDBOX_ONLY=1 \
      MO_SETUP_ROOT="$T/korzen" MO_SETUP_HOME="$T/setup" /bin/bash "$SILNIK" channel "$@" > "$T/kanal.out" 2>&1
}
zainstalowany() { plutil -extract moduleONECommit raw -o - "$APP/Contents/Resources/BUILDINFO.json" 2>/dev/null; }
nowe_repo "$T/zrodlo"
BETA=$(git -C "$T/zrodlo" rev-parse HEAD); BETA12=${BETA:0:12}
git clone -q --bare "$T/zrodlo" "$ZK/demo/modularos.git"
git clone -q --bare "$T/zrodlo" "$ZK/demo/kandydat.git"
konfig_bazy() { printf 'config:repo\tdemo/modularos\n' > "$T/setup/state.tsv"; }   # repo instalatora

# ── 35. Kanał aktualizacji z konfiguracji instalatora ─────────────────────────────────────────────────────────────
DOM=$(sed -n 's/^DOMYSLNE_REPO="\(.*\)"$/\1/p' "$SKRYPT")
mkdir -p "$ZK/${DOM%/*}"; git clone -q --bare "$T/zrodlo" "$ZK/$DOM.git"
reset "$BETA12"
ZDALNE_KAT="file://$ZK" akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ repo $DOM" "$T/out" && ma "@@ galaz main" "$T/out" && ma "@@ stan aktualna" "$T/out"; }; t "bez konfiguracji: domyślne repo aplikacji i gałąź main, jak dotąd"
NOWA_BAZA=$(zmiana_w "$ZK/demo/modularos.git" main "Nowa wersja w repo instalatora")
KAND=$(zmiana_w "$ZK/demo/kandydat.git" main "Kandydat 1")
reset "$BETA12"; konfig_bazy
ZDALNE_KAT="file://$ZK" akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ repo demo/modularos" "$T/out" && ma "@@ galaz main" "$T/out" && ma "@@ main $NOWA_BAZA" "$T/out" && ma "@@ stan dostepna" "$T/out"; }; t "kanał domyślny: repo instalatora (config repo), gałąź main"
{ [ "$(git -C "$T/stan/repo" remote get-url origin)" = "file://$ZK/demo/modularos.git" ] && [ ! -e "$T/stan/kanal" ]; }; t "kanał domyślny: klon w <stan>/repo jak dotąd"
REFS_PRZED=$(git -C "$T/stan/repo" for-each-ref --format='%(refname) %(objectname)')
STAN_PRZED=$(cd "$T/stan" && find . | LC_ALL=C sort)
kanal set demo/kandydat; KK=$?
{ [ $KK = 0 ] && ma "Updates now come from demo/kandydat, branch main." "$T/kanal.out" && ma "Nothing was downloaded." "$T/kanal.out"; }; t "channel set: kod 0, mówi, skąd teraz i że nic nie pobrał"
{ [ "$(cd "$T/stan" && find . | LC_ALL=C sort)" = "$STAN_PRZED" ]; }; t "channel set: stan aktualizatora nietknięty (bez klonu, bez pobierania)"
{ ma "$(printf 'config:update.repo\tdemo/kandydat')" "$T/setup/state.tsv" && ma "$(printf 'config:repo\tdemo/modularos')" "$T/setup/state.tsv"; }; t "channel set: kanał w konfiguracji instalatora, repo instalatora zostaje"
ZDALNE_KAT="file://$ZK" akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ repo demo/kandydat" "$T/out" && ma "@@ main $KAND" "$T/out" && nie "@@ main $NOWA_BAZA" "$T/out" && ma "@@ stan dostepna" "$T/out"; }; t "kanał kandydata: --sprawdz pyta repo kandydata, nie domyślne"
{ [ "$(git -C "$T/stan/kanal/demo/kandydat" remote get-url origin)" = "file://$ZK/demo/kandydat.git" ]; }; t "kanał kandydata: własny klon w <stan>/kanal/demo/kandydat"
{ [ "$(git -C "$T/stan/repo" remote get-url origin)" = "file://$ZK/demo/modularos.git" ] \
  && [ "$(git -C "$T/stan/repo" for-each-ref --format='%(refname) %(objectname)')" = "$REFS_PRZED" ]; }; t "kanał kandydata: klon domyślny nietknięty (bez przepinania)"
touch "$T/dziala"
ZDALNE_KAT="file://$ZK" akt --aktualizuj
[ $KOD = 0 ] || tail -8 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ koniec gotowe ${KAND:0:12}" "$T/out" && [ "$(zainstalowany)" = "${KAND:0:12}" ]; }; t "kanał kandydata: aktualizacja instaluje czubek repo kandydata"
{ ma "repo: demo/kandydat (branch main)" "$T/out" && ! git -C "$ZK/demo/modularos.git" cat-file -e "$KAND^{commit}" 2>/dev/null; }; t "kanał kandydata: commit pochodzi z kandydata (repo domyślne go nie ma)"
RC=$(zmiana_w "$ZK/demo/kandydat.git" rc "Kandydat 2 na gałęzi rc")
kanal set demo/kandydat rc
ZDALNE_KAT="file://$ZK" akt --sprawdz
{ ma "@@ galaz rc" "$T/out" && ma "@@ main $RC" "$T/out" && ma "@@ zmian 1" "$T/out"; }; t "kanał z gałęzią: --sprawdz śledzi gałąź rc"
touch "$T/dziala"; ZDALNE_KAT="file://$ZK" akt --aktualizuj
{ [ $KOD = 0 ] && ma "@@ koniec gotowe ${RC:0:12}" "$T/out" && [ "$(zainstalowany)" = "${RC:0:12}" ]; }; t "kanał z gałęzią: aktualizacja do czubka rc"
# wersja przygotowana w jednym kanale nie zostaje podmieniona po przełączeniu na inny
zmiana_w "$ZK/demo/kandydat.git" rc "Kandydat 3" >/dev/null
ZDALNE_KAT="file://$ZK" akt --przygotuj --w-tle
{ [ $KOD = 0 ] && [ "$(plutil -extract repo raw -o - "$G/gotowa.json")" = demo/kandydat ] && [ "$(plutil -extract branch raw -o - "$G/gotowa.json")" = rc ]; }; t "gotowa.json pamięta kanał (repo i gałąź)"
kanal set demo/kandydat
ZDALNE_KAT="file://$ZK" akt --sprawdz-gotowa
{ ma "@@ gotowa zla prepared from another update channel" "$T/out"; }; t "sprawdz-gotowa po zmianie kanału: zla"
touch "$T/dziala"; ZDALNE_KAT="file://$ZK" akt --podmien
{ [ $KOD = 1 ] && ma "@@ blad brak-gotowej" "$T/out" && nie "@@ zamknij" "$T/out" && [ ! -e "$G" ] && [ "$(zainstalowany)" = "${RC:0:12}" ]; }; t "podmien po zmianie kanału: brak-gotowej, gotowa usunięta, aplikacja nietknięta"
kanal reset; KK=$?
ZDALNE_KAT="file://$ZK" akt --sprawdz
{ [ $KK = 0 ] && ma "@@ repo demo/modularos" "$T/out" && ma "@@ galaz main" "$T/out" && ma "@@ stan obca" "$T/out" && nie "@@ stan dostepna" "$T/out"; }; t "channel reset: znów repo instalatora; wersja kandydata spoza jego historii = build deweloperski, bez propozycji"
{ [ "$(git -C "$T/stan/repo" remote get-url origin)" = "file://$ZK/demo/modularos.git" ]; }; t "channel reset: klon domyślny nadal wskazuje repo instalatora"
# zła albo nieistniejąca gałąź w konfiguracji
reset "$BETA12"; konfig_bazy; printf 'config:update.branch\t-zla\n' >> "$T/setup/state.tsv"
ZDALNE_KAT="file://$ZK" akt --sprawdz
{ ma "@@ stan blad" "$T/out" && ma "@@ blad galaz" "$T/out" && [ ! -d "$T/stan/repo" ]; }; t "zła nazwa gałęzi w konfiguracji: błąd galaz, nic nie pobrane"
ZDALNE_KAT="file://$ZK" akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad galaz" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "zła nazwa gałęzi: --aktualizuj odmawia bez budowy"
reset "$BETA12"; konfig_bazy; printf 'config:update.branch\tnie-ma\n' >> "$T/setup/state.tsv"
ZDALNE_KAT="file://$ZK" akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ stan blad" "$T/out" && ma "@@ blad brak-galezi" "$T/out"; }; t "gałąź, której nie ma w repo: --sprawdz mówi brak-galezi"
touch "$T/dziala"; ZDALNE_KAT="file://$ZK" akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad brak-galezi" "$T/out" && [ ! -f "$T/zbuduj.args" ] && [ -f "$T/dziala" ]; }; t "gałąź, której nie ma w repo: przygotowanie odmawia, aplikacja działa"

# ── 36. Poprzednia beta → nowa wersja → nieudana budowa → powrót ─────────────────────────────────────────────────
# Pierwszą aktualizację z poprzedniej bety robi aktualizator zapisany w TEJ becie (aplikacja uruchamia własną kopię).
# Jego treść bierzemy z historii repo: commit poprzedniego wydania z rejestru wydań (trzecia kolumna, ostatni wiersz
# eksportu; wiersz bazowy przejęcia repo wtyczki, opis „przejęcie…” w siódmej kolumnie, nie jest wydaniem aplikacji).
# Bez tego pliku albo commitu przejścia z poprzedniej bety nie da się sprawdzić: przypadek mówi to wprost w wyniku
# i biegnie na bieżącym aktualizatorze (kroki nieudanej budowy i powrotu dalej coś sprawdzają).
POPRZEDNI="$T/aktualizuj-poprzednia-beta.sh"
ZR_BETY=$(awk -F'\t' '!/^#/ && NF >= 4 && $7 !~ /^przej/ { c = $3 } END { print c }' "$ROOT/scripts/publikacja/rejestr-eksportow.tsv" 2>/dev/null)
if [ -n "$ZR_BETY" ] && git -C "$ROOT" show "$ZR_BETY:scripts/aktualizuj.sh" > "$POPRZEDNI" 2>/dev/null && [ -s "$POPRZEDNI" ]; then
  SKAD=" (aktualizator poprzedniej bety)"; JAK="poprzednia beta"; KTO="poprzednią betę"
else
  cp "$SKRYPT" "$POPRZEDNI"; SKAD=""; JAK="bieżący aktualizator"; KTO="bieżący aktualizator"
  echo "info  36: brak commitu poprzedniego wydania w repo, więc przejście z aktualizatora poprzedniej bety NIE jest sprawdzane; kroki niżej biegną na bieżącym aktualizatorze"
fi
git clone -q --bare "$T/zrodlo" "$ZK/demo/beta.git"
N1=$(zmiana_w "$ZK/demo/beta.git" main "Nowa wersja po becie")
reset "$BETA12"; printf 'config:repo\tdemo/beta\n' > "$T/setup/state.tsv"; touch "$T/dziala"
SKRYPT_AKT="$POPRZEDNI" ZDALNE="file://$ZK/demo/beta.git" akt --przygotuj --w-tle
[ $KOD = 0 ] || tail -8 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ koniec przygotowana ${N1:0:12}" "$T/out"; }; t "$JAK: przygotowanie nowej wersji w tle$SKAD"
SKRYPT_AKT="$POPRZEDNI" ZDALNE="file://$ZK/demo/beta.git" akt --podmien
{ [ $KOD = 0 ] && ma "@@ koniec gotowe ${N1:0:12}" "$T/out" && [ "$(zainstalowany)" = "${N1:0:12}" ] && ma nowa "$APP/Contents/MacOS/moduleONE"; }; t "$JAK → nowa wersja: podmiana przechodzi$SKAD"
{ ls "$T/kopie"/moduleONE-*.app >/dev/null 2>&1 && [ "$(wynik status)" = ok ] && [ "$(wynik from)" = "$BETA12" ]; }; t "$JAK → nowa wersja: kopia bety w katalogu kopii, ostatnia.json ok"
ZDALNE="file://$ZK/demo/beta.git" akt --sprawdz
{ [ $KOD = 0 ] && ma "@@ stan aktualna" "$T/out" && nie "klon-obcy" "$T/out"; }; t "nowy aktualizator przejmuje klon i stan zostawione przez $KTO"
N2=$(zmiana_w "$ZK/demo/beta.git" main "Wersja, której budowa pada")
touch "$T/budowa-pada" "$T/dziala"
ZDALNE="file://$ZK/demo/beta.git" akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad budowa" "$T/out" && [ "$(plutil -extract class raw -o - "$T/stan/przygotowanie.json")" = budowa ] && [ ! -e "$G" ]; }; t "nieudana budowa w tle: klasa budowa, nic nie odłożone"
ZDALNE="file://$ZK/demo/beta.git" akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad budowa" "$T/out" && nie "@@ zamknij" "$T/out" && [ "$(zainstalowany)" = "${N1:0:12}" ] && [ -f "$T/dziala" ]; }; t "nieudana budowa: nowa wersja nietknięta i nie zamknięta"
{ [ "$(wynik status)" = failed ] && [ "$(wynik class)" = budowa ] && [ ! -d "$T/stan/blokada" ] && [ ! -e "$G.nowa" ] \
  && [ -z "$(ls -A "$T/apps" | grep -v '^moduleONE.app$')" ]; }; t "nieudana budowa: ostatnia.json failed, blokada zwolniona, bez resztek"
ZDALNE="file://$ZK/demo/beta.git" akt --kopia
{ ma "@@ kopia $BETA12 " "$T/out"; }; t "powrót: kopia poprzedniej bety jest do wzięcia"
: > "$T/open.log"; ZDALNE="file://$ZK/demo/beta.git" akt --przywroc
{ [ $KOD = 0 ] && [ "$(zainstalowany)" = "$BETA12" ] && ma stara "$APP/Contents/MacOS/moduleONE" && [ "$(wynik restore)" = true ]; }; t "powrót po nieudanej budowie: poprzednia beta z powrotem, restore=true"
rm -f "$T/budowa-pada"; touch "$T/dziala"
ZDALNE="file://$ZK/demo/beta.git" akt --aktualizuj
{ [ $KOD = 0 ] && ma "@@ koniec gotowe ${N2:0:12}" "$T/out" && [ "$(zainstalowany)" = "${N2:0:12}" ] && [ "$(wynik from)" = "$BETA12" ]; }; t "po powrocie: naprawiona wersja instaluje się z poprzedniej bety (ten sam klon)"

# ── 37. Zawieszony git: limit czasu zatrzymuje całe drzewo (git i jego git-remote-https), blokada wolna ───────────────
# Atrapa gita przy ls-remote, clone i fetch uruchamia dziecko (jak git-remote-https), które wisi 30 s; reszta poleceń
# idzie do prawdziwego gita. Limity gita w piaskownicy przycięte do 2 s.
GW="$T/git-wisi"; mkdir -p "$GW"
GIT_PRAWDZIWY=$(command -v git)
printf '#!/bin/bash\nsleep 30\n' > "$GW/remote-https-atrapa"
printf '#!/bin/bash\nfor a in "$@"; do case "$a" in ls-remote|clone|fetch) "%s/remote-https-atrapa"; exit 0 ;; esac; done\nexec "%s" "$@"\n' \
  "$GW" "$GIT_PRAWDZIWY" > "$GW/git"
chmod +x "$GW/git" "$GW/remote-https-atrapa"
zostalo_wiszacych() { ps -axo command= | grep -F "$GW/remote-https-atrapa" | grep -vc grep; }
reset
p0=$SECONDS; GIT_AKT="$GW/git" LIMIT_MAX=2 akt --sprawdz; czas=$((SECONDS - p0))
{ [ $czas -lt 12 ] && ma "@@ stan offline" "$T/out"; }; t "zawieszony git, --sprawdz: powrót w limicie (${czas} s), nie po 30 s"
{ [ "$(zostalo_wiszacych)" = 0 ]; }; t "zawieszony git, --sprawdz: żaden proces gita nie został"
reset; touch "$T/dziala"
p0=$SECONDS; GIT_AKT="$GW/git" LIMIT_MAX=2 akt --aktualizuj; czas=$((SECONDS - p0))
{ [ $czas -lt 12 ] && [ $KOD = 1 ] && ma "@@ blad offline" "$T/out"; }; t "zawieszony git przy klonie: powrót w limicie (${czas} s), klasa offline"
{ [ ! -d "$T/stan/blokada" ] && [ "$(zostalo_wiszacych)" = 0 ] && ma stara "$APP/Contents/MacOS/moduleONE" && [ -f "$T/dziala" ] && [ ! -e "$T/stan/repo.nowy" ]; }; t "zawieszony git przy klonie: blokada zwolniona, bez procesów i resztek klonu, aplikacja nietknięta"
akt --aktualizuj
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out"; }; t "po zawieszonym klonie: następny przebieg klonuje i aktualizuje"
nowy_commit "Zmiana po zawieszonym gicie"; touch "$T/dziala"
p0=$SECONDS; GIT_AKT="$GW/git" LIMIT_MAX=2 akt --aktualizuj; czas=$((SECONDS - p0))
{ [ $czas -lt 12 ] && [ $KOD = 1 ] && ma "@@ blad offline" "$T/out" && [ ! -d "$T/stan/blokada" ] && [ "$(zostalo_wiszacych)" = 0 ]; }; t "zawieszony git przy fetch: powrót w limicie (${czas} s), blokada zwolniona"
akt --aktualizuj
{ [ $KOD = 0 ] && ma "@@ koniec gotowe $(git -C "$R" rev-parse --short=12 HEAD)" "$T/out"; }; t "po zawieszonym fetch: ten sam klon, następny przebieg aktualizuje"

# ── 38. Cancel z identyfikatorem przebiegu: znacznik zapisany, zanim skrypt ruszył, działa; cudzy jest resztką ──────
# Aplikacja zapisuje identyfikator swojego przebiegu w <stan>/anuluj i podaje go w --przebieg. Klik „Cancel Update”
# tuż po „Update and Restart” bywa wcześniejszy niż start skryptu: ten znacznik nie może zginąć przy starcie.
nowy_commit "Zmiana do anulowania"
reset; touch "$T/dziala"; mkdir -p "$T/stan"; printf 'przebieg-7\n' > "$T/stan/anuluj"
akt --aktualizuj --przebieg przebieg-7
{ [ $KOD = 1 ] && ma "@@ blad anulowano" "$T/out" && nie "@@ zamknij" "$T/out" && nie "@@ etap podmieniam" "$T/out"; }; t "cancel przed startem skryptu: anulowano, bez zamykania i podmiany"
{ ma stara "$APP/Contents/MacOS/moduleONE" && [ ! -f "$T/zbuduj.args" ] && [ ! -f "$T/open.log" ] && [ -f "$T/dziala" ] && [ ! -d "$T/stan/blokada" ]; }; t "cancel przed startem skryptu: aplikacja nietknięta, bez budowy, blokada zwolniona"
{ [ "$(wynik status)" = failed ] && [ "$(wynik class)" = anulowano ]; }; t "cancel przed startem skryptu: ostatnia.json failed/anulowano"
reset; touch "$T/dziala"; mkdir -p "$T/stan"; printf 'przebieg-6\n' > "$T/stan/anuluj"
akt --aktualizuj --przebieg przebieg-7
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && [ ! -e "$T/stan/anuluj" ]; }; t "znacznik wcześniejszego przebiegu: usunięty, aktualizacja przechodzi"
reset; touch "$T/dziala" "$T/budowa-wolna"
( sleep 1; printf 'przebieg-8\n' > "$T/stan/anuluj" ) &
akt --aktualizuj --przebieg przebieg-8
wait
{ [ $KOD = 1 ] && ma "@@ blad anulowano" "$T/out" && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "cancel w trakcie budowy: anulowano przed zamknięciem"
reset; touch "$T/dziala" "$T/budowa-wolna"
( sleep 1; printf 'przebieg-inny\n' > "$T/stan/anuluj" ) &
akt --aktualizuj --przebieg przebieg-9
wait
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out"; }; t "znacznik z cudzym identyfikatorem w trakcie: nie zatrzymuje tego przebiegu"
akt --aktualizuj --przebieg 'zly id'
{ [ $KOD = 2 ]; }; t "--przebieg: zły identyfikator = kod 2"

# ── 39. Sygnał w czasie zamykania i podmiany (wylogowanie, zamknięcie systemu, zatrzymanie przebiegu) ──────────────
# Przebieg w tle, SIGTERM w wybranym miejscu. Przed podmianą: anulowano; w trakcie: stara wersja wraca na miejsce;
# nowa wersja, która już działa, zostaje. Nigdy ukryta kopia w katalogu Aplikacji.
akt_w_tle() {  # jak akt, ale w tle i z dłuższym czekaniem na start nowej wersji; PID w $P
  env MO_UPDATE_SANDBOX_ONLY=1 MO_UPDATE_HOME="$T/stan" MO_UPDATE_APPS_DIR="$T/apps" MO_KOPIE="$T/kopie" \
      MO_UPDATE_REMOTE="file://$R" MO_UPDATE_BUILD="$T/bin/zbuduj" MO_CODESIGN="$T/bin/codesign" \
      MO_UPDATE_OPEN="$T/bin/open" MO_UPDATE_OSASCRIPT="$T/bin/osascript" MO_UPDATE_PGREP="$T/bin/pgrep" \
      MO_UPDATE_WAIT_QUIT=3 MO_UPDATE_WAIT_OSASCRIPT=1 MO_UPDATE_WAIT_LAUNCH=20 MO_SETUP_HOME="$T/setup" \
      /bin/bash "$SKRYPT" --aktualizuj > "$T/out" 2>&1 &
  P=$!
}
czekaj_na() { local i; for i in $(seq 1 240); do eval "$1" && return 0; sleep 0.05; done; return 1; }
ukryte() { ls -A "$T/apps" | grep -v '^moduleONE.app$'; }
nowy_commit "Zmiana do przerwania"
# a) nowa wersja jeszcze nie wstała (etap 7)
reset; touch "$T/dziala" "$T/nie-wstaje"
akt_w_tle; czekaj_na 'grep -q "@@ etap uruchamiam" "$T/out" 2>/dev/null && [ -f "$T/open.log" ]'
kill -TERM "$P" 2>/dev/null; wait "$P"; KOD=$?; rm -f "$T/nie-wstaje"
{ [ $KOD = 1 ] && ma "@@ blad podmiana" "$T/out" && ma "stopped by a signal" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "SIGTERM przed startem nowej: stara wersja z powrotem na miejscu"
{ [ -z "$(ukryte)" ] && [ "$(wynik status)" = failed ] && [ "$(wynik class)" = podmiana ]; }; t "SIGTERM przed startem nowej: bez ukrytej kopii, ostatnia.json failed/podmiana"
{ [ "$(tail -1 "$T/open.log")" = "$APP" ] && [ "$(grep -c . "$T/open.log")" = 2 ] && [ ! -d "$T/stan/blokada" ]; }; t "SIGTERM przed startem nowej: stara uruchomiona ponownie, blokada zwolniona"
# b) stara jeszcze się nie zamknęła
reset; touch "$T/dziala" "$T/nie-zamyka"
akt_w_tle; czekaj_na 'grep -q "@@ zamknij" "$T/out" 2>/dev/null'; sleep 0.3
kill -TERM "$P" 2>/dev/null; wait "$P"; KOD=$?
{ [ $KOD = 1 ] && ma "@@ blad anulowano" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE" && [ ! -f "$T/open.log" ] && [ -z "$(ukryte)" ]; }; t "SIGTERM przy zamykaniu: anulowano, nic nie podmienione ani nie otwierane"
# c) kopia nowej wersji obok aplikacji w trakcie sprawdzania
reset; touch "$T/dziala" "$T/codesign-wolny"
akt_w_tle; czekaj_na 'ls -d "$T"/apps/.moduleONE-nowa-* >/dev/null 2>&1'
kill -TERM "$P" 2>/dev/null; wait "$P"; KOD=$?
{ [ $KOD = 1 ] && ma "@@ blad anulowano" "$T/out" && [ -z "$(ukryte)" ] && ma stara "$APP/Contents/MacOS/moduleONE"; }; t "SIGTERM przy kopii nowej wersji: katalog .moduleONE-nowa sprzątnięty, stara na miejscu"
{ [ "$(tail -1 "$T/open.log")" = "$APP" ] && [ "$(wynik class)" = anulowano ]; }; t "SIGTERM przy kopii nowej wersji: zamknięta stara uruchomiona ponownie"
# d) nowa wersja już działa: nie wolno jej cofać spod spodu
reset; touch "$T/wstaje-po-1s"; touch "$T/dziala"
akt_w_tle; czekaj_na '[ -f "$T/open.log" ]'; rm -f "$T/dziala"; czekaj_na '[ -f "$T/dziala" ]'
kill -TERM "$P" 2>/dev/null; wait "$P"; KOD=$?
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && ma nowa "$APP/Contents/MacOS/moduleONE" && [ -z "$(ukryte)" ]; }; t "SIGTERM, gdy nowa już działa: nowa zostaje, bez ukrytej kopii"
{ [ "$(wynik status)" = ok ] && [ "$(grep -c . "$T/open.log")" = 1 ]; }; t "SIGTERM, gdy nowa już działa: ostatnia.json ok, stara nie otwierana"
# e) sygnał tuż po `open`, zanim proces nowej wersji jest widoczny (wstaje po 1 s): druga szansa, nowa zostaje
reset; touch "$T/wstaje-po-1s"; touch "$T/dziala"
akt_w_tle; czekaj_na '[ -f "$T/open.log" ]'; rm -f "$T/dziala"
kill -TERM "$P" 2>/dev/null; wait "$P"; KOD=$?
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && ma nowa "$APP/Contents/MacOS/moduleONE" && [ -z "$(ukryte)" ]; }; t "SIGTERM tuż po open, nowa wstaje po 1 s: nowa zostaje, bez ukrytej kopii"
{ [ "$(wynik status)" = ok ] && [ "$(grep -c . "$T/open.log")" = 1 ]; }; t "SIGTERM tuż po open, nowa wstaje po 1 s: ostatnia.json ok, stara nie otwierana"

# ── 13. Raport o wyniku: jeden wiersz w kolejce usługi, bez sieci ────────────────────────────────────────────────────
TK="$T/raporty"; Q="$TK/outbox.jsonl"
wiersze() { [ -f "$Q" ] && grep -c . "$Q" | tr -d ' ' || echo 0; }
plist_wersji() { printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>' "$1" > "$APP/Contents/Info.plist"; }
rm -rf "$TK"; reset; touch "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 0 ] && [ ! -e "$TK" ]; }; t "raport: bez katalogu raportów nic nie powstaje"
mkdir -m 700 "$TK"; reset; plist_wersji 1.0.0-beta.4; touch "$T/dziala"; mkdir -p "$T/KANAREK-LOG-x4"
TEL_AKT="$TK" akt --aktualizuj --log "$T/KANAREK-LOG-x4/aktualizacja.log"
{ [ $KOD = 0 ] && [ "$(wiersze)" = 1 ]; }; t "raport: udana aktualizacja = jeden wiersz"
{ ma '{"v":1,"src":"updater","event":"update_finished","timestamp":"' "$Q" && ma '"result":"ok"' "$Q" && nie failure_class "$Q"; }; t "raport: update_finished, wynik ok, bez klasy"
{ ma '"from_version":"1.0.0-beta.4"' "$Q" && ma '"to_version":"1.0.0"' "$Q" && ma '"duration":"lt_' "$Q"; }; t "raport: wersje przed i po, przedział czasu"
{ nie KANAREK "$Q" && nie / "$Q" && nie "$NOWY" "$Q" && nie "${STARY}" "$Q"; }; t "raport: bez ścieżki logu, ścieżek i commitów"
{ [ "$(stat -f '%Lp' "$Q")" = 600 ]; }; t "raport: kolejka 0600"
cp "$Q" "$T/raporty-zebrane.jsonl"
rm -f "$Q"; reset; touch "$T/budowa-pada" "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 1 ] && [ "$(wiersze)" = 1 ] && ma '"result":"failed"' "$Q" && ma '"failure_class":"budowa"' "$Q"; }; t "raport: nieudana budowa = failed, klasa budowa"
cat "$Q" >> "$T/raporty-zebrane.jsonl"
rm -f "$Q"; reset; touch "$T/budowa-sdk" "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 1 ] && [ "$(wiersze)" = 1 ] && ma '"result":"failed"' "$Q" && ma '"failure_class":"sdk"' "$Q" && nie "Xcode" "$Q"; }; t "raport: SDK nie do użycia = failed, klasa sdk, bez zdania"
cat "$Q" >> "$T/raporty-zebrane.jsonl"
rm -f "$Q"; reset; touch "$T/dziala" "$T/nie-wstaje"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 1 ] && ma '"result":"rolled_back"' "$Q" && ma '"failure_class":"start"' "$Q"; }; t "raport: nowa nie wstała, powrót = rolled_back, klasa start"
cat "$Q" >> "$T/raporty-zebrane.jsonl"
rm -f "$Q" "$T/nie-wstaje"; reset; touch "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj --na-sucho
{ [ "$(wiersze)" = 0 ]; }; t "raport: na sucho bez wiersza"
TEL_AKT="$TK" akt --sprawdz
{ [ "$(wiersze)" = 0 ]; }; t "raport: --sprawdz bez wiersza"
for wyl in plik stan DO_NOT_TRACK=1 MO_TELEMETRY=off MODULAROS_TELEMETRY_DISABLED=1; do
  rm -f "$Q" "$TK/disabled" "$TK/state.json"; reset; touch "$T/dziala"
  case $wyl in
    plik) : > "$TK/disabled"; TEL_AKT="$TK" akt --aktualizuj ;;
    stan) printf '{"enabled":false,"noticeShown":"installer","noticeVersion":1}\n' > "$TK/state.json"; TEL_AKT="$TK" akt --aktualizuj ;;
    *) export "$wyl"; TEL_AKT="$TK" akt --aktualizuj; unset "${wyl%%=*}" ;;
  esac
  { [ $KOD = 0 ] && [ "$(wiersze)" = 0 ]; }; t "raport: wyłączone ($wyl) = zero wierszy"
done
rm -f "$TK/disabled" "$TK/state.json"
# Pliki raportów jako potoki nazwane: aktualizacja nie wisi. Po 60 s potok jest zwalniany (otwarcie do odczytu
# i zapisu), żeby przebieg się skończył, a test był czerwony. Wynik: WISI, kod przebiegu w KOD.
akt_z_potokiem() { # potok argumenty…
  local ff=$1 pp i=0; shift
  ( TEL_AKT="$TK" akt "$@"; echo "$KOD" > "$T/kod-potok" ) & pp=$!
  while kill -0 $pp 2>/dev/null && [ $i -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
  WISI=0
  if kill -0 $pp 2>/dev/null; then
    WISI=1
    while kill -0 $pp 2>/dev/null; do if [ -p "$ff" ]; then exec 9<> "$ff"; exec 9>&-; fi; sleep 0.2; done
  fi
  wait $pp; KOD=$(cat "$T/kod-potok")
}
rm -f "$Q"; reset; touch "$T/dziala"; mkfifo "$TK/state.json"
akt_z_potokiem "$TK/state.json" --aktualizuj
{ [ $WISI = 0 ] && [ "$KOD" = 0 ] && [ "$(wiersze)" = 1 ]; }; t "raport: plik stanu jako potok nazwany = bez zawieszenia, jeden wiersz"
rm -f "$Q" "$TK/state.json"; reset; touch "$T/dziala"; mkfifo "$Q"
akt_z_potokiem "$Q" --aktualizuj
{ [ $WISI = 0 ] && [ "$KOD" = 0 ] && [ -p "$Q" ]; }; t "raport: kolejka jako potok nazwany = bez zawieszenia, nic nie zapisane"
rm -f "$Q"
# Plik stanu czytany tylko do 4 KB: dalej nic nie jest czytane (duży plik nie jest czytany w całości).
reset; touch "$T/dziala"
{ printf '%5000s' ''; printf '{"enabled":false}\n'; } > "$TK/state.json"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 0 ] && [ "$(wiersze)" = 1 ]; }; t "raport: plik stanu czytany tylko do 4 KB"
printf '{"enabled":false}\n%5000s\n' '' > "$TK/state.json"; rm -f "$Q"; reset; touch "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 0 ] && [ "$(wiersze)" = 0 ]; }; t "raport: „enabled: false” na początku dużego pliku stanu nadal wyłącza"
rm -f "$Q" "$TK/state.json"
ln -s "$T/gdzie-indziej.jsonl" "$Q"; reset; touch "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 0 ] && [ ! -e "$T/gdzie-indziej.jsonl" ]; }; t "raport: kolejka podmieniona dowiązaniem = nic nie zapisane"
rm -f "$Q"
# Plik blokady jako wiszące dowiązanie wyłącza tak samo jak zwykły plik.
ln -s "$T/cel-blokady" "$TK/disabled"; reset; touch "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 0 ] && [ "$(wiersze)" = 0 ] && [ -L "$TK/disabled" ] && [ ! -e "$T/cel-blokady" ]; }; t "raport: plik blokady jako wiszące dowiązanie = zero wierszy"
rm -f "$TK/disabled"
# Katalog raportów jako dowiązanie do innego katalogu: nieużywany.
mkdir -m 700 "$T/inny-katalog-raportow"; ln -s "$T/inny-katalog-raportow" "$T/raporty-dowiazanie"; reset; touch "$T/dziala"
TEL_AKT="$T/raporty-dowiazanie" akt --aktualizuj
{ [ $KOD = 0 ] && [ -z "$(ls -A "$T/inny-katalog-raportow")" ]; }; t "raport: katalog raportów jako dowiązanie = zero wierszy w celu dowiązania"
rm -f "$T/raporty-dowiazanie"
# Katalog raportów spoza piaskownicy przy MO_UPDATE_SANDBOX_ONLY=1: odmowa przed czymkolwiek.
reset; touch "$T/dziala"
TEL_AKT="$POZA_TMP/mo-raporty-poza-piaskownica" akt --aktualizuj
{ [ $KOD = 2 ] && ma "MO_UPDATE_TEL_DIR must be in /private/tmp" "$T/out" && [ ! -e "$POZA_TMP/mo-raporty-poza-piaskownica" ]; }; t "raport: katalog raportów poza /private/tmp w piaskownicy = kod 2"
# Wersja aplikacji z Info.plist (plik na dysku, niezaufany): tylko x.y[.z][-alpha|beta|rc.n], najwyżej 24 znaki.
eval "$(sed -n '/^wersja_aplikacji() {/,/^}/p' "$SKRYPT")"
WA="$T/wersje/moduleONE.app"; mkdir -p "$WA/Contents"
wersja_z() { printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>' "$1" > "$WA/Contents/Info.plist"; printf '[%s]' "$(wersja_aplikacji "$WA")"; }
for w in 1.1 1.0.0 1.0.0-beta.4 1.0.0-alpha.1 12.0.0-rc.12 1234.5678.9012-beta.1234; do
  { [ "$(wersja_z "$w")" = "[$w]" ]; }; t "wersja aplikacji przechodzi: $w"
done
for w in 1.0.0-dev.1 1.0.0-abcdefghijklmnop.1 1.0.0-abcdefghijklmnopq.1 1234.5678.9012-alpha.1234 48600123456.1.1 1.0.0-beta.12345 /Users/x/1.0.0 "1.0.0 /Users/x" "1.0.0/KANAREK" mbp.local jan@example.org \
         1.0.0-Beta.4 1.0.0-beta 1 "1.0.0 " "" "1.0.0
1.0.0"; do
  e=$(printf '%s' "$w" | tr '\n' '~')   # etykieta przed sprawdzeniem: podstawienie w argumencie t zmieniłoby $?
  { [ "$(wersja_z "$w")" = "[]" ]; }; t "wersja aplikacji odrzucona: $e"
done
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict></dict></plist>' > "$WA/Contents/Info.plist"
{ [ "$(wersja_aplikacji "$WA")" = "" ]; }; t "wersja aplikacji: brak klucza = nic"
{ [ "$(wersja_aplikacji "$T/wersje/brak.app")" = "" ]; }; t "wersja aplikacji: brak Info.plist = nic"
# Przez cały przebieg: wersja z e-mailem i ścieżką w zainstalowanej aplikacji nie trafia do wiersza.
rm -f "$Q"; reset; plist_wersji "1.0.0/Users/x/KANAREK jan@example.org"; touch "$T/dziala"
TEL_AKT="$TK" akt --aktualizuj
{ [ $KOD = 0 ] && [ "$(wiersze)" = 1 ] && nie from_version "$Q" && nie KANAREK "$Q" && nie @ "$Q" && ma '"to_version":"1.0.0"' "$Q"; }; t "raport: wersja aplikacji spoza kształtu = bez from_version"
cat "$Q" >> "$T/raporty-zebrane.jsonl"
# Klasa porażki tylko z zamkniętej listy (inna = other); lista = wartości schematu bez other.
eval "$(sed -n '/^KLASY_RAPORTU=/p;/^raporty_wylaczone() {/,/^}/p;/^raport() {/,/^}/p;/^teraz_utc() {/p' "$SKRYPT")"
rm -f "$Q"
( TEL_DIR="$TK" SUCHO=0 TRYB=aktualizuj RAPORT_START=$SECONDS WERSJA_OD="" WERSJA_DO=""
  for k in budowa start KANAREK bud "budowa x" "" 'budowa","x":"y' "zawieszona other"; do raport failed "$k"; done )
{ [ "$(sed -n 's/.*"failure_class":"\([^"]*\)".*/\1/p' "$Q" | tr '\n' ' ')" = "budowa start other other other other other other " ]; }; t "raport: klasa spoza listy = other"
{ nie KANAREK "$Q" && nie '"x"' "$Q" && [ "$(wiersze)" = 8 ]; }; t "raport: klasa spoza listy nie trafia do wiersza"
cat "$Q" >> "$T/raporty-zebrane.jsonl"; rm -f "$Q"
( TEL_DIR="$TK" SUCHO=1 TRYB=aktualizuj RAPORT_START=$SECONDS WERSJA_OD="" WERSJA_DO=""; raport ok
  SUCHO=0; for TRYB in sprawdz wtyczka przygotuj sprawdz-gotowa kopia ""; do raport ok; done )
{ [ "$(wiersze)" = 0 ]; }; t "raport wołany wprost: na sucho i w trybach bez wyniku aktualizacji = zero wierszy"
if command -v node >/dev/null 2>&1; then
  ze_schematu=$(node -e 'const s = require(process.argv[1]); const v = s.events.find((e) => e.name === "update_finished").properties.failure_class.values; process.stdout.write(v.filter((x) => x !== "other").sort().join(" "))' "$ROOT/core/packages/shared/telemetry/schema.json")
  { [ "$(printf '%s\n' $KLASY_RAPORTU | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')" = "$ze_schematu" ]; }; t "raport: lista klas = wartości failure_class ze schematu"
fi
WALIDATOR="$ROOT/enabler/test/sprawdz-raporty.mjs"
if command -v node >/dev/null 2>&1; then
  node "$WALIDATOR" "$T/walidator" --nadawca updater --kolejka "$T/raporty-zebrane.jsonl" > "$T/walidator.txt" 2>&1; kw=$?
  if [ $kw = 3 ]; then echo "pominięte: walidator usługi (brak core/node_modules; najpierw cd core && npm ci)"
  else { [ $kw = 0 ] && grep -q ' 13 queue rows, 0 envelopes, 0 errors' "$T/walidator.txt"; }; t "raport: wiersze przechodzą walidator usługi"; [ $kw = 0 ] || cat "$T/walidator.txt"; fi
fi

# ── 40. Budowa ze źródeł podpisana Developer ID: tylko po jawnym włączeniu ─────────────────────────────────────────
DEV="Developer ID Application: Nora (ABCDE12345)"
dr_atrapy() { printf 'identifier "com.receptionos.moduleone" and anchor apple generic and certificate leaf[subject.OU] = %s' "$1"; }
podpis_devid() {  # <app> [<tożsamość>] [<Team ID>]: podpis w atrapie jak codesign dla Developer ID
  local id=${2:-$DEV} z=${3:-}
  [ -n "$z" ] || { z=${id##*(}; z=${z%)}; }
  printf 'Authority=%s\nTeamIdentifier=%s\ndesignated => %s\n' "$id" "$z" "$(dr_atrapy "$z")" > "$1/.podpis"
}
reset_devid() {  # aplikacja podpisana $DEV z commitem sprzed najnowszego na main; $1 = bez ustawienia
  reset "$BAZA"; podpis_devid "$APP"
  [ "${1:-}" = bez ] || { akt --developer-id "$DEV"; [ $KOD = 0 ] || { echo "      | --developer-id: kod $KOD"; sed 's/^/      | /' "$T/out"; }; }
}
nowy_commit "Zmiana dla Developer ID"
BAZA=$(git -C "$R" rev-parse --short=12 HEAD~1); GLOWA=$(git -C "$R" rev-parse HEAD)

# Bez ustawienia: dokładnie jak dotąd
reset_devid bez
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad podpis This copy of modularOS isn't signed with a local identity on this Mac" "$T/out" && [ ! -f "$T/zbuduj.args" ] && ma stara "$APP/Contents/MacOS/moduleONE"; }
t "Developer ID bez ustawienia: odmowa jak dotąd (klasa podpis, nic nie budowane)"
akt --przygotuj --w-tle
{ [ $KOD = 1 ] && ma "@@ blad podpis" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "Developer ID bez ustawienia: przygotowanie w tle też odmawia"

# Polecenie ustawienia
reset_devid bez
akt --developer-id "Developer ID Application: Nora"
{ [ $KOD = 2 ] && [ ! -e "$T/stan/developer-id" ]; }; t "--developer-id bez Team ID w nawiasie: kod 2, nic nie zapisane"
akt --developer-id "Nora Local Signing"
{ [ $KOD = 2 ] && [ ! -e "$T/stan/developer-id" ]; }; t "--developer-id z tożsamością lokalną: kod 2"
akt --developer-id "$DEV" --na-sucho
{ [ $KOD = 0 ] && ma "@@ koniec na-sucho" "$T/out" && [ ! -e "$T/stan/developer-id" ]; }; t "--developer-id na sucho: nic nie zapisane"
akt --developer-id "$DEV"
{ [ $KOD = 0 ] && [ "$(cat "$T/stan/developer-id")" = "$DEV" ] && [ "$(stat -f %Lp "$T/stan/developer-id")" = 600 ]; }; t "--developer-id: dokładna tożsamość w pliku 0600"
{ ma "scripts/zbuduj.sh --tozsamosc \"$DEV\" --instaluj --zmien-podpis" "$T/out" && ma "--developer-id off" "$T/out"; }; t "--developer-id: mówi, jak przestawić kopię i jak cofnąć"

# Z ustawieniem i zgodną tożsamością: aktualizacja przechodzi
reset_devid
touch "$T/dziala"
akt --aktualizuj
[ $KOD = 0 ] || tail -12 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && ma nowa "$APP/Contents/MacOS/moduleONE"; }; t "Developer ID z ustawieniem: aktualizacja przechodzi"
{ [ "$(cat "$T/zbuduj.args")" = "--tozsamosc $DEV" ]; }; t "Developer ID: budowa z tożsamością działającej aplikacji"
{ ma "Authority=$DEV" "$APP/.podpis" && ma "TeamIdentifier=ABCDE12345" "$APP/.podpis"; }; t "Developer ID: nowa aplikacja z tą samą tożsamością i Team ID"
{ bash -c "grep -q stara '$T'/kopie/moduleONE-*.app/Contents/MacOS/moduleONE"; }; t "Developer ID: kopia starej w katalogu kopii"

# Inna tożsamość, inny Team ID, inny DR, znaczniki gotowej aplikacji w nowej paczce: odmowa, stara zostaje
for przypadek in inny-devid inny-zespol inny-dr znaczniki-dmg; do
  reset_devid; touch "$T/$przypadek" "$T/dziala"
  akt --aktualizuj
  { [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }
  t "Developer ID, nowa paczka ($przypadek): odmowa, nic nie zamknięte, stara zostaje"
done

# Działająca aplikacja: inna tożsamość Developer ID albo inny Team ID niż w ustawieniu
reset_devid; podpis_devid "$APP" "Developer ID Application: Sam (QQQQQQQQQQ)"
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad podpis" "$T/out" && ma "different Developer ID" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "działająca aplikacja z innym Developer ID: odmowa, nic nie budowane"
reset_devid; podpis_devid "$APP" "$DEV" ZZZZZZZZZZ
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad podpis" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "działająca aplikacja z innym Team ID niż w tożsamości: odmowa"

# Gotowa aplikacja z .dmg: nigdy, także z ustawieniem
for znacznik in exportTree firstRunReady; do
  reset_devid
  if [ $znacznik = exportTree ]; then printf '{"moduleONECommit":"%s","exportTree":"%040d"}' "$BAZA" 7 > "$APP/Contents/Resources/BUILDINFO.json"
  else printf '{"moduleONECommit":"%s","firstRunReady":true}' "$BAZA" > "$APP/Contents/Resources/BUILDINFO.json"; fi
  touch "$T/dziala"
  akt --aktualizuj
  { [ $KOD = 1 ] && ma "@@ blad podpis This is the downloadable modularOS app" "$T/out" && [ ! -f "$T/zbuduj.args" ] && ma stara "$APP/Contents/MacOS/moduleONE"; }
  t "gotowa aplikacja z .dmg ($znacznik) mimo ustawienia: odmowa ze zdaniem, nic nie budowane"
  { [ "$(wynik status)" = failed ] && [ "$(wynik class)" = podpis ]; }; t "gotowa aplikacja z .dmg ($znacznik): ostatnia.json failed, klasa podpis"
done

# Ustawienie o złym kształcie: odmowa (nic nie budowane)
zle_ustawienie() {  # <opis> <polecenie przygotowujące plik>
  reset_devid; eval "$2"
  akt --aktualizuj
  { [ $KOD = 1 ] && ma "@@ blad podpis The updater's Developer ID setting looks wrong" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }
  t "ustawienie Developer ID ($1): odmowa"
}
zle_ustawienie "dwa wiersze" 'printf "%s\n%s\n" "$DEV" "$DEV" > "$T/stan/developer-id"'
zle_ustawienie "bez Team ID" 'echo "Developer ID Application: Nora" > "$T/stan/developer-id"'
zle_ustawienie "zły Team ID" 'echo "Developer ID Application: Nora (abcde12345)" > "$T/stan/developer-id"'
zle_ustawienie "zapisywalne dla innych" 'chmod 666 "$T/stan/developer-id"'
zle_ustawienie "link" 'echo "$DEV" > "$T/devid-cel"; rm -f "$T/stan/developer-id"; ln -s "$T/devid-cel" "$T/stan/developer-id"'
zle_ustawienie "katalog" 'rm -f "$T/stan/developer-id"; mkdir "$T/stan/developer-id"'
reset_devid; echo "Developer ID Application: Sam (QQQQQQQQQQ)" > "$T/stan/developer-id"
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad podpis" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "ustawienie na inną tożsamość niż działająca aplikacja: odmowa"

# --developer-id off: z powrotem jak dotąd
reset_devid
akt --developer-id off
{ [ $KOD = 0 ] && [ ! -e "$T/stan/developer-id" ]; }; t "--developer-id off: ustawienie usunięte"
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad podpis This copy of modularOS isn't signed with a local identity" "$T/out" && [ ! -f "$T/zbuduj.args" ]; }; t "po --developer-id off: odmowa jak dotąd"

# Przygotowanie w tle i podmiana: ten sam Team ID i DR także w gotowej wersji
reset_devid
akt --przygotuj --w-tle
{ [ $KOD = 0 ] && ma "@@ koniec przygotowana" "$T/out"; }; t "Developer ID: przygotowanie w tle"
akt --sprawdz-gotowa
{ ma "@@ gotowa ok $GLOWA" "$T/out"; }; t "Developer ID: --sprawdz-gotowa ok"
akt --developer-id off
akt --sprawdz-gotowa
{ ma "@@ gotowa zla" "$T/out"; }; t "Developer ID: bez ustawienia gotowa wersja nie jest „ok”"
akt --developer-id "$DEV"
touch "$T/dziala"
akt --podmien
{ [ $KOD = 0 ] && ma "@@ koniec gotowe" "$T/out" && ma nowa "$APP/Contents/MacOS/moduleONE"; }; t "Developer ID: --podmien przygotowanej wersji"

# Przestawienie i powrót: kopia sprzed przestawienia (tożsamość lokalna zapisana przy przestawieniu, ten sam commit)
# wraca przez --przywroc
reset_devid bez
K="$T/kopie/moduleONE-20261101-120000.app"
ditto "$APP" "$K"; echo "Authority=Example Local Signing" > "$K/.podpis"; echo lokalna > "$K/Contents/MacOS/moduleONE"
akt --kopia
{ ma "@@ kopia brak" "$T/out"; }; t "bez ustawienia: kopia z tym samym commitem i tożsamością lokalną pomijana jak dotąd"
P="$T/stan/developer-id-poprzednia"
# przestawienie jak u człowieka: ustawienie przy kopii z tożsamością lokalną, potem budowa z Developer ID (atrapa podpisu)
przestaw() {  # [<tożsamość lokalnej kopii przed przestawieniem>]
  reset "$BAZA" "${1:-Example Local Signing}"
  akt --developer-id "$DEV"
  K="$T/kopie/moduleONE-20261101-120000.app"
  ditto "$APP" "$K"; echo lokalna > "$K/Contents/MacOS/moduleONE"
  podpis_devid "$APP"
}
przestaw
{ [ "$(cat "$P")" = "Example Local Signing" ] && [ "$(stat -f %Lp "$P")" = 600 ] && ma "accepts only a backup signed with »Example Local Signing«" "$T/out"; }
t "--developer-id: tożsamość lokalna zainstalowanej kopii zapisana (plik 0600)"
akt --kopia
{ ma "@@ kopia $BAZA" "$T/out" && ma "$K" "$T/out"; }; t "z ustawieniem: kopia sprzed przestawienia na Developer ID widoczna"
touch "$T/dziala"
akt --przywroc
[ $KOD = 0 ] || tail -8 "$T/out" | sed 's/^/      | /'
{ [ $KOD = 0 ] && ma lokalna "$APP/Contents/MacOS/moduleONE" && ma "Authority=Example Local Signing" "$APP/.podpis"; }; t "--przywroc: powrót do tożsamości lokalnej sprzed przestawienia"
{ bash -c "grep -lq 'Authority=$DEV' '$T'/kopie/moduleONE-*-przed-powrotem*.app/.podpis"; }; t "--przywroc: wersja z Developer ID zostaje w kopiach (przed powrotem)"
reset_devid
K="$T/kopie/moduleONE-20261101-120000.app"; ditto "$APP" "$K"; echo "Signature=adhoc" > "$K/.podpis"
akt --kopia
{ ma "@@ kopia brak" "$T/out"; }; t "powrót z Developer ID tylko do tożsamości lokalnej (ad hoc: nie)"

# Kopia podpisana INNĄ tożsamością lokalną niż zapisana przy przestawieniu: odmowa (ten sam i inny commit)
przestaw; echo "Authority=Sam Local Signing" > "$K/.podpis"
akt --kopia
{ ma "@@ kopia brak" "$T/out"; }; t "kopia z inną tożsamością lokalną (ten sam commit): niewidoczna"
touch "$T/dziala"; akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad brak-kopii" "$T/out" && nie "@@ zamknij" "$T/out" && ma "Authority=$DEV" "$APP/.podpis" && ma stara "$APP/Contents/MacOS/moduleONE"; }
t "--przywroc: kopia z inną tożsamością lokalną (ten sam commit) odrzucona, zainstalowana nietknięta"
przestaw; echo "Authority=Sam Local Signing" > "$K/.podpis"; printf '{"moduleONECommit":"%s"}' "$STARY" > "$K/Contents/Resources/BUILDINFO.json"
touch "$T/dziala"; akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && nie "@@ zamknij" "$T/out" && ma "Authority=$DEV" "$APP/.podpis"; }
t "--przywroc: kopia z inną tożsamością lokalną (inny commit) odrzucona, nic nie zamknięte"
# Zapis z inną tożsamością lokalną niż kopia: przestawienie z „Sam Local Signing”, kopia „Example Local Signing”
przestaw "Sam Local Signing"; echo "Authority=Example Local Signing" > "$K/.podpis"
touch "$T/dziala"; akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad brak-kopii" "$T/out" && [ "$(cat "$P")" = "Sam Local Signing" ] && ma "Authority=$DEV" "$APP/.podpis"; }
t "--przywroc: kopia z tożsamością lokalną inną niż zapisana odrzucona"
# Bez zapisu albo z zapisem o złym kształcie: kopia lokalna nie wraca
przestaw; rm -f "$P"
touch "$T/dziala"; akt --przywroc
{ [ $KOD = 1 ] && ma "@@ blad brak-kopii" "$T/out" && ma "no local identity recorded" "$T/out" && ma "Authority=$DEV" "$APP/.podpis"; }
t "--przywroc: bez zapisanej tożsamości kopia lokalna odrzucona"
for zly in "zapisywalny dla innych:chmod 666 \"\$P\"" "dwa wiersze:printf 'Example Local Signing\\nx\\n' > \"\$P\"" \
           "link:echo 'Example Local Signing' > \"\$T/poprz-cel\"; rm -f \"\$P\"; ln -s \"\$T/poprz-cel\" \"\$P\"" \
           "Developer ID:echo \"\$DEV\" > \"\$P\""; do
  przestaw; eval "${zly#*:}"
  akt --kopia
  { ma "@@ kopia brak" "$T/out"; }; t "zapis tożsamości o złym kształcie (${zly%%:*}): kopia lokalna niewidoczna"
done
# Ustawienie włączone przy kopii już z Developer ID: nic nie zapisane
reset_devid bez; akt --developer-id "$DEV"
{ [ $KOD = 0 ] && [ ! -e "$P" ] && ma "No local identity is recorded" "$T/out"; }; t "--developer-id przy kopii z Developer ID: brak zapisu tożsamości lokalnej"
# off usuwa też zapis
przestaw; akt --developer-id off
{ [ $KOD = 0 ] && [ ! -e "$P" ] && [ ! -e "$T/stan/developer-id" ]; }; t "--developer-id off: usuwa też zapisaną tożsamość lokalną"

# DR sprawdzany kryptograficznie: ten sam tekst DR, ale paczka go nie spełnia (codesign -R) = odmowa
reset_devid; touch "$T/dr-nie-spelnia" "$T/dziala"
akt --aktualizuj
{ [ $KOD = 1 ] && ma "@@ blad weryfikacja" "$T/out" && ma "codesign -R" "$T/out" && nie "@@ zamknij" "$T/out" && ma stara "$APP/Contents/MacOS/moduleONE"; }
t "Developer ID: nowa paczka nie spełnia DR działającej aplikacji (codesign -R): odmowa, stara zostaje"
reset_devid; touch "$T/dziala"
akt --aktualizuj
{ [ $KOD = 0 ] && ma "-R $(dr_atrapy ABCDE12345)" "$T/bin/codesign-R.log" && ma "codesign -R satisfied" "$T/out"; }
t "Developer ID: DR nowej paczki sprawdzony przez codesign -R wobec DR działającej aplikacji"

# ── 12. Bez sudo, bez tokenów ─────────────────────────────────────────────────────────────────────────────────────
{ bash -c "! grep -nE '(^|[^a-z_])sudo ' '$SKRYPT'"; }; t "skrypt nie woła sudo"
{ ma "GIT_TERMINAL_PROMPT=0" "$SKRYPT"; }; t "GIT_TERMINAL_PROMPT=0"
{ ma 'if [ $SANDBOX = 1 ]; then printf' "$SKRYPT"; }; t "atrapy tylko przy MO_UPDATE_SANDBOX_ONLY=1"

# ── Klasy błędów gita (czysta funkcja): bez pomocnika poświadczeń git mówi „unable to get password” ─────────────────
eval "$(sed -n '/^klasa_bledu_git() {/,/^}/p' "$SKRYPT")"
for przypadek in "remote: Repository not found." "fatal: could not read Username for 'https://github.com': terminal prompts disabled" \
                 "fatal: unable to get password from user" "remote: Permission to x/y.git denied to z. 403"; do
  klasa_bledu_git "$przypadek"; [ "$KLASA_GIT" = dostep ]; t "klasa dostep: ${przypadek:0:40}"
done
klasa_bledu_git "fatal: unable to access: Could not resolve host: github.com"; [ "$KLASA_GIT" = offline ]; t "klasa offline: brak DNS"
klasa_bledu_git "warning: Could not find remote branch x to clone. fatal: Remote branch x not found in upstream origin"; [ "$KLASA_GIT" = brak-galezi ]; t "klasa brak-galezi: gałęzi kanału nie ma"
klasa_bledu_git "fatal: something else"; [ "$KLASA_GIT" = inny ]; t "klasa inny: nieznany błąd"

echo
echo "test-aktualizuj: $((N - BLEDY))/$N ok"
[ $BLEDY = 0 ]
