# shellcheck shell=bash
# Funkcje scripts/zbuduj.sh, które da się sprawdzić bez pęku kluczy i bez /Applications (scripts/test-zbuduj.sh).
# Zewnętrzne narzędzia przez zmienne, żeby testy mogły podstawić atrapy: MO_CODESIGN (codesign), MO_LSOF (lsof),
# MO_NC (nc), MO_PORT_TABLICY (port demona, domyślnie 47823).

NAZWA_APP=moduleONE.app   # nazwa bundla po budowie (AppLocationRule.bundleName)

# Miejsce instalacji (WP-PAKIET P-5 §5.2, AppLocationRule): wyłącznie /Applications albo ~/Applications.
# Wypisuje znormalizowany katalog; inny → kod 2.
cel_instalacji() {
  local c=${1%/}
  case "$c" in
    "~/Applications") c="$HOME/Applications" ;;
  esac
  case "$c" in
    /Applications|"$HOME/Applications") printf '%s\n' "$c" ;;
    *) return 2 ;;
  esac
}

# Nazwa certyfikatu, którym podpisana jest aplikacja: pierwszy wiersz „Authority=” z codesign -dvv,
# „ad hoc” dla podpisu ad hoc, pusty napis, gdy codesign nie potrafi odczytać podpisu.
autorytet_podpisu() {
  local wyjscie
  wyjscie=$("${MO_CODESIGN:-codesign}" -dvv "$1" 2>&1) || { printf '\n'; return 0; }
  if printf '%s\n' "$wyjscie" | grep -q '^Authority='; then
    printf '%s\n' "$wyjscie" | awk -F= '/^Authority=/ { sub(/^Authority=/, ""); print; exit }'
  elif printf '%s\n' "$wyjscie" | grep -q '^Signature=adhoc'; then
    printf 'ad hoc\n'
  else
    printf '\n'
  fi
}

# Strażnik podpisu (§5.2): aplikacja w miejscu docelowym podpisana innym certyfikatem niż wybrana tożsamość = odmowa,
# chyba że $3 = 1 (--zmien-podpis). Kod 0 = można instalować, 3 = odmowa (komunikat na stderr).
straznik_podpisu() {
  local app=$1 nazwa=$2 zmien=${3:-0} jest
  [ -d "$app" ] || return 0
  jest=$(autorytet_podpisu "$app")
  [ "$jest" = "$nazwa" ] && return 0
  if [ "$zmien" = 1 ]; then
    echo "  !!  The installed app is signed by »${jest:-unreadable}«, the new one gets »${nazwa}« (--zmien-podpis)." >&2
    echo "      macOS will ask for its permissions again, and the key in the keychain (ElevenLabs) must be entered again." >&2
    return 0
  fi
  {
    echo "  ERROR The installed app ($app) is signed by »${jest:-unreadable}«."
    echo "        Replacing it with »${nazwa}« resets the macOS permissions and the access to the key in the keychain."
    echo "        Run with --tozsamosc \"${jest:-<name>}\", or knowingly with --zmien-podpis."
  } >&2
  return 3
}

# Strażnik przed budową z Developer ID (zbuduj.sh --tozsamosc "Developer ID Application: …"): aplikacja w miejscu
# docelowym. Gotowa aplikacja z .dmg = zawsze odmowa (aktualizuje się przez Sparkle, budowa ze źródeł jej nie
# podmienia); ta sama tożsamość = także ten sam Team ID; inna tożsamość = zwykły strażnik (--zmien-podpis).
# Funkcje zespol_developer_id i gotowa_aplikacja są niżej (wywołanie po wczytaniu całego pliku).
straznik_developer_id() {  # <app> <tożsamość> <Team ID> <zmien>
  local app=$1 nazwa=$2 team=$3 zmien=${4:-0} t
  [ -d "$app" ] || return 0
  if gotowa_aplikacja "$app"; then
    echo "  ERROR $app is the downloadable modularOS app. It updates through its own updater; a source build never replaces it." >&2
    return 3
  fi
  if [ "$(autorytet_podpisu "$app")" = "$nazwa" ]; then
    t=$("${MO_CODESIGN:-codesign}" -dvv "$app" 2>&1 | awk -F= '/^TeamIdentifier=/ { print $2; exit }')
    [ "$t" = "$team" ] && return 0
    echo "  ERROR The installed app is signed »${nazwa}« but its Team ID is »${t:-none}«, not $team." >&2
    return 3
  fi
  straznik_podpisu "$app" "$nazwa" "$zmien"
}

