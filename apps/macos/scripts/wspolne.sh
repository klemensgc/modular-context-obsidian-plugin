# Wspólne ustawienia i drobne funkcje dla skryptów z katalogu scripts/.
# Ten plik dołączają inne skrypty (source); sam niczego nie robi.

EKRANIK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LABEL="com.modular-context.ekranik"                        # nazwa agenta launchd i identyfikator aplikacji
APP_ZBUDOWANA="$EKRANIK_ROOT/build/Ekranik.app"            # wynik scripts/build.sh
APP_DOCELOWA="$HOME/Applications/Ekranik.app"              # tu instaluje scripts/install.sh
AGENT_PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOCK_DIR="$HOME/.modular-context/dock"                     # katalog tablicy (stan, ustawienia, kalibracja)
KALIBRACJA="$DOCK_DIR/ekranik-kalibracja.json"
LOG_EKRANIKA="/tmp/ekranik.log"
GUI="gui/$(id -u)"

# Kolory tylko w terminalu (w pliku logu byłyby śmieciami).
if [ -t 1 ]; then
  b=$'\033[1m'; d=$'\033[2m'; g=$'\033[32m'; y=$'\033[33m'; r=$'\033[31m'; n=$'\033[0m'
else
  b=""; d=""; g=""; y=""; r=""; n=""
fi
krok()  { echo; echo "${b}== $1${n}"; }
ok()    { echo "  ${g}OK${n}  $1"; }
uwaga() { echo "  ${y}!!${n}  $1"; }
blad()  { echo "  ${r}ERROR${n} $1" >&2; }
info()  { echo "  ${d}$1${n}"; }
koniec(){ blad "$1"; exit 1; }

# Pytanie tak/nie (yes/no). Z TAK=1 (opcja --tak) odpowiedź „yes” bez pytania. Przyjmuje y/yes i t/tak.
pytaj() {
  if [ "${TAK:-0}" = 1 ]; then echo "  $1 [y/N] y (--tak)"; return 0; fi
  local o; read -r -p "  $1 [y/N] " o; [[ "$o" =~ ^[tTyY] ]]
}

# Tryb próby (opcja --proba): pokazuje polecenie zamiast je wykonać.
zrob() {
  if [ "${PROBA:-0}" = 1 ]; then echo "  ${d}[dry run]${n} $*"; else "$@"; fi
}

# Agent launchd Ekranika: czy jest wczytany i jaki ma numer procesu.
agent_wczytany() { launchctl print "$GUI/$LABEL" >/dev/null 2>&1; }
agent_pid()      { launchctl print "$GUI/$LABEL" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'; }
agent_program()  { launchctl print "$GUI/$LABEL" 2>/dev/null | awk '$1 == "program" && $2 == "=" { $1 = ""; $2 = ""; sub(/^  /, ""); print; exit }'; }

# Czeka, aż agent zniknie z launchd (bootout kończy proces asynchronicznie). Najwyżej ok. 5 s.
czekaj_na_zatrzymanie() {
  local i
  for i in $(seq 1 25); do agent_wczytany || return 0; sleep 0.2; done
  return 1
}

# Wczytuje agenta do launchd. Gdy launchd jeszcze sprząta po poprzednim (bootstrap kończy się błędem 5),
# druga próba po 2 s zwykle przechodzi.
uruchom_agenta() {
  launchctl bootstrap "$GUI" "$AGENT_PLIST" 2>/dev/null && return 0
  sleep 2
  launchctl bootstrap "$GUI" "$AGENT_PLIST"
}

# Wymóg podpisu aplikacji (designated requirement). macOS wiąże z nim zgody: inny wymóg = zgody nie przechodzą.
# Przy podpisie ad hoc codesign wypisuje go jako komentarz („# designated => cdhash …”), stąd opcjonalne „# ”.
wymog_podpisu() { codesign -d -r- "$1" 2>&1 | sed -nE 's/^(# )?designated => //p'; }
