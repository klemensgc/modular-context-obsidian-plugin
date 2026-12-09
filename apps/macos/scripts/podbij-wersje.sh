#!/bin/bash
# Podbicie wersji modularOS jednym poleceniem (K0-106: jedna wersja aplikacji i wtyczki) i jego kontrola w PR.
# Każda zmiana scalana do main podnosi wersję: 2.6.1 → 2.6.2 → …, BUILDNUMBER +1 (globalny numer budowy).
#
# Użycie (komunikaty po angielsku, skrypt jedzie też w eksporcie publicznym):
#   apps/macos/scripts/podbij-wersje.sh [--patch|--minor|--major]   podnosi wersję (domyślnie --patch) we wszystkich
#                                                                   plikach naraz i BUILDNUMBER o 1
#   apps/macos/scripts/podbij-wersje.sh --na X.Y.Z                  ustawia wskazaną wersję (musi być wyższa)
#   apps/macos/scripts/podbij-wersje.sh --sprawdz <rewizja bazy>    kontrola PR: wersja i BUILDNUMBER drzewa roboczego
#                                                                   wyższe niż w bazie, wtyczka = VERSION
#   apps/macos/scripts/podbij-wersje.sh --porownaj <a> <b>          wypisuje -1, 0 albo 1 (porządek wersji)
#
# Pliki wersji: apps/macos/VERSION, apps/macos/BUILDNUMBER, core/packages/plugin/{manifest.json,package.json,
# versions.json} (nowy wpis z minAppVersion z manifest.json) i wpis "packages/plugin" w core/package-lock.json.
# Porządek wersji: X.Y.Z numerycznie, przy równych X.Y.Z wersja z -beta.N jest niższa od wersji bez przyrostka,
# bety między sobą po N (1.1.0-beta.7 < 1.1.0 < 2.6.1 < 2.6.2). Podbicie z bety jak `npm version`: --patch z
# X.Y.Z-beta.N daje X.Y.Z. Edycje zachowują formatowanie plików (tylko pole wersji, bez przepisywania JSON-a).
# MO_PODBIJ_KORZEN = korzeń repo (testy: kopia w katalogu tymczasowym). Kody: 0 gotowe · 1 niezgodność · 2 złe wejście.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"     # RE_WERSJA, RE_NUMER_BUDOWY, blad, ok

KORZEN="${MO_PODBIJ_KORZEN:-$(cd "$EKRANIK_ROOT/../.." && pwd)}"
P_VERSION=apps/macos/VERSION
P_BUILD=apps/macos/BUILDNUMBER
P_MANIFEST=core/packages/plugin/manifest.json
P_PACKAGE=core/packages/plugin/package.json
P_VERSIONS=core/packages/plugin/versions.json
P_LOCK=core/package-lock.json
POLECENIE="apps/macos/scripts/podbij-wersje.sh"

zle_wejscie() { blad "$1"; exit 2; }

# Porządek dwóch wersji X.Y.Z[-beta.N]: -1 (a < b), 0, 1. Zły format → kod 2.
porownaj_wydania() {  # <a> <b>
  local a=${1-} b=${2-} i x y
  local -a pa pb
  [[ $a =~ $RE_WERSJA ]] || { blad "\"$a\" is not a version (X.Y.Z or X.Y.Z-beta.N)"; return 2; }
  pa=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[5]:-0}")
  [[ $b =~ $RE_WERSJA ]] || { blad "\"$b\" is not a version (X.Y.Z or X.Y.Z-beta.N)"; return 2; }
  pb=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[5]:-0}")
  for i in 0 1 2; do
    x=${pa[i]}; y=${pb[i]}
    if (( x < y )); then echo -1; return 0; fi
    if (( x > y )); then echo 1; return 0; fi
  done
  x=${pa[3]}; y=${pb[3]}               # 0 = bez bety (wydanie), wyżej od każdej bety tej samej X.Y.Z
  if [ "$x" = "$y" ]; then echo 0; return 0; fi
  if [ "$x" = 0 ]; then echo 1; return 0; fi
  if [ "$y" = 0 ]; then echo -1; return 0; fi
  if (( x < y )); then echo -1; else echo 1; fi
}