# Designated requirement nowej aplikacji = DR zainstalowanej tej samej tożsamości (inny DR = macOS zapomina zgody).
# Zainstalowana innej tożsamości (pierwsze przestawienie, --zmien-podpis) albo jej brak: nic do porównania.
# Kod 0 = zgodne, 3 = odmowa (komunikat na stderr).
dr_jak_zainstalowana() {  # <nowa app> <zainstalowana app> <tożsamość>
  local cs=${MO_CODESIGN:-codesign} d ds
  [ -d "$2" ] && [ "$(autorytet_podpisu "$2")" = "$3" ] || return 0
  d=$("$cs" -d -r- "$1" 2>&1 | sed -nE 's/^(# )?designated => //p' | head -1)
  ds=$("$cs" -d -r- "$2" 2>&1 | sed -nE 's/^(# )?designated => //p' | head -1)
  if ! { [ -n "$d" ] && [ "$d" = "$ds" ]; }; then
    echo "  ERROR designated requirement of the new app »${d:-none}« ≠ the installed app »${ds:-none}« (macOS would forget its permissions)" >&2
    return 3
  fi
  # Ten sam tekst to za mało: nowa aplikacja musi kryptograficznie spełniać DR zainstalowanej.
  "$cs" --verify --strict -R "=$ds" "$1" >/dev/null 2>&1 && return 0
  echo "  ERROR the new app does not satisfy the installed app's designated requirement (codesign -R): macOS would forget its permissions" >&2
  return 3
}

# Tożsamość lokalna zainstalowanej kopii przy przestawieniu na Developer ID: zapis w katalogu stanu aktualizatora
# (<stan>/developer-id-poprzednia, katalog 0700, plik 0600, atomowo), bo scripts/aktualizuj.sh --przywroc wraca
# wyłącznie do kopii podpisanej dokładnie tą tożsamością. Kopia z Developer ID, ad hoc, z Team ID albo jej brak:
# nic (zostaje wcześniejszy zapis). Katalog stanu albo istniejący plik będący linkiem, cudzy lub zapisywalny dla
# innych: odmowa. Kod 0 = zapisane, 1 = nic do zapisania, 2 = odmowa albo błąd zapisu.
zapisz_poprzednia_tozsamosc() {  # <katalog stanu> <zainstalowana app>
  local stan=${1%/} app=$2 au t n w
  [ -d "$app" ] || return 1
  au=$(autorytet_podpisu "$app")
  [ -n "$au" ] && [ ${#au} -le 200 ] || return 1
  case "$au" in "ad hoc"|"Developer ID Application: "*|*[[:cntrl:]]*) return 1 ;; esac
  t=$("${MO_CODESIGN:-codesign}" -dvv "$app" 2>&1 | awk -F= '/^TeamIdentifier=/ { print $2; exit }')
  case "$t" in ""|"not set") ;; *) return 1 ;; esac
  mkdir -p "$stan" 2>/dev/null && chmod 700 "$stan" 2>/dev/null || return 2
  for w in "$stan" "$stan/developer-id-poprzednia"; do
    [ "$w" != "$stan" ] && [ ! -e "$w" ] && [ ! -L "$w" ] && continue
    [ ! -L "$w" ] && [ "$(stat -f %u "$w" 2>/dev/null)" = "$(id -u)" ] || return 2
    case "$(stat -f %Lp "$w" 2>/dev/null)" in *[2367]? | *[2367]) return 2 ;; esac
  done
  n="$stan/developer-id-poprzednia.tmp.$$"
  ( umask 077; printf '%s\n' "$au" > "$n" ) && chmod 600 "$n" && mv -f "$n" "$stan/developer-id-poprzednia" \
    || { rm -f "$n"; return 2; }
}

