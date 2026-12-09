#!/bin/bash
# Appcast wydania moduleONE i polecenia przesyłu do R2 (D4 v2 §10.4–§10.6, §13, §15; K0-07, K0-08, K0-08b, K0-10,
# K0-11; D4-20, D4-21, D4-22). WP3-07. Wydanie uruchamia WYŁĄCZNIE właściciel, po scripts/notarize.sh: generate_appcast
# podpisuje appcast kluczem EdDSA z pęku kluczy (G1). Skrypt NIC nie wysyła — polecenia przesyłu (aws s3, rclone)
# i kontroli (curl -sI) tylko drukuje; przesyła właściciel (D4-20, D4 §15). Bez tagów i wydań w gicie (K0-10).
#
# Użycie:
#   scripts/release-appcast.sh <katalog wydania>          np. dist/moduleONE/1.0.0-beta.1-1 (po scripts/notarize.sh)
#       kontrole wydania (bilet, Gatekeeper, syspolicy_check distribution — sieć) → sprawdz_rosnaco → przytnij_katalog
#       → generate_appcast [--channel beta] → sprawdz_appcast → dist/appcast-historia/ → drukuj_polecenia_przesylu
#   scripts/release-appcast.sh --cofnij [<CFBundleVersion>]
#       bez argumentu: appcasty w dist/appcast-historia/; z argumentem: polecenia przywrócenia tego appcastu (D4 §13)
#   scripts/release-appcast.sh --sprawdz <appcast.xml> [--klucz <Info.plist | .app | plist> | --bez-klucza]
#       sama kontrola appcastu, offline: struktura pozycji, kanały, długości, podpisy EdDSA; klucz domyślnie
#       SUPublicEDKey z Resources/Info.plist (--bez-klucza: bez weryfikacji kryptograficznej podpisu kanału)
#   scripts/release-appcast.sh --sprawdz-rosnaco <appcast.xml> <beta|domyslny> <CFBundleVersion>
#       czy nowy CFBundleVersion rośnie względem appcastu (D4-21); woła to też make-app.sh --podpis devid
# Zmienne: MODULEONE_TEAM_ID (gdy ustawiona — musi się zgadzać z podpisem aplikacji), MO_R2_KONTO (identyfikator konta
#   Cloudflare w adresie R2), MO_R2_KUBEL (moduleone-updates), MO_R2_PROFIL (profil aws, moduleone-r2),
#   MO_RCLONE_ZDALNY (r2), MO_SPARKLE_KONTO (konto klucza w pęku; domyślnie to samo co generate_keys).
#   Wyłącznie testy, nigdy przy wydaniu: MO_DIST (zamiast <ekranik>/dist), MO_SPARKLE_KLUCZ_PLIK (plik klucza
#   TESTOWEGO dla generate_appcast --ed-key-file zamiast pęku kluczy).
# Katalogi: dist/appcast/ — roboczy: appcast.xml (ostatni wygenerowany) + DMG i notatki .html bieżących pozycji (bez DMG
# generate_appcast traci pozycję, bez .html kasuje jej osadzone notatki — WP3-07); old_updates/ — pozycje zastąpione,
# nigdy do przesyłu. dist/appcast-historia/<CFBundleVersion>.xml — appcast po każdym wydaniu (D4 §13, --cofnij).
# Plik można dołączyć przez `source` (scripts/test-wersje.sh) — wtedy tylko definiuje funkcje.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib-app.sh"

MO_URL_WYDAN="https://moduleone.receptionos.com/"          # stary tor R2 (D4-13); wydania idą przez GitHub (kanaly-wydania.tsv)
MO_SPARKLE_NS="http://www.andymatuschak.org/xml-namespaces/sparkle"
MO_MIN_SYSTEM="14.0"                                         # LSMinimumSystemVersion (D4 §6) → sparkle:minimumSystemVersion
DIST_ROOT="${MO_DIST:-$EKRANIK_ROOT/dist}"
APPCAST_DIR="$DIST_ROOT/appcast"
HISTORIA_DIR="$DIST_ROOT/appcast-historia"
_T_PRZEBIEGU=""                                               # katalog bieżącego przebiegu generate_appcast (pułapka EXIT)
_LOG_WLACZONY=0                                               # wydaj: stdout/stderr przez tee do release-appcast.log
KLUCZ_TESTOWY_PLIK="$EKRANIK_ROOT/scripts/testdata/appcast-klucz-testowy.xml"   # klucz publiczny wzorców testowych
RE_KLUCZ_PUB='^[A-Za-z0-9+/]{43}=$'                          # Ed25519: 32 B w base64
RE_PODPIS_ED='^[A-Za-z0-9+/]{86}==$'                         # Ed25519: 64 B w base64
RE_PLIK_DMG='^moduleONE-[0-9A-Za-z.+-]+\.dmg$'
XMLLINT=/usr/bin/xmllint
[ -x "$XMLLINT" ] || XMLLINT=$(command -v xmllint 2>/dev/null || echo /usr/bin/xmllint)

# ── XML appcastu (xmllint --xpath; przestrzeń nazw Sparkle przez local-name/namespace-uri) ─────────────────────
_xp() { "$XMLLINT" --nonet --xpath "$2" "$1" 2>/dev/null || true; }   # <plik> <XPath> → wynik albo pusto
_xml_ok() { "$XMLLINT" --nonet --noout "$1" >/dev/null 2>&1; }
_sp() { printf "*[local-name()='%s' and namespace-uri()='%s']" "$1" "$MO_SPARKLE_NS"; }   # element sparkle:<nazwa>
_ile_pozycji() { _xp "$1" 'count(/rss/channel/item)'; }
_pole() { _xp "$1" "string(/rss/channel/item[$2]/$(_sp "$3"))"; }    # <plik> <nr> <nazwa elementu sparkle:>
_ile() { _xp "$1" "count(/rss/channel/item[$2]/$3)"; }                # <plik> <nr> <ścieżka względem pozycji>
_atr() { _xp "$1" "string(/rss/channel/item[$2]/enclosure/@$3)"; }   # <plik> <nr> url|length|type
_podpis_poz() { _xp "$1" "string(/rss/channel/item[$2]/enclosure/@*[local-name()='edSignature' and namespace-uri()='$MO_SPARKLE_NS'])"; }
_pozycja_xml() { _xp "$1" "/rss/channel/item[$(_sp version)='$2']"; }   # serializacja pozycji o wersji $2 (sprawdzonej)
_kanal_nazwa() { if [ -n "${1-}" ]; then echo "$1"; else echo domyślny; fi; }