# Następna wersja: <obecna> <patch|minor|major>.
nastepna_wersja() {
  local v=$1 rodzaj=$2 x y z beta
  [[ $v =~ $RE_WERSJA ]] || { blad "$P_VERSION: \"$v\" is not a version (X.Y.Z or X.Y.Z-beta.N)"; return 2; }
  x=${BASH_REMATCH[1]}; y=${BASH_REMATCH[2]}; z=${BASH_REMATCH[3]}; beta=${BASH_REMATCH[4]}
  case "$rodzaj" in
    patch) if [ -n "$beta" ]; then echo "$x.$y.$z"; else echo "$x.$y.$((z + 1))"; fi ;;
    minor) if [ -n "$beta" ] && [ "$z" = 0 ]; then echo "$x.$y.0"; else echo "$x.$((y + 1)).0"; fi ;;
    major) if [ -n "$beta" ] && [ "$y" = 0 ] && [ "$z" = 0 ]; then echo "$x.0.0"; else echo "$((x + 1)).0.0"; fi ;;
  esac
}

# Pole wersji z plików JSON wtyczki i z lockfile'a (python3: jest na macOS i na maszynach CI).
wersje_wtyczki() {  # wypisuje: manifest package versions-ma-VERSION lock
  python3 - "$KORZEN" "$1" <<'PY'
import json, sys, pathlib
k, v = pathlib.Path(sys.argv[1]), sys.argv[2]
def czytaj(p):
    try: return json.loads((k / p).read_text(encoding="utf-8"))
    except Exception: return None
m = czytaj("core/packages/plugin/manifest.json") or {}
p = czytaj("core/packages/plugin/package.json") or {}
w = czytaj("core/packages/plugin/versions.json") or {}
l = (czytaj("core/package-lock.json") or {}).get("packages", {}).get("packages/plugin", {})
print(m.get("version", "-"), p.get("version", "-"), "yes" if v in w else "no", l.get("version", "-"))
PY
}

# Zapis nowej wersji we wszystkich plikach; formatowanie zostaje (podmiana samego napisu wersji).
zapisz() {  # <nowa wersja> <nowy BUILDNUMBER>
  python3 - "$KORZEN" "$1" <<'PY'
import json, re, sys, pathlib
k, v = pathlib.Path(sys.argv[1]), sys.argv[2]
def podmien(p, wzor, na, ile=1):
    f = k / p
    t = f.read_text(encoding="utf-8")
    n, c = re.subn(wzor, na, t, count=ile, flags=re.M)
    if c != ile:
        sys.exit(f"ERROR {p}: version field not found")
    f.write_text(n, encoding="utf-8")
podmien("core/packages/plugin/manifest.json", r'^(\s*"version":\s*")[^"]*(")', rf'\g<1>{v}\g<2>')
podmien("core/packages/plugin/package.json", r'^(\s*"version":\s*")[^"]*(")', rf'\g<1>{v}\g<2>')
podmien("core/package-lock.json", r'("packages/plugin":\s*\{\s*"name":\s*"[^"]*",\s*"version":\s*")[^"]*(")',
        rf'\g<1>{v}\g<2>')
f = k / "core/packages/plugin/versions.json"
t = f.read_text(encoding="utf-8")
if v not in json.loads(t):
    min_app = json.loads((k / "core/packages/plugin/manifest.json").read_text(encoding="utf-8"))["minAppVersion"]
    m = re.search(r'^(\s*)("[^"]+":\s*"[^"]*")(\s*\n\}\s*)$', t, flags=re.M)
    if not m:
        sys.exit("ERROR core/packages/plugin/versions.json: last entry not found")
    t = t[:m.start()] + f'{m.group(1)}{m.group(2)},\n{m.group(1)}"{v}": "{min_app}"' + m.group(3) + t[m.end():]
    json.loads(t)
    f.write_text(t, encoding="utf-8")
PY
  printf '%s\n' "$1" > "$KORZEN/$P_VERSION"
  printf '%s\n' "$2" > "$KORZEN/$P_BUILD"
}

# Wtyczka = VERSION (manifest, package, versions, lockfile). Wypisuje zdanie o pierwszej niezgodności.
sprawdz_wtyczke_rowna() {  # <VERSION>
  local v=$1 m p w l
  read -r m p w l <<<"$(wersje_wtyczki "$v")"
  [ "$m" = "$v" ] || { blad "the plugin $P_MANIFEST has $m, but $P_VERSION is $v: run $POLECENIE so all version files agree."; return 1; }
  [ "$p" = "$v" ] || { blad "the plugin $P_PACKAGE has $p, but $P_VERSION is $v: run $POLECENIE so all version files agree."; return 1; }
  [ "$w" = yes ] || { blad "$P_VERSIONS has no entry for $v: run $POLECENIE so all version files agree."; return 1; }
  [ "$l" = "$v" ] || { blad "$P_LOCK has the plugin at $l, but $P_VERSION is $v: run $POLECENIE so all version files agree."; return 1; }
}

