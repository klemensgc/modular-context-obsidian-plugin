#!/bin/bash
# Testy potoku gotowej aplikacji (.dmg) bez budowy i bez pęku kluczy: prawdziwe skrypty na atrapach w katalogu
# tymczasowym. (1) zbuduj-dmg.sh: kanał obowiązkowy, wybór podpisu ze zmiennych, plan z listą braków.
# (2) sciezki_maszyny i kanal_w_dockd (lib-app.sh) na atrapie bundla. (3) wpis-appcastu.sh z atrapą sign_update
# i jednorazowym kluczem testowym w pliku: wpis powstaje tylko dla notaryzowanego obrazu z kanałem z budowy,
# niezmienionego od budowy, podpisanego kluczem, który aplikacja ma w Info.plist, i tylko dla aplikacji ze znacznikiem
# gotowości pierwszego uruchomienia. (4) bramka_bundla (druga bramka zbuduj-dmg.sh) na atrapie aplikacji i drzewa
# eksportu: każdy przypadek pada po wyłączeniu swojej kontroli. (5)–(6) etap 4 zbuduj-dmg.sh na atrapie budowy
# i stara ścieżka release-appcast.sh. (7) syspolicy_check przed notaryzacją (ulga wyłącznie dla zmierzonego bloku
# głównego programu) i po zszyciu (wiersz sukcesu właściwy dla rodzaju). (8) kontrola_obrazu na katalogu udającym
# zamontowany wolumin: odmowa zmienia nazwę obrazu na .rejected i usuwa .sha256. (9) make-app.sh: pakiet bez
# polecenia `modularos` (bundel, launcher, AGENTS.md) to błąd budowy. Uruchamia go scripts/test.sh.
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"
S="$EKRANIK_ROOT/scripts"
KORZEN=$(cd "$EKRANIK_ROOT/../.." && pwd)
if [ ! -f "$KORZEN/scripts/publikacja/lib-eksport.sh" ]; then
  ok "test-dmg: skipped (the release pipeline runs only in the source repository)"; exit 0
fi
T=$(mktemp -d "${TMPDIR:-/tmp}/mo-test-dmg.XXXXXX"); trap 'rm -rf "$T"' EXIT
N=0; ZLE=0
sprawdz() {  # <opis> <polecenie…> — przypadek ma się udać
  N=$((N + 1)); if "${@:2}" >"$T/out" 2>&1; then ok "$1"; else ZLE=$((ZLE + 1)); blad "$1"; sed 's/^/      /' "$T/out" | tail -8 >&2; fi
}
odmawia() {  # <opis> <oczekiwany kod> <napis w wyjściu> <polecenie…>
  local rc=0; N=$((N + 1))
  "${@:4}" >"$T/out" 2>&1 || rc=$?
  if [ "$rc" = "$2" ] && grep -qF -- "$3" "$T/out"; then ok "$1"; else ZLE=$((ZLE + 1)); blad "$1 (code $rc, expected $2 and \"$3\")"; sed 's/^/      /' "$T/out" | tail -8 >&2; fi
}
bez_podpisu() { env -u MODULEONE_SIGN_ID -u MODULEONE_TEAM_ID -u MODULEONE_NOTARY_PROFILE -u MO_SPARKLE_PUBLIC_KEY "$@"; }
command -v node >/dev/null 2>&1 || koniec "test-dmg.sh needs node in PATH (signatures of the test key)"

krok "1. zbuduj-dmg.sh: channel, signature mode, plan"
odmawia "no --kanal: refused before anything else" 2 "--kanal is required" bez_podpisu "$S/zbuduj-dmg.sh" --sprawdz
odmawia "--kanal dev: refused (only stable or candidate)" 2 '--kanal "dev": stable or candidate' bez_podpisu "$S/zbuduj-dmg.sh" --kanal dev --sprawdz
odmawia "--kanal with an empty value: refused" 2 "after --kanal give a value" bez_podpisu "$S/zbuduj-dmg.sh" --kanal "" --sprawdz
bez_podpisu "$S/zbuduj-dmg.sh" --kanal candidate --sprawdz >"$T/plan" 2>&1 || { blad "plan candidate"; cat "$T/plan" >&2; exit 1; }
sprawdz "no variables: ad hoc, says \"unsigned build: for local inspection only\"" grep -qF "unsigned build: for local inspection only" "$T/plan"
sprawdz "plan: telemetry channel candidate and the candidate appcast" grep -qF "telemetry channel in the service: candidate · updates (Sparkle): https://github.com/klemensgc/modular-os-beta/" "$T/plan"
sprawdz "plan: lists the missing certificate, Sparkle key and notarytool profile" \
  bash -c 'grep -qF "MODULEONE_SIGN_ID:" "$1" && grep -qF "MO_SPARKLE_PUBLIC_KEY:" "$1" && grep -qF "MODULEONE_NOTARY_PROFILE:" "$1"' _ "$T/plan"
sprawdz "plan: the unsigned image name says so" grep -qF -- "-unsigned.dmg" "$T/plan"
ID_NORA="Developer ID Application: Nora Example (ABCDE12345)"
odmawia "Developer ID without the Sparkle key: refused" 2 "MO_SPARKLE_PUBLIC_KEY is required" \
  bez_podpisu env MODULEONE_SIGN_ID="$ID_NORA" "$S/zbuduj-dmg.sh" --kanal stable --sprawdz
odmawia "notarytool profile without Developer ID: refused" 2 "Apple notarizes only apps signed with a Developer ID" \
  bez_podpisu env MODULEONE_NOTARY_PROFILE=nora-notary "$S/zbuduj-dmg.sh" --kanal stable --sprawdz
KT=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$S/testdata/appcast-klucz-testowy.xml")
odmawia "Developer ID with the test key from testdata: refused" 2 "the test key from scripts/testdata" \
  bez_podpisu env MODULEONE_SIGN_ID="$ID_NORA" MO_SPARKLE_PUBLIC_KEY="$KT" "$S/zbuduj-dmg.sh" --kanal stable --sprawdz
odmawia "Developer ID with --szybko: refused" 2 "--szybko works only for an ad hoc build" \
  bez_podpisu env MODULEONE_SIGN_ID="$ID_NORA" MO_SPARKLE_PUBLIC_KEY="$(printf 'B%.0s' {1..43})=" "$S/zbuduj-dmg.sh" --kanal stable --szybko --sprawdz
odmawia "identity without a Team ID in brackets: refused" 2 "MODULEONE_SIGN_ID must look like" \
  bez_podpisu env MODULEONE_SIGN_ID="Developer ID Application: Nora" MO_SPARKLE_PUBLIC_KEY="$(printf 'B%.0s' {1..43})=" "$S/zbuduj-dmg.sh" --kanal stable --sprawdz
# Appcast tylko po https: wiersz http w pliku kanałów i adres http w make-app.sh = odmowa, zanim cokolwiek powstanie.
sed 's#^stable\t\([^\t]*\)\thttps://#stable\t\1\thttp://#' "$S/kanaly-wydania.tsv" > "$T/kanaly-http.tsv"
sprawdz "  (the fixture really has an http row)" grep -q $'^stable\t[^\t]*\thttp://' "$T/kanaly-http.tsv"
odmawia "appcast over http in the channel file: zbuduj-dmg.sh refuses (code 2)" 2 "appcast address for stable must be https://" \
  bez_podpisu env MO_KANALY_PLIK="$T/kanaly-http.tsv" "$S/zbuduj-dmg.sh" --kanal stable --sprawdz
odmawia "make-app.sh --sparkle-feed http://…: refused (code 2)" 2 "--sparkle-feed must be one https:// address" \
  bez_podpisu "$S/make-app.sh" --sparkle-feed http://example.org/appcast.xml
