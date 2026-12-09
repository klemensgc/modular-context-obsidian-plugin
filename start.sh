#!/bin/bash
# modularOS · start.sh: the one-line installer (INSTALL.md).
# How to run it: open Terminal (Cmd+Space, type "Terminal") and paste one line:
#   /bin/bash -c "$(curl -fsSL <start.sh address>)"   (or: curl -fsSL <start.sh address> | bash)
# Downloaded file:  bash ~/Downloads/start.sh   Code read first (git clone):  bash ~/modularos/start.sh
# Later updates use the same line from the downloaded code:                  bash ~/modularos/start.sh
# Assembled by enabler/scripts/zloz-start.sh from enabler/bin/modularos-setup. Do not edit it by hand.
# Everything below only defines functions; the single call (mo_main) is the last line of the engine,
# so a file cut off during download runs nothing.
# Plain shell variables (never inherited from the environment): the engine checks that they are not exported.
unset MO_SETUP_AS_START MO_TEL_HOST MO_TEL_TOKEN MO_TEL_CHANNEL
MO_SETUP_AS_START=1
MO_REPO_DEFAULT='klemensgc/modular-os'
MO_START_URL='https://raw.githubusercontent.com/klemensgc/modular-os/main/start.sh'
# ----- telemetry: the only place for these two values; they equal telemetry/config.json -----
MO_TEL_HOST='https://eu.i.posthog.com'
MO_TEL_TOKEN='phc_o2sQNXZnqGokaoyyBTHgmxBGqmx5RrUY4Ngjn7ohYunH'
# release channel of this file: stable and candidate send reports, dev only with MO_TELEMETRY_DEV_TOKEN set
MO_TEL_CHANNEL='stable'
# ----- BEGIN modularos-setup 1.1.0 -----
#!/bin/bash
# modularos-setup · silnik przygotowania Maca dla modularOS
#
# Kontrakt: WP-ENABLER §2 (20 kroków, polecenia, NDJSON v1, kody wyjścia, stan na dysku).
# Jeden plik, bash 3.2 z czystego macOS, bez jq, Pythona i Node. JSON czyta przez /usr/bin/plutil,
# pisze własną funkcją z pełnym cytowaniem. Cała logika siedzi w funkcjach, a jedyne wywołanie
# (mo_main) stoi w ostatnim wierszu pliku: urwany w połowie plik niczego nie uruchamia.
#
# Komunikaty dla człowieka i zdarzenia są po angielsku (te same napisy czyta Terminal i aplikacja).
#
# Zmienne środowiska:
#   MO_SETUP_ROOT            sztuczny korzeń przed każdą ścieżką systemową (testy)
#   MO_SETUP_HOME            katalog stanu, domyślnie ~/.modular-context/setup
#   MO_SETUP_NOW             zamrożony czas (ISO 8601); wtedy wszystkie ms = 0
#   MO_SETUP_ASSUME_TTY=1    testy kroków terminalowych bez prawdziwego terminala
#   MO_SETUP_TTY_DEV         tylko z MO_SETUP_ROOT: plik zamiast /dev/tty przy start.sh z rury (curl … | bash, testy)
#   MO_SETUP_SANDBOX_ONLY=1  bezpiecznik: bez MO_SETUP_ROOT silnik kończy kodem 2 przed czymkolwiek
#   MO_SETUP_WAIT            ile sekund tryb tekstowy czeka na ruch człowieka (domyślnie zależnie od kroku)
#   MO_SETUP_VAULT_DIR       katalog skryptów enabler/vault (inaczej <katalog silnika>/../vault, potem <repo>/enabler/vault)
#   MO_SETUP_PLUGIN_SRC      katalog z czterema plikami wtyczki (inaczej <katalog silnika>/../plugin, gdy ma
#                            cztery pliki, potem <repo>/core/packages/plugin); WP-ENABLER-etap2 K-1
#   MO_REPO, MO_REPO_DIR     repo modularOS (właściciel/nazwa) i katalog klonu (domyślnie ~/modularos)
#   MO_REPO_BRANCH           gałąź klonu (inaczej config repo.branch, inaczej domyślna gałąź repo); K-6
#   MO_PYTHON                Python dla skryptów skanu (inaczej python3 z PATH silnika)
#   MO_TELEMETRY, MODULAROS_TELEMETRY_DISABLED, DO_NOT_TRACK   wyłączają raporty instalatora (tabela wartości jak w usłudze)
#   MO_TELEMETRY_DEV_TOKEN   kanał dev (MO_TEL_CHANNEL w nagłówku start.sh): bez tej zmiennej instalator niczego nie wysyła
#   MO_SETUP_TEL_*           tylko z MO_SETUP_REEXEC: token, host i wiersze raportów przebiegu przekazane silnikowi z pobranego kodu
#   MO_SETUP_MODE=app        gotowa aplikacja z obrazu .dmg (ustawia ją aplikacja): kroki budowy (clt, brew, brew-path,
#                            packages, gh-login, repo, app) są „niepotrzebne”, wtyczka nie zależy od klonu, Obsidian
#                            bez Homebrew i vault bez Pythona 3.10+ i Gita mają uczciwy stan zamiast blokady
#
# Kontrakt etapu 2 (WP-ENABLER etap 2, §4): K-1 źródła z bundla, K-2 polecenia builder i scan,
# K-3 stany wtyczki, K-4 cudza kopia aplikacji, K-5 vault i pozwolenia, K-6 repo bez logowania i aktualizacja,
# K-7 cofanie kroków z hasłem bez terminala. Wersja 1.1.0 po scaleniu torów (D-14).

MO_ENGINE_VERSION="1.1.0"
MO_APP_BUNDLE="moduleONE.app"          # jedyne miejsce z nazwą bundla (WP-ENABLER §2.2, krok app)
MO_MIN_CLAUDE="2.1.303"                # MIN_CLAUDE z core/packages/daemon/src/hooks/table.ts
MO_MIN_NODE=22
MO_BREW_INSTALL_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"
MO_BREW_UNINSTALL_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh"
MO_CLAUDE_INSTALL_URL="https://claude.ai/install.sh"
MO_CLT_MARKER="/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
MO_ZP_MARK="# modularOS setup"
MO_ALL_STEPS="mac clt brew brew-path packages claude claude-login gh-login repo app daemon hooks obsidian vault plugin plugin-on claude-perms fda gmail calendar"
MO_ALL_CONSENTS="t.tools t.admin t.claude t.app t.obsidian d.files d.gmail d.calendar d.whatsapp d.imessage d.notes d.slack d.telegram"
MO_PKG_TOOLS="python3 node git rg gh jq uv wget"
MO_MIN_PYTHON="3.10"                   # D-8: Python 3.9 z narzędzi Apple nie wystarcza
MO_DEFAULT_IDENTITY="modularOS Local Signing"   # domyślna tożsamość scripts/zbuduj.sh
MO_PLUGIN_FILES="main.js styles.css manifest.json mcp-server.js"
MO_APP_NOT_NEEDED="Not needed: this copy of modularOS was downloaded ready to use."
MO_APP_NO_BREW="Not available in this build without Homebrew. Download Obsidian from obsidian.md, move it to Applications, then press Check again."
MO_APP_NO_VAULT_TOOLS="Not available in this build without Python 3.10 or newer and Git. Run xcode-select --install in Terminal and install Python from python.org, then press Check again."
MO_CTRL_CH=( $'\x01' $'\x02' $'\x03' $'\x04' $'\x05' $'\x06' $'\x07' $'\x08' $'\x0b' $'\x0c' $'\x0e' $'\x0f'
  $'\x10' $'\x11' $'\x12' $'\x13' $'\x14' $'\x15' $'\x16' $'\x17' $'\x18' $'\x19' $'\x1a' $'\x1b' $'\x1c' $'\x1d' $'\x1e' $'\x1f' )
MO_CTRL_ESC=( '\u0001' '\u0002' '\u0003' '\u0004' '\u0005' '\u0006' '\u0007' '\u0008' '\u000b' '\u000c' '\u000e' '\u000f'
  '\u0010' '\u0011' '\u0012' '\u0013' '\u0014' '\u0015' '\u0016' '\u0017' '\u0018' '\u0019' '\u001a' '\u001b' '\u001c' '\u001d' '\u001e' '\u001f' )
# Redakcja sekretów (klasy z WP-PAKIET H3) przed zapisem do logu i do zdarzeń out.
MO_RED=( -e 's/(^|[^A-Za-z0-9])sk-(ant-)?[A-Za-z0-9_-]{16,}/\1[redacted]/g'
  -e 's/(^|[^A-Za-z0-9])sk_[A-Za-z0-9_]{16,}/\1[redacted]/g'
  -e 's/(gh[pousr]_|github_pat_)[A-Za-z0-9_]{16,}/[redacted]/g'
  -e 's/xox[abprse]-[A-Za-z0-9-]{8,}/[redacted]/g'
  -e 's/AKIA[0-9A-Z]{16}/[redacted]/g'
  -e 's/GOCSPX-[A-Za-z0-9_-]{8,}/[redacted]/g'
  -e 's/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(\.[A-Za-z0-9_-]+)?/[redacted]/g'
  -e 's/-----BEGIN [A-Z ]*PRIVATE KEY-----/[redacted]/g'
  -e 's/(Bearer )[A-Za-z0-9._~+\/=-]{8,}/\1[redacted]/g' )

# ───────────────────────── środowisko ─────────────────────────

mo_init_env() {
  R="${MO_SETUP_ROOT:-}"
  R="${R%/}"
  case "${HOME:-}" in /*) ;; *) echo "modularos-setup: HOME is not set." >&2; exit 2;; esac
  HOME="${HOME%/}"
  if [ -n "$R" ]; then
    PATH="$R/opt/homebrew/bin:$R/opt/homebrew/sbin:$HOME/.local/bin:$R/usr/bin:$R/usr/sbin:$R/bin:$R/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
  else
    PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  fi
  export PATH
  # Długości i cięcia napisów liczymy w UTF-8, żeby nie rozciąć znaku.
  case "${LC_ALL:-}" in
    *UTF-8*|*utf-8*|*UTF8*|*utf8*) ;;
    "") case "${LC_CTYPE:-${LANG:-}}" in *UTF-8*|*utf-8*|*UTF8*|*utf8*) ;; *) export LC_CTYPE=en_US.UTF-8;; esac ;;
    *) export LC_ALL=en_US.UTF-8;;
  esac
  SH_HOME="${MO_SETUP_HOME:-$HOME/.modular-context/setup}"
  SH_HOME="${SH_HOME%/}"
  SH_TMP="$SH_HOME/tmp"
  MO_SELF="${BASH_SOURCE[0]:-}"
  JSON=0 DRY=false EVENTS="" PHASE="" ONLY="" CMD="" SOURCE="" MO_TOUCHED="" NO_TEL=""
  ARGS=() PATHS=() CHATS=() LIST="" DAYS=""
}

mo_ensure_home() {
  [ -d "$SH_HOME" ] && [ -d "$SH_TMP" ] && return 0
  ( umask 077; /bin/mkdir -p "$SH_HOME/log" "$SH_HOME/scan" "$SH_TMP" ) || { echo "modularos-setup: cannot create $SH_HOME" >&2; exit 1; }
  /bin/chmod 700 "$SH_HOME" "$SH_HOME/scan" 2>/dev/null
  return 0
}

mo_err() { printf 'modularos-setup: %s\n' "$*" >&2; }
mo_is_tty() { [ "${MO_SETUP_ASSUME_TTY:-}" = 1 ] || [ -t 0 ]; }
say() { [ "$JSON" = 1 ] || printf '%s\n' "$*"; }

mo_ts() {
  if [ -n "${MO_SETUP_NOW:-}" ]; then TS=$MO_SETUP_NOW; else TS=$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ); fi
}
mo_now_s() { if [ -n "${MO_SETUP_NOW:-}" ]; then echo 0; else /bin/date +%s; fi; }
mo_ms() { # $1 = sekunda startu → MS
  if [ -n "${MO_SETUP_NOW:-}" ]; then MS=0; else MS=$(( ( $(/bin/date +%s) - $1 ) * 1000 )); fi
}
mo_stamp() { mo_ts; STAMP=$(printf '%s' "$TS" | /usr/bin/tr -d ':-'); STAMP=${STAMP%Z}; }

# Ścieżka dla człowieka: katalog domowy jako ~ (bez nazwy użytkownika w zdarzeniach).
mo_tilde() {
  case $1 in
    "$HOME") TL="~";;
    "$HOME"/*) TL="~/${1#"$HOME"/}";;
    *) TL=$1;;
  esac
}
# Cytowanie argumentu powłoki.
mo_shq() { # apostrof → '\'' (zamiennik w zmiennej: bash 3.2 źle rozwija ukośniki w ${//})
  local sq="'\\''"
  case $1 in
    "") Q="''";;
    *[!A-Za-z0-9_./:@%+=,-]*) Q="'${1//\'/$sq}'";;
    *) Q=$1;;
  esac
}
# Ścieżka w poleceniu: ~/… gdy w katalogu domowym (tylda zostaje poza cudzysłowem).
mo_shp() {
  case $1 in
    "$HOME") Q="~";;
    "$HOME"/*) mo_shq "${1#"$HOME"/}"; Q="~/$Q";;
    *) mo_shq "$1";;
  esac
}

# Narzędzie systemowe: w piaskownicy wyłącznie atrapa z MO_SETUP_ROOT, nigdy prawdziwy program.
mo_sys() {
  local d
  MO_SB=""
  if [ -n "$R" ]; then
    for d in "$R/usr/bin" "$R/usr/sbin" "$R/bin" "$R/sbin"; do [ -x "$d/$1" ] && { MO_SB="$d/$1"; return 0; }; done
    return 1
  fi
  for d in /usr/bin /usr/sbin /bin /sbin; do [ -x "$d/$1" ] && { MO_SB="$d/$1"; return 0; }; done
  return 1
}
sysrun() { mo_sys "$1" || return 127; shift; "$MO_SB" "$@"; }
# Aplikację otwieramy z czystym środowiskiem: `open` przekazuje aplikacji env powłoki, z której go
# wołamy, a z terminala agenta to CLAUDECODE=1, CLAUDE_CODE_*, MC_TERMINAL_ID… Zostaje tożsamość i PATH systemowy;
# w piaskownicy także zmienne atrap (MO_SETUP_ROOT, MO_STUB_*), żeby atrapa `open` mogła zapisać wywołanie.
mo_open_app() {
  local v e=("HOME=$HOME" "PATH=/usr/bin:/bin:/usr/sbin:/sbin")
  for v in USER LOGNAME TMPDIR LANG; do [ -n "${!v:-}" ] && e+=("$v=${!v}"); done
  if [ -n "$R" ]; then for v in MO_SETUP_ROOT MO_STUB_STATE MO_STUB_LOG MO_STUB_DIR; do [ -n "${!v:-}" ] && e+=("$v=${!v}"); done; fi
  mo_sys open || return 127
  /usr/bin/env -i "${e[@]}" "$MO_SB" "$@"
}

# Narzędzie z PATH silnika. Atrapy systemowe git i python3 otwierają okno instalacji, więc bez
# wykrytych Command Line Tools się nie liczą (i nigdy ich nie uruchamiamy). W piaskownicy liczy się
# tylko to, co leży w sztucznym korzeniu albo w sztucznym katalogu domowym.
mo_tool() {
  local p
  MO_TP=""
  p=$(type -P "$1" 2>/dev/null)
  [ -n "$p" ] || return 1
  case $p in
    /usr/bin/git|/usr/bin/python3|"$R"/usr/bin/git|"$R"/usr/bin/python3) mo_clt_ok || return 1;;
  esac
  if [ -n "$R" ]; then case $p in "$R"/*|"$HOME"/*) ;; *) return 1;; esac; fi
  MO_TP=$p
}

mo_version_ge() {
  local a=$1 b=$2 x y i=0
  while [ $i -lt 3 ]; do
    x=${a%%.*}; y=${b%%.*}
    case $x in ''|*[!0-9]*) x=0;; esac
    case $y in ''|*[!0-9]*) y=0;; esac
    [ "$x" -gt "$y" ] && return 0
    [ "$x" -lt "$y" ] && return 1
    case $a in *.*) a=${a#*.};; *) a=0;; esac
    case $b in *.*) b=${b#*.};; *) b=0;; esac
    i=$((i+1))
  done
  return 0
}

# >>> mo_sdk_check
# SDK macOS do budowy aplikacji. Jedna definicja: instalator woła ją w kroku clt, a scripts/lib-zbuduj.sh wczytuje
# ją stąd (blok między znacznikami >>> i <<<), więc scripts/zbuduj.sh i aktualizacja decydują tak samo.
# Command Line Tools z SDK macOS 27 lub nowszym nie mają wtyczki kompilatora SwiftUIMacros (ma ją pełny Xcode),
# a w tym SDK @State jest makrem z tego modułu: widoki aplikacji się nie kompilują. Wtedy budowa bierze najnowsze
# zainstalowane SDK 26.x. Ręczne SDKROOT ma pierwszeństwo; przy pełnym Xcode nic się nie zmienia.
# $1 = sztuczny korzeń przed ścieżkami systemowymi (testy; pusty na prawdziwym Macu). Wynik:
#   SDK_DECISION  manual (SDKROOT ustawione ręcznie) | keep (bez zmian) | older (budować z SDK_PATH) | none (nie ma czym)
#   SDK_PATH      ścieżka SDK (manual, older)          SDK_VERSION  wersja SDK_PATH (older)
#   SDK_DEFAULT   wersja domyślnego SDK, gdy znana     SDK_WHY      powód keep: no-tools | xcode | unknown | below-27 | macros
# Kod 0; 4 przy none.
mo_sdk_check() {
  local r=${1:-} dev def n swc sdkp d f v best="" bestv=""
  SDK_DECISION=keep SDK_PATH="" SDK_VERSION="" SDK_DEFAULT="" SDK_WHY=""
  if [ -n "${SDKROOT:-}" ]; then SDK_DECISION=manual SDK_PATH=$SDKROOT; return 0; fi
  if [ ! -x "$r/usr/bin/xcode-select" ] || [ ! -x "$r/usr/bin/xcrun" ]; then SDK_WHY=no-tools; return 0; fi
  dev=$("$r/usr/bin/xcode-select" -p 2>/dev/null) || dev=""
  case $dev in /*) dev="$r${dev%/}" ;; *) SDK_WHY=no-tools; return 0 ;; esac
  def=$("$r/usr/bin/xcrun" --sdk macosx --show-sdk-version 2>/dev/null) || def=""
  case $def in [0-9]*) case $def in *[!0-9.]*) def="" ;; esac ;; *) def="" ;; esac
  SDK_DEFAULT=$def
  if [ -d "$dev/Platforms/MacOSX.platform" ]; then SDK_WHY=xcode; return 0; fi
  if [ ! -d "$dev/SDKs" ] || [ -z "$def" ]; then SDK_WHY=unknown; return 0; fi
  n=${def%%.*}
  if [ "$n" -lt 27 ]; then SDK_WHY=below-27; return 0; fi
  # Wtyczka SwiftUIMacros: obok kompilatora z xcrun, w Command Line Tools albo w samym SDK.
  swc=$("$r/usr/bin/xcrun" --find swiftc 2>/dev/null) || swc=""
  sdkp=$("$r/usr/bin/xcrun" --sdk macosx --show-sdk-path 2>/dev/null) || sdkp=""
  set -- "$dev/usr/lib/swift/host/plugins"
  case $swc in /*/bin/swiftc) swc=${swc%/swiftc}; set -- "$@" "$r${swc%/bin}/lib/swift/host/plugins" ;; esac
  case $sdkp in /*) set -- "$@" "$r${sdkp%/}/usr/lib/swift/host/plugins" ;; esac
  for d in "$@"; do
    for f in "$d"/*SwiftUIMacros*; do
      if [ -e "$f" ]; then SDK_WHY=macros; return 0; fi
    done
  done
  # Najnowsze SDK 26.x: katalog (także przez dowiązanie) z plikiem SDKSettings.json.
  for d in "$dev"/SDKs/MacOSX*.sdk; do
    v=${d##*/}; v=${v#MacOSX}; v=${v%.sdk}
    case $v in 26|26.[0-9]*) ;; *) continue ;; esac
    case $v in *[!0-9.]*|*..*|*.) continue ;; esac
    [ -d "$d" ] && [ -f "$d/SDKSettings.json" ] || continue
    if [ -z "$best" ] || mo_sdk_newer "$v" "$bestv"; then best=$d bestv=$v; fi
  done
  if [ -n "$best" ]; then SDK_DECISION=older SDK_PATH=$best SDK_VERSION=$bestv; return 0; fi
  SDK_DECISION=none
  return 4
}
# Wersje z kropkami: kod 0, gdy $1 > $2 (26.10 > 26.9).
mo_sdk_newer() {
  local a=$1 b=$2 x y
  while [ -n "$a$b" ]; do
    x=${a%%.*}; y=${b%%.*}
    case $x in ''|*[!0-9]*) x=0 ;; esac
    case $y in ''|*[!0-9]*) y=0 ;; esac
    [ "$x" -gt "$y" ] && return 0
    [ "$x" -lt "$y" ] && return 1
    case $a in *.*) a=${a#*.} ;; *) a="" ;; esac
    case $b in *.*) b=${b#*.} ;; *) b="" ;; esac
  done
  return 1
}
# Co zrobić, gdy SDK_DECISION = none (początek zdania; każde miejsce dokłada swoje „then …”).
mo_sdk_way() {
  SDK_WAY="Install Xcode from the App Store, or Command Line Tools for Xcode 26 from developer.apple.com/download/all"
}
# <<< mo_sdk_check

# ───────────────────────── JSON ─────────────────────────

jesc() {
  local s=$1 i=0
  case $s in *[\\\"]*) s=${s//\\/\\\\}; s=${s//\"/\\\"};; esac
  case $s in *[[:cntrl:]]*)
    s=${s//$'\n'/\\n}; s=${s//$'\r'/\\r}; s=${s//$'\t'/\\t}
    while [ $i -lt ${#MO_CTRL_CH[@]} ]; do s=${s//"${MO_CTRL_CH[$i]}"/${MO_CTRL_ESC[$i]}}; i=$((i+1)); done ;;
  esac
  J=$s
}
js() { jesc "$1"; JS="\"$J\""; }
jarr() { # lista rozdzielona spacjami → ["a","b"]
  local x out=""
  for x in $1; do jesc "$x"; out="$out${out:+,}\"$J\""; done
  JA="[$out]"
}
jbytes() { local LC_ALL=C; JB=${#1}; }

ev_emit() {
  [ "$JSON" = 1 ] && printf '%s\n' "$1"
  [ -n "$EVENTS" ] && printf '%s\n' "$1" >> "$EVENTS"
  return 0
}
mo_level() {
  case $1 in
    ok) LV=ok;; missing|outdated|waiting) LV=warn;; broken) LV=fail;; *) LV=info;;
  esac
}
mo_count() { # id level
  mo_var "$1"
  eval "CNT_$MO_N=\$2"
  case " $MO_TOUCHED " in *" $1 "*) ;; *) MO_TOUCHED="$MO_TOUCHED $1";; esac
}

ev_start() { mo_ts; js "$1"; ev_emit "{\"v\":1,\"ev\":\"start\",\"cmd\":$JS,\"engine\":\"$MO_ENGINE_VERSION\",\"dry\":$2,\"ts\":\"$TS\"${3:-}}"; }
ev_end() {
  local ok=0 warn=0 fail=0 info=0 id lv
  for id in $MO_TOUCHED; do
    mo_var "$id"; eval "lv=\${CNT_$MO_N:-info}"
    case $lv in ok) ok=$((ok+1));; warn) warn=$((warn+1));; fail) fail=$((fail+1));; *) info=$((info+1));; esac
  done
  mo_ts; js "$1"
  ev_emit "{\"v\":1,\"ev\":\"end\",\"cmd\":$JS,\"exit\":$2,\"counts\":{\"ok\":$ok,\"warn\":$warn,\"fail\":$fail,\"info\":$info},\"ts\":\"$TS\"}"
}
ev_step() {
  local id=$1 jt jd jn jc jdp ju
  mo_meta "$id"; mo_get "$id"; mo_level "$G_STATE"
  mo_fixer_now "$id"
  js "$M_TITLE"; jt=$JS; js "$G_DETAIL"; jd=$JS; js "$M_UNDO"; ju=$JS
  jarr "$M_NEEDS"; jn=$JA; jarr "$M_CONSENT"; jc=$JA; jarr "$M_DEPS"; jdp=$JA
  ev_emit "{\"v\":1,\"ev\":\"step\",\"id\":\"$id\",\"phase\":\"$M_PHASE\",\"order\":$M_ORDER,\"title\":$jt,\"state\":\"$G_STATE\",\"level\":\"$LV\",\"detail\":$jd,\"fixer\":\"$M_FIXER\",\"run\":\"$M_RUN\",\"needs\":$jn,\"consent\":$jc,\"deps\":$jdp,\"minutes\":[$M_MIN,$M_MAX],\"undo\":$ju,\"items\":$G_ITEMS}"
  mo_count "$id" "$LV"
}
ev_cmd() { # id n sh sudo why dry
  local jsh jw
  js "$3"; jsh=$JS; js "$5"; jw=$JS
  ev_emit "{\"v\":1,\"ev\":\"cmd\",\"id\":\"$1\",\"n\":$2,\"sh\":$jsh,\"sudo\":$4,\"why\":$jw,\"dry\":$6}"
}
ev_out() { # id stream line
  local line=$3 cut=""
  jesc "$line"; jbytes "$J"
  if [ "$JB" -gt 8000 ]; then line=${line:0:1300}; jesc "$line"; cut=',"cut":true'; fi
  ev_emit "{\"v\":1,\"ev\":\"out\",\"id\":\"$1\",\"stream\":\"$2\",\"line\":\"$J\"$cut}"
}
ev_wait() { js "$3"; ev_emit "{\"v\":1,\"ev\":\"wait\",\"id\":\"$1\",\"for\":\"$2\",\"hint\":$JS}"; }
ev_done() { # id ok state code ms ledger [dry] [reason]
  local extra=""
  [ "${7:-}" = true ] && extra=",\"dry\":true"
  [ -n "${8:-}" ] && extra="$extra,\"reason\":\"$8\""
  ev_emit "{\"v\":1,\"ev\":\"done\",\"id\":\"$1\",\"ok\":$2,\"state\":\"$3\",\"code\":$4,\"ms\":$5,\"ledger\":$6$extra}"
}