czytaj_plik() {  # <ścieżka względna> → treść jednowierszowa
  [ -f "$KORZEN/$1" ] || { blad "missing $1"; return 2; }
  tr -d ' \n' < "$KORZEN/$1"
}

TRYB=podbij; RODZAJ=patch; NA=""; BAZA=""
case "${1-}" in
  ""|--patch) ;;
  --minor) RODZAJ=minor ;;
  --major) RODZAJ=major ;;
  --na) [ $# -ge 2 ] || zle_wejscie "--na needs a version X.Y.Z"; NA=$2 ;;
  --sprawdz) [ $# -ge 2 ] || zle_wejscie "--sprawdz needs the base revision (e.g. origin/main)"; TRYB=sprawdz; BAZA=$2 ;;
  --porownaj) [ $# -eq 3 ] || zle_wejscie "--porownaj needs two versions"; porownaj_wydania "$2" "$3"; exit $? ;;
  -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
  *) zle_wejscie "unknown option: $1 (help: --help)" ;;
esac

if [ "$TRYB" = sprawdz ]; then
  bv=$(git -C "$KORZEN" show "$BAZA:$P_VERSION" 2>/dev/null | tr -d ' \n') || bv=""
  bb=$(git -C "$KORZEN" show "$BAZA:$P_BUILD" 2>/dev/null | tr -d ' \n') || bb=""
  [ -n "$bv" ] && [ -n "$bb" ] || zle_wejscie "cannot read $P_VERSION and $P_BUILD at $BAZA (fetch the base branch first)"
  v=$(czytaj_plik "$P_VERSION") || exit 2
  b=$(czytaj_plik "$P_BUILD") || exit 2
  [[ $v =~ $RE_WERSJA ]] || { blad "$P_VERSION is \"$v\", not X.Y.Z or X.Y.Z-beta.N: run $POLECENIE."; exit 1; }
  [[ $b =~ $RE_NUMER_BUDOWY ]] || { blad "$P_BUILD is \"$b\", not a number 1–999: run $POLECENIE."; exit 1; }
  r=$(porownaj_wydania "$v" "$bv") || exit 2
  case "$r" in
    0) blad "This pull request does not raise the version ($P_VERSION is $v, as on $BAZA): run $POLECENIE and commit the changed files."; exit 1 ;;
    -1) blad "This pull request lowers the version ($P_VERSION is $v, $BAZA has $bv): run $POLECENIE --na <a version above $bv> and commit the changed files."; exit 1 ;;
  esac
  if (( 10#$b <= 10#$bb )); then
    blad "This pull request does not raise $P_BUILD ($b, $BAZA has $bb): run $POLECENIE and commit the changed files."; exit 1
  fi
  sprawdz_wtyczke_rowna "$v" || exit 1
  ok "version $bv → $v, build $bb → $b, plugin = $v"
  exit 0
fi

v=$(czytaj_plik "$P_VERSION") || exit 2
b=$(czytaj_plik "$P_BUILD") || exit 2
[[ $v =~ $RE_WERSJA ]] || zle_wejscie "$P_VERSION is \"$v\", not X.Y.Z or X.Y.Z-beta.N"
[[ $b =~ $RE_NUMER_BUDOWY ]] || zle_wejscie "$P_BUILD is \"$b\", not a number 1–999"
if [ -n "$NA" ]; then
  [[ $NA =~ $RE_WERSJA ]] || zle_wejscie "--na: \"$NA\" is not a version (X.Y.Z or X.Y.Z-beta.N)"
  [ "$(porownaj_wydania "$NA" "$v")" = 1 ] || zle_wejscie "--na: $NA is not above the current $v"
  nowa=$NA
else
  nowa=$(nastepna_wersja "$v" "$RODZAJ") || exit 2
fi
nb=$((10#$b + 1))
[ "$nb" -le 999 ] || zle_wejscie "$P_BUILD would pass 999 (the XXYYZZNNN reserve format needs ≤ 999)"
zapisz "$nowa" "$nb" || exit 1
sprawdz_wtyczke_rowna "$nowa" || exit 1
ok "version $v → $nowa, build $b → $nb"
echo "  changed: $P_VERSION $P_BUILD $P_MANIFEST $P_PACKAGE $P_VERSIONS $P_LOCK"
