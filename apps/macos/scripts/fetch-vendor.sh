#!/bin/bash
# Składniki moduleONE.app w vendor/ (poza gitem) — jedyny skrypt WP3, który łączy się z siecią (D4 v2 §3, §4, D4-16).
#
# Użycie:
#   scripts/fetch-vendor.sh --sprawdz [--bez-sterownika]
#       BEZ SIECI. Porównuje vendor/ z scripts/vendor.lock: sumy SHA-256 każdego wiersza, `.archive-sha256`
#       wypakowanego Sparkle i podpis pkg producenta (sprawdz_pkg, K0-34). Niczego nie pobiera ani nie tworzy.
#       Tę samą funkcję (sprawdz_vendor w lib-app.sh) woła make-app.sh w etapie 2.
#   scripts/fetch-vendor.sh [--pkg <UsbDisplayV1.2.0.pkg> | --bez-sterownika] [--zapisz-sumy] [--bez-gpg]
#       SIEĆ (ok. 44 MB, jednorazowo, WP3-02 — tylko za jawną zgodą właściciela):
#       Node v24.22.1 darwin-arm64 (HTTPS + podpis GPG SHASUMS256.txt + suma z locka) → vendor/node/{bin/node,LICENSE},
#       Sparkle 2.10.1 (HTTPS + suma z locka) → vendor/Sparkle-2.10.1/, kopia pkg producenta z dysku (bez sieci).
#       Przerwane pobranie wznawia się przy kolejnym uruchomieniu (curl -C - na pliku .part).
#   --pkg <plik>    źródło lokalne pkg producenta; pomijalne, gdy vendor/ ma już zgodną kopię (D4 §4.3)
#   --zapisz-sumy   dopisuje do vendor.lock sumy wierszy z „-” (binarka node, licencje z archiwów); sumy już
#                   przypiętej nigdy nie zmienia — rozjazd z przypiętą sumą kończy skrypt błędem
#   --bez-gpg       pomija weryfikację GPG SHASUMS256.txt Node (zostają HTTPS i suma przypięta w gicie)
#   --bez-sterownika  build „Notch only” (WP-PAKIET P-5): bez pkg producenta modułu — krok „Pkg producenta” i wiersz
#                   usbdisplay-pkg pominięte (pobranie i --sprawdz). Para dla make-app.sh --bez-sterownika.
#
# Kody wyjścia --sprawdz: 0 zgodne · 1 rozjazd (brak pliku, zła albo nieprzypięta suma, zły podpis pkg)
#                         · 2 błąd użycia albo uszkodzony vendor.lock · 3 brak katalogu vendor/ (stan przed WP3-02).
# Teksty licencji Fluxa i Inter Tight nie są pobierane: żyją w core obok zasobów (K0-12b).
set -euo pipefail
source "$(dirname "$0")/lib-app.sh"

pomoc() { sed -n '2,23p' "$0" | sed -e 's/^# //' -e 's/^#$//'; }

SPRAWDZ=0; ZAPISZ=0; BEZ_GPG=0; PKG=""; BEZ_STER=0
while [ $# -gt 0 ]; do
  case "$1" in
    --sprawdz) SPRAWDZ=1 ;;
    --zapisz-sumy) ZAPISZ=1 ;;
    --bez-gpg) BEZ_GPG=1 ;;
    --bez-sterownika) BEZ_STER=1 ;;
    --pkg) [ $# -ge 2 ] && [ -n "$2" ] || { blad "after --pkg give the path to UsbDisplayV1.2.0.pkg"; exit 2; }
           PKG=$2; shift ;;
    -h|--help) pomoc; exit 0 ;;
    *) blad "unknown option: $1 (help: scripts/fetch-vendor.sh --help)"; exit 2 ;;
  esac
  shift
