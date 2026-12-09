#!/bin/bash
# Testy czystej logiki trybu Pulpit (bez modułu, bez uruchamiania Ekranika): kompiluje Tests/PulpitTests.swift
# razem z PulpitLogika.swift i uruchamia; Tests/DyktowanieTests.swift z DyktowanieLogika.swift
# i Schowek.swift — z atrapą dockd (Tests/atrapa_dockd.py) na losowym porcie, bez dotykania prawdziwej tablicy.
# Do tego sprawdzenie struktury: zdarzenia (CGEvent, także ⌘V dyktowania) wysyła tylko jedno miejsce w kodzie —
# Mysz.wyslij w Pulpit.swift, które w trybie tablicy nic nie wysyła — kursor przestawiają tylko znane miejsca
# (odbijacz w trybie tablicy, powrót kursora po geście pulpitu), dyktowanie nie loguje treści, a żadna linia log(…)
# nie niesie tekstu spod palca ani tytułów cudzych okien (K0-32).
# Pliki źródłowe i strażniki szukane są rekurencyjnie w całym Sources/ (każdy podkatalog), nie w jednym katalogu.
# Użycie: scripts/testy.sh
set -euo pipefail
source "$(dirname "$0")/wspolne.sh"
case "${1:-}" in -h|--help) sed -n '2,10p' "$0"; exit 0 ;; esac

# Kod szukany rekurencyjnie pod Sources/ (grep -r --include), nie w jednym katalogu: podział main.swift przenosi
# pliki do podkatalogów Sources/{moduleONE,MOCore}/…, a runnery i strażniki mają działać przed i po przeniesieniu.
ZRODLA="$EKRANIK_ROOT/Sources"
# Jedyny plik o tej nazwie pod Sources/ (pełna ścieżka na stdout). Zero albo kilka = błąd: runner albo strażnik
# patrzyłby nie na ten plik. Wołać tylko w przypisaniu (X=$(plik_zrodla …)), żeby set -e przerwał skrypt.
plik_zrodla() {
  local t
  t=$(grep -rl --include="$1" -e '' "$ZRODLA" | LC_ALL=C sort || true)
  [ "$(printf '%s' "$t" | grep -c . || true)" = 1 ] || koniec "Oczekiwany dokładnie jeden plik $1 pod Sources/, jest:
${t:-(brak)}"
  printf '%s\n' "$t"
}
PULPIT_LOGIKA=$(plik_zrodla PulpitLogika.swift)
DYKTOWANIE_LOGIKA=$(plik_zrodla DyktowanieLogika.swift)
DYKTOWANIE=$(plik_zrodla Dyktowanie.swift)
SCHOWEK=$(plik_zrodla Schowek.swift)

OUT="$EKRANIK_ROOT/build/testy"
mkdir -p "$OUT"
krok "Testy logiki trybu Pulpit"
xcrun --sdk macosx swiftc -parse-as-library -module-cache-path "$OUT/module-cache" -o "$OUT/PulpitTests" \
  "$PULPIT_LOGIKA" "$EKRANIK_ROOT/Tests/PulpitTests.swift"
"$OUT/PulpitTests" | sed 's/^/  /'
ok "logika"

krok "Testy logiki dyktowania (schowek tylko prywatny, HTTP tylko do atrapy dockd)"
xcrun --sdk macosx swiftc -parse-as-library -module-cache-path "$OUT/module-cache" -o "$OUT/DyktowanieTests" \
  "$DYKTOWANIE_LOGIKA" "$SCHOWEK" \
  "$EKRANIK_ROOT/Tests/DyktowanieTests.swift"
# Atrapa dockd na losowym porcie 127.0.0.1 (nigdy 47823 — tam jest żywa tablica). Zamykana zawsze, także po błędzie.
PORT_PLIK="$OUT/atrapa-port"
rm -f "$PORT_PLIK"
python3 -I "$EKRANIK_ROOT/Tests/atrapa_dockd.py" "$PORT_PLIK" &
ATRAPA=$!
trap 'kill $ATRAPA 2>/dev/null || true; wait $ATRAPA 2>/dev/null || true' EXIT
for _ in $(seq 50); do [ -s "$PORT_PLIK" ] && break; sleep 0.1; done
[ -s "$PORT_PLIK" ] || koniec "Atrapa dockd nie wystartowała"
PORT=$(cat "$PORT_PLIK")
[ "$PORT" != 47823 ] || koniec "Atrapa dostała port 47823 — przerywam, żeby nie mieszać z tablicą"
EKRANIK_ATRAPA_PORT="$PORT" "$OUT/DyktowanieTests" | sed 's/^/  /' || koniec "testy dyktowania"
kill $ATRAPA 2>/dev/null || true
wait $ATRAPA 2>/dev/null || true
ok "logika dyktowania (atrapa dockd na porcie $PORT)"

