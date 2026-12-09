# Wspólne funkcje testów enabler/ (dołączane przez test-setup.sh i test-start.sh).
# Każdy test dostaje świeżą piaskownicę w /private/tmp/mo-enabler-e1/ (albo w MO_ENABLER_TEST_BASE, też w
# /private/tmp): sztuczny korzeń (root/),
# sztuczny katalog domowy (home/), stan atrap (stan/) i dziennik wywołań atrap (calls.log).
# Silnik zawsze startuje przez env -i, więc nic z prawdziwego środowiska (MO_REPO, PATH, HOME) nie przecieka.

export MO_SETUP_SANDBOX_ONLY=1
T_HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ENABLER=$(cd "$T_HERE/.." && pwd)
ENGINE="$ENABLER/bin/modularos-setup"
ATR="$T_HERE/atrapy"
ZLOTE="$T_HERE/zlote"
T_BASE="${MO_ENABLER_TEST_BASE:-/private/tmp/mo-enabler-e1}/run.$$"
case "$T_BASE" in /private/tmp/?*) ;; *) echo "MO_ENABLER_TEST_BASE musi leżeć w /private/tmp" >&2; exit 2;; esac
NOW="2026-11-15T12:00:00Z"
PASS=0 FAIL=0 T_NAME=""
XENV=()

