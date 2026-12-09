#!/bin/bash
# Test podbij-wersje.sh (wymuszenie podbicia wersji w każdym PR do main). Offline, jeden katalog tymczasowy (usuwany
# przy wyjściu), kopie prawdziwych plików wersji z repo i jednorazowe repo gita dla trybu --sprawdz. Sprawdza:
#   1. --porownaj: porządek 1.1.0-beta.7 < 2.6.0-beta.2 < 2.6.0 < 2.6.1 < 2.6.2, bety po numerze, zły format → 2,
#   2. podbicie --patch / --minor / --major i z bety (jak npm), BUILDNUMBER +1, wszystkie pliki naraz, w plikach
#      zmienia się wyłącznie napis wersji (formatowanie zostaje), versions.json dostaje wpis z minAppVersion,
#   3. odmowy: --na niższa albo równa, BUILDNUMBER 999, nieznana opcja — pliki bez zmian,
#   4. --sprawdz <baza>: podbite → 0; niepodbite → 1 ze zdaniem i poleceniem; obniżone → 1; beta → stabilna → 0;
#      wersja w górę bez BUILDNUMBER → 1; niezgodna wtyczka (manifest, versions.json, lockfile) → 1; brak bazy → 2.
# Kod 0 = wszystkie przypadki zielone.
set -euo pipefail
SKRYPT="$(cd "$(dirname "$0")" && pwd)/podbij-wersje.sh"
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/podbij-wersje.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

PRZYPADKI=0; BLEDY=0
zle() { BLEDY=$((BLEDY + 1)); echo "  ERROR $1" >&2; }

kod() {  # <opis> <oczekiwany kod> <wzorzec ERE|-> <polecenie…>
  local opis=$1 want=$2 wz=$3 out rc=0
  shift 3; PRZYPADKI=$((PRZYPADKI + 1))
  out=$("$@" 2>&1) || rc=$?
  if [ "$rc" != "$want" ]; then
    zle "$opis: kod $rc, oczekiwany $want"; printf '%s\n' "$out" | tail -4 | sed 's/^/      /' >&2
  elif [ "$wz" != - ] && ! grep -Eq -- "$wz" <<<"$out"; then
    zle "$opis: w wyniku brak „${wz}”"; printf '%s\n' "$out" | tail -4 | sed 's/^/      /' >&2
  fi
}
rowne() {  # <opis> <oczekiwane> <otrzymane>
  PRZYPADKI=$((PRZYPADKI + 1))
  [ "$2" = "$3" ] || zle "$1: „$3” ≠ „$2”"
}

PLIKI="apps/macos/VERSION apps/macos/BUILDNUMBER core/packages/plugin/manifest.json core/packages/plugin/package.json
core/packages/plugin/versions.json core/package-lock.json"

