#!/bin/bash
# Wspólne funkcje skryptów wydania moduleONE (D4 v2 §3, D4-32): fetch-vendor.sh, test-wersje.sh, a od WP3-03/04
# także make-app.sh, notarize.sh, proba-notaryzacji.sh i release-appcast.sh; dev scripts/build.sh bierze stąd wersję
# (ustaw_pola_plist --bez-tozsamosci, K0-05c); od WP3-05 testy dymne bundla (test_dymny, etap 10 make-app.sh).
# Plik dołącza się przez `source`; sam niczego nie robi.
# Samodzielny — bez `source wspolne.sh` (D3 usuwa wspolne.sh po WP2).
#
# Czysty bash 3.2 (/bin/bash z macOS): bez tablic asocjacyjnych, `mapfile`, `${x,,}` i `local -n`.
# Funkcje sprawdzające zwracają kod (1 = niezgodność, 2 = złe wejście) z komunikatem na stderr, zamiast kończyć
# skrypt — o przerwaniu decyduje wołający (`… || koniec "…"`). `koniec` kończy skrypt kodem 1.
set -euo pipefail

EKRANIK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Katalog składników i plik sum. Domyślnie <drzewo>/vendor i <drzewo>/scripts/vendor.lock. vendor/ żyje wyłącznie
# w głównym drzewie ekranik (poza gitem, K0-07a); worktree (.wt/*) dostaje dowiązanie vendor -> ../../vendor,
# wykluczone w .git/info/exclude (K0-07c) — wtedy MO_VENDOR_DIR jest zbędny, a Package.swift sam linkuje Sparkle.
# MO_VENDOR_DIR wskazuje vendor/ spoza tego drzewa: prawdziwy vendor/ głównego drzewa z worktree bez dowiązania
# (make-app.sh dokłada wtedy flagi Sparkle do swift build, etap 5) albo atrapę testu w katalogu tymczasowym.
# MO_VENDOR_LOCK służy wyłącznie testom; wydanie czyta lock z gita.
VENDOR="${MO_VENDOR_DIR:-$EKRANIK_ROOT/vendor}"
LOCK="${MO_VENDOR_LOCK:-$EKRANIK_ROOT/scripts/vendor.lock}"

# Format CFBundleVersion (D4 §10.6, K0-08): 4 = X.Y.Z.N; 9 = XXYYZZNNN (liczba X·10⁷ + Y·10⁵ + Z·10³ + N).
# Przejście 4 → 9 tylko, gdy notaryzacja ostrzeże o czterech członach (H-D4-22), i nigdy z powrotem.
FORMAT_CFBUNDLEVERSION=4

# Tożsamość aplikacji, zamrożona od 1.0 (D4-01, K0-05). Pola tożsamości w szablonie Resources/Info.plist mają do
# wycofania scripts/build.sh wartości Ekranika; na moduleONE ustawia je `ustaw_pola_plist` (dziennik WP3-01).
MO_BUNDLE_ID=com.receptionos.moduleone
MO_NODE_ID=com.receptionos.moduleone.node
MO_DMG_ID=com.receptionos.moduleone.dmg
MO_NAZWA=moduleONE                              # CFBundleExecutable i nazwa pliku moduleONE.app (Sparkle, DMG, AppLocation)
# Nazwa wyświetlana (K0-87, DT-15): CFBundleName oraz CFBundleDisplayName i CFBundleName w Resources/{pl,en}.lproj/
# InfoPlist.strings — menu, „O programie”, Finder, Launchpad, Spotlight, Dock, monity zgód. Niezlokalizowany
# CFBundleDisplayName = MO_NAZWA, czyli nazwa pliku pakietu bez „.app”: tylko przy tej równości system pokazuje
# nazwę zlokalizowaną (LSHasLocalizedDisplayName), a nie nazwę pliku. Rozdzielona od MO_NAZWA: identyfikator
# i wykonywalny zostają (zmiana kasuje zgody TCC i psuje codesign verify).
MO_NAZWA_WYSW=modularOS
MO_PKG_TEAM_ID=HMU42KYSV9                       # Developer ID Installer producenta UsbDisplay (K0-34, D4-30)

# Wiersze, których skrypty wydania wymagają w vendor.lock (§4.5; teksty Flux/Inter Tight żyją w core, K0-12b).
LOCK_WYMAGANE="node-tar node-bin node-gpg-key sparkle usbdisplay-pkg license-node license-sparkle"

# Build bez sterownika UsbDisplay (WP-PAKIET P-5, tryb „Notch only”, K0-86): MO_BEZ_STEROWNIKA=1 ustawiają
# `make-app.sh --bez-sterownika` i `fetch-vendor.sh --bez-sterownika`. Wtedy sprawdz_vendor pomija wiersz
# usbdisplay-pkg (pliku producenta nie ma w gicie, nowa osoba go nie ma), a zapisz_buildinfo wpisuje
# "usbDisplayPkg": "none". Wiersz usbdisplay-pkg w vendor.lock zostaje (build z modułem i devid go wymagają).
bez_sterownika() { [ "${MO_BEZ_STEROWNIKA:-0}" = 1 ]; }

# Format VERSION i BUILDNUMBER (D4 §5.2 etap 1, K0-08, K0-08b). Ostrzej niż D4: bez zer wiodących (bash czytałby
# „08” jako liczbę ósemkową), człon ≤ 9 cyfr, beta od 1. BUILDNUMBER ≤ 999, żeby zapas XXYYZZNNN był możliwy.
RE_WERSJA='^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})(-beta\.([1-9][0-9]{0,8}))?$'
RE_NUMER_BUDOWY='^[1-9][0-9]{0,2}$'

# ── Komunikaty ────────────────────────────────────────────────────────────────────────────────────────────────
# Kolory tylko w terminalu (w pliku logu byłyby śmieciami).
if [ -t 1 ]; then
  _b=$'\033[1m'; _d=$'\033[2m'; _g=$'\033[32m'; _y=$'\033[33m'; _r=$'\033[31m'; _n=$'\033[0m'
else
  _b=""; _d=""; _g=""; _y=""; _r=""; _n=""
fi
krok()  { echo; echo "${_b}== $1${_n}"; }
ok()    { echo "  ${_g}OK${_n}  $1"; }
uwaga() { echo "  ${_y}!!${_n}  $1"; }
info()  { echo "  ${_d}$1${_n}"; }
blad()  { echo "  ${_r}ERROR${_n} $1" >&2; }
koniec(){ blad "$1"; exit 1; }

# ── Pliki i sumy ──────────────────────────────────────────────────────────────────────────────────────────────
# SHA-256 pliku (64 znaki hex). Czyta przez stdin, więc nazwa pliku nie zmienia formatu wyniku shasum.
sha256_pliku() {  # <plik>
  local s
  [ -f "${1-}" ] || { blad "sha256_pliku: no file \"${1-}\""; return 1; }
  s=$(shasum -a 256 < "$1") || { blad "sha256_pliku: shasum could not read \"$1\""; return 1; }
  printf '%s\n' "${s%% *}"
}

# ── vendor.lock (§4.5) ────────────────────────────────────────────────────────────────────────────────────────
# Format: wiersz = `nazwa wersja plik sha256 źródło…` rozdzielone białymi znakami; `#` zaczyna komentarz.
# `-` w kolumnie sha256 = suma jeszcze nieprzypięta (dopisuje ją `fetch-vendor.sh --zapisz-sumy`); `n/d` = kolumna
# nie dotyczy wiersza. Kolumna sha256 wiersza `*-gpg-key` to odcisk klucza GPG (40 znaków hex), nie suma pliku.