# Gotowa aplikacja z obrazu .dmg (MO_SETUP_MODE=app, ustawia aplikacja): bez kroków budowy.
mo_app_mode() { [ "${MO_SETUP_MODE:-}" = app ]; }
# Vault i wtyczka w gotowej aplikacji: skrypty vaulta potrzebują Pythona 3.10+ i Gita (git init vaulta).
mo_vault_tools() { mo_python_ok && mo_tool git; }
# Wykonawca naprawy w tej chwili: wtyczka z wydania z kontami Google czeka na człowieka (D-10, K-3).
mo_fixer_now() {
  [ "$1" = plugin ] && [ "$G_STATE" = waiting ] && M_FIXER=human
  # SDK, którym nie da się budować: Xcode albo starsze narzędzia instaluje człowiek, silnik nie ma czego uruchomić.
  [ "$1" = clt ] && [ "${CLT_MODE:-}" = sdk ] && M_FIXER=human
  return 0
}

# ───────────────────────── stan na dysku ─────────────────────────
# Pliki TSV; puste pole zapisujemy jako "-" (read z IFS=tab skleja puste pola).

mo_tsv_get() { # plik klucz → TV1 TV2 TV3 TV4 (pola po kluczu)
  local f=$1 a b c d e
  TV1="" TV2="" TV3="" TV4=""
  [ -f "$f" ] || return 1
  while IFS=$'\t' read -r a b c d e; do
    if [ "$a" = "$2" ]; then
      [ "$b" = - ] && b=""; [ "$c" = - ] && c=""; [ "$d" = - ] && d=""; [ "$e" = - ] && e=""
      TV1=$b TV2=$c TV3=$d TV4=$e; return 0
    fi
  done < "$f"
  return 1
}
mo_tsv_put() { # plik klucz [pola…] ; bez pól = usunięcie
  local f=$1 key=$2 tmp line a rest
  shift 2
  mo_ensure_home
  tmp="$f.tmp.$$"
  ( umask 077; : > "$tmp" )
  if [ -f "$f" ]; then
    while IFS= read -r line; do
      a=${line%%$'\t'*}
      [ "$a" = "$key" ] || printf '%s\n' "$line" >> "$tmp"
    done < "$f"
  fi
  if [ $# -gt 0 ]; then
    rest=""
    for a in "$@"; do [ -n "$a" ] || a=-; rest="$rest"$'\t'"$a"; done
    printf '%s%s\n' "$key" "$rest" >> "$tmp"
  fi
  /bin/mv -f "$tmp" "$f"
}

cfg_get() { # klucz → CFG
  CFG=""
  mo_tsv_get "$SH_HOME/state.tsv" "config:$1" && CFG=$TV1
  return 0
}
cfg_set() { mo_tsv_put "$SH_HOME/state.tsv" "config:$1" ${2:+"$2"}; }

mo_repo() {
  REPO=${MO_REPO:-}
  if [ -z "$REPO" ]; then cfg_get repo; REPO=$CFG; fi
  [ -n "$REPO" ] || REPO=${MO_REPO_DEFAULT:-}
}
mo_repo_dir() {
  REPO_DIR=${MO_REPO_DIR:-}
  if [ -z "$REPO_DIR" ]; then cfg_get repo.dir; REPO_DIR=$CFG; fi
  [ -n "$REPO_DIR" ] || REPO_DIR="$HOME/modularos"
  REPO_DIR=${REPO_DIR%/}
}
mo_vault_path() { cfg_get vault.path; VAULT=$CFG; }
mo_vault_scripts() {
  local d
  if [ -n "${MO_SETUP_VAULT_DIR:-}" ]; then VS=${MO_SETUP_VAULT_DIR%/}; return 0; fi
  if [ -n "$MO_SELF" ]; then
    d=$(cd "$(/usr/bin/dirname "$MO_SELF")/../vault" 2>/dev/null && pwd)
    [ -n "$d" ] && [ -f "$d/zaloz-vault.sh" ] && { VS=$d; return 0; }
  fi
  mo_repo_dir; VS="$REPO_DIR/enabler/vault"
}
mo_repo_branch() {
  BRANCH=${MO_REPO_BRANCH:-}
  if [ -z "$BRANCH" ]; then cfg_get repo.branch; BRANCH=$CFG; fi
  return 0
}
mo_plugin_complete() { local f; for f in $MO_PLUGIN_FILES; do [ -f "$1/$f" ] || return 1; done; return 0; }
# Źródło wtyczki (K-1): MO_SETUP_PLUGIN_SRC, potem obok silnika w bundlu (gdy ma cztery pliki), potem repo.
mo_plugin_src() {
  local d
  if [ -n "${MO_SETUP_PLUGIN_SRC:-}" ]; then PSRC=${MO_SETUP_PLUGIN_SRC%/}; return 0; fi
  if [ -n "$MO_SELF" ]; then
    d=$(cd "$(/usr/bin/dirname "$MO_SELF")/../plugin" 2>/dev/null && pwd)
    if [ -n "$d" ] && mo_plugin_complete "$d"; then PSRC=$d; return 0; fi
  fi
  mo_repo_dir; PSRC="$REPO_DIR/core/packages/plugin"
}
# Bezwzględna ścieżka silnika (skrypty vaulta i skanu pytają go o zgody przez MO_SETUP_BIN).
mo_self_abs() {
  SELF_ABS=""
  [ -n "$MO_SELF" ] || return 1
  SELF_ABS="$(cd "$(/usr/bin/dirname "$MO_SELF")" 2>/dev/null && pwd)/${MO_SELF##*/}"
  [ -f "$SELF_ABS" ]
}

# Zgody: consents.tsv = id, on|off, at, source, zakres (foldery rozdzielone znakiem 0x1f).
cs_get() { CS_ON="" CS_AT="" CS_SRC="" CS_SCOPE=""; mo_tsv_get "$SH_HOME/consents.tsv" "$1" || return 1; CS_ON=$TV1 CS_AT=$TV2 CS_SRC=$TV3 CS_SCOPE=$TV4; }
cs_on() { cs_get "$1" && [ "$CS_ON" = on ]; }
cs_off() { cs_get "$1" && [ "$CS_ON" = off ]; }
cs_effective() { # nagrana wartość albo domyślna z katalogu
  if cs_get "$1"; then [ "$CS_ON" = on ]; return; fi
  mo_consent_meta "$1"; [ "$CT_DEFAULT" = true ]
}
# Codex na tym Macu (raz na przebieg). Wtedy Claude Code jest opcjonalny: zgoda t.claude domyślnie wyłączona.
mo_has_codex() {
  local tp=${MO_TP:-}
  if [ -z "${CODEX_DONE:-}" ]; then CODEX_DONE=1 HAS_CODEX=0; mo_tool codex && HAS_CODEX=1; MO_TP=$tp; fi
  [ "$HAS_CODEX" = 1 ]
}
# Claude Code niewymagany: jest Codex i nikt nie włączył zgody t.claude.
mo_claude_optional() { mo_has_codex && ! cs_on t.claude; }
# Krok „niepotrzebny” (off bez decyzji człowieka): nie wchodzi do planu ani do listy pominiętych.
mo_nn() { local n=${1//-/_}; eval "[ -n \"\${NN_$n:-}\" ]"; }
# Krok opcjonalny: zainstalowany Claude Code, który wymaga aktualizacji albo naprawy, gdy na Macu jest Codex.
# Wiersz pokazuje prawdziwy stan, ale przebieg instalatora go nie wymusza (poza planem i poza listą pominiętych).
mo_opt() { local n=${1//-/_}; eval "[ -n \"\${OPT_$n:-}\" ]"; }
mo_needs_claude_text() {
  case $1 in
    gmail) NC_DET="Needs Claude. Gmail is read through your Claude account." ;;
    calendar) NC_DET="Needs Claude. Calendar is read through your Claude account." ;;
    *) NC_DET="Needs Claude Code." ;;
  esac
}

# ───────────────────────── katalog kroków ─────────────────────────

mo_var() { MO_N=${1//-/_}; MO_N=${MO_N//./_}; }
mo_known_step() { case " $MO_ALL_STEPS " in *" $1 "*) return 0;; esac; return 1; }

mo_meta() {
  M_PHASE=bootstrap M_FIXER=engine M_RUN=direct M_NEEDS="" M_CONSENT="" M_DEPS="" M_MIN=0 M_MAX=0 M_UNDO="" M_ORDER=0 M_TITLE=$1
  case $1 in
    mac) M_ORDER=10 M_TITLE="This Mac" M_FIXER=none ;;
    clt) M_ORDER=20 M_TITLE="Apple developer tools" M_RUN=terminal M_NEEDS="admin network" M_CONSENT="t.tools t.admin" M_DEPS=mac M_MIN=5 M_MAX=15
         M_UNDO="sudo rm -rf /Library/Developer/CommandLineTools" ;;
    brew) M_ORDER=30 M_TITLE="Homebrew" M_RUN=terminal M_NEEDS="admin network" M_CONSENT="t.tools t.admin" M_DEPS=clt M_MIN=2 M_MAX=5
         M_UNDO='/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh)"' ;;
    brew-path) M_ORDER=40 M_TITLE="Homebrew in Terminal" M_CONSENT=t.tools M_DEPS=brew
         M_UNDO="Remove the two lines marked '$MO_ZP_MARK' from ~/.zprofile" ;;
    packages) M_ORDER=50 M_TITLE="Python, Node, Git and helpers" M_NEEDS=network M_CONSENT=t.tools M_DEPS=brew M_MIN=3 M_MAX=8
         M_UNDO="brew uninstall <only the packages modularOS installed>" ;;
    claude) M_ORDER=60 M_TITLE="Claude Code" M_NEEDS=network M_CONSENT=t.claude M_DEPS=mac M_MIN=1 M_MAX=2
         M_UNDO="rm -f ~/.local/bin/claude; rm -rf ~/.local/share/claude" ;;
    claude-login) M_ORDER=70 M_TITLE="Signed in to Claude" M_RUN=terminal M_NEEDS="browser network" M_CONSENT=t.claude M_DEPS=claude M_MIN=1 M_MAX=2
         M_UNDO="claude auth logout" ;;
    gh-login) M_ORDER=80 M_TITLE="Signed in to GitHub" M_RUN=terminal M_NEEDS="browser network" M_CONSENT=t.app M_DEPS=packages M_MIN=1 M_MAX=2
         M_UNDO="gh auth logout --hostname github.com" ;;
    repo) mo_repo_dir; mo_tilde "$REPO_DIR"
         M_ORDER=90 M_TITLE="modularOS source code" M_NEEDS=network M_CONSENT=t.app M_DEPS=gh-login M_MIN=1 M_MAX=1
         M_UNDO="Move $TL to ~/modularOS-kopie/" ;;
    app) mo_repo_dir; mo_shp "$REPO_DIR"
         M_ORDER=100 M_TITLE="modularOS app" M_NEEDS=keychain M_CONSENT=t.app M_DEPS="repo packages clt" M_MIN=4 M_MAX=8
         M_UNDO="/bin/bash $Q/scripts/odinstaluj.sh" ;;
    daemon) M_PHASE=app M_ORDER=110 M_TITLE="Agents service" M_FIXER=app M_UNDO="Quit modularOS" ;;
    hooks) M_PHASE=app M_ORDER=120 M_TITLE="Agent hooks" M_FIXER=app M_NEEDS=click M_DEPS=daemon
         M_UNDO="dockd hooks uninstall" ;;
    obsidian) M_PHASE=app M_ORDER=130 M_TITLE="Obsidian" M_NEEDS=network M_CONSENT=t.obsidian M_DEPS=brew M_MIN=1 M_MAX=2
         M_UNDO="brew uninstall --cask obsidian"
         mo_app_mode && M_DEPS=mac ;;
    vault) M_PHASE=app M_ORDER=140 M_TITLE="Your vault" M_CONSENT=t.obsidian M_DEPS=obsidian
         M_UNDO="Remove the vault from Obsidian's list. Your notes are never deleted." ;;
    plugin) M_PHASE=app M_ORDER=150 M_TITLE="modular-context plugin" M_CONSENT=t.obsidian M_DEPS="vault repo" M_MIN=1 M_MAX=2
         M_UNDO="Put back the previous plugin files (wtyczka.sh --przywroc)."
         mo_app_mode && M_DEPS=vault ;;
    plugin-on) M_PHASE=app M_ORDER=160 M_TITLE="Obsidian connected" M_FIXER=app M_NEEDS=click M_CONSENT=t.obsidian M_DEPS="plugin daemon"
         M_UNDO="Turn the plugin off in Obsidian." ;;
    claude-perms) M_PHASE=app M_ORDER=170 M_TITLE="Claude Code permissions in your vault" M_CONSENT=t.claude M_DEPS="vault claude"
         M_UNDO="Put back the previous .claude/settings.json of your vault from ~/modularOS-kopie/." ;;
    fda) M_PHASE=app M_ORDER=180 M_TITLE="Full Disk Access for modularOS" M_FIXER=app M_NEEDS=settings M_CONSENT=d.whatsapp M_MIN=1 M_MAX=1
         M_UNDO="Turn the switch off in System Settings." ;;
    gmail) M_PHASE=app M_ORDER=190 M_TITLE="Gmail connected" M_FIXER=human M_NEEDS="browser network" M_CONSENT=d.gmail M_DEPS=claude-login M_MIN=2 M_MAX=2
         M_UNDO="Disconnect Gmail in Claude: Settings, Connectors." ;;
    calendar) M_PHASE=app M_ORDER=200 M_TITLE="Google Calendar connected" M_FIXER=human M_NEEDS="browser network" M_CONSENT=d.calendar M_DEPS=claude-login M_MIN=2 M_MAX=2
         M_UNDO="Disconnect Google Calendar in Claude: Settings, Connectors." ;;
  esac
}

# ───────────────────────── katalog zgód (WP-ENABLER §3) ─────────────────────────

mo_known_consent() { case " $MO_ALL_CONSENTS " in *" $1 "*) return 0;; esac; return 1; }
mo_consent_meta() {
  CT_GROUP=data CT_DEFAULT=false CT_AVAIL=true CT_UNLOCKS="" CT_TITLE=$1 CT_BODY=""
  case $1 in
    t.tools) CT_GROUP=tech CT_DEFAULT=true CT_TITLE="Install developer tools"
      CT_BODY="Installs Apple's Command Line Tools, Homebrew, Python, Node, Git and a few helpers. Everything is listed under “What was installed”, each with a way to remove it."
      CT_UNLOCKS="clt brew brew-path packages" ;;
    t.admin) CT_GROUP=tech CT_DEFAULT=true CT_TITLE="Ask for my Mac password when needed"
      CT_BODY="Two installs need an administrator. You type the password yourself in Terminal; modularOS never sees it and never stores it."
      CT_UNLOCKS="clt brew" ;;
    t.claude) CT_GROUP=tech CT_DEFAULT=true CT_TITLE="Set up Claude Code"
      CT_BODY="Installs Claude Code, opens the sign-in page for your Claude account and connects it to modularOS. Claude Code keeps asking before it does anything risky."
      if mo_has_codex; then CT_DEFAULT=false
        CT_BODY="Optional here: Codex is already on this Mac. Installs Claude Code and opens the sign-in page for your Claude account. Glauka, notes and advisors use it."
      fi
      CT_UNLOCKS="claude claude-login claude-perms" ;;
    t.app) CT_GROUP=tech CT_DEFAULT=true CT_TITLE="Build and install modularOS"
      CT_BODY="Downloads the source code and builds the app on this Mac. Signs in to GitHub first only when the code is not public. Shown only in Terminal, before the app exists."
      CT_UNLOCKS="gh-login repo app" ;;
    t.obsidian) CT_GROUP=tech CT_DEFAULT=false CT_TITLE="Set up Obsidian and my vault"
      CT_BODY="Installs Obsidian, creates a vault folder on this Mac and adds the modular-context plugin. The vault stays on this Mac; nothing is synced or shared."
      CT_UNLOCKS="obsidian vault plugin plugin-on" ;;
    d.files) CT_TITLE="Folders I choose"
      CT_BODY="Claude reads documents (PDF, Word, text) in the folders you pick, here on this Mac, and drafts notes in your vault. Files with passwords or keys are skipped. It never changes or deletes the originals."
      CT_UNLOCKS="builder:files" ;;
    d.gmail) CT_TITLE="Gmail"
      CT_BODY="Claude reads your emails from the last 30 days through the Gmail connector of your Claude account and drafts notes about people and projects. It never sends, deletes or changes mail."
      CT_UNLOCKS="gmail builder:mail" ;;
    d.calendar) CT_TITLE="Google Calendar"
      CT_BODY="Claude reads your events from the last and the next 30 days through the Google Calendar connector of your Claude account and notes who you meet and what about. It never creates or changes events."
      CT_UNLOCKS="calendar builder:mail" ;;
    d.whatsapp) CT_TITLE="WhatsApp"
      CT_BODY="modularOS reads the chats you pick from WhatsApp on this Mac and Claude turns them into draft notes. It needs Full Disk Access for modularOS, which you switch on yourself."
      CT_UNLOCKS="fda builder:whatsapp" ;;
    d.imessage) CT_TITLE="iMessage" CT_AVAIL=false CT_BODY="Not available yet." ;;
    d.notes) CT_TITLE="Apple Notes" CT_AVAIL=false CT_BODY="Not available yet." ;;
    d.slack) CT_TITLE="Slack" CT_AVAIL=false CT_BODY="Not available yet." ;;
    d.telegram) CT_TITLE="Telegram" CT_AVAIL=false CT_BODY="Not available yet." ;;
  esac
  # Gotowa aplikacja: narzędzia, hasło i budowa nie są potrzebne, więc okno ich nie pokazuje.
  if mo_app_mode; then
    case $1 in t.tools|t.admin|t.app) CT_AVAIL=false CT_DEFAULT=false CT_BODY=$MO_APP_NOT_NEEDED ;; esac
  fi
}
ev_consent() { # id catalog|list
  local id=$1 on at="" src="" scope="" jt jb ju p rest
  mo_consent_meta "$id"
  on=$CT_DEFAULT
  # `list` = stan nagrany. Bez wiersza w consents.tsv zgoda jest wyłączona: tak liczy ją `fix` (cs_on → kod 11)
  # i tak czyta ją okno (SetupConsents: brak zapisu ≠ domyślne). Wartość domyślna zostaje w `catalog` i w "default".
  # Wcześniej `list` oddawał tu domyślne true, okno pokazywało zgody t.* jako dane, a każdy „Fix” kończył się
  # cichym kodem 11.
  [ "$2" = list ] && on=false
  if [ "$2" = list ] && cs_get "$id"; then
    [ "$CS_ON" = on ] && on=true || on=false
    at=$CS_AT src=$CS_SRC
    rest=$CS_SCOPE
    while [ -n "$rest" ]; do
      p=${rest%%$'\x1f'*}
      case $rest in *$'\x1f'*) rest=${rest#*$'\x1f'};; *) rest="";; esac
      jesc "$p"; scope="$scope${scope:+,}\"$J\""
    done
  fi
  js "$CT_TITLE"; jt=$JS; js "$CT_BODY"; jb=$JS; jarr "$CT_UNLOCKS"; ju=$JA
  ev_emit "{\"v\":1,\"ev\":\"consent\",\"id\":\"$id\",\"group\":\"$CT_GROUP\",\"title\":$jt,\"body\":$jb,\"unlocks\":$ju,\"on\":$on,\"default\":$CT_DEFAULT,\"available\":$CT_AVAIL,\"at\":\"$at\",\"source\":\"$src\",\"scope\":[$scope]}"
}

# ───────────────────────── wykrywanie (WP-ENABLER §2.1–2.2) ─────────────────────────
# Każda funkcja det_* liczy na zmiennych lokalnych i na końcu ustawia D_STATE, D_DETAIL, D_ITEMS.

mo_set() { mo_var "$1"; eval "ST_$MO_N=\$2; SD_$MO_N=\$3; SI_$MO_N=\$4; SDONE_$MO_N=1"; }
mo_get() { mo_var "$1"; eval "G_STATE=\${ST_$MO_N:-unknown}; G_DETAIL=\${SD_$MO_N:-}; G_ITEMS=\${SI_$MO_N:-'[]'}"; }
mo_reset_memo() { # wszystko poza mac (sieć i dysk sprawdzamy raz na przebieg)
  local id
  for id in $MO_ALL_STEPS; do [ "$id" = mac ] && continue; mo_var "$id"; eval "SDONE_$MO_N="; done
  MCP_DONE=""
}

mo_state() {
  local id=$1 consent deps c d ds st det items memo="" nn
  mo_var "$id"; eval "memo=\${SDONE_$MO_N:-}"
  [ -n "$memo" ] && return 0
  mo_meta "$id"
  consent=$M_CONSENT deps=$M_DEPS
  for c in $consent; do
    case $c in d.*) if ! cs_effective "$c"; then mo_consent_meta "$c"
        mo_set "$id" off "Only needed if you turn on $CT_TITLE." "[]"; return 0; fi ;; esac
  done
  D_STATE=unknown D_DETAIL="" D_ITEMS="[]"
  mo_var "$id"; nn=NN_$MO_N; eval "$nn= OPT_$MO_N="; "det_$MO_N"
  st=$D_STATE det=$D_DETAIL items=$D_ITEMS
  [ -n "${D_NN:-}" ] && { eval "$nn=1"; D_NN=""; }
  if [ "$st" != ok ] && mo_claude_optional; then
    case $id in
      claude)
        # Brak Claude Code przy Codexie: krok niepotrzebny. Zainstalowany, ale za stary albo niedziałający:
        # prawdziwy stan z dopiskiem, że jest opcjonalny; przebieg go nie wymusza.
        if [ "$st" = missing ]; then st=off det="Not installed. Not needed: Codex is on this Mac."; eval "$nn=1"
        else det="$det Optional: Codex is on this Mac."; mo_var claude; eval "OPT_$MO_N=1"; fi ;;
      claude-login) mo_state claude
        if mo_nn claude; then det="Not needed without Claude Code."
        else det="Not signed in. Glauka, notes and advisors need it: run claude and sign in."; fi
        st=off; eval "$nn=1" ;;
    esac
  fi
  if [ "$st" != ok ] && mo_app_mode; then
    case $id in
      clt|brew|brew-path|packages|gh-login|repo|app) st=off det=$MO_APP_NOT_NEEDED; eval "$nn=1" ;;
      obsidian|vault|plugin|plugin-on|claude-perms)
        if ! cs_effective t.obsidian; then
          mo_consent_meta t.obsidian; st=off det="Only needed if you turn on $CT_TITLE."; eval "$nn=1"
        elif [ "$id" = obsidian ] && [ ! -x "$R/opt/homebrew/bin/brew" ]; then st=off det=$MO_APP_NO_BREW; eval "$nn=1"
        elif { [ "$id" = vault ] || [ "$id" = plugin ] || [ "$id" = claude-perms ]; } && ! mo_vault_tools; then
          st=off det=$MO_APP_NO_VAULT_TOOLS; eval "$nn=1"
        fi ;;
    esac
  fi
  if [ "$st" != ok ]; then
    for c in $consent; do case $c in t.*) if cs_off "$c"; then st=off det="Skipped. You turned this off."; break; fi ;; esac; done
  fi
  if [ "$st" != ok ] && [ "$st" != off ]; then
    for d in $deps; do
      mo_state "$d"; mo_get "$d"; ds=$G_STATE
      mo_dep_satisfied "$d" "$ds" && continue
      if mo_nn "$d" && mo_app_mode; then mo_get "$d"; st=off det=$G_DETAIL; eval "$nn=1"; break; fi
      if mo_nn "$d"; then mo_needs_claude_text "$id"; st=off det=$NC_DET; eval "$nn=1"; break; fi
      mo_meta "$d"; st=blocked det="Waits for $M_TITLE."; break
    done
  fi
  mo_set "$id" "$st" "$det" "$items"
}
mo_ok() { mo_state "$1"; mo_get "$1"; [ "$G_STATE" = ok ]; }
# Zależność spełniona: stan ok, albo logowanie do GitHuba niepotrzebne, bo kod jest publiczny (K-6).
mo_dep_satisfied() {
  [ "$2" = ok ] && return 0
  [ "$1" = gh-login ] && [ "$2" = off ] && [ "${REPO_PUBLIC:-0}" = 1 ] && return 0
  return 1
}
mo_clt_ok() { mo_ok clt; }