# ── Wersje (D4 §10.6, K0-08) ──────────────────────────────────────────────────────────────────────────────────
# Numer budowy N z CFBundleVersion: format 4 (X.Y.Z.N) → N, format 9 (XXYYZZNNN) → reszta z dzielenia przez 1000.
numer_budowy_cfv() {  # <CFBundleVersion>
  local v=${1-} n
  if [[ $v =~ ^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}\.([0-9]{1,3})$ ]]; then n=$((10#${BASH_REMATCH[1]}))
  elif [[ $v =~ ^[1-9][0-9]{0,8}$ ]]; then n=$((10#$v % 1000))
  else blad "CFBundleVersion „${v}” — oczekiwane X.Y.Z.N albo XXYYZZNNN (D4 §10.6)"; return 2; fi
  [ "$n" -ge 1 ] && [ "$n" -le 999 ] || { blad "CFBundleVersion „${v}”: numer budowy $n spoza 1–999"; return 2; }
  echo "$n"
}
# CFBundleVersion zgodny z CFBundleShortVersionString: ten sam wynik wersja_cfbundle w tym samym formacie.
cfv_zgodny() {  # <VERSION> <CFBundleVersion>
  local n f
  n=$(numer_budowy_cfv "${2-}" 2>/dev/null) || return 1
  case "$2" in *.*) f=4 ;; *) f=9 ;; esac
  [ "$(wersja_cfbundle "${1-}" "$n" "$f" 2>/dev/null)" = "$2" ]
}

# ── Podpisy EdDSA (Ed25519, node z vendor/) ───────────────────────────────────────────────────────────────────
# Sparkle 2.10.1 (sprawdzone kluczem testowym w WP3-07): podpis kanału = komentarz na końcu pliku
# „<!-- sparkle-signatures:\nedSignature: <64 B base64>\nlength: <L>\n-->”, gdzie L = liczba bajtów przed komentarzem
# i podpis obejmuje dokładnie te L bajtów; sparkle:edSignature pozycji = podpis całego pliku DMG.
read -r -d '' _JS_EDDSA <<'JS' || true   # read -d '' zamiast $(cat <<…): bash 3.2 źle parsuje heredoc w $( )
const fs = require("fs"), crypto = require("crypto");
const [tryb, plik, a, b] = process.argv.slice(1);
const DER = Buffer.from("302a300506032b6570032100", "hex");   // nagłówek SPKI klucza publicznego Ed25519
const klucz = (k) => {
  const r = Buffer.from(k, "base64");
  if (r.length !== 32 || r.toString("base64") !== k) throw new Error("klucz publiczny EdDSA: oczekiwane 32 B w base64");
  return crypto.createPublicKey({ key: Buffer.concat([DER, r]), format: "der", type: "spki" });
};
const podpis = (p) => {
  const r = Buffer.from(p, "base64");
  if (r.length !== 64 || r.toString("base64") !== p) throw new Error("podpis EdDSA: oczekiwane 64 B w base64");
  return r;
};
try {
  const x = fs.readFileSync(plik);
  if (tryb === "feed") {
    const s = x.toString("latin1"), znak = "<!-- sparkle-signatures:";
    const i = s.indexOf(znak);
    if (i < 0) throw new Error("brak podpisu kanału (blok <!-- sparkle-signatures: … --> na końcu pliku; SURequireSignedFeed, K0-07)");
    if (s.indexOf(znak, i + 1) >= 0) throw new Error("więcej niż jeden blok sparkle-signatures");
    const m = s.slice(i).match(/^<!-- sparkle-signatures:\nedSignature: ([A-Za-z0-9+\/]+=*)\nlength: ([0-9]+)\n-->\n?$/);
    if (!m) throw new Error("blok sparkle-signatures w nieznanym formacie albo nie na końcu pliku");
    const L = Number(m[2]);
    if (L !== i) throw new Error("length " + L + " ≠ " + i + " (liczba bajtów przed blokiem podpisu)");
    const sig = podpis(m[1]);
    if (a === "-") { console.log("OK " + L + " (bez weryfikacji klucza)"); process.exit(0); }
    if (!crypto.verify(null, x.subarray(0, L), klucz(a), sig))
      throw new Error("podpis kanału nie zgadza się z kluczem publicznym (plik zmieniony po podpisie albo inny klucz)");
    console.log("OK " + L);
  } else if (tryb === "plik") {
    if (!crypto.verify(null, x, klucz(b), podpis(a)))
      throw new Error("sparkle:edSignature nie pasuje do pliku i klucza publicznego aplikacji");
    console.log("OK");
  } else throw new Error("nieznany tryb " + tryb);
} catch (e) { console.log("ERR " + e.message); process.exit(1); }
JS

# Node z vendor/ (suma w vendor.lock); bez vendor/ — node z PATH (wyłącznie testy w drzewie bez składników).
_node_narzedzie() {
  if [ -x "$VENDOR/node/bin/node" ]; then node_vendor "$@"; return; fi
  local n
  n=$(command -v node 2>/dev/null) || { echo "ERR brak node (vendor/node/bin/node ani node w PATH; scripts/fetch-vendor.sh)"; return 1; }
  env -i PATH=/usr/bin:/bin HOME="${TMPDIR:-/tmp}" LANG=C "$n" "$@"
}
eddsa() {  # feed <appcast> <klucz|-> | plik <plik> <podpis> <klucz> → „OK …” albo „ERR …” na stdout
  local r
  r=$(_node_narzedzie -e "$_JS_EDDSA" "$@" 2>&1) || true
  case "$r" in OK*) echo "$r" ;; ERR*) echo "$r"; return 1 ;; *) echo "ERR node: ${r:-brak wyniku}"; return 1 ;; esac
}

# SUPublicEDKey z plist (Info.plist aplikacji, szablon, wzorzec testowy) albo z bundla .app. Napis zastępczy → kod 1.
klucz_publiczny() {  # <Info.plist | .app | plist>
  local p=${1-} k
  if [ -d "$p" ]; then p="$p/Contents/Info.plist"; fi
  [ -f "$p" ] || { blad "klucz_publiczny: brak „${p}”"; return 2; }
  k=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$p" 2>/dev/null) || { blad "$p: brak SUPublicEDKey"; return 1; }
  [ "$k" != SET-KEY-FROM-generate_keys ] || { blad "$p: SUPublicEDKey = napis zastępczy (G1: generate_keys, D4 §10.3)"; return 1; }
  [[ $k =~ $RE_KLUCZ_PUB ]] || { blad "$p: SUPublicEDKey „${k}” — oczekiwany klucz publiczny Ed25519 (32 B w base64)"; return 1; }
  echo "$k"
}
# Klucz publiczny wzorców testowych (scripts/testdata) — nigdy w wydaniu. Pusto, gdy pliku brak.
klucz_testowy() { [ -f "$KLUCZ_TESTOWY_PLIK" ] && klucz_publiczny "$KLUCZ_TESTOWY_PLIK" 2>/dev/null || true; }

# ── sprawdz_rosnaco (D4-21, D4 §10.5) ─────────────────────────────────────────────────────────────────────────
# Nowy CFBundleVersion względem bieżącego appcastu: większy od każdej pozycji tego samego kanału (porownaj_wersje,
# porządek Sparkle), różny od każdej pozycji, numer budowy (globalny licznik BUILDNUMBER, D4-21) większy od numeru
# każdej pozycji. Beta nie nowsza od pozycji kanału domyślnego → ostrzeżenie (testerzy bety widzą też kanał domyślny
# i dostaną tamtą wersję). Brak appcastu = pierwsze wydanie. Kody: 0 · 1 odmowa · 2 złe wejście albo appcast.
sprawdz_rosnaco() {  # <appcast.xml|-> <beta|""> <CFBundleVersion>
  local f=${1-} kanal=${2-} cfv=${3-} nn n i v ch nv c zle=0 ile=0
  case "$kanal" in beta|"") ;; *) blad "sprawdz_rosnaco: kanał „${kanal}” (beta albo pusty = domyślny)"; return 2 ;; esac
  nn=$(numer_budowy_cfv "$cfv") || return 2
  if [ "$f" = - ] || [ ! -e "$f" ]; then
    info "brak appcastu (${f}) — pierwsze wydanie, nie ma z czym porównać $cfv"; return 0
  fi
  _xml_ok "$f" || { blad "$f: niepoprawny XML"; return 2; }
  n=$(_ile_pozycji "$f")
  for (( i = 1; i <= ${n:-0}; i++ )); do
    v=$(_pole "$f" $i version); ch=$(_pole "$f" $i channel); ile=$((ile + 1))
    case "$ch" in beta|"") ;; *) blad "pozycja ${v:-?}: kanał „${ch}” spoza {beta, domyślny}"; zle=1; continue ;; esac
    nv=$(numer_budowy_cfv "$v") || { zle=1; continue; }
    c=$(porownaj_wersje "$cfv" "$v") || { zle=1; continue; }
    if [ "$c" = 0 ]; then
      blad "CFBundleVersion $cfv już jest w appcaście (kanał $(_kanal_nazwa "$ch")) — nowa budowa = podbity BUILDNUMBER (D4-21)"; zle=1; continue
    fi
    if [ "$ch" = "$kanal" ] && [ "$c" != 1 ]; then
      blad "$cfv ≤ $v — ostatnia pozycja kanału $(_kanal_nazwa "$kanal") jest nowsza; Sparkle nie zaproponowałby tej wersji (D4-21)"; zle=1
    fi
    if [ "$nn" -le "$nv" ]; then
      blad "numer budowy $nn ≤ $nv ($v, kanał $(_kanal_nazwa "$ch")) — BUILDNUMBER nie podbity albo zmalał (D4-21: globalny licznik)"; zle=1
    fi
    if [ "$kanal" = beta ] && [ -z "$ch" ] && [ "$c" != 1 ]; then
      uwaga "beta $cfv nie jest nowsza od wersji domyślnej $v — testerzy bety (widzą też kanał domyślny) dostaną $v, nie tę betę"
    fi
  done
  [ $zle = 0 ] || return 1
  ok "$cfv (kanał $(_kanal_nazwa "$kanal"), numer budowy $nn) rośnie względem appcastu ($ile poz.)"
}

