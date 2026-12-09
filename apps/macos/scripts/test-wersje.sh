#!/bin/bash
# Test wersjonowania moduleONE (D4 v2 §10.6, D4-14, D4-21, K0-08, K0-08b). Offline, bez narzędzi Sparkle; sekcje 5–6
# używają xmllint, node (z vendor/, inaczej z PATH) i jednego katalogu tymczasowego (usuwany przy wyjściu). Sprawdza:
#   1. wersja_cfbundle dla tabeli §10.6 w obu formatach (X.Y.Z.N i zapas XXYYZZNNN),
#   2. ścisły wzrost porownaj_wersje w porządku beta.1 < beta.2 < final < patch < next-beta (K0-08) w obu formatach,
#      poprawkę starszej linii po becie nowszej (1.0.2.6 < 1.1.0.5) i rosnące przejście formatu 4 → 9,
#   3. przypadki brzegowe: numer budowy 1–999, format VERSION, limity XXYYZZNNN (≤ 99), porządek liczbowy członów,
#   4. pliki repo: VERSION i BUILDNUMBER (nie BUILD, K0-08b) w poprawnym formacie,
#   5. sprawdz_rosnaco z scripts/release-appcast.sh (D4-21): nowy CFBundleVersion względem appcastu — ten sam kanał,
#      powtórzenia, globalny numer budowy, beta starsza od wydania (ostrzeżenie), oba formaty; numer_budowy_cfv, cfv_zgodny,
#   6. sprawdz_appcast (D4 §10.5) na wzorcach scripts/testdata: appcast-ok.xml → 0, appcast-zly.xml → ≠ 0 z każdą
#      z wad, podpis kanału (inny klucz, zmieniony bajt, brak i podwojenie bloku podpisu) i wywołania z wiersza poleceń,
#   7. build bez sterownika (WP-PAKIET P-5) na atrapie vendor/ bez pkg producenta: sprawdz_vendor i fetch-vendor.sh
#      --sprawdz z --bez-sterownika i bez; make-app.sh --bez-sterownika przechodzi kontrolę argumentów i etap 2 z adhoc
#      i lokalny (atrapa security), z devid odmawia przed czymkolwiek, a bez flagi brak pkg nadal przerywa etap 2.
#      make-app.sh kończy się tu na etapie 4 (atrapa core bez demona) — bez kompilacji, podpisu i pęku kluczy; źródło
#      instalatora „Set Up This Mac” (K-1) to atrapa w MO_ENABLER_DIR. devid przyjmuje --bez-sterownika (wydanie
#      stable bez sterownika producenta) i staje dopiero na warunkach wydania,
#   8. jedna wersja (K-A): VERSION = manifest.json wtyczki (funkcje i odmowa make-app.sh w etapie 1), main.js do bundla
#      wydania bez znacznika +noc, bez mapy źródeł i bez identyfikatora klienta Google (sprawdz_wtyczke_wydania).
# Kod 0 = wszystkie przypadki zielone. Prawdziwy porządek Sparkle potwierdza P5 (D4 §12.3) na dwóch betach.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"
source "$(dirname "$0")/release-appcast.sh"      # tylko funkcje (sprawdz_rosnaco, sprawdz_appcast, …)

PRZYPADKI=0; BLEDY=0
zle() { BLEDY=$((BLEDY + 1)); blad "$1"; }

# Polecenie ma skończyć się kodem <kod>; przy wzorcu (ERE) jego wyjście (stdout + stderr) musi go zawierać.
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

# Wynik polecenia ma być równy oczekiwanemu (kod 0).
rowne() {  # <opis> <oczekiwane> <polecenie…>
  local opis=$1 want=$2 got rc=0
  shift 2; PRZYPADKI=$((PRZYPADKI + 1))
  got=$("$@" 2>/dev/null) || rc=$?
  if [ $rc -ne 0 ]; then zle "$opis: kod $rc, oczekiwane „${want}”"
  elif [ "$got" != "$want" ]; then zle "$opis: „${got}” ≠ „${want}”"; fi
}

# Polecenie ma odmówić (kod ≠ 0) i niczego nie wypisać na stdout.
odmowa() {  # <opis> <polecenie…>
  local opis=$1 got rc=0
  shift; PRZYPADKI=$((PRZYPADKI + 1))
  got=$("$@" 2>/dev/null) || rc=$?
  if [ $rc -eq 0 ]; then zle "$opis: przyjęte („${got}”), oczekiwana odmowa"
  elif [ -n "$got" ]; then zle "$opis: odmowa z wynikiem na stdout („${got}”)"; fi
}

# a < b ściśle, i symetrycznie b > a.
mniejsza() {  # <opis> <a> <b>
  rowne "$1: $2 < $3" -1 porownaj_wersje "$2" "$3"
  rowne "$1: $3 > $2" 1 porownaj_wersje "$3" "$2"
}