det_mac() {
  local arch ver major groups free st=ok det code=0 why=""
  arch=$(sysrun uname -m 2>/dev/null)
  ver=$(sysrun sw_vers -productVersion 2>/dev/null)
  groups=" $(sysrun id -Gn 2>/dev/null) "
  major=${ver%%.*}; case $major in ''|*[!0-9]*) major=0;; esac
  if [ "$arch" != arm64 ]; then
    st=broken code=14 why=intel det="This Mac has an Intel processor. modularOS needs Apple silicon (M1 or newer)."
  elif [ "$major" -lt 14 ]; then
    st=broken code=14 why=macos det="macOS ${ver:-unknown} is too old. modularOS needs macOS 14 or newer."
  else
    case $groups in *" admin "*) ;; *) st=broken code=13 why=admin det="This account is not an administrator.";; esac
  fi
  if [ "$st" = ok ]; then
    free=$(sysrun df -k "$HOME" 2>/dev/null | /usr/bin/awk 'NR==2 {print int($4/1048576)}')
    case $free in ''|*[!0-9]*) free=0;; esac
    if [ "$free" -lt 20 ]; then
      st=broken code=12 why=space det="Only $free GB free on this Mac. modularOS needs 20 GB."
    elif ! sysrun curl -sI -m 5 -o /dev/null https://github.com >/dev/null 2>&1; then
      st=broken code=12 why=network det="Cannot reach github.com (waited 5 seconds)."
    elif [ "$major" -eq 14 ]; then
      det="Apple Silicon, macOS $ver, administrator account. Homebrew prefers macOS 15."
    else
      det="Apple Silicon, macOS $ver, administrator account."
    fi
  fi
  MAC_CODE=$code MAC_WHY=$why D_STATE=$st D_DETAIL=$det D_ITEMS="[]"
}
# Droga wyjścia dla Maca, który nie może przyjąć modularOS (tryb rozmowy). → WAY
mo_mac_way() {
  case ${MAC_WHY:-} in
    intel) WAY="There is no version for Intel Macs." ;;
    macos) WAY="Update in Apple menu › System Settings › General › Software Update, then paste the same line again." ;;
    admin) WAY="Ask the owner of this Mac to make your account an administrator (System Settings › Users & Groups), then paste the same line again." ;;
    space) WAY="Free up space in Apple menu › System Settings › General › Storage, then paste the same line again." ;;
    network) WAY="modularOS downloads its code from GitHub. Check Wi-Fi, VPN or your company network." ;;
    *) WAY="" ;;
  esac
}

# Wcięcie w ekranie: ten sam test co aplikacja (ekran wbudowany i safeAreaInsets.top > 0), dwa odczyty
# systemowe z limitem 5 s. Tylko informacja: żaden wynik nie zatrzymuje instalacji i nic nie jest zapisywane dla
# aplikacji. → NOTCH = yes | no (na pewno nie ma) | closed (MacBook z zamkniętą klapą) | "" (odczyt się nie udał)
mo_notch() {
  local o="" m=""
  NOTCH="" NOTCH_MODEL=""
  if mo_sys osascript; then
    o=$(mo_timeout 5 "$MO_SB" -l JavaScript \
      -e "ObjC.import('AppKit'); ObjC.import('CoreGraphics'); var s = \$.NSScreen.screens, out = 'builtin=0';" \
      -e "for (var i = 0; i < s.count; i++) { var sc = s.objectAtIndex(i); var n = sc.deviceDescription.objectForKey('NSScreenNumber');" \
      -e "if (\$.CGDisplayIsBuiltin(n.unsignedIntValue)) { out = 'builtin=1 top=' + Math.round(sc.safeAreaInsets.top); } } out" \
      </dev/null 2>/dev/null)
  fi
  if mo_sys system_profiler; then
    m=$(mo_timeout 5 "$MO_SB" SPHardwareDataType </dev/null 2>/dev/null | /usr/bin/sed -n 's/^[[:space:]]*Model Name:[[:space:]]*//p' | /usr/bin/head -1)
  fi
  NOTCH_MODEL=$m
  case $o in
    "builtin=1 top="[1-9]*) NOTCH=yes ;;
    "builtin=1 top=0") NOTCH=no ;;
    builtin=0) case $m in MacBook*) NOTCH=closed;; ?*) NOTCH=no;; esac ;;
    *) case $m in MacBook*|"") ;; *) NOTCH=no;; esac ;;   # bez odczytu ekranu: pewne tylko „to nie MacBook”
  esac
  return 0
}
say_notch() {
  local mdl=${NOTCH_MODEL:-This Mac}
  [ "$JSON" = 1 ] && return 0
  case $NOTCH in
    yes) printf '  ✓ %-32s %s\n' "Screen" "$mdl with a notch." ;;
    no) printf '  • %-32s %s\n' "Screen" "$mdl, no notch. modularOS works the same; the widget sits at the top center of the screen instead." ;;
    closed) printf '  • %-32s %s\n' "Screen" "$mdl, screen closed. If it has no notch, the widget sits at the top center of the screen instead." ;;
  esac
  return 0
}

det_clt() {
  local p rc f="$R/Library/Developer/CommandLineTools/usr/bin/git" st det
  p=$(sysrun xcode-select -p 2>/dev/null); rc=$?
  CLT_MODE=install
  if [ -x "$f" ] && [ $rc -eq 0 ]; then st=ok det="Installed."
  elif [ $rc -eq 0 ] && [ -n "$p" ] && [ -x "$R$p/usr/bin/git" ]; then st=ok det="Installed with Xcode."
  elif [ -x "$f" ]; then st=broken det="Installed, but macOS does not use them yet." CLT_MODE=switch
  else st=missing det="Not installed."
  fi
  # Narzędzia są, ale ich SDK nie zbuduje aplikacji (ta sama funkcja co scripts/zbuduj.sh): człowiek doinstalowuje.
  if [ "$st" = ok ] && ! mo_sdk_check "$R"; then
    mo_sdk_way
    st=broken CLT_MODE=sdk
    det="Installed, but their macOS ${SDK_DEFAULT:-27} SDK can't build modularOS without the full Xcode, and no macOS 26 SDK is on this Mac."
  fi
  D_STATE=$st D_DETAIL=$det D_ITEMS="[]"
}

det_brew() {
  if [ -x "$R/opt/homebrew/bin/brew" ]; then D_STATE=ok D_DETAIL="Installed."; else D_STATE=missing D_DETAIL="Not installed."; fi
}

mo_zp_has() { /usr/bin/grep -qsF -- "$1" "$HOME/.zprofile"; }
# Wiersz shellenv w dowolnej formie (eval "$(/opt/homebrew/bin/brew shellenv)", eval $(brew shellenv zsh)…),
# w ~/.zprofile albo ~/.zshrc, poza komentarzem. Plik z trafieniem → BP_FILE.
mo_brewpath_has() {
  local f
  BP_FILE=""
  for f in .zprofile .zshrc; do
    if /usr/bin/grep -qsE '^[[:space:]]*eval[[:space:]].*brew[[:space:]]+shellenv' "$HOME/$f"; then BP_FILE=$f; return 0; fi
  done
  return 1
}
det_brew_path() {
  if mo_brewpath_has; then D_STATE=ok D_DETAIL="Set in ~/$BP_FILE."
  else D_STATE=missing D_DETAIL="Terminal does not know where Homebrew is yet."; fi
}

mo_formula() {
  case $1 in python3) F=python;; rg) F=ripgrep;; *) F=$1;; esac
}
det_packages() {
  local t items="" miss="" mnames="" old="" v major st=ok det
  for t in $MO_PKG_TOOLS; do
    if mo_tool "$t"; then
      if [ "$t" = python3 ]; then
        mo_python_version "$MO_TP"; jesc "$PYV"
        if mo_version_ge "$PYV" "$MO_MIN_PYTHON"; then
          items="$items${items:+,}{\"name\":\"python3\",\"state\":\"ok\",\"version\":\"$J\"}"
        else
          items="$items${items:+,}{\"name\":\"python3\",\"state\":\"outdated\",\"version\":\"$J\"}"
          mo_formula python3; miss="$miss $F"; old="$old${old:+ }Python ${PYV:-unknown} is too old; $MO_MIN_PYTHON or newer is needed."
        fi
      elif [ "$t" = node ]; then
        v=$("$MO_TP" --version 2>/dev/null); v=${v#v}; major=${v%%.*}
        case $major in ''|*[!0-9]*) major=0;; esac
        jesc "$v"
        if [ "$major" -lt "$MO_MIN_NODE" ]; then
          items="$items${items:+,}{\"name\":\"node\",\"state\":\"outdated\",\"version\":\"$J\"}"
          mo_formula node; miss="$miss $F"; old="$old${old:+ }Node $v is too old; $MO_MIN_NODE or newer is needed."
        else
          items="$items${items:+,}{\"name\":\"node\",\"state\":\"ok\",\"version\":\"$J\"}"
        fi
      else
        items="$items${items:+,}{\"name\":\"$t\",\"state\":\"ok\"}"
      fi
    else
      items="$items${items:+,}{\"name\":\"$t\",\"state\":\"missing\"}"
      mo_formula "$t"; miss="$miss $F"; mnames="$mnames${mnames:+, }$t"
    fi
  done
  PKG_MISSING=${miss# }
  if [ -n "$mnames" ]; then st=missing det="Missing: $mnames."; [ -n "$old" ] && det="$det $old"
  elif [ -n "$old" ]; then st=outdated det=$old
  else det="All 8 tools are ready."
  fi
  D_STATE=$st D_DETAIL=$det D_ITEMS="[$items]"
}

mo_python_version() { # ścieżka → PYV (np. 3.9.6)
  local v re='([0-9]+)\.([0-9]+)(\.([0-9]+))?'
  PYV=""
  v=$("$1" --version 2>&1 | /usr/bin/head -1)
  [[ $v =~ $re ]] && PYV=${BASH_REMATCH[0]}
  return 0
}
mo_python_ok() {
  mo_tool python3 || return 1
  mo_python_version "$MO_TP"; [ -n "$PYV" ] && mo_version_ge "$PYV" "$MO_MIN_PYTHON"
}

det_claude() {
  local v ver re='([0-9]+)\.([0-9]+)\.([0-9]+)' st det
  CLAUDE_MODE=install
  if ! mo_tool claude; then D_STATE=missing D_DETAIL="Not installed."; D_ITEMS="[]"; return; fi
  v=$("$MO_TP" --version 2>/dev/null | /usr/bin/head -1)
  ver=""
  [[ $v =~ $re ]] && ver=${BASH_REMATCH[0]}
  if [ -z "$ver" ]; then st=broken det="Installed, but it does not start."
  elif mo_version_ge "$ver" "$MO_MIN_CLAUDE"; then st=ok det="Version $ver."
  else st=outdated det="Version $ver is too old; $MO_MIN_CLAUDE or newer is needed." CLAUDE_MODE=update
  fi
  D_STATE=$st D_DETAIL=$det D_ITEMS="[]"
}

det_claude_login() {
  if mo_tool claude && "$MO_TP" auth status >/dev/null 2>&1; then D_STATE=ok D_DETAIL="Signed in."
  else D_STATE=missing D_DETAIL="Not signed in."; fi
}
det_gh_login() {
  if mo_tool gh && "$MO_TP" auth status --hostname github.com >/dev/null 2>&1; then D_STATE=ok D_DETAIL="Signed in."
  elif mo_repo_public; then D_STATE=off D_DETAIL="Not needed. The source code is public."
  else D_STATE=missing D_DETAIL="Not signed in."; fi
}

# Polecenie z limitem czasu (bash 3.2 i macOS nie mają timeout): kod polecenia albo 124.
mo_timeout() {
  local s=$1 p t=0
  shift
  "$@" & p=$!
  while kill -0 "$p" 2>/dev/null; do
    if [ $t -ge $((s * 10)) ]; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
    /bin/sleep 0.1; t=$((t + 1))
  done
  wait "$p"
}
# K-6: czy kod da się pobrać bez logowania (git ls-remote, 10 s, bez zapisanych haseł i bez pytań).
# Wynik raz na przebieg. Bez gita (czysty Mac, start przez curl) pyta systemowy curl o ten sam punkt protokołu
# gita (info/refs, bez poświadczeń): 200 = kod publiczny, więc plan od razu pokazuje git clone bez logowania do
# GitHuba. Brak odpowiedzi curl (offline) nie jest zapamiętywany, bo git i sieć mogą dojść w trakcie.
mo_repo_public() {
  if [ -n "${PUB_DONE:-}" ]; then [ "$REPO_PUBLIC" = 1 ]; return; fi
  REPO_PUBLIC=0
  mo_repo; [ -n "$REPO" ] || return 1
  if ! mo_tool git; then
    # github.com nieosiągalny (det_mac w tym samym przebiegu): bez drugiego zapytania; jedno ponowienie = jedna próba
    [ "${MAC_WHY:-}" = network ] && return 1
    local code
    code=$(sysrun curl -s -m 10 -o /dev/null -w '%{http_code}' "https://github.com/$REPO.git/info/refs?service=git-upload-pack" 2>/dev/null)
    case "$code" in
      200) PUB_DONE=1 REPO_PUBLIC=1 ;;
      401|403|404) PUB_DONE=1 ;;
    esac
    [ "$REPO_PUBLIC" = 1 ]; return
  fi
  PUB_DONE=1
  if mo_timeout 10 /usr/bin/env -u GIT_ASKPASS -u SSH_ASKPASS GIT_TERMINAL_PROMPT=0 \
      "$MO_TP" -c credential.helper= ls-remote --heads "https://github.com/$REPO.git" </dev/null >/dev/null 2>&1; then
    REPO_PUBLIC=1
  fi
  [ "$REPO_PUBLIC" = 1 ]
}