# Wartość kolumny wiersza; jedyny czytnik pliku. Kolumna `zrodlo` to reszta wiersza (może mieć spacje).
czytaj_lock() {  # <nazwa> <wersja|plik|sha256|zrodlo>
  local nazwa=${1-} kol=${2-} n v
  case "$kol" in wersja) n=2 ;; plik) n=3 ;; sha256) n=4 ;; zrodlo) n=5 ;;
    *) blad "czytaj_lock: unknown column \"${kol}\" (wersja, plik, sha256, zrodlo)"; return 2 ;; esac
  [ -n "$nazwa" ] || { blad "czytaj_lock: no row name"; return 2; }
  [ -f "$LOCK" ] || { blad "missing file $LOCK"; return 2; }
  v=$(awk -v k="$nazwa" -v n="$n" '
    /^[ \t]*(#|$)/ { next }
    $1 == k { c++; if (NF < 5) { zly = 1; next }
              if (n < 5) w = $n; else { w = $5; for (i = 6; i <= NF; i++) w = w " " $i } }
    END { if (c != 1 || zly) exit 1; print w }' "$LOCK") \
    || { blad "vendor.lock: row \"${nazwa}\" is missing, duplicated or has fewer than 5 columns"; return 1; }
  printf '%s\n' "$v"
}

# Kontrola formatu całego pliku (bez dostępu do vendor/): kolumny, nazwy, sumy, ścieżki, wymagane wiersze.
sprawdz_lock() {
  [ -f "$LOCK" ] || { blad "missing file $LOCK"; return 2; }
  awk -v wymagane="$LOCK_WYMAGANE" '
    function zle(m) { printf "  vendor.lock:%d: %s\n", NR, m > "/dev/stderr"; bledy++ }
    /^[ \t]*(#|$)/ { next }
    {
      if (NF < 5) { zle("fewer than 5 columns (name version file sha256 source)"); next }
      if ($1 !~ /^[a-z0-9][a-z0-9-]*$/) zle("name \"" $1 "\" outside [a-z0-9-]")
      if (byl[$1]++) zle("duplicated row \"" $1 "\"")
      if ($2 != "n/d" && $2 !~ /^[0-9][0-9.]*$/) zle("version \"" $2 "\" (numbers with dots or n/d)")
      if ($3 != "n/d" && ($3 ~ /^\// || $3 ~ /(^|\/)\.\.(\/|$)/)) zle("file \"" $3 "\" must be relative to vendor/, without ..")
      if ($1 ~ /-gpg-key$/) {
        if (length($4) != 40 || $4 !~ /^[0-9A-F]+$/) zle("the GPG key fingerprint must have 40 characters 0-9A-F")
      } else if ($4 != "-" && (length($4) != 64 || $4 !~ /^[0-9a-f]+$/)) zle("sha256 \"" $4 "\" (64 characters 0-9a-f or -)")
      if ($3 == "n/d" && $1 !~ /-gpg-key$/) zle("a row without a file (n/d) is allowed only for a GPG key")
    }
    END {
      n = split(wymagane, w, " ")
      for (i = 1; i <= n; i++) if (!(w[i] in byl)) { printf "  vendor.lock: missing required row \"%s\"\n", w[i] > "/dev/stderr"; bledy++ }
      exit (bledy > 0 ? 1 : 0)
    }' "$LOCK" || { blad "vendor.lock has format errors ($LOCK)"; return 2; }
}

# Nazwy wierszy w kolejności pliku (jedna na linię).
wiersze_lock() { awk '/^[ \t]*(#|$)/ { next } { print $1 }' "$LOCK"; }

# Katalog wypakowanego Sparkle (ścieżka -F z K0-07; Package.swift szuka vendor/Sparkle-2.10.1/Sparkle.framework).
katalog_sparkle() { local v; v=$(czytaj_lock sparkle wersja) || return $?; printf '%s\n' "$VENDOR/Sparkle-$v"; }

# Pkg producenta (K0-34, D4-30): SHA-256 = vendor.lock ORAZ `pkgutil --check-signature` z certyfikatem liścia
# „Developer ID Installer: … (HMU42KYSV9)” i „Notarization: trusted”. Bez słów o ważności certyfikatu (wygasa
# 2027-02-01, podpis ze znacznikiem czasu zostaje ważny, H-D4-14). Suma idzie pierwsza: obcy plik nie trafia do
# pkgutil. Wołają: fetch-vendor.sh (--pkg, --sprawdz), make-app.sh (etap 2), proba-notaryzacji.sh.
sprawdz_pkg() {  # <plik pkg>
  local f=${1-} want got sig
  [ -f "$f" ] || { blad "sprawdz_pkg: no file \"${f}\""; return 1; }
  want=$(czytaj_lock usbdisplay-pkg sha256) || return 2
  [ "$want" != - ] || { blad "vendor.lock: the usbdisplay-pkg checksum is not pinned"; return 1; }
  got=$(sha256_pliku "$f") || return 1
  [ "$got" = "$want" ] || { blad "SHA-256 $(basename "$f") = $got ≠ vendor.lock ($want)"; return 1; }
  sig=$(pkgutil --check-signature "$f" 2>&1 </dev/null) \
    || { blad "pkgutil --check-signature: $(basename "$f") has no valid signature"; return 1; }
  grep -Eq "^[[:space:]]*1\. Developer ID Installer: .*\($MO_PKG_TEAM_ID\)[[:space:]]*\$" <<<"$sig" \
    || { blad "$(basename "$f"): the leaf certificate is not \"Developer ID Installer … ($MO_PKG_TEAM_ID)\""; return 1; }
  grep -q 'Notarization: trusted' <<<"$sig" \
    || { blad "$(basename "$f"): no \"Notarization: trusted\" in pkgutil --check-signature"; return 1; }
}

# Porównanie vendor/ z vendor.lock, offline (D4 §4.5, §5.2 etap 2): sumy plików, `.archive-sha256` Sparkle
# i podpis pkg producenta (przy MO_BEZ_STEROWNIKA=1 wiersz usbdisplay-pkg pominięty — bez_sterownika).
# Nie pobiera, nie tworzy plików ani katalogów.
# Kody: 0 zgodne · 1 rozjazd (brak pliku, zła albo nieprzypięta suma, zły podpis pkg) · 2 uszkodzony vendor.lock
#       · 3 brak katalogu vendor/ (składniki niepobrane — stan przed WP3-02).
sprawdz_vendor() {
  local zle=0 nazwa plik want got f sd arch nieprzypiete=""
  sprawdz_lock || return 2
  for nazwa in $(wiersze_lock); do
    if bez_sterownika && [ "$nazwa" = usbdisplay-pkg ]; then continue; fi
    if [ "$(czytaj_lock "$nazwa" sha256)" = - ]; then nieprzypiete="$nieprzypiete $nazwa"; fi
  done
  if [ ! -d "$VENDOR" ]; then
    blad "No vendor/ folder ($VENDOR): the app components are not downloaded."
    info "The download needs the network (about 44 MB, once):"
    if bez_sterownika; then
      info "  scripts/fetch-vendor.sh --bez-sterownika      (\"Notch only\" build, without the display vendor's driver file)"
    else
      info "  scripts/fetch-vendor.sh --pkg \"<path to UsbDisplayV1.2.0.pkg>\""
      info "  or without the module driver (\"Notch only\" mode): scripts/fetch-vendor.sh --bez-sterownika"
    fi
    info "vendor.lock: $(wiersze_lock | wc -l | tr -d ' ') rows, format valid; unpinned checksums:${nieprzypiete:- none}"
    return 3
  fi
  for nazwa in $(wiersze_lock); do
    if bez_sterownika && [ "$nazwa" = usbdisplay-pkg ]; then
      info "$(printf '%-16s %s' "$nazwa" '— skipped (build without the driver, MO_BEZ_STEROWNIKA=1)')"; continue
    fi
    plik=$(czytaj_lock "$nazwa" plik); want=$(czytaj_lock "$nazwa" sha256)
    if [ "$plik" = n/d ]; then continue; fi
    f="$VENDOR/$plik"
    if [ ! -f "$f" ]; then
      blad "$(printf '%-16s %s — file missing' "$nazwa" "$plik")"; zle=1
      if [ "$nazwa" = usbdisplay-pkg ]; then
        info "  module driver: scripts/fetch-vendor.sh --pkg \"<path to $plik>\" (the file comes from the display vendor)"
        info "  or build without it (\"Notch only\" mode): make-app.sh --bez-sterownika, fetch-vendor.sh --bez-sterownika"
      fi
      continue
    fi
    if [ "$want" = - ]; then
      blad "$(printf '%-16s %s — checksum not pinned (scripts/fetch-vendor.sh --zapisz-sumy)' "$nazwa" "$plik")"; zle=1; continue
    fi
    got=$(sha256_pliku "$f") || { zle=1; continue; }
    if [ "$got" != "$want" ]; then
      blad "$(printf '%-16s %s — SHA-256 %s ≠ vendor.lock' "$nazwa" "$plik" "$got")"; zle=1; continue
    fi
    if [ "$nazwa" = usbdisplay-pkg ]; then sprawdz_pkg "$f" || { zle=1; continue; }; fi
    ok "$(printf '%-16s %s' "$nazwa" "$plik")"
  done
  # Katalog Sparkle (ścieżka -F) musi pochodzić z przypiętego archiwum: zapis sumy archiwum z fetch-vendor.sh.
  sd=$(katalog_sparkle)
  if [ -d "$sd" ]; then
    arch=""
    if [ -f "$sd/.archive-sha256" ]; then arch=$(tr -d ' \n' < "$sd/.archive-sha256"); fi
    if [ "$arch" != - ] && [ "$arch" = "$(czytaj_lock sparkle sha256)" ]; then
      ok "$(printf '%-16s %s' sparkle-dir "${sd#"$VENDOR"/}/ (from the pinned archive)")"
    else
      blad "$(printf '%-16s %s — .archive-sha256 ≠ the archive checksum in vendor.lock (unpack again: scripts/fetch-vendor.sh)' sparkle-dir "${sd#"$VENDOR"/}/")"; zle=1
    fi
  else
    blad "$(printf '%-16s %s — folder missing' sparkle-dir "${sd#"$VENDOR"/}/")"; zle=1
  fi
  return $zle
}

# ── Wersje (D4 §10.6, D4-14, D4-21, K0-08, K0-08b) ────────────────────────────────────────────────────────────
poprawna_wersja()       { [[ ${1-} =~ $RE_WERSJA ]]; }
poprawny_numer_budowy() { [[ ${1-} =~ $RE_NUMER_BUDOWY ]]; }

# Zawartość jednowierszowego pliku repo po kontroli formatu: VERSION (X.Y.Z albo X.Y.Z-beta.N) i BUILDNUMBER
# (globalny numer budowy N; plik nazywa się BUILDNUMBER, nie BUILD — K0-08b: kolizja z build/ na APFS).
_plik_repo() {  # <nazwa pliku> <funkcja kontroli> <opis formatu>
  local f="$EKRANIK_ROOT/$1" v
  [ -f "$f" ] || { blad "missing file $1 ($f)"; return 2; }
  v=$(<"$f")
  "$2" "$v" || { blad "$1: \"${v}\": expected $3, one line without spaces"; return 2; }
  printf '%s\n' "$v"
}
wersja_repo()       { _plik_repo VERSION poprawna_wersja "X.Y.Z or X.Y.Z-beta.N"; }
numer_budowy_repo() { _plik_repo BUILDNUMBER poprawny_numer_budowy "a number 1–999"; }

# CFBundleVersion z VERSION i BUILDNUMBER: format 4 → X.Y.Z.N; format 9 → X·10⁷ + Y·10⁵ + Z·10³ + N (XXYYZZNNN
# bez zer wiodących; wymaga X, Y, Z ≤ 99). Przyrostek -beta.N nie wchodzi do CFBundleVersion: porządek niesie
# globalny numer budowy (beta.1 < beta.2 < final < patch < next-beta, bo N rośnie przy każdej budowie devid).
wersja_cfbundle() {  # <VERSION> <BUILDNUMBER> [4|9; domyślnie FORMAT_CFBUNDLEVERSION]
  local v=${1-} n=${2-} f=${3:-$FORMAT_CFBUNDLEVERSION} x y z
  [[ $v =~ $RE_WERSJA ]] || { blad "wersja_cfbundle: VERSION \"${v}\" does not match X.Y.Z or X.Y.Z-beta.N"; return 2; }
  x=${BASH_REMATCH[1]}; y=${BASH_REMATCH[2]}; z=${BASH_REMATCH[3]}
  [[ $n =~ $RE_NUMER_BUDOWY ]] || { blad "wersja_cfbundle: build number \"${n}\" outside 1–999"; return 2; }
  case "$f" in
    4) printf '%s.%s.%s.%s\n' "$x" "$y" "$z" "$n" ;;
    9) if [ ${#x} -gt 2 ] || [ ${#y} -gt 2 ] || [ ${#z} -gt 2 ]; then
         blad "wersja_cfbundle: the XXYYZZNNN format needs X, Y, Z ≤ 99 (it is $x.$y.$z)"; return 2
       fi
       printf '%s\n' $(( x * 10000000 + y * 100000 + z * 1000 + n )) ;;
    *) blad "wersja_cfbundle: unknown format \"${f}\" (4 or 9)"; return 2 ;;
  esac
}

# Porządek CFBundleVersion jak w Sparkle: człony liczbowe porównywane od lewej jako liczby (1.0.0.10 > 1.0.0.9);
# przy równym wspólnym początku dłuższa wersja jest większa (dodatkowy człon liczbowy = nowsza, jak
# SUStandardVersionComparator; w naszych formatach — 4 człony albo 1 — ten przypadek nie występuje).
# Wypisuje -1 (a < b), 0 albo 1. Wejście inne niż liczby z kropkami (np. „1.0.0-beta.1”) → kod 2.
porownaj_wersje() {  # <a> <b>
  local a=${1-} b=${2-} re='^[0-9]{1,18}(\.[0-9]{1,18})*$' i n x y
  local -a pa pb
  if ! [[ $a =~ $re && $b =~ $re ]]; then
    blad "porownaj_wersje: \"${a}\" / \"${b}\": CFBundleVersion is dot-separated parts of digits 0–9 (≤ 18 digits)"; return 2
  fi
  IFS=. read -r -a pa <<<"$a"
  IFS=. read -r -a pb <<<"$b"
  n=${#pa[@]}; if [ ${#pb[@]} -gt "$n" ]; then n=${#pb[@]}; fi
  for (( i = 0; i < n; i++ )); do
    x=${pa[i]-}; y=${pb[i]-}
    if [ -z "$x" ]; then echo -1; return 0; fi
    if [ -z "$y" ]; then echo 1; return 0; fi
    if (( 10#$x < 10#$y )); then echo -1; return 0; fi
    if (( 10#$x > 10#$y )); then echo 1; return 0; fi
  done
  echo 0
}

# ── Info.plist (D4 §6) ────────────────────────────────────────────────────────────────────────────────────────
# Pola „*” szablonu Resources/Info.plist na KOPII w bundlu (nigdy na szablonie w repo): wersje z VERSION
# i BUILDNUMBER (§10.6) oraz cztery pola tożsamości moduleONE (D4-01). Woła make-app.sh (etap 6, WP3-04).
# --bez-tozsamosci: tylko obie wersje, tożsamość z szablonu zostaje — dla scripts/build.sh, który składa dev
# Ekranik.app z binarką MacOS/Ekranik (K0-05c, okres przejściowy do wycofania build.sh).
ustaw_pola_plist() {  # <Info.plist w bundlu> <VERSION> <BUILDNUMBER> [--bez-tozsamosci]
  local p=${1-} v=${2-} n=${3-} cfv
  cfv=$(wersja_cfbundle "$v" "$n") || return 2
  _ustaw_pola_plist "$p" "$v" "$cfv" "${4-}"
}

# To samo z gotowym CFBundleVersion — dla zaślepki próbnej notaryzacji (0.0.0 / 0.0.0.0, D4 §11.3, H-D4-22), której
# numer budowy 0 jest poza zakresem BUILDNUMBER. Poza proba-notaryzacji.sh wołać ustaw_pola_plist.
_ustaw_pola_plist() {  # <Info.plist w bundlu> <CFBundleShortVersionString> <CFBundleVersion> [--bez-tozsamosci]
  local p=${1-} v=${2-} cfv=${3-} tryb=${4-}
  local -a pola
  [ -f "$p" ] || { blad "ustaw_pola_plist: no file \"${p}\""; return 2; }
  case "$p" in "$EKRANIK_ROOT/Resources/Info.plist") blad "ustaw_pola_plist: this is the template in the repo; give the copy in the bundle"; return 2 ;; esac
  [ -n "$v" ] && [ -n "$cfv" ] || { blad "ustaw_pola_plist: empty version"; return 2; }
  pola=(-c "Set :CFBundleShortVersionString $v" -c "Set :CFBundleVersion $cfv")
  case "$tryb" in
    "") pola+=(-c "Set :CFBundleIdentifier $MO_BUNDLE_ID" -c "Set :CFBundleExecutable $MO_NAZWA"
               -c "Set :CFBundleName $MO_NAZWA_WYSW" -c "Set :CFBundleDisplayName $MO_NAZWA") ;;
    --bez-tozsamosci) ;;
    *) blad "ustaw_pola_plist: unknown option \"${tryb}\" (the only one: --bez-tozsamosci)"; return 2 ;;
  esac
  /usr/libexec/PlistBuddy "${pola[@]}" "$p" >/dev/null \
    || { blad "ustaw_pola_plist: PlistBuddy did not set the fields in $p (a key missing in the template?)"; return 1; }
}

# ── Odczyt plist (PlistBuddy; K0-09b: plutil -extract z kropkami w kluczu jest ślepe) ──────────────────────────────
# Klucze najwyższego poziomu słownika (posortowane, jeden na linię). <ścieżka> = np. :NSAppTransportSecurity;
# pusta = korzeń. Kod 1, gdy pliku nie da się przeczytać albo to nie słownik.
klucze_plist() {  # <plik> [<ścieżka słownika>]
  local f=${1-} k=${2-} out
  out=$(/usr/libexec/PlistBuddy -c "Print $k" "$f" 2>/dev/null) || { blad "klucze_plist: cannot read \"${f}\"${k:+ ($k)}"; return 1; }
  awk 'NR == 1 { if ($0 != "Dict {") exit 3; next } /^    [^ ]/ && $0 != "    }" { print $1 }' <<<"$out" | LC_ALL=C sort \
    || { blad "klucze_plist: \"${f}\"${k:+ ($k)} is not a dictionary"; return 1; }
}

# Wartość klucza jako XML z typem (<true/>, <string>…</string>, <integer>…</integer>, wieloliniowy <dict>…).
# Kod 1, gdy klucza nie ma. Typ jest częścią wartości: napis „true” ≠ <true/>.
wartosc_plist() {  # <plik> <klucz albo ścieżka a:b>
  local f=${1-} k=${2-} out
  [ -n "$k" ] || { blad "wartosc_plist: no key"; return 2; }
  out=$(/usr/libexec/PlistBuddy -x -c "Print :$k" "$f" 2>/dev/null) || return 1
  sed -e '1,3d' -e '$d' <<<"$out"
}

# Entitlements podpisanego kodu jako plist XML na stdout (pusty wynik = podpis bez entitlements). Tylko odczyt.
entitlements_kodu() {  # <kod>
  [ -e "${1-}" ] || { blad "entitlements_kodu: missing \"${1-}\""; return 2; }
  codesign -d --entitlements - --xml "$1" 2>/dev/null
}

# ── Limit czasu (D4 §8, K0-11) ────────────────────────────────────────────────────────────────────────────────
# Uruchamia <polecenie…> (także funkcję) w tle i czeka najwyżej <sekundy>. Po przekroczeniu zatrzymuje całe drzewo
# procesów polecenia (TERM, po 2 s KILL), wypisuje <komunikat> i zwraca 124 (jak timeout z coreutils); inaczej
# zwraca kod polecenia. Stdin polecenia = /dev/null. Przy pierwszym podpisie tożsamością z pęku kluczy chroni przed
# niewidocznym oknem „codesign chce użyć klucza…”, które wstrzymałoby budowę bez końca (krytyka W9).
z_limitem() {  # <sekundy> <komunikat> <polecenie…>
  local s=${1-} msg=${2-} pid rc=0 start
  [[ $s =~ ^[1-9][0-9]{0,5}$ ]] || { blad "z_limitem: limit \"${s}\" (seconds 1–999999)"; return 2; }
  [ $# -ge 3 ] || { blad "z_limitem: no command"; return 2; }
  shift 2
  "$@" </dev/null &
  pid=$!
  start=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if [ $((SECONDS - start)) -gt "$s" ]; then
      { _zatrzymaj_drzewo "$pid"; wait "$pid" || true; } 2>/dev/null   # bez „Terminated: 15” od basha
      blad "${msg} (limit ${s} s)"
      return 124
    fi
    sleep 0.2
  done
  wait "$pid" || rc=$?
  return $rc
}

_potomkowie() {  # <pid> → numery wszystkich potomków (rekurencyjnie)
  local c
  for c in $(pgrep -P "$1" 2>/dev/null || true); do echo "$c"; _potomkowie "$c"; done
}

_zatrzymaj_drzewo() {  # <pid> — STOP korzenia (nie urodzi nowych dzieci), TERM wszystkim, po 2 s KILL
  local wszystkie p i zywy
  kill -STOP "$1" 2>/dev/null || true
  wszystkie="$1 $(_potomkowie "$1")"
  for p in $wszystkie; do kill -TERM "$p" 2>/dev/null || true; kill -CONT "$p" 2>/dev/null || true; done
  for i in 1 2 3 4 5 6 7 8 9 10; do
    zywy=0; for p in $wszystkie; do if kill -0 "$p" 2>/dev/null; then zywy=1; fi; done
    [ $zywy = 1 ] || return 0
    sleep 0.2
  done
  for p in $wszystkie; do kill -KILL "$p" 2>/dev/null || true; done
}

# ── Kod w bundlu i podpis (D4 §8, K0-11, K0-11a, K1 P-7) ──────────────────────────────────────────────────────
# Jedyny kod (Mach-O), jaki może zawierać moduleONE.app — dokładnie to podpisuje podpisz_bundel. Sparkle bez
# XPCServices/ (D4-09); Resources/ bez kodu (K0-05). Ścieżki względem .app.
MO_KOD_W_BUNDLU="Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate
Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle
Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater
Contents/Helpers/node
Contents/MacOS/moduleONE"

# Pliki Mach-O w katalogu (ścieżki względne, posortowane; dowiązania pomijane). Zero linii = brak kodu.
# Liczy pliki, nie linie `file` (binarka uniwersalna daje u `file` trzy linie z „Mach-O”).
pliki_macho() {  # <katalog>
  local d=${1-} f
  [ -d "$d" ] || { blad "pliki_macho: no folder \"${d}\""; return 2; }
  d=${d%/}
  find "$d" -type f -print0 | while IFS= read -r -d '' f; do
    case "$(file -b -- "$f" 2>/dev/null)" in *Mach-O*) printf '%s\n' "${f#"$d"/}" ;; esac
  done | LC_ALL=C sort
}

# ── Polityka trybów podpisu make-app.sh (panel/podpis-lokalny) — czysta logika, testy: scripts/test-plist.sh §6 ──
# adhoc i lokalny to buildy deweloperskie (NIE do klienta): bez Team ID updater się nie tworzy (Updater.swift,
# UpdaterGate), więc ani grafika G2, ani klucz G1 nie są im potrzebne. lokalny różni się od adhoc tylko stałą
# tożsamością z pęku kluczy — po to, żeby zgody macOS (TCC) przeżywały kolejne buildy (macOS wiąże zgody z podpisem).

# Ikona aplikacji: <tryb> <jest Resources/AppIcon-1024.png: 1|0> <jest Resources/AppIcon.icns: 1|0>
# → na stdout png | zastepcza | brak; kod 1 = odmowa (devid bez PNG G2; lokalny bez żadnej ikony — sprawdz_uklad
# wymaga Contents/Resources/AppIcon.icns poza adhoc), 2 = zły tryb.
polityka_ikony() {
  case "${1-}" in adhoc|lokalny|devid) ;; *) blad "polityka_ikony: tryb „${1-}” (adhoc, lokalny, devid)"; return 2 ;; esac
  if [ "${2-}" = 1 ]; then echo png; return 0; fi
  case "$1:${3-}" in
    adhoc:1|lokalny:1) echo zastepcza ;;
    adhoc:0) echo brak ;;
    *) return 1 ;;
  esac
}

# SUPublicEDKey w Info.plist: <tryb> <zastepczy|testowy|prawdziwy> → kod 0 = przyjęty, 1 = odmowa, 2 = zły argument.
# Napis zastępczy (przed G1): adhoc i lokalny. Klucz testowy z scripts/testdata: tylko adhoc. devid: tylko prawdziwy.
polityka_klucza() {
  case "${1-}" in adhoc|lokalny|devid) ;; *) blad "polityka_klucza: tryb „${1-}” (adhoc, lokalny, devid)"; return 2 ;; esac
  case "${2-}" in zastepczy|testowy|prawdziwy) ;; *) blad "polityka_klucza: key \"${2-}\""; return 2 ;; esac
  case "$1:$2" in
    *:prawdziwy|adhoc:*|lokalny:zastepczy) return 0 ;;
    *) return 1 ;;
  esac
}