done
# Flaga jest jedynym źródłem trybu: MO_BEZ_STEROWNIKA z otoczenia nie przecieka do pobrania ani kontroli.
if [ $BEZ_STER = 1 ] && [ -n "$PKG" ]; then blad "--bez-sterownika and --pkg exclude each other (a build without the driver or with it)"; exit 2; fi
export MO_BEZ_STEROWNIKA=$BEZ_STER

# ── Tryb --sprawdz: offline ───────────────────────────────────────────────────────────────────────────────────
if [ $SPRAWDZ = 1 ]; then
  if [ $ZAPISZ = 1 ] || [ $BEZ_GPG = 1 ] || [ -n "$PKG" ]; then
    blad "--sprawdz cannot be combined with other options (it is a read-only mode)"; exit 2
  fi
  # Bezpiecznik: w tym trybie żadne narzędzie sieciowe nie ma prawa się uruchomić.
  curl() { blad "fetch-vendor.sh --sprawdz: attempted network use (curl), a script bug"; return 97; }
  gpg()  { blad "fetch-vendor.sh --sprawdz: attempted gpg use, a script bug"; return 97; }
  krok "Checking vendor/ against vendor.lock (no network$(bez_sterownika && echo ', without the UsbDisplay driver'))"
  RC=0; sprawdz_vendor || RC=$?
  case $RC in
    0) ok "vendor/ matches vendor.lock" ;;
    1) blad "vendor/ does not match vendor.lock: run scripts/fetch-vendor.sh (network)" ;;
  esac
  exit $RC
fi

# ── Tryb pobierania: SIEĆ ─────────────────────────────────────────────────────────────────────────────────────
DL="$VENDOR/dl"

# Pobiera <url> do <plik> przez <plik>.part. Plik z przypiętą sumą pomija, gdy już się zgadza; po złej sumie
# kasuje pobrany plik, więc następne uruchomienie zaczyna od zera (D4 §4.1, krytyka drobne 8).
pobierz() {  # <url> <plik> <sha256|->
  local url=$1 f=$2 want=$3 part="$2.part" rc=0
  if [ "$want" != - ] && [ -f "$f" ]; then
    if [ "$(sha256_pliku "$f")" = "$want" ]; then info "$(basename "$f"): already here (checksum matches vendor.lock)"; return 0; fi
    rm -f "$f"; uwaga "$(basename "$f"): checksum ≠ vendor.lock, downloading again"
  fi
  if [ "$want" = - ]; then rm -f "$part" "$f"; fi             # małe pliki bez sumy zawsze świeże
  info "downloading $url"
  curl -fL --proto '=https' --proto-redir '=https' --retry 5 --retry-delay 5 --connect-timeout 30 -C - -o "$part" "$url" || rc=$?
  if [ $rc != 0 ]; then
    if [ "$want" != - ] && [ -f "$part" ] && [ "$(sha256_pliku "$part")" = "$want" ]; then
      info "$(basename "$f"): the file was complete from the previous run"
    else
      case $rc in 22|33|36) rm -f "$part" ;; esac            # serwer odmówił albo nie wznawia — od zera
      koniec "download of $url interrupted (curl: $rc): run again to resume"
    fi
  fi
  if [ "$want" != - ] && [ "$(sha256_pliku "$part")" != "$want" ]; then
    rm -f "$part"
    koniec "SHA-256 of $(basename "$f") ≠ vendor.lock: the file was removed, the next run downloads it from scratch"
  fi
  mv -f "$part" "$f"
}