mo_norm_repo() { # adres origin → właściciel/nazwa małymi literami
  local u=$1
  u=${u#https://github.com/}; u=${u#http://github.com/}; u=${u#ssh://git@github.com/}; u=${u#git@github.com:}
  u=${u%/}; u=${u%.git}
  NR=$(printf '%s' "$u" | /usr/bin/tr 'A-Z' 'a-z')
}
det_repo() {
  local st det origin want gl
  REPO_CONFLICT=""
  mo_repo; mo_repo_dir; mo_tilde "$REPO_DIR"; local tl=$TL
  if [ -z "$REPO" ]; then D_STATE=unknown D_DETAIL="The modularOS source location is not set yet."; D_ITEMS="[]"; return; fi
  mo_norm_repo "$REPO"; want=$NR
  if [ -d "$REPO_DIR/.git" ]; then
    if mo_tool git; then
      origin=$("$MO_TP" -C "$REPO_DIR" remote get-url origin 2>/dev/null)
      mo_norm_repo "$origin"
      if [ "$NR" = "$want" ]; then st=ok det="Downloaded to $tl."
      else st=broken det="$tl holds a different project." REPO_CONFLICT=1; fi
    else
      st=missing det="Downloaded to $tl, but Git is missing."
    fi
  elif [ -e "$REPO_DIR" ] && [ -n "$(/bin/ls -A "$REPO_DIR" 2>/dev/null)" ]; then
    st=broken det="$tl already exists and is not the modularOS code." REPO_CONFLICT=1
  else
    mo_state gh-login; mo_get gh-login; gl=$G_STATE
    if [ "$gl" != ok ]; then st=missing det="Not downloaded yet."
    elif mo_tool gh && "$MO_TP" repo view "$REPO" >/dev/null 2>&1; then st=missing det="Not downloaded yet."
    else st=waiting det="Couldn't get the modularOS code from GitHub. Check your internet connection and that your GitHub account has access to it, then press Fix again."
    fi
  fi
  D_STATE=$st D_DETAIL=$det D_ITEMS="[]"
}

# Tożsamości podpisu tego konta (security find-identity -p codesigning), raz na przebieg.
mo_identities() {
  [ -n "${IDS_DONE:-}" ] && return 0
  IDS_DONE=1
  MO_IDS=$(sysrun security find-identity -p codesigning 2>/dev/null)
  return 0
}
mo_app_authority() { # bundel → AUTH (pierwszy wiersz Authority= z codesign -dvv; pusty: brak albo ad hoc)
  local out
  AUTH=""
  out=$(sysrun codesign -dvv "$1" 2>&1) || return 1
  AUTH=$(printf '%s\n' "$out" | /usr/bin/awk '/^Authority=/ { sub(/^Authority=/, ""); print; exit }')
  return 0
}
# K-4: kopia jest „nasza”, gdy podpisująca ją tożsamość jest w pęku kluczy tego konta.
mo_app_ours() {
  [ -n "$AUTH" ] || return 1
  mo_identities
  case $MO_IDS in *"\"$AUTH\""*) return 0;; esac
  return 1
}
# Aplikacja: najpierw ~/Applications, potem /Applications. APP = nasza kopia (APP_AUTH: jej tożsamość),
# APP_FOREIGN = kopia podpisana tożsamością spoza tego konta, APP_UNSIGNED = kopia bez czytelnego podpisu.
mo_app_path() {
  local c
  APP="" APP_AUTH="" APP_FOREIGN="" APP_UNSIGNED=""
  for c in "$HOME/Applications/$MO_APP_BUNDLE" "$R/Applications/$MO_APP_BUNDLE"; do
    [ -d "$c" ] || continue
    if ! mo_app_authority "$c"; then [ -n "$APP_UNSIGNED" ] || APP_UNSIGNED=$c; continue; fi
    if mo_app_ours "$c"; then APP=$c APP_AUTH=$AUTH; return 0; fi
    [ -n "$APP_FOREIGN" ] || APP_FOREIGN=$c
  done
  return 1
}
# Gdzie silnik zbuduje aplikację: ~/Applications, gdy tam jest nasza kopia, gdy /Applications ma cudzą kopię
# albo gdy /Applications nie przyjmuje zapisu (D-11). APP_TARGET = home|system.
mo_app_target() {
  APP_TARGET=system
  if mo_app_path; then case $APP in "$HOME"/*) APP_TARGET=home;; esac; return 0; fi
  case $APP_FOREIGN in "$R/Applications/"*) APP_TARGET=home; return 0;; esac
  [ -n "$APP_UNSIGNED" ] && { APP_TARGET=home; return 0; }
  if [ -d "$R/Applications" ] && [ ! -w "$R/Applications" ]; then APP_TARGET=home; fi
  return 0
}
mo_app_running() { # bundel → kod 0, gdy działa
  sysrun pgrep -f "$1/Contents/MacOS/" >/dev/null 2>&1
}
det_app() {
  local st det info commit="" head="" k where
  if ! mo_app_path; then
    if [ -n "$APP_UNSIGNED" ]; then
      case $APP_UNSIGNED in "$HOME"/*) where="~/Applications";; *) where="/Applications";; esac
      D_STATE=broken D_DETAIL="Installed in $where, but not signed."
    elif [ -n "$APP_FOREIGN" ]; then
      D_STATE=missing D_DETAIL="Another copy of modularOS belongs to a different user of this Mac. Yours will go to ~/Applications."
    else
      D_STATE=missing D_DETAIL="Not installed."
    fi
    D_ITEMS="[]"; return
  fi
  case $APP in "$HOME"/*) where="~/Applications";; *) where="/Applications";; esac
  info="$APP/Contents/Resources/BUILDINFO.json"
  if [ -f "$info" ]; then
    for k in commit monorepoCommit moduleONECommit; do
      commit=$(/usr/bin/plutil -extract "$k" raw -o - "$info" 2>/dev/null) && [ -n "$commit" ] && break
      commit=""
    done
  fi
  mo_repo_dir
  if [ -n "$commit" ] && [ -d "$REPO_DIR/.git" ] && mo_tool git; then
    head=$("$MO_TP" -C "$REPO_DIR" rev-parse HEAD 2>/dev/null)
  fi
  if [ -n "$commit" ] && [ -n "$head" ]; then
    case $head in "$commit"*) st=ok det="Installed in $where.";; *) st=outdated det="Installed in $where, built from an older version of the code.";; esac
  else
    st=ok det="Installed in $where."
  fi
  D_STATE=$st D_DETAIL=$det D_ITEMS="[]"
}

det_daemon() {
  local code
  code=$(sysrun curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${MO_SETUP_DAEMON_PORT:-47823}/api/health?monitor=1" 2>/dev/null)
  if [ "$code" = 200 ]; then D_STATE=ok D_DETAIL="Running."
  else D_STATE=missing D_DETAIL="Not running. modularOS starts it when it opens."; fi
}

det_hooks() {
  local node dockd f res
  D_STATE=unknown D_DETAIL="modularOS checks this." D_ITEMS="[]"
  mo_app_path || return 0
  node="$APP/Contents/Helpers/node" dockd="$APP/Contents/Resources/daemon/dockd.cjs"
  [ -x "$node" ] && [ -f "$dockd" ] || return 0
  mo_ensure_home
  f="$SH_TMP/hooks-status.$$.json"
  "$node" "$dockd" hooks status --json > "$f" 2>/dev/null
  res=$(/usr/bin/plutil -extract result raw -o - "$f" 2>/dev/null)
  /bin/rm -f "$f"
  case $res in
    ok) D_STATE=ok D_DETAIL="Installed." ;;
    outdated) D_STATE=outdated D_DETAIL="Installed, but an older version." ;;
    not-installed) D_STATE=missing D_DETAIL="Not installed yet." ;;
    broken) D_STATE=broken D_DETAIL="Something is wrong with the hooks. modularOS can repair them." ;;
  esac
}

det_obsidian() {
  if [ -d "$R/Applications/Obsidian.app" ] || [ -d "$HOME/Applications/Obsidian.app" ]; then D_STATE=ok D_DETAIL="Installed."
  else D_STATE=missing D_DETAIL="Not installed."; fi
}

mo_obsidian_json() { OBSJ="$HOME/Library/Application Support/obsidian/obsidian.json"; }
# Pierwszy commit bez uruchamiania gita (git z narzędzi Apple może jeszcze nie istnieć): HEAD → ref → plik.
mo_git_has_commit() {
  local h ref
  [ -f "$1/.git/HEAD" ] || return 1
  IFS= read -r h < "$1/.git/HEAD" || [ -n "$h" ] || return 1
  case $h in
    "ref: "*) ref=${h#ref: }
       [ -f "$1/.git/$ref" ] && return 0
       /usr/bin/grep -qsF -- " $ref" "$1/.git/packed-refs"; return ;;
  esac
  [ ${#h} -ge 40 ]
}
# K-5: vault założony = bez znacznika niedokończonej instalacji i (tryb nowy) z CLAUDE.md i pierwszym commitem
# albo (tryb istniejący) z _claude/budowniczy/.
mo_vault_created() {
  [ -d "$1" ] || return 1
  [ -e "$1/.modularos-setup-incomplete" ] && return 1
  { [ -f "$1/CLAUDE.md" ] && mo_git_has_commit "$1"; } || [ -d "$1/_claude/budowniczy" ]
}
# K-5: rejestrację w Obsidianie sprawdza skrypt vaulta (--sprawdz: 0 zna, 3 nie zna), nie porównanie napisów.
mo_vault_registered() {
  mo_vault_scripts
  [ -f "$VS/zarejestruj-vault.sh" ] || return 1
  /bin/bash "$VS/zarejestruj-vault.sh" --vault "$1" --sprawdz </dev/null >/dev/null 2>&1
}
det_vault() {
  local st det
  mo_vault_path
  if [ -z "$VAULT" ]; then D_STATE=missing D_DETAIL="No vault chosen yet."; D_ITEMS="[]"; return; fi
  mo_tilde "$VAULT"
  if [ -e "$VAULT/.modularos-setup-incomplete" ]; then st=missing det="Started earlier but not finished. Press Fix to finish it."
  elif ! mo_vault_created "$VAULT"; then st=missing det="Not created yet."
  elif ! mo_vault_registered "$VAULT"; then st=missing det="Not added to Obsidian yet."
  else st=ok det="Ready at $TL."
  fi
  D_STATE=$st D_DETAIL=$det D_ITEMS="[]"
}

# D-10: wtyczka z wydania z połączonymi kontami Google (data.json w vaulcie i co najmniej jedno konto
# w ~/.modular-context/mcp-google/accounts-index.json). Lokalny build nie ma „Quick Connect”, więc jej nie podmieniamy.
mo_plugin_has_google() {
  [ -f "$1/data.json" ] || return 1
  /usr/bin/plutil -extract accounts.0 json -o /dev/null "$HOME/.modular-context/mcp-google/accounts-index.json" >/dev/null 2>&1
}
# Plugin version from manifest.json (X.Y.Z with an optional -suffix) into PVER; empty when missing or of another shape.
mo_plugin_version() {
  local v re='^[0-9]{1,9}[.][0-9]{1,9}[.][0-9]{1,9}(-[0-9A-Za-z.-]+)?$'
  PVER=""
  [ -f "$1" ] || return 0
  v=$(/usr/bin/plutil -extract version raw -o - "$1" 2>/dev/null) || return 0
  if [[ $v =~ $re ]]; then PVER=$v; fi
  return 0
}
# VCMP = lower, equal or newer: version a against b (numeric X.Y.Z; a -suffix is below the same X.Y.Z).
mo_version_cmp() {
  local a=${1%%-*} b=${2%%-*} i x y
  local -a pa pb
  IFS=. read -r -a pa <<<"$a"; IFS=. read -r -a pb <<<"$b"
  for i in 0 1 2; do
    x=$((10#${pa[i]:-0})); y=$((10#${pb[i]:-0}))
    if [ "$x" -lt "$y" ]; then VCMP=lower; return 0; fi
    if [ "$x" -gt "$y" ]; then VCMP=newer; return 0; fi
  done
  if [ "$1" != "$a" ] && [ "$2" = "$b" ]; then VCMP=lower
  elif [ "$1" = "$a" ] && [ "$2" != "$b" ]; then VCMP=newer
  else VCMP=equal; fi
}
det_plugin() {
  local d f miss=0 diff=0 vv sv rel=unknown on=0
  PLUGIN_HUMAN=""
  mo_vault_path
  if [ -z "$VAULT" ]; then D_STATE=missing D_DETAIL="No vault chosen yet."; return; fi
  mo_plugin_src
  if ! mo_plugin_complete "$PSRC"; then
    D_STATE=broken D_DETAIL="modularOS has no complete copy of the plugin to install. Build the app again, then press Fix."; return
  fi
  d="$VAULT/.obsidian/plugins/modular-context"
  for f in $MO_PLUGIN_FILES; do
    if [ ! -f "$d/$f" ]; then miss=1
    elif ! /usr/bin/cmp -s "$d/$f" "$PSRC/$f"; then diff=1; fi
  done
  /usr/bin/grep -qsF '"modular-context"' "$VAULT/.obsidian/community-plugins.json" && on=1
  # Never a downgrade: with both versions known, only a higher version in modularOS makes the vault plugin outdated.
  mo_plugin_version "$d/manifest.json"; vv=$PVER
  mo_plugin_version "$PSRC/manifest.json"; sv=$PVER
  if [ -n "$vv" ] && [ -n "$sv" ]; then mo_version_cmp "$vv" "$sv"; rel=$VCMP; fi
  if [ $rel = newer ]; then
    if [ $on = 1 ]; then D_STATE=ok D_DETAIL="Your vault has plugin $vv, newer than the copy in modularOS ($sv). modularOS leaves it as it is."
    else D_STATE=missing D_DETAIL="Copied, but not turned on in Obsidian's list yet."; fi
    return
  fi
  if [ $miss = 0 ] && { [ $diff = 0 ] || [ $rel = equal ]; } && [ $on = 1 ]; then
    D_STATE=ok D_DETAIL="Installed."; return
  fi
  if [ $miss = 0 ] && mo_plugin_has_google "$d"; then
    PLUGIN_HUMAN=1
    D_STATE=waiting D_DETAIL="Your vault has the released plugin with Google accounts. modularOS leaves it as it is."; return
  fi
  if [ $miss = 1 ]; then D_STATE=missing D_DETAIL="Not installed in your vault yet."
  elif [ $diff = 1 ] && [ $rel = lower ]; then D_STATE=outdated D_DETAIL="Your vault has an older version of the plugin ($vv; modularOS has $sv)."
  elif [ $diff = 1 ] && [ $rel = unknown ]; then D_STATE=outdated D_DETAIL="Your vault has a different version of the plugin."
  else D_STATE=missing D_DETAIL="Copied, but not turned on in Obsidian's list yet."; fi
}

det_plugin_on() { D_STATE=unknown D_DETAIL="modularOS checks this."; }

det_claude_perms() {
  local g="$HOME/.claude/settings.json" mode v
  GLOBAL_BYPASS="" VAULT_BYPASS=""
  if [ -f "$g" ]; then
    mode=$(/usr/bin/plutil -extract permissions.defaultMode raw -o - "$g" 2>/dev/null)
    [ "$mode" = bypassPermissions ] && GLOBAL_BYPASS=1
  fi
  mo_vault_path
  if [ -z "$VAULT" ]; then D_STATE=missing D_DETAIL="No vault chosen yet."; return; fi
  v="$VAULT/.claude/settings.json"
  if [ -n "$GLOBAL_BYPASS" ]; then
    D_STATE=broken D_DETAIL="Claude Code skips permission prompts on this Mac. Turn that off in ~/.claude/settings.json."
    return
  fi
  if [ ! -f "$v" ]; then D_STATE=missing D_DETAIL="Not set up in your vault yet."; return; fi
  mode=$(/usr/bin/plutil -extract permissions.defaultMode raw -o - "$v" 2>/dev/null)
  if [ "$mode" = bypassPermissions ]; then
    VAULT_BYPASS=1
    D_STATE=broken D_DETAIL="Your vault's Claude settings skip permission prompts. Remove that line in .claude/settings.json."
  elif /usr/bin/grep -qsF disableBypassPermissionsMode "$v" || /usr/bin/grep -qsF MODULAROS_STARTER_PERMISSIONS "$v"; then
    D_STATE=ok D_DETAIL="Claude edits notes in your vault and asks before anything else."
  else
    D_STATE=ok D_DETAIL="Your vault has its own Claude settings. modularOS left them as they are."
  fi
}

det_fda() { D_STATE=unknown D_DETAIL="modularOS checks this."; }

mo_mcp() {
  [ -n "${MCP_DONE:-}" ] && return 0
  MCP_DONE=1 MCP_OUT="" MCP_RC=1
  if mo_tool claude; then MCP_OUT=$("$MO_TP" mcp list 2>/dev/null); MCP_RC=$?; fi
}
mo_connector() { # wzorzec (małe litery) → D_*
  local line low
  mo_mcp
  if [ "$MCP_RC" -ne 0 ]; then D_STATE=unknown D_DETAIL="Could not ask Claude Code."; return; fi
  line=$(printf '%s\n' "$MCP_OUT" | /usr/bin/tr 'A-Z' 'a-z' | /usr/bin/grep -F -- "$1" | /usr/bin/head -1)
  low=$line
  if [ -z "$line" ]; then D_STATE=missing D_DETAIL="Not connected yet."; return; fi
  case $low in
    *"not connected"*|*disconnected*|*fail*|*"needs auth"*|*"needs authentication"*|*error*) D_STATE=missing D_DETAIL="Not connected yet." ;;
    *connected*|*✓*) D_STATE=ok D_DETAIL="Connected." ;;
    *) D_STATE=unknown D_DETAIL="Claude Code lists it, but its state is unclear." ;;
  esac
}
# Bez Claude Code nie ma kogo zapytać o konektory. Gdy Claude Code jest opcjonalny (na Macu jest Codex), krok
# mówi, czego potrzebuje, zamiast kończyć się błędem. Bez Codexa krok czeka na logowanie do Claude, jak każdy
# krok z niespełnioną zależnością, a lista pominiętych nadal wyjaśnia wyłączoną zgodę.
det_gmail() { if ! mo_tool claude && mo_claude_optional; then mo_needs_claude_text gmail; D_STATE=off D_DETAIL=$NC_DET D_NN=1; else mo_connector gmail; fi; }
det_calendar() { if ! mo_tool claude && mo_claude_optional; then mo_needs_claude_text calendar; D_STATE=off D_DETAIL=$NC_DET D_NN=1; else mo_connector calendar; fi; }

# Kod wyjścia dla kroku zablokowanego: korzeń łańcucha zależności.
mo_block_code() {
  local id=$1 d
  BC=12
  mo_meta "$id"
  for d in $M_DEPS; do
    mo_get "$d"
    if [ "$G_STATE" != ok ]; then
      if [ "$d" = mac ]; then BC=${MAC_CODE:-12}; [ "$BC" = 0 ] && BC=12; return; fi
      if [ "$G_STATE" = blocked ]; then mo_block_code "$d"; fi
      return
    fi
  done
}

# ───────────────────────── plan poleceń naprawy ─────────────────────────

padd() { P_SH[${#P_SH[@]}]=$1; P_SUDO[${#P_SUDO[@]}]=$2; P_WHY[${#P_WHY[@]}]=$3; P_TTY[${#P_TTY[@]}]=${4:-0}; }
mo_plan() {
  P_SH=() P_SUDO=() P_WHY=() P_TTY=() PLAN_ERR="" PLAN_CODE=0
  mo_var "$1"
  case $1 in
    daemon|hooks|plugin-on|fda|gmail|calendar|mac) return 0;;
  esac
  "plan_$MO_N"
}
mo_disp() { # polecenie do pokazania (znacznik dynamiczny → tekst)
  case $1 in
    @clt-install) DSP='sudo softwareupdate -i "<newest Command Line Tools>"';;
    *) DSP=$1;;
  esac
}

plan_clt() {
  if [ "${CLT_MODE:-install}" = sdk ]; then mo_sdk_way; PLAN_ERR="$SDK_WAY."; PLAN_CODE=10; return; fi
  if [ "${CLT_MODE:-install}" = switch ]; then
    padd "sudo xcode-select --switch /Library/Developer/CommandLineTools" true "Tell macOS to use the Apple developer tools."
    return
  fi
  padd "sudo touch $MO_CLT_MARKER" true "Ask macOS to offer the Apple developer tools for download."
  padd "@clt-install" true "Download and install the Apple developer tools."
  padd "sudo xcode-select --switch /Library/Developer/CommandLineTools" true "Tell macOS to use the Apple developer tools."
  padd "sudo rm -f $MO_CLT_MARKER" true "Clean up the download request."
}
plan_brew() {
  local f
  mo_shp "$SH_TMP/brew-install.sh"; f=$Q
  padd "sudo -v" true "Check your Mac password once, so Homebrew can install."
  padd "curl -fsSL $MO_BREW_INSTALL_URL -o $f" false "Download the official Homebrew installer."
  padd "NONINTERACTIVE=1 /bin/bash $f" true "Run the Homebrew installer."
  padd "brew analytics off" false "Turn off Homebrew's usage statistics."
}
plan_brew_path() {
  mo_brewpath_has && return 0   # wiersz w innej formie już jest: bez duplikatu
  padd "printf '%s\\n' '$MO_ZP_MARK' 'eval \"\$(/opt/homebrew/bin/brew shellenv)\"' >> ~/.zprofile" false "Tell Terminal where Homebrew is."
}
plan_packages() {
  [ -n "$PKG_MISSING" ] && padd "HOMEBREW_NO_ANALYTICS=1 brew install $PKG_MISSING" false "Install the missing tools with Homebrew."
}
plan_claude() {
  local f
  if [ "${CLAUDE_MODE:-install}" = update ]; then padd "claude update" false "Update Claude Code."; return; fi
  mo_shp "$SH_TMP/claude-install.sh"; f=$Q
  padd "curl -fsSL $MO_CLAUDE_INSTALL_URL -o $f" false "Download the official Claude Code installer."
  padd "/bin/bash $f" false "Install Claude Code."
  if ! mo_zp_has '.local/bin'; then
    padd "printf '%s\\n' '$MO_ZP_MARK' 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zprofile" false "Tell Terminal where Claude Code is."
  fi
}
plan_claude_login() { padd "claude auth login" false "Open the Claude sign-in page." 1; }
plan_gh_login() {
  padd "gh auth login --hostname github.com --git-protocol https --web --clipboard" false "Open the GitHub sign-in page." 1
  padd "gh auth setup-git" false "Let Git use your GitHub sign-in."
}
plan_repo() {
  local r d b="" u
  mo_repo; mo_repo_dir; mo_repo_branch
  if [ -z "$REPO" ]; then PLAN_ERR="Set the source location first: modularos-setup config set repo <owner/name>"; PLAN_CODE=2; return; fi
  if [ -n "${REPO_CONFLICT:-}" ]; then mo_tilde "$REPO_DIR"; PLAN_ERR="$TL already holds something else. Move it away or choose another folder: modularos-setup config set repo.dir <folder>"; PLAN_CODE=22; return; fi
  mo_shp "$REPO_DIR"; d=$Q
  # K-6: katalog z kodem już jest → aktualizacja; inaczej klon (bez logowania, gdy kod jest publiczny)
  if [ -d "$REPO_DIR/.git" ]; then
    padd "git -C $d pull --ff-only" false "Get the latest modularOS code."
    return
  fi
  if mo_repo_public; then
    [ -n "$BRANCH" ] && { mo_shq "$BRANCH"; b=" --branch $Q"; }
    mo_shq "https://github.com/$REPO.git"; u=$Q
    padd "git clone$b $u $d" false "Download the modularOS source code."
  else
    mo_shq "$REPO"; r=$Q
    [ -n "$BRANCH" ] && { mo_shq "$BRANCH"; b=" -- --branch $Q"; }
    padd "gh repo clone $r $d$b" false "Download the modularOS source code."
  fi
}
plan_app() {
  local r extra=""
  mo_repo_dir; mo_shp "$REPO_DIR"; r=$Q
  mo_app_target
  [ "$APP_TARGET" = home ] && extra=" --cel ~/Applications"
  # przebudowa naszej kopii tą samą tożsamością, którą jest podpisana (strażnik podpisu w zbuduj.sh)
  if [ -n "$APP" ] && [ -n "$APP_AUTH" ] && [ "$APP_AUTH" != "$MO_DEFAULT_IDENTITY" ]; then mo_shq "$APP_AUTH"; extra="$extra --tozsamosc $Q"; fi
  padd "/bin/bash $r/scripts/zbuduj.sh --instaluj$extra" false "Build modularOS on this Mac and put it in Applications."
}
plan_obsidian() { padd "HOMEBREW_NO_ANALYTICS=1 brew install --cask obsidian" false "Install Obsidian."; }
plan_vault() {
  local vs v mode
  mo_vault_path
  if [ -z "$VAULT" ]; then PLAN_ERR="Choose a vault folder first: modularos-setup config set vault.path ~/Vaults/<name>"; PLAN_CODE=2; return; fi
  mo_vault_scripts; mo_shp "$VS"; vs=$Q; mo_shp "$VAULT"; v=$Q
  if ! mo_vault_created "$VAULT"; then
    mode=nowy
    [ -d "$VAULT" ] && [ -n "$(/bin/ls -A "$VAULT" 2>/dev/null)" ] && mode=istniejacy
    [ -f "$VAULT/.modularos-setup-incomplete" ] && mode=nowy   # niedokończony nowy vault: zaloz-vault.sh go dokończy
    if [ $mode = nowy ]; then padd "/bin/bash $vs/zaloz-vault.sh --cel $v --tryb nowy" false "Create your vault folder."
    else padd "/bin/bash $vs/zaloz-vault.sh --cel $v --tryb istniejacy" false "Prepare your existing vault. Nothing in it is overwritten."; fi
  fi
  mo_vault_registered "$VAULT" || padd "/bin/bash $vs/zarejestruj-vault.sh --vault $v" false "Add the vault to Obsidian's list."
}
plan_plugin() {
  local vs v s
  mo_vault_path
  if [ -z "$VAULT" ]; then PLAN_ERR="Choose a vault folder first: modularos-setup config set vault.path ~/Vaults/<name>"; PLAN_CODE=2; return; fi
  mo_vault_scripts; mo_plugin_src
  if ! mo_plugin_complete "$PSRC"; then PLAN_ERR="modularOS has no complete copy of the plugin to install. Build the app again, then press Fix."; PLAN_CODE=12; return; fi
  mo_shp "$VS"; vs=$Q; mo_shp "$VAULT"; v=$Q; mo_shp "$PSRC"; s=$Q
  padd "/bin/bash $vs/wtyczka.sh --vault $v --zrodlo $s" false "Copy the modular-context plugin into your vault."
}
plan_claude_perms() {
  local vs v
  mo_vault_path
  if [ -z "$VAULT" ]; then PLAN_ERR="Choose a vault folder first: modularos-setup config set vault.path ~/Vaults/<name>"; PLAN_CODE=2; return; fi
  mo_vault_scripts; mo_shp "$VS/starter/.claude/settings.json"; vs=$Q; mo_shp "$VAULT"; v=$Q
  # K-5: istniejącego pliku vaulta nie nadpisujemy nigdy (także cp -n na wypadek wyścigu)
  [ -f "$VAULT/.claude/settings.json" ] && return 0
  padd "mkdir -p $v/.claude && cp -n $vs $v/.claude/settings.json" false "Give Claude Code the careful permission list in your vault."
}

# ───────────────────────── uruchamianie poleceń ─────────────────────────

mo_logfile() { mo_ts; LOGF="$SH_HOME/log/${TS%%T*}-$1.log"; }
mo_log() { # id tekst
  mo_ensure_home; mo_logfile "$1"
  ( umask 077; printf '%s\n' "$2" >> "$LOGF" )
}
mo_reader() { # id ; czyta wiersze z przedrostkiem O/E
  local id=$1 l s t
  mo_logfile "$id"
  while IFS= read -r l || [ -n "$l" ]; do
    case $l in E*) s=stderr;; *) s=stdout;; esac
    t=${l#?}
    ( umask 077; printf '%s\t%s\n' "$s" "$t" >> "$LOGF" )
    ev_out "$id" "$s" "$t"
    [ "$JSON" = 1 ] || printf '    %s\n' "$t"
  done
}
mo_capture() { # id sh → MO_RC
  local id=$1 sh=$2 rcf="$SH_TMP/rc.$$"
  /bin/rm -f "$rcf"
  (
    exec 3>&1
    { /bin/bash -c "$sh" </dev/null 2>&1 1>&5 5>&- | /usr/bin/sed -l -E "${MO_RED[@]}" -e 's/^/E/' >&3; echo "${PIPESTATUS[0]}" > "$rcf"; } 5>&1 \
      | /usr/bin/sed -l -E "${MO_RED[@]}" -e 's/^/O/' >&3
  ) | mo_reader "$id"
  MO_RC=$(/bin/cat "$rcf" 2>/dev/null); /bin/rm -f "$rcf"
  case $MO_RC in ''|*[!0-9]*) MO_RC=1;; esac
}
mo_run_cmd() { # id n sh sudo why tty
  local id=$1 rc
  mo_disp "$3"
  ev_cmd "$id" "$2" "$DSP" "$4" "$5" "$DRY"
  if [ "$DRY" = true ]; then say "    \$ $DSP"; return 0; fi
  say "  \$ $3"
  mo_log "$id" "\$ $3"
  if [ "$6" = 1 ] && [ "$JSON" != 1 ] && [ -t 0 ] && [ -t 1 ]; then
    /bin/bash -c "$3"; rc=$?
    mo_log "$id" "(interactive: output shown in Terminal only)"
  else
    mo_capture "$id" "$3"; rc=$MO_RC
  fi
  mo_log "$id" "exit $rc"
  return $rc
}
# Etykieta CLT z softwareupdate -l; bez etykiety: okno Apple (xcode-select --install).
mo_clt_install() {
  local out label q
  out=$(sysrun softwareupdate -l 2>&1)
  mo_log clt "softwareupdate -l:"; mo_log clt "$out"
  label=$(printf '%s\n' "$out" | /usr/bin/sed -n 's/^.*Label: \(Command Line Tools.*\)$/\1/p' | /usr/bin/sed 's/[[:space:]]*$//' | /usr/bin/sort | /usr/bin/tail -1)
  [ -n "$label" ] || label=$(printf '%s\n' "$out" | /usr/bin/sed -n 's/^[[:space:]]*\* \(Command Line Tools.*\)$/\1/p' | /usr/bin/sed 's/[[:space:]]*$//' | /usr/bin/sort | /usr/bin/tail -1)
  if [ -n "$label" ]; then
    case $label in *[\"\$\`\\]*) mo_shq "$label"; q=$Q;; *) q="\"$label\"";; esac
    CMD_N=$((CMD_N+1)); mo_run_cmd clt $CMD_N "sudo softwareupdate -i $q" true "Download and install the Apple developer tools." 0
    return $?
  fi
  CMD_N=$((CMD_N+1)); mo_run_cmd clt $CMD_N "sudo rm -f $MO_CLT_MARKER" true "Clean up the download request." 0
  CMD_N=$((CMD_N+1)); mo_run_cmd clt $CMD_N "xcode-select --install" false "Open Apple's installer window." 0 || return $?
  CLT_WAITING=1 MO_STOP=1
  return 0
}

# ───────────────────────── czekanie na człowieka ─────────────────────────

mo_hint() { # id sytuacja → H_FOR H_HINT
  H_FOR=click H_HINT=""
  case "$1:$2" in
    clt:terminal|brew:terminal) H_FOR=password H_HINT="This step runs in Terminal and asks for your Mac password." ;;
    claude-login:terminal) H_FOR=browser H_HINT="This step runs in Terminal and opens your browser to sign in to Claude." ;;
    gh-login:terminal) H_FOR=browser H_HINT="This step runs in Terminal and opens your browser to sign in to GitHub." ;;
    clt:after) H_FOR=click H_HINT="Click Install in the window from Apple. It takes 5 to 15 minutes." ;;
    clt:before) mo_sdk_way; H_FOR=click H_HINT="$SDK_WAY, then press Fix again." ;;
    app:sdk) mo_sdk_way; H_FOR=click H_HINT="$SDK_WAY, then try again." ;;
    claude-login:after) H_FOR=browser H_HINT="Finish signing in to Claude in your browser, then press Fix again." ;;
    gh-login:after) H_FOR=browser H_HINT="Finish signing in to GitHub in your browser, then press Fix again." ;;
    repo:*) H_FOR=invite H_HINT="Couldn't get the modularOS code from GitHub. Check your internet connection and that your GitHub account has access to it, then press Fix again." ;;
    vault:10|plugin:10) H_FOR=click H_HINT="Quit Obsidian, then press Fix again." ;;
    vault:22) mo_vault_path; mo_tilde "$VAULT"; H_FOR=click H_HINT="Open Obsidian, choose Open folder as vault and pick $TL." ;;
    plugin:22) H_FOR=click H_HINT="The plugin folder in your vault looks unusual. Nothing was changed; ask for help." ;;
    claude-perms:*) H_FOR=click
         if [ -n "${GLOBAL_BYPASS:-}" ]; then H_HINT="Remove the bypassPermissions line from ~/.claude/settings.json. modularOS never changes that file."
         else H_HINT="Remove the bypassPermissions line from .claude/settings.json in your vault. modularOS never changes that file."; fi ;;
    plugin:*) H_FOR=click H_HINT="Your vault keeps its plugin with Google accounts. To use this build anyway, follow Plan B in INSTALL.md." ;;
    app:running) H_FOR=click H_HINT="Quit modularOS from its menu bar icon, then try again." ;;
    clt:undo|brew:undo) H_FOR=password H_HINT="Undoing this runs in Terminal and asks for your Mac password." ;;
    gmail:*) H_FOR=browser H_HINT="In the Claude app open Settings, then Connectors, and connect Gmail. Then press Fix again." ;;
    calendar:*) H_FOR=browser H_HINT="In the Claude app open Settings, then Connectors, and connect Google Calendar. Then press Fix again." ;;
    *) H_HINT="This step needs you. Follow the instructions on screen." ;;
  esac
  mo_term_text "$H_HINT"; H_HINT=$TT
}
# W rozmowie w Terminalu (run) nie ma przycisku Fix: „press Fix again” → Enter. Tryb --json (okno) bez zmian.
mo_term_text() {
  TT=$1
  [ -n "${MO_IN_RUN:-}" ] && [ "$JSON" != 1 ] || return 0
  case $TT in
    *", then press Fix again.") TT="${TT%, then press Fix again.}, then press Enter here." ;;
    *" Then press Fix again.") TT="${TT% Then press Fix again.} Then press Enter here." ;;
  esac
  return 0
}
say_box() {
  [ "$JSON" = 1 ] && return 0
  printf '  ┌ Your turn\n  │ %s\n  └\n' "$1"
}
mo_poll() { # id → czeka (tylko tryb tekstowy w terminalu), aż wykrycie da ok
  local id=$1 secs every=3 t=0
  [ "$JSON" = 1 ] && return 1
  mo_is_tty || return 1
  case $id in clt) secs=1800 every=10;; *) secs=300;; esac
  [ -n "${MO_SETUP_WAIT:-}" ] && secs=$MO_SETUP_WAIT
  [ "$secs" -gt 0 ] || return 1
  say "  Waiting for you. This line notices on its own when you are done (Ctrl-C stops; run the same line later)."
  while [ $t -lt "$secs" ]; do
    /bin/sleep "$every"; t=$((t+every))
    mo_reset_memo
    mo_ok "$id" && return 0
  done
  return 1
}

# ───────────────────────── rejestr „co zainstalowałem” ─────────────────────────

mo_ledger_has() { /usr/bin/awk -F '\t' -v i="$1" -v w="$2" '$2==i && $3==w {f=1} END {exit !f}' "$SH_HOME/ledger.tsv" 2>/dev/null; }
mo_ledger_add() { # id what undo
  mo_ensure_home
  mo_ledger_has "$1" "$2" && return 1
  mo_ts
  ( umask 077; printf '%s\t%s\t%s\t%s\n' "$TS" "$1" "$2" "$3" >> "$SH_HOME/ledger.tsv" )
  LEDGER_ADDED=true
  return 0
}
# Formuła Homebrew już była (Cellar): „brew install” tylko ją podnosi, więc nie trafia do rejestru.
mo_cellar_has() {
  local c="$R/opt/homebrew/Cellar" d
  [ -d "$c/$1" ] && return 0
  if [ "$1" = python ]; then for d in "$c"/python@3*; do [ -d "$d" ] && return 0; done; fi
  return 1
}
mo_ledger_pre() {
  local f
  PRE_BREW="" PRE_BREWPATH="" PRE_PKG="" PRE_CLAUDE="" PRE_ZPLOCAL="" PRE_REG="" PRE_OK="" PRE_CLTDIR="" PRE_APP="" PRE_GHGIT=""
  # do rejestru mogą trafić tylko formuły, których Homebrew przed naprawą nie miał (brak w Cellar)
  for f in ${PKG_MISSING:-}; do mo_cellar_has "$f" || PRE_PKG="$PRE_PKG $f"; done
  [ -d "$R/Library/Developer/CommandLineTools" ] && PRE_CLTDIR=1
  mo_app_path && PRE_APP=1
  [ -x "$R/opt/homebrew/bin/brew" ] && PRE_BREW=1
  mo_brewpath_has && PRE_BREWPATH=1
  mo_gh_git_has && PRE_GHGIT=1
  mo_zp_has '.local/bin' && PRE_ZPLOCAL=1
  [ -x "$HOME/.local/bin/claude" ] && PRE_CLAUDE=1
  mo_vault_path; [ -n "$VAULT" ] && mo_vault_registered "$VAULT" && PRE_REG=1
  mo_get "$1"; [ "$G_STATE" = ok ] && PRE_OK=1
  return 0
}
mo_ledger_post() { # id ; dopisuje tylko to, co naprawdę doszło
  local id=$1 f t now vs v
  LEDGER_ADDED=false
  mo_get "$id"; now=$G_STATE
  case $id in
    clt) [ "$now" = ok ] && [ -z "$PRE_OK" ] && [ -z "$PRE_CLTDIR" ] && mo_ledger_add clt "Apple developer tools (Command Line Tools)" "sudo rm -rf /Library/Developer/CommandLineTools" ;;
    brew) [ -x "$R/opt/homebrew/bin/brew" ] && [ -z "$PRE_BREW" ] && { mo_shp "$SH_TMP/brew-uninstall.sh"
          mo_ledger_add brew "Homebrew" "curl -fsSL $MO_BREW_UNINSTALL_URL -o $Q && NONINTERACTIVE=1 /bin/bash $Q"; } ;;
    brew-path) mo_brewpath_has && [ -z "$PRE_BREWPATH" ] && { mo_stamp
          mo_ledger_add brew-path "Homebrew lines in ~/.zprofile" "mkdir -p ~/modularOS-kopie && cp ~/.zprofile ~/modularOS-kopie/zprofile-$STAMP && sed -i '' '/^$MO_ZP_MARK\$/{N;/brew shellenv/d;}' ~/.zprofile"; } ;;
    packages)
      for f in $PRE_PKG; do
        case $f in python) t=python3;; ripgrep) t=rg;; *) t=$f;; esac
        if mo_tool "$t"; then
          [ "$t" = node ] && ! mo_node_ok && continue
          [ "$t" = python3 ] && ! mo_python_ok && continue
          mo_ledger_add packages "Homebrew package: $f" "brew uninstall $f"
        fi
      done ;;
    claude)
      [ -x "$HOME/.local/bin/claude" ] && [ -z "$PRE_CLAUDE" ] && mo_ledger_add claude "Claude Code" "rm -f ~/.local/bin/claude; rm -rf ~/.local/share/claude"
      mo_zp_has '.local/bin' && [ -z "$PRE_ZPLOCAL" ] && { mo_stamp
          mo_ledger_add claude "Claude Code line in ~/.zprofile" "mkdir -p ~/modularOS-kopie && cp ~/.zprofile ~/modularOS-kopie/zprofile-$STAMP && sed -i '' '/^$MO_ZP_MARK\$/{N;/\\.local\\/bin/d;}' ~/.zprofile"; } ;;
    claude-login) [ "$now" = ok ] && [ -z "$PRE_OK" ] && mo_ledger_add claude-login "Claude sign-in on this Mac" "claude auth logout" ;;
    gh-login) [ "$now" = ok ] && [ -z "$PRE_OK" ] && mo_ledger_add gh-login "GitHub sign-in on this Mac" "gh auth logout --hostname github.com"
          # gh auth setup-git: wpis tylko, gdy wcześniej Git nie używał logowania gh (cofnięcie z kopią ~/.gitconfig)
          mo_gh_git_has && [ -z "$PRE_GHGIT" ] && { mo_stamp
            mo_ledger_add gh-login "Git uses your GitHub sign-in (~/.gitconfig)" "mkdir -p ~/modularOS-kopie && cp ~/.gitconfig ~/modularOS-kopie/gitconfig-$STAMP && { for h in github.com gist.github.com; do git config --global --unset-all \"credential.https://\$h.helper\" 'gh auth git-credential'; git config --global --unset-all \"credential.https://\$h.helper\" '^\$'; done; true; }"; } ;;
    repo) [ "$now" = ok ] && [ -z "$PRE_OK" ] && { mo_repo_dir; mo_shp "$REPO_DIR"; v=$Q; mo_tilde "$REPO_DIR"; mo_stamp
          mo_ledger_add repo "modularOS source code in $TL" "mkdir -p ~/modularOS-kopie && mv $v ~/modularOS-kopie/modularos-$STAMP"; } ;;
    app) [ "$now" = ok ] && [ -z "$PRE_OK" ] && [ -z "$PRE_APP" ] && { mo_repo_dir; mo_shp "$REPO_DIR"; v=$Q; t=""
          mo_app_path && case $APP in "$HOME"/*) t=" --cel ~/Applications";; esac
          mo_ledger_add app "modularOS app" "/bin/bash $v/scripts/odinstaluj.sh$t"; } ;;
    obsidian) [ "$now" = ok ] && [ -z "$PRE_OK" ] && mo_ledger_add obsidian "Obsidian" "brew uninstall --cask obsidian" ;;
    vault) mo_vault_path; [ -n "$VAULT" ] && mo_vault_registered "$VAULT" && [ -z "$PRE_REG" ] && {
          mo_vault_scripts; mo_shp "$VS"; vs=$Q; mo_shp "$VAULT"; v=$Q
          mo_ledger_add vault "Vault added to Obsidian's list (your notes are never deleted)" "/bin/bash $vs/zarejestruj-vault.sh --vault $v --przywroc"; } ;;
    plugin) [ "$now" = ok ] && [ -z "$PRE_OK" ] && { mo_vault_path; mo_vault_scripts; mo_shp "$VS"; vs=$Q; mo_shp "$VAULT"; v=$Q
          mo_ledger_add plugin "modular-context plugin in your vault" "/bin/bash $vs/wtyczka.sh --vault $v --przywroc"; } ;;
    claude-perms) [ "$now" = ok ] && [ -z "$PRE_OK" ] && { mo_vault_path; mo_shp "$VAULT"; v=$Q; mo_stamp
          mo_ledger_add claude-perms "Claude Code permissions in your vault" "mkdir -p ~/modularOS-kopie && mv $v/.claude/settings.json ~/modularOS-kopie/vault-settings-removed-$STAMP.json"; } ;;
  esac
  [ "$LEDGER_ADDED" = true ]
}
mo_gh_git_has() { /usr/bin/grep -qsF 'gh auth git-credential' "$HOME/.gitconfig"; }
mo_node_ok() {
  local v major
  mo_tool node || return 1
  v=$("$MO_TP" --version 2>/dev/null); v=${v#v}; major=${v%%.*}
  case $major in ''|*[!0-9]*) return 1;; esac
  [ "$major" -ge "$MO_MIN_NODE" ]
}

# ───────────────────────── naprawa jednego kroku ─────────────────────────

say_head() { [ "$JSON" = 1 ] && return 0; mo_meta "$1"; mo_get "$1"; printf '▸ %s: %s\n' "$M_TITLE" "$G_DETAIL"; }
mo_dur() { # ms → DUR
  local s=$(( $1 / 1000 ))
  if [ $s -ge 60 ]; then DUR="$((s/60)) min $((s%60)) s"; else DUR="$s s"; fi
}

mo_fix_one() {
  local id=$1 n before t0 i rc=0 code fixer run consent title c fs
  MO_FIX_RC=""
  mo_var "$id"; n=$MO_N
  mo_state "$id"; mo_get "$id"; before=$G_STATE
  mo_meta "$id"; mo_fixer_now "$id"; fixer=$M_FIXER run=$M_RUN consent=$M_CONSENT title=$M_TITLE
  ev_step "$id"; say_head "$id"
  t0=$(mo_now_s)
  # K-6: w trybie run istniejący kod zawsze dostaje git pull --ff-only (ta sama linia aktualizuje)
  if [ "$before" = ok ] && ! { [ "$id" = repo ] && [ -n "${MO_RUN_PULL:-}" ]; }; then
    ev_done "$id" true ok 0 0 false; say "  ✓ Already done."; return 0
  fi
  case $fixer in
    app) if [ "$DRY" = true ]; then say "  · modularOS does this when it opens."; ev_done "$id" true "$before" 0 0 false true; return 0; fi
         mo_err "“${title}” is set up by the modularOS app, not by this tool."; ev_done "$id" false "$before" 0 0 false; return 2 ;;
    none) mo_get "$id"; ev_done "$id" false "$before" 0 0 false; say "  ✗ $G_DETAIL"
          code=${MAC_CODE:-12}; [ "$code" = 0 ] && code=12; return "$code" ;;
  esac
  if [ "$DRY" != true ]; then
    for c in $consent; do
      if ! cs_on "$c"; then mo_consent_meta "$c"; ev_done "$id" false "$before" 0 0 false "" consent
        say "  · Skipped: you have not allowed “${CT_TITLE}” yet."; return 11; fi
    done
    if [ "$before" = blocked ]; then mo_block_code "$id"; ev_done "$id" false "$before" 0 0 false "" deps
      mo_get "$id"; say "  · $G_DETAIL"; return "$BC"; fi
  fi
  if [ "$fixer" = human ] || { [ "$id" = repo ] && [ "$before" = waiting ]; } \
     || { [ "$id" = claude-perms ] && [ -n "${VAULT_BYPASS:-}" ]; }; then
    if [ "$DRY" = true ]; then ev_done "$id" true "$before" 0 0 false true; return 0; fi
    mo_hint "$id" before; ev_wait "$id" "$H_FOR" "$H_HINT"; mo_set "$id" waiting "$G_DETAIL" "$G_ITEMS"
    ev_done "$id" false waiting 0 0 false; say_box "$H_HINT"; return 10
  fi
  mo_plan "$id"
  if [ -n "$PLAN_ERR" ]; then
    mo_err "$PLAN_ERR"
    if [ "$DRY" = true ]; then ev_done "$id" true "$before" 0 0 false true; return 0; fi
    ev_done "$id" false "$before" 0 0 false; return "$PLAN_CODE"
  fi
  if [ "$run" = terminal ] && [ "$DRY" != true ] && ! mo_is_tty; then
    i=0; while [ $i -lt ${#P_SH[@]} ]; do mo_disp "${P_SH[$i]}"; ev_cmd "$id" $((i+1)) "$DSP" "${P_SUDO[$i]}" "${P_WHY[$i]}" true; i=$((i+1)); done
    mo_hint "$id" terminal; ev_wait "$id" "$H_FOR" "$H_HINT"
    ev_done "$id" false "$before" 0 0 false "" terminal; return 10
  fi
  if [ "$DRY" = true ]; then
    i=0; while [ $i -lt ${#P_SH[@]} ]; do mo_run_cmd "$id" $((i+1)) "${P_SH[$i]}" "${P_SUDO[$i]}" "${P_WHY[$i]}" "${P_TTY[$i]}"; i=$((i+1)); done
    ev_done "$id" true "$before" 0 0 false true; return 0
  fi
  mo_ensure_home
  mo_ledger_pre "$id"
  CMD_N=0 MO_STOP="" CLT_WAITING="" i=0
  while [ $i -lt ${#P_SH[@]} ]; do
    if [ "${P_SH[$i]}" = @clt-install ]; then mo_clt_install; rc=$?
    else CMD_N=$((CMD_N+1)); mo_run_cmd "$id" $CMD_N "${P_SH[$i]}" "${P_SUDO[$i]}" "${P_WHY[$i]}" "${P_TTY[$i]}"; rc=$?
    fi
    [ $rc -ne 0 ] && break
    [ -n "$MO_STOP" ] && break
    i=$((i+1))
  done
  # Znacznik pobierania CLT w /tmp sprzątamy także po nieudanej instalacji (po udanym sudo touch).
  if [ $rc -ne 0 ] && [ "$id" = clt ] && [ "${CLT_MODE:-install}" = install ] && [ "$CMD_N" -ge 2 ]; then
    CMD_N=$((CMD_N+1)); mo_run_cmd clt $CMD_N "sudo rm -f $MO_CLT_MARKER" true "Clean up the download request." 0
  fi
  mo_reset_memo
  mo_state "$id"; mo_get "$id"; fs=$G_STATE
  mo_ledger_post "$id" && LG=true || LG=false
  mo_ms "$t0"
  if [ $rc -ne 0 ]; then
    MO_FIX_RC=$rc
    case "$id:$rc" in
      vault:10|plugin:10|vault:22|plugin:22) code=$rc; mo_hint "$id" "$rc"; ev_step "$id"; ev_wait "$id" "$H_FOR" "$H_HINT"; say_box "$H_HINT" ;;
      app:4) # zbuduj.sh: SDK tych narzędzi nie zbuduje aplikacji → człowiek instaluje Xcode albo starsze narzędzia
         code=10; mo_hint app sdk; ev_step "$id"; ev_wait "$id" "$H_FOR" "$H_HINT"; say_box "$H_HINT" ;;
      app:3) # K-4: zbuduj.sh odmawia, bo aplikacja działa → czekamy na człowieka
         if mo_app_running "$HOME/Applications/$MO_APP_BUNDLE" || mo_app_running "$R/Applications/$MO_APP_BUNDLE"; then
           code=10; mo_hint app running; ev_step "$id"; ev_wait "$id" "$H_FOR" "$H_HINT"; say_box "$H_HINT"
         else code=20; ev_step "$id"; fi ;;
      *) code=20; ev_step "$id" ;;
    esac
    ev_done "$id" false "$fs" "$rc" "$MS" "$LG"
    mo_tilde "$SH_HOME/log"; say "  ✗ Failed (exit $rc). The full log is in $TL/."
    return $code
  fi
  if [ "$fs" != ok ]; then
    case $id in claude-login|gh-login) mo_poll "$id" ;; clt) [ -n "$CLT_WAITING" ] && mo_poll clt ;; esac
    mo_get "$id"; fs=$G_STATE
    [ "$fs" = ok ] && { mo_ledger_post "$id" && LG=true; mo_ms "$t0"; }
  fi
  if [ "$fs" = ok ]; then
    ev_step "$id"; ev_done "$id" true ok 0 "$MS" "$LG"; mo_dur "$MS"; say "  ✓ Done ($DUR)."; return 0
  fi
  if { [ "$id" = clt ] && [ -n "$CLT_WAITING" ]; } || [ "$id" = claude-login ] || [ "$id" = gh-login ] \
     || { [ "$id" = claude-perms ] && [ -n "${GLOBAL_BYPASS:-}${VAULT_BYPASS:-}" ]; }; then
    mo_hint "$id" after; mo_set "$id" waiting "$G_DETAIL" "$G_ITEMS"
    ev_step "$id"; ev_wait "$id" "$H_FOR" "$H_HINT"; ev_done "$id" false waiting 0 "$MS" "$LG"; say_box "$H_HINT"; return 10
  fi
  # Świeżo zainstalowane narzędzia Apple, których SDK nie zbuduje aplikacji: droga wyjścia, nie „nie wyszło”.
  if [ "$id" = clt ] && [ "${CLT_MODE:-}" = sdk ]; then
    mo_hint clt before; ev_step "$id"; ev_wait "$id" "$H_FOR" "$H_HINT"; ev_done "$id" false "$fs" 0 "$MS" "$LG"
    say "  ✗ $G_DETAIL"; say_box "$H_HINT"; return 10
  fi
  ev_step "$id"; ev_done "$id" false "$fs" 0 "$MS" "$LG" "" verify
  say "  ✗ The command finished, but the check still says: $G_DETAIL"
  return 21
}

# ───────────────────────── polecenia ─────────────────────────

mo_scope() { # --phase, --only → SCOPE
  local id
  SCOPE=""
  for id in $MO_ALL_STEPS; do
    mo_meta "$id"
    case ${PHASE:-all} in all) ;; *) [ "$M_PHASE" = "$PHASE" ] || continue;; esac
    if [ -n "$ONLY" ]; then case " $ONLY " in *" $id "*) ;; *) continue;; esac; fi
    SCOPE="$SCOPE $id"
  done
}
mo_needs_action() { case $1 in missing|outdated|broken|waiting|blocked) return 0;; esac; return 1; }
say_row() {
  local sym extra=""
  [ "$JSON" = 1 ] && return 0
  mo_meta "$1"; mo_get "$1"; mo_level "$G_STATE"
  case $LV in ok) sym="✓";; warn) sym="•";; fail) sym="✗";; *) sym="·";; esac
  if mo_needs_action "$G_STATE" && [ "$G_STATE" != blocked ]; then
    if [ "$M_MAX" -gt 0 ]; then
      if [ "$M_MIN" = "$M_MAX" ]; then extra=" About $M_MAX min."; else extra=" About ${M_MIN}–${M_MAX} min."; fi
    fi
    case " $M_NEEDS " in *" admin "*) extra="$extra Needs your Mac password.";; esac
    case " $M_NEEDS " in *" browser "*) extra="$extra Opens your browser.";; esac
  fi
  mo_term_text "$G_DETAIL"
  printf '  %s %-32s %s%s\n' "$sym" "$M_TITLE" "$TT" "$extra"
}

mo_cmd_check() {
  local id ex=0
  mo_scope
  ev_start check false
  for id in $SCOPE; do
    mo_state "$id"; ev_step "$id"; say_row "$id"
    mo_get "$id"; mo_needs_action "$G_STATE" && ex=3
    mo_ts; [ -d "$SH_HOME" ] && mo_tsv_put "$SH_HOME/state.tsv" "step:$id" "$G_STATE" "$TS"
  done
  ev_end check $ex
  return $ex
}

mo_say_plan_step() { # id (tekst: polecenia kroku)
  local i
  [ "$JSON" = 1 ] && return 0
  mo_meta "$1"; mo_get "$1"
  printf '  %s\n' "$M_TITLE"
  case $M_FIXER in
    app) printf '    (modularOS does this when it opens)\n'; return;;
    human) mo_hint "$1" before; printf '    (you: %s)\n' "$H_HINT"; return;;
    none) printf '    (%s)\n' "$G_DETAIL"; return;;
  esac
  i=0; while [ $i -lt ${#P_SH[@]} ]; do mo_disp "${P_SH[$i]}"; printf '    $ %s\n' "$DSP"; i=$((i+1)); done
  [ -n "$PLAN_ERR" ] && printf '    (%s)\n' "$PLAN_ERR"
  [ "$1" = app ] && [ "$G_STATE" = ok ] && printf '    (only if the update changes the code the app was built from)\n'
  # Plan zgodny z przebiegiem: kroki, o których rozstrzyga dopiero wcześniejszy krok.
  if [ "$1" = packages ] && [ "$G_STATE" != ok ] && ! mo_tool git; then
    mo_state clt; mo_get clt; [ "$G_STATE" = ok ] || printf "    (Git is skipped if Apple's developer tools bring it)\n"
  fi
  [ "$1" = gh-login ] && [ -z "${PUB_DONE:-}" ] && printf '    (skipped when the code can be downloaded without signing in)\n'
  return 0
}
mo_cmd_plan() {
  local id i
  mo_scope
  mo_tel_notice_json
  ev_start plan true "$TNJ"
  for id in $SCOPE; do
    mo_state "$id"; ev_step "$id"; mo_get "$id"
    mo_needs_action "$G_STATE" || continue
    # krok opcjonalny wchodzi do planu tylko na wyraźne --only
    if mo_opt "$id"; then case " $ONLY " in *" $id "*) ;; *) continue;; esac; fi
    mo_plan "$id"
    i=0; while [ $i -lt ${#P_SH[@]} ]; do mo_disp "${P_SH[$i]}"; ev_cmd "$id" $((i+1)) "$DSP" "${P_SUDO[$i]}" "${P_WHY[$i]}" true; i=$((i+1)); done
    mo_say_plan_step "$id"
  done
  ev_end plan 0
  return 0
}

mo_cmd_fix() {
  local id rc=0
  [ ${#ARGS[@]} -gt 0 ] || { mo_usage_fail "fix needs at least one step id."; return 2; }
  for id in "${ARGS[@]}"; do mo_known_step "$id" || { mo_usage_fail "Unknown step: $id"; return 2; }; done
  [ "$DRY" = true ] || mo_ensure_home
  # --no-telemetry przy instalacji przez agenta (fix --json): wybór zapisany, zanim cokolwiek wyjdzie
  [ "$DRY" != true ] && [ -n "$TEL_TOKEN" ] && [ -n "$TEL_OFF" ] && mo_tel_write_off
  mo_tel_notice_json
  ev_start fix "$DRY" "$TNJ"
  for id in "${ARGS[@]}"; do
    mo_fix_one "$id"; rc=$?
    mo_get "$id"; mo_ts; [ -d "$SH_HOME" ] && mo_tsv_put "$SH_HOME/state.tsv" "step:$id" "$G_STATE" "$TS"
    [ $rc -ne 0 ] && break
  done
  ev_end fix $rc
  return $rc
}

mo_cmd_undo() {
  local id rc=0 n i t0 lt li lw lu s
  [ ${#ARGS[@]} -gt 0 ] || { mo_usage_fail "undo needs at least one step id."; return 2; }
  for id in "${ARGS[@]}"; do mo_known_step "$id" || { mo_usage_fail "Unknown step: $id"; return 2; }; done
  ev_start undo "$DRY"
  for id in "${ARGS[@]}"; do
    U_WHAT=() U_UNDO=() U_LINE=()
    if [ -f "$SH_HOME/ledger.tsv" ]; then
      while IFS=$'\t' read -r lt li lw lu; do
        [ "$li" = "$id" ] || continue
        U_WHAT[${#U_WHAT[@]}]=$lw; U_UNDO[${#U_UNDO[@]}]=$lu; U_LINE[${#U_LINE[@]}]="$lt"$'\t'"$li"$'\t'"$lw"$'\t'"$lu"
      done < "$SH_HOME/ledger.tsv"
    fi
    mo_meta "$id"
    t0=$(mo_now_s)
    if [ ${#U_UNDO[@]} -eq 0 ]; then
      say "Nothing to undo for “${M_TITLE}”: modularOS did not install it."
      mo_state "$id"; mo_get "$id"; ev_done "$id" true "$G_STATE" 0 0 false; continue
    fi
    # K-7: cofnięcie kroków z hasłem bez terminala zachowuje się jak fix kroków terminalowych
    if [ "$DRY" != true ] && { [ "$id" = clt ] || [ "$id" = brew ]; } && ! mo_is_tty; then
      n=0; i=$(( ${#U_UNDO[@]} - 1 ))
      while [ $i -ge 0 ]; do
        n=$((n+1)); case ${U_UNDO[$i]} in sudo\ *) s=true;; *) s=false;; esac
        ev_cmd "$id" $n "${U_UNDO[$i]}" "$s" "Undo: ${U_WHAT[$i]}." true; i=$((i-1))
      done
      mo_hint "$id" undo; ev_wait "$id" "$H_FOR" "$H_HINT"
      mo_state "$id"; mo_get "$id"; ev_done "$id" false "$G_STATE" 0 0 false "" terminal
      mo_err "Undoing “${M_TITLE}” runs in Terminal: modularos-setup undo $id"
      rc=10; break
    fi
    say "▸ Undo: $M_TITLE"
    n=0; i=$(( ${#U_UNDO[@]} - 1 ))
    while [ $i -ge 0 ]; do
      n=$((n+1))
      case ${U_UNDO[$i]} in sudo\ *) s=true;; *) s=false;; esac
      mo_run_cmd "$id" $n "${U_UNDO[$i]}" "$s" "Undo: ${U_WHAT[$i]}." 0; rc=$?
      [ $rc -ne 0 ] && break
      [ "$DRY" = true ] || mo_ledger_drop "${U_LINE[$i]}"
      i=$((i-1))
    done
    mo_reset_memo; mo_state "$id"; mo_get "$id"; mo_ms "$t0"
    if [ $rc -ne 0 ]; then ev_done "$id" false "$G_STATE" "$rc" "$MS" true; rc=20; break; fi
    if [ "$DRY" = true ]; then ev_done "$id" true "$G_STATE" 0 0 false true; else ev_done "$id" true "$G_STATE" 0 "$MS" true; say "  ✓ Undone."; fi
  done
  ev_end undo $rc
  return $rc
}
mo_ledger_drop() { # cały wiersz
  local f="$SH_HOME/ledger.tsv" tmp line
  tmp="$f.tmp.$$"
  ( umask 077; : > "$tmp" )
  while IFS= read -r line; do [ "$line" = "$1" ] || printf '%s\n' "$line" >> "$tmp"; done < "$f"
  /bin/mv -f "$tmp" "$f"
}

mo_cmd_ledger() {
  local lt li lw lu jw ju any=""
  ev_start ledger false
  if [ -f "$SH_HOME/ledger.tsv" ]; then
    while IFS=$'\t' read -r lt li lw lu; do
      [ -n "$li" ] || continue
      any=1
      js "$lw"; jw=$JS; js "$lu"; ju=$JS
      ev_emit "{\"v\":1,\"ev\":\"ledger\",\"ts\":\"$lt\",\"id\":\"$li\",\"what\":$jw,\"undo\":$ju}"
      say "  $lt  $lw"; say "      undo: $lu"
    done < "$SH_HOME/ledger.tsv"
  fi
  [ -n "$any" ] || say "modularOS has not installed anything on this Mac yet."
  say "Your vault and your notes are never deleted by modularOS."
  ev_end ledger 0
  return 0
}

mo_valid_folder() { # ścieżka → MO_VF albo MO_VERR (WP-ENABLER §3.2)
  local p=$1 h r v top
  case $p in "~") p=$HOME;; "~/"*) p="$HOME/${p#\~/}";; esac
  case $p in *$'\t'*|*$'\n'*|*$'\x1f'*) MO_VERR="This folder name has characters modularOS cannot store."; return 1;; esac
  case $p in /*) ;; *) MO_VERR="Use the full path of the folder."; return 1;; esac
  mo_tilde "$p"
  [ -d "$p" ] || { MO_VERR="Folder not found: $TL."; return 1; }
  r=$(cd "$p" 2>/dev/null && pwd -P) || { MO_VERR="Cannot open $TL."; return 1; }
  h=$(cd "$HOME" 2>/dev/null && pwd -P)
  case $r in
    "$h") MO_VERR="Pick a folder inside your home folder, not the home folder itself."; return 1;;
    "$h"/*) ;;
    *) MO_VERR="Pick a folder inside your home folder."; return 1;;
  esac
  top=${r#"$h"/}; top=${top%%/*}
  case $top in
    Library|.*) MO_VERR="This folder is off limits (system settings, keys or app data)."; return 1;;
  esac
  mo_vault_path
  if [ -n "$VAULT" ] && [ -d "$VAULT" ]; then
    v=$(cd "$VAULT" 2>/dev/null && pwd -P)
    case $r in "$v"|"$v"/*) MO_VERR="Pick a folder outside your vault."; return 1;; esac
    case $v in "$r"/*) MO_VERR="This folder contains your vault. Pick a folder inside it instead."; return 1;; esac
  fi
  MO_VF=$r
}
# Kto woła `consent set … on`. Zgodę włącza człowiek w aplikacji; agent (Claude Code, Codex) nie.
# Sygnały agenta: zmienne CLAUDECODE=1 / CLAUDE_CODE_ENTRYPOINT albo proces `claude` / `codex` wśród przodków.
# Wyjątek: bezpośredni rodzic to plik wykonywalny z pakietu aplikacji (Contents/MacOS w moduleONE.app),
# sprawdzany po prawdziwym pliku procesu (lsof, txt), nie po argv[0], które da się podmienić.
# To linia zasad, nie granica bezpieczeństwa: plik zgód leży w katalogu domowym.
mo_caller_sandboxed() {
  # Piaskownica testów: bezpiecznik włączony, a folder stanu (po rozwinięciu dowiązań) leży w /private/tmp.
  [ "${MO_SETUP_SANDBOX_ONLY:-}" = 1 ] || return 1
  local h=$SH_HOME
  [ -d "$h" ] && h=$(cd "$h" 2>/dev/null && pwd -P)
  case $h in */../*|*/..|*/./*|*/.) return 1;; /private/tmp/?*|/tmp/?*) return 0;; esac
  return 1
}
mo_agent_in_chain() {
  [ "${CLAUDECODE:-}" = 1 ] && return 0
  [ -n "${CLAUDE_CODE_ENTRYPOINT:-}" ] && return 0
  local pid=$PPID top="" n=0 line ppid comm
  # w piaskownicy test podaje swój pid: przodkowie testu (np. sesja, z której go uruchomiono) się nie liczą
  if mo_caller_sandboxed; then case ${MO_SETUP_TEST_TOP_PID:-} in ""|*[!0-9]*) ;; *) top=$MO_SETUP_TEST_TOP_PID;; esac; fi
  while [ "$pid" -gt 1 ] 2>/dev/null && [ $n -lt 64 ]; do
    [ -n "$top" ] && [ "$pid" = "$top" ] && break
    line=$(/bin/ps -o ppid=,comm= -p "$pid" 2>/dev/null) || break
    [ -n "$line" ] || break
    line="${line#"${line%%[! ]*}"}"
    ppid=${line%% *} comm=${line#* }
    comm="${comm#"${comm%%[! ]*}"}"
    case ${comm##*/} in claude|codex) return 0;; esac
    case $ppid in ""|*[!0-9]*) break;; esac
    pid=$ppid n=$((n+1))
  done
  return 1
}
mo_parent_is_app() {
  local exe
  exe=$(/usr/sbin/lsof -a -p "$PPID" -d txt -Fn 2>/dev/null | /usr/bin/sed -n 's/^n//p' | /usr/bin/head -1)
  case $exe in */"$MO_APP_BUNDLE"/Contents/MacOS/*/*) return 1;; */"$MO_APP_BUNDLE"/Contents/MacOS/?*) ;; *) return 1;; esac
  [ -f "$exe" ] && [ -x "$exe" ]
}
mo_caller_may_turn_on() {
  # w piaskownicy sprawdzenie działa tylko na jawne życzenie testu (inne próby silnika biegną spod sesji agenta)
  if mo_caller_sandboxed && [ "${MO_SETUP_TEST_CALLER_CHECK:-}" != 1 ]; then return 0; fi
  mo_agent_in_chain || return 0
  mo_parent_is_app
}
mo_cmd_consent() {
  local sub=${ARGS[0]:-} id val scope="" p n=0 src d
  case $sub in
    catalog|list)
      ev_start consent false
      for id in $MO_ALL_CONSENTS; do
        ev_consent "$id" "$sub"
        if [ "$JSON" != 1 ]; then
          mo_consent_meta "$id"
          if [ "$CT_AVAIL" != true ]; then printf '  [-] %-36s %s\n' "$CT_TITLE" "Not available yet."
          elif [ "$sub" = list ] && cs_get "$id"; then [ "$CS_ON" = on ] && printf '  [x] %-36s %s\n' "$CT_TITLE" "$id" || printf '  [ ] %-36s %s\n' "$CT_TITLE" "$id"
          else [ "$CT_DEFAULT" = true ] && printf '  [x] %-36s %s (default)\n' "$CT_TITLE" "$id" || printf '  [ ] %-36s %s (default)\n' "$CT_TITLE" "$id"; fi
        fi
      done
      ev_end consent 0; return 0 ;;
    set)
      id=${ARGS[1]:-} val=${ARGS[2]:-}
      mo_known_consent "$id" || { mo_usage_fail "Unknown consent: $id"; return 2; }
      mo_consent_meta "$id"
      [ "$CT_AVAIL" = true ] || { mo_usage_fail "$CT_TITLE is not available yet."; return 2; }
      case $val in on|off) ;; *) mo_usage_fail "consent set needs on or off."; return 2;; esac
      [ ${#ARGS[@]} -eq 3 ] || { mo_usage_fail "consent set takes: <id> on|off"; return 2; }
      src=${SOURCE:-app}
      case $src in bootstrap|app) ;; *) mo_usage_fail "--source must be bootstrap or app."; return 2;; esac
      # Włączenie zgody spod agenta: odmowa przed jakimkolwiek zapisem. Wyłączenie zmniejsza dostęp, więc wolno każdemu.
      if [ "$val" = on ] && ! mo_caller_may_turn_on; then
        case $id in
          d.*) mo_usage_fail "Turning a data source on is done in the modularOS app." ;;
          *) mo_usage_fail "Turning this on is done in the modularOS app." ;;
        esac
        return 2
      fi
      if [ ${#PATHS[@]} -gt 0 ]; then
        [ "$id" = d.files ] || { mo_usage_fail "--path works only with d.files."; return 2; }
        [ "$val" = on ] || { mo_usage_fail "--path works only with on."; return 2; }
        for p in "${PATHS[@]}"; do
          mo_valid_folder "$p" || { mo_usage_fail "$MO_VERR"; return 2; }
          case "$scope" in "$MO_VF"|"$MO_VF"$'\x1f'*|*$'\x1f'"$MO_VF"|*$'\x1f'"$MO_VF"$'\x1f'*) continue;; esac
          n=$((n+1)); [ $n -le 10 ] || { mo_usage_fail "Pick at most 10 folders."; return 2; }
          scope="$scope${scope:+$'\x1f'}$MO_VF"
        done
      elif [ "$val" = on ] && cs_get "$id"; then
        scope=$CS_SCOPE
      fi
      mo_ensure_home; mo_ts
      mo_tsv_put "$SH_HOME/consents.tsv" "$id" "$val" "$TS" "$src" "${scope:--}"
      if [ "$val" = off ]; then
        case $id in
          d.files) /bin/rm -rf "$SH_HOME/scan/files" "$SH_HOME/scan/files.manifest.tsv" ;;
          d.gmail) /bin/rm -rf "$SH_HOME/scan/gmail" ;;
          d.calendar) /bin/rm -rf "$SH_HOME/scan/calendar" ;;
          d.whatsapp) /bin/rm -rf "$SH_HOME/scan/whatsapp" ;;
        esac
      fi
      ev_start consent false; ev_consent "$id" list; ev_end consent 0
      say "$CT_TITLE: $val"
      return 0 ;;
    *) mo_usage_fail "consent needs catalog, list or set."; return 2 ;;
  esac
}