# Display driver: stable defaults to none (the plugin installs this app), candidate includes it; flags win, also
# with a Developer ID.
KB="$(printf 'B%.0s' {1..43})="
bez_podpisu "$S/zbuduj-dmg.sh" --kanal stable --sprawdz >"$T/plan-st" 2>&1 || { blad "plan stable"; cat "$T/plan-st" >&2; exit 1; }
sprawdz "plan stable: no display driver by default" grep -qF "display driver: not included (default for stable; --ze-sterownikiem adds it)" "$T/plan-st"
sprawdz "plan candidate: display driver included by default" grep -qF "display driver: included from vendor/" "$T/plan"
sprawdz "plan stable --ze-sterownikiem: driver included" \
  bash -c 'bez() { env -u MODULEONE_SIGN_ID -u MODULEONE_TEAM_ID -u MODULEONE_NOTARY_PROFILE -u MO_SPARKLE_PUBLIC_KEY "$@"; }; bez "$1/zbuduj-dmg.sh" --kanal stable --ze-sterownikiem --sprawdz | grep -qF "display driver: included from vendor/"' _ "$S"
sprawdz "plan candidate --bez-sterownika with Developer ID: accepted, driver not included" \
  bash -c 'env -u MODULEONE_NOTARY_PROFILE MODULEONE_SIGN_ID="$2" MO_SPARKLE_PUBLIC_KEY="$3" "$1/zbuduj-dmg.sh" --kanal candidate --bez-sterownika --sprawdz | grep -qxF "  display driver: not included"' _ "$S" "$ID_NORA" "$KB"
odmawia "--ze-sterownikiem with --bez-sterownika: refused" 2 "exclude each other" \
  bez_podpisu "$S/zbuduj-dmg.sh" --kanal stable --ze-sterownikiem --bez-sterownika --sprawdz

krok "2. sciezki_maszyny and kanal_w_dockd on a fake bundle"
H="$T/home-nora"; B="$T/Fake.app/Contents"; mkdir -p "$H" "$B/MacOS" "$B/Resources/daemon"
printf 'clean\n' > "$B/Resources/czysty.txt"
printf 'binary\0with %s/Projects/src/x.swift\0' "$H" > "$B/MacOS/moduleONE"
printf 'built by noraexample on this Mac\n' > "$B/Resources/autor.txt"
printf 'see /work/build-root/apps/macos/Sources\n' > "$B/Resources/korzen.txt"
printf '%s\n' "$H" > "$T/poza-bundlem.txt"; ln -s "$T/poza-bundlem.txt" "$B/Resources/dowiazanie"
( export HOME="$H" MO_UZYTKOWNIK=noraexample
  sciezki_maszyny "$T/Fake.app" /work/build-root ) >"$T/sciezki" 2>&1 && RC=0 || RC=$?
sprawdz "planted home folder, user name and build root: code 1" test "$RC" = 1
sprawdz "the hits name the files" bash -c 'grep -qF "Contents/MacOS/moduleONE: $2" "$1" && grep -qF "Contents/Resources/autor.txt: noraexample" "$1" && grep -qF "Contents/Resources/korzen.txt: /work/build-root" "$1"' _ "$T/sciezki" "$H"
sprawdz "a clean file and a link out of the bundle are not reported" bash -c '! grep -qF czysty.txt "$1" && ! grep -qF dowiazanie "$1"' _ "$T/sciezki"
rm -f "$B/MacOS/moduleONE" "$B/Resources/autor.txt" "$B/Resources/korzen.txt"
sprawdz "the same bundle without the planted strings: code 0" env HOME="$H" MO_UZYTKOWNIK=noraexample bash -c 'source "$1/lib-app.sh"; sciezki_maszyny "$2" /work/build-root' _ "$S" "$T/Fake.app"
printf 'x\nvar SERVICE_CHANNEL = channelFromBuild(true ? "candidate" : void 0);\n' > "$B/Resources/daemon/dockd.cjs"
sprawdz "kanal_w_dockd reads the channel esbuild wrote" test "$(kanal_w_dockd "$B/Resources/daemon/dockd.cjs")" = candidate
printf 'var SERVICE_CHANNEL = channelFromBuild(true ? "stable" : void 0);\n' >> "$B/Resources/daemon/dockd.cjs"
sprawdz "kanal_w_dockd with two channel lines: nothing (the caller refuses)" bash -c '! kanal_w_dockd "$1" >/dev/null' _ "$B/Resources/daemon/dockd.cjs"
printf 'var SERVICE_CHANNEL = channelFromBuild(false ? "stable" : void 0);\n' > "$B/Resources/daemon/dockd.cjs"
sprawdz "kanal_w_dockd with an unknown shape: nothing" test -z "$(kanal_w_dockd "$B/Resources/daemon/dockd.cjs" || true)"

printf 'x\nvar SERVICE_CHANNEL = channelFromBuild(true ? "candidate" : void 0);\n' > "$B/Resources/daemon/dockd.cjs"
/usr/libexec/PlistBuddy -c "Add :SUFeedURL string https://example.org/c.xml" "$B/Info.plist" >/dev/null
gotowa() { env HOME="$H" MO_UZYTKOWNIK=noraexample bash -c 'source "$1/lib-app.sh"; sprawdz_gotowa_aplikacje "$2" "$3" "$4" /work/build-root' _ "$S" "$T/Fake.app" "$@"; }
sprawdz "finished app: channel, appcast and no paths match: accepted" gotowa candidate https://example.org/c.xml
odmawia "service built with candidate, pipeline asked for stable: refused" 1 'telemetry channel "candidate", expected stable' gotowa stable https://example.org/c.xml
odmawia "finished app asking another appcast: refused" 1 "SUFeedURL in the bundle" gotowa candidate https://example.org/other.xml
printf 'state in %s/Library\n' "$H" > "$B/Resources/sciezka.txt"
odmawia "finished app with the home folder in a file: refused" 1 "names paths of this Mac" gotowa candidate https://example.org/c.xml
rm -f "$B/Resources/sciezka.txt"