krok "1. wersja_cfbundle — tabela D4 §10.6"
#           VERSION       N  format 4    format 9 (XXYYZZNNN)
TABELA="1.0.0-beta.1  1  1.0.0.1    10000001
1.0.0-beta.2  2  1.0.0.2    10000002
1.0.0         3  1.0.0.3    10000003
1.0.1         4  1.0.1.4    10001004
1.1.0-beta.1  5  1.1.0.5    10100005
1.0.2         6  1.0.2.6    10002006"
while read -r v n f4 f9; do
  rowne "wersja_cfbundle $v $n (format 4)" "$f4" wersja_cfbundle "$v" "$n" 4
  rowne "wersja_cfbundle $v $n (format 9)" "$f9" wersja_cfbundle "$v" "$n" 9
done <<<"$TABELA"
rowne "format domyślny = FORMAT_CFBUNDLEVERSION ($FORMAT_CFBUNDLEVERSION)" "1.0.0.3" wersja_cfbundle 1.0.0 3
case "$FORMAT_CFBUNDLEVERSION" in 4|9) ;; *) zle "FORMAT_CFBUNDLEVERSION=$FORMAT_CFBUNDLEVERSION (dozwolone 4 albo 9)" ;; esac
info "$PRZYPADKI przypadków"

krok "2. Porządek: beta.1 < beta.2 < final < patch < next-beta (K0-08)"
for f in 4 9; do
  POPRZ=""; POPRZ_V=""
  while read -r v n f4 f9; do
    [ "$v" = 1.0.2 ] && break                                  # 1.0.2 (poprawka po becie 1.1) osobno niżej
    w=$(wersja_cfbundle "$v" "$n" "$f")
    if [ -n "$POPRZ" ]; then mniejsza "format $f, $POPRZ_V → $v" "$POPRZ" "$w"; fi
    rowne "format $f: $w = $w" 0 porownaj_wersje "$w" "$w"
    POPRZ=$w; POPRZ_V=$v
  done <<<"$TABELA"
done
# Poprawka starszej linii po becie nowszej: tester bety nie dostaje cofnięcia, klient kanału domyślnego dostaje patch.
mniejsza "poprawka 1.0.2 po becie 1.1 (format 4)" 1.0.2.6 1.1.0.5
mniejsza "poprawka 1.0.2 po becie 1.1 (format 9)" 10002006 10100005
mniejsza "klient 1.0.1 dostaje 1.0.2 (format 4)" 1.0.1.4 1.0.2.6
# Przejście formatu 4 → 9 rośnie (X ≥ 1 daje ≥ 10 000 000 w pierwszym członie), a 9 → 4 maleje — dlatego nigdy z powrotem.
mniejsza "przejście 4 → 9" 1.0.2.6 "$(wersja_cfbundle 1.0.3 7 9)"
mniejsza "przejście 4 → 9 z najwyższej wersji formatu 4" 99.99.99.999 "$(wersja_cfbundle 1.0.0 1 9)"
rowne "powrót 9 → 4 byłby spadkiem" 1 porownaj_wersje "$(wersja_cfbundle 1.0.3 7 9)" "$(wersja_cfbundle 1.0.3 8 4)"
info "$PRZYPADKI przypadków"

krok "3. Przypadki brzegowe"
# Numer budowy (D4 §5.2 etap 1: 1–999, żeby zapas XXYYZZNNN był możliwy; D4-21: liczba całkowita).
rowne "numer budowy 999" 1.0.0.999 wersja_cfbundle 1.0.0 999 4
rowne "numer budowy 999 w XXYYZZNNN" 10000999 wersja_cfbundle 1.0.0 999 9
for n in 0 1000 01 -1 1a "" " 1" "1 "; do odmowa "numer budowy „${n}”" wersja_cfbundle 1.0.0 "$n"; done
# VERSION = X.Y.Z albo X.Y.Z-beta.N (K0-08); przyrostek beta nie wchodzi do CFBundleVersion.
rowne "beta bez wpływu na CFBundleVersion" 1.0.0.7 wersja_cfbundle 1.0.0-beta.3 7
rowne "człony wielocyfrowe w formacie 4" 1.100.0.1 wersja_cfbundle 1.100.0 1 4
for v in 1.0 1.0.0.0 1.0.0-rc.1 1.0.0-beta 1.0.0-beta.0 1.0.0-beta.01 1.0.0-alpha.1 v1.0.0 01.0.0 1.00.0 \
         "1.0.0 " " 1.0.0" 1.0.0- 1..0 ""; do
  odmowa "VERSION „${v}”" wersja_cfbundle "$v" 1