mo_valid_branch() {
  case $1 in ""|-*|*..*|*/|/*|*.lock|*//*) return 1;; esac
  [[ $1 =~ ^[A-Za-z0-9._/-]+$ ]]
}
mo_cmd_config() {
  local sub=${ARGS[0]:-} key=${ARGS[1]:-} val=${ARGS[2]:-}
  case $key in vault.path|repo|repo.dir|repo.branch) ;; *) mo_usage_fail "config keys: vault.path, repo, repo.dir, repo.branch"; return 2;; esac
  case $sub in
    get) [ ${#ARGS[@]} -eq 2 ] || { mo_usage_fail "config get <key>"; return 2; }
         case $key in repo) mo_repo; printf '%s\n' "$REPO";; repo.dir) mo_repo_dir; printf '%s\n' "$REPO_DIR";; repo.branch) mo_repo_branch; printf '%s\n' "$BRANCH";; *) cfg_get "$key"; printf '%s\n' "$CFG";; esac
         return 0 ;;
    set) [ ${#ARGS[@]} -eq 3 ] || { mo_usage_fail "config set <key> <value>"; return 2; }
         case $val in *$'\t'*|*$'\n'*) mo_usage_fail "The value has characters modularOS cannot store."; return 2;; esac
         case $key in
           repo) case $val in */*/*|/*|*/) mo_usage_fail "repo looks like owner/name."; return 2;; esac
                 [[ $val =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || { mo_usage_fail "repo looks like owner/name."; return 2; } ;;
           repo.branch) mo_valid_branch "$val" || { mo_usage_fail "That is not a branch name."; return 2; } ;;
           *) case $val in "~") val=$HOME;; "~/"*) val="$HOME/${val#\~/}";; esac
              case $val in /*) ;; *) mo_usage_fail "Use a full path."; return 2;; esac
              val=${val%/}
              case $val in ""|"$HOME") mo_usage_fail "Pick a folder inside your home folder."; return 2;; esac
              case $val in "$HOME/.claude"|"$HOME/.claude/"*|"$HOME/.modular-context"|"$HOME/.modular-context/"*|"$HOME/Library/Application Support/obsidian"*) mo_usage_fail "This folder is off limits."; return 2;; esac ;;
         esac
         mo_ensure_home; cfg_set "$key" "$val"; return 0 ;;
    *) mo_usage_fail "config needs get or set."; return 2 ;;
  esac
}

# ───────────────────────── kanał aktualizacji ─────────────────────────
# Skąd aktualizator aplikacji (scripts/aktualizuj.sh) bierze nowe wersje: config update.repo i update.branch.
# Bez nich: repo instalatora (config repo, inaczej domyślne repo aplikacji) i gałąź main, jak dotąd.
# Polecenie tylko zapisuje albo czyta konfigurację: niczego nie pobiera, nie buduje i nie podmienia.
mo_valid_channel_repo() {
  case ${1#*/} in .|..) return 1;; esac
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]]
}
mo_cmd_channel() {
  local sub=${ARGS[0]:-get} r b base back
  [ "$JSON" = 1 ] && { mo_usage_fail "channel prints text for people; it has no --json."; return 2; }
  mo_repo; base=$REPO; [ -n "$base" ] || base="the app's default repository"
  back="modularos-setup channel reset"
  if mo_self_abs; then mo_shp "$SELF_ABS"; back="bash $Q channel reset"; fi
  case $sub in
    get) [ ${#ARGS[@]} -le 1 ] || { mo_usage_fail "channel get takes no other words."; return 2; }
         cfg_get update.repo; r=$CFG; cfg_get update.branch; b=$CFG
         if [ -z "$r" ] && [ -z "$b" ]; then
           say "Updates come from $base, branch main (the default)."
         else
           say "Updates come from ${r:-$base}, branch ${b:-main}."
           say "To go back to $base, branch main: $back"
         fi
         return 0 ;;
    set) [ ${#ARGS[@]} -ge 2 ] && [ ${#ARGS[@]} -le 3 ] || { mo_usage_fail "channel set <owner/name> [<branch>]"; return 2; }
         r=${ARGS[1]} b=${ARGS[2]:-main}
         mo_valid_channel_repo "$r" || { mo_usage_fail "The repository looks like owner/name."; return 2; }
         mo_valid_branch "$b" || { mo_usage_fail "That is not a branch name."; return 2; }
         if [ "$DRY" = true ]; then say "Dry run: updates would come from $r, branch $b. Nothing was changed."; return 0; fi
         mo_ensure_home; cfg_set update.repo "$r"; cfg_set update.branch "$b"
         say "Updates now come from $r, branch $b."
         say "Nothing was downloaded. modularOS uses this the next time it checks for updates."
         say "If this Mac's modularOS was built from a different history, the updater treats it as a development build and replaces nothing."
         say "To go back to $base, branch main: $back"
         return 0 ;;
    reset) [ ${#ARGS[@]} -eq 1 ] || { mo_usage_fail "channel reset takes no other words."; return 2; }
         if [ "$DRY" = true ]; then say "Dry run: updates would come from $base, branch main. Nothing was changed."; return 0; fi
         mo_ensure_home; cfg_set update.repo; cfg_set update.branch
         say "Updates come from $base, branch main (the default). Nothing was downloaded."
         return 0 ;;
    *) mo_usage_fail "channel needs get, set or reset."; return 2 ;;
  esac
}

# ───────────────────────── budowniczy vaulta i skan (K-2) ─────────────────────────
# Identyfikatory builder, scan-files i scan-whatsapp nie są krokami listy kontrolnej: nie ma ich w check ani plan.
# Nic z tego nie trafia do rejestru, bo nic nie jest instalowane.

mo_cmd_builder() {
  local sub=${ARGS[0]:-} v vs b t0 rc=0 n=0 scan code
  case $sub in prepare|stop) ;; *) mo_usage_fail "builder needs prepare or stop."; return 2;; esac
  [ ${#ARGS[@]} -eq 1 ] || { mo_usage_fail "builder $sub takes no other words."; return 2; }
  ev_start builder "$DRY"
  t0=$(mo_now_s)
  mo_state vault; mo_get vault
  if [ "$G_STATE" != ok ]; then
    ev_done builder false "$G_STATE" 0 0 false "" deps
    say "Your vault is not ready yet: $G_DETAIL"; ev_end builder 12; return 12
  fi
  mo_vault_path; mo_vault_scripts; mo_shp "$VAULT"; v=$Q; mo_shp "$VS"; vs=$Q
  b="$VAULT/_claude/budowniczy"
  mo_self_abs && export MO_SETUP_BIN="$SELF_ABS"
  if [ "$sub" = stop ]; then
    mo_run_cmd builder 1 "mkdir -p $v/_claude/budowniczy/stan && touch $v/_claude/budowniczy/stan/STOP" false "Ask the vault builder to stop after its current batch." 0; rc=$?
    if [ $rc -ne 0 ]; then ev_done builder false ok "$rc" 0 false; ev_end builder 20; return 20; fi
    if [ "$DRY" = true ]; then ev_done builder true ok 0 0 false true
    else ev_done builder true ok 0 0 false; say "  ✓ The builder stops after its current batch."; fi
    ev_end builder 0; return 0
  fi
  [ "$DRY" = true ] || mo_ensure_home
  mo_shp "$SH_HOME/scan"; scan=$Q
  if [ ! -f "$b/plan.json" ]; then
    n=$((n+1)); mo_run_cmd builder $n "/bin/bash $vs/zaloz-vault.sh --cel $v --tryb istniejacy" false "Add the vault builder's instructions to your vault. Nothing in it is overwritten." 0; rc=$?
  fi
  if [ $rc -eq 0 ]; then
    n=$((n+1)); mo_run_cmd builder $n "/bin/bash $vs/zgody-do-vaulta.sh --vault $v" false "Write your consents into the vault (_claude/zgody.md)." 0; rc=$?
  fi
  if [ $rc -eq 0 ] && cs_on d.files; then
    mo_run_cmd scan-files 1 "/bin/bash $vs/skan/inwentarz-plikow.sh --vault $v --out $scan" false "List the files in the folders you picked: names, sizes and dates, no contents." 0; rc=$?
    mo_ms "$t0"
    if [ $rc -ne 0 ]; then ev_done scan-files false broken "$rc" "$MS" false
    elif [ "$DRY" = true ]; then ev_done scan-files true ok 0 0 false true
    else ev_done scan-files true ok 0 "$MS" false; fi
  fi
  if [ $rc -eq 0 ] && [ -e "$b/stan/STOP" ]; then
    n=$((n+1)); mo_run_cmd builder $n "rm -f $v/_claude/budowniczy/stan/STOP" false "Clear the earlier stop request." 0; rc=$?
  fi
  mo_ms "$t0"
  if [ $rc -ne 0 ]; then
    case $rc in 11|12|22) code=$rc;; *) code=20;; esac
    ev_done builder false broken "$rc" "$MS" false
    mo_tilde "$SH_HOME/log"; say "  ✗ Failed (exit $rc). The full log is in $TL/."
    ev_end builder $code; return $code
  fi
  if [ "$DRY" = true ]; then ev_done builder true ok 0 0 false true; say "Dry run: nothing was changed."
  else ev_done builder true ok 0 "$MS" false; say "  ✓ The vault builder is ready."; fi
  ev_end builder 0
  return 0
}

