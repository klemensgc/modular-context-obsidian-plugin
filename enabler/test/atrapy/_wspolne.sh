# Wspólny początek atrap (dołączany przez każdą atrapę). Atrapa nigdy nie dotyka prawdziwego Maca:
# odmawia pracy, gdy MO_SETUP_ROOT albo HOME nie leżą w /private/tmp lub /tmp.
_n=${0##*/}
case "${MO_SETUP_ROOT:-}" in /private/tmp/?*|/tmp/?*) ;; *) echo "atrapa $_n: MO_SETUP_ROOT poza piaskownicą" >&2; exit 99;; esac
case "${HOME:-}" in /private/tmp/?*|/tmp/?*) ;; *) echo "atrapa $_n: HOME poza piaskownicą" >&2; exit 99;; esac
R=$MO_SETUP_ROOT
S=${MO_STUB_STATE:?}
# _log READ|CHANGE argv… — jeden wiersz na wywołanie w dzienniku wywołań
_log() { local k=$1; shift; printf '%s %s%s\n' "$k" "$_n" "$( [ $# -gt 0 ] && printf ' %s' "$@")" >> "${MO_STUB_LOG:?}"; }
_st() { [ -e "$S/$1" ]; }
# env_dump: każde wywołanie atrapy zapisuje swoją nazwę i zmienne przejścia raportów, które dostało ze środowiska.
if [ -e "$S/env_dump" ]; then printf 'CALL %s\n' "$_n" >> "$S/env-dump"; /usr/bin/env | /usr/bin/grep '^MO_SETUP_TEL_' >> "$S/env-dump"; fi
# zaloz_<klucz>: plik w katalogu domowym piaskownicy zakładany w chwili wywołania atrapy (klucz = nazwa atrapy, a dla
# wysyłki raportów w curl także „wysylka”). Pierwszy wiersz to ścieżka względem HOME (z „@” na początku: wiszące
# dowiązanie, istniejące zostaje), reszta to treść (zastępuje dotychczasową; przez dowiązanie nic nie jest pisane).
# Tak test wyłącza raporty w trakcie przebiegu.
_zaloz() {
  local f="$S/zaloz_$1" p
  [ -f "$f" ] || return 0
  p=$(/usr/bin/head -1 "$f")
  case $p in ""|/*|*..*) return 0 ;; esac
  case $p in @*) p=${p#@}; [ -e "$HOME/$p" ] || [ -L "$HOME/$p" ] || /bin/ln -s "$HOME/.cel-ktorego-nie-ma" "$HOME/$p"; return 0 ;; esac
  [ -L "$HOME/$p" ] || { /bin/mkdir -p "$(/usr/bin/dirname "$HOME/$p")"; /usr/bin/tail -n +2 "$f" > "$HOME/$p"; }
  return 0
}
_zaloz "$_n"
_stv() { if [ -f "$S/$1" ]; then /bin/cat "$S/$1"; else printf '%s' "$2"; fi; }
_wyjscie_wrogie() { # wiersze z wrogimi znakami i tokenami (testy JSON i redakcji)
  if _st hostile_out; then printf 'quote " backslash \\ tab \t esc \033[1m zażółć\n'; fi
  if _st token_out; then echo "token gh""p_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ab here"; echo "Authorization: Bearer abcdefghijklmnop1234" >&2; fi
  if _st long_out; then /usr/bin/awk 'BEGIN{for(i=0;i<9000;i++) printf "x"; printf "\n"}'; fi
  if _st step_out; then /bin/cat "$S/step_out"; /bin/cat "$S/step_out" >&2; fi
  if _st step_wait; then /bin/sleep 20; fi
  return 0
}