done
# Zapas XXYYZZNNN: dwie cyfry na X, Y, Z — większe wartości nachodziłyby na sąsiedni człon.
rowne "XXYYZZNNN: maksimum 99.99.99 / 999" 999999999 wersja_cfbundle 99.99.99 999 9
for v in 100.0.0 1.100.0 1.0.100; do odmowa "XXYYZZNNN: $v (> 99)" wersja_cfbundle "$v" 1 9; done
odmowa "nieznany format 5" wersja_cfbundle 1.0.0 1 5
# Porównanie liczbowe, nie tekstowe; zera wiodące jak w Sparkle (liczba); dłuższa przy równym początku.
mniejsza "człon 9 < 10" 1.0.0.9 1.0.0.10
mniejsza "człon Y 9 < 10" 1.9.0.1 1.10.0.1
rowne "zera wiodące: 1.0.0.01 = 1.0.0.1" 0 porownaj_wersje 1.0.0.01 1.0.0.1
mniejsza "krótsza przy równym początku" 1.0.0 1.0.0.1
mniejsza "18 cyfr w członie" 999999999999999998 999999999999999999
for w in 1.0.0-beta.1 "" 1..0 1.0. .1 a.b "1.0 .1" 1234567890123456789; do
  odmowa "porownaj_wersje „${w}”" porownaj_wersje "$w" 1.0.0.1
  odmowa "porownaj_wersje (drugi argument) „${w}”" porownaj_wersje 1.0.0.1 "$w"
done
info "$PRZYPADKI przypadków"

krok "4. Pliki repo: VERSION i BUILDNUMBER (K0-08b)"
PRZYPADKI=$((PRZYPADKI + 1))
if V=$(wersja_repo) && N=$(numer_budowy_repo) && CFV=$(wersja_cfbundle "$V" "$N"); then
  ok "VERSION $V, BUILDNUMBER $N → CFBundleVersion $CFV"
else
  zle "VERSION/BUILDNUMBER w repo niepoprawne (komunikat wyżej)"
fi
# One version (K-A): VERSION = plugin version in the repo, and CFBundleVersion is above the last appcast release
# (1.1.0-beta.7, build 19) and above local builds numbered with a timestamp (1.1.0.202612041743).
PLUGIN_REPO="$EKRANIK_ROOT/../../core/packages/plugin"
if [ -f "$PLUGIN_REPO/manifest.json" ]; then
  kod "VERSION = manifest.json wtyczki w repo" 0 - wersja_wtyczki_rowna "$PLUGIN_REPO" "$(wersja_repo)"
  rowne "versions.json wtyczki w repo: najnowsza = VERSION" "$(wersja_repo)" najnowsza_wersja_wtyczki "$PLUGIN_REPO/versions.json"
fi
rowne "CFBundleVersion repo > 1.1.0.19 (appcast beta.7)" 1 porownaj_wersje "$(wersja_cfbundle "$(wersja_repo)" "$(numer_budowy_repo)")" 1.1.0.19
rowne "CFBundleVersion repo > 1.1.0.202612041743 (budowa lokalna)" 1 porownaj_wersje "$(wersja_cfbundle "$(wersja_repo)" "$(numer_budowy_repo)")" 1.1.0.202612041743