mo_scan_python() { # → SPY (Python dla skanu; nigdy /usr/bin/python3 bez narzędzi Apple)
  SPY=""
  if [ -n "${MO_PYTHON:-}" ] && [ -x "$MO_PYTHON" ]; then SPY=$MO_PYTHON; return 0; fi
  mo_tool python3 || return 1
  SPY=$MO_TP
}
mo_scan_hint="Turn on Full Disk Access for modularOS in System Settings, Privacy & Security. Then open modularOS again."
mo_cmd_scan() {
  local src=${ARGS[0]:-} ex out errf rc=0 code st name last count grp jn days=${DAYS:-30} sh disp c q n=0 t0
  [ "$src" = whatsapp ] || { mo_usage_fail "scan works with: whatsapp"; return 2; }
  [ ${#ARGS[@]} -eq 1 ] || { mo_usage_fail "scan whatsapp takes --list or --chat <name>."; return 2; }
  if [ -n "$LIST" ] && [ ${#CHATS[@]} -gt 0 ]; then mo_usage_fail "Use --list or --chat, not both."; return 2; fi
  if [ -z "$LIST" ] && [ ${#CHATS[@]} -eq 0 ]; then mo_usage_fail "scan whatsapp needs --list or --chat <name>."; return 2; fi
  case $days in ''|*[!0-9]*) mo_usage_fail "--days must be a whole number from 1 to 365."; return 2;; esac
  { [ "$days" -ge 1 ] && [ "$days" -le 365 ]; } || { mo_usage_fail "--days must be a whole number from 1 to 365."; return 2; }
  for c in ${CHATS[@]+"${CHATS[@]}"}; do
    case $c in ""|*$'\t'*|*$'\n'*) mo_usage_fail "A chat name is empty or has characters modularOS cannot pass on."; return 2;; esac
  done
  ev_start scan "$DRY"
  t0=$(mo_now_s)
  if ! cs_on d.whatsapp; then
    ev_done scan-whatsapp false off 0 0 false "" consent
    say "  · Skipped: you have not allowed “WhatsApp” yet."; ev_end scan 11; return 11
  fi
  if ! mo_scan_python; then
    ev_done scan-whatsapp false blocked 0 0 false "" deps
    say "  · Python is not installed yet. Run the setup step “Python, Node, Git and helpers” first."; ev_end scan 12; return 12
  fi
  mo_vault_scripts; ex="$VS/skan/whatsapp_extract.py"
  if [ ! -f "$ex" ]; then
    mo_err "The WhatsApp reader is missing next to this tool."; ev_done scan-whatsapp false broken 0 0 false; ev_end scan 1; return 1
  fi
  mo_self_abs && export MO_SETUP_BIN="$SELF_ABS"
  mo_vault_path
  out="$SH_HOME/scan/whatsapp"
  mo_shp "$SPY"; sh=$Q; mo_shp "$ex"; sh="$sh -I $Q"
  if [ -n "$LIST" ]; then
    disp="$sh --list"
    ev_cmd scan-whatsapp 1 "$disp" false "List your WhatsApp chats: names, dates and counts, no messages." "$DRY"
  else
    mo_shp "$out"; disp="$sh --out $Q"
    for c in "${CHATS[@]}"; do mo_shq "$c"; disp="$disp --chats $Q"; n=$((n+1)); done
    disp="$disp --days $days"
    [ -n "$VAULT" ] && { mo_shp "$VAULT"; disp="$disp --vault $Q"; }
    ev_cmd scan-whatsapp 1 "$disp" false "Copy the chats you picked from WhatsApp into a private extract on this Mac." "$DRY"
  fi
  if [ "$DRY" = true ]; then say "    \$ $disp"; ev_done scan-whatsapp true unknown 0 0 false true; ev_end scan 0; return 0; fi
  mo_ensure_home
  # Nazwy rozmów nie trafiają do logu silnika: log ma tylko liczbę rozmów i kod wyjścia.
  if [ -n "$LIST" ]; then mo_log scan-whatsapp "\$ whatsapp_extract.py --list"
  else mo_log scan-whatsapp "\$ whatsapp_extract.py --out ~/.modular-context/setup/scan/whatsapp --chats [$n chats] --days $days"; fi
  errf="$SH_TMP/scan-whatsapp.err.$$"
  ( umask 077; : > "$errf" )
  if [ -n "$LIST" ]; then
    out=$("$SPY" -I "$ex" --list 2>"$errf" </dev/null); rc=$?
  else
    set -- --out "$out"
    for c in "${CHATS[@]}"; do set -- "$@" --chats "$c"; done
    set -- "$@" --days "$days"
    [ -n "$VAULT" ] && set -- "$@" --vault "$VAULT"
    out=$("$SPY" -I "$ex" "$@" 2>"$errf" </dev/null); rc=$?
  fi
  mo_log scan-whatsapp "exit $rc"
  mo_ms "$t0"
  if [ $rc -eq 0 ]; then
    if [ -n "$LIST" ]; then
      while IFS=$'\t' read -r name last count grp; do
        case $name in ""|"#"*) continue;; esac
        case $count in ''|*[!0-9]*) count=0;; esac
        jesc "$name"; jn=$J; jesc "$last"
        ev_emit "{\"v\":1,\"ev\":\"chat\",\"name\":\"$jn\",\"last\":\"$J\",\"count\":$count}"
        say "  $name  ($count messages, last $last)"
      done < <(printf '%s\n' "$out")
    else
      while IFS= read -r q; do [ -n "$q" ] && { ev_out scan-whatsapp stdout "$q"; say "    $q"; }; done < <(printf '%s\n' "$out")
      while IFS= read -r q; do [ -n "$q" ] && { ev_out scan-whatsapp stderr "$q"; say "    $q"; }; done < "$errf"
    fi
    /bin/rm -f "$errf"
    ev_done scan-whatsapp true ok 0 "$MS" false; ev_end scan 0; return 0
  fi
  case $rc in
    10) st=waiting code=10; ev_wait scan-whatsapp settings "$mo_scan_hint"; say_box "$mo_scan_hint" ;;
    11) st=off code=11; say "  · The consent “WhatsApp” is off, so WhatsApp was not read." ;;
    12) st=missing code=12; say "  · WhatsApp Desktop is not on this Mac, or it is not linked to your phone yet." ;;
    22) st=missing code=22; say "  · None of the chosen chats exist in WhatsApp on this Mac." ;;
    *) st=broken code=20; say "  ✗ The WhatsApp reader failed (exit $rc)." ;;
  esac
  /bin/rm -f "$errf"
  ev_done scan-whatsapp false "$st" "$rc" "$MS" false
  ev_end scan $code
  return $code
}