krok "3. wpis-appcastu.sh: signed appcast only for the notarized image of the right channel"
# Jednorazowa para Ed25519 w pliku (nie w pęku kluczy) i atrapa sign_update, która nią podpisuje jak Sparkle.
KL="$T/klucz-testowy.txt"; KL2="$T/inny-klucz.txt"
node -e 'const c=require("crypto"),fs=require("fs");for(const f of process.argv.slice(1)){const k=c.generateKeyPairSync("ed25519").privateKey;fs.writeFileSync(f,k.export({format:"der",type:"pkcs8"}).subarray(-32).toString("base64")+"\n",{mode:0o600});}' "$KL" "$KL2"
PUB=$(node -e 'const c=require("crypto"),fs=require("fs");const s=Buffer.from(fs.readFileSync(process.argv[1],"utf8").trim(),"base64");const k=c.createPrivateKey({key:Buffer.concat([Buffer.from("302e020100300506032b657004220420","hex"),s]),format:"der",type:"pkcs8"});console.log(c.createPublicKey(k).export({format:"der",type:"spki"}).subarray(-32).toString("base64"))' "$KL")
cat > "$T/su.js" <<'JS'
const fs = require("fs"), c = require("crypto");
const a = process.argv.slice(2); let kf = "", f = "";
for (let i = 0; i < a.length; i++) { if (a[i] === "--ed-key-file") kf = a[++i]; else if (a[i] === "--account") i++; else if (!a[i].startsWith("-")) f = a[i]; }
if (!kf) { console.error("no key in the keychain"); process.exit(1); }
const seed = Buffer.from(fs.readFileSync(kf, "utf8").trim(), "base64");
const key = c.createPrivateKey({ key: Buffer.concat([Buffer.from("302e020100300506032b657004220420", "hex"), seed]), format: "der", type: "pkcs8" });
const inny = (p) => p ? c.createPrivateKey({ key: Buffer.concat([Buffer.from("302e020100300506032b657004220420", "hex"), Buffer.from(fs.readFileSync(p, "utf8").trim(), "base64")]), format: "der", type: "pkcs8" }) : key;
const data = fs.readFileSync(f), sig = c.sign(null, data, f.endsWith(".xml") ? inny(process.env.SU_KANAL_KLUCZ) : inny(process.env.SU_OBRAZ_KLUCZ)).toString("base64");
if (f.endsWith(".xml")) fs.appendFileSync(f, `<!-- sparkle-signatures:\nedSignature: ${sig}\nlength: ${data.length}\n-->\n`);
else console.log(`sparkle:edSignature="${sig}" length="${data.length}"`);
JS
printf '#!/bin/bash\nexec node "%s" "$@"\n' "$T/su.js" > "$T/sign_update"; chmod 755 "$T/sign_update"
kanal_wydania candidate
FEED_C=$KW_FEED
wydanie() {  # <katalog> — notaryzowany wynik zbuduj-dmg.sh dla candidate (atrapa)
  local d=$1 p
  rm -rf "$d"; mkdir -p "$d/moduleONE.app/Contents/Resources"
  p="$d/moduleONE.app/Contents/Info.plist"
  printf '{\n  "buildNumber": 6,\n  "firstRunReady": true\n}\n' > "$d/moduleONE.app/Contents/Resources/BUILDINFO.json"
  /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string 1.0.0.6" -c "Add :CFBundleShortVersionString string 1.0.0-beta.6" \
    -c "Add :LSMinimumSystemVersion string 14.0" -c "Add :SUFeedURL string $FEED_C" -c "Add :SUPublicEDKey string $PUB" "$p" >/dev/null
  node -e 'require("fs").writeFileSync(process.argv[1], require("crypto").randomBytes(4096))' "$d/modularOS-1.0.0-beta.6.dmg"
  ( cd "$d" && shasum -a 256 modularOS-1.0.0-beta.6.dmg > modularOS-1.0.0-beta.6.dmg.sha256 )
  printf '{"id":"00000000-0000-0000-0000-000000000000","status":"Accepted"}\n' > "$d/notary-dmg.json"
  printf 'channel\tcandidate\ncommit\t%s\nversion\t1.0.0-beta.6\nbuild\t6\nsignature\tdevid\nnotarized\tyes\ndmg\tmodularOS-1.0.0-beta.6.dmg\nsha256\t%s\nrepo\tklemensgc/modular-os-beta\n' \
    "$(printf '0%.0s' {1..40})" "$(cut -d' ' -f1 < "$d/modularOS-1.0.0-beta.6.dmg.sha256")" > "$d/WYDANIE.tsv"
}
wpis() { env MO_SIGN_UPDATE="$T/sign_update" MO_SPARKLE_KLUCZ_PLIK="${KLUCZ:-$KL}" "$S/wpis-appcastu.sh" "$@"; }
W="$T/wydanie"
wydanie "$W"
sprawdz "notarized candidate image: appcast.xml written" wpis --kanal candidate "$W"
sprawdz "appcast: one entry, URL of the release attachment, version and length" bash -c '
  x=$(xmllint --nonet --xpath "string(/rss/channel/item/enclosure/@url)" "$1/appcast.xml")
  [ "$x" = "https://github.com/klemensgc/modular-os-beta/releases/download/v1.0.0-beta.6/modularOS-1.0.0-beta.6.dmg" ] &&
  [ "$(xmllint --nonet --xpath "count(/rss/channel/item)" "$1/appcast.xml")" = 1 ] &&
  [ "$(xmllint --nonet --xpath "string(/rss/channel/item/enclosure/@length)" "$1/appcast.xml")" = 4096 ]' _ "$W"
sprawdz "appcast: feed signature and image signature verify with the app key" bash -c '
  source "$1/release-appcast.sh"
  eddsa feed "$2/appcast.xml" "$3" >/dev/null &&
  s=$(xmllint --nonet --xpath "string(/rss/channel/item/enclosure/@*[local-name()=\"edSignature\"])" "$2/appcast.xml") &&
  eddsa plik "$2/modularOS-1.0.0-beta.6.dmg" "$s" "$3" >/dev/null' _ "$S" "$W" "$PUB"
wydanie "$W"
odmawia "the stable channel for a candidate image: refused, no appcast" 1 'built for channel "candidate", not stable' wpis --kanal stable "$W"
sprawdz "  … and nothing written" test ! -e "$W/appcast.xml"
wydanie "$W"; printf '{"id":"x","status":"Invalid"}\n' > "$W/notary-dmg.json"
odmawia "notarization Invalid: refused" 1 'notarization of the image: "Invalid"' wpis --kanal candidate "$W"
wydanie "$W"; rm -f "$W/notary-dmg.json"
odmawia "no notarization record: refused" 1 "notary-dmg.json (notarization of the image) is needed" wpis --kanal candidate "$W"
wydanie "$W"; printf 'x' >> "$W/modularOS-1.0.0-beta.6.dmg"
odmawia "image changed after the build: refused" 1 "changed after the build" wpis --kanal candidate "$W"
wydanie "$W"
KLUCZ="$KL2" odmawia "keychain key different from the app's key: refused, no appcast" 1 "does not match the app's SUPublicEDKey" wpis --kanal candidate "$W"
sprawdz "  … and nothing written" bash -c 'test ! -e "$1/appcast.xml" && test ! -e "$1/.appcast-tmp.xml"' _ "$W"
wydanie "$W"
SU_OBRAZ_KLUCZ="$KL2" odmawia "image signed with another key, feed with the right one: refused" 1 "does not match the app's SUPublicEDKey" wpis --kanal candidate "$W"
sprawdz "  … and nothing written" test ! -e "$W/appcast.xml"
wydanie "$W"
SU_KANAL_KLUCZ="$KL2" odmawia "feed signed with another key, image with the right one: refused" 1 "the appcast signature does not verify" wpis --kanal candidate "$W"
sprawdz "  … and nothing written" bash -c 'test ! -e "$1/appcast.xml" && test ! -e "$1/.appcast-tmp.xml"' _ "$W"
wydanie "$W"; /usr/libexec/PlistBuddy -c "Set :SUFeedURL https://example.org/appcast.xml" "$W/moduleONE.app/Contents/Info.plist"
odmawia "app asking a different appcast: refused" 1 "the candidate appcast is" wpis --kanal candidate "$W"
wydanie "$W"; sed -i '' 's/modularOS-1.0.0-beta.6.dmg$/modularOS-1.0.0-beta.6-unsigned.dmg/' "$W/WYDANIE.tsv"
odmawia "an unsigned image named in WYDANIE.tsv: refused" 1 "is not notarized" wpis --kanal candidate "$W"
wydanie "$W"; mv "$W/modularOS-1.0.0-beta.6.dmg" "$T/obraz-gdzie-indziej.dmg"; ln -s "$T/obraz-gdzie-indziej.dmg" "$W/modularOS-1.0.0-beta.6.dmg"
odmawia "the image is a link: refused" 1 "is not a regular file" wpis --kanal candidate "$W"
wydanie "$W"; mv "$W/WYDANIE.tsv" "$T/wydanie-gdzie-indziej.tsv"; mkfifo "$W/WYDANIE.tsv"
odmawia "WYDANIE.tsv is a named pipe: refused without reading it" 1 "is not a regular file" wpis --kanal candidate "$W"
wydanie "$W"; node -e 'require("fs").appendFileSync(process.argv[1], "#".repeat(5000) + "\n")' "$W/WYDANIE.tsv"
odmawia "WYDANIE.tsv over the limit: refused" 1 "expected 1–4096" wpis --kanal candidate "$W"
# Warunek publikacji: znacznik gotowości pierwszego uruchomienia w BUILDINFO.json zbudowanej aplikacji.
BI="$W/moduleONE.app/Contents/Resources/BUILDINFO.json"
wydanie "$W"; printf '{\n  "buildNumber": 6\n}\n' > "$BI"
odmawia "app without the first-run marker: refused" 1 "has no first-run support yet" wpis --kanal candidate "$W"
sprawdz "  … and nothing written" bash -c 'test ! -e "$1/appcast.xml" && test ! -e "$1/.appcast-tmp.xml"' _ "$W"
wydanie "$W"; printf '{\n  "firstRunReady": "true"\n}\n' > "$BI"
odmawia "first-run marker as a string, not true: refused" 1 "has no first-run support yet" wpis --kanal candidate "$W"
wydanie "$W"; mv "$BI" "$T/buildinfo-gdzie-indziej.json"; ln -s "$T/buildinfo-gdzie-indziej.json" "$BI"
odmawia "BUILDINFO.json with the marker is a link: refused" 1 "has no first-run support yet" wpis --kanal candidate "$W"
wydanie "$W"; rm -f "$BI"; mkfifo "$BI"
odmawia "BUILDINFO.json is a named pipe: refused without reading it" 1 "has no first-run support yet" wpis --kanal candidate "$W"
wydanie "$W"; node -e 'require("fs").writeFileSync(process.argv[1], JSON.stringify({ firstRunReady: true, pad: "#".repeat(70000) }))' "$BI"
odmawia "BUILDINFO.json over 64 KB: refused" 1 "has no first-run support yet" wpis --kanal candidate "$W"