krok "5. sprawdz_rosnaco (release-appcast.sh, D4-21) — appcast-ok.xml: 1.1.0.5 (beta) i 1.0.1.4 (domyślny)"
TD="$EKRANIK_ROOT/scripts/testdata"; A="$TD/appcast-ok.xml"
TMPW=$(mktemp -d "${TMPDIR:-/tmp}/mo-test-wersje.XXXXXX"); trap 'rm -rf "$TMPW"' EXIT
rowne "numer_budowy_cfv 1.0.0.1" 1 numer_budowy_cfv 1.0.0.1
rowne "numer_budowy_cfv 1.1.0.999" 999 numer_budowy_cfv 1.1.0.999
rowne "numer_budowy_cfv XXYYZZNNN 10002006" 6 numer_budowy_cfv 10002006
for w in 1.0.0 1.0.0.0 1.0.0.1000 1.0.0-beta.1 10002000 "" 1.0.0.1.2; do odmowa "numer_budowy_cfv „${w}”" numer_budowy_cfv "$w"; done
kod "cfv_zgodny 1.0.0-beta.1 / 1.0.0.1" 0 - cfv_zgodny 1.0.0-beta.1 1.0.0.1
kod "cfv_zgodny 1.0.2 / 10002006 (format 9)" 0 - cfv_zgodny 1.0.2 10002006
kod "cfv_zgodny 1.0.0 / 1.0.1.3" 1 - cfv_zgodny 1.0.0 1.0.1.3
kod "cfv_zgodny 1.1.0-beta.1 / 10000005" 1 - cfv_zgodny 1.1.0-beta.1 10000005
kod "pierwsze wydanie (brak pliku appcastu)" 0 'pierwsze wydanie' sprawdz_rosnaco "$TMPW/brak.xml" beta 1.0.0.1
kod "pierwsze wydanie (-)" 0 'pierwsze wydanie' sprawdz_rosnaco - "" 1.0.0.1
kod "beta 1.1.0.7 po becie 1.1.0.5" 0 'rośnie względem appcastu' sprawdz_rosnaco "$A" beta 1.1.0.7
kod "beta 1.2.0.6" 0 - sprawdz_rosnaco "$A" beta 1.2.0.6
kod "poprawka 1.0.2.6 po becie 1.1.0.5 (D4 §10.6 wiersz 6)" 0 - sprawdz_rosnaco "$A" "" 1.0.2.6
kod "wydanie 1.1.0.6 (kanał domyślny, nowsze od bety)" 0 - sprawdz_rosnaco "$A" "" 1.1.0.6
kod "format 9: 1.0.2 nr 6 = 10002006" 0 - sprawdz_rosnaco "$A" "" 10002006
kod "ta sama beta 1.1.0.5" 1 'już jest w appcaście' sprawdz_rosnaco "$A" beta 1.1.0.5
kod "to samo wydanie 1.0.1.4" 1 'już jest w appcaście' sprawdz_rosnaco "$A" "" 1.0.1.4
kod "beta 1.1.0.4 starsza od bety 1.1.0.5" 1 'ostatnia pozycja kanału beta jest nowsza' sprawdz_rosnaco "$A" beta 1.1.0.4
kod "wydanie 1.0.0.6 < 1.0.1.4 mimo numeru 6" 1 'ostatnia pozycja kanału domyślny jest nowsza' sprawdz_rosnaco "$A" "" 1.0.0.6
kod "numer budowy nie podbity: 1.0.3.5" 1 'BUILDNUMBER nie podbity' sprawdz_rosnaco "$A" "" 1.0.3.5
kod "numer budowy nie podbity: beta 1.2.0.5" 1 'BUILDNUMBER nie podbity' sprawdz_rosnaco "$A" beta 1.2.0.5
kod "numer budowy zmalał: 1.2.0.3" 1 'BUILDNUMBER nie podbity albo zmalał' sprawdz_rosnaco "$A" "" 1.2.0.3
kod "zły kanał „alfa”" 2 - sprawdz_rosnaco "$A" alfa 1.1.0.7
kod "CFBundleVersion z przyrostkiem -beta" 2 - sprawdz_rosnaco "$A" beta 1.1.0-beta.2
kod "numer budowy 0" 2 - sprawdz_rosnaco "$A" beta 1.1.0.0
# Appcasty bez podpisu w katalogu tymczasowym: sprawdz_rosnaco czyta tylko wersje i kanały (podpis: sprawdz_appcast).
poz() {  # <shortVersionString> <version> [kanał]
  printf '<item><title>%s</title>%s<sparkle:version>%s</sparkle:version><sparkle:shortVersionString>%s</sparkle:shortVersionString></item>' \
    "$1" "${3:+<sparkle:channel>$3</sparkle:channel>}" "$2" "$1"
}
appcast() { printf '<?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel><title>moduleONE</title>%s</channel></rss>\n' "$*"; }
appcast "$(poz 1.0.1 1.0.1.4)" "$(poz 1.0.0-beta.2 1.0.0.2 beta)" > "$TMPW/b.xml"
kod "beta 1.0.0.5 starsza od wydania 1.0.1.4 → ostrzeżenie" 0 'nie jest nowsza od wersji domyślnej 1.0.1.4' sprawdz_rosnaco "$TMPW/b.xml" beta 1.0.0.5
kod "beta 1.1.0.5 nowsza od wydania → bez ostrzeżenia" 0 - sprawdz_rosnaco "$TMPW/b.xml" beta 1.1.0.5
PRZYPADKI=$((PRZYPADKI + 1))
if sprawdz_rosnaco "$TMPW/b.xml" beta 1.1.0.5 2>/dev/null | grep -q 'nie jest nowsza'; then zle "ostrzeżenie o becie przy becie nowszej od wydania"; fi
appcast "$(poz 1.0.1 1.0.1.4)" "$(poz 1.1.0-beta.1 1.1.0.5 nightly)" > "$TMPW/n.xml"
kod "kanał „nightly” w appcaście" 1 'spoza \{beta, domyślny\}' sprawdz_rosnaco "$TMPW/n.xml" "" 1.0.2.6
printf '<rss><channel>\n' > "$TMPW/zepsuty.xml"
kod "uszkodzony XML appcastu" 2 'niepoprawny XML' sprawdz_rosnaco "$TMPW/zepsuty.xml" "" 1.0.2.6
appcast "$(poz 1.0.1 1.0.1)" > "$TMPW/w.xml"
kod "pozycja z CFBundleVersion spoza formatów 4 i 9" 1 - sprawdz_rosnaco "$TMPW/w.xml" "" 1.0.2.6
kod "wiersz poleceń: --sprawdz-rosnaco beta 1.1.0.7" 0 'rośnie' "$EKRANIK_ROOT/scripts/release-appcast.sh" --sprawdz-rosnaco "$A" beta 1.1.0.7
kod "wiersz poleceń: --sprawdz-rosnaco domyslny 1.0.1.4" 1 'już jest' "$EKRANIK_ROOT/scripts/release-appcast.sh" --sprawdz-rosnaco "$A" domyslny 1.0.1.4
kod "wiersz poleceń: --sprawdz-rosnaco nieznany kanał" 2 - "$EKRANIK_ROOT/scripts/release-appcast.sh" --sprawdz-rosnaco "$A" stabilny 1.0.2.6
info "$PRZYPADKI przypadków"

