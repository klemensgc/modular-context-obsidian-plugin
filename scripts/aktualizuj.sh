#!/bin/bash
# One-click update of modularOS. The script ships inside the app (Contents/Resources/update/aktualizuj.sh); the app
# copies it to its state folder and runs it from there, so replacing the app during the update does not affect it.
# It also works by hand (see INSTALL.md, "Update").
#
# Usage:
#   aktualizuj.sh --sprawdz    [--aplikacja <app>]                        is there anything newer on the channel's branch
#                                                                         (builds nothing)
#   aktualizuj.sh --aktualizuj [--aplikacja <app>] [--pid <pid>] [--log <file>] [--na-sucho]
#   aktualizuj.sh --wtyczka    [--aplikacja <app>] [--na-sucho]           copy main.js and styles.css from the app to the vault
#   aktualizuj.sh --przygotuj  [--aplikacja <app>] [--log <file>] [--w-tle] [--na-sucho]
#                              "prepare" step: download, build, check, set aside in <state>/gotowa; the app keeps running
#   aktualizuj.sh --podmien    [--aplikacja <app>] [--pid <pid>] [--log <file>]
#                              "swap" step: check <state>/gotowa again, quit, back up, replace, start, roll back on error
#   aktualizuj.sh --przywroc   [--aplikacja <app>] [--pid <pid>] [--log <file>]
#                              the latest backup from ~/modularOS-kopie/, the same way as --podmien (backup signature checked)
#   aktualizuj.sh --kopia      [--aplikacja <app>]                        which backup would come back (read only)
#   aktualizuj.sh --sprawdz-gotowa [--aplikacja <app>]                    is <state>/gotowa complete and ours (read only,
#                              no network): the app asks to restart only after "@@ gotowa ok <commit>"
#   aktualizuj.sh --developer-id "Developer ID Application: <name> (<TEAMID>)" | off   [--na-sucho]
#                              allow (or stop allowing) source builds signed with this Developer ID; see below
#
#   --w-tle      (background) build at low priority (taskpolicy -b + nice 15): the app starts it on its own, no click.
#   --aktualizuj = --przygotuj without setting aside + --podmien in one run.
#
#   --aplikacja  the installed app (default /Applications/moduleONE.app, then ~/Applications/moduleONE.app).
#                Only these two places: the app runs only from them.
#   --pid        PID of the running app (the app passes its own); the script waits for that process to quit.
#   --log        append the whole run (stdout and stderr) to this file; without it, print to the screen.
#   --na-sucho   (dry run) downloads, builds and replaces nothing; says what it would do.
#   --przebieg   (run) this run's ID from the app. "Cancel Update" writes it into <state>/anuluj: the run stops at
#                the next check before the swap, also when the app wrote it before this script started. A cancel file
#                with another ID is left over from an earlier run and is removed. Without --przebieg any cancel file
#                written after the start counts.
#
# What --aktualizuj (update) does, in order:
#   1. A lock (one run at a time), the app, its commit (BUILDINFO.json) and its signing identity (codesign).
#   2. The updater's own clone: ~/Library/Application Support/modularOS/update/repo (another channel's repository:
#      update/kanal/<owner>/<name>). The first time git clone (history only, no file contents), then fetch of the
#      channel's branch only and checkout --detach of its head. Your own working copy (~/modularos or any other) is
#      NEVER touched.
#   3. scripts/zbuduj.sh --tozsamosc "<identity of the running app>" in that clone, without --instaluj. zbuduj.sh picks
#      the macOS SDK itself (Command Line Tools 27 without the full Xcode: the newest macOS 26 SDK); its exit code 4
#      (no SDK it can build with) becomes the class "sdk".
#   4. Checks the new app: codesign --verify --strict, the same identity, BUILDINFO = the fetched commit.
#   5. Only then asks the app to quit (line "@@ zamknij"; after 30 s osascript quit) and waits up to 2 min; then,
#      only for the PID given in --pid and only when that process runs from the app in --aplikacja, SIGTERM and
#      up to 15 s more. Still running = error "nie-zamknieta", nothing replaced.
#   6. Moves the old app to ~/modularOS-kopie/ (like scripts/zbuduj.sh), swaps in the new one, codesign --verify,
#      and opens it with a clean environment (env -i: no CLAUDECODE, CLAUDE_*, CODEX_*, MC_* from an agent terminal).
#   7. If the new app does not come up within 30 s, or anything fails after the quit, the old app goes back and starts.
#   Result for the app: <state>/ostatnia.json (the new app shows "Updated to …"; the old one on error: a sentence and the log).
#
# Update channel: the repository and branch come from the settings of the modularos-setup installer, never from
# arguments. "update.repo" and "update.branch" (written by `modularos-setup channel set <owner/name> [<branch>]`,
# removed by `modularos-setup channel reset`) win; otherwise the "repo" setting, otherwise klemensgc/modular-os, and
# the branch main. Always https://github.com/<owner>/<name>.git. Lines "@@ repo" and "@@ galaz" report the channel.
# The machine line "@@ main <sha>" keeps its name for every branch: it is the head of the channel's branch.
# No sudo, no stored tokens (git uses the credentials set up by the installer, if any), no questions in the terminal
# (GIT_TERMINAL_PROMPT=0). Sparkle stays off in local builds; this is the update path for locally signed builds.
#
# Source builds signed with your Developer ID (off unless you turn it on): with a local identity macOS ties every
# "Always Allow" in the keychain to one build, so each update asks again for every key. A build signed with a
# Developer ID keeps those answers across updates. `--developer-id "<identity>"` writes the exact identity to
# <state>/developer-id (0600); `--developer-id off` removes it. Only with that file, and only when it names exactly
# the identity of the running app, does the updater accept an app signed "Developer ID Application: …", and only when:
#   · the running app is NOT the downloadable app from the .dmg (BUILDINFO without exportTree / firstRunReady): that
#     app updates itself through Sparkle and this path never replaces it;
#   · its TeamIdentifier is the Team ID in the identity's parentheses;
#   · the new app (and a prepared or backed-up one) has the same identity, the same Team ID and the same designated
#     requirement as the running app (the same text, and codesign --verify -R "=<that requirement>" passes), and no
#     ready-app markers.
# A setting that is not exactly one line "Developer ID Application: <name> (<10 characters A-Z 0-9>)", is a link,
# is not yours or can be written by others is refused. Turning it on also records the local identity of the installed
# app in <state>/developer-id-poprzednia (0600, the same checks; scripts/zbuduj.sh --instaluj records it as well when
# it switches a copy); `off` removes both. --przywroc may also put back a backup signed with exactly that recorded
# local identity (the copy from before the switch), which is how the switch is undone; a backup signed with any other
# local identity, or no record, is refused. --przywroc takes the newest backup: after updates with the Developer ID
# that is the previous Developer ID version, so the way back is then scripts/zbuduj.sh --instaluj --zmien-podpis with
# the local identity, then --developer-id off. Switching an existing copy from the local identity:
# scripts/zbuduj.sh --tozsamosc "<identity>" --instaluj --zmien-podpis (INSTALL.md).
#
# Machine lines (read by the app, MOCore/Updates/GitUpdate.swift): "@@ <word> [values]".
#
# Prepared version: <state>/gotowa/ (0700) = moduleONE.app + gotowa.json (0600: commit, hash of the app bundle tree,
# signing identity, number of changes). State of the "prepare" step for the app: <state>/przygotowanie.json
# (preparing with a PID / ready / failed with a class). What --podmien checks:
#   · before quitting the app: the folders are not links, belong to you, and group/others can't write to them; the
#     commit in gotowa.json is the head of main on GitHub or its ancestor (fresh `git fetch`; offline = refused,
#     class "potwierdzenie") and a descendant of the installed one; strict signature, the running app's identity,
#     BUILDINFO, tree hash;
#   · after quitting: a COPY of the bundle next to the app (folder 0700) is checked again in full (signature, identity,
#     commit, hash) and only that copy is moved into place with `mv`, so a bundle changed while waiting for the quit fails.
# What this does NOT stop: a process running as the same user (including that user's agents). It has the same rights to
# the state folder, the clone and the keychain with the local signing identity, so it can build and sign any bundle
# with a commit from main and write a matching hash for it. These checks catch damage, mistakes, an older or foreign
# version and a swap in the middle, not a deliberate attack from your own account.
#
# Nothing hangs: the build step (scripts/zbuduj.sh) has a watchdog: at most 30 min in total and at most 10 min with
# no new output line and no CPU work in the build's process tree (a silent compile that uses the CPU is alive).
# Past either limit the whole build process tree gets SIGTERM, after 10 s SIGKILL, and the run
# fails with class "zawieszona" (the installed app is untouched, the lock is released).
#
# One run at a time (lock <state>/blokada with the PID and the kind of run). A manual run (--aktualizuj, or
# --przygotuj without --w-tle) takes over from a background preparation (--przygotuj --w-tle) or a check (--sprawdz):
# it stops that run's whole process tree (SIGTERM, up to 15 s, then SIGKILL), takes the lock and goes on at normal
# priority. A lock whose PID is no longer alive is removed. Code 4 ("zajete") only for two manual runs at once, a
# running swap, --podmien/--przywroc/--wtyczka while anything else runs, or a lock held by a process that is not
# this script.
#
# Exit codes: 0 done (also "nothing new") · 1 error (line "@@ blad <class> <sentence>") · 2 bad option
#             · 4 another run is in progress.
#
# Tests (scripts/test-aktualizuj.sh) swap in stand-ins only with MO_UPDATE_SANDBOX_ONLY=1, and only when the state,
# app and backup folders are under /private/tmp: MO_UPDATE_HOME, MO_UPDATE_APPS_DIR, MO_KOPIE, MO_UPDATE_REMOTE
# (any address, e.g. a local repository), MO_UPDATE_REMOTES (a folder of stand-in remotes: <folder>/<owner>/<name>.git;
# wins over MO_UPDATE_REMOTE), MO_UPDATE_BUILD (instead of scripts/zbuduj.sh), MO_UPDATE_OPEN,
# MO_UPDATE_OSASCRIPT, MO_UPDATE_PGREP, MO_CODESIGN, MO_UPDATE_WAIT_QUIT, MO_UPDATE_WAIT_OSASCRIPT, MO_UPDATE_WAIT_LAUNCH,
# MO_SETUP_HOME, MO_UPDATE_NODE, MO_UPDATE_NPM, MO_UPDATE_XCRUN (build tools; e.g. a missing path = "not installed"),
# MO_UPDATE_FREE_MB (pretend free space in MB), MO_UPDATE_MIN_FREE_MB, MO_UPDATE_MIN_FREE_MB_SWAP,
# MO_UPDATE_BUILD_LIMIT and MO_UPDATE_BUILD_SILENCE (build watchdog, s), MO_UPDATE_LIMIT_MAX (caps every git time
# limit, s), MO_UPDATE_GIT (git for the commands that talk to the remote), MO_UPDATE_WAIT_TERM (s after SIGTERM to the
# app), MO_UPDATE_WAIT_TAKEOVER (s after SIGTERM to a background run being taken over), MO_UPDATE_TEL_DIR (the report
# folder; in the sandbox without it no report line is written).
#
# Reports: no network here. After --aktualizuj, --podmien or --przywroc the script appends one line to the report queue
# (~/.modular-context/telemetry/outbox.jsonl): the result, the class of a failure, the app versions before and after
# and a duration range. Never the log, a path or a sentence. The agents service sends it later, and only if reports
# are on. Nothing is written when that folder does not exist, when reports are off (the file "disabled",
# "enabled": false, MO_TELEMETRY=0, MODULAROS_TELEMETRY_DISABLED=1 or DO_NOT_TRACK=1) or in a dry run.
set -uo pipefail

DOMYSLNE_REPO="klemensgc/modular-os"
DOMYSLNA_GALAZ=main
GALAZ=$DOMYSLNA_GALAZ   # gałąź kanału: ustal_repo
NAZWA_APP=moduleONE.app
BUNDLE_ID=com.receptionos.moduleone

pomoc() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }
zly()   { echo "aktualizuj.sh: $1" >&2; exit 2; }

TRYB=""; APP=""; PID=""; LOG=""; SUCHO=0; W_TLE=0; PRZEBIEG=""; DEVID_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --developer-id) [ $# -ge 2 ] && [ -n "$2" ] || zly "after --developer-id give \"Developer ID Application: <name> (<TEAMID>)\" or off"
                    TRYB=developer-id; DEVID_ARG=$2; shift ;;
    --sprawdz) TRYB=sprawdz ;;
    --aktualizuj) TRYB=aktualizuj ;;
    --wtyczka) TRYB=wtyczka ;;
    --przygotuj) TRYB=przygotuj ;;
    --podmien) TRYB=podmien ;;
    --przywroc) TRYB=przywroc ;;
    --kopia) TRYB=kopia ;;
    --sprawdz-gotowa) TRYB=sprawdz-gotowa ;;
    --w-tle) W_TLE=1 ;;
    --aplikacja) [ $# -ge 2 ] && [ -n "$2" ] || zly "after --aplikacja give the app bundle"; APP=$2; shift ;;
    --pid) [ $# -ge 2 ] && [[ $2 =~ ^[0-9]+$ ]] || zly "after --pid give a number"; PID=$2; shift ;;
    --log) [ $# -ge 2 ] && [ -n "$2" ] || zly "after --log give a file"; LOG=$2; shift ;;
    --przebieg) [ $# -ge 2 ] && [[ $2 =~ ^[A-Za-z0-9-]{1,64}$ ]] || zly "after --przebieg give the run ID"; PRZEBIEG=$2; shift ;;
    --na-sucho) SUCHO=1 ;;
    -h|--help) pomoc; exit 0 ;;
    *) zly "unknown option: $1 (help: --help)" ;;
  esac
  shift
done
[ -n "$TRYB" ] || zly "give --sprawdz, --aktualizuj, --przygotuj, --podmien, --przywroc, --kopia, --sprawdz-gotowa, --wtyczka or --developer-id"