# Parametry Sparkle gotowej aplikacji (make-app.sh --sparkle-klucz / --sparkle-feed, scripts/zbuduj-dmg.sh).
RE_KLUCZ_SPARKLE='^[A-Za-z0-9+/]{43}=$'                                       # Ed25519: 32 B w base64
RE_FEED_SPARKLE='^https://[A-Za-z0-9.-]+(/[^[:space:]"<>&]*)?$'
poprawny_klucz_sparkle() { [[ ${1-} =~ $RE_KLUCZ_SPARKLE ]]; }
poprawny_feed_sparkle() { local v=${1-}; [ ${#v} -le 300 ] && [[ $v =~ $RE_FEED_SPARKLE ]]; }

# Kanał gotowej aplikacji → repo wydań i adres appcastu (scripts/kanaly-wydania.tsv; MO_KANALY_PLIK: testy).
# <stable|candidate> → KW_REPO, KW_FEED; kod 1 = brak wiersza albo zły wiersz, 2 = kanał spoza listy.
KANALY_PLIK="${MO_KANALY_PLIK:-$EKRANIK_ROOT/scripts/kanaly-wydania.tsv}"
kanal_wydania() {  # <kanał>
  local k=${1-} a b c reszta n=0
  KW_REPO=""; KW_FEED=""
  case "$k" in stable|candidate) ;; *) blad "channel \"${k}\": stable or candidate"; return 2 ;; esac
  [ -f "$KANALY_PLIK" ] && [ ! -L "$KANALY_PLIK" ] || { blad "missing $KANALY_PLIK"; return 1; }
  while IFS=$'\t' read -r a b c reszta; do
    case "$a" in ''|'#'*) continue ;; esac
    [ "$a" = "$k" ] || continue
    n=$((n + 1)); KW_REPO=$b; KW_FEED=$c
    [ -z "$reszta" ] || { blad "$KANALY_PLIK: the $k row has more than 3 fields"; return 1; }
  done < "$KANALY_PLIK"
  [ "$n" = 1 ] || { blad "$KANALY_PLIK: $n rows for the $k channel (expected exactly 1)"; return 1; }
  [[ $KW_REPO =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]] || { blad "$KANALY_PLIK: repo \"${KW_REPO}\" for $k"; return 1; }
  poprawny_feed_sparkle "$KW_FEED" || { blad "$KANALY_PLIK: appcast address for $k must be https://"; return 1; }
}

# Znacznik gotowości do publikacji: BUILDINFO.json gotowej aplikacji ma "firstRunReady": true (wartość logiczna JSON).
# Dokłada go obsługa pierwszego uruchomienia aplikacji z obrazu; bez niego obraz nie trafia do appcastu
# (wpis-appcastu.sh), a podsumowanie zbuduj-dmg.sh mówi „nie publikuj”. Plik: zwykły, nie dowiązanie, do 64 KB.
gotowa_do_publikacji() {  # <app>
  local f="${1%/}/Contents/Resources/BUILDINFO.json" n
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  n=$(stat -f %z "$f" 2>/dev/null || echo 0)
  [ "$n" -gt 0 ] && [ "$n" -le 65536 ] || return 1
  [ "$(plutil -extract firstRunReady raw -o - "$f" 2>/dev/null)" = true ] \
    && [ "$(plutil -type firstRunReady "$f" 2>/dev/null)" = bool ]
}

# Kanał telemetrii wpisany przez esbuild w dockd.cjs (define MO_TELEMETRY_BUILD_CHANNEL → SERVICE_CHANNEL); pusto,
# gdy wiersz nie występuje dokładnie raz albo ma inny kształt (wtedy wołający odmawia, zamiast zgadywać).
kanal_w_dockd() {  # <dockd.cjs>
  local w
  [ -f "${1-}" ] || return 1
  w=$(/usr/bin/grep -E '^var SERVICE_CHANNEL = channelFromBuild\(' "$1" || true)
  [ "$(printf '%s' "$w" | /usr/bin/grep -c . || true)" = 1 ] || return 1
  sed -nE 's/^var SERVICE_CHANNEL = channelFromBuild\(true \? "(stable|candidate|dev|other)" : void 0\);$/\1/p' <<<"$w"
}

# Kontrole gotowej aplikacji przed obrazem (scripts/zbuduj-dmg.sh, etap 4): kanał telemetrii usługi = <kanał>,
# SUFeedURL = <adres>, żadnych ścieżek maszyny budującej (sciezki_maszyny z dodatkowymi ścieżkami). Kod 1 = odmowa.
sprawdz_gotowa_aplikacje() {  # <app> <kanał> <adres appcastu> [<ścieżka>…]
  local app=${1%/} kanal=${2-} feed=${3-} k f zs
  shift 3
  k=$(kanal_w_dockd "$app/Contents/Resources/daemon/dockd.cjs" || true)
  [ -n "$kanal" ] && [ "$k" = "$kanal" ] \
    || { blad "the service in the bundle has telemetry channel \"${k:-unreadable}\", expected ${kanal:-?}"; return 1; }
  ok "service channel in Contents/Resources/daemon/dockd.cjs: $k"
  f=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$app/Contents/Info.plist" 2>/dev/null || true)
  [ -n "$feed" ] && [ "$f" = "$feed" ] || { blad "SUFeedURL in the bundle is \"${f}\", expected ${feed:-?}"; return 1; }
  ok "SUFeedURL: $f"
  zs=$(sciezki_maszyny "$app" "$@") || {
    printf '%s\n' "$zs" | head -20 | sed 's/^/    /' >&2
    blad "the app names paths of this Mac (home folder, user name, repo or work folder)"; return 1; }
  ok "no paths of this Mac: 0 files with the home folder, the user name or the build folders"
}

# Ścieżki maszyny budującej w plikach katalogu (gotowa aplikacja do pobrania nie może ich nieść): katalog domowy,
# /Users/<użytkownik>, sama nazwa użytkownika (od 4 znaków: krótsza trafiałaby w przypadkowe bajty) i ścieżki
# z argumentów (korzeń budowy, repo). Dowiązań nie śledzi (Versions/Current w Sparkle.framework). Wynik: wiersze
# „<plik względem katalogu>: <napis>”; kod 0 = czysto, 1 = trafienie, 2 = złe wejście. MO_UZYTKOWNIK: testy.
sciezki_maszyny() {  # <katalog> [<ścieżka>…]
  local d=${1-} n f u zle=0
  [ -d "$d" ] || { blad "sciezki_maszyny: \"${d}\" is not a folder"; return 2; }
  d=${d%/}; shift
  local igly=()
  case "${HOME:-}" in /?*) igly+=("${HOME%/}") ;; esac
  u=${MO_UZYTKOWNIK:-$(id -un 2>/dev/null || true)}
  if [ -n "$u" ]; then
    igly+=("/Users/$u")
    [ ${#u} -lt 4 ] || igly+=("$u")
  fi
  for n in "$@"; do case "$n" in /?*) igly+=("${n%/}") ;; esac; done
  for n in "${igly[@]}"; do
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      echo "${f#"$d"/}: $n"; zle=1
    done < <(LC_ALL=C /usr/bin/grep -r -a -l -F -- "$n" "$d" 2>/dev/null || true)
  done
  return $zle
}

# Tożsamość podpisu w pęku kluczy: <tożsamość> <lokalny|devid> → kod 0 = jest, 1 = brak, 2 = zły tryb.
# devid: tylko ważne tożsamości (`security find-identity -v`, łańcuch do Apple). lokalny: także niezaufane —
# samopodpisany „Ekranik Local Signing” ma status CSSMERR_TP_NOT_TRUSTED i nie pojawia się na liście z -v,
# a codesign nim podpisuje (pierwszy podpis wymaga jednorazowego „Zawsze pozwalaj” w oknie pęku kluczy).
# Sam odczyt listy nie otwiera okna pęku kluczy. MO_SECURITY: polecenie security (testy podstawiają atrapę).
MO_SECURITY=${MO_SECURITY:-/usr/bin/security}
tozsamosc_w_peku() {
  local ID=${1-} TRYB=${2-} lista
  [ -n "$ID" ] || { blad "tozsamosc_w_peku: empty identity"; return 2; }
  case "$TRYB" in
    devid)   lista=$("$MO_SECURITY" find-identity -v -p codesigning 2>/dev/null) || return 1 ;;
    lokalny) lista=$("$MO_SECURITY" find-identity -p codesigning 2>/dev/null) || return 1 ;;
    *) blad "tozsamosc_w_peku: mode \"${TRYB}\" (lokalny, devid)"; return 2 ;;
  esac
  grep -qF -- "\"$ID\"" <<<"$lista"
}

# Podpis bundla od środka, kolejność K0-11a (przepis Sparkle, K1 P-7): pomocniki Sparkle (Autoupdate, Updater.app)
# → Sparkle.framework → Helpers/node → .app. DMG podpisuje osobno zrob_dmg (po .app). Każdy podpis kodu:
# --force --options runtime; Developer ID z --timestamp (3 próby po 10 s — serwer znaczników czasu Apple przy słabym
# łączu), ad hoc i tożsamość lokalna z --timestamp=none. Nigdy --deep (D4-10): nadałby entitlements aplikacji
# binarkom w środku. Bez --preserve-metadata: oryginalny node ma get-task-allow (H-D4-02).
# Przed podpisem: kod w bundlu = dokładnie MO_KOD_W_BUNDLU (inaczej coś zostałoby z cudzym podpisem albo bez niego).
podpisz_bundel() {  # <app> <tożsamość|-> <entitlements aplikacji>
  local APP=${1-} ID=${2-} ENT_APP=${3-} ENT_NODE="$EKRANIK_ROOT/entitlements/node.entitlements"
  local FW TS PROBY=1 kod oczek
  [ -d "$APP/Contents" ] || { blad "podpisz_bundel: \"${APP}\" is not an .app bundle"; return 2; }
  APP=${APP%/}; FW="$APP/Contents/Frameworks/Sparkle.framework"
  [ -n "$ID" ] || { blad "podpisz_bundel: no identity (- = ad hoc)"; return 2; }
  [ -f "$ENT_APP" ] || { blad "podpisz_bundel: missing app entitlements \"${ENT_APP}\""; return 2; }
  [ -f "$ENT_NODE" ] || { blad "podpisz_bundel: missing $ENT_NODE"; return 2; }
  case "$ID" in "Developer ID Application: "*) TS=--timestamp; PROBY=3 ;; *) TS=--timestamp=none ;; esac
  kod=$(pliki_macho "$APP") || return 2
  oczek=$(printf '%s\n' "$MO_KOD_W_BUNDLU" | LC_ALL=C sort)
  if [ "$kod" != "$oczek" ]; then
    blad "podpisz_bundel: code in the bundle ≠ the signing list (MO_KOD_W_BUNDLU; XPCServices removed? nothing in Resources/?)"
    diff <(printf '%s\n' "$oczek") <(printf '%s\n' "$kod") | sed -n 's/^< /  missing: /p; s/^> /  extra: /p' >&2 || true
    return 1
  fi
  case "$ID" in
    -) ;;
    "Developer ID Application: "*) tozsamosc_w_peku "$ID" devid \
      || { blad "podpisz_bundel: \"${ID}\" is not in the keychain (a Developer ID certificate is needed)"; return 1; } ;;
    *) tozsamosc_w_peku "$ID" lokalny \
      || { blad "podpisz_bundel: \"${ID}\" is not in the keychain (scripts/zbuduj.sh creates the local signing identity)"; return 1; } ;;
  esac
  # 1. Sparkle wg przepisu producenta: pomocniki przed frameworkiem, bo leżą w nim (pieczęć frameworka je obejmuje).
  #    Pierwszy podpis tożsamością z pęku pod limitem 120 s: okno dostępu do klucza czeka na kliknięcie (W9).
  _krok_podpisu 120 "macOS is asking for access to the key: click \"Always Allow\" and run again" \
    "$FW/Versions/B/Autoupdate" || return 1
  _krok_podpisu 300 "codesign Updater.app timed out" "$FW/Versions/B/Updater.app" || return 1
  _krok_podpisu 300 "codesign Sparkle.framework timed out" "$FW" || return 1
  # 2. Osadzony node: własny identyfikator i minimalne entitlements (D4 §7.2; bez apple-events, K0-03/K0-04).
  _krok_podpisu 300 "codesign Helpers/node timed out" \
    --identifier "$MO_NODE_ID" --entitlements "$ENT_NODE" "$APP/Contents/Helpers/node" || return 1
  # 3. Aplikacja na końcu: pieczętuje Helpers/, Frameworks/ i Resources/ (pkg producenta i dockd.cjs jako dane).
  _krok_podpisu 300 "codesign moduleONE.app timed out" \
    --identifier "$MO_BUNDLE_ID" --entitlements "$ENT_APP" "$APP" || return 1
}

# Jeden podpis kodu pod limitem czasu; ostatni argument = ścieżka (do komunikatu). Czyta ID, TS, PROBY i APP
# z podpisz_bundel (zasięg dynamiczny bash).
_krok_podpisu() {  # <limit s> <komunikat> [opcje codesign…] <ścieżka>
  local limit=$1 msg=$2 cel
  shift 2
  cel=${*: -1}
  case "$cel" in "$APP") info "signing: $(basename "$APP")" ;; *) info "signing: ${cel#"$APP"/}" ;; esac
  z_limitem "$limit" "$msg" _codesign_z_ponowieniem "$PROBY" --force --options runtime "$TS" --sign "$ID" "$@" \
    || { blad "codesign: could not sign ${cel#"$APP"/}"; return 1; }
}

_codesign_z_ponowieniem() {  # <próby> <argumenty codesign…>
  local n=$1 i
  shift
  for (( i = 1; i <= n; i++ )); do
    codesign "$@" && return 0
    if [ "$i" -lt "$n" ]; then uwaga "codesign: attempt $i of $n failed, retrying in 10 s"; sleep 10; fi
  done
  return 1
}