t_begin() { T_NAME=$1; printf '— %s\n' "$1"; }
ok() { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /' | head -20; return 0; }
check() { local d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "oczekiwano: $3
jest:       $2"; fi; }
has() { if printf '%s' "$2" | grep -qF -- "$3"; then ok "$1"; else bad "$1" "brak: $3
w: $(printf '%s' "$2" | head -c 600)"; fi; }
hasnt() { if printf '%s' "$2" | grep -qF -- "$3"; then bad "$1" "niepotrzebnie jest: $3"; else ok "$1"; fi; }

# ── piaskownica ──
sb_new() {
  SB="$T_BASE/$1"
  mkdir -p "$SB/root/usr/bin" "$SB/root/usr/sbin" "$SB/home" "$SB/stan"
  : > "$SB/calls.log"
  local s
  for s in uname sw_vers id df curl xcode-select sudo git python3 security codesign open pgrep; do cp "$ATR/$s" "$SB/root/usr/bin/$s"; done
  cp "$ATR/softwareupdate" "$SB/root/usr/sbin/softwareupdate"
  cp "$ATR/osascript" "$SB/root/usr/bin/osascript"; cp "$ATR/system_profiler" "$SB/root/usr/sbin/system_profiler"
  XENV=() STUBDIR=$ATR
}
st() { if [ $# -gt 1 ]; then printf '%s' "$2" > "$SB/stan/$1"; else : > "$SB/stan/$1"; fi; }
unst() { local f="$SB/stan/$1"; [ -e "$f" ] && rm -f -- "$f"; return 0; }
sb_clt() { mkdir -p "$SB/root/Library/Developer/CommandLineTools/usr/bin"; cp "$ATR/git" "$ATR/python3" "$SB/root/Library/Developer/CommandLineTools/usr/bin/"; }
sb_brew() { mkdir -p "$SB/root/opt/homebrew/bin"; cp "$ATR/brew" "$SB/root/opt/homebrew/bin/brew"; }
sb_brewpath() { printf '%s\n' '# modularOS setup' 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> "$SB/home/.zprofile"; }
sb_tool() { # narzędzia do /opt/homebrew/bin
  local t
  mkdir -p "$SB/root/opt/homebrew/bin"
  for t in "$@"; do
    case $t in node|gh|git) cp "$ATR/$t" "$SB/root/opt/homebrew/bin/$t";; *) cp "$ATR/narzedzie" "$SB/root/opt/homebrew/bin/$t";; esac
  done
}
sb_pkgs() { sb_tool python3 node git rg gh jq uv wget; }
sb_claude() { mkdir -p "$SB/home/.local/bin"; cp "$ATR/claude" "$SB/home/.local/bin/claude"; }
sb_repo() {
  local d="$SB/home/modularos"
  mkdir -p "$d/.git"; cp -R "$ATR/repo-szablon/." "$d/"
  echo "https://github.com/demo/modularos.git" > "$d/.git/stub-origin"; echo "abcdef1234567890abcdef1234567890abcdef12" > "$d/.git/stub-head"
}
sb_app() {
  local a="$SB/root/Applications/moduleONE.app/Contents"
  mkdir -p "$a/Resources/daemon" "$a/Helpers"
  printf '{\n  "moduleONECommit": "%s"\n}\n' "${1:-abcdef123456}" > "$a/Resources/BUILDINFO.json"
  cp "$ATR/aplikacja/node" "$a/Helpers/node"; echo "// atrapa" > "$a/Resources/daemon/dockd.cjs"
}
# Mac gotowy aż do (bez) podanego kroku fazy bootstrap.
sb_until() {
  case $1 in clt) return;; esac
  sb_clt;              [ "$1" = brew ] && return
  sb_brew;             [ "$1" = brew-path ] && return
  sb_brewpath;         [ "$1" = packages ] && return
  sb_pkgs;             [ "$1" = claude ] && return
  sb_claude;           [ "$1" = claude-login ] && return
  st claude_logged;    [ "$1" = gh-login ] && return
  st gh_logged;        [ "$1" = repo ] && return
  sb_repo;             [ "$1" = app ] && return
  sb_app
}

eng() {
  env -i HOME="$SB/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TERM=dumb \
    MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW="$NOW" MO_SETUP_WAIT=0 \
    MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR" \
    MO_SETUP_VAULT_DIR="$ATR/vault" ${XENV[@]+"${XENV[@]}"} /bin/bash "${ENG_PATH:-$ENGINE}" "$@"
}
sb_consent() { local c; for c in "$@"; do eng consent set "$c" on >/dev/null 2>&1; done; }
sb_all_consents() { sb_consent t.tools t.admin t.claude t.app t.obsidian; }

# Każdy wiersz to obiekt JSON (sprawdzenie plutil po wierszu, wspólną tablicą), z "v":1 i "ev".
json_lines_ok() {
  local f=$1 arr="$SB/arr.json" n
  n=$(wc -l < "$f" | tr -d ' ')
  [ "$n" -gt 0 ] || return 1
  { printf '['; sed '$!s/$/,/' "$f"; printf ']'; } > "$arr"
  plutil -convert xml1 -o /dev/null "$arr" 2>/dev/null || return 1
  ! grep -vq '^{"v":1,"ev":"' "$f"
}
end_exit() { tail -1 "$1" | sed -n 's/^{"v":1,"ev":"end",.*"exit":\([0-9]*\),.*/\1/p'; }
# jrun <nazwa> <oczekiwany kod> args… → $OUT (plik), $RC; sprawdza JSON i end.exit == kod procesu
jrun() {
  local name=$1 want=$2; shift 2
  OUT="$SB/$name.ndjson"
  eng "$@" > "$OUT" 2> "$SB/$name.err" < /dev/null; RC=$?
  eq "$name: kod wyjścia" "$RC" "$want"
  if json_lines_ok "$OUT"; then ok "$name: każdy wiersz to poprawny JSON v1"; else bad "$name: JSON" "$(head -5 "$OUT")"; fi
  eq "$name: end.exit = kod procesu" "$(end_exit "$OUT")" "$RC"
}
changes() { grep -c '^CHANGE' "$SB/calls.log" | tr -d ' '; }
calls() { cat "$SB/calls.log"; }
step_state() { grep "\"ev\":\"step\",\"id\":\"$2\"" "$1" | tail -1 | sed -n 's/^[^}]*"title":"[^"]*","state":"\([a-z]*\)".*/\1/p'; }
nlines() { wc -l < "$SB/calls.log" | tr -d ' '; }
tree_snapshot() { # wszystko poza katalogiem stanu silnika
  ( cd "$SB" && find root home -path home/.modular-context -prune -o -print 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      if [ -f "$f" ]; then printf '%s %s\n' "$f" "$(md5 -q "$f")"; else printf '%s\n' "$f"; fi; done )
}

t_summary() {
  printf '\n%d ok, %d FAIL\n' "$PASS" "$FAIL"
  [ "$FAIL" -eq 0 ]
}