krok "4. bramka_bundla: the second gate on the finished app"
# Atrapa drzewa eksportu i aplikacji zbudowanej z niego; prawdziwe narzędzia (lista H7, slady.py) i to repo.
source "$KORZEN/scripts/publikacja/lib-eksport.sh"
NARZ="$KORZEN/scripts/publikacja"
DRZ="$T/drzewo-eksportu"; A="$T/Gate.app"; RS="$A/Contents/Resources"
ODC=$(printf 'export tree of a fake app' | shasum -a 1 | cut -c1-40)
PRYW_NAZWA="klemensgc/modular""os"          # sklejone: przepięcie nazw w eksporcie dotyczy kodu, nie tego testu
# Commit repo z cyfrą i literą w pierwszych 10 znakach (S1 pomija napis z samych cyfr albo samych liter); od HEAD wstecz.
PRYW_HASH=""
for h in $(git -C "$KORZEN" rev-list --max-count=200 HEAD); do
  case "${h:0:10}" in *[0-9]*) case "${h:0:10}" in *[a-f]*) PRYW_HASH=$h; break ;; esac ;; esac
done
[ -n "$PRYW_HASH" ] || koniec "test-dmg.sh: no commit with a digit and a letter in its first 10 characters"
# Napis z prawdziwej listy H7 (dosłowny, same litery): tylko w pamięci testu, nigdy w wyjściu.
IGLA=$(python3 -I -c 'import re,sys
for w in open(sys.argv[1], encoding="utf-8"):
    w = w.strip()
    if re.fullmatch(r"[A-Za-z]{6,}", w): print(w); break' "$NARZ/zakazane-napisy-publiczne.txt")
[ -n "$IGLA" ] || koniec "test-dmg.sh: no plain word on the H7 list to plant"
uloz() {  # świeże drzewo eksportu i aplikacja z niego
  rm -rf "$DRZ" "$A"
  mkdir -p "$DRZ/apps/macos/config" "$DRZ/scripts" "$DRZ/enabler/bin" "$DRZ/enabler/vault/skills"
  printf '{"points": [[0, 0], [1, 1]]}\n' > "$DRZ/apps/macos/config/ekranik-kalibracja.json"
  printf '#!/bin/bash\nDOMYSLNE_REPO="example/release"\n' > "$DRZ/scripts/aktualizuj.sh"
  printf '#!/bin/bash\necho setup\n' > "$DRZ/enabler/bin/modularos-setup"
  printf '# Starter\n' > "$DRZ/enabler/vault/skills/start.md"
  mkdir -p "$A/Contents/MacOS" "$RS/config" "$RS/update" "$RS/enabler/bin" "$RS/enabler/vault/skills"
  printf '\xcf\xfa\xed\xfe\0\0bin\0a clean binary\0' > "$A/Contents/MacOS/moduleONE"
  cp "$DRZ/apps/macos/config/ekranik-kalibracja.json" "$RS/config/"
  cp "$DRZ/scripts/aktualizuj.sh" "$RS/update/"
  cp "$DRZ/enabler/bin/modularos-setup" "$RS/enabler/bin/"
  cp "$DRZ/enabler/vault/skills/start.md" "$RS/enabler/vault/skills/"
  printf '{\n  "moduleONECommit": "%s",\n  "daemonCommit": "%s",\n  "exportTree": "%s"\n}\n' "${ODC:0:12}" "${ODC:0:12}" "$ODC" > "$RS/BUILDINFO.json"
}
bramka() { bramka_bundla "$A" "$NARZ" "$KORZEN" "$DRZ" "$ODC"; }
odmawia_z() {  # <opis> <napis 1> <napis 2> — bramka odmawia (kod 1) i nazywa obie kontrole
  local rc=0; N=$((N + 1)); bramka >"$T/out" 2>&1 || rc=$?
  if [ "$rc" = 1 ] && grep -qF -- "$2" "$T/out" && grep -qF -- "$3" "$T/out"; then ok "$1"
  else ZLE=$((ZLE + 1)); blad "$1 (code $rc, expected 1, \"$2\" and \"$3\")"; sed 's/^/      /' "$T/out" | tail -8 >&2; fi
}
uloz
sprawdz "app built from the export tree: accepted" bramka
uloz; printf 'about this app: %s\n' "$IGLA" > "$RS/o-aplikacji.txt"
odmawia "planted string from the H7 list in Contents/Resources: refused" 1 "Contents/Resources/o-aplikacji.txt · treść · wiersz listy" bramka
sprawdz "  … and the gate output does not name the string" bash -c '! grep -qiF -- "$1" "$2"' _ "$IGLA" "$T/out"
uloz; printf '\xcf\xfa\xed\xfe\0\0bin\0%s\0' "$IGLA" > "$A/Contents/MacOS/moduleONE"
odmawia "planted string from the H7 list in the binary: refused" 1 "Contents/MacOS/moduleONE · treść binarna · wiersz listy" bramka
uloz; printf 'DOMYSLNE_REPO="%s"\n' "$PRYW_NAZWA" | tee -a "$DRZ/scripts/aktualizuj.sh" >> "$RS/update/aktualizuj.sh"
odmawia "source repository name in a script (same in the tree): refused" 1 "G3 nazwa repo prywatnego · Contents/Resources/update/aktualizuj.sh" bramka
uloz; printf '\xcf\xfa\xed\xfe\0\0https://github.com/%s.git\0' "$(printf '%s' "$PRYW_NAZWA" | tr 'a-z' 'A-Z')" > "$A/Contents/MacOS/moduleONE"
odmawia "source repository name in the binary, other letter case: refused" 1 "G3 nazwa repo prywatnego · Contents/MacOS/moduleONE" bramka
uloz; printf '{"points": [[3, 7], [811, 409]]}\n' > "$RS/config/ekranik-kalibracja.json"
odmawia "calibration of another device instead of the export tree's: refused" 1 "G4 Contents/Resources/config/ekranik-kalibracja.json" bramka
uloz; printf '#!/bin/bash\nDOMYSLNE_REPO="example/other"\n' > "$RS/update/aktualizuj.sh"
odmawia "updater not from the export tree: refused" 1 "G4 Contents/Resources/update/aktualizuj.sh" bramka
uloz; printf '# Internal notes\n' > "$RS/enabler/vault/README.md"
odmawia "vault file left out of the export: refused" 1 "G4 Contents/Resources/enabler/vault/README.md" bramka
uloz; rm -f "$RS/config/ekranik-kalibracja.json"
odmawia "calibration missing from the app while the tree has it: refused" 1 "G4 Contents/Resources/config/ekranik-kalibracja.json" bramka
uloz; sed -i '' "s/\"moduleONECommit\": \"${ODC:0:12}\"/\"moduleONECommit\": \"${PRYW_HASH:0:12}\"/" "$RS/BUILDINFO.json"
odmawia_z "commit hash of the source repository in BUILDINFO.json: refused by both checks" "G5 BUILDINFO.json: exportTree, moduleONECommit" \
  "S1 hash commitu repo prywatnego · Contents/Resources/BUILDINFO.json"
uloz; printf 'built from %s\n' "${PRYW_HASH:0:10}" > "$RS/opis.txt"
odmawia "commit hash of the source repository in another file: refused" 1 "S1 hash commitu repo prywatnego · Contents/Resources/opis.txt" bramka
uloz; printf '\xcf\xfa\xed\xfe\0\0/Users/x/Projects/x.swift\0' > "$A/Contents/MacOS/moduleONE"
odmawia "home path of a Mac in the binary: refused" 1 "S2 ścieżka w pliku binarnym · Contents/MacOS/moduleONE" bramka
# Składnik zewnętrzny z h7-wyjatki-bundla.txt (Helpers/node, przypięty w vendor.lock) nie jest czytany; ta sama treść
# w naszej binarce i w zasobach dalej trafia.
uloz; mkdir -p "$A/Contents/Helpers"; printf '\xcf\xfa\xed\xfe\0\0/Users/x/build\0%s\0' "$IGLA" > "$A/Contents/Helpers/node"
sprawdz "third-party Helpers/node with a build path and a listed word: not read (pinned in vendor.lock)" bramka
cp "$A/Contents/Helpers/node" "$RS/narzedzie"
odmawia "the same bytes as an app resource: refused" 1 "Contents/Resources/narzedzie" bramka
uloz; ln -s "$DRZ/scripts/aktualizuj.sh" "$RS/update/aktualizuj-link.sh"; rm "$RS/update/aktualizuj.sh"; mv "$RS/update/aktualizuj-link.sh" "$RS/update/aktualizuj.sh"
odmawia "updater as a link to the tree's file: refused" 1 "G4 Contents/Resources/update/aktualizuj.sh" bramka
uloz; ln -s "$DRZ/scripts/aktualizuj.sh" "$RS/enabler/vault/skills/link.md"
odmawia "a link inside the vault: refused" 1 "G4 Contents/Resources/enabler/vault/skills/link.md: nie zwykły plik" bramka
uloz; mv "$RS/BUILDINFO.json" "$T/bi-gdzie-indziej.json"; ln -s "$T/bi-gdzie-indziej.json" "$RS/BUILDINFO.json"
odmawia "BUILDINFO.json as a link to a correct file: refused" 1 "G5 BUILDINFO.json: exportTree, moduleONECommit" bramka
uloz; rm -f "$RS/BUILDINFO.json"; mkfifo "$RS/BUILDINFO.json"
odmawia "BUILDINFO.json as a named pipe: refused without reading it" 1 "G0 nie zwykły plik · Contents/Resources/BUILDINFO.json" \
  perl -e 'alarm 60; exec @ARGV' -- bash -c 'source "$1/scripts/publikacja/lib-eksport.sh"; bramka_bundla "$2" "$1/scripts/publikacja" "$1" "$3" "$4"' _ "$KORZEN" "$A" "$DRZ" "$ODC"
uloz; odmawia "BUILDINFO.json without exportTree: refused" 1 "G5 BUILDINFO.json: exportTree, moduleONECommit" env A="$A" bash -c '
  source "$1/scripts/publikacja/lib-eksport.sh"; printf "{\"moduleONECommit\": \"%s\"}\n" "${4:0:12}" > "$2/Contents/Resources/BUILDINFO.json"
  bramka_bundla "$2" "$1/scripts/publikacja" "$1" "$3" "$4"' _ "$KORZEN" "$A" "$DRZ" "$ODC"

krok "5. zbuduj-dmg.sh after the build: the real stage 4 on a stand-in (MO_DMG_ATRAPA_BUDOWY, no build)"
# Atrapa w miejscu drzewa eksportu i make-app.sh: drzewo i aplikacja jak uloz; ATRAPA_NAPIS dokłada plik z napisem.
ATR="$T/atrapa-budowy.sh"
cat > "$ATR" <<'SH'
#!/bin/bash
set -euo pipefail
E=$1 OUT=$2 KANAL=$3 FEED=$4; DR="$1/drzewo" A="$2/moduleONE.app"; RS="$2/moduleONE.app/Contents/Resources"
ODC=$(printf 'stand-in export tree' | shasum -a 1 | cut -c1-40); printf '%s\n' "$ODC" > "$E/odcisk"
mkdir -p "$DR/apps/macos/config" "$RS/config" "$RS/daemon" "$A/Contents/MacOS"
printf '{"points": [[0, 0], [1, 1]]}\n' | tee "$DR/apps/macos/config/ekranik-kalibracja.json" > "$RS/config/ekranik-kalibracja.json"
printf '\xcf\xfa\xed\xfe\0\0bin\0a clean binary\0' > "$A/Contents/MacOS/moduleONE"
printf 'var SERVICE_CHANNEL = channelFromBuild(true ? "%s" : void 0);\n' "$KANAL" > "$RS/daemon/dockd.cjs"
/usr/libexec/PlistBuddy -c "Add :SUFeedURL string $FEED" "$A/Contents/Info.plist" >/dev/null
printf '{\n  "moduleONECommit": "%s",\n  "daemonCommit": "%s",\n  "exportTree": "%s"\n}\n' "${ODC:0:12}" "${ODC:0:12}" "$ODC" > "$RS/BUILDINFO.json"
[ -z "${ATRAPA_NAPIS:-}" ] || printf 'about this app: %s\n' "$ATRAPA_NAPIS" > "$RS/o-aplikacji.txt"
SH
chmod 755 "$ATR"
OD="$T/wynik-atrapy"
atrapa() { rm -rf "$OD"; bez_podpisu env MO_DMG_ATRAPA_BUDOWY="$ATR" "$@" "$S/zbuduj-dmg.sh" --kanal candidate --wyjscie "$OD"; }
sprawdz "clean stand-in app: stage 4 passes, no image in this mode" atrapa
sprawdz "  … and no image was made" bash -c '! ls "$1"/*.dmg >/dev/null 2>&1' _ "$OD"
odmawia "stand-in app with a string from the H7 list: code 1, bundle checks fail" 1 "failed the bundle checks" atrapa ATRAPA_NAPIS="$IGLA"
sprawdz "  … no image, the app kept as moduleONE.app.rejected" bash -c '! ls "$1"/*.dmg >/dev/null 2>&1 && test -d "$1/moduleONE.app.rejected" && test ! -e "$1/moduleONE.app"' _ "$OD"
odmawia "stand-in app naming the source repository: code 1, bundle checks fail" 1 "failed the bundle checks" atrapa ATRAPA_NAPIS="https://github.com/$PRYW_NAZWA.git"
sprawdz "  … the app kept as moduleONE.app.rejected" test -d "$OD/moduleONE.app.rejected"
# Kontrola ścieżek maszyny bierze katalog domowy z systemu: HOME i MO_UZYTKOWNIK z otoczenia jej nie wyłączą.
DOM_SYS=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory | sed -n 's/^NFSHomeDirectory: //p')
odmawia "home folder of this Mac in the app, with HOME= and MO_UZYTKOWNIK= set around: refused" 1 "names paths of this Mac" \
  atrapa ATRAPA_NAPIS="state in $DOM_SYS/Library" HOME="$T/inny-dom" MO_UZYTKOWNIK=nikt