# ── Środowisko ────────────────────────────────────────────────────────────────────────────────────────────────────
case "${HOME:-}" in /*) ;; *) zly "HOME is not set" ;; esac
HOME=${HOME%/}
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:${PATH:-/usr/bin:/bin}:/usr/bin:/bin:/usr/sbin:/sbin"
export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS= GCM_INTERACTIVE=never LC_ALL=en_US.UTF-8
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

SANDBOX=0
if [ "${MO_UPDATE_SANDBOX_ONLY:-}" = 1 ]; then
  SANDBOX=1
  for v in MO_UPDATE_HOME MO_UPDATE_APPS_DIR MO_KOPIE; do
    w=${!v:-}
    case "$w" in /private/tmp/*|/tmp/*) ;; *) zly "MO_UPDATE_SANDBOX_ONLY=1: $v must be in /private/tmp (it is: ${w:-empty})" ;; esac
  done
fi
# Atrapy wyłącznie w piaskownicy; poza nią zmienne są ignorowane.
atrapa() { if [ $SANDBOX = 1 ]; then printf '%s' "${!1:-$2}"; else printf '%s' "$2"; fi; }
STAN=$(atrapa MO_UPDATE_HOME "$HOME/Library/Application Support/modularOS/update")
KOPIE=$(atrapa MO_KOPIE "$HOME/modularOS-kopie")
SETUP_HOME=$(atrapa MO_SETUP_HOME "$HOME/.modular-context/setup")
CODESIGN=$(atrapa MO_CODESIGN codesign)
OPEN=$(atrapa MO_UPDATE_OPEN /usr/bin/open)
OSASCRIPT=$(atrapa MO_UPDATE_OSASCRIPT /usr/bin/osascript)
PGREP=$(atrapa MO_UPDATE_PGREP /usr/bin/pgrep)
CZEKAJ_ZAMKNIECIE=$(atrapa MO_UPDATE_WAIT_QUIT 120)
CZEKAJ_OSASCRIPT=$(atrapa MO_UPDATE_WAIT_OSASCRIPT 30)
CZEKAJ_START=$(atrapa MO_UPDATE_WAIT_LAUNCH 30)
CZEKAJ_TERM=$(atrapa MO_UPDATE_WAIT_TERM 15)              # po SIGTERM do aplikacji z --pid
CZEKAJ_PRZEJECIE=$(atrapa MO_UPDATE_WAIT_TAKEOVER 15)     # po SIGTERM do przebiegu w tle, który przejmujemy
LIMIT_BUDOWY=$(atrapa MO_UPDATE_BUILD_LIMIT 1800)         # budowa: najwyżej 30 min…
LIMIT_CISZY=$(atrapa MO_UPDATE_BUILD_SILENCE 600)         # …i najwyżej 10 min bez nowego wiersza
LIMIT_MAX=$(atrapa MO_UPDATE_LIMIT_MAX 0)                 # tylko piaskownica: górna granica limitów z_limitem (s)
GIT_SIEC=$(atrapa MO_UPDATE_GIT git)                      # git do poleceń z siecią (git_q)
NODE=$(atrapa MO_UPDATE_NODE node)
NPM=$(atrapa MO_UPDATE_NPM npm)
XCRUN=$(atrapa MO_UPDATE_XCRUN xcrun)
MIN_MB_BUDOWA=$(atrapa MO_UPDATE_MIN_FREE_MB 3072)        # budowa: vendor (Node, Sparkle), node_modules, .build
MIN_MB_PODMIANA=$(atrapa MO_UPDATE_MIN_FREE_MB_SWAP 1024)  # podmiana: kopia starej + nowa obok
# Kolejka raportów usługi. W piaskownicy wyłącznie podany katalog w /private/tmp; bez niego żaden wiersz.
if [ $SANDBOX = 1 ]; then
  TEL_DIR=${MO_UPDATE_TEL_DIR:-}
  case "$TEL_DIR" in ""|/private/tmp/*|/tmp/*) ;; *) zly "MO_UPDATE_SANDBOX_ONLY=1: MO_UPDATE_TEL_DIR must be in /private/tmp (it is: $TEL_DIR)" ;; esac
else
  TEL_DIR="$HOME/.modular-context/telemetry"
fi
KLON="$STAN/repo"
WYNIK="$STAN/ostatnia.json"
ANULUJ="$STAN/anuluj"
GOTOWA="$STAN/gotowa"
STAN_PRZYG="$STAN/przygotowanie.json"
# Budowa w tle: proces i dzieci w klasie „background” (rdzenie wydajnościowe, dławione I/O) i nice 15.
NISKI=()
[ $W_TLE = 1 ] && NISKI=(/usr/sbin/taskpolicy -b /usr/bin/nice -n 15)

if [ -n "$LOG" ]; then
  mkdir -p "$(dirname "$LOG")" 2>/dev/null
  exec >>"$LOG" 2>&1 || zly "cannot write to $LOG"
fi

znacznik() { printf '@@ %s\n' "$*"; }
info()     { printf '  %s\n' "$*"; }
etap()     { echo; echo "== $2"; znacznik etap "$1"; }

# ── Wspólne ───────────────────────────────────────────────────────────────────────────────────────────────────────
# Polecenie z limitem czasu (s); kod 124 po przekroczeniu. Po limicie zatrzymane jest całe drzewo procesu (git i jego
# git-remote-https): samo dziecko by zginęło, a wnuk trzymałby potok podstawienia $(…) i blokadę do własnego końca.
z_limitem() {
  local s=$1 p t=0; shift
  [ "$LIMIT_MAX" -gt 0 ] && [ "$s" -gt "$LIMIT_MAX" ] && s=$LIMIT_MAX
  "$@" & p=$!
  while kill -0 "$p" 2>/dev/null; do
    if [ $t -ge $((s * 10)) ]; then zatrzymaj_drzewo 2 "$p"; wait "$p" 2>/dev/null; return 124; fi
    sleep 0.1; t=$((t + 1))
  done
  wait "$p"
}

# Proces żyje (zombie się nie liczy).
zyje() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1; case "$s" in ""|Z*) return 1 ;; esac; return 0; }
# Wszyscy potomkowie procesów (PID-y po spacji), z jednego odczytu tablicy procesów.
potomkowie() {
  ps -axo pid=,ppid= 2>/dev/null | awk -v korzenie=" $* " '
    { rodzic[$1] = $2; kolejnosc[NR] = $1 }
    END {
      n = split(korzenie, k, " "); for (i = 1; i <= n; i++) w[k[i]] = 1
      do { dodane = 0
        for (j = 1; j <= NR; j++) { p = kolejnosc[j]; if (!(p in w) && (rodzic[p] in w)) { w[p] = 1; dodane = 1; print p } }
      } while (dodane) }'
}
# Zatrzymanie procesów i całego ich drzewa: SIGTERM, czekanie do <s> sekund, potem SIGKILL (także dzieci, które
# w międzyczasie przeszły pod launchd — lista zebrana przed SIGTERM).
zatrzymaj_drzewo() {  # <s> <pid...>
  local s=$1 t=0 p wszystkie zywe; shift
  wszystkie="$* $(potomkowie "$@" | tr '\n' ' ')"
  # shellcheck disable=SC2086
  kill -TERM $wszystkie 2>/dev/null
  while [ $t -lt $((s * 10)) ]; do
    zywe=0; for p in $wszystkie; do zyje "$p" && { zywe=1; break; }; done
    [ $zywe = 0 ] && return 0
    sleep 0.1; t=$((t + 1))
  done
  wszystkie="$wszystkie $(potomkowie $wszystkie | tr '\n' ' ')"
  # shellcheck disable=SC2086
  kill -KILL $wszystkie 2>/dev/null
  t=0; while [ $t -lt 20 ]; do zywe=0; for p in $wszystkie; do zyje "$p" && { zywe=1; break; }; done; [ $zywe = 0 ] && break; sleep 0.1; t=$((t + 1)); done
  return 0
}

# Napis JSON z pełnym cytowaniem (cudzysłów, ukośnik, znaki sterujące).
json_str() {
  local s=$1 o="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    case "$c" in
      '"') o+='\"' ;; '\') o+='\\' ;;
      $'\n') o+='\n' ;; $'\r') o+='\r' ;; $'\t') o+='\t' ;;
      [[:cntrl:]]) o+=$(printf '\\u%04x' "'$c") ;;
      *) o+=$c ;;
    esac
  done
  printf '"%s"' "$o"
}

# Katalog stanu tylko dla użytkownika (klon, logi, gotowa wersja, pliki stanu).
katalog_stanu() { mkdir -p "$STAN" && chmod 700 "$STAN"; }

# Plik JSON zapisany atomowo (tmp + mv), prawa 0600.
zapisz_json() {  # <plik> pary klucz=wartość; wartość liczbowa/logiczna z przedrostkiem „#”
  local plik=$1 t pierwszy=1 k v; shift
  t="$plik.tmp.$$"
  katalog_stanu || return 1
  { printf '{'
    for kv in "$@"; do
      k=${kv%%=*}; v=${kv#*=}
      [ $pierwszy = 1 ] || printf ','
      pierwszy=0
      if [ "${v:0:1}" = "#" ]; then printf '"%s":%s' "$k" "${v:1}"; else printf '"%s":%s' "$k" "$(json_str "$v")"; fi
    done
    printf '}\n'; } > "$t" && chmod 600 "$t" && mv -f "$t" "$plik"
}
# Wynik dla aplikacji po przebiegu z podmianą (ostatnia.json).
zapisz_wynik() { zapisz_json "$WYNIK" "$@"; }
teraz_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Wolne miejsce (MB) na wolumenie katalogu.
wolne_mb() {
  if [ $SANDBOX = 1 ] && [ -n "${MO_UPDATE_FREE_MB:-}" ]; then printf '%s\n' "$MO_UPDATE_FREE_MB"; return; fi
  df -Pm "$1" 2>/dev/null | awk 'NR == 2 { print $4 }'
}

# Ścieżka godna zaufania: istnieje, nie jest linkiem, należy do mnie, grupa i inni nie mogą do niej pisać.
bezpieczna() {
  local p=$1 w u m g o
  [ -e "$p" ] && [ ! -L "$p" ] || return 1
  w=$(stat -f '%u %Lp' "$p" 2>/dev/null) || return 1
  u=${w%% *}; m=${w#* }
  [ "$u" = "$(id -u)" ] || return 1
  g=${m: -2:1}; o=${m: -1}
  case "$g$o" in *[2367]*) return 1 ;; esac
  return 0
}

# Suma drzewa bundla: zawartość każdego pliku + tryb, rodzaj i cel linku każdej ścieżki, w stałej kolejności.
drzewo_hash() {
  ( cd "$1" 2>/dev/null || exit 1
    { find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256
      find . -print0 | LC_ALL=C sort -z | xargs -0 stat -f '%Lp %HT %N %Y'
    } | shasum -a 256 | awk '{ print $1 }' )
}

# Wpis konfiguracji silnika (config:<klucz> w state.tsv) albo pusto.
konfiguracja() {
  [ -f "$SETUP_HOME/state.tsv" ] || return 0
  awk -F'\t' -v k="config:$1" '$1 == k { print $2; exit }' "$SETUP_HOME/state.tsv" 2>/dev/null
}
# owner/nazwa z adresu albo nazwy repo; pusto, gdy nie pasuje.
nazwa_repo() {
  local r=$1
  r=${r#https://github.com/}; r=${r#http://github.com/}; r=${r#ssh://git@github.com/}; r=${r#git@github.com:}
  r=${r%/}; r=${r%.git}
  [[ $r =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]] || return 1
  case "${r#*/}" in .|..) return 1 ;; esac
  printf '%s\n' "$r"
}
# Kanał aktualizacji z konfiguracji silnika: update.repo i update.branch (modularos-setup channel), potem repo
# instalatora (config:repo), potem domyślne; gałąź domyślnie main. Wynik: REPO (owner/nazwa), GALAZ, URL, KLON.
# Klon repo instalatora zostaje w <stan>/repo jak dotąd; inne repo kanału ma własny klon (<stan>/kanal/<owner>/<nazwa>),
# więc przełączenie kanału nie przepina żadnego klonu, a powrót zastaje klon domyślny nietknięty.
# Błąd: KLASA_REPO = repo | galaz.
ustal_repo() {
  local r b baza
  KLASA_REPO=repo
  baza=$(konfiguracja repo); [ -n "$baza" ] || baza=$DOMYSLNE_REPO
  baza=$(nazwa_repo "$baza") || return 1
  r=$(konfiguracja update.repo)
  if [ -n "$r" ]; then r=$(nazwa_repo "$r") || return 1; else r=$baza; fi
  b=$(konfiguracja update.branch); [ -n "$b" ] || b=$DOMYSLNA_GALAZ
  KLASA_REPO=galaz
  case "$b" in -*|/*|*/|*..*|*//*|*.lock) return 1 ;; esac
  [[ $b =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
  REPO=$r; GALAZ=$b
  URL="https://github.com/$REPO.git"
  if [ $SANDBOX = 1 ]; then
    if [ -n "${MO_UPDATE_REMOTES:-}" ]; then URL="${MO_UPDATE_REMOTES%/}/$REPO.git"
    elif [ -n "${MO_UPDATE_REMOTE:-}" ]; then URL=$MO_UPDATE_REMOTE; fi
  fi
  if [ "$REPO" = "$baza" ]; then KLON="$STAN/repo"; else KLON="$STAN/kanal/$REPO"; fi
  return 0
}

# Zainstalowana aplikacja: wyłącznie <katalog Aplikacji>/moduleONE.app (AppLocationRule).
katalogi_aplikacji() {
  if [ $SANDBOX = 1 ] && [ -n "${MO_UPDATE_APPS_DIR:-}" ]; then printf '%s\n' "${MO_UPDATE_APPS_DIR%/}"; return; fi
  printf '%s\n' /Applications "$HOME/Applications"
}
ustal_aplikacje() {
  local d
  if [ -z "$APP" ]; then
    while IFS= read -r d; do [ -d "$d/$NAZWA_APP" ] && { APP="$d/$NAZWA_APP"; break; }; done < <(katalogi_aplikacji)
    [ -n "$APP" ] || return 1
  fi
  APP=${APP%/}
  while IFS= read -r d; do [ "$APP" = "$d/$NAZWA_APP" ] && { KAT_APP=$d; return 0; }; done < <(katalogi_aplikacji)
  return 2
}

# Commit zainstalowanej aplikacji (BUILDINFO.json → moduleONECommit, bez „-dirty”).
commit_aplikacji() {
  local c
  c=$(plutil -extract moduleONECommit raw -o - "$1/Contents/Resources/BUILDINFO.json" 2>/dev/null) || return 1
  c=${c%-dirty}
  [[ $c =~ ^[0-9a-f]{7,40}$ ]] || return 1
  printf '%s\n' "$c"
}

# Tożsamość podpisu (jak autorytet_podpisu w lib-zbuduj.sh): pierwszy wiersz Authority=, „ad hoc” albo pusto.
autorytet_podpisu() {
  local w
  w=$("$CODESIGN" -dvv "$1" 2>&1) || { printf '\n'; return 0; }
  if printf '%s\n' "$w" | grep -q '^Authority='; then
    printf '%s\n' "$w" | awk -F= '/^Authority=/ { sub(/^Authority=/, ""); print; exit }'
  elif printf '%s\n' "$w" | grep -q '^Signature=adhoc'; then
    printf 'ad hoc\n'
  else
    printf '\n'
  fi
}

# ── Developer ID dla budowy ze źródeł (domyślnie wyłączone) ──
PLIK_DEVID="$STAN/developer-id"
RE_DEVID='^Developer ID Application: [^()]+ \(([A-Z0-9]{10})\)$'
# Team ID z nazwy tożsamości „Developer ID Application: <nazwa> (<TEAMID>)”; kod 1, gdy nazwa ma inny kształt.
zespol_tozsamosci() {
  [ ${#1} -le 200 ] && [[ $1 =~ $RE_DEVID ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}
# Ustawienie z <stan>/developer-id. DEVID_STAN: brak | ok | zle; DEVID_ZGODA = dozwolona tożsamość (przy ok).
# Zły kształt to odmowa: plik nie jest zwykłym plikiem, jest linkiem, nie należy do mnie, inni mogą do niego pisać,
# ma więcej niż jeden wiersz albo wiersz nie jest nazwą tożsamości Developer ID z Team ID.
ustawienie_devid() {
  local v n
  DEVID_ZGODA=""; DEVID_STAN=brak
  { [ -e "$PLIK_DEVID" ] || [ -L "$PLIK_DEVID" ]; } || return 0
  DEVID_STAN=zle
  [ -f "$PLIK_DEVID" ] && bezpieczna "$PLIK_DEVID" && bezpieczna "$STAN" || return 0
  n=$(wc -c < "$PLIK_DEVID" 2>/dev/null | tr -d ' '); [[ $n =~ ^[0-9]+$ ]] && [ "$n" -le 256 ] || return 0
  [ "$(wc -l < "$PLIK_DEVID" | tr -d ' ')" -le 1 ] || return 0
  v=$(cat "$PLIK_DEVID")
  zespol_tozsamosci "$v" >/dev/null || return 0
  DEVID_ZGODA=$v; DEVID_STAN=ok
}
# Pole z codesign -dvv (np. TeamIdentifier) albo pusto.
pole_podpisu() { "$CODESIGN" -dvv "$1" 2>&1 | awk -v k="$2=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }'; }
# Designated requirement z codesign -d -r- albo pusto.
dr_podpisu() { "$CODESIGN" -d -r- "$1" 2>&1 | sed -nE 's/^(# )?designated => //p' | head -1; }
# Tożsamość lokalna sprzed przestawienia na Developer ID: <stan>/developer-id-poprzednia (0600), zapisywana przy
# --developer-id "<tożsamość>" i przez scripts/zbuduj.sh --tozsamosc "Developer ID Application: …" --instaluj, gdy
# zainstalowana kopia ma tożsamość lokalną. Tylko kopia z dokładnie tą tożsamością wraca przez --przywroc.
PLIK_POPRZEDNIA="$STAN/developer-id-poprzednia"
# Tożsamość lokalna: niepusta, jeden wiersz do 200 znaków bez znaków sterujących, nie ad hoc, nie Developer ID.
tozsamosc_lokalna() {
  [ -n "$1" ] && [ ${#1} -le 200 ] || return 1
  case "$1" in "ad hoc"|"Developer ID Application: "*|*[[:cntrl:]]*) return 1 ;; esac
  return 0
}
# Odczyt zapisanej tożsamości (POPRZEDNIA; pusto = brak albo zły kształt). Te same warunki co ustawienie Developer ID:
# zwykły plik, nie link, mój, nikt inny nie pisze do niego ani do katalogu stanu, jeden wiersz.
poprzednia_tozsamosc() {
  local v n
  POPRZEDNIA=""
  [ -f "$PLIK_POPRZEDNIA" ] && bezpieczna "$PLIK_POPRZEDNIA" && bezpieczna "$STAN" || return 1
  n=$(wc -c < "$PLIK_POPRZEDNIA" 2>/dev/null | tr -d ' '); [[ $n =~ ^[0-9]+$ ]] && [ "$n" -le 256 ] || return 1
  [ "$(wc -l < "$PLIK_POPRZEDNIA" | tr -d ' ')" -le 1 ] || return 1
  v=$(cat "$PLIK_POPRZEDNIA")
  tozsamosc_lokalna "$v" || return 1
  POPRZEDNIA=$v
}
# Zapis tożsamości lokalnej zainstalowanej kopii (przed przestawieniem). Kod 0 = zapisane, 1 = nic do zapisania
# (kopia już z Developer ID, ad hoc, z Team ID albo jej brak: zostaje to, co zapisano wcześniej), 2 = błąd zapisu.
zapisz_poprzednia() {  # <app>
  local au t n
  [ -d "$1" ] || return 1
  au=$(autorytet_podpisu "$1")
  tozsamosc_lokalna "$au" || return 1
  t=$(pole_podpisu "$1" TeamIdentifier)
  case "$t" in ""|"not set") ;; *) return 1 ;; esac
  katalog_stanu && bezpieczna "$STAN" || return 2
  n="$PLIK_POPRZEDNIA.tmp.$$"
  ( umask 077; printf '%s\n' "$au" > "$n" ) && chmod 600 "$n" && mv -f "$n" "$PLIK_POPRZEDNIA" || { rm -f "$n"; return 2; }
  POPRZEDNIA=$au
}
# Gotowa aplikacja z obrazu .dmg: BUILDINFO z odciskiem drzewa eksportu albo znacznikiem pierwszego uruchomienia.
gotowa_z_dmg() {
  local b="$1/Contents/Resources/BUILDINFO.json" e f
  [ -f "$b" ] || return 1
  e=$(plutil -extract exportTree raw -o - "$b" 2>/dev/null) || e=""
  f=$(plutil -extract firstRunReady raw -o - "$b" 2>/dev/null) || f=""
  [ -n "$e" ] || [ "$f" = true ] || [ "$f" = 1 ]
}
# Działająca aplikacja podpisana Developer ID: czy ta droga może ją aktualizować. Kod 0 = tak (ZESPOL, DR_APP);
# 1 = nie, z opisem do logu w POWOD_DEVID i zdaniem dla człowieka w ZDANIE_PODPISU (puste = dzisiejsze zdanie klasy).
ocen_developer_id() {
  local t
  POWOD_DEVID=""; ZDANIE_PODPISU=""; ZESPOL=""; DR_APP=""
  ustawienie_devid
  case "$DEVID_STAN" in
    brak) POWOD_DEVID="app signature: »${ID}« (a local identity is needed)"; return 1 ;;
    zle)  POWOD_DEVID="$PLIK_DEVID: not one line \"Developer ID Application: <name> (<TEAMID>)\", a link, not yours, or writable by others"
          ZDANIE_PODPISU="The updater's Developer ID setting looks wrong, so nothing was built. Set it again with --developer-id, or turn it off with --developer-id off."
          return 1 ;;
  esac
  if gotowa_z_dmg "$APP"; then
    POWOD_DEVID="the running app is the downloadable app (BUILDINFO exportTree / firstRunReady): it updates through Sparkle, this path never replaces it"
    ZDANIE_PODPISU="This is the downloadable modularOS app. It updates through its own updater, never from the source code."
    return 1
  fi
  if [ "$ID" != "$DEVID_ZGODA" ]; then
    POWOD_DEVID="app signature: »${ID}«, the Developer ID allowed for source builds: »${DEVID_ZGODA}«"
    ZDANIE_PODPISU="This copy of modularOS is signed with a different Developer ID than the one allowed for updates from the source code."
    return 1
  fi
  ZESPOL=$(zespol_tozsamosci "$ID")
  t=$(pole_podpisu "$APP" TeamIdentifier)
  if [ "$t" != "$ZESPOL" ]; then
    POWOD_DEVID="app TeamIdentifier: »${t:-none}«, the identity says $ZESPOL"
    ZDANIE_PODPISU="This copy of modularOS is signed with a different Developer ID than the one allowed for updates from the source code."
    return 1
  fi
  DR_APP=$(dr_podpisu "$APP")
  [ -n "$DR_APP" ] || { POWOD_DEVID="the running app has no designated requirement"; return 1; }
  return 0
}
# Podpis działającej aplikacji. ID = tożsamość; DEVID = 1, gdy to dozwolony Developer ID. Wzorzec dla sprawdz_paczke:
# PACZKA_ID (tożsamość paczki) i PACZKA_DEVID (1 = także Team ID, DR i brak znaczników gotowej aplikacji).
# Kod 1 = ta droga tej aplikacji nie aktualizuje (POWOD_DEVID, ZDANIE_PODPISU).
ustal_podpis() {
  DEVID=0; POWOD_DEVID=""; ZDANIE_PODPISU=""
  ID=$(autorytet_podpisu "$APP")
  case "$ID" in
    ""|"ad hoc") POWOD_DEVID="app signature: »${ID:-none}« (a local identity is needed)"; return 1 ;;
    "Developer ID Application: "*) ocen_developer_id || return 1; DEVID=1 ;;
  esac
  PACZKA_ID=$ID; PACZKA_DEVID=$DEVID
  return 0
}

# Git bez pytań; błąd → klasa w KLASA_GIT (offline | dostep | inny).
git_q() { "$GIT_SIEC" -c credential.interactive=never "$@"; }
klasa_bledu_git() {
  case "$1" in
    *"Could not resolve host"*|*"Failed to connect"*|*"Couldn't connect"*|*"Operation timed out"*|*"Network is unreachable"*|*"timed out"*) KLASA_GIT=offline ;;
    *"Remote branch"*"not found"*|*"couldn't find remote ref"*) KLASA_GIT=brak-galezi ;;
    *"Authentication failed"*|*"could not read Username"*|*"unable to get password"*|*"Repository not found"*|*"403"*|*"terminal prompts disabled"*|*"Permission denied"*) KLASA_GIT=dostep ;;
    *) KLASA_GIT=inny ;;
  esac
}