# ── sprawdz_appcast (D4 §10.4–§10.5, K0-07, K0-08) ────────────────────────────────────────────────────────────
# Tryb strukturalny (2 argumenty): każda pozycja ma dokładnie jeden sparkle:version (X.Y.Z.N albo XXYYZZNNN zgodny
# z shortVersionString), sparkle:shortVersionString (X.Y.Z albo X.Y.Z-beta.N), kanał beta dokładnie przy -beta.N,
# enclosure z url = https://moduleone.receptionos.com/moduleONE-<shortVersionString>.dmg, length > 0, type,
# sparkle:edSignature (Ed25519, 64 B), minimumSystemVersion 14.0, hardwareRequirements arm64; bez delt i DSA; najwyżej
# jedna pozycja na kanał (tylko bieżące, D4 §10.4), wersje bez powtórzeń; podpis kanału (SURequireSignedFeed)
# zweryfikowany kluczem (albo „-”: sam format bloku podpisu). Tryb wydania (7 argumentów) dodatkowo: nowa pozycja =
# VERSION/CFBundleVersion/kanał, length = rozmiar DMG, edSignature weryfikowany na DMG kluczem aplikacji, osadzone
# notatki; pozycje drugiego kanału z poprzedniego appcastu bajt w bajt bez zmian, pozycja tego kanału zastąpiona,
# nic spoza poprzedniego appcastu. Każde odstępstwo → kod 1, bez ręcznej edycji (podpis kanału, D4 §10.5).
sprawdz_appcast() {  # <appcast.xml> <klucz|-> [<przed.xml|-> <VERSION> <CFBundleVersion> <beta|""> <DMG>]
  local f=${1-} klucz=${2-} przed=${3-} ver=${4-} cfv=${5-} kanal=${6-} dmg=${7-}
  local zle=0 pelny=0 n i j=0 v sv ch t url len typ sig msv hw r wersje="" kanaly="" pn pv pch a b rozm opis
  case $# in 2) ;; 7) pelny=1 ;; *) blad "użycie: sprawdz_appcast <appcast> <klucz|-> [<przed|-> <VERSION> <CFBundleVersion> <beta|\"\"> <DMG>]"; return 2 ;; esac
  [ -f "$f" ] || { blad "sprawdz_appcast: brak pliku „${f}”"; return 2; }
  if [ "$klucz" != - ] && ! [[ $klucz =~ $RE_KLUCZ_PUB ]]; then blad "sprawdz_appcast: klucz „${klucz}” (32 B w base64 albo -)"; return 2; fi
  _xml_ok "$f" || { blad "$(basename "$f"): niepoprawny XML (xmllint)"; return 1; }
  [ "$(_xp "$f" 'count(/rss[@version="2.0"]/channel)')" = 1 ] || { blad "korzeń ≠ <rss version=\"2.0\"> z jednym <channel>"; zle=1; }
  n=$(_ile_pozycji "$f"); n=${n:-0}
  [ "$(_xp "$f" 'count(//item)')" = "$n" ] || { blad "pozycje <item> poza /rss/channel"; zle=1; }
  [ "$n" -ge 1 ] || { blad "appcast bez pozycji"; zle=1; }
  for (( i = 1; i <= n; i++ )); do
    v=$(_pole "$f" $i version); sv=$(_pole "$f" $i shortVersionString); ch=$(_pole "$f" $i channel)
    t="pozycja $i (${sv:-?} / ${v:-?})"
    for r in title pubDate "$(_sp version)" "$(_sp shortVersionString)" "$(_sp minimumSystemVersion)" "$(_sp hardwareRequirements)" enclosure; do
      [ "$(_ile "$f" $i "$r")" = 1 ] || { blad "$t: element $(sed -E "s/^\*\[local-name\(\)='([^']+)'.*/sparkle:\1/" <<<"$r") ≠ dokładnie 1×"; zle=1; }
    done
    if [[ $v =~ ^[0-9]+(\.[0-9]+)*$ ]] && poprawna_wersja "$sv"; then
      cfv_zgodny "$sv" "$v" || { blad "$t: sparkle:version $v nie pasuje do shortVersionString $sv (wersja_cfbundle, D4 §10.6)"; zle=1; }
      wersje="$wersje$v"$'\n'
    else
      blad "$t: sparkle:version „${v}” albo shortVersionString „${sv}” w złym formacie (K0-08)"; zle=1
    fi
    [ "$(_ile "$f" $i "$(_sp channel)")" -le 1 ] || { blad "$t: więcej niż jeden sparkle:channel"; zle=1; }
    case "$sv" in
      *-beta.*) [ "$ch" = beta ] || { blad "$t: wersja beta bez sparkle:channel beta (kanał „$(_kanal_nazwa "$ch")”; K0-08)"; zle=1; } ;;
      *) [ -z "$ch" ] && [ "$(_ile "$f" $i "$(_sp channel)")" = 0 ] || { blad "$t: wersja wydania w kanale „${ch}” (oczekiwany domyślny, bez sparkle:channel)"; zle=1; } ;;
    esac
    case "$ch" in beta) kanaly="${kanaly}beta"$'\n' ;; "") kanaly="${kanaly}domyslny"$'\n' ;; esac
    url=$(_atr "$f" $i url); len=$(_atr "$f" $i length); typ=$(_atr "$f" $i type); sig=$(_podpis_poz "$f" $i)
    [ "$url" = "${MO_URL_WYDAN}moduleONE-$sv.dmg" ] || { blad "$t: enclosure url „${url}” ≠ ${MO_URL_WYDAN}moduleONE-${sv}.dmg (D4-13)"; zle=1; }
    [[ $len =~ ^[1-9][0-9]{0,11}$ ]] || { blad "$t: enclosure length „${len}” — oczekiwana liczba bajtów DMG > 0"; zle=1; }
    case "$typ" in application/octet-stream|application/x-apple-diskimage) ;; *) blad "$t: enclosure type „${typ}”"; zle=1 ;; esac
    [[ $sig =~ $RE_PODPIS_ED ]] || { blad "$t: sparkle:edSignature „${sig:0:20}…” — oczekiwany podpis Ed25519 (64 B w base64; K0-07)"; zle=1; }
    [ "$(_ile "$f" $i "enclosure/@*[local-name()='dsaSignature']")" = 0 ] || { blad "$t: podpis DSA (sparkle:dsaSignature) — wyłącznie EdDSA"; zle=1; }
    [ "$(_ile "$f" $i "$(_sp deltas)")" = 0 ] || { blad "$t: aktualizacje delta (sparkle:deltas) — appcast bez delt (D4 §10.4)"; zle=1; }
    msv=$(_pole "$f" $i minimumSystemVersion); hw=$(_pole "$f" $i hardwareRequirements)
    case "$msv" in "$MO_MIN_SYSTEM"|"$MO_MIN_SYSTEM.0") ;; *) blad "$t: minimumSystemVersion „${msv}” ≠ $MO_MIN_SYSTEM (LSMinimumSystemVersion, D4 §6)"; zle=1 ;; esac
    [ "$hw" = arm64 ] || { blad "$t: hardwareRequirements „${hw}” ≠ arm64 (D4-02)"; zle=1; }
    if [ $pelny = 1 ] && [ "$v" = "$cfv" ]; then j=$i; fi
  done
  r=$(printf '%s' "$wersje" | LC_ALL=C sort | uniq -d | tr '\n' ' ')
  [ -z "$r" ] || { blad "powtórzone sparkle:version: $r"; zle=1; }
  for r in beta domyslny; do
    [ "$(printf '%s' "$kanaly" | grep -cx "$r" || true)" -le 1 ] || { blad "więcej niż jedna pozycja kanału $([ "$r" = beta ] && echo beta || echo domyślny) — appcast trzyma tylko bieżące (D4 §10.4; generate_appcast --maximum-versions 1)"; zle=1; }
  done
  if r=$(eddsa feed "$f" "$klucz"); then
    ok "podpis kanału (sparkle-signatures): ${r#OK }$([ "$klucz" = - ] || echo ", klucz ${klucz:0:12}…")"
  else
    blad "podpis kanału: ${r#ERR }"; zle=1
  fi

  if [ $pelny = 1 ]; then
    [ -f "$dmg" ] || { blad "sprawdz_appcast: brak DMG „${dmg}”"; return 2; }
    [ "$klucz" != - ] || { blad "sprawdz_appcast (wydanie): potrzebny klucz publiczny aplikacji"; return 2; }
    if [ "$j" = 0 ]; then
      blad "brak nowej pozycji sparkle:version $cfv (generate_appcast --versions $cfv)"; zle=1
    else
      t="nowa pozycja ($ver / $cfv)"
      [ "$(_pole "$f" $j shortVersionString)" = "$ver" ] || { blad "$t: shortVersionString „$(_pole "$f" $j shortVersionString)” ≠ $ver"; zle=1; }
      [ "$(_pole "$f" $j channel)" = "$kanal" ] || { blad "$t: kanał „$(_kanal_nazwa "$(_pole "$f" $j channel)")” ≠ $(_kanal_nazwa "$kanal") (generate_appcast --channel)"; zle=1; }
      rozm=$(stat -f %z "$dmg")
      [ "$(_atr "$f" $j length)" = "$rozm" ] || { blad "$t: length $(_atr "$f" $j length) ≠ rozmiar DMG $rozm"; zle=1; }
      if r=$(eddsa plik "$dmg" "$(_podpis_poz "$f" $j)" "$klucz"); then
        ok "$t: sparkle:edSignature = podpis $(basename "$dmg") kluczem z Info.plist aplikacji"
      else
        blad "$t: ${r#ERR } — w appcaście podpis innego pliku albo klucz w pęku ≠ SUPublicEDKey aplikacji (G1, D4 §10.3)"; zle=1
      fi
      opis=$(_xp "$f" "string(/rss/channel/item[$j]/description)")
      [ -n "$opis" ] || { blad "$t: bez osadzonych notatek (description; --embed-release-notes, docs/wydania/$ver.html)"; zle=1; }
    fi
    if [ "$przed" != - ] && [ -f "$przed" ]; then
      _xml_ok "$przed" || { blad "$(basename "$przed"): niepoprawny XML"; return 2; }
      pn=$(_ile_pozycji "$przed")
      for (( i = 1; i <= ${pn:-0}; i++ )); do
        pv=$(_pole "$przed" $i version); pch=$(_pole "$przed" $i channel)
        [[ $pv =~ ^[0-9]+(\.[0-9]+)*$ ]] || { blad "poprzedni appcast: pozycja $i bez poprawnego sparkle:version"; zle=1; continue; }
        b=$(_pozycja_xml "$f" "$pv")
        if [ "$pch" = "$kanal" ]; then
          [ -z "$b" ] || [ "$pv" = "$cfv" ] || { blad "pozycja $pv kanału $(_kanal_nazwa "$pch") nie została zastąpiona przez $cfv"; zle=1; }
        else
          a=$(_pozycja_xml "$przed" "$pv")
          if [ -z "$b" ]; then
            blad "pozycja $pv kanału $(_kanal_nazwa "$pch") zniknęła z appcastu (H-D4-23) — stop bez ręcznej edycji"; zle=1
          elif [ "$a" != "$b" ]; then
            blad "pozycja $pv kanału $(_kanal_nazwa "$pch") zmieniona przez generate_appcast (brak jej .html albo DMG w katalogu roboczym?)"; zle=1
          else
            ok "pozycja $pv kanału $(_kanal_nazwa "$pch") bez zmian (bajt w bajt względem poprzedniego appcastu)"
          fi
        fi
      done
    fi
    for (( i = 1; i <= n; i++ )); do
      v=$(_pole "$f" $i version)
      [ "$v" = "$cfv" ] && continue
      [[ $v =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue    # zgłoszone wyżej
      if [ "$przed" = - ] || [ ! -f "$przed" ] || [ -z "$(_pozycja_xml "$przed" "$v")" ]; then
        blad "pozycja $v spoza poprzedniego appcastu (generate_appcast dodał wersję, której nie wydajemy)"; zle=1
      fi
    done
  fi
  [ $zle = 0 ] || return 1
  ok "appcast $(basename "$f"): $n poz. — struktura, kanały, długości i podpisy zgodne z D4 §10.5"
}

# ── przytnij_katalog (D4 §10.5, H-D4-23) ──────────────────────────────────────────────────────────────────────
# Katalog roboczy przed generate_appcast: zostają appcast.xml, DMG każdej bieżącej pozycji i jego notatki .html
# (brak .html → kopia z docs/wydania/<wersja>.html; generate_appcast bez niej kasuje osadzone notatki pozycji).
# Wszystko inne przenosi do old_updates/ (nie kasuje; to katalog, który generate_appcast i tak prowadzi sam).
przytnij_katalog() {  # <katalog roboczy>
  local W=${1%/} n i url b sv f zostaja="" przen=0 zle=0
  mkdir -p "$W/old_updates" || return 1
  if [ -f "$W/appcast.xml" ]; then
    _xml_ok "$W/appcast.xml" || { blad "$W/appcast.xml: niepoprawny XML"; return 1; }
    n=$(_ile_pozycji "$W/appcast.xml")
    for (( i = 1; i <= ${n:-0}; i++ )); do
      url=$(_atr "$W/appcast.xml" $i url); sv=$(_pole "$W/appcast.xml" $i shortVersionString); b=${url#"$MO_URL_WYDAN"}
      if [ "$b" = "$url" ] || ! [[ $b =~ $RE_PLIK_DMG ]]; then blad "appcast.xml: url „${url}” spoza ${MO_URL_WYDAN}moduleONE-*.dmg"; zle=1; continue; fi
      zostaja="$zostaja$b"$'\n'"${b%.dmg}.html"$'\n'
      [ -f "$W/$b" ] || { blad "brak $W/$b — DMG bieżącej pozycji (kopia: dist/moduleONE/<wersja>-<numer>/$b); bez niego generate_appcast ją straci"; zle=1; }
      if [ ! -f "$W/${b%.dmg}.html" ]; then
        if poprawna_wersja "$sv" && [ -f "$EKRANIK_ROOT/docs/wydania/$sv.html" ]; then
          cp "$EKRANIK_ROOT/docs/wydania/$sv.html" "$W/${b%.dmg}.html" && info "notatki ${b%.dmg}.html z docs/wydania/$sv.html (sprawdz_appcast porówna pozycję z poprzednią)"
        else
          blad "brak $W/${b%.dmg}.html i docs/wydania/${sv:-?}.html — bez notatek generate_appcast skasuje osadzony opis pozycji"; zle=1
        fi
      fi
    done
  fi
  [ $zle = 0 ] || return 1
  for f in "$W"/* "$W"/.[!.]*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    b=$(basename "$f")
    case "$b" in appcast.xml|old_updates) continue ;; esac
    if printf '%s' "$zostaja" | grep -qxF -- "$b"; then continue; fi
    [ -f "$f" ] && [ ! -L "$f" ] || { blad "$W/$b — nieoczekiwany wpis w katalogu roboczym (tylko pliki)"; return 1; }
    if [ -e "$W/old_updates/$b" ]; then
      if cmp -s "$f" "$W/old_updates/$b"; then rm -f "$f"; else mv "$f" "$W/old_updates/$b.$(date +%Y%m%d%H%M%S)"; fi
    else
      mv "$f" "$W/old_updates/$b"
    fi
    przen=$((przen + 1))
  done
  ok "katalog roboczy $W: appcast.xml i $(printf '%s' "$zostaja" | grep -c . || true) plików bieżących pozycji (DMG + .html); innych przeniesionych do old_updates/: $przen"
}

# ── drukuj_polecenia_przesylu (D4 §10.4, D4-20; K0-10) ────────────────────────────────────────────────────────
# Tylko drukuje: najpierw DMG (nowa nazwa, nigdy nadpisywana), potem appcast.xml; pełne ścieżki, bez „…”.
drukuj_polecenia_przesylu() {  # <dmg> <appcast.xml>
  local dmg=${1-} ac=${2-} kubel=${MO_R2_KUBEL:-moduleone-updates} konto=${MO_R2_KONTO:-} profil=${MO_R2_PROFIL:-moduleone-r2}
  local zdalny=${MO_RCLONE_ZDALNY:-r2} nd end sd sa rd host
  [ -f "$dmg" ] && [ -f "$ac" ] || { blad "użycie: drukuj_polecenia_przesylu <dmg> <appcast.xml> (oba pliki muszą istnieć)"; return 2; }
  dmg=$(cd "$(dirname "$dmg")" && pwd)/$(basename "$dmg"); ac=$(cd "$(dirname "$ac")" && pwd)/$(basename "$ac")
  nd=$(basename "$dmg"); [[ $nd =~ $RE_PLIK_DMG ]] || { blad "drukuj_polecenia_przesylu: „${nd}” — nazwa DMG wydania moduleONE-<wersja>.dmg"; return 2; }
  if [ -z "$konto" ]; then
    uwaga "MO_R2_KONTO nieustawione — w poleceniach <ACCOUNT_ID> (Cloudflare → R2 → Account ID); ustaw i uruchom ponownie, żeby wkleić bez poprawek"
    konto="<ACCOUNT_ID>"
  fi
  end="https://$konto.r2.cloudflarestorage.com"; host=${MO_URL_WYDAN%/}
  sd=$(sha256_pliku "$dmg"); sa=$(sha256_pliku "$ac"); rd=$(stat -f %z "$dmg")
  cat <<POLECENIA

  # ── Przesył do R2 (wykonuje właściciel; skrypt niczego nie wysłał) ───────────────────────────────────────────
  # 0. DMG tej wersji nie może jeszcze istnieć w kuble (nazwa = wersja, obiekt nigdy nie jest nadpisywany).
  #    Oczekiwane: błąd „Not Found” (404). Jeśli obiekt jest — STOP: nowa budowa z podbitym BUILDNUMBER i nową wersją.
  aws s3api head-object --bucket "$kubel" --key "$nd" --endpoint-url "$end" --profile "$profil"
  # 1. DMG (zawsze PRZED appcastem — inaczej klient zobaczy pozycję wskazującą brakujący plik)
  aws s3 cp "$dmg" "s3://$kubel/$nd" --endpoint-url "$end" --profile "$profil" --content-type application/x-apple-diskimage --cache-control "public, max-age=31536000, immutable"
  # 2. appcast.xml (po DMG)
  aws s3 cp "$ac" "s3://$kubel/appcast.xml" --endpoint-url "$end" --profile "$profil" --content-type application/xml --cache-control no-cache
  # 3. Kontrola publikacji (oczekiwane wartości w komentarzach)
  curl -sI "$host/$nd" | head -1                                                     # HTTP/2 200
  curl -sI "$host/$nd" | grep -i -e '^content-length' -e '^content-type' -e '^cf-cache-status'   # content-length: $rd
  curl -sI "$host/appcast.xml" | head -1                                             # HTTP/2 200
  curl -s "$host/appcast.xml" | shasum -a 256                                        # $sa
  curl -s "$host/appcast.xml" | xmllint --xpath 'count(//item)' -                    # 1 albo 2
  curl -s "$host/$nd" | shasum -a 256                                                # $sd (pobiera cały DMG)
  # Zamiennie rclone (zdalny „${zdalny}” typu s3, provider Cloudflare, ten sam kubeł):
  rclone copyto "$dmg" "$zdalny:$kubel/$nd" --immutable --header-upload "Content-Type: application/x-apple-diskimage" --header-upload "Cache-Control: public, max-age=31536000, immutable"
  rclone copyto "$ac" "$zdalny:$kubel/appcast.xml" --header-upload "Content-Type: application/xml" --header-upload "Cache-Control: no-cache"
POLECENIA
}

# ── --cofnij (D4 §13) ─────────────────────────────────────────────────────────────────────────────────────────
cofnij() {  # [<CFBundleVersion>]
  local cfv=${1-} f kl n i v ch b nd kubel=${MO_R2_KUBEL:-moduleone-updates} konto=${MO_R2_KONTO:-<ACCOUNT_ID>} profil=${MO_R2_PROFIL:-moduleone-r2}
  [ -d "$HISTORIA_DIR" ] || koniec "brak $HISTORIA_DIR — jeszcze żadnego wydania przez release-appcast.sh"
  if [ -z "$cfv" ]; then
    krok "Appcasty w $HISTORIA_DIR — po kolei (numer budowy), każdy = stan po wydaniu o tym CFBundleVersion"
    for f in $(ls "$HISTORIA_DIR" | grep -E '^[0-9.]+\.xml$' | sed 's/\.xml$//'); do
      echo "$(numer_budowy_cfv "$f" 2>/dev/null || echo 0) $f"
    done | LC_ALL=C sort -n | while read -r i f; do
      n=$(_ile_pozycji "$HISTORIA_DIR/$f.xml"); b=""
      for (( i = 1; i <= ${n:-0}; i++ )); do
        b="$b $(_pole "$HISTORIA_DIR/$f.xml" $i shortVersionString) ($(_kanal_nazwa "$(_pole "$HISTORIA_DIR/$f.xml" $i channel)"))"
      done
      echo "  $f:$b$(cmp -s "$HISTORIA_DIR/$f.xml" "$APPCAST_DIR/appcast.xml" 2>/dev/null && echo '   ← obecny dist/appcast/appcast.xml' || true)"
    done
    info "Przywrócenie: scripts/release-appcast.sh --cofnij <CFBundleVersion> — appcast sprzed złego wydania (D4 §13)."
    return 0
  fi
  [[ $cfv =~ ^[0-9]+(\.[0-9]+)*$ ]] || koniec "--cofnij: CFBundleVersion „${cfv}” (liczby z kropkami)"
  f="$HISTORIA_DIR/$cfv.xml"
  [ -f "$f" ] || koniec "brak $f (lista: scripts/release-appcast.sh --cofnij)"
  krok "Kontrola appcastu $f"
  if kl=$(klucz_publiczny "$EKRANIK_ROOT/Resources/Info.plist" 2>/dev/null); then :; else
    uwaga "Resources/Info.plist bez klucza publicznego — podpis kanału sprawdzony tylko co do formatu"; kl=-
  fi
  sprawdz_appcast "$f" "$kl" || koniec "$f nie przechodzi sprawdz_appcast — nie przywracam"
  krok "Polecenia przywrócenia (wykonuje właściciel; skrypt niczego nie wysłał)"
  cat <<POLECENIA
  # 1. appcast sprzed złego wydania (Sparkle przestanie proponować złą wersję przy następnym sprawdzeniu, najwyżej doba)
  aws s3 cp "$f" "s3://$kubel/appcast.xml" --endpoint-url "https://$konto.r2.cloudflarestorage.com" --profile "$profil" --content-type application/xml --cache-control no-cache
  curl -s "${MO_URL_WYDAN}appcast.xml" | shasum -a 256          # $(sha256_pliku "$f")
  # 2. Stan lokalny = opublikowany (następne wydanie porównuje się z dist/appcast/appcast.xml):
  cp "$f" "$APPCAST_DIR/appcast.xml"
POLECENIA
  n=$(_ile_pozycji "$f")
  for (( i = 1; i <= ${n:-0}; i++ )); do
    nd=$(basename "$(_atr "$f" $i url)")
    for b in "$nd" "${nd%.dmg}.html"; do
      if [ ! -f "$APPCAST_DIR/$b" ] && [ -f "$APPCAST_DIR/old_updates/$b" ]; then echo "  mv \"$APPCAST_DIR/old_updates/$b\" \"$APPCAST_DIR/\""; fi
    done
  done
  cat <<POLECENIA
  # 3. Obiekt złego DMG może zostać w kuble (appcast go nie wskazuje). Usunięcie — tylko świadomie, potem wyczyszczenie
  #    pamięci podręcznej Cloudflare dla jego adresu (Caching → Configuration → Custom Purge):
  # aws s3 rm "s3://$kubel/moduleONE-<zła wersja>.dmg" --endpoint-url "https://$konto.r2.cloudflarestorage.com" --profile "$profil"
  # Klienci, którzy już zaktualizowali: naprawa do przodu (nowsze wydanie z podbitym BUILDNUMBER), Sparkle nie cofa wersji.
POLECENIA
}

# ── Wydanie (D4 §10.5) ────────────────────────────────────────────────────────────────────────────────────────
# Notatki wydania osadzane w appcaście (--embed-release-notes): UTF-8, bez „]]>” (CDATA), bez skryptów i zasobów
# zewnętrznych (prosta strona bez CDN).
sprawdz_notatki() {  # <plik html>
  local f=${1-} zle=0
  [ -s "$f" ] || { blad "brak albo pusty $f (notatki wydania, D4 §3)"; return 1; }
  iconv -f UTF-8 -t UTF-8 "$f" >/dev/null 2>&1 || { blad "$f: tekst nie jest w UTF-8"; zle=1; }
  if grep -q ']]>' "$f"; then blad "$f: zawiera „]]>” (zamknęłoby CDATA opisu w appcaście)"; zle=1; fi
  if grep -Eiq '<script|<link[[:space:]>]|<iframe|<object|<embed|<img|@import|url\(|[[:space:]]src=' "$f"; then
    blad "$f: skrypt, obraz albo zasób zewnętrzny — notatki to prosta strona bez CDN (osadzana w appcaście)"; zle=1
  fi
  return $zle
}

_sprzataj() {
  [ -z "${_T_PRZEBIEGU:-}" ] || rm -rf "$_T_PRZEBIEGU"
  if [ "$_LOG_WLACZONY" = 1 ]; then exec 1>&3 2>&4; fi
}

# Część offline po kontrolach Apple: katalog roboczy, generate_appcast, sprawdz_appcast, historia, polecenia.
# Pracuje na kopii (dist/.appcast-<CFV>.*); dist/appcast/ zmienia się dopiero po zielonym sprawdz_appcast.
_wydaj_appcast() {  # <katalog wydania> <VERSION> <CFBundleVersion> <beta|""> <DMG> <klucz publiczny> <notatki .html>
  local D=$1 VER=$2 CFV=$3 KANAL=$4 DMG=$5 KLUCZ=$6 NOT=$7 W=$APPCAST_DIR T b n i rc=0 GL
  local -a GA
  local SPK GEN nd
  SPK=$(katalog_sparkle) || return 1; GEN="$SPK/bin/generate_appcast"
  [ -x "$GEN" ] || koniec "brak $GEN (vendor/, scripts/fetch-vendor.sh)"
  nd="moduleONE-$VER.dmg"
  mkdir -p "$W"
  # Ponowne uruchomienie po udanym przebiegu (np. zerwane łącze przy przesyle): tylko polecenia jeszcze raz.
  if [ -f "$W/appcast.xml" ] && [ -n "$(_pozycja_xml "$W/appcast.xml" "$CFV")" ]; then
    if cmp -s "$W/$nd" "$DMG" && sprawdz_appcast "$W/appcast.xml" "$KLUCZ" >/dev/null 2>&1; then
      krok "4–8. $CFV jest już w $W/appcast.xml (ten sam DMG) — appcast bez zmian, tylko polecenia przesyłu"
      drukuj_polecenia_przesylu "$DMG" "$W/appcast.xml"; return 0
    fi
    koniec "$W/appcast.xml ma już pozycję $CFV, ale z innym DMG albo nie przechodzi sprawdz_appcast — nowa budowa = podbity BUILDNUMBER"
  fi

  krok "4. Rosnący CFBundleVersion względem $W/appcast.xml (D4-21)"
  sprawdz_rosnaco "$W/appcast.xml" "$KANAL" "$CFV" || koniec "CFBundleVersion $CFV nie rośnie (wyżej) — podbij BUILDNUMBER commitem i zbuduj ponownie"

  krok "5. Katalog roboczy (przytnij_katalog) i kopia do przebiegu"
  przytnij_katalog "$W" || koniec "katalog roboczy $W niekompletny (wyżej)"
  T=$(mktemp -d "$DIST_ROOT/.appcast-$CFV.XXXXXX") || koniec "nie utworzyłem katalogu przebiegu w $DIST_ROOT"
  _T_PRZEBIEGU=$T; trap _sprzataj EXIT   # przerwanie w dowolnym miejscu usuwa katalog przebiegu; dist/appcast/ nietknięty
  for b in "$W"/*; do
    [ -f "$b" ] || continue
    cp -c "$b" "$T/" 2>/dev/null || cp -p "$b" "$T/" || koniec "nie skopiowałem $b"
  done
  cp -c "$DMG" "$T/$nd" 2>/dev/null || cp -p "$DMG" "$T/$nd" || koniec "nie skopiowałem $DMG"
  cp "$NOT" "$T/moduleONE-$VER.html" || koniec "nie skopiowałem $NOT"
  ok "$T: $(cd "$T" && ls | tr '\n' ' ')"

  krok "6. generate_appcast $(czytaj_lock sparkle wersja) $([ -n "$KANAL" ] && echo "--channel $KANAL" || echo '(kanał domyślny)') — osobny przebieg (K0-08, D4-22)"
  # --versions: bez niego poprawka starszej linii po becie nowszej (1.0.2.6 < 1.1.0.5) nie trafia do appcastu, a jej
  # DMG ląduje w old_updates/ (WP3-07, atrapy z tabeli D4 §10.6). --maximum-versions 1: jedna bieżąca pozycja na kanał
  # (D4 §10.4); --maximum-deltas 0: bez delt. Klucz EdDSA z pęku właściciela (pierwszy raz: okno dostępu do klucza).
  GA=("$GEN" --download-url-prefix "$MO_URL_WYDAN" --embed-release-notes --maximum-versions 1 --maximum-deltas 0 --versions "$CFV")
  [ -z "$KANAL" ] || GA+=(--channel "$KANAL")
  if [ -n "${MO_SPARKLE_KLUCZ_PLIK:-}" ]; then
    GA+=(--ed-key-file "$MO_SPARKLE_KLUCZ_PLIK"); uwaga "klucz EdDSA z pliku MO_SPARKLE_KLUCZ_PLIK — wyłącznie testy, nigdy wydanie"
  elif [ -n "${MO_SPARKLE_KONTO:-}" ]; then
    GA+=(--account "$MO_SPARKLE_KONTO")
  fi
  GA+=("$T")
  GL="$D/generate_appcast.log"
  z_limitem 600 "generate_appcast nie skończył się w 10 min — przy pierwszym użyciu klucza macOS pyta o dostęp do pęku kluczy: kliknij »Zawsze pozwalaj« (docs/wydanie.md) i uruchom ponownie" \
    "${GA[@]}" >"$GL" 2>&1 || rc=$?
  sed 's/^/  │ /' "$GL"
  if [ $rc != 0 ]; then cp "$T/appcast.xml" "$D/appcast-odrzucony.xml" 2>/dev/null || true; koniec "generate_appcast: kod $rc (dziennik: $GL)"; fi
  if grep -qi 'does not match' "$GL"; then
    cp "$T/appcast.xml" "$D/appcast-odrzucony.xml" 2>/dev/null || true
    koniec "generate_appcast: klucz EdDSA w pęku ≠ SUPublicEDKey aplikacji — aktualizacji nikt by nie przyjął (G1, D4 §10.3)"
  fi
  for b in "$T"/*; do
    case "$(basename "$b")" in appcast.xml|old_updates|moduleONE-*.dmg|moduleONE-*.html) ;; *) koniec "generate_appcast zostawił $(basename "$b") (delta? D4 §10.4: bez delt)" ;; esac
  done

  krok "7. sprawdz_appcast (D4 §10.5): nowa pozycja, podpisy, kanały, poprzednie pozycje"
  if ! sprawdz_appcast "$T/appcast.xml" "$KLUCZ" "$([ -f "$W/appcast.xml" ] && echo "$W/appcast.xml" || echo -)" "$VER" "$CFV" "$KANAL" "$DMG"; then
    cp "$T/appcast.xml" "$D/appcast-odrzucony.xml" 2>/dev/null || true
    koniec "appcast odrzucony ($D/appcast-odrzucony.xml) — STOP bez ręcznej edycji (podpis kanału); zapis w dzienniku wydań (D4 §10.5)"
  fi

  krok "8. Zapis: dist/appcast-historia/ i dist/appcast/"
  mkdir -p "$HISTORIA_DIR" "$W/old_updates"
  if [ -f "$W/appcast.xml" ]; then cp -p "$W/appcast.xml" "$HISTORIA_DIR/$CFV.przed.xml"; fi
  cp -p "$T/appcast.xml" "$HISTORIA_DIR/$CFV.xml"
  n=$(_ile_pozycji "$T/appcast.xml")
  for b in "$W"/*; do
    [ -f "$b" ] || continue
    case "$(basename "$b")" in appcast.xml) continue ;; esac
    for (( i = 1; i <= ${n:-0}; i++ )); do
      case "$(basename "$b")" in "$(basename "$(_atr "$T/appcast.xml" $i url)")"|"$(basename "$(_atr "$T/appcast.xml" $i url)" .dmg).html") continue 2 ;; esac
    done
    mv -f "$b" "$W/old_updates/"
  done
  mv -f "$T/$nd" "$W/$nd"; mv -f "$T/moduleONE-$VER.html" "$W/moduleONE-$VER.html"
  mv -f "$T/appcast.xml" "$W/appcast.xml"
  rm -rf "$T"; _T_PRZEBIEGU=""
  ok "$HISTORIA_DIR/$CFV.xml; $W: $(cd "$W" && ls | tr '\n' ' ')"

  krok "9. Polecenia przesyłu i kontroli (D4 §10.4)"
  drukuj_polecenia_przesylu "$DMG" "$W/appcast.xml"
  info "Po przesyle: listy P/N (D4 §12.3–§12.4) i wpis w dzienniku wydań. Cofnięcie: scripts/release-appcast.sh --cofnij"
}

wydaj() {  # <katalog wydania>
  local D=${1%/} APP DMG PB=/usr/libexec/PlistBuddy VER CFV NUM KANAL KLUCZ KT NOT TEAM d f st
  [ -d "$D" ] || koniec "brak katalogu wydania $D"
  D=$(cd "$D" && pwd); APP="$D/moduleONE.app"
  exec 3>&1 4>&2
  exec > >(tee -a "$D/release-appcast.log") 2>&1
  _LOG_WLACZONY=1; trap _sprzataj EXIT
  info "release-appcast.sh $(date '+%Y-%m-%d %H:%M:%S') · $D"

  krok "1. Katalog wydania (offline)"
  for t in codesign plutil shasum spctl syspolicy_check iconv stat; do command -v "$t" >/dev/null 2>&1 || koniec "brak narzędzia: $t"; done
  [ -x "$XMLLINT" ] || koniec "brak xmllint ($XMLLINT)"
  xcrun --find stapler >/dev/null 2>&1 || koniec "brak xcrun stapler (narzędzia CLT)"
  [ -d "$APP/Contents" ] || koniec "brak $APP"
  # Tylko aplikacja z drzewa eksportu z obsługą pierwszego uruchomienia (zbuduj-dmg.sh: bramka bundla, firstRunReady).
  # Stara droga (make-app.sh --podpis devid --dmg w repo prywatnym, potem ten skrypt) jest wygaszona.
  f=$(plutil -extract exportTree raw -o - "$APP/Contents/Resources/BUILDINFO.json" 2>/dev/null || true)
  [[ $f =~ ^[0-9a-f]{40}$ ]] && gotowa_do_publikacji "$APP" \
    || koniec "$APP nie ma exportTree i firstRunReady w BUILDINFO.json: wydanie tylko z apps/macos/scripts/zbuduj-dmg.sh (stara droga z repo prywatnego jest wygaszona, docs/WYDANIE-DMG.md)"
  [ "$("$PB" -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null)" = "$MO_BUNDLE_ID" ] || koniec "$APP nie ma identyfikatora $MO_BUNDLE_ID"
  VER=$("$PB" -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null) || VER=""
  CFV=$("$PB" -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>/dev/null) || CFV=""
  poprawna_wersja "$VER" || koniec "CFBundleShortVersionString „${VER}” ≠ X.Y.Z albo X.Y.Z-beta.N"
  NUM=$(numer_budowy_cfv "$CFV") || koniec "CFBundleVersion „${CFV}”"
  cfv_zgodny "$VER" "$CFV" || koniec "CFBundleVersion $CFV nie pasuje do $VER (wersja_cfbundle, D4 §10.6)"
  # K0-08b: BUILDNUMBER w repo. Numer aplikacji większy od repo = build spoza historii gita; mniejszy albo inna
  # wersja = repo poszło dalej (np. ponowne uruchomienie po podbiciu) — tylko ostrzeżenie, porządek pilnuje krok 4.
  f=$(numer_budowy_repo) || koniec "BUILDNUMBER w repo (K0-08b)"
  [ "$NUM" -le "$f" ] || koniec "numer budowy aplikacji $NUM > BUILDNUMBER $f w repo — build spoza zacommitowanej historii (D4-21, K0-08b)"
  [ "$NUM" = "$f" ] && [ "$VER" = "$(wersja_repo)" ] \
    || uwaga "aplikacja $VER / numer $NUM, a repo VERSION $(wersja_repo 2>/dev/null || echo ?) / BUILDNUMBER $f — wydajesz starszy build niż obecny stan repo"
  [ "$(basename "$D")" = "$VER-$NUM" ] || uwaga "katalog $(basename "$D") ≠ $VER-$NUM (make-app.sh --wyjscie?)"
  case "$VER" in *-beta.*) KANAL=beta ;; *) KANAL="" ;; esac
  KLUCZ=$(klucz_publiczny "$APP") || koniec "aplikacja bez klucza publicznego EdDSA — klienci nie przyjmą aktualizacji (G1)"
  KT=$(klucz_testowy)
  [ -z "$KT" ] || [ "$KT" != "$KLUCZ" ] || koniec "SUPublicEDKey aplikacji = KLUCZ TESTOWY z scripts/testdata — to nie jest wydanie"
  DMG="$D/moduleONE-$VER.dmg"
  if [ ! -f "$DMG" ]; then
    ls "$D"/*.dmg >/dev/null 2>&1 && info "w katalogu: $(cd "$D" && ls -- *.dmg | tr '\n' ' ')"
    koniec "brak $DMG (DMG -ADHOC i -DEV nie są wydaniami; DMG wydania robi scripts/notarize.sh)"
  fi
  [ -f "$DMG.sha256" ] && ( cd "$D" && shasum -a 256 -c "$(basename "$DMG").sha256" >/dev/null 2>&1 ) \
    || koniec "$(basename "$DMG").sha256 brak albo ≠ DMG (scripts/notarize.sh zapisuje go po zszyciu)"
  for f in app dmg; do
    st=$(plutil -extract status raw -o - "$D/notary-$f.json" 2>/dev/null) || st=""
    [ "$st" = Accepted ] || koniec "notary-$f.json: status „${st:-brak}” — najpierw scripts/notarize.sh $D (2× Accepted)"
  done
  NOT="$EKRANIK_ROOT/docs/wydania/$VER.html"
  sprawdz_notatki "$NOT" || koniec "notatki wydania $NOT (wyżej)"
  ok "$VER ($CFV, kanał $(_kanal_nazwa "$KANAL")) · $(basename "$DMG") $(du -h "$DMG" | cut -f1 | tr -d ' ') · notary 2× Accepted · notatki docs/wydania/$VER.html · klucz ${KLUCZ:0:12}…"

  krok "2. Sparkle z vendor/ (sprawdz_vendor)"
  sprawdz_vendor >/dev/null || koniec "vendor/ ≠ vendor.lock — scripts/fetch-vendor.sh --sprawdz"
  ok "vendor/ zgodny z vendor.lock; $(katalog_sparkle)/bin/generate_appcast"

  krok "3. Podpis, bilet i Gatekeeper (sieć: CloudKit, OCSP, status notaryzacji)"
  d=$(codesign -dv "$APP" 2>&1) || koniec "codesign -dv $APP"
  TEAM=$(sed -n 's/^TeamIdentifier=//p' <<<"$d")
  [[ $TEAM =~ ^[A-Z0-9]{10}$ ]] || koniec "aplikacja bez Team ID ($TEAM) — to nie jest build devid (K0-11)"
  [ -z "${MODULEONE_TEAM_ID:-}" ] || [ "$MODULEONE_TEAM_ID" = "$TEAM" ] || koniec "TeamIdentifier $TEAM ≠ MODULEONE_TEAM_ID $MODULEONE_TEAM_ID"
  sprawdz_devid "$APP" "$TEAM" || koniec "to nie jest build devid (make-app.sh --podpis devid, potem notarize.sh)"
  z_limitem 300 "stapler validate aplikacji nie skończył się w 5 min (łącze)" xcrun stapler validate "$APP" >/dev/null || koniec "aplikacja nie jest zszyta — najpierw scripts/notarize.sh $D"
  z_limitem 300 "stapler validate DMG nie skończył się w 5 min (łącze)" xcrun stapler validate "$DMG" >/dev/null || koniec "DMG nie jest zszyty — najpierw scripts/notarize.sh $D"
  z_limitem 120 "spctl (aplikacja) nie skończył się w 2 min" spctl --assess --type execute "$APP" || koniec "Gatekeeper odrzuca $APP"
  z_limitem 120 "spctl (DMG) nie skończył się w 2 min" spctl --assess --type open --context context:primary-signature "$DMG" || koniec "Gatekeeper odrzuca $(basename "$DMG")"
  z_limitem 300 "syspolicy_check distribution nie skończył się w 5 min (łącze)" syspolicy_check distribution "$APP" >"$D/syspolicy-distribution.txt" 2>&1 \
    || { sed 's/^/    /' "$D/syspolicy-distribution.txt" >&2; koniec "syspolicy_check distribution zgłasza problemy (H-D4-21; $D/syspolicy-distribution.txt)"; }
  ok "Developer ID ($TEAM), bilet zszyty (aplikacja i DMG), Gatekeeper przyjmuje, syspolicy_check distribution bez zgłoszeń"

  _wydaj_appcast "$D" "$VER" "$CFV" "$KANAL" "$DMG" "$KLUCZ" "$NOT"
}

pomoc() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }   # nagłówek pliku do pierwszej linii kodu

glowna() {
  local f kl=""
  case "${1-}" in
    -h|--help|"") pomoc; [ -n "${1-}" ] || exit 2; exit 0 ;;
    --cofnij)
      [ $# -le 2 ] || { blad "użycie: release-appcast.sh --cofnij [<CFBundleVersion>]"; exit 2; }
      cofnij "${2-}" ;;
    --sprawdz)
      [ $# -ge 2 ] || { blad "użycie: release-appcast.sh --sprawdz <appcast.xml> [--klucz <plist|.app> | --bez-klucza]"; exit 2; }
      f=$2; shift 2
      case "${1-}" in
        --klucz) [ $# -eq 2 ] || { blad "--klucz <plist|.app>"; exit 2; }; kl=$(klucz_publiczny "$2") || exit 2 ;;
        --bez-klucza) [ $# -eq 1 ] || exit 2; kl=- ;;
        "") kl=$(klucz_publiczny "$EKRANIK_ROOT/Resources/Info.plist") \
              || { blad "Resources/Info.plist bez klucza (G1) — podaj --klucz <plist|.app> albo --bez-klucza"; exit 2; } ;;
        *) blad "nieznana opcja: $1"; exit 2 ;;
      esac
      krok "sprawdz_appcast $f"
      [ "$kl" = - ] || [ "$kl" != "$(klucz_testowy)" ] || info "klucz TESTOWY (scripts/testdata/appcast-klucz-testowy.xml) — wzorce, nie wydanie"
      sprawdz_appcast "$f" "$kl" ;;
    --sprawdz-rosnaco)
      [ $# -eq 4 ] || { blad "użycie: release-appcast.sh --sprawdz-rosnaco <appcast.xml> <beta|domyslny> <CFBundleVersion>"; exit 2; }
      case "$3" in beta) kl=beta ;; domyslny) kl="" ;; *) blad "kanał: beta albo domyslny"; exit 2 ;; esac
      sprawdz_rosnaco "$2" "$kl" "$4" ;;
    -*) blad "nieznana opcja: $1 (pomoc: scripts/release-appcast.sh --help)"; exit 2 ;;
    *)
      [ $# -eq 1 ] || { blad "użycie: release-appcast.sh <katalog wydania> (pomoc: --help)"; exit 2; }
      wydaj "$1" ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then glowna "$@"; fi