krok "Struktura: wysyłanie zdarzeń tylko przez Mysz.wyslij"
# Każde wysłanie zdarzenia do systemu (CGEvent.post, CGEventPost, postToPid) poza jedną linią w Mysz.wyslij = błąd.
# Szukane w każdym *.swift pod Sources/, w dowolnym podkatalogu.
WYSYLKI=$(grep -rnE --include='*.swift' '\.post\(|CGEventPost|postToPid|\.tapPostEvent' "$ZRODLA" \
  | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' | LC_ALL=C sort -t: -k1,1 -k2,2n || true)
ILE=$(printf '%s' "$WYSYLKI" | grep -c . || true)
[ "$ILE" = 1 ] || koniec "Oczekiwane jedno miejsce wysyłki zdarzeń, jest $ILE:
$WYSYLKI"
grep -qE '(^|/)Pulpit\.swift:[0-9]+:    e\.post\(tap: \.cghidEventTap\)' <<<"$WYSYLKI" || koniec "Wysyłka zdarzeń poza Mysz.wyslij: $WYSYLKI"
# Strażnik trybu w ciele Mysz.wyslij, przed wysyłką (całe ciało funkcji, nie „linia wyżej” — odporne na reformat).
# Plik z Mysz.wyslij: spośród znalezionych przez grep -rl ten, w którym jest jedyna wysyłka (jak dawniej Pulpit.swift).
PLIK_WYSYLKI=$(cut -d: -f1 <<<"$WYSYLKI")
Z_WYSLIJ=$(grep -rl --include='*.swift' 'private static func wyslij' "$ZRODLA" || true)
grep -qxF "$PLIK_WYSYLKI" <<<"$Z_WYSLIJ" || koniec "Mysz.wyslij ma być prywatne (brak „private static func wyslij” w ${PLIK_WYSYLKI#"$EKRANIK_ROOT/"})"
CIALO=$(awk '/private static func wyslij/{w=1} w{print} w&&/^  }/{exit}' "$PLIK_WYSYLKI")
grep -q 'private static func wyslij' <<<"$CIALO" || koniec "Mysz.wyslij ma być prywatne"
grep -q '\.post(' <<<"$CIALO" || koniec "Wysyłka zdarzeń nie siedzi w ciele Mysz.wyslij"
awk '/guard Tryb\.teraz == \.pulpit/{g=1} /\.post\(/{exit !g} END{}' <<<"$CIALO" || koniec "Mysz.wyslij bez strażnika trybu przed wysyłką:
$CIALO"
ok "jedno miejsce wysyłki ($(cut -d: -f1-2 <<<"$WYSYLKI" | sed "s|$EKRANIK_ROOT/||")), ze strażnikiem trybu pulpitu"

krok "Struktura: przestawianie kursora tylko w znanych miejscach"
# Kursor przesuwa też CGWarpMouseCursorPosition / CGDisplayMoveCursorToPoint (bez zdarzenia). Dozwolone:
# odbijacz ModuleScreen.installCursorFence w ModuleScreen.swift (od WP2-04, wcześniej main.swift; tylko w trybie
# tablicy, strażnik kilka linii wyżej) i Mysz.oddajKursor / Mysz.przerwij w Pulpit.swift (kursor wraca sprzed gestu).
# Nowe miejsce = błąd, żeby ktoś je świadomie dopisał tutaj.
KURSOR='(CGWarpMouseCursorPosition|CGDisplayMoveCursorToPoint|CGAssociateMouseAndMouseCursorPosition)[(]'
# Pliki: każdy *.swift pod Sources/, rekurencyjnie (grep -rl), w stałej kolejności. Liczniki są po nazwie pliku
# (ModuleScreen.swift, Pulpit.swift), więc przeniesienie pliku do podkatalogu ich nie zmienia.
PLIKI_SWIFT=()
while IFS= read -r p; do PLIKI_SWIFT+=("$p"); done < <(grep -rl --include='*.swift' -e '' "$ZRODLA" | LC_ALL=C sort)
[ ${#PLIKI_SWIFT[@]} -gt 0 ] || koniec "Brak plików *.swift pod Sources/"
ZLE=$(awk -v re="$KURSOR" '
  FNR == 1 { fn = ""; en = ""; split("", ost) }
  /^[[:space:]]*\/\// { next }
  match($0, /^enum [A-Za-z]+/) { en = substr($0, 6, RLENGTH - 5) }
  match($0, /func [A-Za-z]+/) { fn = substr($0, RSTART + 5, RLENGTH - 5) }
  $0 ~ re {
    plik = FILENAME; sub(/.*\//, "", plik)
    if (plik == "Pulpit.swift" && en == "Mysz" && (fn == "oddajKursor" || fn == "przerwij")) { n[plik]++; ost[FNR % 8] = $0; next }
    straz = 0; for (i in ost) if (ost[i] ~ /guard Tryb\.teraz == \.tablica/) straz = 1
    if (plik == "ModuleScreen.swift" && en == "ModuleScreen" && fn == "installCursorFence" && straz) { n[plik]++; ost[FNR % 8] = $0; next }
    print FILENAME ":" FNR ": " $0
  }
  { ost[FNR % 8] = $0 }
  END { if (n["ModuleScreen.swift"] != 1 || n["Pulpit.swift"] != 2) print "liczba miejsc: ModuleScreen.swift " n["ModuleScreen.swift"] "/1, Pulpit.swift " n["Pulpit.swift"] "/2" }
' "${PLIKI_SWIFT[@]}")
[ -z "$ZLE" ] || koniec "Przestawianie kursora poza dozwolonymi miejscami:
$ZLE"
ok "odbijacz (ModuleScreen.installCursorFence, tryb tablicy) i powrót kursora (Mysz.oddajKursor, Mysz.przerwij)"

krok "Struktura: dyktowanie nie loguje treści"
# W logu wolno długości, czasy, rolę pola, aplikację i powody — nigdy tekstu dyktowania ani schowka. Każda
# interpolacja \(…) w linii z log(…) w plikach dyktowania musi być na białej liście poniżej (dokładny tekst
# wyrażenia, także \(tekst.prefix(20)) czy \(w) = błąd). Nowe wyrażenie = świadomy dopisek tutaj.
# print/NSLog/os_log/dump i String(describing:) w plikach dyktowania są zakazane, a Schowek.swift nie loguje wcale.
DOZWOLONE='powod
app
o.rola ?? "?"
o.podrola.map { "/" + $0 } ?? ""
k
opis
bin
zrodlo
fmt1(s)
fmt1(czas)
Int(db.rounded())
powod.komunikat
w.komunikat
opisAX
wynikAX
tekst.count
kopia.bajty'
ZLE=$(DOZWOLONE="$DOZWOLONE" perl -ne '
  BEGIN { %ok = map { $_ => 1 } split /\n/, $ENV{DOZWOLONE} }
  if (!/^\s*\/\// && /(?<![A-Za-z0-9_.])log\(/) {
    while (/\\\(((?:[^()]++|\((?1)\))*)\)/g) { print "$ARGV:$.: \\($1)\n" unless $ok{$1} }
  }
  close ARGV if eof;' "$DYKTOWANIE" "$DYKTOWANIE_LOGIKA")
[ -z "$ZLE" ] || koniec "Interpolacja spoza białej listy w log(…) dyktowania (może nieść treść):
$ZLE"
ZLE=$(grep -nE '(^|[^A-Za-z0-9_.])(print|debugPrint|NSLog|os_log|dump)\(|String\(describing:|Logger\(' \
  "$DYKTOWANIE" "$DYKTOWANIE_LOGIKA" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)
[ -z "$ZLE" ] || koniec "Dyktowanie loguje poza log(…):
$ZLE"
! grep -nE '(^|[^A-Za-z])(log|print|NSLog)\(' "$SCHOWEK" || koniec "Schowek.swift nie może logować"
ok "w logu tylko długości i czasy ($(printf '%s\n' "$DOZWOLONE" | grep -c .) dozwolonych wyrażeń)"

krok "Dziennik: bez tekstu spod palca i tytułów cudzych okien (K0-32, K0-32a)"
# Linia z wywołaniem log(…) (poza komentarzem //) w każdym *.swift pod Sources/, rekurencyjnie, nie może zawierać
# textContent, kCGWindowName ani axTitle (literalnie K0-32) ani interpolacji \(…) z identyfikatorem `title`
# (\(title), \(w.title), \(tg.title.prefix(9)) …; K0-32a). Dozwolone titleLen/titleTag (długość i skrót tytułu,
# SafeLog w MOCore/Diagnostics/Redaction.swift). `console.log(` w skryptach JS to nie log(…) aplikacji.
# Najpierw samokontrola na wzorcach: złe linie muszą wpaść, dobre nie — zepsuty wzorzec nie przejdzie po cichu.
straznik_k032() {
  perl -ne '
    if (!/^\s*\/\// && /(?<![A-Za-z0-9_.])log\(/) {
      my $zle = /textContent|kCGWindowName|axTitle/ ? 1 : 0;
      while (/\\\(((?:[^()]++|\((?1)\))*)\)/g) { $zle = 1 if $1 =~ /(?<![A-Za-z0-9_])title(?![A-Za-z0-9_])/; }
      print "$ARGV:$.: $_" if $zle;
    }
    close ARGV if eof;' "$@"
}
WZ_ZLE="$OUT/straznik-k032-zle.swift"
WZ_DOBRE="$OUT/straznik-k032-dobre.swift"
cat > "$WZ_ZLE" <<'WZORCE'
log("stuknięcie → \(e.textContent ?? "")")
log("okno \(w.title)")
    log("okno „\(title)” stoi na module")
log("okno \(tg.title.isEmpty ? "?" : String(tg.title.prefix(9)))")
  if ok { log(String(describing: w[kCGWindowName as String])) }
log("tytuł \(axTitle(el))")
WZORCE
cat > "$WZ_DOBRE" <<'WZORCE'
log("okno \(SafeLog.window(app: w.app, titleLen: w.titleLen, titleTag: w.titleTag)) stoi na module")
// log("okno \(w.title)") — komentarz
let t = w[kCGWindowName as String] as? String ?? ""
console.log(document.body.textContent)
log("napisy \(subtitleCount) \(titleLen)")
WZORCE
ILE_ZLE=$(straznik_k032 "$WZ_ZLE" | grep -c . || true)
ILE_DOBRE=$(straznik_k032 "$WZ_DOBRE" | grep -c . || true)
[ "$ILE_ZLE" = 6 ] && [ "$ILE_DOBRE" = 0 ] || koniec "Strażnik K0-32 nie działa na wzorcach (złe: $ILE_ZLE/6 wykrytych, dobre: $ILE_DOBRE/0)"
ZLE=$(straznik_k032 "${PLIKI_SWIFT[@]}")
[ -z "$ZLE" ] || koniec "Linia log(…) z tekstem spod palca albo tytułem okna (K0-32):
$ZLE"
ok "log(…) bez textContent, kCGWindowName, axTitle i interpolacji title ($(printf '%s\n' "${PLIKI_SWIFT[@]}" | grep -c .) plików; wzorce: 6 złych wykrytych, 5 dobrych przepuszczonych)"

krok "Bundel: instalator „Set Up This Mac” w Contents/Resources/enabler (WP-ENABLER K-1)"
# Funkcje z lib-app.sh (skladaj_enabler, sprawdz_uklad_enablera, sprawdz_zrodlo_enablera, sprawdz_wtyczke) na atrapach
# w katalogu tymczasowym: zielony układ, odmowy przy braku silnika, przy testach vaulta w bundlu, przy obcym pliku
# wtyczki i przy wersji wtyczki innej niż ostatnie wydanie. Bez budowy aplikacji, bez sieci, bez pęku kluczy.
(
  set -euo pipefail
  # shellcheck source=lib-app.sh
  source "$EKRANIK_ROOT/scripts/lib-app.sh"
  T="$OUT/enabler-k1"; rm -rf "$T"; mkdir -p "$T"
  E="$T/enabler"; P="$T/plugin"; C="$T/App.app/Contents"; N=0; Z=0
  mkdir -p "$E/bin" "$E/vault/starter/.claude" "$E/vault/lib" "$E/vault/skan/__pycache__" "$E/vault/test/fixtury" "$P" "$C/Resources"
  printf '#!/bin/bash\necho atrapa\n' > "$E/bin/modularos-setup"; chmod 644 "$E/bin/modularos-setup"
  for s in $ENABLER_SKRYPTY_VAULTA; do printf '#!/bin/bash\n' > "$E/vault/$s"; done
  printf '{}\n' > "$E/vault/starter/.claude/settings.json"; printf 'x\n' > "$E/vault/lib/wspolne.sh"
  printf 'x\n' > "$E/vault/skan/whatsapp_extract.py"; printf 'x\n' > "$E/vault/skan/__pycache__/w.cpython-39.pyc"
  printf 'x\n' > "$E/vault/test/test-vault.sh"; printf 'x\n' > "$E/vault/.DS_Store"
  for f in main.js styles.css mcp-server.js; do printf 'x\n' > "$P/$f"; done
  printf '{"id":"modular-context","version":"2.4.1"}\n' > "$P/manifest.json"
  printf '{"2.0.0":"0.15.0","2.10.0":"0.15.0","2.4.1":"0.15.0"}\n' > "$P/versions.json"
  jest() { N=$((N + 1)); if "$@" >/dev/null 2>"$T/err"; then :; else Z=$((Z + 1)); echo "  FAIL oczekiwane 0: $*" >&2; cat "$T/err" >&2; fi; }
  nie()  { N=$((N + 1)); if "$@" >/dev/null 2>"$T/err"; then Z=$((Z + 1)); echo "  FAIL oczekiwana odmowa: $*" >&2; fi; }
  zdanie() { N=$((N + 1)); grep -q -- "$1" "$T/err" || { Z=$((Z + 1)); echo "  FAIL brak zdania „$1”" >&2; cat "$T/err" >&2; }; }

  [ "$(najnowsza_wersja_wtyczki "$P/versions.json")" = 2.10.0 ] && N=$((N + 1)) || { N=$((N + 1)); Z=$((Z + 1)); echo "  FAIL porządek wersji" >&2; }
  nie sprawdz_wtyczke "$P"; zdanie "versions.json is 2.10.0"
  printf '{"2.0.0":"0.15.0","2.4.1":"0.15.0"}\n' > "$P/versions.json"
  jest sprawdz_wtyczke "$P"
  jest sprawdz_zrodlo_enablera "$E"
  jest skladaj_enabler "$C/Resources" "$E" "$P"
  jest sprawdz_uklad_enablera "$C"
  N=$((N + 1)); [ -x "$C/Resources/enabler/bin/modularos-setup" ] || { Z=$((Z + 1)); echo "  FAIL silnik bez prawa wykonania" >&2; }
  N=$((N + 1)); [ ! -e "$C/Resources/enabler/vault/test" ] && [ ! -e "$C/Resources/enabler/vault/.DS_Store" ] \
    && [ ! -e "$C/Resources/enabler/vault/skan/__pycache__" ] && [ -f "$C/Resources/enabler/vault/starter/.claude/settings.json" ] \
    || { Z=$((Z + 1)); echo "  FAIL vault/ w bundlu: test/, .DS_Store albo __pycache__ zostały, albo zgubiony plik ukryty startera" >&2; }
  mkdir -p "$C/Resources/enabler/vault/test"; printf 'x\n' > "$C/Resources/enabler/vault/test/t.sh"
  nie sprawdz_uklad_enablera "$C"; zdanie "vault script tests do not ship in the bundle"
  rm -rf "$C/Resources/enabler/vault/test"
  printf '{}\n' > "$C/Resources/enabler/plugin/data.json"
  nie sprawdz_uklad_enablera "$C"; zdanie "outside the installer layout"
  rm -f "$C/Resources/enabler/plugin/data.json" "$C/Resources/enabler/plugin/main.js"
  nie sprawdz_uklad_enablera "$C"; zdanie "enabler/plugin/main.js"
  rm -f "$E/bin/modularos-setup"
  nie sprawdz_zrodlo_enablera "$E"; zdanie "MO_ENABLER_DIR="
  # make-app.sh kieruje stderr do własnego dziennika przez stdout, więc tu oba strumienie idą do $T/err.
  N=$((N + 1))
  if env MO_ENABLER_DIR="$E" "$EKRANIK_ROOT/scripts/make-app.sh" --podpis adhoc --wyjscie "$T/ma" --core "$T/brak-core" >"$T/err" 2>&1; then
    Z=$((Z + 1)); echo "  FAIL make-app.sh bez silnika przeszedł" >&2
  fi
  zdanie "missing installer engine"
  N=$((N + 1)); [ ! -e "$T/ma/moduleONE.app" ] || { Z=$((Z + 1)); echo "  FAIL make-app.sh bez silnika złożył aplikację" >&2; }
  rm -rf "$T"
  [ "$Z" = 0 ] || { echo "  $Z z $N sprawdzeń K-1 nie przeszło" >&2; exit 1; }
  echo "  $N sprawdzeń K-1"
) || koniec "instalator w bundlu (K-1)"
ok "skladaj_enabler + sprawdz_uklad_enablera: bin/ 755, vault/ bez test/, plugin/ = 4 pliki; odmowy bez silnika i przy złej wersji wtyczki"

krok "Bundel: lista dozwolonych wpisów obejmuje wszystko, co make-app.sh kopiuje do Contents/Resources"
# Regresja: make-app.sh kopiował Resources/Advisors, a `sprawdz_uklad` nie miał wpisu — prawdziwa budowa
# padała dopiero w kroku 7. Tu bez budowy: (1) każdy cel "$R/<nazwa>" z make-app.sh ma wpis Resources/<nazwa> w
# `sprawdz_uklad`; (2) prawdziwe Resources/Advisors przechodzi `sprawdz_uklad_doradcow`, obcy plik i podkatalog nie.
(
  set -euo pipefail
  # shellcheck source=lib-app.sh
  source "$EKRANIK_ROOT/scripts/lib-app.sh"
  M="$EKRANIK_ROOT/scripts/make-app.sh"
  LISTA=$(awk '/^sprawdz_uklad\(\)/,/^}/' "$M")
  BRAK=""
  while IFS= read -r cel; do
    case "$cel" in '$PKG_NAZWA') wz='"Resources/$PKG_NAZWA"' ;; *) wz="Resources/$cel" ;; esac
    printf '%s' "$LISTA" | grep -qF -- "$wz" || BRAK="$BRAK $cel"
  done < <(grep -o '"\$R/[A-Za-z_.$]*' "$M" | sed 's#^"\$R/##' | LC_ALL=C sort -u)
  [ -z "$BRAK" ] || { echo "  FAIL make-app.sh kopiuje do Resources bez wpisu w sprawdz_uklad:$BRAK" >&2; exit 1; }
  T="$OUT/advisors-uklad"; rm -rf "$T"; C="$T/App.app/Contents"; mkdir -p "$C/Resources"
  [ -d "$EKRANIK_ROOT/Resources/Advisors" ] && /usr/bin/ditto "$EKRANIK_ROOT/Resources/Advisors" "$C/Resources/Advisors"
  sprawdz_uklad_doradcow "$C" 2>"$T/err" || { cat "$T/err" >&2; echo "  FAIL prawdziwe Resources/Advisors odrzucone" >&2; exit 1; }
  mkdir -p "$C/Resources/Advisors/x1"; printf 'x' > "$C/Resources/Advisors/x1/notes.txt"
  if sprawdz_uklad_doradcow "$C" 2>/dev/null; then echo "  FAIL obcy plik w Advisors przeszedł" >&2; exit 1; fi
  rm -rf "$C/Resources/Advisors/x1"; mkdir -p "$C/Resources/Advisors/x2/sub"
  if sprawdz_uklad_doradcow "$C" 2>/dev/null; then echo "  FAIL podkatalog w Advisors przeszedł" >&2; exit 1; fi
  rm -rf "$C/Resources/Advisors/x2"; mkdir -p "$C/Resources/Advisors/Zla Nazwa"
  if sprawdz_uklad_doradcow "$C" 2>/dev/null; then echo "  FAIL zła nazwa wyglądu przeszła" >&2; exit 1; fi
  # Wbudowane postacie: prawdziwe Resources/Pets przechodzi (Glauka musi być), obcy plik nie.
  [ -f "$EKRANIK_ROOT/Resources/Pets/glauka/pet.json" ] || { echo "  FAIL brak Resources/Pets/glauka/pet.json" >&2; exit 1; }
  /usr/bin/ditto "$EKRANIK_ROOT/Resources/Pets" "$C/Resources/Pets"
  sprawdz_uklad_postaci "$C" 2>"$T/err" || { cat "$T/err" >&2; echo "  FAIL prawdziwe Resources/Pets odrzucone" >&2; exit 1; }
  printf 'x' > "$C/Resources/Pets/glauka/notes.txt"
  if sprawdz_uklad_postaci "$C" 2>/dev/null; then echo "  FAIL obcy plik w Pets przeszedł" >&2; exit 1; fi
  rm -f "$C/Resources/Pets/glauka/notes.txt"
  # Skill modularos-notes (Learn w Terminalu): prawdziwe Resources/Skills przechodzi, obcy plik (np. paths.json) i brak
  # wykonywalności pomocnika nie.
  [ -f "$EKRANIK_ROOT/Resources/Skills/modularos-notes/SKILL.md" ] || { echo "  FAIL brak Resources/Skills/modularos-notes/SKILL.md" >&2; exit 1; }
  /usr/bin/ditto "$EKRANIK_ROOT/Resources/Skills" "$C/Resources/Skills"
  sprawdz_uklad_skilli "$C" 2>"$T/err" || { cat "$T/err" >&2; echo "  FAIL prawdziwe Resources/Skills odrzucone" >&2; exit 1; }
  printf '{}' > "$C/Resources/Skills/modularos-notes/paths.json"
  if sprawdz_uklad_skilli "$C" 2>/dev/null; then echo "  FAIL paths.json w paczce przeszedł" >&2; exit 1; fi
  rm -f "$C/Resources/Skills/modularos-notes/paths.json"; chmod 644 "$C/Resources/Skills/modularos-notes/scripts/notes"
  if sprawdz_uklad_skilli "$C" 2>/dev/null; then echo "  FAIL niewykonywalny pomocnik przeszedł" >&2; exit 1; fi
  chmod 755 "$C/Resources/Skills/modularos-notes/scripts/notes"
  # Skill przewodnika (modularos-guide): jeden plik SKILL.md w paczce; dawny knowledge.md, obcy plik (np. settings.json)
  # i brak SKILL.md nie przechodzą.
  [ -f "$C/Resources/Skills/modularos-guide/SKILL.md" ] && [ ! -e "$C/Resources/Skills/modularos-guide/knowledge.md" ] \
    || { echo "  FAIL Resources/Skills/modularos-guide to nie sam SKILL.md" >&2; exit 1; }
  sprawdz_uklad_skilli "$C" 2>"$T/err" || { cat "$T/err" >&2; echo "  FAIL dwa prawdziwe skille odrzucone" >&2; exit 1; }
  printf '{}' > "$C/Resources/Skills/modularos-guide/settings.json"
  if sprawdz_uklad_skilli "$C" 2>/dev/null; then echo "  FAIL obcy plik w modularos-guide przeszedł" >&2; exit 1; fi
  mv "$C/Resources/Skills/modularos-guide/settings.json" "$T/obcy-settings.json"
  printf '# k\n' > "$C/Resources/Skills/modularos-guide/knowledge.md"
  if sprawdz_uklad_skilli "$C" 2>/dev/null; then echo "  FAIL dawny knowledge.md w modularos-guide przeszedł" >&2; exit 1; fi
  mv "$C/Resources/Skills/modularos-guide/knowledge.md" "$T/knowledge.md"
  mv "$C/Resources/Skills/modularos-guide/SKILL.md" "$T/guide-SKILL.md"
  if sprawdz_uklad_skilli "$C" 2>/dev/null; then echo "  FAIL skill przewodnika bez SKILL.md przeszedł" >&2; exit 1; fi
  mv "$T/guide-SKILL.md" "$C/Resources/Skills/modularos-guide/SKILL.md"
  sprawdz_uklad_skilli "$C" 2>"$T/err" || { cat "$T/err" >&2; echo "  FAIL przywrócony układ skilli odrzucony" >&2; exit 1; }
  rm -rf "$T"
) || koniec "lista dozwolonych wpisów Contents/Resources"
ok "każdy cel kopiowania make-app.sh do Resources ma wpis w sprawdz_uklad; Advisors/<ref>/{card.png,look.json,sheet.webp} i Skills/{modularos-notes,modularos-guide} przechodzą, obce wpisy nie"

krok "Bundel: Info.plist, entitlements i nazwa wyświetlana modularOS w Finderze (scripts/test-plist.sh, K0-87)"
# Szablon i kopia po ustaw_pola_plist; pakiet złożony w katalogu tymczasowym pod identyfikatorem testowym ma w systemie
# nazwę modularOS (pl, en, de, fr), a plik, wykonywalny, identyfikator i ścieżki aktualizatora zostają moduleONE.
# Pomiar systemowy tylko tutaj (MO_TEST_NAZWA_SYSTEMOWA=1), nie na drodze budowy (make-app.sh).
TP=$(MO_TEST_NAZWA_SYSTEMOWA=1 bash "$EKRANIK_ROOT/scripts/test-plist.sh" 2>&1) || { printf '%s\n' "$TP" >&2; koniec "scripts/test-plist.sh"; }
grep -q 'nazwa w systemie' <<<"$TP" && ! grep -q 'bez pomiaru (droga budowy)' <<<"$TP" \
  || { printf '%s\n' "$TP" >&2; koniec "scripts/test-plist.sh z MO_TEST_NAZWA_SYSTEMOWA=1 nie zmierzył nazwy w systemie"; }
ok "scripts/test-plist.sh: $(tail -1 <<<"$TP" | sed 's/^ *OK *//')"
bash "$EKRANIK_ROOT/scripts/test-plist-nazwa.sh" || koniec "scripts/test-plist-nazwa.sh"

krok "Struktura: okno „Set Up This Mac” bez własnego hasła, powłoki i sieci (WP-ENABLER etap 2, A-6)"
# W plikach Setup* (Sources/**/Setup*): żadnego pola hasła (SecureField, NSSecureTextField), SUDO_ASKPASS, osascript
# i NSAppleScript, powłoki (/bin/sh, /bin/bash, /bin/zsh, -c), trybu pomijania pozwoleń Claude Code, URLSession ani
# adresu http(s) poza jednym odnośnikiem do ustawień konektorów konta Claude (otwiera go przeglądarka, nie aplikacja).
SETUP_PLIKI=()
while IFS= read -r p; do SETUP_PLIKI+=("$p"); done < <(find "$ZRODLA" -path '*Setup*' -name '*.swift' | LC_ALL=C sort)
[ ${#SETUP_PLIKI[@]} -ge 15 ] || koniec "za mało plików Setup* (${#SETUP_PLIKI[@]})"
ZLE=$(grep -nE 'SecureField|NSSecureTextField|SUDO_ASKPASS|osascript|NSAppleScript|"/bin/(ba|z)?sh"|bypassPermissions|dangerously|URLSession|with administrator privileges' \
  "${SETUP_PLIKI[@]}" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)
[ -z "$ZLE" ] || koniec "Zakazana konstrukcja w kodzie Setup:
$ZLE"
ADRESY=$(grep -nhoE 'https?://[A-Za-z0-9./_-]+' "${SETUP_PLIKI[@]}" | sed 's/^[0-9]*://' | LC_ALL=C sort -u || true)
[ "$ADRESY" = "https://claude.ai/settings/connectors" ] || koniec "Adresy sieciowe w kodzie Setup spoza listy:
$ADRESY"
ok "${#SETUP_PLIKI[@]} plików Setup*: bez pola hasła, SUDO_ASKPASS, osascript, powłoki, trybu pomijania pozwoleń i sieci (poza odnośnikiem do konektorów Claude)"

krok "Struktura: przycisk „Install” w oknie Secrets wskazuje plik, który make-app.sh kopiuje do pakietu (sejf, szlif 2)"
SCIEZKA_MO=$(grep -oE 'launcherInBundle = "[^"]+"' "$ZRODLA/moduleONE/Vault/VaultSettingsView.swift" | sed 's/.*= "//; s/"$//')
[ -n "$SCIEZKA_MO" ] || koniec "brak launcherInBundle w VaultSettingsView.swift"
grep -q "\"\$R/${SCIEZKA_MO#Contents/Resources/}\"" "$EKRANIK_ROOT/scripts/make-app.sh" \
  || koniec "make-app.sh nie kopiuje $SCIEZKA_MO (a „Install” go szuka)"
[ -f "$EKRANIK_ROOT/Resources/${SCIEZKA_MO#Contents/Resources/}" ] || koniec "brak źródła ${SCIEZKA_MO#Contents/Resources/}"
ok "Install → $SCIEZKA_MO (kopiowany przez make-app.sh)"