# SHA gałęzi kanału na zdalnym repo (ls-remote, 20 s). Wynik: ZDALNY albo KLASA_GIT.
zdalny_main() {
  local out
  ZDALNY=""
  out=$(z_limitem 20 git_q ls-remote "$URL" "refs/heads/$GALAZ" 2>&1); local k=$?
  if [ $k = 124 ]; then KLASA_GIT=offline; return 1; fi
  if [ $k != 0 ]; then klasa_bledu_git "$out"; return 1; fi
  ZDALNY=$(printf '%s\n' "$out" | awk -v r="refs/heads/$GALAZ" '$2 == r { print $1; exit }')
  [ -n "$ZDALNY" ] || { KLASA_GIT=brak-galezi; return 1; }
  [[ $ZDALNY =~ ^[0-9a-f]{40}$ ]] || { KLASA_GIT=inny; return 1; }
}

# Własny klon: pierwszy raz bez plików (--filter=blob:none --no-checkout), potem fetch samej gałęzi kanału.
# Klon wskazujący na inne repo = błąd (nie przepinamy go po cichu).
przygotuj_klon() {
  local out o
  katalog_stanu || return 1
  if [ -d "$KLON/.git" ]; then
    o=$(git -C "$KLON" remote get-url origin 2>/dev/null)
    if [ "$o" != "$URL" ]; then KLASA_GIT=klon-obcy; return 1; fi
  else
    mkdir -p "$(dirname "$KLON")" || return 1
    rm -rf "$KLON.nowy"
    out=$(z_limitem 300 git_q clone --quiet --filter=blob:none --no-checkout --single-branch --branch "$GALAZ" "$URL" "$KLON.nowy" 2>&1)
    local k=$?
    if [ $k != 0 ]; then rm -rf "$KLON.nowy"; [ $k = 124 ] && KLASA_GIT=offline || klasa_bledu_git "$out"; return 1; fi
    mv "$KLON.nowy" "$KLON" || return 1
  fi
  out=$(z_limitem 300 git_q -C "$KLON" fetch --quiet --prune origin "+refs/heads/$GALAZ:refs/remotes/origin/$GALAZ" 2>&1)
  local k=$?
  if [ $k != 0 ]; then [ $k = 124 ] && KLASA_GIT=offline || klasa_bledu_git "$out"; return 1; fi
  CEL_SHA=$(git -C "$KLON" rev-parse --verify -q "refs/remotes/origin/$GALAZ^{commit}") || { KLASA_GIT=inny; return 1; }
}

# Zmiany między zainstalowanym commitem a main (w klonie). ZMIAN = liczba commitów bez scaleń albo „?”;
# ZNANY = 1, gdy zainstalowany commit leży na obecnej origin/main klonu; NOWSZA = 1, gdy main jest już w zainstalowanej wersji.
policz_zmiany() {  # <zainstalowany> <cel>
  local z=$1 c=$2 pelny
  ZMIAN="?"; ZNANY=0; NOWSZA=0
  pelny=$(git -C "$KLON" rev-parse --verify -q "$z^{commit}" 2>/dev/null) || return 0
  # Sam obiekt w klonie nie wystarczy (po przepisaniu main stare commity zostają jako obiekty) — zainstalowany
  # commit musi leżeć na obecnej origin/main.
  git -C "$KLON" merge-base --is-ancestor "$pelny" "refs/remotes/origin/$GALAZ" 2>/dev/null || return 0
  ZNANY=1
  if git -C "$KLON" merge-base --is-ancestor "$c" "$pelny" 2>/dev/null; then NOWSZA=1; ZMIAN=0; return 0; fi
  ZMIAN=$(git -C "$KLON" rev-list --count --no-merges "$pelny..$c" 2>/dev/null || echo "?")
}
wypisz_zmiany() {  # <zainstalowany> <cel>; najwyżej 20 tytułów
  local zakres="$1..$2"
  [ "$ZNANY" = 1 ] || zakres="-n 8 $2"
  # shellcheck disable=SC2086
  git -C "$KLON" log --no-merges --format='%h %s' -n 20 $zakres 2>/dev/null | while IFS= read -r l; do znacznik zmiana "$l"; done
}