krok "6. sprawdz_appcast (release-appcast.sh, D4 §10.5) — wzorce scripts/testdata, klucz TESTOWY"
KT=$(klucz_publiczny "$TD/appcast-klucz-testowy.xml")
OBCY=11qYAYKxCrfVS/7TyWQHOg7hcvPaliMlrwIaaPcHURo=      # RFC 8032, test 1: poprawny klucz Ed25519, ale nie ten
PRZYPADKI=$((PRZYPADKI + 1))
[ "$(/usr/libexec/PlistBuddy -c 'Print :MOKluczTestowy' "$TD/appcast-klucz-testowy.xml" 2>/dev/null)" = true ] \
  || zle "appcast-klucz-testowy.xml bez znacznika MOKluczTestowy"
PRZYPADKI=$((PRZYPADKI + 1))
if KP=$(klucz_publiczny "$EKRANIK_ROOT/Resources/Info.plist" 2>/dev/null) && [ "$KP" = "$KT" ]; then
  zle "Resources/Info.plist ma KLUCZ TESTOWY z scripts/testdata — to nie może trafić do wydania"
fi
kod "appcast-ok.xml, klucz testowy" 0 'podpis kanału \(sparkle-signatures\): [0-9]+, klucz' sprawdz_appcast "$A" "$KT"
kod "appcast-ok.xml, bez weryfikacji klucza (-)" 0 'bez weryfikacji klucza' sprawdz_appcast "$A" -
kod "appcast-ok.xml, inny klucz publiczny" 1 'podpis kanału nie zgadza się z kluczem' sprawdz_appcast "$A" "$OBCY"
kod "appcast-zly.xml (podpis kanału poprawny, struktura zła)" 1 'podpis kanału \(sparkle-signatures\): [0-9]+, klucz' sprawdz_appcast "$TD/appcast-zly.xml" "$KT"
ZLY=$(sprawdz_appcast "$TD/appcast-zly.xml" "$KT" 2>&1 || true)
for wz in 'wersja beta bez sparkle:channel beta' 'length „0”' 'element sparkle:hardwareRequirements ≠ dokładnie 1×' \
          'url „https://github\.com/' 'sparkle:edSignature „' 'minimumSystemVersion „13\.0”' 'hardwareRequirements „” ≠ arm64' \
          'sparkle:version 1\.0\.1\.3 nie pasuje do shortVersionString 1\.0\.0' 'sparkle:deltas' 'więcej niż jedna pozycja kanału domyślny'; do
  PRZYPADKI=$((PRZYPADKI + 1))
  grep -Eq -- "$wz" <<<"$ZLY" || zle "appcast-zly.xml: brak zgłoszenia „${wz}”"
