# shellcheck shell=bash
# Wspólne funkcje skryptów enabler/vault/ (bash 3.2, czysty macOS).
# Skrypty dołączają ten plik przez `. "$TU/lib/wspolne.sh"`; nic tu nie zmienia systemu.
#
# Kody wyjścia (WP-ENABLER.md §2.4): 0 gotowe · 1 błąd wewnętrzny · 2 złe argumenty, root,
# bezpiecznik piaskownicy · 10 czeka na człowieka · 11 brak zgody · 12 niespełniona zależność ·
# 20 polecenie zawiodło · 21 po naprawie wykrycie dalej złe · 22 cel niepusty albo plik
# o nieoczekiwanym kształcie (nic nie nadpisano).
#
# Komunikaty dla człowieka są po angielsku (czyta je silnik i aplikacja), komentarze po polsku.

MO_NA_SUCHO=0

mo_die() {
    _kod=$1
    shift
    printf '%s\n' "$*" >&2
    exit "$_kod"
}

mo_say() {
    printf '%s\n' "$*"
}

# Pokazuje polecenie przed wykonaniem; w trybie na sucho tylko pokazuje.
mo_plan() {
    if [ "$MO_NA_SUCHO" = 1 ]; then
        printf 'would run: %s\n' "$*"
    else
        printf '$ %s\n' "$*"
    fi
}