# Narzędzia budowy (te same co krok 1 scripts/zbuduj.sh) — sprawdzane PRZED pobieraniem, żeby brak node albo CLT nie
# wychodził dopiero po kilku minutach jako „budowa nie wyszła”. BRAKI = lista dla człowieka (pusta = wszystko jest).
sprawdz_narzedzia() {
  local v m
  BRAKI=""
  dodaj() { BRAKI="${BRAKI:+$BRAKI, }$1"; }
  command -v git >/dev/null 2>&1 || dodaj "git"
  if command -v "$NODE" >/dev/null 2>&1; then
    v=$("$NODE" -v 2>/dev/null); v=${v#v}; m=${v%%.*}
    if [[ $m =~ ^[0-9]+$ ]] && [ "$m" -ge 22 ]; then info "node: v$v ($(command -v "$NODE"))"; else dodaj "Node.js 22 or newer (found ${v:-an unknown version})"; fi
  else
    dodaj "Node.js 22 or newer (node)"
  fi
  if command -v "$NPM" >/dev/null 2>&1; then info "npm: $("$NPM" -v 2>/dev/null)"; else dodaj "npm"; fi
  if "$XCRUN" --find swift >/dev/null 2>&1; then info "swift: $("$XCRUN" --find swift 2>/dev/null)"; else dodaj "Xcode Command Line Tools (swift)"; fi
  [ -z "$BRAKI" ]
}

# Pierwsza budowa w tym klonie (bez vendor/ i node_modules) trwa dłużej.
pierwsza_budowa() { [ -d "$KLON/apps/macos/vendor" ] && [ -d "$KLON/core/node_modules" ] && echo nie || echo tak; }

# ── Blokada ───────────────────────────────────────────────────────────────────────────────────────────────────────
BLOKADA="$STAN/blokada"
MAM_BLOKADE=0
# Rodzaj przebiegu w blokadzie (<stan>/blokada/rodzaj): w-tle | sprawdz | reczny | podmiana | wtyczka.
if [ "$TRYB" = przygotuj ] && [ $W_TLE = 1 ]; then RODZAJ=w-tle
elif [ "$TRYB" = sprawdz ]; then RODZAJ=sprawdz
elif [ "$TRYB" = wtyczka ]; then RODZAJ=wtyczka
else RODZAJ=reczny; fi
# Ręczny przebieg, który może przejąć blokadę od przygotowania w tle albo sprawdzenia.
PRZEJMUJE=0
case "$TRYB" in aktualizuj) PRZEJMUJE=1 ;; przygotuj) [ $W_TLE = 1 ] || PRZEJMUJE=1 ;; esac
zapisz_blokade() { echo $$ > "$BLOKADA/pid"; echo "$RODZAJ" > "$BLOKADA/rodzaj"; MAM_BLOKADE=1; }
oznacz_blokade() { [ $MAM_BLOKADE = 1 ] && echo "$1" > "$BLOKADA/rodzaj"; return 0; }
# Rodzaj przebiegu trzymającego blokadę. Blokada bez pliku „rodzaj” (starsza wersja skryptu): przygotowanie w tle
# rozpoznane po przygotowanie.json (status preparing, ten sam PID, background true).
rodzaj_blokady() {  # <pid>
  local r
  r=$(cat "$BLOKADA/rodzaj" 2>/dev/null)
  if [ -z "$r" ] && [ -f "$STAN_PRZYG" ] \
     && [ "$(plutil -extract status raw -o - "$STAN_PRZYG" 2>/dev/null)" = preparing ] \
     && [ "$(plutil -extract pid raw -o - "$STAN_PRZYG" 2>/dev/null)" = "$1" ] \
     && [ "$(plutil -extract background raw -o - "$STAN_PRZYG" 2>/dev/null)" = true ]; then r=w-tle; fi
  printf '%s\n' "${r:-nieznany}"
}
zablokuj() {
  local p r
  katalog_stanu || return 1
  if mkdir "$BLOKADA" 2>/dev/null; then zapisz_blokade; return 0; fi
  p=$(cat "$BLOKADA/pid" 2>/dev/null)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
    r=$(rodzaj_blokady "$p")
    # Przejęcie: tylko ręczny przebieg, tylko od przygotowania w tle albo sprawdzenia, tylko gdy PID to naprawdę
    # ten skrypt (PID użyty ponownie przez inny proces nigdy nie dostaje sygnału).
    [ $PRZEJMUJE = 1 ] || return 4
    case "$r" in w-tle|sprawdz) ;; *) return 4 ;; esac
    case "$(ps -o command= -p "$p" 2>/dev/null)" in *aktualizuj.sh*) ;; *) return 4 ;; esac
    info "taking over from the $([ "$r" = w-tle ] && echo 'background preparation' || echo 'update check') (PID $p): stopping it"
    zatrzymaj_drzewo "$CZEKAJ_PRZEJECIE" "$p"
    kill -0 "$p" 2>/dev/null && zyje "$p" && return 4
    [ "$r" = w-tle ] && rm -f "$STAN_PRZYG"          # jego stan „preparing” już nie obowiązuje
    znacznik przejete "$r"
  fi
  rm -rf "$BLOKADA"                                   # po przebiegu, który zginął albo został zatrzymany
  mkdir "$BLOKADA" 2>/dev/null || return 4
  zapisz_blokade
}
odblokuj() { [ $MAM_BLOKADE = 1 ] && rm -rf "$BLOKADA"; MAM_BLOKADE=0; }
trap odblokuj EXIT

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# --sprawdz
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
sprawdz() {
  local z
  ustal_repo || { znacznik stan blad; znacznik blad "$KLASA_REPO" "$(zdanie "$KLASA_REPO")"; return 1; }
  znacznik repo "$REPO"
  znacznik galaz "$GALAZ"
  ustal_aplikacje; case $? in
    1) znacznik stan blad; znacznik blad aplikacja "modularOS isn't in Applications."; return 1 ;;
    2) znacznik stan blad; znacznik blad aplikacja "modularOS runs only from Applications."; return 1 ;;
  esac
  z=$(commit_aplikacji "$APP") || { znacznik stan blad; znacznik blad buildinfo "This copy of modularOS doesn't say which code it was built from."; return 1; }
  znacznik zainstalowana "$z"
  if ! zdalny_main; then
    znacznik stan "$([ "$KLASA_GIT" = offline ] && echo offline || echo blad)"
    [ "$KLASA_GIT" = offline ] || znacznik blad "$KLASA_GIT" "$(zdanie "$KLASA_GIT")"
    return 0
  fi
  znacznik main "$ZDALNY"
  case "$ZDALNY" in "$z"*) znacznik stan aktualna; return 0 ;; esac
  [ $SUCHO = 1 ] && { znacznik stan dostepna; znacznik zmian "?"; info "(dry run: no history download)"; return 0; }
  if ! zablokuj; then
    # Klon zajmuje przygotowanie w tle: main na GitHubie jest inny niż zainstalowany, więc aktualizacja jest
    # (liczba zmian nieznana). Inne przebiegi: zajęte.
    local hp; hp=$(cat "$BLOKADA/pid" 2>/dev/null)
    if [ -n "$hp" ] && [ "$(rodzaj_blokady "$hp")" = w-tle ]; then
      znacznik stan dostepna; znacznik zmian "?"; info "the updater's clone is busy with a background preparation"; return 0
    fi
    znacznik stan zajete; return 0
  fi
  if ! przygotuj_klon; then
    znacznik stan "$([ "$KLASA_GIT" = offline ] && echo offline || echo blad)"
    [ "$KLASA_GIT" = offline ] || znacznik blad "$KLASA_GIT" "$(zdanie "$KLASA_GIT")"
    return 0
  fi
  policz_zmiany "$z" "$CEL_SHA"
  if [ "$NOWSZA" = 1 ]; then znacznik stan aktualna; return 0; fi
  # Build deweloperski / z innego repo (np. prywatne monorepo, a śledzone jest publiczne): zainstalowanego
  # commitu nie ma w historii śledzonej gałęzi — main tego repo może być STARSZY. Żadnej propozycji ani budowy.
  if [ "$ZNANY" != 1 ]; then znacznik stan obca; info "commit $z is not in the history of $REPO (branch $GALAZ): development build"; return 0; fi
  znacznik stan dostepna
  znacznik zmian "$ZMIAN"
  znacznik pierwsza "$(pierwsza_budowa)"
  wypisz_zmiany "$z" "$CEL_SHA"
  return 0
}

# Jedno ludzkie zdanie na klasę błędu (te same teksty ma GitUpdateCopy w aplikacji).
zdanie() {
  case "$1" in
    offline) echo "Can't reach GitHub. Check your connection and try again." ;;
    dostep) echo "GitHub didn't let this Mac read the modularOS code. Sign in again: open Get started… from the menu bar, then More › Repair this install › Open." ;;
    klon-obcy) echo "The updater's copy of the code points to another repository. Delete it and try again." ;;
    repo) echo "The registered modularOS repository name looks wrong." ;;
    galaz) echo "The update channel's branch name looks wrong. See it with: bash ~/modularos/start.sh channel" ;;
    brak-galezi) echo "The update channel's branch isn't on GitHub. See it with: bash ~/modularos/start.sh channel" ;;
    aplikacja) echo "modularOS runs only from Applications." ;;
    podpis) echo "This copy of modularOS isn't signed with a local identity on this Mac, so it can't rebuild itself." ;;
    budowa) echo "The new version didn't build. Your current version is untouched." ;;
    weryfikacja) echo "The new version built, but its signature or version didn't check out. Your current version is untouched." ;;
    nie-zamknieta) echo "modularOS didn't quit, so nothing was replaced." ;;
    anulowano) echo "Update cancelled. Your current version is untouched." ;;
    podmiana) echo "Replacing the app failed, so the previous version was put back." ;;
    start) echo "The new version didn't start, so the previous version was put back." ;;
    zajete) echo "An update is already in progress. Wait for it to finish." ;;
    zawieszona) echo "The update stopped responding and was cancelled. Your current version is untouched." ;;
    sdk) echo "Apple's developer tools on this Mac can't build modularOS: their macOS SDK needs the full Xcode, and no macOS 26 SDK is installed. Install Xcode from the App Store, or Command Line Tools for Xcode 26 from developer.apple.com/download/all, then try again. Your current version is untouched." ;;
    narzedzia) echo "Some build tools are missing. Install them from Get started… in the menu bar (More › Repair this install › Open), then try again." ;;
    miejsce) echo "There isn't enough free disk space to update. Your current version is untouched." ;;
    brak-gotowej) echo "There's no prepared update to install. modularOS will prepare it again." ;;
    brak-kopii) echo "There's no earlier version in ~/modularOS-kopie to go back to." ;;
    obca) echo "This is a development build. Updates are off." ;;
    potwierdzenie) echo "Couldn't confirm this version with GitHub. Try again when you're online." ;;
    *) echo "Something went wrong while updating. The log has the details." ;;
  esac
}

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# Wspólne kroki --aktualizuj, --przygotuj, --podmien, --przywroc
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
STARA_ZAMKNIETA=0     # 1 = aplikacja zamknięta przez nas (przy błędzie trzeba ją uruchomić z powrotem)
ODLOZONA=""           # stara aplikacja odłożona obok na czas podmiany
NOWA_KAT=""           # katalog z kopią nowej wersji obok aplikacji (.moduleONE-nowa-PID), do sprzątnięcia przy porażce
PODMIENIONA=0         # 1 = nowa wersja leży na miejscu aplikacji (proces z tej ścieżki to już nowa wersja)
OTWARTA=0             # 1 = `open` nowej wersji poszedł (jej proces może jeszcze nie być widoczny dla pgrep)
DRUGA_SZANSA=2        # tyle sekund porażka po `open` czeka jeszcze na proces nowej wersji, zanim wróci do starej
PODMIANA_CEL=""; PODMIANA_ZMIAN="?"
Z=""; CEL_SHA=""; ZMIAN="?"; WTYCZKA_ZMIENIONA=false; ID=""; NOWA=""; PRZYWROCONA=false

porazka() {  # <klasa> [szczegół do logu]
  local klasa=$1 z wynik=failed zla
  trap '' TERM HUP INT                                  # powrót do starej wersji nie daje się przerwać w połowie
  [ -n "$NOWA_KAT" ] && rm -rf "$NOWA_KAT" 2>/dev/null; NOWA_KAT=""
  # Nowa wersja już działa z miejsca aplikacji: jej paczki nie wolno usunąć spod działającego procesu.
  if [ -n "$ODLOZONA" ] && [ $PODMIENIONA = 1 ] && nowa_startuje; then
    [ -n "${2:-}" ] && info "$2"
    info "the new version is running: it stays (the previous one is backed up in $KOPIE/)"
    po_starcie; exit 0
  fi
  { [ -n "$ODLOZONA" ] || [ $STARA_ZAMKNIETA = 1 ]; } && wynik=rolled_back
  [ -n "${2:-}" ] && info "$2"
  z=$(zdanie "$klasa")
  [ "$klasa" = narzedzia ] && [ -n "${BRAKI:-}" ] && z="Missing build tools: $BRAKI. Install them from Get started… in the menu bar (More › Repair this install › Open), then try again."
  [ "$klasa" = podpis ] && [ -n "${ZDANIE_PODPISU:-}" ] && z=$ZDANIE_PODPISU
  rm -rf "$GOTOWA.nowa" 2>/dev/null                    # połowa przygotowanej wersji nigdy nie zostaje
  if [ -n "$ODLOZONA" ] && [ -d "$ODLOZONA" ]; then
    info "putting the previous version back"
    # Najpierw dwie zmiany nazwy, usuwanie na końcu: przerwanie w środku nie zostawia pustego miejsca na aplikację.
    zla="$KAT_APP/.moduleONE-nowa-$$-odrzucona.app"
    [ -e "$APP" ] && { mv "$APP" "$zla" 2>/dev/null || rm -rf "$APP" 2>/dev/null; }
    mv "$ODLOZONA" "$APP" && ODLOZONA=""
    rm -rf "$zla" 2>/dev/null
  fi
  if [ $STARA_ZAMKNIETA = 1 ] && [ -d "$APP" ]; then
    info "starting the previous version"
    otworz_aplikacje || true
  fi
  if [ $SUCHO = 0 ]; then
    if [ "$TRYB" = przygotuj ]; then
      # Etap w tle: cicho dla pracy — tylko stan dla menu i About (ostatnia.json zostaje dla podmiany).
      zapisz_json "$STAN_PRZYG" "status=failed" "class=$klasa" "sentence=$z" "log=${LOG:-}" "from=$Z" "target=$CEL_SHA" \
        "background=#$([ $W_TLE = 1 ] && echo true || echo false)" "at=$(teraz_utc)"
    else
      zapisz_wynik "status=failed" "class=$klasa" "sentence=$z" "log=${LOG:-}" "from=$Z" "to=$CEL_SHA" \
        "appClosed=#$([ $STARA_ZAMKNIETA = 1 ] && echo true || echo false)" "restore=#$PRZYWROCONA" "at=$(teraz_utc)"
    fi
  fi
  raport "$wynik" "$klasa"
  znacznik blad "$klasa" "$z"
  exit 1
}