# Czy bundel to build devid (K0-11; notarize.sh odrzuca inne tryby): aplikacja i każdy kod w środku podpisane
# „Developer ID Application” z Team ID <team>, z hardened runtime i bezpiecznym znacznikiem czasu, nie ad hoc;
# aplikacja bez entitlements deweloperskich (disable-library-validation), nic z get-task-allow. Tylko odczyt.
sprawdz_devid() {  # <app> <team id>
  local APP=${1-} TEAM=${2-} p cel d e zle=0
  [[ $TEAM =~ ^[A-Z0-9]{10}$ ]] || { blad "sprawdz_devid: Team ID \"${TEAM}\" (10 characters A-Z, 0-9)"; return 2; }
  [ -d "$APP/Contents" ] || { blad "sprawdz_devid: \"${APP}\" is not an .app bundle"; return 2; }
  APP=${APP%/}
  for p in . Contents/Helpers/node Contents/Frameworks/Sparkle.framework \
           Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app; do
    if [ "$p" = . ]; then cel=$APP; else cel="$APP/$p"; fi
    d=$(codesign -dv --verbose=2 "$cel" 2>&1) || { blad "$p: not signed"; zle=1; continue; }
    grep -q '^Signature=adhoc$' <<<"$d" && { blad "$p: ad hoc signature"; zle=1; }
    grep -qx "TeamIdentifier=$TEAM" <<<"$d" || { blad "$p: TeamIdentifier ≠ $TEAM ($(sed -n 's/^TeamIdentifier=//p' <<<"$d"))"; zle=1; }
    grep -q '^Authority=Developer ID Application: ' <<<"$d" || { blad "$p: the leaf certificate is not \"Developer ID Application\""; zle=1; }
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime[,)]' <<<"$d" || { blad "$p: no hardened runtime"; zle=1; }
    grep -q '^Timestamp=' <<<"$d" || { blad "$p: no secure timestamp (--timestamp)"; zle=1; }
  done
  e=$(entitlements_kodu "$APP") || e=""
  grep -q 'com.apple.security.cs.disable-library-validation' <<<"$e" && { blad "app: development entitlements (disable-library-validation)"; zle=1; }
  for p in . Contents/Helpers/node; do
    if [ "$p" = . ]; then cel=$APP; else cel="$APP/$p"; fi
    e=$(entitlements_kodu "$cel") || e=""
    grep -q 'com.apple.security.get-task-allow' <<<"$e" && { blad "$p: get-task-allow (notarization rejects it)"; zle=1; }
  done
  return $zle
}

# ── DMG (D4 §9, K0-11) ────────────────────────────────────────────────────────────────────────────────────────
# DMG z podpisanej aplikacji: HFS+, ULMO (LZMA), w środku moduleONE.app (Sparkle szuka tej nazwy) i dowiązanie
# Applications; nazwa woluminu z czwartego argumentu (domyślnie moduleONE). Tożsamość ≠ „-” → podpis DMG (identyfikator com.receptionos.moduleone.dmg, bez --options runtime,
# z --timestamp tylko przy Developer ID). Obok <dmg>.sha256 (nazwa pliku bez ścieżki). Katalog roboczy obok DMG,
# usuwany zawsze. Wszystkie parametry jawne (krytyka W8): notarize.sh podaje MODULEONE_SIGN_ID, make-app.sh „-”.
zrob_dmg() {  # <app> <dmg> <tożsamość|-> [<nazwa woluminu>]
  local APP=${1-} DMG=${2-} ID=${3-} WOL=${4:-moduleONE} STAGE d TS
  [ -d "$APP/Contents" ] && [ -n "$DMG" ] && [ -n "$ID" ] || { blad "usage: zrob_dmg <app> <dmg> <identity|->"; return 2; }
  case "$DMG" in *.dmg) ;; *) blad "zrob_dmg: \"${DMG}\" has no .dmg extension"; return 2 ;; esac
  [[ $WOL =~ ^[A-Za-z0-9][A-Za-z0-9\ ._-]{0,26}$ ]] || { blad "zrob_dmg: volume name \"${WOL}\""; return 2; }
  codesign --verify --deep --strict "$APP" 2>/dev/null \
    || { blad "zrob_dmg: $(basename "$APP") fails codesign --verify --deep --strict; a DMG is made only from a signed app"; return 1; }
  mkdir -p "$(dirname "$DMG")" || return 1
  STAGE=$(mktemp -d "$(dirname "$DMG")/.mo-dmg.XXXXXX") || { blad "zrob_dmg: could not create a work folder"; return 1; }
  # mktemp -d daje 0700, a katalog roboczy staje się korzeniem woluminu DMG: zwykłe 0755 (WP3-05).
  if ! chmod 755 "$STAGE" || ! ditto "$APP" "$STAGE/moduleONE.app" || ! ln -s /Applications "$STAGE/Applications"; then
    rm -rf "$STAGE"; blad "zrob_dmg: could not assemble the image contents"; return 1
  fi
  rm -f "$DMG" "$DMG.sha256"
  if ! z_limitem 900 "hdiutil create timed out" \
       hdiutil create -quiet -volname "$WOL" -srcfolder "$STAGE" -fs HFS+ -format ULMO -ov "$DMG"; then
    rm -rf "$STAGE"; blad "zrob_dmg: hdiutil create failed"; return 1
  fi
  rm -rf "$STAGE"
  if [ "$ID" != - ]; then
    case "$ID" in "Developer ID Application: "*) TS=--timestamp ;; *) TS=--timestamp=none ;; esac
    z_limitem 300 "codesign DMG timed out" \
      _codesign_z_ponowieniem 3 --force "$TS" --sign "$ID" --identifier "$MO_DMG_ID" "$DMG" \
      || { blad "zrob_dmg: could not sign $(basename "$DMG")"; return 1; }
    d=$(codesign -dv "$DMG" 2>&1) || true
    grep -qx "Identifier=$MO_DMG_ID" <<<"$d" || { blad "zrob_dmg: $(basename "$DMG") lacks the signature $MO_DMG_ID"; return 1; }
  fi
  hdiutil verify -quiet "$DMG" || { blad "zrob_dmg: hdiutil verify rejects $(basename "$DMG")"; return 1; }
  ( cd "$(dirname "$DMG")" && shasum -a 256 "$(basename "$DMG")" ) > "$DMG.sha256" \
    || { blad "zrob_dmg: could not write $DMG.sha256"; return 1; }
}

# ── Składanie: składniki obce, metadane budowy, weryfikacja podpisu (D4 §5.5, §5.6, §5.2 etap 9; WP3-04) ─────────
# Node z vendor/ jako narzędzie budowy (JSON.parse, SHA-256): suma przypięta w vendor.lock i sprawdzona przez
# sprawdz_vendor (etap 2), czyste środowisko (bez NODE_OPTIONS/NODE_PATH). Z bundla nic się tu nie uruchamia.
node_vendor() { env -i PATH=/usr/bin:/bin HOME="${TMPDIR:-/tmp}" LANG=C "$VENDOR/node/bin/node" "$@"; }

# Mapowanie zasobów demona na wpisy provenance.json (D4 §5.5 pkt 1–3, K0-12, K0-12a, K0-12b). Wejście: katalog
# assets/. Wyjście: wiersze TSV — `LIC <klucz> <nazwa> <licencja> <licenseText> <copyright|-> <źródło URL|-> <rola>`,
# `OWN <klucz>`, `WARN <opis>`, `ERR <opis>`; kod 1, gdy jest choć jeden ERR. Klucz = ścieżka pliku względem
# assets/ (pierwszeństwo) albo najdłuższy klucz zakończony „/”, który jest jej prefiksem.
read -r -d '' _JS_PROVENANCE <<'JS' || true   # read -d '' zamiast $(cat <<…): bash 3.2 źle parsuje heredoc w $( )
const fs = require("fs"), path = require("path"), crypto = require("crypto");
const dir = process.argv[1];
const clean = (s) => String(s).replace(/[\t\r\n]+/g, " ").trim();
const say = (...f) => process.stdout.write(f.map(clean).join("\t") + "\n");
let bad = 0;
const err = (m) => { say("ERR", m); bad++; };
let prov;
try { prov = JSON.parse(fs.readFileSync(path.join(dir, "provenance.json"), "utf8")); }
catch (e) { err("provenance.json: " + e.message); process.exit(1); }
if (prov === null || typeof prov !== "object" || Array.isArray(prov)) { err("provenance.json: an object is expected"); process.exit(1); }
const files = [];
(function walk(rel) {
  for (const d of fs.readdirSync(path.join(dir, rel), { withFileTypes: true })) {
    const r = rel ? rel + "/" + d.name : d.name;
    if (d.isDirectory()) walk(r);
    else if (r === "provenance.json") continue;
    else if (d.name === ".DS_Store") say("WARN", r + ": skipped (Finder file)");
    else files.push(r);
  }
})("");
files.sort();
const keys = Object.keys(prov), has = Object.prototype.hasOwnProperty;
const entryFor = (f) => {
  if (has.call(prov, f)) return f;
  let best = null;
  for (const k of keys) if (k.endsWith("/") && f.startsWith(k) && (best === null || k.length > best.length)) best = k;
  return best;
};
const used = new Map();
for (const f of files) {
  const k = entryFor(f);
  if (k === null) err(f + ": no entry in provenance.json");
  else used.set(k, (used.get(k) || []).concat(f));
}
for (const k of keys) if (!used.has(k)) say("WARN", k + ": entry without a file in assets/");
const spdx = /^[A-Za-z0-9][A-Za-z0-9.+-]*$/;
for (const k of [...used.keys()].sort()) {
  const e = prov[k];
  if (e === null || typeof e !== "object" || Array.isArray(e)) { err(k + ": the entry is not an object"); continue; }
  const lic = e.license;
  if (typeof lic !== "string" || lic === "") { err(k + ": no license field"); continue; }
  if (lic === "own") { say("OWN", k); continue; }
  if (!spdx.test(lic)) { err(k + ": license \"" + lic + "\" must be own or an SPDX identifier"); continue; }
  const lt = e.licenseText;
  if (typeof lt !== "string" || lt === "" || lt.startsWith("/") || lt.split("/").includes("..")) {
    err(k + ": license " + lic + " without a valid licenseText (a path relative to assets/)"); continue;
  }
  let buf;
  try { buf = fs.readFileSync(path.join(dir, lt)); } catch (x) { err(k + ": missing license text assets/" + lt); continue; }
  const want = e.licenseTextSha256, got = crypto.createHash("sha256").update(buf).digest("hex");
  if (typeof want !== "string" || !/^[0-9a-f]{64}$/.test(want)) { err(k + ": no licenseTextSha256"); continue; }
  if (want !== got) { err(k + ": SHA-256 " + lt + " = " + got + " ≠ licenseTextSha256 " + want); continue; }
  const cr = typeof e.copyright === "string" ? clean(e.copyright) : "";
  if (cr === "" && k !== lt) say("WARN", k + ": no copyright field");
  const name = typeof e.family === "string" && e.family.trim() ? e.family : k.replace(/\/$/, "");
  const src = typeof e.source === "string" && /^https?:\/\//.test(e.source) ? e.source : "";
  say("LIC", k, name, lic, lt, cr || "-", src || "-", k === lt ? "tekst" : "skladnik");
}
process.exit(bad ? 1 : 0);
JS

# Nazwy plików ThirdParty/ zarezerwowane dla składników spoza provenance.json.
THIRDPARTY_ZAREZERWOWANE="README.txt LICENSE.txt NOTICE.md node-LICENSE.txt Sparkle-LICENSE.txt dockd-LICENSE.txt dockd-NOTICE.md"

# Tekst licencji MIT (nagłówek i zdanie zezwolenia), bez względu na wiersz Copyright.
_tekst_mit() {  # <plik>
  grep -q '^MIT License$' "$1" && grep -q '^Permission is hereby granted, free of charge, to any person obtaining a copy$' "$1"
}

# Plik do ThirdParty/; ten sam plik docelowy dwa razy dozwolony tylko z tą samą treścią.
_do_thirdparty() {  # <źródło> <plik docelowy>
  if [ -e "$2" ]; then
    cmp -s "$1" "$2" || { blad "ThirdParty/: two different texts under the name $(basename "$2")"; return 1; }
    return 0
  fi
  cp "$1" "$2" || { blad "ThirdParty/: could not copy $1"; return 1; }
}

# Contents/Resources/ThirdParty/ (D4 §5.5, D4-27, K0-12, K0-12b): teksty licencji zasobów demona z
# core/…/assets/ (pola licenseText/licenseTextSha256 w provenance.json, bez pobierania), Node i Sparkle z vendor/
# (sumy license-node/license-sparkle z vendor.lock), MIT demona z core/LICENSE (K0-114) i core/NOTICE.md,
# do tego README.txt. Przerywa (kod 1) przy zasobie bez wpisu, bez licencji albo bez zgodnego tekstu (K0-12);
# brak copyright = ostrzeżenie (K0-05e). Brak tekstu MIT: adhoc → adnotacja w README i ostrzeżenie, inaczej błąd
# (MIT wymaga tekstu licencji w każdej kopii, także w binarce).
skladaj_thirdparty() {  # <katalog ThirdParty> <core> <adhoc|lokalny|devid>
  local DST=${1-} CORE=${2-} TRYB=${3-} A out rc=0 zle=0 typ k nazwa lic lt cr src rola cel n
  local wlasne="" wiersze="" szczegoly="" lic_plik dmn_lic dv v cfv nv sv
  case "$TRYB" in adhoc|lokalny|devid) ;; *) blad "skladaj_thirdparty: tryb „${TRYB}” (adhoc, lokalny, devid)"; return 2 ;; esac
  A="$CORE/packages/daemon/src/core/assets"
  [ -f "$A/provenance.json" ] || { blad "skladaj_thirdparty: missing $A/provenance.json"; return 2; }
  [ -x "$VENDOR/node/bin/node" ] || { blad "skladaj_thirdparty: missing $VENDOR/node/bin/node (scripts/fetch-vendor.sh)"; return 2; }
  mkdir -p "$DST" || return 1
  [ -z "$(ls -A "$DST")" ] || { blad "skladaj_thirdparty: $DST is not empty"; return 2; }

  # 1–3. Zasoby demona → wpisy provenance.json → licencje i teksty (D4 §5.5).
  out=$(node_vendor -e "$_JS_PROVENANCE" "$A") || rc=$?
  while IFS=$'\t' read -r typ k nazwa lic lt cr src rola; do
    case "$typ" in
      "") ;;
      ERR) blad "provenance.json: $k"; zle=1 ;;
      WARN) uwaga "provenance.json: $k" ;;
      OWN) wlasne="$wlasne, $k" ;;
      LIC)
        n=$(basename "$lt")
        case " $THIRDPARTY_ZAREZERWOWANE " in *" $n "*) blad "provenance.json: $k: the text \"${n}\" collides with a ThirdParty/ file outside provenance"; zle=1; continue ;; esac
        _do_thirdparty "$A/$lt" "$DST/$n" || { zle=1; continue; }
        if [ "$rola" = skladnik ]; then
          wiersze="$wiersze- $nazwa · embedded in Contents/Resources/daemon/dockd.cjs · $lic · $n"$'\n'
          szczegoly="$szczegoly  $nazwa ($k): $lic"
          [ "$cr" = - ] || szczegoly="$szczegoly; $cr"
          [ "$src" = - ] || szczegoly="$szczegoly; source: $src"
          szczegoly="$szczegoly"$'\n'
        fi ;;
      *) blad "skladaj_thirdparty: unknown row \"${typ}\" from node"; zle=1 ;;
    esac
  done <<<"$out"
  if [ $rc -ne 0 ] && [ $zle = 0 ]; then blad "skladaj_thirdparty: node exited with code $rc"; zle=1; fi
  [ $zle = 0 ] || { blad "provenance.json does not match the daemon assets: fix it in core"; return 1; }

  # Node i Sparkle: teksty z archiwów (sumy w vendor.lock).
  for k in license-node:node-LICENSE.txt license-sparkle:Sparkle-LICENSE.txt; do
    cel="$VENDOR/$(czytaj_lock "${k%%:*}" plik)" || return 2
    [ "$(sha256_pliku "$cel")" = "$(czytaj_lock "${k%%:*}" sha256)" ] || { blad "ThirdParty/: $cel ≠ vendor.lock (${k%%:*})"; return 1; }
    cp "$cel" "$DST/${k#*:}" || return 1
  done
  nv=$(czytaj_lock node-bin wersja) && sv=$(czytaj_lock sparkle wersja) || return 2

  # Demon: MIT (core/package.json) — tekst z core/LICENSE (K0-114), nota z core/NOTICE.md.
  dv=$(plutil -extract version raw -o - "$CORE/packages/daemon/package.json" 2>/dev/null) || dv="?"
  dmn_lic=$(plutil -extract license raw -o - "$CORE/packages/daemon/package.json" 2>/dev/null) || dmn_lic="?"
  if [ -f "$CORE/LICENSE" ] && _tekst_mit "$CORE/LICENSE"; then
    cp "$CORE/LICENSE" "$DST/dockd-LICENSE.txt" || return 1
    lic_plik=dockd-LICENSE.txt
  elif [ "$TRYB" = adhoc ]; then
    uwaga "core/LICENSE has no MIT text: the README gets the note \"license text to be supplied\" (adhoc only)"
    lic_plik="(license text to be supplied)"
  else
    blad "core/LICENSE has no MIT text: the MIT License must ship with dockd.cjs"; return 1
  fi
  if [ -f "$CORE/NOTICE.md" ]; then cp "$CORE/NOTICE.md" "$DST/dockd-NOTICE.md" || return 1; lic_plik="$lic_plik, dockd-NOTICE.md"; fi
  # Całe repo: MIT (LICENSE w korzeniu) i NOTICE.md z korzenia (składniki obce, znaki towarowe).
  local app_lic="" kor
  kor=$(cd "$CORE/.." 2>/dev/null && pwd) || kor=""
  if [ -n "$kor" ] && [ -f "$kor/LICENSE" ] && _tekst_mit "$kor/LICENSE"; then
    cp "$kor/LICENSE" "$DST/LICENSE.txt" || return 1; app_lic="LICENSE.txt"
  fi
  if [ -n "$kor" ] && [ -f "$kor/NOTICE.md" ]; then
    cp "$kor/NOTICE.md" "$DST/NOTICE.md" || return 1; app_lic="${app_lic:+$app_lic, }NOTICE.md"
  fi

  v=$(wersja_repo) && cfv=$(wersja_cfbundle "$v" "$(numer_budowy_repo)") || return 2
  {
    echo "modularOS $v ($cfv) — licenses"
    echo
    echo "modularOS is released under the MIT License (SPDX: MIT). Full text: ${app_lic:-LICENSE in the source repository}."
    echo "NOTICE.md lists third-party components and the trademark notice: the license does not cover the names"
    echo "receptionOS, modularOS and moduleONE, the signet or the app icon."
    echo
    echo "This folder also holds the full license texts of the components bundled with the app."
    echo
    echo "Component · location in the app · license · license text in this folder"
    echo
    echo "- Node.js $nv · Contents/Helpers/node · MIT · node-LICENSE.txt"
    echo "- Sparkle $sv · Contents/Frameworks/Sparkle.framework · MIT · Sparkle-LICENSE.txt"
    echo "- Agents service (dockd.cjs, dock-hook.cjs) $dv · Contents/Resources/daemon/ · $dmn_lic · $lic_plik"
    printf '%s' "$wiersze"
    echo
    if [ -n "$szczegoly" ]; then echo "Copyright and sources of the components embedded in the agents service:"; printf '%s' "$szczegoly"; echo; fi
    [ -z "$wlasne" ] || { echo "Project assets in the agents service (MIT, like the code): ${wlasne#, }."; echo; }
    echo "Node.js: node-LICENSE.txt also covers the licenses of Node's own dependencies."
  } > "$DST/README.txt" || return 1
}

