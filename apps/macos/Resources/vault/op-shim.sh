#!/bin/bash
# modularOS op-shim — nakładka „op” → „mo” (docs/SEJF.md, projekt.md §g pkt 7). NIE jest instalowana automatycznie.
# Włączenie (właściciel, ręcznie): skopiuj ten plik jako `op` do katalogu, który stoi w PATH PRZED prawdziwym op,
# np. ~/.local/mo-shim/op, i dopisz ten katalog na początek PATH. Wyłączenie: usuń plik albo katalog z PATH.
#
# Tłumaczy tylko dwa wywołania:
#   op read [-n|--no-newline] REF            → mo read --reveal [-n] REF   (osobna zgoda, zawsze na 1 użycie)
#   op run [--env-file F]… [--no-masking] -- POLECENIE…
#                                            → mo run [--env-file F]… [--no-mask] -- POLECENIE…
# Wszystko inne (inject, signin, item, whoami, flagi globalne, nieznane flagi) oraz odwołanie, którego nie ma
# w Secrets (mo: kod 124), idzie W CAŁOŚCI do następnego `op` w PATH. Nakładka nigdy nie woła samej siebie
# (pomija pliki z tym samym znacznikiem). Bez prawdziwego op kończy kodem 127 i czytelnym komunikatem.
# Nakładka nie widzi i nie zapisuje wartości sekretów; niczego nie loguje.
set -u
MARK='modularOS op-shim'

self_real() {
  local d; d=$(cd "$(dirname "$0")" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s' "$d" "$(basename "$0")"
}
SELF=$(self_real)

# Następny `op` w PATH, który nie jest tą nakładką (ani inną kopią z tym samym znacznikiem).
find_real_op() {
  local dir cand real IFS=:
  for dir in $PATH; do
    [ -n "$dir" ] || continue
    cand="$dir/op"
    [ -f "$cand" ] && [ -x "$cand" ] || continue
    real="$(cd "$(dirname "$cand")" 2>/dev/null && pwd -P)/op"
    [ "$real" = "$SELF" ] && continue
    # Kopia nakładki (znacznik w pierwszych liniach) — pomijana, żeby nie zapętlić się.
    if head -c 512 "$cand" 2>/dev/null | grep -q "$MARK"; then continue; fi
    printf '%s' "$cand"; return 0
  done
  return 1
}

to_real_op() {
  local real
  if real=$(find_real_op); then exec "$real" "$@"; fi
  echo "op (modularOS shim): 'op $1' is not handled by mo, and the 1Password CLI (op) was not found in PATH." >&2
  echo "Use mo directly (mo help), or install op." >&2
  exit 127
}

find_mo() {
  if [ -n "${MO_BIN:-}" ] && [ -x "$MO_BIN" ]; then printf '%s' "$MO_BIN"; return 0; fi
  command -v mo 2>/dev/null
}

[ $# -gt 0 ] || to_real_op "$@"
MO=$(find_mo) || to_real_op "$@"
[ -n "$MO" ] || to_real_op "$@"

case "$1" in
  read)
    orig=("$@")
    shift
    nl=() ref=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -n|--no-newline) nl=(-n) ;;
        -*) to_real_op "${orig[@]}" ;;        # --out-file, --account, --file-mode… → prawdziwy op
        *) [ -z "$ref" ] || to_real_op "${orig[@]}"; ref=$1 ;;
      esac
      shift
    done
    [ -n "$ref" ] || to_real_op "${orig[@]}"
    "$MO" read --reveal ${nl[@]+"${nl[@]}"} "$ref"
    code=$?
    [ $code -eq 124 ] && to_real_op "${orig[@]}"
    exit $code
    ;;
  run)
    orig=("$@")
    shift
    flags=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --) shift; break ;;
        --env-file) [ $# -ge 2 ] || to_real_op "${orig[@]}"; flags+=(--env-file "$2"); shift ;;
        --env-file=*) flags+=(--env-file "${1#--env-file=}") ;;
        --no-masking) flags+=(--no-mask) ;;
        *) to_real_op "${orig[@]}" ;;         # --account, --cache, --session, nieznane → prawdziwy op
      esac
      shift
    done
    [ $# -gt 0 ] || to_real_op "${orig[@]}"
    # Próba bez uruchamiania polecenia: kod 124 z `mo run` po starcie dziecka byłby nieodróżnialny od kodu 124
    # samego polecenia, więc najpierw sprawdzamy odwołania na /usr/bin/true (ta sama zgoda, polecenie nie rusza).
    "$MO" run ${flags[@]+"${flags[@]}"} -- /usr/bin/true
    code=$?
    [ $code -eq 124 ] && to_real_op "${orig[@]}"
    [ $code -eq 0 ] || exit $code
    exec "$MO" run ${flags[@]+"${flags[@]}"} -- "$@"
    ;;
  *)
    to_real_op "$@"
    ;;
esac
