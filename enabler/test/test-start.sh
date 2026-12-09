#!/bin/bash
# Testy instalatora startowego start.sh (korzeń repo) i skryptu enabler/scripts/zloz-start.sh
# (kryterium E1-10, odbiór R-2). Na atrapach, w /private/tmp/mo-enabler-e1/.
# Uruchomienie: bash enabler/test/test-start.sh

. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
mkdir -p "$T_BASE"
START="$(cd "$ENABLER/.." && pwd)/start.sh"
ZLOZ="$ENABLER/scripts/zloz-start.sh"

# start.sh uruchomiony tak, jak zrobi to człowiek: bash <plik> [argumenty]
srun() { # plik args…
  local f=$1; shift
  env -i HOME="$SB/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TERM=dumb \
    MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW="$NOW" MO_SETUP_WAIT=0 \
    MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR" \
    ${XENV[@]+"${XENV[@]}"} /bin/bash "$f" "$@"
}
wycinek() { sed -n '/^# ----- BEGIN modularos-setup /,/^# ----- END modularos-setup -----$/p' "$1" | sed '1d;$d'; }

t_begin "zloz-start.sh: start.sh w repo jest aktualny i niesie silnik bez zmian"
sb_new skladanie
"$ZLOZ" --wyjscie "$SB/start.sh" > /dev/null; rc=$?
eq "zloz-start.sh: kod 0" "$rc" "0"
check "start.sh w repo = świeżo złożony (cmp)" cmp -s "$START" "$SB/start.sh"
wycinek "$START" > "$SB/silnik-z-start.sh"
check "wklejony silnik identyczny z bin/modularos-setup (cmp)" cmp -s "$SB/silnik-z-start.sh" "$ENGINE"
check "bash -n start.sh" /bin/bash -n "$START"
eq "start.sh: wywołanie mo_main tylko w ostatnim wierszu silnika" "$(grep -n '^mo_main "\$@"$' "$START" | wc -l | tr -d ' ')" "1"
eq "po wywołaniu już tylko znacznik końca" "$(sed -n '/^mo_main "\$@"$/,$p' "$START" | sed 1d)" "# ----- END modularos-setup -----"
check "start.sh wykonywalny" [ -x "$START" ]
check "R-2: enabler/start.sh nie istnieje (jeden egzemplarz w korzeniu)" [ ! -e "$ENABLER/start.sh" ]
# Domyślne repo i adres instalatora czyta się z zloz-start.sh (adres może być pusty: wtedy start.sh go nie wpisuje).
DOM_REPO=$(sed -n 's/^REPO="\([^"]*\)" URL="\([^"]*\)"$/\1/p' "$ZLOZ")
DOM_URL=$(sed -n 's/^REPO="\([^"]*\)" URL="\([^"]*\)"$/\2/p' "$ZLOZ")
check "D-13: zloz-start.sh ma domyślne repo" [ -n "$DOM_REPO" ]
eq "D-13: domyślne repo w nagłówku" "$(grep -c "^MO_REPO_DEFAULT='$DOM_REPO'$" "$START")" "1"
eq "D-13: domyślny adres w nagłówku" "$(grep -c "^MO_START_URL='$DOM_URL'$" "$START")" "1"
check "zloz-start.sh domyślnie pisze start.sh w korzeniu repo" grep -qF 'WYJSCIE="$KORZEN/start.sh"' "$ZLOZ"
"$ZLOZ" --repo "" --wyjscie "$SB/bez-repo.sh" > /dev/null
eq "--repo \"\": nagłówek bez repo" "$(grep -c "^MO_REPO_DEFAULT=''$" "$SB/bez-repo.sh")" "1"
"$ZLOZ" --repo 'zle repo' --wyjscie "$SB/x.sh" > /dev/null 2>&1; eq "zloz-start.sh: złe --repo → 2" "$?" "2"
"$ZLOZ" --url 'http://niebezpieczny' --wyjscie "$SB/x.sh" > /dev/null 2>&1; eq "zloz-start.sh: --url bez https → 2" "$?" "2"
"$ZLOZ" --bzdura > /dev/null 2>&1; eq "zloz-start.sh: nieznany argument → 2" "$?" "2"