# Przepodpisanie gotowej budowy lokalnej tożsamością Developer ID, od środka jak w make-app.sh (pomocniki Sparkle →
# Sparkle.framework → Helpers/node → .app), z tymi samymi entitlements i identyfikatorami, hardened runtime, bez
# znacznika czasu (bez sieci; ta budowa nie jest notaryzowana) i nigdy --deep. Kod 0 = podpisane, 1 = błąd.
przepodpisz_developer_id() {  # <app> <tożsamość> <entitlements aplikacji> <entitlements node>
  local app=${1%/} id=$2 ent_app=$3 ent_node=$4 cs=${MO_CODESIGN:-codesign} fw p
  fw="$app/Contents/Frameworks/Sparkle.framework"
  [ -f "$ent_app" ] && [ -f "$ent_node" ] || { echo "  missing entitlements: $ent_app or $ent_node" >&2; return 1; }
  for p in "$fw/Versions/B/Autoupdate" "$fw/Versions/B/Updater.app" "$fw"; do
    [ -e "$p" ] || { echo "  missing ${p#"$app"/}" >&2; return 1; }
    "$cs" --force --options runtime --timestamp=none --sign "$id" "$p" >/dev/null 2>&1 \
      || { echo "  codesign could not sign ${p#"$app"/} with »${id}«" >&2; return 1; }
  done
  "$cs" --force --options runtime --timestamp=none --sign "$id" --identifier com.receptionos.moduleone.node \
    --entitlements "$ent_node" "$app/Contents/Helpers/node" >/dev/null 2>&1 \
    || { echo "  codesign could not sign Contents/Helpers/node with »${id}«" >&2; return 1; }
  "$cs" --force --options runtime --timestamp=none --sign "$id" --identifier com.receptionos.moduleone \
    --entitlements "$ent_app" "$app" >/dev/null 2>&1 \
    || { echo "  codesign could not sign $(basename "$app") with »${id}«" >&2; return 1; }
}

# Kto słucha na porcie tablicy. Wypisuje: „none”, „ours” (proces z $1/Contents/) albo „other: <opis>”.
# Najpierw lsof (bez łączenia się z portem); gdy lsof nic nie widzi (proces innego konta), próba połączenia TCP
# bez wysyłania danych (nc -z).
port_tablicy() {
  local app=$1 port=${MO_PORT_TABLICY:-47823} pid cmd
  pid=$("${MO_LSOF:-lsof}" -nP -iTCP:"$port" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)
  if [ -n "$pid" ]; then
    cmd=$(ps -o command= -p "$pid" 2>/dev/null || true)
    case "$cmd" in
      "$app/Contents/"*) echo "ours" ;;
      *) echo "other: PID $pid ${cmd%% *}" ;;
    esac
    return 0
  fi
  if "${MO_NC:-nc}" -z -G 1 127.0.0.1 "$port" >/dev/null 2>&1; then
    echo "other: a process of another macOS account, or one lsof cannot see"
  else
    echo "none"
  fi
}

# gpg uruchamia agenta z gniazdem UNIX w GNUPGHOME = apps/macos/vendor/dl/gnupg (fetch-vendor.sh). Ścieżka gniazda
# ma limit 103 bajtów (sun_path); przy repo sklonowanym głęboko gpg pada z „File name too long”. Kod 0 = za długa.
gpg_sciezka_za_dluga() {
  local s="$1/vendor/dl/gnupg/S.gpg-agent.browser"
  [ "$(printf '%s' "$s" | wc -c | tr -d ' ')" -gt 103 ]
}

# SDK macOS do budowy (mo_sdk_check, mo_sdk_newer, mo_sdk_way): jedna definicja w instalatorze,
# enabler/bin/modularos-setup, blok między wierszami „# >>> mo_sdk_check” i „# <<< mo_sdk_check”. Instalator musi
# zostać jednym plikiem (start.sh, kopia w aplikacji), więc budowa wczytuje ten blok stąd, a nie odwrotnie.
# Brak bloku = brak funkcji; scripts/zbuduj.sh wtedy odmawia.
_lib_zbuduj_setup="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/enabler/bin/modularos-setup"
if [ -f "$_lib_zbuduj_setup" ]; then
  eval "$(/usr/bin/sed -n '/^# >>> mo_sdk_check$/,/^# <<< mo_sdk_check$/p' "$_lib_zbuduj_setup")"
fi
unset _lib_zbuduj_setup