done
# Mutacje wzorca poprawnego (katalog tymczasowy): każda zmiana bajtu po podpisie łamie podpis kanału.
sed 's/length="12980"/length="12981"/' "$A" > "$TMPW/m-length.xml"
kod "zmieniona długość po podpisie, klucz testowy" 1 'podpis kanału nie zgadza się' sprawdz_appcast "$TMPW/m-length.xml" "$KT"
kod "zmieniona długość po podpisie, bez klucza (sama struktura przechodzi)" 0 - sprawdz_appcast "$TMPW/m-length.xml" -
sed '/<!-- sparkle-signatures:/,$d' "$A" > "$TMPW/m-bez-podpisu.xml"
kod "bez bloku podpisu kanału" 1 'brak podpisu kanału' sprawdz_appcast "$TMPW/m-bez-podpisu.xml" -
{ cat "$A"; sed -n '/<!-- sparkle-signatures:/,$p' "$A"; } > "$TMPW/m-dwa-podpisy.xml"
kod "dwa bloki podpisu kanału" 1 'więcej niż jeden blok' sprawdz_appcast "$TMPW/m-dwa-podpisy.xml" -
sed -E 's/^length: ([0-9]+)$/length: 1\1/' "$A" > "$TMPW/m-zla-dlugosc.xml"
kod "length w bloku podpisu ≠ bajty przed blokiem" 1 'liczba bajtów przed blokiem' sprawdz_appcast "$TMPW/m-zla-dlugosc.xml" -
printf 'to nie jest XML\n' > "$TMPW/m-tekst.xml"
kod "plik nie-XML" 1 'niepoprawny XML' sprawdz_appcast "$TMPW/m-tekst.xml" -
kod "zła liczba argumentów" 2 - sprawdz_appcast "$A"
kod "zły format klucza" 2 - sprawdz_appcast "$A" "nie-klucz"
kod "wiersz poleceń: --sprawdz appcast-ok.xml --klucz (testowy)" 0 'klucz TESTOWY' \
  "$EKRANIK_ROOT/scripts/release-appcast.sh" --sprawdz "$A" --klucz "$TD/appcast-klucz-testowy.xml"
kod "wiersz poleceń: --sprawdz appcast-zly.xml --klucz (testowy)" 1 'ERROR' \
  "$EKRANIK_ROOT/scripts/release-appcast.sh" --sprawdz "$TD/appcast-zly.xml" --klucz "$TD/appcast-klucz-testowy.xml"
kod "wiersz poleceń: --sprawdz appcast-ok.xml --bez-klucza" 0 - "$EKRANIK_ROOT/scripts/release-appcast.sh" --sprawdz "$A" --bez-klucza
info "$PRZYPADKI przypadków"

krok "7. Build bez sterownika (WP-PAKIET P-5) — atrapa vendor/ bez UsbDisplayV1.2.0.pkg"
AV="$TMPW/vendor"; AL="$TMPW/vendor.lock"
mkdir -p "$AV/node/bin" "$AV/Sparkle-2.10.1"
printf 'atrapa node-tar\n' > "$AV/node-v24.22.1-darwin-arm64.tar.xz"
printf 'atrapa node\n' > "$AV/node/bin/node"; printf 'atrapa licencja node\n' > "$AV/node/LICENSE"
printf 'atrapa sparkle\n' > "$AV/Sparkle-2.10.1.tar.xz"; printf 'atrapa licencja sparkle\n' > "$AV/Sparkle-2.10.1/LICENSE"
SH_SP=$(sha256_pliku "$AV/Sparkle-2.10.1.tar.xz"); printf '%s\n' "$SH_SP" > "$AV/Sparkle-2.10.1/.archive-sha256"
{
  printf '%s 24.22.1 node-v24.22.1-darwin-arm64.tar.xz %s atrapa\n' node-tar "$(sha256_pliku "$AV/node-v24.22.1-darwin-arm64.tar.xz")"
  printf '%s 24.22.1 node/bin/node %s atrapa\n' node-bin "$(sha256_pliku "$AV/node/bin/node")"
  printf '%s n/d n/d %s atrapa\n' node-gpg-key 5BE8A3F6C8A5C01D106C0AD820B1A390B168D356
  printf '%s 24.22.1 node/LICENSE %s atrapa\n' license-node "$(sha256_pliku "$AV/node/LICENSE")"
  printf '%s 2.10.1 Sparkle-2.10.1.tar.xz %s atrapa\n' sparkle "$SH_SP"
  printf '%s 2.10.1 Sparkle-2.10.1/LICENSE %s atrapa\n' license-sparkle "$(sha256_pliku "$AV/Sparkle-2.10.1/LICENSE")"
  awk '$1 == "usbdisplay-pkg"' "$EKRANIK_ROOT/scripts/vendor.lock"
} > "$AL"
sv() {  # <vendor> <lock> <0|1> — sprawdz_vendor z lib-app.sh na atrapie
  local VENDOR=$1 LOCK=$2 MO_BEZ_STEROWNIKA=$3
  sprawdz_vendor
}
kod "sprawdz_vendor: atrapa bez pkg, MO_BEZ_STEROWNIKA=1" 0 'usbdisplay-pkg +— skipped' sv "$AV" "$AL" 1
kod "sprawdz_vendor: atrapa bez pkg, ze sterownikiem" 1 'usbdisplay-pkg +UsbDisplayV1\.2\.0\.pkg — file missing' sv "$AV" "$AL" 0
kod "sprawdz_vendor: brak pkg podpowiada --bez-sterownika" 1 'make-app\.sh --bez-sterownika' sv "$AV" "$AL" 0
kod "sprawdz_vendor: brak vendor/, bez sterownika" 3 'fetch-vendor\.sh --bez-sterownika' sv "$TMPW/nie-ma" "$AL" 1
FV="$EKRANIK_ROOT/scripts/fetch-vendor.sh"
kod "fetch-vendor.sh --sprawdz --bez-sterownika (atrapa)" 0 'vendor/ matches vendor\.lock' \
  env MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" "$FV" --sprawdz --bez-sterownika