# Commit repo do BUILDINFO.json: 12 znaków skrótu + „-dirty” przy niezacommitowanych zmianach plików śledzonych
# (D4 §5.6: git describe --always --dirty --abbrev=12). --exclude='*' pomija tagi: z tagiem (ekranik ma v0.2.0)
# describe dałby „v0.2.0-84-g<skrót>”, a Stan i raport (BuildInfo.short, WP2-16) pokazują pierwsze 12 znaków.
opis_commita() { git -C "${1-}" describe --always --dirty --abbrev=12 --exclude='*' 2>/dev/null; }

# Contents/Resources/BUILDINFO.json (D4 §5.6, K0-08, K0-08a, K0-08c): dokładnie 8 kluczy — moduleONECommit,
# daemonCommit, dockdSHA256, nodeVersion, sparkleVersion, buildNumber (liczba), daemonVersion i usbDisplayPkg
# (WP-PAKIET P-5: wersja usbdisplay-pkg z vendor.lock, np. "1.2.0", albo "none" przy MO_BEZ_STEROWNIKA=1; zgodna
# z obecnością Contents/Resources/UsbDisplay.json — rozjazd to błąd). Wołać PRZED podpisem:
# nodeVersion pochodzi z vendor.lock po sprawdzeniu, że Contents/Helpers/node to bajt w bajt node-bin z locka
# (podpis zmienia binarkę), więc z bundla nic się nie uruchamia. daemonVersion z core/packages/daemon/package.json,
# zgodny z wersją osadzoną w dockd.cjs. devid: żaden commit nie może kończyć się na -dirty (D4 §5.6).
# Dziewiąty klucz, macosSDKVersion: wersja SDK macOS, z którym kompilował swift build (xcrun --show-sdk-version,
# czyli SDKROOT, gdy ustawione — scripts/zbuduj.sh ustawia je przy Command Line Tools 27 bez pełnego Xcode).
# Z <odciskiem drzewa eksportu> (gotowa aplikacja, make-app.sh --odcisk-eksportu): moduleONECommit i daemonCommit =
# 12 znaków odcisku zamiast opisu commita repo, a dziesiąty klucz exportTree = cały odcisk. Jedenasty klucz,
# firstRunReady (wartość logiczna true), mówi, że aplikacja prowadzi pierwsze uruchomienie bez narzędzi budowy
# (tryb gotowej aplikacji w oknie Set Up, wybór wobec instalacji ze źródeł); od niego zależy publikacja obrazu
# (gotowa_do_publikacji, wpis-appcastu.sh). Budowa ze źródeł nie ma żadnego z tych dwóch kluczy.
zapisz_buildinfo() {  # <app> <core> <adhoc|lokalny|devid> [<odcisk drzewa eksportu>]
  local APP=${1-} CORE=${2-} TRYB=${3-} OD=${4-} R mc dc dsha nv sv bn dv ev x up sdk et=""
  APP=${APP%/}; R="$APP/Contents/Resources"
  case "$TRYB" in adhoc|lokalny|devid) ;; *) blad "zapisz_buildinfo: mode \"${TRYB}\""; return 2 ;; esac
  [ -d "$R" ] && [ -f "$R/daemon/dockd.cjs" ] || { blad "zapisz_buildinfo: missing $R/daemon/dockd.cjs"; return 2; }
  if bez_sterownika; then
    # Developer ID without the driver is the stable .dmg (K0-111): the vendor driver ships only with --ze-sterownikiem.
    [ ! -e "$R/UsbDisplay.json" ] || { blad "zapisz_buildinfo: a build without the driver, but the bundle has UsbDisplay.json"; return 1; }
    up=none
  else
    [ -f "$R/UsbDisplay.json" ] || { blad "zapisz_buildinfo: missing $R/UsbDisplay.json (build with the driver)"; return 1; }
    up=$(czytaj_lock usbdisplay-pkg wersja) || return 2
  fi
  if [ -n "$OD" ]; then
    [[ $OD =~ ^[0-9a-f]{40}$ ]] || { blad "zapisz_buildinfo: export tree \"${OD}\" is not a 40-character hash"; return 2; }
    mc=${OD:0:12}; dc=$mc; et=$(printf ',\n  "exportTree": "%s",\n  "firstRunReady": true' "$OD")
  else
    mc=$(opis_commita "$EKRANIK_ROOT") || { blad "zapisz_buildinfo: git describe ($EKRANIK_ROOT)"; return 1; }
    dc=$(opis_commita "$CORE") || { blad "zapisz_buildinfo: git describe ($CORE)"; return 1; }
  fi
  if [ "$TRYB" = devid ]; then
    case "$mc$dc" in *-dirty*) blad "zapisz_buildinfo: devid with uncommitted changes ($mc, $dc)"; return 1 ;; esac
  fi
  dsha=$(sha256_pliku "$R/daemon/dockd.cjs") || return 1
  nv=$(czytaj_lock node-bin wersja) || return 2
  [ "$(sha256_pliku "$APP/Contents/Helpers/node")" = "$(czytaj_lock node-bin sha256)" ] \
    || { blad "zapisz_buildinfo: Contents/Helpers/node ≠ node-bin from vendor.lock (call before signing)"; return 1; }
  sv=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
       "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Resources/Info.plist" 2>/dev/null) \
    || { blad "zapisz_buildinfo: cannot read the Sparkle.framework version in the bundle"; return 1; }
  [ "$sv" = "$(czytaj_lock sparkle wersja)" ] || { blad "zapisz_buildinfo: Sparkle in the bundle $sv ≠ vendor.lock"; return 1; }
  bn=$(numer_budowy_repo) || return 2
  dv=$(plutil -extract version raw -o - "$CORE/packages/daemon/package.json" 2>/dev/null) \
    || { blad "zapisz_buildinfo: no version field in $CORE/packages/daemon/package.json"; return 1; }
  # Wersja osadzona przez esbuild z package.json (daemon.ts: import { version } from "../package.json").
  ev=$(awk '/^\/\/ package\.json$/ { if ((getline l) > 0 && l ~ /^var version = "/) { sub(/^var version = "/, "", l); sub(/".*$/, "", l); print l; exit } }' "$R/daemon/dockd.cjs")
  if [ -z "$ev" ]; then
    uwaga "dockd.cjs has no recognizable version from package.json: daemonVersion $dv comes from package.json only"
  elif [ "$ev" != "$dv" ]; then
    blad "zapisz_buildinfo: dockd.cjs has version $ev but core/packages/daemon/package.json has $dv: rebuild the daemon"; return 1
  fi
  sdk=$(xcrun --show-sdk-version 2>/dev/null) || { blad "zapisz_buildinfo: xcrun --show-sdk-version failed (SDKROOT=${SDKROOT:-unset})"; return 1; }
  [[ $sdk =~ ^[0-9]+(\.[0-9]+)*$ ]] || { blad "zapisz_buildinfo: macOS SDK version \"${sdk}\" is not a version number"; return 1; }
  for x in "$mc" "$dc" "$nv" "$sv" "$dv" "$up"; do
    [[ $x =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]] || { blad "zapisz_buildinfo: value \"${x}\" outside [0-9A-Za-z._+-]"; return 1; }
  done
  printf '{\n  "moduleONECommit": "%s",\n  "daemonCommit": "%s",\n  "dockdSHA256": "%s",\n  "nodeVersion": "%s",\n  "sparkleVersion": "%s",\n  "buildNumber": %d,\n  "daemonVersion": "%s",\n  "usbDisplayPkg": "%s",\n  "macosSDKVersion": "%s"%s\n}\n' \
    "$mc" "$dc" "$dsha" "$nv" "$sv" "$bn" "$dv" "$up" "$sdk" "$et" > "$R/BUILDINFO.json" || return 1
}

# Entitlements podpisanego kodu równe plikowi (semantycznie: ten sam zestaw kluczy i wartości z typem, nie bajty).
_entitlements_rowne() {  # <kod> <plik entitlements>
  local t k a b zle=0
  t=$(mktemp "${TMPDIR:-/tmp}/mo-ent.XXXXXX") || return 1
  entitlements_kodu "$1" > "$t" || true
  if [ ! -s "$t" ]; then rm -f "$t"; blad "$1: signature without entitlements"; return 1; fi
  a=$(klucze_plist "$t") && b=$(klucze_plist "$2") || { rm -f "$t"; return 1; }
  if [ "$a" != "$b" ]; then
    blad "$(basename "$1"): entitlements in the signature {$(echo $a)} ≠ $(basename "$2") {$(echo $b)}"; zle=1
  else
    for k in $b; do
      [ "$(wartosc_plist "$t" "$k")" = "$(wartosc_plist "$2" "$k")" ] || { blad "$(basename "$1"): $k in the signature ≠ $(basename "$2")"; zle=1; }
    done
  fi
  rm -f "$t"
  return $zle
}

# Weryfikacja podpisanego bundla (D4 §5.2 etap 9, §12.1; K0-11): codesign --verify --deep --strict, każdy z pięciu
# podpisów (aplikacja, Helpers/node, Sparkle.framework, Autoupdate, Updater.app) z --verify --strict i hardened
# runtime; tryb: adhoc = podpis ad hoc, lokalny = Authority równe tożsamości, devid = sprawdz_devid + DR z
# identyfikatorem i Team ID + syspolicy_check notary-submission; identyfikatory aplikacji i node; entitlements
# aplikacji i node równe plikom. Zapisuje <katalog>/DR.txt i <katalog>/signatures.txt (devid także
# <katalog>/syspolicy-notary-submission.txt). Tylko odczyt bundla.
sprawdz_podpis() {  # <app> <tożsamość|-> <entitlements aplikacji> <katalog wyników> [<team id>]
  local APP=${1-} ID=${2-} ENT_APP=${3-} D=${4-} TEAM=${5-} p cel d v zle=0 tryb spn rc ogolne=0
  [ -d "$APP/Contents" ] || { blad "sprawdz_podpis: \"${APP}\" is not an .app bundle"; return 2; }
  [ -n "$ID" ] && [ -f "$ENT_APP" ] && [ -d "$D" ] || { blad "usage: sprawdz_podpis <app> <identity|-> <entitlements> <folder> [team]"; return 2; }
  APP=${APP%/}
  case "$ID" in -) tryb=adhoc ;; "Developer ID Application: "*) tryb=devid ;; *) tryb=lokalny ;; esac
  if [ $tryb = devid ] && ! [[ $TEAM =~ ^[A-Z0-9]{10}$ ]]; then blad "sprawdz_podpis: devid without a Team ID"; return 2; fi
  v=$(codesign --verify --deep --strict --verbose=2 "$APP" 2>&1) || { printf '%s\n' "$v" >&2; blad "codesign --verify --deep --strict rejects $(basename "$APP")"; return 1; }
  : > "$D/signatures.txt"
  for p in . Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app \
           Contents/Frameworks/Sparkle.framework Contents/Helpers/node; do
    if [ "$p" = . ]; then cel=$APP; else cel="$APP/$p"; fi
    codesign --verify --strict "$cel" 2>/dev/null || { blad "$p: codesign --verify --strict rejects it"; zle=1; continue; }
    d=$(codesign -dv --verbose=2 "$cel" 2>&1) || { blad "$p: not signed"; zle=1; continue; }
    { echo "== $p"; printf '%s\n' "$d"; } >> "$D/signatures.txt"
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime[,)]' <<<"$d" || { blad "$p: no hardened runtime"; zle=1; }
    case $tryb in
      adhoc) grep -qx 'Signature=adhoc' <<<"$d" || { blad "$p: the signature is not ad hoc"; zle=1; } ;;
      lokalny) grep -qxF "Authority=$ID" <<<"$d" || { blad "$p: Authority ≠ „${ID}”"; zle=1; } ;;
      devid) ;;   # sprawdz_devid niżej
    esac
  done
  grep -qx "Identifier=$MO_BUNDLE_ID" <<<"$(codesign -dv "$APP" 2>&1)" || { blad "app: identifier ≠ $MO_BUNDLE_ID"; zle=1; }
  grep -qx "Identifier=$MO_NODE_ID" <<<"$(codesign -dv "$APP/Contents/Helpers/node" 2>&1)" || { blad "Helpers/node: identifier ≠ $MO_NODE_ID"; zle=1; }
  _entitlements_rowne "$APP" "$ENT_APP" || zle=1
  _entitlements_rowne "$APP/Contents/Helpers/node" "$EKRANIK_ROOT/entitlements/node.entitlements" || zle=1
  codesign -dr - "$APP" > "$D/DR.txt" 2>&1 || { blad "could not read the designated requirement (DR)"; zle=1; }
  if [ $tryb = devid ]; then
    sprawdz_devid "$APP" "$TEAM" || zle=1
    { grep -q "identifier \"$MO_BUNDLE_ID\"" "$D/DR.txt" && grep -q "certificate leaf\[subject.OU\] = \"\{0,1\}$TEAM" "$D/DR.txt"; } \
      || { blad "DR lacks identifier $MO_BUNDLE_ID or Team ID $TEAM"; zle=1; }
    # Kontrola wstępna przed notaryzacją: wynik zawsze w pliku. Jedyna ulga to ogólne odrzucenie Gatekeepera (tak
    # system odpowiada dla poprawnie podpisanej, jeszcze nienotaryzowanej aplikacji), i to tylko przy wszystkich
    # pozostałych kontrolach zaliczonych. Rozstrzyga usługa notaryzacji i sprawdz_po_zszyciu (notarize.sh).
    spn="$D/syspolicy-notary-submission.txt"; rc=0
    z_limitem "$(_limit_syspolicy)" "syspolicy_check notary-submission did not finish in time" \
      _syspolicy_do notary-submission "$APP" "$spn" || rc=$?
    if [ $rc = 0 ]; then
      :
    elif [ $rc != 124 ] && [ $rc != 126 ] && [ $rc != 127 ] && [ $rc -lt 128 ] && syspolicy_tylko_ogolne_odrzucenie "$spn"; then
      ogolne=1
    else
      sed 's/^/    /' "$spn" >&2 2>/dev/null || true
      blad "syspolicy_check notary-submission reports errors (code $rc, $spn)"; zle=1
    fi
    if [ $ogolne = 1 ]; then
      if [ $zle = 0 ]; then
        info "syspolicy_check notary-submission: only the general \"Gatekeeper rejected this file\" finding, the known result for a correctly signed app before notarization; the notary service decides, then the check after stapling the ticket must pass with no findings ($spn)"
      else
        sed 's/^/    /' "$spn" >&2
        blad "syspolicy_check notary-submission: the general Gatekeeper rejection is accepted only when every other signature check passes ($spn)"
      fi
    fi
  fi
  return $zle
}