# ── Raport o wyniku: jeden wiersz w kolejce usługi, bez sieci ──
# Tylko pola ze schematu zdarzenia update_finished: wynik, klasa z zamkniętej listy (inna = other), wersje aplikacji
# w postaci x.y.z[-alpha|beta|rc.n] (grupy cyfr najwyżej po 4, razem najwyżej 24 znaki) i przedział czasu. Nigdy log,
# ścieżka ani zdanie.
RAPORT_START=$SECONDS; WERSJA_OD=""; WERSJA_DO=""
KLASY_RAPORTU=" anulowano aplikacja brak-gotowej brak-kopii budowa buildinfo miejsce narzedzia nie-zamknieta obca podmiana podpis potwierdzenie przygotowanie repo sdk start weryfikacja zawieszona "
wersja_aplikacji() {  # <app> → wersja albo nic
  local v
  v=$(plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist" 2>/dev/null) || return 0
  [ ${#v} -le 24 ] && [[ $v =~ ^[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?(-(alpha|beta|rc)\.[0-9]{1,4})?$ ]] && printf '%s' "$v"
  return 0
}
raporty_wylaczone() {
  local v n s re='"enabled"[[:space:]]*:[[:space:]]*false'
  [ -n "$TEL_DIR" ] && [ -d "$TEL_DIR" ] && [ ! -L "$TEL_DIR" ] || return 0
  { [ -e "$TEL_DIR/disabled" ] || [ -L "$TEL_DIR/disabled" ]; } && return 0
  # Plik stanu: tylko zwykły plik i tylko pierwsze 4 KB (potok nazwany w tym miejscu zawiesiłby aktualizację).
  if [ -f "$TEL_DIR/state.json" ] && [ ! -L "$TEL_DIR/state.json" ]; then
    s=$(head -c 4096 "$TEL_DIR/state.json" 2>/dev/null); [[ $s =~ $re ]] && return 0
  fi
  v=$(printf '%s' "${MO_TELEMETRY:-}" | tr 'A-Z' 'a-z' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  case "$v" in 0|false|off|no|disabled) return 0 ;; esac
  for n in MODULAROS_TELEMETRY_DISABLED DO_NOT_TRACK; do
    v=$(printf '%s' "${!n:-}" | tr 'A-Z' 'a-z' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    case "$v" in ""|0|false) ;; *) return 0 ;; esac
  done
  return 1
}
raport() {  # <ok|failed|rolled_back> [klasa]
  local f="$TEL_DIR/outbox.jsonl" s d p k
  [ $SUCHO = 0 ] || return 0
  case "$TRYB" in aktualizuj|podmien|przywroc) ;; *) return 0 ;; esac
  raporty_wylaczone && return 0
  [ -L "$f" ] && return 0
  { [ ! -e "$f" ] || [ -f "$f" ]; } || return 0
  s=$((SECONDS - RAPORT_START))
  if [ $s -lt 1 ]; then d=lt_1s; elif [ $s -lt 5 ]; then d=lt_5s; elif [ $s -lt 30 ]; then d=lt_30s
  elif [ $s -lt 120 ]; then d=lt_2m; elif [ $s -lt 600 ]; then d=lt_10m; else d=gte_10m; fi
  p="\"result\":\"$1\",\"duration\":\"$d\""
  if [ "$1" != ok ]; then
    k=${2:-other}; case "$KLASY_RAPORTU" in *" $k "*) ;; *) k=other ;; esac
    p="$p,\"failure_class\":\"$k\""
  fi
  [ -n "$WERSJA_OD" ] && p="$p,\"from_version\":\"$WERSJA_OD\""
  [ -n "$WERSJA_DO" ] && p="$p,\"to_version\":\"$WERSJA_DO\""
  ( umask 077; printf '{"v":1,"src":"updater","event":"update_finished","timestamp":"%s","properties":{%s}}\n' "$(teraz_utc)" "$p" >> "$f" ) 2>/dev/null
  return 0
}

# Aplikację (nową albo przywróconą starą) uruchamiamy z CZYSTYM środowiskiem. Aktualizator bywa wołany z drzewa
# procesów terminala agenta (CLAUDECODE=1, CLAUDE_*, CODEX_*, MC_*); `open` przekazałby to aplikacji, a strażnik tras
# demona wziąłby ją wtedy za agenta (403 na pin / focus-mode / dismiss). Zostaje minimum, którego potrzebuje `open`.
otworz_aplikacje() {
  local u=${USER:-$(id -un 2>/dev/null)}
  env -i HOME="$HOME" USER="$u" LOGNAME="${LOGNAME:-$u}" TMPDIR="${TMPDIR:-/tmp/}" LANG="${LANG:-en_US.UTF-8}" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin "$OPEN" "$APP" >/dev/null 2>&1
}

wlasny_proces_aplikacji() {  # <pid>: żyje i jego program leży w zainstalowanej aplikacji
  kill -0 "$1" 2>/dev/null || return 1
  case "$(ps -o command= -p "$1" 2>/dev/null)" in "$APP/Contents/MacOS/"*) return 0 ;; esac
  return 1
}

dziala() {  # czy zainstalowana aplikacja działa (PID od aplikacji albo dowolny proces z jej bundla)
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
    case "$(ps -o command= -p "$PID" 2>/dev/null)" in "$APP/Contents/MacOS/"*) return 0 ;; esac
  fi
  "$PGREP" -f "$APP/Contents/MacOS/" >/dev/null 2>&1
}

# Wspólny początek każdego przebiegu: repo, aplikacja, jej commit (Z) i tożsamość podpisu (ID).
aplikacja_i_podpis() {
  etap sprawdzam "1. App and signature"
  ustal_repo || porazka "$KLASA_REPO" "the update channel in the setup engine config does not look like owner/name and a branch"
  ustal_aplikacje || porazka aplikacja "no $NAZWA_APP in /Applications or ~/Applications"
  Z=$(commit_aplikacji "$APP") || porazka buildinfo "$APP: no moduleONECommit in BUILDINFO.json"
  WERSJA_OD=$(wersja_aplikacji "$APP")
  ustal_podpis || porazka podpis "$POWOD_DEVID"
  info "app: $APP"
  info "commit: ${Z} · signature: »${ID}«$([ $DEVID = 1 ] && echo " (Developer ID allowed for source builds, Team ID $ZESPOL)")"
  info "repo: $REPO (branch $GALAZ)"
  znacznik repo "$REPO"
  znacznik galaz "$GALAZ"
  znacznik zainstalowana "$Z"
}

# Paczka do podmiany: podpis ważny (strict), ta sama tożsamość co działająca aplikacja, BUILDINFO = oczekiwany commit
# (pusty = dowolny poprawny). Wynik: 0 (KOMMIT_PACZKI) albo 1 z opisem do logu w POWOD.
# Wzorzec podpisu: PACZKA_ID (zwykle = ID) i PACZKA_DEVID; przy Developer ID także ten sam Team ID, ten sam DR co
# działająca aplikacja (inny DR = system zapomina zgody) i brak znaczników gotowej aplikacji z .dmg.
KOMMIT_PACZKI=""; POWOD=""; PACZKA_ID=""; PACZKA_DEVID=0; DEVID=0; ZESPOL=""; DR_APP=""
sprawdz_paczke() {  # <app> [<oczekiwany commit>]
  local a=$1 cel=${2:-} bc au t d
  POWOD=""
  [ -d "$a" ] && [ ! -L "$a" ] || { POWOD="missing $a"; return 1; }
  "$CODESIGN" --verify --strict "$a" >/dev/null 2>&1 || { POWOD="codesign --verify --strict: fails"; return 1; }
  au=$(autorytet_podpisu "$a")
  [ "$au" = "$PACZKA_ID" ] || { POWOD="the bundle is signed »${au}«, the running app »${PACZKA_ID}«"; return 1; }
  if [ "$PACZKA_DEVID" = 1 ]; then
    t=$(pole_podpisu "$a" TeamIdentifier)
    [ "$t" = "$ZESPOL" ] || { POWOD="the bundle TeamIdentifier is »${t:-none}«, the running app $ZESPOL"; return 1; }
    d=$(dr_podpisu "$a")
    [ -n "$d" ] && [ "$d" = "$DR_APP" ] || { POWOD="the bundle designated requirement »${d:-none}« ≠ the running app »${DR_APP}« (macOS would forget its permissions)"; return 1; }
    # Ten sam tekst to za mało: paczka musi kryptograficznie spełniać DR działającej aplikacji.
    "$CODESIGN" --verify --strict -R "=$DR_APP" "$a" >/dev/null 2>&1 \
      || { POWOD="the bundle does not satisfy the running app's designated requirement (codesign -R)"; return 1; }
    info "designated requirement: »${d}« (text equal, codesign -R satisfied)"
    ! gotowa_z_dmg "$a" || { POWOD="the bundle carries the ready-app markers (exportTree / firstRunReady)"; return 1; }
  fi
  bc=$(commit_aplikacji "$a") || { POWOD="the bundle has no moduleONECommit"; return 1; }
  if [ -n "$cel" ]; then case "$cel" in "$bc"*) ;; *) POWOD="bundle BUILDINFO: $bc, expected ${cel:0:12}"; return 1 ;; esac; fi
  KOMMIT_PACZKI=$bc
  return 0
}

miejsce() {  # <katalog> <MB> <etap do logu>
  local w
  w=$(wolne_mb "$1")
  [[ $w =~ ^[0-9]+$ ]] || return 0                      # nie da się zmierzyć: nie blokujemy
  [ "$w" -ge "$2" ] || porazka miejsce "free space: $w MB, at least $2 MB needed ($3)"
}

# ── Etap „przygotuj”: kod, budowa, sprawdzenie. Aplikacja działa przez cały czas. Wynik: NOWA (zbudowana paczka). ──
przygotuj_etapy() {
  local out wer num
  info "PATH: $PATH"
  sprawdz_narzedzia || porazka narzedzia "missing build tools: $BRAKI"

  if [ $SUCHO = 1 ]; then
    if zdalny_main; then
      info "$GALAZ on GitHub: ${ZDALNY:0:12}"
      case "$ZDALNY" in "$Z"*) info "nothing new"; znacznik koniec aktualna; exit 0 ;; esac
    else
      info "GitHub unreachable ($KLASA_GIT)"
    fi
    info "would do: clone/fetch in $KLON → checkout --detach origin/$GALAZ"
    info "          scripts/zbuduj.sh --tozsamosc \"$ID\" (without --instaluj)$([ $W_TLE = 1 ] && echo ' at low priority')"
    [ "$TRYB" = przygotuj ] && info "          copy the checked version to $GOTOWA (without quitting the app)" \
                            || info "          quit the app, back up to $KOPIE/, replace $APP, open"
    znacznik koniec na-sucho
    exit 0
  fi
  katalog_stanu || porazka przygotowanie "could not create $STAN"
  miejsce "$STAN" "$MIN_MB_BUDOWA" "build"

  etap pobieram "2. Code from $REPO ($GALAZ)"
  przygotuj_klon || porazka "$KLASA_GIT" "git: $KLASA_GIT"
  info "$GALAZ: ${CEL_SHA:0:12}"
  znacznik cel "${CEL_SHA:0:12}"
  case "$CEL_SHA" in "$Z"*) info "the installed version is already the head of $GALAZ, nothing to do"; usun_gotowa; znacznik koniec aktualna; exit 0 ;; esac
  policz_zmiany "$Z" "$CEL_SHA"
  [ "$ZNANY" = 1 ] || porazka obca "commit $Z is not in the history of $REPO (branch $GALAZ): development build, building nothing"
  znacznik zmian "$ZMIAN"
  [ "$TRYB" = przygotuj ] && zapisz_json "$STAN_PRZYG" "status=preparing" "pid=#$$" "from=$Z" "target=$CEL_SHA" \
    "background=#$([ $W_TLE = 1 ] && echo true || echo false)" "log=${LOG:-}" "at=$(teraz_utc)"
  # Klon należy wyłącznie do aktualizatora: przywracamy śledzone pliki, potem odłączony checkout.
  git -C "$KLON" checkout -q -- . 2>/dev/null
  out=$(z_limitem 600 git_q -C "$KLON" -c advice.detachedHead=false checkout -q --detach "$CEL_SHA" 2>&1) \
    || { klasa_bledu_git "$out"; porazka "$KLASA_GIT" "git checkout: $out"; }
  info "code: $(git -C "$KLON" log -1 --format='%h %s')"

  anulowano_teraz && porazka anulowano
  etap buduje "3. Build (scripts/zbuduj.sh, a few minutes)$([ $W_TLE = 1 ] && echo ', low priority')"
  local zbuduj="$KLON/scripts/zbuduj.sh"
  [ $SANDBOX = 1 ] && [ -n "${MO_UPDATE_BUILD:-}" ] && zbuduj=$MO_UPDATE_BUILD
  buduj_pod_straznikiem "$zbuduj"

  etap weryfikuje "4. Checking the new app"
  wer=$(tr -d '[:space:]' < "$KLON/apps/macos/VERSION" 2>/dev/null); num=$(tr -d '[:space:]' < "$KLON/apps/macos/BUILDNUMBER" 2>/dev/null)
  NOWA="$KLON/apps/macos/dist/moduleONE/$wer-$num/$NAZWA_APP"
  sprawdz_paczke "$NOWA" "$CEL_SHA" || porazka weryfikacja "$POWOD"
  info "OK: signature »${ID}«$([ $DEVID = 1 ] && echo ", Team ID $ZESPOL, the same designated requirement"), commit $KOMMIT_PACZKI"
  wtyczka_zmieniona "$APP" "$NOWA" && WTYCZKA_ZMIENIONA=true
  info "Obsidian plugin changed in the new version: $WTYCZKA_ZMIENIONA"
}