kod "fetch-vendor.sh --sprawdz bez flagi (atrapa bez pkg)" 1 'file missing' \
  env MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" "$FV" --sprawdz
kod "fetch-vendor.sh: MO_BEZ_STEROWNIKA=1 z otoczenia bez flagi nie zmienia trybu" 1 'file missing' \
  env MO_BEZ_STEROWNIKA=1 MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" "$FV" --sprawdz
kod "fetch-vendor.sh --bez-sterownika --pkg (wykluczają się)" 2 'exclude each other' \
  env MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" "$FV" --sprawdz --bez-sterownika --pkg "$TMPW/x.pkg"
MA="$EKRANIK_ROOT/scripts/make-app.sh"
# Atrapa źródła instalatora (WP-ENABLER K-1): make-app.sh bez enabler/bin/modularos-setup odmawia już w etapie 1.
mkdir -p "$TMPW/enabler/bin" "$TMPW/enabler/vault/starter"
printf '#!/bin/bash\n' > "$TMPW/enabler/bin/modularos-setup"
for s in $ENABLER_SKRYPTY_VAULTA; do printf '#!/bin/bash\n' > "$TMPW/enabler/vault/$s"; done
export MO_ENABLER_DIR="$TMPW/enabler"
# Release without the display maker's driver (stable channel): devid accepts the flag and stops only on the release
# conditions (here: the template Sparkle key), before writing anything.
kod "make-app.sh --podpis devid --bez-sterownika: flaga przyjęta, stop na warunkach wydania" 1 'needs a real SUPublicEDKey' \
  env MODULEONE_TEAM_ID=ABCDE12345 MODULEONE_SIGN_ID="Developer ID Application: Atrapa (ABCDE12345)" \
  "$MA" --podpis devid --bez-sterownika --wyjscie "$TMPW/ma-devid" --core "$TMPW/brak-core"
PRZYPADKI=$((PRZYPADKI + 1))
[ ! -e "$TMPW/ma-devid" ] || zle "make-app.sh devid --bez-sterownika zostawił katalog wyjściowy"
kod "make-app.sh --podpis adhoc --bez-sterownika: etap 2 przechodzi bez pkg (stop na etapie 4)" 1 'skipped \(build without the driver.*|missing .*brak-core/packages/daemon/package\.json' \
  env MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" "$MA" --podpis adhoc --bez-sterownika --wyjscie "$TMPW/ma-adhoc" --core "$TMPW/brak-core"
PRZYPADKI=$((PRZYPADKI + 1))
grep -q '"Notch only" build, without the display driver' "$TMPW/ma-adhoc/make-app-interrupted.log" 2>/dev/null \
  && grep -q '4\. Daemon' "$TMPW/ma-adhoc/make-app-interrupted.log" \
  || zle "make-app.sh adhoc --bez-sterownika nie doszedł do etapu 4 z ostrzeżeniem o buildzie bez sterownika"
printf '#!/bin/sh\necho '"'"'  1) 1111111111111111111111111111111111111111 "Atrapa Local Signing" (CSSMERR_TP_NOT_TRUSTED)'"'"'\n' > "$TMPW/security"
chmod +x "$TMPW/security"
kod "make-app.sh --podpis lokalny --bez-sterownika: argumenty i etap 2 przechodzą (stop na etapie 4)" 1 'missing .*brak-core/packages/daemon/package\.json' \
  env MO_SECURITY="$TMPW/security" MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" \
  "$MA" --podpis lokalny "Atrapa Local Signing" --bez-sterownika --wyjscie "$TMPW/ma-lokalny" --core "$TMPW/brak-core"
kod "make-app.sh bez flagi: brak pkg nadal przerywa etap 2" 1 'vendor/ does not match vendor\.lock.*--bez-sterownika' \
  env MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" "$MA" --podpis adhoc --wyjscie "$TMPW/ma-ze" --core "$TMPW/brak-core"
PRZYPADKI=$((PRZYPADKI + 1))
if grep -q '4\. Daemon' "$TMPW/ma-ze/make-app-interrupted.log" 2>/dev/null; then zle "make-app.sh bez flagi doszedł do etapu 4 mimo braku pkg"; fi
info "$PRZYPADKI przypadków"