# Wpisuje sumę w miejsce „-” w kolumnie sha256 wiersza <nazwa>; przypiętej sumy nie zmienia (D4 §4.1, §4.4).
zapisz_sume() {  # <nazwa> <sha256>
  local nazwa=$1 sha=$2 teraz tmp="$LOCK.tmp.$$"
  teraz=$(czytaj_lock "$nazwa" sha256) || koniec "vendor.lock: no row $nazwa"
  if [ "$teraz" = "$sha" ]; then return 0; fi
  [ "$teraz" = - ] || koniec "vendor.lock: $nazwa has the pinned checksum $teraz but the file has $sha; not overwriting (check the source)"
  awk -v k="$nazwa" -v s="$sha" '
    /^[ \t]*(#|$)/ { print; next }
    $1 == k { z = $5; for (i = 6; i <= NF; i++) z = z " " $i
              printf "%-17s%-9s%-36s%-66s%s\n", $1, $2, $3, s, z; next }
    { print }' "$LOCK" > "$tmp" && mv -f "$tmp" "$LOCK" || { rm -f "$tmp"; koniec "could not write $LOCK"; }
  ok "vendor.lock: $nazwa ← $sha"
}

krok "Tools"
for t in curl shasum tar xcrun codesign pkgutil; do
  command -v "$t" >/dev/null 2>&1 || koniec "missing tool: $t"
done
if [ $BEZ_GPG = 0 ]; then
  command -v gpg >/dev/null 2>&1 || koniec "gpg is missing (brew install gnupg), or pass --bez-gpg explicitly (HTTPS and the pinned checksum stay)"
fi
sprawdz_lock || exit 2
mkdir -p "$VENDOR" "$DL"
ok "vendor/: $VENDOR"

krok "Node $(czytaj_lock node-tar wersja) (darwin-arm64)"
V=$(czytaj_lock node-tar wersja)
BASE="https://nodejs.org/dist/v$V"
NT="$VENDOR/$(czytaj_lock node-tar plik)"
pobierz "$(czytaj_lock node-tar zrodlo)" "$NT" "$(czytaj_lock node-tar sha256)"
pobierz "$BASE/SHASUMS256.txt" "$DL/SHASUMS256.txt" -
pobierz "$BASE/SHASUMS256.txt.sig" "$DL/SHASUMS256.txt.sig" -
if [ $BEZ_GPG = 0 ]; then
  export GNUPGHOME="$DL/gnupg"; mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"     # nie dotykamy ~/.gnupg właściciela
  # gpg uruchamia w tym GNUPGHOME własne demony (gpg-agent, keyboxd), które zostawały po skrypcie (WP3-02). Zatrzymujemy
  # je zaraz po weryfikacji i przy każdym wyjściu, także po błędzie (K0-11b). --homedir: tylko demony tego katalogu,
  # nigdy agent ~/.gnupg właściciela.
  zatrzymaj_gpg() { command -v gpgconf >/dev/null 2>&1 && gpgconf --homedir "$GNUPGHOME" --kill all >/dev/null 2>&1 || true; }
  trap zatrzymaj_gpg EXIT
  FPR=$(czytaj_lock node-gpg-key sha256)
  pobierz "$(czytaj_lock node-gpg-key zrodlo)" "$DL/node-key.asc" -
  gpg --batch --quiet --import "$DL/node-key.asc"
  # VALIDSIG: odcisk klucza podpisu, …, na końcu odcisk klucza głównego — przyjmujemy oba miejsca.
  gpg --batch --status-fd 1 --verify "$DL/SHASUMS256.txt.sig" "$DL/SHASUMS256.txt" 2>/dev/null \
    | awk -v f="$FPR" '$2 == "VALIDSIG" { for (i = 3; i <= NF; i++) if ($i == f) ok = 1 } END { exit !ok }' \
    || koniec "the SHASUMS256.txt signature does not come from the key $FPR"
  zatrzymaj_gpg
  ok "SHASUMS256.txt signed by the key $FPR (gpg-agent and keyboxd from ${GNUPGHOME#"$VENDOR"/} stopped: gpgconf --kill all)"
else
  uwaga "--bez-gpg: SHASUMS256.txt without a signature check (HTTPS and the checksum pinned in vendor.lock stay)"
fi
( cd "$VENDOR" && grep " $(basename "$NT")\$" "$DL/SHASUMS256.txt" | shasum -a 256 -c - >/dev/null ) \
  || koniec "SHA-256 $(basename "$NT") ≠ SHASUMS256.txt"
rm -rf "$VENDOR/node"; mkdir -p "$VENDOR/node"
tar -xJf "$NT" -C "$VENDOR/node" --strip-components 1 "node-v$V-darwin-arm64/bin/node" "node-v$V-darwin-arm64/LICENSE"
[ "$(xcrun lipo -archs "$VENDOR/node/bin/node")" = arm64 ] || koniec "vendor/node/bin/node is not arm64"
[ "$("$VENDOR/node/bin/node" --version)" = "v$V" ] || koniec "vendor/node/bin/node is not v$V"
codesign -d --entitlements - --xml "$VENDOR/node/bin/node" > "$DL/node-oryginalne-entitlements.plist" 2>/dev/null || true  # dowód H-D4-02
ok "vendor/node/bin/node v$V arm64, vendor/node/LICENSE"

krok "Sparkle $(czytaj_lock sparkle wersja)"
ST="$VENDOR/$(czytaj_lock sparkle plik)"; SS=$(czytaj_lock sparkle sha256)
[ "$SS" != - ] || koniec "vendor.lock: the Sparkle archive checksum must be pinned before the download (Sparkle publishes no GPG signature)"
pobierz "$(czytaj_lock sparkle zrodlo)" "$ST" "$SS"
SD=$(katalog_sparkle)
rm -rf "$SD"; mkdir -p "$SD"; tar -xJf "$ST" -C "$SD"
for p in Sparkle.framework/Versions/B/Sparkle Sparkle.framework/Versions/B/Autoupdate Sparkle.framework/Versions/B/Updater.app \
         Sparkle.framework/Modules/module.modulemap bin/generate_keys bin/generate_appcast bin/sign_update LICENSE; do
  [ -e "$SD/$p" ] || koniec "no $p in the Sparkle archive (fix the paths in the scripts)"
done
printf '%s\n' "$SS" > "$SD/.archive-sha256"
ok "${SD#"$VENDOR"/}/ from the archive with the pinned checksum"

krok "Display vendor pkg (no network)"
PP="$VENDOR/$(czytaj_lock usbdisplay-pkg plik)"
if bez_sterownika; then
  info "skipped (--bez-sterownika): \"Notch only\" build without the module driver; with the module: --pkg <$(basename "$PP")>"
elif [ -n "$PKG" ]; then
  sprawdz_pkg "$PKG" || koniec "\"${PKG}\" fails the check (SHA-256 from vendor.lock, signature $MO_PKG_TEAM_ID, notarization)"
  cp -p "$PKG" "$PP.part" || koniec "could not copy $PKG to vendor/"
  mv -f "$PP.part" "$PP"
  ok "$(basename "$PP") copied from $PKG"
elif [ -f "$PP" ]; then
  sprawdz_pkg "$PP" || koniec "vendor/$(basename "$PP") fails the check: give --pkg <original>"
  ok "$(basename "$PP") already here"
else
  koniec "the display vendor pkg is missing: give --pkg <path to $(basename "$PP")>, or build without the module driver: --bez-sterownika (\"Notch only\" mode)"
fi

krok "Checksums in vendor.lock"
BRAKI=""
for nazwa in $(wiersze_lock); do
  if bez_sterownika && [ "$nazwa" = usbdisplay-pkg ]; then continue; fi
  if [ "$(czytaj_lock "$nazwa" sha256)" != - ]; then continue; fi
  f="$VENDOR/$(czytaj_lock "$nazwa" plik)"
  [ -f "$f" ] || koniec "missing $f for the row $nazwa"
  if [ $ZAPISZ = 1 ]; then zapisz_sume "$nazwa" "$(sha256_pliku "$f")"; else BRAKI="$BRAKI $nazwa"; fi
done
if [ -n "$BRAKI" ]; then uwaga "unpinned checksums:$BRAKI; run again with --zapisz-sumy and commit vendor.lock"; fi

krok "Final check (no network)"
RC=0; sprawdz_vendor || RC=$?
if [ $RC = 0 ]; then ok "vendor/ matches vendor.lock"; fi
exit $RC