odmawia "MO_KANALY_PLIK at a build (not --sprawdz): refused (code 2)" 2 "MO_KANALY_PLIK works only with --sprawdz" \
  atrapa MO_KANALY_PLIK="$S/kanaly-wydania.tsv"
odmawia "the stand-in with signing variables: refused (code 2)" 2 "MO_DMG_ATRAPA_BUDOWY (tests only)" \
  env MO_DMG_ATRAPA_BUDOWY="$ATR" MODULEONE_SIGN_ID="$ID_NORA" MO_SPARKLE_PUBLIC_KEY="$(printf 'B%.0s' {1..43})=" "$S/zbuduj-dmg.sh" --kanal stable --wyjscie "$OD"

krok "6. release-appcast.sh: the old release path takes only an app from the export tree with first-run support"
RA="$T/stare-wydanie"; RBI="$RA/moduleONE.app/Contents/Resources/BUILDINFO.json"
stare() {  # <BUILDINFO.json>
  rm -rf "$RA"; mkdir -p "$RA/moduleONE.app/Contents/Resources"; printf '%s\n' "$1" > "$RBI"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string example.other" "$RA/moduleONE.app/Contents/Info.plist" >/dev/null
}
stare '{"buildNumber": 6, "firstRunReady": true}'
odmawia "app without exportTree (built in the source repository): refused" 1 "zbuduj-dmg.sh" "$S/release-appcast.sh" "$RA"
stare "{\"exportTree\": \"$ODC\"}"
odmawia "app from the export tree without firstRunReady: refused" 1 "zbuduj-dmg.sh" "$S/release-appcast.sh" "$RA"
stare "{\"exportTree\": \"$ODC\", \"firstRunReady\": true}"
odmawia "app with both markers: passes this check (stops later, at the bundle identifier)" 1 "nie ma identyfikatora" "$S/release-appcast.sh" "$RA"