krok "8. Jedna wersja (K-A): wtyczka = VERSION, bundel z budowy wydania wtyczki"
AP="$TMPW/wtyczka"; mkdir -p "$AP"
for f in styles.css mcp-server.js; do printf 'x\n' > "$AP/$f"; done
printf '{"id":"modular-context","version":"2.6.0"}\n' > "$AP/manifest.json"
printf '{"2.5.0":"0.15.0","2.6.0":"0.15.0"}\n' > "$AP/versions.json"
printf 'var MC_BUILD="2.6.0";\n' > "$AP/main.js"
kod "wersja_wtyczki_rowna: 2.6.0 = 2.6.0" 0 - wersja_wtyczki_rowna "$AP" 2.6.0
kod "wersja_wtyczki_rowna: VERSION 2.6.1 ≠ wtyczka 2.6.0" 1 'apps/macos/VERSION is 2\.6\.1, but the plugin manifest\.json has 2\.6\.0' \
  wersja_wtyczki_rowna "$AP" 2.6.1
kod "wersja_wtyczki_rowna: beta aplikacji ≠ wydanie wtyczki" 1 'one version' wersja_wtyczki_rowna "$AP" 2.6.0-beta.1
kod "wersja_wtyczki_rowna: brak manifest.json" 1 'could not read the plugin version' wersja_wtyczki_rowna "$TMPW/nie-ma" 2.6.0
kod "sprawdz_wtyczke bez VERSION (jak dotąd)" 0 - sprawdz_wtyczke "$AP"
kod "sprawdz_wtyczke z VERSION równą" 0 - sprawdz_wtyczke "$AP" 2.6.0
kod "sprawdz_wtyczke z VERSION inną" 1 'one version' sprawdz_wtyczke "$AP" 2.7.0
kod "sprawdz_wtyczke_wydania: main.js z budowy wydania" 0 - sprawdz_wtyczke_wydania "$AP"
printf 'var MC_BUILD="2.6.0+noc.20261207-1200.abc1234";\n' > "$AP/main.js"
kod "sprawdz_wtyczke_wydania: znacznik +noc = odmowa" 1 'build tag \+noc' sprawdz_wtyczke_wydania "$AP"
printf 'var a=1;\n//# sourceMappingURL=data:application/json;base64,e30=\n' > "$AP/main.js"
kod "sprawdz_wtyczke_wydania: mapa źródeł w main.js = odmowa" 1 'inline source map' sprawdz_wtyczke_wydania "$AP"
# Stand-in client ID, put together at run time (the hygiene scan refuses the whole literal in the repo).
ATRAPA_KLIENTA="$(printf '%s-%s.apps.%s' 123456789012 abcdefghijklmnopqrstuvwxyz012345 googleusercontent.com)"
printf 'var MC_BUILD="2.6.0";var c="%s";\n' "$ATRAPA_KLIENTA" > "$AP/main.js"
kod "sprawdz_wtyczke_wydania: identyfikator klienta Google w main.js = odmowa" 1 'Google OAuth client ID built in' \
  sprawdz_wtyczke_wydania "$AP"
if sprawdz_wtyczke_wydania "$AP" 2>&1 | grep -qF "$ATRAPA_KLIENTA"; then zle "sprawdz_wtyczke_wydania wypisał identyfikator klienta"; fi
PRZYPADKI=$((PRZYPADKI + 1))
printf 'var MC_BUILD="2.6.0";var p="xxx.apps.googleusercontent.com";\n' > "$AP/main.js"
kod "sprawdz_wtyczke_wydania: sama podpowiedź xxx.apps.googleusercontent.com przechodzi" 0 - sprawdz_wtyczke_wydania "$AP"
# make-app.sh: a plugin version other than VERSION is refused in step 1, before building (stand-in core, manifest only).
mkdir -p "$TMPW/core-inna/packages/plugin"
printf '{"id":"modular-context","version":"0.0.1"}\n' > "$TMPW/core-inna/packages/plugin/manifest.json"
kod "make-app.sh: wtyczka 0.0.1 ≠ VERSION — odmowa w etapie 1" 1 'one version: apps/macos/VERSION is .*, but the plugin manifest\.json has 0\.0\.1' \
  env MO_VENDOR_DIR="$AV" MO_VENDOR_LOCK="$AL" "$MA" --podpis adhoc --bez-sterownika --wyjscie "$TMPW/ma-wersja" --core "$TMPW/core-inna"
PRZYPADKI=$((PRZYPADKI + 1))
if grep -q '2\. Vendor' "$TMPW/ma-wersja/make-app-interrupted.log" 2>/dev/null; then zle "make-app.sh z inną wersją wtyczki doszedł do etapu 2"; fi
info "$PRZYPADKI przypadków"

krok "Wynik"
if [ $BLEDY -eq 0 ]; then
  ok "test-wersje: $PRZYPADKI przypadków, 0 błędów"
  exit 0
fi
blad "test-wersje: $PRZYPADKI przypadków, błędów: $BLEDY"
exit 1