# Limit czasu jednego wywołania syspolicy_check (sieć). Przekroczenie = błąd, nigdy pominięcie kontroli.
_limit_syspolicy() {
  local s=${MO_LIMIT_SYSPOLICY:-300}
  [[ $s =~ ^[1-9][0-9]{0,2}$ ]] && [ "$s" -le 600 ] || s=300
  printf '%s\n' "$s"
}
_syspolicy_do() {  # <rodzaj> <app> <plik wyniku>
  syspolicy_check "$1" "$2" >"$3" 2>&1
}

# Wyjście `syspolicy_check notary-submission` (plik): kod 0 wyłącznie dla zmierzonego wyniku poprawnie podpisanej,
# jeszcze nienotaryzowanej aplikacji: nagłówek o nieudanej kontroli „pre-notarization”, dokładnie jeden blok
# „Codesign Error” dla głównego programu (File kończy się na Contents/MacOS/moduleONE), Full Error równy jednemu
# z ogólnych zdań o Gatekeeperze z odesłaniem do Feedback Assistant (MO_SP_OGOLNE: lista dokładnych zdań, po jednym
# w wierszu, wyłącznie wersje zmierzone na prawdziwym przebiegu; bez doklejonego tekstu i bez porównania po
# przedrostku), Type = „Notary Error”, Suggested Fix pusty albo nieobecny. Wszystko inne = kod 1: blok dla innego
# pliku (Helpers/node, Autoupdate), drugi blok, doklejone zdanie, niezmierzona wersja zdania, podpowiedź poprawki,
# brak pola, pole bez bloku, powtórzone pole, drugi wiersz tytułu, inny nagłówek, puste wyjście. Pusty pierwszy
# wiersz pola (np. „File:” ze ścieżką w następnym wierszu) jest zwykłym zawinięciem. Odstępy, tabulatory i zawinięcia wierszy nie mają znaczenia (pole kończy się na
# następnym polu, pustym wierszu albo linii z kresek).
MO_SP_OGOLNE="Gatekeeper rejected this file. If there isn't a more descriptive error elsewhere in this output, please file a Feedback through Feedback Assistant.app so we can continue to improve syspolicy_check. Please include the app bundle you are checking and a sysdiagnose taken immediately after running syspolicy_check."
syspolicy_tylko_ogolne_odrzucenie() {  # <plik>
  [ -f "${1-}" ] && [ -s "$1" ] || return 1
  MO_SP_OGOLNE="$MO_SP_OGOLNE" LC_ALL=C awk '
    function norm(s) { gsub(/[ \t\r]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
    BEGIN { n = split(ENVIRON["MO_SP_OGOLNE"], z, "\n"); for (i = 1; i <= n; i++) if (norm(z[i]) != "") ogolne[norm(z[i])] = 1 }
    function zamknij() {
      if (!wbloku) return
      if (tytul != "Codesign Error") zle = 1
      else if (!("File" in pole) || !("Full Error" in pole) || !("Type" in pole)) zle = 1
      else if (pole["File"] !~ /(^|\/)Contents\/MacOS\/moduleONE$/) zle = 1
      else if (!(pole["Full Error"] in ogolne) || pole["Type"] != "Notary Error") zle = 1
      else if (("Suggested Fix" in pole) && pole["Suggested Fix"] != "") zle = 1
      bloki++; wbloku = 0; ost = ""; tytul = ""
      for (k in pole) delete pole[k]
    }
    { l = norm($0) }
    !naglowek {
      if (l == "") next
      if (l != "App has failed one or more pre-notarization checks.") { zle = 1; exit }
      naglowek = 1; next
    }
    l == "" || l ~ /^-+$/ { zamknij(); next }
    match(l, /^(File|Severity|Full Error|Type|Suggested Fix|Documentation):/) {
      if (!wbloku) { zle = 1; exit }
      k = substr(l, 1, RLENGTH - 1)
      if (k in pole) { zle = 1; exit }
      pole[k] = norm(substr(l, RLENGTH + 1)); ost = k; next
    }
    {
      if (!wbloku) { wbloku = 1; tytul = l; next }
      if (ost == "") { zle = 1; exit }
      pole[ost] = norm(pole[ost] " " l)
    }
    END { if (!zle) zamknij(); exit (zle || !naglowek || bloki != 1) ? 1 : 0 }
  ' "$1"
}

# Kontrola po notaryzacji i zszyciu biletu (twarda, bez wyjątków): syspolicy_check notary-submission i distribution
# na zszytej aplikacji muszą przejść bez zgłoszeń: kod 0, żadnego bloku i wiersz sukcesu właściwy dla rodzaju
# („App passed all pre-notarization checks” dla notary-submission, „… pre-distribution checks” dla distribution).
# Wyniki: <katalog>/syspolicy-<rodzaj>-stapled<przyrostek>.txt.
sprawdz_po_zszyciu() {  # <app> <katalog wyników> [<przyrostek>]
  local APP=${1-} D=${2-} s=${3-} r f rc zle=0 sukces
  [ -d "$APP/Contents" ] && [ -d "$D" ] || { blad "usage: sprawdz_po_zszyciu <app> <folder> [suffix]"; return 2; }
  APP=${APP%/}
  for r in notary-submission distribution; do
    case $r in notary-submission) sukces=notarization ;; *) sukces=distribution ;; esac
    f="$D/syspolicy-$r-stapled$s.txt"; rc=0
    z_limitem "$(_limit_syspolicy)" "syspolicy_check $r on the stapled app did not finish in time" \
      _syspolicy_do "$r" "$APP" "$f" || rc=$?
    if [ $rc != 0 ] || [ ! -f "$f" ] || grep -qiE 'Full Error:|failed one or more|Severity:' "$f" \
       || ! grep -qE "^App passed all pre-$sukces checks" "$f"; then
      sed 's/^/    /' "$f" >&2 2>/dev/null || true
      blad "after notarization and stapling, syspolicy_check $r reports findings (code $rc, $f)"; zle=1
    fi
  done
  [ $zle = 0 ] && ok "after stapling: syspolicy_check notary-submission and distribution with no findings ($(basename "$APP"))"
  return $zle
}