t_begin "E1-10 start.sh z rury (bez terminala) kończy się 2 z poprawną linią"
sb_new rura
out=$(cat "$START" | env -i HOME="$SB/home" PATH=/usr/bin:/bin LANG=en_US.UTF-8 MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 \
  MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$ATR" /bin/bash 2>&1); rc=$?
eq "curl | bash: kod 2" "$rc" "2"
if [ -n "$DOM_URL" ]; then has "curl | bash: podpowiedź z poprawną linią" "$out" "bash -c \"\$(curl -fsSL $DOM_URL)\""
else has "curl | bash: podpowiedź z poprawną linią" "$out" "bash ~/Downloads/start.sh"; fi
eq "curl | bash: zero wywołań atrap" "$(nlines)" "0"
"$ZLOZ" --url "https://example.invalid/modularos/v1/start.sh" --wyjscie "$SB/start-url.sh" > /dev/null
out=$(cat "$SB/start-url.sh" | env -i HOME="$SB/home" PATH=/usr/bin:/bin LANG=en_US.UTF-8 MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 \
  MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$ATR" /bin/bash 2>&1); rc=$?
eq "z adresem: kod 2" "$rc" "2"
has "z adresem: linia z bash -c" "$out" 'bash -c "$(curl -fsSL https://example.invalid/modularos/v1/start.sh)"'
out=$(srun "$START" < /dev/null 2>&1); rc=$?
eq "bash start.sh bez terminala: kod 2" "$rc" "2"

t_begin "Urwany start.sh niczego nie uruchamia"
sb_new urwany
n=$(wc -l < "$START" | tr -d ' ')
for frac in 2 4 10; do
  head -n $(( n - n / frac )) "$START" > "$SB/urwany-$frac.sh"
  XENV=(MO_SETUP_ASSUME_TTY=1)
  printf '\n' | srun "$SB/urwany-$frac.sh" > /dev/null 2>&1
  eq "urwany ($((100 - 100/frac))% pliku): zero wywołań atrap" "$(nlines)" "0"
  check "urwany ($((100 - 100/frac))% pliku): brak katalogu stanu" [ ! -e "$SB/home/.modular-context" ]
done
head -n $(( n - 2 )) "$START" > "$SB/bez-mo-main.sh"
printf '\n' | srun "$SB/bez-mo-main.sh" > /dev/null 2>&1
eq "bez ostatniego wiersza silnika: zero wywołań" "$(nlines)" "0"

t_begin "start.sh bez argumentów = run --phase bootstrap"
sb_new start-sucho
out=$(srun "$START" --dry-run 2>&1); rc=$?
eq "bash start.sh --dry-run: kod 0" "$rc" "0"
has "na sucho: plan i zdanie" "$out" "Dry run: nothing was changed."
eq "na sucho: zero zmian" "$(changes)" "0"
out=$(srun "$START" version 2>&1)
eq "start.sh version" "$out" "modularos-setup 1.1.0"

t_begin "Pełny przebieg start.sh na czystym Macu z repo wpisanym w nagłówek"
sb_new start-pelny
"$ZLOZ" --repo demo/modularos --wyjscie "$SB/start.sh" > /dev/null
XENV=(MO_SETUP_ASSUME_TTY=1)
printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
eq "start.sh: kod 0" "$rc" "0"
has "start.sh: powitanie" "$(cat "$SB/ekran.txt")" "This gets your Mac ready for modularOS"
has "start.sh: koniec i rejestr" "$(cat "$SB/ekran.txt")" "What was installed and how to undo it: ~/modularos/enabler/bin/modularos-setup ledger"
out=$(srun "$SB/start.sh" config get repo 2>&1)
eq "repo z nagłówka zapisane w konfiguracji" "$out" "demo/modularos"
has "przebieg doszedł do aplikacji" "$(calls)" "CHANGE zbuduj.sh --instaluj"

t_begin "start.sh na Macu z Intelem i na koncie bez administratora"
sb_new start-intel; st arch x86_64; XENV=(MO_SETUP_ASSUME_TTY=1)
out=$(printf '\n' | srun "$START" 2>&1); rc=$?
eq "Intel: kod 14" "$rc" "14"
has "Intel: zdanie" "$out" "modularOS needs Apple silicon"
has "Intel: droga wyjścia" "$out" "There is no version for Intel Macs."
eq "Intel: zero zmian" "$(changes)" "0"
sb_new start-admin; st noadmin; XENV=(MO_SETUP_ASSUME_TTY=1)
out=$(printf '\n' | srun "$START" 2>&1); rc=$?
eq "bez admina: kod 13" "$rc" "13"
has "bez admina: zdanie" "$out" "This account is not an administrator."
has "bez admina: droga wyjścia" "$out" "make your account an administrator"
has "bez admina: nic nie zmienione" "$out" "Nothing was changed on this Mac."

# ─────────────────────────────────────────────────────────
# jedna linia z curl. Skrypt przychodzi na wejście bash (curl … | bash): pytania czytane z terminala (w piaskownicy
# MO_SETUP_TTY_DEV zamiast /dev/tty), kod pobierany do ~/modularos, dalej silnik z pobranego kodu, jak po git clone.
prun() { # plik_start plik_tty [args…] — cat start.sh | bash -s -- args (bez MO_SETUP_ASSUME_TTY)
  local f=$1 tty=$2; shift 2
  cat "$f" | env -i HOME="$SB/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TERM=dumb \
    MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW="$NOW" MO_SETUP_WAIT=0 \
    MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR" \
    ${tty:+MO_SETUP_TTY_DEV="$tty"} ${XENV[@]+"${XENV[@]}"} /bin/bash -s -- "$@"
}
sb_rura() { # piaskownica z silnikiem w pobieranym repo i start.sh z repo demo
  sb_new "$1"
  cp -R "$ATR" "$SB/atrapy"; mkdir -p "$SB/atrapy/repo-szablon/enabler/bin"
  cp "$ENGINE" "$SB/atrapy/repo-szablon/enabler/bin/modularos-setup"; cp "$START" "$SB/atrapy/repo-szablon/start.sh"
  STUBDIR="$SB/atrapy"
  "$ZLOZ" --repo demo/modularos --url "https://example.invalid/modularos/start.sh" --wyjscie "$SB/start.sh" > /dev/null
}

t_begin "curl | bash na czystym Macu: pytania z terminala, pobranie kodu, jeden koniec"
sb_rura rura-pelna
printf '\n' > "$SB/tty"
prun "$SB/start.sh" "$SB/tty" > "$SB/ekran.txt" 2>&1; rc=$?
E=$(cat "$SB/ekran.txt")
eq "curl | bash: kod 0" "$rc" "0"
has "curl | bash: plan i pytanie" "$E" "Press Enter to start, or Ctrl-C to stop."
has "curl | bash: kod pobrany do ~/modularos" "$(calls)" "CHANGE gh repo clone demo/modularos"
check "curl | bash: ~/modularos/.git istnieje" [ -d "$SB/home/modularos/.git" ]
has "curl | bash: dalej silnik z pobranego kodu" "$E" "Continuing with the setup tool from the downloaded code"
has "curl | bash: aplikacja zbudowana" "$(calls)" "CHANGE zbuduj.sh --instaluj"
has "curl | bash: jedno zakończenie" "$E" "modularOS is open. Look at the top of your screen."
eq "curl | bash: zakończenie raz" "$(grep -c 'Look at the top of your screen' "$SB/ekran.txt")" "1"
eq "curl | bash: nagłówek i lista raz, także po przejściu" "$(grep -c 'Checking this Mac' "$SB/ekran.txt")" "1"
has "curl | bash: podsumowanie liczy kroki sprzed przejścia" "$E" "Installed or updated: Apple developer tools"
has "curl | bash: aktualizacja tą samą linią" "$E" "To update later, run: bash ~/modularos/start.sh"
hasnt "curl | bash: bez odmowy z rury" "$E" "needs a Terminal window"

sb_rura rura-publiczne; st repo_public
printf '\n' > "$SB/tty"
prun "$SB/start.sh" "$SB/tty" > "$SB/ekran.txt" 2>&1; rc=$?
eq "kod publiczny, Mac bez narzędzi Apple: kod 0" "$rc" "0"
has "kod publiczny: git clone po narzędziach Apple, bez logowania do GitHuba" "$(calls)" "CHANGE git clone https://github.com/demo/modularos.git $SB/home/modularos"
hasnt "kod publiczny: bez gh auth login" "$(calls)" "gh auth login"

t_begin "curl | bash: odpowiedź czytana z terminala, nie z rury"
sb_rura rura-stop
: > "$SB/tty"
out=$(prun "$SB/start.sh" "$SB/tty" 2>&1); rc=$?
eq "terminal bez odpowiedzi (koniec wejścia): kod 30" "$rc" "30"
has "terminal bez odpowiedzi: nic nie zmienione" "$out" "Stopped. Nothing was changed on this Mac."
eq "terminal bez odpowiedzi: zero zmian" "$(changes)" "0"
out=$(prun "$SB/start.sh" "" 2>&1); rc=$?
eq "bez terminala w ogóle: kod 2" "$rc" "2"
has "bez terminala: linia do wklejenia w Terminal" "$out" '/bin/bash -c "$(curl -fsSL https://example.invalid/modularos/start.sh)"'
out=$(prun "$SB/start.sh" "" --dry-run 2>&1); rc=$?
eq "curl | bash -s -- --dry-run: kod 0" "$rc" "0"
has "curl | bash na sucho: plan" "$out" "Dry run: nothing was changed."
eq "curl | bash na sucho: zero zmian" "$(changes)" "0"

t_begin "drugi raz ta sama linia: aktualizacja, nie druga instalacja"
sb_rura rura-drugi
printf '\n' > "$SB/tty"; prun "$SB/start.sh" "$SB/tty" > /dev/null 2>&1
c0=$(nlines)
printf '\n' > "$SB/tty"; prun "$SB/start.sh" "$SB/tty" > "$SB/drugi.txt" 2>&1; rc=$?
eq "drugi raz: kod 0" "$rc" "0"
D2=$(sed -n "$((c0+1)),\$p" "$SB/calls.log")
has "drugi raz: git pull" "$D2" "CHANGE git -C $SB/home/modularos pull --ff-only"
hasnt "drugi raz: bez ponownego klonu" "$D2" "repo clone"
hasnt "drugi raz: bez CLT" "$D2" "softwareupdate -i"

t_begin "istniejący obcy ~/modularos: stop z drogą wyjścia, katalog nietknięty"
sb_rura rura-obcy
mkdir -p "$SB/home/modularos"; echo x > "$SB/home/modularos/notatka.txt"
printf '\n' > "$SB/tty"
out=$(prun "$SB/start.sh" "$SB/tty" 2>&1); rc=$?
eq "obcy katalog: kod 22" "$rc" "22"
has "obcy katalog: co zrobić" "$out" "already holds something else. Move it away or choose another folder"
eq "obcy katalog: treść nietknięta" "$(cat "$SB/home/modularos/notatka.txt")" "x"
hasnt "obcy katalog: bez klonu" "$(calls)" "repo clone"

t_begin "urwane pobranie przez rurę niczego nie uruchamia"
sb_rura rura-urwana
printf '\n' > "$SB/tty"
n=$(wc -l < "$SB/start.sh" | tr -d ' ')
for frac in 2 10; do
  head -n $(( n - n / frac )) "$SB/start.sh" > "$SB/urwany-$frac.sh"
  prun "$SB/urwany-$frac.sh" "$SB/tty" > /dev/null 2>&1
  eq "rura urwana ($((100 - 100/frac))%): zero wywołań atrap" "$(nlines)" "0"
done
head -n $(( n - 2 )) "$SB/start.sh" > "$SB/bez-mo-main.sh"
prun "$SB/bez-mo-main.sh" "$SB/tty" > /dev/null 2>&1
eq "rura bez wiersza mo_main: zero wywołań" "$(nlines)" "0"

# ─────────────────────────────────────────────────────────
# Raporty instalatora. start.sh w repo ma token projektu, ale kanał dev, więc niczego nie wysyła; scenariusze biorą
# kopię start.sh z tokenem-atrapą składanym w locie (albo pustym) i hostem z domeny .invalid. Żadne żądanie nie wychodzi: curl to atrapa,
# która zapisuje treść żądania w stan/tel-requests i wiersz „SEND” w dzienniku wywołań.
TOK="ph""c_$(printf 'Atrapa%.0s' 1 2 3 4)Raportow0"
THOST="https://atrapa-raportow.invalid"
SPRAWDZ="$T_HERE/sprawdz-raporty.mjs"
UUID4='^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
S1="modularOS sends usage and error reports to its authors: which features are used, what failed, and version numbers, tied to a random installation ID."
z_tokenem() { # start.sh źródłowy → plik wynikowy z tokenem-atrapą [token] [host] [kanał, domyślnie stable]
  local tk=${3-$TOK} hs=${4-$THOST} kn=${5-stable}
  sed -e "s/^MO_TEL_TOKEN='[^']*'\$/MO_TEL_TOKEN='$tk'/" -e "s|^MO_TEL_HOST='[^']*'\$|MO_TEL_HOST='$hs'|" \
    -e "s/^MO_TEL_CHANNEL='[^']*'\$/MO_TEL_CHANNEL='$kn'/" "$1" > "$2"
  grep -qxF "MO_TEL_TOKEN='$tk'" "$2" && grep -qxF "MO_TEL_HOST='$hs'" "$2" && grep -qxF "MO_TEL_CHANNEL='$kn'" "$2"
}
sends() { grep -c '^SEND ' "$SB/calls.log" | tr -d ' '; }
teld() { printf '%s' "$SB/home/.modular-context/telemetry"; }
zadania() { cat "$SB/stan/tel-requests" 2>/dev/null; }
tryb() { stat -f '%Lp' "$1" 2>/dev/null; }
ZEBRANE_K="$T_BASE/zebrane-kolejka.jsonl" ZEBRANE_Z="$T_BASE/zebrane-zadania.jsonl"
zbierz() { [ -f "$SB/stan/tel-requests" ] && cat "$SB/stan/tel-requests" >> "$ZEBRANE_Z"; [ -f "$(teld)/outbox.jsonl" ] && cat "$(teld)/outbox.jsonl" >> "$ZEBRANE_K"; return 0; }
: > "$ZEBRANE_K"; : > "$ZEBRANE_Z"
# Polecenie w tle z limitem czasu. Gdy po limicie dalej żyje, potoki nazwane w katalogu potoku (także przeniesione
# pod inną nazwą) są zwalniane (otwarcie do odczytu i zapisu, potem zamknięcie), aż proces sam się skończy.
# Wynik: WISI=1 (zawisł) albo 0. Nikt nie jest zabijany.
w_limicie() { # sekundy potok polecenie…
  local lim=$1 ff=$2 p i=0 q; shift 2
  "$@" & p=$!
  while kill -0 "$p" 2>/dev/null && [ $i -lt $((lim * 10)) ]; do sleep 0.1; i=$((i + 1)); done
  WISI=0
  if kill -0 "$p" 2>/dev/null; then
    WISI=1
    while kill -0 "$p" 2>/dev/null; do
      for q in "${ff%/*}"/* "${ff%/*}"/.[!.]*; do if [ -p "$q" ]; then exec 9<> "$q"; exec 9>&-; fi; done
      sleep 0.2
    done
  fi
  wait "$p" 2>/dev/null
  return 0
}

t_begin "Raporty: start.sh z repo (kanał dev) i kopia z pustym tokenem niczego nie wysyłają"
sb_new tel-pusty
CFG_TOK=$(sed -n 's/^[[:space:]]*"projectToken"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ENABLER/../telemetry/config.json")
eq "MO_TEL_TOKEN w start.sh równy tokenowi z telemetry/config.json" "$(grep -c "^MO_TEL_TOKEN='$CFG_TOK'\$" "$START")" "1"
PUSTY="$T_BASE/start-pusty-token.sh"
z_tokenem "$START" "$PUSTY" "" "$THOST" stable; check "kopia start.sh z pustym tokenem (kanał stable)" [ $? = 0 ]
eq "MO_TEL_HOST z telemetry/config.json" "$(sed -n "s/^MO_TEL_HOST='\(.*\)'\$/\1/p" "$START")" \
  "$(sed -n 's/^[[:space:]]*"host"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ENABLER/../telemetry/config.json")"
XENV=(MO_SETUP_ASSUME_TTY=1)
printf 't\n\n' | srun "$PUSTY" > "$SB/ekran.txt" 2>&1; rc=$?
E=$(cat "$SB/ekran.txt")
eq "pusty token: pełny przebieg, kod 0" "$rc" "0"
has "pusty token: zdanie bez zmian" "$E" "This installer sends no reports."
hasnt "pusty token: bez informacji o raportach" "$E" "What we collect"
hasnt "pusty token: bez klawisza t" "$E" "turn reports off"
has "pusty token: dawne pytanie" "$E" "Press Enter to start, or Ctrl-C to stop."
eq "pusty token: zero wysyłek" "$(sends)" "0"
check "pusty token: brak katalogu raportów" [ ! -e "$(teld)" ]
hasnt "pusty token: brak wiersza zgody s.telemetry" "$(cat "$SB/home/.modular-context/setup/consents.tsv" 2>/dev/null)" "s.telemetry"
sb_new tel-pusty-porazka; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
printf '\n' | srun "$PUSTY" > "$SB/ekran.txt" 2>&1; rc=$?
eq "pusty token, porażka kroku: kod 20" "$rc" "20"
eq "pusty token, porażka kroku: zero wysyłek" "$(sends)" "0"
check "pusty token, porażka kroku: brak katalogu raportów" [ ! -e "$(teld)" ]
hasnt "pusty token, porażka: bez zdania o zgłoszeniu" "$(cat "$SB/ekran.txt")" "This problem was reported"
# Token podany z zewnątrz nie zastępuje pustej stałej: ani zmienną nagłówka, ani zmiennymi przejścia, ani w samym silniku.
sb_new tel-pusty-env; st su_fail
XENV=(MO_SETUP_ASSUME_TTY=1 "MO_TEL_TOKEN=$TOK" "MO_TEL_HOST=$THOST" "MO_SETUP_TEL_TOKEN=$TOK" "MO_SETUP_TEL_HOST=$THOST" MO_SETUP_TEL_RUN=1)
printf '\n' | srun "$PUSTY" > /dev/null 2>&1
eq "token w środowisku przy pustej stałej: zero wysyłek" "$(sends)" "0"
check "token w środowisku przy pustej stałej: brak katalogu" [ ! -e "$(teld)" ]
printf '\n' | eng run --phase bootstrap > /dev/null 2>&1
eq "silnik osobno z tokenem w środowisku: zero wysyłek" "$(sends)" "0"
check "silnik osobno: brak katalogu" [ ! -e "$(teld)" ]
# zmienne nagłówka start.sh podane silnikowi ze środowiska (eksportowane) nie udają nagłówka
XENV=(MO_SETUP_ASSUME_TTY=1 MO_SETUP_AS_START=1 "MO_TEL_TOKEN=$TOK" "MO_TEL_HOST=$THOST")
printf '\n' | eng run --phase bootstrap > /dev/null 2>&1
eq "silnik osobno z MO_SETUP_AS_START, MO_TEL_TOKEN i MO_TEL_HOST w środowisku: zero wysyłek" "$(sends)" "0"
check "silnik osobno z MO_SETUP_AS_START w środowisku: brak katalogu" [ ! -e "$(teld)" ]
XENV=()
out=$(srun "$PUSTY" plan --json 2>/dev/null)
hasnt "pusty token: plan --json bez pola notice" "$out" '"notice"'
# start.sh z repo prywatnego: prawdziwy token projektu, kanał dev. Pełny przebieg i porażka kroku: zero wysyłek, bez
# katalogu raportów, bez informacji; tokenu nie ma w wyjściu.
for wariant in ok porazka; do
  sb_new "tel-repo-dev-$wariant"; XENV=(MO_SETUP_ASSUME_TTY=1); [ $wariant = porazka ] && st su_fail
  printf '\n' | srun "$START" > "$SB/ekran.txt" 2>&1
  eq "start.sh z repo (dev, $wariant): zero wysyłek" "$(sends)" "0"
  check "start.sh z repo (dev, $wariant): brak katalogu raportów" [ ! -e "$(teld)" ]
  hasnt "start.sh z repo (dev, $wariant): bez informacji o raportach" "$(cat "$SB/ekran.txt")" "What we collect"
  has "start.sh z repo (dev, $wariant): zdanie o braku raportów" "$(cat "$SB/ekran.txt")" "This installer sends no reports."
  check "start.sh z repo (dev, $wariant): token nie trafia na ekran" eval '! grep -qF "$CFG_TOK" "$SB/ekran.txt"'
done
XENV=()
# Token albo host spoza kształtu w nagłówku: jak pusty token (bez informacji, bez plików, bez wysyłki).
ZLY_KROTKI="ph""c_Atrapa1234567890123" ZLY_DLUGI="ph""c_$(printf 'Atrapa1234%.0s' 1 2 3 4 5 6 7 8)X" ZLY_ZNAK="ph""c_Atrapa-Raportow-12345"
ZLY_PRZED="phx_$(printf 'Atrapa%.0s' 1 2 3 4)"
for para in "$ZLY_KROTKI|$THOST" "$ZLY_DLUGI|$THOST" "$ZLY_ZNAK|$THOST" "$ZLY_PRZED|$THOST" "$TOK|http://atrapa-raportow.invalid" \
            "$TOK|https://atrapa-raportow.invalid/sciezka" "$TOK|https://u@atrapa-raportow.invalid" "$TOK|https://atrapa-raportow.invalid:8443"; do
  zly_i=$((${zly_i:-0} + 1)); sb_new "tel-zly-ksztalt-$zly_i"; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
  z_tokenem "$START" "$SB/start.sh" "${para%%|*}" "${para#*|}"; check "kopia start.sh z ${para#*|}" [ $? = 0 ]
  printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1
  eq "zły kształt (${#para} znaków, host ${para#*|}): zero wysyłek" "$(sends)" "0"
  check "zły kształt (${para#*|}): brak katalogu raportów" [ ! -e "$(teld)" ]
  hasnt "zły kształt (${para#*|}): bez informacji o raportach" "$(cat "$SB/ekran.txt")" "What we collect"
done
XENV=()

t_begin "Raporty: kanał w nagłówku start.sh (dev nie wysyła bez MO_TELEMETRY_DEV_TOKEN)"
sb_new tel-kanal
DOM_KANAL=$(sed -n 's/^KANAL="\([^"]*\)"$/\1/p' "$ZLOZ")
check "zloz-start.sh: domyślny kanał to dev, stable albo candidate ($DOM_KANAL)" eval '[[ $DOM_KANAL =~ ^(dev|stable|candidate)$ ]]'
eq "start.sh: jedna linia kanału, równa domyślnej z zloz-start.sh" "$(grep -c "^MO_TEL_CHANNEL='$DOM_KANAL'\$" "$START")|$(grep -c '^MO_TEL_CHANNEL=' "$START")" "1|1"
has "start.sh: kanał w linii unset nagłówka" "$(grep '^unset ' "$START" | head -1)" "MO_TEL_CHANNEL"
for kn in dev stable candidate; do
  "$ZLOZ" --kanal "$kn" --wyjscie "$SB/k-$kn.sh" > /dev/null; rc=$?
  eq "zloz-start.sh --kanal $kn: kod 0 i ta wartość w nagłówku" "$rc|$(grep -c "^MO_TEL_CHANNEL='$kn'\$" "$SB/k-$kn.sh")" "0|1"
done
for kn in other "" "stable x" "dev'"; do
  "$ZLOZ" --kanal "$kn" --wyjscie "$SB/k-zly.sh" > /dev/null 2>&1; eq "zloz-start.sh --kanal '$kn' → 2" "$?" "2"
done
check "zloz-start.sh: zły kanał nie zostawia pliku" [ ! -e "$SB/k-zly.sh" ]
# Kanał dev (repo prywatne) z tokenem: jak pusty token, także przy porażce kroku i w trybie --json.
for wariant in dev dev-spacje other pusty bez-linii; do
  sb_new "tel-kanal-$wariant"; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
  case $wariant in
    dev) z_tokenem "$START" "$SB/start.sh" "$TOK" "$THOST" dev ;;
    dev-spacje) z_tokenem "$START" "$SB/start.sh" "$TOK" "$THOST" dev; XENV+=("MO_TELEMETRY_DEV_TOKEN=   ") ;;
    other) z_tokenem "$START" "$SB/start.sh" "$TOK" "$THOST" other ;;
    pusty) z_tokenem "$START" "$SB/start.sh" "$TOK" "$THOST" "" ;;
    # nagłówek bez kanału (ani w unset, ani w przypisaniu): kanał ze środowiska nie udaje nagłówka
    bez-linii) z_tokenem "$START" "$SB/start.sh"; sed -i '' -e '/^MO_TEL_CHANNEL=/d' -e 's/^unset \(.*\) MO_TEL_CHANNEL$/unset \1/' "$SB/start.sh"
               check "bez linii kanału: nagłówek bez MO_TEL_CHANNEL" [ "$(sed -n '1,/^# ----- BEGIN/p' "$SB/start.sh" | grep -c MO_TEL_CHANNEL)" = 0 ]
               XENV+=(MO_TEL_CHANNEL=stable) ;;
  esac
  printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
  eq "kanał $wariant, porażka kroku: kod 20" "$rc" "20"
  eq "kanał $wariant: zero wysyłek" "$(sends)" "0"
  check "kanał $wariant: brak katalogu raportów" [ ! -e "$(teld)" ]
  has "kanał $wariant: zdanie „nic nie jest wysyłane”" "$(cat "$SB/ekran.txt")" "This installer sends no reports."
  hasnt "kanał $wariant: bez informacji o raportach" "$(cat "$SB/ekran.txt")" "What we collect"
  out=$(srun "$SB/start.sh" plan --json 2>/dev/null)
  hasnt "kanał $wariant: plan --json bez notice" "$out" '"notice"'
done
# Kanał dev z niepustą MO_TELEMETRY_DEV_TOKEN, candidate i stable wysyłają; kanał w środowisku nie zmienia nagłówka.
for wariant in dev-z-tokenem candidate stable stable-env-dev; do
  sb_new "tel-kanal-wysyla-$wariant"; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
  case $wariant in
    dev-z-tokenem) z_tokenem "$START" "$SB/start.sh" "$TOK" "$THOST" dev; XENV+=(MO_TELEMETRY_DEV_TOKEN=1) ;;
    candidate) z_tokenem "$START" "$SB/start.sh" "$TOK" "$THOST" candidate ;;
    stable) z_tokenem "$START" "$SB/start.sh" ;;
    stable-env-dev) z_tokenem "$START" "$SB/start.sh"; XENV+=(MO_TEL_CHANNEL=dev) ;;
  esac
  printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1
  eq "kanał $wariant: jedna wysyłka" "$(sends)" "1"
  has "kanał $wariant: informacja o raportach" "$(cat "$SB/ekran.txt")" "What we collect"
  zbierz
done
XENV=()

t_begin "Raporty z tokenem: informacja przed planem, zapis po Enterze, jedna wysyłka"
sb_new tel-pelny
z_tokenem "$START" "$SB/start.sh"; check "kopia start.sh z tokenem-atrapą" [ $? = 0 ]
XENV=(MO_SETUP_ASSUME_TTY=1)
printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
E=$(cat "$SB/ekran.txt")
eq "z tokenem: kod 0" "$rc" "0"
has "z tokenem: dwa zdania" "$E" "$S1 It never sends your prompts, your code, file names, paths, or the names of your machines and networks."
has "z tokenem: odnośnik" "$E" "What we collect: https://"
has "z tokenem: jak wyłączyć" "$E" "Turn it off now with --no-telemetry, or later in Settings › About."
hasnt "z tokenem: bez zdania „nic nie jest wysyłane”" "$E" "This installer sends no reports."
has "z tokenem: klawisz t w planie" "$E" "[Enter] continue · [t] turn reports off"
n_info=$(grep -n "What we collect" "$SB/ekran.txt" | head -1 | cut -d: -f1); n_plan=$(grep -n "This is what will run" "$SB/ekran.txt" | head -1 | cut -d: -f1)
check "z tokenem: informacja stoi przed planem" [ "${n_info:-999}" -lt "${n_plan:-0}" ]
eq "z tokenem: dokładnie jedna wysyłka" "$(sends)" "1"
has "z tokenem: adres paczki" "$(calls)" "SEND curl $THOST/batch/"
Z=$(zadania)
has "z tokenem: api_key = token" "$Z" "\"api_key\":\"$TOK\""
for e in telemetry_notice_shown install_started install_consents_recorded install_step_finished install_finished; do
  has "z tokenem: zdarzenie $e" "$Z" "\"event\":\"$e\""
done
has "z tokenem: koniec ok" "$Z" '"result":"ok"'
has "z tokenem: krok aplikacji" "$Z" '"step":"app","state":"ok"'
has "z tokenem: bez profilu osoby" "$Z" '"$process_person_profile":false'
has "z tokenem: bez geolokalizacji" "$Z" '"$geoip_disable":true'
has "z tokenem: wersja systemu z sw_vers" "$Z" '"os_version":"26.1"'
has "z tokenem: architektura" "$Z" '"arch":"arm64"'
eq "z tokenem: curl nie czyta ~/.curlrc (-q pierwszym argumentem)" "$(cut -d' ' -f1 "$SB/stan/tel-argv" 2>/dev/null | sort -u)" "-q"
has "z tokenem: wyłącznie https" "$(cat "$SB/stan/tel-argv" 2>/dev/null)" "--proto =https"
has "z tokenem: limit czasu wysyłki 5 s" "$(cat "$SB/stan/tel-argv" 2>/dev/null)" "--max-time 5 "
ID=$(cat "$(teld)/install-id" 2>/dev/null)
uuid4() { [[ $1 =~ $UUID4 ]]; }
check "z tokenem: identyfikator to losowy UUID v4" uuid4 "$ID"
has "z tokenem: distinct_id = identyfikator instalacji" "$Z" "\"distinct_id\":\"$ID\""
eq "z tokenem: plik stanu" "$(cat "$(teld)/state.json" 2>/dev/null)" '{"enabled":true,"noticeShown":"installer","noticeVersion":1}'
eq "z tokenem: katalog 0700" "$(tryb "$(teld)")" "700"
eq "z tokenem: identyfikator 0600" "$(tryb "$(teld)/install-id")" "600"
eq "z tokenem: plik stanu 0600" "$(tryb "$(teld)/state.json")" "600"
check "z tokenem: wysłane, więc bez kolejki" [ ! -e "$(teld)/outbox.jsonl" ]
check "z tokenem: bez pliku blokady" [ ! -e "$(teld)/disabled" ]
has "z tokenem: zgoda s.telemetry on" "$(cat "$SB/home/.modular-context/setup/consents.tsv")" "s.telemetry	on"
zbierz
# drugi raz ta sama linia: ten sam identyfikator
printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1
eq "drugi przebieg: ten sam identyfikator" "$(cat "$(teld)/install-id")" "$ID"
eq "drugi przebieg: druga wysyłka" "$(sends)" "2"
eq "drugi przebieg: distinct_id ten sam w obu paczkach" "$(grep -o "\"distinct_id\":\"$ID\"" "$SB/stan/tel-requests" | sort -u | wc -l | tr -d ' ')" "1"
zbierz
out=$(srun "$SB/start.sh" --dry-run 2>&1)
has "na sucho z tokenem: informacja" "$out" "What we collect: https://"
eq "na sucho z tokenem: zero nowych wysyłek" "$(sends)" "2"
# Katalog raportów założony wcześniej z szerszymi prawami: po przyjęciu planu 0700.
sb_new tel-katalog-0755; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; chmod 755 "$(teld)"
printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1
eq "katalog raportów 0755 sprzed przebiegu: po przebiegu 0700" "$(tryb "$(teld)")" "700"
zbierz

t_begin "Raporty: porażka przed pobraniem kodu dociera do atrapy, kanarki nie wychodzą"
sb_new tel-KANAREK-HOME-q7w
z_tokenem "$START" "$SB/start.sh"
st su_fail; st step_out "KANAREK-WYJSCIE-k3d /Users/x/KANAREK-SCIEZKA-x9 kanarek@example.org"
mkdir -p "$SB/KANAREK-CWD-m5t"
XENV=(MO_SETUP_ASSUME_TTY=1)
( cd "$SB/KANAREK-CWD-m5t" && printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1 ); rc=$?
E=$(cat "$SB/ekran.txt")
eq "porażka CLT: kod 20" "$rc" "20"
has "porażka CLT: wyjście kroku z kanarkiem było na ekranie" "$E" "KANAREK-WYJSCIE-k3d"
eq "porażka CLT: jedna wysyłka" "$(sends)" "1"
Z=$(zadania)
has "porażka CLT: krok i stan" "$Z" '"step":"clt","state":"failed"'
has "porażka CLT: klasa kodu wyjścia" "$Z" '"exit_class":"other"'
has "porażka CLT: koniec failed" "$Z" '"result":"failed"'
has "porażka CLT: ostatni krok" "$Z" '"last_step":"clt"'
hasnt "porażka CLT: żądanie bez kanarka" "$Z" "KANAREK"
hasnt "porażka CLT: żądanie bez ścieżek" "$Z" "/Users/"
hasnt "porażka CLT: żądanie bez e-maila" "$Z" "@example.org"
hasnt "porażka CLT: żądanie bez katalogu domowego" "$Z" "$SB"
check "porażka CLT: wysłane, więc bez kolejki" [ ! -e "$(teld)/outbox.jsonl" ]
has "porażka CLT: zdanie o zgłoszeniu" "$E" "  This problem was reported (no paths, no command output)."
has "porażka CLT: gdzie leży identyfikator" "$E" "The random installation ID for reports is in ~/.modular-context/telemetry/. You can delete that folder."
zbierz
# serwer nie przyjął paczki: wiersze czekają w kolejce usługi, nadal bez kanarków
sb_new tel-KANAREK-HOME-kolejka
z_tokenem "$START" "$SB/start.sh"
st su_fail; st tel_down; st step_out "KANAREK-WYJSCIE-k3d /Users/x/KANAREK-SCIEZKA-x9"
mkdir -p "$SB/KANAREK-CWD-m5t"; XENV=(MO_SETUP_ASSUME_TTY=1)
( cd "$SB/KANAREK-CWD-m5t" && printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1 )
eq "paczka odrzucona: jedna próba" "$(sends)" "1"
check "paczka odrzucona: wiersze w outbox.jsonl" [ -s "$(teld)/outbox.jsonl" ]
eq "paczka odrzucona: kolejka 0600" "$(tryb "$(teld)/outbox.jsonl")" "600"
hasnt "paczka odrzucona: kolejka bez kanarka" "$(cat "$(teld)/outbox.jsonl" 2>/dev/null)" "KANAREK"
hasnt "paczka odrzucona: kolejka bez ścieżek" "$(cat "$(teld)/outbox.jsonl" 2>/dev/null)" "/Users/"
hasnt "paczka odrzucona: kolejka bez tokenu" "$(cat "$(teld)/outbox.jsonl" 2>/dev/null)" "$TOK"
eq "paczka odrzucona: wiersze kolejki od instalatora" "$(grep -vc '^{"v":1,"src":"installer","event":"' "$(teld)/outbox.jsonl")" "0"
hasnt "paczka odrzucona: bez zdania o zgłoszeniu" "$(cat "$SB/ekran.txt")" "This problem was reported"
zbierz
# kolejka podmieniona dowiązaniem: instalator niczego przez nie nie dopisuje
rm -f "$(teld)/outbox.jsonl"; ln -s "$SB/gdzie-indziej.jsonl" "$(teld)/outbox.jsonl"
( cd "$SB/KANAREK-CWD-m5t" && printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1 )
check "kolejka jako dowiązanie: nic nie zapisane" [ ! -e "$SB/gdzie-indziej.jsonl" ]
rm -f "$(teld)/outbox.jsonl"

t_begin "Raporty: wyłączniki zamykają wysyłkę"
sb_new tel-flaga; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
printf '\n' | srun "$SB/start.sh" --no-telemetry > "$SB/ekran.txt" 2>&1; rc=$?
E=$(cat "$SB/ekran.txt")
eq "--no-telemetry: kod 0" "$rc" "0"
has "--no-telemetry: jedno zdanie potwierdzenia" "$E" "Usage and error reports are off (--no-telemetry). You can turn them on later in Settings › About."
hasnt "--no-telemetry: bez dwóch zdań" "$E" "$S1"
hasnt "--no-telemetry: bez klawisza t" "$E" "[t] turn reports off"
eq "--no-telemetry: zero wysyłek" "$(sends)" "0"
check "--no-telemetry: zero wierszy (brak kolejki)" [ ! -e "$(teld)/outbox.jsonl" ]
check "--no-telemetry: brak identyfikatora" [ ! -e "$(teld)/install-id" ]
check "--no-telemetry: plik blokady" [ -f "$(teld)/disabled" ]
eq "--no-telemetry: stan wyłączony" "$(cat "$(teld)/state.json" 2>/dev/null)" '{"enabled":false,"noticeShown":"installer","noticeVersion":1}'
has "--no-telemetry: zgoda s.telemetry off" "$(cat "$SB/home/.modular-context/setup/consents.tsv")" "s.telemetry	off"
# kolejny przebieg bez opcji: wyłączone zostaje (plik blokady)
printf '\n' | srun "$SB/start.sh" > "$SB/ekran2.txt" 2>&1
eq "po --no-telemetry kolejny przebieg: zero wysyłek" "$(sends)" "0"
has "po --no-telemetry: powód z pliku" "$(cat "$SB/ekran2.txt")" "Usage and error reports are off (turned off by a file on this Mac)."

sb_new tel-klawisz-t; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
printf 't\n\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
E=$(cat "$SB/ekran.txt")
eq "klawisz t: kod 0" "$rc" "0"
has "klawisz t: potwierdzenie" "$E" "Reports are off. You can turn them on later in Settings › About."
eq "klawisz t: zero wysyłek" "$(sends)" "0"
check "klawisz t: zero wierszy" [ ! -e "$(teld)/outbox.jsonl" ]
check "klawisz t: brak identyfikatora" [ ! -e "$(teld)/install-id" ]
check "klawisz t: plik blokady" [ -f "$(teld)/disabled" ]
sb_new tel-klawisz-t-stop; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
printf 't\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
eq "t, potem koniec wejścia: kod 30" "$rc" "30"
check "t, potem koniec wejścia: niczego nie zapisano" [ ! -e "$(teld)" ]

for zm in DO_NOT_TRACK=1 DO_NOT_TRACK=yes MO_TELEMETRY=off MO_TELEMETRY=0 MODULAROS_TELEMETRY_DISABLED=1; do
  sb_new "tel-env-${zm%%=*}-${zm#*=}"; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1 "$zm")
  printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1
  eq "$zm: zero wysyłek" "$(sends)" "0"
  check "$zm: zero wierszy" [ ! -e "$(teld)/outbox.jsonl" ]
  check "$zm: brak identyfikatora" [ ! -e "$(teld)/install-id" ]
  has "$zm: zdanie z nazwą zmiennej" "$(cat "$SB/ekran.txt")" "Usage and error reports are off (${zm%%=*} is set in your shell)."
done
eq "zmienna: stan zapisany jako wyłączony" "$(cat "$(teld)/state.json" 2>/dev/null)" '{"enabled":false,"noticeShown":"installer","noticeVersion":1}'
for zm in DO_NOT_TRACK=0 DO_NOT_TRACK=false MO_TELEMETRY=1; do
  sb_new "tel-env-wl-${zm%%=*}-${zm#*=}"; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1 "$zm")
  printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1
  eq "$zm niczego nie wyłącza (jedna wysyłka)" "$(sends)" "1"
  zbierz
done

sb_new tel-blokada; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; : > "$(teld)/disabled"; printf '{"enabled":true,"noticeShown":"installer","noticeVersion":1}\n' > "$(teld)/state.json"
printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1
eq "plik blokady: zero wysyłek" "$(sends)" "0"
check "plik blokady: zero wierszy" [ ! -e "$(teld)/outbox.jsonl" ]
check "plik blokady: brak identyfikatora" [ ! -e "$(teld)/install-id" ]
has "plik blokady: zdanie" "$(cat "$SB/ekran.txt")" "turned off by a file on this Mac"
# Plik blokady jako dowiązanie, także wiszące: wyłącza tak samo, a przez dowiązanie nic nie jest zapisywane.
sb_new tel-blokada-dowiazanie; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; ln -s "$SB/cel-blokady" "$(teld)/disabled"
printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
eq "blokada jako wiszące dowiązanie: kod 0" "$rc" "0"
eq "blokada jako wiszące dowiązanie: zero wysyłek" "$(sends)" "0"
check "blokada jako wiszące dowiązanie: zero wierszy" [ ! -e "$(teld)/outbox.jsonl" ]
check "blokada jako wiszące dowiązanie: brak identyfikatora" [ ! -e "$(teld)/install-id" ]
has "blokada jako wiszące dowiązanie: zdanie" "$(cat "$SB/ekran.txt")" "turned off by a file on this Mac"
check "blokada jako wiszące dowiązanie: dowiązanie zostaje, cel nie powstał" [ -L "$(teld)/disabled" -a ! -e "$SB/cel-blokady" ]
printf 't\n\n' | srun "$SB/start.sh" --no-telemetry > /dev/null 2>&1
eq "blokada jako wiszące dowiązanie, --no-telemetry i t: zero wysyłek" "$(sends)" "0"
check "blokada jako wiszące dowiązanie, --no-telemetry i t: cel nie powstał" [ ! -e "$SB/cel-blokady" ]
# Katalog raportów jako dowiązanie do innego katalogu: nieużywany (ani zapis wyboru, ani wiersze, ani wysyłka).
sb_new tel-katalog-dowiazanie; z_tokenem "$START" "$SB/start.sh"; st su_fail; st tel_down; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$SB/inny-katalog" "$SB/home/.modular-context"; ln -s "$SB/inny-katalog" "$(teld)"
printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1
unst tel_down
printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1
printf 't\n\n' | srun "$SB/start.sh" > /dev/null 2>&1
eq "katalog raportów jako dowiązanie: katalog docelowy pusty" "$(ls -A "$SB/inny-katalog" | wc -l | tr -d ' ')" "0"
# wyłączenie nie czyści niczego przez dowiązanie katalogu
printf 'cudzy\n' > "$SB/inny-katalog/outbox.jsonl"
printf '\n' | srun "$SB/start.sh" --no-telemetry > /dev/null 2>&1
eq "katalog raportów jako dowiązanie: zero wysyłek" "$(sends)" "0"
eq "katalog raportów jako dowiązanie, --no-telemetry: plik w celu dowiązania nietknięty" "$(cat "$SB/inny-katalog/outbox.jsonl")" "cudzy"
check "katalog raportów jako dowiązanie: dowiązanie zostaje" [ -L "$(teld)" ]
sb_new tel-stan-wyl; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; printf '{"enabled":false,"noticeShown":"app","noticeVersion":1}\n' > "$(teld)/state.json"
printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1
eq "stan „wyłączone” w pliku: zero wysyłek" "$(sends)" "0"
has "stan „wyłączone” w pliku: zdanie od startu" "$(cat "$SB/ekran.txt")" "Usage and error reports are off on this Mac. You can turn them on later in Settings › About."
hasnt "stan „wyłączone” w pliku: bez klawisza t" "$(cat "$SB/ekran.txt")" "[t] turn reports off"
hasnt "stan „wyłączone” w pliku: plan --json bez notice" "$(srun "$SB/start.sh" plan --json 2>/dev/null)" '"notice"'
eq "stan „wyłączone” w pliku: instalator go nie przestawia" "$(cat "$(teld)/state.json")" '{"enabled":false,"noticeShown":"app","noticeVersion":1}'
# Raporty wyłączone w aplikacji po instalacji: usługa zapisuje to w pliku stanu (z identyfikatorem wyłączenia),
# a kolejny przebieg instalatora nie wysyła już raportu.
sb_new tel-wyl-w-aplikacji; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1
eq "wyłączenie w aplikacji: pierwszy przebieg wysyła raport" "$(sends)" "1"
printf '{"enabled":false,"offId":"%s","noticeShown":"installer","noticeVersion":1}\n' "0123456789abcdef0123456789abcdef" > "$(teld)/state.json"
printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1
eq "wyłączenie w aplikacji: kolejny przebieg nie wysyła raportu" "$(sends)" "1"
has "wyłączenie w aplikacji: zdanie od startu" "$(cat "$SB/ekran.txt")" "Usage and error reports are off on this Mac."
# Każde wyłączenie czyści kolejkę z oczekujących zdarzeń automatycznych (skrzynka, pliki przejęte przez usługę i jej
# zbiór). Zgłoszenia człowieka (klasa K: feedback_submitted, survey sent) zostają, w dowolnej kolejności kluczy.
WA='{"v":1,"src":"installer","event":"install_finished","timestamp":"2026-11-15T12:00:00Z","properties":{"result":"ok"}}'
WK1='{"v":1,"src":"app","event":"feedback_submitted","timestamp":"2026-11-15T12:00:00Z","properties":{"report_id":"r1"},"seal":"s"}'
WK2='{"src":"service","v":1,"timestamp":"2026-11-15T12:00:00Z","event":"survey sent","properties":{}}'
kolejka_pelna() {
  local f
  mkdir -p "$(teld)"
  for f in outbox.jsonl outbox.spool.jsonl outbox.4242.1763208000000.0.claim; do printf '%s\n' "$WA" "$WK1" "$WA" "$WK2" > "$(teld)/$f"; done
  printf '%s\n' "$WA" > "$(teld)/outbox.4242.1763208000000.1.claim"
}
kolejka_po() { # nazwy plików kolejki i liczba wierszy A / K w każdym
  local f
  for f in $(ls -A "$(teld)" 2>/dev/null | grep '^outbox' | LC_ALL=C sort); do
    printf '%s:%s:%s ' "$f" "$(grep -c '"event":"install_finished"' "$(teld)/$f")" "$(grep -cE '"event":"(feedback_submitted|survey sent)"' "$(teld)/$f")"
  done
}
PO_CZYSZCZENIU="outbox.4242.1763208000000.0.claim:0:2 outbox.jsonl:0:2 outbox.spool.jsonl:0:2 "
for wyl in flaga t DO_NOT_TRACK=1 blokada stan; do
  sb_new "tel-czysci-$wyl"; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1); kolejka_pelna; we='\n'
  case $wyl in
    flaga) set -- --no-telemetry ;;
    t) set --; we='t\n\n' ;;
    blokada) set --; : > "$(teld)/disabled" ;;
    stan) set --; printf '{"enabled":false,"noticeShown":"app","noticeVersion":1}\n' > "$(teld)/state.json" ;;
    *) set --; XENV+=("$wyl") ;;
  esac
  printf "$we" | srun "$SB/start.sh" "$@" > /dev/null 2>&1; set --
  eq "wyłączenie ($wyl): zero wysyłek" "$(sends)" "0"
  eq "wyłączenie ($wyl): bez wierszy automatycznych, zgłoszenia K zostają" "$(kolejka_po)" "$PO_CZYSZCZENIU"
done
eq "wyłączenie: kolejka po czyszczeniu 0600" "$(tryb "$(teld)/outbox.jsonl")" "600"
eq "wyłączenie: wiersze K bez zmian" "$(sed -n 1p "$(teld)/outbox.jsonl")|$(sed -n 2p "$(teld)/outbox.jsonl")" "$WK1|$WK2"
check "wyłączenie: bez plików tymczasowych" [ -z "$(ls -A "$(teld)" | grep '^\.purge')" ]
sb_new tel-czysci-sucho; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1); kolejka_pelna
srun "$SB/start.sh" --dry-run --no-telemetry > /dev/null 2>&1
eq "na sucho z --no-telemetry: kolejka bez zmian (na sucho nic się nie zmienia)" "$(kolejka_po)" \
  "outbox.4242.1763208000000.0.claim:2:2 outbox.4242.1763208000000.1.claim:1:0 outbox.jsonl:2:2 outbox.spool.jsonl:2:2 "
# Kolejka jako dowiązanie albo potok: nietknięta, bez zawieszenia.
sb_new tel-czysci-dowiazanie; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; printf '%s\n' "$WA" > "$SB/cel-kolejki"; ln -s "$SB/cel-kolejki" "$(teld)/outbox.jsonl"
printf '\n' | srun "$SB/start.sh" --no-telemetry > /dev/null 2>&1
check "wyłączenie, kolejka jako dowiązanie: dowiązanie zostaje" [ -L "$(teld)/outbox.jsonl" ]
eq "wyłączenie, kolejka jako dowiązanie: cel nietknięty" "$(cat "$SB/cel-kolejki")" "$WA"
sb_new tel-czysci-potok; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1 MO_TELEMETRY=off)
mkdir -p "$(teld)"; mkfifo "$(teld)/outbox.spool.jsonl"
cicho() { printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1; }
w_limicie 40 "$(teld)/outbox.spool.jsonl" cicho
eq "wyłączenie, zbiór usługi jako potok: bez zawieszenia" "$WISI" "0"
check "wyłączenie, zbiór usługi jako potok: potok zostaje" [ -p "$(teld)/outbox.spool.jsonl" ]
rm -f "$(teld)/outbox.spool.jsonl"
XENV=()

t_begin "Raporty: wyłączenie w trakcie przebiegu zatrzymuje zapis wyboru, wysyłkę i dopisanie do kolejki"
# Plik blokady (także wiszące dowiązanie) albo „wyłączone” w pliku stanu pojawia się po starcie instalatora: gdy plan
# czeka na Enter (atrapa system_profiler), w trakcie kroku (atrapa softwareupdate) albo w czasie wysyłki, która się
# nie udała (atrapa curl). Wynik: brak identyfikatora i nadpisanego stanu, zero wysyłek po wyłączeniu, w kolejce
# tylko zgłoszenia K (wiersze automatyczne wyczyszczone, wiersze tego przebiegu nie dopisane).
STAN_WYL='{"enabled":false,"noticeShown":"app","noticeVersion":1}'
for chwila in plan krok wysylka; do
  for rodzaj in blokada dowiazanie stan; do
    sb_new "tel-wtrakcie-$chwila-$rodzaj"; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1); kolejka_pelna
    case $chwila in plan) hak=system_profiler ;; krok) hak=softwareupdate ;; wysylka) hak=wysylka; st tel_down ;; esac
    case $rodzaj in
      blokada) printf '.modular-context/telemetry/disabled\n' > "$SB/stan/zaloz_$hak" ;;
      dowiazanie) printf '@.modular-context/telemetry/disabled\n' > "$SB/stan/zaloz_$hak" ;;
      stan) printf '.modular-context/telemetry/state.json\n%s\n' "$STAN_WYL" > "$SB/stan/zaloz_$hak" ;;
    esac
    printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
    n="wyłączenie w trakcie ($chwila, $rodzaj)"
    eq "$n: kod 0" "$rc" "0"
    case $rodzaj in
      blokada) check "$n: atrapa założyła plik blokady" [ -f "$(teld)/disabled" ] ;;
      dowiazanie) check "$n: atrapa założyła wiszące dowiązanie, cel nie powstał" [ -L "$(teld)/disabled" -a ! -e "$SB/home/.cel-ktorego-nie-ma" ] ;;
      stan) eq "$n: stan „wyłączone” zostaje, instalator go nie nadpisuje" "$(cat "$(teld)/state.json" 2>/dev/null)" "$STAN_WYL" ;;
    esac
    if [ $chwila = wysylka ]; then eq "$n: jedna próba wysyłki (wyłączenie przyszło w jej trakcie)" "$(sends)" "1"
    else eq "$n: zero wysyłek" "$(sends)" "0"; fi
    eq "$n: kolejka bez wierszy automatycznych i bez wierszy przebiegu, zgłoszenia K zostają" "$(kolejka_po)" "$PO_CZYSZCZENIU"
    [ $chwila = plan ] && check "$n: brak identyfikatora" [ ! -e "$(teld)/install-id" ]
    [ $chwila = plan ] && [ $rodzaj = blokada ] && check "$n: brak pliku stanu „włączone”" [ ! -e "$(teld)/state.json" ]
    hasnt "$n: bez zdania o zgłoszeniu" "$(cat "$SB/ekran.txt")" "This problem was reported"
  done
done
# porażka kroku po wyłączeniu w trakcie: też nic nie wychodzi
sb_new tel-wtrakcie-porazka; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1); st su_fail
printf '.modular-context/telemetry/disabled\n' > "$SB/stan/zaloz_softwareupdate"
printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; rc=$?
eq "wyłączenie w trakcie, porażka kroku: kod 20, zero wysyłek, bez kolejki" "$rc|$(sends)|$([ -e "$(teld)/outbox.jsonl" ] && echo jest)" "20|0|"
# klawisz t, a w czasie pytania o plan pojawił się plik blokady: wybór człowieka i tak zostaje zapisany
sb_new tel-wtrakcie-plan-t; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
printf '.modular-context/telemetry/disabled\n' > "$SB/stan/zaloz_system_profiler"
printf 't\n\n' | srun "$SB/start.sh" > /dev/null 2>&1
eq "klawisz t i blokada w trakcie: zero wysyłek, plik blokady" "$(sends)|$([ -f "$(teld)/disabled" ] && echo jest)" "0|jest"
has "klawisz t i blokada w trakcie: zgoda s.telemetry off zapisana" "$(cat "$SB/home/.modular-context/setup/consents.tsv" 2>/dev/null)" "s.telemetry	off"
eq "klawisz t i blokada w trakcie: stan wyłączony" "$(cat "$(teld)/state.json" 2>/dev/null)" '{"enabled":false,"noticeShown":"installer","noticeVersion":1}'
XENV=()

t_begin "Raporty: Ctrl-C przed przyjęciem planu = zero połączeń; po przyjęciu jedna paczka „aborted”"
# Prawdziwy SIGINT do całej grupy procesów (jak Ctrl-C w Terminalu); wejście z kolejki FIFO trzymanej otwartej.
ctrl_c() { # wzorzec [wejście]: czekaj na wiersz pasujący do wzorca (grep -E), potem SIGINT do grupy; wynik: $RC
  local napis=$1 i pid
  mkfifo "$SB/fifo"
  set -m
  env -i HOME="$SB/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TERM=dumb \
    MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW="$NOW" MO_SETUP_WAIT=0 MO_SETUP_ASSUME_TTY=1 \
    MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR" \
    /bin/bash "$SB/start.sh" < "$SB/fifo" > "$SB/ekran.txt" 2>&1 &
  pid=$!
  set +m
  exec 7> "$SB/fifo"
  [ -n "${2:-}" ] && printf '%s' "$2" >&7
  i=0; while [ $i -lt 300 ] && ! grep -qE -- "$napis" "$SB/ekran.txt" 2>/dev/null; do sleep 0.1; i=$((i+1)); done
  sleep 0.3
  kill -INT -- "-$pid" 2>/dev/null
  wait "$pid"; RC=$?
  exec 7>&-
}
sb_new tel-ctrlc-plan; z_tokenem "$START" "$SB/start.sh"
ctrl_c '\[t\] turn reports off' 
check "Ctrl-C przy planie: proces zakończony sygnałem albo kodem 30" [ "$RC" -ne 0 ]
eq "Ctrl-C przy planie: zero połączeń" "$(sends)" "0"
check "Ctrl-C przy planie: zero plików raportów" [ ! -e "$(teld)" ]
sb_new tel-ctrlc-krok; z_tokenem "$START" "$SB/start.sh"; st step_wait
ctrl_c '^  \$ sudo softwareupdate -i' $'\n'
eq "Ctrl-C w trakcie kroku: kod 30" "$RC" "30"
eq "Ctrl-C w trakcie kroku: jedna paczka" "$(sends)" "1"
has "Ctrl-C w trakcie kroku: koniec aborted" "$(zadania)" '"result":"aborted"'
has "Ctrl-C w trakcie kroku: zdanie o przerwaniu" "$(cat "$SB/ekran.txt")" "Stopped. Run the same line again to continue"
zbierz

t_begin "Raporty: tryb --json niesie notice i niczego nie wysyła"
out=$(srun "$START" --help 2>&1)
for pol in plan fix run; do has "--help: $pol z --no-telemetry" "$(printf '%s\n' "$out" | grep "modularos-setup $pol ")" "[--no-telemetry]"; done
sb_new tel-json; z_tokenem "$START" "$SB/start.sh"; XENV=()
out=$(srun "$SB/start.sh" plan --json 2>/dev/null)
first=$(printf '%s\n' "$out" | head -1)
has "plan --json: notice w zdarzeniu start" "$first" "\"notice\":{\"text\":\"$S1 It never sends"
has "plan --json: adres i wyłącznik" "$first" '"turn_off":"Turn it off now with --no-telemetry, or later in Settings › About.","must_show":true}'
printf '%s\n' "$out" > "$SB/plan.ndjson"
check "plan --json: każdy wiersz to JSON" json_lines_ok "$SB/plan.ndjson"
out=$(srun "$SB/start.sh" fix brew-path --json --dry-run 2>/dev/null)
has "fix --json: notice" "$(printf '%s\n' "$out" | head -1)" '"must_show":true'
out=$(srun "$SB/start.sh" plan --json --no-telemetry 2>/dev/null)
hasnt "plan --json --no-telemetry: bez notice" "$out" '"notice"'
eq "--json: zero wysyłek" "$(sends)" "0"
check "--json: zero plików raportów" [ ! -e "$(teld)" ]
out=$(XENV=(); srun "$SB/start.sh" fix brew-path --json --no-telemetry 2>/dev/null)
check "fix --json --no-telemetry: wybór zapisany plikiem blokady" [ -f "$(teld)/disabled" ]
check "fix --json --no-telemetry: zero wierszy" [ ! -e "$(teld)/outbox.jsonl" ]
eq "fix --json --no-telemetry: zero wysyłek" "$(sends)" "0"

t_begin "Raporty: curl | bash z przejściem na silnik z pobranego kodu, jedna paczka na końcu"
cfg_tokenu() { # katalog repo-szablonu, token [host]: telemetry/config.json pobranego kodu
  mkdir -p "$1/telemetry"
  printf '{\n  "host": "%s",\n  "projectToken": "%s",\n  "controlFlag": "telemetry-control",\n  "pulseSurveyId": ""\n}\n' "${3:-$THOST}" "$2" > "$1/telemetry/config.json"
}
# pobrany kod ma pusty token: silnik z kodu nie przyjmuje tokenu ze środowiska, przebieg nie wysyła niczego
sb_rura tel-rura-pusty
z_tokenem "$SB/start.sh" "$SB/start-tok.sh"; cfg_tokenu "$SB/atrapy/repo-szablon" ""
printf '\n' > "$SB/tty"
prun "$SB/start-tok.sh" "$SB/tty" > "$SB/ekran.txt" 2>&1; rc=$?
eq "rura, pusty token w pobranym kodzie: kod 0" "$rc" "0"
has "rura, pusty token w pobranym kodzie: przejście na silnik z kodu" "$(cat "$SB/ekran.txt")" "Continuing with the setup tool from the downloaded code"
eq "rura, pusty token w pobranym kodzie: zero wysyłek" "$(sends)" "0"
check "rura, pusty token w pobranym kodzie: bez kolejki" [ ! -e "$(teld)/outbox.jsonl" ]
# silnik z repo z MO_SETUP_REEXEC i tokenem w środowisku, gdy repo ma pusty token: zero połączeń
sb_new tel-reexec-env; st su_fail
XENV=(MO_SETUP_ASSUME_TTY=1 MO_SETUP_REEXEC=1 MO_SETUP_ACCEPTED=1 "MO_SETUP_TEL_TOKEN=$TOK" "MO_SETUP_TEL_HOST=$THOST" MO_SETUP_TEL_RUN=1)
mkdir -p "$(teld)"; printf '01234567-89ab-4cde-8f01-23456789abcd\n' > "$(teld)/install-id"
printf '\n' | eng run --phase bootstrap > /dev/null 2>&1
eq "silnik z repo (pusty token) z tokenem przejścia w środowisku: zero wysyłek" "$(sends)" "0"
check "silnik z repo (pusty token): bez kolejki" [ ! -e "$(teld)/outbox.jsonl" ]
XENV=()

sb_rura tel-rura
z_tokenem "$SB/start.sh" "$SB/start-tok.sh"; cfg_tokenu "$SB/atrapy/repo-szablon" "$TOK"
printf '\n' > "$SB/tty"; st env_dump
prun "$SB/start-tok.sh" "$SB/tty" > "$SB/ekran.txt" 2>&1; rc=$?
eq "rura z tokenem: kod 0" "$rc" "0"
has "rura z tokenem: przejście na silnik z kodu" "$(cat "$SB/ekran.txt")" "Continuing with the setup tool from the downloaded code"
eq "rura z tokenem: dokładnie jedna paczka (po przejściu)" "$(sends)" "1"
Z=$(zadania)
has "rura z tokenem: kroki sprzed przejścia" "$Z" '"step":"clt","state":"ok"'
has "rura z tokenem: kroki po przejściu" "$Z" '"step":"app","state":"ok"'
eq "rura z tokenem: informacja pokazana raz" "$(grep -o '"event":"telemetry_notice_shown"' "$SB/stan/tel-requests" | wc -l | tr -d ' ')" "1"
has "rura z tokenem: koniec ok" "$Z" '"result":"ok"'
zbierz
n_po=$(sed -n '/^CALL /p' "$SB/stan/env-dump" 2>/dev/null | wc -l | tr -d ' ')
check "rura z tokenem: atrapy wołane także po przejściu ($n_po wywołań)" [ "${n_po:-0}" -gt 5 ]
eq "rura z tokenem: procesy potomne nie dostają zmiennych MO_SETUP_TEL_*" "$(grep -c '^MO_SETUP_TEL_' "$SB/stan/env-dump" 2>/dev/null | tr -d ' ')" "0"
# start.sh i pobrany kod niosą różne tokeny albo różne hosty: silnik z kodu nie przyjmuje żadnego, nic nie wychodzi.
INNY_TOK="ph""c_$(printf 'Pobrany%.0s' 1 2 3 4)Kod0"
for wariant in token host pusty-start; do
  sb_rura "tel-rura-rozne-$wariant"; printf '\n' > "$SB/tty"
  case $wariant in
    token) z_tokenem "$SB/start.sh" "$SB/start-tok.sh"; cfg_tokenu "$SB/atrapy/repo-szablon" "$INNY_TOK" ;;
    host) z_tokenem "$SB/start.sh" "$SB/start-tok.sh"; cfg_tokenu "$SB/atrapy/repo-szablon" "$TOK" "https://inny-host.invalid" ;;
    pusty-start) cp "$SB/start.sh" "$SB/start-tok.sh"; cfg_tokenu "$SB/atrapy/repo-szablon" "$TOK" ;;
  esac
  prun "$SB/start-tok.sh" "$SB/tty" > "$SB/ekran.txt" 2>&1
  has "rura, różne $wariant: przejście na silnik z kodu" "$(cat "$SB/ekran.txt")" "Continuing with the setup tool from the downloaded code"
  eq "rura, różne $wariant: zero wysyłek" "$(sends)" "0"
  check "rura, różne $wariant: bez kolejki" [ ! -e "$(teld)/outbox.jsonl" ]
done

# Silnik z pobranego kodu dostaje zgodę z pierwszego procesu (MO_SETUP_TEL_RUN=1, ważny identyfikator, token równy
# konfiguracji kodu), ale wyłącznik widoczny przy jego starcie wygrywa: zero wysyłek i brak kolejki. Pierwszy przypadek
# (bez wyłącznika) to kontrola: ten sam układ wysyła jedną paczkę.
for wyl in brak blokada dowiazanie stan DO_NOT_TRACK=1 MO_TELEMETRY=off; do
  sb_new "tel-kod-wylacznik-${wyl%%=*}"; st su_fail
  mkdir -p "$SB/kod/enabler/bin"; cp "$ENGINE" "$SB/kod/enabler/bin/modularos-setup"; cfg_tokenu "$SB/kod" "$TOK"
  mkdir -p "$(teld)"; printf '01234567-89ab-4cde-8f01-23456789abcd\n' > "$(teld)/install-id"
  XENV=(MO_SETUP_ASSUME_TTY=1 MO_SETUP_REEXEC=1 MO_SETUP_ACCEPTED=1 "MO_SETUP_TEL_TOKEN=$TOK" "MO_SETUP_TEL_HOST=$THOST" MO_SETUP_TEL_RUN=1)
  case $wyl in
    brak) ;;
    blokada) : > "$(teld)/disabled" ;;
    dowiazanie) ln -s "$SB/cel-blokady" "$(teld)/disabled" ;;
    stan) printf '{"enabled":false,"noticeShown":"app","noticeVersion":1}\n' > "$(teld)/state.json" ;;
    *) XENV+=("$wyl") ;;
  esac
  printf '\n' | ENG_PATH="$SB/kod/enabler/bin/modularos-setup" eng run --phase bootstrap > "$SB/ekran.txt" 2>&1; rc=$?
  eq "silnik z kodu, wyłącznik $wyl: kod 20 (porażka kroku)" "$rc" "20"
  if [ $wyl = brak ]; then eq "silnik z kodu bez wyłącznika (kontrola): jedna wysyłka" "$(sends)" "1"; zbierz
  else
    eq "silnik z kodu, wyłącznik $wyl: zero wysyłek" "$(sends)" "0"
    check "silnik z kodu, wyłącznik $wyl: brak outbox.jsonl" [ ! -e "$(teld)/outbox.jsonl" ]
  fi
done
XENV=()

t_begin "Raporty: zmienne nagłówka ze środowiska nie zastępują nagłówka start.sh"
sb_new tel-naglowek-env; z_tokenem "$START" "$SB/start.sh"; st su_fail
INNY="ph""c_$(printf 'Inny%.0s' 1 2 3 4 5 6)Token0"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_SETUP_AS_START=1 "MO_TEL_TOKEN=$INNY" "MO_TEL_HOST=https://inny.invalid")
printf '\n' | srun "$SB/start.sh" > /dev/null 2>&1
eq "start.sh z obcymi zmiennymi nagłówka w środowisku: jedna wysyłka" "$(sends)" "1"
has "start.sh: token z nagłówka" "$(zadania)" "\"api_key\":\"$TOK\""
hasnt "start.sh: bez tokenu ze środowiska" "$(zadania)" "$INNY"
has "start.sh: host z nagłówka" "$(calls)" "SEND curl $THOST/batch/"
XENV=()
zbierz

t_begin "Raporty: pliki w katalogu raportów, które nie są zwykłymi plikami, i wartości spoza schematu"
pelny() { printf '\n' | srun "$SB/start.sh" > "$SB/ekran.txt" 2>&1; }
plan_json() { srun "$SB/start.sh" plan --json > "$SB/plan.ndjson" 2>/dev/null; }
# plik stanu jako potok nazwany: ani plan, ani przebieg nie wiszą
sb_new tel-fifo-stan; z_tokenem "$START" "$SB/start.sh"; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; mkfifo "$(teld)/state.json"
w_limicie 20 "$(teld)/state.json" plan_json
eq "state.json jako potok: plan --json nie wisi" "$WISI" "0"
has "state.json jako potok: plan --json z notice" "$(head -1 "$SB/plan.ndjson")" '"must_show":true'
w_limicie 40 "$(teld)/state.json" pelny
eq "state.json jako potok: przebieg instalatora nie wisi" "$WISI" "0"
eq "state.json jako potok: jedna wysyłka" "$(sends)" "1"
check "state.json jako potok: po przyjęciu planu zwykły plik stanu" [ -f "$(teld)/state.json" ]
zbierz
# kolejka jako potok nazwany, serwer nie przyjmuje paczki: bez zawieszenia i bez zapisu
sb_new tel-fifo-kolejka; z_tokenem "$START" "$SB/start.sh"; st su_fail; st tel_down; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; mkfifo "$(teld)/outbox.jsonl"
w_limicie 40 "$(teld)/outbox.jsonl" pelny
eq "outbox.jsonl jako potok: przebieg nie wisi" "$WISI" "0"
eq "outbox.jsonl jako potok: jedna próba wysyłki" "$(sends)" "1"
check "outbox.jsonl jako potok: nadal potok (nic nie podmienione)" [ -p "$(teld)/outbox.jsonl" ]
rm -f "$(teld)/outbox.jsonl"
# wersja systemu z kanarkiem: os_version nie trafia do żądania
sb_new tel-sw-vers; z_tokenem "$START" "$SB/start.sh"; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
st macos "26.1/Users/x/KANAREK-OS-mbp.tailabc.ts.net"
pelny
eq "sw_vers z kanarkiem: jedna wysyłka" "$(sends)" "1"
hasnt "sw_vers z kanarkiem: żądanie bez kanarka" "$(zadania)" "KANAREK"
hasnt "sw_vers z kanarkiem: bez os_version" "$(zadania)" '"os_version"'
zbierz
# identyfikator instalacji z treścią spoza UUID: nowy identyfikator, stara treść nie wychodzi
sb_new tel-id-obcy; z_tokenem "$START" "$SB/start.sh"; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; printf 'KANAREK-ID-/Users/x\n' > "$(teld)/install-id"
pelny
ID=$(cat "$(teld)/install-id" 2>/dev/null)
eq "install-id spoza UUID: jedna wysyłka" "$(sends)" "1"
hasnt "install-id spoza UUID: żądanie bez kanarka" "$(zadania)" "KANAREK"
check "install-id spoza UUID: nowy losowy UUID v4" uuid4 "$ID"
has "install-id spoza UUID: distinct_id = nowy identyfikator" "$(zadania)" "\"distinct_id\":\"$ID\""
zbierz
# wiersze przebiegu podane silnikowi z pobranego kodu: przechodzą tylko zdarzenia i właściwości ze schematu
sb_new tel-wstrzykniete; st su_fail
mkdir -p "$SB/kod/enabler/bin"; cp "$ENGINE" "$SB/kod/enabler/bin/modularos-setup"; cfg_tokenu "$SB/kod" "$TOK"
mkdir -p "$(teld)"; printf '01234567-89ab-4cde-8f01-23456789abcd\n' > "$(teld)/install-id"
W='{"v":1,"src":"installer","event":' C='"timestamp":"2026-11-15T12:00:00Z","properties":{'
WIERSZE="$W\"install_started\",$C\"phase\":\"bootstrap\",\"engine_version\":\"1.0.0\",\"resumed\":true}}
$W\"install_step_finished\",$C\"step\":\"clt\",\"state\":\"ok\",\"hostname\":\"KANAREK-mbp.tailabc.ts.net\"}}
$W\"kanarek_zdarzenie\",$C\"step\":\"clt\",\"state\":\"ok\"}}
$W\"install_step_finished\",$C\"step\":\"KANAREK-krok\",\"state\":\"ok\"}}
$W\"install_finished\",$C\"result\":\"ok\",\"steps_ok\":99}}
$W\"install_finished\",$C\"result\":\"ok\",\"steps_ok\":48600123456}}
$W\"install_finished\",$C\"result\":\"ok\",\"steps_failed\":21}}
$W\"install_step_finished\",$C\"step\":\"mac\",\"state\":\"already\",\"duration\":\"lt_1s\",\"attempt\":7}}"
# Ostatni wiersz bez nowej linii: następny wiersz tego przebiegu nie skleja się z nim (obydwa przechodzą).
XENV=(MO_SETUP_ASSUME_TTY=1 MO_SETUP_REEXEC=1 MO_SETUP_ACCEPTED=1 "MO_SETUP_TEL_TOKEN=$TOK" "MO_SETUP_TEL_HOST=$THOST" MO_SETUP_TEL_RUN=1 "MO_SETUP_TEL_ROWS=$WIERSZE"
      MO_SETUP_TEL_OK=48600123456 MO_SETUP_TEL_FAILED=19)
printf '\n' | ENG_PATH="$SB/kod/enabler/bin/modularos-setup" eng run --phase bootstrap > /dev/null 2>&1
XENV=()
Z=$(zadania)
eq "wiersze z zewnątrz: jedna wysyłka" "$(sends)" "1"
has "wiersze z zewnątrz: poprawny wiersz przechodzi" "$Z" '"phase":"bootstrap","engine_version":"1.0.0","resumed":true'
hasnt "wiersze z zewnątrz: bez nieznanej właściwości" "$Z" '"hostname"'
hasnt "wiersze z zewnątrz: bez nieznanego zdarzenia" "$Z" "kanarek_zdarzenie"
hasnt "wiersze z zewnątrz: bez kanarka" "$Z" "KANAREK"
hasnt "wiersze z zewnątrz: bez liczby spoza zakresu (99)" "$Z" '"steps_ok":99'
hasnt "wiersze z zewnątrz: bez ciągu cyfr jak numer telefonu" "$Z" '48600123456'
hasnt "wiersze z zewnątrz: bez liczby spoza zakresu (21)" "$Z" '"steps_failed":21'
has "wiersze z zewnątrz: ostatni wiersz bez nowej linii przechodzi" "$Z" '"step":"mac","state":"already","duration":"lt_1s","attempt":7'
eq "wiersze z zewnątrz: wiersz kroku tego przebiegu też przechodzi (clt)" "$(grep -o '"step":"clt"' "$SB/stan/tel-requests" | wc -l | tr -d ' ')" "1"
has "liczniki spoza zakresu ze środowiska: koniec przebiegu nadal wychodzi" "$Z" '"event":"install_finished","timestamp":"2026-11-15T12:00:00Z","properties":{"schema_version"'
has "liczniki spoza zakresu ze środowiska: steps_ok liczone od zera" "$Z" '"result":"failed","steps_ok":0,"steps_failed":20'
zbierz
# Silnik z pobranego kodu, katalog raportów jako dowiązanie do katalogu z poprawnym identyfikatorem: przebieg nie
# trwa dalej, identyfikator spod dowiązania nie wychodzi.
sb_new tel-reexec-katalog-dowiazanie
mkdir -p "$SB/kod/enabler/bin"; cp "$ENGINE" "$SB/kod/enabler/bin/modularos-setup"; cfg_tokenu "$SB/kod" "$TOK"
OBCY_ID=89abcdef-0123-4567-89ab-0123456789ab
mkdir -p "$SB/inny-katalog" "$SB/home/.modular-context"; printf '%s\n' "$OBCY_ID" > "$SB/inny-katalog/install-id"
ln -s "$SB/inny-katalog" "$(teld)"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_SETUP_REEXEC=1 MO_SETUP_ACCEPTED=1 "MO_SETUP_TEL_TOKEN=$TOK" "MO_SETUP_TEL_HOST=$THOST" MO_SETUP_TEL_RUN=1)
printf '\n' | ENG_PATH="$SB/kod/enabler/bin/modularos-setup" eng run --phase bootstrap > /dev/null 2>&1
st su_fail
printf '\n' | ENG_PATH="$SB/kod/enabler/bin/modularos-setup" eng run --phase bootstrap > /dev/null 2>&1
XENV=()
eq "silnik z kodu, katalog raportów jako dowiązanie: zero wysyłek" "$(sends)" "0"
hasnt "silnik z kodu, katalog raportów jako dowiązanie: identyfikator spod dowiązania nie wychodzi" "$(zadania)" "$OBCY_ID"
eq "silnik z kodu, katalog raportów jako dowiązanie: w katalogu docelowym tylko jego plik" "$(ls -A "$SB/inny-katalog")" "install-id"
# Silnik z pobranego kodu, telemetry/config.json jako dowiązanie do pliku z tokenem: tokenu nie ma, wysyłki nie ma.
sb_new tel-reexec-cfg-dowiazanie; st su_fail
mkdir -p "$SB/kod/enabler/bin" "$SB/kod/telemetry"; cp "$ENGINE" "$SB/kod/enabler/bin/modularos-setup"
cfg_tokenu "$SB/cfg-cel" "$TOK"; ln -s "$SB/cfg-cel/telemetry/config.json" "$SB/kod/telemetry/config.json"
mkdir -p "$(teld)"; printf '01234567-89ab-4cde-8f01-23456789abcd\n' > "$(teld)/install-id"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_SETUP_REEXEC=1 MO_SETUP_ACCEPTED=1 "MO_SETUP_TEL_TOKEN=$TOK" "MO_SETUP_TEL_HOST=$THOST" MO_SETUP_TEL_RUN=1)
printf '\n' | ENG_PATH="$SB/kod/enabler/bin/modularos-setup" eng run --phase bootstrap > /dev/null 2>&1
XENV=()
eq "silnik z kodu, config.json jako dowiązanie: zero wysyłek" "$(sends)" "0"
check "silnik z kodu, config.json jako dowiązanie: bez kolejki" [ ! -e "$(teld)/outbox.jsonl" ]
# Identyfikator i plik stanu jako dowiązania: nie są czytane ani zapisywane, przebieg bez raportów.
sb_new tel-pliki-dowiazania; z_tokenem "$START" "$SB/start.sh"; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
mkdir -p "$(teld)"; printf '%s\n' "$OBCY_ID" > "$SB/cudzy-id"; ln -s "$SB/cudzy-id" "$(teld)/install-id"
pelny
eq "install-id jako dowiązanie do pliku z UUID: zero wysyłek" "$(sends)" "0"
hasnt "install-id jako dowiązanie: identyfikator spod dowiązania nie wychodzi" "$(zadania)" "$OBCY_ID"
check "install-id jako dowiązanie: dowiązanie zostaje" [ -L "$(teld)/install-id" ]
eq "install-id jako dowiązanie: cel nietknięty" "$(cat "$SB/cudzy-id")" "$OBCY_ID"
rm -f "$(teld)/install-id"; ln -s "$SB/brak-id" "$(teld)/install-id"
pelny
eq "install-id jako wiszące dowiązanie: zero wysyłek" "$(sends)" "0"
check "install-id jako wiszące dowiązanie: dowiązanie zostaje, cel nie powstał" [ -L "$(teld)/install-id" -a ! -e "$SB/brak-id" ]
rm -f "$(teld)/install-id"; ln -s "$SB/brak-stanu" "$(teld)/state.json"
pelny
eq "state.json jako wiszące dowiązanie: zero wysyłek" "$(sends)" "0"
check "state.json jako wiszące dowiązanie: dowiązanie zostaje, cel nie powstał" [ -L "$(teld)/state.json" -a ! -e "$SB/brak-stanu" ]
check "state.json jako wiszące dowiązanie: zero wierszy" [ ! -e "$(teld)/outbox.jsonl" ]

t_begin "Raporty: ochrony w funkcjach silnika, wołanych wprost"
sb_new tel-funkcje
grep -v '^mo_main "\$@"$' "$ENGINE" > "$SB/silnik-funkcje.sh"
fn() { # kod powłoki wykonany po wczytaniu funkcji silnika (bez mo_main)
  env -i HOME="$SB/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TERM=dumb \
    MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW="$NOW" MO_SETUP_WAIT=0 \
    MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR" \
    /bin/bash -c '. "$1"; mo_init_env; TEL_DIR="$HOME/.modular-context/telemetry" TEL_OK=0 TEL_FAILED=0 TEL_T0=0; eval "$2"' _ "$SB/silnik-funkcje.sh" "$1"
}
eq "krok spoza listy: brak wiersza" "$(fn 'TEL_RUN=1; mo_tel_step KANAREK-krok ok 0 1; mo_tel_step "clt\",\"x\":\"KANAREK" ok 0 1; printf %s "$TEL_ROWS"')" ""
has "krok z listy: wiersz" "$(fn 'TEL_RUN=1; mo_tel_step clt ok 0 1; printf %s "$TEL_ROWS"')" '"step":"clt","state":"ok"'
WIERSZ='mo_tel_row install_started "\"phase\":\"bootstrap\",\"engine_version\":\"1.0.0\",\"resumed\":false"'
fn "TEL_RUN=1 TEL_TOKEN='$TOK' TEL_HOST='$THOST' TEL_ID='KANAREK-id'; $WIERSZ; mo_tel_finish failed"
eq "identyfikator spoza UUID przed wysyłką: zero wysyłek" "$(sends)" "0"
check "identyfikator spoza UUID: bez kolejki" [ ! -e "$(teld)/outbox.jsonl" ]
st macos "26.1 KANAREK-OS"; st arch "KANAREK-ARCH"
fn "TEL_RUN=1 TEL_TOKEN='$TOK' TEL_HOST='$THOST' TEL_ID='01234567-89ab-4cde-8f01-23456789abcd'; $WIERSZ; mo_tel_finish failed; $WIERSZ; mo_tel_finish aborted"
eq "poprawny identyfikator: jedna wysyłka (drugi koniec przebiegu, np. Ctrl-C po wysyłce, niczego nie wysyła)" "$(sends)" "1"
hasnt "drugi koniec przebiegu: bez wyniku aborted" "$(zadania)" '"result":"aborted"'
hasnt "sw_vers i uname z kanarkiem: żądanie bez kanarka" "$(zadania)" "KANAREK"
hasnt "sw_vers z kanarkiem: bez os_version" "$(zadania)" '"os_version"'
hasnt "uname z kanarkiem: bez arch" "$(zadania)" '"arch"'
unst macos; unst arch
mkdir -p "$(teld)"
printf '{"enabled":false}\n' > "$(teld)/state.json"
eq "plik stanu: wyłączone" "$(fn 'mo_tel_state_off && echo off')" "off"
{ printf '%5000s' ''; printf '{"enabled":false}\n'; } > "$(teld)/state.json"
eq "plik stanu: czytane tylko pierwsze 4 KB (dalej nic nie jest czytane)" "$(fn 'mo_tel_state_off && echo off')" ""
rm -f "$(teld)/state.json"; mkfifo "$(teld)/state.json"
w_limicie 10 "$(teld)/state.json" fn 'mo_tel_state_off && echo off'
eq "plik stanu jako potok: odczyt nie wisi" "$WISI" "0"
rm -f "$(teld)/state.json"
# Zapis po przyjęciu planu wołany na sucho (z wyborem i bez): nic nie powstaje.
rm -rf "$(teld)"
fn "TEL_TOKEN='$TOK' TEL_HOST='$THOST' DRY=true TEL_OFF='' TEL_CHOICE=''; mo_tel_commit false; TEL_OFF=flag; mo_tel_commit false"
check "zapis po planie na sucho: brak katalogu raportów" [ ! -e "$(teld)" ]
mkdir -p "$(teld)"
# Zapis wyboru „wyłączone” nie tworzy pliku przez wiszące dowiązanie w miejscu pliku blokady.
ln -s "$SB/cel-blokady" "$(teld)/disabled"
fn 'TEL_OFF=flag TEL_CHOICE=""; mo_tel_write_off'
check "zapis wyboru: blokada jako wiszące dowiązanie zostaje, cel nie powstał" [ -L "$(teld)/disabled" -a ! -e "$SB/cel-blokady" ]
rm -f "$(teld)/disabled"
# Sito właściwości (mo_tel_prop_ok): każda reguła ma wartość, która przechodzi, i wartości tuż za granicą, które nie
# przechodzą. Kolumny: 1 = przechodzi, 0 = odrzucona; zdarzenie; właściwość; wartość (JSON).
cat > "$SB/wlasciwosci.tsv" <<'EOF'
1	telemetry_notice_shown	source	"installer"
0	telemetry_notice_shown	source	"app_line"
0	telemetry_notice_shown	source	installer
1	telemetry_notice_shown	notice_version	1
1	telemetry_notice_shown	notice_version	99
0	telemetry_notice_shown	notice_version	0
0	telemetry_notice_shown	notice_version	100
0	telemetry_notice_shown	notice_version	01
0	telemetry_notice_shown	notice_version	"1"
1	install_started	phase	"bootstrap"
1	install_started	phase	"app"
0	install_started	phase	"all"
0	install_started	phase	bootstrap
1	install_started	engine_version	"1.1"
1	install_started	engine_version	"1.0.0"
1	install_started	engine_version	"1.0.0-beta.4"
1	install_started	engine_version	"1.0.0-alpha.1"
1	install_started	engine_version	"12.0.0-rc.12"
0	install_started	engine_version	"1.0.0-dev.1"
0	install_started	engine_version	"1.0.0-abcdefghijklmnop.1"
0	install_started	engine_version	"1.0.0-abcdefghijklmnopq.1"
0	install_started	engine_version	"1234.5678.9012-alpha.1234"
0	install_started	engine_version	"48600123456.1.1"
1	install_started	engine_version	"1234.5678.9012-beta.1234"
0	install_started	engine_version	"1.0.0-beta.12345"
0	install_started	engine_version	"1.0.0/Users/x"
0	install_started	engine_version	"mbp.local"
0	install_started	engine_version	"1.0.0-Beta.4"
0	install_started	engine_version	"1.0.0-beta"
0	install_started	engine_version	1.0.0
1	install_started	resumed	true
1	install_started	resumed	false
0	install_started	resumed	"true"
0	install_started	resumed	1
1	install_consents_recorded	t_admin	true
1	install_consents_recorded	t_app	false
1	install_consents_recorded	t_claude	true
1	install_consents_recorded	t_obsidian	true
1	install_consents_recorded	t_tools	true
1	install_consents_recorded	d_calendar	true
1	install_consents_recorded	d_files	true
1	install_consents_recorded	d_gmail	true
1	install_consents_recorded	d_imessage	true
1	install_consents_recorded	d_notes	true
1	install_consents_recorded	d_slack	true
1	install_consents_recorded	d_telegram	true
1	install_consents_recorded	d_whatsapp	true
0	install_consents_recorded	t_admin	"true"
0	install_consents_recorded	d_whatsapp	1
0	install_consents_recorded	t_kanarek	true
1	install_step_finished	step	"mac"
1	install_step_finished	step	"brew-path"
1	install_step_finished	step	"calendar"
0	install_step_finished	step	"KANAREK"
0	install_step_finished	step	"brew-pat"
0	install_step_finished	step	"Mac"
0	install_step_finished	step	mac
1	install_finished	last_step	"calendar"
0	install_finished	last_step	"KANAREK"
1	install_step_finished	state	"ok"
1	install_step_finished	state	"failed"
1	install_step_finished	state	"skipped"
1	install_step_finished	state	"already"
0	install_step_finished	state	"broken"
1	install_step_finished	duration	"lt_100ms"
1	install_step_finished	duration	"lt_1s"
1	install_step_finished	duration	"lt_5s"
1	install_step_finished	duration	"lt_30s"
1	install_step_finished	duration	"lt_2m"
1	install_step_finished	duration	"lt_10m"
1	install_step_finished	duration	"gte_10m"
1	install_finished	duration	"lt_2m"
0	install_step_finished	duration	"lt_3s"
0	install_finished	duration	"5"
0	install_step_finished	duration	lt_1s
1	install_step_finished	exit_class	"EACCES"
1	install_step_finished	exit_class	"ETIMEDOUT"
1	install_step_finished	exit_class	"ENOENT"
1	install_step_finished	exit_class	"ECANCELED"
1	install_step_finished	exit_class	"other"
0	install_step_finished	exit_class	"EPERM"
0	install_step_finished	exit_class	"127"
1	install_step_finished	attempt	1
1	install_step_finished	attempt	9
0	install_step_finished	attempt	0
0	install_step_finished	attempt	10
0	install_step_finished	attempt	"1"
1	install_finished	result	"ok"
1	install_finished	result	"failed"
1	install_finished	result	"aborted"
0	install_finished	result	"rolled_back"
1	install_finished	steps_ok	0
1	install_finished	steps_ok	9
1	install_finished	steps_ok	10
1	install_finished	steps_ok	19
1	install_finished	steps_ok	20
1	install_finished	steps_failed	0
1	install_finished	steps_failed	20
0	install_finished	steps_ok	21
0	install_finished	steps_ok	99
0	install_finished	steps_ok	00
0	install_finished	steps_ok	01
0	install_finished	steps_ok	48600123456
0	install_finished	steps_ok	-1
0	install_finished	steps_ok	"1"
0	install_finished	steps_failed	21
0	install_finished	steps_failed	48600123456
0	install_finished	hostname	"x"
0	install_started	step	"clt"
0	install_step_finished	result	"ok"
0	kanarek_zdarzenie	step	"clt"
0	telemetry_notice_shown	phase	"app"
EOF
cat > "$SB/sito.sh" <<'EOF'
# plik tsv, funkcja → N=<liczba przypadków> i lista przypadków z innym wynikiem
n=0 zle=""
while IFS='	' read -r chce a b c; do
  case $chce in 0|1) ;; *) continue ;; esac
  n=$((n + 1))
  if [ "$2" = wiersz ]; then mo_tel_row_ok "$a" && r=1 || r=0; else mo_tel_prop_ok "$a" "$b" "$c" && r=1 || r=0; fi
  [ "$r" = "$chce" ] || zle="$zle | $a $b $c (oczekiwano $chce)"
done < "$1"
printf 'N=%s%s' "$n" "$zle"
EOF
eq "sito właściwości: każdy przypadek z oczekiwanym wynikiem" "$(fn '. "$HOME/../sito.sh" "$HOME/../wlasciwosci.tsv" wlasciwosc')" "N=$(grep -c '^[01]	' "$SB/wlasciwosci.tsv")"
# Sito wiersza (mo_tel_row_ok): kształt koperty wiersza i podział na właściwości.
P='"timestamp":"2026-11-15T12:00:00Z","properties":{'
cat > "$SB/wiersze.tsv" <<EOF
1	{"v":1,"src":"installer","event":"install_step_finished",$P"step":"clt","state":"ok","duration":"lt_1s","attempt":1}}
1	{"v":1,"src":"installer","event":"install_finished",$P"result":"ok","steps_ok":20,"steps_failed":0,"duration":"lt_2m","last_step":"app"}}
0	{"v":1,"src":"installer","event":"install_finished","timestamp":"KANAREK","properties":{"result":"ok"}}
0	{"v":1,"src":"installer","event":"install_finished","timestamp":"2026-11-15T12:00:00.123Z","properties":{"result":"ok"}}
0	{"v":1,"src":"service","event":"install_finished",$P"result":"ok"}}
0	{"v":2,"src":"installer","event":"install_finished",$P"result":"ok"}}
0	{"v":1,"src":"installer","event":"install_finished",$P}}
0	{"v":1,"src":"installer","event":"install_finished",$P"result":"ok",}}
0	{"v":1,"src":"installer","event":"install_finished",$P"result":"ok",,"steps_ok":1}}
0	{"v":1,"src":"installer","event":"install_finished",$P"result":"ok"},"hostname":"x"}
0	{"v":1,"src":"installer","event":"install_finished",$P"Result":"ok"}}
0	{"v":1,"src":"installer","event":"install_step_finished",$P"step":"clt/x","state":"ok"}}
0	{"v":1,"src":"installer","event":"install_step_finished",$P"step":"clt x","state":"ok"}}
0	{"v":1,"src":"installer","event":"install-finished",$P"result":"ok"}}
0	x{"v":1,"src":"installer","event":"install_finished",$P"result":"ok"}}
0	{"v":1,"src":"installer","event":"install_finished",$P"result":"ok"}
0	{"v":1,"src":"installer","event":"install_finished",${P}result:"ok"}}
0	{"v":1,"src":"installer","event":"install_finished",$P"result":"ok","hostname":"mbp"}}
EOF
eq "sito wiersza: każdy przypadek z oczekiwanym wynikiem" "$(fn '. "$HOME/../sito.sh" "$HOME/../wiersze.tsv" wiersz')" "N=$(grep -c '^[01]	' "$SB/wiersze.tsv")"
# Kod wyjścia → klasa z zamkniętej listy; próba w zakresie 1–9.
eq "klasa kodu wyjścia" "$(fn 'for k in 13 126 124 127 30 130 143 1 77 "" 13x; do mo_tel_exit_class "$k"; printf "%s " "$TEC"; done')" \
  "EACCES EACCES ETIMEDOUT ENOENT ECANCELED ECANCELED ECANCELED other other other other "
has "próba powyżej 9 = 9" "$(fn 'TEL_RUN=1; mo_tel_step clt failed 0 15 1; printf %s "$TEL_ROWS"')" '"attempt":9,'
has "próba spoza liczb = 1" "$(fn 'TEL_RUN=1; mo_tel_step clt ok 0 x; printf %s "$TEL_ROWS"')" '"attempt":1}'
# Token z telemetry/config.json: tylko obok silnika w enabler/bin/ i tylko z pierwszych 4 KB pliku.
mkdir -p "$SB/kod/enabler/bin" "$SB/kod-katalog"; cp "$ENGINE" "$SB/kod/enabler/bin/modularos-setup"
cfg_tokenu "$SB/kod" "$TOK"; cfg_tokenu "$SB/kod-katalog" "$TOK"
eq "config.json obok silnika w enabler/bin: token czytany" "$(fn 'MO_SELF="$HOME/../kod/enabler/bin/modularos-setup"; mo_tel_repo_cfg; printf "[%s]" "$TRT"')" "[$TOK]"
eq "silnik spoza enabler/bin: config.json nie jest czytany" "$(fn 'MO_SELF="$HOME/../kod-katalog"; mo_tel_repo_cfg; printf "[%s]" "$TRT"')" "[]"
{ printf '{\n%5000s\n' ''; printf '  "host": "%s",\n  "projectToken": "%s"\n}\n' "$THOST" "$TOK"; } > "$SB/kod/telemetry/config.json"
eq "config.json: token za pierwszymi 4 KB nie jest czytany" "$(fn 'MO_SELF="$HOME/../kod/enabler/bin/modularos-setup"; mo_tel_repo_cfg; printf "[%s]" "$TRT"')" "[]"
cfg_tokenu "$SB/kod" "$TOK"
# Identyfikator czytany tylko do 64 bajtów: dalsza treść pliku nie jest czytana.
UID_OK=01234567-89ab-4cde-8f01-23456789abcd
mkdir -p "$(teld)"; { printf '%s' "$UID_OK"; printf '\n%.0s' $(seq 1 28); printf 'KANAREK\n'; } > "$(teld)/install-id"
eq "install-id: czytane tylko pierwsze 64 bajty" "$(fn 'mo_tel_read_id; printf "[%s]" "$TEL_ID"')" "[$UID_OK]"
# Wejście silnika z pobranego kodu: liczniki 0–20 bez zer wiodących, sekunda startu do 12 cyfr, wiersze z nową linią na
# końcu, a zmienne przejścia znikają ze środowiska procesów potomnych.
printf '%s\n' "$UID_OK" > "$(teld)/install-id"; rm -f "$(teld)/state.json" "$(teld)/disabled"
init() { # OK FAILED T0 ROWS [RUN] → TEL_RUN|TEL_OK|TEL_FAILED|TEL_T0|nowa linia na końcu wierszy|zmienne MO_SETUP_TEL_* w env
  fn "export MO_SETUP_REEXEC=1 MO_SETUP_TEL_TOKEN='$TOK' MO_SETUP_TEL_HOST='$THOST' MO_SETUP_TEL_OK='$1' \
        MO_SETUP_TEL_FAILED='$2' MO_SETUP_TEL_T0='$3' MO_SETUP_TEL_ROWS='$4' MO_SETUP_TEL_RUN='${5-1}'; NO_TEL=''
      MO_SELF=\"\$HOME/../kod/enabler/bin/modularos-setup\"; mo_tel_init
      [[ \$TEL_ROWS == *\$'\\n' ]] && nl=NL || nl=-
      printf '%s|%s|%s|%s|%s|%s' \"\$TEL_RUN\" \"\$TEL_OK\" \"\$TEL_FAILED\" \"\$TEL_T0\" \"\$nl\" \"\$(env | grep -c '^MO_SETUP_TEL_')\""
}
eq "przejście: poprawne liczniki i sekunda przechodzą" "$(init 20 3 1763208000 'w')" "1|20|3|1763208000|NL|0"
eq "przejście: liczniki spoza zakresu = 0" "$(init 48600123456 21 1763208000 'w')" "1|0|0|1763208000|NL|0"
eq "przejście: zera wiodące = 0 (bez liczb ósemkowych)" "$(init 08 09 01763208000 'w')" "1|0|0|0|NL|0"
eq "przejście: sekunda startu z wyrażeniem albo 13 cyframi = 0" "$(init 1 1 'x[$(touch $HOME/KANAREK)]' 'w')|$(init 1 1 1763208000000 'w')" "1|1|1|0|NL|0|1|1|1|0|NL|0"
check "przejście: wyrażenie w sekundzie startu niczego nie uruchomiło" [ ! -e "$SB/home/KANAREK" ]
eq "przejście bez MO_SETUP_TEL_RUN=1: przebieg bez raportów" "$(init 1 1 1763208000 'w' '')" "|0|0|0|-|0"
rm -f "$(teld)/install-id"
# Stałe silnika zgodne ze schematem usługi: lista kroków, zgody, wersja schematu i informacji, klasy kodów wyjścia.
if command -v node > /dev/null 2>&1; then
  SCHEMAT="$ENABLER/../core/packages/shared/telemetry/schema.json" LISTY="$ENABLER/../core/packages/daemon/src/telemetry/lists.generated.json"
  ze_schematu=$(node -e '
    const s = require(process.argv[1]), l = require(process.argv[2]);
    const ev = (n) => s.events.find((e) => e.name === n).properties;
    const kroki = ev("install_step_finished").step.values;
    const ok = JSON.stringify(ev("install_finished").last_step.values) === JSON.stringify(kroki) && ev("install_finished").steps_ok.max === kroki.length && ev("install_finished").steps_failed.max === kroki.length;
    const klasy = ["EACCES", "ETIMEDOUT", "ENOENT", "ECANCELED"].every((k) => l.errorClasses.includes(k));
    const k = s.events.filter((e) => e.class === "K").map((e) => e.name).join("|");
    process.stdout.write([kroki.join(" "), Object.keys(ev("install_consents_recorded")).sort().join(" "), s.schema_version, s.notice_version, ok, klasy, k].join("|"));
  ' "$SCHEMAT" "$LISTY")
  eq "stałe silnika = schemat usługi (kroki, zgody, wersje, klasy, zdarzenia K)" "$(fn 'printf "%s|%s|%s|%s|true|true" "$MO_ALL_STEPS" "$(printf "%s\n" ${MO_ALL_CONSENTS//./_} | LC_ALL=C sort | tr "\n" " " | sed "s/ $//")" "$MO_TEL_SCHEMA_VERSION" "$MO_TEL_NOTICE_VERSION"; printf "|%s" "$MO_TEL_K_EVENTS"')" "$ze_schematu"
else
  printf '  (pominięte: brak node)\n'
fi

t_begin "Raporty: każdy wiersz i każda koperta przechodzą walidator usługi"
if command -v node > /dev/null 2>&1; then
  node "$SPRAWDZ" "$T_BASE/walidator" --kolejka "$ZEBRANE_K" --zadania "$ZEBRANE_Z" --token "$TOK" > "$T_BASE/walidator.txt" 2>&1; rc=$?
  if [ $rc = 3 ]; then printf '  (pominięte: brak core/node_modules; najpierw cd core && npm ci)\n'
  else
    eq "walidator usługi: zero błędów" "$rc" "0"; [ $rc = 0 ] || cat "$T_BASE/walidator.txt"
    check "walidator usługi: sprawdził wiersze kolejki i koperty" grep -qE ' [1-9][0-9]* queue rows, [1-9][0-9]* envelopes, 0 errors' "$T_BASE/walidator.txt"
  fi
else
  printf '  (pominięte: brak node)\n'
fi

rm -rf -- "${T_BASE:?}"
t_summary