# ───────────────────────── raporty instalatora ─────────────────────────
# Token i host projektu stoją w nagłówku start.sh (MO_TEL_TOKEN, MO_TEL_HOST, równe telemetry/config.json).
# Pusty albo niepoprawny token = zero połączeń i zero plików: bez informacji, bez klawisza t, bez identyfikatora.
# Kanał (MO_TEL_CHANNEL w nagłówku): stable i candidate wysyłają; dev (kod roboczy) wyłącznie z niepustą zmienną
# MO_TELEMETRY_DEV_TOKEN; każda inna wartość albo brak kanału działa jak pusty token.
# Silnik uruchomiony osobno (aplikacja, polecenia z repo) tokenu nie ma: MO_SETUP_AS_START, MO_TEL_TOKEN, MO_TEL_HOST
# i MO_TEL_CHANNEL liczą się tylko jako zwykłe zmienne powłoki ustawione przez nagłówek, nigdy odziedziczone ze
# środowiska (tam są eksportowane, więc warunek zawodzi w stronę braku raportów). Silnik z pobranego kodu dostaje token
# i wiersze tego przebiegu w zmiennych MO_SETUP_TEL_* (tylko razem z MO_SETUP_REEXEC) i przyjmuje token wyłącznie
# wtedy, gdy telemetry/config.json pobranego kodu niesie ten sam token i host. Kanału nie sprawdza ponownie: zmienne
# przejścia ustawia wyłącznie pierwszy proces, a ten ustawia je tylko po przyjęciu tokenu (także kanału).
# Kolejność wyłączników: plik blokady, zmienne środowiska, --no-telemetry i klawisz t, „wyłączone” w pliku stanu.
# Plik blokady i plik stanu mogą się zmienić w trakcie przebiegu (aplikacja, dockd telemetry off, człowiek), więc
# sprawdza się je ponownie przed każdym działaniem: zapisem wyboru po planie, wysyłką i dopisaniem do kolejki.
# Pliki w katalogu raportów czyta się tylko wtedy, gdy są zwykłymi plikami, i tylko do limitu: potok nazwany pod znaną
# nazwą zawiesiłby proces, a duży plik czytałby się w całości. Wysyłka nie czyta ~/.curlrc (curl -q pierwszym
# argumentem), więc konfiguracja curla nie dokłada do żądania nagłówków, loginu ani treści.
# Nic nie jest zapisywane ani wysyłane przed przyjęciem planu. Wiersze przebiegu żyją w pamięci (nie w pliku,
# który mógłby dopisać ktoś inny); na końcu wychodzi jedna paczka przez curl, a gdy się nie uda, wiersze trafiają
# do outbox.jsonl dla usługi. Wychodzą wyłącznie nazwy zdarzeń i wartości ze schematu: nazwa kroku, stan, przedział
# czasu, klasa kodu wyjścia, wersje. Nigdy ścieżki, katalog roboczy ani wyjście polecenia.

MO_TEL_NOTICE_VERSION=1
MO_TEL_SCHEMA_VERSION=8
MO_TEL_DOC="https://github.com/klemensgc/modular-os/blob/main/TELEMETRY.md"
MO_TEL_S1="modularOS sends usage and error reports to its authors: which features are used, what failed, and version numbers, tied to a random installation ID."
MO_TEL_S2="It never sends your prompts, your code, file names, paths, or the names of your machines and networks."
MO_TEL_TURN_OFF="Turn it off now with --no-telemetry, or later in Settings › About."
MO_TEL_LATER="You can turn them on later in Settings › About."
MO_TEL_UUID='^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
# Jeden wiersz kolejki: tylko znaki, które niesie schemat (bez ukośnika, spacji, @, ~ i cudzysłowu w wartości).
# Kształt to pierwsze sito; drugie (mo_tel_row_ok) przepuszcza wyłącznie zdarzenia i właściwości ze schematu.
MO_TEL_ROW_RE='^\{"v":1,"src":"installer","event":"[a-z_]+","timestamp":"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z","properties":\{[A-Za-z0-9_":,.$-]+\}\}$'

mo_tel_trim_lc() { TLC=$(printf '%s' "$1" | /usr/bin/tr 'A-Z' 'a-z' | /usr/bin/sed 's/^[[:space:]]*//; s/[[:space:]]*$//'); }
# Zmienna, która wyłącza raporty → TEL_ENV. MO_TELEMETRY: 0 false off no disabled; dwie pozostałe: każda wartość
# poza pustą, 0 i false. Żadna wartość niczego nie włącza.
mo_tel_env_off() {
  local n
  TEL_ENV=""
  mo_tel_trim_lc "${MO_TELEMETRY:-}"
  case $TLC in 0|false|off|no|disabled) TEL_ENV=MO_TELEMETRY; return 0;; esac
  for n in MODULAROS_TELEMETRY_DISABLED DO_NOT_TRACK; do
    mo_tel_trim_lc "${!n:-}"
    case $TLC in ""|0|false) ;; *) TEL_ENV=$n; return 0;; esac
  done
  return 1
}
# Token i host z telemetry/config.json repo, w którym leży ten silnik → TRT, TRH (puste, gdy pliku nie ma).
mo_tel_repo_cfg() {
  local f c
  TRT="" TRH=""
  case $MO_SELF in */enabler/bin/modularos-setup) ;; *) return 0;; esac
  f="${MO_SELF%/enabler/bin/modularos-setup}/telemetry/config.json"
  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  c=$(/usr/bin/head -c 4096 "$f" 2>/dev/null)
  TRT=$(printf '%s\n' "$c" | /usr/bin/sed -n 's/^[[:space:]]*"projectToken"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_]*\)".*/\1/p' | /usr/bin/head -1)
  TRH=$(printf '%s\n' "$c" | /usr/bin/sed -n 's/^[[:space:]]*"host"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9:\/.-]*\)".*/\1/p' | /usr/bin/head -1)
}
# Nagłówek start.sh ustawia MO_SETUP_AS_START, MO_TEL_TOKEN, MO_TEL_HOST i MO_TEL_CHANNEL jako zwykłe zmienne
# powłoki (declare --). Zmienna z -x przyszła ze środowiska (albo została wyeksportowana) i nie jest nagłówkiem.
mo_tel_from_header() {
  local n
  for n in MO_SETUP_AS_START MO_TEL_TOKEN MO_TEL_HOST MO_TEL_CHANNEL; do
    [[ $(declare -p "$n" 2>/dev/null) == "declare -- "* ]] || return 1
  done
  return 0
}
# Kanał z nagłówka: stable i candidate wysyłają; dev tylko z niepustą MO_TELEMETRY_DEV_TOKEN; reszta nie.
mo_tel_channel_ok() {
  case $MO_TEL_CHANNEL in
    stable|candidate) return 0 ;;
    dev) mo_tel_trim_lc "${MO_TELEMETRY_DEV_TOKEN:-}"; [ -n "$TLC" ] ;;
    *) return 1 ;;
  esac
}
# Stan „wyłączone” w pliku stanu: tylko zwykły plik, tylko pierwsze 4 KB.
mo_tel_state_off() {
  local f="$TEL_DIR/state.json" s re='"enabled"[[:space:]]*:[[:space:]]*false'
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  s=$(/usr/bin/head -c 4096 "$f" 2>/dev/null)
  [[ $s =~ $re ]]
}
mo_tel_init() {
  local tok="" host="" e_tok=${MO_SETUP_TEL_TOKEN:-} e_host=${MO_SETUP_TEL_HOST:-} e_run=${MO_SETUP_TEL_RUN:-}
  local e_rows=${MO_SETUP_TEL_ROWS:-} e_ok=${MO_SETUP_TEL_OK:-} e_failed=${MO_SETUP_TEL_FAILED:-} e_t0=${MO_SETUP_TEL_T0:-}
  # Zmienne przejścia służą tylko temu procesowi: kroki, instalatory i narzędzia uruchamiane dalej ich nie dostają.
  unset MO_SETUP_TEL_TOKEN MO_SETUP_TEL_HOST MO_SETUP_TEL_RUN MO_SETUP_TEL_ROWS MO_SETUP_TEL_OK MO_SETUP_TEL_FAILED MO_SETUP_TEL_T0
  TEL_TOKEN="" TEL_HOST="" TEL_OFF="" TEL_ENV="" TEL_CHOICE="" TEL_RUN="" TEL_ROWS="" TEL_OK=0 TEL_FAILED=0 TEL_LAST=""
  TEL_T0=0 TEL_DONE="" TEL_SENT="" TEL_ID=""
  TEL_DIR="$HOME/.modular-context/telemetry"
  if [ -n "${MO_SETUP_REEXEC:-}" ]; then
    # Silnik z pobranego kodu przyjmuje token tylko wtedy, gdy ten kod niesie go sam (telemetry/config.json obok):
    # pusty token w repo = zero połączeń, cokolwiek stoi w środowisku.
    mo_tel_repo_cfg
    [ "$e_tok" = "$TRT" ] && [ "$e_host" = "$TRH" ] && tok=$TRT host=$TRH
  elif mo_tel_from_header && mo_tel_channel_ok; then tok=$MO_TEL_TOKEN host=$MO_TEL_HOST; fi
  [[ $tok =~ ^phc_[A-Za-z0-9]{20,80}$ ]] && [[ $host =~ ^https://[A-Za-z0-9.-]+$ ]] || return 0
  TEL_TOKEN=$tok TEL_HOST=$host
  if [ -e "$TEL_DIR/disabled" ] || [ -L "$TEL_DIR/disabled" ]; then TEL_OFF=file
  elif mo_tel_env_off; then TEL_OFF=env
  elif [ -n "$NO_TEL" ]; then TEL_OFF=flag
  elif mo_tel_state_off; then TEL_OFF=earlier
  fi
  # Silnik z pobranego kodu: plan przyjęty w pierwszym procesie, raporty tego przebiegu trwają dalej.
  # Liczniki tylko w zakresie liczby kroków (0–20, bez zer wiodących), sekunda startu najwyżej 12 cyfr; wiersze
  # zawsze kończą się nową linią, żeby następny wiersz nie skleił się z ostatnim.
  if [ -n "${MO_SETUP_REEXEC:-}" ] && [ "$e_run" = 1 ] && [ -z "$TEL_OFF" ] && mo_tel_read_id; then
    TEL_RUN=1 TEL_ROWS=$e_rows
    [ -n "$TEL_ROWS" ] && [ "${TEL_ROWS: -1}" != $'\n' ] && TEL_ROWS="$TEL_ROWS"$'\n'
    [[ $e_ok =~ ^([0-9]|1[0-9]|20)$ ]] && TEL_OK=$e_ok
    [[ $e_failed =~ ^([0-9]|1[0-9]|20)$ ]] && TEL_FAILED=$e_failed
    [[ $e_t0 =~ ^[1-9][0-9]{0,11}$ ]] && TEL_T0=$e_t0
  fi
  return 0
}
# Informacja w nagłówku przebiegu (tylko z tokenem).
mo_tel_say_notice() {
  case $TEL_OFF in
    "") say "$MO_TEL_S1 $MO_TEL_S2"; say "What we collect: $MO_TEL_DOC"; say "$MO_TEL_TURN_OFF"; return 0 ;;
    flag) say "Usage and error reports are off (--no-telemetry). $MO_TEL_LATER" ;;
    env) say "Usage and error reports are off ($TEL_ENV is set in your shell)." ;;
    file) say "Usage and error reports are off (turned off by a file on this Mac)." ;;
    earlier) say "Usage and error reports are off on this Mac. $MO_TEL_LATER" ;;
  esac
  say "What we collect: $MO_TEL_DOC"
}
# Pole notice dla wyjścia --json (plan, fix) → TNJ; agent ma je pokazać człowiekowi.
mo_tel_notice_json() {
  local jt ju jo
  TNJ=""
  [ -n "$TEL_TOKEN" ] && [ -z "$TEL_OFF" ] || return 0
  js "$MO_TEL_S1 $MO_TEL_S2"; jt=$JS; js "$MO_TEL_DOC"; ju=$JS; js "$MO_TEL_TURN_OFF"; jo=$JS
  TNJ=",\"notice\":{\"text\":$jt,\"url\":$ju,\"turn_off\":$jo,\"must_show\":true}"
}
mo_tel_dir() {
  ( umask 077; /bin/mkdir -p "$TEL_DIR" ) 2>/dev/null || return 1
  [ -d "$TEL_DIR" ] && [ ! -L "$TEL_DIR" ] || return 1
  /bin/chmod 700 "$TEL_DIR" 2>/dev/null
  return 0
}
mo_tel_put() { # plik treść (zapis przez plik tymczasowy, 0600)
  local f="$TEL_DIR/$1" tmp="$TEL_DIR/.$1.$$"
  [ -L "$f" ] && return 1
  /bin/rm -f "$tmp"
  ( umask 077; printf '%s\n' "$2" > "$tmp" ) 2>/dev/null && /bin/mv -f "$tmp" "$f" 2>/dev/null && return 0
  /bin/rm -f "$tmp"; return 1
}
mo_tel_read_id() {
  local v=""
  TEL_ID=""
  [ -d "$TEL_DIR" ] && [ ! -L "$TEL_DIR" ] || return 1
  [ -f "$TEL_DIR/install-id" ] && [ ! -L "$TEL_DIR/install-id" ] || return 1
  v=$(/usr/bin/head -c 64 "$TEL_DIR/install-id" 2>/dev/null | /usr/bin/tr -d '\n')
  [[ $v =~ $MO_TEL_UUID ]] || return 1
  TEL_ID=$v
}
# Identyfikator instalacji: losowy UUID v4, bez związku ze sprzętem i kontem. Istniejący zostaje.
mo_tel_new_id() {
  local h v
  mo_tel_read_id && return 0
  h=$(/usr/bin/od -An -N16 -tx1 /dev/urandom 2>/dev/null | /usr/bin/tr -d ' \n')
  [[ $h =~ ^[0-9a-f]{32}$ ]] || return 1
  case ${h:16:1} in [0-3]) v=8;; [4-7]) v=9;; [89ab]) v=a;; *) v=b;; esac
  TEL_ID="${h:0:8}-${h:8:4}-4${h:13:3}-$v${h:17:3}-${h:20:12}"
  mo_tel_put install-id "$TEL_ID" || { TEL_ID=""; return 1; }
}
# Wyłącznik zapisany w pliku w tej chwili (plik blokady, także jako dowiązanie; „wyłączone” w pliku stanu) → TEL_OFF_NOW.
mo_tel_off_now() {
  TEL_OFF_NOW=""
  if [ -e "$TEL_DIR/disabled" ] || [ -L "$TEL_DIR/disabled" ]; then TEL_OFF_NOW=file
  elif mo_tel_state_off; then TEL_OFF_NOW=earlier; fi
  [ -n "$TEL_OFF_NOW" ]
}
mo_tel_state() { # true|false
  mo_tel_put state.json "{\"enabled\":$1,\"noticeShown\":\"installer\",\"noticeVersion\":$MO_TEL_NOTICE_VERSION}"
}
# Wyłączenie czyści kolejkę z oczekujących zdarzeń automatycznych: w skrzynce (outbox.jsonl) i w plikach przejętych
# przez usługę (outbox.*.claim, outbox.spool.jsonl) zostają tylko wiersze zgłoszeń wysłanych przez człowieka (klasa K
# schematu; wiersz z taką nazwą zdarzenia zostaje, resztę i tak odrzuci usługa przy zamkniętej bramce). Plik jest
# najpierw przenoszony pod nazwę tymczasową (dopisania w tym czasie trafiają do nowego pliku), potem zgłoszenia wracają
# dopisaniem. Tylko zwykłe pliki: dowiązanie i potok zostają nietknięte, katalog raportów jako dowiązanie = nic.
MO_TEL_K_EVENTS='feedback_submitted|survey sent'
mo_tel_purge() {
  local f t
  [ -L "$TEL_DIR" ] && return 0
  for f in "$TEL_DIR"/outbox.jsonl "$TEL_DIR"/outbox.spool.jsonl "$TEL_DIR"/outbox.*.claim; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    t="$TEL_DIR/.purge.$$"
    /bin/mv -f "$f" "$t" 2>/dev/null || continue
    ( umask 077; /usr/bin/grep -aE "\"event\":\"($MO_TEL_K_EVENTS)\"" "$t" >> "$f" ) 2>/dev/null
    [ -s "$f" ] || /bin/rm -f "$f"
    /bin/rm -f "$t"
  done
  return 0
}
# Wybór „wyłączone” zapisany na stałe: --no-telemetry i t także plikiem blokady, zmienna samym stanem. Każde
# wyłączenie (także wcześniejsze: plik blokady, stan) czyści kolejkę.
mo_tel_write_off() {
  mo_ts
  mo_tel_purge
  case $TEL_OFF:$TEL_CHOICE in
    flag:*|:off) mo_tel_dir || return 0; mo_tel_state false
                 [ -e "$TEL_DIR/disabled" ] || [ -L "$TEL_DIR/disabled" ] || ( umask 077; : > "$TEL_DIR/disabled" ) 2>/dev/null ;;
    env:*) mo_tel_dir || return 0; mo_tel_state false ;;
    *) return 0 ;;
  esac
  mo_ensure_home; mo_tsv_put "$SH_HOME/consents.tsv" s.telemetry off "$TS" bootstrap -
}
# Po przyjęciu planu: zapis wyboru; przy włączonych raportach identyfikator i pierwsze wiersze przebiegu.
mo_tel_commit() { # resumed (true|false)
  local s c props=""
  [ -n "$TEL_TOKEN" ] && [ "$DRY" != true ] || return 0
  # wyłączone w czasie, gdy plan czekał na Enter: jak wyłączone przed przebiegiem (stan nie jest nadpisywany)
  [ -z "$TEL_OFF" ] && [ "$TEL_CHOICE" != off ] && mo_tel_off_now && TEL_OFF=$TEL_OFF_NOW
  if [ -n "$TEL_OFF" ] || [ "$TEL_CHOICE" = off ]; then mo_tel_write_off; return 0; fi
  mo_tel_dir && mo_tel_new_id && mo_tel_state true || return 0
  mo_ts; mo_ensure_home; mo_tsv_put "$SH_HOME/consents.tsv" s.telemetry on "$TS" bootstrap -
  TEL_RUN=1 TEL_T0=$(mo_now_s)
  mo_tel_row telemetry_notice_shown "\"source\":\"installer\",\"notice_version\":$MO_TEL_NOTICE_VERSION"
  mo_tel_row install_started "\"phase\":\"bootstrap\",\"engine_version\":\"$MO_ENGINE_VERSION\",\"resumed\":$1"
  for s in $MO_ALL_CONSENTS; do
    c=${s//./_}
    if cs_on "$s"; then props="$props${props:+,}\"$c\":true"; else props="$props${props:+,}\"$c\":false"; fi
  done
  mo_tel_row install_consents_recorded "$props"
}
mo_tel_row() { # zdarzenie właściwości (JSON bez nawiasów)
  [ -n "$TEL_RUN" ] && [ -z "$TEL_DONE" ] || return 0
  mo_ts
  TEL_ROWS="$TEL_ROWS{\"v\":1,\"src\":\"installer\",\"event\":\"$1\",\"timestamp\":\"$TS\",\"properties\":{$2}}"$'\n'
}
# Właściwość zdarzenia instalatora: nazwa i kształt wartości wyłącznie ze schematu (zdarzenie właściwość wartość).
mo_tel_prop_ok() {
  local b='^(true|false)$' d='^"(lt_100ms|lt_1s|lt_5s|lt_30s|lt_2m|lt_10m|gte_10m)"$' s="^\"(${MO_ALL_STEPS// /|})\"$"
  case $1:$2 in
    telemetry_notice_shown:source) [ "$3" = '"installer"' ] ;;
    telemetry_notice_shown:notice_version) [[ $3 =~ ^[1-9][0-9]?$ ]] ;;
    install_started:phase) [[ $3 =~ ^\"(bootstrap|app)\"$ ]] ;;
    install_started:engine_version) [ ${#3} -le 26 ] && [[ $3 =~ ^\"[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?(-(alpha|beta|rc)\.[0-9]{1,4})?\"$ ]] ;;
    install_started:resumed) [[ $3 =~ $b ]] ;;
    install_consents_recorded:t_admin|install_consents_recorded:t_app|install_consents_recorded:t_claude|\
    install_consents_recorded:t_obsidian|install_consents_recorded:t_tools|install_consents_recorded:d_calendar|\
    install_consents_recorded:d_files|install_consents_recorded:d_gmail|install_consents_recorded:d_imessage|\
    install_consents_recorded:d_notes|install_consents_recorded:d_slack|install_consents_recorded:d_telegram|\
    install_consents_recorded:d_whatsapp) [[ $3 =~ $b ]] ;;
    install_step_finished:step|install_finished:last_step) [[ $3 =~ $s ]] ;;
    install_step_finished:state) [[ $3 =~ ^\"(ok|failed|skipped|already)\"$ ]] ;;
    install_step_finished:duration|install_finished:duration) [[ $3 =~ $d ]] ;;
    install_step_finished:exit_class) [[ $3 =~ ^\"(EACCES|ETIMEDOUT|ENOENT|ECANCELED|other)\"$ ]] ;;
    install_step_finished:attempt) [[ $3 =~ ^[1-9]$ ]] ;;
    install_finished:result) [[ $3 =~ ^\"(ok|failed|aborted)\"$ ]] ;;
    install_finished:steps_ok|install_finished:steps_failed) [[ $3 =~ ^([0-9]|1[0-9]|20)$ ]] ;;
    *) return 1 ;;
  esac
}
# Wiersz kolejki instalatora: kształt (MO_TEL_ROW_RE), potem każda właściwość osobno (wartości nie mają przecinków).
mo_tel_row_ok() {
  local ev props kv rest
  [[ $1 =~ $MO_TEL_ROW_RE ]] || return 1
  ev=${1#*\"event\":\"}; ev=${ev%%\"*}
  props=${1#*\"properties\":\{}; props=${props%\}\}}
  rest=$props
  while [ -n "$rest" ]; do
    kv=${rest%%,*}
    if [ "$kv" = "$rest" ]; then rest=""; else rest=${rest#*,}; [ -n "$rest" ] || return 1; fi
    [[ $kv =~ ^\"([a-z_]+)\":(.+)$ ]] || return 1
    mo_tel_prop_ok "$ev" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" || return 1
  done
  return 0
}
mo_tel_dur() { # sekunda startu → TD (przedział czasu ze schematu)
  local s=0
  [ -n "${MO_SETUP_NOW:-}" ] || s=$(( $(/bin/date +%s) - $1 ))
  if [ $s -lt 1 ]; then TD=lt_1s; elif [ $s -lt 5 ]; then TD=lt_5s; elif [ $s -lt 30 ]; then TD=lt_30s
  elif [ $s -lt 120 ]; then TD=lt_2m; elif [ $s -lt 600 ]; then TD=lt_10m; else TD=gte_10m; fi
}
# Kod wyjścia → klasa błędu z listy usługi (wszystko inne: other).
mo_tel_exit_class() {
  case $1 in 13|126) TEC=EACCES;; 124) TEC=ETIMEDOUT;; 127) TEC=ENOENT;; 30|130|143) TEC=ECANCELED;; *) TEC=other;; esac
}
mo_tel_step() { # id ok|failed|skipped|already start próba [kod]
  local a=$4 p
  [ -n "$TEL_RUN" ] || return 0
  mo_known_step "$1" || return 0
  case $a in ''|*[!0-9]*|0) a=1;; esac; [ "$a" -gt 9 ] && a=9
  mo_tel_dur "$3"
  p="\"step\":\"$1\",\"state\":\"$2\",\"duration\":\"$TD\",\"attempt\":$a"
  if [ "$2" = failed ]; then mo_tel_exit_class "${5:-}"; p="$p,\"exit_class\":\"$TEC\""; TEL_FAILED=$((TEL_FAILED+1)); TEL_LAST=$1
  elif [ "$2" = ok ]; then TEL_OK=$((TEL_OK+1)); TEL_LAST=$1; fi
  mo_tel_row install_step_finished "$p"
}
# Wiersze nieodesłane: do kolejki usługi (zwykły plik, dopisanie), chyba że raporty wyłączono w czasie wysyłki.
mo_tel_keep() {
  local f="$TEL_DIR/outbox.jsonl"
  if mo_tel_off_now; then mo_tel_purge; return 0; fi
  [ -n "$1" ] && mo_tel_dir || return 0
  [ -L "$f" ] && return 0
  { [ ! -e "$f" ] || [ -f "$f" ]; } || return 0
  ( umask 077; printf '%s' "$1" >> "$f" ) 2>/dev/null
  return 0
}
# Koniec przebiegu: jedna paczka przez curl (5 s), wynik bez znaczenia dla instalacji. → TEL_SENT
mo_tel_finish() { # ok | failed | aborted
  local p body="" rows="" row os arch common code pre='{"v":1,"src":"installer",' pat='"properties":{' rep
  [ -n "$TEL_RUN" ] && [ -z "$TEL_DONE" ] || return 0
  mo_tel_dur "$TEL_T0"
  p="\"result\":\"$1\",\"steps_ok\":$TEL_OK,\"steps_failed\":$TEL_FAILED,\"duration\":\"$TD\""
  [ -n "$TEL_LAST" ] && p="$p,\"last_step\":\"$TEL_LAST\""
  mo_tel_row install_finished "$p"
  TEL_DONE=1
  # wyłączone w trakcie przebiegu: nic nie wychodzi i nic nie trafia do kolejki, a kolejka jest czyszczona
  if mo_tel_off_now; then mo_tel_purge; return 0; fi
  os=$(sysrun sw_vers -productVersion 2>/dev/null); [[ $os =~ ^[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?$ ]] || os=""
  arch=$(sysrun uname -m 2>/dev/null); case $arch in arm64|x86_64) ;; *) arch="";; esac
  common="\"schema_version\":$MO_TEL_SCHEMA_VERSION,\"component\":\"installer\",\"sample_rate\":1,\"\$process_person_profile\":false,\"\$geoip_disable\":true"
  [ -n "$os" ] && common="$common,\"os_version\":\"$os\""
  [ -n "$arch" ] && common="$common,\"arch\":\"$arch\""
  rep="$pat$common,"
  while IFS= read -r row; do
    mo_tel_row_ok "$row" || continue
    rows="$rows$row"$'\n'
    row=${row#"$pre"}
    row=${row/"$pat"/$rep}
    row="{\"distinct_id\":\"$TEL_ID\",$row"
    body="$body${body:+,}$row"
  done <<EOF
$TEL_ROWS
EOF
  [ -n "$body" ] && [[ $TEL_ID =~ $MO_TEL_UUID ]] || return 0
  code=$(printf '%s' "{\"api_key\":\"$TEL_TOKEN\",\"batch\":[$body]}" | sysrun curl -q -s -o /dev/null -w '%{http_code}' \
    --proto =https --max-time 5 -X POST -H 'Content-Type: application/json' --data-binary @- "$TEL_HOST/batch/" 2>/dev/null)
  case $code in 2[0-9][0-9]) TEL_SENT=1 ;; *) mo_tel_keep "$rows" ;; esac
  return 0
}
mo_tel_say_sent() { [ -n "$TEL_SENT" ] && say "  This problem was reported (no paths, no command output)."; return 0; }
# Instalacja przerwana przed pobraniem kodu: gdzie leży identyfikator (folder można usunąć).
mo_tel_say_id_dir() {
  [ -n "$TEL_RUN" ] || return 0
  mo_repo_dir; [ -d "$REPO_DIR/.git" ] && return 0
  say "The random installation ID for reports is in ~/.modular-context/telemetry/. You can delete that folder."
}

