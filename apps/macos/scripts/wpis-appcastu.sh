#!/bin/bash
# Wpis appcastu Sparkle dla notaryzowanego obrazu z scripts/zbuduj-dmg.sh: appcast.xml z jedną pozycją (wersja,
# minimalny macOS, adres załącznika wydania na GitHubie, długość i podpis EdDSA obrazu) oraz z podpisem całego
# kanału (SURequireSignedFeed w Info.plist). Klucz prywatny EdDSA czyta sign_update ze Sparkle z pęku kluczy tego
# Maca: skrypt go nie zna, nie generuje i nigdzie nie zapisuje. Nic nie wysyła; wynik to plik do załączenia do wydania.
#
# Użycie:
#   apps/macos/scripts/wpis-appcastu.sh --kanal stable|candidate <katalog wydania>
#     <katalog wydania>: wynik zbuduj-dmg.sh z notaryzacją (WYDANIE.tsv, moduleONE.app, modularOS-<wersja>.dmg,
#     notary-dmg.json). Wynik: <katalog wydania>/appcast.xml.
# Zmienne: MO_SPARKLE_KONTO (konto klucza w pęku; domyślnie to, którego używa generate_keys).
#   Wyłącznie testy, nigdy przy wydaniu: MO_SIGN_UPDATE (narzędzie zamiast vendor/Sparkle-*/bin/sign_update),
#   MO_SPARKLE_KLUCZ_PLIK (plik klucza testowego dla sign_update --ed-key-file zamiast pęku kluczy).
# Przed zapisem: kanał = WYDANIE.tsv, obraz notaryzowany (notary-dmg.json: Accepted), SHA-256 obrazu = WYDANIE.tsv,
# SUFeedURL aplikacji = adres kanału, a podpisy obrazu i kanału sprawdzone kluczem publicznym z Info.plist zbudowanej
# aplikacji (inny klucz w pęku = odmowa: aplikacja odrzuciłaby taką aktualizację). Kody: 0 · 1 kontrola · 2 wywołanie.
# Warunek publikacji: BUILDINFO.json aplikacji ma "firstRunReady": true (gotowa_do_publikacji w lib-app.sh). Znacznik
# dokłada obsługa pierwszego uruchomienia aplikacji z obrazu; bez niego wpis nie powstaje.
# Pomoc dla użytkownika (po angielsku): --help.
set -euo pipefail
source "$(dirname "$0")/release-appcast.sh"     # lib-app.sh, eddsa, klucz_publiczny, klucz_testowy (tylko funkcje)

pomoc_wpisu() { cat <<'EOF'
Usage: apps/macos/scripts/wpis-appcastu.sh --kanal stable|candidate <release folder>

Writes <release folder>/appcast.xml for a notarized image from zbuduj-dmg.sh: one entry (version, minimum macOS,
release attachment address, length and EdDSA signature of the image) and a signature of the whole feed.
Sparkle's sign_update reads the private EdDSA key from this Mac's keychain; this script never sees, creates or
stores it. Nothing is sent: attach the result to the release yourself.

Refuses, and writes nothing, unless: the channel matches the build, the image is notarized (Accepted) and
unchanged since the build, the app asks the appcast address of this channel, the app carries the first-run
marker ("firstRunReady": true in BUILDINFO.json), and both signatures verify with the public key inside the app.

  MO_SPARKLE_KONTO  keychain account of the key (default: the one generate_keys uses)

Exit codes: 0 done, 1 a check failed, 2 bad call.
EOF
}
odmowa() { blad "$1"; exit 2; }

KANAL=""; D=""
while [ $# -gt 0 ]; do
  case "$1" in
    --kanal) [ $# -ge 2 ] && [ -n "$2" ] || odmowa "after --kanal give stable or candidate"; KANAL=$2; shift ;;
    -h|--help) pomoc_wpisu; exit 0 ;;
    -*) odmowa "unknown option: $1" ;;
    *) [ -z "$D" ] || odmowa "one release folder only"; D=${1%/} ;;
  esac
  shift
done
[ -n "$KANAL" ] || odmowa "--kanal is required (stable or candidate): it must match the channel the image was built for"
[ -n "$D" ] || odmowa "usage: apps/macos/scripts/wpis-appcastu.sh --kanal stable|candidate <release folder>"
[ -d "$D" ] || odmowa "no such folder: $D"
kanal_wydania "$KANAL" || exit 2