# Czas procesora (ms, łącznie) wszystkich potomków procesów z argumentów, z jednego odczytu tablicy procesów.
cpu_drzewa() {
  ps -axo pid=,ppid=,time= 2>/dev/null | awk -v korzenie=" $* " '
    { rodzic[$1] = $2; czas[$1] = $3; kolejnosc[NR] = $1 }
    END {
      n = split(korzenie, k, " "); for (i = 1; i <= n; i++) w[k[i]] = 1
      do { dodane = 0
        for (j = 1; j <= NR; j++) { p = kolejnosc[j]; if (!(p in w) && (rodzic[p] in w)) { w[p] = 1; dodane = 1 } }
      } while (dodane)
      for (p in w) { t = czas[p]; d = 0; if (t ~ /-/) { split(t, x, "-"); d = x[1]; t = x[2] }
        m = split(t, c, ":"); s = 0; for (i = 1; i <= m; i++) s = s * 60 + c[i]; suma += s + d * 86400 }
      printf "%d\n", suma * 1000 }'
}

# Budowa ze strażnikiem: wyjście wiersz po wierszu do logu, każdy wiersz odświeża puls; puls odświeża też postęp
# czasu procesora drzewa budowy (kompilacja jednego modułu w trybie release potrafi milczeć minutami, na słabym Macu
# w tle dłużej niż limit ciszy). Najwyżej LIMIT_BUDOWY s łącznie i LIMIT_CISZY s bez nowego wiersza i bez pracy
# procesora — potem całe drzewo procesów budowy dostaje SIGTERM, po 10 s SIGKILL, a przebieg kończy się klasą
# „zawieszona”.
buduj_pod_straznikiem() {  # <zbuduj.sh>
  local zb=$1 puls="$STAN/budowa.puls" kodf="$STAN/budowa.kod" p start teraz ost kod cpu cpu_ost=0 n=0 co
  co=$((LIMIT_CISZY / 4)); [ $co -gt 15 ] && co=15; [ $co -lt 1 ] && co=1     # co ile sekund odczyt czasu procesora
  rm -f "$kodf"; printf 0 > "$puls"
  ( ( cd "$KLON" && ${NISKI[@]+"${NISKI[@]}"} /bin/bash "$zb" --tozsamosc "$ID" ) 2>&1; echo $? > "$kodf" ) \
    | while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; printf 1 > "$puls"; done &
  p=$!
  start=$(date +%s)
  while zyje "$p"; do
    sleep 1
    n=$((n + 1))
    if [ $((n % co)) = 0 ]; then
      cpu=$(cpu_drzewa $$); cpu=${cpu:-0}
      [ "$cpu" -gt "$cpu_ost" ] && printf 1 > "$puls"
      cpu_ost=$cpu
    fi
    teraz=$(date +%s); ost=$(stat -f %m "$puls" 2>/dev/null || echo "$teraz")
    if [ $((teraz - start)) -ge "$LIMIT_BUDOWY" ] || [ $((teraz - ost)) -ge "$LIMIT_CISZY" ]; then
      info "the build ran $((teraz - start)) s, the last output $((teraz - ost)) s ago (limits: $LIMIT_BUDOWY s, $LIMIT_CISZY s of silence): stopping it"
      zatrzymaj_drzewo 10 $(potomkowie $$ | tr '\n' ' ')
      wait "$p" 2>/dev/null
      rm -f "$puls" "$kodf"
      porazka zawieszona "build watchdog: stopped"
    fi
  done
  wait "$p" 2>/dev/null
  kod=$(cat "$kodf" 2>/dev/null); rm -f "$puls" "$kodf"
  # 4 = SDK tych narzędzi nie zbuduje aplikacji, a starszego nie ma (zbuduj.sh, przed budową): osobna klasa.
  [ "$kod" = 4 ] && porazka sdk "zbuduj.sh exited with code 4 (macOS SDK)"
  [ "$kod" = 0 ] || porazka budowa "zbuduj.sh exited with code ${kod:-?}"
}

usun_gotowa() { rm -rf "$GOTOWA" "$GOTOWA.nowa" "$GOTOWA.stara" "$STAN_PRZYG" 2>/dev/null; return 0; }

# ── Etap „podmień”: zamknięcie, kopia starej, podmiana, start, powrót przy porażce. ──
zamknij_i_podmien() {  # <paczka> <commit docelowy> <zmian> [<suma drzewa>] → ostatnia.json
  local zr=$1 cel=$2 zmian=$3 suma=${4:-} t k tymcz kat vault="" teraz
  miejsce "$KAT_APP" "$MIN_MB_PODMIANA" "swap"
  anulowano_teraz && porazka anulowano
  etap zamykam "5. Quitting modularOS"
  oznacz_blokade podmiana                               # od teraz nikt nie przejmuje tego przebiegu
  # Sygnał (wylogowanie, zamknięcie systemu, zatrzymanie przebiegu) od zamykania do końca podmiany. Przed podmianą:
  # anulowano (zamknięta stara wersja wstaje z powrotem). W trakcie: stara wersja wraca na miejsce. Nowa wersja, która
  # już działa, zostaje (porazka ją rozpoznaje i kończy przebieg jak udany).
  PODMIANA_CEL=$cel; PODMIANA_ZMIAN=$zmian
  trap 'if [ -n "$ODLOZONA" ]; then porazka podmiana "stopped by a signal"; else porazka anulowano "stopped by a signal"; fi' TERM HUP INT
  znacznik zamknij
  local koniec_czekania=$((CZEKAJ_ZAMKNIECIE * 2)) term=0
  t=0
  while dziala; do
    anulowano_teraz && porazka anulowano
    if [ $t = $((CZEKAJ_OSASCRIPT * 2)) ]; then info "the app did not quit on its own within ${CZEKAJ_OSASCRIPT} s, asking it through osascript"; "$OSASCRIPT" -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true; fi
    if [ $t -ge $koniec_czekania ]; then
      # Ostatni krok: SIGTERM, ale tylko do procesu, który sam uruchomił ten przebieg (--pid) i działa z tej aplikacji.
      if [ $term = 0 ] && [ -n "$PID" ] && wlasny_proces_aplikacji "$PID"; then
        term=1
        info "the app is still running after ${CZEKAJ_ZAMKNIECIE} s, sending SIGTERM to PID $PID"
        kill -TERM "$PID" 2>/dev/null || true
        koniec_czekania=$((t + CZEKAJ_TERM * 2))
      else
        porazka nie-zamknieta "the app is still running after ${CZEKAJ_ZAMKNIECIE} s$([ $term = 1 ] && echo " and ${CZEKAJ_TERM} s after SIGTERM")"
      fi
    fi
    sleep 0.5; t=$((t + 1))
  done
  STARA_ZAMKNIETA=1
  info "quit"

  etap podmieniam "6. Replacing (backup of the old one in $KOPIE/)"
  mkdir -p "$KOPIE" || porazka podmiana "could not create $KOPIE"
  # Wersja, z której wracamy (--przywroc), dostaje znacznik — „Go Back” jej nie proponuje (nie wraca „do przodu”).
  k="$KOPIE/${NAZWA_APP%.app}-$(date +%Y%m%d-%H%M%S)$([ "$PRZYWROCONA" = true ] && echo -przed-powrotem).app"
  [ -e "$k" ] && k="${k%.app}-$$.app"
  ditto "$APP" "$k" || porazka podmiana "could not back up $APP"
  info "backup: $k"
  # Kopia obok aplikacji (ten sam wolumin, katalog 0700), sprawdzona W CAŁOŚCI dopiero teraz —
  # po zamknięciu — i to ona idzie na miejsce przez `mv`. Źródło zmienione w czasie czekania na zamknięcie odpada.
  kat="$KAT_APP/.moduleONE-nowa-$$"
  rm -rf "$kat"
  NOWA_KAT=$kat
  mkdir -m 700 "$kat" || porazka podmiana "could not create $kat"
  tymcz="$kat/$NAZWA_APP"
  ditto "$zr" "$tymcz" || { rm -rf "$kat"; porazka podmiana "could not copy the new app to $KAT_APP"; }
  if ! sprawdz_paczke "$tymcz" "$cel"; then rm -rf "$kat"; porazka weryfikacja "copy before the swap: $POWOD"; fi
  if [ -n "$suma" ]; then
    teraz=$(drzewo_hash "$tymcz")
    [ "$teraz" = "$suma" ] || { rm -rf "$kat"; porazka weryfikacja "copy before the swap: hash ${teraz:0:12} ≠ ${suma:0:12} (bundle changed after the check)"; }
  fi
  info "copy checked right before the swap: signature »${PACZKA_ID}«, commit $KOMMIT_PACZKI${suma:+, hash ${suma:0:12}}"
  ODLOZONA="$KAT_APP/.moduleONE-stara-$$.app"
  mv "$APP" "$ODLOZONA" || { ODLOZONA=""; rm -rf "$kat"; porazka podmiana "could not move the old app aside (permissions?)"; }
  mv "$tymcz" "$APP" || { rm -rf "$kat"; porazka podmiana "could not move the new app into place"; }
  PODMIENIONA=1
  rm -rf "$kat"; NOWA_KAT=""
  "$CODESIGN" --verify --strict "$APP" >/dev/null 2>&1 || porazka podmiana "$APP fails codesign --verify after the swap"
  info "replaced: $APP"
  # Dopiero po udanej podmianie (przy --przywroc źródło już skopiowane); świeża kopia $k zostaje zawsze.
  przytnij_kopie "$k"

  etap uruchamiam "7. Starting the new version"
  OTWARTA=1
  otworz_aplikacje || porazka start "open $APP: error"
  t=0
  until "$PGREP" -f "$APP/Contents/MacOS/" >/dev/null 2>&1; do
    if [ $t -ge $((CZEKAJ_START * 2)) ]; then
      porazka start "the new version is not running after ${CZEKAJ_START} s"
    fi
    sleep 0.5; t=$((t + 1))
  done
  po_starcie
}

nowa_dziala() { "$PGREP" -f "$APP/Contents/MacOS/" >/dev/null 2>&1; }

# Nowa wersja działa albo — gdy `open` już poszedł — pojawi się w ciągu DRUGA_SZANSA s: sygnał tuż po `open` trafia
# w chwilę, gdy proces startuje, a pgrep go jeszcze nie widzi. Bez tej chwili powrót usunąłby paczkę spod nowej wersji.
nowa_startuje() {
  local i=0
  nowa_dziala && return 0
  [ $OTWARTA = 1 ] || return 1
  while [ $i -lt $((DRUGA_SZANSA * 2)) ]; do
    sleep 0.5; i=$((i + 1))
    nowa_dziala && return 0
  done
  return 1
}

# Nowa wersja działa: odłożona stara znika (kopia jest w katalogu kopii), wynik ok od razu — nowa wersja czyta go
# ok. 2 s po starcie. Sygnał w tym miejscu niczego już nie cofa.
po_starcie() {
  local cel=$PODMIANA_CEL zmian=$PODMIANA_ZMIAN vault
  trap '' TERM HUP INT
  rm -rf "$ODLOZONA"; ODLOZONA=""
  vault=$(sciezka_vaulta 2>/dev/null || true)
  zapisz_wynik "status=ok" "from=$Z" "to=${cel:0:12}" "changes=$([ "$zmian" = "?" ] && echo '#null' || echo "#$zmian")" \
               "log=${LOG:-}" "pluginChanged=#$WTYCZKA_ZMIENIONA" "vault=$vault" "googleAccounts=#$(konta_google)" \
               "restore=#$PRZYWROCONA" "at=$(teraz_utc)"
  WERSJA_DO=$(wersja_aplikacji "$APP")
  raport ok
  echo
  if [ "$PRZYWROCONA" = true ]; then echo "Done: restored version ${cel:0:12}."; else echo "Done: modularOS ${cel:0:12} ($zmian changes)."; fi
  znacznik koniec gotowe "${cel:0:12}" "$zmian"
}

# „Cancel Update”: znacznik <stan>/anuluj. Z --przebieg liczy się tylko znacznik z identyfikatorem tego przebiegu.
anulowano_teraz() {
  [ -f "$ANULUJ" ] || return 1
  [ -z "$PRZEBIEG" ] && return 0
  [ "$(head -c 128 "$ANULUJ" 2>/dev/null | tr -d '[:space:]')" = "$PRZEBIEG" ]
}