# ───────────────────────── instalator startowy (run) ─────────────────────────

mo_cleanup() { [ -n "${MO_KEEP_PID:-}" ] && kill "$MO_KEEP_PID" 2>/dev/null; MO_KEEP_PID=""; }
# Krok wyłączony przez człowieka albo zablokowany (także pośrednio) przez taki krok → OFF_ID.
mo_off_root() {
  local d
  mo_get "$1"
  mo_nn "$1" && return 1   # niepotrzebny (Claude Code przy Codexie), a nie wyłączony przez człowieka
  if [ "$G_STATE" = off ]; then
    mo_dep_satisfied "$1" off && return 1   # „off”, bo niepotrzebne (kod publiczny), a nie wyłączone przez człowieka
    OFF_ID=$1; return 0
  fi
  [ "$G_STATE" = blocked ] || return 1
  mo_meta "$1"
  for d in $M_DEPS; do mo_state "$d"; mo_off_root "$d" && return 0; done
  return 1
}
mo_say_skipped() { # lista kroków pominiętych w planie (tekst dla człowieka)
  local id t
  [ -n "$1" ] || return 0
  for id in $1; do
    mo_off_root "$id"; mo_meta "$OFF_ID"; t=$M_TITLE; mo_meta "$id"
    if [ "$OFF_ID" = "$id" ]; then say "  $M_TITLE"; say "    (skipped: you turned this off)"
    else say "  $M_TITLE"; say "    (skipped: it needs $t, which you turned off)"; fi
  done
}
# curl … | bash: skrypt przychodzi na standardowe wejście, więc odpowiedzi czytamy z terminala (/dev/tty).
# Bash czyta skrypt z rury znak po znaku i przed wywołaniem mo_main przeczytał już wszystko poza znacznikiem
# końca; resztę wyczytujemy, żeby curl nie dostał zerwanej rury, potem wejściem staje się terminal. mo_main
# zawsze kończy się exit, więc bash nie wraca już do czytania skryptu. W piaskownicy zamiast /dev/tty
# wyłącznie MO_SETUP_TTY_DEV (testy), żeby test nie czekał na prawdziwy terminal.
mo_stdin_from_tty() {
  local dev=/dev/tty
  [ -t 0 ] && return 0
  if [ -n "$R" ]; then dev=${MO_SETUP_TTY_DEV:-}; [ -n "$dev" ] || return 1; fi
  ( : < "$dev" ) 2>/dev/null || return 1
  /bin/cat > /dev/null
  exec 0< "$dev"
  MO_FROM_PIPE=1
  [ -n "$R" ] && export MO_SETUP_ASSUME_TTY=1   # w piaskownicy plik z odpowiedziami gra rolę terminala
  return 0
}
mo_cmd_run() {
  local id rc any_admin="" pending="" skipped="" optional="" s tries ex t done_t="" opened="" net_tries=0 resumed=false t0
  [ "${PHASE:-bootstrap}" = bootstrap ] || { mo_usage_fail "run works only with --phase bootstrap."; return 2; }
  [ "$JSON" = 1 ] && { mo_usage_fail "run is for people; use check, plan and fix with --json."; return 2; }
  PHASE=bootstrap MO_IN_RUN=1
  if [ "$DRY" != true ] && ! mo_is_tty; then
    mo_err "modularOS setup asks you questions, so it needs a Terminal window."
    if [ -n "${MO_START_URL:-}" ]; then printf 'Paste this line into Terminal:\n  /bin/bash -c "$(curl -fsSL %s)"\n' "$MO_START_URL" >&2
    else printf 'Run it like this instead:\n  bash ~/Downloads/start.sh\n' >&2; fi
    return 2
  fi
  # zbuduj.sh wywołany przez silnik nie drukuje własnego zakończenia (jedno podsumowanie, niżej)
  export MO_ZBUDUJ_CICHO=1
  [ -f "$SH_HOME/consents.tsv" ] && resumed=true
  mo_repo
  if [ -n "$REPO" ] && [ "$DRY" != true ]; then cfg_get repo; [ -n "$CFG" ] || { mo_ensure_home; cfg_set repo "$REPO"; }; fi
  # Przejście na silnik z pobranego kodu (MO_SETUP_REEXEC): plan już pokazany i przyjęty — bez nagłówka, bez
  # drugiej listy „Checking this Mac…” i bez drugiego planu; kroki liczone jak zwykle.
  local quiet=${MO_SETUP_REEXEC:-}
  [ -z "$quiet" ] && {
  say "modularOS setup $MO_ENGINE_VERSION"
  say "This gets your Mac ready for modularOS: Apple's developer tools, Homebrew, the modularOS code and the app. Claude Code is added only if no coding agent is on this Mac."
  if [ -n "$TEL_TOKEN" ]; then
    say "Every command is shown before it runs and written to a log on this Mac."
    mo_tel_say_notice
  else
    say "Every command is shown before it runs and written to a log on this Mac. This installer sends no reports."
  fi
  say "You can stop with Ctrl-C at any time and run the same line again; finished steps are skipped."
  }
  MO_RUN_PULL=""
  while :; do
    [ -z "$quiet" ] && { say ""; say "Checking this Mac…"; }
    mo_scope
    pending="" skipped="" optional="" MO_RUN_PULL=""
    for id in $SCOPE; do
      mo_state "$id"; [ -z "$quiet" ] && say_row "$id"
      if [ "$id" = mac ] && [ -z "$quiet" ]; then mo_get mac; [ "$G_STATE" = ok ] && { mo_notch; say_notch; }; fi
      if mo_off_root "$id"; then skipped="$skipped $id"
      else
        mo_get "$id"
        if mo_needs_action "$G_STATE" && mo_opt "$id"; then optional="$optional $id"
        elif mo_needs_action "$G_STATE"; then pending="$pending $id"
        # istniejący kod zawsze dostaje aktualizację, a aplikacja przebudowę, jeśli aktualizacja ją zmieni
        elif [ "$id" = repo ] && [ "$G_STATE" = ok ] && [ -z "${MO_SETUP_REEXEC:-}" ]; then pending="$pending repo"; MO_RUN_PULL=1
        elif [ "$id" = app ] && [ "$G_STATE" = ok ] && [ -n "$MO_RUN_PULL" ]; then pending="$pending app"
        fi
      fi
    done
    mo_get mac
    [ "$G_STATE" = ok ] && break
    # Mac nie może przyjąć modularOS: diagnoza, droga wyjścia, nic nie zmienione
    ex=${MAC_CODE:-12}; [ "$ex" = 0 ] && ex=12
    mo_mac_way
    say ""; say "$G_DETAIL"; [ -n "$WAY" ] && say "$WAY"
    say "Nothing was changed on this Mac."
    # sieć: Enter ponawia sprawdzenie w miejscu, bez ponownego wklejania linii (Ctrl-C albo koniec wejścia kończy)
    # najwyżej 5 ponowień w jednym przebiegu; potem zwykłe zakończenie z kodem sieci
    if [ "${MAC_WHY:-}" = network ] && [ "$DRY" != true ] && [ "${net_tries:=0}" -lt 5 ]; then
      net_tries=$((net_tries+1))
      printf 'Press Enter to try again, or Ctrl-C to stop. '
      if read -r s; then mo_var mac; eval "SDONE_$MO_N="; mo_reset_memo; continue; fi
      say ""
    fi
    return $ex
  done
  # Narzędzia Apple są, ale ich SDK nie zbuduje aplikacji: diagnoza i droga wyjścia przed planem, nic nie zmienione.
  mo_get clt
  if [ "$G_STATE" = broken ] && [ "${CLT_MODE:-}" = sdk ]; then
    mo_sdk_way
    say ""
    say "Apple's developer tools on this Mac can't build modularOS: their macOS ${SDK_DEFAULT:-27} SDK needs the full Xcode, and no macOS 26 SDK is installed."
    say "$SDK_WAY, then paste the same line again."
    say "Nothing was changed on this Mac."
    return 10
  fi
  if [ -n "$pending" ] && [ -z "$quiet" ]; then
    say ""; say "This is what will run:"
    for id in $pending; do mo_plan "$id"; mo_say_plan_step "$id"; mo_meta "$id"; case " $M_NEEDS " in *" admin "*) any_admin=1;; esac; done
    mo_say_skipped "$skipped"
    say ""
    [ -n "$any_admin" ] && say "macOS asks for your Mac password. Nothing shows while you type, that is normal."
  fi
  # Obsidian i vault nie należą do pierwszego przebiegu; droga do nich zostaje w aplikacji
  [ -n "$quiet" ] || cs_effective t.obsidian || say "Not part of this setup: Obsidian and a vault. You can add them later in modularOS: menu bar › Set Up…"
  mo_state claude; local no_claude=""; mo_nn claude && no_claude=1
  [ -n "$quiet" ] || [ -z "$no_claude" ] || say "Not part of this setup: Claude Code. Glauka, notes and advisors need it. You can add it later in modularOS: menu bar › Set Up…"
  if [ -z "$quiet" ]; then
    for id in $optional; do
      mo_get "$id"; mo_meta "$id"
      case $G_STATE in outdated) t="updating $M_TITLE";; *) t="repairing $M_TITLE";; esac
      say "Not part of this setup: $t. Glauka, notes and advisors need it. You can do it later in modularOS: menu bar › Set Up…"
    done
  fi
  if [ -n "$pending" ]; then
    if [ "$DRY" = true ]; then say "Dry run: nothing was changed."; return 0; fi
    if [ -z "${MO_SETUP_ACCEPTED:-}" ]; then
      if [ -n "$TEL_TOKEN" ] && [ -z "$TEL_OFF" ]; then
        # Raporty: klawisz t przed przyjęciem planu; nic nie jest zapisane ani wysłane przed Enterem.
        printf '[Enter] continue · [t] turn reports off '
        read -r s || { say ""; say "Stopped. Nothing was changed on this Mac."; return 30; }
        case $(printf '%s' "$s" | /usr/bin/tr -d '[:space:]') in
          t|T) TEL_CHOICE=off; say "Reports are off. $MO_TEL_LATER"
               printf '[Enter] continue '
               read -r s || { say ""; say "Stopped. Nothing was changed on this Mac."; return 30; } ;;
        esac
      elif [ -n "$TEL_TOKEN" ]; then
        printf '[Enter] continue '
        read -r s || { say ""; say "Stopped. Nothing was changed on this Mac."; return 30; }
      else
        printf 'Press Enter to start, or Ctrl-C to stop. '
        read -r s || { say ""; say "Stopped. Nothing was changed on this Mac."; return 30; }
      fi
    fi
    mo_ensure_home; mo_ts
    # zapisujemy tylko zgody, o które nikt jeszcze nie pytał; świadome „off” zostaje
    for s in t.tools t.admin t.claude t.app; do
      [ "$s" = t.claude ] && mo_claude_optional && continue   # przy Codexie Claude Code jest opcjonalny
      cs_get "$s" || mo_tsv_put "$SH_HOME/consents.tsv" "$s" on "$TS" bootstrap -; done
    [ -n "${MO_SETUP_ACCEPTED:-}" ] || mo_tel_commit "$resumed"
    trap 'mo_cleanup' EXIT
    trap 'mo_cleanup; mo_tel_finish aborted; say ""; say "Stopped. Run the same line again to continue; finished steps are skipped."; mo_tel_say_id_dir; exit 30' INT TERM
    if [ -n "$any_admin" ]; then
      say "\$ sudo -v"
      sysrun sudo -v || { mo_tel_finish failed; say "The password was not accepted. Nothing was changed on this Mac. Run the same line again."; mo_tel_say_id_dir; return 13; }
      ( while kill -0 $$ 2>/dev/null; do sysrun sudo -n true 2>/dev/null; /bin/sleep 50; done ) </dev/null >/dev/null 2>&1 &
      MO_KEEP_PID=$!
    fi
  elif [ "$DRY" = true ]; then
    say "Dry run: nothing was changed."; return 0
  else
    # nic do zrobienia: wybór „wyłączone” (opcja, zmienna) i tak zostaje zapisany; włączone raporty bez planu nie ruszają
    { [ -n "$TEL_OFF" ] && [ -z "${MO_SETUP_ACCEPTED:-}" ]; } && mo_tel_commit "$resumed"
  fi
  if [ -n "$TEL_RUN" ] && [ -z "${MO_SETUP_REEXEC:-}" ]; then
    for id in $skipped; do mo_tel_step "$id" skipped 0 1; done
  fi
  # wyłącznie kroki z pokazanego planu
  for id in $pending; do
    mo_reset_memo; mo_state "$id"; mo_get "$id"
    if [ "$G_STATE" = ok ] && ! { [ "$id" = repo ] && [ -n "$MO_RUN_PULL" ]; }; then mo_tel_step "$id" already 0 1; continue; fi
    [ "$G_STATE" = off ] && mo_dep_satisfied "$id" off && { mo_tel_step "$id" skipped 0 1; continue; }   # logowanie do GitHuba niepotrzebne (kod publiczny)
    tries=0 t0=$(mo_now_s)
    while :; do
      mo_fix_one "$id"; rc=$?
      [ $rc -eq 10 ] || break
      # krok czeka na człowieka: w terminalu pytamy i ponawiamy (najwyżej 3 razy)
      tries=$((tries+1))
      if [ $tries -gt 3 ] || [ "${MO_SETUP_WAIT:-}" = 0 ]; then break; fi
      printf 'Press Enter when you are done, or Ctrl-C to stop. '
      read -r s || break
      mo_reset_memo
    done
    if [ $rc -ne 0 ]; then
      mo_tel_step "$id" failed "$t0" $((tries+1)) "${MO_FIX_RC:-$rc}"
      mo_tel_finish failed; mo_tel_say_sent
      mo_meta "$id"; mo_tilde "$SH_HOME/log"
      say ""; say "Setup stopped at “${M_TITLE}”. The full log is in $TL/."
      say "Run the same line again to continue; finished steps are skipped."
      mo_tel_say_id_dir
      mo_cleanup
      return $rc
    fi
    mo_tel_step "$id" ok "$t0" $((tries+1))
    mo_meta "$id"; case ", $done_t, " in *", $M_TITLE, "*) ;; *) done_t="$done_t${done_t:+, }$M_TITLE";; esac
    [ "$id" = repo ] && MO_RUN_PULL=""
    if [ "$id" = repo ] && [ -z "${MO_SETUP_REEXEC:-}" ]; then
      mo_repo_dir
      if [ -f "$REPO_DIR/enabler/bin/modularos-setup" ] && [ "$REPO_DIR/enabler/bin/modularos-setup" != "$MO_SELF" ]; then
        say "Continuing with the setup tool from the downloaded code…"
        mo_cleanup
        MO_SETUP_REEXEC=1 MO_SETUP_ACCEPTED=1 MO_SETUP_DONE_TITLES=$done_t \
          MO_SETUP_TEL_TOKEN=$TEL_TOKEN MO_SETUP_TEL_HOST=$TEL_HOST MO_SETUP_TEL_RUN=$TEL_RUN MO_SETUP_TEL_ROWS=$TEL_ROWS \
          MO_SETUP_TEL_OK=$TEL_OK MO_SETUP_TEL_FAILED=$TEL_FAILED MO_SETUP_TEL_T0=$TEL_T0 \
          exec /bin/bash "$REPO_DIR/enabler/bin/modularos-setup" run --phase bootstrap
      fi
    fi
  done
  mo_cleanup
  [ -n "${MO_SETUP_DONE_TITLES:-}" ] && done_t="$MO_SETUP_DONE_TITLES${done_t:+, }$done_t"
  # Jedno zakończenie: co się stało, co dalej, co nietknięte, jak cofnąć i zaktualizować.
  say ""
  if mo_app_path; then
    say "\$ open $(mo_tilde "$APP"; printf '%s' "$TL")"
    mo_open_app "$APP" && opened=1
  fi
  if [ -n "$skipped" ]; then
    t=""; for id in $skipped; do mo_meta "$id"; t="$t${t:+, }$M_TITLE"; done
    say "This Mac is ready, apart from the skipped steps."
    say "Skipped, because you turned them off: $t."
  elif [ -n "$opened" ]; then
    say "modularOS is open. Look at the top of your screen."
  else
    say "This Mac is ready."
  fi
  if [ -n "$opened" ]; then
    say "Next: modularOS shows “Connect your agents”. One click, and your agents appear at the notch."
    if [ -n "$no_claude" ]; then say "After that, Set Up offers more. Glauka and advisors need Claude Code; every step can be skipped."
    else say "After that, Set Up offers Glauka, your advisors and more. Every step can be skipped."; fi
    say "You can add them later in modularOS: menu bar › Set Up…"
  fi
  if [ -n "$done_t" ]; then say "Installed or updated: $done_t."; else say "Nothing to install: everything was already in place."; fi
  say "Left untouched: your Claude Code and Codex settings. modularOS shows its changes and asks before it adds its hooks."
  mo_repo_dir; mo_tilde "$REPO_DIR"
  say "What was installed and how to undo it: $TL/enabler/bin/modularos-setup ledger"
  [ -f "$REPO_DIR/start.sh" ] && say "To update later, run: bash $TL/start.sh"
  mo_tel_finish ok
  return 0
}

# ───────────────────────── wejście ─────────────────────────

mo_usage() {
  cat <<'EOF'
modularos-setup: gets this Mac ready for modularOS.

  modularos-setup check   [--json] [--phase bootstrap|app|all] [--only id,id]
  modularos-setup plan    [--json] [--phase …] [--only …] [--no-telemetry]
  modularos-setup fix <id>… [--json] [--dry-run] [--events <file>] [--no-telemetry]
  modularos-setup run     [--phase bootstrap] [--dry-run] [--no-telemetry]
  modularos-setup undo <id>… [--json] [--dry-run]
  modularos-setup ledger  [--json]
  modularos-setup consent catalog|list [--json]
  modularos-setup consent set <id> on|off [--path <folder>]… [--source bootstrap|app]
  modularos-setup config get|set vault.path|repo|repo.dir|repo.branch [<value>]
  modularos-setup channel [get] | set <owner/name> [<branch>] | reset   (where app updates come from)
  modularos-setup builder prepare [--json] [--dry-run]
  modularos-setup builder stop [--json]
  modularos-setup scan whatsapp --list [--json] [--dry-run]
  modularos-setup scan whatsapp --chat <name> [--chat <name>]… [--days <n>] [--json] [--dry-run]
  modularos-setup version
EOF
}
mo_usage_fail() {
  mo_err "$1"
  if [ "$JSON" = 1 ] && [ -z "${MO_STARTED:-}" ]; then ev_start "${CMD:-none}" "$DRY"; ev_end "${CMD:-none}" 2; fi
  MO_USAGE_DONE=1
  return 2
}
mo_parse() {
  CMD=${1:-}
  [ $# -gt 0 ] && shift
  while [ $# -gt 0 ]; do
    case $1 in
      --json) JSON=1 ;;
      --dry-run) DRY=true ;;
      --no-telemetry) NO_TEL=1 ;;
      --phase) [ $# -ge 2 ] || { PARSE_ERR="--phase needs a value."; return 2; }; PHASE=$2; shift ;;
      --only) [ $# -ge 2 ] || { PARSE_ERR="--only needs step ids."; return 2; }; ONLY=${2//,/ }; shift ;;
      --events) [ $# -ge 2 ] || { PARSE_ERR="--events needs a file."; return 2; }; EVENTS=$2; shift ;;
      --path) [ $# -ge 2 ] || { PARSE_ERR="--path needs a folder."; return 2; }; PATHS[${#PATHS[@]}]=$2; shift ;;
      --source) [ $# -ge 2 ] || { PARSE_ERR="--source needs a value."; return 2; }; SOURCE=$2; shift ;;
      --list) LIST=1 ;;
      --chat) [ $# -ge 2 ] || { PARSE_ERR="--chat needs a chat name."; return 2; }; CHATS[${#CHATS[@]}]=$2; shift ;;
      --days) [ $# -ge 2 ] || { PARSE_ERR="--days needs a number."; return 2; }; DAYS=$2; shift ;;
      -h|--help) CMD=help ;;
      --*) PARSE_ERR="Unknown option: $1"; return 2 ;;
      *) ARGS[${#ARGS[@]}]=$1 ;;
    esac
    shift
  done
  return 0
}

mo_main() {
  # Bezpiecznik piaskownicy: przed czymkolwiek innym (WP-ENABLER §0).
  if [ "${MO_SETUP_SANDBOX_ONLY:-}" = 1 ]; then
    case "${MO_SETUP_ROOT:-}" in
      */../*|*/..|*/./*|*/.) echo "modularos-setup: sandbox only (MO_SETUP_SANDBOX_ONLY=1) and MO_SETUP_ROOT has . or .. in it. Nothing was run." >&2; exit 2 ;;
      /private/tmp/?*|/tmp/?*) ;;
      *) echo "modularos-setup: sandbox only (MO_SETUP_SANDBOX_ONLY=1) and MO_SETUP_ROOT is not a sandbox folder. Nothing was run." >&2; exit 2 ;;
    esac
    case "${HOME:-}" in
      */../*|*/..|*/./*|*/.) echo "modularos-setup: sandbox only (MO_SETUP_SANDBOX_ONLY=1) and HOME has . or .. in it. Nothing was run." >&2; exit 2 ;;
      /private/tmp/?*|/tmp/?*) ;;
      *) echo "modularos-setup: sandbox only (MO_SETUP_SANDBOX_ONLY=1) and HOME is not a sandbox folder. Nothing was run." >&2; exit 2 ;;
    esac
  fi
  case "${MO_SETUP_MODE:-}" in
    ""|app) ;;
    *) echo "modularos-setup: MO_SETUP_MODE must be app or unset. Nothing was run." >&2; exit 2 ;;
  esac
  if [ -n "${MO_SETUP_MODE:-}" ] && [ -n "${MO_SETUP_AS_START:-}" ]; then
    echo "modularos-setup: MO_SETUP_MODE=app is for the app, not for start.sh. Nothing was run." >&2; exit 2
  fi
  if [ -n "${MO_SETUP_AS_START:-}" ]; then
    case "${1:-}" in ""|-*) set -- run --phase bootstrap "$@" ;; esac
  fi
  mo_init_env
  # start.sh podany na wejście bash (curl … | bash): pytania czytamy z terminala, nie z rury
  if [ -n "${MO_SETUP_AS_START:-}" ] && [ "${1:-}" = run ]; then mo_stdin_from_tty; fi
  PARSE_ERR=""
  mo_parse "$@"
  if [ -n "$PARSE_ERR" ]; then mo_usage_fail "$PARSE_ERR"; exit 2; fi
  mo_tel_init
  local euid=$EUID
  [ -n "$R" ] && [ -n "${MO_SETUP_TEST_EUID:-}" ] && euid=$MO_SETUP_TEST_EUID
  if [ "$euid" = 0 ]; then mo_usage_fail "Do not run this as root (no sudo in front). It asks for your password itself when needed."; exit 2; fi
  case ${PHASE:-all} in bootstrap|app|all) ;; *) mo_usage_fail "--phase must be bootstrap, app or all."; exit 2;; esac
  local id
  for id in $ONLY; do mo_known_step "$id" || { mo_usage_fail "Unknown step: $id"; exit 2; }; done
  if [ -n "$EVENTS" ]; then
    case $EVENTS in /*) ;; *) EVENTS="$PWD/$EVENTS";; esac
    ( umask 077; : >> "$EVENTS" ) 2>/dev/null || { mo_usage_fail "Cannot write the events file."; exit 2; }
  fi
  local rc=0
  case $CMD in
    check) mo_cmd_check; rc=$? ;;
    plan) mo_cmd_plan; rc=$? ;;
    fix) mo_cmd_fix; rc=$? ;;
    run) mo_cmd_run; rc=$? ;;
    undo) mo_cmd_undo; rc=$? ;;
    ledger) mo_cmd_ledger; rc=$? ;;
    consent) mo_cmd_consent; rc=$? ;;
    config) mo_cmd_config; rc=$? ;;
    channel) mo_cmd_channel; rc=$? ;;
    builder) mo_cmd_builder; rc=$? ;;
    scan) mo_cmd_scan; rc=$? ;;
    version) printf 'modularos-setup %s\n' "$MO_ENGINE_VERSION"; rc=0 ;;
    help) mo_usage; rc=0 ;;
    "") mo_usage >&2; rc=2 ;;
    *) mo_usage_fail "Unknown command: $CMD"; rc=2 ;;
  esac
  exit $rc
}

mo_main "$@"
# ----- END modularos-setup -----