krok "7. syspolicy_check: the pre-notarization check and the hard check after stapling"
# Atrapy narzędzi z testdata/syspolicy/bin (codesign, syspolicy_check, xcrun bez notarytool, hdiutil bez obrazu)
# na atrapie bundla; prawdziwe sprawdz_podpis, sprawdz_po_zszyciu i notarize.sh. Nic nie trafia do Apple.
SP="$S/testdata/syspolicy"; SA="$T/Sig.app"; SO="$T/wyniki-podpisu"; SPD="$T/sp-dziennik"
mkdir -p "$SA/Contents/MacOS" "$SA/Contents/Helpers" "$SA/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app"
: > "$SA/Contents/MacOS/moduleONE"; : > "$SA/Contents/Helpers/node"; : > "$SA/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $MO_BUNDLE_ID" -c "Add :CFBundleShortVersionString string 1.1.0-beta.1" "$SA/Contents/Info.plist" >/dev/null
ID_DEVID="Developer ID Application: Nora Example (ABCDE12345)"
podpis() {  # <tożsamość> [zmienne atrap…] — sprawdz_podpis na atrapach
  local id=$1; shift
  rm -rf "$SO" "$SPD"; mkdir -p "$SO"
  env PATH="$SP/bin:$PATH" ATRAPA_ENT_DIR="$EKRANIK_ROOT/entitlements" ATRAPA_SP_DZIENNIK="$SPD" "$@" \
    bash -c 'source "$1/lib-app.sh"; sprawdz_podpis "$2" "$3" "$4" "$5" ABCDE12345' _ "$S" "$SA" "$id" "$EKRANIK_ROOT/entitlements/moduleONE.entitlements" "$SO"
}
devid() { podpis "$ID_DEVID" ATRAPA_SP_ZGLOSZENIE_KOD=70 "$@"; }
sprawdz "Developer ID, measured output: the build goes on (only the general Gatekeeper rejection for the main program)" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne.txt"
cp "$T/out" "$T/out-ogolne"
sprawdz "  … the result is saved in the results folder" cmp -s "$SP/przed-ogolne.txt" "$SO/syspolicy-notary-submission.txt"
sprawdz "  … and an information line names who decides" bash -c 'grep -qF "the known result for a correctly signed app before notarization; the notary service decides" "$1"' _ "$T/out-ogolne"
sprawdz "  … the fixture is the measured text (sentence on improving syspolicy_check, File path on its own line)" bash -c '
  grep -qxF "    File: " "$1" && grep -qxF "        moduleONE.app/Contents/MacOS/moduleONE " "$1" &&
  grep -qxF "        sysdiagnose taken immediately after running syspolicy_check. " "$1"' _ "$SP/przed-ogolne.txt"
sprawdz "the same general block with other spacing and line wrapping: the build goes on" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-inne-odstepy.txt"
odmawia "general rejection worded in a version never measured: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-stare-zdanie.txt"
# Ulga tylko dla zmierzonego bloku: każda inna postać ogólnego odrzucenia zatrzymuje budowę.
odmawia "general rejection for Contents/Helpers/node: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-node.txt"
odmawia "general rejection for the main program and for Sparkle Autoupdate: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-autoupdate.txt"
odmawia "general Full Error with a sentence added after it: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-doklejone.txt"
odmawia "general rejection with a Suggested Fix: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-podpowiedz.txt"
odmawia "general rejection under another block title: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-inny-tytul.txt"
odmawia "general rejection without a File field: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-bez-pliku.txt"
odmawia "the general block for the main program twice: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-dwa-bloki.txt"
odmawia "general block under the pre-distribution header: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-dystrybucja.txt"
odmawia "another finding next to the general one: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-i-inne.txt"
odmawia "another finding alone: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-inne.txt"
odmawia "general Full Error with another Type: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne-inny-typ.txt"
odmawia "failure header without any block: refused" 1 "syspolicy_check notary-submission reports errors" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-sam-naglowek.txt"
odmawia "error code with empty output: refused" 1 "syspolicy_check notary-submission reports errors (code 70" devid
sprawdz "  … and the empty result is still saved" test -f "$SO/syspolicy-notary-submission.txt"
odmawia "general rejection, then the time limit runs out: refused" 1 "did not finish in time" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne.txt" ATRAPA_SP_SPI=30 MO_LIMIT_SYSPOLICY=2
# Bez syspolicy_check w PATH: katalog z samymi potrzebnymi narzędziami systemu i atrapą codesign.
NB="$T/bez-syspolicy"; mkdir -p "$NB"; ln -s "$SP/bin/codesign" "$NB/codesign"
for t in bash grep sed awk mktemp rm cat basename sort tr sleep pgrep ps head tail cut wc env dirname printf; do
  p=$(command -v "$t" 2>/dev/null) && [ "${p#/}" != "$p" ] && ln -s "$p" "$NB/$t"