poczatek_przebiegu() {
  RAPORT_START=$SECONDS
  echo "modularOS update ($TRYB) · $(date '+%Y-%m-%d %H:%M:%S')"
  [ $SUCHO = 1 ] && echo "(dry run: nothing is downloaded, built or replaced)"
  if [ $SUCHO = 0 ]; then
    zablokuj || { znacznik blad zajete "$(zdanie zajete)"; exit 4; }
    # Znacznik tego przebiegu (zapisany przez aplikację, zanim skrypt ruszył) zostaje i działa od razu; każdy inny to
    # resztka po wcześniejszym przebiegu.
    if [ -n "$PRZEBIEG" ] && anulowano_teraz; then porazka anulowano "cancelled before the updater started"; fi
    rm -f "$ANULUJ"
  fi
}

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# --aktualizuj: oba etapy w jednym przebiegu (klik w „Update and Restart”, przełącznik „w tle” wyłączony)
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
aktualizuj() {
  poczatek_przebiegu
  aplikacja_i_podpis
  przygotuj_etapy
  zamknij_i_podmien "$NOWA" "$CEL_SHA" "$ZMIAN"
  usun_gotowa                                           # starsza przygotowana wersja jest już nieaktualna
}

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# --przygotuj: pobierz, zbuduj, sprawdź i odłóż do <stan>/gotowa — bez zamykania aplikacji
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
przygotuj() {
  local suma n="$GOTOWA.nowa" main_teraz=""
  poczatek_przebiegu
  aplikacja_i_podpis
  przygotuj_etapy
  etap odkladam "5. Setting the checked version aside"
  rm -rf "$n"
  mkdir -m 700 "$n" || porazka przygotowanie "could not create $n"
  ditto "$NOWA" "$n/$NAZWA_APP" || porazka miejsce "ditto to $n failed (disk space?)"
  sprawdz_paczke "$n/$NAZWA_APP" "$CEL_SHA" || porazka weryfikacja "copy in $n: $POWOD"
  suma=$(drzewo_hash "$n/$NAZWA_APP") || porazka przygotowanie "could not hash $n"
  zapisz_json "$n/gotowa.json" "commit=$CEL_SHA" "from=$Z" "changes=$([ "$ZMIAN" = "?" ] && echo '#null' || echo "#$ZMIAN")" \
    "hash=$suma" "identity=$ID" "pluginChanged=#$WTYCZKA_ZMIENIONA" "repo=$REPO" "branch=$GALAZ" "at=$(teraz_utc)" \
    || porazka przygotowanie "could not write $n/gotowa.json"
  chmod 600 "$n/gotowa.json"
  # Zamiana jednym rename: albo stara gotowa wersja, albo nowa — nigdy połowa.
  rm -rf "$GOTOWA.stara"
  [ -d "$GOTOWA" ] && { mv "$GOTOWA" "$GOTOWA.stara" || porazka przygotowanie "could not move the old $GOTOWA aside"; }
  mv "$n" "$GOTOWA" || { [ -d "$GOTOWA.stara" ] && mv "$GOTOWA.stara" "$GOTOWA"; porazka przygotowanie "could not move $n"; }
  rm -rf "$GOTOWA.stara"
  info "ready: $GOTOWA ($(du -sm "$GOTOWA" 2>/dev/null | awk '{ print $1 }') MB, hash ${suma:0:12})"
  # main mógł pójść dalej w trakcie budowy: gotowa wersja zostaje (sprawdzona, z main), aplikacja przygotuje nowszą.
  if zdalny_main 2>/dev/null; then main_teraz=$ZDALNY; fi
  if [ -n "$main_teraz" ] && [ "$main_teraz" != "$CEL_SHA" ]; then
    info "$GALAZ moved on during the build: ${main_teraz:0:12}"
    znacznik main-przesuniety "$main_teraz"
  fi
  zapisz_json "$STAN_PRZYG" "status=ready" "from=$Z" "target=$CEL_SHA" \
    "changes=$([ "$ZMIAN" = "?" ] && echo '#null' || echo "#$ZMIAN")" "pluginChanged=#$WTYCZKA_ZMIENIONA" \
    "background=#$([ $W_TLE = 1 ] && echo true || echo false)" "log=${LOG:-}" "at=$(teraz_utc)"
  echo
  echo "Ready to swap in: modularOS ${CEL_SHA:0:12} ($ZMIAN changes)."
  znacznik koniec przygotowana "${CEL_SHA:0:12}" "$ZMIAN"
}

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# --podmien: tylko wersja już przygotowana, sprawdzona jeszcze raz tuż przed podmianą
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
podmien() {
  local meta="$GOTOWA/gotowa.json" cel suma teraz zmian pelny g_repo g_galaz
  poczatek_przebiegu
  aplikacja_i_podpis
  etap weryfikuje "2. Checking the prepared version"
  [ -e "$GOTOWA" ] || porazka brak-gotowej "missing $GOTOWA"
  odrzuc() { rm -rf "$GOTOWA" "$STAN_PRZYG" 2>/dev/null; porazka weryfikacja "$1: prepared version rejected"; }
  bezpieczna "$STAN" || odrzuc "$STAN: a link, not yours, or writable by others"
  bezpieczna "$GOTOWA" || odrzuc "$GOTOWA: a link, not yours, or writable by others"
  bezpieczna "$meta" || odrzuc "$meta: missing, a link, not yours, or writable by others"
  bezpieczna "$GOTOWA/$NAZWA_APP" || odrzuc "$GOTOWA/$NAZWA_APP: missing, a link, not yours, or writable by others"
  cel=$(plutil -extract commit raw -o - "$meta" 2>/dev/null)
  suma=$(plutil -extract hash raw -o - "$meta" 2>/dev/null)
  zmian=$(plutil -extract changes raw -o - "$meta" 2>/dev/null); [[ $zmian =~ ^[0-9]+$ ]] || zmian="?"
  WTYCZKA_ZMIENIONA=$(plutil -extract pluginChanged raw -o - "$meta" 2>/dev/null); [ "$WTYCZKA_ZMIENIONA" = true ] || WTYCZKA_ZMIENIONA=false
  [[ $cel =~ ^[0-9a-f]{40}$ ]] || odrzuc "gotowa.json: the commit is not a full SHA"
  [[ $suma =~ ^[0-9a-f]{64}$ ]] || odrzuc "gotowa.json: no hash"
  CEL_SHA=$cel
  # Wersja przygotowana z innego kanału (kanał przełączony po przygotowaniu) jest nieaktualna, nie podejrzana:
  # znika, a aplikacja przygotuje wersję z obecnego kanału. gotowa.json bez kanału: sprawdzają go kroki niżej.
  g_repo=$(plutil -extract repo raw -o - "$meta" 2>/dev/null); g_galaz=$(plutil -extract branch raw -o - "$meta" 2>/dev/null)
  if { [ -n "$g_repo" ] && [ "$g_repo" != "$REPO" ]; } || { [ -n "$g_galaz" ] && [ "$g_galaz" != "$GALAZ" ]; }; then
    usun_gotowa
    porazka brak-gotowej "the prepared version comes from $g_repo (branch $g_galaz); the update channel is now $REPO (branch $GALAZ)"
  fi
  [ -d "$KLON/.git" ] || odrzuc "the updater clone is missing"
  [ "$(git -C "$KLON" remote get-url origin 2>/dev/null)" = "$URL" ] || odrzuc "the updater clone points to another repository"
  # Commit potwierdzony z GitHubem TERAZ, nie z lokalnej referencji. Świeży fetch gałęzi kanału
  # (+refspec nadpisuje referencję w klonie); bez sieci odmowa, nie cicha zgoda.
  if ! przygotuj_klon; then
    [ "$KLASA_GIT" = offline ] && porazka potwierdzenie "git: offline, nothing is replaced without confirmation from GitHub"
    porazka "$KLASA_GIT" "git: $KLASA_GIT"
  fi
  info "$GALAZ on GitHub: ${CEL_SHA:0:12}"
  [ "$CEL_SHA" = "$cel" ] || git -C "$KLON" merge-base --is-ancestor "$cel" "$CEL_SHA" 2>/dev/null \
    || odrzuc "commit ${cel:0:12} is not on $GALAZ from GitHub (${CEL_SHA:0:12})"
  CEL_SHA=$cel
  pelny=$(git -C "$KLON" rev-parse --verify -q "$Z^{commit}" 2>/dev/null)
  if [ -n "$pelny" ] && git -C "$KLON" merge-base --is-ancestor "$cel" "$pelny" 2>/dev/null; then
    info "the installed version ($Z) already contains ${cel:0:12}, the prepared version is not needed"
    usun_gotowa; znacznik koniec aktualna; return 0
  fi
  # Build deweloperski (commit spoza historii śledzonego repo): nic nie podmieniamy — starsza publiczna wersja nie
  # może nadpisać nowszego builda deweloperskiego.
  [ -n "$pelny" ] && git -C "$KLON" merge-base --is-ancestor "$pelny" "refs/remotes/origin/$GALAZ" 2>/dev/null \
    || porazka obca "commit $Z is not in the history of $REPO (branch $GALAZ): development build, replacing nothing"
  # Tylko do przodu — zainstalowany commit musi być przodkiem gotowego.
  if ! git -C "$KLON" merge-base --is-ancestor "$pelny" "$cel" 2>/dev/null; then
    odrzuc "the installed version $Z is not an ancestor of ${cel:0:12} (that would not be a forward update)"
  fi
  sprawdz_paczke "$GOTOWA/$NAZWA_APP" "$cel" || odrzuc "$POWOD"
  teraz=$(drzewo_hash "$GOTOWA/$NAZWA_APP")
  [ "$teraz" = "$suma" ] || odrzuc "bundle hash ${teraz:0:12} ≠ ${suma:0:12} from the check (changed after the check)"
  info "OK: signature »${ID}«, commit $KOMMIT_PACZKI, hash ${suma:0:12}"
  znacznik cel "${cel:0:12}"
  znacznik zmian "$zmian"
  zamknij_i_podmien "$GOTOWA/$NAZWA_APP" "$cel" "$zmian" "$suma"
  usun_gotowa
}

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# --kopia / --przywroc: ostatnia kopia z ~/modularOS-kopie/
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# Kopia sprzed przestawienia na Developer ID (powrót z przestawienia): działa dozwolony Developer ID, a kopia jest
# podpisana dokładnie tą tożsamością lokalną, którą zapisano przy przestawieniu (<stan>/developer-id-poprzednia),
# bez Team ID. Bez zapisu albo z inną tożsamością lokalną: nie.
kopia_lokalna() {  # <app>
  local au t
  [ "$DEVID" = 1 ] || return 1
  poprzednia_tozsamosc || return 1
  au=$(autorytet_podpisu "$1")
  tozsamosc_lokalna "$au" && [ "$au" = "$POPRZEDNIA" ] || return 1
  t=$(pole_podpisu "$1" TeamIdentifier)
  case "$t" in ""|"not set") return 0 ;; esac
  return 1
}

# Kopie aplikacji ponad KOPIE_ZOSTAW najnowszych idą do kosza (każda ma ok. 300 MB, a aktualizacja w tle robi je przy
# każdym restarcie). Kolejność z daty w nazwie (`<app>-RRRRMMDD-GGMMSS…`), nie z mtime: ditto zachowuje czas
# modyfikacji bundla, więc mtime to wiek wersji, nie chwila odłożenia. Świeża kopia ($1) zostaje zawsze i liczy się
# do limitu; nazwy spoza wzoru (np. `-uninstalled-` z odinstaluj.sh), linki i cudze katalogi zostają, kopie wtyczki
# (wtyczka-*) też. Błąd usuwania nie przerywa.
KOPIE_ZOSTAW=${KOPIE_ZOSTAW:-3}
przytnij_kopie() {
  local swieza=${1:-} k b n=0 usun=0 wzor
  [ -d "$KOPIE" ] || return 0
  wzor="^${NAZWA_APP%.app}-[0-9]{8}-[0-9]{6}(-przed-powrotem)?(-[0-9]+)?\.app$"
  [ -n "$swieza" ] && [ -d "$swieza" ] && n=1
  while IFS= read -r k; do
    [ -n "$k" ] && [ "$k" != "$swieza" ] || continue
    b=${k##*/}
    [[ $b =~ $wzor ]] || continue
    bezpieczna "$k" && [ -d "$k" ] || continue
    n=$((n + 1))
    [ $n -le "$KOPIE_ZOSTAW" ] && continue
    rm -rf "$k" && usun=$((usun + 1))
  done < <(ls -1d "$KOPIE"/"${NAZWA_APP%.app}"-*.app 2>/dev/null | LC_ALL=C sort -r)
  [ $usun -gt 0 ] && info "removed $usun older backups (kept the newest $KOPIE_ZOSTAW)"
  return 0
}

# Najnowsza kopia aplikacji (nie link, moja, z commitem innym niż zainstalowany). Wynik: KOPIA, KOPIA_COMMIT, KOPIA_DATA.
znajdz_kopie() {
  local k c
  KOPIA=""; KOPIA_COMMIT=""; KOPIA_DATA=""
  [ -d "$KOPIE" ] || return 1
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    case "$k" in *-przed-powrotem*.app) continue ;; esac   # wersja, z której wróciliśmy
    bezpieczna "$k" || continue
    c=$(commit_aplikacji "$k") || continue
    # Ten sam commit co zainstalowany: nic do przywrócenia, chyba że to kopia sprzed przestawienia na Developer ID.
    [ "$c" = "$Z" ] && ! kopia_lokalna "$k" && continue
    KOPIA=$k; KOPIA_COMMIT=$c
    KOPIA_DATA=$(date -u -r "$(stat -f %m "$k")" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null); KOPIA_DATA=${KOPIA_DATA:--}
    return 0
  done < <(ls -1dt "$KOPIE"/"${NAZWA_APP%.app}"-*.app 2>/dev/null)
  return 1
}

# Tanie sprawdzenie gotowej wersji przed pytaniem o restart: sam gotowa.json nie wystarczy.
sprawdz_gotowa() {
  local meta="$GOTOWA/gotowa.json" a="$GOTOWA/$NAZWA_APP" cel suma r b
  zla() { znacznik gotowa zla "$1"; exit 0; }
  ustal_aplikacje || zla "app outside Applications"
  ustal_repo || zla "the update channel in the setup settings looks wrong"
  ID=$(autorytet_podpisu "$APP"); PACZKA_ID=$ID; PACZKA_DEVID=0
  case "$ID" in "Developer ID Application: "*) ustal_podpis || zla "$POWOD_DEVID" ;; esac
  [ -e "$GOTOWA" ] || zla "missing"
  for x in "$STAN" "$GOTOWA" "$meta" "$a"; do bezpieczna "$x" || zla "$(basename "$x"): a link, not yours, writable by others, or missing"; done
  cel=$(plutil -extract commit raw -o - "$meta" 2>/dev/null)
  suma=$(plutil -extract hash raw -o - "$meta" 2>/dev/null)
  [[ $cel =~ ^[0-9a-f]{40}$ ]] && [[ $suma =~ ^[0-9a-f]{64}$ ]] || zla "gotowa.json has no commit or hash"
  r=$(plutil -extract repo raw -o - "$meta" 2>/dev/null); b=$(plutil -extract branch raw -o - "$meta" 2>/dev/null)
  if { [ -n "$r" ] && [ "$r" != "$REPO" ]; } || { [ -n "$b" ] && [ "$b" != "$GALAZ" ]; }; then zla "prepared from another update channel"; fi
  sprawdz_paczke "$a" "$cel" || zla "$POWOD"
  [ "$(drzewo_hash "$a")" = "$suma" ] || zla "tree hash does not match gotowa.json"
  znacznik gotowa ok "$cel"
}

