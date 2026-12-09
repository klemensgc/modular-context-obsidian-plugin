#!/bin/bash
# Pomiar ciszy przebiegu testów Swift (osobne narzędzie, test.sh go nie woła). W nowym katalogu tymczasowym buduje
# bibliotekę z __interpose na NSBeep i AudioServicesPlay(System|Alert)Sound(WithCompletion): każde wywołanie zapisuje
# ślad stosu i NIE woła oryginału, więc pomiar sam nic nie gra. Potem buduje testy (swift build --build-tests, flagi
# jak w test.sh) i uruchamia pakiet testów przez swiftpm-testing-helper z tą biblioteką. Najpierw próba --list-tests
# (bez okien i klawiszy) sprawdza, że biblioteka weszła do procesu; jeśli nie, skrypt przerywa, zanim ruszy test.
# Wypisuje liczbę trafień (dźwięków alertu, które zagrałyby bez biblioteki) i ich ślady. Kod wyjścia: 0 = zero trafień
# i testy przeszły, 1 = testy padły, 2 = są trafienia. Katalog tymczasowy znika na końcu; przy trafieniach albo
# porażce zostaje w nim tylko dziennik pomiaru (trafienia.log), a jego ścieżka jest wypisana.
# Użycie: scripts/test-cisza.sh [--filter WZORZEC]...   (bez argumentów: wszystkie testy)
set -euo pipefail
source "$(dirname "$0")/wspolne.sh"
case "${1:-}" in -h|--help) sed -n '2,10p' "$0"; exit 0 ;; esac