# ── Budowa ze źródeł podpisana Developer ID (scripts/zbuduj.sh --tozsamosc "Developer ID Application: …") ──────────
# Team ID z nazwy „Developer ID Application: <nazwa> (<TEAMID>)” (10 znaków A-Z 0-9); kod 1 = inny kształt.
zespol_developer_id() {
  local re='^Developer ID Application: [^()]+ \(([A-Z0-9]{10})\)$'
  [ ${#1} -le 200 ] && [[ $1 =~ $re ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# Gotowa aplikacja do pobrania (z obrazu .dmg): BUILDINFO z odciskiem drzewa eksportu albo znacznikiem pierwszego
# uruchomienia. Kod 0 = gotowa aplikacja.
gotowa_aplikacja() {  # <app>
  local b="$1/Contents/Resources/BUILDINFO.json" e f
  [ -f "$b" ] || return 1
  e=$(plutil -extract exportTree raw -o - "$b" 2>/dev/null) || e=""
  f=$(plutil -extract firstRunReady raw -o - "$b" 2>/dev/null) || f=""
  [ -n "$e" ] || [ "$f" = true ] || [ "$f" = 1 ]
}

# Klucz publiczny Sparkle w Info.plist bundla wygląda na prawdziwy (32 bajty w base64): wtedy aplikacja z Team ID
# włączyłaby Sparkle (UpdaterGate). Kod 0 = prawdziwy klucz.
klucz_sparkle_prawdziwy() {  # <app>
  local k n
  k=$(plutil -extract SUPublicEDKey raw -o - "$1/Contents/Info.plist" 2>/dev/null) || return 1
  [ -n "$k" ] && [ "$k" != SET-KEY-FROM-generate_keys ] || return 1
  n=$(printf '%s' "$k" | base64 -D 2>/dev/null | wc -c | tr -d ' ') || return 1
  [ "$n" = 32 ]
}

# Budowa lokalna przepodpisana Developer ID: każdy kod w bundlu ważny (--strict) i podpisany dokładnie tą tożsamością
# z tym Team ID, z hardened runtime; identyfikatory aplikacji i node; DR z identyfikatorem, kotwicą Apple i Team ID;
# bez znaczników gotowej aplikacji i bez prawdziwego klucza Sparkle (Sparkle zostaje wyłączony). Tylko odczyt.
# Kod 0 = w porządku; 1 = problemy na stderr.
sprawdz_budowe_developer_id() {  # <app> <tożsamość> <Team ID>
  local app=${1%/} id=$2 team=$3 cs=${MO_CODESIGN:-codesign} p cel d dr zle=0
  "$cs" --verify --deep --strict "$app" >/dev/null 2>&1 || { echo "  codesign --verify --deep --strict rejects $app" >&2; return 1; }
  for p in . Contents/Helpers/node Contents/Frameworks/Sparkle.framework \
           Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app; do
    if [ "$p" = . ]; then cel=$app; else cel="$app/$p"; fi
    "$cs" --verify --strict "$cel" >/dev/null 2>&1 || { echo "  $p: codesign --verify --strict rejects it" >&2; zle=1; continue; }
    d=$("$cs" -dvv "$cel" 2>&1) || { echo "  $p: not signed" >&2; zle=1; continue; }
    [ "$(awk '/^Authority=/ { sub(/^Authority=/, ""); print; exit }' <<<"$d")" = "$id" ] || { echo "  $p: not signed by »${id}«" >&2; zle=1; }
    grep -qx "TeamIdentifier=$team" <<<"$d" || { echo "  $p: TeamIdentifier ≠ $team" >&2; zle=1; }
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime[,)]' <<<"$d" || { echo "  $p: no hardened runtime" >&2; zle=1; }
  done
  grep -qx 'Identifier=com.receptionos.moduleone' <<<"$("$cs" -dvv "$app" 2>&1)" || { echo "  app: identifier ≠ com.receptionos.moduleone" >&2; zle=1; }
  grep -qx 'Identifier=com.receptionos.moduleone.node' <<<"$("$cs" -dvv "$app/Contents/Helpers/node" 2>&1)" \
    || { echo "  Helpers/node: identifier ≠ com.receptionos.moduleone.node" >&2; zle=1; }
  dr=$("$cs" -d -r- "$app" 2>&1 | sed -nE 's/^(# )?designated => //p' | head -1)
  { grep -qF 'identifier "com.receptionos.moduleone"' <<<"$dr" && grep -qF 'anchor apple generic' <<<"$dr" \
      && grep -Eq "certificate leaf\[subject\.OU\] = \"?$team\"?( |$)" <<<"$dr"; } \
    || { echo "  the designated requirement lacks the identifier, the Apple anchor or Team ID $team: ${dr:-none}" >&2; zle=1; }
  ! gotowa_aplikacja "$app" || { echo "  BUILDINFO.json carries the ready-app markers (exportTree / firstRunReady)" >&2; zle=1; }
  ! klucz_sparkle_prawdziwy "$app" || { echo "  Info.plist has a real SUPublicEDKey: with a Team ID Sparkle would turn on" >&2; zle=1; }
  return $zle
}