# Plik z katalogu wydania: zwykły (nie dowiązanie, nie potok), niepusty i mały.
plik_wydania() {  # <ścieżka> <limit bajtów>
  [ -f "$1" ] && [ ! -L "$1" ] || { blad "$1 is missing or is not a regular file"; return 1; }
  local n; n=$(stat -f %z "$1" 2>/dev/null || echo 0)
  [ "$n" -gt 0 ] && [ "$n" -le "$2" ] || { blad "$1 has $n bytes (expected 1–$2)"; return 1; }
}
pole_wydania() { awk -F '\t' -v k="$1" '$1 == k { print $2; n++ } END { exit n != 1 }' "$D/WYDANIE.tsv"; }

krok "1. Release folder"
plik_wydania "$D/WYDANIE.tsv" 4096 || koniec "WYDANIE.tsv from zbuduj-dmg.sh is needed"
K=$(pole_wydania channel) || koniec "WYDANIE.tsv: no single channel row"
[ "$K" = "$KANAL" ] || koniec "the image was built for channel \"${K}\", not $KANAL: its service reports to $K"
R=$(pole_wydania repo) || R=""
[ "$R" = "$KW_REPO" ] || koniec "WYDANIE.tsv names repo \"${R}\", the $KANAL channel releases to $KW_REPO (scripts/kanaly-wydania.tsv)"
VER=$(pole_wydania version) || VER=""; poprawna_wersja "$VER" || koniec "WYDANIE.tsv: version \"${VER}\""
NAZWA=$(pole_wydania dmg) || NAZWA=""
[[ $NAZWA =~ ^modularOS-[0-9A-Za-z.+-]+\.dmg$ ]] || koniec "WYDANIE.tsv: image name \"${NAZWA}\""
case "$NAZWA" in *-unsigned.dmg|*-not-notarized.dmg) koniec "$NAZWA is not notarized: only a notarized image gets an appcast entry" ;; esac
[ "$NAZWA" = "modularOS-$VER.dmg" ] || koniec "image name $NAZWA ≠ modularOS-$VER.dmg"
SUMA=$(pole_wydania sha256) || SUMA=""; [[ $SUMA =~ ^[0-9a-f]{64}$ ]] || koniec "WYDANIE.tsv: sha256 \"${SUMA}\""
DMG="$D/$NAZWA"
plik_wydania "$DMG" 1073741824 || koniec "the image is needed"
plik_wydania "$D/notary-dmg.json" 65536 || koniec "notary-dmg.json (notarization of the image) is needed"
ST=$(plutil -extract status raw -o - "$D/notary-dmg.json" 2>/dev/null || true)
[ "$ST" = Accepted ] || koniec "notarization of the image: \"${ST:-unreadable}\", expected Accepted"
[ "$(sha256_pliku "$DMG")" = "$SUMA" ] || koniec "$NAZWA changed after the build (SHA-256 ≠ WYDANIE.tsv)"
ok "$NAZWA: channel $KANAL, notarized (Accepted), SHA-256 = WYDANIE.tsv"

APP="$D/moduleONE.app"; PL="$APP/Contents/Info.plist"
plik_wydania "$PL" 65536 || koniec "moduleONE.app from the same build is needed (its Info.plist names the version and the key)"
CFV=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PL" 2>/dev/null || true)
SV=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PL" 2>/dev/null || true)
MIN=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PL" 2>/dev/null || true)
FEED=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$PL" 2>/dev/null || true)
[ "$SV" = "$VER" ] || koniec "the app has version \"${SV}\", WYDANIE.tsv $VER"
cfv_zgodny "$VER" "$CFV" || koniec "CFBundleVersion \"${CFV}\" does not match $VER"
[[ $MIN =~ ^[0-9]{2}\.[0-9]{1,2}(\.[0-9]{1,2})?$ ]] || koniec "LSMinimumSystemVersion \"${MIN}\""
[ "$FEED" = "$KW_FEED" ] || koniec "the app asks $FEED for updates, the $KANAL appcast is $KW_FEED"
PUB=$(klucz_publiczny "$APP") || koniec "the app has no real SUPublicEDKey: it was not built with MO_SPARKLE_PUBLIC_KEY"
[ "$PUB" != "$(klucz_testowy)" ] || koniec "the app carries the test key from scripts/testdata"
gotowa_do_publikacji "$APP" \
  || koniec "the app has no first-run support yet (BUILDINFO.json without \"firstRunReady\": true): this image is not published"