# Drzewo z plikami wersji w stanie <wersja> <build> (manifest, package, versions i lockfile ustawione na <wersja>).
drzewo() {  # <katalog> <wersja> <build>
  local d=$1 f
  rm -rf "$d"; mkdir -p "$d"
  for f in $PLIKI; do mkdir -p "$d/$(dirname "$f")"; cp "$REPO/$f" "$d/$f"; done
  python3 - "$d" "$2" <<'PY'
import json, re, sys, pathlib
d, v = pathlib.Path(sys.argv[1]), sys.argv[2]
for p in ("core/packages/plugin/manifest.json", "core/packages/plugin/package.json"):
    f = d / p; f.write_text(re.sub(r'^(\s*"version":\s*")[^"]*(")', rf'\g<1>{v}\g<2>', f.read_text(), count=1, flags=re.M))
f = d / "core/package-lock.json"
f.write_text(re.sub(r'("packages/plugin":\s*\{\s*"name":\s*"[^"]*",\s*"version":\s*")[^"]*(")', rf'\g<1>{v}\g<2>', f.read_text(), count=1))
f = d / "core/packages/plugin/versions.json"
# Wpisy repo do <wersja> włącznie (niezależnie od tego, na jakiej wersji stoi repo), potem sama <wersja>.
num = lambda s: tuple(int(x) for x in s.split("-")[0].split("."))
w = {k: m for k, m in json.loads(f.read_text()).items() if num(k) < num(v)}
w[v] = "0.15.0"; f.write_text(json.dumps(w, indent=2) + "\n")
PY
  printf '%s\n' "$2" > "$d/apps/macos/VERSION"
  printf '%s\n' "$3" > "$d/apps/macos/BUILDNUMBER"
}
P() { MO_PODBIJ_KORZEN="$1" "$SKRYPT" "${@:2}"; }
wersja() { tr -d '\n' < "$1/apps/macos/VERSION"; }
build()  { tr -d '\n' < "$1/apps/macos/BUILDNUMBER"; }
json()   { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$@"; }

echo "== 1. porządek wersji"
por() { local w; w=$("$SKRYPT" --porownaj "$1" "$2"); rowne "--porownaj $1 $2" "$3" "$w"; }
por 1.1.0-beta.7 2.6.1 -1
por 2.6.1 1.1.0-beta.7 1
por 2.6.1 2.6.2 -1
por 2.6.2 2.6.1 1
por 2.6.1 2.6.1 0
por 2.6.0-beta.2 2.6.0 -1
por 2.6.0 2.6.0-beta.2 1
por 2.6.0-beta.10 2.6.0-beta.9 1
por 2.6.0-beta.1 2.6.0-beta.1 0
por 2.10.0 2.9.9 1
por 10.0.0 9.99.99 1
kod "--porownaj: zły format" 2 'not a version' "$SKRYPT" --porownaj 2.6 2.6.1
kod "--porownaj: zero wiodące" 2 'not a version' "$SKRYPT" --porownaj 2.06.1 2.6.1
kod "--porownaj: jeden argument" 2 - "$SKRYPT" --porownaj 2.6.1

echo "== 2. podbicie"
D="$TMP/a"; drzewo "$D" 2.6.0 20
cp -R "$D" "$TMP/a0"
kod "--patch 2.6.0 → 2.6.1" 0 '2\.6\.0 → 2\.6\.1, build 20 → 21' P "$D"
rowne "VERSION" 2.6.1 "$(wersja "$D")"
rowne "BUILDNUMBER" 21 "$(build "$D")"
rowne "manifest.json" 2.6.1 "$(json "$D/core/packages/plugin/manifest.json" 'd["version"]')"
rowne "package.json" 2.6.1 "$(json "$D/core/packages/plugin/package.json" 'd["version"]')"
rowne "versions.json: nowy wpis z minAppVersion" 0.15.0 "$(json "$D/core/packages/plugin/versions.json" 'd["2.6.1"]')"
rowne "versions.json: stary wpis zostaje" 0.15.0 "$(json "$D/core/packages/plugin/versions.json" 'd["2.6.0"]')"
rowne "package-lock.json: wtyczka" 2.6.1 "$(json "$D/core/package-lock.json" 'd["packages"]["packages/plugin"]["version"]')"
rowne "package-lock.json: mime 2.6.0 nietknięty" 2.6.0 "$(json "$D/core/package-lock.json" 'd["packages"]["node_modules/mime"]["version"]')"
# W plikach zmienia się wyłącznie napis wersji: diff bez wierszy innych niż wersja (versions.json: przecinek + wpis).
for f in core/packages/plugin/manifest.json core/packages/plugin/package.json core/package-lock.json; do
  n=$(diff "$TMP/a0/$f" "$D/$f" | grep -c '^[<>]' || true)
  rowne "$f: zmieniony tylko jeden wiersz" 2 "$n"
done
n=$(diff "$TMP/a0/core/packages/plugin/versions.json" "$D/core/packages/plugin/versions.json" | grep -c '^>' || true)
rowne "versions.json: dwa wiersze dopisane/zmienione" 2 "$n"
kod "--patch drugi raz 2.6.1 → 2.6.2" 0 '2\.6\.1 → 2\.6\.2, build 21 → 22' P "$D"
kod "--minor 2.6.2 → 2.7.0" 0 '2\.6\.2 → 2\.7\.0, build 22 → 23' P "$D" --minor
kod "--major 2.7.0 → 3.0.0" 0 '2\.7\.0 → 3\.0\.0, build 23 → 24' P "$D" --major
kod "--na 3.0.5" 0 '3\.0\.0 → 3\.0\.5' P "$D" --na 3.0.5
D="$TMP/b"; drzewo "$D" 1.1.0-beta.7 19
kod "--patch z bety: 1.1.0-beta.7 → 1.1.0" 0 '1\.1\.0-beta\.7 → 1\.1\.0, build 19 → 20' P "$D"
drzewo "$D" 1.1.0-beta.7 19
kod "--minor z bety X.Y.Z≠0: 1.1.0-beta.7 → 1.1.0" 0 '→ 1\.1\.0,' P "$D" --minor
drzewo "$D" 1.1.1-beta.2 19
kod "--minor z bety patcha: 1.1.1-beta.2 → 1.2.0" 0 '→ 1\.2\.0,' P "$D" --minor
drzewo "$D" 1.1.0-beta.7 19
kod "--na 2.6.1 z bety" 0 '1\.1\.0-beta\.7 → 2\.6\.1, build 19 → 20' P "$D" --na 2.6.1

echo "== 3. odmowy"
D="$TMP/c"; drzewo "$D" 2.6.1 21; cp -R "$D" "$TMP/c0"
kod "--na niższa" 2 'not above' P "$D" --na 2.6.0
kod "--na równa" 2 'not above' P "$D" --na 2.6.1
kod "--na zły format" 2 'not a version' P "$D" --na 2.7
kod "nieznana opcja" 2 'unknown option' P "$D" --bez-sensu
rowne "odmowy nie zmieniają plików" "" "$(diff -r "$TMP/c0" "$D" || true)"
drzewo "$D" 2.6.1 999
kod "BUILDNUMBER 999" 2 '999' P "$D"
rowne "BUILDNUMBER 999 zostaje" 999 "$(build "$D")"

echo "== 4. kontrola PR (--sprawdz)"
G="$TMP/g"
repo_z_baza() {  # <wersja bazy> <build bazy>
  drzewo "$G" "$1" "$2"
  git -C "$G" init -q -b main
  git -C "$G" -c user.name=t -c user.email=t@example.invalid add .
  git -C "$G" -c user.name=t -c user.email=t@example.invalid commit -qm baza
}
repo_z_baza 2.6.1 21
kod "niepodbite" 1 'does not raise the version.*run apps/macos/scripts/podbij-wersje\.sh' P "$G" --sprawdz main
P "$G" >/dev/null
kod "podbite skryptem" 0 'version 2\.6\.1 → 2\.6\.2, build 21 → 22, plugin = 2\.6\.2' P "$G" --sprawdz main
printf '2.6.0\n' > "$G/apps/macos/VERSION"
kod "obniżone" 1 'lowers the version.*--na' P "$G" --sprawdz main
printf '2.6.2\n' > "$G/apps/macos/VERSION"; printf '21\n' > "$G/apps/macos/BUILDNUMBER"
kod "wersja w górę, BUILDNUMBER nie" 1 'does not raise apps/macos/BUILDNUMBER' P "$G" --sprawdz main
printf '20\n' > "$G/apps/macos/BUILDNUMBER"
kod "BUILDNUMBER w dół" 1 'does not raise apps/macos/BUILDNUMBER' P "$G" --sprawdz main
repo_z_baza 2.6.1 21
printf '2.6.2\n' > "$G/apps/macos/VERSION"; printf '22\n' > "$G/apps/macos/BUILDNUMBER"
kod "niezgodna wtyczka (sam VERSION ręcznie)" 1 'plugin core/packages/plugin/manifest\.json has 2\.6\.1.*podbij-wersje\.sh' P "$G" --sprawdz main
repo_z_baza 2.6.1 21
P "$G" --na 2.6.3 >/dev/null
python3 - "$G/core/packages/plugin/versions.json" <<'PY'
import json, sys; f = sys.argv[1]; w = json.load(open(f)); w.pop("2.6.3"); open(f, "w").write(json.dumps(w, indent="\t") + "\n")
PY
kod "niezgodna wtyczka (versions.json bez wpisu)" 1 'versions\.json has no entry for 2\.6\.3' P "$G" --sprawdz main
repo_z_baza 2.6.1 21
P "$G" >/dev/null
sed -i.bak 's/"version": "2.6.2"/"version": "2.6.1"/' "$G/core/package-lock.json"; rm -f "$G/core/package-lock.json.bak"
kod "niezgodna wtyczka (lockfile)" 1 'package-lock\.json has the plugin at 2\.6\.1' P "$G" --sprawdz main
repo_z_baza 1.1.0-beta.7 19
P "$G" --na 2.6.1 >/dev/null
kod "beta → stabilna (1.1.0-beta.7/19 → 2.6.1/20)" 0 'version 1\.1\.0-beta\.7 → 2\.6\.1' P "$G" --sprawdz main
kod "brak bazy" 2 'cannot read' P "$G" --sprawdz nie-ma-takiej
kod "--sprawdz bez bazy" 2 'base revision' P "$G" --sprawdz

echo
if [ "$BLEDY" -eq 0 ]; then echo "OK: $PRZYPADKI przypadków"; exit 0; fi
echo "FAIL: $BLEDY z $PRZYPADKI przypadków" >&2; exit 1