KAT=$(mktemp -d "${TMPDIR:-/tmp}/test-cisza.XXXXXX")
LOGI="$KAT/trafienia.log"
ZOSTAW_LOG=0
# Sprzątanie tylko własnego katalogu z mktemp (wzorzec nazwy sprawdzany przed usunięciem).
sprzataj() {
  case "$KAT" in
    */test-cisza.??????)
      if [ "$ZOSTAW_LOG" = 1 ]; then find "$KAT" -mindepth 1 ! -name trafienia.log -delete 2>/dev/null || true
      else find "$KAT" -depth -delete 2>/dev/null || true; fi ;;
  esac
}
trap sprzataj EXIT
cat > "$KAT/cisza.c" <<'ZRODLO'
#include <execinfo.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
typedef unsigned int SystemSoundID;
extern void NSBeep(void);
extern void AudioServicesPlaySystemSound(SystemSoundID);
extern void AudioServicesPlayAlertSound(SystemSoundID);
extern void AudioServicesPlaySystemSoundWithCompletion(SystemSoundID, void *);
extern void AudioServicesPlayAlertSoundWithCompletion(SystemSoundID, void *);
static void zapisz(const char *co, int slad) {
  const char *p = getenv("CISZA_LOG");
  if (!p) return;
  int fd = open(p, O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (fd < 0) return;
  char w[160];
  int n = snprintf(w, sizeof w, "=== %s pid=%d\n", co, getpid());
  write(fd, w, n);
  if (slad) {
    void *ramki[64];
    backtrace_symbols_fd(ramki, backtrace(ramki, 64), fd);
    write(fd, "=== KONIEC\n", 11);
  }
  close(fd);
}
__attribute__((constructor)) static void zaladowano(void) { zapisz("ZALADOWANO", 0); }
static void m_beep(void) { zapisz("TRAFIENIE NSBeep", 1); }
static void m_pss(SystemSoundID s) { (void)s; zapisz("TRAFIENIE AudioServicesPlaySystemSound", 1); }
static void m_pas(SystemSoundID s) { (void)s; zapisz("TRAFIENIE AudioServicesPlayAlertSound", 1); }
static void m_pssc(SystemSoundID s, void *b) { (void)s; (void)b; zapisz("TRAFIENIE AudioServicesPlaySystemSoundWithCompletion", 1); }
static void m_pasc(SystemSoundID s, void *b) { (void)s; (void)b; zapisz("TRAFIENIE AudioServicesPlayAlertSoundWithCompletion", 1); }
#define PODMIEN(nowa, stara) \
  __attribute__((used)) static struct { const void *n; const void *s; } _p_##stara \
  __attribute__((section("__DATA,__interpose"))) = { (const void *)nowa, (const void *)stara };
PODMIEN(m_beep, NSBeep)
PODMIEN(m_pss, AudioServicesPlaySystemSound)
PODMIEN(m_pas, AudioServicesPlayAlertSound)
PODMIEN(m_pssc, AudioServicesPlaySystemSoundWithCompletion)
PODMIEN(m_pasc, AudioServicesPlayAlertSoundWithCompletion)
ZRODLO
clang -dynamiclib -o "$KAT/libcisza.dylib" "$KAT/cisza.c" -framework AppKit -framework AudioToolbox \
  || koniec "biblioteka pomiaru się nie zbudowała"

CLT_DIR=/Library/Developer/CommandLineTools
FLAGI=()
if [ "$(xcode-select -p 2>/dev/null || true)" = "$CLT_DIR" ]; then
  T="$CLT_DIR/Library/Developer"
  FLAGI=(-Xswiftc -F -Xswiftc "$T/Frameworks" -Xlinker -F -Xlinker "$T/Frameworks"
         -Xlinker -rpath -Xlinker "$T/Frameworks" -Xlinker -rpath -Xlinker "$T/usr/lib")
fi
krok "swift build --build-tests"
( cd "$EKRANIK_ROOT" && swift build --build-tests ${FLAGI[@]+"${FLAGI[@]}"} ) || koniec "swift build --build-tests"
BIN_DIR=$(cd "$EKRANIK_ROOT" && swift build --show-bin-path ${FLAGI[@]+"${FLAGI[@]}"})
PAKIET="$BIN_DIR/moduleONEPackageTests.xctest"
POMOCNIK="$(dirname "$(dirname "$(xcrun --find swift)")")/libexec/swift/pm/swiftpm-testing-helper"
PAKIET_BIN="$PAKIET/Contents/MacOS/moduleONEPackageTests"
[ -f "$PAKIET_BIN" ] || koniec "brak pakietu testów $PAKIET"
[ -x "$POMOCNIK" ] || koniec "brak $POMOCNIK"

# perl jest chroniony przez SIP, więc zmienną DYLD_ ustawia dopiero w sobie, tuż przed exec pomocnika testów.
uruchom() {
  CISZA_LOG="$LOGI" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; exec @ARGV' -- "$KAT/libcisza.dylib" \
    "$POMOCNIK" --test-bundle-path "$PAKIET_BIN" "$PAKIET_BIN" \
    --testing-library swift-testing "$@"
}

krok "próba: czy biblioteka pomiaru wchodzi do procesu testów"
uruchom --list-tests > /dev/null 2>&1 || true
grep -q "=== ZALADOWANO" "$LOGI" 2>/dev/null || koniec "biblioteka pomiaru nie weszła do procesu; przerywam bez testów"
: > "$LOGI"
ok "biblioteka w procesie"

krok "testy z biblioteką pomiaru ${*:-(wszystkie)}"
WYNIK=0
( cd "$EKRANIK_ROOT" && uruchom "$@" ) || WYNIK=1
grep -q "=== ZALADOWANO" "$LOGI" || koniec "biblioteka pomiaru nie weszła do procesu testów"
TRAFIENIA=$(grep -c "^=== TRAFIENIE" "$LOGI" || true)

krok "wynik pomiaru"
if [ "$TRAFIENIA" -gt 0 ]; then
  cat "$LOGI" | grep -v "^=== ZALADOWANO"
  uwaga "trafienia (dźwięki alertu, które zagrałyby bez biblioteki): $TRAFIENIA"
else
  ok "trafienia (dźwięki alertu, które zagrałyby bez biblioteki): 0"
fi
if [ "$WYNIK" != 0 ] || [ "$TRAFIENIA" != 0 ]; then
  ZOSTAW_LOG=1
  info "dziennik pomiaru: $LOGI"
fi
[ "$WYNIK" = 0 ] || { blad "testy padły"; exit 1; }
[ "$TRAFIENIA" = 0 ] || exit 2
exit 0