done
odmawia "syspolicy_check missing: refused" 1 "syspolicy_check notary-submission reports errors (code 127" \
  env PATH="$NB" ATRAPA_ENT_DIR="$EKRANIK_ROOT/entitlements" "$NB/bash" -c 'source "$1/lib-app.sh"; sprawdz_podpis "$2" "$3" "$4" "$5" ABCDE12345' \
  _ "$S" "$SA" "$ID_DEVID" "$EKRANIK_ROOT/entitlements/moduleONE.entitlements" "$SO"
odmawia "general rejection, but another signature check fails (no hardened runtime): refused" 1 "accepted only when every other signature check passes" \
  devid ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne.txt" ATRAPA_BEZ_RUNTIME=1
sprawdz "the check passes with no findings: the build goes on (unchanged)" \
  podpis "$ID_DEVID" ATRAPA_SP_ZGLOSZENIE="$SP/po-zgloszenie-ok.txt"
sprawdz "ad hoc signature: accepted as before" podpis - ATRAPA_PODPIS=adhoc ATRAPA_SP_ZGLOSZENIE_KOD=70
sprawdz "  … syspolicy_check is not run" test ! -e "$SPD"
ID_LOK="Apple Development: Nora Example (ABCDE12345)"
sprawdz "local signature: accepted as before" podpis "$ID_LOK" ATRAPA_PODPIS=lokalny ATRAPA_AUTHORITY="$ID_LOK" ATRAPA_SP_ZGLOSZENIE_KOD=70
sprawdz "  … syspolicy_check is not run" test ! -e "$SPD"