# Kontrola aplikacji w zamontowanym obrazie (zbuduj-dmg.sh, etap 5): bramka_bundla (lib-eksport.sh) na
# <wolumin>/moduleONE.app; przy Developer ID z notaryzacją (profil niepusty) sprawdz_po_zszyciu z przyrostkiem
# -image; cały wolumin bez napisu z <wzorzec repo prywatnego> (grep -E, bez rozróżniania wielkości liter). Pierwsze
# zgłoszenie odrzuca obraz: <dmg> dostaje nazwę <dmg>.rejected, <dmg>.sha256 znika, <app z budowy> dostaje nazwę
# <app>.rejected; kod 1. Wolumin tylko do odczytu; odmontowanie należy do wołającego.
kontrola_obrazu() {  # <wolumin> <dmg> <app z budowy> <adhoc|devid> <profil|""> <katalog wyników> <narzędzia> <repo prywatne> <drzewo eksportu> <odcisk> <wzorzec repo prywatnego>
  local V=${1-} DMG=${2-} APP=${3-} TRYB=${4-} PROFIL=${5-} D=${6-} WZ=${11-} powod="" w p
  V=${V%/}
  [ $# = 11 ] && [ -d "$V" ] && [ -f "$DMG" ] && [ -d "$D" ] && [ -n "$WZ" ] \
    || { blad "usage: kontrola_obrazu <volume> <dmg> <app> <mode> <profile> <folder> <tools> <repo> <tree> <fingerprint> <pattern>"; return 2; }
  if ! declare -F bramka_bundla >/dev/null; then
    powod="the bundle gate (bramka_bundla, scripts/publikacja/lib-eksport.sh) is not loaded"
  elif ! bramka_bundla "$V/moduleONE.app" "$7" "$8" "$9" "${10}"; then
    powod="the app inside $(basename "$DMG") failed the bundle checks above"
  elif [ "$TRYB" = devid ] && [ -n "$PROFIL" ] && ! sprawdz_po_zszyciu "$V/moduleONE.app" "$D" -image; then
    powod="the app inside $(basename "$DMG") fails syspolicy_check after notarization (above)"
  else
    w=$(LC_ALL=C /usr/bin/grep -r -a -l -i -D skip -E "$WZ" "$V" 2>/dev/null || true)
    [ -z "$w" ] || powod="the image names the source repository in: $(printf '%s\n' "$w" | sed "s#^$V/##" | tr '\n' ' ')"
  fi
  [ -n "$powod" ] || return 0
  for p in "$DMG" "$APP"; do
    [ -e "$p" ] || continue
    rm -rf "$p.rejected"; mv "$p" "$p.rejected" 2>/dev/null || rm -rf "$p"
  done
  rm -f "$DMG.sha256"
  blad "$powod (image renamed to $(basename "$DMG").rejected)"
  return 1
}

# ── Testy dymne osadzonego demona (D4 §5.3, D4-28; K0-02, K0-03, K0-37, K0-37a, K0-39b, K1 P-6; WP3-05) ─────────
# Port demona właściciela (Ekranik/dockd). Testy nigdy go nie używają (D4 drobne 9); jego nasłuch jest porównywany
# przed testem i po nim (demon właściciela nietknięty).
MO_PORT_WLASCICIELA=47823

# Katalog na piaskownice testów z gniazdem UNIX <MC_DOCK_DIR>/host.sock: sun_path ma 103 B (K0-40b), więc długi
# TMPDIR (np. katalog tymczasowy agenta) by go przekroczył. MO_PIASKOWNICA (ścieżka absolutna, katalog istnieje)
# albo /private/tmp; piaskownica testu = mktemp -d <katalog>/mo-<rodzaj>.XXXXXX, usuwana po teście.
katalog_piaskownic() {
  local b=${MO_PIASKOWNICA:-/private/tmp}
  b=${b%/}
  case "$b" in /?*) ;; *) blad "MO_PIASKOWNICA: \"${b}\" must be an absolute path"; return 2 ;; esac
  [ -d "$b" ] || { blad "the sandbox folder $b does not exist"; return 2; }
  [ ${#b} -le 48 ] || { blad "the sandbox folder $b is too long for a UNIX socket (sun_path 103 B); use MO_PIASKOWNICA=/private/tmp/…"; return 2; }
  printf '%s\n' "$b"
}

# Nasłuch TCP na porcie (wynik lsof albo pusto). Tylko odczyt. Ścieżka absolutna: bez /usr/sbin w PATH wołającego
# `lsof` by nie znalazło i każda kontrola „port wolny” przechodziłaby na pusto.
MO_LSOF=/usr/sbin/lsof
nasluch_tcp() { "$MO_LSOF" -nP -iTCP:"${1-}" -sTCP:LISTEN 2>/dev/null || true; }

# Skrypty node z bundla (czysty JS, tylko node:*). read -d '' zamiast $(cat <<…): bash 3.2 źle parsuje heredoc w $( ).
# Wolny port jak freePort() w dockd.integration.test.ts (listen(0) na 127.0.0.1, K0-37a); kontrolę lsof robi wołający.
read -r -d '' _JS_WOLNY_PORT <<'JS' || true
const s = require("net").createServer();
s.listen(0, "127.0.0.1", () => { console.log(s.address().port); s.close(); });
JS
# GET http://127.0.0.1:<port>/api/health co 200 ms do <ms>; przy <min> > 0 czeka, aż hooks.observed ≥ <min>.
# Wypisuje TSV: mode, daemon.pid, daemon.dockdSHA256, daemon.version, hooks.observed, hooks.shim.observed,
# net.online, net.reason. Kod 0 = warunek spełniony, 1 = czas minął (TSV z ostatniej odpowiedzi), 2 = brak odpowiedzi.
read -r -d '' _JS_ZDROWIE <<'JS' || true
const http = require("http");
const [port, ms, min] = process.argv.slice(1).map(Number);
const end = Date.now() + ms;
const get = () => new Promise((res) => {
  const req = http.get({ host: "127.0.0.1", port, path: "/api/health", agent: false, timeout: 1000 }, (r) => {
    let b = ""; r.setEncoding("utf8"); r.on("data", (d) => { b += d; });
    r.on("end", () => { try { res(r.statusCode === 200 ? JSON.parse(b) : null); } catch { res(null); } });
  });
  req.on("timeout", () => req.destroy()); req.on("error", () => res(null));
});
const pick = (j) => {
  const d = j.daemon || {}, h = j.hooks || {}, s = h.shim || {}, n = j.net || {};
  return [j.mode, d.pid, d.dockdSHA256, d.version, h.observed, s.observed, n.online, n.reason]
    .map((v) => (v === undefined ? "?" : String(v))).join("\t");
};
(async () => {
  let last = null;
  for (;;) {
    const j = await get();
    if (j !== null && typeof j === "object") {
      last = j;
      const o = j.hooks ? j.hooks.observed : undefined;
      if (!(min > 0) || (typeof o === "number" && o >= min)) { console.log(pick(j)); return; }
    }
    if (Date.now() >= end) { if (last) { console.log(pick(last)); process.exit(1); } process.exit(2); }
    await new Promise((r) => setTimeout(r, 200));
  }
})();
JS
# S3: zabija <trzymacz> — jedyny proces z końcem zapisu rury stdin demona (EOF = zniknięcie nadzorcy, K0-03) — i mierzy
# czas do wyjścia demona <pid> (co 5 ms). Wypisuje ms; kod 0 = wyszedł, 1 = żyje po <limit> + 4 s, 3 = demon albo
# trzymacz nie żył przed pomiarem.
read -r -d '' _JS_EOF <<'JS' || true
const [holder, pid, limit] = process.argv.slice(1).map(Number);
const alive = (p) => { try { process.kill(p, 0); return true; } catch (e) { return e.code === "EPERM"; } };
if (!alive(pid) || !alive(holder)) { console.log("nie-zyl"); process.exit(3); }
const t0 = process.hrtime.bigint();
process.kill(holder, "SIGKILL");
const tick = () => {
  const ms = Number(process.hrtime.bigint() - t0) / 1e6;
  if (!alive(pid)) { console.log(Math.round(ms)); process.exit(0); }
  if (ms > limit + 4000) { console.log(Math.round(ms)); process.exit(1); }
  setTimeout(tick, 5);
};
tick();
JS
# S4: dokument JSON `hooks install --json` na stdin → TSV: result, exitCode, error.kind, error.code (kod 1 = nie JSON).
read -r -d '' _JS_ODMOWA <<'JS' || true
let b = ""; process.stdin.setEncoding("utf8");
process.stdin.on("data", (d) => { b += d; });
process.stdin.on("end", () => {
  let j; try { j = JSON.parse(b); } catch { process.exit(1); }
  const e = j.error || {};
  console.log([j.result, j.exitCode, e.kind, e.code].map((v) => (v === undefined || v === null ? "?" : String(v))).join("\t"));
});
JS

# Testy dymne S1–S4 na podpisanym bundlu (D4 §5.3): node z Contents/Helpers/node pod hardened runtime (entitlements
# node.entitlements) uruchamia Resources/daemon/dockd.cjs w środowisku DaemonSupervisor (K0-03, D4-28): env -i z listą
# dozwolonych, cwd = HOME, MC_DOCK_SUPERVISOR=stdin i trzymana rura (FIFO), oraz z izolacją K0-37: HOME i MC_DOCK_DIR
# w piaskownicy, bins.claude = null, MC_DOCK_NOTIFY=0, MC_DOCK_SYNC_TRIPWIRE=1, MC_DOCK_OFFLINE=1 (bez sondy sieci
# api.anthropic.com, K0-39b), port z listen(0) sprawdzony lsof, nigdy 47823 (K0-37a, K1 P-6).
#   S1 start: /api/health w ≤ 15 s — mode daemon, daemon.pid = nasz proces, daemon.dockdSHA256 = dockd.cjs w bundlu,
#      daemon.version = BUILDINFO.daemonVersion, net.reason = offline-flag (K0-08a, K0-39b).
#   S2 shim z bundla: dock-hook.cjs --observe --agent claude --port P (argumenty D5 v2 §6.3, polecenie z table.ts)
#      z MC_DOCK=2 i SessionStart na stdin → kod 0, nic na stdout/stderr, hooks.observed i hooks.shim.observed +1 w ≤ 2 s.
#   S3 strażnik EOF: zamknięcie rury → wyjście ≤ 1 s z kodem 0, port wolny, dockd.lock i host.sock usunięte (K0-03).
#      Rura = anonimowy pipe(2) z podstawienia procesu (jak Pipe() w DaemonSupervisor, D3 §4.2), koniec zapisu trzyma
#      tylko proces-trzymacz (sleep); jego śmierć = EOF. Nie FIFO z mkfifo (D4 §5.3): na macOS node na FIFO nie
#      dostaje EOF (otwiera ją drugi raz do odczytu i zapisu; dziennik WP3-05).
#   S4 odmowa: dockd.cjs hooks install --dry-run --json --node <Helpers/node> z bundla spoza /Applications i
#      ~/Applications → exit 2, result refused, error.code app-location; ustawienia Claude i launcher nie powstają (K0-02).
# Bez dock-hook.cjs w bundlu S2 pomijany (tylko adhoc; poza adhoc etap 4 make-app.sh już odmawia). Nasłuch portu 47823
# przed i po musi być ten sam. Ciało funkcji to podpowłoka: własne pułapki sprzątania (proces demona, rura,
# piaskownica), `exit` kończy tylko test. Kod: 0 = S1–S4 PASS, 1 = któryś nie przeszedł, 2 = złe wejście.
# Opcjonalny <katalog wyników>: kopia dziennika demona z piaskownicy (smoke-test-dockd.log; bez treści, demon nie loguje
# treści) oraz stdout/stderr demona, shima, pomiaru S3 i dokumentu S4 (smoke-test.txt).
test_dymny() (  # <app> <adhoc|lokalny|devid> [<katalog wyników>]
  APP=${1-}; TRYB=${2-}; WYN=${3-}
  APP=${APP%/}
  [ -d "$APP/Contents" ] || { blad "test_dymny: \"${APP}\" is not an .app bundle"; exit 2; }
  case "$TRYB" in adhoc|lokalny|devid) ;; *) blad "test_dymny: tryb „${TRYB}” (adhoc, lokalny, devid)"; exit 2 ;; esac
  [ -z "$WYN" ] || [ -d "$WYN" ] || { blad "test_dymny: no results folder $WYN"; exit 2; }
  NODE="$APP/Contents/Helpers/node"; DD="$APP/Contents/Resources/daemon"
  [ -x "$NODE" ] && [ -f "$DD/dockd.cjs" ] || { blad "test_dymny: missing Contents/Helpers/node or Resources/daemon/dockd.cjs"; exit 2; }
  [ -x "$MO_LSOF" ] || { blad "test_dymny: missing $MO_LSOF (port check)"; exit 2; }
  DV=$(plutil -extract daemonVersion raw -o - "$APP/Contents/Resources/BUILDINFO.json" 2>/dev/null) \
    || { blad "test_dymny: no daemonVersion in Contents/Resources/BUILDINFO.json"; exit 2; }
  DSHA=$(sha256_pliku "$DD/dockd.cjs") || exit 2
  B=$(katalog_piaskownic) || exit 2
  WL_PRZED=$(nasluch_tcp "$MO_PORT_WLASCICIELA")
  T=$(mktemp -d "$B/mo-smoke.XXXXXX") || { blad "test_dymny: could not create a sandbox in $B"; exit 1; }
  PID=""; ZLE=0
  trap '_dym_sprzataj' EXIT
  trap 'exit 130' INT TERM
  info "sandbox $T (HOME, MC_DOCK_DIR=$T/dock), node $NODE"

  mkdir -p "$T/dock"
  printf '{"version":1,"bins":{"claude":null}}\n' > "$T/dock/settings.json"   # zero wywołań claude (K0-37)
  P=$(_dym_node -e "$_JS_WOLNY_PORT") || { blad "S1: node from the bundle did not start (node entitlements)"; exit 1; }
  [[ $P =~ ^[1-9][0-9]{3,4}$ ]] && [ "$P" -ge 1025 ] && [ "$P" -le 65535 ] || { blad "S1: port \"${P}\" from listen(0) outside 1025–65535"; exit 1; }
  [ "$P" != "$MO_PORT_WLASCICIELA" ] || { blad "S1: listen(0) returned port $MO_PORT_WLASCICIELA, which belongs to the running daemon"; exit 1; }
  [ -z "$(nasluch_tcp "$P")" ] || { blad "S1: something already listens on port $P (lsof)"; exit 1; }
  info "port $P (listen(0) by the bundled node, lsof: free; ≠ $MO_PORT_WLASCICIELA)"

  # Rura stdin jak Pipe() w DaemonSupervisor (D3 §4.2): pipe(2) z podstawienia procesu; koniec zapisu ma wyłącznie
  # trzymacz (sh → exec sleep, numer w rura.pid), koniec odczytu — demon. W obu poleceniach fd 3–9 zamknięte.
  ( cd "$T" && exec env -i HOME="$T" LANG=pl_PL.UTF-8 PATH=/usr/bin:/bin TMPDIR="$T" \
      MC_DOCK_DIR="$T/dock" MC_DOCK_PORT="$P" MC_DOCK_SUPERVISOR=stdin MC_DOCK_NOTIFY=0 MC_DOCK_SYNC_TRIPWIRE=1 \
      MC_DOCK_OFFLINE=1 "$NODE" "$DD/dockd.cjs" run \
      < <(exec /bin/sh -c 'echo $$ > "$1"; exec /bin/sleep 86400' sh "$T/rura.pid" 2>/dev/null 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-) \
      >"$T/dockd.out" 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- ) &
  PID=$!

  # S1 start
  RC=0; H=$(_dym_node -e "$_JS_ZDROWIE" "$P" 15000 0) || RC=$?
  if [ $RC != 0 ]; then
    blad "S1: /api/health did not answer within 15 s (code $RC); check the node entitlements. Tail of the daemon output and log:"
    tail -20 "$T/dockd.out" 2>/dev/null | sed 's/^/    /' >&2 || true
    tail -10 "$T/dock/dockd.log" 2>/dev/null | cut -c1-240 | sed 's/^/    /' >&2 || true
    _dym_kopia; exit 1
  fi
  IFS=$'\t' read -r h_mode h_pid h_sha h_ver h_obs h_shim h_net h_netr <<<"$H"
  S1=""
  [ "$h_mode" = daemon ] || S1="$S1; mode=$h_mode (expected daemon)"
  [ "$h_pid" = "$PID" ] || S1="$S1; daemon.pid=$h_pid ≠ $PID"
  [ "$h_sha" = "$DSHA" ] || S1="$S1; daemon.dockdSHA256 ≠ SHA-256 of dockd.cjs in the bundle"
  [ "$h_ver" = "$DV" ] || S1="$S1; daemon.version=$h_ver ≠ BUILDINFO.daemonVersion $DV"
  [ "$h_net" = null ] && [ "$h_netr" = offline-flag ] || S1="$S1; net.online=$h_net reason=$h_netr (the daemon would probe the network)"
  [[ $h_obs =~ ^[0-9]+$ ]] && [[ $h_shim =~ ^[0-9]+$ ]] || { S1="$S1; hooks.observed=$h_obs, hooks.shim.observed=$h_shim (numbers expected)"; h_obs=0; h_shim=0; }
  if [ -n "$S1" ]; then blad "S1 start: ${S1#; }"; ZLE=1
  else ok "S1 start: /api/health: mode daemon, pid $PID, dockdSHA256 = dockd.cjs in the bundle, version $h_ver, net offline-flag"; fi

  # S2 shim z bundla
  if [ ! -f "$DD/dock-hook.cjs" ]; then
    [ "$TRYB" = adhoc ] || { blad "S2: missing Resources/daemon/dock-hook.cjs"; ZLE=1; }
    [ "$TRYB" != adhoc ] || uwaga "S2 skipped: the bundle has no Resources/daemon/dock-hook.cjs (adhoc)"
  else
    RC=0
    printf '{"hook_event_name":"SessionStart","session_id":"00000000-0000-4000-8000-000000000001","source":"startup","cwd":"%s"}' "$T" \
      | ( cd "$T" && exec env -i HOME="$T" PATH=/usr/bin:/bin LANG=pl_PL.UTF-8 MC_DOCK=2 MC_HOOK_PPID=$$ \
            "$NODE" "$DD/dock-hook.cjs" --observe --agent claude --port "$P" >"$T/s2.out" 2>"$T/s2.err" 9>&- ) || RC=$?
    W=$((h_obs + 1)); WS=$((h_shim + 1)); RC2=0
    H2=$(_dym_node -e "$_JS_ZDROWIE" "$P" 2000 "$W") || RC2=$?
    IFS=$'\t' read -r _x _x _x _x h2_obs h2_shim _x _x <<<"$H2"
    S2=""
    [ $RC = 0 ] || S2="$S2; shim exit code $RC"
    [ ! -s "$T/s2.out" ] && [ ! -s "$T/s2.err" ] || S2="$S2; the shim wrote to stdout/stderr (it never may)"
    [ $RC2 = 0 ] && [ "$h2_obs" = "$W" ] || S2="$S2; hooks.observed ${h_obs} → ${h2_obs:-?} in 2 s (expected $W)"
    [ "$h2_shim" = "$WS" ] || S2="$S2; hooks.shim.observed ${h_shim} → ${h2_shim:-?} (expected $WS)"
    if [ -n "$S2" ]; then blad "S2 shim: ${S2#; }"; ZLE=1
    else ok "S2 shim: dock-hook.cjs --observe --agent claude --port $P → code 0, silent on stdout/stderr, hooks.observed $h_obs → $h2_obs, shim.observed $h_shim → $h2_shim"; fi
  fi

  # S3 strażnik EOF: pomiar zabija trzymacza rury (jedyny koniec zapisu) i liczy czas do wyjścia demona.
  RC=0; TRZ=$(_dym_trzymacz) || RC=9
  if [ $RC = 0 ]; then
    _dym_node -e "$_JS_EOF" "$TRZ" "$PID" 1000 >"$T/s3.out" 2>&1 || RC=$?
  else
    echo "no pipe holder (rura.pid)" > "$T/s3.out"
  fi
  MS=$(tr -d ' \n' < "$T/s3.out" 2>/dev/null || true)
  KOD_D=0
  if [ $RC = 0 ]; then wait "$PID" || KOD_D=$?; PID_ZYWY=0; else PID_ZYWY=1; fi
  S3=""
  case $RC in
    0) [[ $MS =~ ^[0-9]+$ ]] && [ "$MS" -le 1000 ] || S3="$S3; exit after ${MS} ms (limit 1000 ms)" ;;
    1) S3="$S3; the daemon is alive ${MS} ms after stdin closed" ;;
    3) S3="$S3; the daemon or the pipe holder was not alive before stdin closed" ;;
    *) S3="$S3; measurement failed (code $RC: $MS)" ;;
  esac
  if [ $PID_ZYWY = 0 ]; then
    PID=""
    [ "$KOD_D" = 0 ] || S3="$S3; daemon exit code $KOD_D (expected 0)"
  fi
  [ -z "$(nasluch_tcp "$P")" ] || S3="$S3; port $P still listening"
  for f in dockd.lock host.sock; do [ ! -e "$T/dock/$f" ] || S3="$S3; $f left in MC_DOCK_DIR"; done
  if [ -n "$S3" ]; then blad "S3 EOF guard: ${S3#; } (MC_DOCK_SUPERVISOR=stdin)"; ZLE=1
  else ok "S3 EOF guard: exit ${MS} ms after stdin closed (≤ 1000), code 0, port $P free, lock and host.sock removed"; fi
  [ -z "$PID" ] || _dym_zabij

  # S4 odmowa --node spoza /Applications (tryb bundla, K0-02; MC_DOCK_PORT = port piaskownicy, nigdy 47823)
  RC=0
  J=$(cd "$T" && exec env -i HOME="$T" PATH=/usr/bin:/bin LANG=pl_PL.UTF-8 MC_DOCK_DIR="$T/dock" MC_DOCK_PORT="$P" \
        "$NODE" "$DD/dockd.cjs" hooks install --dry-run --json --node "$NODE" --claude-settings "$T/claude/settings.json" \
        2>"$T/s4.err" 9>&-) || RC=$?
  printf '%s\n' "$J" > "$T/s4.json"
  RC2=0; O=$(printf '%s' "$J" | _dym_node -e "$_JS_ODMOWA") || RC2=$?
  IFS=$'\t' read -r o_res o_kod o_kind o_code <<<"$O"
  S4=""
  [ $RC = 2 ] || S4="$S4; code $RC (expected 2)"
  [ $RC2 = 0 ] || S4="$S4; stdout is not one JSON document"
  [ "$o_res" = refused ] && [ "$o_kod" = 2 ] && [ "$o_kind" = refusal ] && [ "$o_code" = app-location ] \
    || S4="$S4; result=${o_res:-?} exitCode=${o_kod:-?} error=${o_kind:-?}/${o_code:-?} (expected refused/2/refusal/app-location)"
  [ ! -s "$T/s4.err" ] || S4="$S4; stderr not empty with --json"
  [ ! -e "$T/claude" ] || S4="$S4; $T/claude was created"
  [ ! -e "$T/dock/dock-hook.sh" ] || S4="$S4; the dock-hook.sh launcher was created"
  if [ -n "$S4" ]; then blad "S4 --node refusal: ${S4#; }"; ZLE=1
  else ok "S4 --node refusal: hooks install --dry-run --json from a bundle outside Applications → exit 2, refused/app-location, no Claude settings and no launcher created"; fi

  # Demon właściciela nietknięty, bez procesów po teście.
  WL_PO=$(nasluch_tcp "$MO_PORT_WLASCICIELA")
  if [ "$WL_PO" = "$WL_PRZED" ]; then
    ok "port $MO_PORT_WLASCICIELA: listener before = after ($( [ -n "$WL_PRZED" ] && awk 'NR == 2 { print $1 " " $2 }' <<<"$WL_PRZED" || echo 'no listener'))"
  else
    blad "port $MO_PORT_WLASCICIELA: the listener changed during the smoke test"; printf '  before:\n%s\n  after:\n%s\n' "$WL_PRZED" "$WL_PO" >&2; ZLE=1
  fi
  RESZTKI=$(/usr/bin/pgrep -f "$T" 2>/dev/null || true)
  [ -z "$RESZTKI" ] || { blad "sandbox processes left after the test: $(echo $RESZTKI); stopped"; for p in $RESZTKI; do _zatrzymaj_drzewo "$p"; done; ZLE=1; }
  _dym_kopia
  exit $ZLE
)