ok "app $SV ($CFV), macOS $MIN+, feed $FEED, EdDSA public key ${PUB:0:8}…"

krok "2. EdDSA signatures (private key from the keychain, read by sign_update)"
SU=${MO_SIGN_UPDATE:-}
if [ -z "$SU" ]; then SU="$(katalog_sparkle)/bin/sign_update"; fi
[ -x "$SU" ] || koniec "no sign_update ($SU): run apps/macos/scripts/fetch-vendor.sh"
SUA=()
[ -z "${MO_SPARKLE_KONTO:-}" ] || SUA+=(--account "$MO_SPARKLE_KONTO")
if [ -n "${MO_SPARKLE_KLUCZ_PLIK:-}" ]; then SUA+=(--ed-key-file "$MO_SPARKLE_KLUCZ_PLIK"); uwaga "key from MO_SPARKLE_KLUCZ_PLIK: tests only, never a release"; fi
WYN=$("$SU" ${SUA[@]+"${SUA[@]}"} "$DMG" 2>&1) \
  || koniec "sign_update could not sign $NAZWA (no key in the keychain? Sparkle generate_keys creates it)"
SIG=$(sed -nE 's/.*sparkle:edSignature="([A-Za-z0-9+/]{86}==)".*/\1/p' <<<"$WYN" | head -1)
LEN=$(sed -nE 's/.*length="([0-9]+)".*/\1/p' <<<"$WYN" | head -1)
[ -n "$SIG" ] && [ -n "$LEN" ] || koniec "sign_update printed no edSignature and length"
[ "$LEN" = "$(stat -f %z "$DMG")" ] || koniec "sign_update length $LEN ≠ size of $NAZWA"
E=$(eddsa plik "$DMG" "$SIG" "$PUB") || koniec "the image signature does not match the app's SUPublicEDKey ($E): the keychain holds a different key than the one built into the app"
ok "$NAZWA: sparkle:edSignature ${SIG:0:12}…, length $LEN; verified with the app's public key"

krok "3. appcast.xml"
URL="https://github.com/$KW_REPO/releases/download/v$VER/$NAZWA"
TMP="$D/.appcast-tmp.xml"; rm -f "$TMP"   # rozszerzenie .xml: po nim sign_update rozpoznaje kanał
trap 'rm -f "$TMP"' EXIT
{
  printf '<?xml version="1.0" encoding="utf-8"?>\n'
  printf '<rss version="2.0" xmlns:sparkle="%s">\n  <channel>\n    <title>modularOS</title>\n' "$MO_SPARKLE_NS"
  printf '    <item>\n      <title>modularOS %s</title>\n      <pubDate>%s</pubDate>\n' "$VER" "$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
  printf '      <sparkle:version>%s</sparkle:version>\n      <sparkle:shortVersionString>%s</sparkle:shortVersionString>\n' "$CFV" "$VER"
  printf '      <sparkle:minimumSystemVersion>%s</sparkle:minimumSystemVersion>\n' "$MIN"
  printf '      <enclosure url="%s" length="%s" type="application/octet-stream" sparkle:edSignature="%s"/>\n' "$URL" "$LEN" "$SIG"
  printf '    </item>\n  </channel>\n</rss>\n'
} > "$TMP"
_xml_ok "$TMP" || koniec "the generated appcast is not valid XML"
"$SU" ${SUA[@]+"${SUA[@]}"} --disable-signing-warning "$TMP" >/dev/null 2>&1 || koniec "sign_update could not sign the appcast"
E=$(eddsa feed "$TMP" "$PUB") || koniec "the appcast signature does not verify with the app's public key ($E)"
[ "$(_ile_pozycji "$TMP")" = 1 ] && [ "$(_pole "$TMP" 1 version)" = "$CFV" ] && [ "$(_atr "$TMP" 1 url)" = "$URL" ] \
  || koniec "the signed appcast lost its entry"
mv -f "$TMP" "$D/appcast.xml"
ok "appcast.xml: 1 entry ($VER, $CFV), signed feed verified with the app's public key"

krok "Next (by hand, nothing was sent)"
echo "  Attach both files to release v$VER in $KW_REPO (not marked as pre-release, so releases/latest finds it):"
echo "    gh release create v$VER --repo $KW_REPO --title \"modularOS $VER\" --notes-file <notes> \\"
echo "      \"$DMG\" \"$DMG.sha256\" \"$D/appcast.xml\""
echo "  Check: curl -sIL $KW_FEED | head -1   and   curl -sIL $URL | head -1"