# Po zszyciu biletu: każde zgłoszenie = błąd.
zszyta() { rm -rf "$SO"; mkdir -p "$SO"; env PATH="$SP/bin:$PATH" ATRAPA_SP_ZGLOSZENIE="$SP/po-zgloszenie-ok.txt" ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-ok.txt" "$@" \
  bash -c 'source "$1/lib-app.sh"; sprawdz_po_zszyciu "$2" "$3"' _ "$S" "$SA" "$SO"; }
sprawdz "after stapling, both checks pass: accepted" zszyta
sprawdz "  … both results saved" bash -c 'test -s "$1/syspolicy-notary-submission-stapled.txt" && test -s "$1/syspolicy-distribution-stapled.txt"' _ "$SO"
odmawia "after stapling, the general Gatekeeper rejection: refused" 1 "after notarization and stapling, syspolicy_check notary-submission reports findings" \
  zszyta ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne.txt" ATRAPA_SP_ZGLOSZENIE_KOD=70
odmawia "after stapling, a distribution finding: refused" 1 "after notarization and stapling, syspolicy_check distribution reports findings" \
  zszyta ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-bilet.txt" ATRAPA_SP_DYSTRYBUCJA_KOD=70
odmawia "after stapling, a finding with code 0: refused" 1 "syspolicy_check distribution reports findings" \
  zszyta ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-bilet.txt"
odmawia "after stapling, code 0 with empty output: refused" 1 "syspolicy_check notary-submission reports findings" \
  zszyta ATRAPA_SP_ZGLOSZENIE=
odmawia "after stapling, notary-submission answers with the pre-distribution success line: refused" 1 "syspolicy_check notary-submission reports findings" \
  zszyta ATRAPA_SP_ZGLOSZENIE="$SP/po-dystrybucja-ok.txt"
odmawia "after stapling, distribution answers with the pre-notarization success line: refused" 1 "syspolicy_check distribution reports findings" \
  zszyta ATRAPA_SP_DYSTRYBUCJA="$SP/po-zgloszenie-ok.txt"
# notarize.sh: runda aplikacji już przyjęta (bez wysyłki; atrapa xcrun i tak odmawia notarytool), zszycie atrapą,
# potem twarda kontrola: zgłoszenie = koniec przed obrazem.
NZ="$T/notaryzacja"
notaryzuj() {
  rm -rf "$NZ"; mkdir -p "$NZ"; cp -R "$SA" "$NZ/moduleONE.app"
  printf '{"id":"00000000-0000-0000-0000-000000000000","status":"Accepted"}\n' > "$NZ/notary-app.json"; printf '{}\n' > "$NZ/notary-app-log.json"
  : > "$NZ/modularOS-1.1.0-beta.1.dmg"; : > "$NZ/modularOS-1.1.0-beta.1.dmg.sha256"
  env PATH="$SP/bin:$PATH" ATRAPA_ENT_DIR="$EKRANIK_ROOT/entitlements" MODULEONE_SIGN_ID="$ID_DEVID" MODULEONE_TEAM_ID=ABCDE12345 \
    MODULEONE_NOTARY_PROFILE=nora-stand-in MO_DMG_NAZWA=modularOS-1.1.0-beta.1.dmg MO_DMG_WOLUMIN=modularOS \
    ATRAPA_SP_ZGLOSZENIE="$SP/po-zgloszenie-ok.txt" ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-ok.txt" "$@" "$S/notarize.sh" "$NZ"
}
odmawia "notarize.sh: stapled app with a distribution finding stops before the image" 1 "zszyta aplikacja nie przechodzi syspolicy_check" \
  notaryzuj ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-bilet.txt" ATRAPA_SP_DYSTRYBUCJA_KOD=70
sprawdz "  … no image left to publish" bash -c '! ls "$1"/*.dmg "$1"/*.dmg.sha256 >/dev/null 2>&1 && test -f "$1/modularOS-1.1.0-beta.1.dmg.rejected"' _ "$NZ"
odmawia "notarize.sh: stapled app with the general rejection stops before the image" 1 "zszyta aplikacja nie przechodzi syspolicy_check" \
  notaryzuj ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne.txt" ATRAPA_SP_ZGLOSZENIE_KOD=70
sprawdz "  … no image left to publish" bash -c '! ls "$1"/*.dmg >/dev/null 2>&1' _ "$NZ"
sprawdz "zbuduj-dmg.sh: the app in the mounted image goes through kontrola_obrazu, a refusal ends the build" \
  bash -c 'grep -A1 -F "kontrola_obrazu \"\$MNT\" \"\$DMG\" \"\$APP\" \"\$TRYB\" \"\$PROFIL\" \"\$OUT\" " "$1" \
    | grep -qF "|| { hdiutil detach -quiet \"\$MNT\" 2>/dev/null || true; MNT=\"\"; koniec "' _ "$S/zbuduj-dmg.sh"
# Próbna notaryzacja: te same funkcje, bez własnej kontroli syspolicy_check (budowa zaślepki wymaga Swifta i vendor/).
sprawdz "proba-notaryzacji.sh: the signature is checked by sprawdz_podpis" \
  grep -qE '^sprawdz_podpis "\$APP" "\$ID" "\$ENT_APP" "\$OUT" "\$\{TEAM-\}" \|\| koniec ' "$S/proba-notaryzacji.sh"
sprawdz "proba-notaryzacji.sh: no syspolicy_check of its own" bash -c '! grep -vE "^[[:space:]]*#" "$1" | grep -qE "syspolicy_check (notary-submission|distribution) \"\\\$"' _ "$S/proba-notaryzacji.sh"
sprawdz "zbuduj-dmg.sh: a not-notarized image says the pre-notarization check is not resolved" \
  grep -qF "The pre-notarization check (syspolicy_check notary-submission) is not resolved" "$S/zbuduj-dmg.sh"

krok "8. kontrola_obrazu: the app in the mounted image (a folder stands in for the volume)"
# Prawdziwa kontrola_obrazu z zbuduj-dmg.sh na katalogu udającym zamontowany wolumin: aplikacja z uloz (krok 4),
# atrapa syspolicy_check (krok 7), obraz i suma jako puste pliki. Nic nie jest montowane.
WOL="$T/wolumin"; OB="$T/obraz"; OBD="$T/obraz/modularOS-1.1.0-beta.1.dmg"
WZ_REPO="$PRYW_NAZWA([^A-Za-z0-9_-]|\$)"
obraz_uloz() {
  uloz; rm -rf "$WOL" "$OB" "$SPD"; mkdir -p "$WOL" "$OB"
  cp -R "$A" "$WOL/moduleONE.app"; cp -R "$A" "$OB/moduleONE.app"
  : > "$OBD"; printf '0  modularOS-1.1.0-beta.1.dmg\n' > "$OBD.sha256"
}
obraz_kontrola() {  # [zmienne…] — TRYB_OBRAZU (devid), PROFIL_OBRAZU (profil notaryzacji) i zmienne atrap
  env PATH="$SP/bin:$PATH" ATRAPA_SP_ZGLOSZENIE="$SP/po-zgloszenie-ok.txt" ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-ok.txt" \
    ATRAPA_SP_DZIENNIK="$SPD" "$@" bash -c 'source "$1/apps/macos/scripts/lib-app.sh"; source "$1/scripts/publikacja/lib-eksport.sh"
    kontrola_obrazu "$2" "$3" "$4" "${TRYB_OBRAZU:-devid}" "${PROFIL_OBRAZU-nora-stand-in}" "$5" "$6" "$1" "$7" "$8" "$9"' \
    _ "$KORZEN" "$WOL" "$OBD" "$OB/moduleONE.app" "$OB" "$NARZ" "$DRZ" "$ODC" "$WZ_REPO"
}
odrzucony() { test -f "$OBD.rejected" && test ! -e "$OBD" && test ! -e "$OBD.sha256" && test -d "$OB/moduleONE.app.rejected" && test ! -e "$OB/moduleONE.app"; }
nietkniety() { test -f "$OBD" && test -f "$OBD.sha256" && test ! -e "$OBD.rejected" && test -d "$OB/moduleONE.app"; }
obraz_uloz
sprawdz "notarized image, clean app: accepted" obraz_kontrola
sprawdz "  … the image and its .sha256 stay" nietkniety
sprawdz "  … both checks after stapling ran on the app in the volume" bash -c 'test -s "$1/syspolicy-notary-submission-stapled-image.txt" && test -s "$1/syspolicy-distribution-stapled-image.txt"' _ "$OB"
obraz_uloz
odmawia "notarized image, syspolicy_check distribution reports a finding: refused" 1 "fails syspolicy_check after notarization" \
  obraz_kontrola ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-bilet.txt" ATRAPA_SP_DYSTRYBUCJA_KOD=70
sprawdz "  … the image is renamed to .rejected and its .sha256 is gone" odrzucony
obraz_uloz
odmawia "notarized image, the general Gatekeeper rejection after stapling: refused" 1 "fails syspolicy_check after notarization" \
  obraz_kontrola ATRAPA_SP_ZGLOSZENIE="$SP/przed-ogolne.txt" ATRAPA_SP_ZGLOSZENIE_KOD=70
sprawdz "  … the image is renamed to .rejected and its .sha256 is gone" odrzucony
obraz_uloz; printf 'about this app: %s\n' "$IGLA" > "$WOL/moduleONE.app/Contents/Resources/o-aplikacji.txt"
odmawia "the app in the volume fails the bundle gate: refused" 1 "failed the bundle checks above" obraz_kontrola
sprawdz "  … the image is renamed to .rejected and its .sha256 is gone" odrzucony
obraz_uloz; mkdir -p "$WOL/.background"; printf 'https://github.com/%s.git\n' "$PRYW_NAZWA" > "$WOL/.background/notes.txt"
odmawia "the volume names the source repository outside the app: refused" 1 "the image names the source repository in: .background/notes.txt" obraz_kontrola
sprawdz "  … the image is renamed to .rejected and its .sha256 is gone" odrzucony
obraz_uloz
sprawdz "signed but not notarized image: the bundle gate only (no syspolicy_check)" \
  obraz_kontrola PROFIL_OBRAZU= ATRAPA_SP_DYSTRYBUCJA="$SP/po-dystrybucja-bilet.txt" ATRAPA_SP_DYSTRYBUCJA_KOD=70
sprawdz "  … syspolicy_check is not run" test ! -e "$SPD"
sprawdz "  … the image and its .sha256 stay" nietkniety

krok "9. make-app.sh: the modularos command is required in the package"
# Funkcja kroku 7 i warunek kroku 4 wyjęte z prawdziwego make-app.sh (bez budowy) i uruchomione na atrapie pakietu:
# Helpers/node to node z PATH, bundel polecenia to atrapa drukująca stały tekst przewodnika.
M="$S/make-app.sh"
awk '/^sprawdz_przewodnik_agenta\(\)/,/^}/' "$M" > "$T/przewodnik.sh"
sprawdz "  (the function is found in make-app.sh)" grep -q '^sprawdz_przewodnik_agenta()' "$T/przewodnik.sh"
przewodnik() { bash -c 'source "$1/lib-app.sh"; source "$2"; sprawdz_przewodnik_agenta "$3"' _ "$S" "$T/przewodnik.sh" "$T/Agent.app"; }
PA="$T/Agent.app/Contents"; mkdir -p "$PA/Helpers" "$PA/Resources/daemon" "$PA/Resources/agent"
ln -s "$(command -v node)" "$PA/Helpers/node"
odmawia "no modularos command in the bundle (0 of 3): refused" 1 "(0 of 3)" przewodnik
printf 'process.stdout.write("# modularOS for agents\\n");\n' > "$PA/Resources/daemon/modularos.cjs"
printf '#!/bin/bash\n' > "$PA/Resources/agent/modularos-launcher.sh"; chmod 755 "$PA/Resources/agent/modularos-launcher.sh"
odmawia "the guide is missing (2 of 3): refused" 1 "(2 of 3)" przewodnik
printf '# modularOS for agents\n' > "$PA/Resources/agent/AGENTS.md"
sprawdz "all three, AGENTS.md = the guide of the bundle: passes" przewodnik
printf '# modularOS for agents, edited\n' > "$PA/Resources/agent/AGENTS.md"
odmawia "AGENTS.md differs from the guide of the bundle: refused" 1 "differs from modularos guide" przewodnik
grep -F '[ -f "$DIST/modularos.cjs" ] || koniec' "$M" | head -1 > "$T/krok4.sh"
sprawdz "  (step 4 has the check for dist/modularos.cjs)" test -s "$T/krok4.sh"
mkdir -p "$T/dist-bez-polecenia"; : > "$T/dist-bez-polecenia/dockd.cjs"
odmawia "step 4 without dist/modularos.cjs: the build stops" 1 "the package must carry the modularos command" \
  bash -c 'source "$1/lib-app.sh"; DIST="$2"; CORE=core; source "$3"; echo still-building' _ "$S" "$T/dist-bez-polecenia" "$T/krok4.sh"
: > "$T/dist-bez-polecenia/modularos.cjs"
sprawdz "step 4 with dist/modularos.cjs: goes on" \
  bash -c 'source "$1/lib-app.sh"; DIST="$2"; CORE=core; source "$3"; echo still-building' _ "$S" "$T/dist-bez-polecenia" "$T/krok4.sh"

krok "Result"
if [ $ZLE = 0 ]; then ok "test-dmg: $N cases, 0 errors"; else blad "test-dmg: $N cases, $ZLE errors"; exit 1; fi