# Pomocnicze test_dymny (zasięg dynamiczny: T, NODE, PID, WYN z podpowłoki testu).
_dym_node() { env -i PATH=/usr/bin:/bin HOME="$T" LANG=C TMPDIR="$T" "$NODE" "$@" 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-; }
# Numer żywego trzymacza rury stdin (sleep z rura.pid); kod 1, gdy go nie ma. Sprawdza nazwę procesu (recykling pidu).
_dym_trzymacz() {
  local p
  p=$(tr -d ' \n' < "$T/rura.pid" 2>/dev/null) || return 1
  [[ $p =~ ^[1-9][0-9]*$ ]] || return 1
  [ "$(/bin/ps -o comm= -p "$p" 2>/dev/null | sed 's#.*/##')" = sleep ] || return 1
  printf '%s\n' "$p"
}
_dym_zabij() {
  local i
  kill -TERM "$PID" 2>/dev/null || true
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
  kill -KILL "$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
  PID=""
}
_dym_kopia() {
  [ -n "${WYN-}" ] || return 0
  cp "$T/dock/dockd.log" "$WYN/smoke-test-dockd.log" 2>/dev/null || : > "$WYN/smoke-test-dockd.log"
  { for f in dockd.out s2.out s2.err s3.out s4.json s4.err; do if [ -e "$T/$f" ]; then echo "== $f"; cat "$T/$f"; echo; fi; done; } \
    > "$WYN/smoke-test.txt" 2>/dev/null || true
}
_dym_sprzataj() {
  local trz
  if [ -n "${T-}" ] && trz=$(_dym_trzymacz); then kill -KILL "$trz" 2>/dev/null || true; fi
  if [ -n "${PID-}" ]; then _dym_zabij; fi
  if [ -n "${T-}" ] && [ -d "$T" ]; then rm -rf "$T"; fi
}

# ── Instalator „Set Up This Mac” w bundlu (WP-ENABLER etap 2, K-1) ────────────────────────────────────────────
# Contents/Resources/enabler/bin/modularos-setup (wykonywalny), vault/ (skrypty E3 bez test/), plugin/ (cztery pliki
# zbudowanej wtyczki). Źródło: MO_ENABLER_DIR, domyślnie <korzeń monorepo>/enabler; wtyczka z <core>/packages/plugin.
# Aplikacja uruchamia wyłącznie silnik z własnego, podpisanego bundla (WP-ENABLER §8 pkt 5), więc build bez silnika
# odmawia. Funkcje zwracają kod (1 = brak albo niezgodność) z jednym zdaniem na stderr.
ENABLER_SKRYPTY_VAULTA="zaloz-vault.sh zarejestruj-vault.sh wtyczka.sh zgody-do-vaulta.sh"
WTYCZKA_PLIKI="main.js styles.css manifest.json mcp-server.js"

katalog_enablera() { printf '%s\n' "${MO_ENABLER_DIR:-$EKRANIK_ROOT/../../enabler}"; }

sprawdz_zrodlo_enablera() {  # <katalog enabler>
  local e=${1-} s
  if [ ! -f "$e/bin/modularos-setup" ]; then
    blad "missing installer engine: $e/bin/modularos-setup. Without it the \"Set Up This Mac\" window does not work, so the build stops. Build from a tree that has enabler/bin/, or point to the folder: MO_ENABLER_DIR=<path>/enabler"
    return 1
  fi
  head -1 "$e/bin/modularos-setup" | grep -q '^#!/bin/bash' \
    || { blad "$e/bin/modularos-setup does not start with #!/bin/bash: it is not the installer engine"; return 1; }
  for s in $ENABLER_SKRYPTY_VAULTA; do
    [ -f "$e/vault/$s" ] || { blad "missing vault script $e/vault/$s"; return 1; }
  done
  [ -d "$e/vault/starter" ] || { blad "missing vault starter $e/vault/starter"; return 1; }
  return 0
}

# Najnowsza wersja z versions.json wtyczki (klucze „X.Y.Z”, porządek liczbowy członów). plutil czyta JSON bez Node.
najnowsza_wersja_wtyczki() {  # <versions.json>
  plutil -convert xml1 -o - "${1-}" 2>/dev/null | sed -n 's:^[[:space:]]*<key>\([0-9][0-9.]*\)</key>.*:\1:p' \
    | LC_ALL=C sort -t. -k1,1n -k2,2n -k3,3n | tail -1
}

# One version (K-A): the plugin and the app ship under one X.Y.Z, so the app VERSION must equal the plugin
# manifest.json version. Reads the source file, no build needed, so make-app.sh can refuse in step 1.
wersja_wtyczki_rowna() {  # <katalog wtyczki> <VERSION aplikacji>
  local p=${1-} v=${2-} m
  m=$(plutil -extract version raw -o - "$p/manifest.json" 2>/dev/null) || m=""
  [ -n "$m" ] || { blad "could not read the plugin version from $p/manifest.json"; return 1; }
  [ "$m" = "$v" ] \
    || { blad "one version: apps/macos/VERSION is $v, but the plugin manifest.json has $m; set both to the same X.Y.Z"; return 1; }
  return 0
}

sprawdz_wtyczke() {  # <katalog wtyczki (core/packages/plugin)> [<VERSION aplikacji>]
  local p=${1-} v=${2-} f m w
  for f in $WTYCZKA_PLIKI; do
    [ -s "$p/$f" ] || { blad "missing built plugin: $p/$f; build it (make-app.sh --buduj-demona or npm --prefix core run build:plugin)"; return 1; }
  done
  m=$(plutil -extract version raw -o - "$p/manifest.json" 2>/dev/null) || m=""
  w=$(najnowsza_wersja_wtyczki "$p/versions.json")
  [ -n "$m" ] && [ -n "$w" ] || { blad "could not read the plugin version (manifest.json or versions.json)"; return 1; }
  [ "$m" = "$w" ] \
    || { blad "plugin: manifest.json has version $m, but the newest release in versions.json is $w; a local build must have a release version"; return 1; }
  [ -z "$v" ] || wersja_wtyczki_rowna "$p" "$v" || return 1
  return 0
}

# Google OAuth client ID (ERE). The public release ships without a built-in client (decision 7.12.2026): every user
# connects Google with their own OAuth client. Same pattern as the hygiene scan (scripts/publikacja/skan.py).
WZOR_KLIENTA_GOOGLE='[0-9]{6,}-[a-z0-9]{20,}\.apps\.googleusercontent\.com'

# Release build of the plugin (MC_RELEASE=1 in core/packages/plugin/esbuild.config.mjs): main.js without the local
# build tag "<version>+noc.<date>.<sha>", without a source map and without a Google OAuth client ID. The bundle copies
# (Contents/Resources/enabler/plugin/) must be the same bytes as the release files, and those come only from a release
# build. The client ID itself is never printed.
sprawdz_wtyczke_wydania() {  # <katalog z main.js>
  local p=${1-}
  [ -s "$p/main.js" ] || { blad "missing $p/main.js"; return 1; }
  if grep -q '+noc\.' "$p/main.js"; then
    blad "$p/main.js comes from a local build (build tag +noc.…): a release takes the plugin built with MC_RELEASE=1"; return 1
  fi
  if grep -q 'sourceMappingURL=data:' "$p/main.js"; then
    blad "$p/main.js has an inline source map: a release takes the plugin built with MC_RELEASE=1"; return 1
  fi
  if grep -Eq "$WZOR_KLIENTA_GOOGLE" "$p/main.js"; then
    blad "$p/main.js has a Google OAuth client ID built in: a release ships without one (MC_RELEASE=1 ignores GOOGLE_OAUTH_CLIENT_ID)"; return 1
  fi
  return 0
}

skladaj_enabler() {  # <Contents/Resources> <katalog enabler> <katalog wtyczki>
  local r=${1-} e=${2-} p=${3-} f d="${1-}/enabler"
  rm -rf "$d"
  mkdir -p "$d/bin" "$d/plugin"
  install -m 755 "$e/bin/modularos-setup" "$d/bin/modularos-setup" || return 1
  ditto "$e/vault" "$d/vault" || return 1
  rm -rf "$d/vault/test"
  find "$d/vault" \( -name .DS_Store -o -name '*.pyc' \) -type f -delete
  find "$d/vault" -name __pycache__ -type d -prune -exec rm -rf {} +
  for f in $WTYCZKA_PLIKI; do cp "$p/$f" "$d/plugin/$f" || return 1; done
  return 0
}

# Układ Contents/Resources/Advisors/ (część listy dozwolonych `sprawdz_uklad`; Agent Gallery, korekta bramki 5):
# katalog na każdy wbudowany wygląd (`<ref>` jak `GlaukaAdvisorLook.bundled`: [a-z0-9][a-z0-9_-]{0,40}) i w nim
# wyłącznie card.png, look.json, sheet.webp. Brak katalogu jest dozwolony (wygląd zastępczy w aplikacji).
sprawdz_uklad_doradcow() {  # <Contents>
  local c=${1-} w r zle=0
  while IFS= read -r w; do
    r=${w#Advisors}; r=${r#/}
    if [ -z "$r" ]; then continue; fi
    case "$r" in
      */*/*) blad "Contents/Resources/$w: no subfolders in Advisors/<ref>/"; zle=1; continue ;;
      */card.png|*/look.json|*/sheet.webp) r=${r%/*} ;;
      */*) blad "Contents/Resources/$w: Advisors/<ref>/ may hold only card.png, look.json, sheet.webp"; zle=1; continue ;;
    esac
    if ! printf '%s' "$r" | grep -Eq '^[a-z0-9][a-z0-9_-]{0,40}$' || [ ! -d "$c/Resources/Advisors/$r" ]; then
      blad "Contents/Resources/$w: bad advisor look name (a-z, 0-9, _ and -)"; zle=1
    fi
  done < <(cd "$c/Resources" 2>/dev/null && find Advisors 2>/dev/null | LC_ALL=C sort)
  return $zle
}

# Układ Contents/Resources/Pets/ (część listy dozwolonych `sprawdz_uklad`): katalog na każdą wbudowaną postać
# (`<id>` jak PET_ID_RE w dock-pets.ts) i w nim wyłącznie pet.json i spritesheet.webp. Brak katalogu jest dozwolony.
sprawdz_uklad_postaci() {  # <Contents>
  local c=${1-} w r zle=0
  while IFS= read -r w; do
    r=${w#Pets}; r=${r#/}
    if [ -z "$r" ]; then continue; fi
    case "$r" in
      */*/*) blad "Contents/Resources/$w: no subfolders in Pets/<id>/"; zle=1; continue ;;
      */pet.json|*/spritesheet.webp) r=${r%/*} ;;
      */*) blad "Contents/Resources/$w: Pets/<id>/ may hold only pet.json, spritesheet.webp"; zle=1; continue ;;
    esac
    if ! printf '%s' "$r" | grep -Eq '^[a-z0-9][a-z0-9_-]{0,40}$' || [ ! -d "$c/Resources/Pets/$r" ]; then
      blad "Contents/Resources/$w: bad pet id (a-z, 0-9, _ and -)"; zle=1
    fi
  done < <(cd "$c/Resources" 2>/dev/null && find Pets 2>/dev/null | LC_ALL=C sort)
  return $zle
}

# Układ Contents/Resources/Skills/ (część listy dozwolonych `sprawdz_uklad`): dokładnie dwa skille — modularos-notes
# (SKILL.md, scripts/notes wykonywalny, scripts/notes.mjs) i modularos-guide (sam SKILL.md); nic poza tym
# (żadnych paths.json, ustawień ani plików roboczych).
sprawdz_uklad_skilli() {  # <Contents>
  local c=${1-} w zle=0
  while IFS= read -r w; do
    case "$w" in
      Skills|Skills/modularos-notes|Skills/modularos-notes/scripts|Skills/modularos-guide) ;;
      Skills/modularos-notes/SKILL.md|Skills/modularos-notes/scripts/notes|Skills/modularos-notes/scripts/notes.mjs) ;;
      Skills/modularos-guide/SKILL.md) ;;
      *) blad "Contents/Resources/$w: Skills/ may hold only modularos-notes/{SKILL.md,scripts/notes,scripts/notes.mjs} and modularos-guide/SKILL.md"; zle=1 ;;
    esac
  done < <(cd "$c/Resources" 2>/dev/null && find Skills 2>/dev/null | LC_ALL=C sort)
  if [ -d "$c/Resources/Skills" ]; then
    for w in modularos-notes/SKILL.md modularos-notes/scripts/notes modularos-notes/scripts/notes.mjs \
             modularos-guide/SKILL.md; do
      [ -f "$c/Resources/Skills/$w" ] || { blad "missing Contents/Resources/Skills/$w"; zle=1; }
    done
    [ -x "$c/Resources/Skills/modularos-notes/scripts/notes" ] || { blad "Contents/Resources/Skills/modularos-notes/scripts/notes is not executable"; zle=1; }
  fi
  return $zle
}

# Układ Contents/Resources/enabler/ (część listy dozwolonych `sprawdz_uklad`): tylko bin/modularos-setup, vault/ bez
# test/ i plików roboczych Pythona, plugin/ z dokładnie czterema plikami; obowiązkowe minimum musi istnieć.
sprawdz_uklad_enablera() {  # <Contents>
  local c=${1-} w f s zle=0
  while IFS= read -r w; do
    case "$w" in
      enabler|enabler/bin|enabler/bin/modularos-setup|enabler/plugin|enabler/vault) ;;
      enabler/plugin/main.js|enabler/plugin/styles.css|enabler/plugin/manifest.json|enabler/plugin/mcp-server.js) ;;
      enabler/vault/test|enabler/vault/test/*) blad "Contents/Resources/$w: vault script tests do not ship in the bundle"; zle=1 ;;
      */__pycache__|*/__pycache__/*|*.pyc|*/.DS_Store) blad "Contents/Resources/$w: a work file in the bundle"; zle=1 ;;
      enabler/vault/*) ;;
      *) blad "Contents/Resources/$w: outside the installer layout (enabler/bin, enabler/vault, enabler/plugin)"; zle=1 ;;
    esac
  done < <(cd "$c/Resources" 2>/dev/null && find enabler 2>/dev/null | LC_ALL=C sort)
  [ -x "$c/Resources/enabler/bin/modularos-setup" ] || { blad "missing executable Contents/Resources/enabler/bin/modularos-setup"; zle=1; }
  for f in $WTYCZKA_PLIKI; do
    [ -s "$c/Resources/enabler/plugin/$f" ] || { blad "missing Contents/Resources/enabler/plugin/$f"; zle=1; }
  done
  for s in $ENABLER_SKRYPTY_VAULTA; do
    [ -f "$c/Resources/enabler/vault/$s" ] || { blad "missing Contents/Resources/enabler/vault/$s"; zle=1; }
  done
  return $zle
}