kopia() {
  ustal_aplikacje || { znacznik blad aplikacja "$(zdanie aplikacja)"; exit 1; }
  Z=$(commit_aplikacji "$APP") || Z=""
  ustal_podpis >/dev/null 2>&1 || DEVID=0             # tylko odczyt: czy kopia sprzed przestawienia też się liczy
  if znajdz_kopie; then znacznik kopia "$KOPIA_COMMIT" "$KOPIA_DATA" "$KOPIA"; else znacznik kopia brak; fi
}

przywroc() {
  local out
  PRZYWROCONA=true
  poczatek_przebiegu
  aplikacja_i_podpis
  etap weryfikuje "2. Checking the backup"
  if [ "$DEVID" = 1 ]; then
    if poprzednia_tozsamosc; then info "local identity recorded at the switch to the Developer ID: »${POPRZEDNIA}«"
    else info "no local identity recorded at the switch to the Developer ID: backups signed with a local identity are not accepted"; fi
  fi
  znajdz_kopie || porazka brak-kopii "no backup in $KOPIE"
  info "backup: $KOPIA (commit $KOPIA_COMMIT, $KOPIA_DATA)"
  if kopia_lokalna "$KOPIA"; then
    # Powrót z przestawienia na Developer ID: kopia ma swoją tożsamość lokalną (sprawdzana tak jak zawsze).
    PACZKA_ID=$(autorytet_podpisu "$KOPIA"); PACZKA_DEVID=0
    info "the backup is signed with the local identity »${PACZKA_ID}«: going back from the Developer ID signature"
  fi
  sprawdz_paczke "$KOPIA" || porazka weryfikacja "backup: $POWOD"
  KOPIA_SUMA=$(drzewo_hash "$KOPIA") || porazka weryfikacja "backup: could not hash it"
  CEL_SHA=$KOPIA_COMMIT
  znacznik cel "$KOPIA_COMMIT"
  [ $SUCHO = 1 ] && { info "would do: quit, back up the current one to $KOPIE/, replace with $KOPIA, open"; znacznik koniec na-sucho; return 0; }
  zamknij_i_podmien "$KOPIA" "$KOPIA_COMMIT" "?" "$KOPIA_SUMA"
  usun_gotowa
}

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# Wtyczka Obsidiana: tylko main.js i styles.css (bez mcp-server.js, jak w scripts/zainstaluj-wtyczke.sh: lokalny build
# nie ma Quick Connect Google, a serwer MCP odświeża token z własnej kopii; bez manifest.json: wersja wydania zostaje).
# Never a downgrade: with both versions known, only a higher app version replaces the files, manifest.json included.
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
PLIKI_WTYCZKI="main.js styles.css"

sciezka_vaulta() {
  local v
  [ -f "$SETUP_HOME/state.tsv" ] || return 1
  v=$(awk -F'\t' '$1 == "config:vault.path" { print $2; exit }' "$SETUP_HOME/state.tsv")
  case "$v" in "~/"*) v="$HOME/${v#\~/}" ;; esac
  [ -n "$v" ] && [ -d "$v/.obsidian" ] || return 1
  printf '%s\n' "${v%/}"
}

konta_google() {
  local i="$HOME/.modular-context/mcp-google/accounts-index.json" n
  [ $SANDBOX = 1 ] && i="$SETUP_HOME/../mcp-google/accounts-index.json"
  [ -f "$i" ] || { echo 0; return; }
  n=$(plutil -extract accounts raw -o - "$i" 2>/dev/null)
  [[ $n =~ ^[0-9]+$ ]] && echo "$n" || echo 0
}

# Kod wtyczki w nowej aplikacji inny niż w starej. main.js niesie znacznik builda „<wersja>+noc.<data>.<sha>”, który
# zmienia się przy każdej budowie — porównujemy bez niego.
bez_znacznika() { sed -E 's/[0-9]+\.[0-9]+\.[0-9]+\+noc\.[0-9-]*\.[0-9a-z]*/ZNACZNIK/g' "$1"; }
wtyczka_zmieniona() {  # <stara app> <nowa app>
  local a="$1/Contents/Resources/enabler/plugin" b="$2/Contents/Resources/enabler/plugin"
  [ -f "$b/main.js" ] || return 1
  [ -f "$a/main.js" ] && [ -f "$a/styles.css" ] || return 0
  cmp -s <(bez_znacznika "$a/main.js") <(bez_znacznika "$b/main.js") || return 0
  cmp -s "$a/styles.css" "$b/styles.css" || return 0
  return 1
}

# Plugin version from manifest.json (X.Y.Z with an optional -suffix); empty when missing or of another shape.
wersja_wtyczki() {  # <manifest.json>
  local v
  [ -f "${1-}" ] || return 0
  v=$(plutil -extract version raw -o - "$1" 2>/dev/null) || return 0
  [[ $v =~ ^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}(-[0-9A-Za-z.-]+)?$ ]] && printf '%s\n' "$v"
  return 0
}
# 0 when version a is lower than b (numeric X.Y.Z; a pre-release suffix is lower than the same X.Y.Z without one).
wersja_nizsza() {  # <a> <b>
  local a=${1%%-*} b=${2%%-*} i x y
  local -a pa pb
  IFS=. read -r -a pa <<<"$a"; IFS=. read -r -a pb <<<"$b"
  for i in 0 1 2; do
    x=$((10#${pa[i]:-0})); y=$((10#${pb[i]:-0}))
    if [ "$x" -lt "$y" ]; then return 0; fi
    if [ "$x" -gt "$y" ]; then return 1; fi
  done
  [ "$1" != "$a" ] && [ "$2" = "$b" ]
}

wtyczka() {
  local vault cel zr k slug f vv sv pliki=$PLIKI_WTYCZKI
  ustal_aplikacje || { znacznik blad aplikacja "$(zdanie aplikacja)"; exit 1; }
  zr="$APP/Contents/Resources/enabler/plugin"
  for f in $PLIKI_WTYCZKI; do [ -s "$zr/$f" ] || { znacznik blad wtyczka "This copy of modularOS doesn't carry the plugin files."; exit 1; }; done
  vault=$(sciezka_vaulta) || { znacznik blad vault "No vault is set up for modularOS yet (Get started… in the menu bar, then More › Obsidian)."; exit 1; }
  cel="$vault/.obsidian/plugins/modular-context"
  [ -d "$cel" ] || { znacznik blad wtyczka "The Modular Context plugin isn't installed in this vault yet."; exit 1; }
  info "vault: $vault"
  local takie=1
  for f in $PLIKI_WTYCZKI; do cmp -s "$zr/$f" "$cel/$f" || takie=0; done
  if [ $takie = 1 ]; then info "the plugin in the vault already matches the app"; znacznik koniec aktualna; return 0; fi
  # Never go back: with both versions known, the vault plugin is replaced only by a higher version (BRAT may have
  # installed a newer release than the one in this app). With a higher version manifest.json goes too, so the pair
  # main.js + manifest.json stays one version.
  vv=$(wersja_wtyczki "$cel/manifest.json"); sv=$(wersja_wtyczki "$zr/manifest.json")
  if [ -n "$vv" ] && [ -n "$sv" ]; then
    if ! wersja_nizsza "$vv" "$sv"; then
      info "the plugin in the vault ($vv) is the same version as the app's ($sv) or newer: left as it is"
      znacznik koniec aktualna; return 0
    fi
    pliki="$PLIKI_WTYCZKI manifest.json"
    info "the plugin in the vault is $vv, the app carries $sv"
  fi
  if [ $SUCHO = 1 ]; then info "would do: back up $cel → $KOPIE/wtyczka-…, then $(echo $pliki | sed 's/ /, /g') from $zr"; znacznik koniec na-sucho; return 0; fi
  zablokuj || { znacznik blad zajete "$(zdanie zajete)"; exit 4; }
  slug=$(basename "$vault" | tr -c 'A-Za-z0-9._-' '-' | sed 's/-*$//')
  mkdir -p "$KOPIE" || { znacznik blad wtyczka "Couldn't create the backup folder."; exit 1; }
  k="$KOPIE/wtyczka-$slug-$(date +%Y%m%d-%H%M%S)"; [ -e "$k" ] && k="$k-$$"
  ditto "$cel" "$k" || { znacznik blad wtyczka "Couldn't back up the plugin, so nothing was changed."; exit 1; }
  info "backup: $k"
  for f in $pliki; do
    cp "$zr/$f" "$cel/$f.nowy" && mv -f "$cel/$f.nowy" "$cel/$f" \
      || { for g in $pliki; do cp -p "$k/$g" "$cel/$g" 2>/dev/null; done; rm -f "$cel/$f.nowy"
           znacznik blad wtyczka "Copying the plugin failed, so the backup was put back."; exit 1; }
  done
  if [ "$pliki" = "$PLIKI_WTYCZKI" ]; then info "replaced: main.js, styles.css (manifest.json, mcp-server.js and data.json unchanged)"
  else info "replaced: main.js, styles.css, manifest.json ($sv; mcp-server.js and data.json unchanged)"; fi
  info "Reload the plugin: Obsidian › Settings › Community plugins › Modular Context (turn it off and on)."
  info "To go back: scripts/zainstaluj-wtyczke.sh --przywroc \"$vault\" --z \"$k\""
  znacznik kopia "$k"
  znacznik koniec gotowe
}

# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
# --developer-id: włączenie albo wyłączenie budowy ze źródeł podpisanej Developer ID (plik <stan>/developer-id)
# ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
developer_id() {
  local t n
  if [ "$DEVID_ARG" = off ]; then
    if [ $SUCHO = 1 ]; then info "would do: remove $PLIK_DEVID and $PLIK_POPRZEDNIA"; znacznik koniec na-sucho; return 0; fi
    { [ -e "$PLIK_DEVID" ] || [ -L "$PLIK_DEVID" ]; } && { rm -f "$PLIK_DEVID" || { znacznik blad developer-id "Couldn't remove the setting."; exit 1; }; }
    { [ -e "$PLIK_POPRZEDNIA" ] || [ -L "$PLIK_POPRZEDNIA" ]; } && rm -f "$PLIK_POPRZEDNIA"
    echo "Off: the updater accepts only apps signed with a local identity again."
    echo "An app already signed with a Developer ID is not updated from the source code any more. To go back to the"
    echo "local identity first, run --przywroc before turning this off (or rebuild with scripts/zbuduj.sh --instaluj --zmien-podpis)."
    znacznik koniec gotowe
    return 0
  fi
  t=$(zespol_tozsamosci "$DEVID_ARG") \
    || zly "--developer-id: give the exact identity, \"Developer ID Application: <name> (<TEAMID>)\" (as security find-identity -v -p codesigning shows it), or off"
  if [ $SUCHO = 1 ]; then
    info "would do: write \"$DEVID_ARG\" to $PLIK_DEVID"
    ustal_aplikacje >/dev/null 2>&1 && tozsamosc_lokalna "$(autorytet_podpisu "$APP")" \
      && info "          and the installed app's local identity »$(autorytet_podpisu "$APP")« to $PLIK_POPRZEDNIA"
    znacznik koniec na-sucho; return 0
  fi
  katalog_stanu || { znacznik blad developer-id "Couldn't create the updater's state folder."; exit 1; }
  n="$PLIK_DEVID.tmp.$$"
  ( umask 077; printf '%s\n' "$DEVID_ARG" > "$n" ) && chmod 600 "$n" && mv -f "$n" "$PLIK_DEVID" \
    || { rm -f "$n"; znacznik blad developer-id "Couldn't write the setting."; exit 1; }
  # Tożsamość lokalna zainstalowanej kopii: jedyna, do której --przywroc wróci po przestawieniu.
  POPRZEDNIA=""
  if ustal_aplikacje >/dev/null 2>&1; then
    zapisz_poprzednia "$APP"
    [ $? = 2 ] && { znacznik blad developer-id "Couldn't record the local identity of the installed app."; exit 1; }
  fi
  [ -n "$POPRZEDNIA" ] || poprzednia_tozsamosc || true
  echo "On: source builds signed with »${DEVID_ARG}« (Team ID $t) are updated from the source code."
  if [ -n "$POPRZEDNIA" ]; then echo "Going back with --przywroc accepts only a backup signed with »${POPRZEDNIA}« (the local identity before the switch)."
  else echo "No local identity is recorded, so --przywroc does not go back to a local identity (go back with scripts/zbuduj.sh, INSTALL.md)."; fi
  echo "Nothing was built or replaced. To switch this Mac's copy to that identity once (it makes a backup first):"
  echo "  quit modularOS, then: scripts/zbuduj.sh --tozsamosc \"$DEVID_ARG\" --instaluj --zmien-podpis"
  echo "To go back: aktualizuj.sh --przywroc, then aktualizuj.sh --developer-id off (right after the switch). After updates"
  echo "with the Developer ID: scripts/zbuduj.sh --instaluj --zmien-podpis (local identity), then aktualizuj.sh --developer-id off"
  znacznik koniec gotowe
}

case "$TRYB" in
  developer-id) developer_id; exit 0 ;;
  sprawdz) sprawdz; exit $? ;;
  aktualizuj) aktualizuj; exit 0 ;;
  przygotuj) przygotuj; exit 0 ;;
  podmien) podmien; exit 0 ;;
  przywroc) przywroc; exit 0 ;;
  kopia) kopia; exit 0 ;;
  sprawdz-gotowa) sprawdz_gotowa; exit 0 ;;
  wtyczka) wtyczka; exit 0 ;;
esac