# Ścieżka do wyświetlenia: katalog domowy jako ~.
mo_tilde() {
    case "$1" in
        "$HOME") printf '~\n' ;;
        "$HOME"/*) printf '~/%s\n' "${1#"$HOME"/}" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# Ścieżka bezwzględna bez rozwiązywania dowiązań (cel może jeszcze nie istnieć).
mo_abs() {
    _p=$1
    case "$_p" in
        "~") _p=$HOME ;;
        "~/"*) _p="$HOME/${_p#\~/}" ;;
        /*) ;;
        *) _p="$PWD/$_p" ;;
    esac
    while [ "${#_p}" -gt 1 ] && [ "${_p%/}" != "$_p" ]; do
        _p=${_p%/}
    done
    printf '%s\n' "$_p"
}

# Odmowa pracy jako root i bezpiecznik piaskownicy (MO_SETUP_SANDBOX_ONLY=1).
mo_guard_base() {
    if [ "$(id -u)" = 0 ]; then
        mo_die 2 "Do not run this as root. Run it as yourself; it asks for nothing more."
    fi
    if [ "${MO_SETUP_SANDBOX_ONLY:-}" = 1 ]; then
        if [ -z "${MO_SETUP_ROOT:-}" ]; then
            mo_die 2 "Sandbox only: MO_SETUP_ROOT is empty, so nothing on this Mac is touched."
        fi
        case "$HOME" in
            /private/tmp/*|/tmp/*) ;;
            *) mo_die 2 "Sandbox only: HOME is not under /private/tmp, so nothing on this Mac is touched." ;;
        esac
    fi
}

# Ścieżka rzeczywista: dowiązania rozwiązane w najgłębszym istniejącym katalogu, a ostatni człon, gdy sam
# jest dowiązaniem, także (do 10 skoków). Reszta ścieżki, której jeszcze nie ma, zostaje doklejona.
mo_real() {
    _rp=$(mo_abs "$1")
    _skoki=0
    while [ -L "$_rp" ] && [ "$_skoki" -lt 10 ]; do
        _cel=$(readlink "$_rp") || break
        case "$_cel" in /*) _rp=$_cel ;; *) _rp="${_rp%/*}/$_cel" ;; esac
        _skoki=$((_skoki + 1))
    done
    _reszta=""
    while [ ! -d "$_rp" ]; do
        _reszta="/${_rp##*/}$_reszta"
        _rp=${_rp%/*}
        [ -n "$_rp" ] || _rp=/
    done
    _rd=$(cd -P "$_rp" 2>/dev/null && pwd -P) || _rd=$_rp
    [ "$_rd" = / ] && _rd=""
    printf '%s%s\n' "$_rd" "$_reszta"
}

# W piaskownicy każda ścieżka, którą skrypt zmienia, musi leżeć w /private/tmp, także po rozwiązaniu
# dowiązań (dowiązanie w /private/tmp wskazujące na katalog domowy jest odrzucane).
mo_guard_path() {
    if [ "${MO_SETUP_SANDBOX_ONLY:-}" = 1 ]; then
        for _gp in "$@"; do
            case "$_gp" in
                /private/tmp/*|/tmp/*) ;;
                *) mo_die 2 "Sandbox only: $_gp is outside /private/tmp." ;;
            esac
            case "$(mo_real "$_gp")" in
                /private/tmp/?*) ;;
                *) mo_die 2 "Sandbox only: $_gp leads outside /private/tmp through a link." ;;
            esac
        done
    fi
}

# Python: nigdy /usr/bin/python3 bez wykrytych narzędzi Apple (to atrapa otwierająca okno instalacji).
mo_python() {
    if [ -n "${MO_PYTHON:-}" ]; then
        printf '%s\n' "$MO_PYTHON"
        return 0
    fi
    for _c in /opt/homebrew/bin/python3 "$HOME/.local/bin/python3"; do
        if [ -x "$_c" ]; then
            printf '%s\n' "$_c"
            return 0
        fi
    done
    if [ -x /usr/bin/python3 ] && [ -x "${MO_SETUP_ROOT:-}/Library/Developer/CommandLineTools/usr/bin/python3" ]; then
        printf '%s\n' /usr/bin/python3
        return 0
    fi
    return 1
}

mo_need_python() {
    MO_PY=$(mo_python) || mo_die 12 "Python is not installed yet. Run the setup step \"Python, Node, Git and helpers\" first."
}

# Katalog kopii zapasowych poza vaultem (ten sam co w WP-PAKIET.md §6.2).
mo_kopie() {
    printf '%s\n' "${MO_KOPIE_DIR:-$HOME/modularOS-kopie}"
}

# Zakłada nowy, unikalny katalog <baza>-<data-godzina>[-n] i wypisuje jego ścieżkę.
mo_nowa_kopia() {
    _baza=$1
    _ts=$(date +%Y%m%d-%H%M%S)
    _kand="$_baza-$_ts"
    _n=2
    while [ -e "$_kand" ]; do
        _kand="$_baza-$_ts-$_n"
        _n=$((_n + 1))
    done
    mkdir -p "$_kand" || return 1
    chmod 700 "$_kand" 2>/dev/null
    printf '%s\n' "$_kand"
}

# Kopie o danej bazie, od najstarszej do najnowszej, jedna ścieżka na wiersz.
# Nazwa musi mieć dokładnie kształt <baza>-RRRRMMDD-GGMMSS[-n]; dopisek -n porównywany liczbowo
# (-10 jest po -9), a cudze katalogi o dłuższej bazie (<baza>-inny-…) nie pasują.
mo_kopie_lista() {
    _baza=$1
    for _k in "$_baza"-*; do
        [ -d "$_k" ] || continue
        _r=${_k#"$_baza"-}
        case "$_r" in
            [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) _n=1 ;;
            [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]-*)
                _n=${_r#???????????????-}
                case "$_n" in ''|*[!0-9]*) continue ;; esac
                _n=$((10#$_n)) ;;
            *) continue ;;
        esac
        printf '%s %06d\t%s\n' "$(printf '%s' "$_r" | cut -c1-15)" "$_n" "$_k"
    done | LC_ALL=C sort | cut -f2-
}

# Najnowsza kopia o danej bazie.
mo_ostatnia_kopia() {
    _ost=$(mo_kopie_lista "$1" | tail -n 1)
    [ -n "$_ost" ] || return 1
    printf '%s\n' "$_ost"
}

# Git: nigdy /usr/bin/git bez wykrytych narzędzi Apple (to atrapa otwierająca okno instalacji).
# Ścieżki systemowe z przedrostkiem MO_SETUP_ROOT (sztuczny korzeń w testach, pusty na Macu).
mo_git() {
    if [ -n "${MO_GIT:-}" ]; then
        printf '%s\n' "$MO_GIT"
        return 0
    fi
    for _c in "${MO_SETUP_ROOT:-}/opt/homebrew/bin/git" "$(command -v git 2>/dev/null)"; do
        [ -n "$_c" ] && [ -x "$_c" ] || continue
        if [ "$_c" = /usr/bin/git ]; then
            [ -x "${MO_SETUP_ROOT:-}/Library/Developer/CommandLineTools/usr/bin/git" ] || continue
        fi
        printf '%s\n' "$_c"
        return 0
    done
    return 1
}

mo_need_git() {
    MO_GITBIN=$(mo_git) || mo_die 12 "Git is not installed yet. Run the setup step \"Apple developer tools\" and \"Python, Node, Git and helpers\" first."
}

# Silnik modularos-setup: zmienna MO_SETUP_BIN, potem PATH, potem obok w repo (enabler/bin/).
mo_engine() {
    if [ -n "${MO_SETUP_BIN:-}" ]; then
        [ -x "$MO_SETUP_BIN" ] || return 1
        printf '%s\n' "$MO_SETUP_BIN"
        return 0
    fi
    if command -v modularos-setup >/dev/null 2>&1; then
        command -v modularos-setup
        return 0
    fi
    if [ -x "$TU/../bin/modularos-setup" ]; then
        printf '%s\n' "$TU/../bin/modularos-setup"
        return 0
    fi
    return 1
}

# Zapis atomowy: treść z pliku tymczasowego w tym samym katalogu, potem mv.
mo_atomic_copy() {
    _src=$1
    _dst=$2
    _tmp="$_dst.tmp.$$"
    cp "$_src" "$_tmp" && mv -f "$_tmp" "$_dst"
}
